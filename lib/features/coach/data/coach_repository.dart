import 'package:drift/drift.dart';

import '../../../core/database/database.dart';
import '../../../core/domain/enums.dart';
import '../../session/data/completed_set_entry_lookup.dart';
import '../../session/domain/session_grid.dart';
import '../domain/workout_plan.dart';

/// A template as the planner needs it, with this lifter's pace.
class WorkoutPlanInputs {
  const WorkoutPlanInputs({required this.exercises, required this.pace});

  final List<PlanExercise> exercises;
  final double pace;
}

/// A catalog exercise that can replace a busy one. How it is measured follows
/// its newest completed workout, falling back to the catalog.
class SwapOption {
  const SwapOption({
    required this.name,
    required this.category,
    required this.loadKind,
    required this.isUnilateral,
    this.uses45LbBarbell,
    this.repMin,
    this.repMax,
    this.restSeconds,
    this.holdMinSeconds,
    this.holdMaxSeconds,
    this.lastDone,
  });

  final String name;
  final ExerciseCategory category;
  final LoadKind loadKind;
  final bool isUnilateral;
  final bool? uses45LbBarbell;

  /// Its rep target when it was last recorded in reps.
  final int? repMin;
  final int? repMax;

  /// Its planned rest when it was last done outside a superset.
  final int? restSeconds;

  /// Its timed target when it was last recorded in seconds.
  final int? holdMinSeconds;
  final int? holdMaxSeconds;

  /// Null when it has never been logged.
  final DateTime? lastDone;
}

/// [category] is null when the busy exercise has none on record, so every
/// catalog exercise is offered.
class SwapOptions {
  const SwapOptions({required this.category, required this.options});

  final ExerciseCategory? category;
  final List<SwapOption> options;
}

/// Read-only views of one Local profile for the coach.
class CoachRepository {
  CoachRepository(this._db) : _completedSets = CompletedSetEntryLookup(_db);

  /// Enough for the planner, which treats longer runs of misses alike.
  static const _missWindow = 12;

  /// Twice what the pace uses, to survive workouts it ignores.
  static const _paceWindow = 20;

  /// Older habits have faded from the engine's record anyway.
  static const _habitWindow = 200;

  final QuadrilleDatabase _db;
  final CompletedSetEntryLookup _completedSets;

  /// Eligible completed Set entries for one exercise name.
  Stream<List<CompletedSetEntry>> watchEntries(String displayName) =>
      _completedSets.watchFinishedForName(displayName);

  /// Eligible completed Set entries of the latest workouts, all exercises.
  Future<List<CompletedSetEntry>> readHabitEntries() =>
      _db.transaction(() async {
        final workouts = await _completedSets.readRecentWorkouts(
          limit: _habitWindow,
        );
        return [for (final workout in workouts) ...workout];
      });

  Future<WorkoutPlanInputs> readPlanInputs(String templateId) =>
      _db.transaction(() async {
        final rows =
            await (_db.select(_db.templateExercises)
                  ..where(
                    (e) =>
                        e.templateId.equals(templateId) & e.deletedAt.isNull(),
                  )
                  ..orderBy([(e) => OrderingTerm(expression: e.sortIndex)]))
                .get();
        final catalog = await _readCatalog();
        final earlier = await _completedSets.readRecentWorkouts(
          templateId: templateId,
          limit: _missWindow,
        );
        final recent = await _completedSets.readRecentWorkouts(
          limit: _paceWindow,
        );
        return WorkoutPlanInputs(
          exercises: [
            for (final row in rows)
              PlanExercise(
                id: row.id,
                name: row.displayName,
                orderLabel: row.orderLabel,
                sets: row.targetSets,
                restSeconds: row.restSeconds,
                supersetGroup: row.supersetGroup,
                isUnilateral: row.isUnilateral,
                repMin: row.repMin,
                repMax: row.repMax,
                durationSeconds: _holdSeconds(
                  row.durationMinSeconds,
                  row.durationMaxSeconds,
                  hasReps: row.repMin != null,
                ),
                category: catalog
                    .find(id: row.exerciseId, name: row.displayName)
                    ?.category
                    .name,
                missedInARow: missedInARow(row, earlier),
              ),
          ],
          pace: learnPace([
            for (final workout in recent.reversed) workoutPace(workout),
          ]),
        );
      });

  /// Same-category catalog exercises that are not in this workout yet, most
  /// recently done first, then the never done ones by name.
  Future<SwapOptions> readSwapOptions(String sessionExerciseId) =>
      _db.transaction(() async {
        final exercise = await (_db.select(
          _db.sessionExercises,
        )..where((e) => e.id.equals(sessionExerciseId))).getSingle();
        final siblings =
            await (_db.select(_db.sessionExercises)..where(
                  (e) =>
                      e.sessionId.equals(exercise.sessionId) &
                      e.deletedAt.isNull(),
                ))
                .get();
        final sourceId = exercise.sourceTemplateExerciseId;
        final source = sourceId == null
            ? null
            : await (_db.select(
                _db.templateExercises,
              )..where((e) => e.id.equals(sourceId))).getSingleOrNull();
        final catalog = await _readCatalog();
        final category = catalog
            .find(id: source?.exerciseId, name: exercise.displayName)
            ?.category;
        final present = {
          for (final sibling in siblings) sibling.displayName.toLowerCase(),
        };
        final candidates = [
          for (final candidate in catalog.exercises)
            if (!candidate.archived &&
                (category == null || candidate.category == category) &&
                present.add(candidate.name.toLowerCase()))
              candidate,
        ];
        final newest = await _completedSets.readNewestByName(
          candidates.map((candidate) => candidate.name),
        );
        final options =
            [
              for (final candidate in candidates)
                _swapOption(candidate, newest[candidate.name.toLowerCase()]),
            ]..sort((a, b) {
              final (first, second) = (a.lastDone, b.lastDone);
              if (first != null && second != null) {
                final recency = second.compareTo(first);
                if (recency != 0) return recency;
              } else if (first != null || second != null) {
                return first != null ? -1 : 1;
              }
              return a.name.toLowerCase().compareTo(b.name.toLowerCase());
            });
        return SwapOptions(category: category, options: options);
      });

  SwapOption _swapOption(Exercise candidate, CompletedSetEntry? last) {
    final exercise = last?.exercise;
    final timed = exercise?.isDurationBased ?? false;
    return SwapOption(
      name: candidate.name,
      category: candidate.category,
      loadKind: exercise?.loadKind ?? candidate.loadKind,
      isUnilateral: exercise?.isUnilateral ?? candidate.isUnilateral,
      uses45LbBarbell: exercise?.uses45LbBarbell,
      repMin: timed ? null : exercise?.repMin,
      repMax: timed ? null : exercise?.repMax,
      restSeconds: exercise?.supersetGroup == null
          ? exercise?.plannedRestSeconds
          : null,
      holdMinSeconds: timed ? exercise?.durationMinSeconds : null,
      holdMaxSeconds: timed ? exercise?.durationMaxSeconds : null,
      lastDone: last?.workout.startedAt,
    );
  }

  Future<_Catalog> _readCatalog() async => _Catalog(
    await (_db.select(_db.exercises)
          ..where((e) => e.deletedAt.isNull())
          ..orderBy([(e) => OrderingTerm(expression: e.name)]))
        .get(),
  );
}

/// How many of the latest workouts from its template skipped [row] entirely.
/// A swapped exercise refers to no row, so one swapped back in counts by name.
/// [earlier] is newest first and holds only workouts with a completed set.
/// Workouts from before the row existed say nothing about it.
int missedInARow(TemplateExercise row, List<List<CompletedSetEntry>> earlier) {
  final name = row.displayName.toLowerCase();
  bool didRow(SessionExercise exercise) =>
      switch (exercise.sourceTemplateExerciseId) {
        null => exercise.displayName.toLowerCase() == name,
        final source => source == row.id,
      };
  var missed = 0;
  for (final workout in earlier) {
    if (workout.first.workout.startedAt.isBefore(row.createdAt) ||
        workout.any((s) => didRow(s.exercise))) {
      break;
    }
    missed++;
  }
  return missed;
}

/// Actual time against the estimate for the sets that were done. The last set
/// ends the workout here, because Finish is often pressed much later.
({Duration actual, Duration estimate}) workoutPace(
  List<CompletedSetEntry> workout,
) {
  final sets = <String, int>{};
  final exercises = <String, SessionExercise>{};
  var end = workout.first.entry.completedAt!;
  for (final (workout: _, :exercise, :entry) in workout) {
    exercises[exercise.id] = exercise;
    sets[exercise.id] = (sets[exercise.id] ?? 0) + 1;
    if (entry.completedAt!.isAfter(end)) end = entry.completedAt!;
  }
  return (
    actual: end.difference(workout.first.workout.startedAt),
    estimate: estimateWorkout([
      for (final exercise in exercises.values)
        plannedSessionExercise(exercise, sets[exercise.id]!),
    ]),
  );
}

/// [sets] of a session's exercise as the time model counts them.
PlannedExercise plannedSessionExercise(
  SessionExercise exercise,
  int sets, {
  int setsDone = 0,
  int missedInARow = 0,
}) => PlannedExercise(
  source: PlanExercise(
    id: exercise.id,
    name: exercise.displayName,
    orderLabel: exercise.orderLabel,
    sets: sets,
    setsDone: setsDone,
    restSeconds: exercise.plannedRestSeconds,
    supersetGroup: exercise.supersetGroup,
    isUnilateral: exercise.isUnilateral,
    repMin: exercise.repMin,
    repMax: exercise.repMax,
    durationSeconds: exercise.isDurationBased
        ? _holdSeconds(
            exercise.durationMinSeconds,
            exercise.durationMaxSeconds,
            hasReps: false,
          )
        : null,
    missedInARow: missedInARow,
  ),
  sets: sets,
  supersetGroup: exercise.supersetGroup,
);

/// The middle of a timed target, unless the row counts reps.
int? _holdSeconds(int? min, int? max, {required bool hasReps}) {
  if (hasReps || (min == null && max == null)) return null;
  return ((min ?? max!) + (max ?? min!)) ~/ 2;
}

class _Catalog {
  _Catalog(this.exercises);

  final List<Exercise> exercises;
  late final _byId = {for (final e in exercises) e.id: e};
  // Later entries win, so a live exercise beats an archived namesake.
  late final _byName = {
    for (final archived in [true, false])
      for (final e in exercises)
        if (e.archived == archived) e.name.toLowerCase(): e,
  };

  /// Template rows typed as free text still match their catalog name.
  Exercise? find({String? id, required String name}) =>
      _byId[id] ?? _byName[name.toLowerCase()];
}

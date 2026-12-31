import 'dart:convert';

import 'package:drift/drift.dart';

import '../../../core/database/database.dart';
import '../../../core/database/workout_rows.dart';
import '../../../core/domain/enums.dart';
import '../../../core/domain/ids.dart';
import '../domain/previous_session_exercise.dart';
import '../domain/session_grid.dart';
import '../domain/session_plan.dart';
import 'completed_set_entry_lookup.dart';

/// Persistence for live and historical workout sessions.
///
/// The defining behaviour is [startFromTemplate]: it *snapshots* the template
/// rows into `session_exercises` and pre-creates empty `set_entries`, so the
/// grid opens pre-filled (no recopying) and later template edits never mutate
/// recorded history.
class SessionRepository {
  SessionRepository(this._db) : _completedSets = CompletedSetEntryLookup(_db);

  final QuadrilleDatabase _db;
  late final _workoutRows = WorkoutRows(_db);
  final CompletedSetEntryLookup _completedSets;

  /// The most recent still-active session, if any (drives "resume" on Today).
  Stream<WorkoutSession?> watchActiveSession() {
    return (_db.select(_db.workoutSessions)
          ..where((s) =>
              s.status.equalsValue(SessionStatus.active) & s.deletedAt.isNull())
          ..orderBy([
            (s) => OrderingTerm(expression: s.startedAt, mode: OrderingMode.desc),
          ])
          ..limit(1))
        .watchSingleOrNull();
  }

  Stream<WorkoutSession?> watchSession(String sessionId) {
    return (_db.select(_db.workoutSessions)..where((s) => s.id.equals(sessionId)))
        .watchSingleOrNull();
  }

  /// Observes complete committed grids. The trigger covers current and historical
  /// data; serial snapshot reads keep exercises, sets, and references together.
  Stream<List<SessionGridRow>> watchGrid(String sessionId) =>
      watchSessionRowChanges(_db).asyncMap((_) => readGrid(sessionId));

  /// Complete Session grid from one database snapshot, including history.
  /// Works independently of UI subscriptions, including immediately after writes.
  Future<List<SessionGridRow>> readGrid(String sessionId) =>
      _db.transaction(() async {
        final session = await (_db.select(_db.workoutSessions)
              ..where((s) => s.id.equals(sessionId) & s.deletedAt.isNull()))
            .getSingleOrNull();
        if (session == null) return [];
        final exercises =
            await (_db.select(_db.sessionExercises)
                  ..where(
                    (e) => e.sessionId.equals(sessionId) & e.deletedAt.isNull(),
                  )
                  ..orderBy([(e) => OrderingTerm(expression: e.sortIndex)]))
                .get();
        final sets =
            await (_db.select(_db.setEntries)..where(
                  (s) =>
                      s.sessionExerciseId.isIn(exercises.map((e) => e.id)) &
                      s.deletedAt.isNull(),
                ))
                .get();
        final previous = await _completedSets.readPreviousReferences(
          session,
          exercises,
        );
        return _assembleGrid(exercises, sets, previous);
      });

  List<SessionGridRow> _assembleGrid(
    List<SessionExercise> exercises,
    List<SetEntry> sets,
    Map<String, PreviousSessionExercise> previous,
  ) {
    final byExercise = <String, List<SetEntry>>{};
    for (final set in sets) {
      (byExercise[set.sessionExerciseId] ??= []).add(set);
    }
    return [
      for (final exercise in exercises)
        SessionGridRow(
          exercise: exercise,
          sets: (byExercise[exercise.id] ?? [])
            ..sort((a, b) => a.setNumber.compareTo(b.setNumber)),
          previous: previous[exercise.id],
        ),
    ];
  }

  /// Completed sessions, newest first (history list).
  Stream<List<WorkoutSession>> watchHistory() {
    return (_db.select(_db.workoutSessions)
          ..where((s) =>
              s.status.equalsValue(SessionStatus.completed) &
              s.deletedAt.isNull())
          ..orderBy([
            (s) => OrderingTerm(expression: s.startedAt, mode: OrderingMode.desc),
          ]))
        .watch();
  }

  /// The last finished workout for Today, with a start-time fallback for
  /// completed sessions recorded without a completion timestamp.
  Stream<WorkoutSession?> watchLastCompletedSession() {
    return (_db.select(_db.workoutSessions)
          ..where(
            (s) =>
                s.status.equalsValue(SessionStatus.completed) &
                s.deletedAt.isNull(),
          )
          ..orderBy([
            (s) => OrderingTerm.desc(ifNull(s.completedAt, s.startedAt)),
            (s) => OrderingTerm.asc(s.id),
          ])
          ..limit(1))
        .watchSingleOrNull();
  }

  static bool hasWorkoutDescription(String text) => text.trim().isNotEmpty;

  /// A text-only workout has a known save time but no measured duration.
  Future<String> logWorkout(String description) async {
    if (!hasWorkoutDescription(description)) {
      throw ArgumentError('Enter a workout description.');
    }

    final notes = description.trim();
    final now = DateTime.now();
    final id = newId();
    await _db.into(_db.workoutSessions).insert(
          WorkoutSessionsCompanion.insert(
            id: id,
            name: LineSplitter.split(notes).first.trimRight(),
            generalNotes: Value(notes),
            status: const Value(SessionStatus.completed),
            startedAt: now,
            createdAt: now,
            updatedAt: now,
          ),
        );
    return id;
  }

  /// Starts a new session from a template: copies the template's exercise rows
  /// into `session_exercises` and pre-creates `plannedSets` empty set rows.
  Future<String> startFromTemplate(String templateId) =>
      _startSnapshot(templateId, null);

  /// Starts a session with only the planned rows, in the planned order, set
  /// counts and superset groups. The template itself is never changed. Rows
  /// deleted since the plan was made are dropped.
  Future<String> startPlanned(
    String templateId,
    List<SessionPlanEntry> plan,
  ) => _startSnapshot(templateId, plan);

  Future<String> _startSnapshot(
    String templateId,
    List<SessionPlanEntry>? plan,
  ) {
    return _db.transaction(() async {
      final template = await (_db.select(_db.workoutTemplates)
            ..where((t) => t.id.equals(templateId)))
          .getSingle();
      final templateRows = await (_db.select(_db.templateExercises)
            ..where((e) => e.templateId.equals(templateId) & e.deletedAt.isNull())
            ..orderBy([(e) => OrderingTerm(expression: e.sortIndex)]))
          .get();
      final snapshots = plan == null
          ? templateRows
          : _plannedRows(templateRows, plan);
      if (plan != null && snapshots.isEmpty) {
        throw StateError('No planned exercise is still in this template.');
      }
      final unit = (await _db.select(_db.appSettingsTable).getSingle()).units;

      final now = DateTime.now();
      final sessionId = newId();
      await _db.into(_db.workoutSessions).insert(
            WorkoutSessionsCompanion.insert(
              id: sessionId,
              templateId: Value(templateId),
              name: template.name,
              generalNotes: Value(template.notes),
              status: const Value(SessionStatus.active),
              startedAt: now,
              createdAt: now,
              updatedAt: now,
            ),
          );

      for (final row in snapshots) {
        final sessionExerciseId = newId();
        await _db.into(_db.sessionExercises).insert(
              SessionExercisesCompanion.insert(
                id: sessionExerciseId,
                sessionId: sessionId,
                sourceTemplateExerciseId: Value(row.id),
                displayName: row.displayName,
                orderLabel: row.orderLabel,
                sortIndex: row.sortIndex,
                supersetGroup: Value(row.supersetGroup),
                plannedSets: Value(row.targetSets),
                repMin: Value(row.repMin),
                repMax: Value(row.repMax),
                durationMinSeconds: Value(row.durationMinSeconds),
                durationMaxSeconds: Value(row.durationMaxSeconds),
                plannedRestSeconds: Value(row.restSeconds),
                plannedNotes: Value(row.notes),
                isUnilateral: Value(row.isUnilateral),
                loadKind: Value(row.loadKind),
                uses45LbBarbell: Value(row.uses45LbBarbell),
                createdAt: now,
                updatedAt: now,
              ),
            );
        await _db.batch((batch) {
          for (var n = 1; n <= row.targetSets; n++) {
            batch.insert(
              _db.setEntries,
              SetEntriesCompanion.insert(
                id: newId(),
                sessionExerciseId: sessionExerciseId,
                setNumber: n,
                weightUnit: Value(unit),
                createdAt: now,
                updatedAt: now,
              ),
            );
          }
        });
      }
      return sessionId;
    });
  }

  /// Template rows as they will be snapshotted for one planned workout.
  List<TemplateExercise> _plannedRows(
    List<TemplateExercise> templateRows,
    List<SessionPlanEntry> plan,
  ) {
    final byId = {for (final row in templateRows) row.id: row};
    final live = [
      for (final entry in plan)
        if (entry.sets > 0 && byId.containsKey(entry.templateExerciseId)) entry,
    ];
    final order = planOrder([for (final entry in live) entry.supersetGroup]);
    return [
      for (final (index, entry) in live.indexed)
        byId[entry.templateExerciseId]!.copyWith(
          orderLabel: order[index].label,
          sortIndex: order[index].sortIndex,
          supersetGroup: Value(
            order[index].isSupersetMember ? order[index].groupKey : null,
          ),
          targetSets: entry.sets,
          restSeconds: entry.restSeconds,
        ),
    ];
  }

  /// The live row and live siblings of a live active session, or null when the
  /// row can no longer be adjusted because one of its sets is completed.
  Future<({SessionExercise exercise, List<SessionGridRow> rows})?>
  _readAdjustable(String sessionExerciseId) async {
    final exercise =
        await (_db.select(_db.sessionExercises)..where(
              (e) => e.id.equals(sessionExerciseId) & e.deletedAt.isNull(),
            ))
            .getSingleOrNull();
    if (exercise == null || !await isActiveSession(exercise.sessionId)) {
      return null;
    }
    final rows = await readGrid(exercise.sessionId);
    final row = rows.firstWhere((row) => row.exercise.id == exercise.id);
    return row.canAdjust ? (exercise: exercise, rows: rows) : null;
  }

  /// Replaces an unstarted exercise in this session's snapshot only. Its sets
  /// and place stay, and so do its rep target and rest unless the replacement
  /// brings its own; a superset always keeps its rests. It stops referring to the template row, so the
  /// replacement's numbers never appear as that row's history and the planned
  /// exercise counts as missed. Returns false when it can no longer be swapped.
  Future<bool> swapExercise(
    String sessionExerciseId, {
    required String displayName,
    required LoadKind loadKind,
    required bool isUnilateral,
    bool? uses45LbBarbell,
    int? repMin,
    int? repMax,
    int? restSeconds,
    int? holdMinSeconds,
    int? holdMaxSeconds,
  }) => _db.transaction(() async {
    final target = await _readAdjustable(sessionExerciseId);
    if (target == null) return false;
    final now = DateTime.now();
    final exercise = target.exercise;
    final timed = loadKind == LoadKind.timeOnly || holdMinSeconds != null;
    // A target measured the other way has no meaning for the replacement.
    final bringsReps = !timed && (repMin != null || repMax != null);
    final keepsReps = !timed && !exercise.isDurationBased && !bringsReps;
    final keepsHold =
        timed &&
        exercise.isDurationBased &&
        exercise.durationMinSeconds != null;
    await (_db.update(
      _db.sessionExercises,
    )..where((e) => e.id.equals(sessionExerciseId))).write(
      SessionExercisesCompanion(
        sourceTemplateExerciseId: const Value(null),
        displayName: Value(displayName),
        loadKind: Value(loadKind),
        isUnilateral: Value(isUnilateral),
        uses45LbBarbell: Value(uses45LbBarbell),
        plannedNotes: const Value(null),
        repMin: keepsReps
            ? const Value.absent()
            : Value(bringsReps ? repMin : null),
        repMax: keepsReps
            ? const Value.absent()
            : Value(bringsReps ? repMax : null),
        plannedRestSeconds: restSeconds == null || exercise.supersetGroup != null
            ? const Value.absent()
            : Value(restSeconds),
        durationMinSeconds: keepsHold
            ? const Value.absent()
            : Value(holdMinSeconds),
        durationMaxSeconds: keepsHold
            ? const Value.absent()
            : Value(holdMaxSeconds),
        updatedAt: Value(now),
      ),
    );
    // Skipped sets may hold the replaced exercise's weight. Untouched ones keep
    // their timestamp, so they never win over a set logged on another device.
    await (_db.update(_db.setEntries)..where(
          (s) =>
              s.sessionExerciseId.equals(sessionExerciseId) &
              s.status.equalsValue(SetStatus.pending).not() &
              s.deletedAt.isNull(),
        ))
        .write(
          SetEntriesCompanion(
            status: const Value(SetStatus.pending),
            weight: const Value(null),
            reps: const Value(null),
            leftReps: const Value(null),
            rightReps: const Value(null),
            rpe: const Value(null),
            partials: const Value(null),
            notes: const Value(null),
            updatedAt: Value(now),
          ),
        );
    return true;
  });

  /// Moves an unstarted exercise after the next unfinished one in this
  /// session. Returns false when nothing unfinished follows it.
  Future<bool> postponeExercise(String sessionExerciseId) =>
      _db.transaction(() async {
        final target = await _readAdjustable(sessionExerciseId);
        if (target == null) return false;
        final moved = postponedOrder(target.rows, sessionExerciseId);
        if (moved == null) return false;
        final now = DateTime.now();
        var previous = -1;
        final indexes = [
          for (final row in target.rows) row.exercise.sortIndex,
        ]..sort();
        for (final (position, exercise) in moved.order.indexed) {
          // Rows sharing a label may share an index, which would lose the move.
          previous = indexes[position] > previous
              ? indexes[position]
              : previous + 1;
          final leavesGroup =
              moved.leavesSuperset && exercise.id == sessionExerciseId;
          if (exercise.sortIndex == previous && !leavesGroup) continue;
          await (_db.update(
            _db.sessionExercises,
          )..where((e) => e.id.equals(exercise.id))).write(
            SessionExercisesCompanion(
              sortIndex: Value(previous),
              supersetGroup: leavesGroup
                  ? const Value(null)
                  : const Value.absent(),
              updatedAt: Value(now),
            ),
          );
        }
        if (moved.leavesSuperset) {
          final partners = target.rows
              .map((row) => row.exercise)
              .where((e) => e.supersetGroup == target.exercise.supersetGroup)
              .toList();
          // A pair splits up; a larger superset goes on without this one.
          for (final exercise
              in partners.length == 2 ? partners : [target.exercise]) {
            await _restoreRest(exercise, now);
          }
        }
        return true;
      });

  /// A planned pair rests only while walking to the partner. An exercise that
  /// goes on alone needs at least its template row's rest again.
  Future<void> _restoreRest(SessionExercise exercise, DateTime now) async {
    final sourceId = exercise.sourceTemplateExerciseId;
    if (sourceId == null) return;
    final source = await (_db.select(
      _db.templateExercises,
    )..where((e) => e.id.equals(sourceId))).getSingleOrNull();
    if (source == null || source.restSeconds <= exercise.plannedRestSeconds) {
      return;
    }
    await (_db.update(
      _db.sessionExercises,
    )..where((e) => e.id.equals(exercise.id))).write(
      SessionExercisesCompanion(
        plannedRestSeconds: Value(source.restSeconds),
        updatedAt: Value(now),
      ),
    );
  }

  /// Records a set, including optional RPE and lengthened partials.
  /// Marks it completed by default, bumping `completedAt`.
  Future<void> saveSet(
    String setEntryId, {
    double? weight,
    int? reps,
    int? leftReps,
    int? rightReps,
    double? rpe,
    int? partials,
    String? notes,
    SetStatus status = SetStatus.completed,
  }) async {
    final now = DateTime.now();
    await (_db.update(_db.setEntries)..where((s) => s.id.equals(setEntryId)))
        .write(
      SetEntriesCompanion(
        weight: Value(weight),
        reps: Value(reps),
        leftReps: Value(leftReps),
        rightReps: Value(rightReps),
        rpe: Value(rpe),
        partials: Value(partials),
        notes: Value(notes),
        status: Value(status),
        completedAt:
            Value(status == SetStatus.completed ? now : null),
        updatedAt: Value(now),
      ),
    );
  }

  /// Appends an extra set to an exercise (e.g. an unplanned bonus set).
  Future<String> addSet(String sessionExerciseId) async {
    final now = DateTime.now();
    final existing = await (_db.select(_db.setEntries)
          ..where((s) => s.sessionExerciseId.equals(sessionExerciseId)))
        .get();
    final nextNumber =
        existing.fold(0, (m, s) => s.setNumber > m ? s.setNumber : m) + 1;
    final id = newId();
    final unit = existing.isNotEmpty ? existing.first.weightUnit : WeightUnit.lb;
    await _db.into(_db.setEntries).insert(
          SetEntriesCompanion.insert(
            id: id,
            sessionExerciseId: sessionExerciseId,
            setNumber: nextNumber,
            weightUnit: Value(unit),
            createdAt: now,
            updatedAt: now,
          ),
        );
    return id;
  }

  /// Soft-deletes a set (tombstone) so the deletion propagates on sync.
  Future<void> deleteSet(String setEntryId) =>
      _workoutRows.removeSetEntry(setEntryId);

  Expression<bool> _liveActiveSession(String sessionId) {
    final session = _db.workoutSessions;
    return session.id.equals(sessionId) &
        session.deletedAt.isNull() &
        session.status.equalsValue(SessionStatus.active);
  }

  /// Whether a session can still accept an ending intent, even with no grid.
  Future<bool> isActiveSession(String sessionId) async =>
      await (_db.select(_db.workoutSessions)
            ..where((_) => _liveActiveSession(sessionId)))
          .getSingleOrNull() != null;

  /// Completes only a live active session; stale calls preserve history.
  Future<bool> completeSession(String sessionId) async {
    final now = DateTime.now();
    final changed = await (_db.update(_db.workoutSessions)
          ..where((_) => _liveActiveSession(sessionId)))
        .write(
      WorkoutSessionsCompanion(
        status: const Value(SessionStatus.completed),
        completedAt: Value(now),
        updatedAt: Value(now),
      ),
    );
    return changed > 0;
  }

  /// Discards only a live active workout and its recorded exercises/sets.
  Future<bool> discardSession(String sessionId) =>
      _workoutRows.deleteSession(sessionId, requiredStatus: SessionStatus.active);

  /// Deletes only a live completed workout and its recorded exercises/sets.
  Future<bool> deleteCompletedSession(String sessionId) =>
      _workoutRows.deleteSession(
        sessionId,
        requiredStatus: SessionStatus.completed,
      );

  /// Saves trimmed session notes; null or blank input clears them.
  Future<void> setSessionNotes(String sessionId, String? notes) async {
    final trimmed = notes?.trim();
    await (_db.update(_db.workoutSessions)..where((s) => s.id.equals(sessionId)))
        .write(
      WorkoutSessionsCompanion(
        generalNotes: Value(trimmed == null || trimmed.isEmpty ? null : trimmed),
        updatedAt: Value(DateTime.now()),
      ),
    );
  }
}

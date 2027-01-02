import '../../../core/database/database.dart';
import '../../../core/domain/enums.dart';
import '../../session/domain/session_grid.dart';
import '../domain/workout_plan.dart';
import 'coach_repository.dart';

/// What is still to do in a workout under way, and how fast it is going.
class WorkLeft {
  WorkLeft._(this.exercises, this._waiting, this._openingAhead, this.pace);

  /// [rows] is the live Session grid; [inputs] bring the lifter's usual pace
  /// and earlier misses of the template.
  factory WorkLeft.of(List<SessionGridRow> rows, WorkoutPlanInputs inputs) {
    final missed = {for (final e in inputs.exercises) e.id: e.missedInARow};
    final waiting = <String, List<String>>{};
    final exercises = <PlanExercise>[];
    for (final row in rows) {
      final pending = [
        for (final set in row.sets)
          if (set.status == SetStatus.pending) set.id,
      ];
      if (pending.isEmpty) continue;
      waiting[row.exercise.id] = pending;
      exercises.add(
        plannedSessionExercise(
          row.exercise,
          pending.length,
          setsDone: _done(row).length,
          missedInARow: missed[row.exercise.sourceTemplateExerciseId] ?? 0,
        ).source,
      );
    }
    final today = paceSoFar(rows);
    return WorkLeft._(
      exercises,
      waiting,
      // The main lift counts as still to come until it has its first two sets.
      rows.isNotEmpty &&
          _done(rows.first).length < planMinimumSets &&
          waiting.containsKey(rows.first.exercise.id),
      paceToday(inputs.pace, actual: today.actual, estimate: today.estimate),
    );
  }

  /// Exercises with sets waiting, by Session exercise ID, in workout order.
  final List<PlanExercise> exercises;

  /// The waiting Set entries of each, in order.
  final Map<String, List<String>> _waiting;
  final bool _openingAhead;
  final double pace;

  late final Duration estimate = fit(null).estimate;

  /// Whether leaving something out could still help.
  bool get canShorten =>
      exercises.length > 1 ||
      exercises.any((e) => e.sets > (e.setsDone > 0 ? 1 : planMinimumSets));

  /// The warm-up is over, so the time model starts without one.
  WorkoutPlan fit(Duration? available) => planWorkout(
    exercises,
    available: available,
    pace: pace,
    setup: Duration.zero,
    underWay: true,
    openingAhead: _openingAhead,
  );

  /// The last waiting sets of each exercise that [plan] has no time for.
  Set<String> setsToRemove(WorkoutPlan plan) {
    final kept = {for (final e in plan.included) e.source.id: e.sets};
    return {
      for (final MapEntry(key: id, value: sets) in _waiting.entries)
        ...sets.skip(kept[id] ?? 0),
    };
  }
}

/// Today's time from the first completed set to the latest one, against the
/// estimate for the work in between. The warm-up is not part of it, so a long
/// one says nothing about pace.
({Duration actual, Duration estimate}) paceSoFar(List<SessionGridRow> rows) {
  final done = [
    for (final row in rows)
      if (_done(row).isNotEmpty) row,
  ];
  if (done.isEmpty) return (actual: Duration.zero, estimate: Duration.zero);
  final times = [
    for (final row in done)
      for (final set in _done(row)) (at: set.completedAt!, row: row),
  ]..sort((a, b) => a.at.compareTo(b.at));
  Duration time(Iterable<PlannedExercise> work) =>
      estimateWorkout([...work], setup: Duration.zero);
  return (
    actual: times.last.at.difference(times.first.at),
    estimate:
        time([
          for (final row in done)
            plannedSessionExercise(row.exercise, _done(row).length),
        ]) -
        time([plannedSessionExercise(times.first.row.exercise, 1)]),
  );
}

List<SetEntry> _done(SessionGridRow row) => [
  for (final set in row.sets)
    if (set.status == SetStatus.completed && set.completedAt != null) set,
];

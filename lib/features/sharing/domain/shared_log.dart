import '../../../core/database/database.dart';
import '../../../core/domain/enums.dart';
import '../../../core/seed/starter_catalog.dart';

/// Workouts from before the coach made suggestions are the only fair test of
/// it, because people tend to accept a suggestion they are given.
final DateTime coachArrival = DateTime.utc(2027);

/// The most the server accepts. The newest workouts and sets are kept.
const int maxSharedWorkouts = 3000;
const int maxSharedExercises = 60;
const int maxSharedSets = 60;
const int maxSharedSetsInAll = 100000;

/// Local profile rows a shared log is made from. Rows that must not count may
/// be present: [buildSharedLog] leaves them out.
class SharedLogRows {
  const SharedLogRows({
    required this.workouts,
    required this.exercises,
    required this.sets,
    this.catalog = const [],
  });

  final List<WorkoutSession> workouts;
  final List<SessionExercise> exercises;
  final List<SetEntry> sets;
  final List<Exercise> catalog;

  /// Whether this profile knows at least as many finished workouts as are
  /// shared, counting deleted ones. A device that knows fewer has only part of
  /// the history and must not replace the shared log.
  bool covers(int sharedWorkouts) =>
      workouts.where((w) => w.status == SessionStatus.completed).length >=
      sharedWorkouts;
}

/// Builds version 1 of the shared log, oldest workout first.
///
/// Every value is written out by name below, so a new column is never shared
/// by accident. Never sent: notes, pain, partial reps, dates, ids, order
/// labels, and any name that is not in the starter catalog.
Map<String, dynamic> buildSharedLog(SharedLogRows rows) {
  final exercises = <String, List<SessionExercise>>{};
  for (final e in rows.exercises) {
    if (e.deletedAt == null) (exercises[e.sessionId] ??= []).add(e);
  }
  final sets = <String, List<SetEntry>>{};
  for (final s in rows.sets) {
    if (s.deletedAt == null &&
        s.status == SetStatus.completed &&
        s.completedAt != null) {
      (sets[s.sessionExerciseId] ??= []).add(s);
    }
  }
  for (final list in exercises.values) {
    list.sort((a, b) => a.sortIndex.compareTo(b.sortIndex));
    if (list.length > maxSharedExercises) {
      list.removeRange(maxSharedExercises, list.length);
    }
  }
  for (final list in sets.values) {
    list.sort((a, b) {
      final byNumber = a.setNumber.compareTo(b.setNumber);
      return byNumber != 0
          ? byNumber
          : a.completedAt!.compareTo(b.completedAt!);
    });
    if (list.length > maxSharedSets) {
      list.removeRange(0, list.length - maxSharedSets);
    }
  }

  final newestFirst =
      rows.workouts
          .where(
            (w) => w.deletedAt == null && w.status == SessionStatus.completed,
          )
          .toList()
        ..sort((a, b) {
          final byStart = b.startedAt.compareTo(a.startedAt);
          return byStart != 0 ? byStart : b.id.compareTo(a.id);
        });
  final kept = <WorkoutSession>[];
  var setCount = 0;
  for (final workout in newestFirst.take(maxSharedWorkouts)) {
    for (final e in exercises[workout.id] ?? const <SessionExercise>[]) {
      setCount += sets[e.id]?.length ?? 0;
    }
    if (setCount > maxSharedSetsInAll) break;
    kept.add(workout);
  }

  final names = _SharedNames(rows.catalog);
  final workouts = <Map<String, dynamic>>[];
  for (final workout in kept.reversed) {
    final groups = <String, int>{};
    workouts.add({
      'day': _daysBetween(kept.last.startedAt, workout.startedAt),
      'minutes': _minutes(workout),
      'beforeCoach': workout.startedAt.isBefore(coachArrival),
      'exercises': [
        for (final e in exercises[workout.id] ?? const <SessionExercise>[])
          _exercise(
            e,
            names.of(e.displayName),
            superset: _groupNumber(groups, e.supersetGroup),
            sets: [
              for (final s in sets[e.id] ?? const <SetEntry>[])
                _set(s, workout.startedAt),
            ],
          ),
      ],
    });
  }
  return {'version': 1, 'workouts': workouts};
}

Map<String, dynamic> _exercise(
  SessionExercise e,
  ({String name, ExerciseCategory? category}) shared, {
  required int? superset,
  required List<Map<String, dynamic>> sets,
}) => {
  'name': shared.name,
  'category': shared.category?.name,
  'loadKind': e.loadKind.name,
  'unilateral': e.isUnilateral,
  'plannedSets': e.plannedSets.clamp(0, _maxCount),
  'repMin': _count(e.repMin),
  'repMax': _count(e.repMax),
  'holdMin': _count(e.durationMinSeconds),
  'holdMax': _count(e.durationMaxSeconds),
  'rest': e.plannedRestSeconds.clamp(0, _maxCount),
  'superset': superset,
  'sets': sets,
};

Map<String, dynamic> _set(SetEntry s, DateTime workoutStart) => {
  'n': s.setNumber.clamp(1, 1000),
  'w': _within(s.weight, -10000, 10000),
  'unit': s.weightUnit.name,
  'r': _count(s.reps),
  'left': _count(s.leftReps),
  'right': _count(s.rightReps),
  'rpe': _within(s.rpe, 0, 10),
  'at': _within(s.completedAt!.difference(workoutStart).inSeconds, 0, 86400),
};

const int _maxCount = 100000;

/// Null for a value the server would refuse, which would lose the whole log.
/// The comparison also rejects NaN.
T? _within<T extends num>(T? value, num min, num max) =>
    value != null && value >= min && value <= max ? value : null;

int? _count(int? value) => _within(value, 0, _maxCount);

int? _minutes(WorkoutSession workout) {
  final end = workout.completedAt;
  if (end == null || !end.isAfter(workout.startedAt)) return null;
  final seconds = end.difference(workout.startedAt).inSeconds;
  return _within((seconds / 60).round(), 0, 1440);
}

/// Calendar days on this device, unaffected by daylight saving.
int _daysBetween(DateTime first, DateTime later) {
  DateTime day(DateTime at) {
    final local = at.toLocal();
    return DateTime.utc(local.year, local.month, local.day);
  }

  return day(later).difference(day(first)).inDays;
}

int? _groupNumber(Map<String, int> groups, String? group) {
  final text = group?.trim() ?? '';
  if (text.isEmpty) return null;
  return groups.putIfAbsent(text, () => groups.length + 1);
}

String _nameKey(String name) => name.trim().toLowerCase();

final Map<String, ({String name, ExerciseCategory category})> _starterByKey = {
  for (final starter in starterExercises) _nameKey(starter.name): starter,
};

/// Starter names pass; every other name becomes a number.
class _SharedNames {
  _SharedNames(List<Exercise> catalog) {
    for (final exercise in catalog) {
      if (exercise.deletedAt != null) continue;
      _categories.putIfAbsent(_nameKey(exercise.name), () => exercise.category);
    }
  }

  final _categories = <String, ExerciseCategory>{};
  final _custom = <String, int>{};

  ({String name, ExerciseCategory? category}) of(String displayName) {
    final key = _nameKey(displayName);
    final starter = _starterByKey[key];
    return (
      name:
          starter?.name ??
          'Custom ${_custom.putIfAbsent(key, () => _custom.length + 1)}',
      category: _categories[key] ?? starter?.category,
    );
  }
}

import 'dart:math' as math;

import '../../../core/domain/enums.dart';
import '../../session/data/completed_set_entry_lookup.dart';
import '../../session/domain/session_grid.dart';
import '../../../core/database/database.dart';
import '../domain/coach_models.dart';

/// Whether the coach may propose numbers for [set]: it is not performed, holds
/// no recorded input, and counts reps. Holds keep their own seconds prefill.
bool acceptsSuggestion(SessionGridRow row, SetEntry set) =>
    !row.isDurationBased &&
    set.status != SetStatus.completed &&
    set.weight == null &&
    set.reps == null &&
    set.leftReps == null &&
    set.rightReps == null;

/// What the coach knows just before [set], in the unit that set is entered in.
///
/// [entries] are the exercise's eligible completed Set entries. Like the
/// Session grid's previous references, only workouts finished before
/// [startedAt] count. Sets measured differently from today's exercise (seconds,
/// or a machine setting against a real weight) are left out.
NextSetQuery nextSetQuery({
  required SessionGridRow row,
  required SetEntry set,
  required List<CompletedSetEntry> entries,
  required DateTime startedAt,
  required DateTime now,
}) {
  final exercise = row.exercise;
  final unit = set.weightUnit;
  final history = _earlierDays(
    entries.where(
      (item) =>
          item.workout.id != exercise.sessionId &&
          _sameMeasure(item.exercise.loadKind, exercise.loadKind),
    ),
    startedAt,
    unit,
  );
  final today = _performed([
    for (final entry in row.sets)
      if (entry.id != set.id &&
          entry.status == SetStatus.completed &&
          entry.completedAt != null &&
          entry.deletedAt == null)
        (exercise: exercise, entry: entry),
  ], unit);

  // One blank weight among weighted sets is a missing number, not an unloaded
  // set, so it cannot guide a weight.
  final weighted = [
    ...today,
    for (final day in history) ...day.sets,
  ].any((set) => set.weight != null);
  List<CoachSet> comparable(List<CoachSet> sets) =>
      weighted ? [...sets.where((set) => set.weight != null)] : sets;

  final mixedUnits = history.any((day) => day.converted);
  return NextSetQuery(
    history: [
      for (final day in history)
        if (comparable(day.sets) case final sets when sets.isNotEmpty)
          CoachExerciseDay(date: day.date, sets: sets),
    ],
    today: comparable(today),
    date: now,
    repMin: exercise.repMin,
    repMax: exercise.repMax,
    // Converted history lands between plates, so its gaps say nothing about
    // which steps exist in today's unit.
    weightStep:
        weighted && mixedUnits && exercise.loadKind != LoadKind.machineSetting
        ? (unit == WeightUnit.lb ? 5 : 2.5)
        : null,
    assisted: exercise.loadKind == LoadKind.assistedBodyweight,
  );
}

/// Every exercise's earlier days, for learning this lifter's habits. Exercises
/// are split by name and by how they are measured, as in [nextSetQuery].
List<List<CoachExerciseDay>> habitHistories({
  required Iterable<CompletedSetEntry> entries,
  required DateTime startedAt,
  required WeightUnit unit,
}) {
  final exercises = <(String, LoadKind?), List<CompletedSetEntry>>{};
  for (final item in entries) {
    final kind = item.exercise.loadKind;
    final key = (
      item.exercise.displayName.toLowerCase(),
      kind.tracksWeight ? kind : null,
    );
    (exercises[key] ??= []).add(item);
  }
  return [
    for (final exercise in exercises.values)
      [
        for (final day in _earlierDays(exercise, startedAt, unit))
          if (day.sets.isNotEmpty)
            CoachExerciseDay(date: day.date, sets: day.sets),
      ],
  ];
}

typedef _EarlierDay = ({DateTime date, List<CoachSet> sets, bool converted});

/// Rep-counting sets of one exercise from workouts finished before
/// [startedAt], oldest workout first.
List<_EarlierDay> _earlierDays(
  Iterable<CompletedSetEntry> entries,
  DateTime startedAt,
  WeightUnit unit,
) {
  final days = <String, List<CompletedSetEntry>>{};
  for (final item in entries) {
    final completedAt = item.workout.completedAt;
    if (completedAt == null ||
        completedAt.isAfter(startedAt) ||
        item.exercise.isDurationBased) {
      continue;
    }
    (days[item.workout.id] ??= []).add(item);
  }
  final earlier = days.values.toList()
    ..sort(
      (a, b) => a.first.workout.startedAt.compareTo(b.first.workout.startedAt),
    );
  return [
    for (final day in earlier)
      (
        date: day.first.workout.startedAt,
        sets: _performed([
          for (final item in day) (exercise: item.exercise, entry: item.entry),
        ], unit),
        converted: day.any((item) => item.entry.weightUnit != unit),
      ),
  ];
}

/// Numbers compare only within one meaning: load, assistance or pin setting.
/// Unloaded kinds compare with each other.
bool _sameMeasure(LoadKind a, LoadKind b) =>
    a == b || (!a.tracksWeight && !b.tracksWeight);

typedef _Performed = ({SessionExercise exercise, SetEntry entry});

List<CoachSet> _performed(List<_Performed> items, WeightUnit unit) {
  final ordered = [...items]
    ..sort((a, b) {
      final time = a.entry.completedAt!.compareTo(b.entry.completedAt!);
      if (time != 0) return time;
      final exercise = a.exercise.sortIndex.compareTo(b.exercise.sortIndex);
      return exercise != 0
          ? exercise
          : a.entry.setNumber.compareTo(b.entry.setNumber);
    });
  return [
    for (final item in ordered)
      if (_reps(item) case final reps? when reps > 0)
        CoachSet(weight: _weight(item, unit), reps: reps, rpe: item.entry.rpe),
  ];
}

/// The weaker side of a left/right set.
int? _reps(_Performed item) {
  final (:exercise, :entry) = item;
  if (!exercise.isUnilateral) return entry.reps;
  final sides = [?entry.leftReps, ?entry.rightReps];
  return sides.isEmpty ? entry.reps : sides.reduce(math.min);
}

double? _weight(_Performed item, WeightUnit unit) {
  final weight = item.entry.weight;
  if (weight == null || !item.exercise.loadKind.tracksWeight) return null;
  return weightInUnit(
    weight,
    from: item.entry.weightUnit,
    to: unit,
    loadKind: item.exercise.loadKind,
  );
}

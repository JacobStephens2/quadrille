import 'package:flutter/foundation.dart';

import '../../../core/database/database.dart';
import '../../../core/domain/enums.dart';
import '../../../core/domain/rep_target.dart';
import 'previous_session_exercise.dart';

const _kilogramsPerPound = 0.45359237;

/// A recorded weight expressed in [to]. Machine settings carry no unit.
double weightInUnit(
  double weight, {
  required WeightUnit from,
  required WeightUnit to,
  required LoadKind loadKind,
}) {
  if (from == to || loadKind == LoadKind.machineSetting) return weight;
  final converted = from == WeightUnit.lb
      ? weight * _kilogramsPerPound
      : weight / _kilogramsPerPound;
  return double.parse(converted.toStringAsFixed(2));
}

extension SessionExerciseMeasure on SessionExercise {
  /// Whether its sets record seconds rather than reps.
  bool get isDurationBased =>
      loadKind == LoadKind.timeOnly ||
      (durationMinSeconds != null && repMin == null);
}

/// One exercise row in a Session grid: the snapshot plus its ordered
/// set entries, with an optional reference to the last completed exercise.
@immutable
class SessionGridRow {
  const SessionGridRow({
    required this.exercise,
    required this.sets,
    this.previous,
  });

  final SessionExercise exercise;
  final List<SetEntry> sets;
  final PreviousSessionExercise? previous;

  List<SetEntry> get previousSets => previous?.sets ?? const [];

  /// Plate load for the historical first working set, in its recorded unit.
  ({double perSide, double barWeight, WeightUnit unit})?
  get previousFirstSetBarbellLoad {
    final historical = previous?.exercise;
    if (exercise.uses45LbBarbell != true ||
        !exercise.loadKind.supports45LbBarbell ||
        historical == null ||
        !historical.loadKind.supports45LbBarbell) {
      return null;
    }
    final sourceId = exercise.sourceTemplateExerciseId;
    final sameRow =
        sourceId != null && sourceId == historical.sourceTemplateExerciseId;
    if (!(historical.uses45LbBarbell ?? sameRow)) return null;

    final first = previousSets.where((set) => set.setNumber == 1).firstOrNull;
    final total = first?.weight;
    if (first == null || total == null || !total.isFinite) return null;
    const barPounds = 45.0;
    final barWeight = first.weightUnit == WeightUnit.lb
        ? barPounds
        : barPounds * _kilogramsPerPound;
    if (total < barWeight) return null;
    return (
      perSide: (total - barWeight) / 2,
      barWeight: barWeight,
      unit: first.weightUnit,
    );
  }

  bool get isDurationBased => exercise.isDurationBased;

  /// Preserve entered seconds; otherwise carry forward the latest completed
  /// earlier hold, falling back to the planned duration.
  int? prefillSecondsFor(SetEntry set) {
    if (set.reps != null) return set.reps;
    final earlier =
        sets
            .where(
              (s) =>
                  s.setNumber < set.setNumber &&
                  s.status == SetStatus.completed &&
                  s.deletedAt == null &&
                  s.reps != null,
            )
            .toList()
          ..sort((a, b) => a.setNumber.compareTo(b.setNumber));
    return earlier.lastOrNull?.reps ?? exercise.durationMinSeconds;
  }

  /// Existing input wins, then the latest earlier current set, then the same
  /// historical set number (or its last completed working set).
  double? prefillWeightFor(SetEntry set) {
    if (set.weight != null) return set.weight;
    final earlier =
        sets
            .where(
              (s) =>
                  s.setNumber < set.setNumber &&
                  s.weight != null &&
                  s.deletedAt == null,
            )
            .toList()
          ..sort((a, b) => a.setNumber.compareTo(b.setNumber));
    final reference =
        earlier.lastOrNull ??
        previousSets.where((s) => s.setNumber == set.setNumber).firstOrNull ??
        previousSets.lastOrNull;
    final weight = reference?.weight;
    if (weight == null || reference == null) return null;
    return weightInUnit(
      weight,
      from: reference.weightUnit,
      to: set.weightUnit,
      loadKind: exercise.loadKind,
    );
  }

  /// Every planned working set from the historical snapshot must reach the
  /// current rep ceiling. Bonus sets cannot replace missing planned sets.
  bool get isReadyToProgress {
    final maximum = exercise.repMax;
    final planned = previous?.exercise.plannedSets ?? 0;
    if (maximum == null || planned <= 0) return false;
    for (var number = 1; number <= planned; number++) {
      final set = previousSets
          .where((set) => set.setNumber == number)
          .firstOrNull;
      if (set == null ||
          set.deletedAt != null ||
          set.status != SetStatus.completed ||
          set.completedAt == null) {
        return false;
      }
      if (exercise.isUnilateral) {
        if ((set.leftReps ?? 0) < maximum || (set.rightReps ?? 0) < maximum) {
          return false;
        }
      } else if ((set.reps ?? 0) < maximum) {
        return false;
      }
    }
    return true;
  }

  RepTarget get target => RepTarget(
    repMin: exercise.repMin,
    repMax: exercise.repMax,
    durationMin: exercise.durationMinSeconds == null
        ? null
        : Duration(seconds: exercise.durationMinSeconds!),
    durationMax: exercise.durationMaxSeconds == null
        ? null
        : Duration(seconds: exercise.durationMaxSeconds!),
  );

  Duration get rest => Duration(seconds: exercise.plannedRestSeconds);

  /// Rest starts at the latest live completed set, regardless of set number.
  DateTime? get lastCompletedAt {
    DateTime? latest;
    for (final set in sets) {
      final completedAt = set.completedAt;
      if (set.status != SetStatus.completed ||
          set.deletedAt != null ||
          completedAt == null) {
        continue;
      }
      if (latest == null || completedAt.isAfter(latest)) latest = completedAt;
    }
    return latest;
  }

  /// Whether it can still be swapped or moved: no set of it is completed.
  bool get canAdjust => sets.every((s) => s.status != SetStatus.completed);

  /// Whether a set of it is still waiting to be done.
  bool get hasPendingSets => sets.any((s) => s.status == SetStatus.pending);

  /// Sets logged (completed) out of the total rows present.
  int get completedCount => sets.where((s) => s.completedAt != null).length;
  int get totalCount => sets.length;
  bool get isDone => totalCount > 0 && completedCount == totalCount;
}

/// Exercises in order after moving one behind the next unfinished exercise, or
/// null when nothing unfinished follows. Within a superset it moves behind its
/// partner; past the superset it goes behind the whole next block, leaving its
/// own superset.
({List<SessionExercise> order, bool leavesSuperset})? postponedOrder(
  List<SessionGridRow> rows,
  String sessionExerciseId,
) {
  final from = rows.indexWhere((row) => row.exercise.id == sessionExerciseId);
  if (from < 0) return null;
  var to = rows.indexWhere((row) => row.hasPendingSets, from + 1);
  if (to < 0) return null;
  final group = rows[from].exercise.supersetGroup;
  final nextGroup = rows[to].exercise.supersetGroup;
  final leavesSuperset = group != null && nextGroup != group;
  if (nextGroup != null && nextGroup != group) {
    while (to + 1 < rows.length &&
        rows[to + 1].exercise.supersetGroup == nextGroup) {
      to++;
    }
  }
  final order = [for (final row in rows) row.exercise];
  order.insert(to, order.removeAt(from));
  return (order: order, leavesSuperset: leavesSuperset);
}

/// The skipped Set count once a non-empty Session grid is fully resolved.
/// Returns null if the grid contains no Sets or any Set is unresolved.
int? sessionSkippedCountIfResolved(List<SessionGridRow> rows) {
  var hasSets = false;
  var skipped = 0;
  for (final set in rows.expand((row) => row.sets)) {
    hasSets = true;
    if (set.status == SetStatus.skipped) {
      skipped++;
    } else if (set.status != SetStatus.completed) {
      return null;
    }
  }
  return hasSets ? skipped : null;
}

/// The exercise and pending cell recommended after a logged set.
@immutable
class SessionSetRecommendation {
  const SessionSetRecommendation({required this.exercise, required this.set});

  final SessionExercise exercise;
  final SetEntry set;

  String get label =>
      '${exercise.orderLabel} · ${exercise.displayName} (Set ${set.setNumber})';
}

int _compareRoundPosition(
  SessionSetRecommendation a,
  SessionSetRecommendation b,
) {
  final round = a.set.setNumber.compareTo(b.set.setNumber);
  return round != 0
      ? round
      : a.exercise.sortIndex.compareTo(b.exercise.sortIndex);
}

/// Resolves the next pending cell after [after], or the most recently completed
/// cell on resume. Supersets rotate within a round before advancing rounds;
/// straight sets stay on their exercise. Exhausted blocks advance in sheet order.
SessionSetRecommendation? nextPendingSessionSet(
  List<SessionGridRow> rows, {
  SetEntry? after,
}) {
  final ordered = rows.where((row) => row.exercise.deletedAt == null).toList()
    ..sort((a, b) => a.exercise.sortIndex.compareTo(b.exercise.sortIndex));
  final completed =
      [
        for (final row in ordered)
          for (final set in row.sets)
            if (set.status == SetStatus.completed &&
                set.completedAt != null &&
                set.deletedAt == null)
              SessionSetRecommendation(exercise: row.exercise, set: set),
      ]..sort((a, b) {
        final time = a.set.completedAt!.compareTo(b.set.completedAt!);
        if (time != 0) return time;
        // Tied timestamps cannot recover action order on resume. Start from
        // the earlier round so pending holes are not bypassed. The live
        // session passes its exact last logged set as [after].
        return _compareRoundPosition(b, a);
      });
  final anchor = after ?? completed.lastOrNull?.set;
  final pending =
      <SessionSetRecommendation>[
        for (final row in ordered)
          for (final set in row.sets)
            if (set.status == SetStatus.pending &&
                set.completedAt == null &&
                set.deletedAt == null &&
                set.id != anchor?.id)
              SessionSetRecommendation(exercise: row.exercise, set: set),
      ]..sort((a, b) {
        final exercise = a.exercise.sortIndex.compareTo(b.exercise.sortIndex);
        return exercise != 0
            ? exercise
            : a.set.setNumber.compareTo(b.set.setNumber);
      });
  if (anchor == null) return pending.firstOrNull;
  final current = ordered
      .where((row) => row.exercise.id == anchor.sessionExerciseId)
      .firstOrNull;
  if (current == null) return pending.firstOrNull;

  final group = current.exercise.supersetGroup;
  final block = ordered
      .where(
        (row) => group == null
            ? row.exercise.id == current.exercise.id
            : row.exercise.supersetGroup == group,
      )
      .toList();
  final blockIds = block.map((row) => row.exercise.id).toSet();
  final inBlock =
      pending.where((next) => blockIds.contains(next.exercise.id)).toList()
        ..sort(_compareRoundPosition);
  if (inBlock.isNotEmpty) {
    if (group == null) return inBlock.first;
    final thisRound = inBlock.where(
      (next) => next.set.setNumber == anchor.setNumber,
    );
    return thisRound
            .where(
              (next) => next.exercise.sortIndex > current.exercise.sortIndex,
            )
            .firstOrNull ??
        thisRound.firstOrNull ??
        inBlock
            .where((next) => next.set.setNumber > anchor.setNumber)
            .firstOrNull ??
        inBlock.first;
  }
  return pending
      .where((next) => next.exercise.sortIndex > block.last.exercise.sortIndex)
      .firstOrNull;
}

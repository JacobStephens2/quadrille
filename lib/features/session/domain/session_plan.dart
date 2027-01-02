import 'package:flutter/foundation.dart';

import '../../../core/domain/exercise_order.dart';

/// One template row chosen for today's workout. A Workout plan passed to
/// Session starting lists these in the order they will be done; rows it omits
/// are left out of the session, never out of the template.
@immutable
class SessionPlanEntry {
  const SessionPlanEntry({
    required this.templateExerciseId,
    required this.sets,
    this.supersetGroup,
    this.restSeconds,
  });

  final String templateExerciseId;
  final int sets;

  /// Rows sharing a non-null group are done as a superset.
  final String? supersetGroup;

  /// Null keeps the template row's rest.
  final int? restSeconds;
}

/// Fresh sheet labels (`1`, `2A`, `2B`, ...) for exercises in planned order.
/// A group's members share the number of its first member; a group of one is a
/// plain row.
List<ExerciseOrder> planOrder(List<String?> supersetGroups) {
  final sizes = <String, int>{};
  for (final group in supersetGroups.nonNulls) {
    sizes[group] = (sizes[group] ?? 0) + 1;
  }
  final numbers = <String, int>{};
  final members = <String, int>{};
  var next = 1;
  return [
    for (final group in supersetGroups)
      if (group == null || sizes[group] == 1)
        ExerciseOrder(groupNumber: next++)
      else
        ExerciseOrder(
          groupNumber: numbers.putIfAbsent(group, () => next++),
          variant: String.fromCharCode(
            64 + (members[group] = (members[group] ?? 0) + 1),
          ),
        ),
  ];
}

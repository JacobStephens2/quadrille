import 'dart:math' as math;

import '../../session/domain/session_plan.dart';
import 'workout_plan.dart';

/// A plan's rows for Session starting, in the order to do them.
List<SessionPlanEntry> sessionPlanEntries(WorkoutPlan plan) {
  final rests = _pairRests(plan.included);
  return [
    for (final exercise in plan.included)
      SessionPlanEntry(
        templateExerciseId: exercise.source.id,
        sets: exercise.sets,
        supersetGroup: _groupOf(exercise.supersetGroup),
        restSeconds: rests[exercise.source.id],
      ),
  ];
}

/// Sheet labels (`1`, `2A`, ...) for the plan's rows.
List<String> planLabels(WorkoutPlan plan) => [
  for (final order in planOrder([
    for (final exercise in plan.included) _groupOf(exercise.supersetGroup),
  ]))
    order.label,
];

String? _groupOf(String? group) =>
    group == null || group.trim().isEmpty ? null : group;

/// Rest times that make a new pair save the time it was planned to save: walk
/// straight to the partner, then rest only for what its set did not cover.
/// With the template's rests the timer would hold the lifter twice a round.
/// A pair whose set counts differ by more than one keeps its rests, because
/// the longer exercise goes on alone.
Map<String, int> _pairRests(List<PlannedExercise> included) {
  final pairs = <String, List<PlannedExercise>>{};
  for (final exercise in included) {
    final group = _groupOf(exercise.supersetGroup);
    if (group != null && _groupOf(exercise.source.supersetGroup) == null) {
      (pairs[group] ??= []).add(exercise);
    }
  }
  final rests = <String, int>{};
  for (final pair in pairs.values) {
    if (pair.length != 2) continue;
    final [first, second] = pair;
    if ((first.sets - second.sets).abs() > 1) continue;
    final walk = planPartnerWalkSeconds.round();
    int left(PlannedExercise resting, PlannedExercise working) =>
        resting.source.restSeconds - _setSeconds(working.source) - 2 * walk;
    rests[first.source.id] = math.min(walk, first.source.restSeconds);
    rests[second.source.id] = [
      walk,
      left(first, second),
      left(second, first),
    ].reduce(math.max);
  }
  return rests;
}

/// One set as the planner counts it, without rest.
int _setSeconds(PlanExercise exercise) => estimateWorkout([
  PlannedExercise(source: exercise, sets: 1),
], setup: Duration.zero).inSeconds;

/// What happened to a planned exercise, in plain words, or null when nothing
/// did. [plan] supplies the names of partners.
String? planReasonText(PlannedExercise exercise, WorkoutPlan plan) {
  final names = {
    for (final e in [...plan.included, ...plan.leftOut])
      e.source.id: e.source.name,
  };
  final parts = [
    for (final code in exercise.reason.split('+')) ?_reasonPart(code, names),
  ];
  if (parts.isEmpty) return null;
  final text = parts.join(', ');
  return '${text[0].toUpperCase()}${text.substring(1)}';
}

String? _reasonPart(String code, Map<String, String> names) {
  final colon = code.indexOf(':');
  final kind = colon < 0 ? code : code.substring(0, colon);
  final value = colon < 0 ? '' : code.substring(colon + 1);
  final partner = names[value] ?? 'its partner';
  return switch (kind) {
    'missed' => 'moved up, missed the last $value times',
    'with' => 'moved up with $partner',
    'paired' => 'paired with $partner to save rest',
    'sets' => _setsPart(value),
    'no_time' => 'no time for it today',
    'partner_no_time' => 'left out with $partner',
    _ => null,
  };
}

String? _setsPart(String value) {
  final counts = value.split('>');
  if (counts.length != 2) return null;
  return '${counts[1]} ${counts[1] == '1' ? 'set' : 'sets'} instead of ${counts[0]}';
}

/// Whether starting [plan] would differ from starting the whole template.
bool changesTemplate(WorkoutPlan plan) =>
    plan.leftOut.isNotEmpty ||
    plan.included.any((exercise) => exercise.change != PlanChange.asPlanned);

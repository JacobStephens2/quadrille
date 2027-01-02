import 'package:flutter_test/flutter_test.dart';
import 'package:quadrille/features/coach/domain/coach_models.dart';
import 'package:quadrille/features/coach/domain/set_choice.dart';
import 'package:quadrille/features/coach/domain/today_plan.dart';
import 'package:quadrille/features/coach/domain/workout_plan.dart';

PlanExercise exercise(String id, {int rest = 120, int sets = 3}) =>
    PlanExercise(
      id: id,
      name: 'Name $id',
      orderLabel: '1',
      sets: sets,
      restSeconds: rest,
      repMin: 10,
      repMax: 10,
    );

WorkoutPlan plan(
  List<PlannedExercise> included, [
  List<PlannedExercise> leftOut = const [],
]) => WorkoutPlan(
  included: included,
  leftOut: leftOut,
  estimate: const Duration(minutes: 30),
);

NextSetQuery history(
  List<int> reps, {
  int? repMax = 8,
  int daysAgo = 3,
  bool assisted = false,
  List<int> today = const [],
}) => NextSetQuery(
  date: DateTime(2026, 3, 31),
  repMin: 6,
  today: [for (final r in today) CoachSet(weight: 100, reps: r)],
  repMax: repMax,
  assisted: assisted,
  history: [
    CoachExerciseDay(
      date: DateTime(2026, 3, 31).subtract(Duration(days: daysAgo)),
      sets: [for (final r in reps) CoachSet(weight: 100, reps: r)],
    ),
  ],
);

void main() {
  test('a new pair walks to its partner, then rests what is left', () {
    final entries = sessionPlanEntries(
      plan([
        PlannedExercise(source: exercise('a'), sets: 3, supersetGroup: 'c'),
        PlannedExercise(source: exercise('b'), sets: 3, supersetGroup: 'c'),
        PlannedExercise(source: exercise('d'), sets: 3),
      ]),
    );
    // One set is 50 s of work, plus two 10 s walks: 120 - 70 is left.
    expect([for (final e in entries) e.restSeconds], [10, 50, null]);
  });

  test('uneven pairs and template supersets keep their rests', () {
    final uneven = sessionPlanEntries(
      plan([
        PlannedExercise(source: exercise('a'), sets: 4, supersetGroup: 'c'),
        PlannedExercise(source: exercise('b'), sets: 2, supersetGroup: 'c'),
      ]),
    );
    expect(uneven.map((e) => e.restSeconds), everyElement(isNull));
    const own = PlanExercise(
      id: 'a',
      name: 'A',
      orderLabel: '1A',
      sets: 3,
      restSeconds: 60,
      supersetGroup: '1',
    );
    final template = sessionPlanEntries(
      plan([const PlannedExercise(source: own, sets: 3, supersetGroup: '1')]),
    );
    expect(template.single.restSeconds, isNull);
  });

  test('plan reasons read as plain sentences', () {
    final out = PlannedExercise(
      source: exercise('b'),
      sets: 0,
      change: PlanChange.leftOut,
      reason: 'no_time',
    );
    PlannedExercise because(String reason) =>
        PlannedExercise(source: exercise('a'), sets: 2, reason: reason);
    final all = plan([because('')], [out]);
    String? text(String reason) => planReasonText(because(reason), all);

    expect(text(''), isNull);
    expect(text('unknown:1'), isNull);
    expect(
      text('missed:3+sets:4>2'),
      'Moved up, missed the last 3 times, 2 sets instead of 4',
    );
    expect(text('paired:b'), 'Paired with Name b to save rest');
    expect(text('with:b'), 'Moved up with Name b');
    expect(text('sets:2>1'), '1 set instead of 2');
    expect(planReasonText(out, all), 'No time for it today');
  });

  test('every plan the planner makes has readable reasons and labels', () {
    final template = [
      for (final (index, category) in [
        'push',
        'legs',
        'pull',
        'core',
        'arms',
      ].indexed)
        PlanExercise(
          id: '$index',
          name: 'E$index',
          orderLabel: '${index + 1}',
          sets: 4,
          restSeconds: 120,
          repMin: 8,
          repMax: 12,
          category: category,
          missedInARow: index == 4 ? 2 : 0,
        ),
    ];
    for (var minutes = 10; minutes <= 90; minutes += 5) {
      final result = planWorkout(
        template,
        available: Duration(minutes: minutes),
      );
      expect(planLabels(result), hasLength(result.included.length));
      for (final e in [...result.included, ...result.leftOut]) {
        expect(
          planReasonText(e, result) == null,
          e.change == PlanChange.asPlanned,
          reason: '$minutes min: ${e.reason}',
        );
      }
    }
    expect(changesTemplate(planWorkout(template)), isFalse);
    expect(
      changesTemplate(
        planWorkout(template, available: const Duration(minutes: 30)),
      ),
      isTrue,
    );
  });

  test('set reasons only claim what the history shows', () {
    String words(
      CoachReason reason,
      NextSetQuery query, {
      double? weight = 105,
      int reps = 6,
    }) => reasonText(
      NextSetSuggestion(weight: weight, reps: reps, reason: reason),
      query,
    );
    const up = CoachReason.addWeight;
    expect(words(up, history([8, 8, 9])), 'You hit 8 on every set, so go up');
    expect(words(up, history([8, 7])), 'A step up from last time');
    expect(
      words(up, history([8], assisted: true)),
      'You hit 8 on every set, so use less help',
    );
    expect(
      words(up, history([7, 7], today: [11])),
      'You got 11 on that set, so go up',
    );

    const same = CoachReason.repeat;
    expect(
      words(same, history([8, 7], today: [8]), weight: 100, reps: 7),
      'Same as last time',
    );
    expect(
      words(same, history([8]), weight: 100, reps: 7),
      'Same weight as last time',
    );

    const down = CoachReason.backOff;
    expect(
      words(down, history([5, 4]), weight: 95),
      'Under 6 reps last time, so go lighter',
    );
    expect(
      words(down, history([8], today: [4]), weight: 95),
      'That set was under 6 reps, so go lighter',
    );
    expect(words(down, history([8]), weight: 95), 'Lighter than last time');

    const ease = CoachReason.easeIn;
    expect(
      words(ease, history([8], daysAgo: 15), weight: 90),
      'Two weeks off, so start lighter',
    );
    expect(
      words(ease, history([8], daysAgo: 90), weight: 100),
      '3 months off, so take it easy',
    );
  });

  test('at most three choices, with weights rounded for display', () {
    final choices = setChoices([
      for (var i = 0; i < 5; i++)
        NextSetSuggestion(
          weight: 45.3592 + i,
          reps: 8,
          reason: CoachReason.repeat,
        ),
    ], history([8]));
    expect(choices, hasLength(3));
    expect(choices.first.weight, 45.36);
  });
}

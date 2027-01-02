import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:quadrille/features/coach/domain/workout_plan.dart';

typedef _Row = (String, String, int, int, int, int, String);

/// The owner's six paper sheets: label, name, sets, rest, reps from and to
/// (seconds for the plank), category. Order, sets, rests and targets are his;
/// the categories are assigned here.
const _sheets = <(String, List<_Row>)>[
  (
    'Day 1 Push A',
    [
      ('1', 'barbell bench press', 4, 180, 6, 8, 'push'),
      ('2A', 'overhead press (BB)', 3, 150, 8, 10, 'shoulders'),
      ('2B', 'lateral raise', 3, 90, 12, 20, 'shoulders'),
      ('3A', 'incline DB press', 3, 90, 10, 12, 'push'),
      ('3B', 'cable fly', 3, 90, 12, 20, 'push'),
      ('4A', 'overhead tricep extension', 3, 90, 10, 15, 'arms'),
      ('4B', 'goblet squat', 4, 90, 12, 20, 'legs'),
      ('5A', 'standing calf raise', 3, 90, 15, 20, 'legs'),
      ('5B', 'cable crunch', 3, 90, 10, 15, 'core'),
    ],
  ),
  (
    'Day 2: Pull A',
    [
      ('1', 'barbell row', 4, 180, 6, 10, 'pull'),
      ('2A', 'chest-supp. row', 3, 120, 8, 12, 'pull'),
      ('2B', 'HR push-ups', 3, 120, 12, 20, 'push'),
      ('3A', 'pull-ups', 3, 120, 8, 12, 'pull'),
      ('3B', 'straight arm pulldown', 3, 120, 12, 20, 'pull'),
      ('4A', 'face pulls', 3, 90, 12, 20, 'shoulders'),
      ('4B', 'wrist curls', 3, 90, 20, 30, 'arms'),
      ('5A', 'barbell curl', 3, 90, 8, 12, 'arms'),
      ('5B', 'DB/cable curl', 3, 90, 12, 20, 'arms'),
      ('6', 'hanging leg raises', 3, 90, 12, 20, 'core'),
    ],
  ),
  (
    'Day 3: Legs A (Quad & Glute)',
    [
      ('1', 'barbell back squat (or front squat)', 4, 180, 6, 10, 'legs'),
      ('2A', 'Bulgarian split squat', 3, 150, 10, 12, 'legs'),
      ('2B', 'lying leg curl', 3, 150, 12, 20, 'legs'),
      ('3A', 'leg extension', 3, 120, 12, 20, 'legs'),
      ('3B', 'hip thrust', 3, 120, 10, 15, 'legs'),
      ('4A', 'standing calf raise', 3, 90, 12, 20, 'legs'),
      ('4B', 'neck extension', 2, 90, 10, 15, 'other'),
      ('5', 'plank / dead bug', 3, 60, 30, 60, 'core'),
    ],
  ),
  (
    'Day 4: Push B',
    [
      ('1', 'incline press (DB or BB)', 4, 150, 8, 12, 'push'),
      ('2A', 'dips (pref. weighted)', 3, 120, 8, 12, 'push'),
      ('2B', 'cable/machine fly', 3, 120, 12, 20, 'push'),
      ('3A', 'lateral raise', 3, 90, 12, 20, 'shoulders'),
      ('3B', 'reverse pec deck', 3, 90, 12, 20, 'shoulders'),
      ('4A', 'triceps pushdown', 4, 90, 12, 20, 'arms'),
      ('4B', 'overhead rope extens.', 4, 90, 12, 20, 'arms'),
      ('5A', 'seated calf raise', 2, 90, 15, 25, 'legs'),
      ('5B', 'pallof press / other core', 3, 90, 12, 20, 'core'),
    ],
  ),
  (
    'Day 5: Pull B',
    [
      ('1', 'one-arm DB row', 4, 120, 10, 15, 'pull'),
      ('2A', 'seated cable row', 3, 120, 10, 15, 'pull'),
      ('2B', 'DB shoulder press', 3, 120, 10, 12, 'shoulders'),
      ('3A', 'lat pulldown', 3, 120, 10, 15, 'pull'),
      ('3B', 'straight arm pulldown', 3, 120, 12, 20, 'pull'),
      ('4A', 'preacher curl / incline curl', 3, 90, 10, 15, 'arms'),
      ('4B', 'cable curl', 3, 90, 12, 20, 'arms'),
      ('5A', 'reverse pec deck', 2, 90, 12, 20, 'shoulders'),
      ('5B', 'lateral raise', 2, 90, 12, 20, 'shoulders'),
      ('6', 'DB reverse wrist curls', 2, 90, 15, 25, 'arms'),
    ],
  ),
  (
    'Day 6: Legs B',
    [
      ('1', 'Romanian deadlift', 4, 180, 6, 10, 'legs'),
      ('2A', 'nordic curls / glute-ham raise', 3, 150, 6, 10, 'legs'),
      ('2B', 'leg extension', 3, 150, 12, 20, 'legs'),
      ('3A', 'lying/seated leg curl', 4, 120, 12, 20, 'legs'),
      ('3B', 'hip thrust', 4, 120, 10, 15, 'legs'),
      ('4A', 'Bulgarian split squat', 3, 120, 10, 12, 'legs'),
      ('4B', 'seated calf raise', 3, 120, 15, 25, 'legs'),
      ('5', 'neck flexion', 2, 90, 10, 15, 'other'),
    ],
  ),
];

/// His logged locker times: sheet, date, minutes, sets done per exercise.
const _timed = <(int, String, int, List<int>)>[
  (0, '2026-02-14', 60, [4, 3, 3, 3, 3, 3, 2, 0, 2]),
  (1, '2026-02-03', 86, [4, 3, 3, 3, 3, 3, 3, 3, 3, 3]),
  (1, '2026-03-17', 34, [4, 3, 3, 2, 0, 0, 0, 0, 0, 0]),
  (2, '2026-02-04', 84, [4, 3, 2, 1, 3, 3, 2, 3]),
  (2, '2026-02-16', 51, [4, 3, 3, 2, 2, 0, 0, 1]),
  (2, '2026-03-18', 37, [4, 3, 2, 0, 0, 0, 0, 0]),
  (3, '2026-02-05', 75, [4, 3, 2, 3, 1, 3, 4, 0, 0]),
  (3, '2026-03-30', 30, [4, 3, 0, 3, 1, 1, 0, 0, 0]),
  (4, '2026-02-07', 66, [4, 3, 3, 3, 3, 3, 3, 2, 2, 2]),
  (5, '2026-02-12', 62, [4, 3, 0, 2, 4, 2, 1, 0]),
  (5, '2026-03-25', 30, [4, 3, 1, 0, 1, 0, 0, 0]),
  (5, '2026-04-01', 30, [4, 2, 0, 0, 0, 2, 0, 0]),
];

PlanExercise _exercise(int sheet, int row, [int missed = 0]) {
  final (label, name, sets, rest, from, to, category) = _sheets[sheet].$2[row];
  final hold = name.startsWith('plank');
  return PlanExercise(
    id: '$sheet-$label',
    name: name,
    orderLabel: label,
    sets: sets,
    restSeconds: rest,
    supersetGroup: label.length > 1 ? label[0] : null,
    isUnilateral: name.startsWith('Bulgarian') || name.startsWith('one-arm'),
    repMin: hold ? null : from,
    repMax: hold ? null : to,
    durationSeconds: hold ? from : null,
    category: category,
    missedInARow: missed,
  );
}

PlanExercise _simple(
  String id, {
  int sets = 3,
  int rest = 90,
  String? group,
  String? category,
  int missed = 0,
  int reps = 10,
  double? secondsPerSet,
  int done = 0,
}) => PlanExercise(
  id: id,
  name: id,
  orderLabel: id,
  sets: sets,
  restSeconds: rest,
  supersetGroup: group,
  repMin: reps,
  repMax: reps,
  category: category,
  missedInARow: missed,
  secondsPerSet: secondsPerSet,
  setsDone: done,
);

List<PlannedExercise> _asIs(List<PlanExercise> template) => [
  for (final e in template)
    PlannedExercise(source: e, sets: e.sets, supersetGroup: e.supersetGroup),
];

List<String> _ids(List<PlannedExercise> list) => [
  for (final e in list) e.source.id,
];

String _describe(WorkoutPlan plan) => [
  for (final e in [...plan.included, ...plan.leftOut])
    '${e.source.id}x${e.sets} ${e.supersetGroup} ${e.change.name} ${e.reason}',
  plan.estimate,
].join('\n');

/// Sets done per exercise when [plan] is worked through in the app's order
/// (supersets rotate) and stopped at [limit]. [pace] is the real one today.
Map<String, int> _perform(
  List<PlannedExercise> plan,
  Duration limit, {
  double pace = 1,
}) {
  final done = {for (final e in plan) e.source.id: 0};
  final started = <PlannedExercise>[];
  final seen = <String>{};
  for (final first in plan) {
    if (!seen.add(first.source.id)) continue;
    final block = [
      for (final e in plan)
        if (e == first ||
            (first.supersetGroup != null &&
                e.supersetGroup == first.supersetGroup))
          e,
    ];
    seen.addAll(_ids(block));
    started.addAll(block);
    final rounds = block.map((e) => e.sets).reduce(max);
    for (var round = 1; round <= rounds; round++) {
      for (final e in block) {
        if (e.sets < round) continue;
        final id = e.source.id;
        done[id] = round;
        final time = estimateWorkout([
          for (final s in started)
            PlannedExercise(
              source: s.source,
              sets: done[s.source.id]!,
              supersetGroup: s.supersetGroup,
            ),
        ], pace: pace);
        if (time > limit) {
          done[id] = round - 1;
          return done;
        }
      }
    }
  }
  return done;
}

typedef _Result = ({
  int longestMiss,
  double setShare,
  double exerciseShare,
  int neverDone,
  double openingSets,
  int longestOver,
  int thirdMisses,
  int openingMissed,
});

/// Twelve weeks of the six sheets, each once a week. With [noisy], the lifter
/// is really 15% slower than the model, varies by about 12% from day to day,
/// has a hard stop, and now and then forgets to press Finish.
_Result _simulate(
  int minutes, {
  required bool planned,
  bool noisy = false,
  int seed = 7,
}) {
  final random = Random(seed);
  final limit = Duration(minutes: minutes);
  final missed = <String, int>{};
  final total = <String, int>{};
  final past = <({Duration actual, Duration estimate})>[];
  var longest = 0;
  var setsDone = 0;
  var setsPlanned = 0;
  var exercisesDone = 0;
  var exercises = 0;
  var opening = 0;
  var over = 0;
  var thirdMisses = 0;
  var openingMissed = 0;
  for (var week = 0; week < 12; week++) {
    for (var sheet = 0; sheet < _sheets.length; sheet++) {
      final template = [
        for (var row = 0; row < _sheets[sheet].$2.length; row++)
          _exercise(
            sheet,
            row,
            missed['$sheet-${_sheets[sheet].$2[row].$1}'] ?? 0,
          ),
      ];
      var truePace = 1.0;
      if (noisy) {
        final bell =
            sqrt(-2 * log(1 - random.nextDouble())) *
            cos(2 * pi * random.nextDouble());
        truePace = 1.15 * exp(0.12 * bell);
      }
      final forgot = random.nextInt(6) == 0;
      final list = planned
          ? planWorkout(
              template,
              available: limit,
              pace: learnPace(past),
            ).included
          : _asIs(template);
      final done = _perform(list, limit, pace: truePace);
      if (noisy) {
        final work = [
          for (final e in list)
            PlannedExercise(
              source: e.source,
              sets: done[e.source.id]!,
              supersetGroup: e.supersetGroup,
            ),
        ];
        past.add((
          actual: forgot
              ? const Duration(hours: 11)
              : estimateWorkout(work, pace: truePace),
          estimate: estimateWorkout(work),
        ));
      }
      final needed = estimateWorkout(list, pace: truePace);
      over = max(over, needed.inSeconds - limit.inSeconds);
      for (final e in template) {
        final sets = done[e.id] ?? 0;
        missed[e.id] = sets > 0 ? 0 : (missed[e.id] ?? 0) + 1;
        total[e.id] = (total[e.id] ?? 0) + sets;
        longest = max(longest, missed[e.id]!);
        if (missed[e.id]! >= 3) thirdMisses++;
        setsDone += sets;
        setsPlanned += e.sets;
        exercises++;
        if (sets > 0) exercisesDone++;
      }
      final openingDone = done[template.first.id] ?? 0;
      opening += openingDone;
      if (openingDone == 0) openingMissed++;
    }
  }
  return (
    longestMiss: longest,
    setShare: setsDone / setsPlanned,
    exerciseShare: exercisesDone / exercises,
    neverDone: total.values.where((sets) => sets == 0).length,
    openingSets: opening / 72,
    longestOver: over,
    thirdMisses: thirdMisses,
    openingMissed: openingMissed,
  );
}

enum _Refit { never, onceHalfway, wheneverPrompted }

PlannedExercise _withSets(PlannedExercise e, int sets, {int done = 0}) =>
    PlannedExercise(
      source: PlanExercise(
        id: e.source.id,
        name: e.source.name,
        orderLabel: e.source.orderLabel,
        sets: sets,
        setsDone: done,
        restSeconds: e.source.restSeconds,
        supersetGroup: e.supersetGroup,
        isUnilateral: e.source.isUnilateral,
        repMin: e.source.repMin,
        repMax: e.source.repMax,
        durationSeconds: e.source.durationSeconds,
        category: e.source.category,
        missedInARow: e.source.missedInARow,
      ),
      sets: sets,
      supersetGroup: e.supersetGroup,
    );

/// Works through [plan] in the app's order, refitting as [refit] says, and
/// returns when the last set ended and how many sets were done. [pace] is the
/// real one today; each block also gets its own 12% noise from [noise].
({Duration end, int sets, int refits}) _live(
  List<PlannedExercise> plan,
  Duration limit, {
  required double pace,
  required double usual,
  required double Function() noise,
  required _Refit refit,
}) {
  double seconds(Iterable<PlannedExercise> work) =>
      estimateWorkout([...work], setup: Duration.zero).inMilliseconds / 1000;
  final done = {for (final e in plan) e.source.id: 0};
  final wanted = {for (final e in plan) e.source.id: e.sets};
  List<PlannedExercise> doneWork() => [
    for (final e in plan) _withSets(e, done[e.source.id]!),
  ];
  final order = <List<PlannedExercise>>[];
  final seen = <String>{};
  for (final e in plan) {
    if (seen.contains(e.source.id)) continue;
    final block = [
      for (final other in plan)
        if (other == e ||
            (e.supersetGroup != null && other.supersetGroup == e.supersetGroup))
          other,
    ];
    seen.addAll(_ids(block));
    order.add(block);
  }

  var clock = planDefaultSetup.inSeconds * pace;
  double? firstSetEnd;
  double firstSetSeconds = 0;
  var refits = 0;
  // Set when a set ends; the rest or the walk after it comes on top.
  void consider(double now, double lastSetEnd) {
    if (refit == _Refit.never) return;
    if (refit == _Refit.onceHalfway &&
        (refits > 0 || now < limit.inSeconds / 2)) {
      return;
    }
    final left = [
      for (final e in plan)
        if (wanted[e.source.id]! > done[e.source.id]!)
          _withSets(
            e,
            wanted[e.source.id]! - done[e.source.id]!,
            done: done[e.source.id]!,
          ),
    ];
    if (left.isEmpty) return;
    final today = paceToday(
      usual,
      actual: Duration(seconds: (lastSetEnd - firstSetEnd!).round()),
      estimate: Duration(
        seconds: (seconds(doneWork()) - firstSetSeconds).round(),
      ),
    );
    final minutesLeft = Duration(
      seconds: max(300, limit.inSeconds - now.round()),
    );
    final template = [for (final e in left) e.source];
    WorkoutPlan fit(Duration? available) => planWorkout(
      template,
      available: available,
      pace: today,
      setup: Duration.zero,
      underWay: true,
      openingAhead: false,
    );
    if (refit == _Refit.wheneverPrompted &&
        now + fit(null).estimate.inSeconds - limit.inSeconds <= 180) {
      return;
    }
    refits++;
    final fitted = fit(minutesLeft);
    final kept = {for (final e in fitted.included) e.source.id: e.sets};
    for (final e in left) {
      final id = e.source.id;
      wanted[id] = done[id]! + (kept[id] ?? 0);
    }
  }

  for (final block in order) {
    final factor = pace * noise();
    var started = false;
    final before = {for (final e in block) e.source.id: 0};
    for (var round = 1; ; round++) {
      if (block.every((e) => wanted[e.source.id]! < round)) break;
      for (final e in block) {
        final id = e.source.id;
        if (wanted[id]! < round) continue;
        final blockWork = [
          for (final b in block) _withSets(b, before[b.source.id]!),
        ];
        final sofar = seconds(blockWork);
        before[id] = round;
        final step =
            seconds([
              for (final b in block) _withSets(b, before[b.source.id]!),
            ]) -
            sofar;
        final alone = seconds([_withSets(e, 1)]);
        // Resting or moving on, then the set itself.
        final lead = started
            ? step - alone
            : (firstSetEnd == null ? 0 : planMoveSeconds);
        final setEnded = clock;
        clock += lead * factor;
        if (firstSetEnd != null) {
          consider(clock, setEnded);
          if (wanted[id]! < round) {
            // It was just left out, during the rest before it.
            before[id] = round - 1;
            clock = setEnded;
            continue;
          }
        }
        clock += alone * factor;
        started = true;
        done[id] = round;
        firstSetEnd ??= clock;
        if (firstSetSeconds == 0) firstSetSeconds = alone;
        consider(clock, clock);
      }
    }
  }
  return (
    end: Duration(seconds: clock.round()),
    sets: done.values.fold(0, (a, b) => a + b),
    refits: refits,
  );
}

List<PlanExercise> _randomTemplate(Random random, {int maxMissed = 4}) {
  const categories = [
    null, 'push', 'pull', 'legs', 'core', 'arms', 'shoulders', 'other', //
  ];
  final count = 1 + random.nextInt(12);
  final template = <PlanExercise>[];
  var group = 0;
  while (template.length < count) {
    final size = random.nextInt(3) == 0
        ? 1
        : min(1 + random.nextInt(3), count - template.length);
    group++;
    for (var k = 0; k < size; k++) {
      final low = 3 + random.nextInt(15);
      final hold = random.nextInt(8) == 0;
      template.add(
        PlanExercise(
          id: 'e${template.length}',
          name: 'e${template.length}',
          orderLabel: '$group',
          sets: 1 + random.nextInt(5),
          restSeconds: random.nextInt(9) * 30,
          supersetGroup: size > 1 ? 'g$group' : null,
          isUnilateral: random.nextInt(5) == 0,
          repMin: hold || random.nextInt(9) == 0 ? null : low,
          repMax: hold ? null : low + random.nextInt(8),
          durationSeconds: hold ? 20 + random.nextInt(60) : null,
          category: categories[random.nextInt(categories.length)],
          missedInARow: max(0, random.nextInt(maxMissed + 3) - 2),
          secondsPerSet: random.nextInt(4) == 0
              ? 20 + random.nextDouble() * 100
              : null,
        ),
      );
    }
  }
  return template;
}

void main() {
  group('time model', () {
    const none = Duration.zero;
    PlannedExercise planned(PlanExercise e, [int? sets]) => PlannedExercise(
      source: e,
      sets: sets ?? e.sets,
      supersetGroup: e.supersetGroup,
    );

    test('counts work, changeover and the rests between sets', () {
      final e = _simple('a');
      // 3 x (20 + 30) + 2 x 90.
      expect(estimateWorkout([planned(e)], setup: none).inSeconds, 330);
      expect(estimateWorkout([planned(e)]).inSeconds, 330 + 300);
      expect(
        estimateWorkout([planned(e)], setup: none, pace: 1.2).inSeconds,
        396,
      );
      expect(estimateWorkout([]), Duration.zero);
    });

    test('a partner uses up the rest', () {
      final a = _simple('a', group: 'x');
      final b = _simple('b', group: 'x');
      // Rounds of 2 x 50 work and 2 x 10 walk; 90 - 70 still to rest.
      expect(
        estimateWorkout([planned(a), planned(b)], setup: none).inSeconds,
        3 * 120 + 2 * 20,
      );
      // The third set of A is alone, after what is left of A's own rest.
      expect(
        estimateWorkout([planned(a), planned(b, 2)], setup: none).inSeconds,
        2 * 120 + 2 * 20 + 50,
      );
    });

    test('sides, holds, observed times and moving on', () {
      const hold = PlanExercise(
        id: 'h',
        name: 'h',
        orderLabel: 'h',
        sets: 1,
        restSeconds: 60,
        durationSeconds: 40,
        isUnilateral: true,
      );
      expect(estimateWorkout([planned(hold)], setup: none).inSeconds, 110);
      final seen = _simple('s', sets: 1, secondsPerSet: 33);
      expect(
        estimateWorkout([planned(hold), planned(seen)], setup: none).inSeconds,
        110 + 120 + 33,
      );
    });

    test("is close to the owner's timed workouts", () {
      final ratios = <double>[];
      for (final (sheet, _, minutes, counts) in _timed) {
        final estimate = estimateWorkout([
          for (var row = 0; row < counts.length; row++)
            planned(_exercise(sheet, row), counts[row]),
        ]);
        ratios.add(minutes * 60 / estimate.inSeconds);
      }
      ratios.sort();
      expect((ratios[5] + ratios[6]) / 2, inInclusiveRange(1.0, 1.25));
    });
  });

  group('learnPace', () {
    ({Duration actual, Duration estimate}) took(
      int actual, [
      int planned = 40,
    ]) => (
      actual: Duration(minutes: actual),
      estimate: Duration(minutes: planned),
    );

    test('starts at 1 and moves slowly on little evidence', () {
      expect(learnPace([]), 1);
      expect(learnPace([took(52)]), closeTo(1.09, 0.01));
      expect(learnPace([took(52), took(52)]), closeTo(1.14, 0.01));
      expect(learnPace(List.filled(10, took(52))), closeTo(1.245, 0.01));
    });

    test('ignores workouts left open and nonsense', () {
      final good = [took(48), took(50), took(47)];
      final expected = learnPace(good);
      expect(
        learnPace([...good, took(700), took(0), took(30, 0), took(-5)]),
        expected,
      );
      expect(learnPace([took(700)]), 1);
      // Closed an hour late: outvoted, not believed.
      expect(learnPace([took(44), took(98)]), lessThan(1.06));
      expect(learnPace([...good, took(98)]), closeTo(expected, 0.05));
    });

    test('follows a lasting change', () {
      final past = [
        for (var i = 0; i < 20; i++) took(60),
        for (var i = 0; i < 10; i++) took(40),
      ];
      expect(learnPace(past), 1);
    });
  });

  group('planWorkout', () {
    test('without a limit the template is unchanged', () {
      final template = [
        for (var row = 0; row < 9; row++) _exercise(0, row, row),
      ];
      final plan = planWorkout(template);
      expect(_ids(plan.included), [for (final e in template) e.id]);
      expect(plan.included.map((e) => e.change).toSet(), {
        PlanChange.asPlanned,
      });
      expect(plan.leftOut, isEmpty);
      expect(plan.estimate, estimateWorkout(_asIs(template)));
      expect(planWorkout([]).estimate, Duration.zero);
    });

    test('trims sets before dropping exercises', () {
      final template = [for (var i = 0; i < 4; i++) _simple('$i', sets: 4)];
      final full = planWorkout(template).estimate;
      final plan = planWorkout(
        template,
        available: full - const Duration(minutes: 5),
      );
      expect(plan.leftOut, isEmpty);
      expect(plan.included.map((e) => e.sets).reduce(min), greaterThan(1));
      final trimmed = plan.included.firstWhere((e) => e.sets < 4);
      expect(trimmed.change, PlanChange.fewerSets);
      expect(trimmed.reason, 'sets:4>${trimmed.sets}');
    });

    test('keeps the opening lift on every real sheet, even at 30 minutes', () {
      for (var sheet = 0; sheet < _sheets.length; sheet++) {
        final template = [
          for (var row = 0; row < _sheets[sheet].$2.length; row++)
            _exercise(sheet, row),
        ];
        final plan = planWorkout(
          template,
          available: const Duration(minutes: 30),
        );
        expect(plan.included.first.source.id, template.first.id);
      }
    });

    test('moves up what was missed twice, straight after the opening', () {
      final template = [
        for (var i = 0; i < 6; i++) _simple('$i', missed: i == 5 ? 2 : 0),
      ];
      for (final minutes in [20, 30, 90]) {
        final plan = planWorkout(
          template,
          available: Duration(minutes: minutes),
        );
        final moved = plan.included.singleWhere((e) => e.source.id == '5');
        expect(moved.change, PlanChange.movedUp);
        expect(moved.reason, startsWith('missed:2'));
        expect(plan.included.indexOf(moved), 1);
      }
    });

    test('pairs only when short of time and only what goes together', () {
      WorkoutPlan plan(PlanExercise a, PlanExercise b, int minutes) =>
          planWorkout([a, b], available: Duration(minutes: minutes));
      final squat = _simple('squat', rest: 180, reps: 5, category: 'legs');
      final bench = _simple('bench', rest: 180, reps: 5, category: 'push');
      final raise = _simple('raise', category: 'core');
      final curl = _simple('curl', category: 'arms');
      final calf = _simple('calf', category: 'legs');
      bool paired(WorkoutPlan p) =>
          p.included.any((e) => e.supersetGroup != null);

      final yes = plan(bench, raise, 16);
      expect(yes.included.map((e) => e.supersetGroup), ['coach-1', 'coach-1']);
      expect(yes.included.map((e) => e.change).toSet(), {PlanChange.paired});
      expect(yes.included.first.reason, startsWith('paired:raise'));
      expect(paired(plan(bench, raise, 60)), isFalse);
      for (final (a, b) in [
        (squat, bench), // two heavy lifts
        (squat, raise), // tires the bracing
        (squat, calf), // same category
        (bench, curl), // arms are needed for the bench
        (bench, _simple('unknown')),
      ]) {
        for (var minutes = 8; minutes < 30; minutes++) {
          expect(
            paired(plan(a, b, minutes)),
            isFalse,
            reason: '${b.id} $minutes',
          );
        }
      }
    });

    test('too little time for anything gives one short exercise', () {
      final plan = planWorkout([
        _simple('long', sets: 5, rest: 180),
        _simple('short'),
      ], available: const Duration(minutes: 1));
      expect(_ids(plan.included), ['short']);
      expect(plan.included.single.sets, 2);
      expect(_ids(plan.leftOut), ['long']);
    });
  });

  test('holds its promises on 3000 random templates', () {
    final random = Random(20261231);
    for (var trial = 0; trial < 3000; trial++) {
      final template = _randomTemplate(random);
      final available = Duration(seconds: 200 + random.nextInt(5000));
      final pace = 0.7 + random.nextDouble();
      WorkoutPlan make() =>
          planWorkout(template, available: available, pace: pace);
      final plan = make();
      final why = 'trial $trial, $available\n${_describe(plan)}';
      expect(_describe(make()), _describe(plan), reason: why);
      expect(plan.estimate, estimateWorkout(plan.included, pace: pace));

      Duration alone(List<PlanExercise> members) => estimateWorkout([
        for (final e in members)
          PlannedExercise(
            source: e,
            sets: min(2, e.sets),
            supersetGroup: e.supersetGroup,
          ),
      ], pace: pace);
      if (plan.estimate > available) {
        expect(plan.included, hasLength(1), reason: why);
        expect(
          template.every((e) => alone([e]) > available),
          isTrue,
          reason: why,
        );
      }

      // Everything appears once; sets stay in range; each change is explained.
      expect(
        [..._ids(plan.included), ..._ids(plan.leftOut)]..sort(),
        [for (final e in template) e.id]..sort(),
        reason: why,
      );
      for (final e in plan.included) {
        expect(
          e.sets,
          inInclusiveRange(min(2, e.source.sets), e.source.sets),
          reason: why,
        );
        expect(e.reason.isEmpty, e.change == PlanChange.asPlanned, reason: why);
        if (e.sets < e.source.sets) expect(e.reason, contains('sets:'));
      }
      expect(plan.leftOut.every((e) => e.reason == 'no_time'), isTrue);

      final position = {
        for (var i = 0; i < template.length; i++) template[i].id: i,
      };
      final blocks = <List<PlannedExercise>>[];
      for (final e in plan.included) {
        if (e.supersetGroup != null &&
            blocks.isNotEmpty &&
            blocks.last.first.supersetGroup == e.supersetGroup) {
          blocks.last.add(e);
        } else {
          blocks.add([e]);
        }
      }
      final groups = [
        for (final b in blocks)
          if (b.first.supersetGroup != null) b.first.supersetGroup,
      ];
      expect(groups.toSet(), hasLength(groups.length), reason: why);

      for (final block in blocks) {
        final group = block.first.supersetGroup;
        if (group == null) continue;
        if (group.startsWith('coach-')) {
          expect(block, hasLength(2), reason: why);
          expect(block.every((e) => e.source.supersetGroup == null), isTrue);
          final categories = block.map((e) => e.source.category).toSet();
          expect(categories, hasLength(2), reason: why);
          expect(categories.contains(null), isFalse, reason: why);
        } else {
          final whole = [
            for (final e in template)
              if (e.supersetGroup == group) e,
          ];
          if (block.length < whole.length) {
            // Only when it cannot fit even alone; 5 s is the search grid.
            expect(
              alone(whole) + Duration(seconds: (10 * pace).ceil()) > available,
              isTrue,
              reason: why,
            );
          }
        }
      }

      // Order: only overdue blocks move, and only to just after the opening.
      int first(List<PlannedExercise> b) =>
          b.map((e) => position[e.source.id]!).reduce(min);
      bool isOverdue(List<PlannedExercise> b) =>
          b.any((e) => e.source.missedInARow >= 2);
      for (final kind in [true, false]) {
        final order = [
          for (final b in blocks.skip(1))
            if (isOverdue(b) == kind) first(b),
        ];
        expect(order, [...order]..sort(), reason: why);
      }
      if (plan.included.any((e) => e.change == PlanChange.movedUp)) {
        expect(blocks.map(first).first, blocks.map(first).reduce(min));
      }

      // The one missed longest gets in whenever it fits at all.
      final most = template.map((e) => e.missedInARow).reduce(max);
      final longest = template.where((e) => e.missedInARow == most).toList();
      if (most >= 2 && longest.length == 1) {
        final slack = Duration(seconds: (10 * pace).ceil());
        if (alone(longest) + slack <= available) {
          expect(_ids(plan.included), contains(longest.single.id), reason: why);
        }
      }
    }
  });

  test('nothing is starved on random templates repeated for a year', () {
    final random = Random(5);
    for (var trial = 0; trial < 60; trial++) {
      final base = _randomTemplate(random, maxMissed: 0);
      final missed = {for (final e in base) e.id: 0};
      // Room for the opening exercise and at least one superset of three.
      const available = Duration(minutes: 35);
      for (var day = 0; day < 52; day++) {
        final plan = planWorkout([
          for (final e in base)
            PlanExercise(
              id: e.id,
              name: e.name,
              orderLabel: e.orderLabel,
              sets: e.sets,
              restSeconds: e.restSeconds,
              supersetGroup: e.supersetGroup,
              isUnilateral: e.isUnilateral,
              repMin: e.repMin,
              repMax: e.repMax,
              durationSeconds: e.durationSeconds,
              category: e.category,
              secondsPerSet: e.secondsPerSet,
              missedInARow: missed[e.id]!,
            ),
        ], available: available);
        for (final e in plan.included) {
          missed[e.source.id] = 0;
        }
        for (final e in plan.leftOut) {
          missed[e.source.id] = missed[e.source.id]! + 1;
          expect(missed[e.source.id], lessThanOrEqualTo(4));
        }
      }
    }
  });

  group('refitting a workout under way', () {
    WorkoutPlan fit(
      List<PlanExercise> left,
      int minutes, {
      bool openingAhead = false,
    }) => planWorkout(
      left,
      available: Duration(minutes: minutes),
      setup: Duration.zero,
      underWay: true,
      openingAhead: openingAhead,
    );

    test('a started exercise may stop, an unstarted one keeps two sets', () {
      final left = [_simple('a', sets: 2, done: 2), _simple('b'), _simple('c')];
      for (var minutes = 1; minutes < 25; minutes++) {
        final plan = fit(left, minutes);
        for (final e in plan.included) {
          expect(e.sets, greaterThanOrEqualTo(e.source.id == 'a' ? 1 : 2));
        }
        expect(plan.included, isNotEmpty);
        expect(
          plan.included.length + plan.leftOut.length,
          3,
          reason: 'each once',
        );
      }
      // Two whole exercises beat the last sets of one already done twice.
      expect(_ids(fit(left, 11).included), ['b', 'c']);
    });

    test('keeps the order and pairs nothing, but protects what was missed', () {
      final left = [
        _simple('a', category: 'push'),
        _simple('b', category: 'legs'),
        _simple('c', category: 'core', missed: 2),
      ];
      expect(_ids(fit(left, 60).included), ['a', 'b', 'c']);
      for (var minutes = 4; minutes < 25; minutes++) {
        final plan = fit(left, minutes);
        expect(_ids(plan.included), contains('c'));
        expect(_ids(plan.included), [..._ids(plan.included)]..sort());
        expect(plan.included.every((e) => e.supersetGroup == null), isTrue);
      }
      // One set today already ends the run of misses.
      final started = fit([
        _simple('a', reps: 12, sets: 4),
        _simple('c', missed: 5, done: 1, sets: 2),
      ], 6);
      expect(_ids(started.included), ['a']);
    });

    test('superset partners stop after the same round', () {
      for (var minutes = 1; minutes < 15; minutes++) {
        final plan = fit([
          _simple('a', sets: 2, done: 2, group: 'x'),
          _simple('b', done: 1, group: 'x'),
        ], minutes);
        final sets = {for (final e in plan.included) e.source.id: e.sets};
        final a = 2 + (sets['a'] ?? 0);
        final b = 1 + (sets['b'] ?? 0);
        expect((a - b).abs(), lessThanOrEqualTo(1), reason: '$minutes: $sets');
      }
    });

    test("today's pace moves with the time measured", () {
      double pace(int actual, int estimate) => paceToday(
        1.1,
        actual: Duration(minutes: actual),
        estimate: Duration(minutes: estimate),
      );
      expect(pace(0, 0), 1.1);
      expect(pace(2, 1), closeTo(1.1, 0.08));
      expect(pace(14, 10), closeTo(1.24, 0.01));
      expect(pace(42, 30), closeTo(1.32, 0.01));
      // A long phone call, or everything logged at once.
      expect(pace(60, 10), 1.1);
      expect(pace(0, 20), 1.1);
    });

    // A simulation, not a measurement: the lifter is made up, and works at
    // the time model's speed times a random factor.
    test('finishing on time on uneven days (simulation)', () {
      final counts = {
        for (final refit in _Refit.values)
          refit: (onTime: 0, late: 0, early: 0, sets: 0, refits: 0),
      };
      var workouts = 0;
      for (final minutes in [30, 45, 60]) {
        final limit = Duration(minutes: minutes);
        final here = {for (final refit in _Refit.values) refit: 0};
        var count = 0;
        for (var seed = 0; seed < 100; seed++) {
          for (var sheet = 0; sheet < _sheets.length; sheet++) {
            final random = Random(1000 * minutes + 10 * seed + sheet);
            const usual = 1.15;
            final today = usual * (0.75 + 0.5 * random.nextDouble());
            final plan = planWorkout(
              [
                for (var row = 0; row < _sheets[sheet].$2.length; row++)
                  _exercise(sheet, row),
              ],
              available: limit,
              pace: usual,
            ).included;
            final factors = [
              for (var i = 0; i < plan.length; i++)
                exp(
                  0.12 *
                      sqrt(-2 * log(1 - random.nextDouble())) *
                      cos(2 * pi * random.nextDouble()),
                ),
            ];
            count++;
            for (final refit in _Refit.values) {
              var block = 0;
              final run = _live(
                plan,
                limit,
                pace: today,
                usual: usual,
                noise: () => factors[block++],
                refit: refit,
              );
              final off = run.end - limit;
              final c = counts[refit]!;
              final onTime = off.abs() <= const Duration(minutes: 5);
              if (onTime) here[refit] = here[refit]! + 1;
              counts[refit] = (
                onTime: c.onTime + (onTime ? 1 : 0),
                late: c.late + (!onTime && !off.isNegative ? 1 : 0),
                early: c.early + (!onTime && off.isNegative ? 1 : 0),
                sets: c.sets + run.sets,
                refits: c.refits + run.refits,
              );
            }
          }
        }
        workouts += count;
        // ignore: avoid_print
        print(
          '$minutes min, within 5: '
          '${[for (final r in _Refit.values) '${r.name} ${(100 * here[r]! / count).round()}%'].join(', ')}',
        );
      }
      for (final MapEntry(key: refit, value: c) in counts.entries) {
        String share(int n) => '${(100 * n / workouts).toStringAsFixed(1)}%';
        // ignore: avoid_print
        print(
          'simulated ${refit.name} | within 5 min ${share(c.onTime)} | '
          'late ${share(c.late)} | early ${share(c.early)} | '
          'sets ${(c.sets / workouts).toStringAsFixed(1)} | '
          'refits ${(c.refits / workouts).toStringAsFixed(2)}',
        );
      }
      final never = counts[_Refit.never]!;
      for (final refit in [_Refit.onceHalfway, _Refit.wheneverPrompted]) {
        expect(counts[refit]!.onTime, greaterThan(never.onTime));
        expect(counts[refit]!.late, lessThan(never.late / 2));
      }
    });
  });

  group("the owner's six sheets for 12 weeks", () {
    String percent(double share) => '${(100 * share).toStringAsFixed(1)}%';
    double mean(Iterable<num> values) =>
        values.reduce((a, b) => a + b) / values.length;
    String row(String name, List<_Result> runs) =>
        '$name | longest miss ${runs.map((r) => r.longestMiss).reduce(max)} | '
        '3rd+ misses ${mean(runs.map((r) => r.thirdMisses)).toStringAsFixed(1)}'
        ' of 648 | '
        'sets ${percent(mean(runs.map((r) => r.setShare)))} | '
        'exercises ${percent(mean(runs.map((r) => r.exerciseShare)))} | '
        'never done ${mean(runs.map((r) => r.neverDone)).toStringAsFixed(1)} | '
        'opening lift ${mean(runs.map((r) => r.openingSets)).toStringAsFixed(2)}'
        ' sets, missed ${percent(mean(runs.map((r) => r.openingMissed)) / 72)}';

    for (final minutes in [30, 35, 45, 60]) {
      test('$minutes minutes', () {
        final plan = _simulate(minutes, planned: true);
        final list = _simulate(minutes, planned: false);
        // Uneven days are random, so thirty different runs of twelve weeks.
        final unevenPlan = [
          for (var seed = 0; seed < 30; seed++)
            _simulate(minutes, planned: true, noisy: true, seed: seed),
        ];
        final unevenList = [
          for (var seed = 0; seed < 30; seed++)
            _simulate(minutes, planned: false, noisy: true, seed: seed),
        ];
        // ignore: avoid_print
        print(
          [
            row('$minutes min, exact, planner', [plan]),
            row('$minutes min, exact, in order', [list]),
            row('$minutes min, uneven, planner', unevenPlan),
            row('$minutes min, uneven, in order', unevenList),
          ].join('\n'),
        );
        expect(plan.longestOver, lessThanOrEqualTo(0));
        expect(plan.longestMiss, lessThanOrEqualTo(2));
        expect(plan.neverDone, 0);
        expect(plan.setShare, greaterThan(list.setShare));
        expect(list.longestMiss, 12);
        expect(unevenPlan.every((r) => r.neverDone == 0), isTrue);
        expect(
          mean(unevenPlan.map((r) => r.thirdMisses)) / 648,
          lessThan(0.005),
        );
      });
    }
  });
}

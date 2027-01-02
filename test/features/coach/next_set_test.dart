import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:quadrille/features/coach/domain/coach_models.dart';
import 'package:quadrille/features/coach/domain/next_set.dart';

final _start = DateTime.utc(2026, 1, 5);

CoachSet _set(double? weight, int reps) => CoachSet(weight: weight, reps: reps);

/// Days three apart, each a list of (weight, reps).
List<CoachExerciseDay> _history(List<List<(double?, int)>> days) => [
  for (final (index, sets) in days.indexed)
    CoachExerciseDay(
      date: _start.add(Duration(days: 3 * index)),
      sets: [for (final (weight, reps) in sets) _set(weight, reps)],
    ),
];

List<NextSetSuggestion> _suggest(
  List<List<(double?, int)>> days, {
  List<(double?, int)> today = const [],
  int daysSince = 3,
  int? repMin = 8,
  int? repMax = 12,
  double? step = 5,
  bool assisted = false,
}) {
  final history = _history(days);
  return suggestNextSet(
    NextSetQuery(
      history: history,
      today: [for (final (weight, reps) in today) _set(weight, reps)],
      date: (history.lastOrNull?.date ?? _start).add(Duration(days: daysSince)),
      repMin: repMin,
      repMax: repMax,
      weightStep: step,
      assisted: assisted,
    ),
  );
}

(double?, int) _pair(NextSetSuggestion s) => (s.weight, s.reps);
List<(double?, int)> _pairs(List<NextSetSuggestion> all) =>
    all.map(_pair).toList();

void main() {
  group('forecast without a rep range', () {
    List<NextSetSuggestion> forecast(
      List<List<(double?, int)>> days, {
      List<(double?, int)> today = const [],
    }) => _suggest(days, today: today, repMin: null, repMax: null, step: null);

    test('starts from the copy rule', () {
      final first = forecast([
        [(100, 8), (100, 7)],
      ]).first;
      expect(_pair(first), (100, 8));
      expect(first.reason, CoachReason.repeat);

      final second = forecast(
        [
          [(100, 8), (100, 7)],
        ],
        today: [(105, 6)],
      ).first;
      expect(_pair(second), (105, 6));
      expect(second.reason, CoachReason.followToday);
    });

    test('learns a ramp the lifter repeats, where copying is always wrong', () {
      const ramp = <(double?, int)>[(60, 10), (80, 8), (100, 5), (60, 12)];
      final days = List.filled(12, ramp);
      for (var done = 0; done < ramp.length; done++) {
        final result = forecast(days, today: ramp.sublist(0, done));
        expect(_pair(result.first), ramp[done], reason: 'set ${done + 1}');
      }
    });

    test('offers three different sets', () {
      final result = forecast(
        [
          [(50, 10), (50, 9), (50, 8)],
          [(50, 11), (50, 9), (50, 9)],
        ],
        today: [(50, 11)],
      );
      expect(result, hasLength(3));
      expect(_pairs(result).toSet(), hasLength(3));
    });

    test('habits from other exercises help one with little history', () {
      const ramp = <(double?, int)>[(60, 10), (80, 8), (100, 5)];
      final habits = LifterHabits.of([_history(List.filled(15, ramp))]);
      final query = NextSetQuery(
        history: _history([
          [(20, 10), (30, 8), (40, 5)],
        ]),
        today: [_set(20, 10)],
        date: _start.add(const Duration(days: 60)),
      );
      expect(_pair(suggestNextSet(query).first), (20, 10));
      expect(_pair(suggestNextSet(query, habits: habits).first), (30, 8));
    });
  });

  group('progression through a rep range', () {
    test('adds weight once every working set completes the range', () {
      final result = _suggest([
        [(100, 12), (100, 12), (100, 12)],
      ]);
      expect(_pair(result.first), (105, 8));
      expect(result.first.reason, CoachReason.addWeight);
      expect(_pairs(result), contains((100.0, 12)));
    });

    test('keeps the weight while a set is short of the top', () {
      final result = _suggest([
        [(100, 12), (100, 11), (100, 9)],
      ]);
      expect(result.first.weight, 100);
      expect(result.first.reason, CoachReason.repeat);
    });

    test('always offers a step forward inside the range', () {
      final result = _suggest([
        [(100, 9), (100, 8)],
        [(100, 9), (100, 8)],
        [(100, 9), (100, 8)],
      ]);
      expect(_pair(result.first), (100, 9));
      expect(
        result.any((s) => s.weight == 100 && s.reps > 9 || s.weight! > 100),
        isTrue,
      );
    });

    test('does not mistake a warm-up set for the working weight', () {
      const day = <(double?, int)>[(60, 12), (100, 12), (100, 12)];
      final days = List.filled(12, day);
      expect(_suggest(days).first.weight, 60);
      expect(_pair(_suggest(days, today: [(60, 12)]).first), (105, 8));
    });

    test('follows today once the new weight is in hand', () {
      final result = _suggest(
        [
          [(100, 12), (100, 12), (100, 12)],
        ],
        today: [(105, 9)],
      );
      expect(_pair(result.first), (105, 9));
      expect(result.first.reason, CoachReason.followToday);
    });

    test('adds weight when today is far too easy', () {
      final result = _suggest(
        [
          [(100, 10), (100, 10)],
        ],
        today: [(100, 15)],
      );
      expect(_pair(result.first), (105, 8));
      expect(result.first.reason, CoachReason.addWeight);
    });
  });

  group('sets within reach', () {
    test('never lifts reps into the range where they were nowhere near', () {
      // Range 15 to 20, but 12, 12 and 9 last time.
      const days = <List<(double?, int)>>[
        [(90, 12), (110, 12), (120, 9)],
      ];
      for (final daysSince in [3, 200]) {
        for (final today in <List<(double?, int)>>[
          [],
          [(90, 12)],
          [(90, 12), (110, 12)],
        ]) {
          final result = _suggest(
            days,
            today: today,
            daysSince: daysSince,
            repMin: 15,
            repMax: 20,
          );
          expect(result, isNotEmpty);
          for (final s in result) {
            final done = {90: 12, 110: 12, 120: 9}[s.weight];
            if (done != null) expect(s.reps, lessThanOrEqualTo(done + 2));
            expect(s.weight == 120 && s.reps > 11, isFalse);
          }
        }
      }
    });

    test('goes light enough to be back in the range', () {
      final result = _suggest(
        [
          [(60, 5), (60, 4)],
        ],
        repMin: 10,
        repMax: 15,
      );
      // 60 x 5 is worth about 70, which is 10 reps at 52.5.
      expect(_pair(result.first), (50, 10));
      expect(result.first.reason, CoachReason.backOff);
      expect(
        result.skip(1).where((s) => s.weight == 60).map((s) => s.reps),
        everyElement(lessThanOrEqualTo(7)),
      );
    });

    test('does not offer a heavier weight with the reps of a lighter one', () {
      final result = _suggest(
        [
          [(30, 12), (35, 12)],
        ],
        today: [(30, 12)],
        repMin: 12,
        repMax: 20,
      );
      expect(result.any((s) => s.weight! >= 45), isFalse);
    });

    test('eases in on the first set only, then follows today', () {
      const days = <List<(double?, int)>>[
        [(100, 7), (105, 6), (100, 5)],
      ];
      final first = _suggest(days, daysSince: 200, repMin: 6, repMax: 8);
      expect(first.first.reason, CoachReason.easeIn);
      expect(first.first.weight, lessThanOrEqualTo(90));
      final second = _suggest(
        days,
        daysSince: 200,
        today: [(100, 6)],
        repMin: 6,
        repMax: 8,
      );
      expect(_pair(second.first), (100, 6));
      expect(second.map((s) => s.reason), isNot(contains(CoachReason.easeIn)));
    });

    test('holds for all sorts of lifters', () {
      final random = math.Random(1);
      for (var lifter = 0; lifter < 400; lifter++) {
        final step = [2.5, 5.0, 10.0][random.nextInt(3)];
        final low = 5 + random.nextInt(12);
        final high = low + random.nextInt(8);
        final start = step * (2 + random.nextInt(20));
        final noWeight = lifter % 8 == 0;
        List<(double?, int)> day() => [
          for (var i = 0; i <= random.nextInt(5); i++)
            (
              noWeight ? null : start + step * random.nextInt(4),
              1 + random.nextInt(high + 2),
            ),
        ];
        final days = [for (var i = 0; i <= random.nextInt(7); i++) day()];
        final today = random.nextBool() ? <(double?, int)>[] : day();
        final daysSince = random.nextBool() ? 4 : 100;
        final result = _suggest(
          days,
          today: today,
          daysSince: daysSince,
          repMin: low,
          repMax: high,
          step: step,
        );
        final why =
            '$days, today $today, $low-$high, $daysSince days: '
            '${_pairs(result)}';
        expect(result.length, inInclusiveRange(1, 3), reason: why);
        expect(_pairs(result).toSet(), hasLength(result.length), reason: why);

        final last = days.last;
        final here = last[math.min(today.length, last.length - 1)];
        final done = [...days.expand((day) => day), ...today];
        for (final s in result) {
          // At most two reps more than any earlier set suggests.
          final able = done
              .map((set) {
                if (noWeight) return set.$2.toDouble();
                return 30 * (set.$1! * (1 + set.$2 / 30) / s.weight! - 1);
              })
              .reduce(math.max);
          expect(s.reps, lessThanOrEqualTo(able + 2.01), reason: why);
          switch (s.reason) {
            case CoachReason.addReps:
              expect(s.weight, here.$1, reason: why);
              expect(s.reps, greaterThan(here.$2), reason: why);
            case CoachReason.repeat:
              expect(s.weight, here.$1, reason: why);
            case CoachReason.addWeight:
              final from = today.lastOrNull ?? here;
              expect(
                s.weight! > here.$1! || s.weight! > from.$1!,
                isTrue,
                reason: why,
              );
            case CoachReason.backOff:
              final from = today.lastOrNull ?? here;
              expect(
                s.weight! < here.$1! || s.weight! < from.$1!,
                isTrue,
                reason: why,
              );
            case CoachReason.easeIn:
              expect(today, isEmpty, reason: why);
              expect(daysSince, 100, reason: why);
            case CoachReason.followToday:
              expect(today, isNotEmpty, reason: why);
          }
        }
      }
    });
  });

  group('back-off', () {
    test('lightens after a day entirely below the range', () {
      final result = _suggest([
        [(100, 6), (100, 5)],
      ]);
      expect(_pair(result.first), (95, 8));
      expect(result.first.reason, CoachReason.backOff);
    });

    test('lightens after a set today below the range', () {
      final result = _suggest(
        [
          [(100, 9), (100, 8)],
        ],
        today: [(100, 6)],
      );
      expect(_pair(result.first), (95, 8));
      expect(result.first.reason, CoachReason.backOff);
    });
  });

  group('long break', () {
    test('eases in about a tenth lighter, even after a completed range', () {
      final result = _suggest([
        [(100, 12), (100, 12)],
      ], daysSince: 40);
      expect(_pair(result.first), (90, 12));
      expect(result.first.reason, CoachReason.easeIn);
    });

    test('stays at the eased weight for the next set', () {
      final result = _suggest(
        [
          [(100, 10), (100, 10)],
        ],
        daysSince: 40,
        today: [(90, 10)],
      );
      expect(_pair(result.first), (90, 10));
    });

    test('an ordinary gap changes nothing', () {
      final result = _suggest([
        [(100, 10), (100, 10)],
      ], daysSince: 14);
      expect(_pair(result.first), (100, 10));
    });
  });

  group('assisted lifts, where less weight is harder', () {
    test('progress takes assistance away', () {
      final result = _suggest([
        [(40, 12), (40, 12)],
      ], assisted: true);
      expect(_pair(result.first), (35, 8));
      expect(result.first.reason, CoachReason.addWeight);
    });

    test('backing off and easing in add assistance', () {
      final short = _suggest([
        [(40, 5), (40, 5)],
      ], assisted: true);
      expect(_pair(short.first), (45, 8));
      final rested = _suggest(
        [
          [(40, 10), (40, 10)],
        ],
        assisted: true,
        daysSince: 60,
      );
      expect(rested.first.weight, 45);
      expect(rested.first.reason, CoachReason.easeIn);
    });

    test('never goes below no assistance', () {
      final result = _suggest([
        [(5, 12), (5, 12)],
      ], assisted: true);
      expect(result.first.weight, 5);
      expect(result.first.reps, 13);
    });
  });

  group('bodyweight', () {
    test('has no weight and progresses by reps', () {
      final result = _suggest([
        [(null, 12), (null, 12)],
      ]);
      expect(result.every((s) => s.weight == null), isTrue);
      expect(result.first.reps, 13);
      expect(result.first.reason, CoachReason.addReps);
    });

    test('never gains a weight after a poor day or a break', () {
      for (final daysSince in [3, 90]) {
        final result = _suggest([
          [(null, 4), (null, 3)],
        ], daysSince: daysSince);
        expect(result, isNotEmpty);
        expect(result.every((s) => s.weight == null), isTrue);
      }
    });
  });

  group('first use', () {
    test('nothing known gives nothing', () {
      expect(_suggest([]), isEmpty);
    });

    test('after one set today, follows it', () {
      final result = _suggest([], today: [(50, 10)]);
      expect(_pairs(result), [(50.0, 10)]);
      expect(result.single.reason, CoachReason.followToday);
    });
  });

  group('odd input', () {
    test('ignores sets that cannot be real', () {
      final result = _suggest([
        [(double.nan, 5), (-20, 5), (double.infinity, 5), (100, 0), (100, 10)],
        [],
        [(100, -3)],
      ]);
      expect(_pair(result.first), (100, 10));
      expect(
        _suggest([
          [(100, 0)],
        ]),
        isEmpty,
      );
    });

    test('history out of order is put right', () {
      final history = _history([
        [(100, 8)],
        [(105, 8)],
        [(110, 9)],
      ]);
      final date = _start.add(const Duration(days: 9));
      final sorted = suggestNextSet(NextSetQuery(history: history, date: date));
      final jumbled = suggestNextSet(
        NextSetQuery(history: [history[2], history[0], history[1]], date: date),
      );
      expect(_pairs(jumbled), _pairs(sorted));
    });

    test('half a range, a backwards range and a useless one', () {
      const days = <List<(double?, int)>>[
        [(100, 12), (100, 12)],
      ];
      expect(_pair(_suggest(days, repMin: 12, repMax: 8).first), (105, 8));
      expect(_pair(_suggest(days, repMin: null).first), (105, 12));
      expect(_pair(_suggest(days, repMax: null, repMin: 15).first), (95, 15));
      expect(_pair(_suggest(days, repMin: 0, repMax: -1).first), (100, 12));
    });
  });

  group('weights the lifter can make', () {
    test('uses the given step', () {
      final result = _suggest([
        [(60, 12), (60, 12)],
      ], step: 2.5);
      expect(_pair(result.first), (62.5, 8));
    });

    test('a useless step is ignored', () {
      for (final step in [0.0, -5.0, double.nan, double.infinity]) {
        final result = _suggest([
          [(100, 12)],
        ], step: step);
        expect(result.first.weight, 105, reason: 'step $step');
      }
    });

    test('works out the step from the weights used', () {
      final result = _suggest([
        [(20, 12), (20, 12)],
        [(22, 12), (22, 12)],
        [(24, 12), (24, 12)],
      ], step: null);
      expect(result.first.weight, 26);
    });

    test('adds reps when no sensible step is known', () {
      for (final weight in [10.0, 11.34]) {
        final result = _suggest([
          [(weight, 12), (weight, 12)],
        ], step: null);
        expect(_pair(result.first), (weight, 13));
        expect(result.first.reason, CoachReason.addReps);
      }
    });

    test('every weight offered was used before or is whole steps away', () {
      final result = _suggest(
        [
          [(45, 10), (52.5, 8), (61.2, 8)],
          [(47.5, 10), (55, 8), (61.2, 8)],
          [(50, 10), (55, 8), (60, 8)],
        ],
        today: [(50, 10)],
        step: 2.5,
      );
      final used = {45.0, 47.5, 50.0, 52.5, 55.0, 60.0, 61.2};
      for (final suggestion in result) {
        final weight = suggestion.weight!;
        expect(
          used.contains(weight) || (weight / 2.5) % 1 == 0,
          isTrue,
          reason: '$weight',
        );
      }
    });
  });

  test('the same question always gets the same answer', () {
    final days = [
      for (var i = 0; i < 60; i++)
        <(double?, int)>[
          (60 + 2.5 * (i % 5), 8 + i % 4),
          (60 + 2.5 * (i % 5), 8 + i % 3),
          (50, 12),
        ],
    ];
    final first = _suggest(days, today: [(65, 9)]);
    for (var i = 0; i < 3; i++) {
      final again = _suggest(days, today: [(65, 9)]);
      expect(_pairs(again), _pairs(first));
      expect(again.map((s) => s.reason), first.map((s) => s.reason));
    }
  });
}

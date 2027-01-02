import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:quadrille/core/domain/enums.dart';
import 'package:quadrille/core/domain/rep_target.dart';
import 'package:quadrille/features/coach/data/coach_repository.dart';
import 'package:quadrille/features/coach/data/next_set_query.dart';
import 'package:quadrille/features/coach/domain/coach_models.dart';
import 'package:quadrille/features/session/domain/session_grid.dart';
import 'package:quadrille/features/templates/domain/template_exercise_draft.dart';

import 'coach_fixture.dart';

void main() {
  late CoachFixture f;
  setUp(() => f = CoachFixture());
  tearDown(() => f.close());

  Future<SessionGridRow> start(TemplateExerciseDraft draft) async {
    await f.seedTemplate([draft]);
    final id = await f.sessions.startFromTemplate(f.templateId);
    return (await f.sessions.readGrid(id)).single;
  }

  Future<NextSetQuery> query(SessionGridRow row, {int set = 0}) async {
    final entries = await CoachRepository(
      f.db,
    ).watchEntries(row.exercise.displayName).first;
    return nextSetQuery(
      row: row,
      set: row.sets[set],
      entries: entries,
      startedAt: DateTime.now(),
      now: DateTime(2026, 6),
    );
  }

  List<(double?, int)> plain(List<CoachSet> sets) => [
    for (final set in sets) (set.weight, set.reps),
  ];

  test(
    'history is oldest first and skips warm-ups and open workouts',
    () async {
      await f.workout(DateTime(2026, 2), {
        'BENCH press': [lift(105, 6)],
      });
      await f.workout(DateTime(2026), {
        'Bench Press': [
          lift(45, 10, status: SetStatus.warmup),
          lift(100, 8),
          lift(100, 7),
        ],
      });
      await f.workout(DateTime(2026, 3), {
        'Bench Press': [lift(200, 1)],
      }, status: SessionStatus.active);
      final result = await query(await start(row('Bench Press', '1')));

      expect([for (final day in result.history) day.date.month], [1, 2]);
      expect(plain(result.history.first.sets), [(100, 8), (100, 7)]);
      expect(plain(result.history.last.sets), [(105, 6)]);
      expect((result.repMin, result.repMax), (6, 8));
      expect(result.weightStep, isNull);
      expect(result.assisted, isFalse);
    },
  );

  test('weights convert to the unit entered today', () async {
    await f.workout(DateTime(2026), {
      'Bench Press': [lift(50, 8)],
    }, unit: WeightUnit.kg);
    final result = await query(await start(row('Bench Press', '1')));
    expect(plain(result.history.single.sets), [(110.23, 8)]);
    expect(result.weightStep, 5);
  });

  test(
    'machine settings keep their number and never mix with weights',
    () async {
      await f.workout(
        DateTime(2026),
        {
          'Chest Press': [lift(7, 10)],
        },
        unit: WeightUnit.kg,
        loadKind: LoadKind.machineSetting,
      );
      await f.workout(DateTime(2026, 2), {
        'Chest Press': [lift(120, 10)],
      });
      final result = await query(
        await start(row('Chest Press', '1', loadKind: LoadKind.machineSetting)),
      );
      expect(plain(result.history.single.sets), [(7, 10)]);
      expect(result.weightStep, isNull);
    },
  );

  test('left/right sets count the weaker side', () async {
    await f.workout(DateTime(2026), {
      'Lunge': [lift(30, null, left: 10, right: 8), lift(30, null, left: 9)],
    }, unilateral: true);
    final result = await query(
      await start(row('Lunge', '1', unilateral: true)),
    );
    expect(plain(result.history.single.sets), [(30, 8), (30, 9)]);
  });

  test('timed sets are not reps, and holds get no suggestion', () async {
    await f.workout(DateTime(2026), {
      'Carry': [lift(50, 40)],
    }, holdSeconds: 40);
    final reps = await start(row('Carry', '1'));
    expect((await query(reps)).history, isEmpty);
    expect(acceptsSuggestion(reps, reps.sets.first), isTrue);

    final hold = await start(
      row('Carry', '1', target: RepTarget.duration(30, 40)),
    );
    expect(acceptsSuggestion(hold, hold.sets.first), isFalse);
  });

  test(
    'unloaded sets have no weight; a blank among weights is dropped',
    () async {
      await f.workout(DateTime(2026), {
        'Pull-Up': [lift(null, 9)],
        'Row': [lift(null, 9), lift(80, 8)],
      }, loadKind: LoadKind.bodyweight);
      final pullUp = await query(
        await start(row('Pull-Up', '1', loadKind: LoadKind.bodyweight)),
      );
      expect(plain(pullUp.history.single.sets), [(null, 9)]);

      await f.workout(DateTime(2026, 2), {
        'Row': [lift(null, 9), lift(80, 8)],
      });
      final rowing = await query(await start(row('Row', '1')));
      expect(plain(rowing.history.single.sets), [(80, 8)]);
    },
  );

  test(
    'habits split exercises by name and measure, before today only',
    () async {
      await f.workout(DateTime(2026), {
        'Bench': [lift(100, 8)],
        'Row': [lift(80, 8)],
      });
      await f.workout(DateTime(2026, 2), {
        'BENCH': [lift(105, 6)],
      });
      await f.workout(DateTime(2026, 2, 2), {
        'Row': [lift(6, 10)],
      }, loadKind: LoadKind.machineSetting);
      await f.workout(DateTime(2026, 5), {
        'Row': [lift(200, 1)],
      });
      final histories = habitHistories(
        entries: await CoachRepository(f.db).readHabitEntries(),
        startedAt: DateTime(2026, 4),
        unit: WeightUnit.lb,
      );
      expect(
        {
          for (final days in histories)
            [for (final day in days) ...plain(day.sets)].toString(),
        },
        {
          [(100.0, 8), (105.0, 6)].toString(),
          [(80.0, 8)].toString(),
          [(6.0, 10)].toString(),
        },
      );
    },
  );

  test('sets done today come in order and leave out the set itself', () async {
    var current = await start(row('Bench Press', '1'));
    await f.sessions.saveSet(current.sets[1].id, weight: 100, reps: 8, rpe: 9);
    await f.sessions.saveSet(
      current.sets[2].id,
      weight: 60,
      reps: 3,
      status: SetStatus.skipped,
    );
    current = (await f.sessions.readGrid(current.exercise.sessionId)).single;
    final next = await query(current);
    expect(plain(next.today), [(100, 8)]);
    expect(next.today.single.rpe, 9);
    expect((await query(current, set: 1)).today, isEmpty);

    expect(acceptsSuggestion(current, current.sets[0]), isTrue);
    expect(acceptsSuggestion(current, current.sets[1]), isFalse);
    expect(acceptsSuggestion(current, current.sets[2]), isFalse);
    final typed = current.sets[0].copyWith(reps: const Value(5));
    expect(acceptsSuggestion(current, typed), isFalse);
  });
}

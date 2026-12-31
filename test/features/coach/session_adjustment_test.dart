import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quadrille/core/database/database.dart';
import 'package:quadrille/core/domain/enums.dart';
import 'package:quadrille/core/domain/rep_target.dart';
import 'package:quadrille/core/providers.dart';
import 'package:quadrille/features/coach/data/coach_repository.dart';
import 'package:quadrille/features/coach/exercise_adjusting.dart';
import 'package:quadrille/features/exercises/data/exercise_repository.dart';
import 'package:quadrille/features/session/domain/session_grid.dart';
import 'package:quadrille/features/session/domain/session_plan.dart';
import 'package:quadrille/features/session/session_providers.dart';

import 'coach_fixture.dart';

void main() {
  late CoachFixture f;
  setUp(() => f = CoachFixture());
  tearDown(() => f.close());

  Future<List<SessionGridRow>> grid(String sessionId) =>
      f.sessions.readGrid(sessionId);

  List<String> names(List<SessionGridRow> rows) => [
    for (final row in rows) row.exercise.displayName,
  ];

  group('starting with a plan', () {
    test('snapshots only the planned rows, order, sets and groups', () async {
      final [bench, squat, fly, raise] = await f.seedTemplate([
        row('Bench', '1'),
        row('Squat', '2'),
        row('Fly', '3'),
        row('Raise', '4'),
      ]);
      final before = await f.templates.watchExercises(f.templateId).first;
      final id = await f.sessions.startPlanned(f.templateId, [
        SessionPlanEntry(templateExerciseId: raise.id, sets: 3),
        SessionPlanEntry(
          templateExerciseId: bench.id,
          sets: 2,
          supersetGroup: 'coach-1',
          restSeconds: 10,
        ),
        SessionPlanEntry(
          templateExerciseId: squat.id,
          sets: 2,
          supersetGroup: 'coach-1',
        ),
        const SessionPlanEntry(templateExerciseId: 'deleted since', sets: 2),
      ]);
      final rows = await grid(id);
      expect(names(rows), ['Raise', 'Bench', 'Squat']);
      expect([for (final r in rows) r.exercise.orderLabel], ['1', '2A', '2B']);
      expect(
        [for (final r in rows) r.exercise.supersetGroup],
        [null, '2', '2'],
      );
      expect([for (final r in rows) r.sets.length], [3, 2, 2]);
      expect([for (final r in rows) r.exercise.plannedSets], [3, 2, 2]);
      expect(
        [for (final r in rows) r.exercise.plannedRestSeconds],
        [90, 10, 90],
      );
      expect(await f.templates.watchExercises(f.templateId).first, before);

      // What was left out is a miss for the next plan.
      for (final set in rows.expand((r) => r.sets)) {
        await f.sessions.saveSet(set.id, weight: 50, reps: 8);
      }
      await f.sessions.completeSession(id);
      final next = await CoachRepository(f.db).readPlanInputs(f.templateId);
      expect(
        {for (final e in next.exercises) e.id: e.missedInARow},
        {bench.id: 0, squat.id: 0, fly.id: 1, raise.id: 0},
      );
    });

    test('a plan with nothing left to do starts no workout', () async {
      await f.seedTemplate([row('Bench', '1')]);
      await expectLater(
        f.sessions.startPlanned(f.templateId, const [
          SessionPlanEntry(templateExerciseId: 'gone', sets: 3),
        ]),
        throwsStateError,
      );
      expect(await f.sessions.watchActiveSession().first, isNull);
    });
  });

  group('swap', () {
    test('replaces an unstarted exercise in this session only', () async {
      await f.seedTemplate([row('Bench', '1'), row('Fly', '2')]);
      final template = await f.templates.watchExercises(f.templateId).first;
      final id = await f.sessions.startFromTemplate(f.templateId);
      final bench = (await grid(id)).first;
      await f.sessions.saveSet(
        bench.sets.first.id,
        weight: 100,
        status: SetStatus.skipped,
      );
      expect(
        await f.sessions.swapExercise(
          bench.exercise.id,
          displayName: 'Dumbbell Press',
          loadKind: LoadKind.externalWeight,
          isUnilateral: true,
        ),
        isTrue,
      );
      final rows = await grid(id);
      final swapped = rows.first.exercise;
      expect(names(rows), ['Dumbbell Press', 'Fly']);
      expect(swapped.sourceTemplateExerciseId, isNull);
      expect(swapped.isUnilateral, isTrue);
      expect((swapped.repMin, swapped.repMax), (6, 8));
      expect(rows.first.sets, hasLength(3));
      expect(rows.first.sets.every((s) => s.weight == null), isTrue);
      expect(
        rows.first.sets.every((s) => s.status == SetStatus.pending),
        isTrue,
      );
      expect(await f.templates.watchExercises(f.templateId).first, template);
    });

    test('brings the replacement\'s own rep target and rest', () async {
      await f.seedTemplate([
        row('Bench', '1'),
        row('Row', '2A'),
        row('Curl', '2B'),
      ]);
      final id = await f.sessions.startFromTemplate(f.templateId);
      final before = await grid(id);
      for (final target in before.take(2)) {
        await f.sessions.swapExercise(
          target.exercise.id,
          displayName: 'Push-Up ${target.exercise.orderLabel}',
          loadKind: LoadKind.bodyweight,
          isUnilateral: false,
          repMin: 12,
          repMax: 20,
          restSeconds: 45,
        );
      }
      final [alone, paired, _] = await grid(id);
      expect((alone.exercise.repMin, alone.exercise.repMax), (12, 20));
      expect(alone.exercise.plannedRestSeconds, 45);
      expect((paired.exercise.repMin, paired.exercise.repMax), (12, 20));
      expect(
        paired.exercise.plannedRestSeconds,
        before[1].exercise.plannedRestSeconds,
      );
    });

    test('drops a target the replacement cannot measure', () async {
      await f.seedTemplate([
        row('Plank', '1', target: RepTarget.duration(30, 60)),
      ]);
      final id = await f.sessions.startFromTemplate(f.templateId);
      await f.sessions.swapExercise(
        (await grid(id)).single.exercise.id,
        displayName: 'Cable Crunch',
        loadKind: LoadKind.externalWeight,
        isUnilateral: false,
      );
      final swapped = (await grid(id)).single;
      expect(swapped.isDurationBased, isFalse);
      expect(swapped.target.isEmpty, isTrue);
    });

    test('leaves untouched sets alone for another device', () async {
      await f.seedTemplate([row('Bench', '1')]);
      final id = await f.sessions.startFromTemplate(f.templateId);
      await f.db
          .update(f.db.setEntries)
          .write(SetEntriesCompanion(updatedAt: Value(DateTime(2020))));
      await f.sessions.swapExercise(
        (await grid(id)).single.exercise.id,
        displayName: 'Dumbbell Press',
        loadKind: LoadKind.externalWeight,
        isUnilateral: false,
      );
      // A newer blank row would win over a set logged on the other device.
      expect(
        (await grid(id)).single.sets.map((s) => s.updatedAt),
        everyElement(DateTime(2020)),
      );
    });

    test('a hold last logged with a rep load kind stays a hold', () async {
      final catalog = ExerciseRepository(f.db);
      for (final name in ['Crunch', 'Plank']) {
        await catalog.create(name: name, category: ExerciseCategory.core);
      }
      await f.workout(
        DateTime(2026),
        {
          'Plank': [lift(null, 45)],
        },
        loadKind: LoadKind.bodyweight,
        holdSeconds: 40,
      );
      await f.seedTemplate([row('Crunch', '1')]);
      final id = await f.sessions.startFromTemplate(f.templateId);
      final crunch = (await grid(id)).single.exercise.id;
      final container = ProviderContainer(
        overrides: [databaseProvider.overrideWithValue(f.db)],
      );
      addTearDown(container.dispose);
      final option = (await CoachRepository(
        f.db,
      ).readSwapOptions(crunch)).options.single;
      final opening = container
          .read(exerciseAdjustingProvider)
          .open(sessionId: id, sessionExerciseId: crunch);
      expect(await opening.swap(option), ExerciseAdjustingState.succeeded);
      final swapped = (await grid(id)).single;
      expect(swapped.isDurationBased, isTrue);
      expect(swapped.exercise.durationMinSeconds, 40);
      expect(swapped.exercise.repMin, isNull);
    });

    test('is refused once a set is done or the workout has ended', () async {
      await f.seedTemplate([row('Bench', '1'), row('Fly', '2')]);
      final id = await f.sessions.startFromTemplate(f.templateId);
      final rows = await grid(id);
      Future<bool> swap(SessionGridRow row) => f.sessions.swapExercise(
        row.exercise.id,
        displayName: 'Dips',
        loadKind: LoadKind.bodyweight,
        isUnilateral: false,
      );
      await f.sessions.saveSet(rows.first.sets.last.id, weight: 100, reps: 8);
      expect(await swap(rows.first), isFalse);
      expect(
        await f.sessions.postponeExercise(rows.first.exercise.id),
        isFalse,
      );
      await f.sessions.completeSession(id);
      expect(await swap(rows.last), isFalse);
      expect(names(await grid(id)), ['Bench', 'Fly']);
    });
  });

  group('do it later', () {
    Future<String> start(List<String> orders) async {
      await f.seedTemplate([for (final o in orders) row('E$o', o)]);
      return f.sessions.startFromTemplate(f.templateId);
    }

    Future<bool> postpone(String id, String name) async =>
        f.sessions.postponeExercise(
          (await grid(
            id,
          )).firstWhere((r) => r.exercise.displayName == name).exercise.id,
        );

    test(
      'moves behind the next exercise and is recommended after it',
      () async {
        final id = await start(['1', '2', '3']);
        expect(await postpone(id, 'E1'), isTrue);
        final rows = await grid(id);
        expect(names(rows), ['E2', 'E1', 'E3']);
        expect(nextPendingSessionSet(rows)!.exercise.displayName, 'E2');
        expect(await postpone(id, 'E3'), isFalse);
      },
    );

    test('jumps over exercises that are already finished', () async {
      final id = await start(['1', '2', '3']);
      for (final set in (await grid(id))[1].sets) {
        await f.sessions.saveSet(set.id, weight: 50, reps: 8);
      }
      expect(await postpone(id, 'E1'), isTrue);
      expect(names(await grid(id)), ['E2', 'E3', 'E1']);
    });

    test('never splits another superset', () async {
      final id = await start(['1', '2A', '2B', '3']);
      expect(await postpone(id, 'E1'), isTrue);
      expect(names(await grid(id)), ['E2A', 'E2B', 'E1', 'E3']);
    });

    test('changes places with its partner, then leaves the superset', () async {
      final id = await start(['1A', '1B', '2']);
      expect(await postpone(id, 'E1A'), isTrue);
      expect(names(await grid(id)), ['E1B', 'E1A', 'E2']);
      expect((await grid(id))[1].exercise.supersetGroup, '1');
      expect(await postpone(id, 'E1A'), isTrue);
      final rows = await grid(id);
      expect(names(rows), ['E1B', 'E2', 'E1A']);
      expect(rows.last.exercise.supersetGroup, isNull);
    });
  });

  test('leaving a planned pair brings back the full rests', () async {
    final [bench, squat, _] = await f.seedTemplate([
      row('Bench', '1', rest: 90),
      row('Squat', '2', rest: 120),
      row('Fly', '3'),
    ]);
    final rows = await f.templates.watchExercises(f.templateId).first;
    final id = await f.sessions.startPlanned(f.templateId, [
      for (final paired in [bench, squat])
        SessionPlanEntry(
          templateExerciseId: paired.id,
          sets: 3,
          supersetGroup: 'coach-1',
          restSeconds: 10,
        ),
      SessionPlanEntry(templateExerciseId: rows.last.id, sets: 3),
    ]);
    // Within the pair the short rests still hold.
    await f.sessions.postponeExercise((await grid(id)).first.exercise.id);
    expect(
      [for (final r in await grid(id)) r.exercise.plannedRestSeconds],
      [10, 10, 90],
    );
    await f.sessions.postponeExercise((await grid(id))[1].exercise.id);
    expect(
      {
        for (final r in await grid(id))
          r.exercise.displayName: r.exercise.plannedRestSeconds,
      },
      {'Squat': 120, 'Fly': 90, 'Bench': 90},
    );
  });

  for (final later in [true, false]) {
    test('a skipped set does not hold the next set after '
        '${later ? 'do it later' : 'a swap'}', () async {
      await f.seedTemplate([row('Bench', '1'), row('Fly', '2')]);
      final id = await f.sessions.startFromTemplate(f.templateId);
      final container = ProviderContainer(
        overrides: [databaseProvider.overrideWithValue(f.db)],
      );
      addTearDown(container.dispose);
      final bench = (await grid(id)).first;
      final logged = container.read(sessionSetControllerProvider(id).notifier);
      await logged
          .bind(exercise: bench.exercise, set: bench.sets.first)
          .save(status: SetStatus.skipped);
      final opening = container
          .read(exerciseAdjustingProvider)
          .open(sessionId: id, sessionExerciseId: bench.exercise.id);
      if (later) {
        await opening.postpone();
      } else {
        await opening.swap(
          const SwapOption(
            name: 'Dumbbell Press',
            category: ExerciseCategory.push,
            loadKind: LoadKind.externalWeight,
            isUnilateral: false,
          ),
        );
      }
      final next = nextPendingSessionSet(
        await grid(id),
        after: container.read(sessionSetControllerProvider(id)),
      )!;
      expect(
        (next.exercise.displayName, next.set.setNumber),
        (later ? 'Fly' : 'Dumbbell Press', 1),
      );
    });
  }

  test('an opening from a retired profile changes nothing', () async {
    await f.seedTemplate([row('Bench', '1'), row('Fly', '2')]);
    final id = await f.sessions.startFromTemplate(f.templateId);
    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(f.db)],
    );
    addTearDown(container.dispose);
    final opening = container
        .read(exerciseAdjustingProvider)
        .open(
          sessionId: id,
          sessionExerciseId: (await grid(id)).first.exercise.id,
        );
    container.read(currentProfileProvider.notifier).set('other');
    container.read(currentProfileProvider.notifier).set(localProfileName);
    expect(await opening.postpone(), ExerciseAdjustingState.superseded);
    expect(names(await grid(id)), ['Bench', 'Fly']);

    final current = container
        .read(exerciseAdjustingProvider)
        .open(
          sessionId: id,
          sessionExerciseId: (await grid(id)).first.exercise.id,
        );
    expect(await current.postpone(), ExerciseAdjustingState.succeeded);
    expect(names(await grid(id)), ['Fly', 'Bench']);
  });
}

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:quadrille/core/database/database.dart';
import 'package:quadrille/core/domain/enums.dart';
import 'package:quadrille/core/domain/rep_target.dart';
import 'package:quadrille/features/coach/data/coach_repository.dart';
import 'package:quadrille/features/exercises/data/exercise_repository.dart';

import 'coach_fixture.dart';

void main() {
  late CoachFixture f;
  late CoachRepository coach;
  setUp(() {
    f = CoachFixture();
    coach = CoachRepository(f.db);
  });
  tearDown(() => f.close());

  Future<Map<String, int>> misses() async => {
    for (final e in (await coach.readPlanInputs(f.templateId)).exercises)
      e.name: e.missedInARow,
  };

  test('misses count back to the last workout that did the exercise', () async {
    final [bench, fly, raise] = await f.seedTemplate([
      row('Bench', '1'),
      row('Fly', '2'),
      row('Raise', '3'),
    ]);
    expect(await misses(), {'Bench': 0, 'Fly': 0, 'Raise': 0});

    Future<void> done(int month, Map<String, List<Logged>> sets) => f.workout(
      DateTime(2026, month),
      sets,
      template: f.templateId,
      sources: {'Bench': bench.id, 'Fly': fly.id, 'Raise': raise.id},
    );
    await done(1, {
      'Bench': [lift(100, 8)],
      'Fly': [lift(20, 12)],
      'Raise': [lift(10, 12)],
    });
    // Skipped entirely, then absent from the session altogether.
    await done(2, {
      'Bench': [lift(100, 8)],
      'Fly': [lift(20, 12)],
      'Raise': [lift(null, null, status: SetStatus.skipped)],
    });
    await done(3, {
      'Bench': [lift(100, 8), lift(null, null, status: SetStatus.pending)],
    });
    expect(await misses(), {'Bench': 0, 'Fly': 1, 'Raise': 2});
  });

  test('an exercise swapped back in is not a miss', () async {
    await f.seedTemplate([row('Bench', '1')]);
    await f.workout(DateTime(2026), {
      'bench': [lift(100, 8)],
    }, template: f.templateId);
    expect(await misses(), {'Bench': 0});
  });

  test('live sets do not reload earlier history', () async {
    await f.workout(DateTime(2026), {
      'Bench': [lift(100, 8)],
    });
    await f.seedTemplate([row('Bench', '1')]);
    final id = await f.sessions.startFromTemplate(f.templateId);
    final set = (await f.sessions.readGrid(id)).single.sets.first;
    final counts = <int>[];
    final subscription = coach
        .watchEntries('Bench')
        .listen((entries) => counts.add(entries.length));
    Future<void> settle() =>
        Future<void>.delayed(const Duration(milliseconds: 100));
    await settle();
    await f.sessions.saveSet(set.id, weight: 105, reps: 8);
    await settle();
    expect(counts, [1]);
    await f.sessions.completeSession(id);
    await settle();
    expect(counts, [1, 2]);
    // A correction synced from another device, older than the newest row.
    await (f.db.update(
      f.db.setEntries,
    )..where((s) => s.id.equals(set.id))).write(
      SetEntriesCompanion(
        weight: const Value(110),
        updatedAt: Value(set.updatedAt.add(const Duration(seconds: -9))),
      ),
    );
    await settle();
    expect(counts, [1, 2, 2]);
    await subscription.cancel();
  });

  test('misses ignore other templates and workouts before the row', () async {
    await f.seedTemplate([row('Bench', '1')], created: DateTime(2026, 3));
    await f.workout(DateTime(2026, 2), {
      'Row': [lift(80, 8)],
    }, template: f.templateId);
    await f.workout(DateTime(2026, 4), {
      'Row': [lift(80, 8)],
    });
    expect(await misses(), {'Bench': 0});
    await f.workout(DateTime(2026, 5), {
      'Row': [lift(80, 8)],
    }, template: f.templateId);
    expect(await misses(), {'Bench': 1});
  });

  test(
    'inputs carry categories, holds and a pace of one without history',
    () async {
      final id = await ExerciseRepository(
        f.db,
      ).create(name: 'Bench', category: ExerciseCategory.push);
      await ExerciseRepository(
        f.db,
      ).create(name: 'Plank', category: ExerciseCategory.core);
      await f.seedTemplate([
        row('My bench', '1', exerciseId: id),
        row('plank', '2', target: RepTarget.duration(30, 60)),
        row('Mystery', '3'),
      ]);
      final inputs = await coach.readPlanInputs(f.templateId);
      expect(
        [for (final e in inputs.exercises) e.category],
        ['push', 'core', null],
      );
      expect(
        [for (final e in inputs.exercises) e.durationSeconds],
        [null, 45, null],
      );
      expect(inputs.pace, 1);
    },
  );

  test('pace ends at the last set, not at a late Finish', () async {
    final id = await f.workout(DateTime(2026), {
      'Bench': [for (var i = 0; i < 10; i++) lift(100, 8)],
    });
    await (f.db.update(
      f.db.workoutSessions,
    )..where((s) => s.id.equals(id))).write(
      WorkoutSessionsCompanion(completedAt: Value(DateTime(2026, 1, 1, 9))),
    );
    final entries = await coach.watchEntries('Bench').first;
    expect(workoutPace(entries).actual, const Duration(minutes: 20));
    expect(workoutPace(entries).estimate, greaterThan(Duration.zero));
  });

  test('swaps stay in the category, with done exercises first', () async {
    final catalog = ExerciseRepository(f.db);
    for (final name in ['Bench', 'Dips', 'Fly', 'Press', 'Push-Up']) {
      await catalog.create(name: name, category: ExerciseCategory.push);
    }
    await catalog.create(name: 'Squat', category: ExerciseCategory.legs);
    final archived = await catalog.create(
      name: 'Old press',
      category: ExerciseCategory.push,
    );
    await catalog.archive(archived);
    await f.workout(DateTime(2026), {
      'press': [lift(60, 8)],
    }, unilateral: true);
    await f.workout(DateTime(2026, 2), {
      'Push-Up': [lift(null, 20)],
    });
    await f.seedTemplate([row('Bench', '1'), row('Dips', '2')]);
    final id = await f.sessions.startFromTemplate(f.templateId);
    final bench = (await f.sessions.readGrid(id)).first.exercise;

    final result = await coach.readSwapOptions(bench.id);
    expect(result.category, ExerciseCategory.push);
    expect(
      [for (final o in result.options) o.name],
      ['Push-Up', 'Press', 'Fly'],
    );
    expect(result.options[1].isUnilateral, isTrue);
    expect(result.options.last.lastDone, isNull);
  });

  test('an exercise without a category can swap to anything', () async {
    await ExerciseRepository(f.db).create(name: 'Squat');
    await f.seedTemplate([row('Mystery', '1')]);
    final id = await f.sessions.startFromTemplate(f.templateId);
    final exercise = (await f.sessions.readGrid(id)).single.exercise;
    final result = await coach.readSwapOptions(exercise.id);
    expect(result.category, isNull);
    expect(result.options.map((o) => o.name), contains('Squat'));
  });
}

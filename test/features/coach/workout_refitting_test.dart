import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quadrille/core/database/database.dart';
import 'package:quadrille/core/database/workout_rows.dart';
import 'package:quadrille/core/domain/enums.dart';
import 'package:quadrille/core/providers.dart';
import 'package:quadrille/features/coach/data/coach_repository.dart';
import 'package:quadrille/features/coach/data/work_left.dart';
import 'package:quadrille/features/coach/workout_refitting.dart';
import 'package:quadrille/features/session/domain/session_grid.dart';
import 'package:quadrille/features/session/domain/session_plan.dart';
import 'package:quadrille/features/session/session_time_limit.dart';

import 'coach_fixture.dart';

void main() {
  late CoachFixture f;
  setUp(() => f = CoachFixture());
  tearDown(() => f.close());

  Future<List<SessionGridRow>> grid(String id) => f.sessions.readGrid(id);

  Future<Map<String, List<int>>> shown(String id) async => {
    for (final row in await grid(id))
      row.exercise.displayName: [for (final set in row.sets) set.setNumber],
  };

  Future<String> start(List<String> names) async {
    await f.seedTemplate([
      for (final (index, name) in names.indexed) row(name, '${index + 1}'),
    ]);
    return f.sessions.startFromTemplate(f.templateId);
  }

  ProviderContainer container() {
    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(f.db)],
    );
    addTearDown(container.dispose);
    return container;
  }

  Future<Set<String>> waiting(String id, String name, int from) async => {
    for (final row in await grid(id))
      if (row.exercise.displayName == name)
        for (final set in row.sets.skip(from)) set.id,
  };

  test('the opening lift gets two sets before anything else', () async {
    await f.seedTemplate([
      row('Bench', '1', sets: 4, rest: 180),
      for (final order in ['2A', '2B', '3A', '3B', '4A', '4B'])
        row('E$order', order),
    ]);
    final id = await f.sessions.startFromTemplate(f.templateId);
    final bench = (await grid(id)).first.sets;
    await f.sessions.saveSet(bench.first.id, weight: 100, reps: 8);
    final rows = await grid(id);
    final left = WorkLeft.of(
      rows,
      await CoachRepository(f.db).readPlanInputs(f.templateId),
    );
    final short = [
      for (var minutes = 8; minutes <= 45; minutes++)
        if (left.setsToRemove(left.fit(Duration(minutes: minutes)))
            case final gone
            when rows.first.sets.where((s) => !gone.contains(s.id)).length < 2)
          minutes,
    ];
    expect(short, isEmpty);
  });

  test('leaves completed sets alone and tombstones the rest', () async {
    final id = await start(['Bench', 'Fly', 'Raise']);
    final bench = (await grid(id)).first;
    await f.sessions.saveSet(bench.sets.first.id, weight: 100, reps: 8);
    final trim = await f.sessions.trimSession(id, {
      for (final set in bench.sets) set.id,
      ...await waiting(id, 'Fly', 0),
      ...await waiting(id, 'Raise', 2),
    });
    expect(await shown(id), {
      'Bench': [1],
      'Raise': [1, 2],
    });
    expect(trim!.exerciseIds, hasLength(1));
    // Synced like every other deletion: rows stay, with a newer timestamp.
    final gone = [
      for (final set in await f.db.select(f.db.setEntries).get())
        if (set.deletedAt != null) set,
    ];
    expect(gone, hasLength(2 + 3 + 1));
    expect(gone.every((s) => s.updatedAt == s.deletedAt), isTrue);
    expect(gone.every((s) => s.updatedAt.isAfter(s.createdAt)), isTrue);

    // Leaving it out is a miss next time.
    await f.sessions.completeSession(id);
    final next = await CoachRepository(f.db).readPlanInputs(f.templateId);
    expect(
      {for (final e in next.exercises) e.name: e.missedInARow},
      {'Bench': 0, 'Fly': 1, 'Raise': 1},
    );
  });

  test('a set logged or skipped since the preview is never deleted', () async {
    final id = await start(['Bench', 'Fly', 'Raise']);
    final chosen = {
      ...await waiting(id, 'Fly', 0),
      ...await waiting(id, 'Raise', 1),
    };
    final rows = await grid(id);
    await f.sessions.saveSet(rows[1].sets[1].id, weight: 20, reps: 12);
    await f.sessions.saveSet(rows[2].sets[1].id, status: SetStatus.skipped);
    await f.sessions.trimSession(id, chosen);
    expect(await shown(id), {
      'Bench': [1, 2, 3],
      'Fly': [2],
      'Raise': [1, 2],
    });
  });

  test('undo puts back exactly what went, and wins over the sync', () async {
    final id = await start(['Bench', 'Fly']);
    final before = await shown(id);
    final elsewhere = await waiting(id, 'Bench', 2);
    await f.sessions.deleteSet(elsewhere.single);
    final trim = (await f.sessions.trimSession(id, {
      ...await waiting(id, 'Bench', 1),
      ...await waiting(id, 'Fly', 0),
    }))!;
    final synced = await WorkoutRows(f.db).exportSyncPayload();
    expect(await f.sessions.undoTrim(trim), isTrue);
    before['Bench'] = [1, 2];
    expect(await shown(id), before);
    await WorkoutRows(f.db).merge(synced);
    expect(await shown(id), before);
  });

  test('is refused once the workout has ended', () async {
    final id = await start(['Bench', 'Fly']);
    final fly = await waiting(id, 'Fly', 0);
    final trim = (await f.sessions.trimSession(id, {fly.last}))!;
    await f.sessions.completeSession(id);
    expect(await f.sessions.trimSession(id, fly), isNull);
    expect(await f.sessions.undoTrim(trim), isFalse);
    expect((await shown(id))['Fly'], [1, 2]);
  });

  test('a planned partner left alone gets its full rest back', () async {
    final [bench, squat] = await f.seedTemplate([
      row('Bench', '1'),
      row('Squat', '2', rest: 120),
    ]);
    final id = await f.sessions.startPlanned(f.templateId, [
      for (final paired in [bench, squat])
        SessionPlanEntry(
          templateExerciseId: paired.id,
          sets: 3,
          supersetGroup: 'coach-1',
          restSeconds: 10,
        ),
    ]);
    Future<List<int>> rests() async => [
      for (final row in await grid(id)) row.exercise.plannedRestSeconds,
    ];
    final trim = await f.sessions.trimSession(
      id,
      await waiting(id, 'Bench', 0),
    );
    expect(await rests(), [120]);
    await f.sessions.undoTrim(trim!);
    expect(await rests(), [10, 10]);
  });

  test("measures today's pace without the warm-up", () async {
    final id = await start(['Bench', 'Fly']);
    final begun = DateTime(2026, 3, 1, 10);
    // Half an hour of warming up, then sets five minutes apart: each takes
    // 41 s plus 90 s of rest in the time model.
    for (final (index, set) in (await grid(id)).first.sets.indexed) {
      await f.sessions.saveSet(set.id, weight: 100, reps: 8);
      await (f.db.update(
        f.db.setEntries,
      )..where((s) => s.id.equals(set.id))).write(
        SetEntriesCompanion(
          completedAt: Value(begun.add(Duration(minutes: 30 + 5 * index))),
        ),
      );
    }
    final rows = await grid(id);
    final today = paceSoFar(rows);
    expect(today.actual, const Duration(minutes: 10));
    expect(today.estimate, const Duration(seconds: 2 * (41 + 90)));
    final left = WorkLeft.of(
      rows,
      const WorkoutPlanInputs(exercises: [], pace: 1),
    );
    expect(left.exercises.map((e) => e.name), ['Fly']);
    expect(left.pace, greaterThan(1.2));
    expect(left.setsToRemove(left.fit(null)), isEmpty);
    expect(
      left.setsToRemove(left.fit(const Duration(minutes: 5))),
      await waiting(id, 'Fly', 2),
    );
  });

  test('an opening follows its profile and keeps the time limit', () async {
    final id = await start(['Bench', 'Fly']);
    final fly = await waiting(id, 'Fly', 0);
    final c = container();
    final retired = c.read(workoutRefittingProvider).open(id);
    c.read(currentProfileProvider.notifier).set('other');
    c.read(currentProfileProvider.notifier).set(localProfileName);
    const limit = Duration(minutes: 20);
    expect(
      await retired.apply(fly, limit: limit),
      WorkoutRefitState.superseded,
    );
    expect(await shown(id), hasLength(2));

    c
        .read(sessionTimeLimitsProvider.notifier)
        .set(id, const Duration(minutes: 45));
    SessionTimeLimit known() => c.read(sessionTimeLimitsProvider)[id]!;
    final opening = c.read(workoutRefittingProvider).open(id);
    expect(await opening.apply(fly, limit: limit), WorkoutRefitState.succeeded);
    expect(await shown(id), hasLength(1));
    expect((known().limit, known().quiet), (limit, false));
    final undoing = c.read(workoutRefittingProvider).open(id);
    expect(await undoing.undo(opening.applied!), WorkoutRefitState.succeeded);
    expect(await shown(id), hasLength(2));
    // Asked for the longer workout, so it is not mentioned again.
    expect((known().limit.inMinutes, known().quiet), (45, true));
  });
}

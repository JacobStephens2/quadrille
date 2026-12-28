import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quadrille/core/database/database.dart';
import 'package:quadrille/core/domain/enums.dart';
import 'package:quadrille/core/domain/rep_target.dart';
import 'package:quadrille/features/session/data/session_repository.dart';
import 'package:quadrille/features/templates/data/template_repository.dart';
import 'package:quadrille/features/templates/domain/template_exercise_draft.dart';

void main() {
  late QuadrilleDatabase db;
  late TemplateRepository templates;
  late SessionRepository sessions;

  setUp(() {
    db = QuadrilleDatabase.forTesting(NativeDatabase.memory());
    templates = TemplateRepository(db);
    sessions = SessionRepository(db);
  });
  tearDown(() => db.close());

  test('logWorkout saves a description directly to History', () async {
    await expectLater(sessions.logWorkout(' \n\t '), throwsArgumentError);
    expect(await sessions.watchHistory().first, isEmpty);

    final id = await sessions.logWorkout(' \n Hiked the ridge \n\nWith a pack  ');
    final workout = (await sessions.watchHistory().first).single;
    expect(workout.id, id);
    expect(workout.name, 'Hiked the ridge');
    expect(workout.generalNotes, 'Hiked the ridge \n\nWith a pack');
    expect(workout.status, SessionStatus.completed);
    expect(workout.templateId, isNull);
    expect(workout.completedAt, isNull);
    expect(workout.startedAt, workout.createdAt);
    expect(workout.updatedAt, workout.createdAt);
    expect(await sessions.readGrid(id), isEmpty);
    expect(await templates.watchTemplates().first, isEmpty);
    expect(await sessions.watchActiveSession().first, isNull);
    expect(await sessions.watchLastCompletedSession().first, workout);
  });

  Future<String> seedTemplate() async {
    final id = await templates.createTemplate(name: 'Push A');
    await templates.addExercise(
      id,
      TemplateExerciseDraft(
        displayName: 'Bench Press',
        orderLabel: '1',
        targetSets: 3,
        repTarget: RepTarget.reps(6, 8),
        restSeconds: 180,
      ),
    );
    await templates.addExercise(
      id,
      TemplateExerciseDraft(
        displayName: 'Overhead Press',
        orderLabel: '2',
        targetSets: 2,
        repTarget: RepTarget.reps(8, 10),
      ),
    );
    return id;
  }

  test('startFromTemplate clones rows and pre-creates empty sets', () async {
    final templateId = await seedTemplate();
    final sessionId = await sessions.startFromTemplate(templateId);

    final session = await sessions.watchSession(sessionId).first;
    expect(session!.name, 'Push A');
    expect(session.status, SessionStatus.active);

    final grid = await sessions.readGrid(sessionId);
    expect(grid.map((r) => r.exercise.displayName), ['Bench Press', 'Overhead Press']);
    // 3 + 2 placeholder sets, all pending.
    expect(grid[0].sets, hasLength(3));
    expect(grid[1].sets, hasLength(2));
    expect(grid.expand((r) => r.sets).every((s) => s.status == SetStatus.pending), isTrue);
    expect(grid[0].sets.map((s) => s.setNumber), [1, 2, 3]);
  });

  test('startFromTemplate snapshots template notes for the session', () async {
    final templateId = await templates.createTemplate(
      name: 'Push A',
      notes: '4-minute primer\nThoracic Windmills\nSupinated Band Pull-Aparts',
    );
    final sessionId = await sessions.startFromTemplate(templateId);

    expect(
      (await sessions.watchSession(sessionId).first)!.generalNotes,
      '4-minute primer\nThoracic Windmills\nSupinated Band Pull-Aparts',
    );

    await templates.updateTemplate(templateId, notes: 'Different primer');
    expect(
      (await sessions.watchSession(sessionId).first)!.generalNotes,
      '4-minute primer\nThoracic Windmills\nSupinated Band Pull-Aparts',
    );
  });

  test('setSessionNotes normalizes saved notes and supports clearing them', () async {
    final templateId = await seedTemplate();
    final sessionId = await sessions.startFromTemplate(templateId);

    await sessions.setSessionNotes(sessionId, '  Primer complete\nMove slowly  ');
    expect(
      (await sessions.watchSession(sessionId).first)!.generalNotes,
      'Primer complete\nMove slowly',
    );

    await sessions.setSessionNotes(sessionId, ' \n ');
    expect((await sessions.watchSession(sessionId).first)!.generalNotes, isNull);

    await sessions.setSessionNotes(sessionId, 'Temporary note');
    await sessions.setSessionNotes(sessionId, null);
    expect((await sessions.watchSession(sessionId).first)!.generalNotes, isNull);
  });

  test('editing the template after start does NOT mutate the session', () async {
    final templateId = await seedTemplate();
    final rows = await templates.watchExercises(templateId).first;
    final sessionId = await sessions.startFromTemplate(templateId);

    // Mutate the template row after the session started.
    await templates.updateExercise(
      rows.first.id,
      templateId,
      TemplateExerciseDraft(
        displayName: 'Incline Bench (changed)',
        orderLabel: '1',
        targetSets: 99,
      ),
    );

    final grid = await sessions.readGrid(sessionId);
    expect(grid.first.exercise.displayName, 'Bench Press');
    expect(grid.first.exercise.plannedSets, 3);
  });

  test('saveSet records weight/reps, marks completed, stamps completedAt', () async {
    final templateId = await seedTemplate();
    final sessionId = await sessions.startFromTemplate(templateId);
    final firstSet = (await sessions.readGrid(sessionId)).first.sets.first;

    await sessions.saveSet(firstSet.id, weight: 135, reps: 8);

    final updated = (await sessions.readGrid(sessionId)).first.sets
        .firstWhere((s) => s.id == firstSet.id);
    expect(updated.weight, 135);
    expect(updated.reps, 8);
    expect(updated.status, SetStatus.completed);
    expect(updated.completedAt, isNotNull);
    expect(updated.rpe, isNull);
    expect(updated.partials, isNull);
  });

  test('saveSet persists optional RPE and lengthened partials', () async {
    final sessionId = await sessions.startFromTemplate(await seedTemplate());
    final set = (await sessions.readGrid(sessionId)).first.sets.first;

    await sessions.saveSet(set.id, weight: 30, reps: 15, rpe: 9, partials: 4);

    final saved = (await sessions.readGrid(sessionId)).first.sets.first;
    expect(saved.rpe, 9);
    expect(saved.partials, 4);
    expect(saved.reps, 15);

    await sessions.saveSet(set.id, weight: 30, reps: 15);
    final cleared = (await sessions.readGrid(sessionId)).first.sets.first;
    expect(cleared.rpe, isNull);
    expect(cleared.partials, isNull);
  });

  test('RPE and partials can each be recorded independently', () async {
    final sessionId = await sessions.startFromTemplate(await seedTemplate());
    final sets = (await sessions.readGrid(sessionId)).first.sets;
    await sessions.saveSet(sets[0].id, reps: 10, rpe: 8);
    await sessions.saveSet(sets[1].id, reps: 12, partials: 3);

    final saved = (await sessions.readGrid(sessionId)).first.sets;
    expect(saved[0].rpe, 8);
    expect(saved[0].partials, isNull);
    expect(saved[1].rpe, isNull);
    expect(saved[1].partials, 3);
  });

  test('addSet appends with the next set number', () async {
    final templateId = await seedTemplate();
    final sessionId = await sessions.startFromTemplate(templateId);
    final benchEx = (await sessions.readGrid(sessionId)).first.exercise;

    await sessions.addSet(benchEx.id);

    final grid = await sessions.readGrid(sessionId);
    expect(grid.first.sets, hasLength(4));
    expect(grid.first.sets.last.setNumber, 4);
  });

  test('completeSession moves it out of active and into history', () async {
    final templateId = await seedTemplate();
    final sessionId = await sessions.startFromTemplate(templateId);
    expect(await sessions.watchActiveSession().first, isNotNull);

    await sessions.completeSession(sessionId);

    expect(await sessions.watchActiveSession().first, isNull);
    final history = await sessions.watchHistory().first;
    expect(history, hasLength(1));
    expect(history.single.completedAt, isNotNull);
  });

  group('last completed session', () {
    Future<void> insertSession(
      String id, {
      required int startHour,
      int? completionHour,
      SessionStatus status = SessionStatus.completed,
      bool deleted = false,
    }) async {
      final start = DateTime.utc(2026, 1, 1, startHour);
      final end = completionHour == null
          ? null
          : DateTime.utc(2026, 1, 1, completionHour);
      await db
          .into(db.workoutSessions)
          .insert(
            WorkoutSessionsCompanion.insert(
              id: id,
              name: id,
              status: Value(status),
              startedAt: start,
              completedAt: Value(end),
              createdAt: start,
              updatedAt: end ?? start,
              deletedAt: Value(deleted ? end : null),
            ),
          );
    }

    test(
      'orders completed sessions by finish time instead of start time',
      () async {
        await insertSession('started-first', startHour: 8, completionHour: 11);
        await insertSession('started-last', startHour: 9, completionHour: 10);
        await insertSession('older-legacy', startHour: 10);

        expect(
          (await sessions.watchLastCompletedSession().first)?.id,
          'started-first',
        );
      },
    );

    test(
      'uses the start time for legacy sessions and breaks ties by id',
      () async {
        await insertSession(
          'earlier-completion',
          startHour: 8,
          completionHour: 10,
        );
        await insertSession('legacy-b', startHour: 11);
        await insertSession('legacy-a', startHour: 11);

        expect(
          (await sessions.watchLastCompletedSession().first)?.id,
          'legacy-a',
        );
      },
    );

    test('ignores active, abandoned, and deleted sessions', () async {
      await insertSession('eligible', startHour: 8, completionHour: 9);
      await insertSession(
        'active',
        startHour: 10,
        status: SessionStatus.active,
      );
      await insertSession(
        'abandoned',
        startHour: 11,
        status: SessionStatus.abandoned,
      );
      await insertSession(
        'deleted',
        startHour: 12,
        completionHour: 13,
        deleted: true,
      );

      expect(
        (await sessions.watchLastCompletedSession().first)?.id,
        'eligible',
      );
    });

    test(
      'emits the snapshot on completion and clears it on deletion',
      () async {
        final templateId = await templates.createTemplate(name: 'Push A');
        final id = await sessions.startFromTemplate(templateId);
        final latest = StreamIterator(sessions.watchLastCompletedSession());
        addTearDown(latest.cancel);

        expect(await latest.moveNext(), isTrue);
        expect(latest.current, isNull);

        await templates.updateTemplate(templateId, name: 'Push B');
        await templates.archiveTemplate(templateId);
        await sessions.completeSession(id);

        expect(await latest.moveNext(), isTrue);
        expect(latest.current?.name, 'Push A');

        await sessions.deleteCompletedSession(id);
        expect(await latest.moveNext(), isTrue);
        expect(latest.current, isNull);
      },
    );
  });

  test('ending a non-active session preserves its history and timestamps', () async {
    final sessionId = await sessions.startFromTemplate(await seedTemplate());
    await sessions.completeSession(sessionId);
    final completed = await sessions.watchSession(sessionId).first;

    expect(await sessions.discardSession(sessionId), isFalse);
    expect(await sessions.completeSession(sessionId), isFalse);
    expect(await sessions.watchSession(sessionId).first, completed);
    expect(await sessions.readGrid(sessionId), isNotEmpty);
  });

  test('ending mutations report whether a live active session changed', () async {
    expect(await sessions.completeSession('missing'), isFalse);
    expect(await sessions.discardSession('missing'), isFalse);
    final templateId = await seedTemplate();
    final finished = await sessions.startFromTemplate(templateId);
    expect(await sessions.completeSession(finished), isTrue);
    expect(await sessions.completeSession(finished), isFalse);
    final discarded = await sessions.startFromTemplate(templateId);
    expect(await sessions.discardSession(discarded), isTrue);
    final tombstone = await sessions.watchSession(discarded).first;
    expect(await sessions.completeSession(discarded), isFalse);
    expect(await sessions.discardSession(discarded), isFalse);
    expect(await sessions.watchSession(discarded).first, tombstone);
  });

  test('grid row progress reflects completed sets', () async {
    final templateId = await seedTemplate();
    final sessionId = await sessions.startFromTemplate(templateId);
    final sets = (await sessions.readGrid(sessionId)).first.sets;
    await sessions.saveSet(sets.first.id, weight: 100, reps: 8);

    final grid = await sessions.readGrid(sessionId);
    expect(grid.first.completedCount, 1);
    expect(grid.first.totalCount, 3);
    expect(grid.first.isDone, isFalse);
  });

  test(
    'previous exercise supplies completed sets from the last session',
    () async {
      final templateId = await seedTemplate();
      final previousId = await sessions.startFromTemplate(templateId);
      final previousSets = (await sessions.readGrid(previousId)).first.sets;
      await sessions.saveSet(previousSets[0].id, weight: 70, reps: 10);
      await sessions.saveSet(previousSets[1].id, weight: 70, reps: 9);
      await sessions.completeSession(previousId);
      final activeId = await sessions.startFromTemplate(templateId);
      final grid = await sessions.readGrid(activeId);

      expect(grid.first.previousSets.map((set) => set.weight), [70, 70]);
      expect(grid.first.previousSets.map((set) => set.reps), [10, 9]);
      expect(grid.first.previous!.exercise.plannedSets, 3);
    },
  );
}

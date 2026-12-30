import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quadrille/core/database/database.dart';
import 'package:quadrille/core/database/workout_rows.dart';
import 'package:quadrille/features/equipment/data/equipment_busy_repository.dart';
import 'package:quadrille/features/session/data/session_repository.dart';
import 'package:quadrille/features/templates/data/template_repository.dart';
import 'package:quadrille/features/templates/domain/template_exercise_draft.dart';

void main() {
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);
  late QuadrilleDatabase db;
  late WorkoutRows rows;
  late String templateId;
  late String exerciseId;
  late String sessionId;
  final future = DateTime.utc(2100).millisecondsSinceEpoch;

  setUp(() async {
    db = QuadrilleDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    rows = WorkoutRows(db);
    final templates = TemplateRepository(db);
    templateId = await templates.createTemplate(name: 'Push');
    exerciseId = await templates.addExercise(
      templateId,
      TemplateExerciseDraft(displayName: 'Bench', orderLabel: '1'),
    );
    await templates.addExercise(
      templateId,
      TemplateExerciseDraft(displayName: 'Press', orderLabel: '2'),
    );
    sessionId = await SessionRepository(db).startFromTemplate(templateId);
  });

  Future<void> checkRemoval({
    required String table,
    required String id,
    required Future<void> Function(String) remove,
    required Future<void> Function(QuadrilleDatabase) checkVisibility,
  }) async {
    final before = await rows.readTables();
    final target = before[table]!.singleWhere((row) => row['id'] == id);
    target['updatedAt'] = future;
    await rows.merge({'tables': before});
    final live = await rows.exportSyncPayload();
    final replica = QuadrilleDatabase.forTesting(NativeDatabase.memory());
    addTearDown(replica.close);
    final remote = WorkoutRows(replica);
    await remote.merge(live);

    await remove(id);
    final deleted = await rows.exportSyncPayload();
    await remove(id);
    await remove('missing');
    expect(await rows.exportSyncPayload(), deleted);
    await rows.merge(live);
    await remote.merge(deleted);

    for (final profile in [db, replica]) {
      await checkVisibility(profile);
      final stored = await WorkoutRows(profile).readTables();
      for (final entry in before.entries) {
        expect(
          stored[entry.key],
          unorderedEquals([
            for (final row in entry.value)
              if (entry.key == table && row['id'] == id)
                {...row, 'updatedAt': future + 1000, 'deletedAt': future + 1000}
              else
                row,
          ]),
          reason: entry.key,
        );
      }
    }
  }

  test(
    'removed Template exercise stays out after stale replay and sync',
    () async {
      await checkRemoval(
        table: 'templateExercises',
        id: exerciseId,
        remove: TemplateRepository(db).deleteExercise,
        checkVisibility: (profile) async {
          final live = await TemplateRepository(
            profile,
          ).watchExercises(templateId).first;
          expect(live.map((row) => row.displayName), ['Press']);
          final grid = await SessionRepository(profile).readGrid(sessionId);
          expect(grid.map((row) => row.exercise.displayName), [
            'Bench',
            'Press',
          ]);
        },
      );
    },
  );

  test(
    'removed Set entry stays out of the grid after stale replay and sync',
    () async {
      final sessions = SessionRepository(db);
      final sets = (await sessions.readGrid(sessionId)).first.sets;
      final id = sets.first.id;
      await sessions.saveSet(id, weight: 135, reps: 8);
      await checkRemoval(
        table: 'setEntries',
        id: id,
        remove: sessions.deleteSet,
        checkVisibility: (profile) async {
          final grid = await SessionRepository(profile).readGrid(sessionId);
          expect(grid.first.sets.map((set) => set.setNumber), [2, 3]);
        },
      );
    },
  );

  test(
    'undone Equipment busy report stays hidden after stale replay and sync',
    () async {
      final reports = EquipmentBusyRepository(db);
      final id = await reports.recordBusy(
        'Bench',
        at: DateTime.utc(2026, 1, 1),
      );
      final sibling = await reports.recordBusy(
        'Bench',
        at: DateTime.utc(2026, 1, 2),
      );
      await checkRemoval(
        table: 'equipmentBusyReports',
        id: id,
        remove: reports.undo,
        checkVisibility: (profile) async {
          final history = await EquipmentBusyRepository(
            profile,
          ).watchHistory('Bench').first;
          expect(history.reports.single.id, sibling);
        },
      );
    },
  );

  for (final completed in [false, true]) {
    final intent = completed ? 'History deletion' : 'Discard';
    test(
      '$intent advances past an earlier child tombstone on every row',
      () async {
        final sessions = SessionRepository(db);
        if (completed) await sessions.completeSession(sessionId);
        final before = await rows.readTables();
        before['setEntries']!.first['deletedAt'] = future;
        await rows.merge({'tables': before});
        final stale = await rows.exportSyncPayload();
        final remove = completed
            ? sessions.deleteCompletedSession
            : sessions.discardSession;

        expect(await remove(sessionId), isTrue);
        expect(await remove(sessionId), isFalse);
        await rows.merge(stale);

        expect(await sessions.readGrid(sessionId), isEmpty);
        final retained = await rows.readTables();
        for (final key in [
          'workoutSessions',
          'sessionExercises',
          'setEntries',
        ]) {
          expect(
            retained[key],
            unorderedEquals([
              for (final row in before[key]!)
                {
                  ...row,
                  'updatedAt': future + 1000,
                  'deletedAt': future + 1000,
                },
            ]),
            reason: key,
          );
        }
      },
    );
  }
}

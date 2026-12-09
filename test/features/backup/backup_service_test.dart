import 'dart:convert';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quadrille/core/database/database.dart';
import 'package:quadrille/core/domain/enums.dart';
import 'package:quadrille/core/domain/rep_target.dart';
import 'package:quadrille/features/backup/data/backup_service.dart';
import 'package:quadrille/features/exercises/data/exercise_repository.dart';
import 'package:quadrille/features/session/data/session_repository.dart';
import 'package:quadrille/features/settings/data/settings_repository.dart';
import 'package:quadrille/features/sync/data/workout_row_merge.dart';
import 'package:quadrille/features/templates/data/template_repository.dart';
import 'package:quadrille/features/templates/domain/template_exercise_draft.dart';

void main() {
  Future<String> seedAndExport({bool uses45LbBarbell = false}) async {
    final db = QuadrilleDatabase.forTesting(NativeDatabase.memory());
    final templates = TemplateRepository(db);
    final sessions = SessionRepository(db);
    await ExerciseRepository(db).create(name: 'Bench Press');
    final tId = await templates.createTemplate(name: 'Push A');
    await templates.addExercise(
      tId,
      TemplateExerciseDraft(
        displayName: 'Bench Press',
        orderLabel: '1',
        repTarget: RepTarget.reps(6, 8),
        uses45LbBarbell: uses45LbBarbell,
      ),
    );
    final sId = await sessions.startFromTemplate(tId);
    final firstSet = (await sessions.readGrid(sId)).single.sets.first;
    await sessions.saveSet(
      firstSet.id,
      weight: 135,
      reps: 8,
      rpe: 9,
      partials: 4,
    );
    final json = await BackupService(db).exportJson(now: DateTime(2026, 6, 1));
    await db.close();
    return json;
  }

  test('round-trips all data through export then import', () async {
    final json = await seedAndExport();

    final fresh = QuadrilleDatabase.forTesting(NativeDatabase.memory());
    addTearDown(fresh.close);
    final summary = await BackupService(fresh).importJson(json);

    expect(summary.exercises, 1);
    expect(summary.templates, 1);
    expect(summary.sessions, 1);
    // 3 placeholder set rows were pre-created from the template (1 logged).
    expect(summary.sets, 3);

    final exercises = await ExerciseRepository(fresh).watchAll().first;
    expect(exercises.single.name, 'Bench Press');

    final restoredGrid = await SessionRepository(
      fresh,
    ).readGrid((await fresh.select(fresh.workoutSessions).getSingle()).id);
    final restoredSets = restoredGrid.single.sets;
    final logged = restoredSets.firstWhere((s) => s.weight != null);
    expect(logged.weight, 135);
    expect(logged.reps, 8);
    expect(logged.rpe, 9);
    expect(logged.partials, 4);
  });

  test('imports older backups with no partials field', () async {
    final payload = jsonDecode(await seedAndExport()) as Map<String, dynamic>;
    final tables = payload['tables'] as Map<String, dynamic>;
    for (final row in tables['setEntries'] as List<dynamic>) {
      (row as Map<String, dynamic>).remove('partials');
    }
    final db = QuadrilleDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    await BackupService(db).importJson(jsonEncode(payload));
    final sessions = SessionRepository(db);
    final session = (await sessions.watchActiveSession().first)!;
    final sets = (await sessions.readGrid(session.id)).single.sets;
    expect(sets.every((set) => set.partials == null), isTrue);
    expect(sets.first.rpe, 9);
  });

  for (final legacy in [false, true]) {
    test(
      'backup and sync preserve barbell classification (legacy=$legacy)',
      () async {
        final payload =
            jsonDecode(await seedAndExport(uses45LbBarbell: true))
                as Map<String, dynamic>;
        if (legacy) {
          final tables = payload['tables'] as Map<String, dynamic>;
          for (final table in ['templateExercises', 'sessionExercises']) {
            final row = (tables[table] as List).single as Map<String, dynamic>;
            row.remove('uses45LbBarbell');
          }
        }
        final imported = QuadrilleDatabase.forTesting(NativeDatabase.memory());
        final synced = QuadrilleDatabase.forTesting(NativeDatabase.memory());
        addTearDown(imported.close);
        addTearDown(synced.close);
        final backup = BackupService(imported);
        await backup.importJson(jsonEncode(payload));
        // Apply the original rows to exercise the missing-field sync case too.
        await WorkoutRowMerge(synced).apply(payload);
        for (final db in [imported, synced]) {
          final sessions = SessionRepository(db);
          final session = (await sessions.watchActiveSession().first)!;
          final templateRows = await TemplateRepository(
            db,
          ).watchExercises(session.templateId!).first;
          final grid = await sessions.readGrid(session.id);
          final expected = legacy ? isNull : isTrue;
          expect(templateRows.single.uses45LbBarbell, expected);
          expect(grid.single.exercise.uses45LbBarbell, expected);
          expect(grid.single.sets.first.weight, 135);
        }
      },
    );
  }

  test('sync round-trips RPE and partials', () async {
    final backup = await seedAndExport();
    final source = QuadrilleDatabase.forTesting(NativeDatabase.memory());
    final sourceBackup = BackupService(source);
    late Map<String, dynamic> payload;
    try {
      await sourceBackup.importJson(backup);
      payload = await sourceBackup.exportSyncPayload();
    } finally {
      await source.close();
    }

    final target = QuadrilleDatabase.forTesting(NativeDatabase.memory());
    addTearDown(target.close);
    await WorkoutRowMerge(target).apply(payload);

    final sessions = SessionRepository(target);
    final session = (await sessions.watchActiveSession().first)!;
    final set = (await sessions.readGrid(session.id)).single.sets.first;
    expect(set.rpe, 9);
    expect(set.partials, 4);
  });

  test('import replaces existing data', () async {
    final json = await seedAndExport();
    final db = QuadrilleDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    // Pre-existing junk that should be wiped by the restore.
    await ExerciseRepository(db).create(name: 'Stale Exercise');

    await BackupService(db).importJson(json);
    final names = (await ExerciseRepository(
      db,
    ).watchAll().first).map((e) => e.name).toList();
    expect(names, ['Bench Press']);
  });

  test('rejects non-JSON', () async {
    final db = QuadrilleDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    expect(
      () => BackupService(db).importJson('not json {'),
      throwsA(isA<BackupFormatException>()),
    );
  });

  for (final version in [1, 2]) {
    for (final withSettings in [false, true]) {
      test(
        'v$version restore with settings $withSettings replaces rows and preserves Rest timer',
        () async {
          final payload =
              jsonDecode(await seedAndExport()) as Map<String, dynamic>;
          final tables = payload['tables'] as Map<String, dynamic>;
          // Old backups predate the voice-cues preference.
          if (withSettings) {
            ((tables['appSettings'] as List<dynamic>).single
                as Map<String, dynamic>).remove('voiceCuesEnabled');
          }
          if (!withSettings) tables.remove('appSettings');
          final backup = jsonEncode({
            'format': 'quadrille.backup',
            'version': version,
            if (version == 1) ...tables else 'tables': tables,
          });
          final db = QuadrilleDatabase.forTesting(NativeDatabase.memory());
          addTearDown(db.close);
          await ExerciseRepository(db).create(name: 'Stale exercise');
          await SettingsRepository(db).update(
            units: WeightUnit.kg,
            defaultRestSeconds: 45,
            syncToken: const Value('legacy-token'),
          );
          final now = DateTime(2026, 11, 5);
          await db
              .into(db.activeTimers)
              .insert(
                ActiveTimersCompanion.insert(
                  startedAt: now,
                  endsAt: now.add(const Duration(minutes: 2)),
                  durationSeconds: 120,
                  label: const Value('Existing rest'),
                ),
              );
          final timer = await db.select(db.activeTimers).getSingle();

          final result = await BackupService(db).importJson(backup);
          expect(result.exercises, 1);
          expect(result.templates, 1);
          expect(result.sessions, 1);
          expect(result.sets, 3);
          expect(
            (await ExerciseRepository(db).watchAll().first).single.name,
            'Bench Press',
          );
          final settings = await SettingsRepository(db).read();
          expect(settings.units, withSettings ? WeightUnit.lb : WeightUnit.kg);
          expect(settings.defaultRestSeconds, withSettings ? 120 : 45);
          expect(settings.syncToken, withSettings ? isNull : 'legacy-token');
          expect(settings.voiceCuesEnabled, isTrue);
          expect(await db.select(db.activeTimers).getSingle(), timer);
          final exported =
              jsonDecode(await BackupService(db).exportJson(now: now))
                  as Map<String, dynamic>;
          final exportedTables = exported['tables'] as Map<String, dynamic>;
          expect(exportedTables, contains('appSettings'));
          expect(exportedTables, isNot(contains('activeTimers')));
          expect(
            (await BackupService(db).exportSyncPayload())['tables']
                as Map<String, dynamic>,
            isNot(contains('appSettings')),
          );
        },
      );
    }
  }

  test(
    'full backup keeps exported tombstones and legacy settings fields',
    () async {
      final source = QuadrilleDatabase.forTesting(NativeDatabase.memory());
      final target = QuadrilleDatabase.forTesting(NativeDatabase.memory());
      addTearDown(source.close);
      addTearDown(target.close);
      final id = await ExerciseRepository(
        source,
      ).create(name: 'Deleted exercise');
      final deletedAt = DateTime(2026, 11, 5);
      await (source.update(source.exercises)..where((row) => row.id.equals(id)))
          .write(ExercisesCompanion(deletedAt: Value(deletedAt)));
      await SettingsRepository(source).update(
        syncEndpoint: 'https://legacy.test',
        syncToken: const Value('legacy-token'),
      );
      final backup = await BackupService(source).exportJson(now: deletedAt);
      await BackupService(target).importJson(backup);
      final deleted = await target.select(target.exercises).getSingle();
      expect(deleted.id, id);
      expect(deleted.deletedAt, deletedAt);
      final settings = await SettingsRepository(target).read();
      expect(settings.syncEndpoint, 'https://legacy.test');
      expect(settings.syncToken, 'legacy-token');
    },
  );

  test('rejects a foreign JSON file', () async {
    final db = QuadrilleDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    expect(
      () => BackupService(db).importJson('{"format":"something else"}'),
      throwsA(isA<BackupFormatException>()),
    );
  });

  group('Workout row merge', () {
    test('newer incoming wins; older incoming is ignored', () async {
      final db = QuadrilleDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = ExerciseRepository(db);
      final merge = WorkoutRowMerge(db);
      final id = await repo.create(name: 'Original');
      final base = (await repo.getById(id))!.toJson();

      // Newer update applies.
      await merge.apply({
        'tables': {
          'exercises': [
            {
              ...base,
              'name': 'Updated',
              'updatedAt': (base['updatedAt'] as int) + 1000,
            },
          ],
        },
      });
      expect((await repo.getById(id))!.name, 'Updated');

      // Older update is ignored.
      await merge.apply({
        'tables': {
          'exercises': [
            {
              ...base,
              'name': 'Stale',
              'updatedAt': (base['updatedAt'] as int) - 1000,
            },
          ],
        },
      });
      expect((await repo.getById(id))!.name, 'Updated');
    });

    test('a tombstone from cloud hides a template row locally', () async {
      final db = QuadrilleDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final templates = TemplateRepository(db);
      final merge = WorkoutRowMerge(db);
      final tId = await templates.createTemplate(name: 'T');
      await templates.addExercise(
        tId,
        TemplateExerciseDraft(displayName: 'Bench', orderLabel: '1'),
      );
      final row = (await templates.watchExercises(tId).first).single;
      final json = row.toJson();
      final updatedAt = json['updatedAt'] as int;
      final deletedAt = updatedAt + 1000;

      await merge.apply({
        'tables': {
          'templateExercises': [
            {...json, 'updatedAt': updatedAt - 1000, 'deletedAt': deletedAt},
          ],
        },
      });
      expect(await templates.watchExercises(tId).first, isEmpty);

      await merge.apply({
        'tables': {
          'templateExercises': [
            {...json, 'updatedAt': updatedAt + 500},
          ],
        },
      });
      final payload = await BackupService(db).exportSyncPayload();
      final tables = payload['tables'] as Map<String, List<Map<String, dynamic>>>;
      expect(tables['templateExercises']!.single['deletedAt'], deletedAt);
    });
  });
}

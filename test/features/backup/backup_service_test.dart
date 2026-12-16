import 'dart:convert';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quadrille/core/database/database.dart';
import 'package:quadrille/core/database/workout_rows.dart';
import 'package:quadrille/core/domain/enums.dart';
import 'package:quadrille/core/domain/rep_target.dart';
import 'package:quadrille/features/backup/data/backup_service.dart';
import 'package:quadrille/features/equipment/data/equipment_busy_repository.dart';
import 'package:quadrille/features/exercises/data/exercise_repository.dart';
import 'package:quadrille/features/session/data/session_repository.dart';
import 'package:quadrille/features/settings/data/settings_repository.dart';
import 'package:quadrille/features/templates/data/template_repository.dart';
import 'package:quadrille/features/templates/domain/template_exercise_draft.dart';

void main() {
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);
  final exportedAt = DateTime.parse('2026-06-01T08:00:00-04:00');

  Future<void> seedWorkout(
    QuadrilleDatabase db, {
    bool uses45LbBarbell = false,
  }) async {
    final templates = TemplateRepository(db);
    final sessions = SessionRepository(db);
    final exerciseId = await ExerciseRepository(db).create(name: 'Bench Press');
    final tId = await templates.createTemplate(name: 'Push A');
    await templates.addExercise(
      tId,
      TemplateExerciseDraft(
        displayName: 'Bench Press',
        exerciseId: exerciseId,
        orderLabel: '1',
        repTarget: RepTarget.reps(6, 8),
        uses45LbBarbell: uses45LbBarbell,
      ),
    );
    final sId = await sessions.startFromTemplate(tId);
    final sets = (await sessions.readGrid(sId)).single.sets;
    await sessions.saveSet(
      sets.first.id,
      weight: 135,
      reps: 8,
      rpe: 9,
      partials: 4,
    );
    await sessions.deleteSet(sets.last.id);
    await EquipmentBusyRepository(db).recordBusy('Bench Press', at: exportedAt);
  }

  Future<String> seedAndExport({bool uses45LbBarbell = false}) async {
    final db = QuadrilleDatabase.forTesting(NativeDatabase.memory());
    try {
      await seedWorkout(db, uses45LbBarbell: uses45LbBarbell);
      return await BackupService(db).exportJson(now: exportedAt);
    } finally {
      await db.close();
    }
  }

  test('round-trips all data through export then import', () async {
    final json = await seedAndExport();
    final payload = jsonDecode(json) as Map<String, dynamic>;
    final tables = payload['tables'] as Map<String, dynamic>;
    expect(payload.keys, ['format', 'version', 'exportedAt', 'tables']);
    expect(payload['format'], 'quadrille.backup');
    expect(payload['version'], 2);
    expect(payload['exportedAt'], '2026-06-01T12:00:00.000Z');
    expect(tables.keys, [
      'exercises',
      'workoutTemplates',
      'templateExercises',
      'workoutSessions',
      'sessionExercises',
      'setEntries',
      'equipmentBusyReports',
      'appSettings',
    ]);

    final target = QuadrilleDatabase.forTesting(NativeDatabase.memory());
    addTearDown(target.close);
    await seedWorkout(target);
    final backup = BackupService(target);
    final summary = await backup.importJson(json);

    expect(summary.exercises, 1);
    expect(summary.templates, 1);
    expect(summary.sessions, 1);
    // The input includes one logged set, one placeholder, and one tombstone.
    expect(summary.sets, 3);

    final restored =
        jsonDecode(await backup.exportJson(now: exportedAt))
            as Map<String, dynamic>;
    final restoredTables = restored['tables'] as Map<String, dynamic>;
    for (final entry in tables.entries) {
      final rows = entry.value as List<dynamic>;
      expect(rows, isNotEmpty);
      expect(restoredTables[entry.key], unorderedEquals(rows));
    }
    final restoredSetRows = (restoredTables['setEntries'] as List<dynamic>)
        .cast<Map<String, dynamic>>();
    expect(
      restoredSetRows.where((row) => row['deletedAt'] != null),
      hasLength(1),
    );

    final exercises = await ExerciseRepository(target).watchAll().first;
    expect(exercises.single.name, 'Bench Press');

    final restoredGrid = await SessionRepository(
      target,
    ).readGrid((await target.select(target.workoutSessions).getSingle()).id);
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
        await WorkoutRows(synced).merge(payload);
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
      payload = await WorkoutRows(source).exportSyncPayload();
    } finally {
      await source.close();
    }

    final target = QuadrilleDatabase.forTesting(NativeDatabase.memory());
    addTearDown(target.close);
    await WorkoutRows(target).merge(payload);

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

  test('malformed counted rows fail before restore eligibility', () async {
    final db = QuadrilleDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    var eligibilityChecks = 0;
    await expectLater(
      BackupService(db).importJson(
        '{"format":"quadrille.backup","version":2,"tables":{"exercises":[0]}}',
        isEligible: () {
          eligibilityChecks++;
          return false;
        },
      ),
      throwsA(isA<TypeError>()),
    );
    expect(eligibilityChecks, 0);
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
                    as Map<String, dynamic>)
                .remove('voiceCuesEnabled');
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
            (await WorkoutRows(db).exportSyncPayload())['tables']
                as Map<String, dynamic>,
            isNot(contains('appSettings')),
          );
        },
      );
    }
  }

  for (final settings in [null, const <Object>[]]) {
    test('restore clears app settings when their list is $settings', () async {
      final db = QuadrilleDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      await SettingsRepository(db).update(defaultRestSeconds: 45);
      final backup = BackupService(db);
      await backup.importJson(
        jsonEncode({
          'format': 'quadrille.backup',
          'version': 2,
          'tables': {'appSettings': settings},
        }),
      );

      final payload =
          jsonDecode(await backup.exportJson(now: exportedAt))
              as Map<String, dynamic>;
      expect(payload['tables'], containsPair('appSettings', isEmpty));
    });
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
}

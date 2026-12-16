import 'dart:async';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quadrille/core/database/database.dart';
import 'package:quadrille/core/database/workout_rows.dart';
import 'package:quadrille/features/equipment/data/equipment_busy_repository.dart';
import 'package:quadrille/features/exercises/data/exercise_repository.dart';
import 'package:quadrille/features/session/data/session_repository.dart';
import 'package:quadrille/features/templates/data/template_repository.dart';
import 'package:quadrille/features/templates/domain/template_exercise_draft.dart';

typedef _WorkoutTables = Map<String, List<Map<String, dynamic>>>;

void main() {
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);
  late QuadrilleDatabase db;
  late WorkoutRows workoutRows;
  late _WorkoutTables local;

  setUp(() async {
    db = QuadrilleDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    workoutRows = WorkoutRows(db);
    final exercises = ExerciseRepository(db);
    final templates = TemplateRepository(db);
    final sessions = SessionRepository(db);
    final exerciseId = await exercises.create(name: 'Bench Press');
    final templateId = await templates.createTemplate(name: 'Push');
    await templates.addExercise(
      templateId,
      TemplateExerciseDraft(
        displayName: 'Bench Press',
        exerciseId: exerciseId,
        orderLabel: '1',
      ),
    );
    final sessionId = await sessions.startFromTemplate(templateId);
    final sets = (await sessions.readGrid(sessionId)).single.sets;
    await sessions.saveSet(sets.first.id, weight: 135, reps: 8);
    await sessions.deleteSet(sets.last.id);
    await EquipmentBusyRepository(
      db,
    ).recordBusy('Bench', at: DateTime.utc(2026, 11, 2));
    local = await workoutRows.readTables();
  });

  test('exports and merges all seven Workout tables and tombstones', () async {
    final payload = await workoutRows.exportSyncPayload();
    expect(payload.keys, ['format', 'version', 'tables']);
    expect(payload['format'], 'quadrille.backup');
    expect(payload['version'], 2);
    final exported = payload['tables'] as _WorkoutTables;
    expect(exported.keys, [
      'exercises',
      'workoutTemplates',
      'templateExercises',
      'workoutSessions',
      'sessionExercises',
      'setEntries',
      'equipmentBusyReports',
    ]);
    final target = QuadrilleDatabase.forTesting(NativeDatabase.memory());
    addTearDown(target.close);
    final targetRows = WorkoutRows(target);
    await targetRows.merge(payload);

    final restored = await targetRows.readTables();
    for (final entry in local.entries) {
      expect(entry.value, isNotEmpty);
      expect(restored[entry.key], unorderedEquals(entry.value));
    }
    expect(
      restored['setEntries']!.where((row) => row['deletedAt'] != null),
      hasLength(1),
    );
  });

  test('replacement rejects a sync envelope before clearing rows', () async {
    final envelope = await workoutRows.exportSyncPayload();

    // Bypass the static check to exercise rejection at the write boundary.
    await expectLater(
      db.transaction(() async {
        await Function.apply(workoutRows.replace, [envelope]);
      }),
      throwsA(isA<TypeError>()),
    );
    expect(await workoutRows.readTables(), local);
  });

  test('newer incoming edits win and older edits are ignored', () async {
    final catalog = local['exercises']!.single;
    final updatedAt = catalog['updatedAt'] as int;
    await workoutRows.merge({
      'tables': {
        'exercises': [
          {...catalog, 'name': 'Updated', 'updatedAt': updatedAt + 1000},
        ],
      },
    });
    expect(
      (await workoutRows.readTables())['exercises']!.single['name'],
      'Updated',
    );

    await workoutRows.merge({
      'tables': {
        'exercises': [
          {...catalog, 'name': 'Stale', 'updatedAt': updatedAt - 1000},
        ],
      },
    });
    expect(
      (await workoutRows.readTables())['exercises']!.single['name'],
      'Updated',
    );
  });

  test('a newer deletion wins and stays stored after a stale edit', () async {
    final row = local['templateExercises']!.single;
    final updatedAt = row['updatedAt'] as int;
    final deletedAt = updatedAt + 1000;
    await workoutRows.merge({
      'tables': {
        'templateExercises': [
          {...row, 'updatedAt': updatedAt - 1000, 'deletedAt': deletedAt},
        ],
      },
    });
    final templates = TemplateRepository(db);
    expect(
      await templates.watchExercises(row['templateId'] as String).first,
      isEmpty,
    );

    await workoutRows.merge({
      'tables': {
        'templateExercises': [
          {...row, 'updatedAt': updatedAt + 500},
        ],
      },
    });
    expect(
      (await workoutRows.readTables())['templateExercises']!
          .single['deletedAt'],
      deletedAt,
    );
  });

  test(
    'parent edits preserve omitted children, links, and tombstones',
    () async {
      final catalog = local['exercises']!.single;
      final template = local['workoutTemplates']!.single;
      final sessionExercise = local['sessionExercises']!.single;
      await workoutRows.merge({
        'tables': {
          'exercises': [
            {...catalog, 'name': 'Barbell Bench Press'},
          ],
          'workoutTemplates': [
            {
              ...template,
              'name': 'Push A',
              'updatedAt': (template['updatedAt'] as int) + 1000,
            },
          ],
          'sessionExercises': [
            {...sessionExercise, 'sessionNotes': 'Pause at chest'},
          ],
        },
      });

      final merged = await workoutRows.readTables();
      expect(merged['exercises']!.single['name'], 'Barbell Bench Press');
      expect(merged['workoutTemplates']!.single['name'], 'Push A');
      expect(merged['setEntries'], unorderedEquals(local['setEntries']!));
      expect(merged['workoutSessions']!.single['templateId'], template['id']);
      expect(
        merged['sessionExercises']!.single['sessionNotes'],
        'Pause at chest',
      );
      expect(merged['templateExercises'], local['templateExercises']);
    },
  );

  test(
    'full snapshots preserve newer local children across parent edits',
    () async {
      List<Map<String, dynamic>> staleRows(
        String table,
        String field,
        Object value,
      ) => [
        for (final row in local[table]!)
          {
            ...row,
            field: value,
            'updatedAt': (row['updatedAt'] as int) - 1,
            'deletedAt': null,
          },
      ];

      final payload = {
        'tables': {
          ...local,
          'workoutTemplates': [
            {...local['workoutTemplates']!.single, 'name': 'Push A'},
          ],
          'workoutSessions': [
            {...local['workoutSessions']!.single, 'name': 'Monday'},
          ],
          'templateExercises': staleRows(
            'templateExercises',
            'displayName',
            'Stale',
          ),
          'sessionExercises': staleRows(
            'sessionExercises',
            'sessionNotes',
            'Stale',
          ),
          'setEntries': staleRows('setEntries', 'weight', 95.0),
        },
      };
      await workoutRows.merge(payload);

      final merged = await workoutRows.readTables();
      expect(merged['workoutTemplates']!.single['name'], 'Push A');
      expect(merged['workoutSessions']!.single['name'], 'Monday');
      expect(merged['templateExercises'], local['templateExercises']);
      expect(merged['sessionExercises'], local['sessionExercises']);
      expect(merged['setEntries'], unorderedEquals(local['setEntries']!));

      await workoutRows.merge(payload);
      expect(await workoutRows.readTables(), merged);
    },
  );

  test('winning child edits can clear catalog and template links', () async {
    final templateExercise = local['templateExercises']!.single;
    final session = local['workoutSessions']!.single;
    await workoutRows.merge({
      'tables': {
        'templateExercises': [
          {...templateExercise, 'exerciseId': null},
        ],
        'workoutSessions': [
          {...session, 'templateId': null},
        ],
      },
    });

    final merged = await workoutRows.readTables();
    expect(merged['templateExercises']!.single['exerciseId'], isNull);
    expect(merged['workoutSessions']!.single['templateId'], isNull);
    expect(merged['sessionExercises'], local['sessionExercises']);
    expect(merged['setEntries'], unorderedEquals(local['setEntries']!));
  });

  test(
    'duplicate incoming IDs are applied in order against the original row',
    () async {
      final catalog = local['exercises']!.single;
      await workoutRows.merge({
        'tables': {
          'exercises': [
            {
              ...catalog,
              'name': 'First edit',
              'updatedAt': (catalog['updatedAt'] as int) + 1000,
            },
            {...catalog, 'name': 'Last edit'},
          ],
        },
      });

      expect(
        (await workoutRows.readTables())['exercises']!.single['name'],
        'Last edit',
      );
    },
  );

  test(
    'a late foreign-key failure rolls back without publishing the edit',
    () async {
      final catalog = local['exercises']!.single;
      final set = local['setEntries']!.firstWhere(
        (row) => row['setNumber'] == 1,
      );
      final ready = Completer<void>();
      final names = ExerciseRepository(db).watchAll().map((rows) {
        if (!ready.isCompleted) ready.complete();
        return rows.single.name;
      }).distinct();
      final emissions = expectLater(
        names,
        emitsInOrder(['Bench Press', 'Committed']),
      );
      await ready.future;

      await expectLater(
        workoutRows.merge({
          'tables': {
            'exercises': [
              {...catalog, 'name': 'Rolled back'},
            ],
            'setEntries': [
              {...set, 'sessionExerciseId': 'missing-parent'},
            ],
          },
        }),
        throwsA(
          isA<Exception>().having(
            (error) => error.toString(),
            'message',
            contains('FOREIGN KEY constraint failed'),
          ),
        ),
      );
      expect(await workoutRows.readTables(), local);

      await workoutRows.merge({
        'tables': {
          'exercises': [
            {...catalog, 'name': 'Committed'},
          ],
          'setEntries': [
            {...set, 'reps': 9},
          ],
        },
      });
      await emissions;
      final sets = (await workoutRows.readTables())['setEntries']!;
      expect(sets.firstWhere((row) => row['id'] == set['id'])['reps'], 9);
    },
  );
}

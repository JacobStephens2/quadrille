import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quadrille/core/database/database.dart';
import 'package:quadrille/features/backup/data/backup_service.dart';
import 'package:quadrille/features/exercises/data/exercise_repository.dart';
import 'package:quadrille/features/session/data/session_repository.dart';
import 'package:quadrille/features/sync/data/workout_row_merge.dart';
import 'package:quadrille/features/templates/data/template_repository.dart';
import 'package:quadrille/features/templates/domain/template_exercise_draft.dart';

typedef _WorkoutTables = Map<String, List<Map<String, dynamic>>>;

void main() {
  late QuadrilleDatabase db;
  late BackupService backup;
  late _WorkoutTables local;

  Future<_WorkoutTables> readTables() async =>
      (await backup.exportSyncPayload())['tables'] as _WorkoutTables;

  setUp(() async {
    db = QuadrilleDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    backup = BackupService(db);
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
    local = await readTables();
  });

  test('newer incoming edits win and older edits are ignored', () async {
    final catalog = local['exercises']!.single;
    final updatedAt = catalog['updatedAt'] as int;
    final merge = WorkoutRowMerge(db);

    await merge.apply({
      'tables': {
        'exercises': [
          {...catalog, 'name': 'Updated', 'updatedAt': updatedAt + 1000},
        ],
      },
    });
    expect((await readTables())['exercises']!.single['name'], 'Updated');

    await merge.apply({
      'tables': {
        'exercises': [
          {...catalog, 'name': 'Stale', 'updatedAt': updatedAt - 1000},
        ],
      },
    });
    expect((await readTables())['exercises']!.single['name'], 'Updated');
  });

  test('a newer deletion wins and stays stored after a stale edit', () async {
    final row = local['templateExercises']!.single;
    final updatedAt = row['updatedAt'] as int;
    final deletedAt = updatedAt + 1000;
    final merge = WorkoutRowMerge(db);

    await merge.apply({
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

    await merge.apply({
      'tables': {
        'templateExercises': [
          {...row, 'updatedAt': updatedAt + 500},
        ],
      },
    });
    expect(
      (await readTables())['templateExercises']!.single['deletedAt'],
      deletedAt,
    );
  });

  test(
    'parent edits preserve omitted children, links, and tombstones',
    () async {
      final catalog = local['exercises']!.single;
      final template = local['workoutTemplates']!.single;
      final sessionExercise = local['sessionExercises']!.single;
      await WorkoutRowMerge(db).apply({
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

      final merged = await readTables();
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
      final merge = WorkoutRowMerge(db);
      await merge.apply(payload);

      final merged = await readTables();
      expect(merged['workoutTemplates']!.single['name'], 'Push A');
      expect(merged['workoutSessions']!.single['name'], 'Monday');
      expect(merged['templateExercises'], local['templateExercises']);
      expect(merged['sessionExercises'], local['sessionExercises']);
      expect(merged['setEntries'], unorderedEquals(local['setEntries']!));

      await merge.apply(payload);
      expect(await readTables(), merged);
    },
  );

  test('winning child edits can clear catalog and template links', () async {
    final templateExercise = local['templateExercises']!.single;
    final session = local['workoutSessions']!.single;
    await WorkoutRowMerge(db).apply({
      'tables': {
        'templateExercises': [
          {...templateExercise, 'exerciseId': null},
        ],
        'workoutSessions': [
          {...session, 'templateId': null},
        ],
      },
    });

    final merged = await readTables();
    expect(merged['templateExercises']!.single['exerciseId'], isNull);
    expect(merged['workoutSessions']!.single['templateId'], isNull);
    expect(merged['sessionExercises'], local['sessionExercises']);
    expect(merged['setEntries'], unorderedEquals(local['setEntries']!));
  });

  test(
    'duplicate incoming IDs are applied in order against the original row',
    () async {
      final catalog = local['exercises']!.single;
      await WorkoutRowMerge(db).apply({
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

      expect((await readTables())['exercises']!.single['name'], 'Last edit');
    },
  );

  test(
    'a late foreign-key failure rolls back without publishing the edit',
    () async {
      final catalog = local['exercises']!.single;
      final set = local['setEntries']!.firstWhere(
        (row) => row['setNumber'] == 1,
      );
      final merge = WorkoutRowMerge(db);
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
        merge.apply({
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
      expect(await readTables(), local);

      await merge.apply({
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
      final sets = (await readTables())['setEntries']!;
      expect(sets.firstWhere((row) => row['id'] == set['id'])['reps'], 9);
    },
  );
}

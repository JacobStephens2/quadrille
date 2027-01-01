import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quadrille/core/database/database.dart';
import 'package:quadrille/core/domain/enums.dart';
import 'package:quadrille/core/domain/ids.dart';
import 'package:quadrille/features/equipment/data/equipment_busy_repository.dart';

void main() {
  late QuadrilleDatabase db;

  setUp(() {
    db = QuadrilleDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  test('seeds a singleton settings row on first open', () async {
    final settings = await db.select(db.appSettingsTable).getSingle();
    expect(settings.id, 'singleton');
    expect(settings.units, WeightUnit.lb);
    expect(settings.autoStartTimer, isTrue);
  });

  test('resumes a partially applied v9 migration', () async {
    await db.close();
    db = QuadrilleDatabase.forTesting(
      NativeDatabase.memory(
        setup: (sqlite) {
          sqlite.execute('''
            CREATE TABLE template_exercises (
              id TEXT PRIMARY KEY,
              uses45_lb_barbell INTEGER
            );
            CREATE TABLE session_exercises (id TEXT PRIMARY KEY);
            PRAGMA user_version = 8;
          ''');
        },
      ),
    );
    final version = await db.customSelect('PRAGMA user_version').getSingle();
    expect(version.read<int>('user_version'), 10);
    final columns =
        await db.customSelect('PRAGMA table_info(session_exercises)').get();
    expect(
      columns.map((column) => column.read<String>('name')),
      contains('uses45_lb_barbell'),
    );
  });

  test('upgrades v5 logged sets without losing their data', () async {
    await db.close();
    db = QuadrilleDatabase.forTesting(
      NativeDatabase.memory(
        setup: (sqlite) {
          // Frozen v5 fixture: this must not derive from the current schema.
          sqlite.execute('''
            CREATE TABLE set_entries (
              id TEXT NOT NULL PRIMARY KEY,
              session_exercise_id TEXT NOT NULL,
              set_number INTEGER NOT NULL,
              weight REAL,
              weight_unit TEXT NOT NULL DEFAULT 'lb',
              reps INTEGER,
              left_reps INTEGER,
              right_reps INTEGER,
              status TEXT NOT NULL DEFAULT 'pending',
              rpe REAL,
              pain TEXT,
              notes TEXT,
              started_at INTEGER,
              completed_at INTEGER,
              created_at INTEGER NOT NULL,
              updated_at INTEGER NOT NULL,
              deleted_at INTEGER
            );
            INSERT INTO set_entries (
              id, session_exercise_id, set_number, weight, reps, status,
              rpe, notes, completed_at, created_at, updated_at
            ) VALUES (
              'old-set', 'curl', 1, 30, 15, 'completed',
              9, 'Controlled tempo', 100, 100, 100
            );
            CREATE TABLE app_settings (id TEXT NOT NULL PRIMARY KEY);
            CREATE TABLE template_exercises (id TEXT NOT NULL PRIMARY KEY);
            CREATE TABLE session_exercises (id TEXT NOT NULL PRIMARY KEY);
            PRAGMA user_version = 5;
          ''');
        },
      ),
    );
    final upgraded = db;

    final set = await upgraded.select(upgraded.setEntries).getSingle();
    expect(set.id, 'old-set');
    expect(set.weight, 30);
    expect(set.reps, 15);
    expect(set.rpe, 9);
    expect(set.notes, 'Controlled tempo');
    expect(set.status, SetStatus.completed);
    expect(set.completedAt, isNotNull);
    expect(set.partials, isNull);
    expect(
      (await upgraded.customSelect('PRAGMA user_version').getSingle())
          .read<int>('user_version'),
      10,
    );

    await upgraded
        .update(upgraded.setEntries)
        .write(const SetEntriesCompanion(partials: Value(4)));
    expect(
      (await upgraded.select(upgraded.setEntries).getSingle()).partials,
      4,
    );
  });

  test('upgrades v6 workouts and records equipment busy without losing notes', () async {
    await db.close();
    db = QuadrilleDatabase.forTesting(
      NativeDatabase.memory(
        setup: (sqlite) {
          // Frozen v6 workout table, independent of current generated schema.
          sqlite.execute('''
            CREATE TABLE workout_sessions (
              id TEXT NOT NULL PRIMARY KEY,
              template_id TEXT,
              name TEXT NOT NULL,
              status TEXT NOT NULL DEFAULT 'active',
              started_at INTEGER NOT NULL,
              completed_at INTEGER,
              general_notes TEXT,
              created_at INTEGER NOT NULL,
              updated_at INTEGER NOT NULL,
              deleted_at INTEGER
            );
            INSERT INTO workout_sessions (
              id, name, started_at, general_notes, created_at, updated_at
            ) VALUES ('workout', 'Push A', 100, 'Keep this note', 100, 100);
            CREATE TABLE app_settings (id TEXT NOT NULL PRIMARY KEY);
            CREATE TABLE template_exercises (id TEXT NOT NULL PRIMARY KEY);
            CREATE TABLE session_exercises (id TEXT NOT NULL PRIMARY KEY);
            PRAGMA user_version = 6;
          ''');
        },
      ),
    );
    final workout = await db.select(db.workoutSessions).getSingle();
    expect(workout.name, 'Push A');
    expect(workout.generalNotes, 'Keep this note');

    final reports = EquipmentBusyRepository(db);
    await reports.recordBusy('Bench', at: DateTime(2026, 11, 2, 17));
    expect((await reports.watchHistory('Bench').first).times.single.hour, 17);
  });

  test(
    'v8 exercises keep their data and have unknown barbell classification',
    () async {
      await db.close();
      db = QuadrilleDatabase.forTesting(
        NativeDatabase.memory(
          setup: (sqlite) {
            // Freeze the exercise row schema before barbell classification.
            const columns = '''
            id TEXT NOT NULL PRIMARY KEY,
            display_name TEXT NOT NULL,
            order_label TEXT NOT NULL,
            sort_index INTEGER NOT NULL,
            superset_group TEXT,
            rep_min INTEGER,
            rep_max INTEGER,
            duration_min_seconds INTEGER,
            duration_max_seconds INTEGER,
            is_unilateral INTEGER NOT NULL DEFAULT 0,
            load_kind TEXT NOT NULL DEFAULT 'externalWeight',
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL,
            deleted_at INTEGER
          ''';
            sqlite.execute('''
            CREATE TABLE template_exercises (
              $columns,
              template_id TEXT NOT NULL,
              exercise_id TEXT,
              target_sets INTEGER NOT NULL DEFAULT 3,
              rest_seconds INTEGER NOT NULL DEFAULT 120,
              notes TEXT
            );
            CREATE TABLE session_exercises (
              $columns,
              session_id TEXT NOT NULL,
              source_template_exercise_id TEXT,
              planned_sets INTEGER NOT NULL DEFAULT 3,
              planned_rest_seconds INTEGER NOT NULL DEFAULT 120,
              planned_notes TEXT,
              session_notes TEXT
            );
            INSERT INTO template_exercises (
              id, template_id, display_name, order_label, sort_index,
              created_at, updated_at
            ) VALUES ('rdl', 'legs', 'Romanian Deadlift', '1', 10, 100, 100);
            INSERT INTO session_exercises (
              id, session_id, source_template_exercise_id, display_name,
              order_label, sort_index, created_at, updated_at
            ) VALUES ('old-rdl', 'prior', 'rdl', 'Romanian Deadlift', '1', 10, 100, 100);
            PRAGMA user_version = 8;
          ''');
          },
        ),
      );

      final template = await db.select(db.templateExercises).getSingle();
      final snapshot = await db.select(db.sessionExercises).getSingle();
      expect(template.displayName, 'Romanian Deadlift');
      expect(snapshot.sourceTemplateExerciseId, template.id);
      expect(template.toJson(), containsPair('uses45LbBarbell', null));
      expect(snapshot.toJson(), containsPair('uses45LbBarbell', null));
    },
  );

  test('round-trips a template with an enum-stored load kind', () async {
    final now = DateTime.now();
    final id = newId();
    await db.into(db.workoutTemplates).insert(
          WorkoutTemplatesCompanion.insert(
            id: id,
            name: 'Day 1 Push A',
            createdAt: now,
            updatedAt: now,
          ),
        );
    await db.into(db.templateExercises).insert(
          TemplateExercisesCompanion.insert(
            id: newId(),
            templateId: id,
            displayName: 'Overhead Press',
            orderLabel: '1',
            sortIndex: 100,
            loadKind: const Value(LoadKind.externalWeight),
            createdAt: now,
            updatedAt: now,
          ),
        );

    final rows = await db.select(db.templateExercises).get();
    expect(rows, hasLength(1));
    expect(rows.single.displayName, 'Overhead Press');
    expect(rows.single.loadKind, LoadKind.externalWeight);
  });

  test('enforces foreign keys (cascade delete)', () async {
    final now = DateTime.now();
    final templateId = newId();
    await db.into(db.workoutTemplates).insert(
          WorkoutTemplatesCompanion.insert(
            id: templateId,
            name: 'Throwaway',
            createdAt: now,
            updatedAt: now,
          ),
        );
    await db.into(db.templateExercises).insert(
          TemplateExercisesCompanion.insert(
            id: newId(),
            templateId: templateId,
            displayName: 'Squat',
            orderLabel: '1',
            sortIndex: 100,
            createdAt: now,
            updatedAt: now,
          ),
        );

    await (db.delete(db.workoutTemplates)
          ..where((t) => t.id.equals(templateId)))
        .go();

    final remaining = await db.select(db.templateExercises).get();
    expect(remaining, isEmpty, reason: 'cascade should remove child rows');
  });
}

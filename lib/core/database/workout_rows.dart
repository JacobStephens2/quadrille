import 'dart:math' show max;

import 'package:drift/drift.dart';

import 'database.dart';

/// Reads and writes Workout rows, including tombstones, in one Local profile.
class WorkoutRows {
  WorkoutRows(this._db);

  static const String formatTag = 'quadrille.backup';
  static const int formatVersion = 2;

  // Also used by Backup transfer to count the input rows it reports.
  static const String exercisesKey = 'exercises';
  static const String templatesKey = 'workoutTemplates';
  static const String sessionsKey = 'workoutSessions';
  static const String setsKey = 'setEntries';

  final QuadrilleDatabase _db;

  // Parents precede children for writes. Clearing traverses the reverse order.
  late final _tables = <_WorkoutTable>[
    _DriftWorkoutTable(exercisesKey, _db.exercises, Exercise.fromJson),
    _DriftWorkoutTable(
      templatesKey,
      _db.workoutTemplates,
      WorkoutTemplate.fromJson,
    ),
    _DriftWorkoutTable(
      'templateExercises',
      _db.templateExercises,
      TemplateExercise.fromJson,
      preserveBarbellChoice: true,
    ),
    _DriftWorkoutTable(
      sessionsKey,
      _db.workoutSessions,
      WorkoutSession.fromJson,
    ),
    _DriftWorkoutTable(
      'sessionExercises',
      _db.sessionExercises,
      SessionExercise.fromJson,
      preserveBarbellChoice: true,
    ),
    _DriftWorkoutTable(setsKey, _db.setEntries, SetEntry.fromJson),
    _DriftWorkoutTable(
      'equipmentBusyReports',
      _db.equipmentBusyReports,
      EquipmentBusyReport.fromJson,
    ),
  ];

  Future<Map<String, List<Map<String, dynamic>>>> readTables() async => {
    for (final table in _tables) table.key: await table.read(_db),
  };

  /// Exports the v2 payload used by Account sync and guest adoption.
  Future<Map<String, dynamic>> exportSyncPayload() async => {
    'format': formatTag,
    'version': formatVersion,
    'tables': await readTables(),
  };

  /// Applies Workout row merge and completes after its transaction commits.
  Future<void> merge(Map<String, dynamic> payload) async {
    final tables = PayloadTables(
      (payload['tables'] as Map?)?.cast<String, dynamic>() ?? const {},
    );
    await _db.transaction(() async {
      for (final table in _tables) {
        await table.merge(_db, tables);
      }
    });
  }

  /// Replaces Workout rows in the caller's transaction on this database.
  Future<void> replace(PayloadTables tables) async {
    await clear();
    await _db.batch((batch) {
      for (final table in _tables) {
        table.insertReplacement(batch, tables);
      }
    });
  }

  /// Clears Workout rows in the caller's transaction on this database.
  Future<void> clear() async {
    for (final table in _tables.reversed) {
      await table.clear(_db);
    }
  }
}

/// The table lists inside a row payload, after its envelope is handled.
class PayloadTables {
  const PayloadTables(this._tables);

  final Map<String, dynamic> _tables;

  bool containsKey(String key) => _tables.containsKey(key);

  List<Map<String, dynamic>> rows(String key) =>
      (_tables[key] as List? ?? const [])
          .map((row) => (row as Map).cast<String, dynamic>())
          .toList();
}

abstract class _WorkoutTable {
  const _WorkoutTable(this.key);
  final String key;

  Future<List<Map<String, dynamic>>> read(QuadrilleDatabase db);
  Future<void> merge(QuadrilleDatabase db, PayloadTables tables);
  void insertReplacement(Batch batch, PayloadTables tables);
  Future<void> clear(QuadrilleDatabase db);
}

class _DriftWorkoutTable<T extends Table, D extends DataClass>
    extends _WorkoutTable {
  const _DriftWorkoutTable(
    super.key,
    this.table,
    this.decode, {
    this.preserveBarbellChoice = false,
  });

  static const _barbellChoiceField = 'uses45LbBarbell';

  final TableInfo<T, D> table;
  final Insertable<D> Function(Map<String, dynamic>) decode;
  final bool preserveBarbellChoice;

  @override
  Future<List<Map<String, dynamic>>> read(QuadrilleDatabase db) async => [
    for (final row in await db.select(table).get()) row.toJson(),
  ];

  @override
  Future<void> clear(QuadrilleDatabase db) => db.delete(table).go();

  @override
  void insertReplacement(Batch batch, PayloadTables tables) {
    for (final row in tables.rows(key)) {
      batch.insert(table, decode(row), mode: InsertMode.insertOrReplace);
    }
  }

  @override
  Future<void> merge(QuadrilleDatabase db, PayloadTables tables) async {
    final incoming = tables.rows(key);
    if (incoming.isEmpty) return;

    // Keep the original local rows for all comparisons, including repeated IDs.
    final localRows = {
      for (final row in await read(db)) row['id'] as String: row,
    };
    await db.batch((batch) {
      for (final incomingRow in incoming) {
        final id = incomingRow['id'] as String?;
        if (id == null) continue;
        final local = localRows[id];
        if (local != null &&
            _rowTimestamp(incomingRow) < _rowTimestamp(local)) {
          continue;
        }

        final localChoice = local?[_barbellChoiceField];
        final row =
            preserveBarbellChoice &&
                localChoice is bool &&
                !incomingRow.containsKey(_barbellChoiceField)
            ? {...incomingRow, _barbellChoiceField: localChoice}
            : incomingRow;
        // Write explicit nulls and update in place to preserve foreign keys.
        final values = RawValuesInsertable<D>(decode(row).toColumns(false));
        batch.insert(table, values, onConflict: DoUpdate((_) => values));
      }
    });
  }

  static int _rowTimestamp(Map<String, dynamic> row) {
    // The wire format serializes timestamps in milliseconds.
    int asInt(Object? value) => value is num ? value.toInt() : 0;
    return max(asInt(row['updatedAt']), asInt(row['deletedAt']));
  }
}

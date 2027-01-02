import 'dart:math' show max;

import 'package:drift/drift.dart';

import '../domain/enums.dart';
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
  /// Only a three-way comparison or explicit owner choice may override the
  /// timestamp check. A guest restore must carry its sync pause into adoption.
  Future<void> merge(
    Map<String, dynamic> payload, {
    bool resolved = false,
    bool pauseSync = false,
  }) async {
    final tables = PayloadTables(
      (payload['tables'] as Map?)?.cast<String, dynamic>() ?? const {},
    );
    await _db.transaction(() async {
      for (final table in _tables) {
        await table.merge(_db, tables, resolved);
      }
      if (pauseSync) {
        await _db
            .into(_db.syncCheckpoints)
            .insertOnConflictUpdate(
              const SyncCheckpointsCompanion(id: Value(1), paused: Value(true)),
            );
      }
    });
  }

  Future<void> removeTemplateExercise(String id) {
    final table = _db.templateExercises;
    return _removeRow(
      table,
      table.id.equals(id) & table.deletedAt.isNull(),
      table.updatedAt,
      (stamp) => TemplateExercisesCompanion(updatedAt: stamp, deletedAt: stamp),
    );
  }

  Future<void> removeSetEntry(String id) {
    final table = _db.setEntries;
    return _removeRow(
      table,
      table.id.equals(id) & table.deletedAt.isNull(),
      table.updatedAt,
      (stamp) => SetEntriesCompanion(updatedAt: stamp, deletedAt: stamp),
    );
  }

  Future<void> undoEquipmentBusyReport(String id) {
    final table = _db.equipmentBusyReports;
    return _removeRow(
      table,
      table.id.equals(id) & table.deletedAt.isNull(),
      table.updatedAt,
      (stamp) =>
          EquipmentBusyReportsCompanion(updatedAt: stamp, deletedAt: stamp),
    );
  }

  Future<void> _removeRow<T extends Table, D extends DataClass>(
    TableInfo<T, D> table,
    Expression<bool> liveTarget,
    DateTimeColumn updatedAt,
    Insertable<D> Function(Value<DateTime>) tombstone,
  ) => _db.transaction(() async {
    final row =
        await (_db.selectOnly(table)
              ..addColumns([updatedAt])
              ..where(liveTarget))
            .getSingleOrNull();
    if (row == null) return;
    final stamp = _deletionStamp([row.read(updatedAt)]);
    await (_db.update(table)..where((_) => liveTarget)).write(tombstone(stamp));
  });

  /// Tombstones exercises and Set entries of one workout in the caller's
  /// transaction.
  Future<void> removeSessionWork({
    required Set<String> exerciseIds,
    required Set<String> setIds,
  }) => _stampSessionWork(exerciseIds, setIds, deleted: true);

  /// Brings back what [removeSessionWork] tombstoned, in the caller's
  /// transaction. The newer stamp also wins over tombstones already synced.
  Future<void> restoreSessionWork({
    required Set<String> exerciseIds,
    required Set<String> setIds,
  }) => _stampSessionWork(exerciseIds, setIds, deleted: false);

  /// A completed set never stays under an exercise another device left out.
  Future<void> reviveLoggedExercises() async {
    final e = _db.sessionExercises, s = _db.setEntries, w = _db.workoutSessions;
    final logged = _db.selectOnly(s)
      ..addColumns([s.sessionExerciseId])
      ..where(s.deletedAt.isNull() & s.status.equalsValue(SetStatus.completed));
    final live = _db.selectOnly(w)
      ..addColumns([w.id])
      ..where(w.deletedAt.isNull());
    final gone =
        await (_db.select(e)..where(
              (e) =>
                  e.deletedAt.isNotNull() &
                  e.id.isInQuery(logged) &
                  e.sessionId.isInQuery(live),
            ))
            .get();
    if (gone.isEmpty) return;
    await restoreSessionWork(
      exerciseIds: {for (final e in gone) e.id},
      setIds: const {},
    );
  }

  Future<void> _stampSessionWork(
    Set<String> exerciseIds,
    Set<String> setIds, {
    required bool deleted,
  }) async {
    final exercises = await (_db.select(
      _db.sessionExercises,
    )..where((e) => e.id.isIn(exerciseIds))).get();
    final sets = await (_db.select(
      _db.setEntries,
    )..where((s) => s.id.isIn(setIds))).get();
    final stamp = _deletionStamp([
      for (final e in exercises) ...[e.updatedAt, e.deletedAt],
      for (final s in sets) ...[s.updatedAt, s.deletedAt],
    ]);
    final deletedAt = deleted ? stamp : const Value<DateTime?>(null);
    await (_db.update(
      _db.sessionExercises,
    )..where((e) => e.id.isIn(exerciseIds))).write(
      SessionExercisesCompanion(updatedAt: stamp, deletedAt: deletedAt),
    );
    await (_db.update(_db.setEntries)..where((s) => s.id.isIn(setIds))).write(
      SetEntriesCompanion(updatedAt: stamp, deletedAt: deletedAt),
    );
  }

  Future<bool> deleteSession(
    String sessionId, {
    required SessionStatus requiredStatus,
  }) {
    final sessions = _db.workoutSessions;
    final liveTarget =
        sessions.id.equals(sessionId) &
        sessions.deletedAt.isNull() &
        sessions.status.equalsValue(requiredStatus);
    return _db.transaction(() async {
      final session = await (_db.select(
        sessions,
      )..where((_) => liveTarget)).getSingleOrNull();
      if (session == null) return false;
      final exercises = await (_db.select(
        _db.sessionExercises,
      )..where((e) => e.sessionId.equals(sessionId))).get();
      final exerciseIds = exercises.map((e) => e.id).toList();
      final sets = await (_db.select(
        _db.setEntries,
      )..where((s) => s.sessionExerciseId.isIn(exerciseIds))).get();
      // Merge compares each child independently, including earlier tombstones.
      final stamp = _deletionStamp([
        session.updatedAt,
        for (final e in exercises) ...[e.updatedAt, e.deletedAt],
        for (final s in sets) ...[s.updatedAt, s.deletedAt],
      ]);
      final changed = await (_db.update(sessions)..where((_) => liveTarget))
          .write(WorkoutSessionsCompanion(deletedAt: stamp, updatedAt: stamp));
      if (changed == 0) return false;
      await (_db.update(_db.sessionExercises)
            ..where((e) => e.sessionId.equals(sessionId)))
          .write(SessionExercisesCompanion(deletedAt: stamp, updatedAt: stamp));
      if (exerciseIds.isNotEmpty) {
        await (_db.update(_db.setEntries)
              ..where((s) => s.sessionExerciseId.isIn(exerciseIds)))
            .write(SetEntriesCompanion(deletedAt: stamp, updatedAt: stamp));
      }
      return true;
    });
  }

  // Drift persists whole seconds, and incoming rows win ties in merge.
  Value<DateTime> _deletionStamp(Iterable<DateTime?> timestamps) {
    var stamp = DateTime.now();
    for (final previous in timestamps.whereType<DateTime>()) {
      final minimum = previous.add(const Duration(seconds: 1));
      if (minimum.isAfter(stamp)) stamp = minimum;
    }
    return Value(stamp);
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
  Future<void> merge(QuadrilleDatabase db, PayloadTables tables, bool resolved);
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
  Future<void> merge(
    QuadrilleDatabase db,
    PayloadTables tables,
    bool resolved,
  ) async {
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
        if (!resolved &&
            local != null &&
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

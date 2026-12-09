import 'dart:math' show max;

import 'package:drift/drift.dart';

import '../../../core/database/database.dart';

/// Reconciles workout rows and tombstones into one captured Local profile.
class WorkoutRowMerge {
  WorkoutRowMerge(this._db);

  static const _barbellChoiceField = 'uses45LbBarbell';

  final QuadrilleDatabase _db;

  /// Applies the workout tables in one transaction, with incoming rows winning
  /// ties. The returned future completes after the transaction commits.
  Future<void> apply(Map<String, dynamic> payload) async {
    final tables = (payload['tables'] as Map?)?.cast<String, dynamic>() ?? {};
    List<Map<String, dynamic>> rows(String key) =>
        (tables[key] as List? ?? const [])
            .map((row) => (row as Map).cast<String, dynamic>())
            .toList();

    await _db.transaction(() async {
      // Parents first so children can refer to newly inserted rows.
      await _mergeTable(_db.exercises, rows('exercises'), Exercise.fromJson);
      await _mergeTable(
        _db.workoutTemplates,
        rows('workoutTemplates'),
        WorkoutTemplate.fromJson,
      );
      await _mergeTable(
        _db.templateExercises,
        rows('templateExercises'),
        TemplateExercise.fromJson,
        preserveBarbellChoice: true,
      );
      await _mergeTable(
        _db.workoutSessions,
        rows('workoutSessions'),
        WorkoutSession.fromJson,
      );
      await _mergeTable(
        _db.sessionExercises,
        rows('sessionExercises'),
        SessionExercise.fromJson,
        preserveBarbellChoice: true,
      );
      await _mergeTable(_db.setEntries, rows('setEntries'), SetEntry.fromJson);
      await _mergeTable(
        _db.equipmentBusyReports,
        rows('equipmentBusyReports'),
        EquipmentBusyReport.fromJson,
      );
    });
  }

  Future<void> _mergeTable<T extends Table, D extends DataClass>(
    TableInfo<T, D> table,
    List<Map<String, dynamic>> incoming,
    Insertable<D> Function(Map<String, dynamic>) fromJson, {
    bool preserveBarbellChoice = false,
  }) async {
    if (incoming.isEmpty) return;
    // JSON timestamps are milliseconds. Keep the original rows for every
    // comparison, including repeated incoming IDs within this table.
    final localRows = <String, Map<String, dynamic>>{};
    for (final row in await _db.select(table).get()) {
      final json = row.toJson();
      localRows[json['id'] as String] = json;
    }

    await _db.batch((batch) {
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
        final values = RawValuesInsertable<D>(fromJson(row).toColumns(false));
        batch.insert(table, values, onConflict: DoUpdate((_) => values));
      }
    });
  }

  static int _rowTimestamp(Map<String, dynamic> row) {
    int asInt(Object? value) => value is num ? value.toInt() : 0;
    return max(asInt(row['updatedAt']), asInt(row['deletedAt']));
  }
}

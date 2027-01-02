import 'dart:convert';
import 'dart:math';

import 'package:collection/collection.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/database/database.dart';
import '../../core/database/workout_rows.dart';
import '../../core/providers.dart';
import '../auth/data/auth_api.dart';

typedef SyncRow = Map<String, dynamic>;
typedef _Index = Map<String, Map<String, SyncRow>>;

const _initial = SyncCheckpoint(
  id: 1,
  revision: 0,
  conflicts: '[]',
  paused: false,
  generation: 0,
  pending: false,
);

final checkpointProvider = StreamProvider<SyncCheckpoint>((ref) {
  final db = ref.watch(databaseProvider);
  return db
      .select(db.syncCheckpoints)
      .watchSingleOrNull()
      .map((row) => row ?? _initial);
});

_Index _index(SyncRow? tables) => {
  if (tables != null)
    for (final e in tables.entries)
      e.key: {
        for (final row in (e.value as List).cast<SyncRow>())
          row['id'] as String: row,
      },
};

_Index _base(SyncCheckpoint point) => _index(
  point.snapshot == null ? null : jsonDecode(point.snapshot!) as SyncRow,
);

/// Drift stores seconds. Compare content, including deletion, independently
/// of write timestamps and JSON key order.
bool _same(SyncRow? a, SyncRow? b) {
  if (a == null || b == null) return a == b;
  SyncRow fields(SyncRow row) => {
    for (final e in row.entries)
      if (e.key != 'updatedAt' && e.value != null)
        e.key: e.key == 'deletedAt' ? true : e.value,
  };
  return const DeepCollectionEquality().equals(fields(a), fields(b));
}

int _stamp(SyncRow row) =>
    max((row['updatedAt'] as int?) ?? 0, (row['deletedAt'] as int?) ?? 0);

List<SyncRow> conflictsOf(SyncCheckpoint point) =>
    (jsonDecode(point.conflicts) as List).cast<SyncRow>();

String _key(String table, SyncRow row) => '$table/${row['id']}';

/// The last known cloud rows and unresolved choices belong to this database.
/// A restore changes generation even if this same database remains open.
class SyncJournal {
  SyncJournal(this.db) : rows = WorkoutRows(db);
  final QuadrilleDatabase db;
  final WorkoutRows rows;

  Future<SyncCheckpoint> read() async =>
      await db.select(db.syncCheckpoints).getSingleOrNull() ?? _initial;

  Future<void> _save(SyncCheckpoint next) async {
    await db.into(db.syncCheckpoints).insertOnConflictUpdate(next);
  }

  Future<void> pauseForRestore() async {
    final point = await read();
    await _save(
      _initial.copyWith(paused: true, generation: point.generation + 1),
    );
  }

  Future<void> check(SyncCheckpoint expected) async {
    final point = await read();
    if (point.generation != expected.generation ||
        (point.paused && !expected.paused)) {
      throw const AuthException(
        'Backup restored. Choose Merge with account to resume.',
      );
    }
  }

  /// Returns only a dirty flag to the scheduler. Manual uploads retain the
  /// complete v2 contract, excluding rows still awaiting an owner choice.
  Future<({SyncRow payload, bool dirty})> prepare(SyncCheckpoint point) async {
    final payload = await rows.exportSyncPayload();
    final tables = payload['tables'] as SyncRow;
    final base = _base(point);
    final excluded = conflictsOf(point).map((c) => c['key']).toSet();
    var changed = false;
    for (final table in tables.entries) {
      final values = (table.value as List).cast<SyncRow>();
      values.removeWhere((row) => excluded.contains(_key(table.key, row)));
      for (final row in values) {
        final old = base[table.key]?[row['id']];
        if (_same(row, old)) continue;
        changed = true;
        if (old != null && _stamp(row) <= _stamp(old)) {
          row['updatedAt'] = (_stamp(old) ~/ 1000 + 1) * 1000;
          if (row['deletedAt'] != null) row['deletedAt'] = row['updatedAt'];
        }
      }
    }
    return (payload: payload, dirty: changed);
  }

  Future<bool> markPending(SyncCheckpoint point) async {
    final outgoing = await prepare(point);
    final dirty = outgoing.dirty;
    final conflicts = conflictsOf(point);
    if (conflicts.isNotEmpty) {
      // The owner can keep editing while a choice is open. Always show the
      // current device version, and drop the choice if both now agree.
      final local = _index(await rows.readTables());
      conflicts.removeWhere((c) {
        final device = local[c['table']]?[c['device']['id']];
        c['device'] = device;
        return device == null || _same(device, c['cloud'] as SyncRow);
      });
    }
    final encoded = jsonEncode(conflicts);
    if (dirty != point.pending || encoded != point.conflicts) {
      await check(point);
      await _save(point.copyWith(pending: dirty, conflicts: encoded));
    }
    return dirty;
  }

  /// Three-way merge. Keep a disputed device row in place and its cloud
  /// counterpart in the checkpoint. Never send that row back until resolved.
  Future<void> receive(
    SyncCheckpoint point,
    int revision,
    SyncRow payload, {
    bool uploaded = false,
  }) => db.transaction(() async {
    await check(point);
    final base = _base(point);
    final cloud = payload['tables'] as SyncRow;
    final local = _index(await rows.readTables());
    final before = conflictsOf(point).map((c) => c['key']).toSet();
    final conflicts = <SyncRow>[];
    final apply = <String, List<SyncRow>>{};
    for (final table in cloud.entries) {
      for (final remote in (table.value as List).cast<SyncRow>()) {
        final id = remote['id'];
        final device = local[table.key]?[id];
        if (_same(device, remote)) continue;
        final old = base[table.key]?[id];
        final key = _key(table.key, remote);
        if (device != null) {
          if (before.contains(key) ||
              point.paused ||
              (!uploaded &&
                  point.snapshot != null &&
                  !_same(device, old) &&
                  !_same(remote, old))) {
            conflicts.add({
              'key': key,
              'table': table.key,
              if (table.key == 'setEntries')
                'exercise':
                    local['sessionExercises']?[device['sessionExerciseId']]?['displayName'],
              'device': device,
              'cloud': remote,
            });
            continue;
          }
          // A local edit made during an upload belongs to the next upload.
          if (uploaded ||
              _same(remote, old) ||
              (point.snapshot == null && _stamp(device) > _stamp(remote))) {
            continue;
          }
        }
        (apply[table.key] ??= []).add(remote);
      }
    }
    if (apply.isNotEmpty) await rows.merge({'tables': apply}, resolved: true);
    await rows.reviveLoggedExercises();
    final next = point.copyWith(
      snapshot: Value(jsonEncode(cloud)),
      revision: revision,
      conflicts: jsonEncode(conflicts),
      paused: false,
    );
    final dirty = (await prepare(next)).dirty;
    await _save(next.copyWith(pending: dirty));
  });

  Future<void> resolve(SyncRow choice, {required bool useDevice}) =>
      db.transaction(() async {
        final point = await read();
        final conflicts = conflictsOf(point);
        final match = conflicts
            .where((c) => const DeepCollectionEquality().equals(choice, c))
            .firstOrNull;
        final table = choice['table'] as String;
        final device = choice['device'] as SyncRow;
        final local = _index(await rows.readTables())[table]?[device['id']];
        if (point.paused || match == null || !_same(local, device)) {
          throw const AuthException(
            'This record changed. Refresh the conflict and try again.',
          );
        }
        if (!useDevice) {
          await rows.merge({
            'tables': {
              table: [choice['cloud']],
            },
          }, resolved: true);
        }
        await rows.reviveLoggedExercises();
        conflicts.remove(match);
        await _save(
          point.copyWith(
            conflicts: jsonEncode(conflicts),
            pending: useDevice || point.pending,
          ),
        );
      });
}

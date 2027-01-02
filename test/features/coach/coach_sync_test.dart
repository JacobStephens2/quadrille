import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:quadrille/core/database/database.dart';
import 'package:quadrille/core/domain/enums.dart';
import 'package:quadrille/features/session/domain/session_trim.dart';
import 'package:quadrille/features/sync/sync_journal.dart';

import 'coach_fixture.dart';

/// The account server's rule: the later row wins, and ties go to the upload.
class _Cloud {
  Map<String, dynamic> tables = {};
  int revision = 0;

  static int _stamp(SyncRow row) => [
    (row['updatedAt'] as int?) ?? 0,
    (row['deletedAt'] as int?) ?? 0,
  ].reduce((a, b) => a > b ? a : b);

  void put(SyncRow payload) {
    (payload['tables'] as SyncRow).forEach((name, rows) {
      final byId = {
        for (final row in (tables[name] as List? ?? []).cast<SyncRow>())
          row['id']: row,
      };
      for (final row in (rows as List).cast<SyncRow>()) {
        final old = byId[row['id']];
        if (old == null || _stamp(row) >= _stamp(old)) byId[row['id']] = row;
      }
      tables[name] = byId.values.toList();
    });
    revision++;
  }

  Map<String, dynamic> get payload => {'tables': tables};
}

/// Coach changes to a workout under way, with Account sync running after every
/// change as it does while the app is open.
void main() {
  late CoachFixture phone;
  late CoachFixture tablet;
  late _Cloud cloud;
  late String id;

  /// As in Account sync: a stale upload is refused, so download and retry.
  Future<void> upload(QuadrilleDatabase db) async {
    final journal = SyncJournal(db);
    var point = await journal.read();
    if (point.revision != cloud.revision) {
      await journal.receive(point, cloud.revision, cloud.payload);
      point = await journal.read();
    }
    final outgoing = await journal.prepare(point);
    if (!outgoing.dirty) return;
    cloud.put(outgoing.payload);
    await journal.receive(point, cloud.revision, cloud.payload, uploaded: true);
  }

  Future<Map<String, List<SetStatus>>> seen(CoachFixture f) async => {
    for (final row in await f.sessions.readGrid(id))
      row.exercise.displayName: [for (final set in row.sets) set.status],
  };

  Future<void> bothShow(Map<String, List<SetStatus>> expected) async {
    await upload(phone.db);
    await upload(tablet.db);
    expect(await seen(phone), expected);
    expect(await seen(tablet), expected);
    for (final f in [phone, tablet]) {
      expect(conflictsOf(await SyncJournal(f.db).read()), isEmpty);
    }
  }

  setUp(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    phone = CoachFixture();
    tablet = CoachFixture();
    cloud = _Cloud();
    await phone.seedTemplate([row('Bench', '1'), row('Fly', '2')]);
    id = await phone.sessions.startFromTemplate(phone.templateId);
  });
  tearDown(() async {
    await phone.close();
    await tablet.close();
  });

  const pending = SetStatus.pending;
  const full = {
    'Bench': [pending, pending, pending],
    'Fly': [pending, pending, pending],
  };

  Future<SessionTrim> trim() async {
    final [bench, fly] = await phone.sessions.readGrid(id);
    return (await phone.sessions.trimSession(id, {
      bench.sets.last.id,
      for (final set in fly.sets) set.id,
    }))!;
  }

  test('a trim reaches the other device, and so does its undo', () async {
    await bothShow(full);
    final trimmed = await trim();
    await bothShow({
      'Bench': [pending, pending],
    });
    expect(await phone.sessions.undoTrim(trimmed), isTrue);
    await bothShow(full);
  });

  test('an undo before the trim was ever sent changes nothing', () async {
    await bothShow(full);
    await phone.sessions.undoTrim(await trim());
    await bothShow(full);
  });

  test('a set done elsewhere is never lost to a trim', () async {
    await bothShow(full);
    final fly = (await tablet.sessions.readGrid(id)).last;
    await tablet.sessions.saveSet(fly.sets.first.id, weight: 30, reps: 12);
    await upload(tablet.db);
    await trim();
    await upload(phone.db);

    // Both edits are kept for the owner to choose between.
    final conflicts = conflictsOf(await SyncJournal(phone.db).read());
    expect([
      for (final c in conflicts) (c['cloud'] as Map)['id'],
    ], contains(fly.sets.first.id));
    final stored = (cloud.tables['setEntries'] as List)
        .cast<SyncRow>()
        .singleWhere((set) => set['id'] == fly.sets.first.id);
    expect(stored['status'], SetStatus.completed.name);
    expect(stored['deletedAt'], isNull);
  });

  test('a swap and a postponed exercise reach the other device', () async {
    await bothShow(full);
    final bench = (await phone.sessions.readGrid(id)).first;
    await phone.sessions.postponeExercise(bench.exercise.id);
    await upload(phone.db);
    await upload(tablet.db);
    expect((await seen(phone)).keys, ['Fly', 'Bench']);
    expect((await seen(tablet)).keys, ['Fly', 'Bench']);
  });
}

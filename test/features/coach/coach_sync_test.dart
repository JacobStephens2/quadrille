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

  /// Uploads from both, the one in [order] first, then shows each the result.
  Future<void> exchange(List<CoachFixture> order) async {
    for (final f in [...order, ...order, ...order]) {
      await upload(f.db);
    }
  }

  Future<List<SyncRow>> conflicts(CoachFixture f) async =>
      conflictsOf(await SyncJournal(f.db).read());

  /// Names of the exercises showing the set the tablet logged.
  Future<List<String>> logged(CoachFixture f) async => [
    for (final row in await f.sessions.readGrid(id))
      if (row.sets.any((s) => s.status == SetStatus.completed && s.reps == 12))
        row.exercise.displayName,
  ];

  for (final phoneFirst in [true, false]) {
    final first = phoneFirst ? 'phone' : 'tablet';
    List<CoachFixture> order() =>
        phoneFirst ? [phone, tablet] : [tablet, phone];

    test('a set logged elsewhere survives a trim, $first first', () async {
      await bothShow(full);
      final fly = (await tablet.sessions.readGrid(id)).last;
      await tablet.sessions.saveSet(fly.sets.first.id, weight: 30, reps: 12);
      await trim();
      await exchange(order());

      // The device that sent last is asked, and can keep the set.
      final asked = order().last;
      final conflict = (await conflicts(asked)).single;
      await SyncJournal(
        asked.db,
      ).resolve(conflict, useDevice: identical(asked, tablet));
      await exchange([asked, order().first]);
      expect(await logged(phone), ['Fly']);
      expect(await logged(tablet), ['Fly']);
      expect(await conflicts(phone), isEmpty);
      expect(await conflicts(tablet), isEmpty);
    });

    test('a set added and logged elsewhere survives, $first first', () async {
      await bothShow(full);
      final fly = (await tablet.sessions.readGrid(id)).last;
      final extra = await tablet.sessions.addSet(fly.exercise.id);
      await tablet.sessions.saveSet(extra, weight: 30, reps: 12);
      await trim();
      await exchange(order());
      expect(await logged(phone), ['Fly']);
      expect(await logged(tablet), ['Fly']);
    });

    test('a set logged elsewhere never joins a swap, $first first', () async {
      await bothShow(full);
      final fly = (await tablet.sessions.readGrid(id)).last;
      await tablet.sessions.saveSet(fly.sets.first.id, weight: 30, reps: 12);
      await phone.sessions.swapExercise(
        fly.exercise.id,
        displayName: 'Dips',
        loadKind: LoadKind.bodyweight,
        isUnilateral: false,
      );
      await exchange(order());
      final asked = order().last;
      await SyncJournal(asked.db).resolve(
        (await conflicts(asked)).single,
        useDevice: identical(asked, tablet),
      );
      await exchange([asked, order().first]);
      for (final f in [phone, tablet]) {
        expect(await logged(f), ['Fly']);
        expect((await seen(f))['Dips'], [pending, pending, pending]);
      }
    });
  }

  test('a swap and a postponed exercise reach the other device', () async {
    await bothShow(full);
    final bench = (await phone.sessions.readGrid(id)).first;
    await phone.sessions.swapExercise(
      bench.exercise.id,
      displayName: 'Dips',
      loadKind: LoadKind.bodyweight,
      isUnilateral: false,
    );
    final dips = (await phone.sessions.readGrid(id)).first;
    expect(await phone.sessions.postponeExercise(dips.exercise.id), isTrue);
    await bothShow({'Fly': full['Fly']!, 'Dips': full['Bench']!});
    expect((await seen(phone)).keys, ['Fly', 'Dips']);
    expect((await seen(tablet)).keys, ['Fly', 'Dips']);
  });
}

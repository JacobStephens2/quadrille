import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quadrille/core/database/database.dart';
import 'package:quadrille/core/database/workout_rows.dart';
import 'package:quadrille/core/domain/enums.dart';
import 'package:quadrille/features/auth/data/auth_api.dart';
import 'package:quadrille/features/backup/data/backup_service.dart';
import 'package:quadrille/features/exercises/data/exercise_history_service.dart';
import 'package:quadrille/features/session/data/session_repository.dart';
import 'package:quadrille/features/settings/data/settings_repository.dart';
import 'package:quadrille/features/sync/sync_journal.dart';

import '../exercises/history_fixture.dart';

void main() {
  late QuadrilleDatabase db;
  late SyncJournal journal;
  late File file;
  Future<void> open() async {
    db = QuadrilleDatabase.forTesting(
      NativeDatabase(file),
      defaultAutoSync: true,
    );
    journal = SyncJournal(db);
  }

  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('quadrille-agent');
    addTearDown(() => dir.delete(recursive: true));
    file = File('${dir.path}/a.sqlite');
    await open();
    addTearDown(() => db.close());
  });

  Future<Map<String, dynamic>> snapshot() =>
      WorkoutRows(db).exportSyncPayload();
  for (final device in [true, false]) {
    test(
      'same set changed offline survives restart, choose device = $device',
      () async {
        final f = HistoryFixture(db);
        await f.workout('s', status: SessionStatus.active);
        await f.set('other', 's-exercise', number: 2, reps: 5);
        await journal.receive(await journal.read(), 1, await snapshot());
        final cloud = await snapshot();
        final records = cloud['tables']['setEntries'] as List;
        records.first['reps'] = 10;
        records.first['weight'] = 80.0;
        records.last['reps'] = 12;
        await SessionRepository(db).saveSet('s-set', reps: 8, weight: 80);
        await journal.receive(await journal.read(), 2, cloud);
        await db.close();
        await open();
        final point = await journal.read();
        final choice = conflictsOf(point).single;
        expect(choice['device']['reps'], 8);
        expect(choice['cloud']['reps'], 10);
        final send = await journal.prepare(point);
        expect(send.dirty, isFalse);
        expect(
          (send.payload['tables']['setEntries'] as List).single['reps'],
          12,
        );
        await journal.resolve(choice, useDevice: device);
        final next = await journal.read();
        expect(conflictsOf(next), isEmpty);
        expect((await journal.prepare(next)).dirty, device);
        final stored = await (db.select(
          db.setEntries,
        )..where((s) => s.id.equals('s-set'))).getSingle();
        expect(stored.reps, device ? 8 : 10);
      },
    );
  }

  test(
    'restoring pauses automatic sync across restart and invalidates older responses',
    () async {
      expect((await SettingsRepository(db).read()).autoSync, isTrue);
      await HistoryFixture(db).workout('session');
      final before = await journal.read();
      final cloud = await snapshot();
      final service = BackupService(db);
      final backup = await service.exportJson(now: DateTime.now());
      await SettingsRepository(db).update(autoSync: false);
      await service.importJson(backup);
      await expectLater(
        journal.receive(before, 1, cloud),
        throwsA(isA<AuthException>()),
      );
      await db.close();
      await open();
      expect((await SettingsRepository(db).read()).autoSync, isFalse);
      final restored = await journal.read();
      expect(restored.paused, isTrue);
      cloud['tables']['setEntries'].first['reps'] = 15;
      await journal.receive(restored, 2, cloud);
      expect((await journal.read()).paused, isFalse);
      expect(conflictsOf(await journal.read()).single['cloud']['reps'], 15);
    },
  );

  test(
    'no repeated upload after an agent edit, local change in flight survives',
    () async {
      await HistoryFixture(db).workout('current', status: SessionStatus.active);
      final first = await snapshot();
      await journal.receive(await journal.read(), 1, first);
      final remote = await snapshot();
      remote['tables']['setEntries'].first['reps'] = 11;
      await journal.receive(await journal.read(), 2, remote);
      final point = await journal.read();
      expect((await journal.prepare(point)).dirty, isFalse);
      await SessionRepository(db).saveSet('current-set', reps: 13);
      final outgoing = await journal.prepare(point);
      expect(outgoing.dirty, isTrue);
      await SessionRepository(db).saveSet('current-set', reps: 14);
      await journal.receive(point, 3, outgoing.payload, uploaded: true);
      expect((await journal.read()).pending, isTrue);
      expect((await db.select(db.setEntries).getSingle()).reps, 14);
    },
  );

  test(
    'records compare mixed-unit loads without changing the logged unit',
    () async {
      final f = HistoryFixture(db);
      await f.workout('one');
      await f.set('two', 'one-exercise', weight: 150, number: 2);
      await (db.update(db.setEntries)..where((s) => s.id.equals('one-set')))
          .write(const SetEntriesCompanion(weightUnit: Value(WeightUnit.kg)));
      final result = await ExerciseHistoryService(
        db,
      ).watchForName('Bench Press').first;
      expect(result.stats.heaviestWeight, closeTo(220.462, 0.001));
      expect(result.stats.bestSet!.weightUnit, WeightUnit.kg);
      expect(result.stats.bestEstimatedOneRepMax, closeTo(293.95, 0.01));
    },
  );

  final fixture = Platform.environment['QUADRILLE_TEST_FIXTURE'];
  if (fixture != null) {
    test('real FastAPI workout snapshot opens in Drift', () async {
      final data =
          jsonDecode(await File(fixture).readAsString())
              as Map<String, dynamic>;
      await journal.receive(await journal.read(), 1, data);
      expect((await journal.read()).pending, isFalse);
      final session = (await SessionRepository(db).watchHistory().first).single;
      final grid = await SessionRepository(db).readGrid(session.id);
      expect(grid.length, 2);
      expect(grid.first.sets.first.weight, 150);
      expect(grid.first.sets.first.weightUnit, WeightUnit.lb);
      expect(grid.first.exercise.displayName, 'Développé');
    });
  }
}

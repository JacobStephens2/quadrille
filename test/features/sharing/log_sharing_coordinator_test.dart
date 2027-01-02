import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quadrille/core/database/database.dart';
import 'package:quadrille/core/providers.dart';
import 'package:quadrille/features/auth/auth_controller.dart';
import 'package:quadrille/features/auth/data/auth_api.dart';
import 'package:quadrille/features/session/session_completion_sync.dart';
import 'package:quadrille/features/settings/data/settings_repository.dart';
import 'package:quadrille/features/sharing/log_sharing_coordinator.dart';
import 'package:quadrille/features/sync/sync_coordinator.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:quadrille/features/sync/sync_journal.dart';

import 'sharing_fixture.dart';

final _uploadProvider = Provider<void Function()?>(
  (ref) => captureWorkoutUpload(ref, ref.watch(localProfileGenerationProvider)),
);

void main() {
  late SharingFixture f;
  late LogSharingCoordinator sharing;

  setUp(() async {
    f = SharingFixture();
    await f.open();
    f.signIn();
    await f.addWorkouts(f.a, 2);
    await f.addWorkouts(f.b, 3);
    sharing = f.container.read(logSharingCoordinatorProvider);
  });
  tearDown(() => f.close());

  LogSharingStatus? known() => f.container.read(logSharingStatusProvider);
  Map<String, dynamic> body(http.Request r) =>
      jsonDecode(r.body) as Map<String, dynamic>;
  Future<Object> outcome<T>(Future<T> future) =>
      future.then<Object>((v) => v as Object, onError: (Object e) => e);

  Held hold(String method) {
    final held = Held();
    f.intercept = (request) {
      if (request.method != method || request.url.path != '/research/log') {
        return null;
      }
      f.intercept = null;
      return held();
    };
    return held;
  }

  test('status asks without sending any workout', () async {
    final status = await sharing.status();
    expect([status.available, status.sharing], [true, false]);
    expect(known(), same(status));
    expect(f.methods, ['GET']);
    expect(f.sharing.single.body, isEmpty);
    expect(f.sharing.single.headers['Authorization'], 'Bearer token-a');
  });

  test('start sends the consent and the log, stop deletes it', () async {
    expect((await sharing.start(agreed: true)).workouts, 2);
    final put = f.puts.single;
    expect(body(put)['consent'], {'version': 1, 'adult': true});
    expect(put.headers['X-Quadrille-Expected-Account'], 'a');
    expect(put.body, contains('Back Squat'));
    expect(known()!.sharing, isTrue);

    expect((await sharing.stop()).sharing, isFalse);
    expect(known()!.sharing, isFalse);
    expect(f.methods, ['PUT', 'DELETE']);
  });

  test('start needs an agreement and a finished workout', () async {
    await expectLater(sharing.start(agreed: false), throwsArgumentError);
    await f.a.delete(f.a.workoutSessions).go();
    await expectLater(
      sharing.start(agreed: true),
      throwsA(isA<NothingToShare>()),
    );
    expect(f.requests, isEmpty);
  });

  test('a failed stop leaves sharing on', () async {
    await sharing.start(agreed: true);
    f.intercept = (_) async => http.Response('{"detail":"Broken"}', 500);
    await expectLater(sharing.stop(), throwsA(isA<AuthException>()));
    expect(known()!.sharing, isTrue);
  });

  group('refresh', () {
    test('sends nothing until the server says this account shares', () async {
      await sharing.refreshOnLaunch();
      expect(f.methods, ['GET']);
      // The answer is known now, so a finished workout asks nothing.
      await sharing.refreshAfterFinish();
      expect(f.methods, ['GET']);
    });

    test('sends rows without consent once sharing is confirmed', () async {
      f.shared['a'] = 1;
      await sharing.refreshAfterFinish();
      expect(f.methods, ['GET', 'PUT']);
      expect(body(f.puts.single)['consent'], isNull);
      expect(known()!.workouts, 2);
    });

    test('a restored backup is not sent before it is merged', () async {
      f.shared['a'] = 1;
      await SyncJournal(f.a).pauseForRestore();
      await sharing.refreshOnLaunch();
      expect(f.methods, ['GET']);
    });

    test('checks again before each send', () async {
      f.shared['a'] = 1;
      await sharing.refreshAfterFinish();
      f.shared.clear(); // Stopped on another device.
      await sharing.refreshAfterFinish();
      expect(f.methods, ['GET', 'PUT', 'GET']);
      expect(known()!.sharing, isFalse);
    });

    test('sends nothing while the feature is switched off', () async {
      f.shared['a'] = 1;
      f.available = false;
      await sharing.refreshOnLaunch();
      expect(f.methods, ['GET']);
      expect(known()!.sharing, isTrue);
    });

    test('sends nothing when the check fails or the server is old', () async {
      f.shared['a'] = 1;
      for (final response in [
        () => http.Response('{"detail":"Not found"}', 404),
        () => http.Response('<html>', 200),
        () => http.Response('{"sharing":"true"}', 200),
        () => http.Response('', 401),
        () => throw http.ClientException('offline'),
      ]) {
        f.intercept = (_) async => response();
        await sharing.refreshOnLaunch();
      }
      expect(f.puts, isEmpty);
    });

    test('a device with a partial history does not replace the log', () async {
      f.shared['a'] = 3;
      await sharing.refreshOnLaunch();
      await sharing.refreshAfterFinish();
      expect(f.puts, isEmpty);
      // Deleting a workout here is not a partial history.
      f.shared['a'] = 2;
      final first = (await f.a.select(f.a.workoutSessions).get()).first;
      await (f.a.update(f.a.workoutSessions)
            ..where((s) => s.id.equals(first.id)))
          .write(WorkoutSessionsCompanion(deletedAt: Value(DateTime.now())));
      await sharing.refreshAfterFinish();
      expect(f.shared['a'], 1);
    });

    test('deleting every workout empties the shared log', () async {
      f.shared['a'] = 2;
      await f.a
          .update(f.a.workoutSessions)
          .write(WorkoutSessionsCompanion(deletedAt: Value(DateTime.now())));
      await sharing.refreshAfterFinish();
      expect(f.methods, ['GET', 'PUT']);
      expect((body(f.puts.single)['log'] as Map)['workouts'], isEmpty);
    });

    test('a device without the history never empties it', () async {
      f.shared['a'] = 2;
      await f.a.delete(f.a.workoutSessions).go();
      await sharing.refreshAfterFinish();
      expect(f.methods, ['GET']);
    });

    test('waits for the launch pull to finish', () async {
      f.shared['a'] = 2;
      await SettingsRepository(f.a).update(autoSync: true);
      final pull = Held();
      f.intercept = (r) => r.url.path == '/sync' ? pull() : null;
      final pulling = f.container.read(syncCoordinatorProvider).pullOnLaunch();
      final refreshing = sharing.refreshOnLaunch();
      await pull.entered.future;
      await pumpEventQueue();
      expect(f.sharing, isEmpty);
      pull.answer.complete(http.Response('{"exists":false,"revision":1}', 200));
      await pulling;
      await refreshing;
      expect(f.methods, ['GET', 'PUT']);
    });

    test('stop overtakes a refresh before its rows are sent', () async {
      f.shared['a'] = 2;
      final check = hold('GET');
      final refreshing = sharing.refreshAfterFinish();
      await check.entered.future;
      await sharing.stop();
      check.answer.complete(
        http.Response('{"available":true,"sharing":true,"workouts":2}', 200),
      );
      await refreshing;
      expect(f.puts, isEmpty);
      expect(known()!.sharing, isFalse);
    });

    test('waits for a stop that is under way', () async {
      f.shared['a'] = 2;
      final deletion = hold('DELETE');
      final stopping = sharing.stop();
      await deletion.entered.future;
      final refreshing = sharing.refreshAfterFinish();
      await pumpEventQueue();
      expect(f.methods, ['DELETE']);
      f.shared.clear();
      deletion.answer.complete(f.status('a'));
      await stopping;
      await refreshing;
      expect(f.puts, isEmpty);
    });
  });

  test('launch and an opening screen share one status call', () async {
    await Future.wait([sharing.status(), sharing.status()]);
    expect(f.methods, ['GET']);
  });

  test('a start replaced by a stop does not report success', () async {
    final put = hold('PUT');
    final starting = outcome(sharing.start(agreed: true));
    await put.entered.future;
    final stopping = sharing.stop();
    f.shared['a'] = 2;
    put.answer.complete(f.status('a'));
    expect(await starting, isA<LogSharingSuperseded>());
    expect((await stopping).sharing, isFalse);
    expect(f.shared, isEmpty);
  });

  group('ownership', () {
    for (final change in ['another account', 'the same account', 'database']) {
      Future<void> apply() async {
        switch (change) {
          case 'another account':
            f.signIn('b');
          case 'the same account':
            f.signIn();
          case 'database':
            f.a = await f.addDatabase();
            f.container.invalidate(databaseProvider);
            f.container.read(databaseProvider);
        }
      }

      test('a refresh stops after changing to $change', () async {
        f.shared.addAll({'a': 1, 'b': 1});
        final check = hold('GET');
        final refreshing = sharing.refreshAfterFinish();
        await check.entered.future;
        await apply();
        check.answer.complete(f.status('a'));
        await refreshing;
        expect(f.puts, isEmpty);
        expect(known(), isNull);
      });

      for (final (intent, method) in [
        ('start', 'PUT'),
        ('stop', 'DELETE'),
        ('status', 'GET'),
      ]) {
        test('$intent never reports success after $change', () async {
          final held = hold(method);
          final result = outcome(switch (intent) {
            'start' => sharing.start(agreed: true),
            'stop' => sharing.stop(),
            _ => sharing.status(),
          });
          await held.entered.future;
          await apply();
          held.answer.complete(f.status('a'));
          expect(await result, isA<LogSharingSuperseded>());
          expect(known(), isNull);
        });
      }
    }

    test('each account sends only its own rows', () async {
      f.shared.addAll({'a': 1, 'b': 1});
      await sharing.refreshAfterFinish();
      f.signIn('b');
      expect(known(), isNull);
      await sharing.refreshAfterFinish();
      final [first, second] = f.puts.toList();
      expect(first.headers['X-Quadrille-Expected-Account'], 'a');
      expect(first.body, isNot(contains('Leg Press')));
      expect(second.headers['X-Quadrille-Expected-Account'], 'b');
      expect(second.headers['Authorization'], 'Bearer token-b');
      expect(second.body, isNot(contains('Back Squat')));
    });

    test('a profile that is not the account sends nothing', () async {
      f.shared['a'] = 1;
      f.container
          .read(currentProfileProvider.notifier)
          .set(userProfileName('b'));
      await sharing.refreshOnLaunch();
      expect(
        await outcome(sharing.start(agreed: true)),
        isA<LogSharingSuperseded>(),
      );
      expect(f.requests, isEmpty);
    });
  });

  test('a finished workout refreshes after its upload', () async {
    f.shared['a'] = 2;
    await SettingsRepository(f.a).update(autoSync: true);
    f.container.read(_uploadProvider)!.call();
    await pumpEventQueue(times: 200);
    expect(f.requests.map((r) => '${r.method} ${r.url.path}'), [
      'PUT /sync',
      'GET /research/log',
      'PUT /research/log',
    ]);
  });

  test('a finished workout refreshes nothing for a later sign-in', () async {
    f.shared['a'] = 2;
    final upload = f.container.read(_uploadProvider)!;
    f.signIn();
    upload();
    await pumpEventQueue();
    expect(f.requests, isEmpty);
  });
}

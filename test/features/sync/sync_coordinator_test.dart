import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart'
    show
        ApplyInterceptor,
        QueryExecutor,
        QueryInterceptor,
        TransactionExecutor,
        driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quadrille/app/theme.dart';
import 'package:quadrille/core/database/database.dart';
import 'package:quadrille/core/database/workout_rows.dart';
import 'package:quadrille/core/providers.dart';
import 'package:quadrille/core/notifications/notification_service.dart';
import 'package:quadrille/features/auth/auth_controller.dart';
import 'package:quadrille/features/auth/data/auth_api.dart';
import 'package:quadrille/features/auth/data/profile_store.dart';
import 'package:quadrille/features/auth/data/token_store.dart';
import 'package:quadrille/features/timer/timer_providers.dart';
import 'package:quadrille/features/exercises/data/exercise_repository.dart';
import 'package:quadrille/features/settings/data/settings_repository.dart';
import 'package:quadrille/features/settings/presentation/api_tokens_screen.dart';
import 'package:quadrille/features/settings/presentation/settings_screen.dart';
import 'package:quadrille/features/sync/sync_coordinator.dart';
import 'package:quadrille/features/sync/foreground_sync.dart';
import 'package:quadrille/features/settings/settings_providers.dart';
import 'package:quadrille/features/sync/sync_journal.dart';
import 'package:quadrille/features/backup/data/backup_service.dart';

import '../timer/voice_audio_fixture.dart';

class Tokens extends TokenStore {
  String? token = 'token-a';
  PendingCall? reading;
  PendingCall? writing;

  @override
  Future<String?> read() async {
    await reading?.wait();
    return token;
  }

  @override
  Future<void> write(String value) async {
    await writing?.wait();
    token = value;
  }

  @override
  Future<void> clear() async => token = null;
}

class Profiles extends ProfileStore {
  PendingCall? writing;

  @override
  Future<void> write(String profileName) async {
    await writing?.wait();
  }
}

class PendingCall {
  final entered = Completer<void>();
  final completion = Completer<void>();

  Future<void> wait() {
    if (!entered.isCompleted) entered.complete();
    return completion.future;
  }
}

class DatabaseWaits extends QueryInterceptor {
  String? table;
  PendingCall? selecting;
  PendingCall? committing;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    if (table != null && statement.contains(table!)) await selecting?.wait();
    return super.runSelect(executor, statement, args);
  }

  @override
  Future<void> commitTransaction(TransactionExecutor inner) async {
    await committing?.wait();
    await super.commitTransaction(inner);
  }
}

Map<String, dynamic> user(String id, {bool verified = true}) => {
  'id': id,
  'email': '$id@example.com',
  'emailVerified': verified,
};

http.Response response(Object body) => http.Response(jsonEncode(body), 200);

class _NoopNotifications implements NotificationService {
  @override
  Future<bool> ensurePermission() async => true;

  @override
  Future<void> scheduleRestComplete({
    required DateTime endsAt,
    required String title,
    required String body,
    bool voiceCuesEnabled = false,
    bool Function()? stillOwned,
  }) async {}

  @override
  Future<void> cancel({bool Function()? stillOwned}) async {}
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Map<String, QuadrilleDatabase> databases;
  late ProviderContainer container;
  late SyncCoordinator sync;
  late Future<http.Response> Function(http.Request) syncRequest;
  late Future<http.Response> Function(http.Request) authRequest;
  late Tokens tokens;
  late Profiles profiles;
  late Map<String, DatabaseWaits> waits;
  late List<http.Request> requests;

  QuadrilleDatabase db(String id) => databases[userProfileName(id)]!;
  Future<Object> outcome<T>(Future<T> future) =>
      future.then<Object>((value) => value as Object, onError: (Object e) => e);

  Future<void> login(String id) =>
      container.read(authControllerProvider.notifier).login(id, 'password');

  setUp(() async {
    waits = {
      for (final id in ['a', 'b', 'guest']) id: DatabaseWaits(),
    };
    databases = {
      for (final id in ['a', 'b'])
        userProfileName(id): QuadrilleDatabase.forTesting(
          NativeDatabase.memory().interceptWith(waits[id]!),
        ),
      localProfileName: QuadrilleDatabase.forTesting(
        NativeDatabase.memory().interceptWith(waits['guest']!),
      ),
    };
    for (final database in databases.values) {
      await SettingsRepository(database).read();
    }
    tokens = Tokens();
    profiles = Profiles();
    requests = [];
    syncRequest = (_) async => response({'exists': false, 'revision': 0});
    authRequest = (request) async {
      if (request.url.path == '/auth/me') return response({'user': user('a')});
      if (request.url.path == '/auth/login' ||
          request.url.path == '/auth/register') {
        final id = (jsonDecode(request.body) as Map)['email'] as String;
        return response({'user': user(id), 'token': 'token-$id'});
      }
      return response({});
    };
    container = ProviderContainer(
      overrides: [
        tokenStoreProvider.overrideWithValue(tokens),
        profileStoreProvider.overrideWithValue(profiles),
        silentVoiceAudio,
        notificationServiceProvider.overrideWithValue(_NoopNotifications()),
        adoptionWorkoutRowsProvider.overrideWith(
          (ref, profile) => WorkoutRows(databases[profile]!),
        ),
        databaseProvider.overrideWith(
          (ref) => databases[ref.watch(currentProfileProvider)]!,
        ),
        authApiProvider.overrideWithValue(
          AuthApi(
            baseUrl: 'https://example.com',
            client: MockClient((request) async {
              if (request.url.path.startsWith('/auth/')) {
                return authRequest(request);
              }
              // Settings asks about log sharing; answer as an older server.
              if (request.url.path.endsWith('/research/log')) {
                return http.Response('{}', 404);
              }
              requests.add(request);
              return syncRequest(request);
            }),
          ),
        ),
      ],
    );
    await container.read(authControllerProvider.future);
    sync = container.read(syncCoordinatorProvider);
  });

  tearDown(() async {
    container.dispose();
    for (final db in databases.values) {
      await db.close();
    }
  });

  test('a delayed A download leaves replacement profile B unchanged', () async {
    final source = databases[userProfileName('a')]!;
    await ExerciseRepository(source).create(name: 'Account A workout data');
    final payload = await WorkoutRows(source).exportSyncPayload();
    final entered = Completer<void>();
    final remote = Completer<http.Response>();
    syncRequest = (_) {
      entered.complete();
      return remote.future;
    };
    final download = sync.downloadNow();
    // Attach the rejection handler before releasing the remote response.
    final result = download.then<Object>(
      (value) => value,
      onError: (Object e) => e,
    );
    await entered.future;
    await container
        .read(authControllerProvider.notifier)
        .login('b', 'password');
    remote.complete(
      response({'exists': true, 'revision': 42, 'payload': payload}),
    );
    expect(await result, isA<SyncSuperseded>());

    final target = databases[userProfileName('b')]!;
    expect(await ExerciseRepository(target).watchAll().first, isEmpty);
    expect((await SettingsRepository(target).read()).lastSyncedRevision, 0);
  });

  test(
    'login closes eligibility before its request and throughout profile adoption',
    () async {
      final transport = PendingCall();
      final storage = PendingCall();
      final defaultAuth = authRequest;
      authRequest = (request) async {
        await transport.wait();
        return defaultAuth(request);
      };
      profiles.writing = storage;
      final signingIn = login('b');
      await expectLater(sync.uploadNow(), throwsA(isA<AuthException>()));
      await transport.entered.future;
      transport.completion.complete();
      await storage.entered.future;
      expect(tokens.token, 'token-b');
      expect(container.read(currentProfileProvider), userProfileName('a'));
      await expectLater(sync.downloadNow(), throwsA(isA<AuthException>()));
      storage.completion.complete();
      await signingIn;
      syncRequest = (_) async => response({'revision': 7});
      expect(await sync.uploadNow(), 7);
      expect(requests.single.headers['Authorization'], 'Bearer token-b');
      expect(requests.single.headers['X-Quadrille-Expected-Account'], 'b');
    },
  );

  for (final transition in [
    'guest',
    'b-a',
    'profile-b-a',
    'database',
    'dispose',
  ]) {
    test('a delayed download stays obsolete after $transition', () async {
      final entered = Completer<void>();
      final remote = Completer<http.Response>();
      syncRequest = (_) {
        entered.complete();
        return remote.future;
      };
      final pending = outcome(sync.downloadNow());
      await entered.future;
      switch (transition) {
        case 'guest':
          await container.read(authControllerProvider.notifier).logout();
        case 'b-a':
          await login('b');
          await login('a');
        case 'profile-b-a':
          container
              .read(currentProfileProvider.notifier)
              .set(userProfileName('b'));
          container
              .read(currentProfileProvider.notifier)
              .set(userProfileName('a'));
        case 'database':
          final replacement = QuadrilleDatabase.forTesting(
            NativeDatabase.memory(),
          );
          final original = db('a');
          databases[userProfileName('a')] = replacement;
          addTearDown(original.close);
          container.invalidate(databaseProvider);
        case 'dispose':
          container.invalidate(syncCoordinatorProvider);
      }
      remote.complete(response({'exists': false, 'revision': 0}));
      expect(await pending, isA<SyncSuperseded>());
      expect((await SettingsRepository(db('a')).read()).lastSyncedRevision, 0);
      expect((await SettingsRepository(db('b')).read()).lastSyncedRevision, 0);
    });
  }

  test(
    'commands retain invocation order and the final committed revision',
    () async {
      final first = Completer<http.Response>();
      final entered = Completer<void>();
      syncRequest = (request) async {
        if (requests.length == 1) {
          entered.complete();
          return first.future;
        }
        expect(
          (await SettingsRepository(db('a')).read()).lastSyncedRevision,
          11,
        );
        return response({'revision': 12});
      };
      final downloading = sync.downloadNow();
      await entered.future;
      final uploading = sync.uploadNow();
      await pumpEventQueue();
      expect(requests.map((r) => r.method), ['GET']);
      first.complete(
        response({
          'exists': true,
          'revision': 11,
          'payload': {'tables': {}},
        }),
      );
      expect(await downloading, isTrue);
      expect(await uploading, 12);
      expect(requests.map((r) => r.method), ['GET', 'PUT']);
      expect((await SettingsRepository(db('a')).read()).lastSyncedRevision, 12);
    },
  );

  test('a failed predecessor releases the next command', () async {
    final first = Completer<http.Response>();
    final entered = Completer<void>();
    syncRequest = (_) {
      if (requests.length == 1) {
        entered.complete();
        return first.future;
      }
      return Future.value(response({'revision': 8}));
    };
    final failing = outcome(sync.downloadNow());
    await entered.future;
    final next = sync.uploadNow();
    first.complete(http.Response('{"detail":"Try later"}', 503));
    expect(
      await failing,
      isA<AuthException>().having((e) => e.message, 'message', 'Try later'),
    );
    expect(await next, 8);
  });

  test(
    'a new owner progresses while old requests and queued work are stalled',
    () async {
      final first = Completer<http.Response>();
      final entered = Completer<void>();
      syncRequest = (request) {
        if (request.headers['X-Quadrille-Expected-Account'] == 'a') {
          entered.complete();
          return first.future;
        }
        return Future.value(response({'revision': 9}));
      };
      final old = outcome(sync.downloadNow());
      await entered.future;
      final queued = outcome(sync.uploadNow());
      await login('b');
      try {
        expect(await sync.uploadNow().timeout(const Duration(seconds: 2)), 9);
      } finally {
        first.complete(http.Response('{"detail":"Old account failure"}', 401));
      }
      expect(await old, isA<SyncSuperseded>());
      expect(await queued, isA<SyncSuperseded>());
      expect(requests.map((r) => r.headers['X-Quadrille-Expected-Account']), [
        'a',
        'b',
      ]);
      expect((await SettingsRepository(db('b')).read()).lastSyncedRevision, 9);
    },
  );

  test(
    'a delayed upload exports A rows and cannot record a revision in B',
    () async {
      await ExerciseRepository(db('a')).create(name: 'A lift');
      await ExerciseRepository(db('b')).create(name: 'B lift');
      final entered = Completer<void>();
      final remote = Completer<http.Response>();
      syncRequest = (_) {
        entered.complete();
        return remote.future;
      };
      final pending = outcome(sync.uploadNow());
      await entered.future;
      await login('b');
      remote.complete(response({'revision': 42}));
      expect(await pending, isA<SyncSuperseded>());
      final uploaded = jsonDecode(requests.single.body) as Map<String, dynamic>;
      expect(
        (uploaded['payload']['tables']['exercises'] as List).map(
          (r) => (r as Map)['name'],
        ),
        ['A lift'],
      );
      expect(requests.single.headers['Authorization'], 'Bearer token-a');
      expect((await SettingsRepository(db('b')).read()).lastSyncedRevision, 0);
    },
  );

  test('a switch during export stops submission', () async {
    final gate = PendingCall();
    waits['a']!
      ..table = 'exercises'
      ..selecting = gate;
    final pending = outcome(sync.uploadNow());
    await gate.entered.future;
    await login('b');
    gate.completion.complete();
    expect(await pending, isA<SyncSuperseded>());
    expect(requests, isEmpty);
  });

  test(
    'a switch during merge allows only the original transaction to finish',
    () async {
      await ExerciseRepository(db('b')).create(name: 'Cloud lift');
      final payload = await WorkoutRows(db('b')).exportSyncPayload();
      final gate = PendingCall();
      waits['a']!.committing = gate;
      syncRequest = (_) async =>
          response({'exists': true, 'revision': 42, 'payload': payload});
      final pending = outcome(sync.downloadNow());
      await gate.entered.future;
      await login('b');
      gate.completion.complete();
      expect(await pending, isA<SyncSuperseded>());
      expect(
        (await ExerciseRepository(db('a')).watchAll().first).single.name,
        'Cloud lift',
      );
      expect((await SettingsRepository(db('a')).read()).lastSyncedRevision, 0);
      expect((await SettingsRepository(db('b')).read()).lastSyncedRevision, 0);
    },
  );

  test(
    'sign-in groups pull merge push ahead of the next manual command',
    () async {
      await ExerciseRepository(db('a')).create(name: 'Local lift');
      await ExerciseRepository(db('b')).create(name: 'Remote lift');
      final payload = await WorkoutRows(db('b')).exportSyncPayload();
      await SettingsRepository(db('a')).update(autoSync: false);
      final entered = Completer<void>();
      final remote = Completer<http.Response>();
      syncRequest = (request) async {
        if (requests.length == 1) {
          entered.complete();
          return remote.future;
        }
        return request.method == 'PUT'
            ? response({'revision': 5})
            : response({'exists': false, 'revision': 0});
      };
      final signingIn = sync.onSignIn();
      await entered.future;
      final manual = sync.downloadNow();
      remote.complete(
        response({'exists': true, 'revision': 4, 'payload': payload}),
      );
      await signingIn;
      expect(await manual, isFalse);
      expect(requests.map((r) => r.method), ['GET', 'PUT', 'GET']);
      final uploaded = jsonDecode(requests[1].body) as Map<String, dynamic>;
      expect(
        (uploaded['payload']['tables']['exercises'] as List).map(
          (r) => (r as Map)['name'],
        ),
        unorderedEquals(['Local lift', 'Remote lift']),
      );
      expect(
        (uploaded['payload']['tables'] as Map).keys,
        isNot(contains('appSettings')),
      );
      expect(
        (uploaded['payload']['tables'] as Map).keys,
        isNot(contains('activeTimers')),
      );
      expect((await SettingsRepository(db('a')).read()).autoSync, isFalse);
    },
  );

  test(
    'sign-in uploads to an empty cloud but stops after a failed pull',
    () async {
      syncRequest = (request) async => request.method == 'GET'
          ? response({'exists': false, 'revision': 0})
          : response({'revision': 1});
      await sync.onSignIn();
      expect(requests.map((r) => r.method), ['GET', 'PUT']);
      requests.clear();
      syncRequest = (_) async => http.Response('{"detail":"Offline"}', 503);
      await sync.onSignIn();
      expect(requests.map((r) => r.method), ['GET']);
    },
  );

  test(
    'manual intents ignore Auto-sync and preserve success and empty results',
    () async {
      await SettingsRepository(db('a')).update(autoSync: false);
      syncRequest = (request) async => request.method == 'PUT'
          ? response({'revision': 17})
          : response({'exists': false, 'revision': 0});
      expect(await sync.uploadNow(), 17);
      expect(await sync.downloadNow(), isFalse);
      final settings = await SettingsRepository(db('a')).read();
      expect(settings.lastSyncedRevision, 17);
      expect(settings.lastSyncAt, isNotNull);
      expect(requests.map((r) => r.method), ['PUT', 'GET']);
    },
  );

  for (final upload in [false, true]) {
    test(
      'automatic ${upload ? 'finish push' : 'launch pull'} respects policy and contains errors',
      () async {
        Future<void> automatic() =>
            upload ? sync.pushAfterFinish() : sync.pullOnLaunch();
        await SettingsRepository(db('a')).update(autoSync: false);
        await automatic();
        expect(requests, isEmpty);
        await SettingsRepository(db('a')).update(autoSync: true);
        syncRequest = (_) async =>
            upload ? response({'revision': 3}) : response({'exists': false});
        await automatic();
        expect(requests.single.method, upload ? 'PUT' : 'GET');
        syncRequest = (_) async => throw StateError('network unavailable');
        await automatic();
        await db('a').close();
        // Even policy-read failure must remain best effort.
        await automatic();
      },
    );

    test(
      'automatic ${upload ? 'push' : 'pull'} rechecks ownership after policy read',
      () async {
        await SettingsRepository(db('a')).update(autoSync: true);
        final gate = PendingCall();
        waits['a']!
          ..table = 'app_settings'
          ..selecting = gate;
        final pending = upload ? sync.pushAfterFinish() : sync.pullOnLaunch();
        await gate.entered.future;
        await login('b');
        gate.completion.complete();
        await pending;
        expect(requests, isEmpty);
      },
    );
  }

  for (final action in ['register', 'logout', 'refresh', 'restore']) {
    test(
      '$action closes eligibility before credential or transport waits',
      () async {
        final gate = PendingCall();
        final auth = container.read(authControllerProvider.notifier);
        late Future<void> changing;
        if (action == 'register') {
          final defaultAuth = authRequest;
          authRequest = (request) async {
            await gate.wait();
            return defaultAuth(request);
          };
          changing = auth.register('b', 'password');
        } else {
          tokens.reading = gate;
          if (action == 'logout') {
            changing = auth.logout();
          } else if (action == 'refresh') {
            changing = auth.refresh();
          } else {
            container.invalidate(authControllerProvider);
            changing = container
                .read(authControllerProvider.future)
                .then((_) {});
          }
        }
        await expectLater(sync.downloadNow(), throwsA(isA<AuthException>()));
        await gate.entered.future;
        await sync.pullOnLaunch();
        await sync.pushAfterFinish();
        await sync.onSignIn();
        expect(requests, isEmpty);
        gate.completion.complete();
        await changing;
      },
    );
  }

  test('failed auth stays ineligible until a successful validation', () async {
    authRequest = (_) async =>
        http.Response('{"detail":"Bad credentials"}', 401);
    await expectLater(login('b'), throwsA(isA<AuthException>()));
    await expectLater(sync.uploadNow(), throwsA(isA<AuthException>()));
    expect(requests, isEmpty);
    authRequest = (_) async => response({'user': user('a')});
    await container.read(authControllerProvider.notifier).refresh();
    expect(await sync.downloadNow(), isFalse);
  });

  test('an unverified refreshed account cannot sync', () async {
    authRequest = (_) async => response({'user': user('a', verified: false)});
    await container.read(authControllerProvider.notifier).refresh();

    await expectLater(sync.uploadNow(), throwsA(isA<AuthException>()));
    await expectLater(sync.downloadNow(), throwsA(isA<AuthException>()));
    await sync.onSignIn();
    expect(requests, isEmpty);
  });

  test(
    'refresh enables sync after adopting the verified account profile',
    () async {
      tokens.token = 'token-b';
      authRequest = (_) async => response({'user': user('b')});
      await container.read(authControllerProvider.notifier).refresh();

      expect(container.read(currentProfileProvider), userProfileName('b'));
      expect(await sync.downloadNow(), isFalse);
      expect(requests.single.headers['X-Quadrille-Expected-Account'], 'b');
      expect(requests.single.headers['Authorization'], 'Bearer token-b');
    },
  );

  test('a late superseded login cannot replace the latest owner', () async {
    final entered = Completer<void>();
    final oldResponse = Completer<http.Response>();
    final defaultAuth = authRequest;
    authRequest = (request) {
      if ((jsonDecode(request.body) as Map)['email'] == 'a') {
        entered.complete();
        return oldResponse.future;
      }
      return defaultAuth(request);
    };
    final obsolete = outcome(login('a').then((_) => true));
    await entered.future;
    await login('b');
    oldResponse.complete(
      response({'user': user('a'), 'token': 'obsolete-token'}),
    );
    expect(await obsolete, isA<AuthException>());
    expect(await sync.downloadNow(), isFalse);
    expect(container.read(currentProfileProvider), userProfileName('b'));
    expect(tokens.token, 'token-b');
    expect(requests.single.headers['Authorization'], 'Bearer token-b');
  });

  test(
    'sync never rereads credentials after the operation owner is captured',
    () async {
      tokens.reading = PendingCall();
      // A token-store read would stall forever; the validated context owns it.
      expect(
        await sync.downloadNow().timeout(const Duration(seconds: 2)),
        isFalse,
      );
      expect(requests.single.headers['Authorization'], 'Bearer token-a');
    },
  );

  test('guest carry-over completes before sync eligibility returns', () async {
    await container.read(authControllerProvider.notifier).logout();
    await ExerciseRepository(
      databases[localProfileName]!,
    ).create(name: 'Guest lift');
    final gate = PendingCall();
    waits['a']!.committing = gate;
    final signingIn = login('a');
    await gate.entered.future;
    expect(container.read(currentProfileProvider), localProfileName);
    await expectLater(sync.downloadNow(), throwsA(isA<AuthException>()));
    gate.completion.complete();
    await signingIn;
    expect(
      (await ExerciseRepository(db('a')).watchAll().first).single.name,
      'Guest lift',
    );
    expect(
      await ExerciseRepository(databases[localProfileName]!).watchAll().first,
      isEmpty,
    );
    expect(await sync.downloadNow(), isFalse);
  });

  test(
    'superseded credential adoption cannot overwrite the latest credential',
    () async {
      final gate = PendingCall();
      tokens.writing = gate;
      final old = outcome(login('a').then((_) => true));
      await gate.entered.future;
      tokens.writing = null;
      final latest = login('b');
      await expectLater(sync.uploadNow(), throwsA(isA<AuthException>()));
      gate.completion.complete();
      expect(await old, isA<AuthException>());
      await latest;
      expect(await sync.downloadNow(), isFalse);
      expect(tokens.token, 'token-b');
      expect(requests.single.headers['Authorization'], 'Bearer token-b');
    },
  );

  test('superseded guest adoption preserves guest rows during wipe', () async {
    await container.read(authControllerProvider.notifier).logout();
    await ExerciseRepository(
      databases[localProfileName]!,
    ).create(name: 'Guest lift');
    final gate = PendingCall();
    waits['guest']!.committing = gate;
    final obsolete = outcome(login('a').then((_) => true));
    await gate.entered.future;
    final latest = login('b');
    gate.completion.complete();
    expect(await obsolete, isA<AuthException>());
    await latest;
    final preservedNames = <String>[];
    for (final database in databases.values) {
      preservedNames.addAll(
        (await ExerciseRepository(
          database,
        ).watchAll().first).map((row) => row.name),
      );
    }
    expect(preservedNames, contains('Guest lift'));
  });

  test('a failed destination merge keeps guest workouts durable', () async {
    await container.read(authControllerProvider.notifier).logout();
    final guest = databases[localProfileName]!;
    await ExerciseRepository(guest).create(name: 'Guest lift');
    final gate = PendingCall();
    waits['a']!.committing = gate;
    final signingIn = outcome(login('a').then((_) => true));
    await gate.entered.future;
    gate.completion.completeError(StateError('disk full'));
    expect(await signingIn, isA<StateError>());
    expect(
      (await ExerciseRepository(guest).watchAll().first).single.name,
      'Guest lift',
    );
    expect(await ExerciseRepository(db('a')).watchAll().first, isEmpty);
    expect(container.read(currentProfileProvider), localProfileName);
    await expectLater(sync.uploadNow(), throwsA(isA<AuthException>()));
  });

  test('late restoration cannot undo a newer sign-in', () async {
    final entered = Completer<void>();
    final remote = Completer<http.Response>();
    final defaultAuth = authRequest;
    authRequest = (request) {
      if (request.url.path == '/auth/me') {
        entered.complete();
        return remote.future;
      }
      return defaultAuth(request);
    };
    container.invalidate(authControllerProvider);
    final restoring = container.read(authControllerProvider.future);
    await entered.future;
    await login('b');
    remote.complete(response({'user': user('a')}));
    await restoring;
    await pumpEventQueue();
    expect(container.read(authControllerProvider).value?.user?.id, 'b');
    expect(await sync.downloadNow(), isFalse);
    expect(requests.single.headers['Authorization'], 'Bearer token-b');
  });

  for (final button in ['Upload', 'Download']) {
    for (final status in [200, 401]) {
      testWidgets('$button silently handles a superseded $status response', (
        tester,
      ) async {
        final entered = Completer<void>();
        final remote = Completer<http.Response>();
        syncRequest = (_) {
          entered.complete();
          return remote.future;
        };
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(home: SettingsScreen()),
          ),
        );
        await tester.runAsync(() async => pumpEventQueue());
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(find.text(button), 200);
        await tester.ensureVisible(find.text(button));
        await tester.pumpAndSettle();
        await tester.tap(find.text(button));
        await tester.runAsync(() async {
          await entered.future;
          await login('b');
          remote.complete(
            status == 200
                ? response(
                    button == 'Upload' ? {'revision': 42} : {'exists': false},
                  )
                : http.Response('{"detail":"Old account error"}', 401),
          );
          await pumpEventQueue();
        });
        await tester.pumpAndSettle();
        expect(find.byType(SnackBar), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('Settings keeps current account errors visible', (tester) async {
    syncRequest = (_) async =>
        http.Response('{"detail":"Verify your email"}', 403);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: SettingsScreen()),
      ),
    );
    await tester.runAsync(() async => pumpEventQueue());
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Upload'), 200);
    await tester.ensureVisible(find.text('Upload'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Upload'));
    await tester.runAsync(() async => pumpEventQueue());
    await tester.pumpAndSettle();
    expect(find.text('Verify your email'), findsOneWidget);
  });

  test(
    'foreground retries offline writes, checks revision and stops after restore',
    () async {
      final database = db('a');
      await SettingsRepository(database).update(autoSync: true);
      final exercise = ExerciseRepository(database);
      await exercise.create(name: 'Phone lift');
      syncRequest = (_) async => throw StateError('offline');
      await sync.foreground(inspect: true, poll: true);
      expect((await SyncJournal(database).read()).pending, isTrue);
      syncRequest = (request) async {
        expect(request.headers['X-Quadrille-Expected-Account'], 'a');
        final body = jsonDecode(request.body);
        expect(body['basedOn'], 0);
        return response({'payload': body['payload'], 'revision': 1});
      };
      await sync.foreground(poll: true);
      expect((await SyncJournal(database).read()).pending, isFalse);
      final cloud = await WorkoutRows(database).exportSyncPayload();
      cloud['tables']['exercises'].single['name'] = 'Agent lift';
      syncRequest = (request) async {
        expect(request.url.queryParameters['since'], '1');
        return response({'exists': true, 'revision': 2, 'payload': cloud});
      };
      await sync.foreground(poll: true);
      expect((await exercise.watchAll().first).single.name, 'Agent lift');
      await sync.foreground(inspect: true);
      expect(requests.map((r) => r.method), ['PUT', 'PUT', 'GET']);
      final service = BackupService(database);
      await service.importJson(await service.exportJson(now: DateTime.now()));
      await sync.foreground(poll: true, inspect: true);
      await sync.onSignIn();
      await sync.pushAfterFinish();
      expect(requests, hasLength(3));
      syncRequest = (_) async =>
          response({'exists': true, 'revision': 2, 'payload': cloud});
      await sync.mergeRestored();
      expect((await SyncJournal(database).read()).paused, isFalse);
      expect(requests, hasLength(4));
    },
  );

  test(
    'a stale phone retries unrelated edits and preserves a disputed row',
    () async {
      final repo = ExerciseRepository(db('a'));
      final id = await repo.create(name: 'Old');
      final cloud = await WorkoutRows(db('a')).exportSyncPayload();
      await SyncJournal(
        db('a'),
      ).receive(await SyncJournal(db('a')).read(), 1, cloud);
      cloud['tables']['exercises'].single['name'] = 'Agent edit';
      await repo.update(id, name: 'Phone edit');
      await repo.create(name: 'Unrelated');
      syncRequest = (request) async {
        if (requests.length == 1) {
          return http.Response('{"detail":"Cloud revision changed"}', 409);
        }
        if (request.method == 'GET') {
          return response({'exists': true, 'revision': 2, 'payload': cloud});
        }
        final body = jsonDecode(request.body);
        expect(body['basedOn'], 2);
        final extra = body['payload']['tables']['exercises'] as List;
        expect(extra.single['name'], 'Unrelated');
        final merged = jsonDecode(jsonEncode(cloud));
        merged['tables']['exercises'].addAll(extra);
        return response({'revision': 3, 'payload': merged});
      };
      expect(await sync.uploadNow(), 3);
      expect(requests.map((r) => r.method), ['PUT', 'GET', 'PUT']);
      final conflict = conflictsOf(await SyncJournal(db('a')).read()).single;
      expect(conflict['device']['name'], 'Phone edit');
      expect(conflict['cloud']['name'], 'Agent edit');
      await sync.resolve(conflict, useDevice: false);
      expect((await repo.getById(id))!.name, 'Agent edit');
    },
  );

  for (final width in [320.0, 1432.0]) {
    testWidgets('token access menu explains all levels at width $width', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 820);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      syncRequest = (_) async => response({'tokens': []});
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: QuadrilleTheme.dark(),
            home: ApiTokensScreen(
              owner: container.read(authSyncContextProvider)!,
            ),
          ),
        ),
      );
      await tester.runAsync(() async => pumpEventQueue());
      await tester.pumpAndSettle();
      final access = find.byType(DropdownButtonFormField<String>);
      await tester.ensureVisible(access);
      await tester.tap(access);
      await tester.pumpAndSettle();
      final options = find.byType(DropdownMenuItem<String>);
      expect(options, findsNWidgets(3));
      Finder description(String text) =>
          find.descendant(of: options, matching: find.textContaining(text));
      expect(description('without making changes'), findsOneWidget);
      expect(description('Can’t delete or archive'), findsOneWidget);
      final deletion = description('discard workouts');
      expect(deletion, findsOneWidget);
      await tester.ensureVisible(deletion);
      await tester.pumpAndSettle();
      await tester.tap(deletion);
      await tester.pumpAndSettle();
      expect(find.text('Edit plus delete'), findsOneWidget);
      expect(find.textContaining('discard workouts'), findsOneWidget);
      expect(find.textContaining('without making changes'), findsNothing);
      expect(requests.map((r) => r.method), ['GET']);
    });
  }

  testWidgets(
    'verified owner creates, dismisses and revokes a read-only token',
    (tester) async {
      syncRequest = (request) async {
        expect(request.headers['X-Quadrille-Expected-Account'], 'a');
        expect(request.headers['Authorization'], 'Bearer token-a');
        if (request.method == 'POST') {
          expect(jsonDecode(request.body), {
            'name': 'Coach',
            'access': 'read',
            'days': 90,
          });
          return http.Response(
            jsonEncode({
              'secret': 'test-one-time-secret',
              'token': {
                'id': 'id',
                'name': 'Coach',
                'access': 'read',
                'createdAt': '2027-01-01T00:00:00Z',
                'expiresAt': '2027-04-01T00:00:00Z',
                'lastUsedAt': null,
              },
            }),
            201,
          );
        }
        if (request.method == 'DELETE') {
          expect(request.url.path, '/account/api-tokens/id');
          return response({'ok': true});
        }
        return response({'tokens': []});
      };
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: SettingsScreen()),
        ),
      );
      await tester.runAsync(() async => pumpEventQueue());
      await tester.pumpAndSettle();
      Future<void> tap(Finder target) async {
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await tester.scrollUntilVisible(find.text('API tokens'), 200);
      await tap(find.text('API tokens'));
      await tap(find.text('Install the Quadrille skill'));
      expect(
        find.text('npx skills add JacobStephens2/quadrille --skill quadrille'),
        findsOneWidget,
      );
      expect(find.textContaining('QUADRILLE_API_TOKEN'), findsOneWidget);
      await tap(find.text('Install the Quadrille skill'));
      await tester.enterText(find.byType(TextField), 'Coach');
      await tap(find.text('Create token'));
      expect(find.text('test-one-time-secret'), findsOneWidget);
      await tap(find.text('Done'));
      expect(find.text('test-one-time-secret'), findsNothing);
      await tap(find.byTooltip('Revoke'));
      await tap(find.text('Revoke'));
      expect(requests.map((r) => r.method), ['GET', 'POST', 'DELETE']);
      expect(find.text('Coach'), findsNothing);
    },
  );
  testWidgets(
    'open app debounces writes, polls revisions and suspends when hidden',
    (tester) async {
      final database = db('a');
      await tester.runAsync(() async {
        await SettingsRepository(database).update(autoSync: true);
      });
      syncRequest = (request) async {
        if (request.method == 'PUT') {
          return response({
            'revision': 1,
            'payload': jsonDecode(request.body)['payload'],
          });
        }
        return response({'exists': false});
      };
      // Resolve Drift's initial settings stream before starting the timer in
      // the binding's fake clock, outside the real database I/O zone.
      final settings = container.listen(settingsProvider, (_, _) {});
      addTearDown(settings.close);
      await tester.pump();
      await tester.runAsync(() async => pumpEventQueue());
      await tester.pump();
      expect(container.read(settingsProvider).value?.autoSync, isTrue);
      final watch = container.listen(foregroundSyncProvider, (_, _) {});
      Future<void> settle() async {
        await tester.pump();
        await tester.runAsync(() async => pumpEventQueue(times: 100));
        await tester.pump();
      }

      await settle();
      expect(requests.map((r) => r.method), ['GET']);
      await tester.runAsync(() async {
        await ExerciseRepository(database).create(name: 'Editing');
        await ExerciseRepository(database).create(name: 'Second');
      });
      await settle();
      await tester.pump(const Duration(seconds: 1));
      expect(requests, hasLength(1));
      await tester.pump(const Duration(seconds: 1));
      await settle();
      expect(requests.map((r) => r.method), ['GET', 'PUT']);
      await tester.pump(const Duration(seconds: 13));
      await settle();
      expect(requests.last.url.queryParameters['since'], '1');
      final count = requests.length;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump(const Duration(seconds: 30));
      await settle();
      expect(requests, hasLength(count));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await settle();
      expect(requests.length, greaterThan(count));
      watch.close();
      container.invalidate(foregroundSyncProvider);
      await tester.pump(const Duration(milliseconds: 1));
    },
  );
}

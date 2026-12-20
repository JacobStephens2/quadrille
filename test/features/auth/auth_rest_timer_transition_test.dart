import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mocktail/mocktail.dart';
import 'package:quadrille/core/audio/rest_voice_player.dart';
import 'package:quadrille/core/database/database.dart';
import 'package:quadrille/core/database/workout_rows.dart';
import 'package:quadrille/core/providers.dart';
import 'package:quadrille/features/auth/auth_controller.dart';
import 'package:quadrille/features/auth/data/auth_api.dart';
import 'package:quadrille/features/auth/data/profile_store.dart';
import 'package:quadrille/features/auth/data/token_store.dart';
import 'package:quadrille/features/push/push_providers.dart';
import 'package:quadrille/features/push/web_push_client.dart';
import 'package:quadrille/features/push/web_push_service.dart';
import 'package:quadrille/features/timer/timer_providers.dart';
import 'package:quadrille/features/watch/watch_providers.dart';

import '../timer/rest_timer_alert_fixture.dart';

class _Audio extends Mock implements AudioPlayer {}

class _Browser extends Mock implements BrowserPushPort {}

class _MemoryTokens extends TokenStore {
  _MemoryTokens({this.token});

  String? token;

  @override
  Future<String?> read() async => token;

  @override
  Future<void> write(String value) async => token = value;

  @override
  Future<void> clear() async => token = null;
}

class _MemoryProfiles extends ProfileStore {
  _MemoryProfiles({this.profile});

  String? profile;
  PendingCall? writing;

  @override
  Future<String?> read() async => profile;

  @override
  Future<void> write(String profileName) async {
    await writing?.wait();
    profile = profileName;
  }
}

Map<String, dynamic> _user(String id, {bool verified = true}) => {
  'id': id,
  'email': '$id@example.com',
  'emailVerified': verified,
};

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUpAll(() => registerFallbackValue(AssetSource('unused')));

  late Map<String, QuadrilleDatabase> databases;
  late _MemoryTokens tokens;
  late _MemoryProfiles profiles;
  late RecordingNotifications notifications;
  late RecordingWatch watch;
  late RecordingPush push;
  late WebPushService pushService;
  late _Audio audio;
  late List<String> events;
  late String? activeSessionId;
  late Future<http.Response> Function(http.Request) authHandler;
  late ProviderContainer container;

  Future<ActiveTimer?> timerRow(String profile) => (databases[profile]!.select(
    databases[profile]!.activeTimers,
  )..where((t) => t.id.equals('singleton'))).getSingleOrNull();

  setUp(() async {
    databases = {
      localProfileName: QuadrilleDatabase.forTesting(NativeDatabase.memory()),
      userProfileName('a'): QuadrilleDatabase.forTesting(
        NativeDatabase.memory(),
      ),
      userProfileName('b'): QuadrilleDatabase.forTesting(
        NativeDatabase.memory(),
      ),
    };
    tokens = _MemoryTokens(token: 'token-a');
    profiles = _MemoryProfiles(profile: userProfileName('a'));
    notifications = RecordingNotifications();
    watch = RecordingWatch();
    push = RecordingPush();
    pushService = push;
    audio = _Audio();
    events = [];
    activeSessionId = 'a';

    when(() => audio.play(any(), volume: any(named: 'volume'))).thenAnswer((
      _,
    ) async {
      events.add('audio.play');
    });
    when(audio.stop).thenAnswer((_) async {
      events.add('audio.stop');
    });
    when(audio.dispose).thenAnswer((_) async {});

    authHandler = (request) async {
      events.add('http:${request.url.path}');
      if (request.url.path == '/auth/me') {
        return activeSessionId == null
            ? http.Response('{"detail":"no session"}', 401)
            : http.Response(jsonEncode({'user': _user(activeSessionId!)}), 200);
      }
      if (request.url.path == '/auth/login' ||
          request.url.path == '/auth/register') {
        final id = (jsonDecode(request.body) as Map)['email'] as String;
        activeSessionId = id;
        return http.Response(
          jsonEncode({'user': _user(id), 'token': 'token-$id'}),
          200,
        );
      }
      if (request.url.path == '/auth/logout') {
        activeSessionId = null;
        return http.Response('{"ok":true}', 200);
      }
      return http.Response('{}', 200);
    };

    container = ProviderContainer(
      overrides: [
        tokenStoreProvider.overrideWithValue(tokens),
        profileStoreProvider.overrideWithValue(profiles),
        restTimerNowProvider.overrideWithValue(
          () => DateTime.utc(2026, 11, 4, 12),
        ),
        notificationServiceProvider.overrideWithValue(notifications),
        watchServiceProvider.overrideWithValue(watch),
        webPushServiceProvider.overrideWith((_) => pushService),
        restVoicePlayerProvider.overrideWith(
          (_) => RestVoicePlayer(createPlayer: () => audio),
        ),
        adoptionWorkoutRowsProvider.overrideWith(
          (ref, profile) => WorkoutRows(databases[profile]!),
        ),
        databaseProvider.overrideWith(
          (ref) => databases[ref.watch(currentProfileProvider)]!,
        ),
        authApiProvider.overrideWithValue(
          AuthApi(
            baseUrl: 'https://example.com',
            client: MockClient((request) => authHandler(request)),
          ),
        ),
      ],
    );
    container.read(currentProfileProvider.notifier).set(userProfileName('a'));
    notifications.readProfile = () => container.read(currentProfileProvider);
    notifications.recordEvent = events.add;
    watch.readProfile = () => container.read(currentProfileProvider);
    watch.recordEvent = events.add;
    push.readProfile = () => container.read(currentProfileProvider);
    push.readSession = () => activeSessionId;
    push.recordEvent = events.add;
    await container.read(authControllerProvider.future);
  });

  tearDown(() async {
    container.dispose();
    for (final db in databases.values) {
      await db.close();
    }
  });

  test(
    'logout dismisses voice, local notification, watch, and web push before revoking session or switching profiles while preserving rows and re-sign-in usability',
    () async {
      final timer = container.read(restTimerControllerProvider);
      await timer.start(
        duration: const Duration(seconds: 90),
        label: 'Private Lift',
      );
      expect(notifications.slot?.body, 'Next: Private Lift');
      expect(watch.snapshots.single.exerciseName, 'Private Lift');
      expect(push.scheduled.single.body, 'Next: Private Lift');

      events.clear();
      final cancelGate = notifications.cancelling = PendingCall();
      final logoutOutcome = Completer<Object?>();
      unawaited(
        container
            .read(authControllerProvider.notifier)
            .logout()
            .then<void>(
              (_) {
                if (!logoutOutcome.isCompleted) logoutOutcome.complete(null);
              },
              onError: (Object error, StackTrace _) {
                if (!logoutOutcome.isCompleted) logoutOutcome.complete(error);
              },
            ),
      );

      final outcome = await Future.any<Object?>([
        cancelGate.entered.future.then<Object?>((_) => 'cancelled'),
        logoutOutcome.future,
      ]).timeout(const Duration(seconds: 5));
      expect(
        outcome,
        'cancelled',
        reason: 'logout finished before dismissing notifications: $outcome',
      );
      expect(events, ['audio.stop']);
      expect(container.read(currentProfileProvider), userProfileName('a'));
      expect(activeSessionId, 'a');

      notifications.cancelling = null;
      cancelGate.completion.complete();
      expect(
        await logoutOutcome.future.timeout(const Duration(seconds: 5)),
        isNull,
      );

      expect(events, [
        'audio.stop',
        'notifications.cancel',
        'watch.clear',
        'push.cancel',
        'push.remove',
        'http:/auth/logout',
      ]);
      expect(notifications.slot, isNull);
      expect(notifications.cancellations, 1);
      expect(notifications.profileAtCancel, userProfileName('a'));
      expect(watch.clears, 1);
      expect(watch.profileAtClear, userProfileName('a'));
      expect(push.cancellations, 1);
      expect(push.profileAtCancel, userProfileName('a'));
      expect(push.sessionAtCancel, 'a');
      expect(push.removals, 1);
      expect(push.profileAtRemove, userProfileName('a'));
      expect(push.sessionAtRemove, 'a');
      expect(container.read(currentProfileProvider), localProfileName);
      expect(container.read(authControllerProvider).value?.isSignedIn, isFalse);

      expect((await timerRow(userProfileName('a')))?.label, 'Private Lift');
      expect(await timerRow(localProfileName), isNull);

      await container
          .read(authControllerProvider.notifier)
          .login('a', 'password');
      expect(container.read(currentProfileProvider), userProfileName('a'));
      await timer.start(
        duration: const Duration(seconds: 45),
        label: 'Back Again',
      );
      expect((await timerRow(userProfileName('a')))?.label, 'Back Again');
      expect(notifications.slot?.body, 'Next: Back Again');
      expect(watch.snapshots.last.exerciseName, 'Back Again');
      expect(push.scheduled.last.body, 'Next: Back Again');
    },
  );

  for (final stage in ['permission', 'scheduling', 'watch', 'push']) {
    test(
      'logout does not wait on a stalled outgoing command at $stage and suppresses later stages and queued work',
      () async {
        final timer = container.read(restTimerControllerProvider);
        if (stage != 'permission') {
          await timer.start(
            duration: const Duration(seconds: 60),
            label: 'Initial Lift',
          );
        }
        final gate = PendingCall();
        switch (stage) {
          case 'permission':
            notifications.permission = gate;
          case 'scheduling':
            notifications.scheduling = gate;
          case 'watch':
            watch.updating = gate;
          case 'push':
            push.scheduling = gate;
        }
        final pendingCommand = stage == 'permission'
            ? timer.start(
                duration: const Duration(seconds: 90),
                label: 'Stalled',
              )
            : timer.adjust(const Duration(seconds: 30));
        await gate.entered.future;
        notifications.permission = null;
        notifications.scheduling = null;
        watch.updating = null;
        push.scheduling = null;
        final queued = timer.start(
          duration: const Duration(seconds: 30),
          label: 'Queued Stale Lift',
        );
        final notificationsBeforeLogout = notifications.scheduled.length;
        final watchesBeforeLogout = watch.snapshots.length;
        final pushesBeforeLogout = push.scheduled.length;

        try {
          await container
              .read(authControllerProvider.notifier)
              .logout()
              .timeout(const Duration(seconds: 2));
        } finally {
          gate.completion.complete();
        }
        await Future.wait([
          pendingCommand,
          queued,
        ]).timeout(const Duration(seconds: 5));

        expect(container.read(currentProfileProvider), localProfileName);
        if (stage == 'permission') {
          expect(notifications.scheduled, hasLength(notificationsBeforeLogout));
        }
        if (stage == 'permission' || stage == 'scheduling') {
          expect(watch.snapshots, hasLength(watchesBeforeLogout));
        }
        expect(push.scheduled, hasLength(pushesBeforeLogout));
        expect(
          notifications.scheduled.map((a) => a.body),
          isNot(contains('Next: Queued Stale Lift')),
        );
        expect(
          watch.snapshots.map((s) => s.exerciseName),
          isNot(contains('Queued Stale Lift')),
        );
        expect(
          push.scheduled.map((p) => p.body),
          isNot(contains('Next: Queued Stale Lift')),
        );
        expect(await timerRow(localProfileName), isNull);
        expect(
          (await timerRow(userProfileName('a')))?.label,
          isNot('Queued Stale Lift'),
        );
      },
    );
  }

  test(
    'timer start and adjust invoked while logout is dismissing alerts are suppressed',
    () async {
      final timer = container.read(restTimerControllerProvider);
      await timer.start(
        duration: const Duration(seconds: 90),
        label: 'First Lift',
      );
      final cancelGate = notifications.cancelling = PendingCall();
      final logoutFuture = container
          .read(authControllerProvider.notifier)
          .logout();
      await cancelGate.entered.future;
      notifications.cancelling = null;

      final sneakedStart = timer.start(
        duration: const Duration(seconds: 30),
        label: 'Sneaked Start',
      );
      final sneakedAdjust = timer.adjust(const Duration(seconds: 15));

      cancelGate.completion.complete();
      await Future.wait([logoutFuture, sneakedStart, sneakedAdjust]);

      expect(container.read(currentProfileProvider), localProfileName);
      expect(notifications.slot, isNull);
      expect(
        watch.snapshots.map((s) => s.exerciseName),
        isNot(contains('Sneaked Start')),
      );
      expect(
        push.scheduled.map((s) => s.body),
        isNot(contains('Next: Sneaked Start')),
      );
      expect((await timerRow(userProfileName('a')))?.label, 'First Lift');
      expect((await timerRow(userProfileName('a')))?.durationSeconds, 90);
    },
  );

  test(
    'timer skip invoked while logout is dismissing alerts does not delete saved rows or cancel alerts',
    () async {
      final timer = container.read(restTimerControllerProvider);
      await timer.start(
        duration: const Duration(seconds: 90),
        label: 'First Lift',
      );
      final cancelGate = notifications.cancelling = PendingCall();
      final logoutFuture = container
          .read(authControllerProvider.notifier)
          .logout();
      await cancelGate.entered.future;
      notifications.cancelling = null;

      final sneakedSkip = timer.skip();

      cancelGate.completion.complete();
      await Future.wait([logoutFuture, sneakedSkip]);

      expect(container.read(currentProfileProvider), localProfileName);
      expect((await timerRow(userProfileName('a')))?.label, 'First Lift');
      expect(notifications.cancellations, 1);
      expect(watch.clears, 1);
      expect(push.cancellations, 1);
    },
  );

  test(
    'logout suppresses an in-flight web push schedule stalled before submission',
    () async {
      final timer = container.read(restTimerControllerProvider);
      await timer.start(
        duration: const Duration(seconds: 60),
        label: 'Initial Lift',
      );
      final pushesBeforeLogout = push.scheduled.length;
      final gate = push.scheduling = PendingCall();
      final adjusting = timer.adjust(const Duration(seconds: 30));
      await gate.entered.future;
      push.scheduling = null;

      try {
        await container
            .read(authControllerProvider.notifier)
            .logout()
            .timeout(const Duration(seconds: 2));
      } finally {
        gate.completion.complete();
      }
      await adjusting.timeout(const Duration(seconds: 5));

      expect(push.scheduled, hasLength(pushesBeforeLogout));
    },
  );

  test(
    'a refresh invalidates a push stalled under the previous auth context',
    () async {
      final timer = container.read(restTimerControllerProvider);
      final gate = push.scheduling = PendingCall();
      final starting = timer.start(duration: const Duration(seconds: 60));
      await gate.entered.future;

      try {
        await container.read(authControllerProvider.notifier).refresh();
      } finally {
        push.scheduling = null;
        gate.completion.complete();
        await starting;
      }

      expect(push.scheduled, isEmpty);
      await timer.adjust(const Duration(seconds: 30));
      expect(push.scheduled, hasLength(1));
    },
  );

  for (final isRegister in [false, true]) {
    test(
      'non-guest ${isRegister ? 'register' : 'login'} dismisses outgoing alerts while session authorizes push, skips pending wait, preserves rows, and keeps re-sign-in usable',
      () async {
        final timer = container.read(restTimerControllerProvider);
        await timer.start(
          duration: const Duration(seconds: 90),
          label: 'Account A Lift',
        );
        final stalledGate = notifications.permission = PendingCall();
        final stalledStart = timer.start(
          duration: const Duration(seconds: 45),
          label: 'Stalled A Lift',
        );
        await stalledGate.entered.future;
        notifications.permission = null;

        events.clear();
        final auth = container.read(authControllerProvider.notifier);
        try {
          await (isRegister
                  ? auth.register('b', 'password')
                  : auth.login('b', 'password'))
              .timeout(const Duration(seconds: 2));
        } finally {
          stalledGate.completion.complete();
        }
        await stalledStart.timeout(const Duration(seconds: 5));

        expect(events, [
          'audio.stop',
          'notifications.cancel',
          'watch.clear',
          'push.cancel',
          'push.remove',
          'http:${isRegister ? '/auth/register' : '/auth/login'}',
        ]);
        expect(notifications.slot, isNull);
        expect(notifications.cancellations, 1);
        expect(notifications.profileAtCancel, userProfileName('a'));
        expect(watch.clears, 1);
        expect(watch.profileAtClear, userProfileName('a'));
        expect(push.cancellations, 1);
        expect(push.profileAtCancel, userProfileName('a'));
        expect(push.sessionAtCancel, 'a');
        expect(push.removals, 1);
        expect(push.profileAtRemove, userProfileName('a'));
        expect(push.sessionAtRemove, 'a');
        expect(container.read(currentProfileProvider), userProfileName('b'));
        expect((await timerRow(userProfileName('a')))?.label, 'Account A Lift');
        expect(await timerRow(userProfileName('b')), isNull);

        await timer.start(
          duration: const Duration(seconds: 60),
          label: 'Account B Lift',
        );
        expect((await timerRow(userProfileName('b')))?.label, 'Account B Lift');
        expect(notifications.slot?.body, 'Next: Account B Lift');

        await auth.login('a', 'password');
        expect(container.read(currentProfileProvider), userProfileName('a'));
        await timer.start(
          duration: const Duration(seconds: 75),
          label: 'Account A Again',
        );
        expect(
          (await timerRow(userProfileName('a')))?.label,
          'Account A Again',
        );
        expect(notifications.slot?.body, 'Next: Account A Again');
      },
    );
  }

  test(
    'failed non-guest login releases transition hold so outgoing account timer remains usable',
    () async {
      final timer = container.read(restTimerControllerProvider);
      final defaultAuth = authHandler;
      authHandler = (request) async {
        if (request.url.path == '/auth/login') {
          return http.Response('{"detail":"Invalid email or password"}', 401);
        }
        return defaultAuth(request);
      };

      await expectLater(
        container.read(authControllerProvider.notifier).login('b', 'wrong'),
        throwsA(isA<AuthException>()),
      );
      expect(container.read(currentProfileProvider), userProfileName('a'));

      await timer.start(
        duration: const Duration(seconds: 60),
        label: 'Still Usable',
      );
      expect((await timerRow(userProfileName('a')))?.label, 'Still Usable');
      expect(notifications.slot?.body, 'Next: Still Usable');
    },
  );

  test(
    'session restore profile switch in AuthController.build dismisses outgoing local alerts without cancelling incoming push or deleting rows',
    () async {
      final timer = container.read(restTimerControllerProvider);
      await timer.start(
        duration: const Duration(seconds: 90),
        label: 'Account A Saved Lift',
      );
      expect(notifications.slot?.body, 'Next: Account A Saved Lift');

      activeSessionId = 'b';
      tokens.token = 'token-b';
      events.clear();
      container.invalidate(authControllerProvider);
      await container.read(authControllerProvider.future);

      expect(container.read(currentProfileProvider), userProfileName('b'));
      expect(events, [
        'http:/auth/me',
        'audio.stop',
        'notifications.cancel',
        'watch.clear',
      ]);
      expect(notifications.slot, isNull);
      expect(notifications.cancellations, 1);
      expect(notifications.profileAtCancel, userProfileName('a'));
      expect(watch.clears, 1);
      expect(watch.profileAtClear, userProfileName('a'));
      expect(push.cancellations, 0);
      expect(push.removals, 0);
      expect(
        (await timerRow(userProfileName('a')))?.label,
        'Account A Saved Lift',
      );
    },
  );

  test(
    'session refresh switches profiles after dismissing outgoing alerts and before publishing the account',
    () async {
      final timer = container.read(restTimerControllerProvider);
      await timer.start(
        duration: const Duration(seconds: 90),
        label: 'Account A Saved Lift',
      );
      expect(notifications.slot?.body, 'Next: Account A Saved Lift');
      final db = databases[userProfileName('a')]!;
      final generation = db.timerGeneration;
      container.listen(currentProfileProvider, (_, next) {
        events.add('profile:$next');
      });
      container.listen(authControllerProvider, (_, next) {
        if (next.value?.user?.id == 'b') events.add('auth:b');
      });

      activeSessionId = 'b';
      tokens.token = 'token-b';
      events.clear();
      await container.read(authControllerProvider.notifier).refresh();

      expect(events, [
        'http:/auth/me',
        'audio.stop',
        'notifications.cancel',
        'watch.clear',
        'profile:${userProfileName('b')}',
        'auth:b',
      ]);
      expect(profiles.profile, userProfileName('b'));
      expect(db.timerGeneration, isNot(same(generation)));
      expect(db.acceptsRestTimerWrites, isTrue);
      expect(notifications.slot, isNull);
      expect(notifications.profileAtCancel, userProfileName('a'));
      expect(watch.profileAtClear, userProfileName('a'));
      expect(push.cancellations, 0);
      expect(push.removals, 0);
      expect(
        (await timerRow(userProfileName('a')))?.label,
        'Account A Saved Lift',
      );
      expect(await timerRow(userProfileName('b')), isNull);
    },
  );

  for (final hasSession in [true, false]) {
    test(
      'refresh preserves local alerts with ${hasSession ? 'the same profile' : 'no session'}',
      () async {
        final timer = container.read(restTimerControllerProvider);
        await timer.start(
          duration: const Duration(seconds: 90),
          label: 'Saved Lift',
        );
        final original = await timerRow(userProfileName('a'));

        if (!hasSession) activeSessionId = null;
        events.clear();
        await container.read(authControllerProvider.notifier).refresh();

        final state = container.read(authControllerProvider).requireValue;
        expect(state.isSignedIn, hasSession);
        expect(state.user?.id, hasSession ? 'a' : null);
        expect(container.read(currentProfileProvider), userProfileName('a'));
        expect(events, ['http:/auth/me']);
        expect(notifications.slot?.body, 'Next: Saved Lift');
        expect(await timerRow(userProfileName('a')), original);
      },
    );
  }

  test(
    'a refresh superseded during cleanup cannot adopt its profile or publish its account',
    () async {
      final auth = container.read(authControllerProvider.notifier);
      await container
          .read(restTimerControllerProvider)
          .start(
            duration: const Duration(seconds: 90),
            label: 'Account A Lift',
          );
      final alert = notifications.slot;
      final clears = watch.clears;
      expect(alert?.body, 'Next: Account A Lift');
      final received = <String>[];
      container.listen(authControllerProvider, (_, next) {
        final id = next.value?.user?.id;
        if (id != null) received.add(id);
      });

      final gate = notifications.cancelling = PendingCall();
      activeSessionId = 'b';
      final obsolete = expectLater(
        auth.refresh(),
        throwsA(isA<AuthException>()),
      );
      await Future.any([gate.entered.future, obsolete]);

      activeSessionId = 'a';
      final latest = auth.refresh();
      notifications.cancelling = null;
      gate.completion.complete();
      await Future.wait([obsolete, latest]);

      expect(received, isNot(contains('b')));
      expect(container.read(currentProfileProvider), userProfileName('a'));
      expect(profiles.profile, userProfileName('a'));
      expect(container.read(authSyncContextProvider)?.accountId, 'a');
      expect(notifications.slot, alert);
      expect(watch.clears, clears);
    },
  );

  test('refresh registers this browser for the incoming account', () async {
    registerFallbackValue(Uint8List(0));
    final browser = _Browser();
    when(() => browser.notificationsGranted).thenReturn(true);
    when(() => browser.subscribe(any())).thenAnswer((_) async {
      return const BrowserPushSubscription(
        endpoint: 'https://fcm.googleapis.com/fcm/send/fixture-browser',
        p256dh: 'fixture-key',
        auth: 'fixture-auth',
      );
    });
    final registrations = <String?>[];
    final schedules = <String?>[];
    final incomingRequests = <String>[];
    pushService = WebPushSubscriptionClient(
      browser: browser,
      httpClient: MockClient((request) async {
        if (activeSessionId == 'b') {
          incomingRequests.add('${request.method} ${request.url.path}');
        }
        if (request.url.path.endsWith('/push/key')) {
          return http.Response(
            '{"key":"AQIDBA==","ticket":"fixture-ticket"}',
            200,
          );
        }
        if (request.method == 'PUT') registrations.add(activeSessionId);
        if (request.url.path.endsWith('/push/schedule')) {
          schedules.add(activeSessionId);
        }
        return http.Response('{"ok":true}', 200);
      }),
    );
    container.invalidate(webPushServiceProvider);
    final timer = container.read(restTimerControllerProvider);
    await timer.start(duration: const Duration(seconds: 60));
    expect(registrations, ['a']);

    activeSessionId = 'b';
    tokens.token = 'token-b';
    await container.read(authControllerProvider.notifier).refresh();
    await timer.start(duration: const Duration(seconds: 60));

    expect(schedules, ['a', 'b']);
    expect(registrations, ['a', 'b']);
    expect(incomingRequests, [
      'GET /api/push/key',
      'PUT /api/push/subscription',
      'POST /api/push/schedule',
    ]);
  });

  test(
    'a refresh superseded during profile persistence keeps the active profile on disk',
    () async {
      final auth = container.read(authControllerProvider.notifier);
      await container
          .read(restTimerControllerProvider)
          .start(
            duration: const Duration(seconds: 90),
            label: 'Account A Lift',
          );
      final original = notifications.slot;
      final snapshot = watch.snapshot!;
      expect(original?.body, 'Next: Account A Lift');
      final gate = profiles.writing = PendingCall();
      activeSessionId = 'b';
      final obsolete = expectLater(
        auth.refresh(),
        throwsA(isA<AuthException>()),
      );
      await Future.any([gate.entered.future, obsolete]);

      activeSessionId = 'a';
      final latest = auth.refresh();
      profiles.writing = null;
      gate.completion.complete();
      await Future.wait([obsolete, latest]);

      expect(container.read(currentProfileProvider), userProfileName('a'));
      expect(profiles.profile, userProfileName('a'));
      expect(notifications.slot, original);
      expect(watch.snapshot?.exerciseName, snapshot.exerciseName);
      expect(watch.snapshot?.restEndsAtMillis, snapshot.restEndsAtMillis);
      expect(push.scheduled, hasLength(1));
    },
  );

  test(
    'same-account restoration in AuthController.build preserves active timer and alerts',
    () async {
      final timer = container.read(restTimerControllerProvider);
      await timer.start(
        duration: const Duration(seconds: 90),
        label: 'Account A Saved Lift',
      );
      events.clear();
      container.invalidate(authControllerProvider);
      await container.read(authControllerProvider.future);

      expect(container.read(currentProfileProvider), userProfileName('a'));
      expect(events, ['http:/auth/me']);
      expect(notifications.cancellations, 0);
      expect(watch.clears, 0);
      expect(push.cancellations, 0);
      expect(push.removals, 0);
      expect(notifications.slot?.body, 'Next: Account A Saved Lift');
      expect(
        (await timerRow(userProfileName('a')))?.label,
        'Account A Saved Lift',
      );
    },
  );

  test(
    'guest-to-account restoration in AuthController.build dismisses local alerts without deleting or sealing guest rows',
    () async {
      await container.read(authControllerProvider.notifier).logout();
      expect(container.read(currentProfileProvider), localProfileName);

      final timer = container.read(restTimerControllerProvider);
      await timer.start(
        duration: const Duration(seconds: 90),
        label: 'Guest Saved Lift',
      );
      expect(notifications.slot?.body, 'Next: Guest Saved Lift');

      activeSessionId = 'a';
      tokens.token = 'token-a';
      events.clear();
      container.invalidate(authControllerProvider);
      await container.read(authControllerProvider.future);

      expect(container.read(currentProfileProvider), userProfileName('a'));
      expect(events, [
        'http:/auth/me',
        'audio.stop',
        'notifications.cancel',
        'watch.clear',
      ]);
      expect(notifications.slot, isNull);
      expect((await timerRow(localProfileName))?.label, 'Guest Saved Lift');
      expect(databases[localProfileName]!.acceptsRestTimerWrites, isTrue);
    },
  );

  WebPushSubscriptionClient pushClient({
    required Future<http.Response> Function(http.Request request) handler,
  }) {
    registerFallbackValue(Uint8List(0));
    final browser = _Browser();
    when(() => browser.notificationsGranted).thenReturn(true);
    when(() => browser.subscribe(any())).thenAnswer(
      (_) async => const BrowserPushSubscription(
        endpoint: 'https://fcm.googleapis.com/fcm/send/fixture-browser',
        p256dh: 'fixture-key',
        auth: 'fixture-auth',
      ),
    );
    final client = WebPushSubscriptionClient(
      browser: browser,
      httpClient: MockClient(handler),
    );
    pushService = client;
    container.invalidate(webPushServiceProvider);
    return client;
  }

  test(
    'same-profile refresh does not cancel an in-flight push that profile still owns',
    () async {
      final gate = Completer<void>();
      final entered = Completer<void>();
      final seen = <(String, String)>[];
      pushClient(
        handler: (request) async {
          final session = activeSessionId ?? 'none';
          seen.add((session, '${request.method} ${request.url.path}'));
          if (request.url.path.endsWith('/push/schedule') &&
              !entered.isCompleted) {
            entered.complete();
            await gate.future;
          }
          if (request.url.path.endsWith('/push/key')) {
            return http.Response(
              '{"key":"AQIDBA==","ticket":"fixture-ticket"}',
              200,
            );
          }
          return http.Response('{"ok":true}', 200);
        },
      );
      final starting = container
          .read(restTimerControllerProvider)
          .start(duration: const Duration(seconds: 60), label: 'Still Mine');
      await entered.future.timeout(const Duration(seconds: 5));
      await container.read(authControllerProvider.notifier).refresh();
      gate.complete();
      await starting;
      expect(
        seen.where((entry) => entry.$2 == 'POST /api/push/cancel'),
        isEmpty,
      );
    },
  );

  test(
    'profile-changing refresh does not cancel push as the incoming session',
    () async {
      final gate = Completer<void>();
      final entered = Completer<void>();
      final seen = <(String, String)>[];
      pushClient(
        handler: (request) async {
          final session = activeSessionId ?? 'none';
          seen.add((session, '${request.method} ${request.url.path}'));
          if (request.url.path.endsWith('/push/schedule') &&
              !entered.isCompleted) {
            entered.complete();
            await gate.future;
          }
          if (request.url.path.endsWith('/push/key')) {
            return http.Response(
              '{"key":"AQIDBA==","ticket":"fixture-ticket"}',
              200,
            );
          }
          return http.Response('{"ok":true}', 200);
        },
      );
      final starting = container
          .read(restTimerControllerProvider)
          .start(
            duration: const Duration(seconds: 60),
            label: 'Account A Lift',
          );
      await entered.future.timeout(const Duration(seconds: 5));
      activeSessionId = 'b';
      tokens.token = 'token-b';
      await container.read(authControllerProvider.notifier).refresh();
      gate.complete();
      await starting;
      expect(
        seen.where(
          (entry) => entry.$1 == 'b' && entry.$2 == 'POST /api/push/cancel',
        ),
        isEmpty,
      );
    },
  );
}

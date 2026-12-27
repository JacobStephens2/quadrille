import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quadrille/features/push/web_push_client.dart';

const _api = 'https://quadrille.app/api';
const _browserEndpoint = 'https://fcm.googleapis.com/fcm/send/this-browser';
const _otherDevice = 'https://updates.push.services.mozilla.com/wpush/v2/phone';
const _ticket = '11111111-1111-4111-8111-111111111111';

Map<String, String> _keyBody() => {
  'key': base64Url.encode(Uint8List.fromList([1, 2, 3, 4])),
  'ticket': _ticket,
};

class _Browser implements BrowserPushPort {
  _Browser(this.subscription);

  final BrowserPushSubscription subscription;
  @override
  bool notificationsGranted = true;
  BrowserPushSubscription? current;
  int subscribes = 0;

  @override
  Future<BrowserPushSubscription?> currentSubscription() async => current;

  @override
  Future<BrowserPushSubscription?> subscribe(
    Uint8List applicationServerKey,
  ) async {
    subscribes++;
    current = subscription;
    return subscription;
  }
}

void main() {
  test(
    'removeSubscription deletes this browser endpoint and the next schedule registers it',
    () async {
      final browser = _Browser(
        const BrowserPushSubscription(
          endpoint: _browserEndpoint,
          p256dh: 'browser-p256dh',
          auth: 'browser-auth',
        ),
      );
      final requests = <http.Request>[];
      final client = WebPushSubscriptionClient(
        browser: browser,
        httpClient: MockClient((request) async {
          requests.add(request);
          if (request.url.path == '/api/push/key') {
            return http.Response(jsonEncode(_keyBody()), 200);
          }
          return http.Response('{"ok":true}', 200);
        }),
      );

      Future<void> schedule() => client.scheduleRest(
        endpoint: _api,
        accountId: 'account-a',
        endsAt: DateTime.utc(2026, 11, 22, 12),
        title: 'Rest complete',
        body: 'Next: Bench',
      );

      await schedule();
      await schedule();

      expect(browser.subscribes, 1);
      expect(
        requests.where((request) => request.method == 'PUT').map((request) {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          return (body['endpoint'], body['ticket']);
        }),
        [(_browserEndpoint, _ticket)],
      );
      expect(
        requests.map((request) => request.body).join(),
        isNot(contains(_otherDevice)),
      );

      requests.clear();
      await client.removeSubscription(endpoint: _api);

      expect(browser.subscribes, 1);
      expect(requests.map((request) => request.method), ['DELETE']);
      expect(requests.single.url.path, '/api/push/subscription');
      expect(jsonDecode(requests.single.body), {'endpoint': _browserEndpoint});

      requests.clear();
      await schedule();

      expect(browser.subscribes, 2);
      final puts = requests.where((request) => request.method == 'PUT');
      expect(puts, hasLength(1));
      final putBody = jsonDecode(puts.single.body) as Map<String, dynamic>;
      expect(putBody['endpoint'], _browserEndpoint);
      expect(putBody['ticket'], _ticket);
    },
  );

  test(
    'removeSubscription deletes the live subscription when this page has not registered it',
    () async {
      final browser = _Browser(
        const BrowserPushSubscription(
          endpoint: _browserEndpoint,
          p256dh: 'browser-p256dh',
          auth: 'browser-auth',
        ),
      );
      browser.current = browser.subscription;
      final requests = <http.Request>[];
      final client = WebPushSubscriptionClient(
        browser: browser,
        httpClient: MockClient((request) async {
          requests.add(request);
          return http.Response('{"ok":true}', 200);
        }),
      );

      await client.removeSubscription(endpoint: _api);

      expect(browser.subscribes, 0);
      expect(requests, hasLength(1));
      expect(requests.single.method, 'DELETE');
      expect(jsonDecode(requests.single.body), {'endpoint': _browserEndpoint});
    },
  );

  test(
    'in-flight subscribe PUT cannot restore subscribed state after remove',
    () async {
      final browser = _Browser(
        const BrowserPushSubscription(
          endpoint: _browserEndpoint,
          p256dh: 'browser-p256dh',
          auth: 'browser-auth',
        ),
      );
      final putEntered = Completer<void>();
      final releasePut = Completer<http.Response>();
      final methods = <String>[];
      final client = WebPushSubscriptionClient(
        browser: browser,
        httpClient: MockClient((request) async {
          methods.add(request.method);
          if (request.url.path == '/api/push/key') {
            return http.Response(jsonEncode(_keyBody()), 200);
          }
          if (request.method == 'PUT') {
            if (!putEntered.isCompleted) putEntered.complete();
            return releasePut.future;
          }
          return http.Response('{"ok":true}', 200);
        }),
      );

      final pending = client.scheduleRest(
        endpoint: _api,
        accountId: 'account-a',
        endsAt: DateTime.utc(2026, 11, 22, 12),
        title: 'Rest complete',
        body: 'Next: Bench',
      );
      await putEntered.future;
      await client.removeSubscription(endpoint: _api);
      releasePut.complete(http.Response('{"ok":true}', 200));
      await pending;

      methods.clear();
      await client.scheduleRest(
        endpoint: _api,
        accountId: 'account-a',
        endsAt: DateTime.utc(2026, 11, 22, 12, 1),
        title: 'Rest complete',
        body: 'Next: Row',
      );
      expect(methods.where((method) => method == 'PUT'), hasLength(1));
    },
  );

  Future<WebPushSubscriptionClient> subscribedClient({
    required Future<http.Response> Function(http.Request request) handler,
  }) async {
    final client = WebPushSubscriptionClient(
      browser: _Browser(
        const BrowserPushSubscription(
          endpoint: _browserEndpoint,
          p256dh: 'browser-p256dh',
          auth: 'browser-auth',
        ),
      ),
      httpClient: MockClient(handler),
    );
    await client.scheduleRest(
      endpoint: _api,
      accountId: 'account-a',
      endsAt: DateTime.utc(2026, 11, 22, 12),
      title: 'Rest complete',
      body: 'Next: Bench',
    );
    return client;
  }

  test(
    'scheduleRest sends the account already in hand when ownership passes',
    () async {
      final requests = <http.Request>[];
      final client = await subscribedClient(
        handler: (request) async {
          requests.add(request);
          if (request.url.path == '/api/push/key') {
            return http.Response(jsonEncode(_keyBody()), 200);
          }
          return http.Response('{"ok":true}', 200);
        },
      );
      requests.clear();

      await client.scheduleRest(
        endpoint: _api,
        accountId: 'account-a',
        endsAt: DateTime.utc(2026, 11, 22, 12, 5),
        title: 'Rest complete',
        body: 'Next: Bench',
        stillOwned: () => true,
      );

      final schedules = requests.where(
        (request) =>
            request.method == 'POST' &&
            request.url.path == '/api/push/schedule',
      );
      expect(schedules, hasLength(1));
      expect(
        schedules.single.headers['X-Quadrille-Expected-Account'],
        'account-a',
      );
    },
  );

  test(
    'scheduleRest does not cancel a submission when stillOwned becomes false',
    () async {
      final entered = Completer<void>();
      final release = Completer<void>();
      final completed = <http.Request>[];
      var pauseSchedule = false;
      var owned = true;
      final client = await subscribedClient(
        handler: (request) async {
          if (pauseSchedule &&
              request.method == 'POST' &&
              request.url.path == '/api/push/schedule' &&
              !entered.isCompleted) {
            entered.complete();
            await release.future;
          }
          completed.add(request);
          if (request.url.path == '/api/push/key') {
            return http.Response(jsonEncode(_keyBody()), 200);
          }
          return http.Response('{"ok":true}', 200);
        },
      );
      pauseSchedule = true;
      completed.clear();

      final pending = client.scheduleRest(
        endpoint: _api,
        accountId: 'account-a',
        endsAt: DateTime.utc(2026, 11, 22, 12, 5),
        title: 'Rest complete',
        body: 'Next: Private',
        stillOwned: () => owned,
      );
      await entered.future;
      owned = false;
      release.complete();
      await pending;

      expect(completed.map((request) => request.method), ['POST']);
      expect(completed.single.url.path, '/api/push/schedule');
    },
  );

  test(
    'a stale scheduleRest does not finish after the current schedule',
    () async {
      final entered = Completer<void>();
      final release = Completer<void>();
      final completed = <http.Request>[];
      var pauseSchedule = false;
      final client = await subscribedClient(
        handler: (request) async {
          if (pauseSchedule &&
              request.method == 'POST' &&
              request.url.path == '/api/push/schedule' &&
              !entered.isCompleted) {
            entered.complete();
            await release.future;
          }
          completed.add(request);
          if (request.url.path == '/api/push/key') {
            return http.Response(jsonEncode(_keyBody()), 200);
          }
          return http.Response('{"ok":true}', 200);
        },
      );
      pauseSchedule = true;
      completed.clear();

      final stale = client.scheduleRest(
        endpoint: _api,
        accountId: 'account-a',
        endsAt: DateTime.utc(2026, 11, 22, 12, 5),
        title: 'Rest complete',
        body: 'Next: Stale',
        stillOwned: () => true,
      );
      await entered.future;
      final current = client.scheduleRest(
        endpoint: _api,
        accountId: 'account-a',
        endsAt: DateTime.utc(2026, 11, 22, 12, 6),
        title: 'Rest complete',
        body: 'Next: Current',
        stillOwned: () => true,
      );
      await pumpEventQueue();
      release.complete();
      await Future.wait([stale, current]);

      final schedules = completed.where(
        (request) =>
            request.method == 'POST' &&
            request.url.path == '/api/push/schedule',
      );
      expect(
        jsonDecode(schedules.last.body),
        containsPair('body', 'Next: Current'),
      );
    },
  );

  test(
    'cancel during an in-flight scheduleRest is posted while that submission is paused',
    () async {
      final entered = Completer<void>();
      final release = Completer<void>();
      final completed = <http.Request>[];
      var pauseSchedule = false;
      final client = await subscribedClient(
        handler: (request) async {
          if (pauseSchedule &&
              request.method == 'POST' &&
              request.url.path == '/api/push/schedule' &&
              !entered.isCompleted) {
            entered.complete();
            await release.future;
          }
          completed.add(request);
          if (request.url.path == '/api/push/key') {
            return http.Response(jsonEncode(_keyBody()), 200);
          }
          return http.Response('{"ok":true}', 200);
        },
      );
      pauseSchedule = true;
      completed.clear();

      final pending = client.scheduleRest(
        endpoint: _api,
        accountId: 'account-a',
        endsAt: DateTime.utc(2026, 11, 22, 12, 5),
        title: 'Rest complete',
        body: 'Next: Private',
        stillOwned: () => true,
      );
      await entered.future;
      final cancelling = client.cancel(endpoint: _api);
      await pumpEventQueue();
      final cancelWhilePaused = completed.where(
        (request) =>
            request.method == 'POST' && request.url.path == '/api/push/cancel',
      );
      expect(cancelWhilePaused, hasLength(1));
      release.complete();
      await Future.wait([pending, cancelling]);

      final schedules = completed.where(
        (request) =>
            request.method == 'POST' &&
            request.url.path == '/api/push/schedule',
      );
      expect(
        int.parse(cancelWhilePaused.single.headers['X-Quadrille-Push-Seq']!),
        greaterThan(
          int.parse(schedules.single.headers['X-Quadrille-Push-Seq']!),
        ),
      );
    },
  );

  test(
    'cancel during an in-flight scheduleRest is sent as the session that armed it',
    () async {
      final entered = Completer<void>();
      final release = Completer<void>();
      final completed = <http.Request>[];
      final cancelSessions = <String>[];
      var pauseSchedule = false;
      var session = 'A';
      final client = await subscribedClient(
        handler: (request) async {
          if (pauseSchedule &&
              request.method == 'POST' &&
              request.url.path == '/api/push/schedule' &&
              !entered.isCompleted) {
            entered.complete();
            await release.future;
          }
          if (request.method == 'POST' &&
              request.url.path == '/api/push/cancel') {
            cancelSessions.add(session);
          }
          completed.add(request);
          if (request.url.path == '/api/push/key') {
            return http.Response(jsonEncode(_keyBody()), 200);
          }
          return http.Response('{"ok":true}', 200);
        },
      );
      pauseSchedule = true;
      completed.clear();

      final pending = client.scheduleRest(
        endpoint: _api,
        accountId: 'account-a',
        endsAt: DateTime.utc(2026, 11, 22, 12, 5),
        title: 'Rest complete',
        body: 'Next: Private',
        stillOwned: () => true,
      );
      await entered.future;
      final cancelling = client.cancel(endpoint: _api);
      await pumpEventQueue();
      session = 'B';
      release.complete();
      await Future.wait([pending, cancelling]);

      expect(cancelSessions, ['A']);
      final schedules = completed.where(
        (request) =>
            request.method == 'POST' &&
            request.url.path == '/api/push/schedule',
      );
      final cancels = completed.where(
        (request) =>
            request.method == 'POST' && request.url.path == '/api/push/cancel',
      );
      expect(
        int.parse(cancels.single.headers['X-Quadrille-Push-Seq']!),
        greaterThan(
          int.parse(schedules.single.headers['X-Quadrille-Push-Seq']!),
        ),
      );
    },
  );
}

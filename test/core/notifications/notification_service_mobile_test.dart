import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quadrille/core/notifications/notification_service_mobile.dart'
    as mobile;

class _MethodGate {
  final entered = Completer<void>();
  final completion = Completer<void>();

  Future<void> wait() {
    if (!entered.isCompleted) entered.complete();
    return completion.future;
  }
}

class _NotificationChannelHarness {
  static const _channel = MethodChannel(
    'dexterous.com/flutter/local_notifications',
  );

  final calls = <MethodCall>[];

  /// Platform work in the order it finished. A slow call can finish after a
  /// newer one that started later; the finished order is the slot's result.
  final completed = <MethodCall>[];
  final _gates = <String, _MethodGate>{};

  void attach() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, _handle);
  }

  void detach() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  }

  _MethodGate pauseNext(String method) {
    final gate = _MethodGate();
    _gates[method] = gate;
    return gate;
  }

  Future<Object?> _handle(MethodCall call) async {
    calls.add(call);
    final gate = _gates.remove(call.method);
    if (gate != null) await gate.wait();
    completed.add(call);
    return call.method == 'initialize' ? true : null;
  }
}

Future<void> _expectSuperseded(
  _NotificationChannelHarness channel, {
  required String boundary,
  required Future<void> Function() runStale,
  required Future<void> Function() supersede,
}) async {
  final gate = channel.pauseNext(boundary);
  final stale = runStale();
  await gate.entered.future;

  // Cancel holds the shared slot, so the newer command cannot finish its
  // platform calls until this one leaves cancel. Releasing first keeps the
  // stale cancel from being the call that lands last.
  if (boundary == 'cancel') {
    final current = supersede();
    await pumpEventQueue();
    gate.completion.complete();
    await Future.wait([stale, current]);
    final staleArms = channel.completed.where((call) {
      if (call.method != 'show' && call.method != 'zonedSchedule') {
        return false;
      }
      final arguments = call.arguments;
      return arguments is Map<dynamic, dynamic> &&
          arguments['body'] == 'Next: Stale';
    });
    expect(staleArms, isEmpty);
    return;
  }

  await supersede();
  channel.calls.clear();

  gate.completion.complete();
  await stale;

  expect(channel.calls, isEmpty);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _NotificationChannelHarness channel;

  setUp(() {
    channel = _NotificationChannelHarness()..attach();
  });

  tearDown(() {
    channel.detach();
  });

  for (final immediate in [false, true]) {
    for (final boundary in ['initialize', 'cancel']) {
      test(
        '${immediate ? 'immediate' : 'scheduled'} scheduleRestComplete superseded during $boundary skips subsequent platform work',
        () async {
          final service = mobile.createNotificationService();
          await _expectSuperseded(
            channel,
            boundary: boundary,
            runStale: () => service.scheduleRestComplete(
              endsAt: immediate ? DateTime(2000) : DateTime(2100),
              title: 'Rest complete',
              body: 'Next: Stale',
            ),
            supersede: () => service.scheduleRestComplete(
              endsAt: DateTime(2100),
              title: 'Rest complete',
              body: 'Next: Current',
            ),
          );
        },
      );
    }
  }

  for (final stillOwnedNull in [true, false]) {
    final ownedLabel = stillOwnedNull
        ? 'omitted stillOwned'
        : 'stillOwned true';
    bool Function()? ownedCallback() => stillOwnedNull ? null : () => true;

    for (final boundary in ['initialize', 'cancel']) {
      test(
        'scheduleRestComplete superseded by cancel ($ownedLabel) during $boundary skips subsequent platform work',
        () async {
          final service = mobile.createNotificationService();
          await _expectSuperseded(
            channel,
            boundary: boundary,
            runStale: () => service.scheduleRestComplete(
              endsAt: DateTime(2100),
              title: 'Rest complete',
              body: 'Next: Stale',
            ),
            supersede: () => service.cancel(stillOwned: ownedCallback()),
          );
        },
      );
    }

    test(
      'cancel ($ownedLabel) superseded during initialize by scheduleRestComplete skips plugin cancel',
      () async {
        final service = mobile.createNotificationService();
        await _expectSuperseded(
          channel,
          boundary: 'initialize',
          runStale: () => service.cancel(stillOwned: ownedCallback()),
          supersede: () => service.scheduleRestComplete(
            endsAt: DateTime(2100),
            title: 'Rest complete',
            body: 'Next: Current',
          ),
        );
      },
    );

    test(
      'cancel ($ownedLabel) superseded during initialize by cancel skips plugin cancel',
      () async {
        final service = mobile.createNotificationService();
        await _expectSuperseded(
          channel,
          boundary: 'initialize',
          runStale: () => service.cancel(stillOwned: ownedCallback()),
          supersede: () => service.cancel(stillOwned: ownedCallback()),
        );
      },
    );
  }

  for (final boundary in ['initialize', 'cancel']) {
    test(
      'cancel with stillOwned false does not initialize, cancel, or supersede in-flight scheduleRestComplete at $boundary',
      () async {
        final service = mobile.createNotificationService();
        final gate = channel.pauseNext(boundary);

        final active = service.scheduleRestComplete(
          endsAt: DateTime(2100),
          title: 'Rest complete',
          body: 'Next: Active',
        );
        await gate.entered.future;
        final callsBefore = channel.calls.length;

        await service.cancel(stillOwned: () => false);
        expect(channel.calls, hasLength(callsBefore));

        gate.completion.complete();
        await active;

        expect(channel.calls.map((c) => c.method), [
          'initialize',
          'cancel',
          'zonedSchedule',
        ]);
      },
    );
  }

  test(
    'cancel with stillOwned false does not supersede an in-flight cancel',
    () async {
      final service = mobile.createNotificationService();
      final gate = channel.pauseNext('initialize');

      final active = service.cancel(stillOwned: () => true);
      await gate.entered.future;
      final callsBefore = channel.calls.length;

      await service.cancel(stillOwned: () => false);
      expect(channel.calls, hasLength(callsBefore));

      gate.completion.complete();
      await active;

      expect(channel.calls.map((c) => c.method), ['initialize', 'cancel']);
    },
  );

  test(
    'cancel returns early after initialization when stillOwned becomes false',
    () async {
      final service = mobile.createNotificationService();
      final initGate = channel.pauseNext('initialize');
      var owned = true;

      final cancelling = service.cancel(stillOwned: () => owned);
      await initGate.entered.future;

      owned = false;
      initGate.completion.complete();
      await cancelling;

      expect(channel.calls.map((c) => c.method), ['initialize']);
    },
  );

  for (final boundary in ['initialize', 'cancel']) {
    test(
      'scheduleRestComplete with stillOwned false does not initialize, arm, or supersede in-flight work at $boundary',
      () async {
        final service = mobile.createNotificationService();
        final gate = channel.pauseNext(boundary);
        final active = service.scheduleRestComplete(
          endsAt: DateTime(2100),
          title: 'Rest complete',
          body: 'Next: Active',
        );
        await gate.entered.future;
        final callsBefore = channel.calls.length;

        await service.scheduleRestComplete(
          endsAt: DateTime(2100),
          title: 'Rest complete',
          body: 'Next: Rejected',
          stillOwned: () => false,
        );
        expect(channel.calls, hasLength(callsBefore));

        gate.completion.complete();
        await active;

        expect(channel.calls.map((c) => c.method), [
          'initialize',
          'cancel',
          'zonedSchedule',
        ]);
      },
    );
  }

  for (final boundary in ['initialize', 'cancel']) {
    final armed = boundary == 'initialize' ? <String>[] : ['cancel'];
    test(
      'scheduleRestComplete does not arm when stillOwned becomes false during $boundary',
      () async {
        final service = mobile.createNotificationService();
        final gate = channel.pauseNext(boundary);
        var owned = true;
        final scheduling = service.scheduleRestComplete(
          endsAt: DateTime(2100),
          title: 'Rest complete',
          body: 'Next: Stale',
          stillOwned: () => owned,
        );
        await gate.entered.future;
        owned = false;
        gate.completion.complete();
        await scheduling;

        expect(channel.calls.map((c) => c.method), ['initialize', ...armed]);
      },
    );
  }

  test(
    'immediate scheduleRestComplete does not show when stillOwned becomes false before arming',
    () async {
      final service = mobile.createNotificationService();
      final gate = channel.pauseNext('cancel');
      var owned = true;
      final scheduling = service.scheduleRestComplete(
        endsAt: DateTime(2000),
        title: 'Rest complete',
        body: 'Next: Stale',
        stillOwned: () => owned,
      );
      await gate.entered.future;
      owned = false;
      gate.completion.complete();
      await scheduling;

      expect(channel.calls.map((c) => c.method), ['initialize', 'cancel']);
    },
  );

  test(
    'a stale scheduleRestComplete paused in cancel does not clear the current alert',
    () async {
      final service = mobile.createNotificationService();
      final gate = channel.pauseNext('cancel');
      final stale = service.scheduleRestComplete(
        endsAt: DateTime(2100),
        title: 'Rest complete',
        body: 'Next: Stale',
      );
      await gate.entered.future;
      final current = service.scheduleRestComplete(
        endsAt: DateTime(2100, 1, 2),
        title: 'Rest complete',
        body: 'Next: Current',
      );
      await pumpEventQueue();
      gate.completion.complete();
      await Future.wait([stale, current]);

      final arguments = channel.completed
          .lastWhere((call) => call.method == 'zonedSchedule')
          .arguments;
      expect((arguments as Map<dynamic, dynamic>)['body'], 'Next: Current');
      expect(channel.completed.last.method, 'zonedSchedule');
    },
  );

  for (final immediate in [false, true]) {
    final arm = immediate ? 'show' : 'zonedSchedule';
    final label = immediate ? 'immediate' : 'scheduled';

    test(
      '$label scheduleRestComplete removes the alert when stillOwned becomes false during $arm',
      () async {
        final service = mobile.createNotificationService();
        final gate = channel.pauseNext(arm);
        var owned = true;
        final scheduling = service.scheduleRestComplete(
          endsAt: immediate ? DateTime(2000) : DateTime(2100),
          title: 'Rest complete',
          body: 'Next: Stale',
          stillOwned: () => owned,
        );
        await gate.entered.future;
        owned = false;
        gate.completion.complete();
        await scheduling;

        expect(channel.completed.map((call) => call.method), [
          'initialize',
          'cancel',
          arm,
          'cancel',
        ]);
      },
    );

    test(
      '$label scheduleRestComplete superseded during $arm leaves the current alert last',
      () async {
        final service = mobile.createNotificationService();
        final gate = channel.pauseNext(arm);
        final stale = service.scheduleRestComplete(
          endsAt: immediate ? DateTime(2000) : DateTime(2100),
          title: 'Rest complete',
          body: 'Next: Stale',
          stillOwned: () => true,
        );
        await gate.entered.future;

        final current = service.scheduleRestComplete(
          endsAt: immediate ? DateTime(2000, 1, 2) : DateTime(2100, 1, 2),
          title: 'Rest complete',
          body: 'Next: Current',
          stillOwned: () => true,
        );
        await pumpEventQueue();
        gate.completion.complete();
        await Future.wait([stale, current]);

        final arms = channel.completed.where((call) => call.method == arm);
        final arguments = arms.last.arguments;
        expect((arguments as Map<dynamic, dynamic>)['body'], 'Next: Current');
        expect(channel.completed.last.method, arm);
      },
    );

    test(
      'cancel during $label scheduleRestComplete at $arm is the last platform call',
      () async {
        final service = mobile.createNotificationService();
        final gate = channel.pauseNext(arm);
        final scheduling = service.scheduleRestComplete(
          endsAt: immediate ? DateTime(2000) : DateTime(2100),
          title: 'Rest complete',
          body: 'Next: Stale',
          stillOwned: () => true,
        );
        await gate.entered.future;

        final cancelling = service.cancel(stillOwned: () => true);
        await pumpEventQueue();
        gate.completion.complete();
        await Future.wait([scheduling, cancelling]);

        expect(channel.completed.last.method, 'cancel');
      },
    );
  }
}

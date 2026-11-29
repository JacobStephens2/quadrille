import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:quadrille/core/notifications/web_rest_alert_arming.dart';

void main() {
  final now = DateTime.utc(2026, 11, 4, 12);

  test('stillOwned false does not disarm, arm, or supersede', () async {
    final arming = WebRestAlertArming();
    final stop = Completer<void>();
    var disarms = 0;
    var armed = 0;
    var shown = 0;

    final pending = arming.schedule(
      endsAt: now,
      now: () => now,
      stillOwned: () => true,
      stopVoice: () => stop.future,
      disarm: () => disarms++,
      armServiceWorker: () => armed++,
      showNow: () => shown++,
    );
    await Future<void>.delayed(Duration.zero);

    await arming.schedule(
      endsAt: now,
      now: () => now,
      stillOwned: () => false,
      stopVoice: () async {},
      disarm: () => disarms++,
      armServiceWorker: () => armed++,
      showNow: () => shown++,
    );
    await arming.cancel(
      stillOwned: () => false,
      stopVoice: () async {},
      disarm: () => disarms++,
    );

    stop.complete();
    await pending;
    expect(disarms, 1);
    expect(armed, 1);
    expect(shown, 1);
  });

  test('a later schedule drops the earlier one before it arms', () async {
    final arming = WebRestAlertArming();
    final firstStop = Completer<void>();
    final secondStop = Completer<void>();
    final armed = <String>[];

    final first = arming.schedule(
      endsAt: now,
      now: () => now,
      stopVoice: () => firstStop.future,
      disarm: () {},
      armServiceWorker: () => armed.add('first'),
      showNow: () {},
    );
    await Future<void>.delayed(Duration.zero);
    final second = arming.schedule(
      endsAt: now,
      now: () => now,
      stopVoice: () => secondStop.future,
      disarm: () {},
      armServiceWorker: () => armed.add('second'),
      showNow: () {},
    );
    secondStop.complete();
    await second;
    firstStop.complete();
    await first;

    expect(armed, ['second']);
  });

  test('a later cancel drops the schedule before it arms', () async {
    final arming = WebRestAlertArming();
    final stop = Completer<void>();
    var armed = 0;
    var shown = 0;

    final pending = arming.schedule(
      endsAt: now,
      now: () => now,
      stopVoice: () => stop.future,
      disarm: () {},
      armServiceWorker: () => armed++,
      showNow: () => shown++,
    );
    await Future<void>.delayed(Duration.zero);
    await arming.cancel(stopVoice: () async {}, disarm: () {});
    stop.complete();
    await pending;

    expect(armed, 0);
    expect(shown, 0);
  });

  test('stillOwned lost during stopVoice does not arm', () async {
    final arming = WebRestAlertArming();
    final stop = Completer<void>();
    var owned = true;
    var armed = 0;

    final pending = arming.schedule(
      endsAt: now,
      now: () => now,
      stillOwned: () => owned,
      stopVoice: () => stop.future,
      disarm: () {},
      armServiceWorker: () => armed++,
      showNow: () {},
    );
    await Future<void>.delayed(Duration.zero);
    owned = false;
    stop.complete();
    await pending;

    expect(armed, 0);
  });

  test('a delayed in-page alert shows only while it is still owned', () async {
    void Function()? fire;
    final arming = WebRestAlertArming(
      startTimer: (delay, onFire) {
        expect(delay, const Duration(seconds: 5));
        fire = onFire;
        return () {};
      },
    );
    var owned = true;
    var shown = 0;
    await arming.schedule(
      endsAt: now.add(const Duration(seconds: 5)),
      now: () => now,
      stillOwned: () => owned,
      stopVoice: () async {},
      disarm: () {},
      armServiceWorker: () {},
      showNow: () => shown++,
    );
    owned = false;
    fire!.call();
    expect(shown, 0);

    owned = true;
    await arming.schedule(
      endsAt: now.add(const Duration(seconds: 5)),
      now: () => now,
      stillOwned: () => owned,
      stopVoice: () async {},
      disarm: () {},
      armServiceWorker: () {},
      showNow: () => shown++,
    );
    fire!.call();
    expect(shown, 1);
  });

  test('a later cancel keeps a delayed in-page alert from showing', () async {
    void Function()? fire;
    final arming = WebRestAlertArming(
      startTimer: (delay, onFire) {
        fire = onFire;
        return () {};
      },
    );
    var shown = 0;
    await arming.schedule(
      endsAt: now.add(const Duration(seconds: 5)),
      now: () => now,
      stopVoice: () async {},
      disarm: () {},
      armServiceWorker: () {},
      showNow: () => shown++,
    );
    await arming.cancel(stopVoice: () async {}, disarm: () {});
    fire!.call();
    expect(shown, 0);
  });
}

import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

import '../audio/rest_voice_player.dart';
import 'notification_service.dart';
import 'web_rest_alert_arming.dart';

NotificationService createNotificationService() => _WebNotificationService();

/// Browser notifications for "rest complete".
///
/// Schedules through a service worker using a TimestampTrigger where the
/// browser supports it (fires even after the tab is closed), and falls back to
/// an in-page [Timer] otherwise (fires while the tab is open or backgrounded).
/// Both paths share a tag so they never double-notify.
class _WebNotificationService implements NotificationService {
  final _voice = RestVoicePlayer();
  final _arming = WebRestAlertArming();
  web.ServiceWorkerRegistration? _registration;
  web.Notification? _pageNotification;
  static const String _tag = 'quadrille-rest';

  void _closePageNotification() {
    final shown = _pageNotification;
    _pageNotification = null;
    shown?.close();
  }

  void _disarm() {
    // The page constructor is not in the service worker's notification list.
    _closePageNotification();
    _registration?.active?.postMessage({'type': 'cancelRest'}.jsify());
  }

  Future<void> _ensureServiceWorker() async {
    if (_registration != null) return;
    try {
      final container = web.window.navigator.serviceWorker;
      _registration = await container
          .register(
            'quadrille_sw.js'.toJS,
            web.RegistrationOptions(scope: '/quadrille-notif/'),
          )
          .toDart;
    } catch (_) {
      // Service workers unavailable (e.g. insecure context) — fall back to the
      // in-page timer only.
    }
  }

  @override
  Future<bool> ensurePermission() async {
    await _ensureServiceWorker();
    final current = web.Notification.permission;
    if (current == 'granted') return true;
    if (current == 'denied') return false;
    final result = await web.Notification.requestPermission().toDart;
    return result.toDart == 'granted';
  }

  @override
  Future<void> scheduleRestComplete({
    required DateTime endsAt,
    required String title,
    required String body,
    bool voiceCuesEnabled = false,
    bool Function()? stillOwned,
  }) {
    return _arming.schedule(
      endsAt: endsAt,
      now: DateTime.now,
      stillOwned: stillOwned,
      stopVoice: _voice.stop,
      disarm: _disarm,
      // Ask the SW to schedule a triggered notification (survives a closed tab
      // where supported); harmless no-op otherwise. The in-page fallback covers
      // the common open or backgrounded tab.
      armServiceWorker: () {
        _registration?.active?.postMessage(
          {
            'type': 'scheduleRest',
            'title': title,
            'body': body,
            'timestamp': endsAt.millisecondsSinceEpoch,
          }.jsify(),
        );
      },
      showNow: () => _show(title, body, voiceCuesEnabled),
    );
  }

  void _show(String title, String body, bool voiceCuesEnabled) {
    if (voiceCuesEnabled) unawaited(_voice.play(RestVoiceCue.complete));
    _closePageNotification();
    if (web.Notification.permission != 'granted') return;
    _pageNotification = web.Notification(
      title,
      web.NotificationOptions(body: body, tag: _tag),
    );
  }

  @override
  Future<void> cancel({bool Function()? stillOwned}) {
    return _arming.cancel(
      stillOwned: stillOwned,
      stopVoice: _voice.stop,
      disarm: _disarm,
    );
  }
}

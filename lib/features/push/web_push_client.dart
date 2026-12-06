import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'web_push_service.dart';

/// One browser Push subscription the web adapter read or created.
class BrowserPushSubscription {
  const BrowserPushSubscription({
    required this.endpoint,
    required this.p256dh,
    required this.auth,
  });

  final String endpoint;
  final String? p256dh;
  final String? auth;
}

/// Browser Push API operations. The web adapter is the only production one.
abstract class BrowserPushPort {
  bool get notificationsGranted;

  /// The subscription already held by this browser's service worker, if any.
  Future<BrowserPushSubscription?> currentSubscription();

  /// Registers the service worker if needed and subscribes this browser.
  Future<BrowserPushSubscription?> subscribe(Uint8List applicationServerKey);
}

/// Registers, schedules, and removes Web Push for one browser.
///
/// Reuses a registration only for the account that stored this browser's
/// subscription. Sign-out clears the cache and deletes the stored endpoint
/// for the outgoing account.
class WebPushSubscriptionClient implements WebPushService {
  WebPushSubscriptionClient({required this._browser, http.Client? httpClient})
    : _http = httpClient ?? http.Client();

  final BrowserPushPort _browser;
  final http.Client _http;
  String? _subscribedAccountId;
  String? _storedEndpoint;

  /// Bumped by [removeSubscription] so an in-flight subscribe cannot mark this
  /// browser subscribed again after sign-out.
  int _registrationEpoch = 0;

  static const _json = {'Content-Type': 'application/json'};

  Uri _u(String endpoint, String path) =>
      Uri.parse('${endpoint.replaceAll(RegExp(r'/+$'), '')}$path');

  @override
  Future<void> scheduleRest({
    required String endpoint,
    required String accountId,
    required DateTime endsAt,
    required String title,
    required String body,
    bool Function()? stillOwned,
  }) async {
    try {
      if (stillOwned != null && !stillOwned()) return;
      await _ensureSubscribed(endpoint, accountId, stillOwned: stillOwned);
      if (_subscribedAccountId != accountId) return;
      if (stillOwned != null && !stillOwned()) return;
      await _http.post(
        _u(endpoint, '/push/schedule'),
        headers: _json,
        body: jsonEncode({
          'timestamp': endsAt.millisecondsSinceEpoch,
          'title': title,
          'body': body,
        }),
      );
    } catch (_) {
      /* best-effort; in-page timer / SW trigger still cover it */
    }
  }

  @override
  Future<void> cancel({required String endpoint}) async {
    try {
      await _http.post(_u(endpoint, '/push/cancel'));
    } catch (_) {}
  }

  @override
  Future<void> removeSubscription({required String endpoint}) async {
    _registrationEpoch++;
    _subscribedAccountId = null;
    final endpoints = <String>{};
    final remembered = _storedEndpoint;
    _storedEndpoint = null;
    if (remembered != null) endpoints.add(remembered);
    try {
      final current = await _browser.currentSubscription();
      if (current != null) endpoints.add(current.endpoint);
    } catch (_) {}
    for (final pushEndpoint in endpoints) {
      try {
        await _delete(endpoint, pushEndpoint);
      } catch (_) {}
    }
  }

  Future<void> _ensureSubscribed(
    String endpoint,
    String accountId, {
    bool Function()? stillOwned,
  }) async {
    final epoch = _registrationEpoch;
    bool isOwned() => stillOwned?.call() ?? true;
    bool current() => epoch == _registrationEpoch && isOwned();
    if (_subscribedAccountId == accountId || !isOwned()) return;
    _subscribedAccountId = null;
    if (!_browser.notificationsGranted) return;

    final keyResp = await _http.get(_u(endpoint, '/push/key'));
    if (!current() || keyResp.statusCode != 200) return;
    final decoded = jsonDecode(keyResp.body);
    if (decoded is! Map) return;
    final key = decoded['key'];
    final ticket = decoded['ticket'];
    // A ticket issued before removal is rejected. Missing one must not store.
    if (key is! String || ticket is! String || ticket.isEmpty) return;
    final appKey = _decodeBase64Url(key);

    final sub = await _browser.subscribe(appKey);
    if (!current() || sub == null) return;

    final p256dh = sub.p256dh;
    final auth = sub.auth;
    if (p256dh == null || auth == null) return;

    final resp = await _http.put(
      _u(endpoint, '/push/subscription'),
      headers: _json,
      body: jsonEncode({
        'endpoint': sub.endpoint,
        'keys': {'p256dh': p256dh, 'auth': auth},
        'ticket': ticket,
      }),
    );
    if (!current() || resp.statusCode != 200) return;
    _subscribedAccountId = accountId;
    _storedEndpoint = sub.endpoint;
  }

  Future<void> _delete(String endpoint, String pushEndpoint) async {
    final request = http.Request('DELETE', _u(endpoint, '/push/subscription'))
      ..headers.addAll(_json)
      ..body = jsonEncode({'endpoint': pushEndpoint});
    final streamed = await _http.send(request);
    await streamed.stream.drain<void>();
  }

  Uint8List _decodeBase64Url(String value) {
    final normalized = base64Url.normalize(value);
    return base64Url.decode(normalized);
  }
}

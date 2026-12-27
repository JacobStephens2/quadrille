library;

export 'web_push_service_stub.dart'
    if (dart.library.js_interop) 'web_push_service_web.dart';

/// Schedules a server-sent Web Push at the rest deadline so the alert fires
/// even when the browser tab is fully closed. Web-only; a no-op elsewhere.
///
/// Authenticates with the account session cookie (same-origin `/api`), so it
/// works once the user is signed in + verified.
abstract interface class WebPushService {
  /// Ensures a push subscription exists for [accountId], then schedules the
  /// rest-complete push. The session cookie authorizes both operations.
  ///
  /// [stillOwned] is checked before subscription work and immediately before
  /// submitting `/push/schedule`. When it returns false, scheduling is skipped
  /// so a retired or superseded command cannot publish a push under the wrong
  /// account or after dismissal. A submission already in flight is left in
  /// place. The submission sends [accountId], the account already in hand when
  /// that check passes, as `X-Quadrille-Expected-Account`. [cancel] posts
  /// immediately, with a later sequence, so the browser cannot attach a newer
  /// session cookie while it waits. The server ignores an older sequence if
  /// that schedule arrives afterwards.
  Future<void> scheduleRest({
    required String endpoint,
    required String accountId,
    required DateTime endsAt,
    required String title,
    required String body,
    bool Function()? stillOwned,
  });

  /// Cancels a pending scheduled push.
  Future<void> cancel({required String endpoint});

  /// Removes this browser's stored subscription for the signed-in account
  /// and clears local subscribed state so the next account registers it.
  /// Other devices of that account stay subscribed. [endpoint] is the account
  /// API base, same as [cancel].
  Future<void> removeSubscription({required String endpoint});
}

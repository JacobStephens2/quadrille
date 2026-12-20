/// A thin, platform-abstracted notification surface for "rest complete".
///
/// Mobile schedules OS-level notifications; web schedules browser alerts.
/// Unsupported platforms use a no-op adapter. Completion covers scheduling
/// or cancellation work, not delivery of the alert.
library;

export 'notification_service_stub.dart'
    if (dart.library.io) 'notification_service_mobile.dart'
    if (dart.library.js_interop) 'notification_service_web.dart';

abstract interface class NotificationService {
  /// Requests permission if needed; returns true when notifications are usable.
  Future<bool> ensurePermission();

  /// Schedules a one-shot notification to fire at [endsAt] (immediately if the
  /// deadline already passed). Replaces any previously scheduled one.
  ///
  /// [stillOwned] is the same check as [cancel] and Web Push scheduling. It is
  /// checked before this call takes the shared slot and again immediately
  /// before the alert is armed. When it returns false, the slot is left alone
  /// so a profile switch during this call cannot clear or replace the current
  /// profile's alert. An arm that loses ownership while the platform call is
  /// in flight is removed before this call returns, unless a newer command
  /// already owns the slot.
  Future<void> scheduleRestComplete({
    required DateTime endsAt,
    required String title,
    required String body,
    bool voiceCuesEnabled = false,
    bool Function()? stillOwned,
  });

  /// Cancels any pending scheduled notification.
  ///
  /// [stillOwned] is checked immediately before the platform cancel. When it
  /// returns false, the shared slot is left alone so a profile switch during
  /// this call cannot clear the current profile's alert.
  Future<void> cancel({bool Function()? stillOwned});
}

import 'dart:async';

/// Starts the in-page rest alert and returns the function that drops it.
typedef WebRestAlertTimer =
    void Function() Function(Duration delay, void Function() fire);

/// Arms one browser rest-complete alert.
///
/// An owned [schedule] or [cancel] supersedes an in-flight schedule so that
/// schedule does not arm after [stopVoice]. When [stillOwned] returns false,
/// the call leaves the shared slot alone and does not supersede in-flight work.
class WebRestAlertArming {
  WebRestAlertArming({WebRestAlertTimer? startTimer})
    : _startTimer = startTimer ?? _platformTimer;

  final WebRestAlertTimer _startTimer;
  int _epoch = 0;
  void Function()? _cancelTimer;

  static void Function() _platformTimer(Duration delay, void Function() fire) {
    final timer = Timer(delay, fire);
    return timer.cancel;
  }

  bool _current(int epoch, bool Function()? stillOwned) =>
      epoch == _epoch && (stillOwned == null || stillOwned());

  void _clearTimer() {
    final cancel = _cancelTimer;
    _cancelTimer = null;
    cancel?.call();
  }

  Future<void> schedule({
    required DateTime endsAt,
    required DateTime Function() now,
    required Future<void> Function() stopVoice,
    required void Function() disarm,
    required void Function() armServiceWorker,
    required void Function() showNow,
    bool Function()? stillOwned,
  }) async {
    if (stillOwned != null && !stillOwned()) return;
    final epoch = ++_epoch;
    _clearTimer();
    disarm();
    await stopVoice();
    if (!_current(epoch, stillOwned)) return;
    armServiceWorker();
    if (!_current(epoch, stillOwned)) return;
    final delay = endsAt.difference(now());
    if (delay <= Duration.zero) {
      showNow();
      return;
    }
    _cancelTimer = _startTimer(delay, () {
      _cancelTimer = null;
      if (!_current(epoch, stillOwned)) return;
      showNow();
    });
  }

  Future<void> cancel({
    required Future<void> Function() stopVoice,
    required void Function() disarm,
    bool Function()? stillOwned,
  }) async {
    if (stillOwned != null && !stillOwned()) return;
    ++_epoch;
    _clearTimer();
    disarm();
    await stopVoice();
  }
}

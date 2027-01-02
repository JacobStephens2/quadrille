import 'dart:async';

import 'package:drift/drift.dart' show SimpleSelectStatement, Value;
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/audio/rest_voice_player.dart';
import '../../core/database/database.dart';
import '../../core/domain/enums.dart';
import '../../core/notifications/notification_service.dart';
import '../../core/providers.dart';
import '../auth/auth_controller.dart';
import '../push/push_providers.dart';
import '../settings/data/settings_repository.dart';
import '../settings/settings_providers.dart';
import '../watch/watch_providers.dart';
import '../watch/watch_snapshot.dart';

part 'data/timer_persistence.dart';

/// Wall clock for timer transitions; deadlines are persisted at DB precision.
final restTimerNowProvider = Provider<DateTime Function()>(
  (ref) => DateTime.now,
);

final _timerPersistenceProvider = Provider<_TimerPersistence>((ref) {
  return _TimerPersistence(
    ref.watch(databaseProvider),
    ref.watch(restTimerNowProvider),
  );
});

final notificationServiceProvider = Provider<NotificationService>((ref) {
  return createNotificationService();
});

final restVoicePlayerProvider = Provider<RestVoicePlayer>((ref) {
  final player = RestVoicePlayer();
  ref.onDispose(() => unawaited(player.dispose()));
  return player;
});

/// The active rest timer row (or null). Drives the countdown banner.
final activeTimerProvider = StreamProvider<ActiveTimer?>((ref) {
  return ref.watch(_timerPersistenceProvider).watch();
});

/// Ticks a few times a second to redraw the countdown. autoDispose so it only
/// runs while something (the banner) is listening.
final timerTickProvider = StreamProvider.autoDispose<int>((ref) {
  return Stream.periodic(const Duration(milliseconds: 250), (i) => i);
});

/// Orders timer transitions and alert work in invocation order. A failed
/// command reports its error to its caller and releases the next command.
/// A profile switch drops commands that have not started and opens a new
/// queue, so one profile cannot change or delay the other's timer.
/// A Local profile wipe drops a Rest timer start that has not been saved,
/// and [cancelForWipe] cancels a published alert and clears the watch the
/// same way [skip] does. [suspendForProfileTransition] dismisses published
/// alerts immediately on sign-out or profile switch without waiting on pending
/// commands or deleting saved rows. Sign-out and a non-guest profile
/// transition also remove this browser's stored Web Push subscription while
/// the outgoing session still authorizes it. Commands that lose profile
/// ownership or active write generation exit without scheduling or projecting
/// alerts.
/// Completion covers adapter submission, not delivery to a device.
class RestTimerController {
  RestTimerController(this._ref);

  final Ref _ref;
  Future<void> _pending = Future<void>.value();
  _TimerPersistence? _queueStore;

  bool _owns(_TimerPersistence store) =>
      _ref.mounted && identical(store, _ref.read(_timerPersistenceProvider));

  Future<void> _enqueue(Future<void> Function(_TimerPersistence) command) {
    if (!_ref.mounted) return Future<void>.value();
    final store = _ref.read(_timerPersistenceProvider);
    if (!identical(store, _queueStore)) {
      _queueStore = store;
      _pending = Future<void>.value();
    }
    final result = _pending.then((_) async {
      if (!_owns(store)) return;
      await command(store);
    });
    // Recover only the queue tail; the caller still receives the original error.
    _pending = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<void> _enqueueOwned(
    Future<void> Function(_TimerPersistence store, Object generation) command,
  ) {
    if (!_ref.mounted) return Future<void>.value();
    final persistence = _ref.read(_timerPersistenceProvider);
    if (!persistence.acceptsRestTimerWrites) return Future<void>.value();
    final generation = persistence.generation;
    return _enqueue((store) async {
      if (!_canPublish(store, generation)) return;
      await command(store, generation);
    });
  }

  NotificationService get _notifications =>
      _ref.read(notificationServiceProvider);

  String _body(String? label) =>
      label == null ? 'Time for your next set.' : 'Next: $label';

  /// Starts a rest countdown and schedules the "rest complete" alerts.
  /// The generation is the one current when this start is invoked. A wipe
  /// that lands before the save drops the start instead of inserting it.
  /// A wipe that lands after the alert is scheduled cancels that alert and
  /// skips the watch update. A start invoked after that wipe has sealed this
  /// profile does not publish.
  Future<void> start({
    required Duration duration,
    String? sessionId,
    String? sessionExerciseId,
    String? label,
  }) => _enqueueOwned((store, generation) async {
    if (duration <= Duration.zero) return;
    await _notifications.ensurePermission();
    if (!_canPublish(store, generation)) return;
    final timer = await store.start(
      duration: duration,
      generation: generation,
      sessionId: sessionId,
      sessionExerciseId: sessionExerciseId,
      label: label,
    );
    if (timer == null || !_canPublish(store, generation)) return;
    final settings = await SettingsRepository(store._db).read();
    if (!_canPublish(store, generation)) return;
    if (settings.voiceCuesEnabled) {
      unawaited(_ref.read(restVoicePlayerProvider).play(RestVoiceCue.start));
    }
    await _project(timer, store, generation);
  });

  bool _canPublish(_TimerPersistence store, Object generation) =>
      _owns(store) &&
      store.acceptsRestTimerWrites &&
      identical(store.generation, generation);

  /// Schedules the rest-complete alert for this publication. When [generation]
  /// is no longer current afterwards, cancels that alert and does not publish
  /// the deadline to the watch.
  Future<void> _project(
    ActiveTimer timer,
    _TimerPersistence store,
    Object generation, {
    bool scheduleWebPush = true,
  }) async {
    if (!_canPublish(store, generation)) return;
    final scheduled = await _scheduleNotification(
      timer,
      store,
      generation: generation,
    );
    if (!_canPublish(store, generation)) {
      // Cancel only while this profile still owns the shared alert and its
      // scheduling ran. Another profile may own or schedule into the slot.
      if (scheduled && _owns(store)) {
        await _notifications.cancel(stillOwned: () => _owns(store));
      }
      return;
    }
    await _ref
        .read(watchServiceProvider)
        .updateSnapshot(
          WatchSnapshot(
            exerciseName: timer.label ?? 'Rest',
            restEndsAtMillis: timer.endsAt.millisecondsSinceEpoch,
          ),
        );
    if (!_canPublish(store, generation)) {
      if (_owns(store)) {
        await _notifications.cancel(stillOwned: () => _owns(store));
        if (_owns(store)) {
          await _ref.read(watchServiceProvider).clear();
        }
      }
      return;
    }
    if (scheduleWebPush) await _scheduleWebPush(timer, store, generation);
  }

  Future<bool> _scheduleNotification(
    ActiveTimer timer,
    _TimerPersistence store, {
    required Object generation,
  }) async {
    final settings = await SettingsRepository(store._db).read();
    if (!_canPublish(store, generation)) return false;
    await _notifications.scheduleRestComplete(
      endsAt: timer.endsAt,
      title: 'Rest complete',
      body: _body(timer.label),
      voiceCuesEnabled: settings.voiceCuesEnabled,
      stillOwned: () => _canPublish(store, generation),
    );
    return true;
  }

  /// Re-arms a saved future deadline without replaying its start or an old
  /// completion. Also applies preference changes to the already pending alert.
  Future<void> refreshVoiceCues() => _enqueueOwned((store, generation) async {
    await _notifications.cancel(stillOwned: () => _owns(store));
    if (!_canPublish(store, generation)) return;
    await _ref.read(restVoicePlayerProvider).stop();
    if (!_canPublish(store, generation)) return;
    final timer = await store.read();
    if (!_canPublish(store, generation)) return;
    if (timer != null &&
        timer.endsAt.isAfter(_ref.read(restTimerNowProvider)())) {
      final scheduled = await _scheduleNotification(
        timer,
        store,
        generation: generation,
      );
      if (scheduled && !_canPublish(store, generation) && _owns(store)) {
        await _notifications.cancel(stillOwned: () => _owns(store));
      }
    }
  });

  /// Extends (+) or shortens (−) the running timer and reschedules its alerts
  /// through the same publication as [start].
  Future<void> adjust(Duration delta) =>
      _enqueueOwned((store, generation) async {
        final timer = await store.adjust(delta: delta, generation: generation);
        if (timer == null || !_canPublish(store, generation)) return;
        await _project(timer, store, generation);
      });

  /// Renames a running timer whose next exercise was swapped or moved, and
  /// republishes its alerts. The deadline stays, and an elapsed one is not
  /// announced again.
  Future<void> retarget({
    required String sessionExerciseId,
    String? nextExerciseId,
    String? label,
  }) => _enqueueOwned((store, generation) async {
    final timer = await store.retarget(
      generation: generation,
      sessionExerciseId: sessionExerciseId,
      nextExerciseId: nextExerciseId,
      label: label,
    );
    if (timer == null ||
        !timer.endsAt.isAfter(_ref.read(restTimerNowProvider)()) ||
        !_canPublish(store, generation)) {
      return;
    }
    await _project(timer, store, generation);
  });

  /// Ends the timer early and cancels its alerts.
  Future<void> skip() => _enqueueOwned((store, generation) async {
    final cleared = await store.clear(generation: generation);
    if (!cleared || !_canPublish(store, generation)) return;
    await _dismissPublished(
      store,
      stillOwned: () => _canPublish(store, generation),
    );
  });

  /// Cancels the published Rest timer alert and clears the watch, the same
  /// way [skip] does, without deleting a row saved later on this queue.
  /// Guest wipe queues this before it retires the write generation. Once this
  /// command finishes it seals the profile, so a start or adjust queued
  /// behind it cannot publish the shared alert. The caller finishes this
  /// before leaving the profile.
  Future<void> cancelForWipe() => _enqueue((store) async {
    await _dismissPublished(store);
    store.sealRestTimer();
  });

  /// Retires the active Rest timer write generation for the current Local
  /// profile, holds new writes while [action] runs, and dismisses published
  /// alerts without deleting saved rows or waiting on pending queued
  /// commands. [stillCurrent] guards cleanup against a newer auth transition.
  /// When [retireOutgoingWebPush] is true, the outgoing session
  /// still authorizes this browser, so the scheduled Web Push is cancelled
  /// and this browser's stored subscription is removed. Session restore and
  /// refresh pass false and restore pending local alerts if adoption fails
  /// while the outgoing profile still owns the timer.
  Future<T> suspendForProfileTransition<T>({
    required bool retireOutgoingWebPush,
    required bool Function() stillCurrent,
    required Future<T> Function() action,
  }) async {
    if (!_ref.mounted) return action();
    final store = _ref.read(_timerPersistenceProvider);
    final release = store.holdRestTimerDuringTransition();
    final generation = store.generation;
    var completed = false;
    try {
      await _dismissPublished(
        store,
        cancelWebPush: retireOutgoingWebPush,
        removeSubscription: retireOutgoingWebPush,
        ignoreErrors: true,
        stillOwned: () => _owns(store) && stillCurrent(),
      );
      final result = await action();
      completed = true;
      return result;
    } finally {
      release();
      if (!completed && !retireOutgoingWebPush) {
        await _restoreLocalAlerts(store, generation);
      }
    }
  }

  Future<void> _restoreLocalAlerts(
    _TimerPersistence store,
    Object generation,
  ) async {
    if (!_canPublish(store, generation)) return;
    try {
      final timer = await store.read();
      if (timer != null &&
          _canPublish(store, generation) &&
          timer.endsAt.isAfter(_ref.read(restTimerNowProvider)())) {
        await _project(timer, store, generation, scheduleWebPush: false);
      }
    } catch (_) {
      // Preserve the adoption error if an alert adapter also fails.
    }
  }

  Future<void> _dismissPublished(
    _TimerPersistence store, {
    bool cancelWebPush = true,
    bool removeSubscription = false,
    bool ignoreErrors = false,
    bool Function()? stillOwned,
  }) async {
    bool owned() => stillOwned?.call() ?? _owns(store);
    Future<void> attempt(Future<void> Function() action) async {
      if (!ignoreErrors) {
        await action();
        return;
      }
      try {
        await action();
      } catch (_) {}
    }

    if (!owned()) return;
    await attempt(() => _ref.read(restVoicePlayerProvider).stop());
    if (!owned()) return;
    await attempt(() => _notifications.cancel(stillOwned: owned));
    if (!owned()) return;
    await attempt(() => _ref.read(watchServiceProvider).clear());
    if (!owned() || !cancelWebPush) return;
    await attempt(_cancelWebPush);
    if (!owned() || !removeSubscription) return;
    await attempt(_removeWebPushSubscription);
  }

  bool get _hasVerifiedSessionState =>
      _ref.mounted &&
      (_ref.read(authControllerProvider).value?.canSync ?? false);

  /// Schedules a server-sent push for the verified account that owns this
  /// Local profile. On web the session cookie authenticates the request.
  Future<void> _scheduleWebPush(
    ActiveTimer timer,
    _TimerPersistence store,
    Object generation,
  ) async {
    if (!_hasVerifiedSessionState) return;
    final context = _ref.read(authSyncContextProvider);
    if (context == null) return;

    bool stillOwned() =>
        _canPublish(store, generation) &&
        _ref.read(currentProfileProvider) == context.profileName &&
        identical(_ref.read(authSyncContextProvider), context);

    if (!stillOwned()) return;
    await _ref
        .read(webPushServiceProvider)
        .scheduleRest(
          endpoint: accountApiBaseUrl,
          accountId: context.accountId,
          endsAt: timer.endsAt,
          title: 'Rest complete',
          body: _body(timer.label),
          stillOwned: stillOwned,
        );
  }

  // Explicit account changes clear the validated context before retiring
  // alerts. The outgoing session still authorizes cleanup at that point.
  Future<void> _cancelWebPush() async {
    if (!_hasVerifiedSessionState) return;
    await _ref.read(webPushServiceProvider).cancel(endpoint: accountApiBaseUrl);
  }

  Future<void> _removeWebPushSubscription() async {
    if (!_hasVerifiedSessionState) return;
    await _ref
        .read(webPushServiceProvider)
        .removeSubscription(endpoint: accountApiBaseUrl);
  }
}

final restTimerControllerProvider = Provider<RestTimerController>((ref) {
  return RestTimerController(ref);
});

/// App-lifetime bindings, kept separate from one-off timer commands so those
/// callers do not need to retain reactive preference subscriptions.
final restVoiceCueUpdatesProvider = Provider<void>((ref) {
  void refresh() {
    unawaited(
      ref.read(restTimerControllerProvider).refreshVoiceCues().catchError((
        Object error,
      ) {
        debugPrint('Rest voice cue refresh failed: $error');
      }),
    );
  }

  ref.listen(settingsProvider, (previous, next) {
    if (previous?.value != null &&
        next.value != null &&
        previous!.value!.voiceCuesEnabled != next.value!.voiceCuesEnabled) {
      refresh();
    }
  });
  ref.listen(databaseProvider, (_, _) => refresh());
});

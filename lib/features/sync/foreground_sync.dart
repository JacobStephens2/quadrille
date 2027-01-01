import 'dart:async';

import 'package:drift/drift.dart' show TableUpdateQuery;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../auth/auth_controller.dart';
import '../settings/settings_providers.dart';
import 'sync_coordinator.dart';

/// Lives at the app root, independent of the current screen. Coalesce bursts
/// of local writes, and never accumulate a backlog of slow polling requests.
final foregroundSyncProvider = Provider<void>((ref) {
  final owner = ref.watch(authSyncContextProvider);
  final db = ref.watch(databaseProvider);
  final enabled = ref.watch(
    settingsProvider.select((s) => s.value?.autoSync == true),
  );
  final sync = ref.watch(syncCoordinatorProvider);
  Timer? debounce;
  Timer? periodic;
  StreamSubscription<void>? changes;
  bool active = false;
  bool running = false;
  bool queued = false;
  bool checkCloud = false;

  Future<void> run({bool poll = false, bool inspect = false}) async {
    if (!active || !ref.mounted) return;
    if (running) {
      queued |= inspect;
      checkCloud |= poll;
      return;
    }
    running = true;
    try {
      if (owner == null) {
        await ref.read(authControllerProvider.notifier).retryOfflineRestore();
      } else if (enabled) {
        await sync.foreground(poll: poll, inspect: inspect);
      }
    } finally {
      running = false;
      if (active && ref.mounted && (queued || checkCloud)) {
        final inspectAgain = queued;
        final pollAgain = checkCloud;
        queued = checkCloud = false;
        unawaited(run(inspect: inspectAgain, poll: pollAgain));
      }
    }
  }

  void stop() {
    active = false;
    debounce?.cancel();
    periodic?.cancel();
    changes?.cancel();
  }

  void start() {
    if (active || !ref.mounted) return;
    active = true;
    periodic = Timer.periodic(
      const Duration(seconds: 15),
      (_) => run(poll: true),
    );
    if (owner == null || !enabled) return;
    changes = db
        .tableUpdates(
          TableUpdateQuery.onAllTables([
            db.exercises,
            db.workoutTemplates,
            db.templateExercises,
            db.workoutSessions,
            db.sessionExercises,
            db.setEntries,
            db.equipmentBusyReports,
          ]),
        )
        .listen((_) {
          debounce?.cancel();
          debounce = Timer(
            const Duration(seconds: 2),
            () => run(inspect: true),
          );
        });
    unawaited(run(poll: true, inspect: true));
  }

  final lifecycle = AppLifecycleListener(
    onResume: start,
    onHide: stop,
    onPause: stop,
    onDetach: stop,
  );
  final state = WidgetsBinding.instance.lifecycleState;
  if (state == null ||
      state == AppLifecycleState.resumed ||
      state == AppLifecycleState.inactive) {
    start();
  }
  ref.onDispose(() {
    stop();
    lifecycle.dispose();
  });
});

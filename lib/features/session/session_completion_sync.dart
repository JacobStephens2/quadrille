import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../auth/auth_controller.dart';
import '../sharing/log_sharing_coordinator.dart';
import '../sync/sync_coordinator.dart';

/// Capture Account sync at acceptance. A later sign-in, even to the same
/// account, cannot inherit this upload. Auto-sync policy stays in Account sync,
/// and consent stays in Log sharing, which runs after the sync.
void Function()? captureWorkoutUpload(Ref ref, LocalProfileGeneration profile) {
  final context = ref.read(authSyncContextProvider);
  if (context == null || context.profileName != profile.profileName) {
    return null;
  }
  final sync = ref.read(syncCoordinatorProvider);
  final sharing = ref.read(logSharingCoordinatorProvider);
  return () {
    if (!ref.mounted || !profile.isCurrent) return;
    if (!identical(
      ref.read(authSyncContextProvider)?.generation,
      context.generation,
    )) {
      return;
    }
    unawaited(
      Future<void>.sync(sync.pushAfterFinish).catchError((Object _) {}),
    );
    unawaited(sharing.refreshAfterFinish());
  };
}

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../auth/auth_controller.dart';
import '../sync/sync_coordinator.dart';

/// Capture Account sync at acceptance. A later sign-in, even to the same
/// account, cannot inherit this upload. Auto-sync policy stays in Account sync.
void Function()? captureWorkoutUpload(Ref ref, LocalProfileGeneration profile) {
  final context = ref.read(authSyncContextProvider);
  if (context == null || context.profileName != profile.profileName) {
    return null;
  }
  final sync = ref.read(syncCoordinatorProvider);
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
  };
}

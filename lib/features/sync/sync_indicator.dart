import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/providers.dart';
import '../auth/auth_controller.dart';
import '../settings/settings_providers.dart';
import 'sync_journal.dart';

class SyncIndicator extends ConsumerWidget {
  const SyncIndicator({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(currentProfileProvider) == localProfileName) {
      return const SizedBox.shrink();
    }
    final point = ref.watch(checkpointProvider).asData?.value;
    final settings = ref.watch(settingsProvider).asData?.value;
    final owner = ref.watch(authSyncContextProvider);
    if (point == null || settings == null) return const SizedBox.shrink();
    final (icon, label) = switch (point) {
      _ when point.paused => (Icons.cloud_off, 'Sync paused after restore'),
      _ when point.conflicts != '[]' => (
        Icons.sync_problem,
        'Review conflicting edits in Settings',
      ),
      _ when owner == null || !settings.autoSync => (
        Icons.cloud_off,
        'Saved on device',
      ),
      _ when point.pending => (Icons.cloud_upload_outlined, 'Upload pending'),
      _ when point.snapshot == null => (
        Icons.cloud_outlined,
        'Waiting for sync',
      ),
      _ => (Icons.cloud_done_outlined, 'Saved to cloud'),
    };
    return IconButton(
      tooltip: label,
      icon: Icon(icon),
      onPressed: () => context.go('/settings'),
    );
  }
}

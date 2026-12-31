import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../log_sharing_coordinator.dart';

/// Settings row for Log sharing. Absent unless the server offers it or this
/// account is sharing, so that Stop always stays reachable.
class LogSharingTile extends ConsumerStatefulWidget {
  const LogSharingTile({super.key});

  @override
  ConsumerState<LogSharingTile> createState() => _LogSharingTileState();
}

class _LogSharingTileState extends ConsumerState<LogSharingTile> {
  @override
  void initState() {
    super.initState();
    // The launch check may have failed offline, which must not hide Stop.
    if (ref.read(logSharingStatusProvider) == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_ask()));
    }
  }

  Future<void> _ask() async {
    if (!mounted) return;
    try {
      await ref.read(logSharingCoordinatorProvider).status();
    } catch (_) {
      /* the row stays absent until Settings is opened again */
    }
  }

  @override
  Widget build(BuildContext context) {
    final status = ref.watch(logSharingStatusProvider);
    if (status == null || !(status.available || status.sharing)) {
      return const SizedBox.shrink();
    }
    return ListTile(
      title: const Text('Share my workout log'),
      subtitle: Text(
        status.sharing ? 'On' : 'Off. Optional, helps improve the coach',
      ),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => context.push('/share-log'),
    );
  }
}

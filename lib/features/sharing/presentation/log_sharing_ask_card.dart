import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../log_sharing_providers.dart';

/// Today's one question about Log sharing. Either answer ends it for good on
/// this device for this profile.
class LogSharingAskCard extends ConsumerWidget {
  const LogSharingAskCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(logSharingAskProvider)) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.fromLTRB(4, 16, 4, 4),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Help make the coach better?',
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 4),
            const Text(
              'You can choose to share your workout log. Nothing is sent '
              'unless you agree.',
            ),
            const SizedBox(height: 8),
            OverflowBar(
              alignment: MainAxisAlignment.end,
              overflowAlignment: OverflowBarAlignment.end,
              spacing: 8,
              children: [
                TextButton(
                  onPressed: () =>
                      ref.read(logSharingAskedProvider.notifier).markAsked(),
                  child: const Text('No thanks'),
                ),
                TextButton(
                  onPressed: () {
                    ref.read(logSharingAskedProvider.notifier).markAsked();
                    context.push('/share-log');
                  },
                  child: const Text('See what is shared'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

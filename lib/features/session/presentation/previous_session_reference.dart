import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../domain/session_grid.dart';

/// The same compact historical reference in the grid and the entry sheet.
class PreviousSessionReference extends StatelessWidget {
  const PreviousSessionReference({super.key, required this.row});

  final SessionGridRow row;

  @override
  Widget build(BuildContext context) {
    final previous = row.previous;
    if (previous == null) return const SizedBox.shrink();
    final summary = previous.summary;
    if (summary == null) return const SizedBox.shrink();
    final date = DateFormat.yMMMd().format(previous.workoutStartedAt.toLocal());
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 8),
        Text(
          '$summary · $date',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        if (row.isReadyToProgress)
          const Chip(
            avatar: Icon(Icons.trending_up, size: 16),
            label: Text('Ready to progress (+weight)'),
            visualDensity: VisualDensity.compact,
          ),
      ],
    );
  }
}

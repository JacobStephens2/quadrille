import 'dart:math' as math;

import 'package:flutter/material.dart';

/// How a duration is said: `about 22 min`, never zero.
int wholeMinutes(Duration duration) =>
    math.max(1, (duration.inSeconds / 60).round());

/// Asks for a number of minutes with quick choices and a stepper.
class MinutesChooser extends StatelessWidget {
  const MinutesChooser({
    super.key,
    required this.title,
    required this.minutes,
    required this.estimate,
    required this.quickChoices,
    required this.shortest,
    required this.noLimit,
    required this.onChanged,
  });

  static const _step = 5;
  static const _longest = 180;

  final String title;

  /// Null means no limit.
  final int? minutes;

  /// Where the stepper starts while there is no limit.
  final Duration? estimate;
  final List<int> quickChoices;
  final int shortest;
  final String noLimit;
  final ValueChanged<int?> onChanged;

  /// Moves to the neighbouring multiple of five.
  void _nudge(int direction) {
    final known = estimate;
    final from = minutes ?? (known == null ? 60 : wholeMinutes(known));
    final next = direction > 0
        ? (from ~/ _step + 1) * _step
        : ((from - 1) ~/ _step) * _step;
    onChanged(next.clamp(shortest, _longest));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(title, style: theme.textTheme.titleMedium),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final choice in quickChoices)
              ChoiceChip(
                label: Text('$choice min'),
                selected: minutes == choice,
                onSelected: (_) => onChanged(choice),
              ),
            ChoiceChip(
              label: Text(noLimit),
              selected: minutes == null,
              onSelected: (_) => onChanged(null),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Row(
          children: [
            IconButton(
              tooltip: '5 minutes less',
              icon: const Icon(Icons.remove),
              onPressed: minutes == shortest ? null : () => _nudge(-1),
            ),
            Expanded(
              child: Text(
                minutes == null ? 'As long as it takes' : '$minutes min',
                textAlign: TextAlign.center,
                style: theme.textTheme.titleSmall,
              ),
            ),
            IconButton(
              tooltip: '5 minutes more',
              icon: const Icon(Icons.add),
              onPressed: minutes == _longest ? null : () => _nudge(1),
            ),
          ],
        ),
      ],
    );
  }
}

/// One exercise of a plan, read out as a whole.
class PlanRow extends StatelessWidget {
  const PlanRow({
    super.key,
    required this.label,
    required this.paired,
    required this.name,
    this.detail,
    this.reason,
    this.leftOut = false,
  });

  final String label;
  final bool paired;
  final String name;
  final String? detail;
  final String? reason;
  final bool leftOut;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CircleAvatar(
              radius: 16,
              backgroundColor: paired
                  ? scheme.primaryContainer
                  : scheme.surfaceContainerHighest,
              child: Text(label, style: theme.textTheme.labelMedium),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    style: theme.textTheme.bodyLarge?.copyWith(
                      color: leftOut ? scheme.onSurfaceVariant : null,
                    ),
                  ),
                  if (detail != null)
                    Text(detail!, style: theme.textTheme.bodySmall),
                  if (reason != null)
                    Text(
                      reason!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: leftOut
                            ? scheme.onSurfaceVariant
                            : scheme.primary,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

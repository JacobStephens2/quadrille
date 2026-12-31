import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../shared/presentation/presentation_opening.dart';
import '../coach_providers.dart';
import '../data/coach_repository.dart';
import '../exercise_adjusting.dart';

/// Shown on an unstarted exercise after its equipment was reported busy.
class BusyExerciseOffer extends StatelessWidget {
  const BusyExerciseOffer({
    super.key,
    required this.onSwap,
    required this.onLater,
    required this.onDismiss,
  });

  final VoidCallback onSwap;

  /// Null when nothing unfinished follows the exercise.
  final VoidCallback? onLater;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.fromLTRB(12, 4, 4, 8),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  "Don't want to wait?",
                  style: theme.textTheme.bodyMedium,
                ),
              ),
              IconButton(
                tooltip: 'Keep waiting',
                icon: const Icon(Icons.close, size: 18),
                onPressed: onDismiss,
              ),
            ],
          ),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              FilledButton.tonalIcon(
                onPressed: onSwap,
                icon: const Icon(Icons.swap_horiz),
                label: const Text('Swap'),
              ),
              if (onLater != null)
                OutlinedButton.icon(
                  onPressed: onLater,
                  icon: const Icon(Icons.low_priority),
                  label: const Text('Do it later'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Lets the lifter replace one fixed exercise for this workout. Completes with
/// true once the swap is saved and shown.
Future<bool> showExerciseSwap(
  BuildContext context, {
  required ExerciseAdjustingOpening opening,
  required String exerciseName,
}) async {
  final presentation = PresentationOpening.capture(context);
  try {
    return await showModalBottomSheet<bool>(
          context: context,
          isScrollControlled: true,
          showDragHandle: true,
          useSafeArea: true,
          builder: (context) => _SwapSheet(
            opening: opening,
            exerciseName: exerciseName,
            presentation: presentation.bindModal(context),
          ),
        ) ??
        false;
  } finally {
    opening.release();
  }
}

class _SwapSheet extends ConsumerStatefulWidget {
  const _SwapSheet({
    required this.opening,
    required this.exerciseName,
    required this.presentation,
  });

  final ExerciseAdjustingOpening opening;
  final String exerciseName;
  final PresentationOpening presentation;

  @override
  ConsumerState<_SwapSheet> createState() => _SwapSheetState();
}

class _SwapSheetState extends ConsumerState<_SwapSheet> {
  late final _completion = widget.presentation
      .createCompletion<ExerciseAdjustingState>();
  late final _changes = Listenable.merge([widget.opening, _completion]);

  @override
  void dispose() {
    _completion.dispose();
    widget.opening.release();
    super.dispose();
  }

  Future<void> _swap(SwapOption option) async {
    if (!widget.opening.canSubmit) return;
    await _completion.run(() => widget.opening.swap(option), (result) {
      if (result == ExerciseAdjustingState.succeeded &&
          widget.opening.isCurrent) {
        Navigator.of(context).pop(true);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final options = ref.watch(
      swapOptionsProvider(widget.opening.sessionExerciseId),
    );
    return ListenableBuilder(
      listenable: _changes,
      builder: (context, _) {
        final state = widget.opening.state;
        final error = switch (state) {
          ExerciseAdjustingState.failed when _completion.canShowResult =>
            'Could not swap this exercise. Please try again.',
          ExerciseAdjustingState.unavailable when _completion.canShowResult =>
            'This exercise has already been started.',
          ExerciseAdjustingState.superseded =>
            'Your local profile changed. Close this and reopen it.',
          _ => null,
        };
        return ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.only(bottom: 16),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(
                    header: true,
                    child: Text(
                      'Swap ${widget.exerciseName}',
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                  Text(
                    'Only for this workout. Your template stays the same.',
                    style: theme.textTheme.bodySmall,
                  ),
                  if (error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        error,
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    ),
                ],
              ),
            ),
            if (state != ExerciseAdjustingState.superseded)
              ...options.when(
                loading: () => const [LinearProgressIndicator()],
                error: (_, _) => const [
                  ListTile(title: Text('Could not load your exercises.')),
                ],
                data: (choices) => [
                  if (choices.options.isEmpty)
                    ListTile(
                      title: Text(
                        choices.category == null
                            ? 'There is no other exercise in your catalog.'
                            : 'There is no other '
                                  '${choices.category!.label} exercise in '
                                  'your catalog.',
                      ),
                    ),
                  for (final option in choices.options)
                    ListTile(
                      title: Text(option.name),
                      subtitle: Text(
                        option.lastDone == null
                            ? 'Not logged yet'
                            : 'Last done '
                                  '${DateFormat.yMMMd().format(option.lastDone!.toLocal())}',
                      ),
                      onTap: widget.opening.canSubmit
                          ? () => _swap(option)
                          : null,
                    ),
                ],
              ),
          ],
        );
      },
    );
  }
}

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../shared/presentation/presentation_opening.dart';
import '../../session/session_providers.dart';
import '../../session/session_time_limit.dart';
import '../../timer/timer_providers.dart';
import '../domain/workout_plan.dart';
import '../workout_refitting.dart';
import 'plan_parts.dart';

/// Asks how much longer the lifter has, previews what stays, and takes the rest
/// out of this workout. Completes with what was done, or null.
Future<WorkoutRefit?> showFitWhatsLeft(
  BuildContext context, {
  required WorkoutRefitOpening opening,
}) async {
  final presentation = PresentationOpening.capture(context);
  try {
    return await showModalBottomSheet<WorkoutRefit>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (context) => _FitSheet(
        opening: opening,
        presentation: presentation.bindModal(context),
      ),
    );
  } finally {
    opening.release();
  }
}

class _FitSheet extends ConsumerStatefulWidget {
  const _FitSheet({required this.opening, required this.presentation});

  final WorkoutRefitOpening opening;
  final PresentationOpening presentation;

  @override
  ConsumerState<_FitSheet> createState() => _FitSheetState();
}

class _FitSheetState extends ConsumerState<_FitSheet> {
  static const _shortest = 5;

  late final _completion = widget.presentation
      .createCompletion<WorkoutRefitState>();
  late final _changes = Listenable.merge([widget.opening, _completion]);

  /// Null means as long as it takes.
  late int? _minutes = _minutesLeft();

  String get _sessionId => widget.opening.sessionId;

  Duration? get _elapsed {
    final startedAt = ref
        .read(sessionProvider(_sessionId))
        .loadedValue
        ?.startedAt;
    return startedAt == null
        ? null
        : ref.read(restTimerNowProvider)().difference(startedAt);
  }

  int? _minutesLeft() {
    final limit = ref.read(sessionTimeLimitsProvider)[_sessionId]?.limit;
    final elapsed = _elapsed;
    if (limit == null || elapsed == null) return null;
    return math.max(_shortest, (limit - elapsed).inMinutes);
  }

  @override
  void dispose() {
    _completion.dispose();
    widget.opening.release();
    super.dispose();
  }

  Future<void> _confirm(Set<String> setIds, int minutes) async {
    if (!widget.opening.canSubmit) return;
    final limit = (_elapsed ?? Duration.zero) + Duration(minutes: minutes);
    if (setIds.isEmpty) {
      // Everything fits, but the lifter has said how long there is.
      ref.read(sessionTimeLimitsProvider.notifier).set(_sessionId, limit);
      Navigator.of(context).pop();
      return;
    }
    await _completion.run(() => widget.opening.apply(setIds, limit: limit), (
      result,
    ) {
      if (result == WorkoutRefitState.succeeded && widget.opening.isCurrent) {
        Navigator.of(context).pop(widget.opening.applied);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final work = ref.watch(workLeftProvider(_sessionId));
    final left = work.hasError ? null : work.value;
    final minutes = _minutes;
    final plan = left?.fit(minutes == null ? null : Duration(minutes: minutes));
    final going = plan == null ? const <String>{} : left!.setsToRemove(plan);
    return ListenableBuilder(
      listenable: _changes,
      builder: (context, _) {
        final state = widget.opening.state;
        final error = switch (state) {
          WorkoutRefitState.failed when _completion.canShowResult =>
            'Could not change this workout. Please try again.',
          WorkoutRefitState.unavailable when _completion.canShowResult =>
            'Nothing was changed, because this workout has moved on. Close '
                'this and look again.',
          WorkoutRefitState.superseded =>
            'Your local profile changed. Close this and reopen it.',
          _ => null,
        };
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    MinutesChooser(
                      title: 'How much longer have you got?',
                      minutes: minutes,
                      estimate: plan?.estimate,
                      quickChoices: const [10, 20, 30],
                      shortest: _shortest,
                      noLimit: 'No limit',
                      onChanged: (minutes) =>
                          setState(() => _minutes = minutes),
                    ),
                    const Divider(height: 24),
                    if (error != null)
                      Semantics(
                        liveRegion: true,
                        child: Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Text(
                            error,
                            style: TextStyle(color: theme.colorScheme.error),
                          ),
                        ),
                      ),
                    if (state != WorkoutRefitState.superseded)
                      if (work.hasError)
                        const Text('Could not work out what is left.')
                      else if (plan == null)
                        const LinearProgressIndicator()
                      else
                        _FitPreview(plan: plan, minutes: minutes),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: FilledButton.icon(
                onPressed: plan == null || !widget.opening.canSubmit
                    ? null
                    : minutes == null
                    ? () => Navigator.of(context).pop()
                    : () => _confirm(going, minutes),
                icon: Icon(going.isEmpty ? Icons.check : Icons.content_cut),
                label: Text(
                  going.isEmpty ? 'Keep everything' : 'Fit to $minutes min',
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

String _sets(int count) => '$count ${count == 1 ? 'set' : 'sets'}';

class _FitPreview extends StatelessWidget {
  const _FitPreview({required this.plan, required this.minutes});

  final WorkoutPlan plan;
  final int? minutes;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (plan.included.isEmpty) {
      return const Text('Every set is done or skipped.');
    }
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final available = minutes;
    final stopped = [
      for (final e in plan.leftOut)
        if (e.source.setsDone > 0) e.source,
    ];
    final leftOut = [
      for (final e in plan.leftOut)
        if (e.source.setsDone == 0) e.source,
    ];
    final shortened = [
      for (final e in plan.included)
        if (e.sets < e.source.sets) e,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          liveRegion: true,
          child: Text(
            "What's left · about ${wholeMinutes(plan.estimate)} min",
            style: theme.textTheme.titleSmall,
          ),
        ),
        if (available != null && plan.estimate > Duration(minutes: available))
          Text('This needs a little longer.', style: muted),
        const SizedBox(height: 4),
        for (final e in plan.included)
          if (e.sets == e.source.sets)
            PlanRow(
              label: e.source.orderLabel,
              paired: e.supersetGroup != null,
              name: e.source.name,
              detail: '${_sets(e.sets)} to go',
            ),
        if (shortened.isNotEmpty || stopped.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text('Shortened', style: theme.textTheme.titleSmall),
          const SizedBox(height: 4),
          for (final e in shortened)
            PlanRow(
              label: e.source.orderLabel,
              paired: e.supersetGroup != null,
              name: e.source.name,
              reason: '${_sets(e.sets)} to go instead of ${e.source.sets}',
            ),
          for (final e in stopped)
            PlanRow(
              label: e.orderLabel,
              paired: e.supersetGroup != null,
              name: e.name,
              reason:
                  'Stop after the ${_sets(e.setsDone)} you have done, '
                  '${e.sets} fewer',
            ),
        ],
        if (leftOut.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text('Left out today', style: theme.textTheme.titleSmall),
          Text('Your template keeps them.', style: muted),
          const SizedBox(height: 4),
          for (final e in leftOut)
            PlanRow(
              label: e.orderLabel,
              paired: false,
              name: e.name,
              leftOut: true,
            ),
        ],
      ],
    );
  }
}

/// One quiet line above the workout: that it will run over, or that it was
/// fitted and can be put back. Takes no room otherwise.
class FitStrip extends ConsumerWidget {
  const FitStrip({
    super.key,
    required this.sessionId,
    required this.onFit,
    required this.onUndo,
    required this.onKeep,
  });

  final String sessionId;
  final VoidCallback onFit;

  /// Null when nothing was fitted.
  final VoidCallback? onUndo;

  /// Closes the undo.
  final VoidCallback onKeep;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(runningOverProvider(sessionId))) {
      final limit = ref.watch(
        sessionTimeLimitsProvider.select((limits) => limits[sessionId]?.limit),
      );
      return _Strip(
        text:
            'At this pace you will run past your '
            '${limit?.inMinutes ?? 0} minutes.',
        action: "Fit what's left",
        onAction: onFit,
        closeTooltip: 'Not now',
        onClose: () =>
            ref.read(sessionTimeLimitsProvider.notifier).silence(sessionId),
      );
    }
    if (onUndo case final undo?) {
      return _Strip(
        text: 'Shortened to fit your time.',
        action: 'Undo',
        onAction: undo,
        closeTooltip: 'Close',
        onClose: onKeep,
      );
    }
    return const SizedBox.shrink();
  }
}

class _Strip extends StatelessWidget {
  const _Strip({
    required this.text,
    required this.action,
    required this.onAction,
    required this.closeTooltip,
    required this.onClose,
  });

  final String text;
  final String action;
  final VoidCallback onAction;
  final String closeTooltip;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
        child: Row(
          children: [
            Expanded(
              child: Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                children: [
                  Semantics(
                    liveRegion: true,
                    child: Text(text, style: theme.textTheme.bodyMedium),
                  ),
                  TextButton(onPressed: onAction, child: Text(action)),
                ],
              ),
            ),
            IconButton(
              tooltip: closeTooltip,
              icon: const Icon(Icons.close, size: 18),
              onPressed: onClose,
            ),
          ],
        ),
      ),
    );
  }
}

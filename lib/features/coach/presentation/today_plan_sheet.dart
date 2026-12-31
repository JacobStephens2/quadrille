import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../shared/presentation/presentation_opening.dart';
import '../../session/domain/session_plan.dart';
import '../../session/presentation/start_workout.dart';
import '../../session/session_starting.dart';
import '../coach_providers.dart';
import '../domain/today_plan.dart';
import '../domain/workout_plan.dart';

/// Opens [showTodayPlan]; the plain start control beside it stays one tap.
class PlanWorkoutButton extends StatelessWidget {
  const PlanWorkoutButton({
    super.key,
    required this.starting,
    required this.onPlan,
  });

  final SessionStartingHandle starting;
  final ValueChanged<SessionStartingHandle> onPlan;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: 'Fit to your time',
    icon: const Icon(Icons.more_time),
    onPressed: starting.isPending || !starting.isCurrent
        ? null
        : () => onPlan(starting),
  );
}

/// Asks how long the lifter has, previews the plan and starts it. Uses the
/// invoking screen's context, like [startWorkout].
Future<void> showTodayPlan(
  BuildContext context,
  SessionStartingHandle starting,
) async {
  final opening = PresentationOpening.capture(context);
  if (!opening.isCurrent || !starting.isCurrent) return;
  final choice = await showModalBottomSheet<({List<SessionPlanEntry>? plan})>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    builder: (_) => _TodayPlanSheet(starting: starting),
  );
  if (choice == null ||
      !context.mounted ||
      !starting.isCurrent ||
      !opening.isCurrent) {
    return;
  }
  await startWorkout(context, starting, plan: choice.plan);
}

class _TodayPlanSheet extends ConsumerStatefulWidget {
  const _TodayPlanSheet({required this.starting});

  final SessionStartingHandle starting;

  @override
  ConsumerState<_TodayPlanSheet> createState() => _TodayPlanSheetState();
}

class _TodayPlanSheetState extends ConsumerState<_TodayPlanSheet> {
  static const _quickChoices = [30, 45, 60];
  static const _step = 5;
  static const _shortest = 10;
  static const _longest = 180;

  /// Null means the full workout.
  int? _minutes;

  void _choose(int? minutes) => setState(() => _minutes = minutes);

  /// Moves to the neighbouring multiple of five.
  void _nudge(int direction, WorkoutPlan? plan) {
    final from = _minutes ?? (plan == null ? 60 : _wholeMinutes(plan.estimate));
    final next = direction > 0
        ? (from ~/ _step + 1) * _step
        : ((from - 1) ~/ _step) * _step;
    _choose(next.clamp(_shortest, _longest));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final templateId = widget.starting.templateId;
    final current =
        identical(
          ref.watch(sessionStartingProvider(templateId)),
          widget.starting,
        ) &&
        widget.starting.isCurrent;
    final inputs = ref.watch(workoutPlanInputsProvider(templateId));
    final loaded = inputs.isLoading || inputs.hasError ? null : inputs.value;
    final minutes = _minutes;
    final plan = loaded == null
        ? null
        : planWorkout(
            loaded.exercises,
            available: minutes == null ? null : Duration(minutes: minutes),
            pace: loaded.pace,
          );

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
                Semantics(
                  header: true,
                  child: Text(
                    'How long have you got?',
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final choice in _quickChoices)
                      ChoiceChip(
                        label: Text('$choice min'),
                        selected: minutes == choice,
                        onSelected: (_) => _choose(choice),
                      ),
                    ChoiceChip(
                      label: const Text('Full workout'),
                      selected: minutes == null,
                      onSelected: (_) => _choose(null),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    IconButton(
                      tooltip: '5 minutes less',
                      icon: const Icon(Icons.remove),
                      onPressed: minutes == _shortest
                          ? null
                          : () => _nudge(-1, plan),
                    ),
                    Expanded(
                      child: Text(
                        minutes == null
                            ? 'As long as it takes'
                            : '$minutes min',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.titleSmall,
                      ),
                    ),
                    IconButton(
                      tooltip: '5 minutes more',
                      icon: const Icon(Icons.add),
                      onPressed: minutes == _longest
                          ? null
                          : () => _nudge(1, plan),
                    ),
                  ],
                ),
                const Divider(height: 24),
                if (!current)
                  const Text(
                    'Your local profile changed. Close this and reopen it.',
                  )
                else if (inputs.hasError)
                  const Text(
                    'Could not work out a plan. You can still start the full '
                    'workout.',
                  )
                else if (plan == null)
                  const LinearProgressIndicator()
                else
                  _PlanPreview(plan: plan, minutes: minutes),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          child: FilledButton.icon(
            onPressed: !current || (minutes != null && plan == null)
                ? null
                : () => Navigator.of(context).pop((
                    plan: minutes == null || !changesTemplate(plan!)
                        ? null
                        : sessionPlanEntries(plan),
                  )),
            icon: const Icon(Icons.play_arrow),
            label: Text(minutes == null ? 'Start full workout' : 'Start'),
          ),
        ),
      ],
    );
  }
}

int _wholeMinutes(Duration duration) =>
    math.max(1, (duration.inSeconds / 60).round());

class _PlanPreview extends StatelessWidget {
  const _PlanPreview({required this.plan, required this.minutes});

  final WorkoutPlan plan;
  final int? minutes;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (plan.included.isEmpty) {
      return const Text('This template has no exercises.');
    }
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final labels = planLabels(plan);
    final available = minutes;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          liveRegion: true,
          child: Text(
            "Today's plan · about ${_wholeMinutes(plan.estimate)} min",
            style: theme.textTheme.titleSmall,
          ),
        ),
        if (available != null && plan.estimate > Duration(minutes: available))
          Text('The shortest plan needs a little longer.', style: muted),
        const SizedBox(height: 4),
        for (final (index, exercise) in plan.included.indexed)
          _PlanRow(
            label: labels[index],
            paired: exercise.supersetGroup != null,
            name: exercise.source.name,
            detail: '${exercise.sets} ${exercise.sets == 1 ? 'set' : 'sets'}',
            reason: planReasonText(exercise, plan),
          ),
        if (plan.leftOut.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text('Left out today', style: theme.textTheme.titleSmall),
          Text('Your template keeps them.', style: muted),
          const SizedBox(height: 4),
          for (final exercise in plan.leftOut)
            _PlanRow(
              label: exercise.source.orderLabel,
              paired: false,
              name: exercise.source.name,
              reason: planReasonText(exercise, plan),
              leftOut: true,
            ),
        ],
      ],
    );
  }
}

class _PlanRow extends StatelessWidget {
  const _PlanRow({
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

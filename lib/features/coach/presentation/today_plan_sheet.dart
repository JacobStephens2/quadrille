import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../shared/presentation/presentation_opening.dart';
import '../../session/domain/session_plan.dart';
import '../../session/presentation/start_workout.dart';
import '../../session/session_starting.dart';
import '../coach_providers.dart';
import '../domain/today_plan.dart';
import '../domain/workout_plan.dart';
import 'plan_parts.dart';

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
  final choice =
      await showModalBottomSheet<
        ({List<SessionPlanEntry>? plan, Duration? limit})
      >(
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
  await startWorkout(context, starting, plan: choice.plan, limit: choice.limit);
}

class _TodayPlanSheet extends ConsumerStatefulWidget {
  const _TodayPlanSheet({required this.starting});

  final SessionStartingHandle starting;

  @override
  ConsumerState<_TodayPlanSheet> createState() => _TodayPlanSheetState();
}

class _TodayPlanSheetState extends ConsumerState<_TodayPlanSheet> {
  /// Null means the full workout.
  int? _minutes;

  @override
  Widget build(BuildContext context) {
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
                MinutesChooser(
                  title: 'How long have you got?',
                  minutes: minutes,
                  estimate: plan?.estimate,
                  quickChoices: const [30, 45, 60],
                  shortest: 10,
                  noLimit: 'Full workout',
                  onChanged: (minutes) => setState(() => _minutes = minutes),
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
                    limit: minutes == null ? null : Duration(minutes: minutes),
                  )),
            icon: const Icon(Icons.play_arrow),
            label: Text(minutes == null ? 'Start full workout' : 'Start'),
          ),
        ),
      ],
    );
  }
}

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
            "Today's plan · about ${wholeMinutes(plan.estimate)} min",
            style: theme.textTheme.titleSmall,
          ),
        ),
        if (available != null && plan.estimate > Duration(minutes: available))
          Text('The shortest plan needs a little longer.', style: muted),
        const SizedBox(height: 4),
        for (final (index, exercise) in plan.included.indexed)
          PlanRow(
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
            PlanRow(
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

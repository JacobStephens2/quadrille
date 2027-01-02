import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/theme.dart';
import '../../../core/database/database.dart';
import '../../coach/presentation/today_plan_sheet.dart';
import '../../session/presentation/session_elapsed.dart';
import '../../session/presentation/session_notes.dart';
import '../../session/presentation/start_workout.dart';
import '../../session/session_providers.dart';
import '../../session/session_starting.dart';
import '../../sharing/presentation/log_sharing_ask_card.dart';
import '../../sync/sync_indicator.dart';
import '../../templates/template_providers.dart';

/// The launch screen — "today's sheet". Resume an active workout, or start one
/// from a template.
class TodayScreen extends ConsumerWidget {
  const TodayScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final active = ref.watch(activeSessionProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Quadrille'),
        actions: const [SyncIndicator()],
      ),
      body: GridPaperBackground(
        child: active.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) => Center(child: Text('Error: $e')),
          data: (session) => session != null
              ? _ResumeView(session: session)
              : _StartView(
                  onStart: (starting) => startWorkout(context, starting),
                  onPlan: (starting) => showTodayPlan(context, starting),
                ),
        ),
      ),
    );
  }
}

class _ResumeView extends ConsumerWidget {
  const _ResumeView({required this.session});

  final WorkoutSession session;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final grid = ref.watch(sessionGridProvider(session.id));
    final progress = grid.maybeWhen(
      data: (rows) {
        final done = rows.fold(0, (n, r) => n + r.completedCount);
        final total = rows.fold(0, (n, r) => n + r.totalCount);
        return '$done of $total sets logged';
      },
      orElse: () => null,
    );

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('Workout in progress', style: theme.textTheme.labelLarge),
                const SizedBox(height: 8),
                Text(session.name, style: theme.textTheme.headlineSmall),
                if (progress != null) ...[
                  const SizedBox(height: 4),
                  Text(progress, style: theme.textTheme.bodyMedium),
                ],
                const SizedBox(height: 4),
                SessionElapsed(startedAt: session.startedAt),
                const SizedBox(height: 20),
                FilledButton.icon(
                  onPressed: () => context.go('/session/${session.id}'),
                  icon: const Icon(Icons.play_arrow),
                  label: const Text('Resume'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _StartView extends ConsumerWidget {
  const _StartView({required this.onStart, required this.onPlan});

  final ValueChanged<SessionStartingHandle> onStart;
  final ValueChanged<SessionStartingHandle> onPlan;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final templates = ref.watch(templatesProvider);
    final lastCompleted = ref.watch(lastCompletedSessionProvider).loadedValue;

    return templates.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Center(child: Text('Error: $e')),
      data: (list) => CustomScrollView(
        slivers: [
          if (list.isNotEmpty || lastCompleted != null)
            SliverPadding(
              padding: const EdgeInsets.all(12),
              sliver: SliverList.list(
                children: [
                  if (list.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
                      child: Text(
                        'Start a workout',
                        style: theme.textTheme.titleMedium,
                      ),
                    ),
                  if (lastCompleted != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 4, 8, 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Last completed workout',
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          Text(
                            lastCompleted.name,
                            style: theme.textTheme.titleSmall,
                          ),
                        ],
                      ),
                    ),
                  if (list.isNotEmpty)
                    const Align(
                      alignment: Alignment.centerLeft,
                      child: LogWorkoutButton(),
                    ),
                  for (final t in list)
                    _StartTemplateCard(
                      key: ValueKey(t.id),
                      template: t,
                      onStart: onStart,
                      onPlan: onPlan,
                    ),
                  // Last, so its late arrival never moves a workout card.
                  const LogSharingAskCard(),
                ],
              ),
            ),
          if (list.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.grid_on,
                        size: 56,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'Start by building a template',
                        style: theme.textTheme.titleMedium,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Create a workout sheet on the Templates tab, then start it here.',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 20),
                      const LogWorkoutButton(),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _StartTemplateCard extends ConsumerWidget {
  const _StartTemplateCard({
    super.key,
    required this.template,
    required this.onStart,
    required this.onPlan,
  });

  final WorkoutTemplate template;
  final ValueChanged<SessionStartingHandle> onStart;
  final ValueChanged<SessionStartingHandle> onPlan;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final starting = ref.watch(sessionStartingProvider(template.id));
    return ListenableBuilder(
      listenable: starting,
      builder: (context, _) => Card(
        child: ListTile(
          leading: starting.isPending
              ? const SizedBox.square(
                  dimension: 24,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.play_circle_outline),
          title: Text(template.name),
          subtitle: starting.isPending
              ? const Text('Starting…')
              : template.dayLabel == null
                  ? null
                  : Text(template.dayLabel!),
          trailing: PlanWorkoutButton(starting: starting, onPlan: onPlan),
          onTap: starting.isPending || !starting.isCurrent
              ? null
              : () => onStart(starting),
        ),
      ),
    );
  }
}

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/domain/enums.dart';
import '../../../shared/presentation/presentation_opening.dart';
import '../../coach/coach_providers.dart';
import '../../coach/exercise_adjusting.dart';
import '../../coach/presentation/busy_exercise_offer.dart';
import '../../coach/presentation/fit_whats_left.dart';
import '../../coach/workout_refitting.dart';
import '../../sync/sync_indicator.dart';
import '../../timer/presentation/rest_timer_banner.dart';
import '../../timer/timer_providers.dart';
import '../domain/session_grid.dart';
import '../session_ending.dart';
import '../session_providers.dart';
import 'session_elapsed.dart';
import 'session_exercise_card.dart';
import 'session_notes.dart';
import 'set_entry_sheet.dart';

/// The live "fill in the grid" workout screen.
class ActiveSessionScreen extends ConsumerStatefulWidget {
  const ActiveSessionScreen({super.key, required this.sessionId});

  final String sessionId;

  @override
  ConsumerState<ActiveSessionScreen> createState() =>
      _ActiveSessionScreenState();
}

class _ActiveSessionScreenState extends ConsumerState<ActiveSessionScreen> {
  SessionEndingHandle? _pendingEnding;

  /// Session exercises reported busy here and not dealt with yet.
  final _busy = <String>{};

  /// The latest refit, while it can still be undone from here.
  ({WorkoutRefitting refitting, WorkoutRefit refit})? _fitted;

  String get sessionId => widget.sessionId;

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(sessionProvider(sessionId)).loadedValue;
    // A foreground pull can finish or discard the workout on this screen.
    final ended =
        session != null &&
        (session.deletedAt != null || session.status != SessionStatus.active);
    final grid = ref.watch(sessionGridProvider(sessionId));
    final next = ref.watch(sessionRecommendationProvider(sessionId));
    final skipped = ref.watch(sessionSkippedCountProvider(sessionId));
    final status = switch (skipped) {
      null => null,
      0 => 'All sets logged',
      _ => 'No sets remaining · $skipped skipped',
    };
    final showingRestTimer = ref.watch(
      activeTimerProvider.select((timer) => timer.value != null),
    );
    // Keep every exercise's history loaded, so any set opens with its choices.
    if (session != null) {
      ref.watch(lifterHabitsProvider(sessionId));
      for (final row in grid.value ?? const <SessionGridRow>[]) {
        ref.watch(coachEntriesProvider(row.exercise.displayName));
      }
    }
    final suggestion = next == null || ended
        ? null
        : ref
              .watch(
                nextSetChoicesProvider((
                  sessionId: sessionId,
                  setId: next.set.id,
                )),
              )
              .firstOrNull;
    final adjusting = ref.watch(exerciseAdjustingProvider);
    final refitting = ref.watch(workoutRefittingProvider);
    final fitted = identical(_fitted?.refitting, refitting) ? _fitted : null;
    final canFit =
        session != null &&
        !ended &&
        (grid.value ?? const []).any((row) => row.hasPendingSets);
    final notes = session?.generalNotes;
    final ending = ref.watch(sessionEndingProvider(sessionId));
    return ListenableBuilder(
      listenable: ending,
      builder: (context, _) {
        final pending = identical(_pendingEnding, ending) || ending.isPending;
        final outcome = ending.outcome;
        final feedback = switch (outcome?.status) {
          SessionEndingStatus.failed =>
            'Could not end this workout: ${outcome!.error}. Please try again.',
          SessionEndingStatus.unavailable =>
            'This workout is no longer active. Return to Today to open a current workout.',
          null when ended && !pending =>
            'This workout ended. Return to Today to open a current workout.',
          _ => null,
        };
        final finish = grid.maybeWhen(
          data: (rows) => FloatingActionButton.extended(
            onPressed: pending
                ? null
                : () => _confirmEnding(
                    ending,
                    SessionEndingIntent.finish,
                    logged: rows.fold(0, (n, r) => n + r.completedCount),
                  ),
            icon: pending
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.flag),
            label: Text(pending ? 'Ending…' : 'Finish'),
          ),
          orElse: () => null,
        );
        final showingStatus = status != null && finish != null;
        return Scaffold(
          appBar: AppBar(
            leading: IconButton(
              tooltip: 'Back to Today',
              icon: const Icon(Icons.close),
              onPressed: () => context.go('/'),
            ),
            title: Text(session?.name ?? 'Workout'),
            actions: [
              const SyncIndicator(),
              SessionNotesAction(sessionId: sessionId),
              PopupMenuButton<String>(
                enabled: !pending,
                onSelected: (action) => action == 'fit'
                    ? _fit(refitting)
                    : _confirmEnding(ending, SessionEndingIntent.discard),
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'fit',
                    enabled: canFit,
                    child: const Text("Fit what's left"),
                  ),
                  const PopupMenuItem(
                    value: 'discard',
                    child: Text('Discard session'),
                  ),
                ],
              ),
            ],
          ),
          floatingActionButton: showingStatus ? null : finish,
          bottomNavigationBar: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (showingStatus)
                SafeArea(
                  top: false,
                  bottom: !showingRestTimer,
                  minimum: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      Flexible(
                        child: Semantics(
                          liveRegion: true,
                          child: Card(
                            margin: EdgeInsets.zero,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              child: Text(
                                status,
                                style: Theme.of(context).textTheme.labelLarge,
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      HeroMode(enabled: false, child: finish),
                    ],
                  ),
                ),
              const RestTimerBanner(),
            ],
          ),
          body: grid.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (e, _) => Center(child: Text('Error: $e')),
            data: (rows) {
              final list = ListView(
                padding: EdgeInsets.only(
                  top: 6,
                  bottom: showingStatus ? 6 : 96,
                ),
                children: [
                  if (feedback != null)
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text(
                        feedback,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  if (session != null && !ended)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                      child: SessionElapsed(startedAt: session.startedAt),
                    ),
                  if (notes != null) SessionNotesCard(notes: notes),
                  if (rows.isEmpty)
                    const Padding(
                      padding: EdgeInsets.all(32),
                      child: Center(
                        child: Text('This session has no exercises.'),
                      ),
                    ),
                  for (final row in rows)
                    SessionExerciseCard(
                      row: row,
                      readOnly: ended,
                      nextSetId: next?.set.id,
                      onTapSet: (set) => showSetEntrySheet(
                        context,
                        row: row,
                        set: set,
                        choices: ref.read(
                          nextSetChoicesProvider((
                            sessionId: sessionId,
                            setId: set.id,
                          )),
                        ),
                      ),
                      suggestion: next?.exercise.id == row.exercise.id
                          ? suggestion
                          : null,
                      onBusyChanged: (busy) => _setBusy(row.exercise.id, busy),
                      busyOffer:
                          !ended &&
                              _busy.contains(row.exercise.id) &&
                              row.canAdjust
                          ? BusyExerciseOffer(
                              onSwap: () => _swap(adjusting, row),
                              onLater:
                                  postponedOrder(rows, row.exercise.id) == null
                                  ? null
                                  : () => _postpone(adjusting, row),
                              onDismiss: () => _setBusy(row.exercise.id, false),
                            )
                          : null,
                      onAddSet: () => ref
                          .read(sessionRepositoryProvider)
                          .addSet(row.exercise.id),
                      onStartRest: () => ref
                          .read(restTimerControllerProvider)
                          .start(
                            duration: row.rest,
                            sessionId: sessionId,
                            sessionExerciseId: row.exercise.id,
                            label: row.exercise.displayName,
                          ),
                    ),
                ],
              );
              // Above the list, so it is seen at any exercise.
              return Column(
                children: [
                  if (!pending && !ended)
                    FitStrip(
                      sessionId: sessionId,
                      onFit: () => _fit(refitting),
                      onUndo: fitted == null ? null : () => _undoFit(fitted),
                      onKeep: () => setState(() => _fitted = null),
                    ),
                  Expanded(child: list),
                ],
              );
            },
          ),
        );
      },
    );
  }

  Future<void> _fit(WorkoutRefitting refitting) async {
    final refit = await showFitWhatsLeft(
      context,
      opening: refitting.open(sessionId),
    );
    if (refit == null || !mounted) return;
    setState(() => _fitted = (refitting: refitting, refit: refit));
  }

  Future<void> _undoFit(
    ({WorkoutRefitting refitting, WorkoutRefit refit}) fitted,
  ) async {
    final presentation = PresentationOpening.capture(context);
    final opening = fitted.refitting.open(sessionId);
    try {
      final result = await opening.undo(fitted.refit);
      if (!mounted || !opening.isCurrent) return;
      if (result != WorkoutRefitState.failed && _fitted == fitted) {
        setState(() => _fitted = null);
      }
      if (result != WorkoutRefitState.succeeded && presentation.isCurrent) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              result == WorkoutRefitState.unavailable
                  ? 'This workout has ended, so nothing was put back.'
                  : 'Could not put the sets back. Please try again.',
            ),
          ),
        );
      }
    } finally {
      opening.release();
    }
  }

  void _setBusy(String sessionExerciseId, bool busy) {
    if (!mounted) return;
    setState(() {
      busy ? _busy.add(sessionExerciseId) : _busy.remove(sessionExerciseId);
    });
  }

  Future<void> _swap(ExerciseAdjusting adjusting, SessionGridRow row) async {
    final swapped = await showExerciseSwap(
      context,
      opening: adjusting.open(
        sessionId: sessionId,
        sessionExerciseId: row.exercise.id,
      ),
      exerciseName: row.exercise.displayName,
    );
    if (!swapped || !mounted) return;
    _setBusy(row.exercise.id, false);
    // What "Fit what's left" took from the replaced exercise cannot return.
    final trim = _fitted?.refit.trim;
    if (trim != null &&
        (trim.affectedExerciseIds.contains(row.exercise.id) ||
            trim.rests.containsKey(row.exercise.id))) {
      setState(() => _fitted = null);
    }
  }

  Future<void> _postpone(
    ExerciseAdjusting adjusting,
    SessionGridRow row,
  ) async {
    final presentation = PresentationOpening.capture(context);
    final opening = adjusting.open(
      sessionId: sessionId,
      sessionExerciseId: row.exercise.id,
    );
    try {
      final result = await opening.postpone();
      if (!mounted || !opening.isCurrent) return;
      if (result == ExerciseAdjustingState.succeeded) {
        _setBusy(row.exercise.id, false);
      } else if (presentation.isCurrent) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              result == ExerciseAdjustingState.unavailable
                  ? 'This exercise can no longer be moved.'
                  : 'Could not move this exercise. Please try again.',
            ),
          ),
        );
      }
    } finally {
      opening.release();
    }
  }

  Future<void> _confirmEnding(
    SessionEndingHandle ending,
    SessionEndingIntent intent, {
    int logged = 0,
  }) async {
    final opening = PresentationOpening.capture(context);
    if (!opening.isCurrent || !ending.isCurrent) return;
    final finishing = intent == SessionEndingIntent.finish;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(finishing ? 'Finish workout?' : 'Discard session?'),
        content: Text(
          finishing
              ? '$logged sets logged. Move this session to history?'
              : 'This permanently deletes the session and its logged sets.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(finishing ? 'Keep going' : 'Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(finishing ? 'Finish' : 'Discard'),
          ),
        ],
      ),
    );
    if (confirmed != true ||
        !mounted ||
        !opening.isCurrent ||
        !ending.isCurrent) {
      return;
    }
    setState(() {
      _pendingEnding = ending;
    });
    final outcome = await ending.end(intent);
    if (!mounted || !identical(_pendingEnding, ending)) return;
    setState(() => _pendingEnding = null);
    if (!ending.isCurrent || !opening.isCurrent) return;
    switch (outcome.status) {
      case SessionEndingStatus.ended:
        context.go(
          outcome.intent == SessionEndingIntent.finish ? '/history' : '/',
        );
      case SessionEndingStatus.failed:
      case SessionEndingStatus.unavailable:
      case SessionEndingStatus.superseded:
        break;
    }
  }
}

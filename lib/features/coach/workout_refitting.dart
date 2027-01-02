import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../../core/retained_opening.dart';
import '../session/data/session_repository.dart';
import '../session/domain/session_grid.dart';
import '../session/domain/session_trim.dart';
import '../session/session_elapsed_provider.dart';
import '../session/session_providers.dart';
import '../session/session_time_limit.dart';
import '../timer/timer_providers.dart';
import 'coach_providers.dart';
import 'data/work_left.dart';

/// What is still to do in an active workout, from its live Session grid.
final workLeftProvider = Provider.autoDispose
    .family<AsyncValue<WorkLeft>, String>((ref, sessionId) {
      final session = ref.watch(sessionProvider(sessionId)).loadedValue;
      final grid = ref.watch(sessionGridProvider(sessionId));
      if (session == null) return const AsyncValue.loading();
      // Without a template there are no misses, but the pace still counts.
      final inputs = ref.watch(
        workoutPlanInputsProvider(session.templateId ?? ''),
      );
      return switch ((grid, inputs)) {
        (AsyncValue(:final value?), AsyncData(value: final known)) =>
          AsyncValue.data(WorkLeft.of(value, known)),
        (_, AsyncError(:final error, :final stackTrace)) ||
        (
          AsyncError(:final error, :final stackTrace),
          _,
        ) => AsyncValue.error(error, stackTrace),
        _ => const AsyncValue.loading(),
      };
    });

/// Whether to say that a workout started with a time limit will run over it.
class RunningOver extends Notifier<bool> {
  RunningOver(this.sessionId);

  /// Running over by less than this is not worth a word.
  static const tolerance = Duration(minutes: 3);

  /// Once said, it stays until clearly settled. The estimate only drops when a
  /// set is logged, so it would come and go around a single limit.
  static const _settled = Duration(minutes: 1);

  final String sessionId;

  @override
  bool build() {
    final limit = ref.watch(
      sessionTimeLimitsProvider.select((limits) => limits[sessionId]),
    );
    if (limit == null || limit.quiet) return false;
    final startedAt = ref.watch(
      sessionProvider(
        sessionId,
      ).select((session) => session.loadedValue?.startedAt),
    );
    final left = ref.watch(workLeftProvider(sessionId)).value;
    if (startedAt == null || left == null || !left.canShorten) return false;
    final over =
        ref.watch(sessionElapsedProvider(startedAt)) +
        left.estimate -
        limit.limit;
    return over > ((stateOrNull ?? false) ? _settled : tolerance);
  }
}

final runningOverProvider = NotifierProvider.autoDispose
    .family<RunningOver, bool, String>(RunningOver.new);

enum WorkoutRefitState {
  idle,
  pending,
  succeeded,

  /// The workout ended, or what was to go is already done or gone.
  unavailable,
  failed,
  superseded,
}

/// Leaves out what an active workout has no time for, or puts it back, within
/// the Local profile generation captured when the interaction opens.
class WorkoutRefitting {
  WorkoutRefitting._(this._ref, this._generation, this._owner, this._sessions);

  final Ref _ref;
  final LocalProfileGeneration _generation;
  final RetainedOpeningOwner _owner;
  final SessionRepository _sessions;

  WorkoutRefitOpening open(String sessionId) =>
      WorkoutRefitOpening._(_owner, this, sessionId);

  bool get _isCurrent => _ref.mounted && _generation.isCurrent;

  SessionTimeLimits get _limits =>
      _ref.read(sessionTimeLimitsProvider.notifier);

  Future<String?> _nextExercise(String sessionId) async =>
      nextPendingSessionSet(
        await _sessions.readGrid(sessionId),
        after: _isCurrent
            ? _ref.read(sessionSetControllerProvider(sessionId))
            : null,
      )?.exercise.id;

  /// A rest timer naming a set that went, or one that no longer comes next,
  /// announces the new next set. The change itself is already saved, so a
  /// failure here only leaves the old label.
  Future<void> _refreshRest(String sessionId, Set<String> named) async {
    try {
      if (!_isCurrent) return;
      final rows = await _sessions.readGrid(sessionId);
      if (!_isCurrent) return;
      final next = nextPendingSessionSet(
        rows,
        after: _ref.read(sessionSetControllerProvider(sessionId)),
      );
      final nextId = next?.exercise.id;
      // The new next exercise goes first: a timer moved onto it by a later
      // step must not be announced twice.
      for (final id in [
        if (named.contains(nextId)) nextId!,
        ...named.where((id) => id != nextId),
      ]) {
        if (!_isCurrent) return;
        await _ref
            .read(restTimerControllerProvider)
            .retarget(
              sessionExerciseId: id,
              nextExerciseId: nextId,
              label: next?.label,
            );
      }
    } catch (_) {
      // Keep the saved change and its feedback.
    }
  }
}

final workoutRefittingProvider = Provider<WorkoutRefitting>((ref) {
  final sessions = ref.watch(sessionRepositoryProvider);
  final generation = ref.watch(localProfileGenerationProvider);
  return WorkoutRefitting._(
    ref,
    generation,
    RetainedOpeningOwner(
      ref,
      generation,
      destinations: [
        RetainedDestination(
          sessions,
          () => ref.read(sessionRepositoryProvider),
        ),
      ],
    ),
    sessions,
  );
});

/// One fitted workout: what was taken out, and the time limit before that.
class WorkoutRefit {
  const WorkoutRefit(this.trim, this.limitBefore);

  final SessionTrim trim;
  final SessionTimeLimit? limitBefore;
}

/// One fixed workout and a single refit of it, or a single undo.
class WorkoutRefitOpening extends RetainedOpening<WorkoutRefitState> {
  WorkoutRefitOpening._(super.owner, this._refitting, this.sessionId)
    : super(
        idle: WorkoutRefitState.idle,
        pending: WorkoutRefitState.pending,
        failed: WorkoutRefitState.failed,
        superseded: WorkoutRefitState.superseded,
      );

  final WorkoutRefitting _refitting;
  final String sessionId;

  /// Set once [apply] has succeeded.
  WorkoutRefit? get applied => _applied;
  WorkoutRefit? _applied;

  /// Takes out those of [setIds] still waiting. [limit] replaces the workout's
  /// time limit.
  Future<WorkoutRefitState> apply(
    Set<String> setIds, {
    required Duration limit,
  }) => submitPersistence(() async {
    final trim = await _refitting._sessions.trimSession(sessionId, setIds);
    if (trim == null) return false;
    if (_refitting._isCurrent) {
      _applied = WorkoutRefit(
        trim,
        _refitting._ref.read(sessionTimeLimitsProvider)[sessionId],
      );
      _refitting._limits.set(sessionId, limit);
      final logged = _refitting._ref.read(
        sessionSetControllerProvider(sessionId).notifier,
      );
      trim.exerciseIds.forEach(logged.forget);
    }
    unawaited(_refitting._refreshRest(sessionId, trim.affectedExerciseIds));
    return true;
  }, mapCompleted: _result);

  /// Puts back exactly what [refit] took out, with the earlier time limit. The
  /// lifter wants the longer workout, so running over is not mentioned again.
  Future<WorkoutRefitState> undo(WorkoutRefit refit) =>
      submitPersistence(() async {
        final next = await _refitting._nextExercise(sessionId);
        if (!await _refitting._sessions.undoTrim(refit.trim)) return false;
        if (_refitting._isCurrent) {
          final before = refit.limitBefore;
          _refitting._limits.put(
            sessionId,
            before == null ? null : SessionTimeLimit(before.limit, quiet: true),
          );
        }
        unawaited(
          _refitting._refreshRest(sessionId, {
            ?next,
            ...refit.trim.affectedExerciseIds,
          }),
        );
        return true;
      }, mapCompleted: _result);

  static WorkoutRefitState _result(bool changed) =>
      changed ? WorkoutRefitState.succeeded : WorkoutRefitState.unavailable;
}

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../../core/retained_opening.dart';
import '../session/data/session_repository.dart';
import '../session/domain/session_grid.dart';
import '../session/session_providers.dart';
import '../timer/timer_providers.dart';
import 'data/coach_repository.dart';

enum ExerciseAdjustingState {
  idle,
  pending,
  succeeded,

  /// A set was completed, the workout ended, or nothing follows it.
  unavailable,
  failed,
  superseded,
}

/// Swaps or postpones exercises of an active workout within the Local profile
/// generation captured when the interaction opens.
class ExerciseAdjusting {
  ExerciseAdjusting._(this._ref, this._generation, this._owner, this._sessions);

  final Ref _ref;
  final LocalProfileGeneration _generation;
  final RetainedOpeningOwner _owner;
  final SessionRepository _sessions;

  ExerciseAdjustingOpening open({
    required String sessionId,
    required String sessionExerciseId,
  }) => ExerciseAdjustingOpening._(_owner, this, sessionId, sessionExerciseId);

  bool get _isCurrent => _ref.mounted && _generation.isCurrent;

  /// A set skipped just before the change would keep the next-set
  /// recommendation on the exercise the lifter is getting away from.
  void _forgetLastSet(String sessionId, String sessionExerciseId) {
    if (!_isCurrent) return;
    _ref
        .read(sessionSetControllerProvider(sessionId).notifier)
        .forget(sessionExerciseId);
  }

  /// A rest timer that announces the changed exercise would send the lifter
  /// back to the busy equipment. The change itself is already saved, so a
  /// failure here only leaves the old label.
  Future<void> _refreshRest(String sessionId, String sessionExerciseId) async {
    try {
      if (!_isCurrent) return;
      final rows = await _sessions.readGrid(sessionId);
      if (!_isCurrent) return;
      final next = nextPendingSessionSet(
        rows,
        after: _ref.read(sessionSetControllerProvider(sessionId)),
      );
      await _ref
          .read(restTimerControllerProvider)
          .retarget(
            sessionExerciseId: sessionExerciseId,
            nextExerciseId: next?.exercise.id,
            label: next?.label,
          );
    } catch (_) {
      // Keep the saved change and its feedback.
    }
  }
}

final exerciseAdjustingProvider = Provider<ExerciseAdjusting>((ref) {
  final sessions = ref.watch(sessionRepositoryProvider);
  final generation = ref.watch(localProfileGenerationProvider);
  return ExerciseAdjusting._(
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

/// One fixed Session exercise and a single swap or postponement of it.
class ExerciseAdjustingOpening extends RetainedOpening<ExerciseAdjustingState> {
  ExerciseAdjustingOpening._(
    super.owner,
    this._adjusting,
    this.sessionId,
    this.sessionExerciseId,
  ) : super(
        idle: ExerciseAdjustingState.idle,
        pending: ExerciseAdjustingState.pending,
        failed: ExerciseAdjustingState.failed,
        superseded: ExerciseAdjustingState.superseded,
      );

  final ExerciseAdjusting _adjusting;
  final String sessionId;
  final String sessionExerciseId;

  Future<ExerciseAdjustingState> swap(SwapOption option) => _submit(
    () => _adjusting._sessions.swapExercise(
      sessionExerciseId,
      displayName: option.name,
      loadKind: option.loadKind,
      isUnilateral: option.isUnilateral,
      uses45LbBarbell: option.uses45LbBarbell,
      repMin: option.repMin,
      repMax: option.repMax,
      restSeconds: option.restSeconds,
      holdMinSeconds: option.holdMinSeconds,
      holdMaxSeconds: option.holdMaxSeconds,
    ),
  );

  Future<ExerciseAdjustingState> postpone() =>
      _submit(() => _adjusting._sessions.postponeExercise(sessionExerciseId));

  Future<ExerciseAdjustingState> _submit(Future<bool> Function() change) =>
      submitPersistence(
        () async {
          final changed = await change();
          if (changed) {
            _adjusting._forgetLastSet(sessionId, sessionExerciseId);
            unawaited(_adjusting._refreshRest(sessionId, sessionExerciseId));
          }
          return changed;
        },
        mapCompleted: (changed) => changed
            ? ExerciseAdjustingState.succeeded
            : ExerciseAdjustingState.unavailable,
      );
}

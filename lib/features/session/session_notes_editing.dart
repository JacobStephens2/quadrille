import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/database/database.dart';
import '../../core/providers.dart';
import '../../core/retained_opening.dart';
import 'data/session_repository.dart';
import 'session_completion_sync.dart';
import 'session_providers.dart';

enum SessionNotesEditingState { idle, pending, succeeded, failed, superseded }

/// Retains the invoking Local profile generation and exact notes destination.
/// Capture from the rendering scope, independently of screen subscriptions.
class SessionNotesEditing {
  SessionNotesEditing._(this._owner, this._repository, this._logWorkout);

  final RetainedOpeningOwner _owner;
  final SessionRepository _repository;
  final Future<void> Function(String) _logWorkout;

  SessionNotesOpening edit(WorkoutSession session) => SessionNotesOpening._(
    _owner,
    (notes) => _repository.setSessionNotes(session.id, notes),
    session.id,
    session.generalNotes ?? '',
  );

  SessionNotesOpening logWorkout() =>
      SessionNotesOpening._(_owner, _logWorkout, null, '');
}

final sessionNotesEditingProvider = Provider<SessionNotesEditing>((ref) {
  final generation = ref.watch(localProfileGenerationProvider);
  final repository = ref.watch(sessionRepositoryProvider);
  return SessionNotesEditing._(
    RetainedOpeningOwner(
      ref,
      generation,
      destinations: [
        RetainedDestination(
          repository,
          () => ref.read(sessionRepositoryProvider),
        ),
      ],
    ),
    repository,
    (description) async {
      final upload = captureWorkoutUpload(ref, generation);
      await repository.logWorkout(description);
      upload?.call();
    },
  );
});

/// One new workout or fixed workout snapshot, with independent save admission.
class SessionNotesOpening extends RetainedOpening<SessionNotesEditingState> {
  SessionNotesOpening._(
    super.owner,
    this._persist,
    this.sessionId,
    this.initialNotes,
  ) : super(
        idle: SessionNotesEditingState.idle,
        pending: SessionNotesEditingState.pending,
        failed: SessionNotesEditingState.failed,
        superseded: SessionNotesEditingState.superseded,
      );

  final Future<void> Function(String) _persist;
  final String? sessionId;
  final String initialNotes;

  bool get isNewWorkout => sessionId == null;

  bool canSave(String notes) =>
      canSubmit &&
      (!isNewWorkout || SessionRepository.hasWorkoutDescription(notes));

  String? get errorMessage => state == SessionNotesEditingState.failed
      ? isNewWorkout
            ? 'Could not save workout. Please try again.'
            : 'Could not save notes. Please try again.'
      : null;

  Future<SessionNotesEditingState> save(String notes) => submitPersistence(
    () => _persist(notes),
    mapCompleted: (_) => SessionNotesEditingState.succeeded,
  );
}

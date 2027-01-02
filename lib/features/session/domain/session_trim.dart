import 'package:flutter/foundation.dart';

/// What was taken out of one active workout to finish on time, kept so that
/// exactly that can be put back.
@immutable
class SessionTrim {
  const SessionTrim({
    required this.sessionId,
    required this.exerciseIds,
    required this.setIds,
    required this.affectedExerciseIds,
    this.rests = const {},
  });

  final String sessionId;

  /// Session exercises left out altogether.
  final Set<String> exerciseIds;

  /// Every removed Set entry, including those of [exerciseIds].
  final Set<String> setIds;

  /// Exercises that lost at least one waiting set.
  final Set<String> affectedExerciseIds;

  /// Rests as they were before a partner's leaving lengthened them.
  final Map<String, int> rests;
}

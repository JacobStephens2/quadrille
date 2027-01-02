/// Plain values shared by the coach's two engines. Nothing here depends on
/// Flutter, Drift or a clock, so the engines run on the phone with no signal,
/// in command-line scoring runs and compiled to JavaScript.
library;

/// One performed working set. [weight] is null for unloaded movements.
class CoachSet {
  const CoachSet({this.weight, required this.reps, this.rpe});

  /// Always in the unit the lifter is entering today; the caller converts.
  final double? weight;

  /// The weaker side for left/right exercises.
  final int reps;
  final double? rpe;
}

/// One exercise's working sets on one earlier day, in the order performed.
class CoachExerciseDay {
  const CoachExerciseDay({required this.date, required this.sets});

  final DateTime date;
  final List<CoachSet> sets;
}

/// Everything known just before a set.
class NextSetQuery {
  const NextSetQuery({
    required this.history,
    this.today = const [],
    required this.date,
    this.repMin,
    this.repMax,
    this.weightStep,
    this.assisted = false,
  });

  /// Earlier days of this exercise, oldest first. Never includes today.
  final List<CoachExerciseDay> history;

  /// Working sets already done today, in order.
  final List<CoachSet> today;

  final DateTime date;
  final int? repMin;
  final int? repMax;

  /// Smallest useful change in weight. Null lets the engine infer it.
  final double? weightStep;

  /// Less weight is harder (assisted pull-ups).
  final bool assisted;
}

/// Why the coach chose a set. The interface turns this into words.
enum CoachReason {
  /// Repeat what the lifter did at this point last time.
  repeat,

  /// Same weight, one or more extra reps.
  addReps,

  /// The rep range is complete, so the weight goes up.
  addWeight,

  /// Reps fell below the range, so the weight comes down.
  backOff,

  /// Back after a long break.
  easeIn,

  /// Follow the set just done today.
  followToday,
}

/// One suggested weight and rep count.
class NextSetSuggestion {
  const NextSetSuggestion({
    this.weight,
    required this.reps,
    required this.reason,
  });

  final double? weight;
  final int reps;
  final CoachReason reason;
}

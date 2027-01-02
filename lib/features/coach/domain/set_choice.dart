import 'dart:math' as math;

import 'coach_models.dart';

/// One tappable weight and rep count with its reason in plain words.
class SetChoice {
  const SetChoice({
    this.weight,
    required this.reps,
    required this.reason,
    this.easesIn = false,
  });

  final double? weight;
  final int reps;
  final String reason;

  /// An easier return after a long break, whatever last time earned.
  final bool easesIn;
}

List<SetChoice> setChoices(
  List<NextSetSuggestion> suggestions,
  NextSetQuery query,
) => [
  for (final suggestion in suggestions.take(3))
    SetChoice(
      weight: switch (suggestion.weight) {
        null => null,
        final weight => double.parse(weight.toStringAsFixed(2)),
      },
      reps: suggestion.reps,
      reason: reasonText(suggestion, query),
      easesIn: suggestion.reason == CoachReason.easeIn,
    ),
];

/// A short plain sentence. It only claims what [query] shows.
String reasonText(NextSetSuggestion suggestion, NextSetQuery query) {
  final last = query.history.lastOrNull?.sets ?? const <CoachSet>[];
  final here = last.isEmpty
      ? null
      : last[math.min(query.today.length, last.length - 1)];
  final sameWeight = here != null && _same(suggestion.weight, here.weight);
  return switch (suggestion.reason) {
    CoachReason.repeat =>
      sameWeight && suggestion.reps == here.reps
          ? 'Same as last time'
          : sameWeight && suggestion.weight != null
          ? 'Same weight as last time'
          : 'Close to last time',
    CoachReason.addReps =>
      suggestion.weight == null
          ? 'Aim for more reps than last time'
          : 'Same weight, aim for more reps',
    CoachReason.addWeight => _addWeight(query, last),
    CoachReason.backOff => _backOff(query, last),
    CoachReason.easeIn => _easeIn(suggestion, query, here),
    CoachReason.followToday =>
      query.today.isNotEmpty &&
              _same(suggestion.weight, query.today.last.weight) &&
              suggestion.reps == query.today.last.reps
          ? 'Same as the set you just did'
          : 'Based on the set you just did',
  };
}

bool _same(double? a, double? b) =>
    a == null || b == null ? a == b : (a - b).abs() < 0.01;

String _addWeight(NextSetQuery query, List<CoachSet> last) {
  final then = query.assisted ? 'so use less help' : 'so go up';
  final top = query.repMax ?? query.repMin;
  final done = query.today.lastOrNull;
  if (top != null && done != null && done.reps > top) {
    return 'You got ${done.reps} on that set, $then';
  }
  if (top != null && last.isNotEmpty && last.every((s) => s.reps >= top)) {
    return 'You hit $top on every set, $then';
  }
  if (top != null && last.isNotEmpty) {
    // Lighter warm-up style sets do not have to reach the top.
    final hardest = last
        .map((set) => set.weight ?? 0)
        .reduce(query.assisted ? math.min : math.max);
    if (last
        .where((set) => _same(set.weight ?? 0, hardest))
        .every((set) => set.reps >= top)) {
      return 'You hit $top at your hardest weight, $then';
    }
  }
  return query.assisted
      ? 'Less help than last time'
      : 'A step up from last time';
}

String _backOff(NextSetQuery query, List<CoachSet> last) {
  final then = query.assisted ? 'so use more help' : 'so go lighter';
  final low = query.repMin ?? query.repMax;
  final done = query.today.lastOrNull;
  if (low != null && done != null && done.reps < low) {
    return 'That set was under $low reps, $then';
  }
  if (low != null &&
      done == null &&
      last.isNotEmpty &&
      last.every((set) => set.reps < low)) {
    return 'Under $low reps last time, $then';
  }
  return query.assisted ? 'More help than last time' : 'Lighter than last time';
}

String _easeIn(
  NextSetSuggestion suggestion,
  NextSetQuery query,
  CoachSet? here,
) {
  final then = _same(suggestion.weight, here?.weight)
      ? 'so take it easy'
      : query.assisted
      ? 'so start with more help'
      : 'so start lighter';
  final date = query.history.lastOrNull?.date;
  final weeks = date == null ? 0 : query.date.difference(date).inDays ~/ 7;
  const words = ['', 'One', 'Two', 'Three', 'Four', 'Five', 'Six', 'Seven'];
  return switch (weeks) {
    <= 0 => 'After a break, $then',
    1 => 'One week off, $then',
    < 8 => '${words[weeks]} weeks off, $then',
    _ => '${(weeks / 4.345).round()} months off, $then',
  };
}

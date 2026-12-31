import 'dart:math' as math;

import 'coach_models.dart';

// How the coach chooses the next set
// ----------------------------------
// Lifters differ mostly in habit: straight sets, ramps, drop sets, fixed
// weekly programs, a rep more each time. So instead of one formula there is a
// panel of simple "clues" (see [_Clue]), such as "the same set as last time" or
// "what followed this set before". Each clue shares its vote over the sets it
// has seen in that situation, and a set's score is the sum of the votes it
// gets, each multiplied by how far that clue is trusted.
//
// Trust is learned from this lifter alone, by replaying their earlier days in
// order. After every set, the clues that backed what really happened more
// strongly than the panel expected gain a little trust, and the others lose a
// little. Everyone starts from the same place: every clue trusted slightly,
// and "the same again" clearly more.
//
// Nothing is fitted in advance: the constants below are the whole "model".
// When a rep range is known, double progression is laid over the top, because
// what a lifter usually does is not always what they should do next. No set is
// then offered that is out of reach of what the lifter has lately done.

/// Days of this exercise replayed per call. Older habits rarely still hold,
/// and this bounds the time a call can take.
const _replayDays = 40;

/// Trust is learned from about this many of the lifter's latest exercise-days
/// (one exercise on one day), which bounds the time [LifterHabits.of] takes.
const _practiceDays = 400;

/// The same when only the suggested exercise is known.
const _practiceDaysAlone = 10;

/// How fast memories of what usually follows fade per repeat: for one exercise,
/// and for the lifter as a whole.
const _memoryFade = 0.9;
const _lifterFade = 0.97;

/// A clue seen this often speaks at half strength.
const _doubt = 4.0;

/// Trust in every clue at the start, and the extra trust in repeating a set.
const _startingTrust = 0.1;
const _repeatTrust = 2.0;

/// How much one set can move the trust in a clue.
const _learningRate = 0.1;

/// The most candidates weighed up, before adding a rep or two either side of
/// the leading few.
const _mostCandidates = 24;
const _leaders = 4;
const _repSpread = 2;

/// Days that began like today count this much more for each set that matches,
/// and fade this much for each day since.
const _sameSetBoost = 3.0;
const _sameWeightBoost = 1.5;
const _otherSetPenalty = 0.5;
const _dayFade = 0.93;

/// A gap this long calls for an easier first set, about this much lighter.
const _longBreakDays = 28;
const _breakReduction = 0.1;

/// An inferred step bigger than this share of the weight is not a sensible
/// jump (a 5 lb step on a 10 lb raise), so the coach adds reps instead.
const _largestInferredJump = 0.25;

/// Today's set beat the top of the range by this much: the weight is too light.
const _farAboveRange = 2;

/// With a rep range, no set is offered more than this many reps beyond what the
/// lifter's last few days suggest they can do.
const _repStretch = 2;
const _recentDays = 5;

/// Epley's rule of thumb: each rep is worth a thirtieth of the weight.
const _repsPerWeight = 30;

/// Assisted lifts have no known total load, so a step is taken to be worth
/// this many reps.
const _repsPerAssistedStep = 3;

/// Suggests the next set: best first, at most three, all different, and empty
/// when nothing is known about the exercise.
///
/// [habits] is optional. It carries what has worked for this lifter over all
/// their exercises, which helps most while this one has little history.
///
/// Without a rep range this is a forecast of what the lifter will do. With one,
/// progression rules may come first; see [_coach].
List<NextSetSuggestion> suggestNextSet(
  NextSetQuery query, {
  LifterHabits? habits,
}) {
  final days = _cleanDays(query.history);
  final today = _cleanSets(query.today);
  if (days.isEmpty && today.isEmpty) return const [];

  final ranked = _rank(days, today, habits);
  final picks = _coach(query, days, today, ranked);

  // Unloaded movements are kept as weight 0 inside the engine. They go back out
  // as "no weight", never as an invented zero.
  final unloaded = [
    for (final day in query.history) ...day.sets,
    ...query.today,
  ].any((set) => set.weight == null);
  return [
    for (final pick in picks.take(3))
      NextSetSuggestion(
        weight: pick.set.weight == 0 && unloaded
            ? null
            : pick.set.weight / _weightScale,
        reps: pick.set.reps,
        reason: pick.reason,
      ),
  ];
}

/// How this lifter trains over all exercises: which clues to trust, and what
/// they tend to do after a set of so many reps. Build it once per workout from
/// every exercise, including the one suggested.
class LifterHabits {
  LifterHabits();

  /// Learns from several exercises, day by day in date order. Each list is one
  /// exercise, oldest day first.
  factory LifterHabits.of(Iterable<List<CoachExerciseDay>> exercises) {
    final entries = [
      for (final (index, exercise) in exercises.indexed)
        for (final day in _cleanDays(exercise)) (index: index, day: day),
    ];
    // List.sort is not stable, so ties are settled by exercise order.
    entries.sort((a, b) {
      final date = a.day.date.compareTo(b.day.date);
      return date != 0 ? date : a.index.compareTo(b.index);
    });
    final habits = LifterHabits();
    final replays = <int, _Replay>{};
    for (final (i, entry) in entries.indexed) {
      replays
          .putIfAbsent(entry.index, _Replay.new)
          .addDay(
            entry.day,
            teach: habits,
            practise: i >= entries.length - _practiceDays,
          );
    }
    return habits;
  }

  /// Adds one new day of an exercise whose earlier days were [history].
  void addDay(List<CoachExerciseDay> history, CoachExerciseDay day) {
    final replay = _Replay.of(_cleanDays(history));
    for (final latest in _cleanDays([day])) {
      replay.addDay(latest, teach: this, practise: true);
    }
  }

  /// Trust in each clue, for the first set of a day and for later ones: first
  /// for naming the exact set, then for naming the weight.
  final _trust = [
    for (var i = 0; i < 2; i++)
      [
        for (final clue in _Clue.values)
          _startingTrust + (clue == _Clue.repeat ? _repeatTrust : 0),
        for (final _ in _Clue.values) _startingTrust / 2,
      ],
  ];

  final _changeAfterReps = _Memory(_lifterFade);
  final _repsAfterReps = _Memory(_lifterFade);

  /// Each candidate's share of the panel's belief; they add up to one.
  List<double> _beliefs(_Panel panel) {
    final trust = _trust[panel.first ? 0 : 1];
    final scores = [
      for (final backing in panel.backing)
        () {
          var score = 0.0;
          for (var i = 0; i < trust.length; i++) {
            score += trust[i] * backing[i];
          }
          return score;
        }(),
    ];
    final best = scores.reduce(math.max);
    var total = 0.0;
    for (var i = 0; i < scores.length; i++) {
      total += scores[i] = math.exp(scores[i] - best);
    }
    return [for (final score in scores) score / total];
  }

  /// Moves trust towards the clues that backed [actual].
  void _learn(_Panel panel, _Set actual) {
    final right = panel.candidates.indexOf(actual);
    if (right < 0) return;
    final trust = _trust[panel.first ? 0 : 1];
    final beliefs = _beliefs(panel);
    final hit = panel.backing[right];
    for (var i = 0; i < trust.length; i++) {
      var expected = 0.0;
      for (var j = 0; j < beliefs.length; j++) {
        expected += beliefs[j] * panel.backing[j][i];
      }
      trust[i] += _learningRate * (hit[i] - expected);
    }
  }
}

// Sets are handled as whole numbers so that equal sets are always equal:
// weights in thousandths, and one code for weight and reps together. Plain
// arithmetic rather than bit shifts keeps this exact in JavaScript.
const _weightScale = 1000;
const _repScale = 1000;
const _heaviest = 100000;

extension type const _Set(int code) {
  _Set.of(int weight, int reps) : code = weight * _repScale + reps;

  int get weight => code ~/ _repScale;
  int get reps => code % _repScale;

  /// This set with a change applied, or null if that is not a real set.
  _Set? plus(int weightChange, int repChange) {
    final weight = this.weight + weightChange;
    final reps = this.reps + repChange;
    if (weight < 0 || reps < 1 || reps >= _repScale) return null;
    return _Set.of(weight, reps);
  }
}

typedef _Day = ({DateTime date, List<_Set> sets});

/// Drops sets that cannot be real, such as zero reps or a negative weight.
List<_Set> _cleanSets(List<CoachSet> sets) => [
  for (final set in sets)
    if ((set.weight ?? 0.0) case final weight
        when set.reps >= 1 &&
            set.reps < _repScale &&
            weight >= 0 &&
            weight < _heaviest)
      _Set.of((weight * _weightScale).round(), set.reps),
];

/// Usable days, oldest first whatever order they came in.
List<_Day> _cleanDays(List<CoachExerciseDay> history) {
  final days = <_Day>[
    for (final day in history)
      if (_cleanSets(day.sets) case final sets when sets.isNotEmpty)
        (date: day.date, sets: sets),
  ];
  for (var i = 1; i < days.length; i++) {
    if (days[i].date.isBefore(days[i - 1].date)) {
      final order = [for (var j = 0; j < days.length; j++) j]
        ..sort((a, b) {
          final date = days[a].date.compareTo(days[b].date);
          return date != 0 ? date : a.compareTo(b);
        });
      return [for (final j in order) days[j]];
    }
  }
  return days;
}

/// The panel. Every clue comes from this lifter's own sets only.
enum _Clue {
  /// The set just done today or, for the first set, last time's first set.
  repeat,

  /// The same set number last time, and the time before.
  lastTime,
  timeBefore,

  /// The set before, changed as it was changed at this point last time.
  lastTimeChange,

  /// The set before, changed as sets were changed earlier today.
  todaysChange,

  /// What this lifter has done at this set number, and at any.
  usualHere,
  usualAnywhere,

  /// What followed the set before at this set number.
  afterSetHere,

  /// What followed the last two sets or, for the first set, a day that began
  /// with these two sets.
  afterTwoSets,

  /// What followed any set at this weight.
  afterWeight,

  /// What was done the time after this set number looked as it did last time.
  afterLastTime,

  /// How sets changed at this set number, after this many reps, and after
  /// the change just made. For the first set the change is from last time,
  /// which is where double progression shows up.
  changeHere,
  changeAfterReps,
  changeAfterChange,

  /// How sets changed when today was this far ahead of, or behind, last time.
  changeAgainstLastTime,

  /// This set number on the days that began most like today.
  daysLikeToday,

  /// How sets changed, and the reps done, after this many reps over all of the
  /// lifter's exercises.
  lifterChange,
  lifterReps,
}

final _clueCount = _Clue.values.length;

/// Fading counts of what followed each situation.
class _Memory {
  _Memory(this._fade);

  final double _fade;
  final _seen = <Object, _Counts>{};

  void add(Object situation, int outcome) {
    final counts = _seen.putIfAbsent(situation, _Counts.new);
    // Instead of shrinking every old count, each new one weighs more than the
    // last, and all are read as shares of the newest.
    counts.newest /= _fade;
    if (counts.newest > 1e100) {
      counts.of.updateAll((_, count) => count / counts.newest);
      counts.newest = 1;
    }
    counts.of[outcome] = (counts.of[outcome] ?? 0) + counts.newest;
  }

  void read(Object situation, void Function(int outcome, double count) each) {
    final counts = _seen[situation];
    counts?.of.forEach(
      (outcome, count) => each(outcome, count / counts.newest),
    );
  }
}

class _Counts {
  final of = <int, double>{};
  double newest = 1;
}

/// The candidates for one set, and how strongly each clue backs each of them.
class _Panel {
  _Panel(this._votes, {required this.first}) {
    final belief = <_Set, double>{};
    final totals = [
      for (final votes in _votes) votes.values.fold(_doubt, (a, b) => a + b),
    ];
    for (final (i, votes) in _votes.indexed) {
      votes.forEach((set, count) {
        belief[set] = (belief[set] ?? 0) + count / totals[i];
      });
    }
    final ordered = belief.keys.toList()
      ..sort((a, b) {
        final order = belief[b]!.compareTo(belief[a]!);
        return order != 0 ? order : a.code.compareTo(b.code);
      });
    final chosen = ordered.take(_mostCandidates).toSet();
    for (final leader in ordered.take(_leaders)) {
      for (var out = -_repSpread; out <= _repSpread; out++) {
        if (leader.plus(0, out) case final near?) chosen.add(near);
      }
    }
    candidates = chosen.toList();
    backing = [for (final _ in candidates) List.filled(2 * _clueCount, 0.0)];
    for (final (i, votes) in _votes.indexed) {
      if (votes.isEmpty) continue;
      final weights = <int, double>{};
      votes.forEach((set, count) {
        weights[set.weight] = (weights[set.weight] ?? 0) + count;
      });
      for (final (j, set) in candidates.indexed) {
        // Square roots keep a clue's less usual outcomes in the running.
        if (weights[set.weight] case final count?) {
          backing[j][_clueCount + i] = math.sqrt(count / totals[i]);
          if (votes[set] case final count?) {
            backing[j][i] = math.sqrt(count / totals[i]);
          }
        }
      }
    }
  }

  final List<Map<_Set, double>> _votes;
  final bool first;
  late final List<_Set> candidates;
  late final List<List<double>> backing;
}

/// Plays one exercise's days back in order, learning as it goes.
class _Replay {
  _Replay();

  /// The latest of [days], remembered. With [teach], trust is learned as well.
  factory _Replay.of(List<_Day> days, {LifterHabits? teach}) {
    final replay = _Replay();
    for (var i = math.max(0, days.length - _replayDays); i < days.length; i++) {
      replay.addDay(
        days[i],
        teach: teach,
        practise: i >= days.length - _practiceDaysAlone,
      );
    }
    return replay;
  }

  final days = <_Day>[];
  final _memories = {
    for (final clue in _Clue.values) clue: _Memory(_memoryFade),
  };

  /// Learns one more day, and passes on to [teach] what it says about the
  /// lifter. Trust is only adjusted when [practise] is set.
  void addDay(_Day day, {LifterHabits? teach, bool practise = false}) {
    final sets = day.sets;
    if (teach != null && practise && days.isNotEmpty) {
      final panels = [
        for (var i = 0; i < sets.length; i++) panel(sets, i, teach),
      ];
      for (final (i, panel) in panels.indexed) {
        teach._learn(panel, sets[i]);
      }
    }
    for (final (i, set) in sets.indexed) {
      _memories[_Clue.usualHere]!.add(i, set.code);
      _memories[_Clue.usualAnywhere]!.add(0, set.code);
      if (i == 0 && days.isEmpty) continue;
      final before = _before(sets, i);
      final change = _changeCode(before, set);
      _situations(sets, i, (clue, situation, {required change}) {
        _memories[clue]!.add(
          situation,
          change ? _changeCode(before, set) : set.code,
        );
      });
      if (days.isNotEmpty) {
        teach?._changeAfterReps.add((i == 0, before.reps), change);
        teach?._repsAfterReps.add((i, before.reps), set.reps);
      }
    }
    days.add(day);
  }

  /// The set this one is compared with: the one before it today or, for the
  /// first set, the first set last time.
  _Set _before(List<_Set> sets, int index) =>
      index > 0 ? sets[index - 1] : days.last.sets.first;

  /// The situation set [index] (from 0) of a day is in, as each remembering
  /// clue sees it, and whether that clue remembers changes or whole sets. Only
  /// the sets before [index] are looked at.
  void _situations(
    List<_Set> sets,
    int index,
    void Function(_Clue clue, Object situation, {required bool change}) each,
  ) {
    final before = _before(sets, index);
    final last = days.lastOrNull?.sets;
    each(_Clue.afterSetHere, (index, before.code), change: false);
    each(_Clue.changeHere, index, change: true);
    each(_Clue.changeAfterReps, (index == 0, before.reps), change: true);
    if (last != null) {
      each(_Clue.afterLastTime, (index, _at(last, index).code), change: false);
    }
    if (index > 0) {
      final earlier = index > 1 ? sets[index - 2] : null;
      each(_Clue.afterWeight, before.weight, change: false);
      each(_Clue.afterTwoSets, (before.code, earlier?.code), change: false);
      each(
        _Clue.changeAfterChange,
        earlier == null ? 0 : _changeCode(earlier, before),
        change: true,
      );
      if (last != null) {
        final ahead = _changeCode(_at(last, index - 1), before);
        each(_Clue.changeAgainstLastTime, (index, ahead), change: true);
      }
      return;
    }
    // The first set: what matters is how last time went.
    final work = last!.where((set) => set.weight == before.weight);
    each(_Clue.afterTwoSets, (
      before.code,
      last.length > 1 ? last[1].code : null,
      last.length,
    ), change: false);
    each(_Clue.changeAfterChange, (
      before.reps,
      work.map((set) => set.reps).reduce(math.min),
      last.every((set) => set == before),
    ), change: true);
    final earlier = days.length > 1 ? days[days.length - 2].sets.first : null;
    each(
      _Clue.changeAgainstLastTime,
      earlier == null ? 0 : _changeCode(earlier, before),
      change: true,
    );
  }

  /// Every clue's vote on set [index] (from 0) of a day. Only the sets before
  /// [index] are looked at.
  _Panel panel(List<_Set> sets, int index, LifterHabits habits) {
    final votes = [for (final _ in _Clue.values) <_Set, double>{}];
    void vote(_Clue clue, _Set? set, [double count = 1]) {
      if (set == null) return;
      final counts = votes[clue.index];
      counts[set] = (counts[set] ?? 0) + count;
    }

    final last = days.last.sets;
    final before = _before(sets, index);
    vote(_Clue.repeat, before);
    vote(_Clue.lastTime, _at(last, index));
    if (days.length > 1) {
      vote(_Clue.timeBefore, _at(days[days.length - 2].sets, index));
    }
    if (index > 0 && index < last.length) {
      vote(
        _Clue.lastTimeChange,
        _changed(before, _changeCode(last[index - 1], last[index])),
      );
    }
    for (var i = 1; i < index; i++) {
      vote(
        _Clue.todaysChange,
        _changed(before, _changeCode(sets[i - 1], sets[i])),
        1 / (index - i),
      );
    }
    void recall(_Clue clue, Object situation) => _memories[clue]!.read(
      situation,
      (code, count) => vote(clue, _Set(code), count),
    );
    recall(_Clue.usualHere, index);
    recall(_Clue.usualAnywhere, 0);
    _situations(sets, index, (clue, situation, {required change}) {
      if (!change) return recall(clue, situation);
      _memories[clue]!.read(
        situation,
        (code, count) => vote(clue, _changed(before, code), count),
      );
    });
    _voteDaysLikeToday(sets, index, vote);
    habits._changeAfterReps.read(
      (index == 0, before.reps),
      (change, count) =>
          vote(_Clue.lifterChange, _changed(before, change), count),
    );
    habits._repsAfterReps.read(
      (index, before.reps),
      (reps, count) =>
          vote(_Clue.lifterReps, _Set.of(before.weight, reps), count),
    );
    return _Panel(votes, first: index == 0);
  }

  void _voteDaysLikeToday(
    List<_Set> sets,
    int index,
    void Function(_Clue clue, _Set? set, double count) vote,
  ) {
    var fade = 1.0;
    final found = <(_Set, double)>[];
    var total = 0.0;
    for (final day in days.reversed.take(_replayDays)) {
      fade *= _dayFade;
      if (index >= day.sets.length) continue;
      var likeness = fade;
      for (var i = 0; i < index; i++) {
        likeness *= day.sets[i] == sets[i]
            ? _sameSetBoost
            : day.sets[i].weight == sets[i].weight
            ? _sameWeightBoost /
                  (1 + (day.sets[i].reps - sets[i].reps).abs() / 4)
            : _otherSetPenalty;
      }
      total += likeness;
      found.add((day.sets[index], likeness));
    }
    // Likeness says which days matter, not how much there is to go on.
    final count = math.min(found.length, 5) / total;
    for (final (set, likeness) in found) {
      vote(_Clue.daysLikeToday, set, likeness * count);
    }
  }
}

_Set _at(List<_Set> sets, int index) => sets[math.min(index, sets.length - 1)];

// A change of weight and reps packed into one number. The offsets keep both
// halves positive so that they can be unpacked.
const _changeOffset = _heaviest * _weightScale;

int _changeCode(_Set from, _Set to) =>
    (to.weight - from.weight + _changeOffset) * 2 * _repScale +
    (to.reps - from.reps + _repScale);

_Set? _changed(_Set from, int change) => from.plus(
  change ~/ (2 * _repScale) - _changeOffset,
  change % (2 * _repScale) - _repScale,
);

/// Every candidate set, most likely first.
List<_Set> _rank(List<_Day> days, List<_Set> today, LifterHabits? habits) {
  // First time: all there is to go on is today.
  if (days.isEmpty) return today.reversed.toList();

  final known = habits ?? LifterHabits();
  final replay = _Replay.of(days, teach: habits == null ? known : null);
  final panel = replay.panel(today, today.length, known);
  final beliefs = known._beliefs(panel);
  final order = [for (var i = 0; i < beliefs.length; i++) i]
    ..sort((a, b) {
      final order = beliefs[b].compareTo(beliefs[a]);
      // List.sort is not stable, so ties are settled by who came first.
      return order != 0 ? order : a.compareTo(b);
    });
  return [for (final i in order) panel.candidates[i]];
}

/// The lifter's usual jump between weights, or null when it cannot be told.
int? _usualStep(Set<int> weights) {
  final sorted = weights.where((weight) => weight > 0).toList()..sort();
  final gaps = <int, int>{};
  for (var i = 1; i < sorted.length; i++) {
    final gap = sorted[i] - sorted[i - 1];
    // Smaller gaps come from converting between pounds and kilograms.
    if (gap >= _weightScale ~/ 2) gaps[gap] = (gaps[gap] ?? 0) + 1;
  }
  int? step;
  gaps.forEach((gap, count) {
    final most = gaps[step] ?? 0;
    if (count > most || (count == most && gap < step!)) step = gap;
  });
  return step;
}

typedef _Pick = ({_Set set, CoachReason reason});

/// Lays double progression over the forecast: work up through the rep range,
/// then add weight and start the range again. Rules speak only at the first
/// working set, or when today's last set missed the range; between those the
/// forecast stands, as far as it is within reach.
List<_Pick> _coach(
  NextSetQuery query,
  List<_Day> days,
  List<_Set> today,
  List<_Set> ranked,
) {
  final weights = {
    for (final day in days)
      for (final set in day.sets) set.weight,
    for (final set in today) set.weight,
  };
  final loads = _Loads(query, weights);
  final last = days.lastOrNull?.sets;
  final lastHere = last == null ? null : _at(last, today.length);

  final range = _repRange(query);
  final possible = ranked.where((set) => loads.canMake(set.weight));
  if (range == null) {
    return [
      for (final set in possible)
        (set: set, reason: _reason(set, lastHere, today, loads)),
    ];
  }

  final (low, high) = range;
  final rested =
      last != null &&
      query.date.difference(days.last.date).inHours / 24 >= _longBreakDays;
  final reach = _Reach(loads, days, today, rested: rested);
  _Pick? rule;
  _Set? extraRep;
  var hardest = -1; // The heaviest weight still worth offering, if limited.
  if (rested && today.isEmpty) {
    rule = (
      set: _eased(last.first, low, high, loads, reach),
      reason: CoachReason.easeIn,
    );
  } else if (!rested &&
      last != null &&
      today.length == loads.firstHardest(last)) {
    final top = last[today.length];
    final work = last.where((set) => set.weight == top.weight);
    if (work.every((set) => set.reps >= high)) {
      final harder = loads.harder(top.weight);
      rule = harder == null || reach.most(harder) < low
          ? (
              set: _Set.of(top.weight, top.reps + 1),
              reason: CoachReason.addReps,
            )
          : (set: _Set.of(harder, low), reason: CoachReason.addWeight);
    } else {
      if (work.every((set) => set.reps < low)) {
        rule = _backOff(top.weight, low, loads, reach);
      }
      if (top.reps < high) extraRep = _Set.of(top.weight, top.reps + 1);
    }
  } else if (today.lastOrNull case final done?) {
    // A planned drop or ramp already in the forecast needs no correction.
    final next = rested ? done.weight : ranked.first.weight;
    if (done.reps < low && !loads.isHarder(done.weight, next)) {
      // Today's set says more about today than last time does.
      final now = _Reach(loads, const [], [done], rested: false);
      rule = _backOff(done.weight, low, loads, now);
      hardest = done.weight;
    } else if (done.reps >= high + _farAboveRange &&
        !loads.isHarder(next, done.weight)) {
      final harder = loads.harder(done.weight);
      if (harder != null && reach.most(harder) >= low) {
        rule = (set: _Set.of(harder, low), reason: CoachReason.addWeight);
      }
    }
  }

  final picks = <_Set, _Pick>{};
  void add(_Set set, [CoachReason? reason]) => picks.putIfAbsent(
    set,
    () => (set: set, reason: reason ?? _reason(set, lastHere, today, loads)),
  );
  if (rule != null) add(rule.set, rule.reason);
  // After a break, today is the better guide to what comes next.
  for (final set in [if (rested) ...today.reversed.take(1), ...possible]) {
    if (picks.length == 3) break;
    if (hardest >= 0 && loads.isHarder(set.weight, hardest)) continue;
    final fitted = reach.fit(set, low, high);
    if (fitted != null) add(fitted);
  }
  if (picks.isEmpty) add(today.lastOrNull ?? last!.first);

  // Reps either side of the first choice, when little else is within reach.
  final best = picks.values.first;
  for (final change in days.isEmpty ? const <int>[] : const [1, -1, 2]) {
    if (picks.length == 3) break;
    final set = best.set.plus(0, change);
    if (set == null ||
        set.reps > reach.most(set.weight) ||
        (set.weight > 0 && set.reps > high) ||
        (change < 0 && set.reps < low)) {
      continue;
    }
    add(set, set.weight == lastHere?.weight ? null : best.reason);
  }

  // One of the three is always a step forward from last time.
  if (extraRep != null &&
      !picks.keys.any(
        (set) =>
            loads.isHarder(set.weight, extraRep!.weight) ||
            (set.weight == extraRep.weight && set.reps >= extraRep.reps),
      )) {
    if (picks.length == 3) picks.remove(picks.keys.last);
    add(extraRep);
  }
  return picks.values.toList();
}

/// An easier way back in after a long break, starting from [first], the first
/// set last time: about a tenth lighter, and lighter still if that is what it
/// takes to be in the range.
_Set _eased(_Set first, int low, int high, _Loads loads, _Reach reach) {
  var weight = loads.eased(first.weight);
  // With no lighter weight to go to, ease in with fewer reps.
  if (weight == null) {
    return _Set.of(first.weight, math.min(low, first.reps));
  }
  while (reach.reps(weight!) < low) {
    final lighter = loads.easier(weight);
    if (lighter == null) break;
    weight = lighter;
  }
  final reps = math.min(first.reps.clamp(low, high), reach.reps(weight));
  return _Set.of(weight, math.max(1, reps));
}

/// The nearest easier weight that should bring the lifter back into the range,
/// or null when there is none.
_Pick? _backOff(int from, int low, _Loads loads, _Reach reach) {
  for (
    var weight = loads.easier(from);
    weight != null;
    weight = loads.easier(weight)
  ) {
    if (reach.reps(weight) + 1 >= low) {
      return (set: _Set.of(weight, low), reason: CoachReason.backOff);
    }
  }
  return null;
}

/// What the lifter should be able to do, judging by their last few days.
class _Reach {
  _Reach(this._loads, List<_Day> days, List<_Set> today, {required bool rested})
    : _today = today,
      _recent = [
        for (final day in days.skip(math.max(0, days.length - _recentDays)))
          ...day.sets,
      ],
      _lost = rested ? _breakReduction : 0;

  final _Loads _loads;
  final List<_Set> _recent;
  final List<_Set> _today;

  /// The share of strength a long break is taken to cost.
  final double _lost;

  /// The reps to expect at [weight]: the best that any recent set points to.
  int reps(int weight) =>
      math.max(_best(_recent, weight, _lost), _best(_today, weight, 0));

  int _best(List<_Set> sets, int weight, double lost) {
    var best = 0.0;
    for (final set in sets) {
      final double reps;
      if (_loads.assisted) {
        final steps =
            _loads.stepsEasier(weight, set.weight) - (lost > 0 ? 1 : 0);
        reps = set.reps + steps * _repsPerAssistedStep;
      } else if (weight == 0) {
        reps = set.reps * (1 - lost);
      } else {
        final most = set.weight * (1 + set.reps / _repsPerWeight) * (1 - lost);
        reps = _repsPerWeight * (most / weight - 1);
      }
      best = math.max(best, reps);
    }
    // The small addition is for rounding: 11.9999 reps are 12.
    return (best + 0.001).floor();
  }

  /// The most reps worth offering at [weight]. Reps really done there, today if
  /// possible, count for more than an estimate from other weights.
  int most(int weight) =>
      math.min(reps(weight), _done(weight) ?? _repScale) + _repStretch;

  int? _done(int weight) {
    for (final sets in [_today, _recent]) {
      final here = sets.where((set) => set.weight == weight);
      if (here.isNotEmpty) return here.map((set) => set.reps).reduce(math.max);
    }
    return null;
  }

  /// [set] moved towards the range by a rep or two at most, or null when it is
  /// out of reach, or below the range and well short of what was done there.
  _Set? fit(_Set set, int low, int high) {
    var reps = set.reps;
    if (reps < low) reps = math.min(low, reps + _repStretch);
    // Reps are the only way to progress without weight, so they may go over.
    if (set.weight > 0) reps = math.min(reps, high);
    final most = this.most(set.weight);
    if (reps > most) {
      if (most < low) return null;
      reps = most;
    }
    if (reps < low && reps < (_done(set.weight) ?? 0) - _repStretch) {
      return null;
    }
    return _Set.of(set.weight, reps);
  }
}

/// The rep range, tidied: one end may be missing, and a range entered backwards
/// is turned round. Null when there is none to follow.
(int, int)? _repRange(NextSetQuery query) {
  final ends = [
    for (final reps in [query.repMin, query.repMax])
      if (reps != null && reps >= 1 && reps < _repScale - 1) reps,
  ]..sort();
  return ends.isEmpty ? null : (ends.first, ends.last);
}

/// Describes a forecast set by how it compares with last time and with the set
/// just done.
CoachReason _reason(_Set set, _Set? lastHere, List<_Set> today, _Loads loads) {
  if (set == today.lastOrNull || lastHere == null) {
    return CoachReason.followToday;
  }
  if (set == lastHere) return CoachReason.repeat;
  if (set.weight == lastHere.weight && set.reps > lastHere.reps) {
    return CoachReason.addReps;
  }
  if (today.isNotEmpty) return CoachReason.followToday;
  if (set.weight == lastHere.weight) return CoachReason.repeat;
  return loads.isHarder(set.weight, lastHere.weight)
      ? CoachReason.addWeight
      : CoachReason.backOff;
}

/// Which weights this lifter can make, and which way is harder.
class _Loads {
  _Loads(NextSetQuery query, this._used)
    : _assisted = query.assisted,
      _stepIsKnown = _givenStep(query) != null,
      _step = _givenStep(query) ?? _usualStep(_used) ?? _plateStep(_used);

  final Set<int> _used;
  final bool _assisted;
  final bool _stepIsKnown;
  final int? _step;

  static int? _givenStep(NextSetQuery query) {
    final step = query.weightStep ?? 0;
    if (!(step > 0 && step < _heaviest)) return null;
    final scaled = (step * _weightScale).round();
    return scaled > 0 ? scaled : null;
  }

  /// A weight used before, or a whole number of steps from one.
  bool canMake(int weight) =>
      _used.contains(weight) ||
      (_step != null &&
          _used.any((used) => used > 0 && (weight - used) % _step == 0));

  bool isHarder(int a, int b) => _assisted ? a < b : a > b;

  /// Where the hardest weight first appears in [sets].
  int firstHardest(List<_Set> sets) {
    var best = 0;
    for (var i = 1; i < sets.length; i++) {
      if (isHarder(sets[i].weight, sets[best].weight)) best = i;
    }
    return best;
  }

  bool get assisted => _assisted;

  int? harder(int weight) => _move(weight, _assisted ? -1 : 1);
  int? easier(int weight) => _move(weight, _assisted ? 1 : -1);

  /// How many steps easier [a] is than [b].
  double stepsEasier(int a, int b) =>
      _step == null ? 0 : (_assisted ? a - b : b - a) / _step;

  /// About a tenth easier, by at least one step.
  int? eased(int weight) {
    final steps = _step == null
        ? 1
        : math.max(1, (weight * _breakReduction / _step).round());
    return _move(weight, _assisted ? steps : -steps);
  }

  /// [weight] moved by whole steps, or null when that is not a real or sensible
  /// load. Bodyweight has nothing to add to or take off.
  int? _move(int weight, int steps) {
    final step = _step;
    if (weight == 0 || step == null) return null;
    if (!_stepIsKnown && step > weight * _largestInferredJump) return null;
    final moved = weight + steps * step;
    return moved > 0 && moved < _heaviest * _weightScale ? moved : null;
  }
}

/// With a single weight to go on, the largest common plate step it is a
/// multiple of.
int? _plateStep(Set<int> weights) {
  final loaded = weights.where((weight) => weight > 0);
  if (loaded.isEmpty) return null;
  for (final step in const [5000, 2500, 1000]) {
    if (loaded.every((weight) => weight % step == 0)) return step;
  }
  return null;
}

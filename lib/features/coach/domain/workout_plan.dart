/// Fits a workout into the time the lifter has.
///
/// Plain Dart: no Flutter, Drift or clock, so it runs on the phone with no
/// signal, in command-line simulations and compiled to JavaScript. The same
/// input always gives the same plan. Nothing is remembered between workouts;
/// rotation comes only from [PlanExercise.missedInARow].
library;

import 'dart:math' as math;

// ---------------------------------------------------------------------------
// Time model. Every estimate goes through [estimateWorkout]. The defaults were
// checked against twelve timed workouts on the owner's paper sheets; `pace` then
// corrects them for each lifter.
// ---------------------------------------------------------------------------

/// Lifting and lowering once at a normal, controlled speed.
const planSecondsPerRep = 3.0;

/// Reps assumed when the plan gives no target.
const planDefaultReps = 10;

/// Around each set, outside the rest timer: set the load, get into position,
/// put the weight down and log it.
const planSetChangeoverSeconds = 20.0;

/// Swapping hands or legs in the middle of a left/right set.
const planSideChangeSeconds = 10.0;

/// Walking from one station to the partner's within a superset.
const planPartnerWalkSeconds = 10.0;

/// Finishing one exercise and setting up the next. It replaces the rest after
/// the last set, which overlaps with it.
const planMoveSeconds = 120.0;

/// From starting the workout to the first working set: getting to the rack
/// and a short warm-up.
const planDefaultSetup = Duration(minutes: 5);

// ---------------------------------------------------------------------------
// Choices. Only their relative size matters.
// ---------------------------------------------------------------------------

/// Trimming stops here; an exercise planned with one set keeps that one.
const planMinimumSets = 2;

/// After this many misses in a row an exercise goes ahead of everything else.
const planOverdueMisses = 2;

/// How much more an exercise counts after a single miss.
const _missedOnceFactor = 2.2;

/// The opening exercise and heavy lifts count this much more.
const _openingFactor = 2.5;
const _heavyFactor = 1.25;

/// Doing an exercise at all is worth this many sets, on top of its sets, so
/// sets are trimmed before exercises are dropped.
const _presenceValue = 1.0;

/// A new pairing is a small nuisance: two stations to hold in a busy gym.
const _newPairCost = 0.5;

/// Prefer pairing neighbours over exercises far apart on the sheet.
const _pairDistanceCost = 0.02;

/// Rest this long together with a low rep target marks a heavy main lift.
const _heavyRestSeconds = 150;
const _heavyRepMin = 8;

/// Resolution of the search. Block times are rounded up, so a plan can never
/// come out longer than the time available.
const _slotSeconds = 5;

/// One exercise as the template has it, plus what the history says about it.
class PlanExercise {
  const PlanExercise({
    required this.id,
    required this.name,
    required this.orderLabel,
    required this.sets,
    required this.restSeconds,
    this.supersetGroup,
    this.isUnilateral = false,
    this.repMin,
    this.repMax,
    this.durationSeconds,
    this.category,
    this.missedInARow = 0,
    this.secondsPerSet,
    this.setsDone = 0,
  });

  final String id;
  final String name;
  final String orderLabel;
  final int sets;
  final int restSeconds;
  final String? supersetGroup;
  final bool isUnilateral;
  final int? repMin;
  final int? repMax;

  /// A timed hold, per side for left/right exercises.
  final int? durationSeconds;

  /// The catalog category name (`push`, `pull`, `legs`, ...). Without one, an
  /// exercise is never newly paired.
  final String? category;

  /// How many of the latest workouts from this template skipped it entirely.
  final int missedInARow;

  /// Observed work plus changeover for one whole set (both sides), without
  /// rest. Replaces the built-in guess.
  final double? secondsPerSet;

  /// Sets already completed when a workout is refitted while under way. They
  /// come before [sets], which then counts only what is still to do.
  final int setsDone;
}

/// The main thing that happened to an exercise. [PlannedExercise.reason]
/// lists everything when more than one applies.
enum PlanChange { asPlanned, movedUp, fewerSets, paired, leftOut }

class PlannedExercise {
  const PlannedExercise({
    required this.source,
    required this.sets,
    this.supersetGroup,
    this.change = PlanChange.asPlanned,
    this.reason = '',
  });

  final PlanExercise source;

  /// Sets to do today; zero when left out.
  final int sets;

  /// The template's group, or a new `coach-N` group when newly paired.
  final String? supersetGroup;
  final PlanChange change;

  /// Machine-readable, joined with `+`; empty when nothing changed:
  /// `missed:N`, `with:ID` (moved along with its superset partner),
  /// `paired:ID`, `sets:FROM>TO`, `no_time`.
  final String reason;
}

class WorkoutPlan {
  const WorkoutPlan({
    required this.included,
    required this.leftOut,
    required this.estimate,
  });

  /// In the order to do them.
  final List<PlannedExercise> included;

  /// In template order.
  final List<PlannedExercise> leftOut;
  final Duration estimate;
}

/// How long [exercises] take, from starting the workout to the last set.
///
/// Exercises sharing a superset group rotate one set at a time, as the session
/// screen does. Each lifter's rest still has to pass before the same exercise
/// comes round again, but the partner's set and the walk count towards it.
/// [pace] scales everything: 1.2 means this lifter takes 20% longer.
Duration estimateWorkout(
  List<PlannedExercise> exercises, {
  double pace = 1.0,
  Duration setup = planDefaultSetup,
}) {
  final blocks = <List<PlannedExercise>>[];
  final byGroup = <String, List<PlannedExercise>>{};
  for (final exercise in exercises) {
    if (exercise.sets <= 0) continue;
    final group = _groupOf(exercise.supersetGroup);
    final existing = group == null ? null : byGroup[group];
    if (existing != null) {
      existing.add(exercise);
      continue;
    }
    final block = [exercise];
    blocks.add(block);
    if (group != null) byGroup[group] = block;
  }
  if (blocks.isEmpty) return Duration.zero;
  var seconds = setup.inMilliseconds / 1000;
  for (final block in blocks) {
    seconds += _blockSeconds(
      [for (final e in block) e.source],
      [for (final e in block) e.sets],
    );
  }
  seconds += planMoveSeconds * (blocks.length - 1);
  return Duration(seconds: (seconds * _safePace(pace) - 1e-6).ceil());
}

/// This lifter's own time factor from earlier workouts, oldest first.
///
/// Each estimate must be for the sets actually done, made with a pace of 1.
/// A workout left open for hours says nothing about pace and is ignored; one
/// closed somewhat late is outvoted by the median, and with an even count the
/// lower middle value counts, because forgetting to press Finish only ever
/// makes a workout look longer. With few workouts the answer stays near 1:
/// one moves it a third of the way, two move it half way.
double learnPace(List<({Duration actual, Duration estimate})> past) {
  final ratios = <double>[
    for (final workout in past)
      if (workout.actual > Duration.zero && workout.estimate > Duration.zero)
        workout.actual.inMilliseconds / workout.estimate.inMilliseconds,
  ].where((ratio) => ratio >= 0.4 && ratio <= 2.5).toList();
  // Lifters change; the latest ten usable workouts are enough.
  final recent = ratios.sublist(math.max(0, ratios.length - 10))..sort();
  if (recent.isEmpty) return 1;
  final median = recent[(recent.length - 1) ~/ 2];
  final trust = recent.length / (recent.length + 2);
  return math.pow(median, trust).toDouble().clamp(0.6, 1.8);
}

/// Today's pace for refitting a workout that is under way: [usual], moved
/// towards how long the sets done so far really took. The longer the measured
/// stretch, the more it counts: after ten minutes as much as every earlier
/// workout together. Nonsense, such as a stretch with a long phone call or
/// sets logged all at once, is ignored as in [learnPace].
double paceToday(
  double usual, {
  required Duration actual,
  required Duration estimate,
}) {
  if (estimate <= Duration.zero) return usual;
  final ratio = actual.inMilliseconds / estimate.inMilliseconds;
  if (ratio < 0.4 || ratio > 2.5) return usual;
  final trust = estimate.inSeconds / (estimate.inSeconds + 600);
  return (math.pow(usual, 1 - trust) * math.pow(ratio, trust)).toDouble().clamp(
    0.6,
    1.8,
  );
}

/// Fits [template] into [available], or only estimates it when that is null.
///
/// In this order of importance the plan
/// 1. stays within the time, unless not even one exercise fits;
/// 2. includes what was missed twice or more in a row, longest first, right
///    after the opening exercise;
/// 3. keeps the most valuable work: early and heavy exercises count more, the
///    first two sets of an exercise more than later ones, and something missed
///    last time more than something done;
/// 4. pairs two single exercises only when that saves work from being cut.
///
/// A superset stays whole, or is left out whole, unless the whole of it could
/// not fit even on its own. Otherwise the template's order is kept.
///
/// With [underWay], [template] is what is left of a workout: the order stays
/// exactly as it is, nothing is newly paired, supersets lose whole rounds, and
/// an exercise with [PlanExercise.setsDone] may lose all its remaining sets.
/// [openingAhead] then says whether the opening exercise is still to come.
WorkoutPlan planWorkout(
  List<PlanExercise> template, {
  Duration? available,
  double pace = 1.0,
  Duration setup = planDefaultSetup,
  bool underWay = false,
  bool openingAhead = true,
}) {
  final unchanged = [
    for (final exercise in template)
      PlannedExercise(
        source: exercise,
        sets: exercise.sets,
        supersetGroup: exercise.supersetGroup,
      ),
  ];
  final full = estimateWorkout(unchanged, pace: pace, setup: setup);
  final overdue =
      !underWay && template.any((e) => e.missedInARow >= planOverdueMisses);
  if (template.isEmpty ||
      available == null ||
      (full <= available && !overdue)) {
    return WorkoutPlan(included: unchanged, leftOut: const [], estimate: full);
  }

  final planner = _Planner(
    template,
    underWay: underWay,
    openingAhead: openingAhead,
  );
  final List<_Choice> chosen;
  if (full <= available) {
    chosen = [
      for (final block in planner.blocks)
        _Choice(block, block.members, [
          for (final i in block.members) template[i].sets,
        ], 0),
    ];
  } else {
    // The time the blocks themselves may take. Each block is charged one move,
    // so one move too many is given back here.
    final budget =
        available.inSeconds / _safePace(pace) -
        setup.inMilliseconds / 1000 +
        planMoveSeconds;
    chosen = planner.choose(budget);
  }
  final (included, leftOut) = planner.arrange(chosen);
  return WorkoutPlan(
    included: included,
    leftOut: leftOut,
    estimate: estimateWorkout(included, pace: pace, setup: setup),
  );
}

double _safePace(double pace) =>
    pace.isFinite && pace > 0 ? pace.clamp(0.25, 4.0) : 1.0;

String? _groupOf(String? group) =>
    group == null || group.trim().isEmpty ? null : group;

/// One set without its rest.
double _setSeconds(PlanExercise e) {
  final observed = e.secondsPerSet;
  if (observed != null && observed.isFinite && observed > 0) return observed;
  final double oneSide;
  final hold = e.durationSeconds;
  if (hold != null && hold > 0) {
    oneSide = hold.toDouble();
  } else {
    final low = e.repMin ?? e.repMax ?? planDefaultReps;
    final high = e.repMax ?? e.repMin ?? planDefaultReps;
    oneSide = (low + high) / 2 * planSecondsPerRep;
  }
  return planSetChangeoverSeconds +
      (e.isUnilateral ? 2 * oneSide + planSideChangeSeconds : oneSide);
}

/// One exercise or superset, from its first set to the end of its last.
double _blockSeconds(List<PlanExercise> members, List<int> sets) {
  final rounds = sets.fold(0, math.max);
  var total = 0.0;
  for (var round = 1; round <= rounds; round++) {
    var active = 0;
    var working = 0.0;
    for (var i = 0; i < members.length; i++) {
      if (sets[i] < round) continue;
      active++;
      working += _setSeconds(members[i]);
    }
    if (active > 1) working += active * planPartnerWalkSeconds;
    total += working;
    // What is left of the longest rest once the partners have had their turn.
    var idle = 0.0;
    for (var i = 0; i < members.length; i++) {
      if (sets[i] <= round) continue;
      final partners = active > 1 ? working - _setSeconds(members[i]) : 0.0;
      idle = math.max(idle, members[i].restSeconds - partners);
    }
    total += idle;
  }
  return total;
}

bool _isHeavy(PlanExercise e) =>
    e.durationSeconds == null &&
    e.restSeconds >= _heavyRestSeconds &&
    (e.repMin ?? e.repMax ?? planDefaultReps) <= _heavyRepMin;

/// Categories that tire the same muscles, so one spoils the other's rest.
const _overlapping = {
  'push': {'shoulders', 'arms'},
  'pull': {'arms'},
  'shoulders': {'push'},
  'arms': {'push', 'pull'},
};

bool _mayPair(PlanExercise a, PlanExercise b) {
  final first = a.category?.trim().toLowerCase() ?? '';
  final second = b.category?.trim().toLowerCase() ?? '';
  if (first.isEmpty || second.isEmpty || first == second) return false;
  if (_overlapping[first]?.contains(second) ?? false) return false;
  final heavyA = _isHeavy(a);
  final heavyB = _isHeavy(b);
  if (heavyA && heavyB) return false;
  if (heavyA || heavyB) {
    // A heavy lift needs a partner known to leave it fresh. Core work before
    // a heavy squat or deadlift takes away the bracing it depends on.
    const unclear = {'other', 'cardio'};
    if (unclear.contains(first) || unclear.contains(second)) return false;
    if (first == 'core' && heavyB && second == 'legs') return false;
    if (second == 'core' && heavyA && first == 'legs') return false;
  }
  return true;
}

/// Exercises done together: one alone, a superset, or a new pair.
class _Block {
  _Block(this.members, {this.isNewPair = false});

  /// Template positions, ascending.
  final List<int> members;
  final bool isNewPair;
}

/// A block with the sets to do, for part of its members in rare cases.
class _Choice {
  _Choice(this.block, this.members, this.sets, this.value);

  final _Block block;
  final List<int> members;
  final List<int> sets;
  final double value;
}

class _Planner {
  _Planner(this.template, {this.underWay = false, this.openingAhead = true}) {
    final byGroup = <String, _Block>{};
    for (var i = 0; i < template.length; i++) {
      final group = _groupOf(template[i].supersetGroup);
      final existing = group == null ? null : byGroup[group];
      if (existing != null) {
        existing.members.add(i);
        continue;
      }
      final block = _Block([i]);
      blocks.add(block);
      if (group != null) byGroup[group] = block;
    }
    weights = [for (var i = 0; i < template.length; i++) _weight(i)];
  }

  final List<PlanExercise> template;
  final bool underWay;
  final bool openingAhead;
  final List<_Block> blocks = [];
  late final List<double> weights;

  /// From 2 at the top of the sheet down to 1 at the end, more for heavy lifts
  /// and most for the opening exercise, which the workout is built around.
  double _weight(int i) {
    final last = template.length - 1;
    var weight = last == 0 ? 2.0 : 2 - i / last;
    if (_isHeavy(template[i])) weight *= _heavyFactor;
    if (i == 0 && openingAhead) weight *= _openingFactor;
    if (_missed(i) > 0) weight *= _missedOnceFactor;
    return weight;
  }

  /// One set today is enough for an exercise not to be missed again.
  int _missed(int i) => template[i].setsDone > 0 ? 0 : template[i].missedInARow;

  /// Large enough to outweigh every ordinary consideration, and growing with
  /// each miss so that nothing can be passed over for ever.
  double _overdueValue(int i) {
    final missed = _missed(i);
    if (missed < planOverdueMisses) return 0;
    return 1000.0 * math.pow(4, math.min(missed, 12) - planOverdueMisses);
  }

  /// The first two sets do most of the good; each later one adds less.
  double _valueOf(int i, int sets) {
    final done = template[i].setsDone;
    var value = done > 0 ? 0.0 : _presenceValue;
    for (var set = done + 1; set <= done + sets; set++) {
      value += switch (set) {
        <= 2 => 1.0,
        3 => 0.8,
        4 => 0.5,
        _ => 0.3,
      };
    }
    // An opening lift cut off after one set would waste its warm-up.
    final secondSet =
        i == 0 && openingAhead && done > 0 && done + sets >= planMinimumSets;
    return weights[i] * value + _overdueValue(i) + (secondSet ? 500 : 0);
  }

  int _minimum(int i) => template[i].setsDone > 0
      ? 0
      : math.min(template[i].sets, planMinimumSets);

  int _slots(List<int> members, List<int> sets) =>
      ((_blockSeconds([for (final i in members) template[i]], sets) +
                  planMoveSeconds) /
              _slotSeconds)
          .ceil();

  /// Every sensible number of sets for [members].
  Iterable<List<int>> _setChoices(List<int> members) sync* {
    if (underWay && members.length > 1) {
      // Partners stop after the same round, so neither goes on alone.
      final most = members
          .map((i) => template[i].setsDone + template[i].sets)
          .reduce(math.max);
      for (var last = most; last >= 0; last--) {
        yield [
          for (final i in members)
            (last - template[i].setsDone).clamp(_minimum(i), template[i].sets),
        ];
      }
      return;
    }
    var combinations = 1;
    for (final i in members) {
      combinations *= template[i].sets - _minimum(i) + 1;
      if (combinations > 64) break;
    }
    if (combinations > 64) {
      // A long circuit: trim whole rounds from the end.
      final most = members.map((i) => template[i].sets).reduce(math.max);
      for (var cap = most; cap >= math.min(most, planMinimumSets); cap--) {
        yield [for (final i in members) math.min(template[i].sets, cap)];
      }
      return;
    }
    final sets = [for (final i in members) template[i].sets];
    while (true) {
      yield List.of(sets);
      var at = members.length - 1;
      while (at >= 0 && sets[at] == _minimum(members[at])) {
        sets[at] = template[members[at]].sets;
        at--;
      }
      if (at < 0) return;
      sets[at]--;
    }
  }

  /// The ways to do [block] within [capacity], without dominated ones.
  List<(int, _Choice)> _options(_Block block, int capacity) {
    final memberLists = [block.members];
    if (block.members.length > 1 &&
        !block.isNewPair &&
        _slots(block.members, [for (final i in block.members) _minimum(i)]) >
            capacity) {
      // The whole superset cannot fit even alone: keep its best part.
      final ranked = List.of(block.members)
        ..sort((a, b) {
          final byValue = _valueOf(
            b,
            _minimum(b),
          ).compareTo(_valueOf(a, _minimum(a)));
          return byValue != 0 ? byValue : a.compareTo(b);
        });
      for (var count = ranked.length - 1; count > 1; count--) {
        memberLists.add(ranked.sublist(0, count)..sort());
      }
      for (final i in ranked) {
        memberLists.add([i]);
      }
    }
    final all = <(int, _Choice)>[];
    for (final members in memberLists) {
      for (final sets in _setChoices(members)) {
        final slots = _slots(members, sets);
        if (slots > capacity) continue;
        var value = 0.0;
        for (var k = 0; k < members.length; k++) {
          value += _valueOf(members[k], sets[k]);
        }
        if (block.isNewPair) {
          final apart = block.members.last - block.members.first;
          value -= _newPairCost + _pairDistanceCost * apart;
        }
        all.add((slots, _Choice(block, members, sets, value)));
      }
    }
    return [
      for (final (slots, choice) in all)
        if (!all.any(
          (other) =>
              other.$1 <= slots &&
              other.$2.value >= choice.value &&
              (other.$1 < slots || other.$2.value > choice.value),
        ))
          (slots, choice),
    ];
  }

  /// The best choice for each block that fits, by exact search over time.
  (double, List<_Choice>) _fill(
    List<_Block> from,
    int capacity,
    Map<_Block, List<(int, _Choice)>> cache,
  ) {
    var best = List<double>.filled(capacity + 1, 0);
    final taken = <List<_Choice?>>[];
    final cost = <_Choice, int>{};
    for (final block in from) {
      final options = cache[block] ??= _options(block, capacity);
      final next = List.of(best);
      final pick = List<_Choice?>.filled(capacity + 1, null);
      for (final (slots, choice) in options) {
        cost[choice] = slots;
        for (var c = slots; c <= capacity; c++) {
          final value = best[c - slots] + choice.value;
          if (value > next[c] + 1e-9) {
            next[c] = value;
            pick[c] = choice;
          }
        }
      }
      best = next;
      taken.add(pick);
    }
    final chosen = <_Choice>[];
    var left = capacity;
    for (var b = from.length - 1; b >= 0; b--) {
      final choice = taken[b][left];
      if (choice == null) continue;
      chosen.add(choice);
      left -= cost[choice]!;
    }
    return (best[capacity], chosen.reversed.toList());
  }

  List<_Choice> choose(double budgetSeconds) {
    final capacity = (budgetSeconds / _slotSeconds + 1e-9).floor();
    if (capacity > 0) {
      final cache = <_Block, List<(int, _Choice)>>{};
      var current = blocks;
      var (value, chosen) = _fill(current, capacity, cache);
      // Add the pairing that helps most, until none does.
      final pairs = <(int, int), _Block>{};
      while (!underWay) {
        List<_Block>? better;
        final singles = [
          for (final block in current)
            if (block.members.length == 1) block,
        ];
        for (var a = 0; a < singles.length; a++) {
          for (var b = a + 1; b < singles.length; b++) {
            final i = singles[a].members.single;
            final j = singles[b].members.single;
            if (!_mayPair(template[i], template[j])) continue;
            final pair = pairs[(i, j)] ??= _Block([i, j], isNewPair: true);
            final trial = [
              for (final block in current)
                if (block == singles[a])
                  pair
                else if (block != singles[b])
                  block,
            ];
            final (trialValue, trialChosen) = _fill(trial, capacity, cache);
            if (trialValue > value + 1e-6) {
              value = trialValue;
              chosen = trialChosen;
              better = trial;
            }
          }
        }
        if (better == null) break;
        current = better;
      }
      if (chosen.isNotEmpty) return chosen;
    }
    // Not even one exercise fits: offer the shortest.
    var shortest = 0;
    int fewest(int i) => math.max(1, _minimum(i));
    int slots(int i) => _slots([i], [fewest(i)]);
    for (var i = 1; i < template.length; i++) {
      if (slots(i) < slots(shortest)) shortest = i;
    }
    final block = blocks.firstWhere((b) => b.members.contains(shortest));
    return [
      _Choice(block, [shortest], [fewest(shortest)], 0),
    ];
  }

  (List<PlannedExercise>, List<PlannedExercise>) arrange(List<_Choice> chosen) {
    bool isOverdue(_Choice c) =>
        !underWay &&
        c.members.any((i) => template[i].missedInARow >= planOverdueMisses);
    // The opening exercise keeps its place, because it needs the freshest
    // legs and arms; overdue work comes straight after it.
    final byTemplate = List.of(chosen)
      ..sort((a, b) => a.members.first.compareTo(b.members.first));
    final opening = byTemplate.take(1);
    final rest = byTemplate.skip(1);
    final ordered = [
      ...opening,
      ...rest.where(isOverdue),
      ...rest.where((c) => !isOverdue(c)),
    ];

    final usedGroups = {for (final e in template) e.supersetGroup};
    var newGroups = 0;
    String newGroup() {
      String name;
      do {
        name = 'coach-${++newGroups}';
      } while (usedGroups.contains(name));
      return name;
    }

    final included = <PlannedExercise>[];
    // Only work under way can be left with no more sets.
    bool stops(_Choice c, int k) =>
        c.sets[k] == 0 && template[c.members[k]].setsDone > 0;
    final present = <int>{
      for (final c in chosen)
        for (var k = 0; k < c.members.length; k++)
          if (!stops(c, k)) c.members[k],
    };
    for (var at = 0; at < ordered.length; at++) {
      final choice = ordered[at];
      // It goes ahead of something the sheet has first, whether that comes
      // later today or is left out.
      final placed = {for (final c in ordered.take(at)) ...c.members};
      final movedUp =
          isOverdue(choice) &&
          Iterable<int>.generate(
            choice.members.first,
          ).any((i) => !placed.contains(i));
      final group = choice.block.isNewPair ? newGroup() : null;
      for (var k = 0; k < choice.members.length; k++) {
        if (stops(choice, k)) continue;
        final i = choice.members[k];
        final source = template[i];
        final reasons = <String>[];
        PlanChange? change;
        if (movedUp) {
          change = PlanChange.movedUp;
          if (source.missedInARow >= planOverdueMisses) {
            reasons.add('missed:${source.missedInARow}');
          } else {
            final cause = choice.members.firstWhere(
              (m) => template[m].missedInARow >= planOverdueMisses,
            );
            reasons.add('with:${template[cause].id}');
          }
        }
        if (group != null) {
          change ??= PlanChange.paired;
          reasons.add('paired:${template[choice.members[1 - k]].id}');
        }
        if (choice.sets[k] < source.sets) {
          change ??= PlanChange.fewerSets;
          reasons.add('sets:${source.sets}>${choice.sets[k]}');
        }
        included.add(
          PlannedExercise(
            source: source,
            sets: choice.sets[k],
            supersetGroup: group ?? source.supersetGroup,
            change: change ?? PlanChange.asPlanned,
            reason: reasons.join('+'),
          ),
        );
      }
    }

    final leftOut = <PlannedExercise>[];
    for (var i = 0; i < template.length; i++) {
      if (present.contains(i)) continue;
      leftOut.add(
        PlannedExercise(
          source: template[i],
          sets: 0,
          supersetGroup: template[i].supersetGroup,
          change: PlanChange.leftOut,
          reason: 'no_time',
        ),
      );
    }
    return (included, leftOut);
  }
}

// Runs the next-set coach over training logs and writes its suggestions, for a
// separate scorer to compare with what each lifter really did.
//
//   dart run tool/score_next_set.dart LOGS.jsonl PREDICTIONS.jsonl
//       [--no-habits] [--timing]
//
// Input: one person per line, {"person", "days": [{"date", "exercises":
// [{"name", "sets": [{"w", "r", "warmup"}],
// "repMin"?, "repMax"?, "assisted"?}]}]}.
// Output: one set per line, {"person", "date", "exercise", "set", "s":
// [[weight, reps], ...]}, best first, weight 0 meaning none.
//
// Each suggestion is asked for exactly as the app would, from the person's
// earlier days and the sets already done that day. A rep range is passed when
// the log records one; without it this measures the forecast alone and not the
// progression rules.
import 'dart:convert';
import 'dart:io';

import 'package:quadrille/features/coach/domain/coach_models.dart';
import 'package:quadrille/features/coach/domain/next_set.dart';

Future<void> main(List<String> arguments) async {
  final options = arguments.where((a) => a.startsWith('--')).toSet();
  final paths = arguments.where((a) => !a.startsWith('--')).toList();
  if (paths.length != 2 ||
      options.difference({'--no-habits', '--timing'}).isNotEmpty) {
    stderr.writeln(
      'Usage: score_next_set.dart LOGS.jsonl PREDICTIONS.jsonl '
      '[--no-habits] [--timing]',
    );
    exitCode = 64;
    return;
  }
  final useHabits = !options.contains('--no-habits');
  final times = <int>[];

  final output = File(paths[1]).openWrite();
  for (final line in File(paths[0]).readAsLinesSync()) {
    if (line.trim().isEmpty) continue;
    final person = jsonDecode(line) as Map<String, dynamic>;
    final days = (person['days'] as List<dynamic>).cast<Map<String, dynamic>>();
    // The order of days is part of the rule, so it is not taken on trust.
    days.sort((a, b) => (a['date'] as String).compareTo(b['date'] as String));

    final histories = <String, List<CoachExerciseDay>>{};
    final habits = useHabits ? LifterHabits() : null;
    for (final day in days) {
      final dateText = day['date'] as String;
      final date = DateTime.parse('${dateText.substring(0, 10)}T00:00:00Z');
      final done = <String, CoachExerciseDay>{};
      for (final exercise
          in (day['exercises'] as List<dynamic>).cast<Map<String, dynamic>>()) {
        final name = exercise['name'] as String;
        final sets = _workingSets(exercise['sets'] as List<dynamic>);
        if (sets.isEmpty) continue;
        final history = histories[name] ?? const [];
        for (var i = 0; i < sets.length && history.isNotEmpty; i++) {
          final query = NextSetQuery(
            history: history,
            today: sets.sublist(0, i),
            date: date,
            repMin: exercise['repMin'] as int?,
            repMax: exercise['repMax'] as int?,
            assisted: exercise['assisted'] == true,
          );
          final watch = Stopwatch()..start();
          final suggestions = suggestNextSet(query, habits: habits);
          times.add(watch.elapsedMicroseconds);
          output.writeln(
            jsonEncode({
              'person': person['person'],
              'date': dateText,
              'exercise': name,
              'set': i + 1,
              's': [
                for (final s in suggestions) [s.weight ?? 0, s.reps],
              ],
            }),
          );
        }
        done[name] = CoachExerciseDay(date: date, sets: sets);
      }
      // Only now that the day is over may anything be learned from it.
      done.forEach((name, day) {
        final history = histories.putIfAbsent(name, () => []);
        habits?.addDay(history, day);
        history.add(day);
      });
    }
  }
  await output.close();

  if (options.contains('--timing') && times.isNotEmpty) {
    times.sort();
    String at(double share) =>
        '${(times[((times.length - 1) * share).floor()] / 1000)} ms';
    stdout.writeln(
      '${times.length} calls: median ${at(.5)}, 99% ${at(.99)}, '
      'slowest ${at(1)}',
    );
  }
}

List<CoachSet> _workingSets(List<dynamic> sets) => [
  for (final set in sets.cast<Map<String, dynamic>>())
    if (set['warmup'] != true && ((set['r'] as num?) ?? 0) >= 1)
      CoachSet(
        weight: (set['w'] as num?)?.toDouble(),
        reps: (set['r'] as num).toInt(),
        rpe: (set['rpe'] as num?)?.toDouble(),
      ),
];

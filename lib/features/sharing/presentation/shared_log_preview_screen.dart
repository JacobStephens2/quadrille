import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/domain/enums.dart';
import '../../../core/formatting/compact_number.dart';
import '../log_sharing_consent.dart';
import '../log_sharing_coordinator.dart';
import '../log_sharing_providers.dart';

/// Shows the request that sharing sends for this Local profile, in words and
/// as the raw JSON. Both are made from the same payload.
class SharedLogPreviewScreen extends ConsumerStatefulWidget {
  const SharedLogPreviewScreen({super.key});

  @override
  ConsumerState<SharedLogPreviewScreen> createState() =>
      _SharedLogPreviewScreenState();
}

class _SharedLogPreviewScreenState
    extends ConsumerState<SharedLogPreviewScreen> {
  bool _raw = false;

  @override
  Widget build(BuildContext context) {
    final preview = ref.watch(sharedLogPreviewProvider);
    // Agreeing sends the consent too; a later update sends none.
    final agreed = !(ref.watch(logSharingStatusProvider)?.sharing ?? false);
    final log = preview.isLoading || preview.hasError ? null : preview.value;
    return Scaffold(
      appBar: AppBar(
        title: const Text('What is sent'),
        actions: [
          if (log != null)
            IconButton(
              tooltip: 'Copy the raw JSON',
              icon: const Icon(Icons.copy_outlined),
              onPressed: () => _copy(log, agreed: agreed),
            ),
        ],
      ),
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: SegmentedButton<bool>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: false, label: Text('In words')),
                  ButtonSegment(value: true, label: Text('Raw JSON')),
                ],
                selected: {_raw},
                onSelectionChanged: (choice) =>
                    setState(() => _raw = choice.first),
              ),
            ),
            Expanded(
              child: preview.hasError
                  ? const Center(child: Text('Could not read your workouts.'))
                  : log == null
                  ? const Center(child: CircularProgressIndicator())
                  : _raw
                  ? _RawLog(parts: rawBodyParts(log, agreed: agreed))
                  : _ReadableLog(log: log, agreed: agreed),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _copy(Map<String, dynamic> log, {required bool agreed}) async {
    final messenger = ScaffoldMessenger.of(context);
    var message = 'Copied';
    try {
      await Clipboard.setData(
        ClipboardData(text: jsonEncode(logSharingBody(log, agreed: agreed))),
      );
    } catch (_) {
      message = 'Could not copy';
    }
    if (mounted) messenger.showSnackBar(SnackBar(content: Text(message)));
  }
}

/// The exact request body, split between workouts so a long history can be
/// shown without laying it all out. Joined, the parts are what is sent.
List<String> rawBodyParts(Map<String, dynamic> log, {required bool agreed}) {
  final workouts = log['workouts'] as List;
  const mark = '"workouts":[';
  final shell = jsonEncode(
    logSharingBody({...log, 'workouts': const <Object>[]}, agreed: agreed),
  );
  final split = shell.indexOf(mark) + mark.length;
  return [
    shell.substring(0, split),
    for (final (i, workout) in workouts.indexed)
      '${jsonEncode(workout)}${i == workouts.length - 1 ? '' : ','}',
    shell.substring(split),
  ];
}

class _RawLog extends StatelessWidget {
  const _RawLog({required this.parts});

  final List<String> parts;

  @override
  Widget build(BuildContext context) => SelectionArea(
    child: ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      itemCount: parts.length,
      itemBuilder: (_, i) => Text(
        parts[i],
        style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
      ),
    ),
  );
}

class _ReadableLog extends StatelessWidget {
  const _ReadableLog({required this.log, required this.agreed});

  final Map<String, dynamic> log;
  final bool agreed;

  @override
  Widget build(BuildContext context) {
    final workouts = (log['workouts'] as List).cast<Map<String, dynamic>>();
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      itemCount: workouts.length + 1,
      itemBuilder: (context, i) {
        if (i == 0) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              workouts.isEmpty
                  ? 'There is no finished workout to share yet.'
                  : '${workouts.length == 1 ? '1 workout' : '${workouts.length} workouts'}'
                        ', oldest first.'
                        '${agreed ? ' Your agreement and age confirmation are sent with it.' : ''}',
            ),
          );
        }
        return _ReadableWorkout(workout: workouts[i - 1]);
      },
    );
  }
}

class _ReadableWorkout extends StatelessWidget {
  const _ReadableWorkout({required this.workout});

  final Map<String, dynamic> workout;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final minutes = workout['minutes'];
    final exercises = (workout['exercises'] as List)
        .cast<Map<String, dynamic>>();
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Day ${workout['day']}', style: text.titleMedium),
            Text(
              [
                minutes == null ? 'length unknown' : '$minutes min',
                workout['beforeCoach'] == true
                    ? 'before 2027'
                    : 'in 2027 or later',
              ].join(', '),
            ),
            for (final e in exercises) ...[
              const SizedBox(height: 12),
              Text('${e['name']}', style: text.titleSmall),
              Text(_plan(e), style: text.bodySmall),
              for (final s in (e['sets'] as List).cast<Map<String, dynamic>>())
                Text(_set(s, timed: _isTimed(e))),
              if ((e['sets'] as List).isEmpty) const Text('No completed sets'),
            ],
          ],
        ),
      ),
    );
  }

  static bool _isTimed(Map<String, dynamic> e) =>
      e['holdMin'] != null ||
      e['holdMax'] != null ||
      e['loadKind'] == LoadKind.timeOnly.name;

  static String _range(Object? min, Object? max) => switch ((min, max)) {
    (null, _) => 'up to $max',
    (_, null) => '$min',
    _ => min == max ? '$min' : '$min to $max',
  };

  static String _plan(Map<String, dynamic> e) {
    final category = e['category'];
    return [
      if (category != null)
        ExerciseCategory.values.byName(category as String).label,
      LoadKind.values.byName(e['loadKind'] as String).label,
      if (e['unilateral'] == true) 'each side',
      'planned sets: ${e['plannedSets']}',
      if (e['repMin'] != null || e['repMax'] != null)
        'reps: ${_range(e['repMin'], e['repMax'])}',
      if (e['holdMin'] != null || e['holdMax'] != null)
        'hold: ${_range(e['holdMin'], e['holdMax'])} s',
      'rest: ${e['rest']} s',
      if (e['superset'] != null) 'pair ${e['superset']}',
    ].join(', ');
  }

  static String _set(Map<String, dynamic> s, {required bool timed}) {
    final unit = timed ? 's' : 'reps';
    final at = s['at'] as int?;
    final weight = s['w'] as double?;
    return [
      'Set ${s['n']}: '
          '${weight == null ? 'no weight' : '${compactNumber(weight)} ${s['unit']}'}',
      if (s['r'] != null) '${s['r']} $unit',
      if (s['left'] != null) 'left ${s['left']}',
      if (s['right'] != null) 'right ${s['right']}',
      if (s['rpe'] case final double rpe) 'RPE ${compactNumber(rpe)}',
      if (at != null) 'at ${at ~/ 60}:${(at % 60).toString().padLeft(2, '0')}',
    ].join(', ');
  }
}

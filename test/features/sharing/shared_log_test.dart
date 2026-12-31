import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quadrille/core/database/database.dart';
import 'package:quadrille/core/domain/enums.dart';
import 'package:quadrille/core/seed/starter_catalog.dart';
import 'package:quadrille/features/sharing/data/shared_log_reader.dart';
import 'package:quadrille/features/sharing/domain/shared_log.dart';

final _start = DateTime(2026, 3, 27, 18);

WorkoutSession workout(
  String id, {
  DateTime? start,
  Duration? length = const Duration(minutes: 50),
  SessionStatus status = SessionStatus.completed,
  bool deleted = false,
}) => WorkoutSession(
  id: id,
  name: 'SECRET workout name',
  templateId: 'SECRET-template-id',
  generalNotes: 'SECRET workout note',
  status: status,
  startedAt: start ?? _start,
  completedAt: length == null ? null : (start ?? _start).add(length),
  createdAt: _start,
  updatedAt: _start,
  deletedAt: deleted ? _start : null,
);

SessionExercise exercise(
  String id, {
  String workout = 'w',
  String name = 'Back Squat',
  int index = 0,
  String? group,
  LoadKind loadKind = LoadKind.externalWeight,
  bool unilateral = false,
  int? repMin = 5,
  int? repMax = 8,
  int? holdMin,
  int? holdMax,
  bool deleted = false,
}) => SessionExercise(
  id: id,
  sessionId: workout,
  sourceTemplateExerciseId: 'SECRET-source-id',
  displayName: name,
  orderLabel: 'SECRET order',
  sortIndex: index,
  supersetGroup: group,
  plannedSets: 3,
  repMin: repMin,
  repMax: repMax,
  durationMinSeconds: holdMin,
  durationMaxSeconds: holdMax,
  plannedRestSeconds: 180,
  plannedNotes: 'SECRET planned note',
  sessionNotes: 'SECRET session note',
  isUnilateral: unilateral,
  loadKind: loadKind,
  createdAt: _start,
  updatedAt: _start,
  deletedAt: deleted ? _start : null,
);

SetEntry logged(
  String exercise, {
  int n = 1,
  double? weight = 225,
  WeightUnit unit = WeightUnit.lb,
  int? reps = 5,
  int? left,
  int? right,
  double? rpe,
  SetStatus status = SetStatus.completed,
  Duration? at = const Duration(minutes: 10),
  DateTime? start,
  bool deleted = false,
}) => SetEntry(
  id: 'SECRET-$exercise-$n',
  sessionExerciseId: exercise,
  setNumber: n,
  weight: weight,
  weightUnit: unit,
  reps: reps,
  leftReps: left,
  rightReps: right,
  status: status,
  rpe: rpe,
  partials: 77777,
  pain: PainLevel.severe,
  notes: 'SECRET set note',
  completedAt: at == null ? null : (start ?? _start).add(at),
  createdAt: _start,
  updatedAt: _start,
  deletedAt: deleted ? _start : null,
);

Exercise catalogRow(String name, ExerciseCategory category) => Exercise(
  id: 'SECRET-catalog-$name',
  name: name,
  category: category,
  defaultRestSeconds: 90,
  loadKind: LoadKind.externalWeight,
  isUnilateral: false,
  notes: 'SECRET catalog note',
  archived: false,
  createdAt: _start,
  updatedAt: _start,
);

List<Map<String, dynamic>> build({
  List<WorkoutSession>? workouts,
  List<SessionExercise> exercises = const [],
  List<SetEntry> sets = const [],
  List<Exercise> catalog = const [],
}) =>
    (buildSharedLog(
              SharedLogRows(
                workouts: workouts ?? [workout('w')],
                exercises: exercises,
                sets: sets,
                catalog: catalog,
              ),
            )['workouts']
            as List)
        .cast<Map<String, dynamic>>();

List<Map<String, dynamic>> maps(Object? list) =>
    (list! as List).cast<Map<String, dynamic>>();

void main() {
  test('writes exactly the agreed fields', () {
    expect(
      buildSharedLog(
        SharedLogRows(
          workouts: [workout('w')],
          exercises: [exercise('e')],
          sets: [logged('e', rpe: 8.5)],
        ),
      ),
      {
        'version': 1,
        'workouts': [
          {
            'day': 0,
            'minutes': 50,
            'beforeCoach': true,
            'exercises': [
              {
                'name': 'Back Squat',
                'category': 'legs',
                'loadKind': 'externalWeight',
                'unilateral': false,
                'plannedSets': 3,
                'repMin': 5,
                'repMax': 8,
                'holdMin': null,
                'holdMax': null,
                'rest': 180,
                'superset': null,
                'sets': [
                  {
                    'n': 1,
                    'w': 225.0,
                    'unit': 'lb',
                    'r': 5,
                    'left': null,
                    'right': null,
                    'rpe': 8.5,
                    'at': 600,
                  },
                ],
              },
            ],
          },
        ],
      },
    );
  });

  test('nothing private appears anywhere in the encoded log', () {
    const own = 'Back Squat for jane.doe@example.com';
    final json = jsonEncode(
      buildSharedLog(
        SharedLogRows(
          workouts: [workout('SECRET-workout-id')],
          exercises: [
            exercise(
              'e',
              workout: 'SECRET-workout-id',
              name: own,
              group: 'SECRET group',
            ),
          ],
          sets: [logged('e')],
          catalog: [catalogRow(own, ExerciseCategory.legs)],
        ),
      ),
    );
    for (final private in [
      'SECRET',
      'jane',
      '@',
      'example',
      'severe',
      'pain',
      '77777',
      'partial',
      'note',
      '2026',
      '2027',
      '03-27',
      '${_start.millisecondsSinceEpoch}',
      '${_start.millisecondsSinceEpoch ~/ 1000}',
    ]) {
      expect(json, isNot(contains(private)), reason: private);
    }
    expect(json, contains('"name":"Custom 1","category":"legs"'));
    expect(json, contains('"superset":1'));
  });

  test('only starter names pass, in their own spelling', () {
    final names = [
      ' back SQUAT ',
      'Zercher Squat',
      'Back Squat 2',
      'zercher squat',
      'Pull-Up',
      'ÉLÉVATION',
      'élévation',
    ];
    final log = build(
      exercises: [
        for (final (i, name) in names.indexed)
          exercise('e$i', name: name, index: i),
      ],
      catalog: [catalogRow('Zercher Squat', ExerciseCategory.legs)],
    );
    final shared = maps(log.single['exercises']);
    expect(shared.map((e) => e['name']), [
      'Back Squat',
      'Custom 1',
      'Custom 2',
      'Custom 1',
      'Pull-Up',
      'Custom 3',
      'Custom 3',
    ]);
    expect(shared.map((e) => e['category']), [
      'legs',
      'legs',
      null,
      'legs',
      'pull',
      null,
      null,
    ]);
    expect(starterExercises.every((e) => e.name.length <= 80), isTrue);
  });

  test('a custom exercise keeps its number across workouts', () {
    final log = build(
      workouts: [
        workout('late', start: DateTime(2026, 4, 2)),
        workout('early', start: DateTime(2026, 4)),
      ],
      exercises: [
        exercise('a', workout: 'late', name: 'Mine B'),
        exercise('b', workout: 'late', name: 'Mine A', index: 1),
        exercise('c', workout: 'early', name: 'mine a'),
      ],
    );
    expect(maps(log.first['exercises']).single['name'], 'Custom 1');
    expect(maps(log.last['exercises']).map((e) => e['name']), [
      'Custom 2',
      'Custom 1',
    ]);
  });

  test('leaves out deleted, unfinished and unlogged work', () {
    final log = build(
      workouts: [
        workout('w'),
        workout('gone', deleted: true),
        workout('active', status: SessionStatus.active),
        workout('left', status: SessionStatus.abandoned),
      ],
      exercises: [
        exercise('e'),
        exercise('missed', name: 'Leg Press', index: 1),
        exercise('removed', name: 'Hip Thrust', index: 2, deleted: true),
        exercise('g', workout: 'gone'),
      ],
      sets: [
        logged('e'),
        logged('e', n: 2, deleted: true),
        logged('e', n: 3, status: SetStatus.skipped),
        logged('e', n: 4, status: SetStatus.pending),
        logged('e', n: 5, at: null),
        logged('removed'),
        logged('g'),
      ],
    );
    final shared = maps(log.single['exercises']);
    expect(shared.map((e) => e['name']), ['Back Squat', 'Leg Press']);
    expect(maps(shared.first['sets']).map((s) => s['n']), [1]);
    expect(shared.last['sets'], isEmpty);
  });

  test('keeps sides, holds and kilograms apart', () {
    final log = build(
      exercises: [
        exercise('side', unilateral: true),
        exercise(
          'hold',
          name: 'Plank',
          index: 1,
          loadKind: LoadKind.timeOnly,
          repMin: null,
          repMax: null,
          holdMin: 30,
          holdMax: 60,
        ),
      ],
      sets: [
        logged('side', weight: 22.5, unit: WeightUnit.kg, left: 8, right: 7),
        logged('hold', weight: null, reps: 45),
      ],
    );
    final [side, hold] = maps(log.single['exercises']);
    expect(side['unilateral'], isTrue);
    expect(
      maps(side['sets']).single,
      allOf(
        containsPair('w', 22.5),
        containsPair('unit', 'kg'),
        containsPair('left', 8),
        containsPair('right', 7),
      ),
    );
    expect(hold['loadKind'], 'timeOnly');
    expect([hold['holdMin'], hold['holdMax']], [30, 60]);
    expect(maps(hold['sets']).single, containsPair('r', 45));
  });

  test('superset groups become numbers within each workout', () {
    final log = build(
      exercises: [
        for (final (i, group) in ['Z', null, 'A', 'Z', ' '].indexed)
          exercise('e$i', index: i, group: group),
      ],
    );
    expect(maps(log.single['exercises']).map((e) => e['superset']), [
      1,
      null,
      2,
      1,
      null,
    ]);
  });

  test('days are counted by calendar, across a clock change', () {
    final log = build(
      workouts: [
        workout('a', start: DateTime(2026, 3, 7, 23)),
        workout('b', start: DateTime(2026, 3, 8, 6)),
        workout('c', start: DateTime(2026, 11, 7, 1)),
      ],
    );
    expect(log.map((w) => w['day']), [0, 1, 245]);
  });

  test('marks workouts from before the coach', () {
    final log = build(
      workouts: [
        workout('a', start: DateTime.utc(2026, 12, 31, 23, 59, 59)),
        workout('b', start: DateTime.utc(2027)),
      ],
    );
    expect(log.map((w) => w['beforeCoach']), [true, false]);
  });

  test('unknown or impossible values are null, not refused', () {
    Object? minutes(Duration? length) =>
        build(workouts: [workout('w', length: length)]).single['minutes'];
    expect(minutes(null), isNull);
    expect(minutes(Duration.zero), isNull);
    expect(minutes(const Duration(minutes: -5)), isNull);
    expect(minutes(const Duration(minutes: 2, seconds: 40)), 3);
    expect(minutes(const Duration(hours: 24)), 1440);
    expect(minutes(const Duration(hours: 25)), isNull);

    final sets = maps(
      maps(
        build(
          exercises: [exercise('e')],
          sets: [
            logged('e', at: const Duration(seconds: -1), rpe: 11),
            logged('e', n: 2, at: const Duration(hours: 24), rpe: 10),
            logged('e', n: 3, at: const Duration(hours: 25), rpe: -1),
            logged('e', n: 4, weight: double.nan, reps: -3, rpe: double.nan),
            logged('e', n: 5, weight: double.infinity, reps: 100001),
          ],
        ).single['exercises'],
      ).single['sets'],
    );
    expect(sets.map((s) => s['at']), [null, 86400, null, 600, 600]);
    expect(sets.map((s) => s['rpe']), [null, 10, null, null, null]);
    expect(sets.map((s) => s['w']), [225, 225, 225, null, null]);
    expect(sets.map((s) => s['r']), [5, 5, 5, null, null]);
    expect(() => jsonEncode(sets), returnsNormally);
  });

  group('limits', () {
    WorkoutSession daily(int i) =>
        workout('w$i', start: DateTime.utc(2010, 1, 1 + i, 12));

    test('the newest 3000 workouts are kept, counted from the first kept', () {
      final log = build(workouts: [for (var i = 0; i < 3002; i++) daily(i)]);
      expect(log, hasLength(3000));
      expect(log.first['day'], 0);
      expect(log.last['day'], 2999);
    });

    test('60 exercises, and the newest 60 sets of each', () {
      final log = build(
        exercises: [
          for (var i = 0; i < 61; i++) exercise('e$i', index: i, name: 'N$i'),
        ],
        sets: [for (var n = 1; n <= 61; n++) logged('e0', n: n)],
      );
      final shared = maps(log.single['exercises']);
      expect(shared, hasLength(60));
      final sets = maps(shared.first['sets']);
      expect(sets, hasLength(60));
      expect([sets.first['n'], sets.last['n']], [2, 61]);
    });

    test('the oldest workouts go when there are over 100,000 sets', () {
      // 28 workouts of 60 x 60 sets are 100,800.
      final log = build(
        workouts: [for (var i = 0; i < 28; i++) daily(i)],
        exercises: [
          for (var i = 0; i < 28; i++)
            for (var e = 0; e < 60; e++)
              exercise('$i-$e', workout: 'w$i', index: e),
        ],
        sets: [
          for (var i = 0; i < 28; i++)
            for (var e = 0; e < 60; e++)
              for (var n = 1; n <= 60; n++) logged('$i-$e', n: n),
        ],
      );
      expect(log, hasLength(27));
      expect(log.last['day'], 26);
    });
  });

  test('deleted workouts count towards the history a device knows', () {
    final rows = SharedLogRows(
      workouts: [
        workout('w'),
        workout('gone', deleted: true),
        workout('active', status: SessionStatus.active),
      ],
      exercises: const [],
      sets: const [],
    );
    expect(rows.covers(2), isTrue);
    expect(rows.covers(3), isFalse);
  });

  test('reads the rows of a real Local profile', () async {
    final db = QuadrilleDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.batch((b) {
      b.insert(db.workoutTemplates, _template());
      b.insertAll(db.workoutSessions, [
        workout('w'),
        workout('gone', deleted: true),
        workout('active', status: SessionStatus.active),
      ]);
      b.insertAll(db.sessionExercises, [exercise('e')]);
      b.insertAll(db.setEntries, [
        logged('e'),
        logged('e', n: 2, deleted: true),
      ]);
      b.insertAll(db.exercises, [
        catalogRow('Back Squat', ExerciseCategory.other),
      ]);
    });
    final rows = await readSharedLogRows(db);
    expect(rows.covers(2), isTrue);
    final log = maps(buildSharedLog(rows)['workouts']).single;
    final shared = maps(log['exercises']).single;
    expect(shared['category'], 'other');
    expect(maps(shared['sets']).single['at'], 600);
  });
}

WorkoutTemplate _template() => WorkoutTemplate(
  id: 'SECRET-template-id',
  name: 'SECRET',
  sortOrder: 0,
  archived: false,
  createdAt: _start,
  updatedAt: _start,
);

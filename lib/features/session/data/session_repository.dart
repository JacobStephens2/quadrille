import 'package:drift/drift.dart';

import '../../../core/database/database.dart';
import '../../../core/domain/enums.dart';
import '../../../core/domain/ids.dart';
import '../domain/previous_session_exercise.dart';
import '../domain/session_grid.dart';

typedef _PreviousPerformance = ({
  DateTime completedAt,
  PreviousSessionExercise reference,
});

/// Persistence for live and historical workout sessions.
///
/// The defining behaviour is [startFromTemplate]: it *snapshots* the template
/// rows into `session_exercises` and pre-creates empty `set_entries`, so the
/// grid opens pre-filled (no recopying) and later template edits never mutate
/// recorded history.
class SessionRepository {
  SessionRepository(this._db);

  final QuadrilleDatabase _db;

  /// The most recent still-active session, if any (drives "resume" on Today).
  Stream<WorkoutSession?> watchActiveSession() {
    return (_db.select(_db.workoutSessions)
          ..where((s) =>
              s.status.equalsValue(SessionStatus.active) & s.deletedAt.isNull())
          ..orderBy([
            (s) => OrderingTerm(expression: s.startedAt, mode: OrderingMode.desc),
          ])
          ..limit(1))
        .watchSingleOrNull();
  }

  Stream<WorkoutSession?> watchSession(String sessionId) {
    return (_db.select(_db.workoutSessions)..where((s) => s.id.equals(sessionId)))
        .watchSingleOrNull();
  }

  /// Observes complete committed grids. The trigger covers current and historical
  /// data; serial snapshot reads keep exercises, sets, and references together.
  Stream<List<SessionGridRow>> watchGrid(String sessionId) => _db
      .customSelect(
        'SELECT 1',
        readsFrom: {_db.workoutSessions, _db.sessionExercises, _db.setEntries},
      )
      .watch()
      .asyncMap((_) => readGrid(sessionId));

  /// Most recent prior exercise with completed sets. Match by template row
  /// (including renames) or case-insensitive display name, using the row to
  /// break recency ties.
  Future<Map<String, PreviousSessionExercise>> _readPreviousExercises(
    WorkoutSession current,
    List<SessionExercise> exercises,
  ) async {
    if (exercises.isEmpty) return {};
    final previous = _db.sessionExercises;
    final session = _db.workoutSessions;
    final entries = _db.setEntries;
    final sourceIds = exercises.map((e) => e.sourceTemplateExerciseId).nonNulls;
    final names = {for (final e in exercises) e.displayName.toLowerCase()};
    // SQLite lower() folds only ASCII. Compare distinct spellings in Dart so
    // the set query can still filter by exact names in the database.
    final spellings =
        await (_db.selectOnly(previous, distinct: true)
              ..addColumns([previous.displayName])
              ..where(previous.deletedAt.isNull()))
            .map((row) => row.read(previous.displayName)!)
            .get();
    final matchingNames = spellings.where(
      (name) => names.contains(name.toLowerCase()),
    );
    final query =
        _db.select(previous).join([
            innerJoin(session, session.id.equalsExp(previous.sessionId)),
            innerJoin(
              entries,
              entries.sessionExerciseId.equalsExp(previous.id) &
                  entries.status.equalsValue(SetStatus.completed) &
                  entries.completedAt.isNotNull() &
                  entries.deletedAt.isNull(),
            ),
          ])
          ..where(
            previous.deletedAt.isNull() &
                session.deletedAt.isNull() &
                session.id.equals(current.id).not() &
                session.status.equalsValue(SessionStatus.completed) &
                session.completedAt.isSmallerOrEqualValue(current.startedAt) &
                (previous.sourceTemplateExerciseId.isIn(sourceIds) |
                    previous.displayName.isIn(matchingNames)),
          )
          ..orderBy([
            OrderingTerm(
              expression: session.completedAt,
              mode: OrderingMode.desc,
            ),
            OrderingTerm(
              expression: session.startedAt,
              mode: OrderingMode.desc,
            ),
            OrderingTerm(expression: previous.id),
            OrderingTerm(expression: entries.setNumber),
          ]);
    final performances = <String, _PreviousPerformance>{};
    for (final row in await query.get()) {
      final snapshot = row.readTable(previous);
      final performance = performances.putIfAbsent(snapshot.id, () {
        final workout = row.readTable(session);
        return (
          completedAt: workout.completedAt!,
          reference: PreviousSessionExercise(
            exercise: snapshot,
            workoutStartedAt: workout.startedAt,
            sets: [],
          ),
        );
      });
      performance.reference.sets.add(row.readTable(entries));
    }

    final bySource = <String, _PreviousPerformance>{};
    final byName = <String, _PreviousPerformance>{};
    for (final performance in performances.values) {
      final snapshot = performance.reference.exercise;
      final sourceId = snapshot.sourceTemplateExerciseId;
      if (sourceId != null) {
        bySource.putIfAbsent(sourceId, () => performance);
      }
      byName.putIfAbsent(snapshot.displayName.toLowerCase(), () => performance);
    }
    final references = <String, PreviousSessionExercise>{};
    for (final exercise in exercises) {
      final performance = _newestPerformance(
        bySource[exercise.sourceTemplateExerciseId],
        byName[exercise.displayName.toLowerCase()],
      );
      if (performance != null) references[exercise.id] = performance.reference;
    }
    return references;
  }

  _PreviousPerformance? _newestPerformance(
    _PreviousPerformance? sameRow,
    _PreviousPerformance? sameName,
  ) {
    if (sameRow == null || sameName == null) return sameRow ?? sameName;
    final completionOrder = sameRow.completedAt.compareTo(sameName.completedAt);
    if (completionOrder != 0) return completionOrder > 0 ? sameRow : sameName;
    return sameRow.reference.workoutStartedAt.isBefore(
          sameName.reference.workoutStartedAt,
        )
        ? sameName
        : sameRow;
  }

  /// Complete Session grid from one database snapshot, including history.
  /// Works independently of UI subscriptions, including immediately after writes.
  Future<List<SessionGridRow>> readGrid(String sessionId) =>
      _db.transaction(() async {
        final session = await (_db.select(_db.workoutSessions)
              ..where((s) => s.id.equals(sessionId) & s.deletedAt.isNull()))
            .getSingleOrNull();
        if (session == null) return [];
        final exercises =
            await (_db.select(_db.sessionExercises)
                  ..where(
                    (e) => e.sessionId.equals(sessionId) & e.deletedAt.isNull(),
                  )
                  ..orderBy([(e) => OrderingTerm(expression: e.sortIndex)]))
                .get();
        final sets =
            await (_db.select(_db.setEntries)..where(
                  (s) =>
                      s.sessionExerciseId.isIn(exercises.map((e) => e.id)) &
                      s.deletedAt.isNull(),
                ))
                .get();
        final previous = await _readPreviousExercises(session, exercises);
        return _assembleGrid(exercises, sets, previous);
      });

  List<SessionGridRow> _assembleGrid(
    List<SessionExercise> exercises,
    List<SetEntry> sets,
    Map<String, PreviousSessionExercise> previous,
  ) {
    final byExercise = <String, List<SetEntry>>{};
    for (final set in sets) {
      (byExercise[set.sessionExerciseId] ??= []).add(set);
    }
    return [
      for (final exercise in exercises)
        SessionGridRow(
          exercise: exercise,
          sets: (byExercise[exercise.id] ?? [])
            ..sort((a, b) => a.setNumber.compareTo(b.setNumber)),
          previous: previous[exercise.id],
        ),
    ];
  }

  /// Completed sessions, newest first (history list).
  Stream<List<WorkoutSession>> watchHistory() {
    return (_db.select(_db.workoutSessions)
          ..where((s) =>
              s.status.equalsValue(SessionStatus.completed) &
              s.deletedAt.isNull())
          ..orderBy([
            (s) => OrderingTerm(expression: s.startedAt, mode: OrderingMode.desc),
          ]))
        .watch();
  }

  /// The last finished workout for Today, with a start-time fallback for
  /// completed sessions recorded without a completion timestamp.
  Stream<WorkoutSession?> watchLastCompletedSession() {
    return (_db.select(_db.workoutSessions)
          ..where(
            (s) =>
                s.status.equalsValue(SessionStatus.completed) &
                s.deletedAt.isNull(),
          )
          ..orderBy([
            (s) => OrderingTerm.desc(ifNull(s.completedAt, s.startedAt)),
            (s) => OrderingTerm.asc(s.id),
          ])
          ..limit(1))
        .watchSingleOrNull();
  }

  /// Starts a new session from a template: copies the template's exercise rows
  /// into `session_exercises` and pre-creates `plannedSets` empty set rows.
  Future<String> startFromTemplate(String templateId) async {
    return _db.transaction(() async {
      final template = await (_db.select(_db.workoutTemplates)
            ..where((t) => t.id.equals(templateId)))
          .getSingle();
      final templateRows = await (_db.select(_db.templateExercises)
            ..where((e) => e.templateId.equals(templateId) & e.deletedAt.isNull())
            ..orderBy([(e) => OrderingTerm(expression: e.sortIndex)]))
          .get();
      final unit = (await _db.select(_db.appSettingsTable).getSingle()).units;

      final now = DateTime.now();
      final sessionId = newId();
      await _db.into(_db.workoutSessions).insert(
            WorkoutSessionsCompanion.insert(
              id: sessionId,
              templateId: Value(templateId),
              name: template.name,
              generalNotes: Value(template.notes),
              status: const Value(SessionStatus.active),
              startedAt: now,
              createdAt: now,
              updatedAt: now,
            ),
          );

      for (final row in templateRows) {
        final sessionExerciseId = newId();
        await _db.into(_db.sessionExercises).insert(
              SessionExercisesCompanion.insert(
                id: sessionExerciseId,
                sessionId: sessionId,
                sourceTemplateExerciseId: Value(row.id),
                displayName: row.displayName,
                orderLabel: row.orderLabel,
                sortIndex: row.sortIndex,
                supersetGroup: Value(row.supersetGroup),
                plannedSets: Value(row.targetSets),
                repMin: Value(row.repMin),
                repMax: Value(row.repMax),
                durationMinSeconds: Value(row.durationMinSeconds),
                durationMaxSeconds: Value(row.durationMaxSeconds),
                plannedRestSeconds: Value(row.restSeconds),
                plannedNotes: Value(row.notes),
                isUnilateral: Value(row.isUnilateral),
                loadKind: Value(row.loadKind),
                uses45LbBarbell: Value(row.uses45LbBarbell),
                createdAt: now,
                updatedAt: now,
              ),
            );
        await _db.batch((batch) {
          for (var n = 1; n <= row.targetSets; n++) {
            batch.insert(
              _db.setEntries,
              SetEntriesCompanion.insert(
                id: newId(),
                sessionExerciseId: sessionExerciseId,
                setNumber: n,
                weightUnit: Value(unit),
                createdAt: now,
                updatedAt: now,
              ),
            );
          }
        });
      }
      return sessionId;
    });
  }

  /// Records a set, including optional RPE and lengthened partials.
  /// Marks it completed by default, bumping `completedAt`.
  Future<void> saveSet(
    String setEntryId, {
    double? weight,
    int? reps,
    int? leftReps,
    int? rightReps,
    double? rpe,
    int? partials,
    String? notes,
    SetStatus status = SetStatus.completed,
  }) async {
    final now = DateTime.now();
    await (_db.update(_db.setEntries)..where((s) => s.id.equals(setEntryId)))
        .write(
      SetEntriesCompanion(
        weight: Value(weight),
        reps: Value(reps),
        leftReps: Value(leftReps),
        rightReps: Value(rightReps),
        rpe: Value(rpe),
        partials: Value(partials),
        notes: Value(notes),
        status: Value(status),
        completedAt:
            Value(status == SetStatus.completed ? now : null),
        updatedAt: Value(now),
      ),
    );
  }

  /// Appends an extra set to an exercise (e.g. an unplanned bonus set).
  Future<String> addSet(String sessionExerciseId) async {
    final now = DateTime.now();
    final existing = await (_db.select(_db.setEntries)
          ..where((s) => s.sessionExerciseId.equals(sessionExerciseId)))
        .get();
    final nextNumber =
        existing.fold(0, (m, s) => s.setNumber > m ? s.setNumber : m) + 1;
    final id = newId();
    final unit = existing.isNotEmpty ? existing.first.weightUnit : WeightUnit.lb;
    await _db.into(_db.setEntries).insert(
          SetEntriesCompanion.insert(
            id: id,
            sessionExerciseId: sessionExerciseId,
            setNumber: nextNumber,
            weightUnit: Value(unit),
            createdAt: now,
            updatedAt: now,
          ),
        );
    return id;
  }

  /// Soft-deletes a set (tombstone) so the deletion propagates on sync.
  Future<void> deleteSet(String setEntryId) async {
    final now = DateTime.now();
    await (_db.update(_db.setEntries)..where((s) => s.id.equals(setEntryId)))
        .write(SetEntriesCompanion(deletedAt: Value(now), updatedAt: Value(now)));
  }

  Expression<bool> _liveActiveSession(String sessionId) {
    final session = _db.workoutSessions;
    return session.id.equals(sessionId) &
        session.deletedAt.isNull() &
        session.status.equalsValue(SessionStatus.active);
  }

  /// Whether a session can still accept an ending intent, even with no grid.
  Future<bool> isActiveSession(String sessionId) async =>
      await (_db.select(_db.workoutSessions)
            ..where((_) => _liveActiveSession(sessionId)))
          .getSingleOrNull() != null;

  /// Completes only a live active session; stale calls preserve history.
  Future<bool> completeSession(String sessionId) async {
    final now = DateTime.now();
    final changed = await (_db.update(_db.workoutSessions)
          ..where((_) => _liveActiveSession(sessionId)))
        .write(
      WorkoutSessionsCompanion(
        status: const Value(SessionStatus.completed),
        completedAt: Value(now),
        updatedAt: Value(now),
      ),
    );
    return changed > 0;
  }

  /// Discards a session by tombstoning it (and its set entries) so the
  /// deletion propagates on sync rather than resurrecting from another device.
  Future<bool> discardSession(String sessionId) =>
      _tombstoneSession(sessionId, SessionStatus.active);

  /// Deletes only a live completed workout and its recorded exercises/sets.
  Future<bool> deleteCompletedSession(String sessionId) =>
      _tombstoneSession(sessionId, SessionStatus.completed);

  Future<bool> _tombstoneSession(String sessionId, SessionStatus status) async {
    return _db.transaction(() async {
      final session = await (_db.select(_db.workoutSessions)
            ..where((s) =>
                s.id.equals(sessionId) &
                s.deletedAt.isNull() &
                s.status.equalsValue(status)))
          .getSingleOrNull();
      if (session == null) return false;
      final exercises = await (_db.select(_db.sessionExercises)
            ..where((e) => e.sessionId.equals(sessionId)))
          .get();
      final exerciseIds = exercises.map((e) => e.id).toList();
      final sets = await (_db.select(_db.setEntries)
            ..where((s) => s.sessionExerciseId.isIn(exerciseIds)))
          .get();
      // SQLite stores whole seconds. Beat every known row timestamp so an
      // immediate deletion cannot tie with a stale, live sync snapshot.
      var now = DateTime.now();
      for (final previous in <DateTime?>[
        session.updatedAt,
        for (final e in exercises) ...[e.updatedAt, e.deletedAt],
        for (final s in sets) ...[s.updatedAt, s.deletedAt],
      ].whereType<DateTime>()) {
        final minimum = previous.add(const Duration(seconds: 1));
        if (minimum.isAfter(now)) now = minimum;
      }
      final changed = await (_db.update(_db.workoutSessions)
            ..where((s) =>
                s.id.equals(sessionId) &
                s.deletedAt.isNull() &
                s.status.equalsValue(status)))
          .write(
        WorkoutSessionsCompanion(deletedAt: Value(now), updatedAt: Value(now)),
      );
      if (changed == 0) return false;
      await (_db.update(_db.sessionExercises)
            ..where((e) => e.sessionId.equals(sessionId)))
          .write(SessionExercisesCompanion(
              deletedAt: Value(now), updatedAt: Value(now)));
      if (exerciseIds.isNotEmpty) {
        await (_db.update(_db.setEntries)
              ..where((s) => s.sessionExerciseId.isIn(exerciseIds)))
            .write(
                SetEntriesCompanion(deletedAt: Value(now), updatedAt: Value(now)));
      }
      return true;
    });
  }

  /// Saves trimmed session notes; null or blank input clears them.
  Future<void> setSessionNotes(String sessionId, String? notes) async {
    final trimmed = notes?.trim();
    await (_db.update(_db.workoutSessions)..where((s) => s.id.equals(sessionId)))
        .write(
      WorkoutSessionsCompanion(
        generalNotes: Value(trimmed == null || trimmed.isEmpty ? null : trimmed),
        updatedAt: Value(DateTime.now()),
      ),
    );
  }
}

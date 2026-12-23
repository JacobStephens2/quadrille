import 'package:drift/drift.dart';

import '../../../core/database/database.dart';
import '../../../core/domain/enums.dart';
import '../domain/previous_session_exercise.dart';

typedef CompletedSetEntry = ({WorkoutSession workout, SetEntry entry});

typedef _PreviousPerformance = ({
  DateTime completedAt,
  PreviousSessionExercise reference,
});

/// Completed Set entries within one captured Local profile.
class CompletedSetEntryLookup {
  CompletedSetEntryLookup(this._db);

  final QuadrilleDatabase _db;

  /// Observes the entries for one display name in Exercise history order.
  Stream<List<CompletedSetEntry>> watchForName(String displayName) =>
      Stream.multi((listener) {
        // Subscribe per listener so Drift supplies each with its initial read.
        final subscription = watchSessionRowChanges(_db).listen(
          null,
          onError: listener.addErrorSync,
          onDone: listener.closeSync,
        );
        subscription.onData((_) {
          // Pause the Drift watcher during each snapshot read. Any downstream
          // pause keeps the watcher paused after the read finishes.
          final snapshot = _db.transaction(() => _readForName(displayName));
          subscription.pause(
            snapshot.then<void>(
              listener.addSync,
              onError: listener.addErrorSync,
            ),
          );
        });
        listener
          ..onPause = subscription.pause
          ..onResume = subscription.resume
          ..onCancel = subscription.cancel;
      }, isBroadcast: true);

  Future<List<CompletedSetEntry>> _readForName(String displayName) async {
    final workouts = _db.workoutSessions;
    final exercises = _db.sessionExercises;
    final entries = _db.setEntries;
    final nameMatches = await _matchDisplayNames([displayName]);
    final query = _selectCompletedEntries()
      ..where(nameMatches)
      ..orderBy([
        OrderingTerm.desc(workouts.startedAt),
        OrderingTerm.asc(workouts.id),
        OrderingTerm.asc(entries.setNumber),
        OrderingTerm.asc(exercises.sortIndex),
        OrderingTerm.asc(exercises.id),
        OrderingTerm.asc(entries.id),
      ]);
    return query.map((row) {
      return (workout: row.readTable(workouts), entry: row.readTable(entries));
    }).get();
  }

  /// Reads previous-exercise references inside the caller's Session grid
  /// transaction, keyed by the current Session exercise ID.
  Future<Map<String, PreviousSessionExercise>> readPreviousReferences(
    WorkoutSession current,
    List<SessionExercise> exercises,
  ) async {
    if (exercises.isEmpty) return {};
    final previous = _db.sessionExercises;
    final workouts = _db.workoutSessions;
    final entries = _db.setEntries;
    final sourceIds = exercises.map((e) => e.sourceTemplateExerciseId).nonNulls;
    final nameMatches = await _matchDisplayNames(
      exercises.map((e) => e.displayName),
    );
    final query = _selectCompletedEntries()
      ..where(
        workouts.id.equals(current.id).not() &
            workouts.completedAt.isSmallerOrEqualValue(current.startedAt) &
            (previous.sourceTemplateExerciseId.isIn(sourceIds) | nameMatches),
      )
      ..orderBy([
        OrderingTerm.desc(workouts.completedAt),
        OrderingTerm.desc(workouts.startedAt),
        OrderingTerm.asc(previous.id),
        OrderingTerm.asc(entries.setNumber),
      ]);
    final performances = <String, _PreviousPerformance>{};
    for (final row in await query.get()) {
      final snapshot = row.readTable(previous);
      final performance = performances.putIfAbsent(snapshot.id, () {
        final workout = row.readTable(workouts);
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

  JoinedSelectStatement<HasResultSet, Object?> _selectCompletedEntries() {
    final workouts = _db.workoutSessions;
    final exercises = _db.sessionExercises;
    final entries = _db.setEntries;
    return _db.select(entries).join([
      innerJoin(exercises, exercises.id.equalsExp(entries.sessionExerciseId)),
      innerJoin(workouts, workouts.id.equalsExp(exercises.sessionId)),
    ])..where(
      workouts.deletedAt.isNull() &
          workouts.status.equalsValue(SessionStatus.completed) &
          exercises.deletedAt.isNull() &
          entries.deletedAt.isNull() &
          entries.status.equalsValue(SetStatus.completed) &
          entries.completedAt.isNotNull(),
    );
  }

  Future<Expression<bool>> _matchDisplayNames(
    Iterable<String> displayNames,
  ) async {
    final exercises = _db.sessionExercises;
    final column = exercises.displayName;
    final names = {for (final name in displayNames) name.toLowerCase()};
    // SQLite lower() folds only ASCII. Match distinct spellings in Dart and
    // use the original stored spellings to filter the join.
    final spellings =
        await (_db.selectOnly(exercises, distinct: true)
              ..addColumns([column])
              ..where(exercises.deletedAt.isNull()))
            .map((row) => row.read(column)!)
            .get();
    return column.isIn(
      spellings.where((name) => names.contains(name.toLowerCase())),
    );
  }
}

/// Signals the initial read and committed changes in the Session tables.
Stream<List<QueryRow>> watchSessionRowChanges(QuadrilleDatabase db) => db
    .customSelect(
      'SELECT 1',
      readsFrom: {db.workoutSessions, db.sessionExercises, db.setEntries},
    )
    .watch();

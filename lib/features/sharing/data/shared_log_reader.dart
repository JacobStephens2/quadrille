import 'package:drift/drift.dart';

import '../../../core/database/database.dart';
import '../../../core/domain/enums.dart';
import '../domain/shared_log.dart';

/// Reads one consistent snapshot of the rows a shared log is made from.
/// Deleted workouts are included, so [SharedLogRows.covers] can tell a deletion from a
/// device that never had the workout.
Future<SharedLogRows> readSharedLogRows(QuadrilleDatabase db) =>
    db.transaction(() async {
      return SharedLogRows(
        workouts: await (db.select(
          db.workoutSessions,
        )..where((w) => w.status.equalsValue(SessionStatus.completed))).get(),
        exercises: await (db.select(
          db.sessionExercises,
        )..where((e) => e.deletedAt.isNull())).get(),
        sets:
            await (db.select(db.setEntries)..where(
                  (s) =>
                      s.deletedAt.isNull() &
                      s.status.equalsValue(SetStatus.completed),
                ))
                .get(),
        catalog: await (db.select(
          db.exercises,
        )..where((e) => e.deletedAt.isNull())).get(),
      );
    });

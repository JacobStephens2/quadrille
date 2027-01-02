import 'package:drift/drift.dart';

import '../domain/enums.dart';
import 'connection/connection.dart';
import 'tables.dart';

part 'database.g.dart';

/// The Quadrille local-first SQLite database (Drift).
///
/// This is the single source of truth across all platforms. Repositories sit
/// on top of it; the UI never touches SQL directly, which is the seam that
/// later lets cloud sync slot in without touching a widget.
@DriftDatabase(
  tables: [
    Exercises,
    WorkoutTemplates,
    TemplateExercises,
    WorkoutSessions,
    SessionExercises,
    SetEntries,
    AppSettingsTable,
    ActiveTimers,
    EquipmentBusyReports,
    SyncCheckpoints,
  ],
)
class QuadrilleDatabase extends _$QuadrilleDatabase {
  QuadrilleDatabase(String profileName)
      : defaultAutoSync = profileName.startsWith('quadrille_user_'),
        super(openConnection(profileName));

  final bool defaultAutoSync;

  /// In-memory / custom executor constructor for tests.
  QuadrilleDatabase.forTesting(super.executor, {this.defaultAutoSync = false});

  /// Identity of Rest timer writes. A Local profile wipe replaces it so a
  /// start that has not been saved cannot insert afterwards.
  Object _timerGeneration = Object();

  /// False once a wipe has cancelled the published alert and is leaving this
  /// profile. A later start or adjust on this database must not publish.
  bool _acceptsRestTimerWrites = true;
  final Set<Object> _timerTransitionHolds = <Object>{};

  Object get timerGeneration => _timerGeneration;

  bool get acceptsRestTimerWrites =>
      _acceptsRestTimerWrites && _timerTransitionHolds.isEmpty;

  void retireTimerGeneration() {
    _timerGeneration = Object();
  }

  /// Temporarily suspends Rest timer writes and retires the active write
  /// generation while an outgoing profile transition runs, without deleting
  /// rows or permanently sealing the database. Call the returned callback once
  /// the transition finishes or aborts.
  void Function() holdRestTimerDuringTransition() {
    final token = Object();
    _timerTransitionHolds.add(token);
    retireTimerGeneration();
    return () => _timerTransitionHolds.remove(token);
  }

  /// Refuses later Rest timer publishes and retires the write generation so a
  /// command already queued behind the wipe cannot insert.
  void sealRestTimer() {
    _acceptsRestTimerWrites = false;
    retireTimerGeneration();
  }

  @override
  int get schemaVersion => 10;

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onCreate: (m) async {
          await m.createAll();
        },
        onUpgrade: (m, from, to) async {
          // v2 introduces the active_timers table.
          if (from < 2) {
            await m.createTable(activeTimers);
          }
          // v3 adds cloud-sync settings columns.
          if (from < 3) {
            await m.addColumn(appSettingsTable, appSettingsTable.syncEndpoint);
            await m.addColumn(appSettingsTable, appSettingsTable.syncToken);
          }
          // v4 adds auto-sync bookkeeping columns.
          if (from < 4) {
            await m.addColumn(appSettingsTable, appSettingsTable.autoSync);
            await m.addColumn(appSettingsTable, appSettingsTable.lastSyncAt);
            await m.addColumn(
                appSettingsTable, appSettingsTable.lastSyncedRevision);
          }
          // v5 adds deleted_at tombstones to synced tables (multi-device merge).
          if (from < 5) {
            await m.addColumn(exercises, exercises.deletedAt);
            await m.addColumn(workoutTemplates, workoutTemplates.deletedAt);
            await m.addColumn(templateExercises, templateExercises.deletedAt);
            await m.addColumn(workoutSessions, workoutSessions.deletedAt);
            await m.addColumn(sessionExercises, sessionExercises.deletedAt);
            await m.addColumn(setEntries, setEntries.deletedAt);
          }
          // v6 adds optional lengthened-position partial reps to logged sets.
          if (from < 6) {
            await m.addColumn(setEntries, setEntries.partials);
          }
          // v7 records equipment-busy observations independently of sets.
          if (from < 7) {
            await m.createTable(equipmentBusyReports);
          }
          if (from < 8) {
            await m.addColumn(appSettingsTable, appSettingsTable.voiceCuesEnabled);
          }
          if (from < 9) {
            // Drift updates the schema version after onUpgrade returns.
            await transaction(() async {
              await _addColumnIfMissing(
                m, templateExercises, templateExercises.uses45LbBarbell,
              );
              await _addColumnIfMissing(
                m, sessionExercises, sessionExercises.uses45LbBarbell,
              );
            });
          }
          if (from < 10) {
            await m.createTable(syncCheckpoints);
          }
        },
        beforeOpen: (details) async {
          // Foreign keys are off by default in SQLite; enable per-connection.
          await customStatement('PRAGMA foreign_keys = ON');
          if (details.wasCreated) {
            // Seed the singleton settings row on first launch.
            await into(appSettingsTable).insert(
              AppSettingsTableCompanion.insert(
                units: const Value(WeightUnit.lb),
                autoSync: Value(defaultAutoSync),
              ),
            );
          }
        },
      );

  Future<void> _addColumnIfMissing(
    Migrator migrator,
    TableInfo<Table, Object?> table,
    GeneratedColumn column,
  ) async {
    final existing = await customSelect(
      'SELECT 1 FROM pragma_table_info(?) WHERE name = ?',
      variables: [Variable(table.actualTableName), Variable(column.$name)],
    ).getSingleOrNull();
    if (existing == null) await migrator.addColumn(table, column);
  }
}

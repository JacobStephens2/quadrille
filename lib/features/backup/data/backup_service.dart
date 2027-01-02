import 'dart:convert';

import 'package:drift/drift.dart';

import '../../../core/database/database.dart';
import '../../../core/database/workout_rows.dart';
import '../../sync/sync_journal.dart';

/// Exports and restores full backups and clears adopted guest profiles.
class BackupService {
  BackupService(this._db, {this.onRestTimerWipe})
    : _workoutRows = WorkoutRows(_db);

  static const _settingsKey = 'appSettings';

  final QuadrilleDatabase _db;
  final WorkoutRows _workoutRows;

  /// Queues the Rest timer alert cancel and watch clear for [wipeAllData].
  /// Invoked synchronously, before that wipe waits on the database, so the
  /// release sits behind timer commands already running and ahead of any
  /// start queued later. Null when this service is not wired to a timer.
  final Future<void> Function()? onRestTimerWipe;

  Future<void> _restTimerCleared = Future<void>.value();

  /// Completes when the Rest timer alert cancel and watch clear from the
  /// latest [wipeAllData] have finished. A caller that is about to leave
  /// this Local profile must await this before switching, so that cancel
  /// still owns the profile. Completes immediately when no timer is wired.
  Future<void> get restTimerCleared => _restTimerCleared;

  // ---- export ----

  Future<String> exportJson({required DateTime now}) async {
    final tables = await _workoutRows.readTables();
    final settings = await _db.select(_db.appSettingsTable).get();
    tables[_settingsKey] = [for (final row in settings) row.toJson()];
    return const JsonEncoder.withIndent('  ').convert({
      'format': WorkoutRows.formatTag,
      'version': WorkoutRows.formatVersion,
      'exportedAt': now.toUtc().toIso8601String(),
      'tables': tables,
    });
  }

  // ---- full restore (wipe + replace) ----

  Future<ImportSummary> importJson(
    String jsonString, {
    bool Function()? isEligible,
  }) async {
    final Object? decoded;
    try {
      decoded = jsonDecode(jsonString);
    } on FormatException {
      throw const BackupFormatException('Not valid JSON.');
    }
    if (decoded is! Map<String, dynamic>) {
      throw const BackupFormatException('Unexpected backup structure.');
    }
    if (decoded['format'] != WorkoutRows.formatTag) {
      throw const BackupFormatException('Not a Quadrille backup file.');
    }
    final version = decoded['version'];
    if (version is! int || version > WorkoutRows.formatVersion) {
      throw BackupFormatException('Unsupported backup version: $version.');
    }
    // v2 nests rows under "tables"; v1 had them at the top level.
    final tables = PayloadTables(
      decoded['tables'] is Map
          ? (decoded['tables'] as Map).cast<String, dynamic>()
          : decoded,
    );

    final summary = ImportSummary(
      exercises: tables.rows(WorkoutRows.exercisesKey).length,
      templates: tables.rows(WorkoutRows.templatesKey).length,
      sessions: tables.rows(WorkoutRows.sessionsKey).length,
      sets: tables.rows(WorkoutRows.setsKey).length,
    );

    await _db.transaction(() async {
      // Acceptance happens after acquisition, before any destructive write.
      // Once accepted, the atomic replacement finishes on this captured DB.
      if (isEligible != null && !isEligible()) {
        throw const BackupRestoreSuperseded();
      }
      await _workoutRows.replace(tables);
      await SyncJournal(_db).pauseForRestore();
      if (!tables.containsKey(_settingsKey)) return;

      final settings = await _db.select(_db.appSettingsTable).getSingle();
      await _db.delete(_db.appSettingsTable).go();
      await _db.batch((batch) {
        for (final row in tables.rows(_settingsKey)) {
          batch.insert(
            _db.appSettingsTable,
            AppSettingsTableData.fromJson({
              'voiceCuesEnabled': true,
              ...row,
              'autoSync': settings.autoSync,
              'lastSyncAt': null,
              'lastSyncedRevision': 0,
            }),
            mode: InsertMode.insertOrReplace,
          );
        }
      });
    });
    return summary;
  }

  /// Clears workout rows and the Rest timer (used when carrying guest data
  /// into an account so the guest profile can't leak to the next user on a
  /// shared device). Keeps app_settings (device prefs). An unsaved Rest timer
  /// start from this profile is dropped before the delete waits on the
  /// database. A published alert and watch are queued for cancel and clear
  /// at the same time; await [restTimerCleared] before leaving the profile.
  Future<void> wipeAllData() async {
    // Queue the cancel before retiring the generation, and before this
    // method waits, so a start already in flight stays ahead of it and a
    // start requested after the wipe stays behind it. The queued cancel
    // seals this profile when it finishes, so that later start cannot
    // publish the shared alert.
    _restTimerCleared = onRestTimerWipe?.call() ?? Future<void>.value();
    _db.retireTimerGeneration();
    await _db.transaction(() async {
      await _workoutRows.clear();
      await _db.delete(_db.syncCheckpoints).go();
      await _db.delete(_db.activeTimers).go();
    });
  }
}

/// Counts surfaced after a successful import.
class ImportSummary {
  const ImportSummary({
    required this.exercises,
    required this.templates,
    required this.sessions,
    required this.sets,
  });

  final int exercises;
  final int templates;
  final int sessions;
  final int sets;
}

/// The invoking transfer retired while waiting to acquire its transaction.
class BackupRestoreSuperseded implements Exception {
  const BackupRestoreSuperseded();
}

class BackupFormatException implements Exception {
  const BackupFormatException(this.message);
  final String message;
  @override
  String toString() => message;
}

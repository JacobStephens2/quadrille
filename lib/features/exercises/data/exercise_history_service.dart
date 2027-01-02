import '../../../core/database/database.dart';
import '../../session/data/completed_set_entry_lookup.dart';
import '../domain/exercise_history.dart';

/// Observes complete Exercise history snapshots within one Local profile.
/// Display names match case-insensitively, independently of catalog/template
/// identity.
class ExerciseHistoryService {
  ExerciseHistoryService(QuadrilleDatabase db)
    : _completedSets = CompletedSetEntryLookup(db);

  final CompletedSetEntryLookup _completedSets;

  Stream<ExerciseHistory> watchForName(String displayName) =>
      _completedSets.watchForName(displayName).map(_fromEntries);

  ExerciseHistory _fromEntries(List<CompletedSetEntry> entries) {
    // Dart maps preserve insertion order from the sorted joined rows.
    final bySession = <String, ExerciseHistorySession>{};
    for (final (workout: session, exercise: _, entry: set) in entries) {
      final existing = bySession[session.id];
      if (existing == null) {
        bySession[session.id] = ExerciseHistorySession(
          sessionId: session.id,
          sessionName: session.name,
          date: session.startedAt,
          sets: [set],
        );
      } else {
        existing.sets.add(set);
      }
    }

    final sessions = bySession.values.toList();
    double? heaviest;
    double? bestE1rm;
    SetEntry? bestSet;
    for (final session in sessions) {
      for (final set in session.sets) {
        final pounds = weightInPounds(set);
        if (pounds != null && (heaviest == null || pounds > heaviest)) {
          heaviest = pounds;
        }
        final e1rm = estimatedOneRepMax(set);
        if (e1rm != null && (bestE1rm == null || e1rm > bestE1rm)) {
          bestE1rm = e1rm;
          bestSet = set;
        }
      }
    }
    return ExerciseHistory(
      sessions: sessions,
      stats: ExerciseStats(
        heaviestWeight: heaviest,
        bestEstimatedOneRepMax: bestE1rm,
        bestSet: bestSet,
        lastPerformed: sessions.isEmpty ? null : sessions.first.date,
        sessionCount: sessions.length,
      ),
    );
  }
}

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../session/data/completed_set_entry_lookup.dart';
import '../session/session_providers.dart';
import 'data/coach_repository.dart';
import 'data/next_set_query.dart';
import 'domain/next_set.dart';
import 'domain/set_choice.dart';

/// Wall clock for how long ago an exercise was last done.
final coachNowProvider = Provider<DateTime Function()>((ref) => DateTime.now);

final coachRepositoryProvider = Provider<CoachRepository>((ref) {
  return CoachRepository(ref.watch(databaseProvider));
});

/// Eligible completed Set entries for one exercise name. The live workout
/// keeps these loaded so a Set entry sheet can open with its suggestion.
final coachEntriesProvider = StreamProvider.autoDispose
    .family<List<CompletedSetEntry>, String>((ref, displayName) {
      return ref.watch(coachRepositoryProvider).watchEntries(displayName);
    });

/// What has worked for this lifter across all exercises before this workout.
/// Learned once per workout and kept while its screen is open.
final lifterHabitsProvider = FutureProvider.autoDispose
    .family<LifterHabits, String>((ref, sessionId) async {
      final startedAt = ref.watch(
        sessionProvider(
          sessionId,
        ).select((session) => session.loadedValue?.startedAt),
      );
      final unit = ref.watch(
        sessionGridProvider(sessionId).select(
          (grid) =>
              grid.value?.expand((row) => row.sets).firstOrNull?.weightUnit,
        ),
      );
      final coach = ref.watch(coachRepositoryProvider);
      if (startedAt == null || unit == null) return LifterHabits();
      return LifterHabits.of(
        habitHistories(
          entries: await coach.readHabitEntries(),
          startedAt: startedAt,
          unit: unit,
        ),
      );
    });

/// Up to three choices for one set, best first. Empty while history loads,
/// when nothing is known, or when the set already holds input.
final nextSetChoicesProvider = Provider.autoDispose
    .family<List<SetChoice>, ({String sessionId, String setId})>((ref, target) {
      final session = ref.watch(sessionProvider(target.sessionId)).loadedValue;
      final rows = ref.watch(sessionGridProvider(target.sessionId)).value;
      if (session == null || rows == null) return const [];
      for (final row in rows) {
        for (final set in row.sets) {
          if (set.id != target.setId) continue;
          if (!acceptsSuggestion(row, set)) return const [];
          final entries = ref
              .watch(coachEntriesProvider(row.exercise.displayName))
              .value;
          if (entries == null) return const [];
          final query = nextSetQuery(
            row: row,
            set: set,
            entries: entries,
            startedAt: session.startedAt,
            now: ref.watch(coachNowProvider)(),
          );
          if (query.history.isEmpty && query.today.isEmpty) return const [];
          // Suggestions do not wait for habits; they only sharpen the choice.
          final habits = ref.watch(lifterHabitsProvider(target.sessionId));
          return setChoices(suggestNextSet(query, habits: habits.value), query);
        }
      }
      return const [];
    });

/// Read afresh for each planning sheet.
final workoutPlanInputsProvider = FutureProvider.autoDispose
    .family<WorkoutPlanInputs, String>((ref, templateId) {
      return ref.watch(coachRepositoryProvider).readPlanInputs(templateId);
    });

/// Read afresh for each swap sheet, by Session exercise ID.
final swapOptionsProvider = FutureProvider.autoDispose
    .family<SwapOptions, String>((ref, sessionExerciseId) {
      return ref
          .watch(coachRepositoryProvider)
          .readSwapOptions(sessionExerciseId);
    });

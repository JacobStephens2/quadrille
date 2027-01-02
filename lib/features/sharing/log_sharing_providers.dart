import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/domain/enums.dart';
import '../../core/providers.dart';
import '../auth/auth_controller.dart';
import 'data/shared_log_reader.dart';
import 'domain/shared_log.dart';
import 'log_sharing_coordinator.dart';

/// What sharing would send now for the current Local profile. Stays on the
/// device; the screens show it before anyone agrees.
final sharedLogPreviewProvider =
    FutureProvider.autoDispose<Map<String, dynamic>>(
      (ref) async =>
          buildSharedLog(await readSharedLogRows(ref.watch(databaseProvider))),
    );

/// Finished workouts before the Today card may ask about sharing.
const int logSharingAskAfter = 5;

final _finishedWorkoutsProvider = StreamProvider.autoDispose<int>((ref) {
  final db = ref.watch(databaseProvider);
  final sessions = db.workoutSessions;
  final count = sessions.id.count();
  final query = db.selectOnly(sessions)
    ..addColumns([count])
    ..where(
      sessions.status.equalsValue(SessionStatus.completed) &
          sessions.deletedAt.isNull(),
    );
  return query.map((row) => row.read(count) ?? 0).watchSingle();
});

/// Whether this device has already asked the current profile about sharing.
class LogSharingAsked extends AsyncNotifier<bool> {
  /// Answers given in this run, which a slower read must not undo.
  final _answered = <String>{};

  @override
  Future<bool> build() async {
    final profile = ref.watch(currentProfileProvider);
    try {
      final store = ref.watch(profileStoreProvider);
      return await store.readLogSharingAsked(profile) ||
          _answered.contains(profile);
    } catch (_) {
      // Without a working store the answer could not be kept, so do not ask.
      return true;
    }
  }

  /// Any answer is final, including opening the sharing screen.
  Future<void> markAsked() async {
    final profile = ref.read(currentProfileProvider);
    _answered.add(profile);
    state = const AsyncData(true);
    try {
      await ref.read(profileStoreProvider).writeLogSharingAsked(profile);
    } catch (_) {
      /* still remembered until the app closes */
    }
  }
}

final logSharingAskedProvider = AsyncNotifierProvider<LogSharingAsked, bool>(
  LogSharingAsked.new,
);

/// Whether Today shows its one question. Uses only the launch's status answer.
final logSharingAskProvider = Provider.autoDispose<bool>((ref) {
  final status = ref.watch(logSharingStatusProvider);
  if (status == null || !status.available || status.sharing) return false;
  final asked = ref.watch(logSharingAskedProvider);
  if (asked.isLoading || asked.hasError || asked.value != false) return false;
  final finished = ref.watch(_finishedWorkoutsProvider);
  return !finished.isLoading &&
      !finished.hasError &&
      finished.value! >= logSharingAskAfter;
});

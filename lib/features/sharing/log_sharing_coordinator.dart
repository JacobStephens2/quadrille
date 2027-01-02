import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/database/database.dart';
import '../../core/providers.dart';
import '../auth/auth_controller.dart';
import '../auth/data/auth_api.dart';
import '../sync/sync_coordinator.dart';
import '../sync/sync_journal.dart';
import 'data/shared_log_reader.dart';
import 'domain/shared_log.dart';
import 'log_sharing_consent.dart';

/// The work lost its owner, or a later start or stop replaced it. This is
/// neither success nor failure.
class LogSharingSuperseded implements Exception {
  const LogSharingSuperseded();
}

/// Sharing was asked for with no finished workout to share.
class NothingToShare implements Exception {
  const NothingToShare();
}

class _SharingOwner {
  _SharingOwner(this.context, this.database, this.api);

  final AuthSyncContext context;
  final QuadrilleDatabase database;
  final AuthApi api;

  /// Starts and stops run one at a time; the latest one replaces the others
  /// and every check or refresh that began before it.
  Future<void> tail = Future.value();
  int commands = 0;
  Object latest = Object();
  Future<LogSharingStatus>? checking;
}

/// Log sharing between one verified account and its matching Local profile.
///
/// Ownership follows Account sync. Workouts leave the device only when someone
/// has just agreed, or when the server has just said that this account shares.
class LogSharingCoordinator {
  LogSharingCoordinator(this._ref) {
    _ref.listen(authSyncContextProvider, (_, _) => _invalidate());
    _ref.listen(currentProfileProvider, (_, _) => _invalidate());
    _ref.listen(databaseProvider, (_, _) => _invalidate());
    _ref.onDispose(_invalidate);
  }

  final Ref _ref;
  _SharingOwner? _owner;

  void _invalidate() => _owner = null;

  _SharingOwner _capture() {
    if (!_ref.mounted) throw const LogSharingSuperseded();
    final context = _ref.read(authSyncContextProvider);
    final profile = _ref.read(currentProfileProvider);
    if (context == null ||
        context.profileName != userProfileName(context.accountId) ||
        context.profileName != profile) {
      throw const LogSharingSuperseded();
    }
    final database = _ref.read(databaseProvider);
    final previous = _owner;
    if (previous != null &&
        identical(previous.context.generation, context.generation) &&
        identical(previous.database, database)) {
      return previous;
    }
    return _owner = _SharingOwner(
      context,
      database,
      _ref.read(authApiProvider),
    );
  }

  void _check(_SharingOwner owner, Object latest) {
    if (!_ref.mounted ||
        !identical(_owner, owner) ||
        !identical(owner.latest, latest) ||
        !identical(_ref.read(authSyncContextProvider), owner.context) ||
        _ref.read(currentProfileProvider) != owner.context.profileName ||
        !identical(_ref.read(databaseProvider), owner.database)) {
      throw const LogSharingSuperseded();
    }
  }

  LogSharingStatus _publish(_SharingOwner owner, LogSharingStatus status) {
    _ref.read(_knownStatusProvider.notifier).set((
      accountId: owner.context.accountId,
      status: status,
    ));
    return status;
  }

  Future<LogSharingStatus> _get(_SharingOwner owner, Object latest) async {
    _check(owner, latest);
    // Launch and an opening screen can ask at once; one answer serves both.
    final checking = owner.checking ??= owner.api.getLogSharing(
      bearer: owner.context.bearer,
      expectedAccount: owner.context.accountId,
    );
    try {
      final status = await checking;
      _check(owner, latest);
      return _publish(owner, status);
    } catch (_) {
      _check(owner, latest);
      rethrow;
    } finally {
      if (identical(owner.checking, checking)) owner.checking = null;
    }
  }

  Future<LogSharingStatus> _put(
    _SharingOwner owner,
    Object latest,
    Map<String, dynamic> log, {
    required bool agreed,
  }) {
    _check(owner, latest);
    return owner.api.putLogSharing(
      logSharingBody(log, agreed: agreed),
      bearer: owner.context.bearer,
      expectedAccount: owner.context.accountId,
    );
  }

  /// Asks the server; sends no workouts.
  Future<LogSharingStatus> status() async {
    final owner = _capture();
    while (owner.commands > 0) {
      await owner.tail;
    }
    return _get(owner, owner.latest);
  }

  Future<LogSharingStatus> _command(
    Future<LogSharingStatus> Function(_SharingOwner, Object) run,
  ) {
    final owner = _capture();
    final latest = owner.latest = Object();
    owner.checking = null;
    owner.commands++;
    final result = owner.tail.then((_) async {
      try {
        _check(owner, latest);
        final status = await run(owner, latest);
        _check(owner, latest);
        return _publish(owner, status);
      } catch (_) {
        _check(owner, latest);
        rethrow;
      } finally {
        owner.commands--;
      }
    });
    owner.tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  /// Shares this profile's log. Call only from someone's own agreement.
  Future<LogSharingStatus> start({required bool agreed}) async {
    if (!agreed) throw ArgumentError('Sharing needs an agreement.');
    return _command((owner, latest) async {
      final log = buildSharedLog(await readSharedLogRows(owner.database));
      if ((log['workouts'] as List).isEmpty) throw const NothingToShare();
      return _put(owner, latest, log, agreed: true);
    });
  }

  /// Stops sharing and deletes the server's copy.
  Future<LogSharingStatus> stop() async => _command(
    (owner, _) => owner.api.deleteLogSharing(
      bearer: owner.context.bearer,
      expectedAccount: owner.context.accountId,
    ),
  );

  /// The one status call of a launch or sign-in, after its pull has finished.
  Future<void> refreshOnLaunch() => _refresh(skipIfKnownOff: false);

  /// Keeps a shared log current. Costs nothing for accounts known not to share.
  Future<void> refreshAfterFinish() => _refresh(skipIfKnownOff: true);

  Future<void> _refresh({required bool skipIfKnownOff}) async {
    try {
      final owner = _capture();
      final known = _ref.read(logSharingStatusProvider);
      if (skipIfKnownOff && known != null && !known.sharing) return;
      final sync = _ref.read(syncCoordinatorProvider);
      await sync.settled();
      while (owner.commands > 0) {
        await owner.tail;
      }
      final latest = owner.latest;
      final status = await _get(owner, latest);
      if (!status.available || !status.sharing) return;
      // Signing in merges the account's rows after the launch pull.
      await sync.settled();
      _check(owner, latest);
      // A restored backup stays on this device until its owner merges it.
      if ((await SyncJournal(owner.database).read()).paused) return;
      final rows = await readSharedLogRows(owner.database);
      if (!rows.covers(status.workouts)) return;
      // Empty once every workout is deleted, which empties the shared copy too.
      final log = buildSharedLog(rows);
      final updated = await _put(owner, latest, log, agreed: false);
      _check(owner, latest);
      _publish(owner, updated);
    } catch (_) {
      /* best effort, and silent */
    }
  }
}

final logSharingCoordinatorProvider = Provider<LogSharingCoordinator>(
  LogSharingCoordinator.new,
);

class _KnownStatus
    extends Notifier<({String accountId, LogSharingStatus status})?> {
  @override
  ({String accountId, LogSharingStatus status})? build() => null;

  void set(({String accountId, LogSharingStatus status}) known) =>
      state = known;
}

final _knownStatusProvider =
    NotifierProvider<
      _KnownStatus,
      ({String accountId, LogSharingStatus status})?
    >(_KnownStatus.new);

/// The server's last answer about the signed-in account during this run, or
/// null when there is none. Reading it never makes a network call.
final logSharingStatusProvider = Provider<LogSharingStatus?>((ref) {
  final known = ref.watch(_knownStatusProvider);
  if (known == null) return null;
  final account = ref.watch(authSyncContextProvider)?.accountId;
  return account == known.accountId ? known.status : null;
});

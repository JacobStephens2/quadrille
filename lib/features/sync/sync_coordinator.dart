import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/database/database.dart';
import '../../core/providers.dart';
import '../auth/auth_controller.dart';
import '../auth/data/auth_api.dart';
import '../settings/data/settings_repository.dart';
import '../settings/settings_providers.dart';
import 'sync_journal.dart';

/// An invoked sync lost its owner. This is neither success nor an empty cloud.
class SyncSuperseded implements Exception {
  const SyncSuperseded();
}

class _SyncOwner {
  _SyncOwner(this.context, this.database, this.settings, this.api)
    : journal = SyncJournal(database);

  final AuthSyncContext context;
  final QuadrilleDatabase database;
  final SyncJournal journal;
  final SettingsRepository settings;
  final AuthApi api;
  Future<void> tail = Future.value();
}

/// Account sync owns lifetime, ordering, and persistence.
/// A generation has one FIFO; replacing it abandons that FIFO immediately.
class SyncCoordinator {
  SyncCoordinator(this._ref) {
    _ref.listen(authSyncContextProvider, (_, _) => _invalidate());
    _ref.listen(currentProfileProvider, (_, _) => _invalidate());
    _ref.listen(databaseProvider, (_, _) => _invalidate());
    _ref.onDispose(_invalidate);
  }

  final Ref _ref;
  _SyncOwner? _owner;

  void _invalidate() => _owner = null;

  _SyncOwner _capture() {
    if (!_ref.mounted) throw const SyncSuperseded();
    final context = _ref.read(authSyncContextProvider);
    final profile = _ref.read(currentProfileProvider);
    if (context == null ||
        context.profileName != userProfileName(context.accountId) ||
        context.profileName != profile) {
      throw const AuthException('Sign in with a verified account to sync.');
    }
    final database = _ref.read(databaseProvider);
    final previous = _owner;
    if (previous != null &&
        identical(previous.context.generation, context.generation) &&
        identical(previous.database, database)) {
      return previous;
    }
    return _owner = _SyncOwner(
      context,
      database,
      _ref.read(settingsRepositoryProvider),
      _ref.read(authApiProvider),
    );
  }

  void _check(_SyncOwner owner) {
    if (!_ref.mounted ||
        !identical(_owner, owner) ||
        !identical(_ref.read(authSyncContextProvider), owner.context) ||
        _ref.read(currentProfileProvider) != owner.context.profileName ||
        !identical(_ref.read(databaseProvider), owner.database)) {
      throw const SyncSuperseded();
    }
  }

  Future<T> _enqueue<T>(Future<T> Function(_SyncOwner) command) {
    // Capture synchronously at invocation, before waiting on the FIFO.
    final owner = _capture();
    final result = owner.tail.then((_) async {
      try {
        _check(owner);
        final value = await command(owner);
        _check(owner);
        return value;
      } catch (_) {
        _check(owner);
        rethrow;
      }
    });
    owner.tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  /// Push local workout rows; manual sync ignores Auto-sync.
  Future<int> uploadNow() async => _enqueue(_upload);

  Future<SyncCheckpoint> _checkpoint(
    _SyncOwner owner, {
    bool restore = false,
  }) async {
    _check(owner);
    final point = await owner.journal.read();
    _check(owner);
    if (point.paused && !restore) {
      throw const AuthException('Choose Merge with account to resume sync.');
    }
    return point;
  }

  Future<int> _upload(
    _SyncOwner owner, {
    bool retry = true,
    bool onlyChanges = false,
  }) async {
    final point = await _checkpoint(owner);
    final outgoing = await owner.database.transaction(
      () => owner.journal.prepare(point),
    );
    _check(owner);
    await owner.journal.check(point);
    _check(owner);
    if (onlyChanges && !outgoing.dirty) return point.revision;
    Map<String, dynamic>? merged;
    late final int revision;
    try {
      revision = await owner.api.putSync(
        outgoing.payload,
        basedOn: point.revision,
        bearer: owner.context.bearer,
        expectedAccount: owner.context.accountId,
        onMerged: (value) => merged = value,
      );
    } on AuthException catch (e) {
      if (!retry ||
          e.statusCode != 409 ||
          e.message != 'Cloud revision changed') {
        rethrow;
      }
      await _download(owner);
      return _upload(owner, retry: false, onlyChanges: true);
    }
    _check(owner);
    await owner.journal.receive(
      point,
      revision,
      merged ?? outgoing.payload,
      uploaded: true,
    );
    _check(owner);
    await _record(owner, revision);
    return revision;
  }

  Future<bool> downloadNow() async => _enqueue(_download);

  Future<bool> _download(
    _SyncOwner owner, {
    bool poll = false,
    bool restore = false,
  }) async {
    final point = await _checkpoint(owner, restore: restore);
    final remote = await owner.api.getSync(
      bearer: owner.context.bearer,
      expectedAccount: owner.context.accountId,
      since: poll && point.snapshot != null ? point.revision : null,
    );
    _check(owner);
    if (!remote.exists && !restore) return false;
    await owner.journal.receive(
      point,
      remote.revision,
      remote.payload ?? {'tables': {}},
    );
    _check(owner);
    await _record(owner, remote.revision);
    return remote.exists;
  }

  Future<void> mergeRestored() async => _enqueue((owner) async {
    final point = await _checkpoint(owner, restore: true);
    if (!point.paused) return;
    await _download(owner, restore: true);
    await _upload(owner, onlyChanges: true);
  });

  Future<void> resolve(
    Map<String, dynamic> choice, {
    required bool useDevice,
  }) async => _enqueue((owner) async {
    await _checkpoint(owner);
    await owner.journal.resolve(choice, useDevice: useDevice);
    _check(owner);
    if (useDevice) await _upload(owner, onlyChanges: true);
  });

  /// Polls are lightweight revision checks. Table changes and startup also
  /// compare the device against the durable cloud snapshot after a restart.
  Future<void> foreground({bool poll = false, bool inspect = false}) async {
    try {
      await _enqueue((owner) async {
        final point = await _checkpoint(owner);
        final settings = await owner.settings.read();
        _check(owner);
        if (!settings.autoSync) return;
        final dirty = inspect
            ? await owner.database.transaction(
                () => owner.journal.markPending(point),
              )
            : point.pending;
        _check(owner);
        if (dirty) {
          await _upload(owner, onlyChanges: true);
        } else if (poll) {
          await _download(owner, poll: true);
        }
      });
    } catch (_) {
      // Pending changes survive a network outage. The next foreground
      // check retries them, and a replacement owner has its own queue.
    }
  }

  Future<void> _record(_SyncOwner owner, int revision) async {
    _check(owner);
    await owner.settings.update(
      lastSyncedRevision: revision,
      lastSyncAt: Value(DateTime.now()),
    );
    _check(owner);
  }

  /// Sign-in's pull-merge-push is one command, even with Auto-sync off. Empty
  /// cloud still permits upload, while a failed or obsolete pull stops it.
  Future<void> onSignIn() async {
    try {
      await _enqueue((owner) async {
        await _download(owner);
        _check(owner);
        await _upload(owner);
      });
    } catch (_) {
      /* best effort */
    }
  }

  Future<void> _automatic({required bool upload}) async {
    try {
      await _enqueue((owner) async {
        final settings = await owner.settings.read();
        _check(owner);
        if (!settings.autoSync) return;
        if (upload) {
          await _upload(owner);
        } else {
          await _download(owner);
        }
      });
    } catch (_) {
      /* includes policy reads and ineligible accounts */
    }
  }

  Future<void> pushAfterFinish() => _automatic(upload: true);

  Future<void> pullOnLaunch() => _automatic(upload: false);

  /// Completes, without error, once no sync is under way or waiting.
  Future<void> settled() async {
    while (_owner != null) {
      final owner = _owner!;
      final tail = owner.tail;
      await tail;
      if (identical(_owner, owner) && identical(owner.tail, tail)) return;
    }
  }
}

final syncCoordinatorProvider = Provider<SyncCoordinator>(SyncCoordinator.new);

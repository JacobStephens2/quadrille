import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/database/database.dart';
import '../../core/database/workout_rows.dart';
import '../../core/providers.dart';
import '../backup/backup_providers.dart';
import '../backup/data/backup_service.dart';
import '../timer/timer_providers.dart';
import 'data/auth_api.dart';
import 'data/profile_store.dart';
import 'data/token_store.dart';

/// The account server (auth + per-user sync) lives same-origin at `/api`.
const String accountApiBaseUrl = 'https://quadrille.app/api';

/// Local DB profile name for a given account.
String userProfileName(String userId) => 'quadrille_user_$userId';

enum AuthStatus { localOnly, signedIn }

@immutable
class AuthState {
  const AuthState({required this.status, this.user});

  final AuthStatus status;
  final AuthUser? user;

  bool get isSignedIn => status == AuthStatus.signedIn;
  bool get isVerified => user?.emailVerified ?? false;
  bool get canSync => isSignedIn && isVerified;

  static const localOnly = AuthState(status: AuthStatus.localOnly);
}

final tokenStoreProvider = Provider<TokenStore>((ref) => TokenStore());

final profileStoreProvider = Provider<ProfileStore>((ref) => ProfileStore());

final authApiProvider = Provider<AuthApi>(
  (ref) => AuthApi(baseUrl: accountApiBaseUrl),
);

/// Owns the temporary destination connection while guest rows are carried over.
final adoptionWorkoutRowsProvider = Provider.autoDispose
    .family<WorkoutRows, String>((ref, profile) {
      final database = QuadrilleDatabase(profile);
      ref.onDispose(database.close);
      return WorkoutRows(database);
    });

final authControllerProvider = AsyncNotifierProvider<AuthController, AuthState>(
  AuthController.new,
);

/// A validated credential and its matching Local profile. Each publication is
/// a new ownership generation, even when the same account signs in again.
@immutable
class AuthSyncContext {
  const AuthSyncContext({
    required this.accountId,
    required this.profileName,
    required this.bearer,
    required this.generation,
  });

  final String accountId;
  final String profileName;
  final String? bearer;
  final Object generation;
}

/// The validated session for account sync and Rest timer Web Push. During a
/// transition, the UI can still show the previous account.
final authSyncContextProvider = Provider<AuthSyncContext?>((ref) {
  ref.watch(authControllerProvider);
  return ref.read(authControllerProvider.notifier)._syncContext;
});

String _platform() => kIsWeb ? 'web' : defaultTargetPlatform.name;

/// Owns auth state. Restores the session on launch (stored token on mobile,
/// cookie on web). Network failures resolve to local-only so the app still
/// works offline.
class AuthController extends AsyncNotifier<AuthState> {
  AuthApi get _api => ref.read(authApiProvider);
  TokenStore get _tokens => ref.read(tokenStoreProvider);
  AuthSyncContext? _syncContext;
  Object _transition = Object();
  bool _retryRestore = false;
  Future<void> _adoptionTail = Future.value();

  Object _begin({bool notify = true}) {
    _syncContext = null;
    _retryRestore = false;
    _transition = Object();
    if (notify) ref.notifyListeners();
    return _transition;
  }

  bool _isCurrent(Object transition) =>
      ref.mounted && identical(transition, _transition);

  void _check(Object transition) {
    if (!_isCurrent(transition)) {
      throw const AuthException('Account changed. Please try again.');
    }
  }

  AuthState _publishSession(Object transition, AuthSession? session) {
    _check(transition);
    if (session == null) return AuthState.localOnly;
    final user = session.user;
    final profile = userProfileName(user.id);
    if (user.emailVerified && ref.read(currentProfileProvider) == profile) {
      _syncContext = AuthSyncContext(
        accountId: user.id,
        profileName: profile,
        bearer: kIsWeb ? null : session.token,
        generation: transition,
      );
    }
    return AuthState(status: AuthStatus.signedIn, user: user);
  }

  // Persistent credential/profile writes cannot overtake one another. Network
  // requests stay outside this queue, so a stalled obsolete login cannot hold
  // up the next account. Every queued adoption checks its transition on entry.
  Future<void> _serializeAdoption(
    Object transition,
    Future<void> Function() action,
  ) {
    final result = _adoptionTail.then((_) {
      _check(transition);
      return action();
    });
    _adoptionTail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  @override
  Future<AuthState> build() async {
    final transition = _begin(notify: false);
    ref.onDispose(() {
      _transition = Object();
      _syncContext = null;
    });
    try {
      final session = await _restoreSession(transition);
      if (session != null) return _publishSession(transition, session);
    } catch (_) {
      if (_isCurrent(transition)) _retryRestore = true;
    }
    if (!ref.mounted) return AuthState.localOnly;
    if (!identical(transition, _transition)) {
      return state.value ?? AuthState.localOnly;
    }
    return AuthState.localOnly;
  }

  Future<void> retryOfflineRestore() async {
    if (!_retryRestore || !ref.mounted) return;
    final transition = _transition;
    _retryRestore = false;
    try {
      final session = await _restoreSession(transition);
      if (_isCurrent(transition)) {
        state = AsyncData(_publishSession(transition, session));
      }
    } catch (_) {
      if (_isCurrent(transition)) _retryRestore = true;
    }
  }

  Future<AuthSession?> _restoreSession(Object transition) async {
    final token = await _tokens.read();
    _check(transition);
    final user = await _api.me(bearer: token);
    _check(transition);
    if (user == null) return null;

    final profile = userProfileName(user.id);
    await _serializeAdoption(transition, () async {
      if (ref.read(currentProfileProvider) == profile) return;
      // The validated session authorizes the incoming account. Dismiss only
      // the outgoing profile's local alerts before switching.
      await _withOutgoingRestTimerRetired(
        transition,
        retireOutgoingWebPush: false,
        action: () => _switchProfile(transition, profile),
      );
    });
    return AuthSession(user: user, token: token);
  }

  Future<void> register(String email, String password) => _authenticate(
    () =>
        _api.register(email: email, password: password, platform: _platform()),
  );

  Future<void> login(String email, String password) => _authenticate(
    () => _api.login(email: email, password: password, platform: _platform()),
  );

  Future<void> _authenticate(Future<AuthSession> Function() request) async {
    final transition = _begin();
    Future<void> run() async {
      final session = await request();
      _check(transition);
      await _serializeAdoption(transition, () => _adopt(transition, session));
    }

    if (ref.read(currentProfileProvider) != localProfileName) {
      await _withOutgoingRestTimerRetired(
        transition,
        retireOutgoingWebPush: true,
        action: run,
      );
      return;
    }
    await run();
  }

  Future<void> _adopt(Object transition, AuthSession session) async {
    // Keep a durable source until destination merge commits. Supersession can
    // interrupt any wait, including guest wipe and credential/profile writes.
    final onGuest = ref.read(currentProfileProvider) == localProfileName;
    final profile = userProfileName(session.user.id);
    final BackupService? guestBackup = onGuest
        ? ref.read(backupServiceProvider)
        : null;
    if (guestBackup != null) {
      final guest = ref.read(databaseProvider);
      final guestRows = WorkoutRows(guest);
      final point = await guest.select(guest.syncCheckpoints).getSingleOrNull();
      _check(transition);
      final carry = await guestRows.exportSyncPayload();
      _check(transition);
      final destination = ref.listen(
        adoptionWorkoutRowsProvider(profile),
        (_, _) {},
      );
      try {
        await destination.read().merge(
          carry,
          pauseSync: point?.paused ?? false,
        );
        _check(transition);
      } finally {
        destination.close();
      }
    }
    if (session.token != null) await _tokens.write(session.token!);
    _check(transition);
    if (guestBackup != null) {
      await guestBackup.wipeAllData();
      _check(transition);
      // Finish the alert cancel and watch clear while this adoption still
      // owns the guest profile. Switching first would drop that cancel.
      await guestBackup.restTimerCleared;
      _check(transition);
    }
    await _switchProfile(transition, profile);
    state = AsyncData(_publishSession(transition, session));
  }

  Future<void> _switchProfile(Object transition, String name) async {
    final store = ref.read(profileStoreProvider);
    final previous = ref.read(currentProfileProvider);
    await store.write(name);
    try {
      _check(transition);
    } on AuthException {
      // The newer adoption is still queued. Leave the persisted pointer on
      // the active profile, even if the next session keeps that profile.
      await store.write(previous);
      rethrow;
    }
    ref.read(currentProfileProvider.notifier).set(name);
  }

  Future<T> _withOutgoingRestTimerRetired<T>(
    Object transition, {
    required bool retireOutgoingWebPush,
    required Future<T> Function() action,
  }) => ref
      .read(restTimerControllerProvider)
      .suspendForProfileTransition(
        retireOutgoingWebPush: retireOutgoingWebPush,
        stillCurrent: () => _isCurrent(transition),
        action: () async {
          _check(transition);
          return action();
        },
      );

  Future<void> logout() async {
    final transition = _begin();
    await _withOutgoingRestTimerRetired(
      transition,
      retireOutgoingWebPush: true,
      action: () async {
        final token = await _tokens.read();
        _check(transition);
        try {
          await _api.logout(bearer: token);
        } catch (_) {}
        _check(transition);
        await _serializeAdoption(transition, () async {
          await _tokens.clear();
          _check(transition);
          // The account's data stays in its own DB for the next sign-in.
          await _switchProfile(transition, localProfileName);
          _check(transition);
          state = const AsyncData(AuthState.localOnly);
        });
      },
    );
  }

  /// Re-checks the session (e.g. after verifying email in another tab).
  Future<void> refresh() async {
    final transition = _begin();
    final session = await _restoreSession(transition);
    state = AsyncData(_publishSession(transition, session));
  }

  Future<void> resendVerification() async {
    await _api.resendVerification(bearer: await _tokens.read());
  }
}

import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quadrille/core/database/database.dart';
import 'package:quadrille/core/domain/enums.dart';
import 'package:quadrille/core/providers.dart';
import 'package:quadrille/features/auth/auth_controller.dart';
import 'package:quadrille/features/auth/data/auth_api.dart';
import 'package:quadrille/features/auth/data/profile_store.dart';
import 'package:quadrille/features/settings/data/settings_repository.dart';

class MemoryProfiles extends ProfileStore {
  final asked = <String>{};
  bool broken = false;

  @override
  Future<bool> readLogSharingAsked(String profileName) async {
    if (broken) throw StateError('No storage');
    return asked.contains(profileName);
  }

  @override
  Future<void> writeLogSharingAsked(String profileName) async {
    if (broken) throw StateError('No storage');
    asked.add(profileName);
  }
}

class SharingAuth extends AuthController {
  AuthState initial = AuthState.localOnly;

  @override
  Future<AuthState> build() async => initial;

  void change(AuthState next) => state = AsyncData(next);
}

class _Context extends Notifier<AuthSyncContext?> {
  @override
  AuthSyncContext? build() => null;

  void set(AuthSyncContext? context) => state = context;
}

final _contextProvider = NotifierProvider<_Context, AuthSyncContext?>(
  _Context.new,
);

/// A request the test answers when it chooses to.
class Held {
  final entered = Completer<void>();
  final answer = Completer<http.Response>();

  Future<http.Response> call() {
    entered.complete();
    return answer.future;
  }
}

/// Accounts a and b over real in-memory profiles, and a server that follows
/// the /research/log contract unless a request is held or failed.
class SharingFixture {
  final databases = <QuadrilleDatabase>[];
  final requests = <http.Request>[];
  final profiles = MemoryProfiles();
  final auth = SharingAuth();
  final shared = <String, int>{};
  bool available = true;

  /// Answers in place of the server, unless it returns null.
  Future<http.Response>? Function(http.Request)? intercept;

  late ProviderContainer container;
  late QuadrilleDatabase a;
  late QuadrilleDatabase b;

  List<http.Request> get sharing =>
      requests.where((r) => r.url.path == '/research/log').toList();
  List<String> get methods => [for (final r in sharing) r.method];
  Iterable<http.Request> get puts => sharing.where((r) => r.method == 'PUT');

  http.Response status(String account) => http.Response(
    jsonEncode({
      'available': available,
      'sharing': shared.containsKey(account),
      'sharedAt': shared.containsKey(account) ? '2026-12-01T10:00:00Z' : null,
      'updatedAt': shared.containsKey(account) ? '2026-12-20T10:00:00Z' : null,
      'workouts': shared[account] ?? 0,
    }),
    200,
  );

  Future<http.Response> _serve(http.Request request) async {
    requests.add(request);
    final held = intercept?.call(request);
    if (held != null) return held;
    if (request.url.path == '/sync') {
      return http.Response('{"exists":false,"revision":1}', 200);
    }
    final account = request.headers['X-Quadrille-Expected-Account']!;
    if (request.method == 'DELETE') shared.remove(account);
    if (request.method == 'PUT') {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      final workouts = (body['log'] as Map)['workouts'] as List;
      if (body['consent'] != null || shared.containsKey(account)) {
        shared[account] = workouts.length;
      }
    }
    return status(account);
  }

  Future<QuadrilleDatabase> addDatabase() async {
    final db = QuadrilleDatabase.forTesting(NativeDatabase.memory());
    databases.add(db);
    await SettingsRepository(db).read();
    return db;
  }

  Future<void> open() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    a = await addDatabase();
    b = await addDatabase();
    container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWith(
          (ref) =>
              ref.watch(currentProfileProvider) == userProfileName('b') ? b : a,
        ),
        profileStoreProvider.overrideWithValue(profiles),
        authControllerProvider.overrideWith(() => auth),
        authSyncContextProvider.overrideWith(
          (ref) => ref.watch(_contextProvider),
        ),
        authApiProvider.overrideWithValue(
          AuthApi(baseUrl: 'https://account.test', client: MockClient(_serve)),
        ),
      ],
    );
    await container.read(authControllerProvider.future);
  }

  /// Signs in to a verified account; again for a new ownership generation.
  void signIn([String account = 'a']) {
    container
        .read(currentProfileProvider.notifier)
        .set(userProfileName(account));
    container
        .read(_contextProvider.notifier)
        .set(
          AuthSyncContext(
            accountId: account,
            profileName: userProfileName(account),
            bearer: 'token-$account',
            generation: Object(),
          ),
        );
    auth.change(signedIn(account));
  }

  static AuthState signedIn(String account, {bool verified = true}) =>
      AuthState(
        status: AuthStatus.signedIn,
        user: AuthUser(
          id: account,
          email: '$account@example.com',
          emailVerified: verified,
        ),
      );

  Future<void> addWorkouts(QuadrilleDatabase db, int count) async {
    for (var i = 0; i < count; i++) {
      final start = DateTime(2026, 11, 1 + i, 12);
      final id = '${db.hashCode}-$i';
      await db
          .into(db.workoutSessions)
          .insert(
            WorkoutSessionsCompanion.insert(
              id: id,
              name: 'Push A',
              status: const Value(SessionStatus.completed),
              startedAt: start,
              completedAt: Value(start.add(const Duration(minutes: 40))),
              createdAt: start,
              updatedAt: start,
            ),
          );
      await db
          .into(db.sessionExercises)
          .insert(
            SessionExercisesCompanion.insert(
              id: id,
              sessionId: id,
              displayName: identical(db, a) ? 'Back Squat' : 'Leg Press',
              orderLabel: '1',
              sortIndex: 0,
              createdAt: start,
              updatedAt: start,
            ),
          );
      await db
          .into(db.setEntries)
          .insert(
            SetEntriesCompanion.insert(
              id: id,
              sessionExerciseId: id,
              setNumber: 1,
              weight: const Value(100),
              reps: const Value(8),
              status: const Value(SetStatus.completed),
              completedAt: Value(start.add(const Duration(minutes: 5))),
              createdAt: start,
              updatedAt: start,
            ),
          );
    }
  }

  Future<void> close() async {
    container.dispose();
    for (final db in databases) {
      await db.close();
    }
  }
}

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quadrille/features/auth/data/auth_api.dart';

void main() {
  const base = 'https://quadrille.app/api';

  test('register posts credentials and returns user + token', () async {
    late http.Request captured;
    final api = AuthApi(
      baseUrl: base,
      client: MockClient((req) async {
        captured = req;
        return http.Response(
          jsonEncode({
            'token': 'sess-token',
            'user': {'id': 'u1', 'email': 'a@b.com', 'emailVerified': false},
          }),
          200,
        );
      }),
    );

    final session = await api.register(
      email: 'a@b.com',
      password: 'hunter2pass',
    );
    expect(captured.url.toString(), '$base/auth/register');
    expect(jsonDecode(captured.body)['email'], 'a@b.com');
    expect(session.token, 'sess-token');
    expect(session.user.email, 'a@b.com');
    expect(session.user.emailVerified, isFalse);
  });

  test('login error surfaces the server detail message', () async {
    final api = AuthApi(
      baseUrl: base,
      client: MockClient(
        (req) async => http.Response(
          jsonEncode({'detail': 'Invalid email or password'}),
          401,
        ),
      ),
    );
    expect(
      () => api.login(email: 'a@b.com', password: 'nope'),
      throwsA(
        isA<AuthException>().having(
          (e) => e.message,
          'message',
          'Invalid email or password',
        ),
      ),
    );
  });

  test('me returns null on 401 (signed out)', () async {
    final api = AuthApi(
      baseUrl: base,
      client: MockClient((req) async => http.Response('', 401)),
    );
    expect(await api.me(), isNull);
  });

  test('me sends the bearer token when provided', () async {
    late http.Request captured;
    final api = AuthApi(
      baseUrl: base,
      client: MockClient((req) async {
        captured = req;
        return http.Response(
          jsonEncode({
            'user': {'id': 'u1', 'email': 'a@b.com', 'emailVerified': true},
          }),
          200,
        );
      }),
    );
    final user = await api.me(bearer: 'tok');
    expect(captured.headers['Authorization'], 'Bearer tok');
    expect(user!.emailVerified, isTrue);
  });

  test('putSync sends payload and returns revision', () async {
    late http.Request captured;
    final api = AuthApi(
      baseUrl: base,
      client: MockClient((req) async {
        captured = req;
        return http.Response(jsonEncode({'revision': 7}), 200);
      }),
    );
    final rev = await api.putSync(
      {'format': 'quadrille.backup', 'version': 2},
      bearer: 'tok',
      expectedAccount: 'u1',
    );
    expect(captured.method, 'PUT');
    expect(captured.url.toString(), '$base/sync');
    expect(captured.headers['X-Quadrille-Expected-Account'], 'u1');
    expect(captured.headers['Authorization'], 'Bearer tok');
    expect(rev, 7);
  });

  test('getSync reports an empty cloud', () async {
    late http.Request captured;
    final api = AuthApi(
      baseUrl: base,
      client: MockClient((req) async {
        captured = req;
        return http.Response(
          jsonEncode({'exists': false, 'revision': 0, 'payload': null}),
          200,
        );
      }),
    );
    final remote = await api.getSync(bearer: 'tok', expectedAccount: 'u1');
    expect(remote.exists, isFalse);
    expect(captured.headers['X-Quadrille-Expected-Account'], 'u1');
    expect(captured.headers['Authorization'], 'Bearer tok');
  });

  for (final upload in [false, true]) {
    test(
      '${upload ? 'putSync' : 'getSync'} sends the account assertion without a web bearer',
      () async {
        late http.Request captured;
        final api = AuthApi(
          baseUrl: base,
          client: MockClient((request) async {
            captured = request;
            return http.Response(
              jsonEncode(upload ? {'revision': 2} : {'exists': false}),
              200,
            );
          }),
        );
        if (upload) {
          expect(
            await api.putSync({
              'tables': {},
            }, expectedAccount: 'cookie-account'),
            2,
          );
        } else {
          expect(
            (await api.getSync(expectedAccount: 'cookie-account')).exists,
            isFalse,
          );
        }
        expect(
          captured.headers['X-Quadrille-Expected-Account'],
          'cookie-account',
        );
        expect(captured.headers, isNot(contains('Authorization')));
      },
    );

    test(
      '${upload ? 'putSync' : 'getSync'} preserves the friendly account-changed error',
      () async {
        final api = AuthApi(
          baseUrl: base,
          client: MockClient(
            (_) async => http.Response(
              '{"detail":"Account changed. Please try again."}',
              409,
            ),
          ),
        );
        await expectLater(
          upload
              ? api.putSync({'tables': {}}, expectedAccount: 'a')
              : api.getSync(expectedAccount: 'a'),
          throwsA(
            isA<AuthException>()
                .having((e) => e.statusCode, 'status', 409)
                .having(
                  (e) => e.message,
                  'message',
                  'Account changed. Please try again.',
                ),
          ),
        );
      },
    );
  }

  test('network failure becomes a friendly AuthException', () async {
    final api = AuthApi(
      baseUrl: base,
      client: MockClient((req) async => throw Exception('boom')),
    );
    expect(
      () => api.login(email: 'a@b.com', password: 'x'),
      throwsA(isA<AuthException>()),
    );
  });

  group('log sharing', () {
    late http.Request captured;
    AuthApi answering(int status, Object body) => AuthApi(
      baseUrl: base,
      client: MockClient((req) async {
        captured = req;
        return http.Response(jsonEncode(body), status);
      }),
    );
    const sharing = {
      'available': true,
      'sharing': true,
      'sharedAt': '2026-12-01T10:00:00+00:00',
      'updatedAt': '2026-12-02T10:00:00+00:00',
      'workouts': 12,
    };

    test('reads, sends and deletes for the expected account', () async {
      final api = answering(200, sharing);
      final calls = {
        'GET': () => api.getLogSharing(bearer: 'tok', expectedAccount: 'u1'),
        'PUT': () => api.putLogSharing(
          {'consent': null, 'log': <String, dynamic>{}},
          bearer: 'tok',
          expectedAccount: 'u1',
        ),
        'DELETE': () =>
            api.deleteLogSharing(bearer: 'tok', expectedAccount: 'u1'),
      };
      for (final MapEntry(key: method, value: call) in calls.entries) {
        final status = await call();
        expect(captured.method, method);
        expect(captured.url.toString(), '$base/research/log');
        expect(captured.headers['X-Quadrille-Expected-Account'], 'u1');
        expect(captured.headers['Authorization'], 'Bearer tok');
        expect(status.sharing, isTrue);
        expect(status.sharedAt, DateTime.utc(2026, 12, 1, 10));
        expect(status.workouts, 12);
      }
    });

    test('an old server is not available, and cannot start or stop', () async {
      final api = answering(404, {'detail': 'Not Found'});
      final status = await api.getLogSharing(expectedAccount: 'u1');
      expect([status.available, status.sharing], [false, false]);
      final missing = throwsA(
        isA<AuthException>().having((e) => e.statusCode, 'statusCode', 404),
      );
      await expectLater(
        api.putLogSharing({}, expectedAccount: 'u1'),
        missing,
      );
      await expectLater(api.deleteLogSharing(expectedAccount: 'u1'), missing);
    });
  });
}

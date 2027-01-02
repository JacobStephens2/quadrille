import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:quadrille/app/theme.dart';
import 'package:quadrille/core/database/database.dart';
import 'package:quadrille/core/providers.dart';
import 'package:quadrille/features/auth/auth_controller.dart';
import 'package:quadrille/features/session/data/session_repository.dart';
import 'package:quadrille/features/settings/presentation/settings_screen.dart';
import 'package:quadrille/features/sharing/log_sharing_consent.dart';
import 'package:quadrille/features/sharing/log_sharing_coordinator.dart';
import 'package:quadrille/features/sharing/presentation/log_sharing_screen.dart';
import 'package:quadrille/features/sharing/presentation/shared_log_preview_screen.dart';
import 'package:quadrille/features/templates/data/template_repository.dart';
import 'package:quadrille/features/today/presentation/today_screen.dart';

import 'sharing_fixture.dart';

const _agree = logSharingAgreement;
const _share = 'Share my log';
const _stop = 'Stop sharing and delete';
const _row = 'Share my workout log';
const _question = 'Help make the coach better?';

void main() {
  late SharingFixture f;
  late GoRouter router;

  setUp(() async {
    f = SharingFixture();
    await f.open();
    router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (_, _) => const TodayScreen()),
        GoRoute(path: '/settings', builder: (_, _) => const SettingsScreen()),
        GoRoute(
          path: '/signin',
          builder: (_, _) => const Scaffold(body: Text('Sign-in screen')),
        ),
        GoRoute(
          path: '/share-log',
          builder: (_, _) => const LogSharingScreen(),
          routes: [
            GoRoute(
              path: 'preview',
              builder: (_, _) => const SharedLogPreviewScreen(),
            ),
          ],
        ),
      ],
    );
  });
  tearDown(() async {
    router.dispose();
    await f.close();
  });

  Future<void> drain(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  Future<void> open(
    WidgetTester tester,
    String path, {
    ThemeData? theme,
  }) async {
    router.go(path);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: f.container,
        child: MaterialApp.router(routerConfig: router, theme: theme),
      ),
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
    await drain(tester);
  }

  Future<void> tap(WidgetTester tester, String text) async {
    final target = find.text(text);
    await tester.ensureVisible(target);
    await tester.pump();
    await tester.tap(target);
    await drain(tester);
  }

  bool enabled(WidgetTester tester, String text) => tester
      .widget<ButtonStyleButton>(
        find.ancestor(
          of: find.text(text),
          matching: find.bySubtype<ButtonStyleButton>(),
        ),
      )
      .enabled;

  Future<void> launch(WidgetTester tester) => tester.runAsync(
    () => f.container.read(logSharingCoordinatorProvider).refreshOnLaunch(),
  );

  group('screen', () {
    testWidgets('shares only after the box is ticked, then stops', (
      tester,
    ) async {
      f.signIn();
      await tester.runAsync(() => f.addWorkouts(f.a, 2));
      await open(tester, '/share-log');
      for (final text in [
        logSharingWhy,
        logSharingOptional,
        ...logSharingSent,
        ...logSharingNeverSent,
        logSharingKept,
        logSharingStopping,
      ]) {
        expect(find.text(text), findsOneWidget);
      }
      expect(
        tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        isFalse,
      );
      expect(enabled(tester, _share), isFalse);

      await tap(tester, _agree);
      expect(enabled(tester, _share), isTrue);
      expect(f.puts, isEmpty);
      await tap(tester, _share);
      expect(f.puts, hasLength(1));
      expect(find.text('You are sharing your log'), findsOneWidget);
      expect(find.textContaining('Since '), findsOneWidget);
      expect(find.text('2 workouts shared'), findsOneWidget);
      expect(find.textContaining('Last updated '), findsOneWidget);

      await tap(tester, _stop);
      await tap(tester, 'Keep sharing');
      expect(f.shared, isNotEmpty);
      await tap(tester, _stop);
      await tap(tester, 'Stop and delete');
      expect(f.shared, isEmpty);
      expect(
        find.text('Sharing is off and the shared copy is deleted.'),
        findsOneWidget,
      );
      // Sharing again needs a new agreement.
      expect(enabled(tester, _share), isFalse);
    });

    testWidgets('a failed stop says that sharing is still on', (tester) async {
      f.signIn();
      f.shared['a'] = 4;
      // Stop stays available even after the owner switches the feature off.
      f.available = false;
      await open(tester, '/share-log');
      f.intercept = (_) => throw http.ClientException('offline');
      await tap(tester, _stop);
      await tap(tester, 'Stop and delete');
      expect(
        find.text(
          'Sharing is still on. The shared copy could not be deleted. '
          'Could not reach the server.',
        ),
        findsOneWidget,
      );
      expect(find.text('You are sharing your log'), findsOneWidget);
      expect(enabled(tester, _stop), isTrue);
    });

    testWidgets('puts Stop first when sharing began on another device', (
      tester,
    ) async {
      f.signIn();
      await open(tester, '/settings');
      await launch(tester);
      await drain(tester);
      await tester.scrollUntilVisible(find.text(_row), 200);
      await tap(tester, _row);
      router.pop();
      await drain(tester);
      f.shared['a'] = 2;
      await tap(tester, _row);
      expect(
        tester.getTopLeft(find.text(_stop)).dy,
        lessThan(tester.getTopLeft(find.text(logSharingWhy)).dy),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('a failed start is plain about what is known', (tester) async {
      f.signIn();
      await tester.runAsync(() => f.addWorkouts(f.a, 1));
      await open(tester, '/share-log');
      await tap(tester, _agree);
      f.intercept = (_) async => http.Response('{"detail":[{"x":1}]}', 422);
      await tap(tester, _share);
      expect(
        find.text(
          'Your log was not shared. The server had a problem. '
          'Please try again.',
        ),
        findsOneWidget,
      );
      f.intercept = (_) => throw http.ClientException('offline');
      await tap(tester, _share);
      expect(find.textContaining('may or may not be shared'), findsOneWidget);
      // The server had taken it after all.
      f.intercept = null;
      f.shared['a'] = 1;
      await tap(tester, 'Check again');
      expect(find.text('You are sharing your log'), findsOneWidget);
      expect(find.text('1 workout shared'), findsOneWidget);
    });

    testWidgets('a failed check offers another and no agreement', (
      tester,
    ) async {
      f.signIn();
      f.intercept = (_) => throw http.ClientException('offline');
      await open(tester, '/share-log');
      expect(
        find.textContaining('Could not check whether you are sharing.'),
        findsOneWidget,
      );
      expect(find.text(_agree), findsNothing);
      f.intercept = null;
      f.available = false;
      await tap(tester, 'Check again');
      expect(find.text('Sharing is not available right now.'), findsOneWidget);
    });

    testWidgets('needs a finished workout', (tester) async {
      f.signIn();
      await open(tester, '/share-log');
      expect(find.textContaining('Finish a workout first'), findsOneWidget);
      expect(find.text(_share), findsNothing);
    });

    testWidgets('a tick and an open question end with their account', (
      tester,
    ) async {
      f.signIn();
      await tester.runAsync(() async {
        await f.addWorkouts(f.a, 1);
        await f.addWorkouts(f.b, 1);
      });
      await open(tester, '/share-log');
      await tap(tester, _agree);
      f.signIn('b');
      await drain(tester);
      expect(enabled(tester, _share), isFalse);

      f.shared.addAll({'a': 1, 'b': 1});
      f.signIn();
      await drain(tester);
      await tap(tester, _stop);
      f.signIn('b');
      await drain(tester);
      await tap(tester, 'Stop and delete');
      expect(f.methods, isNot(contains('DELETE')));
      expect(f.shared.keys, containsAll(['a', 'b']));
    });

    testWidgets('signed out links to sign-in, unverified says to verify', (
      tester,
    ) async {
      await open(tester, '/share-log');
      expect(find.text(_agree), findsNothing);
      f.auth.change(SharingFixture.signedIn('a', verified: false));
      await drain(tester);
      expect(find.textContaining('Verify your email'), findsOneWidget);
      f.auth.change(AuthState.localOnly);
      await drain(tester);
      await tap(tester, 'Sign in or create an account');
      expect(find.text('Sign-in screen'), findsOneWidget);
      expect(f.requests, isEmpty);
    });

    testWidgets('shows and copies exactly the request that is sent', (
      tester,
    ) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      String? copied;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      f.signIn();
      await tester.runAsync(() => f.addWorkouts(f.a, 2));
      await open(tester, '/share-log');
      await tap(tester, 'See exactly what is sent');
      expect(find.textContaining('2 workouts, oldest first.'), findsOneWidget);
      expect(find.text('Day 1'), findsOneWidget);
      expect(find.text('40 min, before 2027'), findsNWidgets(2));
      expect(find.text('Set 1: 100 lb, 8 reps, at 5:00'), findsNWidgets(2));

      await tap(tester, 'Raw JSON');
      final shown = [
        for (final text in tester.widgetList<Text>(
          find.descendant(
            of: find.byType(ListView),
            matching: find.byType(Text),
          ),
        ))
          text.data,
      ].join();
      await tester.tap(find.byTooltip('Copy the raw JSON'));
      await drain(tester);
      await tester.pump(const Duration(seconds: 5)); // "Copied" has gone.
      expect(f.puts, isEmpty);
      router.pop();
      await drain(tester);
      await tap(tester, _agree);
      await tap(tester, _share);
      expect(shown, f.puts.single.body);
      expect(copied, f.puts.single.body);
    });

    for (final brightness in Brightness.values) {
      testWidgets('fits a small phone with large text in ${brightness.name}', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearAllTestValues);
        final semantics = tester.ensureSemantics();
        final theme = brightness == Brightness.dark
            ? QuadrilleTheme.dark()
            : QuadrilleTheme.light();
        f.signIn();
        await tester.runAsync(() => f.addWorkouts(f.a, 1));
        await open(tester, '/share-log', theme: theme);
        await tester.ensureVisible(find.text(_share));
        await drain(tester);
        await expectLater(tester, meetsGuideline(textContrastGuideline));
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await tap(tester, _agree);
        await tap(tester, _share);
        await tap(tester, _stop);
        expect(tester.takeException(), isNull);
        await expectLater(tester, meetsGuideline(textContrastGuideline));
        await tap(tester, 'Stop and delete');
        await tap(tester, 'See exactly what is sent');
        await tap(tester, 'Raw JSON');
        expect(tester.takeException(), isNull);
        semantics.dispose();
      });
    }
  });

  test('raw parts join to the body for any number of workouts', () {
    for (final count in [0, 1, 3]) {
      final log = {
        'version': 1,
        'workouts': [
          for (var i = 0; i < count; i++) {'day': i},
        ],
      };
      for (final agreed in [true, false]) {
        expect(
          rawBodyParts(log, agreed: agreed).join(),
          jsonEncode(logSharingBody(log, agreed: agreed)),
        );
      }
    }
  });

  group('Settings row', () {
    testWidgets('appears once the server offers sharing', (tester) async {
      f.signIn();
      await open(tester, '/settings');
      await tester.scrollUntilVisible(find.text(_row), 200);
      expect(f.methods, ['GET']);
      await tap(tester, _row);
      expect(find.text(logSharingWhy), findsOneWidget);
    });

    for (final (name, available, sharing, visible) in [
      ('off and not sharing', false, false, false),
      ('off but sharing', false, true, true),
    ]) {
      testWidgets('with the feature $name', (tester) async {
        f.signIn();
        f.available = available;
        if (sharing) f.shared['a'] = 1;
        await launch(tester);
        await open(tester, '/settings');
        await tester.scrollUntilVisible(find.text('Auto-sync'), 200);
        await drain(tester);
        expect(
          find.text(_row, skipOffstage: false),
          visible ? findsOneWidget : findsNothing,
        );
      });
    }

    testWidgets('comes back with Stop after an offline launch', (tester) async {
      f.signIn();
      f.shared['a'] = 3;
      f.intercept = (_) => throw http.ClientException('offline');
      await launch(tester);
      f.intercept = null;
      await open(tester, '/settings');
      await tester.scrollUntilVisible(find.text(_row), 200);
      expect(find.text('On'), findsOneWidget);
      expect(f.puts, isEmpty);
    });

    testWidgets('is absent offline and after signing out', (tester) async {
      f.signIn();
      f.intercept = (_) => throw http.ClientException('offline');
      await launch(tester);
      await open(tester, '/settings');
      expect(find.text(_row, skipOffstage: false), findsNothing);
      f.intercept = null;
      await launch(tester);
      f.auth.change(AuthState.localOnly);
      await drain(tester);
      expect(find.text(_row, skipOffstage: false), findsNothing);
    });
  });

  group('Today card', () {
    Future<void> today(WidgetTester tester, {int workouts = 5}) async {
      f.signIn();
      await tester.runAsync(() async {
        await f.addWorkouts(f.a, workouts);
        await TemplateRepository(f.a).createTemplate(name: 'Push A');
      });
      await launch(tester);
      await open(tester, '/');
    }

    testWidgets('asks after five workouts, and No thanks is final', (
      tester,
    ) async {
      await today(tester);
      expect(find.text(_question), findsOneWidget);
      expect(f.methods, ['GET']);
      await tap(tester, 'No thanks');
      expect(find.text(_question), findsNothing);
      expect(f.profiles.asked, {userProfileName('a')});
      // A later launch reads the stored answer.
      f.container.invalidate(profileStoreProvider);
      await drain(tester);
      expect(find.text(_question), findsNothing);
      expect(f.methods, ['GET']);
    });

    testWidgets('See what is shared opens the screen and is final', (
      tester,
    ) async {
      await today(tester);
      await tap(tester, 'See what is shared');
      expect(find.text(logSharingWhy), findsOneWidget);
      expect(f.puts, isEmpty);
      router.pop();
      await drain(tester);
      expect(find.text(_question), findsNothing);
      expect(f.profiles.asked, {userProfileName('a')});
    });

    testWidgets('stays away before five workouts', (tester) async {
      await today(tester, workouts: 4);
      expect(find.text('Push A'), findsWidgets);
      expect(find.text(_question), findsNothing);
    });

    testWidgets('stays away when off, sharing, or storage fails', (
      tester,
    ) async {
      f.available = false;
      await today(tester);
      expect(find.text(_question), findsNothing);
      f.available = true;
      f.shared['a'] = 5;
      await launch(tester);
      await drain(tester);
      expect(find.text(_question), findsNothing);
      f.shared.clear();
      f.profiles.broken = true;
      await launch(tester);
      await drain(tester);
      expect(find.text(_question), findsNothing);
    });

    testWidgets('stays away during a workout', (tester) async {
      await today(tester);
      await tester.runAsync(() async {
        final template = (await f.a.select(f.a.workoutTemplates).get()).single;
        await SessionRepository(f.a).startFromTemplate(template.id);
      });
      await drain(tester);
      expect(find.text('Workout in progress'), findsOneWidget);
      expect(find.text(_question), findsNothing);
    });

    testWidgets('another profile is asked for itself', (tester) async {
      f.profiles.asked.add(userProfileName('a'));
      await today(tester);
      expect(find.text(_question), findsNothing);
      await tester.runAsync(() => f.addWorkouts(f.b, 5));
      f.signIn('b');
      expect(f.container.read(databaseProvider), isA<QuadrilleDatabase>());
      await launch(tester);
      await drain(tester);
      expect(find.text(_question), findsOneWidget);
    });

    testWidgets('fits a small phone with large text', (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      await today(tester);
      await tester.scrollUntilVisible(find.text('See what is shared'), 200);
      expect(tester.takeException(), isNull);
    });
  });
}

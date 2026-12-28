import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:quadrille/core/domain/enums.dart';
import 'package:quadrille/features/session/session_starting.dart';
import 'package:quadrille/features/templates/data/template_repository.dart';
import 'package:quadrille/features/templates/presentation/template_detail_screen.dart';
import 'package:quadrille/features/today/presentation/today_screen.dart';

import 'session_starting_fixture.dart';

void main() {
  late StartingFixture fixture;
  late GoRouter router;
  late DateTime now;

  setUp(() async {
    now = DateTime(2026);
    fixture = StartingFixture(primerNow: () => now);
    await fixture.open();
    router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          pageBuilder: (_, _) => const NoTransitionPage(child: TodayScreen()),
        ),
        GoRoute(
          path: '/templates',
          pageBuilder: (_, _) =>
              const NoTransitionPage(child: Scaffold(body: Text('Away'))),
        ),
        GoRoute(
          path: '/detail',
          pageBuilder: (_, _) => const NoTransitionPage(
            child: TemplateDetailScreen(templateId: StartingFixture.templateId),
          ),
        ),
        GoRoute(
          path: '/session/:id',
          pageBuilder: (_, state) => NoTransitionPage(
            child: Scaffold(
              body: Text('Workout ${state.pathParameters['id']}'),
            ),
          ),
        ),
      ],
    );
  });
  tearDown(() async {
    router.dispose();
    await fixture.close();
  });

  Future<void> show(WidgetTester tester, String entry) async {
    router.go(entry);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: fixture.container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await drain(tester);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  }

  Finder control(String entry) => entry == '/'
      ? find.widgetWithText(ListTile, 'Push A')
      : find.byWidgetPredicate(
          (widget) => widget is IconButton && widget.tooltip == 'Start workout',
        );

  bool enabled(WidgetTester tester, String entry) => entry == '/'
      ? tester.widget<ListTile>(control(entry)).onTap != null
      : tester.widget<IconButton>(control(entry)).onPressed != null;

  Future<void> describeWorkout(WidgetTester tester, String text) async {
    await show(tester, '/');
    await tester.tap(find.text('Log a workout'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), text);
    await tester.pumpAndSettle();
  }

  VoidCallback? saveAction(WidgetTester tester) => tester
      .widget<FilledButton>(find.widgetWithText(FilledButton, 'Save'))
      .onPressed;

  testWidgets(
    'Log a workout without templates updates Today and History once',
    (tester) async {
      await TemplateRepository(
        fixture.a,
      ).archiveTemplate(StartingFixture.templateId);
      await describeWorkout(tester, 'Ridge hike\nWith a pack');
      final save = saveAction(tester)!;
      save();
      save();
      await drain(tester);
      await tester.pumpAndSettle();

      expect(find.text('Last completed workout'), findsOneWidget);
      expect(find.text('Ridge hike'), findsOneWidget);
      expect(find.text('Resume'), findsNothing);
      await tester.runAsync(() async {
        final workout = (await fixture.aRepository.watchHistory().first).single;
        expect(workout.generalNotes, 'Ridge hike\nWith a pack');
      });
    },
  );

  testWidgets(
    'Log a workout rejects blank input and Cancel discards the draft',
    (tester) async {
      await describeWorkout(tester, ' \n\t ');
      expect(saveAction(tester), isNull);
      await tester.enterText(find.byType(TextField), 'Long walk');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(
        await tester.runAsync(() => fixture.aRepository.watchHistory().first),
        isEmpty,
      );
    },
  );

  testWidgets('Log a workout retires a draft across profile changes', (
    tester,
  ) async {
    await describeWorkout(tester, 'Long walk');
    final save = saveAction(tester)!;
    fixture.switchTo('b');
    fixture.switchTo('a');
    save();
    await drain(tester);
    expect(find.textContaining('Your local profile changed'), findsOneWidget);
    await tester.runAsync(() async {
      expect(await fixture.aRepository.watchHistory().first, isEmpty);
      expect(await fixture.bRepository.watchHistory().first, isEmpty);
    });
  });

  testWidgets('Log a workout keeps the draft for retry after a write fails', (
    tester,
  ) async {
    await fixture.a.customStatement("""
      CREATE TRIGGER reject_workout BEFORE INSERT ON workout_sessions
      BEGIN SELECT RAISE(ABORT, 'Disk full'); END
    """);
    await describeWorkout(tester, 'Long walk');
    await tester.tap(find.text('Save'));
    await drain(tester);
    expect(
      find.text('Could not save workout. Please try again.'),
      findsOneWidget,
    );
    await tester.runAsync(
      () => fixture.a.customStatement('DROP TRIGGER reject_workout'),
    );
    await tester.tap(find.text('Save'));
    await drain(tester);
    await tester.pumpAndSettle();
    expect(find.text('Long walk'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('primer displays four cued steps and finishes at the grid', (
    tester,
  ) async {
    await show(tester, '/');
    await tester.tap(control('/'));
    await drain(tester);
    final saved = await tester.runAsync(
      () => fixture.aRepository.watchActiveSession().first,
    );
    await tester.tap(find.text('Start primer'));
    await tester.pump();
    expect(find.text('Step 1 of 4'), findsOneWidget);
    expect(find.text('Thoracic Windmills / Open-Books'), findsOneWidget);
    expect(
      find.text(
        '5 slow breaths per side: half-kneeling or side-lying against '
        'a wall, rotate the ribcage 180° open, hips and knees locked forward.',
      ),
      findsOneWidget,
    );
    now = now.add(const Duration(seconds: 60));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('Step 2 of 4'), findsOneWidget);
    expect(
      find.text('Supinated Band Pull-Aparts + Scapular Wall Slides'),
      findsOneWidget,
    );
    expect(
      find.text(
        '15 reps, palms up; pull the band across the collarbones '
        'while dropping shoulders down away from the ears.',
      ),
      findsOneWidget,
    );
    now = now.add(const Duration(seconds: 60));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('Step 3 of 4'), findsOneWidget);
    expect(
      find.text('Standing Ribcage Circles / Thoracic Circumduction'),
      findsOneWidget,
    );
    expect(
      find.text('8 circles each way, hands on hips, pelvis completely still.'),
      findsOneWidget,
    );
    now = now.add(const Duration(seconds: 60));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('Step 4 of 4'), findsOneWidget);
    expect(find.text('Deep Squat Pry + Ankle Rocks'), findsOneWidget);
    expect(
      find.text(
        '60 seconds: sink into a deep bodyweight squat holding an '
        'upright post, driving knees forward over the toes.',
      ),
      findsOneWidget,
    );
    now = now.add(const Duration(seconds: 60));
    await tester.pump(const Duration(milliseconds: 250));
    await drain(tester);
    expect(find.text('Workout ${saved!.id}'), findsOneWidget);
    await tester.runAsync(() async {
      expect(await fixture.aRepository.watchSession(saved.id).first, saved);
      expect(await fixture.aRepository.watchHistory().first, isEmpty);
    });
  });

  testWidgets('primer pause and skip controls keep the workout reachable', (
    tester,
  ) async {
    await show(tester, '/detail');
    await tester.tap(control('/detail'));
    await drain(tester);
    await tester.tap(find.text('Start primer'));
    await tester.pump();
    now = now.add(const Duration(seconds: 17));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.text('Pause'));
    await tester.pump();
    now = now.add(const Duration(minutes: 5));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Resume'), findsOneWidget);
    expect(find.text('Step 1 of 4'), findsOneWidget);
    await tester.tap(find.text('Skip step'));
    await tester.pump();
    expect(find.text('Step 2 of 4'), findsOneWidget);
    await tester.tap(find.text('Resume'));
    await tester.pump();
    expect(find.text('Pause'), findsOneWidget);
    await tester.tap(find.text('Skip step'));
    await tester.pump();
    expect(find.text('Step 3 of 4'), findsOneWidget);
    await tester.tap(find.text('Skip step'));
    await tester.pump();
    expect(find.text('Step 4 of 4'), findsOneWidget);
    await tester.tap(find.text('Skip step'));
    await drain(tester);
    expect(
      router.routeInformationProvider.value.uri.path,
      startsWith('/session/'),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('a primer from a retired profile cannot open its workout', (
    tester,
  ) async {
    await show(tester, '/');
    await tester.tap(control('/'));
    await drain(tester);
    await tester.tap(find.text('Start primer'));
    await tester.pump();
    fixture.switchTo('b');
    await drain(tester);
    expect(
      find.text('This workout belongs to a previous profile.'),
      findsOneWidget,
    );
    now = now.add(const Duration(minutes: 4));
    await tester.pump(const Duration(milliseconds: 250));
    expect(router.routeInformationProvider.value.uri.path, '/');
    await tester.tap(find.text('Close primer'));
    await drain(tester);
    expect(router.routeInformationProvider.value.uri.path, '/');
    expect(find.text('4-minute pre-workout'), findsNothing);
    expect(
      await tester.runAsync(
        () => fixture.bRepository.watchActiveSession().first,
      ),
      isNull,
    );
  });

  for (final entry in ['/', '/detail']) {
    testWidgets('$entry offers the primer before the session grid', (
      tester,
    ) async {
      await show(tester, entry);
      await tester.tap(control(entry));
      await drain(tester);
      expect(find.text('4-minute pre-workout'), findsOneWidget);
      expect(router.routeInformationProvider.value.uri.path, entry);
      await tester.tap(find.text('Skip primer'));
      await drain(tester);
      final saved = await tester.runAsync(
        () => fixture.aRepository.watchActiveSession().first,
      );
      expect(find.text('Workout ${saved!.id}'), findsOneWidget);
    });

    testWidgets('$entry shows pending and accepts duplicate taps only once', (
      tester,
    ) async {
      await show(tester, entry);
      final gate = StartingWait();
      fixture.aRepository.waiting = gate;
      await tester.tap(control(entry));
      await tester.tap(control(entry));
      await tester.pump();
      await tester.runAsync(() => gate.entered.future);
      expect(fixture.aRepository.submissions, 1);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(enabled(tester, entry), isFalse);
      gate.completion.complete();
      await drain(tester);
      await skipPrimer(tester);
      final saved = await tester.runAsync(
        () => fixture.aRepository.watchActiveSession().first,
      );
      expect(find.text('Workout ${saved!.id}'), findsOneWidget);
      expect(
        router.routeInformationProvider.value.uri.path,
        '/session/${saved.id}',
      );
    });

    testWidgets('$entry reports failure and enables retry', (tester) async {
      await show(tester, entry);
      fixture.aRepository.fail = true;
      await tester.tap(control(entry));
      await drain(tester);
      expect(
        find.text('Could not start this workout. Please try again.'),
        findsOneWidget,
      );
      expect(enabled(tester, entry), isTrue);
      expect(tester.takeException(), isNull);
      fixture.aRepository.fail = false;
      await tester.tap(control(entry));
      await drain(tester);
      await skipPrimer(tester);
      final saved = await tester.runAsync(
        () => fixture.aRepository.watchActiveSession().first,
      );
      expect(find.text('Workout ${saved!.id}'), findsOneWidget);
    });

    for (final fails in [false, true]) {
      testWidgets(
        '$entry suppresses stale ${fails ? 'error' : 'navigation'} after a profile switch',
        (tester) async {
          await show(tester, entry);
          final gate = StartingWait();
          fixture.aRepository.waiting = gate;
          fixture.aRepository.fail = fails;
          await tester.tap(control(entry));
          await tester.runAsync(() => gate.entered.future);
          fixture.switchTo('b');
          await drain(tester);
          expect(enabled(tester, entry), isTrue);
          gate.completion.complete();
          await drain(tester);
          expect(router.routeInformationProvider.value.uri.path, entry);
          expect(find.textContaining('Please try again'), findsNothing);
          expect(tester.takeException(), isNull);
          await tester.runAsync(() async {
            expect(
              await fixture.aRepository.watchActiveSession().first,
              fails ? isNull : isNotNull,
            );
            expect(
              await fixture.bRepository.watchActiveSession().first,
              isNull,
            );
          });
        },
      );

      testWidgets(
        '$entry removal retains accepted persistence without stale feedback (${fails ? 'failure' : 'success'})',
        (tester) async {
          await show(tester, entry);
          final gate = StartingWait();
          fixture.aRepository.waiting = gate;
          fixture.aRepository.fail = fails;
          final handle = fixture.container.read(
            sessionStartingProvider(StartingFixture.templateId),
          );
          await tester.tap(control(entry));
          await tester.runAsync(() => gate.entered.future);
          router.go('/templates');
          await drain(tester);
          expect(find.byType(TodayScreen), findsNothing);
          expect(find.byType(TemplateDetailScreen), findsNothing);
          gate.completion.complete();
          await drain(tester);
          expect(handle.isPending, isFalse);
          expect(find.text('Away'), findsOneWidget);
          expect(find.textContaining('Please try again'), findsNothing);
          expect(tester.takeException(), isNull);
          await tester.runAsync(() async {
            expect(
              await fixture.aRepository.watchActiveSession().first,
              fails ? isNull : isNotNull,
            );
          });
        },
      );
    }

    testWidgets(
      '$entry remount observes retained pending state and releases it on failure',
      (tester) async {
        await show(tester, entry);
        final gate = StartingWait();
        fixture.aRepository.waiting = gate;
        fixture.aRepository.fail = true;
        await tester.tap(control(entry));
        await tester.runAsync(() => gate.entered.future);
        router.go('/templates');
        await drain(tester);
        router.go(entry);
        await drain(tester);
        expect(enabled(tester, entry), isFalse);
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        gate.completion.complete();
        await drain(tester);
        expect(enabled(tester, entry), isTrue);
        fixture.aRepository.fail = false;
        await tester.tap(control(entry));
        await drain(tester);
        await skipPrimer(tester);
        expect(
          router.routeInformationProvider.value.uri.path,
          startsWith('/session/'),
        );
      },
    );
  }

  testWidgets('Today and Template detail share a pending start', (
    tester,
  ) async {
    await show(tester, '/');
    final gate = StartingWait();
    fixture.aRepository.waiting = gate;
    await tester.tap(control('/'));
    await tester.runAsync(() => gate.entered.future);
    router.go('/detail');
    await drain(tester);
    expect(enabled(tester, '/detail'), isFalse);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.tap(control('/detail'));
    expect(fixture.aRepository.submissions, 1);
    gate.completion.complete();
    await drain(tester);
    expect(enabled(tester, '/detail'), isTrue);
    expect(router.routeInformationProvider.value.uri.path, '/detail');
    // A later deliberate start remains available despite the first workout.
    await tester.tap(control('/detail'));
    await drain(tester);
    expect(fixture.aRepository.submissions, 2);
    await skipPrimer(tester);
    expect(
      router.routeInformationProvider.value.uri.path,
      startsWith('/session/'),
    );
  });

  testWidgets(
    'Today preserves template visibility and active-workout availability',
    (tester) async {
      final templates = TemplateRepository(fixture.a);
      final archived = await templates.createTemplate(name: 'Archived');
      await templates.archiveTemplate(archived);
      await show(tester, '/');
      expect(find.text('Archived'), findsNothing);
      expect(control('/'), findsOneWidget);
      final id = await tester.runAsync(
        () => fixture.aRepository.startFromTemplate(StartingFixture.templateId),
      );
      await drain(tester);
      expect(control('/'), findsNothing);
      expect(find.text('Resume'), findsOneWidget);
      expect(
        (await tester.runAsync(
          () => fixture.aRepository.watchSession(id!).first,
        ))!.status,
        SessionStatus.active,
      );
    },
  );

  testWidgets('Template detail keeps its start hidden for an empty template', (
    tester,
  ) async {
    await TemplateRepository(fixture.a).deleteExercise('press');
    await show(tester, '/detail');
    expect(control('/detail'), findsNothing);
  });
}

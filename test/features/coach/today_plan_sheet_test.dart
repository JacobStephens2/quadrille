import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:quadrille/app/theme.dart';
import 'package:quadrille/core/database/database.dart';
import 'package:quadrille/features/session/domain/session_grid.dart';
import 'package:quadrille/features/session/presentation/primer_dialog.dart';
import 'package:quadrille/features/session/session_time_limit.dart';
import 'package:quadrille/features/templates/presentation/template_detail_screen.dart';
import 'package:quadrille/features/today/presentation/today_screen.dart';

import '../session/session_starting_fixture.dart';

void main() {
  late StartingFixture f;
  late GoRouter router;

  setUp(() async {
    f = StartingFixture(primerNow: () => DateTime(2026));
    await f.open();
    // Press plus four more exercises: well over 30 minutes.
    for (var i = 2; i <= 5; i++) {
      await f.a
          .into(f.a.templateExercises)
          .insert(
            TemplateExercisesCompanion.insert(
              id: 'e$i',
              templateId: StartingFixture.templateId,
              displayName: 'Exercise $i',
              orderLabel: '$i',
              sortIndex: i * 100,
              targetSets: const Value(4),
              restSeconds: const Value(180),
              createdAt: DateTime(2026),
              updatedAt: DateTime(2026),
            ),
          );
    }
    router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (_, _) => const TodayScreen()),
        GoRoute(
          path: '/detail',
          builder: (_, _) => const TemplateDetailScreen(
            templateId: StartingFixture.templateId,
          ),
        ),
        GoRoute(
          path: '/session/:id',
          builder: (_, state) =>
              Scaffold(body: Text('Workout ${state.pathParameters['id']}')),
        ),
      ],
    );
  });
  tearDown(() async {
    router.dispose();
    await f.close();
  });

  Future<void> openPlan(
    WidgetTester tester, {
    String entry = '/',
    ThemeData? theme,
  }) async {
    router.go(entry);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: f.container,
        child: MaterialApp.router(routerConfig: router, theme: theme),
      ),
    );
    await drain(tester);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
    await tester.tap(find.byTooltip('Fit to your time'));
    await drain(tester);
    expect(find.text('How long have you got?'), findsOneWidget);
  }

  Future<List<SessionGridRow>> started(WidgetTester tester) async =>
      (await tester.runAsync(() async {
        final session = await f.aRepository.watchActiveSession().first;
        return f.aRepository.readGrid(session!.id);
      }))!;

  for (final entry in ['/', '/detail']) {
    testWidgets('$entry plans for 30 minutes and starts only that', (
      tester,
    ) async {
      await openPlan(tester, entry: entry);
      expect(find.text('Left out today'), findsNothing);
      await tester.tap(find.text('30 min'));
      await tester.pumpAndSettle();
      expect(find.text('Left out today'), findsOneWidget);
      final about = tester
          .widget<Text>(find.textContaining("Today's plan · about"))
          .data!;
      expect(
        int.parse(RegExp(r'\d+').firstMatch(about)![0]!),
        lessThanOrEqualTo(30),
      );

      await tester.tap(find.text('Start'));
      await drain(tester);
      expect(find.byType(PrimerDialog), findsOneWidget);
      await skipPrimer(tester);
      expect(
        find.textContaining(RegExp(r'^Workout [0-9a-f]+-')),
        findsOneWidget,
      );
      final rows = await started(tester);
      expect(rows.length, lessThan(5));
      expect(rows, isNotEmpty);
      // Remembered, to notice when the workout runs over.
      expect(
        f.container
            .read(sessionTimeLimitsProvider)[rows.first.exercise.sessionId]!
            .limit,
        const Duration(minutes: 30),
      );
      final template = await tester.runAsync(
        () => f.a.select(f.a.templateExercises).get(),
      );
      expect(template!.every((r) => r.deletedAt == null), isTrue);
      expect([for (final r in template) r.targetSets], [3, 4, 4, 4, 4]);
    });
  }

  testWidgets('Full workout starts the whole template', (tester) async {
    await openPlan(tester);
    await tester.tap(find.text('30 min'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Full workout'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Start full workout'));
    await drain(tester);
    await skipPrimer(tester);
    expect(await started(tester), hasLength(5));
    expect(f.aRepository.submissions, 1);
    expect(f.container.read(sessionTimeLimitsProvider), isEmpty);
  });

  testWidgets('the stepper moves in fives and closing starts nothing', (
    tester,
  ) async {
    await openPlan(tester);
    await tester.tap(find.text('45 min'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('5 minutes less'));
    await tester.pumpAndSettle();
    expect(find.text('40 min'), findsOneWidget);
    Navigator.of(tester.element(find.text('How long have you got?'))).pop();
    await drain(tester);
    expect(
      await tester.runAsync(() => f.aRepository.watchActiveSession().first),
      isNull,
    );
  });

  testWidgets('a profile change retires the open plan', (tester) async {
    await openPlan(tester);
    await tester.tap(find.text('30 min'));
    f.switchTo('b');
    await drain(tester);
    expect(
      find.text('Your local profile changed. Close this and reopen it.'),
      findsOneWidget,
    );
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Start'))
          .onPressed,
      isNull,
    );
  });

  for (final (name, theme) in [
    ('light', QuadrilleTheme.light()),
    ('dark', QuadrilleTheme.dark()),
  ]) {
    testWidgets('the plan fits a small phone with large text ($name)', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await openPlan(tester, theme: theme);
      await tester.tap(find.text('30 min'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }
}

import 'dart:async';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quadrille/app/theme.dart';
import 'package:quadrille/core/database/database.dart';
import 'package:quadrille/core/domain/enums.dart';
import 'package:quadrille/core/providers.dart';
import 'package:quadrille/features/auth/auth_controller.dart';
import 'package:quadrille/features/session/presentation/active_session_screen.dart';
import 'package:quadrille/features/session/session_time_limit.dart';
import 'package:quadrille/features/timer/timer_providers.dart';
import 'package:quadrille/features/watch/watch_providers.dart';

import '../session/session_starting_fixture.dart' show drain;
import '../session/set_entry_fixture.dart';
import '../timer/voice_audio_fixture.dart';
import 'coach_fixture.dart';

class _LocalAuth extends AuthController {
  @override
  Future<AuthState> build() async => AuthState.localOnly;
}

void main() {
  late CoachFixture f;
  late String sessionId;
  late DateTime now;
  const prompt = 'At this pace you will run past your 45 minutes.';

  ProviderContainer container(WidgetTester tester) => ProviderScope.containerOf(
    tester.element(find.byType(ActiveSessionScreen)),
  );

  /// Three exercises of three sets take about 19 minutes; the workout started
  /// [minutesAgo] and [limit] is what was chosen then.
  Future<void> show(
    WidgetTester tester, {
    int minutesAgo = 35,
    int? limit = 45,
    Size size = const Size(360, 1400),
    ThemeData? theme,
  }) async {
    now = DateTime(2026, 3, 8, 10);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
      f = CoachFixture();
      await f.seedTemplate([
        row('Bench', '1'),
        row('Fly', '2'),
        row('Raise', '3'),
      ]);
      sessionId = await f.sessions.startFromTemplate(f.templateId);
      await f.db
          .update(f.db.workoutSessions)
          .write(
            WorkoutSessionsCompanion(
              startedAt: Value(now.subtract(Duration(minutes: minutesAgo))),
            ),
          );
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(f.db),
          silentVoiceAudio,
          restTimerNowProvider.overrideWithValue(() => now),
          notificationServiceProvider.overrideWithValue(EntryNotifications()),
          watchServiceProvider.overrideWithValue(EntryWatch()),
          authControllerProvider.overrideWith(_LocalAuth.new),
        ],
        child: MaterialApp(
          theme: theme,
          home: ActiveSessionScreen(sessionId: sessionId),
        ),
      ),
    );
    if (limit != null) {
      container(tester)
          .read(sessionTimeLimitsProvider.notifier)
          .set(sessionId, Duration(minutes: limit));
    }
    await drain(tester);
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await tester.runAsync(f.close);
  }

  Future<Map<String, int>> sets(WidgetTester tester) async =>
      (await tester.runAsync(
        () async => {
          for (final row in await f.sessions.readGrid(sessionId))
            row.exercise.displayName: row.sets.length,
        },
      ))!;

  Future<void> openFromMenu(WidgetTester tester) async {
    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text("Fit what's left"));
    await drain(tester);
    expect(find.text('How much longer have you got?'), findsOneWidget);
  }

  testWidgets('prompt, preview, apply and undo', (tester) async {
    await show(tester);
    expect(find.text(prompt), findsOneWidget);
    await tester.tap(find.text("Fit what's left"));
    await drain(tester);
    // What is left of the 45 minutes.
    expect(find.text('Fit to 10 min'), findsOneWidget);
    expect(find.text('Left out today'), findsOneWidget);
    expect((await sets(tester)).values, [3, 3, 3]);

    await tester.tap(find.text('Fit to 10 min'));
    await drain(tester);
    final fitted = await sets(tester);
    expect(fitted.length, lessThan(3));
    expect(fitted, contains('Bench'));
    expect(find.text(prompt), findsNothing);

    await tester.tap(find.text('Undo'));
    await drain(tester);
    expect((await sets(tester)).values, [3, 3, 3]);
    expect(find.text('Undo'), findsNothing);
    expect(find.text(prompt), findsNothing);
    await close(tester);
  });

  testWidgets('the prompt waits for three minutes and stays dismissed', (
    tester,
  ) async {
    await show(tester, minutesAgo: 28);
    expect(find.text(prompt), findsNothing);
    now = now.add(const Duration(minutes: 5));
    await tester.pump(const Duration(milliseconds: 300));
    await drain(tester);
    expect(find.text(prompt), findsOneWidget);
    await tester.tap(find.byTooltip('Not now'));
    await drain(tester);
    expect(find.text(prompt), findsNothing);
    now = now.add(const Duration(minutes: 10));
    await tester.runAsync(() async {
      final bench = (await f.sessions.readGrid(sessionId)).first;
      await f.sessions.saveSet(bench.sets.first.id, weight: 100, reps: 8);
    });
    await drain(tester);
    expect(find.text(prompt), findsNothing);
    await close(tester);
  });

  testWidgets('without a limit the menu asks and keeps everything', (
    tester,
  ) async {
    await show(tester, limit: null);
    expect(find.text(prompt), findsNothing);
    await openFromMenu(tester);
    expect(find.text('As long as it takes'), findsOneWidget);
    expect(find.text('Keep everything'), findsOneWidget);
    await tester.tap(find.text('10 min'));
    await tester.pumpAndSettle();
    expect(find.text('Fit to 10 min'), findsOneWidget);
    await tester.tap(find.byTooltip('5 minutes more'));
    await tester.pumpAndSettle();
    expect(find.text('Fit to 15 min'), findsOneWidget);
    await tester.tap(find.text('30 min'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Keep everything'));
    await drain(tester);
    expect((await sets(tester)).values, [3, 3, 3]);
    expect(
      container(tester).read(sessionTimeLimitsProvider)[sessionId]!.limit,
      const Duration(minutes: 35 + 30),
    );
    await close(tester);
  });

  testWidgets('a workout that ended meanwhile is not changed', (tester) async {
    await show(tester);
    await openFromPrompt(tester);
    await tester.runAsync(() => f.sessions.completeSession(sessionId));
    await tester.tap(find.text('Fit to 10 min'));
    await drain(tester);
    expect(find.textContaining('Nothing was changed'), findsOneWidget);
    expect((await sets(tester)).values, [3, 3, 3]);
    await close(tester);
  });

  testWidgets('the rest timer announces what comes next, also after undo', (
    tester,
  ) async {
    await show(tester);
    final rows = (await tester.runAsync(() => f.sessions.readGrid(sessionId)))!;
    // Two sets of Bench done; the timer names its third.
    for (final set in rows.first.sets.take(2)) {
      await tester.runAsync(
        () => f.sessions.saveSet(set.id, weight: 100, reps: 8),
      );
      await drain(tester);
    }
    final c = container(tester);
    unawaited(
      c
          .read(restTimerControllerProvider)
          .start(
            duration: const Duration(minutes: 5),
            sessionId: sessionId,
            sessionExerciseId: rows.first.exercise.id,
            label: '1 · Bench (Set 3)',
          ),
    );
    await drain(tester);
    await openFromPrompt(tester);
    await tester.tap(find.text('Fit to 10 min'));
    await drain(tester);
    expect((await sets(tester))['Bench'], 2);
    expect(c.read(activeTimerProvider).value!.label, '2 · Fly (Set 1)');
    await tester.tap(find.text('Undo'));
    await drain(tester);
    expect(c.read(activeTimerProvider).value!.label, '1 · Bench (Set 3)');
    await close(tester);
  });

  for (final (name, theme) in [
    ('light', QuadrilleTheme.light()),
    ('dark', QuadrilleTheme.dark()),
  ]) {
    testWidgets('fits a small phone with large text ($name)', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final handle = tester.ensureSemantics();
      await show(tester, size: const Size(320, 568), theme: theme);
      await openFromPrompt(tester);
      expect(tester.takeException(), isNull);
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      await tester.tap(find.text('Fit to 10 min'));
      await drain(tester);
      expect(find.text('Undo'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      handle.dispose();
      await close(tester);
    });
  }

  testWidgets('a workout ended by sync offers no refit', (tester) async {
    await show(tester);
    expect(find.text(prompt), findsOneWidget);
    await tester.runAsync(
      () => f.db
          .update(f.db.workoutSessions)
          .write(
            WorkoutSessionsCompanion(
              status: const Value(SessionStatus.completed),
              completedAt: Value(now),
            ),
          ),
    );
    await drain(tester);
    expect(find.text(prompt), findsNothing);
    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pumpAndSettle();
    final item = tester.widget<PopupMenuItem<String>>(
      find.ancestor(
        of: find.text("Fit what's left"),
        matching: find.byType(PopupMenuItem<String>),
      ),
    );
    expect(item.enabled, isFalse);
    await close(tester);
  });
}

Future<void> openFromPrompt(WidgetTester tester) async {
  await tester.tap(find.widgetWithText(TextButton, "Fit what's left"));
  await drain(tester);
}

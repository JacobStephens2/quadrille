import 'dart:async';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quadrille/core/domain/enums.dart';
import 'package:quadrille/core/providers.dart';
import 'package:quadrille/features/auth/auth_controller.dart';
import 'package:quadrille/features/coach/coach_providers.dart';
import 'package:quadrille/features/coach/domain/set_choice.dart';
import 'package:quadrille/features/coach/presentation/set_choice_text.dart';
import 'package:quadrille/features/exercises/data/exercise_repository.dart';
import 'package:quadrille/features/session/domain/session_grid.dart';
import 'package:quadrille/features/session/presentation/active_session_screen.dart';
import 'package:quadrille/features/session/presentation/session_exercise_card.dart';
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

  Future<void> show(WidgetTester tester, {DateTime? now}) async {
    tester.view.physicalSize = const Size(360, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(f.db),
          silentVoiceAudio,
          coachNowProvider.overrideWithValue(() => now ?? DateTime(2026, 3, 8)),
          notificationServiceProvider.overrideWithValue(EntryNotifications()),
          watchServiceProvider.overrideWithValue(EntryWatch()),
          authControllerProvider.overrideWith(_LocalAuth.new),
        ],
        child: MaterialApp(home: ActiveSessionScreen(sessionId: sessionId)),
      ),
    );
    await drain(tester);
  }

  // Drift settles its closed streams on a timer, so close inside the test.
  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await tester.runAsync(f.close);
  }

  Future<void> seed(WidgetTester tester) => tester.runAsync(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    f = CoachFixture();
    final catalog = ExerciseRepository(f.db);
    for (final name in ['Bench', 'Dumbbell Press']) {
      await catalog.create(name: name, category: ExerciseCategory.push);
    }
    for (final month in [1, 2, 3]) {
      await f.workout(DateTime(2026, month), {
        'Bench': [lift(100, 8), lift(100, 8), lift(100, 8)],
        'Dumbbell Press': [lift(40, 8)],
      });
    }
    await f.seedTemplate([row('Bench', '1'), row('Fly', '2')]);
    sessionId = await f.sessions.startFromTemplate(f.templateId);
  });

  Future<List<SessionGridRow>> grid(WidgetTester tester) async =>
      (await tester.runAsync(() => f.sessions.readGrid(sessionId)))!;

  List<SetChoice> choices(WidgetTester tester, String setId) =>
      ProviderScope.containerOf(
        tester.element(find.byType(ActiveSessionScreen)),
      ).read(nextSetChoicesProvider((sessionId: sessionId, setId: setId)));

  String field(WidgetTester tester, String label) => tester
      .widget<TextField>(find.widgetWithText(TextField, label))
      .controller!
      .text;

  Finder tryLine(SetChoice choice, int set) => find.byWidgetPredicate(
    (widget) =>
        widget is RichText &&
        widget.text
            .toPlainText(includeSemanticsLabels: false)
            .startsWith(
              'Try ${setChoiceLabel(choice, WeightUnit.lb)} for set $set',
            ),
  );

  testWidgets('the next set shows its suggestion and updates after logging', (
    tester,
  ) async {
    await seed(tester);
    await show(tester);
    final sets = (await grid(tester)).first.sets;
    final first = choices(tester, sets[0].id).first;
    expect(tryLine(first, 1), findsOneWidget);

    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    expect(field(tester, 'Reps'), '${first.reps}');
    expect(double.parse(field(tester, 'Weight (lb)')), first.weight);
    expect(find.text(first.reason), findsOneWidget);
    // Nothing is saved until the lifter logs it.
    expect((await grid(tester)).first.completedCount, 0);
    await tester.tap(find.text('Log set'));
    await drain(tester);

    final second = choices(tester, sets[1].id).first;
    expect(tryLine(second, 2), findsOneWidget);
    expect(choices(tester, sets[0].id), isEmpty);
    expect((await grid(tester)).first.completedCount, 1);
    await close(tester);
  });

  testWidgets('a long break suggests less and hides the progress badge', (
    tester,
  ) async {
    await seed(tester);
    await show(tester, now: DateTime(2026, 4, 20));
    expect(
      find.textContaining('weeks off, so start lighter', findRichText: true),
      findsOneWidget,
    );
    expect(find.text('Ready to progress (+weight)'), findsNothing);
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    expect(find.text('Suggested'), findsOneWidget);
    expect(find.text('Ready to progress (+weight)'), findsNothing);
    await close(tester);
  });

  testWidgets('an exercise without history suggests nothing', (tester) async {
    await seed(tester);
    await show(tester);
    final fly = (await grid(tester)).last.sets.first;
    expect(choices(tester, fly.id), isEmpty);
    await close(tester);
  });

  testWidgets('busy equipment can be swapped for this workout', (tester) async {
    await seed(tester);
    await show(tester);
    expect(find.text('Swap'), findsNothing);
    await tester.tap(find.text('Equipment busy').first);
    await drain(tester);
    expect(find.text('Undo'), findsOneWidget);

    await tester.tap(find.text('Swap'));
    await drain(tester);
    expect(find.text('Swap Bench'), findsOneWidget);
    await tester.tap(find.text('Dumbbell Press'));
    await drain(tester);
    await tester.pumpAndSettle();
    expect(find.text('Swap'), findsNothing);
    final rows = await grid(tester);
    expect(rows.first.exercise.displayName, 'Dumbbell Press');
    // The replacement brings its own history.
    final choice = choices(tester, rows.first.sets.first.id).first;
    expect(choice.weight, lessThan(60));
    await close(tester);
  });

  testWidgets('busy equipment can wait until after the next exercise', (
    tester,
  ) async {
    await seed(tester);
    await show(tester);
    await tester.tap(find.text('Equipment busy').first);
    await drain(tester);
    await tester.tap(find.text('Do it later'));
    await drain(tester);
    final cards = tester
        .widgetList<SessionExerciseCard>(find.byType(SessionExerciseCard))
        .map((card) => card.row.exercise.displayName);
    expect(cards, ['Fly', 'Bench']);
    expect(find.text('Do it later'), findsNothing);
    await close(tester);
  });

  testWidgets('a started or last exercise gets fewer offers', (tester) async {
    await seed(tester);
    await tester.runAsync(() async {
      final bench = (await f.sessions.readGrid(sessionId)).first;
      await f.sessions.saveSet(bench.sets.first.id, weight: 100, reps: 8);
    });
    await show(tester);
    await tester.tap(find.text('Equipment busy').first);
    await drain(tester);
    expect(find.text('Swap'), findsNothing);

    await tester.tap(find.text('Equipment busy').last);
    await drain(tester);
    expect(find.text('Swap'), findsOneWidget);
    expect(find.text('Do it later'), findsNothing);
    await tester.tap(find.byTooltip('Keep waiting'));
    await tester.pump();
    expect(find.text('Swap'), findsNothing);
    await close(tester);
  });

  testWidgets('undoing the busy report withdraws the offer', (tester) async {
    await seed(tester);
    await show(tester);
    await tester.tap(find.text('Equipment busy').first);
    await drain(tester);
    await tester.tap(find.text('Undo'));
    await drain(tester);
    expect(find.text('Swap'), findsNothing);
    await close(tester);
  });

  testWidgets('a running rest timer follows a postponed exercise', (
    tester,
  ) async {
    await seed(tester);
    await show(tester);
    // Resting before Bench, as after a set of an earlier exercise.
    final rows = await grid(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ActiveSessionScreen)),
    );
    unawaited(
      container
          .read(restTimerControllerProvider)
          .start(
            duration: const Duration(minutes: 5),
            sessionId: sessionId,
            sessionExerciseId: rows.first.exercise.id,
            label: 'Bench · Set 1',
          ),
    );
    await drain(tester);
    expect(find.text('Bench · Set 1'), findsOneWidget);
    await tester.tap(find.text('Equipment busy').first);
    await drain(tester);
    await tester.tap(find.text('Do it later'));
    await drain(tester);
    final timer = container.read(activeTimerProvider).value!;
    expect(timer.sessionExerciseId, rows.last.exercise.id);
    expect(timer.label, contains('Fly'));
    await close(tester);
  });
}

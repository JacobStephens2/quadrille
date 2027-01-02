import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quadrille/app/theme.dart';
import 'package:quadrille/core/domain/enums.dart';
import 'package:quadrille/features/coach/domain/set_choice.dart';
import 'package:quadrille/features/session/presentation/set_entry_sheet.dart';

import '../session/set_entry_fixture.dart';

const choices = [
  SetChoice(weight: 105, reps: 6, reason: 'You hit 8 on every set, so go up'),
  SetChoice(weight: 100, reps: 8, reason: 'Same as last time'),
  SetChoice(weight: 102.5, reps: 8, reason: 'Based on the set you just did'),
];

void main() {
  Future<void> open(
    WidgetTester tester,
    EntryFixture f, {
    ThemeData? theme,
    List<SetChoice> offered = choices,
  }) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: f.container,
        child: MaterialApp(
          theme: theme,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showSetEntrySheet(
                  context,
                  row: f.row,
                  set: f.row.sets.first,
                  choices: offered,
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });
  }

  String field(WidgetTester tester, String label) => tester
      .widget<TextField>(find.widgetWithText(TextField, label))
      .controller!
      .text;

  testWidgets('the first choice prefills; tapping another only fills in', (
    tester,
  ) async {
    final f = await EntryFixture.create(tester, timed: false);
    await open(tester, f);
    expect(field(tester, 'Weight (lb)'), '105');
    expect(field(tester, 'Reps'), '6');
    expect(find.text('You hit 8 on every set, so go up'), findsOneWidget);

    await tester.tap(find.text('100 lb × 8'));
    await tester.pumpAndSettle();
    expect(field(tester, 'Weight (lb)'), '100');
    expect(field(tester, 'Reps'), '8');
    expect(find.text('Same as last time'), findsOneWidget);
    expect(f.sessions.writes, isEmpty);

    await tester.enterText(find.widgetWithText(TextField, 'Reps'), '7');
    await tester.pump();
    expect(find.text('Using your own numbers'), findsOneWidget);

    await tester.tap(find.text('Log set'));
    await f.flush(tester);
    await tester.pumpAndSettle();
    final saved = await f.saved(tester);
    expect((saved.weight, saved.reps), (100, 7));
  });

  testWidgets('left/right exercises fill both sides', (tester) async {
    final f = await EntryFixture.create(tester, timed: false, unilateral: true);
    await open(tester, f);
    expect(field(tester, 'Left reps'), '6');
    expect(field(tester, 'Right reps'), '6');
    await tester.tap(find.text('102.5 lb × 8'));
    await tester.pumpAndSettle();
    expect(field(tester, 'Left reps'), '8');
    expect(field(tester, 'Right reps'), '8');
    await tester.tap(find.text('Log set'));
    await f.flush(tester);
    await tester.pumpAndSettle();
    final saved = await f.saved(tester);
    expect((saved.weight, saved.reps), (102.5, null));
    expect((saved.leftReps, saved.rightReps), (8, 8));
  });

  testWidgets('skipping an untouched suggestion records no reps', (
    tester,
  ) async {
    final f = await EntryFixture.create(tester, timed: false);
    await open(tester, f);
    await tester.tap(find.text('Skip'));
    await f.flush(tester);
    await tester.pumpAndSettle();
    final saved = await f.saved(tester);
    expect(saved.status, SetStatus.skipped);
    expect(saved.reps, isNull);
  });

  testWidgets('skipping after changing only the weight records no reps', (
    tester,
  ) async {
    final f = await EntryFixture.create(tester, timed: false);
    await open(tester, f);
    await tester.enterText(find.widgetWithText(TextField, 'Weight (lb)'), '90');
    await tester.pump();
    await tester.tap(find.text('Skip'));
    await f.flush(tester);
    await tester.pumpAndSettle();
    expect((await f.saved(tester)).reps, isNull);
  });

  testWidgets('typing replaces the prefilled number that has the focus', (
    tester,
  ) async {
    TextEditingController controller(String label) => tester
        .widget<TextField>(find.widgetWithText(TextField, label))
        .controller!;
    const whole = TextSelection(baseOffset: 0, extentOffset: 1);
    final f = await EntryFixture.create(
      tester,
      timed: false,
      loadKind: LoadKind.bodyweight,
    );
    await open(
      tester,
      f,
      offered: const [
        SetChoice(reps: 9, reason: 'Aim for more reps than last time'),
        SetChoice(reps: 8, reason: 'Same as last time'),
      ],
    );
    expect(controller('Reps').selection, whole);
    // A field without a selection would take new digits in front.
    await tester.tap(find.text('8 reps'));
    await tester.pump();
    expect(controller('Reps').text, '8');
    expect(controller('Reps').selection, whole);
  });

  testWidgets('without choices nothing is suggested', (tester) async {
    final f = await EntryFixture.create(tester, timed: false);
    await open(tester, f, offered: const []);
    expect(find.text('Suggested'), findsNothing);
    expect(field(tester, 'Reps'), '');
  });

  for (final (name, theme) in [
    ('light', QuadrilleTheme.light()),
    ('dark', QuadrilleTheme.dark()),
  ]) {
    testWidgets('fits a small phone with large text ($name)', (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final semantics = tester.ensureSemantics();
      final f = await EntryFixture.create(tester, timed: false);
      await open(tester, f, theme: theme);
      expect(tester.takeException(), isNull);
      expect(find.bySemanticsLabel('105 lb, 6 reps'), findsOneWidget);
      semantics.dispose();
    });
  }
}

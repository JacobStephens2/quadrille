import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quadrille/core/database/database.dart';
import 'package:quadrille/core/domain/enums.dart';
import 'package:quadrille/core/providers.dart';
import 'package:quadrille/features/exercises/exercise_providers.dart';
import 'package:quadrille/features/exercises/presentation/exercise_detail_screen.dart';

import 'history_fixture.dart';

void main() {
  late QuadrilleDatabase db;
  late ProviderContainer container;

  setUp(() async {
    db = QuadrilleDatabase.forTesting(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(db)],
    );
    await HistoryFixture(db).workout('workout', status: SessionStatus.active);
    await db
        .into(db.exercises)
        .insert(
          ExercisesCompanion.insert(
            id: 'catalog-bench',
            name: 'Bench Press',
            createdAt: HistoryFixture.date,
            updatedAt: HistoryFixture.date,
          ),
        );
    container.listen(exerciseByIdProvider('catalog-bench'), (_, _) {});
    container.listen(exerciseHistoryProvider('Bench Press'), (_, _) {});
    await container.read(exerciseByIdProvider('catalog-bench').future);
    await container.read(exerciseHistoryProvider('Bench Press').future);
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  testWidgets('records equipment busy without logging a set and supports undo', (
    tester,
  ) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: ExerciseDetailScreen(exerciseId: 'catalog-bench'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Equipment busy times'), findsOneWidget);
    expect(find.text('No busy reports yet.'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Equipment busy'));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
    expect(find.text('1 busy report'), findsOneWidget);
    expect(find.textContaining('No logged sets yet.'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
    expect(find.text('No busy reports yet.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  void testBusyConfirmation(
    String description, {
    required bool initiallyAccessible,
    Duration? toggleAccessibilityAfter,
  }) {
    testWidgets(description, (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          FakeAccessibilityFeatures(accessibleNavigation: initiallyAccessible);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );

      try {
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(
              home: ExerciseDetailScreen(exerciseId: 'catalog-bench'),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final reportButton = find.widgetWithText(TextButton, 'Equipment busy');
        final confirmation = find.text('Equipment was busy');
        final undo = find.text('Undo');

        await tester.tap(reportButton);
        await tester.pumpAndSettle();
        expect(confirmation, findsOneWidget);
        expect(undo, findsOneWidget);

        var accessible = initiallyAccessible;
        if (toggleAccessibilityAfter != null) {
          await tester.pump(toggleAccessibilityAfter);
          await tester.pumpAndSettle();
          expect(confirmation, findsOneWidget);
          expect(undo, findsOneWidget);

          accessible = !initiallyAccessible;
          tester.platformDispatcher.accessibilityFeaturesTestValue =
              FakeAccessibilityFeatures(accessibleNavigation: accessible);
          await tester.pump();
        }
        final verificationTime = Duration(seconds: accessible ? 30 : 5);
        await tester.pump(
          verificationTime - (toggleAccessibilityAfter ?? Duration.zero),
        );
        await tester.pumpAndSettle();

        final expected = accessible ? findsOneWidget : findsNothing;
        expect(confirmation, expected);
        expect(undo, expected);
        expect(find.text('1 busy report'), findsOneWidget);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
      }
    });
  }

  testBusyConfirmation(
    'dismisses the busy report confirmation after the default timeout',
    initiallyAccessible: false,
  );
  testBusyConfirmation(
    'keeps the busy report confirmation with accessible navigation',
    initiallyAccessible: true,
  );
  testBusyConfirmation(
    'keeps Undo when accessible navigation is enabled before timeout',
    initiallyAccessible: false,
    toggleAccessibilityAfter: const Duration(seconds: 1),
  );
  testBusyConfirmation(
    'dismisses the confirmation when accessible navigation is disabled before timeout',
    initiallyAccessible: true,
    toggleAccessibilityAfter: const Duration(seconds: 1),
  );
  testBusyConfirmation(
    'dismisses the confirmation when accessible navigation is disabled after timeout',
    initiallyAccessible: true,
    toggleAccessibilityAfter: const Duration(seconds: 5),
  );

  testWidgets(
    'an open exercise detail shows a completed workout and its records',
    (tester) async {
      try {
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(
              home: ExerciseDetailScreen(exerciseId: 'catalog-bench'),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('No logged sets yet.'), findsOneWidget);
        expect(find.text('100 × 10'), findsNothing);

        await tester.runAsync(() async {
          await db
              .update(db.workoutSessions)
              .write(
                const WorkoutSessionsCompanion(
                  status: Value(SessionStatus.completed),
                ),
              );
          await Future<void>.delayed(const Duration(milliseconds: 20));
        });
        await tester.pumpAndSettle();

        expect(find.textContaining('No logged sets yet.'), findsNothing);
        expect(find.text('100 × 10'), findsOneWidget);
        expect(find.text('100 lb'), findsOneWidget);
        expect(find.text('133.3 lb'), findsOneWidget);
        expect(find.text('1'), findsOneWidget);

        await tester.runAsync(() async {
          await db
              .update(db.workoutSessions)
              .write(
                WorkoutSessionsCompanion(deletedAt: Value(HistoryFixture.date)),
              );
          await Future<void>.delayed(const Duration(milliseconds: 20));
        });
        await tester.pumpAndSettle();
        expect(find.textContaining('No logged sets yet.'), findsOneWidget);
        expect(find.text('100 × 10'), findsNothing);
        expect(find.text('0'), findsOneWidget);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
      }
    },
  );
}

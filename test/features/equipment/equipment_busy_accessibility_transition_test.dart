import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quadrille/core/database/database.dart';
import 'package:quadrille/core/providers.dart';
import 'package:quadrille/features/equipment/presentation/equipment_busy_card.dart';

void main() {
  for (final initiallyAccessible in [false, true]) {
    testWidgets(
      'accessible navigation changes from $initiallyAccessible while Undo is visible',
      (tester) async {
        final db = QuadrilleDatabase.forTesting(NativeDatabase.memory());
        final container = ProviderContainer(
          overrides: [databaseProvider.overrideWithValue(db)],
        );
        addTearDown(() async {
          container.dispose();
          await db.close();
        });
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            FakeAccessibilityFeatures(
              accessibleNavigation: initiallyAccessible,
            );

        try {
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(
                home: Scaffold(
                  body: EquipmentBusyButton(exerciseName: 'Bench Press'),
                ),
              ),
            ),
          );
          await tester.tap(find.text('Equipment busy'));
          await tester.pumpAndSettle();
          expect(find.text('Equipment was busy'), findsOneWidget);
          expect(find.text('Undo'), findsOneWidget);

          tester.platformDispatcher.accessibilityFeaturesTestValue =
              FakeAccessibilityFeatures(
                accessibleNavigation: !initiallyAccessible,
              );
          await tester.pump();
          await tester.pump(const Duration(seconds: 5));
          await tester.pumpAndSettle();

          final expected = initiallyAccessible ? findsNothing : findsOneWidget;
          expect(find.text('Equipment was busy'), expected);
          expect(find.text('Undo'), expected);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
        }
      },
    );
  }
}

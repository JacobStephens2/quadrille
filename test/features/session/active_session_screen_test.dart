import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quadrille/core/database/database.dart';
import 'package:quadrille/core/domain/rep_target.dart';
import 'package:quadrille/core/formatting/compact_number.dart';
import 'package:quadrille/core/domain/enums.dart';
import 'package:quadrille/core/notifications/notification_service.dart';
import 'package:quadrille/core/providers.dart';
import 'package:quadrille/features/auth/auth_controller.dart';
import 'package:quadrille/features/coach/coach_providers.dart';
import 'package:quadrille/features/session/data/session_repository.dart';
import 'package:quadrille/features/session/presentation/active_session_screen.dart';
import 'package:quadrille/features/session/presentation/session_exercise_card.dart';
import 'package:quadrille/features/templates/data/template_repository.dart';
import 'package:quadrille/features/templates/domain/template_exercise_draft.dart';
import 'package:quadrille/features/timer/timer_providers.dart';
import 'package:quadrille/features/watch/watch_providers.dart';
import 'package:quadrille/features/watch/watch_service.dart';
import 'package:quadrille/features/watch/watch_snapshot.dart';

import 'session_snapshot_fixture.dart';

import '../timer/voice_audio_fixture.dart';

class _Notifications implements NotificationService {
  String? body;

  @override
  Future<bool> ensurePermission() async => true;

  @override
  Future<void> scheduleRestComplete({
    required DateTime endsAt,
    required String title,
    required String body,
    bool voiceCuesEnabled = false,
    bool Function()? stillOwned,
  }) async {
    if (stillOwned != null && !stillOwned()) return;
    this.body = body;
  }

  @override
  Future<void> cancel({bool Function()? stillOwned}) async {}
}

class _Watch implements WatchService {
  @override
  Future<void> updateSnapshot(WatchSnapshot snapshot) async {}

  @override
  Future<void> clear() async {}
}

class _LocalAuth extends AuthController {
  @override
  Future<AuthState> build() async => AuthState.localOnly;
}

void main() {
  group('session notes', () {
    late QuadrilleDatabase db;
    late SessionRepository sessions;
    late TemplateRepository templates;
    late String templateId;
    late String sessionId;

    Future<void> startSession(
      WidgetTester tester, {
      String? notes,
      bool withExercise = true,
    }) async {
      db = QuadrilleDatabase.forTesting(NativeDatabase.memory());
      sessions = SessionRepository(db);
      templates = TemplateRepository(db);
      await tester.runAsync(() async {
        templateId = await templates.createTemplate(name: 'Push A', notes: notes);
        if (withExercise) {
          await templates.addExercise(
            templateId,
            TemplateExerciseDraft(displayName: 'Bench Press', orderLabel: '1A'),
          );
        }
        sessionId = await sessions.startFromTemplate(templateId);
      });
    }

    Future<void> showSession(WidgetTester tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            silentVoiceAudio,
            notificationServiceProvider.overrideWithValue(_Notifications()),
            watchServiceProvider.overrideWithValue(_Watch()),
            authControllerProvider.overrideWith(_LocalAuth.new),
          ],
          child: MaterialApp(home: ActiveSessionScreen(sessionId: sessionId)),
        ),
      );
      await tester.runAsync(() async {
        await sessions.watchGrid(sessionId).first;
      });
      await tester.pumpAndSettle();
    }

    Future<void> closeSession(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await tester.runAsync(db.close);
    }

    Future<void> saveNotes(WidgetTester tester, String? expected) async {
      await tester.tap(find.text('Save'));
      WorkoutSession? saved;
      // Drain Flutter's dialog futures and Drift's database work together.
      for (var attempt = 0; attempt < 20; attempt++) {
        await tester.pump(const Duration(milliseconds: 100));
        saved = await tester.runAsync<WorkoutSession?>(
          () => sessions.watchSession(sessionId).first,
        );
        if (saved?.generalNotes == expected) break;
      }
      expect(saved!.generalNotes, expected);
      await tester.pumpAndSettle();
    }

    testWidgets('shows primer above the first exercise and can collapse it', (
      tester,
    ) async {
      const primer =
          '4-minute primer\nThoracic Windmills\n'
          'Supinated Band Pull-Aparts\nStanding Ribcage Circles\n'
          'Deep Squat Ankle Rocks';
      await startSession(tester, notes: primer);
      await showSession(tester);

      expect(find.text(primer), findsOneWidget);
      expect(
        tester.getBottomLeft(find.text(primer)).dy,
        lessThan(tester.getTopLeft(find.byType(SessionExerciseCard).first).dy),
      );
      await tester.tap(find.text('Session notes'));
      await tester.pumpAndSettle();
      expect(find.text(primer), findsNothing);
      await tester.tap(find.text('Session notes'));
      await tester.pumpAndSettle();
      expect(find.text(primer), findsOneWidget);
      await closeSession(tester);
    });

    testWidgets('busy reports work for a template-only exercise without changing sets or rest', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await startSession(tester);
      await showSession(tester);

      await tester.tap(find.text('Equipment busy'));
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Busy times'));
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('1 busy report'), findsOneWidget);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ActiveSessionScreen)),
      );
      await tester.runAsync(() async {
        final sets = (await sessions.readGrid(sessionId)).single.sets;
        expect(sets, hasLength(3));
        expect(sets.every((s) => s.status == SetStatus.pending), isTrue);
        expect(await container.refresh(activeTimerProvider.future), isNull);
      });
      expect(tester.takeException(), isNull);
      await closeSession(tester);
    });

    testWidgets('edits persist after reopening and cancel preserves notes', (
      tester,
    ) async {
      await startSession(tester, notes: '4-minute primer');
      await showSession(tester);

      await tester.tap(find.byTooltip('Edit session notes'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '4-minute primer',
      );
      await tester.enterText(find.byType(TextField), 'Unsaved change');
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('4-minute primer'), findsOneWidget);

      await tester.tap(find.byTooltip('Edit session notes'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextField),
        'Primer complete\nKeep shoulders relaxed',
      );
      await saveNotes(tester, 'Primer complete\nKeep shoulders relaxed');
      await tester.runAsync(() async {
        expect(
          (await templates.watchTemplate(templateId).first)!.notes,
          '4-minute primer',
        );
      });
      await tester.pumpAndSettle();
      expect(find.text('Primer complete\nKeep shoulders relaxed'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await showSession(tester);
      expect(find.text('Primer complete\nKeep shoulders relaxed'), findsOneWidget);
      await closeSession(tester);
    });

    for (final initialNotes in <String?>[null, '', ' \n ']) {
      testWidgets('adds and clears notes on an empty session ($initialNotes)', (
        tester,
      ) async {
        await startSession(tester, notes: initialNotes, withExercise: false);
        await showSession(tester);
        expect(find.byType(ExpansionTile), findsNothing);
        expect(find.text('This session has no exercises.'), findsOneWidget);

        await tester.tap(find.byTooltip('Edit session notes'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byType(TextField),
          '  Standing Ribcage Circles  ',
        );
        await saveNotes(tester, 'Standing Ribcage Circles');
        expect(find.text('Standing Ribcage Circles'), findsOneWidget);

        await tester.tap(find.byTooltip('Edit session notes'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), ' \n ');
        await saveNotes(tester, null);
        expect(find.byType(ExpansionTile), findsNothing);
        expect(find.text('This session has no exercises.'), findsOneWidget);
        await closeSession(tester);
      });
    }
  });

  for (final unilateral in [false, true]) {
    for (final ready in [false, true]) {
      testWidgets(
        'last-session reference and prefill (unilateral=$unilateral, ready=$ready)',
        (tester) async {
          final db = QuadrilleDatabase.forTesting(NativeDatabase.memory());
          final sessions = SessionRepository(db);
          late String sessionId;
          await tester.runAsync(() async {
            final templates = TemplateRepository(db);
            final templateId = await templates.createTemplate(name: 'Push A');
            await templates.addExercise(
              templateId,
              TemplateExerciseDraft(
                displayName: 'Press',
                orderLabel: '1',
                targetSets: 4,
                repTarget: RepTarget.reps(6, 10),
                isUnilateral: unilateral,
              ),
            );
            final previousId = await sessions.startFromTemplate(templateId);
            for (final set in (await sessions.readGrid(previousId)).single.sets) {
              final reps = !ready && set.setNumber == 4 ? 9 : 10;
              await sessions.saveSet(
                set.id,
                weight: 70,
                reps: unilateral ? null : reps,
                leftReps: unilateral ? 10 : null,
                rightReps: unilateral ? reps : null,
                rpe: set.setNumber == 1 ? 10 : null,
              );
            }
            await sessions.completeSession(previousId);
            final previousDate = DateTime(2025, 8, 15, 12);
            await (db.update(db.workoutSessions)
                  ..where((session) => session.id.equals(previousId)))
                .write(WorkoutSessionsCompanion(startedAt: Value(previousDate)));
            sessionId = await sessions.startFromTemplate(templateId);
          });

          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                databaseProvider.overrideWithValue(db),
                silentVoiceAudio,
                notificationServiceProvider.overrideWithValue(_Notifications()),
                watchServiceProvider.overrideWithValue(_Watch()),
                authControllerProvider.overrideWith(_LocalAuth.new),
                // A week after the earlier workout, so no break to ease back from.
                coachNowProvider.overrideWithValue(
                  () => DateTime(2025, 8, 22, 12),
                ),
              ],
              child: MaterialApp(
                home: ActiveSessionScreen(sessionId: sessionId),
              ),
            ),
          );
          await tester.runAsync(() async {
            await sessions.watchGrid(sessionId).first;
          });
          await tester.pumpAndSettle();
          final summary = unilateral
              ? 'Last: 70 lb × L10/R10 @0, L10/R10, L10/R10, L10/R${ready ? 10 : 9}'
              : 'Last: 70 lb × 10 @0, 10, 10, ${ready ? 10 : 9}';
          final datedSummary = find.text('$summary · Aug 15, 2025');
          expect(datedSummary, findsOneWidget);
          final badge = find.text('Ready to progress (+weight)');
          expect(badge, ready ? findsOneWidget : findsNothing);

          await tester.tap(find.text('Set 1').first);
          await tester.pumpAndSettle();

          expect(datedSummary, findsNWidgets(2));
          expect(badge, ready ? findsNWidgets(2) : findsNothing);
          final weight = find.widgetWithText(TextField, 'Weight (lb)');
          // The coach's first choice prefills weight and reps, on both sides.
          final set = (await tester.runAsync(
            () => sessions.readGrid(sessionId),
          ))!.single.sets.first;
          final choice = ProviderScope.containerOf(
            tester.element(find.byType(ActiveSessionScreen)),
          ).read(
            nextSetChoicesProvider((sessionId: sessionId, setId: set.id)),
          ).first;
          expect(
            tester.widget<TextField>(weight).controller!.text,
            compactNumber(choice.weight!),
          );
          for (final label in unilateral
              ? ['Left reps', 'Right reps']
              : ['Reps']) {
            final reps = find.widgetWithText(TextField, label);
            expect(
              tester.widget<TextField>(reps).controller!.text,
              '${choice.reps}',
            );
          }
          // The suggestion is only an input default; opening the sheet writes nothing.
          await tester.runAsync(() async {
            expect(
              (await sessions.readGrid(sessionId)).single.sets.first.weight,
              isNull,
            );
          });

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pumpAndSettle();
          await tester.runAsync(db.close);
        },
      );
    }
  }

  group('workout set status', () {
    late QuadrilleDatabase db;
    late SessionRepository sessions;
    late String sessionId;

    Future<void> withSession(
      WidgetTester tester,
      List<String> exercises,
      Future<void> Function() run,
    ) async {
      db = QuadrilleDatabase.forTesting(NativeDatabase.memory());
      sessions = SessionRepository(db);
      try {
        await tester.runAsync(() async {
          final templates = TemplateRepository(db);
          final templateId = await templates.createTemplate(name: 'Push A');
          for (final (index, name) in exercises.indexed) {
            await templates.addExercise(
              templateId,
              TemplateExerciseDraft(
                displayName: name,
                orderLabel: '${index + 1}',
                targetSets: 1,
              ),
            );
          }
          sessionId = await sessions.startFromTemplate(templateId);
        });
        await run();
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        await tester.runAsync(db.close);
      }
    }

    Future<void> showSession(WidgetTester tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            silentVoiceAudio,
            notificationServiceProvider.overrideWithValue(_Notifications()),
            watchServiceProvider.overrideWithValue(_Watch()),
            authControllerProvider.overrideWith(_LocalAuth.new),
          ],
          child: MaterialApp(home: ActiveSessionScreen(sessionId: sessionId)),
        ),
      );
      await tester.runAsync(() => sessions.watchGrid(sessionId).first);
      await tester.pumpAndSettle();
    }

    Future<void> waitForScreen(WidgetTester tester, Finder updated) async {
      // Drain both Flutter's frame queue and Drift's database futures.
      for (
        var attempt = 0;
        attempt < 20 && updated.evaluate().isEmpty;
        attempt++
      ) {
        await tester.pump(const Duration(milliseconds: 100));
        await tester.runAsync(() => sessions.watchGrid(sessionId).first);
      }
      await tester.pumpAndSettle();
      expect(updated, findsOneWidget);
    }

    testWidgets('shows All sets logged after logging the final pending set', (
      tester,
    ) async {
      await withSession(tester, ['Bench Press'], () async {
        await showSession(tester);

        expect(find.text('All sets logged'), findsNothing);
        expect(find.textContaining('No sets remaining'), findsNothing);
        await tester.tap(find.text('Finish'));
        await tester.pumpAndSettle();
        expect(find.text('Finish workout?'), findsOneWidget);
        expect(
          find.text('0 sets logged. Move this session to history?'),
          findsOneWidget,
        );
        await tester.tap(find.text('Keep going'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('Set 1').first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Log set'));
        await waitForScreen(tester, find.textContaining('since last set'));

        expect(find.text('All sets logged'), findsOneWidget);
      });
    });

    testWidgets('keeps the status hidden when an earlier set is pending', (
      tester,
    ) async {
      await withSession(tester, ['Bench Press', 'Overhead Press'], () async {
        await showSession(tester);
        final lastExercise = find.ancestor(
          of: find.text('Overhead Press'),
          matching: find.byType(SessionExerciseCard),
        );
        await tester.tap(
          find.descendant(of: lastExercise, matching: find.text('Set 1')).first,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Log set'));
        await waitForScreen(tester, find.text('Exercise complete'));

        expect(find.text('All sets logged'), findsNothing);
        expect(find.textContaining('No sets remaining'), findsNothing);
      });
    });

    testWidgets('clears All sets logged until a newly added set is skipped', (
      tester,
    ) async {
      await withSession(tester, ['Bench Press'], () async {
        await tester.runAsync(() async {
          final rows = await sessions.readGrid(sessionId);
          await sessions.saveSet(rows.single.sets.single.id, reps: 8);
        });
        await showSession(tester);
        expect(find.text('All sets logged'), findsOneWidget);

        await tester.tap(find.widgetWithText(ActionChip, 'Set'));
        await waitForScreen(tester, find.text('1/2'));
        expect(find.text('All sets logged'), findsNothing);
        expect(find.textContaining('No sets remaining'), findsNothing);

        await tester.tap(find.text('Set 2').first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Skip'));
        await waitForScreen(tester, find.text('skip'));
        expect(find.text('All sets logged'), findsNothing);
        expect(find.text('No sets remaining · 1 skipped'), findsOneWidget);
      });
    });

    testWidgets(
      'shows the resumed status above the rest timer while scrolling',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);

        await withSession(
          tester,
          [
            'Bench Press',
            'Overhead Press',
            'Incline Dumbbell Press',
            'Cable Fly',
            'Lateral Raise',
            'Triceps Pushdown',
          ],
          () async {
            await tester.runAsync(() async {
              final rows = await sessions.readGrid(sessionId);
              for (final row in rows) {
                await sessions.saveSet(row.sets.single.id, reps: 8);
              }
            });
            await showSession(tester);
            await tester.tap(find.byTooltip("Start rest (2')").first);
            final resting = find.text('Resting');
            await waitForScreen(tester, resting);

            final status = find.text('All sets logged');
            final finish = find.text('Finish');
            final statusBounds = tester.getRect(status);
            final finishBounds = tester.getRect(finish);
            expect(statusBounds.left, greaterThanOrEqualTo(0));
            expect(statusBounds.right, lessThan(finishBounds.left));
            expect(
              statusBounds.bottom,
              lessThan(tester.getTopLeft(resting).dy),
            );
            expect(find.text('Triceps Pushdown').hitTestable(), findsNothing);

            final lastExercise = find.text('Triceps Pushdown');
            await tester.scrollUntilVisible(lastExercise, 300);
            await tester.pumpAndSettle();

            expect(lastExercise.hitTestable(), findsOneWidget);
            expect(tester.getRect(status), statusBounds);
            expect(tester.getRect(finish), finishBounds);
            expect(resting, findsOneWidget);
          },
        );
      },
    );

    testWidgets('hides status when the Session grid is empty', (tester) async {
      await withSession(tester, [], () async {
        await showSession(tester);

        expect(find.text('This session has no exercises.'), findsOneWidget);
        expect(find.text('All sets logged'), findsNothing);
        expect(find.textContaining('No sets remaining'), findsNothing);
        expect(find.text('Finish'), findsOneWidget);
      });
    });

    testWidgets('renders the full skipped count on a narrow screen', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      await withSession(tester, ['Bench Press'], () async {
        await tester.runAsync(() async {
          final row = (await sessions.readGrid(sessionId)).single;
          await sessions.saveSet(row.sets.single.id, status: SetStatus.skipped);
        });
        await showSession(tester);
        await tester.tap(find.byTooltip("Start rest (2')"));
        final resting = find.text('Resting');
        await waitForScreen(tester, resting);

        const skippedCount = '1 skipped';
        const label = 'No sets remaining · $skippedCount';
        final status = find.text(label);
        final paragraph = tester.renderObject<RenderParagraph>(status);
        final paintedText = paragraph.getBoxesForSelection(
          const TextSelection(
            baseOffset: label.length - skippedCount.length,
            extentOffset: label.length,
          ),
        );
        expect(paragraph.didExceedMaxLines, isFalse);
        expect(paintedText, isNotEmpty);
        for (final box in paintedText) {
          expect(box.right, lessThanOrEqualTo(paragraph.size.width + 0.1));
          expect(box.bottom, lessThanOrEqualTo(paragraph.size.height + 0.1));
        }
        expect(
          tester.getBottomRight(status).dy,
          lessThan(tester.getTopLeft(resting).dy),
        );
      });
    });
  });

  testWidgets('paired set logging keeps each exercise rest on resume', (
    tester,
  ) async {
    final db = QuadrilleDatabase.forTesting(NativeDatabase.memory());
    final sessions = SessionRepository(db);
    final notifications = _Notifications();
    late String sessionId;
    await tester.runAsync(() async {
      final templates = TemplateRepository(db);
      final templateId = await templates.createTemplate(name: 'Paired sets');
      for (final (label, name, rest) in [
        ('1A', 'Bench Press', 90),
        ('1B', 'Weighted Chin-Up', 60),
      ]) {
        await templates.addExercise(
          templateId,
          TemplateExerciseDraft(
            displayName: name,
            orderLabel: label,
            restSeconds: rest,
          ),
        );
      }
      sessionId = await sessions.startFromTemplate(templateId);
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          silentVoiceAudio,
          notificationServiceProvider.overrideWithValue(notifications),
          watchServiceProvider.overrideWithValue(_Watch()),
          authControllerProvider.overrideWith(_LocalAuth.new),
        ],
        child: MaterialApp(home: ActiveSessionScreen(sessionId: sessionId)),
      ),
    );
    await tester.runAsync(() async {
      await sessions.watchGrid(sessionId).first;
    });
    await tester.pumpAndSettle();
    final a = find.byWidgetPredicate(
      (widget) =>
          widget is SessionExerciseCard &&
          widget.row.exercise.orderLabel == '1A',
    );
    await tester.tap(
      find.descendant(of: a, matching: find.text('Set 1')).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Log set'));
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ActiveSessionScreen)),
    );
    ActiveTimer? timer;
    // Drain both Flutter's frame queue and Drift's database futures.
    for (var attempt = 0; attempt < 20 && timer == null; attempt++) {
      await tester.pump(const Duration(milliseconds: 100));
      timer = await tester.runAsync<ActiveTimer?>(
        () => container.refresh(activeTimerProvider.future),
      );
    }
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(timer?.label, '1B · Weighted Chin-Up (Set 1)');
    expect(timer?.durationSeconds, 90);
    expect(notifications.body, 'Next: 1B · Weighted Chin-Up (Set 1)');
    await tester.runAsync(() async {
      final set = (await sessions.readGrid(sessionId)).first.sets.first;
      expect(set.rpe, isNull);
      expect(set.partials, isNull);
    });
    final b = find.byWidgetPredicate(
      (widget) =>
          widget is SessionExerciseCard &&
          widget.row.exercise.orderLabel == '1B',
    );
    expect(find.descendant(of: b, matching: find.text('Next')), findsOneWidget);
    expect(
      find.descendant(of: a, matching: find.textContaining('since last set')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: b, matching: find.textContaining('since last set')),
      findsNothing,
    );

    await tester.tap(
      find.descendant(of: b, matching: find.text('Set 1')).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Log set'));
    final exerciseA = tester.widget<SessionExerciseCard>(a).row.exercise.id;
    for (
      var attempt = 0;
      attempt < 20 && timer?.sessionExerciseId != exerciseA;
      attempt++
    ) {
      await tester.pump(const Duration(milliseconds: 100));
      timer = await tester.runAsync<ActiveTimer?>(
        () => container.refresh(activeTimerProvider.future),
      );
    }
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(timer?.sessionExerciseId, exerciseA);
    expect(timer?.durationSeconds, 60);
    for (final card in [a, b]) {
      expect(
        find.descendant(
          of: card,
          matching: find.textContaining('since last set'),
        ),
        findsOneWidget,
      );
    }

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          silentVoiceAudio,
          notificationServiceProvider.overrideWithValue(notifications),
          watchServiceProvider.overrideWithValue(_Watch()),
          authControllerProvider.overrideWith(_LocalAuth.new),
        ],
        child: MaterialApp(home: ActiveSessionScreen(sessionId: sessionId)),
      ),
    );
    await tester.runAsync(() async {
      await sessions.watchGrid(sessionId).first;
    });
    await tester.pumpAndSettle();
    expect(find.textContaining('since last set'), findsNWidgets(2));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await tester.runAsync(db.close);
  });

  testWidgets('live elapsed counts up from session start and survives reopen', (
    tester,
  ) async {
    final db = QuadrilleDatabase.forTesting(NativeDatabase.memory());
    final sessions = SessionRepository(db);
    late String sessionId;
    late DateTime startedAt;
    await tester.runAsync(() async {
      final templates = TemplateRepository(db);
      final templateId = await templates.createTemplate(name: 'Push A');
      await templates.addExercise(
        templateId,
        TemplateExerciseDraft(displayName: 'Bench Press', orderLabel: '1A'),
      );
      sessionId = await sessions.startFromTemplate(templateId);
      startedAt = (await sessions.watchSession(sessionId).first)!.startedAt;
    });
    var now = startedAt.add(const Duration(minutes: 12, seconds: 30));

    Future<void> show() async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            silentVoiceAudio,
            notificationServiceProvider.overrideWithValue(_Notifications()),
            watchServiceProvider.overrideWithValue(_Watch()),
            authControllerProvider.overrideWith(_LocalAuth.new),
            restTimerNowProvider.overrideWithValue(() => now),
          ],
          child: MaterialApp(home: ActiveSessionScreen(sessionId: sessionId)),
        ),
      );
      await tester.runAsync(() async {
        await sessions.watchGrid(sessionId).first;
      });
      await tester.pumpAndSettle();
    }

    await show();
    expect(find.text('Elapsed 12:30'), findsOneWidget);
    expect(find.text('Bench Press'), findsOneWidget);

    now = startedAt.add(const Duration(hours: 1, minutes: 2, seconds: 3));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump();
    expect(find.text('Elapsed 1:02:03'), findsOneWidget);

    // Leaving and reopening recomputes from startedAt, not a tick count.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    now = startedAt.add(const Duration(hours: 3));
    await show();
    expect(find.text('Elapsed 3:00:00'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await tester.runAsync(db.close);
  });

  registerSessionSnapshotStateTests(
    status: SessionStatus.active,
    fallbackTitle: 'Workout',
    screen: const ActiveSessionScreen(sessionId: 'session'),
    extraOverrides: [
      silentVoiceAudio,
      notificationServiceProvider.overrideWithValue(_Notifications()),
      watchServiceProvider.overrideWithValue(_Watch()),
      authControllerProvider.overrideWith(_LocalAuth.new),
    ],
  );
}

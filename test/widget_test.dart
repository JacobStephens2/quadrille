import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quadrille/core/database/database.dart';
import 'package:quadrille/core/domain/enums.dart';
import 'package:quadrille/core/providers.dart';
import 'package:quadrille/features/session/data/session_repository.dart';
import 'package:quadrille/features/session/session_providers.dart';
import 'package:quadrille/features/templates/template_providers.dart';
import 'package:quadrille/features/today/presentation/today_screen.dart';

class _UnusedDatabase extends Fake implements QuadrilleDatabase {}

class _CompletedSessionsRepository extends Fake implements SessionRepository {
  _CompletedSessionsRepository(this.sessions);

  final Stream<WorkoutSession?> sessions;

  @override
  Stream<WorkoutSession?> watchLastCompletedSession() => sessions;
}

WorkoutTemplate _pushTemplate() => WorkoutTemplate(
  id: 'push',
  name: 'Push B',
  sortOrder: 0,
  archived: false,
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
);

WorkoutSession _completedWorkout(String name, {String? templateId}) {
  final start = DateTime(2026);
  final end = start.add(const Duration(hours: 1));
  return WorkoutSession(
    id: name,
    templateId: templateId,
    name: name,
    status: SessionStatus.completed,
    startedAt: start,
    completedAt: end,
    createdAt: start,
    updatedAt: end,
  );
}

class _RecordingStartRepository extends _CompletedSessionsRepository {
  _RecordingStartRepository(super.sessions);

  final started = <String>[];

  @override
  Future<String> startFromTemplate(String templateId) async {
    started.add(templateId);
    throw StateError('Stop after recording the submitted template');
  }
}

void main() {
  testWidgets(
    'a summary arriving during a tap preserves the selected template',
    (tester) async {
      final completed = StreamController<WorkoutSession?>.broadcast();
      addTearDown(completed.close);
      final repository = _RecordingStartRepository(completed.stream);
      final push = _pushTemplate();
      final pull = push.copyWith(id: 'pull', name: 'Pull B');
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(_UnusedDatabase()),
            sessionRepositoryProvider.overrideWithValue(repository),
            activeSessionProvider.overrideWith((ref) => Stream.value(null)),
            templatesProvider.overrideWith((ref) => Stream.value([push, pull])),
          ],
          child: const MaterialApp(home: TodayScreen()),
        ),
      );
      await tester.pumpAndSettle();
      final touch = await tester.startGesture(
        tester.getCenter(find.text('Pull B')),
      );
      completed.add(_completedWorkout('Yesterday'));
      await tester.pumpAndSettle();
      await touch.up();
      await tester.pumpAndSettle();
      expect(repository.started, ['pull']);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('Today shows the start view when there is no active session', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          activeSessionProvider.overrideWith((ref) => Stream.value(null)),
          lastCompletedSessionProvider.overrideWith(
            (ref) => Stream.value(null),
          ),
          templatesProvider.overrideWith((ref) => Stream.value([])),
        ],
        child: const MaterialApp(home: TodayScreen()),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Quadrille'), findsOneWidget);
    expect(find.textContaining('Start by building a template'), findsOneWidget);
    expect(find.text('Last completed workout'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'Today updates the last completed workout after completion and deletion',
    (tester) async {
      final templates = StreamController<List<WorkoutTemplate>>();
      final completed = StreamController<WorkoutSession?>.broadcast();
      addTearDown(templates.close);
      addTearDown(completed.close);
      final template = _pushTemplate();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(_UnusedDatabase()),
            sessionRepositoryProvider.overrideWithValue(
              _CompletedSessionsRepository(completed.stream),
            ),
            activeSessionProvider.overrideWith((ref) => Stream.value(null)),
            templatesProvider.overrideWith((ref) => templates.stream),
          ],
          child: const MaterialApp(home: TodayScreen()),
        ),
      );
      templates.add([template]);
      await tester.pumpAndSettle();
      final summary = find.text('Last completed workout');
      expect(find.text('Start a workout'), findsOneWidget);
      expect(tester.widget<ListTile>(find.byType(ListTile)).onTap, isNotNull);
      expect(summary, findsNothing);

      completed.add(null);
      await tester.pumpAndSettle();
      expect(summary, findsNothing);

      completed.add(_completedWorkout('Push A', templateId: template.id));
      await tester.pumpAndSettle();
      expect(summary, findsOneWidget);
      expect(find.text('Push A'), findsOneWidget);
      expect(
        tester.getTopLeft(summary).dy,
        lessThan(tester.getTopLeft(find.text('Push B')).dy),
      );

      templates.add([]);
      await tester.pumpAndSettle();
      expect(find.text('Start by building a template'), findsOneWidget);
      expect(find.text('Push A'), findsOneWidget);
      expect(find.text('Push B'), findsNothing);

      completed.add(null);
      await tester.pumpAndSettle();
      expect(summary, findsNothing);
      expect(find.text('Push A'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'Today hides the previous profile workout while the new profile loads',
    (tester) async {
      final incoming = StreamController<WorkoutSession?>.broadcast();
      addTearDown(incoming.close);
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(_UnusedDatabase()),
          activeSessionProvider.overrideWith((ref) => Stream.value(null)),
          templatesProvider.overrideWith(
            (ref) => Stream.value([_pushTemplate()]),
          ),
          sessionRepositoryProvider.overrideWith((ref) {
            final profile = ref.watch(currentProfileProvider);
            return _CompletedSessionsRepository(
              profile == localProfileName
                  ? Stream.value(_completedWorkout('Guest workout'))
                  : incoming.stream,
            );
          }),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: TodayScreen()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Guest workout'), findsOneWidget);

      container.read(currentProfileProvider.notifier).set('quadrille_user_b');
      await tester.pump();
      expect(find.text('Guest workout'), findsNothing);
      expect(find.text('Last completed workout'), findsNothing);
      expect(tester.widget<ListTile>(find.byType(ListTile)).onTap, isNotNull);

      incoming.add(_completedWorkout('Account workout'));
      await tester.pumpAndSettle();
      expect(find.text('Guest workout'), findsNothing);
      expect(find.text('Account workout'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('Today resumes an in-progress session', (tester) async {
    final session = WorkoutSession(
      id: 's1',
      name: 'Day 1 Push A',
      status: SessionStatus.active,
      startedAt: DateTime(2026),
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          activeSessionProvider.overrideWith((ref) => Stream.value(session)),
          // Resume card reads the grid; loading is fine (no progress line).
          sessionGridProvider.overrideWith((ref, arg) => const Stream.empty()),
        ],
        child: const MaterialApp(home: TodayScreen()),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Day 1 Push A'), findsOneWidget);
    expect(find.text('Resume'), findsOneWidget);
    expect(find.text('Last completed workout'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
  });
}

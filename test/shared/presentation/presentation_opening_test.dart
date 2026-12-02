import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:quadrille/shared/presentation/presentation_opening.dart';

void main() {
  for (final rootModal in [true, false]) {
    final host = rootModal ? 'root dialog' : 'nearest sheet';

    for (final result in _Result.values) {
      testWidgets('$host accepts a current ${result.name}', (tester) async {
        final shell = await _Shell.mount(tester);
        final completion = await shell.openCompletion(tester, root: rootModal);
        final attempt = _Attempt();
        expect(completion.state, PresentationCompletionState.idle);
        final done = attempt.run(completion);
        expect(completion.state, PresentationCompletionState.pending);
        expect(attempt.accepted, isEmpty);
        attempt.result.complete(result);
        await done;
        expect(completion.state, PresentationCompletionState.eligible);
        expect(attempt.accepted, [result]);
      });
    }

    for (final returnBeforeSettlement in [false, true]) {
      testWidgets(
        '$host uncovered ${returnBeforeSettlement ? 'before' : 'after'} settlement',
        (tester) async {
          final shell = await _Shell.mount(tester);
          final completion = await shell.openCompletion(
            tester,
            root: rootModal,
          );
          final attempt = _Attempt();
          final done = attempt.run(completion);
          final cover = shell.pushCover(root: !rootModal);
          await tester.pumpAndSettle();
          if (returnBeforeSettlement) {
            cover.pop();
            await tester.pumpAndSettle();
          }
          attempt.result.complete(_Result.failure);
          await done;
          if (returnBeforeSettlement) {
            expect(completion.state, PresentationCompletionState.eligible);
            expect(attempt.accepted, [_Result.failure]);
          } else {
            expect(find.text('Cover'), findsOneWidget);
            cover.pop();
            await tester.pumpAndSettle();
            expect(completion.state, PresentationCompletionState.suppressed);
            expect(attempt.accepted, isEmpty);

            final retry = _Attempt();
            final retried = retry.run(completion);
            expect(completion.state, PresentationCompletionState.pending);
            retry.result.complete(_Result.success);
            await retried;
            expect(completion.state, PresentationCompletionState.eligible);
            expect(retry.accepted, [_Result.success]);
            expect(attempt.accepted, isEmpty);
          }
        },
      );
    }

    testWidgets('$host stays silent after settlement on an inactive tab', (
      tester,
    ) async {
      final shell = await _Shell.mount(tester);
      final completion = await shell.openCompletion(tester, root: rootModal);
      final attempt = _Attempt();
      final done = attempt.run(completion);
      shell.navigation.goBranch(1);
      await tester.pumpAndSettle();
      attempt.result.complete(_Result.success);
      await done;
      shell.navigation.goBranch(0);
      await tester.pumpAndSettle();
      expect(completion.state, PresentationCompletionState.suppressed);
      expect(attempt.accepted, isEmpty);
    });

    testWidgets('$host stops notifying when disposed during submission', (
      tester,
    ) async {
      final shell = await _Shell.mount(tester);
      final completion = await shell.openCompletion(tester, root: rootModal);
      final changes = <PresentationCompletionState>[];
      completion.addListener(() => changes.add(completion.state));
      final attempt = _Attempt();
      final done = attempt.run(completion);
      (rootModal ? shell.root : shell.branch).currentState!.pop();
      await tester.pumpAndSettle();
      attempt.result.complete(_Result.success);
      await done;
      expect(changes, [PresentationCompletionState.pending]);
      expect(attempt.accepted, isEmpty);
    });

    testWidgets('$host permits its own current completion', (tester) async {
      final shell = await _Shell.mount(tester);
      final source = PresentationOpening.capture(shell.sourceContext);
      expect(source.isCurrent, isTrue);
      final modal = await shell.openModal(tester, source, root: rootModal);
      expect(source.isCurrent, isFalse);
      expect(modal.isCurrent, isTrue);
    });

    for (final rootCover in [true, false]) {
      testWidgets(
        '$host rejects a ${rootCover ? 'root' : 'branch'} cover and recovers',
        (tester) async {
          final shell = await _Shell.mount(tester);
          final source = PresentationOpening.capture(shell.sourceContext);
          final modal = await shell.openModal(tester, source, root: rootModal);
          final navigator = shell.pushCover(root: rootCover);
          await tester.pumpAndSettle();
          // Direct Navigator covers leave the GoRouter URI unchanged.
          expect(
            shell.router.routeInformationProvider.value.uri.path,
            '/source/leaf',
          );
          expect(modal.isCurrent, isFalse);
          navigator.pop();
          await tester.pumpAndSettle();
          expect(modal.isCurrent, isTrue);
        },
      );
    }

    testWidgets(
      '$host rejects an inactive retained branch and recovers on return',
      (tester) async {
        final shell = await _Shell.mount(tester);
        final source = PresentationOpening.capture(shell.sourceContext);
        final modal = await shell.openModal(tester, source, root: rootModal);
        shell.navigation.goBranch(1);
        await tester.pumpAndSettle();
        expect(modal.isCurrent, isFalse);
        shell.navigation.goBranch(0);
        await tester.pumpAndSettle();
        expect(modal.isCurrent, isTrue);
      },
    );

    testWidgets('$host rejects a different URI even when routes survive', (
      tester,
    ) async {
      final shell = await _Shell.mount(tester);
      final source = PresentationOpening.capture(shell.sourceContext);
      final modal = await shell.openModal(tester, source, root: rootModal);
      shell.router.go('/source/leaf?view=other');
      await tester.pumpAndSettle();
      expect(shell.sourceContext.mounted, isTrue);
      expect(modal.isCurrent, isFalse);
      shell.router.go('/source/leaf');
      await tester.pumpAndSettle();
      expect(modal.isCurrent, isTrue);
    });

    testWidgets('$host rejects source removal', (tester) async {
      final shell = await _Shell.mount(tester);
      final sourceContext = shell.sourceContext;
      final source = PresentationOpening.capture(sourceContext);
      final modal = await shell.openModal(tester, source, root: rootModal);
      shell.router.go('/source');
      await tester.pumpAndSettle();
      expect(sourceContext.mounted, isFalse);
      expect(source.isCurrent, isFalse);
      expect(modal.isCurrent, isFalse);
    });

    testWidgets('$host cannot inherit eligibility from same-URI replacement', (
      tester,
    ) async {
      final shell = await _Shell.mount(tester);
      final originalContext = shell.sourceContext;
      final source = PresentationOpening.capture(originalContext);
      final modal = await shell.openModal(tester, source, root: rootModal);
      shell.sourceRevision++;
      shell.router.go('/source/leaf', extra: shell.sourceRevision);
      await tester.pumpAndSettle();
      expect(
        shell.router.routeInformationProvider.value.uri.path,
        '/source/leaf',
      );
      expect(originalContext.mounted, isFalse);
      expect(source.isCurrent, isFalse);
      expect(modal.isCurrent, isFalse);
      expect(
        PresentationOpening.capture(shell.sourceContext).isCurrent,
        rootModal ? isFalse : isTrue,
      );
    });

    testWidgets('$host rejects modal removal while the source survives', (
      tester,
    ) async {
      final shell = await _Shell.mount(tester);
      final source = PresentationOpening.capture(shell.sourceContext);
      final modal = await shell.openModal(tester, source, root: rootModal);
      (rootModal ? shell.root : shell.branch).currentState!.pop();
      await tester.pumpAndSettle();
      expect(source.isCurrent, isTrue);
      expect(modal.isCurrent, isFalse);
    });

    testWidgets('$host handles remain safe after disposal', (tester) async {
      final shell = await _Shell.mount(tester);
      final source = PresentationOpening.capture(shell.sourceContext);
      final modal = await shell.openModal(tester, source, root: rootModal);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(source.isCurrent, isFalse);
      expect(modal.isCurrent, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('$host supports MaterialApp without GoRouter', (tester) async {
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (value) {
              context = value;
              return const Scaffold(body: Text('Source'));
            },
          ),
        ),
      );
      final source = PresentationOpening.capture(context);
      expect(source.isCurrent, isTrue);
      final modal = await _openModal(tester, context, source, root: rootModal);
      expect(modal.isCurrent, isTrue);
      Navigator.of(context).pop();
      await tester.pumpAndSettle();
      expect(modal.isCurrent, isFalse);
      expect(source.isCurrent, isTrue);
    });
  }

  testWidgets('completion rejects a same-URI replacement of its source', (
    tester,
  ) async {
    final shell = await _Shell.mount(tester);
    final completion = await shell.openCompletion(tester, root: true);
    final attempt = _Attempt();
    final done = attempt.run(completion);
    shell.sourceRevision++;
    shell.router.go('/source/leaf', extra: shell.sourceRevision);
    await tester.pumpAndSettle();
    attempt.result.complete(_Result.success);
    await done;
    expect(completion.state, PresentationCompletionState.suppressed);
    expect(attempt.accepted, isEmpty);
    expect(find.text('Owned modal'), findsOneWidget);
  });

  testWidgets('reentrant notifications and callback share one attempt', (
    tester,
  ) async {
    final shell = await _Shell.mount(tester);
    final completion = await shell.openCompletion(tester, root: true);
    final first = _Attempt();
    final duplicate = _Attempt()..result.complete(_Result.success);
    completion.addListener(() => unawaited(duplicate.run(completion)));
    final done = completion.run(() => first.result.future, (result) {
      unawaited(duplicate.run(completion));
      first.accepted.add(result);
    });
    first.result.complete(_Result.success);
    await done;
    expect(first.accepted, [_Result.success]);
    expect(duplicate.submissions, 0);
    expect(duplicate.accepted, isEmpty);
  });

  testWidgets('a listener can invalidate the route before the effect', (
    tester,
  ) async {
    final shell = await _Shell.mount(tester);
    final completion = await shell.openCompletion(tester, root: true);
    completion.addListener(() {
      if (completion.state == PresentationCompletionState.pending) {
        shell.pushCover(root: true);
      }
    });
    final attempt = _Attempt();
    final done = attempt.run(completion);
    attempt.result.complete(_Result.success);
    await done;
    await tester.pumpAndSettle();
    expect(completion.state, PresentationCompletionState.suppressed);
    expect(attempt.accepted, isEmpty);
    expect(find.text('Cover'), findsOneWidget);
  });

  testWidgets('completion observers only see eligible for an accepted result', (
    tester,
  ) async {
    final shell = await _Shell.mount(tester);
    final completion = await shell.openCompletion(tester, root: true);
    final attempt = _Attempt();
    completion.addListener(() {
      if (completion.state == PresentationCompletionState.eligible) {
        shell.pushCover(root: true);
      }
    });
    final observed = <PresentationCompletionState>[];
    completion.addListener(() => observed.add(completion.state));
    final done = attempt.run(completion);
    attempt.result.complete(_Result.failure);
    await done;
    await tester.pumpAndSettle();
    final advertised = observed.contains(PresentationCompletionState.eligible);
    expect(
      advertised,
      attempt.accepted.isNotEmpty,
      reason: 'A listener must only be able to present accepted feedback.',
    );
  });

  testWidgets('a throwing callback releases the claim for another attempt', (
    tester,
  ) async {
    final shell = await _Shell.mount(tester);
    final completion = await shell.openCompletion(tester, root: true);
    final done = completion.run(
      () async => _Result.failure,
      (_) => throw StateError('effect failed'),
    );
    await expectLater(done, throwsStateError);
    final retry = _Attempt()..result.complete(_Result.success);
    await retry.run(completion);
    expect(retry.accepted, [_Result.success]);
  });

  for (final rootCover in [true, false]) {
    testWidgets(
      'source rejects a ${rootCover ? 'root' : 'branch'} cover and recovers',
      (tester) async {
        final shell = await _Shell.mount(tester);
        final source = PresentationOpening.capture(shell.sourceContext);
        final navigator = shell.pushCover(root: rootCover);
        await tester.pumpAndSettle();
        expect(source.isCurrent, isFalse);
        navigator.pop();
        await tester.pumpAndSettle();
        expect(source.isCurrent, isTrue);
      },
    );
  }

  testWidgets('effective source ticker eligibility matters at the same URI', (
    tester,
  ) async {
    final shell = await _Shell.mount(tester);
    final source = PresentationOpening.capture(shell.sourceContext);
    final modal = await shell.openModal(tester, source, root: true);
    shell.ticking.value = false;
    await tester.pumpAndSettle();
    expect(
      shell.router.routeInformationProvider.value.uri.path,
      '/source/leaf',
    );
    expect(modal.isCurrent, isFalse);
    shell.ticking.value = true;
    await tester.pumpAndSettle();
    expect(modal.isCurrent, isTrue);
  });

  testWidgets(
    'a context with no ModalRoute is ineligible, including modal binding',
    (tester) async {
      late BuildContext context;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Builder(
            builder: (value) {
              context = value;
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      final source = PresentationOpening.capture(context);
      expect(source.isCurrent, isFalse);
      expect(source.bindModal(context).isCurrent, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(PresentationOpening.capture(context).isCurrent, isFalse);
      expect(source.bindModal(context).isCurrent, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a valid source cannot bind a context with no modal identity', (
    tester,
  ) async {
    final shell = await _Shell.mount(tester);
    final source = PresentationOpening.capture(shell.sourceContext);
    final outsideRoute = tester.element(find.byType(MaterialApp));
    expect(source.isCurrent, isTrue);
    expect(source.bindModal(outsideRoute).isCurrent, isFalse);
  });
}

Future<PresentationOpening> _openModal(
  WidgetTester tester,
  BuildContext context,
  PresentationOpening source, {
  required bool root,
  Widget Function(PresentationOpening)? buildModal,
}) async {
  late PresentationOpening modal;
  Widget builder(BuildContext context) {
    modal = source.bindModal(context);
    return buildModal?.call(modal) ??
        const AlertDialog(title: Text('Owned modal'));
  }

  if (root) {
    unawaited(showDialog<void>(context: context, builder: builder));
  } else {
    unawaited(showModalBottomSheet<void>(context: context, builder: builder));
  }
  await tester.pumpAndSettle();
  return modal;
}

enum _Result { success, failure }

class _Attempt {
  final result = Completer<_Result>();
  final accepted = <_Result>[];
  int submissions = 0;

  Future<void> run(PresentationCompletion<_Result> completion) =>
      completion.run(() {
        submissions++;
        return result.future;
      }, accepted.add);
}

class _CompletionHost extends StatefulWidget {
  const _CompletionHost(this.presentation, this.onMount);

  final PresentationOpening presentation;
  final ValueChanged<PresentationCompletion<_Result>> onMount;

  @override
  State<_CompletionHost> createState() => _CompletionHostState();
}

class _CompletionHostState extends State<_CompletionHost> {
  late final PresentationCompletion<_Result> _completion;

  @override
  void initState() {
    super.initState();
    _completion = widget.presentation.createCompletion<_Result>();
    widget.onMount(_completion);
  }

  @override
  void dispose() {
    _completion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      const AlertDialog(title: Text('Owned modal'));
}

class _Shell {
  final root = GlobalKey<NavigatorState>();
  final branch = GlobalKey<NavigatorState>();
  final ticking = ValueNotifier(true);
  int sourceRevision = 0;
  late final GoRouter router;
  late StatefulNavigationShell navigation;
  late BuildContext sourceContext;

  static Future<_Shell> mount(WidgetTester tester) async {
    final shell = _Shell();
    shell.router = GoRouter(
      navigatorKey: shell.root,
      initialLocation: '/source/leaf',
      routes: [
        StatefulShellRoute.indexedStack(
          builder: (_, _, navigation) {
            shell.navigation = navigation;
            return Scaffold(body: navigation);
          },
          branches: [
            StatefulShellBranch(
              navigatorKey: shell.branch,
              routes: [
                GoRoute(
                  path: '/source',
                  builder: (_, _) => const Scaffold(),
                  routes: [
                    GoRoute(
                      path: 'leaf',
                      pageBuilder: (_, _) => MaterialPage<void>(
                        key: ValueKey('source-${shell.sourceRevision}'),
                        child: ValueListenableBuilder<bool>(
                          valueListenable: shell.ticking,
                          builder: (_, enabled, child) =>
                              TickerMode(enabled: enabled, child: child!),
                          child: Builder(
                            builder: (context) {
                              shell.sourceContext = context;
                              return const Scaffold(body: Text('Source'));
                            },
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            StatefulShellBranch(
              routes: [
                GoRoute(
                  path: '/other',
                  builder: (_, _) => const Scaffold(body: Text('Other branch')),
                ),
              ],
            ),
          ],
        ),
      ],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      shell.router.dispose();
      shell.ticking.dispose();
    });
    await tester.pumpWidget(MaterialApp.router(routerConfig: shell.router));
    await tester.pumpAndSettle();
    return shell;
  }

  Future<PresentationOpening> openModal(
    WidgetTester tester,
    PresentationOpening source, {
    required bool root,
  }) => _openModal(tester, sourceContext, source, root: root);

  Future<PresentationCompletion<_Result>> openCompletion(
    WidgetTester tester, {
    required bool root,
  }) async {
    late PresentationCompletion<_Result> completion;
    await _openModal(
      tester,
      sourceContext,
      PresentationOpening.capture(sourceContext),
      root: root,
      buildModal: (presentation) =>
          _CompletionHost(presentation, (value) => completion = value),
    );
    return completion;
  }

  NavigatorState pushCover({required bool root}) {
    final navigator = (root ? this.root : branch).currentState!;
    unawaited(
      navigator.push<void>(
        DialogRoute<void>(
          context: navigator.context,
          builder: (_) => const AlertDialog(title: Text('Cover')),
        ),
      ),
    );
    return navigator;
  }
}

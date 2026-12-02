import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

/// Captured invoking screen and optional owned modal for one interaction.
///
/// Visibility is evaluated at completion, so temporary covers can recover.
/// Local profile ownership belongs to callers.
class PresentationOpening {
  PresentationOpening._(
    this._sourceContext,
    this._sourceRoutes,
    this._router,
    this._location, {
    this._modalContext,
    this._modalRoute,
  });

  /// Capture before pushing any menu, dialog, or sheet.
  factory PresentationOpening.capture(BuildContext context) {
    if (!context.mounted) {
      return PresentationOpening._(context, const [], null, null);
    }
    final router = GoRouter.maybeOf(context);
    final routes = <ModalRoute<dynamic>>[];
    BuildContext? scope = context;
    while (scope != null) {
      final route = ModalRoute.of(scope);
      if (route != null) routes.add(route);
      // The Navigator's context is in its enclosing route's scope.
      scope = scope.findAncestorStateOfType<NavigatorState>()?.context;
    }
    return PresentationOpening._(
      context,
      routes,
      router,
      router?.routeInformationProvider.value.uri,
    );
  }

  final BuildContext _sourceContext;
  final List<ModalRoute<dynamic>> _sourceRoutes;
  final GoRouter? _router;
  final Uri? _location;
  final BuildContext? _modalContext;
  final ModalRoute<dynamic>? _modalRoute;

  /// Bind from this opening's own modal builder, retaining the original source.
  PresentationOpening bindModal(BuildContext context) => PresentationOpening._(
    _sourceContext,
    _sourceRoutes,
    _router,
    _location,
    modalContext: context,
    modalRoute: context.mounted ? ModalRoute.of(context) : null,
  );

  /// Create one completion for the lifetime of this bound modal's State.
  PresentationCompletion<R> createCompletion<R>() {
    assert(_modalContext != null);
    return PresentationCompletion<R>._(this);
  }

  /// Whether this exact source and, when bound, owned modal may present effects.
  bool get isCurrent {
    if (!_sourceContext.mounted || _sourceRoutes.isEmpty) return false;
    final modalContext = _modalContext;
    final modal = _modalRoute;
    if (modalContext != null &&
        (!modalContext.mounted ||
            modal == null ||
            !modal.isActive ||
            !modal.isCurrent)) {
      return false;
    }
    if (!_sourceRoutes.every(
      (route) =>
          route.isActive &&
          (route.isCurrent ||
              (modal != null && identical(route.navigator, modal.navigator))),
    )) {
      return false;
    }
    return TickerMode.valuesOf(_sourceContext).enabled &&
        (_router == null ||
            _router.routeInformationProvider.value.uri == _location);
  }
}

enum PresentationCompletionState { idle, pending, eligible, suppressed }

/// Tracks whether an owned modal may present the result of its latest attempt.
final class PresentationCompletion<R> extends ChangeNotifier {
  PresentationCompletion._(this._opening);

  final PresentationOpening _opening;
  PresentationCompletionState _state = PresentationCompletionState.idle;
  bool _running = false;
  bool _disposed = false;

  PresentationCompletionState get state => _state;

  /// Whether the latest attempt's result may be shown by the modal.
  bool get canShowResult => _state == PresentationCompletionState.eligible;

  /// Claims an attempt before notifying listeners or calling [submit].
  ///
  /// [submit] reports feature outcomes as values. Only a current source and
  /// modal can present that result, and only when the attempt settles. An
  /// ineligible result stays silent until a new attempt makes its own decision.
  Future<void> run(
    Future<R> Function() submit,
    ValueChanged<R> onEligible,
  ) async {
    if (_disposed || _running) return;
    _running = true;
    try {
      _setState(PresentationCompletionState.pending);
      if (_disposed) return;
      final R result;
      try {
        result = await submit();
      } catch (_) {
        if (!_disposed) _setState(PresentationCompletionState.idle);
        rethrow;
      }
      if (_disposed) return;
      if (!_opening.isCurrent) {
        _setState(PresentationCompletionState.suppressed);
        return;
      }
      _state = PresentationCompletionState.eligible;
      // Apply the effect before notifying listeners that could cover the modal.
      try {
        onEligible(result);
      } finally {
        if (!_disposed) notifyListeners();
      }
    } finally {
      _running = false;
    }
  }

  void _setState(PresentationCompletionState state) {
    _state = state;
    notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    // A listener may dispose the completion during notifyListeners.
    scheduleMicrotask(super.dispose);
  }
}

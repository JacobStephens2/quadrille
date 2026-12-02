import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../shared/presentation/presentation_opening.dart';
import '../template_management.dart';

Future<void> showTemplateName(
  BuildContext context,
  TemplateManagementOpening opening,
) => _showName(context, PresentationOpening.capture(context), opening);

Future<void> _showName(
  BuildContext screenContext,
  PresentationOpening presentation,
  TemplateManagementOpening opening,
) async {
  try {
    final saved = await showDialog<bool>(
      context: screenContext,
      builder: (context) => _NameDialog(
        opening: opening,
        presentation: presentation.bindModal(context),
      ),
    );
    if (saved == true &&
        screenContext.mounted &&
        opening.isCurrent &&
        presentation.isCurrent &&
        opening.action == TemplateManagementAction.create) {
      screenContext.go('/templates/${opening.resultId}');
    }
  } finally {
    opening.release();
  }
}

class _NameDialog extends StatefulWidget {
  const _NameDialog({required this.opening, required this.presentation});
  final TemplateManagementOpening opening;
  final PresentationOpening presentation;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _controller = TextEditingController(text: widget.opening.name);
  late final _completion = widget.presentation
      .createCompletion<TemplateManagementState>();
  late final _changes = Listenable.merge([widget.opening, _completion]);
  bool _required = false;

  @override
  void dispose() {
    _completion.dispose();
    _controller.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!widget.opening.canSubmit) return;
    final name = _controller.text;
    if (name.trim().isEmpty) {
      setState(() => _required = true);
      return;
    }
    setState(() => _required = false);
    await _completion.run(() => widget.opening.submit(name: name), (result) {
      if (result == TemplateManagementState.succeeded &&
          widget.opening.isCurrent) {
        Navigator.of(context).pop(true);
      }
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _changes,
    builder: (context, _) {
      final opening = widget.opening;
      final creating = opening.action == TemplateManagementAction.create;
      final pending = opening.state == TemplateManagementState.pending;
      final obsolete = opening.state == TemplateManagementState.superseded;
      return AlertDialog(
        title: Text(creating ? 'New template' : 'Rename template'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _controller,
              autofocus: true,
              enabled: opening.canSubmit,
              textCapitalization: TextCapitalization.words,
              decoration: InputDecoration(
                labelText: 'Name',
                hintText: creating ? 'Day 1 Push A' : null,
                errorText: _required ? 'Name is required' : null,
              ),
              onSubmitted: (_) => _save(),
            ),
            if (pending) const LinearProgressIndicator(),
            if (_completion.state == PresentationCompletionState.eligible &&
                opening.errorMessage != null)
              Text(opening.errorMessage!),
            if (obsolete)
              const Text(
                'This dialog is no longer current. Close and reopen it.',
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(obsolete ? 'Close' : 'Cancel'),
          ),
          FilledButton(
            onPressed: opening.canSubmit ? _save : null,
            child: Text(creating ? 'Create' : 'Save'),
          ),
        ],
      );
    },
  );
}

/// Menu item values are retained openings, never a lookup of the later profile.
class TemplateManagementMenu extends StatefulWidget {
  const TemplateManagementMenu({
    super.key,
    required this.management,
    required this.templateId,
    required this.name,
  });
  final TemplateManagement management;
  final String templateId;
  final String name;

  @override
  State<TemplateManagementMenu> createState() => _TemplateManagementMenuState();
}

class _TemplateManagementMenuState extends State<TemplateManagementMenu> {
  List<TemplateManagementOpening> _menu = [];
  TemplateManagementOpening? _active;
  PresentationOpening? _presentation;

  void _changed() {
    if (mounted) setState(() {});
  }

  void _releaseMenu({TemplateManagementOpening? except}) {
    for (final opening in _menu) {
      if (!identical(opening, except)) opening.release();
    }
    _menu = [];
  }

  @override
  void dispose() {
    _releaseMenu();
    _active?.removeListener(_changed);
    _active?.release();
    super.dispose();
  }

  Future<void> _select(TemplateManagementOpening opening) async {
    _releaseMenu(except: opening);
    if (!mounted) {
      opening.release();
      return;
    }
    final presentation = _presentation!;
    if (opening.requiresName) {
      await _showName(context, presentation, opening);
    } else {
      if (!identical(_active, opening)) {
        _active?.removeListener(_changed);
        _active?.release();
        _active = opening..addListener(_changed);
      }
      await _run(opening, presentation);
    }
  }

  Future<void> _run(
    TemplateManagementOpening opening,
    PresentationOpening presentation,
  ) async {
    if (!mounted || !presentation.isCurrent) {
      opening.release();
      return;
    }
    final screenContext = context;
    final result = await opening.submit();
    if (!mounted ||
        !screenContext.mounted ||
        !opening.isCurrent ||
        !presentation.isCurrent) {
      return;
    }
    if (result == TemplateManagementState.succeeded) {
      screenContext.go(
        opening.action == TemplateManagementAction.archive
            ? '/templates'
            : '/templates/${opening.resultId}',
      );
    } else if (result == TemplateManagementState.failed) {
      ScaffoldMessenger.of(screenContext).showSnackBar(
        SnackBar(
          content: Text(opening.errorMessage!),
          action: SnackBarAction(
            label: 'Retry',
            onPressed: () => _run(opening, presentation),
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) =>
      PopupMenuButton<TemplateManagementOpening>(
        enabled: _active?.state != TemplateManagementState.pending,
        icon: _active?.state == TemplateManagementState.pending
            ? const SizedBox.square(
                dimension: 24,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.more_vert),
        onCanceled: _releaseMenu,
        onSelected: _select,
        itemBuilder: (_) {
          _releaseMenu();
          _presentation = PresentationOpening.capture(context);
          _menu = [
            widget.management.rename(widget.templateId, widget.name),
            widget.management.duplicate(widget.templateId, widget.name),
            widget.management.archive(widget.templateId),
          ];
          return [
            for (var i = 0; i < _menu.length; i++)
              PopupMenuItem(
                value: _menu[i],
                child: Text(const ['Rename', 'Duplicate', 'Archive'][i]),
              ),
          ];
        },
      );
}

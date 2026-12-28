import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../shared/presentation/presentation_opening.dart';
import '../session_providers.dart';
import '../session_notes_editing.dart';

/// The same overall workout notes are editable during and after a session.
class SessionNotesAction extends ConsumerWidget {
  const SessionNotesAction({super.key, required this.sessionId});

  final String sessionId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // A dependency reload can retain the previous profile's workout value.
    // Admit an editor only once this owner's stream supplies a current snapshot.
    final session = ref.watch(sessionProvider(sessionId)).loadedValue;
    final editing = ref.watch(sessionNotesEditingProvider);
    return IconButton(
      tooltip: 'Edit session notes',
      icon: const Icon(Icons.edit_note),
      onPressed: session == null || session.deletedAt != null
          ? null
          : () => _showNotesDialog(context, editing.edit(session)),
    );
  }
}

class LogWorkoutButton extends ConsumerWidget {
  const LogWorkoutButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final editing = ref.watch(sessionNotesEditingProvider);
    return OutlinedButton.icon(
      icon: const Icon(Icons.edit_note),
      label: const Text('Log a workout'),
      onPressed: () => _showNotesDialog(context, editing.logWorkout()),
    );
  }
}

Future<void> _showNotesDialog(
  BuildContext context,
  SessionNotesOpening opening,
) async {
  final presentation = PresentationOpening.capture(context);
  try {
    await showDialog<void>(
      context: context,
      builder: (context) => _SessionNotesDialog(
        opening: opening,
        presentation: presentation.bindModal(context),
      ),
    );
  } finally {
    opening.release();
  }
}

class SessionNotesCard extends StatelessWidget {
  const SessionNotesCard({super.key, required this.notes});

  final String? notes;

  @override
  Widget build(BuildContext context) {
    final text = notes;
    if (text == null || text.trim().isEmpty) return const SizedBox.shrink();
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 6, 12, 6),
      child: ExpansionTile(
        initiallyExpanded: true,
        leading: const Icon(Icons.notes),
        title: const Text('Session notes'),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Align(alignment: Alignment.centerLeft, child: Text(text)),
          ),
        ],
      ),
    );
  }
}

class _SessionNotesDialog extends StatefulWidget {
  const _SessionNotesDialog({
    required this.opening,
    required this.presentation,
  });

  final SessionNotesOpening opening;
  final PresentationOpening presentation;

  @override
  State<_SessionNotesDialog> createState() => _SessionNotesDialogState();
}

class _SessionNotesDialogState extends State<_SessionNotesDialog> {
  late final _controller = TextEditingController(
    text: widget.opening.initialNotes,
  );
  late final _completion = widget.presentation
      .createCompletion<SessionNotesEditingState>();
  late final _changes = Listenable.merge([
    widget.opening,
    _completion,
    _controller,
  ]);

  @override
  void dispose() {
    _completion.dispose();
    widget.opening.release();
    _controller.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!widget.opening.canSubmit) return;
    final notes = _controller.text;
    await _completion.run(() => widget.opening.save(notes), (result) {
      if (result == SessionNotesEditingState.succeeded &&
          widget.opening.isCurrent) {
        Navigator.of(context).pop();
      }
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _changes,
    builder: (context, _) {
      final opening = widget.opening;
      final logging = opening.isNewWorkout;
      final pending = opening.state == SessionNotesEditingState.pending;
      final error = !opening.isCurrent
          ? logging
                ? 'Your local profile changed. Close and reopen Log a workout.'
                : 'Your local profile changed. Close and reopen session notes.'
          : _completion.canShowResult
          ? opening.errorMessage
          : null;
      return PopScope(
        canPop: !pending,
        child: AlertDialog(
          title: Text(logging ? 'Log a workout' : 'Edit session notes'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _controller,
                enabled: opening.canSubmit,
                autofocus: true,
                minLines: 4,
                maxLines: 8,
                textCapitalization: TextCapitalization.sentences,
                decoration: InputDecoration(
                  labelText: logging ? 'Description' : 'Session notes',
                  helperText: logging
                      ? 'The first line names the workout in History.'
                      : null,
                  helperMaxLines: 2,
                ),
              ),
              if (error != null) Text(error),
            ],
          ),
          actions: [
            TextButton(
              onPressed: pending ? null : () => Navigator.of(context).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed:
                  opening.canSubmit &&
                      (!logging || _controller.text.trim().isNotEmpty)
                  ? _save
                  : null,
              child: Text(pending ? 'Saving…' : 'Save'),
            ),
          ],
        ),
      );
    },
  );
}

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/database/database.dart';
import 'package:countdown_ring/countdown_ring.dart';
import '../../../core/domain/enums.dart';
import '../../../core/domain/rep_target.dart';
import '../../../shared/presentation/presentation_opening.dart';
import '../domain/template_exercise_draft.dart';
import '../template_exercise_editing.dart';

/// Modal sheet to add or edit a template row. Pass [existing] to edit.
Future<void> showTemplateExerciseEditor(
  BuildContext screenContext, {
  required TemplateExerciseEditorOpening opening,
  TemplateExercise? existing,
  String? suggestedOrderLabel,
}) async {
  try {
    final presentation = PresentationOpening.capture(screenContext);
    await showModalBottomSheet<void>(
      context: screenContext,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => _TemplateExerciseEditor(
        opening: opening,
        presentation: presentation.bindModal(context),
        existing: existing,
        suggestedOrderLabel: suggestedOrderLabel,
      ),
    );
  } finally {
    opening.release();
  }
}

enum _TargetMode { reps, time }

class _TemplateExerciseEditor extends StatefulWidget {
  const _TemplateExerciseEditor({
    required this.opening,
    required this.presentation,
    this.existing,
    this.suggestedOrderLabel,
  });

  final TemplateExerciseEditorOpening opening;
  final PresentationOpening presentation;
  final TemplateExercise? existing;
  final String? suggestedOrderLabel;

  @override
  State<_TemplateExerciseEditor> createState() =>
      _TemplateExerciseEditorState();
}

class _TemplateExerciseEditorState extends State<_TemplateExerciseEditor> {
  final _formKey = GlobalKey<FormState>();
  late final _completion = widget.presentation
      .createCompletion<TemplateExerciseEditingState>();
  late final _changes = Listenable.merge([widget.opening, _completion]);
  late final TextEditingController _order;
  late final TextEditingController _name;
  late final FocusNode _nameFocus;
  late final TextEditingController _sets;
  late final TextEditingController _min;
  late final TextEditingController _max;
  late final TextEditingController _rest;
  late final TextEditingController _notes;
  late _TargetMode _mode;
  late LoadKind _loadKind;
  late bool _isUnilateral;
  late bool _uses45LbBarbell;

  /// Catalog exercise this row is linked to, if the name was picked from the
  /// typeahead (null for free-text entries).
  String? _exerciseId;

  bool get _isEditing => widget.existing != null;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    final usesTime = (e?.durationMinSeconds ?? e?.durationMaxSeconds) != null;
    _mode = usesTime ? _TargetMode.time : _TargetMode.reps;
    _order = TextEditingController(
      text: e?.orderLabel ?? widget.suggestedOrderLabel ?? '',
    );
    _name = TextEditingController(text: e?.displayName ?? '');
    _nameFocus = FocusNode();
    _exerciseId = e?.exerciseId;
    _sets = TextEditingController(text: '${e?.targetSets ?? 3}');
    _min = TextEditingController(
      text: usesTime
          ? (e?.durationMinSeconds?.toString() ?? '')
          : (e?.repMin?.toString() ?? ''),
    );
    _max = TextEditingController(
      text: usesTime
          ? (e?.durationMaxSeconds?.toString() ?? '')
          : (e?.repMax?.toString() ?? ''),
    );
    _rest = TextEditingController(
      text: Duration(seconds: e?.restSeconds ?? 120).compactLabel,
    );
    _notes = TextEditingController(text: e?.notes ?? '');
    _loadKind = e?.loadKind ?? LoadKind.externalWeight;
    _isUnilateral = e?.isUnilateral ?? false;
    _uses45LbBarbell = e?.uses45LbBarbell ?? false;
  }

  @override
  void dispose() {
    _completion.dispose();
    widget.opening.release();
    for (final c in [_order, _name, _sets, _min, _max, _rest, _notes]) {
      c.dispose();
    }
    _nameFocus.dispose();
    super.dispose();
  }

  /// Applies a catalog exercise picked from the typeahead: fills the name,
  /// links the id, and prefills the load/rest/unilateral defaults (which the
  /// user can still override below).
  void _selectExercise(Exercise exercise) {
    setState(() {
      _name.text = exercise.name;
      _exerciseId = exercise.id;
      _loadKind = exercise.loadKind;
      _isUnilateral = exercise.isUnilateral;
      _rest.text = Duration(seconds: exercise.defaultRestSeconds).compactLabel;
    });
  }

  RepTarget _buildTarget() {
    final min = int.tryParse(_min.text.trim());
    final max = int.tryParse(_max.text.trim());
    if (min == null && max == null) return RepTarget.none;
    return switch (_mode) {
      _TargetMode.reps => RepTarget(repMin: min, repMax: max ?? min),
      _TargetMode.time => RepTarget(
        durationMin: min == null ? null : Duration(seconds: min),
        durationMax: Duration(seconds: max ?? min!),
      ),
    };
  }

  Future<void> _save() async {
    if (!widget.opening.canSubmit) return;
    if (!_formKey.currentState!.validate()) return;
    final draft = TemplateExerciseDraft(
      displayName: _name.text.trim(),
      orderLabel: _order.text.trim(),
      exerciseId: _exerciseId,
      targetSets: int.tryParse(_sets.text.trim()) ?? 3,
      repTarget: _buildTarget(),
      restSeconds:
          (parseDuration(_rest.text) ?? const Duration(seconds: 120)).inSeconds,
      notes: _notes.text.trim().isEmpty ? null : _notes.text.trim(),
      isUnilateral: _isUnilateral,
      loadKind: _loadKind,
      uses45LbBarbell: _uses45LbBarbell,
    );
    await _completion.run(() => widget.opening.save(draft), (result) {
      if (result == TemplateExerciseEditingState.succeeded &&
          widget.opening.isCurrent) {
        Navigator.of(context).pop();
      }
    });
  }

  /// The Exercise field: a typeahead over the catalog that still accepts
  /// free-text. Picking a suggestion links the exercise and applies its
  /// defaults via [_selectExercise].
  Widget _exerciseField() {
    final catalog = widget.opening.suggestions;
    return RawAutocomplete<Exercise>(
      key: ValueKey(widget.opening.isCurrent),
      textEditingController: _name,
      focusNode: _nameFocus,
      displayStringForOption: (e) => e.name,
      optionsBuilder: (value) {
        if (!widget.opening.isCurrent) return const <Exercise>[];
        final q = value.text.trim().toLowerCase();
        if (q.isEmpty) return const Iterable<Exercise>.empty();
        return catalog.where((e) => e.name.toLowerCase().contains(q));
      },
      onSelected: _selectExercise,
      fieldViewBuilder: (context, controller, focusNode, onFieldSubmitted) {
        return TextFormField(
          enabled: widget.opening.canSubmit,
          controller: controller,
          focusNode: focusNode,
          autofocus: !_isEditing,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(
            labelText: 'Exercise',
            hintText: 'Type or pick from your catalog',
          ),
          onChanged: (_) {
            // A manual edit unlinks any previously-picked catalog exercise.
            if (_exerciseId != null) setState(() => _exerciseId = null);
          },
          onFieldSubmitted: (_) => onFieldSubmitted(),
          validator: (v) => (v == null || v.trim().isEmpty) ? 'Required' : null,
        );
      },
      optionsViewBuilder: (context, onSelected, options) {
        return Align(
          alignment: Alignment.topLeft,
          child: Material(
            elevation: 4,
            borderRadius: BorderRadius.circular(8),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 240, maxWidth: 420),
              child: ListView.builder(
                padding: EdgeInsets.zero,
                shrinkWrap: true,
                itemCount: options.length,
                itemBuilder: (context, i) {
                  final e = options.elementAt(i);
                  return ListTile(
                    dense: true,
                    title: Text(e.name),
                    subtitle: Text(e.category.label),
                    onTap: () => onSelected(e),
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _changes,
    builder: (context, _) => _buildForm(context),
  );

  Widget _buildForm(BuildContext context) {
    final enabled = widget.opening.canSubmit;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final isReps = _mode == _TargetMode.reps;
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 8, 16, 16 + bottomInset),
      child: Form(
        key: _formKey,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                _isEditing ? 'Edit exercise row' : 'Add exercise row',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 16),
              if (widget.opening.state ==
                  TemplateExerciseEditingState.superseded)
                const Text(
                  'This editor is no longer current. Close and reopen it.',
                ),
              if (_completion.canShowResult &&
                  widget.opening.state == TemplateExerciseEditingState.failed)
                const Text('Could not save this row. Please try again.'),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 84,
                    child: TextFormField(
                      enabled: enabled,
                      controller: _order,
                      decoration: const InputDecoration(
                        labelText: 'Order',
                        hintText: '2A',
                      ),
                      validator: (v) =>
                          (v == null || v.trim().isEmpty) ? 'Req.' : null,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(child: _exerciseField()),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  SizedBox(
                    width: 84,
                    child: TextFormField(
                      enabled: enabled,
                      controller: _sets,
                      decoration: const InputDecoration(labelText: 'Sets'),
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextFormField(
                      enabled: enabled,
                      controller: _rest,
                      decoration: const InputDecoration(
                        labelText: 'Rest',
                        hintText: "90s, 2'",
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              SegmentedButton<_TargetMode>(
                segments: const [
                  ButtonSegment(value: _TargetMode.reps, label: Text('Reps')),
                  ButtonSegment(
                    value: _TargetMode.time,
                    label: Text('Time (s)'),
                  ),
                ],
                selected: {_mode},
                onSelectionChanged: enabled
                    ? (s) => setState(() => _mode = s.first)
                    : null,
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextFormField(
                      enabled: enabled,
                      controller: _min,
                      decoration: InputDecoration(
                        labelText: isReps ? 'Min reps' : 'Min sec',
                      ),
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextFormField(
                      enabled: enabled,
                      controller: _max,
                      decoration: InputDecoration(
                        labelText: isReps ? 'Max reps' : 'Max sec',
                      ),
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<LoadKind>(
                initialValue: _loadKind,
                decoration: const InputDecoration(labelText: 'Load'),
                items: [
                  for (final k in LoadKind.values)
                    DropdownMenuItem(value: k, child: Text(k.label)),
                ],
                onChanged: enabled
                    ? (v) => setState(() => _loadKind = v ?? _loadKind)
                    : null,
              ),
              if (_loadKind == LoadKind.externalWeight)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('45 lb barbell'),
                  value: _uses45LbBarbell,
                  onChanged: enabled
                      ? (value) => setState(() => _uses45LbBarbell = value)
                      : null,
                ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Unilateral (left/right)'),
                value: _isUnilateral,
                onChanged: enabled
                    ? (v) => setState(() => _isUnilateral = v)
                    : null,
              ),
              TextFormField(
                enabled: enabled,
                controller: _notes,
                decoration: const InputDecoration(
                  labelText: 'Notes',
                  hintText: 'bench 8, pause, etc.',
                ),
                minLines: 1,
                maxLines: 3,
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: enabled ? _save : null,
                child: Text(_isEditing ? 'Save row' : 'Add row'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

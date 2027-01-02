import '../../../core/domain/enums.dart';
import '../../../core/formatting/compact_number.dart';
import '../domain/set_choice.dart';

/// `105 lb × 8`, or `8 reps` without a weight.
String setChoiceLabel(SetChoice choice, WeightUnit unit) =>
    switch (choice.weight) {
      null => setChoiceSpoken(choice, unit),
      final weight => '${compactNumber(weight)} ${unit.label} × ${choice.reps}',
    };

/// The same choice for screen readers, without the multiplication sign.
String setChoiceSpoken(SetChoice choice, WeightUnit unit) {
  final reps = '${choice.reps} ${choice.reps == 1 ? 'rep' : 'reps'}';
  return switch (choice.weight) {
    null => reps,
    final weight => '${compactNumber(weight)} ${unit.label}, $reps',
  };
}

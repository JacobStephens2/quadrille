import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:quadrille/core/database/database.dart';
import 'package:quadrille/core/domain/enums.dart';
import 'package:quadrille/core/domain/ids.dart';
import 'package:quadrille/core/domain/rep_target.dart';
import 'package:quadrille/features/session/data/session_repository.dart';
import 'package:quadrille/features/templates/data/template_repository.dart';
import 'package:quadrille/features/templates/domain/template_exercise_draft.dart';

/// One logged set: weight, reps, or left and right reps.
typedef Logged = ({
  double? weight,
  int? reps,
  int? left,
  int? right,
  SetStatus status,
});

Logged lift(
  double? weight,
  int? reps, {
  int? left,
  int? right,
  SetStatus status = SetStatus.completed,
}) => (weight: weight, reps: reps, left: left, right: right, status: status);

/// A real in-memory Local profile with workouts at chosen dates.
class CoachFixture {
  final db = QuadrilleDatabase.forTesting(NativeDatabase.memory());
  late final sessions = SessionRepository(db);
  late final templates = TemplateRepository(db);
  late String templateId;

  /// Seeds template rows as old as [created], so earlier workouts can count.
  Future<List<TemplateExercise>> seedTemplate(
    List<TemplateExerciseDraft> rows, {
    DateTime? created,
  }) async {
    templateId = await templates.createTemplate(name: 'Push A');
    for (final row in rows) {
      await templates.addExercise(templateId, row);
    }
    await db
        .update(db.templateExercises)
        .write(
          TemplateExercisesCompanion(
            createdAt: Value(created ?? DateTime(2020)),
          ),
        );
    return templates.watchExercises(templateId).first;
  }

  /// A completed workout with [sets] for each exercise, two minutes apart.
  Future<String> workout(
    DateTime start,
    Map<String, List<Logged>> sets, {
    Map<String, String> sources = const {},
    LoadKind loadKind = LoadKind.externalWeight,
    WeightUnit unit = WeightUnit.lb,
    bool unilateral = false,
    int? holdSeconds,
    SessionStatus status = SessionStatus.completed,
    String? template,
  }) async {
    final id = newId();
    var at = start;
    await db
        .into(db.workoutSessions)
        .insert(
          WorkoutSessionsCompanion.insert(
            id: id,
            templateId: Value(template),
            name: 'Earlier',
            status: Value(status),
            startedAt: start,
            completedAt: Value(start.add(const Duration(hours: 1))),
            createdAt: start,
            updatedAt: start,
          ),
        );
    for (final (index, MapEntry(key: name, value: logged))
        in sets.entries.indexed) {
      final exerciseId = newId();
      await db
          .into(db.sessionExercises)
          .insert(
            SessionExercisesCompanion.insert(
              id: exerciseId,
              sessionId: id,
              sourceTemplateExerciseId: Value(sources[name]),
              displayName: name,
              orderLabel: '${index + 1}',
              sortIndex: (index + 1) * 100,
              plannedSets: Value(logged.length),
              loadKind: Value(loadKind),
              isUnilateral: Value(unilateral),
              durationMinSeconds: Value(holdSeconds),
              durationMaxSeconds: Value(holdSeconds),
              createdAt: start,
              updatedAt: start,
            ),
          );
      for (final (number, set) in logged.indexed) {
        at = at.add(const Duration(minutes: 2));
        await db
            .into(db.setEntries)
            .insert(
              SetEntriesCompanion.insert(
                id: newId(),
                sessionExerciseId: exerciseId,
                setNumber: number + 1,
                weight: Value(set.weight),
                weightUnit: Value(unit),
                reps: Value(set.reps),
                leftReps: Value(set.left),
                rightReps: Value(set.right),
                status: Value(set.status),
                completedAt: Value(at),
                createdAt: start,
                updatedAt: start,
              ),
            );
      }
    }
    return id;
  }

  Future<void> close() => db.close();
}

TemplateExerciseDraft row(
  String name,
  String order, {
  int sets = 3,
  int rest = 90,
  RepTarget? target,
  LoadKind loadKind = LoadKind.externalWeight,
  bool unilateral = false,
  String? exerciseId,
}) => TemplateExerciseDraft(
  displayName: name,
  orderLabel: order,
  targetSets: sets,
  restSeconds: rest,
  exerciseId: exerciseId,
  loadKind: loadKind,
  isUnilateral: unilateral,
  repTarget: target ?? RepTarget.reps(6, 8),
);

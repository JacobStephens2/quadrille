import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quadrille/core/database/database.dart';
import 'package:quadrille/features/backup/data/backup_service.dart';
import 'package:quadrille/features/session/data/session_repository.dart';
import 'package:quadrille/features/sync/data/workout_row_merge.dart';
import 'package:quadrille/features/templates/data/template_repository.dart';
import 'package:quadrille/features/templates/domain/template_exercise_draft.dart';

void main() {
  for (final choice in [true, false]) {
    test('legacy sync notes edit preserves barbell choice $choice', () async {
      final db = QuadrilleDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final templates = TemplateRepository(db);
      final sessions = SessionRepository(db);
      final backup = BackupService(db);
      final merge = WorkoutRowMerge(db);
      final templateId = await templates.createTemplate(name: 'Leg Day');
      await templates.addExercise(
        templateId,
        TemplateExerciseDraft(
          displayName: 'Romanian Deadlift',
          orderLabel: '1',
          uses45LbBarbell: choice,
        ),
      );
      final sessionId = await sessions.startFromTemplate(templateId);

      final legacy = await backup.exportSyncPayload();
      final tables =
          legacy['tables'] as Map<String, List<Map<String, dynamic>>>;
      final templateRow = tables['templateExercises']!.single;
      final sessionRow = tables['sessionExercises']!.single;
      for (final row in [templateRow, sessionRow]) {
        expect(row.remove('uses45LbBarbell'), choice);
        row['updatedAt'] = (row['updatedAt'] as int) + 1000;
      }
      templateRow['notes'] = 'Edited on an older device';
      sessionRow['sessionNotes'] = 'Edited on an older device';
      await merge.apply(legacy);

      final template =
          (await templates.watchExercises(templateId).first).single;
      final snapshot = (await sessions.readGrid(sessionId)).single.exercise;
      expect(template.notes, 'Edited on an older device');
      expect(snapshot.sessionNotes, 'Edited on an older device');
      expect(
        [template.uses45LbBarbell, snapshot.uses45LbBarbell],
        [choice, choice],
      );

      for (final row in [templateRow, sessionRow]) {
        row['uses45LbBarbell'] = !choice;
      }
      await merge.apply(legacy);
      expect(
        (await templates.watchExercises(templateId).first)
            .single
            .uses45LbBarbell,
        !choice,
      );
      expect(
        (await sessions.readGrid(sessionId)).single.exercise.uses45LbBarbell,
        !choice,
      );

      for (final row in [templateRow, sessionRow]) {
        row['uses45LbBarbell'] = null;
      }
      templateRow['notes'] = null;
      sessionRow['sessionNotes'] = null;
      await merge.apply(legacy);

      final clearedTemplate =
          (await templates.watchExercises(templateId).first).single;
      final clearedSession = (await sessions.readGrid(
        sessionId,
      )).single.exercise;
      expect(clearedTemplate.uses45LbBarbell, isNull);
      expect(clearedTemplate.notes, isNull);
      expect(clearedSession.uses45LbBarbell, isNull);
      expect(clearedSession.sessionNotes, isNull);
    });
  }
}

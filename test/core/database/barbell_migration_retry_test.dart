import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quadrille/core/database/database.dart';

class _InterruptedDatabase extends QuadrilleDatabase {
  _InterruptedDatabase(super.executor) : super.forTesting();

  @override
  MigrationStrategy get migration {
    final regular = super.migration;
    return MigrationStrategy(
      onUpgrade: (m, from, to) =>
          regular.onUpgrade(_InterruptedMigrator(this), from, to),
    );
  }
}

class _InterruptedMigrator extends Migrator {
  _InterruptedMigrator(super.database);

  @override
  Future<void> addColumn(
    TableInfo<Table, dynamic> table,
    GeneratedColumn column,
  ) async {
    if (table.actualTableName == 'session_exercises') {
      throw StateError('Interrupted before adding the second column');
    }
    await super.addColumn(table, column);
  }
}

void main() {
  test('v8 database can open after its migration is interrupted', () async {
    final directory = await Directory.systemTemp.createTemp('quadrille-v8-');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/v8.sqlite');
    final interrupted = _InterruptedDatabase(
      NativeDatabase(
        file,
        setup: (sql) {
          sql.execute('''
        CREATE TABLE template_exercises (id TEXT PRIMARY KEY NOT NULL);
        CREATE TABLE session_exercises (id TEXT PRIMARY KEY NOT NULL);
        INSERT INTO template_exercises VALUES ('rdl');
        INSERT INTO session_exercises VALUES ('previous-rdl');
        PRAGMA user_version = 8;
      ''');
        },
      ),
    );
    await expectLater(
      interrupted.customSelect('PRAGMA user_version').getSingle(),
      throwsA(isStateError),
    );
    await interrupted.close();

    final reopened = QuadrilleDatabase.forTesting(NativeDatabase(file));
    addTearDown(reopened.close);
    for (final table in ['template_exercises', 'session_exercises']) {
      final columns = await reopened
          .customSelect('PRAGMA table_info($table)')
          .get();
      expect(
        columns.map((column) => column.read<String>('name')),
        contains('uses45_lb_barbell'),
      );
    }
    final version = await reopened
        .customSelect('PRAGMA user_version')
        .getSingle();
    expect(version.read<int>('user_version'), 10);
  });
}

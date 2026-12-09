import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../timer/timer_providers.dart';
import 'data/backup_service.dart';

final backupServiceProvider = Provider<BackupService>((ref) {
  final database = ref.watch(databaseProvider);
  return BackupService(
    database,
    onRestTimerWipe: () =>
        ref.read(restTimerControllerProvider).cancelForWipe(),
  );
});

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/database/database.dart';
import '../../auth/auth_controller.dart';
import '../../sync/sync_coordinator.dart';
import '../../sync/sync_journal.dart';

/// Only the device's signed-in owner can resume a restore or choose a version.
class SyncStatus extends ConsumerStatefulWidget {
  const SyncStatus({super.key, required this.point});
  final SyncCheckpoint point;
  @override
  ConsumerState<SyncStatus> createState() => _SyncStatusState();
}

class _SyncStatusState extends ConsumerState<SyncStatus> {
  bool _busy = false;
  String? _error;

  Future<void> _submit(Future<void> Function(SyncCoordinator) command) async {
    if (_busy) return;
    final owner = ref.read(authSyncContextProvider);
    if (owner == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await command(ref.read(syncCoordinatorProvider));
    } catch (_) {
      if (mounted && identical(owner, ref.read(authSyncContextProvider))) {
        setState(
          () => _error =
              'Could not finish syncing. Check your connection and try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final point = widget.point;
    final conflicts = conflictsOf(point);
    return Column(
      children: [
        if (point.paused)
          const ListTile(
            title: Text('Sync paused after backup restore'),
            subtitle: Text(
              'Your restored workouts are on this device. Merge to sync them with your account.',
            ),
            leading: Icon(Icons.cloud_off),
          ),
        if (point.paused)
          FilledButton(
            onPressed: _busy
                ? null
                : () => _submit((sync) => sync.mergeRestored()),
            child: const Text('Merge with account'),
          ),
        if (point.pending)
          const ListTile(
            leading: Icon(Icons.cloud_upload_outlined),
            title: Text('Saved on device · Upload pending'),
          ),
        if (_busy) const LinearProgressIndicator(),
        if (_error != null)
          Text(
            _error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        for (final c in conflicts)
          Card(
            margin: const EdgeInsets.all(12),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Choose which version to keep',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _label(c['exercise'] as String?, c['device'] as SyncRow),
                  ),
                  for (final side in ['device', 'cloud']) ...[
                    const Divider(),
                    Text(
                      _differences(
                        c[side] as SyncRow,
                        c[side == 'device' ? 'cloud' : 'device'] as SyncRow,
                      ),
                    ),
                    Align(
                      alignment: Alignment.centerRight,
                      child: OutlinedButton(
                        onPressed: _busy
                            ? null
                            : () => _submit(
                                (sync) => sync.resolve(
                                  c,
                                  useDevice: side == 'device',
                                ),
                              ),
                        child: Text(
                          side == 'device'
                              ? 'Keep device version'
                              : 'Keep account version',
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
      ],
    );
  }

  String _label(String? exercise, SyncRow row) {
    final name = row['name'] ?? row['displayName'] ?? row['exerciseName'];
    if (name != null) return name.toString();
    return '${exercise ?? 'Exercise'} · Set ${row['setNumber']} · ${row['weight'] ?? '–'} ${row['weightUnit']}';
  }

  String _differences(SyncRow row, SyncRow other) {
    String label(String key) =>
        key.replaceAllMapped(RegExp('[A-Z]'), (m) => ' ${m[0]!.toLowerCase()}');
    if (row['deletedAt'] != null) return 'Deleted';
    String value(String key) {
      final v = row[key];
      if (v is int && key.endsWith('At')) {
        return DateTime.fromMillisecondsSinceEpoch(v).toLocal().toString();
      }
      return v?.toString() ?? '–';
    }

    return [
      if (other['deletedAt'] != null) 'Keep this record',
      for (final key in {...row.keys, ...other.keys})
        if (!['createdAt', 'updatedAt', 'deletedAt'].contains(key) &&
            row[key] != other[key])
          '${label(key)} · ${value(key)}',
    ].join('\n');
  }
}

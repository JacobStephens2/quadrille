import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../auth/auth_controller.dart';
import '../../auth/data/auth_api.dart';
import '../../sync/sync_journal.dart';
import '../settings_providers.dart';

const _install = 'npx skills add JacobStephens2/quadrille --skill quadrille';

const _levels = {
  'read': (
    label: 'Read only',
    description:
        'Can view synced workouts, notes, templates and personal records without making changes.',
  ),
  'edit': (
    label: 'Edit workouts',
    description:
        'Can view and log workouts and edit sets, notes and templates. Can’t delete or archive.',
  ),
  'delete': (
    label: 'Edit plus delete',
    description:
        'Can also discard workouts, delete history, remove sets and archive exercises or templates.',
  ),
};

class ApiTokensScreen extends ConsumerStatefulWidget {
  const ApiTokensScreen({super.key, required this.owner});
  final AuthSyncContext owner;

  @override
  ConsumerState<ApiTokensScreen> createState() => _ApiTokensState();
}

class _ApiTokensState extends ConsumerState<ApiTokensScreen> {
  final _name = TextEditingController();
  var _access = 'read';
  var _days = 90;
  bool _busy = false;
  String? _error;
  String? _secret;
  List<Map<String, dynamic>> _tokens = [];
  bool get _current =>
      mounted && identical(widget.owner, ref.read(authSyncContextProvider));

  @override
  void initState() {
    super.initState();
    _request();
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _request({bool create = false, String? revoke}) async {
    if (!_current || _busy) return;
    if (create && _name.text.trim().isEmpty) {
      setState(() => _error = 'Enter a name for this agent.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await ref
          .read(authApiProvider)
          .apiTokens(
            bearer: widget.owner.bearer,
            expectedAccount: widget.owner.accountId,
            create: create
                ? {'name': _name.text.trim(), 'access': _access, 'days': _days}
                : null,
            revokeId: revoke,
          );
      if (!_current) return;
      setState(() {
        if (create) {
          _secret = result['secret'] as String;
          _tokens.insert(0, result['token'] as Map<String, dynamic>);
          _name.clear();
          _access = 'read';
          _days = 90;
        } else if (revoke != null) {
          _tokens.removeWhere((t) => t['id'] == revoke);
        } else {
          _tokens = (result['tokens'] as List)
              .cast<Map<String, dynamic>>()
              .toList();
        }
      });
    } on AuthException catch (e) {
      if (_current) setState(() => _error = e.message);
    } finally {
      if (_current) setState(() => _busy = false);
    }
  }

  Future<void> _confirmRevoke(Map<String, dynamic> token) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Revoke token?'),
        content: Text(
          '“${token['name']}” will immediately lose access to your workouts.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Revoke'),
          ),
        ],
      ),
    );
    if (confirmed == true && _current) {
      await _request(revoke: token['id'] as String);
    }
  }

  String _date(dynamic value) => value == null
      ? 'Never'
      : DateFormat.yMMMd().add_jm().format(
          DateTime.parse(value as String).toLocal(),
        );

  @override
  Widget build(BuildContext context) {
    final owner = ref.watch(authSyncContextProvider);
    if (!identical(owner, widget.owner)) {
      return Scaffold(
        appBar: AppBar(),
        body: const Center(child: Text('Account changed. Reopen Settings.')),
      );
    }
    final autoSync = ref.watch(settingsProvider).value?.autoSync;
    final paused = ref.watch(checkpointProvider).asData?.value.paused == true;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('API tokens'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: _busy ? null : () => _request(),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('Connect an agent', style: theme.textTheme.titleLarge),
          const SizedBox(height: 8),
          const Text(
            'Use a separate token for each agent. Anyone with the token can read your synced workouts, including notes.',
          ),
          const SizedBox(height: 12),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: const Text('Install the Quadrille skill'),
            leading: const Icon(Icons.extension_outlined),
            childrenPadding: const EdgeInsets.only(bottom: 12),
            expandedCrossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Run this command where your agent is installed, then choose your agent.',
              ),
              Row(
                children: [
                  const Expanded(
                    child: SelectableText(
                      _install,
                      style: TextStyle(fontFamily: 'monospace'),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Copy install command',
                    icon: const Icon(Icons.copy),
                    onPressed: () async {
                      await Clipboard.setData(
                        const ClipboardData(text: _install),
                      );
                      if (context.mounted && _current) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Install command copied'),
                          ),
                        );
                      }
                    },
                  ),
                ],
              ),
              const Text(
                'The skill uses Python 3. Save the token as QUADRILLE_API_TOKEN in your agent’s secret manager.',
              ),
              const SizedBox(height: 12),
              const Text('HTTP guide for agents'),
              const SelectableText('$accountApiBaseUrl/workouts/v1/guide'),
            ],
          ),
          if (paused)
            const Text(
              'Sync is paused after a restore. Choose Merge with account in Settings before sharing restored data.',
            )
          else if (autoSync == false)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Auto-sync is off'),
              subtitle: const Text(
                'Enable it to share changes while you train.',
              ),
              trailing: TextButton(
                onPressed: () =>
                    ref.read(settingsRepositoryProvider).update(autoSync: true),
                child: const Text('Enable'),
              ),
            ),
          const SizedBox(height: 16),
          if (_secret case final secret?)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Copy your token now',
                      style: theme.textTheme.titleMedium,
                    ),
                    const Text(
                      'You won’t see it again. Save it as QUADRILLE_API_TOKEN in your agent’s secret manager.',
                    ),
                    const SizedBox(height: 12),
                    SelectableText(
                      secret,
                      style: const TextStyle(fontFamily: 'monospace'),
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 12,
                      children: [
                        FilledButton.icon(
                          onPressed: () async {
                            if (!_current) return;
                            await Clipboard.setData(
                              ClipboardData(text: secret),
                            );
                            if (context.mounted && _current) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(content: Text('Token copied')),
                              );
                            }
                          },
                          icon: const Icon(Icons.copy),
                          label: const Text('Copy'),
                        ),
                        TextButton(
                          onPressed: () => setState(() => _secret = null),
                          child: const Text('Done'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            )
          else ...[
            TextField(
              controller: _name,
              maxLength: 80,
              enabled: !_busy,
              decoration: const InputDecoration(
                labelText: 'Agent name',
                hintText: 'Workout coach',
              ),
            ),
            DropdownButtonFormField<String>(
              initialValue: _access,
              key: ValueKey(_access),
              decoration: const InputDecoration(labelText: 'Access'),
              isExpanded: true,
              selectedItemBuilder: (_) => [
                for (final level in _levels.values) Text(level.label),
              ],
              items: [
                for (final level in _levels.entries)
                  DropdownMenuItem(
                    value: level.key,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            level.value.label,
                            style: theme.textTheme.titleMedium,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            level.value.description,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
              onChanged: _busy
                  ? null
                  : (value) => setState(() => _access = value!),
            ),
            const SizedBox(height: 8),
            Text(_levels[_access]!.description),
            const SizedBox(height: 16),
            DropdownButtonFormField<int>(
              initialValue: _days,
              key: ValueKey(_days),
              decoration: const InputDecoration(labelText: 'Expires in'),
              items: [
                for (final d in [30, 90, 365])
                  DropdownMenuItem(value: d, child: Text('$d days')),
              ],
              onChanged: _busy
                  ? null
                  : (value) => setState(() => _days = value!),
            ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: _busy ? null : () => _request(create: true),
              child: const Text('Create token'),
            ),
          ],
          if (_busy) const LinearProgressIndicator(),
          if (_error != null)
            Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
          const SizedBox(height: 24),
          Text('Your tokens', style: theme.textTheme.titleMedium),
          if (!_busy && _tokens.isEmpty) const Text('No tokens yet.'),
          for (final token in _tokens)
            Card(
              child: ListTile(
                title: Text(token['name'] as String),
                subtitle: Text(
                  '${_levels[token['access']]?.label}\nCreated ${_date(token['createdAt'])}\n${token['expired'] == true ? 'Expired' : 'Expires'} ${_date(token['expiresAt'])}\nLast used ${_date(token['lastUsedAt'])}',
                ),
                trailing: IconButton(
                  tooltip: 'Revoke',
                  icon: const Icon(Icons.key_off),
                  onPressed: _busy || _secret != null
                      ? null
                      : () => _confirmRevoke(token),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

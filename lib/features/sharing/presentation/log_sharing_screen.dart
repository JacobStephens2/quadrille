import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../auth/auth_controller.dart';
import '../../auth/data/auth_api.dart';
import '../log_sharing_consent.dart';
import '../log_sharing_coordinator.dart';
import '../log_sharing_providers.dart';

/// Explains Log sharing, and starts or stops it.
class LogSharingScreen extends ConsumerWidget {
  const LogSharingScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final auth = ref.watch(authControllerProvider);
    final account = ref.watch(authSyncContextProvider);
    final state = auth.value;
    final status = ref.watch(logSharingStatusProvider);
    final sharing = status?.sharing ?? false;
    final Widget controls;
    if (account != null) {
      // A new sign-in starts over: no tick or question carries across accounts.
      controls = _SharingControls(
        key: GlobalObjectKey(account.generation),
        status: status,
      );
    } else if (auth.isLoading) {
      controls = const LinearProgressIndicator();
    } else if (state == null || !state.isSignedIn) {
      controls = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'You need an account to share your log, so that you can delete it '
            'later.',
          ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: () => context.push('/signin'),
            child: const Text('Sign in or create an account'),
          ),
        ],
      );
    } else if (!state.isVerified) {
      controls = const Text(
        'Verify your email before you share your log. Check your inbox for '
        'the link.',
      );
    } else {
      controls = const LinearProgressIndicator();
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Share my workout log')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                // Someone who shares finds Stop first; anyone else reads what
                // it means before the agreement.
                children: sharing
                    ? [
                        controls,
                        const Divider(height: 32),
                        const _Explanation(),
                      ]
                    : [
                        const _Explanation(),
                        const Divider(height: 32),
                        controls,
                      ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Explanation extends StatelessWidget {
  const _Explanation();

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Text(logSharingWhy),
      const SizedBox(height: 8),
      const Text(logSharingOptional),
      const _Heading('What is sent'),
      for (final line in logSharingSent) _Bullet(line),
      const _Heading('What is never sent'),
      for (final line in logSharingNeverSent) _Bullet(line),
      const _Heading('Keeping and deleting it'),
      const Text(logSharingKept),
      const SizedBox(height: 8),
      const Text(logSharingStopping),
      const SizedBox(height: 16),
      OutlinedButton(
        onPressed: () => context.push('/share-log/preview'),
        child: const Text('See exactly what is sent'),
      ),
    ],
  );
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 20, bottom: 4),
    child: Semantics(
      header: true,
      child: Text(text, style: Theme.of(context).textTheme.titleMedium),
    ),
  );
}

class _Bullet extends StatelessWidget {
  const _Bullet(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const ExcludeSemantics(child: Text('•  ')),
        Expanded(child: Text(text)),
      ],
    ),
  );
}

/// Consent or Stop for one signed-in, verified account.
class _SharingControls extends ConsumerStatefulWidget {
  const _SharingControls({super.key, required this.status});

  final LogSharingStatus? status;

  @override
  ConsumerState<_SharingControls> createState() => _SharingControlsState();
}

class _SharingControlsState extends ConsumerState<_SharingControls> {
  bool _agreed = false;
  bool _busy = true;
  String? _error;
  String? _notice;

  /// The last error leaves the server's side unknown, or there is no answer.
  bool _offerCheck = false;

  @override
  void initState() {
    super.initState();
    // Providers must not change while the widget tree is being built.
    scheduleMicrotask(() {
      if (!mounted) return;
      unawaited(ref.read(logSharingAskedProvider.notifier).markAsked());
      _run(
        ref.read(logSharingCoordinatorProvider).status,
        failure: 'Could not check whether you are sharing.',
        check: true,
      );
    });
  }

  Future<void> _run(
    Future<LogSharingStatus> Function() action, {
    required String failure,
    String? unconfirmed,
    String? success,
    bool check = false,
  }) async {
    setState(() {
      _busy = true;
      _error = null;
      _notice = null;
      _offerCheck = false;
    });
    String? error;
    var offerCheck = false;
    try {
      await action();
    } on AuthException catch (e) {
      final unreachable = e.statusCode == null;
      offerCheck = check || unreachable;
      error = unreachable && unconfirmed != null
          ? unconfirmed
          : '$failure ${_reason(e)}';
    } on NothingToShare {
      error = 'There is no finished workout to share yet.';
    } on LogSharingSuperseded {
      offerCheck = true;
      error = 'Your account or local profile changed. Check again.';
    } catch (_) {
      offerCheck = check;
      error = '$failure Please try again.';
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = error;
      _offerCheck = offerCheck;
      if (error == null) {
        _notice = success;
        _agreed = false;
      }
    });
    // Starting and stopping move these controls within the screen.
    if (success != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(Scrollable.ensureVisible(context));
      });
    }
  }

  String _reason(AuthException e) => switch (e.statusCode) {
    null => 'Could not reach the server.',
    401 => 'Sign out, sign in again, then try again.',
    403 =>
      'The server refused. Check that your email is verified, then try again.',
    404 || 503 => 'Sharing is not available right now.',
    409 => 'You are signed in to a different account.',
    413 => 'Your log is too long.',
    429 => 'Too many tries. Wait an hour, then try again.',
    _ => 'The server had a problem. Please try again.',
  };

  void _start() => _run(
    () => ref.read(logSharingCoordinatorProvider).start(agreed: _agreed),
    failure: 'Your log was not shared.',
    unconfirmed:
        'Could not reach the server, so your log may or may not be shared. '
        'Check again before you leave.',
    success: 'You are now sharing your log. Thank you.',
  );

  Future<void> _stop() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('Stop sharing and delete?'),
        content: const Text(
          "This deletes the shared copy from Quadrille's server. Workouts on "
          'your devices and in cloud sync stay.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Keep sharing'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Stop and delete'),
          ),
        ],
      ),
    );
    // Unmounted means that the account this was about is gone.
    if (confirmed != true || !mounted) return;
    await _run(
      ref.read(logSharingCoordinatorProvider).stop,
      failure: 'Sharing is still on. The shared copy could not be deleted.',
      success: 'Sharing is off and the shared copy is deleted.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final status = widget.status;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_busy) ...[
          const LinearProgressIndicator(semanticsLabel: 'Please wait'),
          const SizedBox(height: 12),
        ],
        if (_notice case final notice?) _Message(notice),
        if (_error case final error?) _Message(error, isError: true),
        if (_offerCheck) ...[
          OutlinedButton(
            onPressed: _busy
                ? null
                : () => _run(
                    ref.read(logSharingCoordinatorProvider).status,
                    failure: 'Could not check whether you are sharing.',
                    check: true,
                  ),
            child: const Text('Check again'),
          ),
          const SizedBox(height: 12),
        ],
        if (status == null)
          const SizedBox.shrink()
        else if (status.sharing)
          ..._sharing(context, status)
        else if (status.available)
          ..._consent()
        else
          const Text('Sharing is not available right now.'),
      ],
    );
  }

  List<Widget> _sharing(BuildContext context, LogSharingStatus status) {
    final since = status.sharedAt;
    final updated = status.updatedAt;
    final count = status.workouts;
    return [
      Semantics(
        header: true,
        child: Text(
          'You are sharing your log',
          style: Theme.of(context).textTheme.titleMedium,
        ),
      ),
      const SizedBox(height: 8),
      if (since != null)
        Text('Since ${DateFormat('MMM d, y').format(since.toLocal())}'),
      Text(count == 1 ? '1 workout shared' : '$count workouts shared'),
      if (updated != null)
        Text(
          'Last updated '
          '${DateFormat('MMM d, y, h:mm a').format(updated.toLocal())}',
        ),
      const SizedBox(height: 16),
      OutlinedButton(
        onPressed: _busy ? null : _stop,
        style: OutlinedButton.styleFrom(
          foregroundColor: Theme.of(context).colorScheme.error,
        ),
        child: const Text('Stop sharing and delete'),
      ),
    ];
  }

  List<Widget> _consent() {
    final preview = ref.watch(sharedLogPreviewProvider).value;
    final empty = preview != null && (preview['workouts'] as List).isEmpty;
    if (empty) {
      return const [
        Text('Finish a workout first. Then you can share your log.'),
      ];
    }
    return [
      CheckboxListTile(
        contentPadding: EdgeInsets.zero,
        controlAffinity: ListTileControlAffinity.leading,
        title: const Text(logSharingAgreement),
        value: _agreed,
        onChanged: _busy
            ? null
            : (value) => setState(() => _agreed = value ?? false),
      ),
      const SizedBox(height: 8),
      FilledButton(
        onPressed: _busy || !_agreed ? null : _start,
        child: const Text('Share my log'),
      ),
    ];
  }
}

class _Message extends StatelessWidget {
  const _Message(this.text, {this.isError = false});

  final String text;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      liveRegion: true,
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: isError ? scheme.errorContainer : scheme.secondaryContainer,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(
          text,
          style: TextStyle(
            color: isError
                ? scheme.onErrorContainer
                : scheme.onSecondaryContainer,
          ),
        ),
      ),
    );
  }
}

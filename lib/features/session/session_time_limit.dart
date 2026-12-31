import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';

/// How long one workout may take, counted from Session starting.
@immutable
class SessionTimeLimit {
  const SessionTimeLimit(this.limit, {this.quiet = false});

  final Duration limit;

  /// The lifter does not want to be told again that it will run over.
  final bool quiet;
}

/// Time limits by workout, only while the app runs and the Local profile stays.
/// Without one a workout can still be fitted from its menu.
class SessionTimeLimits extends Notifier<Map<String, SessionTimeLimit>> {
  @override
  Map<String, SessionTimeLimit> build() {
    ref.watch(localProfileGenerationProvider);
    return const {};
  }

  void set(String sessionId, Duration limit) =>
      put(sessionId, SessionTimeLimit(limit));

  /// Null forgets the limit.
  void put(String sessionId, SessionTimeLimit? limit) => state = {
    for (final MapEntry(:key, :value) in state.entries)
      if (key != sessionId) key: value,
    sessionId: ?limit,
  };

  void silence(String sessionId) {
    if (state[sessionId] case final known?) {
      put(sessionId, SessionTimeLimit(known.limit, quiet: true));
    }
  }
}

final sessionTimeLimitsProvider =
    NotifierProvider<SessionTimeLimits, Map<String, SessionTimeLimit>>(
      SessionTimeLimits.new,
    );

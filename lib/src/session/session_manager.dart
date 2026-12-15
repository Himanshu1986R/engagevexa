/// Sessions: a new session after 30 minutes without activity (foreground time only).
library;

import '../events/event_model.dart';
import '../storage/key_value_store.dart';

/// What happened to the session when activity was recorded.
final class SessionChange {
  /// Creates a change.
  const SessionChange({
    required this.sessionId,
    this.endedSessionId,
    this.endedDuration,
    this.endedAt,
    this.started = false,
  });

  /// Current session.
  final String sessionId;

  /// The session that timed out, if any.
  final String? endedSessionId;

  /// Foreground length of the ended session.
  final Duration? endedDuration;

  /// Last activity of the ended session.
  final DateTime? endedAt;

  /// Whether [sessionId] just started.
  final bool started;
}

/// Tracks the current session. Last activity is persisted, so a force-closed app
/// still ends its session correctly on the next launch.
final class SessionManager {
  /// Creates the manager.
  SessionManager(this._store, {this.timeout = const Duration(minutes: 30)});

  final KeyValueStore _store;

  /// Inactivity timeout (from `/sdk/init`, default 30 minutes).
  Duration timeout;

  /// The current session id, if one has started.
  String? get currentSessionId => _store.get('session_id');

  /// Records activity at [now] and returns the session to use.
  SessionChange touch(DateTime now) {
    final id = _store.get('session_id');
    final last = int.tryParse(_store.get('session_last') ?? '');
    final start = int.tryParse(_store.get('session_start') ?? '');
    final ms = now.millisecondsSinceEpoch;
    if (id != null && last != null && ms - last < timeout.inMilliseconds) {
      _store.set('session_last', '$ms');
      return SessionChange(sessionId: id);
    }
    final next = 'sess_${uuidv7(now)}';
    _store.set('session_id', next);
    _store.set('session_start', '$ms');
    _store.set('session_last', '$ms');
    return SessionChange(
      sessionId: next,
      started: true,
      endedSessionId: id,
      endedDuration: (id != null && last != null && start != null)
          ? Duration(milliseconds: last - start)
          : null,
      endedAt: (id != null && last != null)
          ? DateTime.fromMillisecondsSinceEpoch(last, isUtc: true)
          : null,
    );
  }

  /// Ends the current session at its last activity (logout) and forgets it.
  /// Returns null when no session was running.
  Future<SessionChange?> end() async {
    final id = _store.get('session_id');
    final last = int.tryParse(_store.get('session_last') ?? '');
    final start = int.tryParse(_store.get('session_start') ?? '');
    await reset();
    if (id == null || last == null || start == null) return null;
    return SessionChange(
      sessionId: id,
      endedSessionId: id,
      endedDuration: Duration(milliseconds: last - start),
      endedAt: DateTime.fromMillisecondsSinceEpoch(last, isUtc: true),
    );
  }

  /// Forgets the session (logout).
  Future<void> reset() async {
    await _store.remove('session_id');
    await _store.remove('session_last');
    await _store.remove('session_start');
  }
}

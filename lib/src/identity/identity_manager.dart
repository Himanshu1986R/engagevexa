/// Anonymous installation id and the host app's opaque user id.
library;

import '../events/event_model.dart';
import '../storage/key_value_store.dart';

final RegExp _looksPersonal = RegExp(r'@|^\+?\d[\d\s-]{8,}$');

/// Holds identity. The anonymous id is created once per installation and persisted.
final class IdentityManager {
  /// Creates the manager over [store].
  IdentityManager(this._store);

  final KeyValueStore _store;

  /// This installation's anonymous id (created on first use).
  String get anonymousId {
    final existing = _store.get('anon_id');
    if (existing != null) return existing;
    final id = 'anon_${uuidv7()}';
    _store.set('anon_id', id);
    return id;
  }

  /// A random id for this app install. Unlike the anonymous id it
  /// survives logout; it is never a hardware or advertising identifier.
  String get deviceId {
    final existing = _store.get('device_id');
    if (existing != null) return existing;
    final id = 'dev_${uuidv7()}';
    _store.set('device_id', id);
    return id;
  }

  /// The signed-in user's opaque id, or null.
  String? get userId => _store.get('user_id');

  /// Links this installation to [userId]. Refuses values that look like a phone
  /// number or email: pass an opaque id, never personal details. Returns false if refused.
  bool identify(String userId) {
    final id = userId.trim();
    if (id.isEmpty ||
        id.length > 100 ||
        _looksPersonal.hasMatch(id) ||
        !RegExp(r'^[A-Za-z0-9_.:-]+$').hasMatch(id)) {
      return false;
    }
    _store.set('user_id', id);
    return true;
  }

  /// Logout (QA-007): forgets the user and starts a new anonymous id.
  Future<void> reset() async {
    await _store.remove('user_id');
    await _store.set('anon_id', 'anon_${uuidv7()}');
  }
}

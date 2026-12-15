/// Consent per purpose, persisted on the device and synced to `/consent/update`.
library;

import 'dart:convert';

import '../storage/key_value_store.dart';

/// Consent purposes the backend knows.
enum ConsentPurpose {
  /// Product analytics events.
  analytics,

  /// Marketing messages.
  marketing,

  /// Push notifications.
  push,

  /// Personalised content.
  personalization,
}

/// Stores choices and decides whether analytics may be tracked.
final class ConsentManager {
  /// Creates the manager over [store].
  ConsentManager(this._store);

  final KeyValueStore _store;

  /// From `/sdk/init`: whether analytics needs consent first (set per application).
  bool analyticsRequired = true;

  /// Policy version from `/sdk/init`, sent with each update.
  String policyVersion = 'unknown';

  /// Current choices.
  Map<ConsentPurpose, bool> get choices {
    try {
      final raw = jsonDecode(_store.get('consent') ?? '{}') as Map<String, Object?>;
      return {
        for (final p in ConsentPurpose.values)
          if (raw[p.name] is bool) p: raw[p.name]! as bool,
      };
    } catch (_) {
      return {};
    }
  }

  /// Whether optional analytics events may be recorded now.
  bool get analyticsAllowed {
    final choice = choices[ConsentPurpose.analytics];
    return analyticsRequired ? choice == true : choice != false;
  }

  /// Whether a change still has to reach the server.
  bool get needsSync => _store.get('consent_unsynced') == '1';

  /// Records [update] (merged into existing choices) and marks it for sync.
  Future<void> set(Map<ConsentPurpose, bool> update) async {
    final merged = {...choices, ...update};
    await _store.set('consent', jsonEncode({for (final e in merged.entries) e.key.name: e.value}));
    await _store.set('consent_unsynced', '1');
  }

  /// Marks the latest choices as stored on the server.
  Future<void> markSynced() => _store.remove('consent_unsynced');

  /// Body for `/consent/update`.
  Map<String, Object?> body(String anonymousId, String? userId) => {
    'anonymous_id': anonymousId,
    'user_id': ?userId,
    'policy_version': policyVersion,
    'purposes': {for (final e in choices.entries) e.key.name: e.value},
  };
}

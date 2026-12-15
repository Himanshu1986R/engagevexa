/// Small persistent key-value storage for ids, consent and session state.
library;

import 'package:shared_preferences/shared_preferences.dart';

/// Persistent strings. Implementations must not throw.
abstract interface class KeyValueStore {
  /// Value for [key], or null.
  String? get(String key);

  /// Stores [value] under [key].
  Future<void> set(String key, String value);

  /// Removes [key].
  Future<void> remove(String key);
}

/// In-memory store for tests and as a fallback when persistence fails.
final class MemoryKeyValueStore implements KeyValueStore {
  final Map<String, String> _values = {};

  @override
  String? get(String key) => _values[key];

  @override
  Future<void> set(String key, String value) async => _values[key] = value;

  @override
  Future<void> remove(String key) async => _values.remove(key);
}

/// SharedPreferences (Android SharedPreferences, iOS NSUserDefaults, web localStorage).
final class SharedPrefsKeyValueStore implements KeyValueStore {
  SharedPrefsKeyValueStore._(this._prefs);

  static const String _prefix = 'engagevexa.';

  final SharedPreferences _prefs;

  /// Opens the store, falling back to memory if the platform store is unavailable.
  static Future<KeyValueStore> open() async {
    try {
      return SharedPrefsKeyValueStore._(await SharedPreferences.getInstance());
    } catch (_) {
      return MemoryKeyValueStore();
    }
  }

  @override
  String? get(String key) => _prefs.getString('$_prefix$key');

  @override
  Future<void> set(String key, String value) async {
    try {
      await _prefs.setString('$_prefix$key', value);
    } catch (_) {}
  }

  @override
  Future<void> remove(String key) async {
    try {
      await _prefs.remove('$_prefix$key');
    } catch (_) {}
  }
}

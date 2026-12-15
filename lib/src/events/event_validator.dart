/// Local validation, mirroring the server's edge limits so bad events never leave the device.
library;

import 'dart:convert';

/// Result of [validateEvent]: either cleaned properties or the reason the event is dropped.
final class ValidationResult {
  const ValidationResult._(this.properties, this.error);

  /// Cleaned properties when valid.
  final Map<String, Object?>? properties;

  /// Why the event is dropped, when invalid.
  final String? error;

  /// Whether the event may be queued.
  bool get ok => error == null;
}

final RegExp _name = RegExp(r'^[a-z][a-z0-9_]{1,63}$');

/// Most properties per event (server limit).
const int maxProperties = 50;

/// Longest string value (server limit).
const int maxStringLength = 256;

/// Most items in a list value (server limit).
const int maxListItems = 20;

/// Largest serialised event in bytes (server limit is 16 KB).
const int maxEventBytes = 16 * 1024;

/// Validates an event name and its properties.
ValidationResult validateEvent(String name, Map<String, Object?>? properties) {
  if (!_name.hasMatch(name)) {
    return const ValidationResult._(null, 'event names use lowercase letters, digits and _ (2-64)');
  }
  final props = properties ?? const <String, Object?>{};
  if (props.length > maxProperties) {
    return const ValidationResult._(null, 'at most $maxProperties properties');
  }
  final clean = <String, Object?>{};
  for (final entry in props.entries) {
    if (!_name.hasMatch(entry.key)) {
      return ValidationResult._(null, 'property "${entry.key}" is not a valid name');
    }
    final value = entry.value;
    if (!_scalar(value)) {
      if (value is List && value.length <= maxListItems && value.every(_scalar)) {
        clean[entry.key] = List<Object?>.from(value);
        continue;
      }
      return ValidationResult._(
        null,
        'property "${entry.key}" must be a string, number, bool or short list',
      );
    }
    clean[entry.key] = value;
  }
  if (utf8.encode(jsonEncode(clean)).length > maxEventBytes) {
    return const ValidationResult._(null, 'event larger than 16 KB');
  }
  return ValidationResult._(clean, null);
}

bool _scalar(Object? v) =>
    v == null ||
    v is bool ||
    (v is num && v.isFinite) ||
    (v is String && v.length <= maxStringLength);

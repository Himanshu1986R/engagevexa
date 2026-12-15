/// Event model with UUIDv7 event ids and UTC timestamps.
library;

import 'dart:math';

final Random _random = Random.secure();

/// A UUIDv7 (time-ordered) id, as the backend expects for `event_id` and `batch_id`.
String uuidv7([DateTime? at]) {
  final ms = (at ?? DateTime.now()).millisecondsSinceEpoch;
  final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
  for (var i = 0; i < 6; i++) {
    bytes[i] = (ms >> (8 * (5 - i))) & 0xff;
  }
  bytes[6] = (bytes[6] & 0x0f) | 0x70; // version 7
  bytes[8] = (bytes[8] & 0x3f) | 0x80; // RFC 4122 variant
  final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-'
      '${hex.substring(16, 20)}-${hex.substring(20)}';
}

/// ISO 8601 UTC with milliseconds, e.g. `2026-12-11T10:00:00.000Z`.
String isoUtc(DateTime time) {
  final t = time.toUtc();
  String two(int v) => v.toString().padLeft(2, '0');
  final ms = t.millisecond.toString().padLeft(3, '0');
  return '${t.year.toString().padLeft(4, '0')}-${two(t.month)}-${two(t.day)}T'
      '${two(t.hour)}:${two(t.minute)}:${two(t.second)}.${ms}Z';
}

/// One event as sent to `/api/v1/events/batch`.
final class TrackedEvent {
  /// Creates an event.
  TrackedEvent({
    required this.eventId,
    required this.eventName,
    required this.eventTime,
    required this.sessionId,
    required this.properties,
    this.screenName,
  });

  /// UUIDv7.
  final String eventId;

  /// Approved event name, e.g. `booking_started`.
  final String eventName;

  /// When it happened, by the device clock (the server corrects skew).
  final DateTime eventTime;

  /// Session the event belongs to.
  final String sessionId;

  /// Validated properties.
  final Map<String, Object?> properties;

  /// Screen name, for screen events.
  final String? screenName;

  /// Wire format.
  Map<String, Object?> toJson() => {
    'event_id': eventId,
    'event_name': eventName,
    'event_time': isoUtc(eventTime),
    'session_id': sessionId,
    'schema_version': 1,
    'properties': properties,
    if (screenName != null) 'screen_name': screenName,
  };
}

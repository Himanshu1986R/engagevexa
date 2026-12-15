/// Offline queue: SQLite on Android and iOS, browser storage on web.
/// Capped (default 5,000 events, oldest dropped first) with a 7-day expiry (QA-002).
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import 'key_value_store.dart';

/// An event waiting to be sent.
final class QueuedEvent {
  /// Creates a queued event.
  const QueuedEvent({required this.eventId, required this.payload, required this.queuedAtMs});

  /// The event's id.
  final String eventId;

  /// Wire-format event.
  final Map<String, Object?> payload;

  /// When it was queued (ms since epoch).
  final int queuedAtMs;
}

/// Durable FIFO of events. Implementations must not throw into the SDK.
abstract interface class EventStore {
  /// Short name for debug logs.
  String get kind;

  /// Adds events, then enforces the cap by dropping the oldest.
  Future<void> add(List<QueuedEvent> events);

  /// Oldest [limit] unexpired events.
  Future<List<QueuedEvent>> peek(int limit);

  /// Removes events by id.
  Future<void> remove(Iterable<String> eventIds);

  /// Removes everything (consent revoked, kill switch, logout).
  Future<void> clear();

  /// Events currently stored.
  Future<int> size();
}

/// Shared cap and expiry rules.
abstract base class _LimitedStore implements EventStore {
  _LimitedStore(this.maxSize, this.expiry, this.now);

  final int maxSize;
  final Duration expiry;
  final DateTime Function() now;

  int get _cutoffMs => now().millisecondsSinceEpoch - expiry.inMilliseconds;
}

/// In-memory queue (tests, and fallback when the platform store fails to open).
final class MemoryEventStore extends _LimitedStore {
  /// Creates an in-memory queue.
  MemoryEventStore({
    int maxSize = 5000,
    Duration expiry = const Duration(days: 7),
    DateTime Function()? now,
  }) : super(maxSize, expiry, now ?? DateTime.now);

  final List<QueuedEvent> _items = [];

  @override
  String get kind => 'memory';

  @override
  Future<void> add(List<QueuedEvent> events) async {
    _items.addAll(events);
    if (_items.length > maxSize) _items.removeRange(0, _items.length - maxSize);
  }

  @override
  Future<List<QueuedEvent>> peek(int limit) async {
    _items.removeWhere((e) => e.queuedAtMs < _cutoffMs);
    return _items.take(limit).toList();
  }

  @override
  Future<void> remove(Iterable<String> eventIds) async {
    final ids = eventIds.toSet();
    _items.removeWhere((e) => ids.contains(e.eventId));
  }

  @override
  Future<void> clear() async => _items.clear();

  @override
  Future<int> size() async => _items.length;
}

/// SQLite queue for Android and iOS: survives restarts; a corrupt database is recreated.
final class SqliteEventStore extends _LimitedStore {
  SqliteEventStore._(this._db, int maxSize, Duration expiry, DateTime Function() now)
    : super(maxSize, expiry, now);

  final Database _db;

  /// Opens (or recreates, if corrupt) the queue database at [path] or the default location.
  static Future<SqliteEventStore> open({
    String? path,
    DatabaseFactory? factory,
    int maxSize = 5000,
    Duration expiry = const Duration(days: 7),
    DateTime Function()? now,
  }) async {
    final dbFactory = factory ?? databaseFactory;
    final dbPath = path ?? p.join(await dbFactory.getDatabasesPath(), 'engagevexa_queue.db');
    Future<Database> openDb() => dbFactory.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, _) => db.execute(
          'CREATE TABLE events (seq INTEGER PRIMARY KEY AUTOINCREMENT, event_id TEXT NOT NULL UNIQUE, '
          'payload TEXT NOT NULL, queued_at INTEGER NOT NULL)',
        ),
      ),
    );
    Database db;
    try {
      db = await openDb();
      await db.rawQuery('SELECT count(*) FROM events');
    } catch (_) {
      // Corruption recovery: losing unsent analytics is better than crashing the app.
      await dbFactory.deleteDatabase(dbPath);
      db = await openDb();
    }
    return SqliteEventStore._(db, maxSize, expiry, now ?? DateTime.now);
  }

  @override
  String get kind => 'sqlite';

  @override
  Future<void> add(List<QueuedEvent> events) async {
    await _db.transaction((txn) async {
      final batch = txn.batch();
      for (final e in events) {
        batch.insert('events', {
          'event_id': e.eventId,
          'payload': jsonEncode(e.payload),
          'queued_at': e.queuedAtMs,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
      await batch.commit(noResult: true);
      await txn.rawDelete(
        'DELETE FROM events WHERE seq NOT IN (SELECT seq FROM events ORDER BY seq DESC LIMIT ?)',
        [maxSize],
      );
    });
  }

  @override
  Future<List<QueuedEvent>> peek(int limit) async {
    await _db.delete('events', where: 'queued_at < ?', whereArgs: [_cutoffMs]);
    final rows = await _db.query('events', orderBy: 'seq', limit: limit);
    return [
      for (final r in rows)
        QueuedEvent(
          eventId: r['event_id']! as String,
          payload: (jsonDecode(r['payload']! as String) as Map).cast<String, Object?>(),
          queuedAtMs: r['queued_at']! as int,
        ),
    ];
  }

  @override
  Future<void> remove(Iterable<String> eventIds) async {
    final ids = eventIds.toList();
    if (ids.isEmpty) return;
    await _db.delete(
      'events',
      where: 'event_id IN (${List.filled(ids.length, '?').join(',')})',
      whereArgs: ids,
    );
  }

  @override
  Future<void> clear() async => _db.delete('events');

  @override
  Future<int> size() async =>
      Sqflite.firstIntValue(await _db.rawQuery('SELECT count(*) FROM events')) ?? 0;
}

/// Web queue in browser storage (localStorage via SharedPreferences). Survives reloads.
final class KeyValueEventStore extends _LimitedStore {
  /// Creates a queue persisted in [store].
  KeyValueEventStore(
    this._store, {
    int maxSize = 5000,
    Duration expiry = const Duration(days: 7),
    DateTime Function()? now,
  }) : super(maxSize, expiry, now ?? DateTime.now);

  static const String _key = 'queue';
  final KeyValueStore _store;

  List<QueuedEvent> _load() {
    try {
      final raw = _store.get(_key);
      if (raw == null) return [];
      return [
        for (final e in jsonDecode(raw) as List<Object?>)
          if (e is Map)
            QueuedEvent(
              eventId: e['id'] as String,
              payload: (e['p'] as Map).cast<String, Object?>(),
              queuedAtMs: e['t'] as int,
            ),
      ];
    } catch (_) {
      return []; // corrupt value: start over
    }
  }

  Future<void> _save(List<QueuedEvent> items) => _store.set(
    _key,
    jsonEncode([
      for (final e in items) {'id': e.eventId, 'p': e.payload, 't': e.queuedAtMs},
    ]),
  );

  @override
  String get kind => 'browser-storage';

  @override
  Future<void> add(List<QueuedEvent> events) async {
    final items = [..._load(), ...events];
    await _save(items.length > maxSize ? items.sublist(items.length - maxSize) : items);
  }

  @override
  Future<List<QueuedEvent>> peek(int limit) async {
    final items = _load();
    final fresh = items.where((e) => e.queuedAtMs >= _cutoffMs).toList();
    if (fresh.length != items.length) await _save(fresh);
    return fresh.take(limit).toList();
  }

  @override
  Future<void> remove(Iterable<String> eventIds) async {
    final ids = eventIds.toSet();
    await _save(_load().where((e) => !ids.contains(e.eventId)).toList());
  }

  @override
  Future<void> clear() => _store.remove(_key);

  @override
  Future<int> size() async => _load().length;
}

/// The right queue for this platform, falling back to memory if it cannot open.
Future<EventStore> openPlatformEventStore(
  KeyValueStore kv, {
  required int maxSize,
  required Duration expiry,
}) async {
  try {
    if (kIsWeb) return KeyValueEventStore(kv, maxSize: maxSize, expiry: expiry);
    return await SqliteEventStore.open(maxSize: maxSize, expiry: expiry);
  } catch (_) {
    return MemoryEventStore(maxSize: maxSize, expiry: expiry);
  }
}

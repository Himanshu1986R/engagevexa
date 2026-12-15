import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:engagevexa_flutter/engagevexa_flutter.dart';
import 'package:engagevexa_flutter/src/events/event_model.dart';
import 'package:engagevexa_flutter/src/events/event_validator.dart';
import 'package:engagevexa_flutter/src/identity/identity_manager.dart';
import 'package:engagevexa_flutter/src/network/retry_manager.dart';
import 'package:engagevexa_flutter/src/session/session_manager.dart';
import 'package:engagevexa_flutter/src/storage/key_value_store.dart';
import 'package:engagevexa_flutter/src/storage/offline_event_store.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

QueuedEvent _q(String id, int t) => QueuedEvent(eventId: id, payload: {'id': id}, queuedAtMs: t);

void main() {
  final now = DateTime.utc(2026, 12, 11, 10);
  final nowMs = now.millisecondsSinceEpoch;

  group('event model', () {
    test('uuidv7 is time ordered and versioned', () {
      final a = uuidv7(now);
      final b = uuidv7(now.add(const Duration(milliseconds: 1)));
      expect(
        a,
        matches(RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')),
      );
      expect(a.compareTo(b), lessThan(0));
    });

    test('isoUtc formats with milliseconds in UTC', () {
      expect(isoUtc(DateTime.utc(2026, 1, 2, 3, 4, 5, 6)), '2026-01-02T03:04:05.006Z');
    });
  });

  group('validator', () {
    test('accepts allowed values', () {
      final r = validateEvent('booking_started', {
        'department': 'cardiology',
        'count': 2,
        'ok': true,
        'tags': ['a'],
      });
      expect(r.ok, isTrue);
    });

    test('rejects bad names, oversized values and nested maps', () {
      expect(validateEvent('Booking', null).ok, isFalse);
      expect(validateEvent('booking_started', {'x': 'y' * 257}).ok, isFalse);
      expect(validateEvent('booking_started', {'x': List.filled(21, 1)}).ok, isFalse);
      expect(
        validateEvent('booking_started', {
          'x': {'a': 1},
        }).ok,
        isFalse,
      );
      expect(validateEvent('booking_started', {for (var i = 0; i < 51; i++) 'p$i': i}).ok, isFalse);
      expect(validateEvent('booking_started', {'Bad Key': 1}).ok, isFalse);
    });
  });

  group('identity', () {
    test('anonymous id persists; identify refuses personal data', () {
      final kv = MemoryKeyValueStore();
      final id = IdentityManager(kv);
      expect(id.anonymousId, id.anonymousId);
      expect(IdentityManager(kv).anonymousId, id.anonymousId);
      for (final bad in ['a@b.com', '9876543210', '+91 98765-43210', '', 'has space', 'x' * 101]) {
        expect(id.identify(bad), isFalse, reason: bad);
      }
      expect(id.userId, isNull);
      expect(id.identify('usr_123'), isTrue);
      expect(id.userId, 'usr_123');
    });

    test('reset forgets the user and rotates the anonymous id', () async {
      final id = IdentityManager(MemoryKeyValueStore());
      final before = id.anonymousId;
      id.identify('usr_123');
      await id.reset();
      expect(id.userId, isNull);
      expect(id.anonymousId, isNot(before));
    });
  });

  group('sessions', () {
    test('continues within the timeout and rolls over after it', () {
      final s = SessionManager(MemoryKeyValueStore());
      final first = s.touch(now);
      expect(first.started, isTrue);
      expect(first.endedSessionId, isNull);
      expect(s.touch(now.add(const Duration(minutes: 29))).started, isFalse);
      final next = s.touch(now.add(const Duration(minutes: 60)));
      expect(next.started, isTrue);
      expect(next.endedSessionId, first.sessionId);
      expect(next.endedDuration, const Duration(minutes: 29));
      expect(next.endedAt, now.add(const Duration(minutes: 29)));
    });
  });

  group('retry', () {
    test('backoff grows, is capped at 5 minutes and honours Retry-After', () {
      final r = RetryManager(random: Random(1));
      for (var i = 0; i < 30; i++) {
        expect(r.onFailure(), lessThanOrEqualTo(const Duration(minutes: 5)));
      }
      expect(r.onFailure(retryAfter: const Duration(hours: 1)), const Duration(minutes: 5));
      r.onSuccess();
      expect(r.failures, 0);
      expect(r.onFailure(retryAfter: const Duration(seconds: 90)), const Duration(seconds: 90));
    });
  });

  group('queues', () {
    Future<void> contract(EventStore store) async {
      await store.add([_q('a', nowMs), _q('b', nowMs), _q('c', nowMs)]);
      expect((await store.peek(2)).map((e) => e.eventId), ['a', 'b']);
      await store.remove(['a']);
      expect((await store.peek(10)).map((e) => e.eventId), ['b', 'c']);
      // Cap of 3: adding two more drops the oldest.
      await store.add([_q('d', nowMs), _q('e', nowMs)]);
      expect((await store.peek(10)).map((e) => e.eventId), ['c', 'd', 'e']);
      // Expired events (older than 7 days) are discarded.
      await store.add([_q('old', nowMs - const Duration(days: 8).inMilliseconds)]);
      expect((await store.peek(10)).map((e) => e.eventId), isNot(contains('old')));
      await store.clear();
      expect(await store.size(), 0);
    }

    test('memory store', () => contract(MemoryEventStore(maxSize: 3, now: () => now)));

    test('browser-storage store', () async {
      final kv = MemoryKeyValueStore();
      await contract(KeyValueEventStore(kv, maxSize: 3, now: () => now));
      await kv.set('queue', 'not json');
      expect(await KeyValueEventStore(kv, now: () => now).peek(10), isEmpty);
    });

    group('sqlite store', () {
      late Directory dir;
      setUpAll(sqfliteFfiInit);
      setUp(() => dir = Directory.systemTemp.createTempSync('se_queue'));
      tearDown(() => dir.deleteSync(recursive: true));

      test('meets the queue contract and survives reopening', () async {
        final path = '${dir.path}/q.db';
        await contract(
          await SqliteEventStore.open(
            path: path,
            factory: databaseFactoryFfi,
            maxSize: 3,
            now: () => now,
          ),
        );
        final s1 = await SqliteEventStore.open(
          path: path,
          factory: databaseFactoryFfi,
          now: () => now,
        );
        await s1.add([_q('x', nowMs)]);
        final s2 = await SqliteEventStore.open(
          path: path,
          factory: databaseFactoryFfi,
          now: () => now,
        );
        expect((await s2.peek(10)).single.payload, {'id': 'x'});
      });

      test('recreates a corrupt database instead of crashing', () async {
        final path = '${dir.path}/bad.db';
        File(path).writeAsStringSync('this is not a sqlite file' * 100);
        final store = await SqliteEventStore.open(
          path: path,
          factory: databaseFactoryFfi,
          now: () => now,
        );
        await store.add([_q('a', nowMs)]);
        expect(await store.size(), 1);
      });
    });
  });

  testWidgets('navigator observer reports named page routes only, never arguments', (tester) async {
    final screens = <String>[];
    final key = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: key,
        navigatorObservers: [EngageVexaNavigatorObserver(screens.add)],
        initialRoute: '/home',
        routes: {'/home': (_) => const Text('home'), '/doctors': (_) => const Text('doctors')},
      ),
    );
    unawaited(key.currentState!.pushNamed('/doctors', arguments: {'patient': 'Jane'}));
    await tester.pumpAndSettle();
    unawaited(showDialog<void>(context: key.currentContext!, builder: (_) => const Text('dialog')));
    await tester.pumpAndSettle();
    key.currentState!.pop();
    await tester.pumpAndSettle();
    key.currentState!.pop();
    await tester.pumpAndSettle();

    expect(screens, ['/home', '/doctors', '/doctors', '/home']);
    expect(screens.join(), isNot(contains('Jane')));
  });
}

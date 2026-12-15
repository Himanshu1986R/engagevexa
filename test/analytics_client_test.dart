import 'package:flutter_test/flutter_test.dart';
import 'package:engagevexa_flutter/engagevexa_flutter.dart';
import 'package:engagevexa_flutter/src/core/analytics_client.dart';
import 'package:engagevexa_flutter/src/storage/key_value_store.dart';
import 'package:engagevexa_flutter/src/storage/offline_event_store.dart';

import 'support/fake_server.dart';

void main() {
  late FakeServer server;
  late FakeClock clock;

  setUp(() {
    server = FakeServer();
    clock = FakeClock();
  });

  group('init', () {
    test('calls /sdk/init with the ingestion key and SDK header', () async {
      final client = buildClient(server, clock: clock);
      await client.ready;
      await client.flush();

      final init = server.named('sdk/init').single;
      expect(init.headers['X-SE-Key'], testKey);
      expect(init.headers['X-SE-SDK'], 'flutter/$sdkVersion');
      expect(init.body['anonymous_id'], startsWith('anon_'));
    });

    test('kill switch disables tracking and clears the queue', () async {
      server.trackingEnabled = false;
      final store = MemoryEventStore();
      final client = buildClient(server, store: store);
      await client.ready;
      await client.flush();

      client.track('booking_started');
      await client.flush();

      expect(client.isEnabled, isFalse);
      expect(await store.size(), 0);
      expect(server.named('events/batch'), isEmpty);
    });

    test('a refused key disables the SDK', () async {
      server.initStatus = 401;
      final logs = <String>[];
      final client = buildClient(server, logs: logs);
      await client.ready;
      await client.flush();

      expect(client.isEnabled, isFalse);
      expect(logs.any((l) => l.contains('refused the key')), isTrue);
    });

    test('offline at launch: events stay queued and are sent once init succeeds', () async {
      server.initStatus = 503;
      server.consentRequired = false;
      final kv = MemoryKeyValueStore();
      // Cached settings from an earlier launch say consent is not required.
      await kv.set(
        'init',
        '{"tracking_enabled":true,"consent":{"analytics_required_before_tracking":false}}',
      );
      final store = MemoryEventStore();
      final client = buildClient(server, kv: kv, store: store, clock: clock);
      client.track('booking_started');
      await client.flush();

      expect(await store.size(), greaterThan(0));
      expect(server.named('events/batch'), isEmpty);

      server.initStatus = 200;
      await client.flush();
      expect(server.sentNames, ['session_started', 'booking_started']);
      expect(await store.size(), 0);
    });
  });

  group('consent', () {
    test('strict default: nothing is stored or sent before analytics consent', () async {
      final store = MemoryEventStore();
      final client = buildClient(server, store: store);
      await client.ready;
      await client.flush();

      client.track('booking_started');
      await client.flush();

      expect(await store.size(), 0);
      expect(server.named('events/batch'), isEmpty);
    });

    test('granting consent syncs it before any event is sent', () async {
      final client = buildClient(server, clock: clock);
      await client.setConsent({ConsentPurpose.analytics: true});
      client.track('booking_started', {'department': 'cardiology'});
      await client.flush();

      final paths = server.calls.map((c) => c.path).toList();
      expect(paths.indexOf('consent/update'), lessThan(paths.indexOf('events/batch')));
      final consent = server.named('consent/update').first.body;
      expect(consent['purposes'], {'analytics': true});
      expect(consent['policy_version'], '2026-12');
      expect(server.sentNames, ['session_started', 'booking_started']);
      expect(server.sentEvents.last['properties'], {'department': 'cardiology'});
    });

    test('revoking analytics deletes queued events', () async {
      server.batchStatus = 503;
      final store = MemoryEventStore();
      final client = buildClient(server, store: store);
      await client.setConsent({ConsentPurpose.analytics: true});
      client.track('booking_started');
      await client.flush();
      expect(await store.size(), greaterThan(0));

      await client.setConsent({ConsentPurpose.analytics: false});
      expect(await store.size(), 0);
      expect(server.named('consent/update').last.body['purposes'], {'analytics': false});
    });

    test('events wait while the consent update cannot be delivered', () async {
      server.consentStatus = 503;
      final client = buildClient(server);
      await client.setConsent({ConsentPurpose.analytics: true});
      client.track('booking_started');
      await client.flush();
      expect(server.named('events/batch'), isEmpty);

      server.consentStatus = 200;
      await client.flush();
      expect(server.sentNames, contains('booking_started'));
    });

    test('per-app setting without consent requirement tracks until the user opts out', () async {
      server.consentRequired = false;
      final client = buildClient(server);
      await client.ready;
      await client.flush();
      client.track('booking_started');
      await client.flush();
      expect(server.sentNames, contains('booking_started'));
    });
  });

  group('tracking', () {
    Future<AnalyticsClient> consented(FakeServer s, {FakeClock? c, MemoryEventStore? store}) async {
      final client = buildClient(s, clock: c, store: store, appVersion: '2.5.0');
      await client.setConsent({ConsentPurpose.analytics: true});
      return client;
    }

    test('batch envelope carries identity and allowlisted context only', () async {
      final client = await consented(server, c: clock);
      client.screen('/doctors');
      await client.flush();

      final batch = server.named('events/batch').single.body;
      expect(batch['batch_id'], matches(RegExp(r'^[0-9a-f-]{36}$')));
      expect(batch['sent_at'], '2026-12-11T10:00:00.000Z');
      final context = (batch['context']! as Map).cast<String, Object?>();
      expect(context['anonymous_id'], startsWith('anon_'));
      expect(context['app_version'], '2.5.0');
      expect(context['sdk_version'], 'flutter/$sdkVersion');
      expect(context['device_id'], matches(RegExp(r'^dev_[0-9a-f-]{36}$')));
      expect(
        context.keys.toSet().difference({
          'anonymous_id',
          'device_id',
          'platform',
          'app_version',
          'sdk_version',
          'locale',
          'timezone',
        }),
        isEmpty,
      );
      final screen = server.sentEvents.last;
      expect(screen['event_name'], 'screen_viewed');
      expect(screen['screen_name'], '/doctors');
      expect(screen['schema_version'], 1);
      expect(screen['session_id'], startsWith('sess_'));
      expect(screen['event_id'], matches(RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-7')));
    });

    test('invalid events are dropped on the device with a warning', () async {
      final logs = <String>[];
      final client = buildClient(server, logs: logs);
      await client.setConsent({ConsentPurpose.analytics: true});
      client.track('Booking Started');
      client.track('booking_started', {'notes': 'x' * 300});
      await client.flush();

      expect(server.sentNames, isEmpty);
      expect(logs.where((l) => l.contains('dropped')), hasLength(2));
    });

    test('identify refuses personal data and tags later batches with the user id', () async {
      final client = await consented(server);
      expect(await client.identify('patient@example.com'), isFalse);
      expect(await client.identify('+91 98765 43210'), isFalse);
      expect(await client.identify('usr_8f2c'), isTrue);
      client.track('booking_started');
      await client.flush();

      final context = server.named('events/batch').last.body['context']! as Map;
      expect(context['user_id'], 'usr_8f2c');
      expect(server.named('consent/update').last.body['user_id'], 'usr_8f2c');
    });

    test('identify links the device on the server before events are sent', () async {
      final client = await consented(server);
      client.track('home_viewed');
      await client.identify('usr_8f2c', identityToken: 'jwt.token.sig');
      client.track('booking_started');
      await client.flush();

      final identify = server.named('users/identify').single;
      expect(identify.body, {'anonymous_id': client.anonymousId, 'user_id': 'usr_8f2c'});
      expect(identify.headers['X-SE-Identity-Token'], 'jwt.token.sig');
      final paths = server.calls.map((c) => c.path).toList();
      expect(paths.indexOf('users/identify'), lessThan(paths.indexOf('events/batch')));
    });

    test('identify waits for consent and retries while the server is unreachable', () async {
      final client = buildClient(server);
      await client.identify('usr_8f2c');
      await client.flush();
      expect(server.named('users/identify'), isEmpty);

      server.identifyStatus = 503;
      await client.setConsent({ConsentPurpose.analytics: true});
      client.track('booking_started');
      await client.flush();
      expect(server.named('events/batch'), isEmpty);

      server.identifyStatus = 200;
      await client.flush();
      expect(server.named('users/identify').length, greaterThanOrEqualTo(2));
      expect(server.sentNames, contains('booking_started'));
    });

    test('a refused identify is logged and not retried', () async {
      final logs = <String>[];
      server.identifyBody = {'identified': false, 'reason': 'invalid_identity_token'};
      final client = buildClient(server, logs: logs);
      await client.setConsent({ConsentPurpose.analytics: true});
      await client.identify('usr_8f2c');
      await client.flush();
      expect(server.named('users/identify'), hasLength(1));
      expect(logs.any((l) => l.contains('invalid_identity_token')), isTrue);
    });

    test('setUserProperties needs identify, then sends merged properties after the link', () async {
      final logs = <String>[];
      final client = buildClient(server, logs: logs);
      await client.setConsent({ConsentPurpose.analytics: true});
      expect(await client.setUserProperties({'patient_type': 'new'}), isFalse);
      expect(logs.any((l) => l.contains('needs identify()')), isTrue);

      server.propertiesBody = {
        'updated': true,
        'accepted': ['patient_type'],
        'stripped': ['shoe_size'],
      };
      await client.identify('usr_8f2c');
      expect(
        await client.setUserProperties({
          'patient_type': 'returning',
          'shoe_size': 9,
          'home_branch_id': null,
        }),
        isTrue,
      );

      final sent = server.named('users/properties').single;
      expect(sent.body, {
        'anonymous_id': client.anonymousId,
        'properties': {'patient_type': 'returning', 'shoe_size': 9, 'home_branch_id': null},
      });
      final paths = server.calls.map((c) => c.path).toList();
      expect(paths.indexOf('users/identify'), lessThan(paths.indexOf('users/properties')));
      expect(logs.any((l) => l.contains('not approved for this project: shoe_size')), isTrue);
    });

    test('setUserProperties drops invalid input and waits for consent', () async {
      final client = buildClient(server);
      await client.identify('usr_8f2c');
      expect(await client.setUserProperties({'patient_type': 'new'}), isFalse); // no consent yet
      expect(await client.setUserProperties({}), isFalse);
      await client.setConsent({ConsentPurpose.analytics: true});
      expect(await client.setUserProperties({'Bad Name': 1}), isFalse);
      expect(await client.setUserProperties({'notes': 'x' * 300}), isFalse);
      await client.flush();
      expect(server.named('users/properties'), isEmpty);
    });

    test('setUserProperties retries while the server is unreachable and logs refusals', () async {
      final logs = <String>[];
      final client = buildClient(server, logs: logs);
      await client.setConsent({ConsentPurpose.analytics: true});
      await client.identify('usr_8f2c');

      server.propertiesStatus = 503;
      await client.setUserProperties({'patient_type': 'new'});
      await client.setUserProperties({'has_family_members': true});
      server.propertiesStatus = 200;
      server.propertiesBody = {'updated': false, 'reason': 'consent_required'};
      await client.flush();

      final sent = server.named('users/properties');
      expect(sent.last.body['properties'], {'patient_type': 'new', 'has_family_members': true});
      expect(logs.any((l) => l.contains('consent_required')), isTrue);
      await client.flush();
      expect(server.named('users/properties'), hasLength(sent.length)); // not retried
    });

    test('revoking analytics consent forgets pending user properties', () async {
      final client = buildClient(server);
      await client.setConsent({ConsentPurpose.analytics: true});
      await client.identify('usr_8f2c');
      server.propertiesStatus = 503;
      await client.setUserProperties({'patient_type': 'new'});
      final attempts = server.named('users/properties').length;

      await client.setConsent({ConsentPurpose.analytics: false});
      server.propertiesStatus = 200;
      await client.setConsent({ConsentPurpose.analytics: true});
      expect(server.named('users/properties'), hasLength(attempts));
    });

    test('registers the device once per start and again after identify', () async {
      final client = await consented(server);
      client.track('home_viewed');
      await client.flush();
      await client.flush();
      expect(server.named('devices/register'), hasLength(1));
      final body = server.named('devices/register').single.body;
      expect(body['anonymous_id'], client.anonymousId);
      expect(body['device_id'], matches(RegExp(r'^dev_')));
      expect(
        body.keys.toSet().difference({
          'anonymous_id',
          'device_id',
          'platform',
          'app_version',
          'sdk_version',
          'locale',
          'timezone',
        }),
        isEmpty,
      );

      await client.identify('usr_8f2c');
      expect(server.named('devices/register'), hasLength(2));
      final paths = server.calls.map((c) => c.path).toList();
      expect(paths.lastIndexOf('users/identify'), lessThan(paths.lastIndexOf('devices/register')));
    });

    test('device registration waits for analytics consent', () async {
      final client = buildClient(server);
      client.track('home_viewed');
      await client.flush();
      expect(server.named('devices/register'), isEmpty);
    });

    test('setPushToken sends the token after registration and retries while offline', () async {
      final logs = <String>[];
      final client = buildClient(server, logs: logs);
      await client.setConsent({ConsentPurpose.analytics: true});
      await client.setPushToken('short');
      expect(logs.any((l) => l.contains('needs an FCM registration token')), isTrue);

      server.pushTokenStatus = 503;
      const token = 'fcm_token_aaaaaaaaaaaaaaaaaaaaaaaa:APA91bHun4MxP5egoKMwt2KZFBaFUH';
      await client.setPushToken(token);
      server.pushTokenStatus = 200;
      await client.flush();
      final sent = server.named('devices/push-token');
      expect(sent.length, greaterThanOrEqualTo(2));
      expect(sent.last.body, {
        'device_id': server.named('devices/register').single.body['device_id'],
        'token': token,
        'provider': 'fcm',
      });
      await client.flush();
      expect(server.named('devices/push-token'), hasLength(sent.length)); // not resent

      server.pushTokenBody = {'stored': false, 'reason': 'push_consent_refused'};
      await client.setPushToken(token);
      expect(logs.any((l) => l.contains('push_consent_refused')), isTrue);
    });

    test('reset tells the server the device logged out, keeping the install id', () async {
      final client = await consented(server);
      await client.identify('usr_8f2c');
      final before = client.anonymousId;
      final device = server.named('devices/register').last.body['device_id'];

      await client.reset();

      final logout = server.named('devices/logout').single.body;
      expect(logout, {
        'device_id': device,
        'previous_anonymous_id': before,
        'new_anonymous_id': client.anonymousId,
      });
      expect(client.anonymousId, isNot(before));
      expect(server.named('devices/register').last.body, containsPair('device_id', device));
      expect(
        server.named('devices/register').last.body,
        containsPair('anonymous_id', client.anonymousId),
      );
    });

    test(
      'logout is retried while the server is unreachable, even without analytics consent',
      () async {
        final client = await consented(server);
        await client.identify('usr_8f2c');
        server.logoutStatus = 503;
        await client.reset();
        await client.setConsent({ConsentPurpose.analytics: false});
        server.logoutStatus = 200;
        await client.flush();
        expect(server.named('devices/logout').length, greaterThanOrEqualTo(2));
        await client.flush();
        final count = server.named('devices/logout').length;
        await client.flush();
        expect(server.named('devices/logout'), hasLength(count));
      },
    );

    test('reset keeps queued events under the old identity, then starts a new one', () async {
      server.batchStatus = 503;
      final client = await consented(server, c: clock);
      await client.identify('usr_8f2c');
      client.track('booking_started');
      await client.flush();
      final before = client.anonymousId;

      await client.reset();
      client.track('home_viewed');
      server.batchStatus = 202;
      clock.now = clock.now.add(const Duration(minutes: 10)); // past the backoff
      await client.flush();
      await client.flush();

      expect(client.anonymousId, isNot(before));
      final sent = [
        for (final c
            in server.named('events/batch').where((c) => c != server.named('events/batch').first))
          (
            (c.body['context']! as Map)['anonymous_id'],
            (c.body['context']! as Map)['user_id'],
            [for (final e in c.body['events']! as List) (e as Map)['event_name']! as String],
          ),
      ];
      expect(sent.first.$1, before);
      expect(sent.first.$2, 'usr_8f2c');
      expect(sent.first.$3, ['session_started', 'booking_started', 'session_ended']);
      expect(sent.last.$1, client.anonymousId);
      expect(sent.last.$2, isNull);
      expect(sent.last.$3, contains('home_viewed'));
      expect(server.named('consent/update').last.body['anonymous_id'], client.anonymousId);
    });

    test('reports time on each screen when leaving it, counting only foreground time', () async {
      final client = await consented(server, c: clock);
      client.screen('/home');
      clock.now = clock.now.add(const Duration(seconds: 40, milliseconds: 260));
      client.screen('/doctors');
      clock.now = clock.now.add(const Duration(seconds: 15));
      client.onAppBackground();
      clock.now = clock.now.add(const Duration(minutes: 10)); // background: not counted
      client.onAppForeground();
      clock.now = clock.now.add(const Duration(seconds: 10));
      client.screen('/home');
      await client.flush();

      final ended = [
        for (final e in server.sentEvents)
          if (e['event_name'] == 'screen_ended')
            '${e['screen_name']}=${(e['properties']! as Map)['duration_seconds']}',
      ];
      expect(ended, ['/home=40.3', '/doctors=15.0', '/doctors=10.0']);
      expect(server.sentNames.where((n) => n.startsWith('screen_')), [
        'screen_viewed',
        'screen_ended',
        'screen_viewed',
        'screen_ended',
        'screen_ended',
        'screen_viewed',
      ]);
      // Each screen_ended belongs to the session in which the screen was shown.
      final sessions = {for (final e in server.sentEvents) e['session_id']};
      expect(sessions, hasLength(1));
    });

    test('logout reports the open screen under the old identity before the session ends', () async {
      final client = await consented(server, c: clock);
      await client.identify('usr_8f2c');
      client.screen('/profile');
      clock.now = clock.now.add(const Duration(seconds: 7));
      await client.reset();
      await client.flush();

      final batches = server.named('events/batch');
      final withScreen = batches.firstWhere(
        (c) => (c.body['events']! as List).any((e) => (e as Map)['event_name'] == 'screen_ended'),
      );
      expect((withScreen.body['context']! as Map)['user_id'], 'usr_8f2c');
      final names = [for (final e in withScreen.body['events']! as List) (e as Map)['event_name']];
      expect(names.indexOf('screen_ended'), lessThan(names.indexOf('session_ended')));
      final ended = (withScreen.body['events']! as List).cast<Map<String, Object?>>().firstWhere(
        (e) => e['event_name'] == 'screen_ended',
      );
      expect(ended['properties'], {'duration_seconds': 7.0});
    });

    test('no screen time is stored without analytics consent', () async {
      final client = buildClient(server, clock: clock);
      client.screen('/home');
      clock.now = clock.now.add(const Duration(seconds: 5));
      client.screen('/doctors');
      client.onAppBackground();
      await client.flush();
      expect(server.sentNames, isEmpty);
    });

    test('a new session starts after 30 minutes and the old one is ended', () async {
      final client = await consented(server, c: clock);
      client.track('home_viewed');
      clock.now = clock.now.add(const Duration(minutes: 10));
      client.track('doctor_viewed');
      clock.now = clock.now.add(const Duration(minutes: 31));
      client.track('home_viewed');
      await client.flush();

      expect(server.sentNames, [
        'session_started',
        'home_viewed',
        'doctor_viewed',
        'session_ended',
        'session_started',
        'home_viewed',
      ]);
      final events = server.sentEvents;
      expect(events[1]['session_id'], events[2]['session_id']);
      expect(events[3]['session_id'], events[0]['session_id']);
      expect(events[3]['properties'], {'duration_seconds': 600});
      expect(events[5]['session_id'], isNot(events[0]['session_id']));
    });

    test('server errors keep events and back off; 4xx rejections are dropped', () async {
      final store = MemoryEventStore();
      server.batchStatus = 503;
      server.batchHeaders = {'retry-after': '120'};
      final client = await consented(server, c: clock, store: store);
      client.track('booking_started');
      await client.flush();
      final queued = await store.size();
      expect(queued, 2);

      // Within the Retry-After window nothing is sent.
      final attempts = server.named('events/batch').length;
      await client.flush();
      expect(server.named('events/batch'), hasLength(attempts));

      clock.now = clock.now.add(const Duration(minutes: 3));
      server.batchStatus = 422;
      await client.flush();
      expect(await store.size(), 0);
    });

    test('a 403 from ingestion (kill switch turned on) stops tracking', () async {
      final client = await consented(server);
      server.batchStatus = 403;
      client.track('booking_started');
      await client.flush();
      expect(client.isEnabled, isFalse);
    });

    test('sends at most 50 events per request', () async {
      final client = await consented(server, c: clock);
      for (var i = 0; i < 120; i++) {
        client.track('item_viewed', {'index': i});
      }
      await client.flush();
      await client.flush();
      final sizes = [
        for (final c in server.named('events/batch')) (c.body['events']! as List).length,
      ];
      expect(sizes.every((s) => s <= 50), isTrue);
      expect(sizes.fold<int>(0, (a, b) => a + b), 121);
    });

    test('never throws, even when storage fails', () async {
      final client = buildClient(server, store: _BrokenStore());
      await client.setConsent({ConsentPurpose.analytics: true});
      expect(() => client.track('booking_started'), returnsNormally);
      await expectLater(client.flush(), completes);
    });
  });

  test('a disabled client ignores every call', () async {
    EngageVexa.initialize(
      SdkConfig(apiKey: 'bad', endpoint: Uri.parse('https://engage.example.com')),
    );
    expect(() => EngageVexa.track('booking_started'), returnsNormally);
    expect(await EngageVexa.identify('usr_1'), isFalse);
    await expectLater(EngageVexa.flush(), completes);
    await expectLater(EngageVexa.setConsent({ConsentPurpose.analytics: true}), completes);
  });
}

class _BrokenStore implements EventStore {
  @override
  String get kind => 'broken';
  @override
  Future<void> add(List<QueuedEvent> events) => throw StateError('disk full');
  @override
  Future<void> clear() => throw StateError('disk full');
  @override
  Future<List<QueuedEvent>> peek(int limit) => throw StateError('disk full');
  @override
  Future<void> remove(Iterable<String> eventIds) => throw StateError('disk full');
  @override
  Future<int> size() => throw StateError('disk full');
}

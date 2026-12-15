import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:engagevexa_flutter/engagevexa_flutter.dart';
import 'package:engagevexa_flutter/src/core/analytics_client.dart';
import 'package:engagevexa_flutter/src/storage/key_value_store.dart';
import 'package:engagevexa_flutter/src/storage/offline_event_store.dart';

final String testKey = 'pk_test_abcdefghij12_${'B' * 40}';

/// A recorded request.
class Call {
  Call(this.path, this.headers, this.body);
  final String path;
  final Map<String, String> headers;
  final Map<String, Object?> body;
}

/// Scriptable EngageVexa API.
class FakeServer {
  final List<Call> calls = [];
  bool trackingEnabled = true;
  bool consentRequired = true;
  int batchStatus = 202;
  int initStatus = 200;
  int consentStatus = 200;
  Map<String, String> batchHeaders = {};
  int identifyStatus = 200;
  Map<String, Object?> identifyBody = {'identified': true, 'analytics_user_id': 'au_1'};
  int registerStatus = 200;
  int pushTokenStatus = 200;
  Map<String, Object?> pushTokenBody = {'stored': true};
  int logoutStatus = 200;
  int propertiesStatus = 200;
  Map<String, Object?> propertiesBody = {
    'updated': true,
    'accepted': <String>[],
    'stripped': <String>[],
  };

  late final http.Client client = MockClient((request) async {
    final path = request.url.path.replaceFirst('/api/v1/', '');
    final body = (jsonDecode(request.body) as Map).cast<String, Object?>();
    calls.add(Call(path, request.headers, body));
    switch (path) {
      case 'sdk/init':
        return http.Response(
          jsonEncode({
            'tracking_enabled': trackingEnabled,
            'server_time': '2026-12-11T10:00:00.000Z',
            'config': {
              'batch_size': 50,
              'flush_interval_seconds': 30,
              'session_timeout_seconds': 1800,
              'max_queue_size': 5000,
              'queue_expiry_days': 7,
              'debug_allowed': true,
            },
            'consent': {
              'analytics_required_before_tracking': consentRequired,
              'policy_version': '2026-12',
            },
          }),
          initStatus,
        );
      case 'events/batch':
        final events = body['events']! as List;
        return http.Response(
          jsonEncode({
            'status': 'accepted',
            'batch_id': body['batch_id'],
            'accepted': events.length,
            'duplicates': 0,
            'rejected': <Object>[],
          }),
          batchStatus,
          headers: batchHeaders,
        );
      case 'users/identify':
        return http.Response(jsonEncode(identifyBody), identifyStatus);
      case 'devices/register':
        return http.Response(
          jsonEncode({'registered': true, 'ignored': <String>[]}),
          registerStatus,
        );
      case 'devices/push-token':
        return http.Response(jsonEncode(pushTokenBody), pushTokenStatus);
      case 'devices/logout':
        return http.Response(jsonEncode({'detached': true}), logoutStatus);
      case 'users/properties':
        return http.Response(jsonEncode(propertiesBody), propertiesStatus);
      case 'consent/update':
        return http.Response(jsonEncode({'recorded': true}), consentStatus);
    }
    return http.Response('{}', 404);
  });

  List<Call> named(String path) => calls.where((c) => c.path == path).toList();

  /// Every event sent in batches, in order.
  List<Map<String, Object?>> get sentEvents => [
    for (final c in named('events/batch'))
      for (final e in c.body['events']! as List) (e as Map).cast<String, Object?>(),
  ];

  List<String> get sentNames => [for (final e in sentEvents) e['event_name']! as String];
}

/// Clock the test moves forward.
class FakeClock {
  DateTime now = DateTime.utc(2026, 12, 11, 10);
  DateTime call() => now;
}

/// Builds a client with fakes and no timers.
AnalyticsClient buildClient(
  FakeServer server, {
  KeyValueStore? kv,
  EventStore? store,
  FakeClock? clock,
  List<String>? logs,
  String? appVersion,
}) {
  final keyValues = kv ?? MemoryKeyValueStore();
  final events = store ?? MemoryEventStore();
  final c = clock ?? FakeClock();
  return AnalyticsClient(
    SdkConfig(
      apiKey: testKey,
      endpoint: Uri.parse('https://engage.example.com'),
      appVersion: appVersion,
    ),
    deps: SdkDependencies(
      httpClient: server.client,
      keyValueStore: () async => keyValues,
      openEventStore: (_, max, expiry) async => events,
      clock: c.call,
      attachLifecycle: false,
      startTimers: false,
    ),
    log: logs?.add,
  );
}

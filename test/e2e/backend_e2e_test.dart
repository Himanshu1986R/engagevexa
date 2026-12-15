// Opt-in end-to-end check against a running EngageVexa backend:
//   EV_E2E_KEY=pk_test_... EV_E2E_ENDPOINT=http://localhost:8080 flutter test test/e2e
// Use a development-environment key: development accepts new event names.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:engagevexa_flutter/engagevexa_flutter.dart';
import 'package:engagevexa_flutter/src/core/analytics_client.dart';
import 'package:engagevexa_flutter/src/storage/key_value_store.dart';
import 'package:engagevexa_flutter/src/storage/offline_event_store.dart';

void main() {
  final key = Platform.environment['EV_E2E_KEY'];
  final endpoint = Platform.environment['EV_E2E_ENDPOINT'] ?? 'http://localhost:8080';

  test('tracks, identifies and sends consent to a real backend', () async {
    final kv = MemoryKeyValueStore();
    final store = MemoryEventStore();
    final logs = <String>[];
    final client = AnalyticsClient(
      SdkConfig(apiKey: key!, endpoint: Uri.parse(endpoint), appVersion: 'e2e'),
      deps: SdkDependencies(
        httpClient: http.Client(),
        keyValueStore: () async => kv,
        openEventStore: (_, _, _) async => store,
        attachLifecycle: false,
        startTimers: false,
      ),
      log: logs.add,
    );
    await client.setConsent({ConsentPurpose.analytics: true});
    client.screen('/home');
    client.track('booking_started', {'department': 'cardiology'});
    await client.identify('usr_e2e_001');
    client.track('doctor_viewed', {'speciality': 'cardiology'});
    await client.flush();

    expect(client.isEnabled, isTrue, reason: logs.join('\n'));
    expect(await store.size(), 0, reason: logs.join('\n'));
    // Printed so the caller can look the events up in the database.
    // ignore: avoid_print
    print('E2E anonymous_id=${client.anonymousId}');
  }, skip: key == null ? 'set EV_E2E_KEY to run against a backend' : false);
}

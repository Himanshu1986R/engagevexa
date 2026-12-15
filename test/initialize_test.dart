import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:engagevexa_flutter/engagevexa_flutter.dart';
import 'package:engagevexa_flutter/src/core/sdk_initializer.dart';

final String _key = 'pk_test_abcdefghij12_${'B' * 40}';

void main() {
  late List<String> logs;
  late SdkInitializer initializer;

  setUp(() {
    logs = [];
    initializer = SdkInitializer(log: logs.add);
  });

  test('enables the SDK for a valid config and stays quiet without debug', () {
    EngageVexa.initialize(
      SdkConfig(apiKey: _key, endpoint: Uri.parse('https://engage.example.com')),
      initializer: initializer,
    );

    expect(EngageVexa.isEnabled, isTrue);
    expect(logs, isEmpty);
  });

  test('logs initialisation only in debug mode', () {
    EngageVexa.initialize(
      SdkConfig(apiKey: _key, endpoint: Uri.parse('https://engage.example.com'), debug: true),
      initializer: initializer,
    );

    expect(logs.single, contains('initialised'));
  });

  test('never throws and disables the SDK for an invalid config', () {
    expect(
      () => EngageVexa.initialize(
        SdkConfig(apiKey: 'sk_live_x', endpoint: Uri.parse('https://engage.example.com')),
        initializer: initializer,
      ),
      returnsNormally,
    );

    expect(EngageVexa.isEnabled, isFalse);
    expect(logs.single, startsWith('[EngageVexa] SDK disabled'));
  });

  test('keeps sdkVersion in step with pubspec.yaml', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final version = RegExp(r'^version:\s*(\S+)', multiLine: true).firstMatch(pubspec)?.group(1);

    expect(EngageVexa.version, version);
  });
}

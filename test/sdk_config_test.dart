import 'package:flutter_test/flutter_test.dart';
import 'package:engagevexa_flutter/engagevexa_flutter.dart';

final String _key = 'pk_live_abcdefghij12_${'A' * 40}';

SdkConfig _config({String? apiKey, String endpoint = 'https://engage.example.com'}) =>
    SdkConfig(apiKey: apiKey ?? _key, endpoint: Uri.parse(endpoint));

void main() {
  test('accepts an ingestion key and an https endpoint', () {
    expect(_config().validate(), isNull);
    expect(_config(apiKey: _key.replaceFirst('pk_live', 'pk_test')).validate(), isNull);
  });

  test('allows plain http only for local development hosts', () {
    expect(_config(endpoint: 'http://localhost:8080').validate(), isNull);
    expect(_config(endpoint: 'http://10.0.2.2:8080').validate(), isNull);
    expect(_config(endpoint: 'http://engage.example.com').validate(), contains('HTTPS'));
  });

  test('refuses server keys with an explicit message', () {
    expect(_config(apiKey: 'sk_live_abcdefghij12_${'A' * 40}').validate(), contains('server key'));
  });

  test('rejects malformed keys and endpoints', () {
    expect(_config(apiKey: 'pk_live_short').validate(), isNotNull);
    expect(_config(apiKey: '').validate(), isNotNull);
    expect(_config(endpoint: '/collect').validate(), isNotNull);
    expect(_config(endpoint: 'ftp://engage.example.com').validate(), isNotNull);
  });
}

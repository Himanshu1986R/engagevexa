/// Allowlisted device metadata only: no advertising ids, contacts, location or device names.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../core/analytics_client.dart' show sdkVersion;

/// Builds the batch `context` fields describing the app and platform.
final class DeviceManager {
  /// Creates the manager. [appVersion] comes from the host app's config.
  DeviceManager({this.appVersion});

  /// Host app version, e.g. `2.5.0`.
  final String? appVersion;

  /// The only device fields ever sent.
  static const Set<String> allowlist = {
    'platform',
    'app_version',
    'sdk_version',
    'locale',
    'timezone',
  };

  /// `android`, `ios` or `web` (other platforms report their name).
  String get platform => kIsWeb ? 'web' : defaultTargetPlatform.name.toLowerCase();

  /// Allowlisted context fields.
  Map<String, String> context() {
    String? locale;
    try {
      locale = WidgetsBinding.instance.platformDispatcher.locale.toLanguageTag();
    } catch (_) {}
    final fields = <String, String?>{
      'platform': platform,
      'app_version': appVersion,
      'sdk_version': 'flutter/$sdkVersion',
      'locale': locale,
      'timezone': DateTime.now().timeZoneName,
    };
    return {
      for (final e in fields.entries)
        if (e.value != null && allowlist.contains(e.key)) e.key: e.value!,
    };
  }
}

/// Safe initialisation: never throws into the host app.
library;

import 'package:flutter/foundation.dart';

import 'analytics_client.dart';
import 'sdk_config.dart';

/// Signature of the SDK's log output, replaceable in tests.
typedef SdkLogSink = void Function(String message);

/// Builds an [AnalyticsClient] from a config without ever throwing.
final class SdkInitializer {
  /// Creates an initialiser that logs to [log] (defaults to `debugPrint`).
  SdkInitializer({SdkLogSink? log, this.dependencies = const SdkDependencies()})
    : _log = log ?? debugPrint;

  final SdkLogSink _log;

  /// Collaborators passed to the client (tests replace HTTP and storage).
  final SdkDependencies dependencies;

  /// Validates [config]. Invalid configuration, or any unexpected error,
  /// yields a disabled client and one warning instead of an exception.
  AnalyticsClient initialize(SdkConfig config) {
    try {
      final error = config.validate();
      if (error != null) {
        _log('[EngageVexa] SDK disabled: $error');
        return AnalyticsClient(null);
      }
      final verbose = config.debug && !kReleaseMode;
      if (verbose) {
        _log('[EngageVexa] initialised (${config.endpoint.origin}, v$sdkVersion)');
      }
      // Debug detail only when asked for; refusals and dropped events are always reported.
      return AnalyticsClient(
        config,
        deps: dependencies,
        log: (m) {
          if (verbose || !_isDebugDetail(m)) _log(m);
        },
      );
    } catch (error) {
      _log('[EngageVexa] SDK disabled after an internal error: ${error.runtimeType}');
      return AnalyticsClient(null);
    }
  }

  static bool _isDebugDetail(String message) =>
      !message.contains('SDK disabled') &&
      !message.contains('dropped') &&
      !message.contains('identify()');
}

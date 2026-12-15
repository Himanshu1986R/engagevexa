/// SDK configuration and its validation.
library;

/// Options for [EngageVexa.initialize]. Only an ingestion (public) key is
/// accepted: server keys must never be shipped inside an app.
final class SdkConfig {
  /// Creates a configuration. Call [validate] (done by `initialize`) before use.
  const SdkConfig({
    required this.apiKey,
    required this.endpoint,
    this.debug = false,
    this.appVersion,
  });

  /// Application ingestion key, e.g. `pk_live_...`.
  final String apiKey;

  /// EngageVexa API origin, e.g. `https://engage.example.com`.
  final Uri endpoint;

  /// Logs SDK activity. Ignored in release builds (see `SdkInitializer`).
  final bool debug;

  /// Your app's version, e.g. `2.5.0`, sent with each batch so you can compare releases.
  final String? appVersion;

  static final RegExp _ingestionKey = RegExp(r'^pk_(live|test)_[a-z0-9]{12}_[A-Za-z0-9]{40}$');
  static final RegExp _serverKey = RegExp(r'^sk_(live|test)_');
  static const Set<String> _localHosts = {'localhost', '127.0.0.1', '::1', '10.0.2.2'};

  /// Returns null when the configuration is usable, otherwise the reason it is not.
  String? validate() {
    if (_serverKey.hasMatch(apiKey)) {
      return 'A server key (sk_...) must never be used in an app. Use the '
          'application ingestion key (pk_...) and rotate the exposed server key.';
    }
    if (!_ingestionKey.hasMatch(apiKey)) {
      return 'apiKey must be an application ingestion key (pk_live_... or pk_test_...).';
    }
    if (!endpoint.isAbsolute || endpoint.host.isEmpty) {
      return 'endpoint must be an absolute HTTPS URL of your EngageVexa API.';
    }
    final local = _localHosts.contains(endpoint.host);
    if (endpoint.scheme != 'https' && !(endpoint.scheme == 'http' && local)) {
      return 'endpoint must use HTTPS (plain HTTP is allowed only for local development hosts).';
    }
    return null;
  }
}

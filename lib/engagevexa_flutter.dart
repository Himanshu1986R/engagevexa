/// EngageVexa Flutter SDK. The entry point is [EngageVexa].
///
/// ```dart
/// void main() {
///   WidgetsFlutterBinding.ensureInitialized();
///   EngageVexa.initialize(SdkConfig(
///     apiKey: 'pk_live_...',
///     endpoint: Uri.parse('https://<your-engagevexa-host>'),
///   ));
///   runApp(const MyApp());
/// }
///
/// EngageVexa.track('checkout_started', {'plan': 'pro'});
/// ```
library;

import 'src/core/analytics_client.dart';
import 'src/core/sdk_config.dart';
import 'src/core/sdk_initializer.dart';
import 'src/navigation/analytics_observer.dart';

export 'src/core/analytics_client.dart' show ConsentPurpose, SdkDependencies, sdkVersion;
export 'src/core/sdk_config.dart' show SdkConfig;
export 'src/navigation/analytics_observer.dart' show EngageVexaNavigatorObserver;

/// Entry point of the SDK. Every method is safe to call before [initialize]
/// finishes (events are kept in order) and never throws into your app.
abstract final class EngageVexa {
  static AnalyticsClient _client = AnalyticsClient(null);

  /// Initialises the SDK. Never throws: an invalid [config] disables the SDK
  /// and logs one warning, so a misconfiguration cannot crash the host app.
  static void initialize(SdkConfig config, {SdkInitializer? initializer}) {
    _client.dispose();
    _client = (initializer ?? SdkInitializer()).initialize(config);
  }

  /// Whether the SDK is running (valid configuration, key accepted, kill switch off).
  static bool get isEnabled => _client.isEnabled;

  /// The SDK version.
  static String get version => sdkVersion;

  /// The running client (advanced use and tests).
  static AnalyticsClient get client => _client;

  /// Records a custom event. Use approved event names (lowercase, `_`), and never
  /// put names, phone numbers, emails, record numbers or other personal data in [properties].
  static void track(String name, [Map<String, Object?>? properties]) =>
      _client.track(name, properties);

  /// Records a `screen_viewed` event for [screenName].
  static void screen(String screenName, [Map<String, Object?>? properties]) =>
      _client.screen(screenName, properties);

  /// Links this device to your own opaque user id after login. Returns false (and
  /// records nothing) when the id looks like an email, phone number or other personal
  /// data. In production, pass the short-lived [identityToken] your backend signs.
  static Future<bool> identify(String userId, {String? identityToken}) =>
      _client.identify(userId, identityToken: identityToken);

  /// Call on logout: forgets the user and starts a new anonymous id.
  static Future<void> reset() => _client.reset();

  /// Passes the FCM registration token so EngageVexa can deliver notifications.
  static Future<void> setPushToken(String token) => _client.setPushToken(token);

  /// Sets approved profile properties on the identified user; `null` removes one.
  static Future<bool> setUserProperties(Map<String, Object?> properties) =>
      _client.setUserProperties(properties);

  /// Records the user's consent choices, e.g. `{ConsentPurpose.analytics: true}`.
  /// With the strict default, no analytics event is stored until analytics is granted.
  static Future<void> setConsent(Map<ConsentPurpose, bool> choices) => _client.setConsent(choices);

  /// Sends queued events now (they are also sent every 30 s and when the app goes to the background).
  static Future<void> flush() => _client.flush();

  /// Add to `MaterialApp(navigatorObservers: [...])` to record a `screen_viewed`
  /// event for every named route. Route arguments are never read.
  static EngageVexaNavigatorObserver navigatorObserver() =>
      EngageVexaNavigatorObserver((name) => _client.screen(name));
}

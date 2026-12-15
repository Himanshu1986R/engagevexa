import 'package:material_ui/material_ui.dart';
import 'package:engagevexa_flutter/engagevexa_flutter.dart';

/// Ingestion key and endpoint come from --dart-define so no key is committed:
/// flutter run --dart-define=EV_API_KEY=pk_test_... --dart-define=EV_ENDPOINT=http://10.0.2.2:8080
const String apiKey = String.fromEnvironment('EV_API_KEY');
const String endpoint = String.fromEnvironment('EV_ENDPOINT', defaultValue: 'http://localhost');

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  EngageVexa.initialize(
    SdkConfig(apiKey: apiKey, endpoint: Uri.parse(endpoint), appVersion: '1.0.0', debug: true),
  );
  runApp(const ExampleApp());
}

/// Demonstrates consent, screen tracking, custom events, identify, user properties and logout.
class ExampleApp extends StatelessWidget {
  /// Creates the example app.
  const ExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'EngageVexa example',
      theme: ThemeData(colorScheme: ColorScheme.fromSeed(seedColor: Colors.teal)),
      navigatorObservers: [EngageVexa.navigatorObserver()],
      initialRoute: '/home',
      routes: {'/home': (_) => const HomeScreen(), '/products': (_) => const ProductsScreen()},
    );
  }
}

/// Home screen with the demo buttons.
class HomeScreen extends StatelessWidget {
  /// Creates the screen.
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('EngageVexa example')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('SDK version ${EngageVexa.version}'),
          Text(
            EngageVexa.isEnabled
                ? 'SDK enabled'
                : 'SDK disabled: pass EV_API_KEY and EV_ENDPOINT with --dart-define',
            key: const Key('sdk-status'),
          ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: () => EngageVexa.setConsent({ConsentPurpose.analytics: true}),
            child: const Text('Allow analytics'),
          ),
          OutlinedButton(
            onPressed: () => EngageVexa.setConsent({ConsentPurpose.analytics: false}),
            child: const Text('Decline analytics'),
          ),
          const Divider(),
          ElevatedButton(
            onPressed: () => EngageVexa.track('checkout_started', {'plan': 'pro'}),
            child: const Text('Track checkout_started'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(context).pushNamed('/products'),
            child: const Text('Open products screen'),
          ),
          ElevatedButton(
            onPressed: () => EngageVexa.identify('usr_demo_001'),
            child: const Text('Log in as usr_demo_001'),
          ),
          ElevatedButton(
            // Only properties approved in the schema registry are kept.
            onPressed: () => EngageVexa.setUserProperties({'customer_type': 'returning'}),
            child: const Text('Set profile property'),
          ),
          ElevatedButton(onPressed: EngageVexa.reset, child: const Text('Log out')),
          ElevatedButton(onPressed: EngageVexa.flush, child: const Text('Send now')),
        ],
      ),
    );
  }
}

/// A second named route, to show automatic screen tracking.
class ProductsScreen extends StatelessWidget {
  /// Creates the screen.
  const ProductsScreen({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Products')),
    body: const Center(child: Text('Products')),
  );
}

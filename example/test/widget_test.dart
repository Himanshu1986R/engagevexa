import 'package:flutter_test/flutter_test.dart';
import 'package:engagevexa_flutter_example/main.dart';
import 'package:engagevexa_flutter/engagevexa_flutter.dart';

void main() {
  testWidgets('shows the SDK version and a disabled state without a key', (tester) async {
    EngageVexa.initialize(SdkConfig(apiKey: '', endpoint: Uri.parse('http://localhost')));
    await tester.pumpWidget(const ExampleApp());

    expect(find.text('SDK version ${EngageVexa.version}'), findsOneWidget);
    expect(find.textContaining('SDK disabled'), findsOneWidget);
  });
}

# engagevexa_flutter

The Flutter SDK for [EngageVexa](https://github.com/Himanshu1986R/engagevexa), a self-hosted
product analytics and engagement platform. It tracks events, screens and sessions on Android,
iOS and web, keeps them in an offline queue, and sends them in batches to your EngageVexa
server.

It is built to be privacy-first: nothing is stored until the user allows analytics (when your
application requires consent), user ids that look like personal data are refused, and only an
allowlisted set of device fields is sent.

## Requirements

- Flutter 3.32 or later (Dart 3.8 or later).
- An EngageVexa server you run, and an **ingestion key** (`pk_test_...` or `pk_live_...`) for an
  application registered in its console. The SDK does nothing without one.

## Install

```sh
flutter pub add engagevexa_flutter
```

## Set up

Initialise before `runApp`, and add the navigator observer for automatic screen tracking.
Keep the key out of your source code, for example with `--dart-define`:

```dart
import 'package:engagevexa_flutter/engagevexa_flutter.dart';
import 'package:flutter/material.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  EngageVexa.initialize(SdkConfig(
    apiKey: const String.fromEnvironment('EV_API_KEY'),
    endpoint: Uri.parse(const String.fromEnvironment('EV_ENDPOINT')),
    appVersion: '1.0.0',
  ));
  runApp(MaterialApp(
    navigatorObservers: [EngageVexa.navigatorObserver()], // named routes only
    home: const Placeholder(),
  ));
}
```

```sh
flutter run --dart-define=EV_API_KEY=pk_test_... --dart-define=EV_ENDPOINT=https://engage.example.com
```

The endpoint must use HTTPS. Plain HTTP is accepted only for local development hosts
(`localhost`, `127.0.0.1` and `10.0.2.2`, the Android emulator's address for your computer).
Never put a server key (`sk_...`) in an app: the SDK refuses it.

## Consent

When your application requires consent, nothing is stored until the user allows analytics.
Call this from your consent screen:

```dart
EngageVexa.setConsent({ConsentPurpose.analytics: true}); // false opts out and deletes the queue
```

## Track

```dart
EngageVexa.track('checkout_started', {'plan': 'pro'});
EngageVexa.screen('/products');                 // if you do not use named routes
await EngageVexa.identify('usr_8f2c');          // your opaque user id, after login
await EngageVexa.setUserProperties({'customer_type': 'returning'});
await EngageVexa.setPushToken(fcmToken);        // from firebase_messaging
await EngageVexa.reset();                       // on logout
await EngageVexa.flush();                       // send queued events now
```

- Event and property names are lowercase with `_`. Values are strings (up to 256
  characters), numbers, booleans or short lists.
- **Never send names, phone numbers, emails or other personal data.** `identify()` refuses
  ids that look like personal data, and the server drops properties that are not approved.
- In production, `identify()` takes an `identityToken`: a short-lived RS256 JWT that your
  backend signs (`sub` is the user id, `aud` the project id, at most 5 minutes, unique `jti`).
- `setUserProperties()` works after `identify()`; `null` removes a property.

## What happens automatically

- A UUIDv7 id and UTC timestamp on every event.
- `session_started` and `session_ended` (a session ends after 30 minutes of inactivity).
- `screen_ended` with `duration_seconds` when the user leaves a screen. Time in the
  background is not counted.
- Batches of up to 50 events, sent every 30 seconds and when the app goes to the background.
- An offline queue (SQLite on mobile, browser storage on web) of up to 5,000 events for 7 days.
- Retry with backoff, and an application kill switch set from the server.
- A random install id that survives logout, registered with the server so push tokens can be
  matched to the install.

Every call is safe before initialisation finishes and never throws into your app. Set
`debug: true` in `SdkConfig` to log what the SDK does in debug builds.

## Example

See [`example/`](example/lib/main.dart) for a runnable app.

# engagevexa_flutter_example

A small app that shows the EngageVexa Flutter SDK: consent, automatic screen tracking,
a custom event, identify, a user property, logout and a manual flush.

Pass your ingestion key and server with `--dart-define` so no key is written into the code:

```sh
flutter run \
  --dart-define=EV_API_KEY=pk_test_... \
  --dart-define=EV_ENDPOINT=https://engage.example.com
```

Without a key the app still starts and shows "SDK disabled".

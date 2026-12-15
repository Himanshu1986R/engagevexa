/// App lifecycle hooks: flush when going to the background, resume sessions on return.
library;

import 'package:flutter/widgets.dart';

/// Forwards foreground/background changes to the SDK.
final class LifecycleObserver with WidgetsBindingObserver {
  /// Creates the observer.
  LifecycleObserver({required this.onBackground, required this.onForeground});

  /// Called when the app is paused, hidden or detached.
  final void Function() onBackground;

  /// Called when the app is resumed.
  final void Function() onForeground;

  /// Starts listening.
  void attach() {
    try {
      WidgetsBinding.instance.addObserver(this);
    } catch (_) {}
  }

  /// Stops listening.
  void detach() {
    try {
      WidgetsBinding.instance.removeObserver(this);
    } catch (_) {}
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        onForeground();
      case AppLifecycleState.paused || AppLifecycleState.hidden || AppLifecycleState.detached:
        onBackground();
      case AppLifecycleState.inactive:
        break;
    }
  }
}

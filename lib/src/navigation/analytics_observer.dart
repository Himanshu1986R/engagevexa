/// NavigatorObserver for automatic screen tracking of named routes.
library;

import 'package:flutter/widgets.dart';

/// Calls [onScreen] with the route name whenever a named route becomes visible.
/// Unnamed routes (dialogs, bottom sheets) are ignored, and route arguments are
/// never read, so ids or personal details in arguments cannot leak.
final class EngageVexaNavigatorObserver extends NavigatorObserver {
  /// Creates the observer.
  EngageVexaNavigatorObserver(this.onScreen);

  /// Receives the visible route's name.
  final void Function(String screenName) onScreen;

  void _report(Route<dynamic>? route) {
    final name = route?.settings.name;
    if (route is PageRoute && name != null && name.isNotEmpty) onScreen(name);
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => _report(route);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) => _report(newRoute);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => _report(previousRoute);
}

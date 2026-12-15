/// Measures how long each screen is in the foreground (time on screen).
library;

/// Time spent on one screen since it was last reported.
typedef ScreenTime = ({String screenName, Duration duration});

/// Tracks the visible screen and its foreground time. Pure and clock-free: the
/// caller passes the time, so it is deterministic in tests.
///
/// A screen's time is reported when the user opens another screen, when the app
/// goes to the background (the part so far; counting resumes on return) and on
/// logout. Background time is never counted.
final class ScreenTimer {
  String? _screen;
  DateTime? _runningSince;
  bool _foreground = true;

  /// The screen currently shown, if any.
  String? get currentScreen => _screen;

  /// [screenName] became visible at [at]; returns the time of the screen it replaces.
  ScreenTime? enter(String screenName, DateTime at) {
    final previous = _close(at);
    _screen = screenName;
    _runningSince = _foreground ? at : null;
    return previous;
  }

  /// The app went to the background at [at]; returns the screen's time so far.
  ScreenTime? pause(DateTime at) {
    _foreground = false;
    final screen = _screen;
    final time = _close(at);
    _screen = screen; // still the visible screen when the app returns
    return time;
  }

  /// The app came back to the foreground at [at]; the current screen counts again.
  void resume(DateTime at) {
    _foreground = true;
    if (_screen != null) _runningSince = at;
  }

  /// Logout or shutdown at [at]: returns the current screen's time and forgets it.
  ScreenTime? stop(DateTime at) => _close(at);

  ScreenTime? _close(DateTime at) {
    final screen = _screen;
    final since = _runningSince;
    final total = since != null && at.isAfter(since) ? at.difference(since) : Duration.zero;
    _screen = null;
    _runningSince = null;
    if (screen == null || total <= Duration.zero) return null;
    return (screenName: screen, duration: total);
  }
}

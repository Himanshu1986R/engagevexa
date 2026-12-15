/// Exponential backoff with full jitter; honours Retry-After.
library;

import 'dart:math';

/// Decides when the next attempt may happen after failures.
final class RetryManager {
  /// Creates a retry manager.
  RetryManager({
    Random? random,
    this.base = const Duration(seconds: 1),
    this.max = const Duration(minutes: 5),
  }) : _random = random ?? Random();

  /// First backoff step.
  final Duration base;

  /// Longest wait.
  final Duration max;

  final Random _random;
  int _failures = 0;

  /// Consecutive failures so far.
  int get failures => _failures;

  /// Records a failure and returns how long to wait. Full jitter: a random wait
  /// between 0 and min(max, base * 2^failures), but never less than Retry-After.
  Duration onFailure({Duration? retryAfter}) {
    _failures++;
    final capMs = min(max.inMilliseconds, base.inMilliseconds * pow(2, min(_failures, 20)).toInt());
    final jitter = Duration(milliseconds: _random.nextInt(capMs + 1));
    if (retryAfter != null && retryAfter > jitter) return retryAfter > max ? max : retryAfter;
    return jitter;
  }

  /// Resets after a success.
  void onSuccess() => _failures = 0;
}

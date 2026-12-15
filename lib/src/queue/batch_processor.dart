/// Batching and sending of queued events to `/api/v1/events/batch`.
library;

import '../events/event_model.dart';
import '../network/api_client.dart';
import '../network/retry_manager.dart';
import '../storage/offline_event_store.dart';

/// Outcome of one [BatchProcessor.flush].
enum FlushOutcome {
  /// Nothing was waiting, or everything waiting was sent or dropped.
  done,

  /// A temporary failure; events stay queued until the backoff ends.
  retryLater,

  /// The server says tracking is switched off for this application (kill switch).
  killed,
}

/// Wraps a queued event with the identity it was recorded under, so a batch
/// never mixes users after `identify()` or `reset()`.
Map<String, Object?> queuedPayload(TrackedEvent event, String anonymousId, String? userId) => {
  'event': event.toJson(),
  'anonymous_id': anonymousId,
  'user_id': ?userId,
};

/// Sends queued events in batches, oldest first, with backoff on failure.
final class BatchProcessor {
  /// Creates a processor.
  BatchProcessor({
    required this.store,
    required this.api,
    required this.retry,
    required this.context,
    required this.now,
    this.batchSize = 50,
    this.maxBatchesPerFlush = 10,
    void Function(String message)? log,
  }) : _log = log ?? ((_) {});

  /// The offline queue.
  final EventStore store;

  /// HTTP client.
  final ApiClient api;

  /// Backoff policy.
  final RetryManager retry;

  /// Allowlisted device context for each batch (identity fields are added per batch).
  final Map<String, String> Function() context;

  /// Clock.
  final DateTime Function() now;

  /// Events per request (server maximum 50).
  int batchSize;

  /// Requests per flush, so a large backlog does not monopolise the network.
  final int maxBatchesPerFlush;

  final void Function(String message) _log;
  DateTime? _retryAt;
  bool _sending = false;

  /// When the next attempt is allowed after a failure, if backing off.
  DateTime? get retryAt => _retryAt;

  /// Sends what is queued. Never throws; concurrent calls are ignored.
  Future<FlushOutcome> flush() async {
    if (_sending) return FlushOutcome.done;
    final wait = _retryAt;
    if (wait != null && now().isBefore(wait)) return FlushOutcome.retryLater;
    _sending = true;
    try {
      for (var i = 0; i < maxBatchesPerFlush; i++) {
        final items = await store.peek(batchSize.clamp(1, 50));
        if (items.isEmpty) return FlushOutcome.done;
        final batch = _sameIdentity(items);
        final first = batch.first.payload;
        final response = await api.post('events/batch', {
          'batch_id': uuidv7(),
          'sent_at': isoUtc(now()),
          'context': {
            ...context(),
            'anonymous_id': first['anonymous_id'],
            if (first['user_id'] != null) 'user_id': first['user_id'],
          },
          'events': [for (final q in batch) q.payload['event']],
        });
        switch (response.result) {
          case SendResult.ok:
            retry.onSuccess();
            _retryAt = null;
            await store.remove(batch.map((q) => q.eventId));
            _logRejections(response.json);
          case SendResult.retry:
            final delay = retry.onFailure(retryAfter: response.retryAfter);
            _retryAt = now().add(delay);
            _log(
              'send failed (${response.statusCode ?? 'network'}); retrying in ${delay.inSeconds} s',
            );
            return FlushOutcome.retryLater;
          case SendResult.drop:
            if (response.statusCode == 403) return FlushOutcome.killed;
            retry.onSuccess();
            _retryAt = null;
            await store.remove(batch.map((q) => q.eventId));
            _log('dropped ${batch.length} events rejected by the server (${response.statusCode})');
        }
      }
      return FlushOutcome.done;
    } catch (error) {
      _log('flush failed: ${error.runtimeType}');
      return FlushOutcome.retryLater;
    } finally {
      _sending = false;
    }
  }

  /// The leading run of events recorded under the same identity.
  List<QueuedEvent> _sameIdentity(List<QueuedEvent> items) {
    final a = items.first.payload['anonymous_id'];
    final u = items.first.payload['user_id'];
    final run = <QueuedEvent>[];
    for (final q in items) {
      if (q.payload['anonymous_id'] != a || q.payload['user_id'] != u) break;
      run.add(q);
    }
    return run;
  }

  void _logRejections(Object? json) {
    if (json is! Map) return;
    final rejected = json['rejected'];
    if (rejected is List && rejected.isNotEmpty) {
      final codes = {
        for (final r in rejected)
          if (r is Map && r['code'] is String) r['code'] as String,
      };
      _log('server rejected ${rejected.length} events: ${codes.join(', ')}');
    }
  }
}

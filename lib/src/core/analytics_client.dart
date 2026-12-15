/// The running SDK: init, consent gating, sessions, queueing and flushing.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/http.dart' as http;

import '../device/device_manager.dart';
import '../events/event_model.dart';
import '../events/event_validator.dart';
import '../identity/identity_manager.dart';
import '../navigation/screen_timer.dart';
import '../network/api_client.dart';
import '../network/retry_manager.dart';
import '../privacy/consent_manager.dart';
import '../queue/batch_processor.dart';
import '../session/lifecycle_observer.dart';
import '../session/session_manager.dart';
import '../storage/key_value_store.dart';
import '../storage/offline_event_store.dart';
import 'sdk_config.dart';

export '../privacy/consent_manager.dart' show ConsentPurpose;

/// SDK version, kept in step with pubspec.yaml (a test checks this).
const String sdkVersion = '0.1.0';

/// Replaceable collaborators, for tests and special hosts.
final class SdkDependencies {
  /// Creates dependencies; anything left null uses the platform default.
  const SdkDependencies({
    this.httpClient,
    this.keyValueStore,
    this.openEventStore,
    this.clock,
    this.random,
    this.attachLifecycle = true,
    this.startTimers = true,
  });

  /// HTTP client.
  final http.Client? httpClient;

  /// Persistent key-value store (defaults to SharedPreferences).
  final Future<KeyValueStore> Function()? keyValueStore;

  /// Offline queue factory (defaults to SQLite, or browser storage on web).
  final Future<EventStore> Function(KeyValueStore kv, int maxSize, Duration expiry)? openEventStore;

  /// Clock.
  final DateTime Function()? clock;

  /// Randomness for backoff jitter.
  final Random? random;

  /// Whether to listen for app lifecycle changes.
  final bool attachLifecycle;

  /// Whether to start the periodic flush and init retry timers.
  final bool startTimers;
}

enum _Status { starting, on, off }

/// The running SDK. Every public method is safe to call at any time and never throws.
final class AnalyticsClient {
  /// Creates a client; a null [config] means the SDK is disabled.
  AnalyticsClient(
    this.config, {
    SdkDependencies deps = const SdkDependencies(),
    void Function(String)? log,
  }) : _deps = deps,
       _log = log ?? ((_) {}),
       _now = deps.clock ?? DateTime.now {
    final cfg = config;
    if (cfg == null) {
      _status = _Status.off;
      _ready = Future.value();
      return;
    }
    _api = ApiClient(cfg.endpoint, cfg.apiKey, client: deps.httpClient);
    _ready = _open(cfg).catchError((Object e) {
      _status = _Status.off;
      _log('SDK disabled after an internal error: ${e.runtimeType}');
    });
  }

  /// The validated configuration, or null when initialisation failed.
  final SdkConfig? config;

  final SdkDependencies _deps;
  final void Function(String) _log;
  final DateTime Function() _now;

  _Status _status = _Status.starting;
  late final Future<void> _ready;
  Future<void> _chain = Future.value();

  late final ApiClient _api;
  late KeyValueStore _kv;
  late IdentityManager _identity;
  late ConsentManager _consent;
  late SessionManager _sessions;
  late EventStore _store;
  late BatchProcessor _batches;
  late DeviceManager _device;
  final RetryManager _initRetry = RetryManager(base: const Duration(seconds: 2));
  bool _initialised = false;
  int _unflushed = 0;
  Timer? _flushTimer;
  Timer? _initTimer;
  LifecycleObserver? _lifecycle;
  final ScreenTimer _screenTimer = ScreenTimer();

  /// False when initialisation received an invalid configuration, the key was
  /// refused, or the application's kill switch is on; every call is then a no-op.
  bool get isEnabled => _status != _Status.off;

  /// Completes once local storage is open (events tracked earlier are kept in order).
  Future<void> get ready => _ready;

  /// The installation's anonymous id, once [ready].
  String? get anonymousId => _opened ? _identity.anonymousId : null;
  bool _opened = false;

  Future<void> _open(SdkConfig cfg) async {
    _kv = await (_deps.keyValueStore ?? SharedPrefsKeyValueStore.open)();
    _identity = IdentityManager(_kv);
    _consent = ConsentManager(_kv);
    _sessions = SessionManager(_kv);
    _device = DeviceManager(appVersion: cfg.appVersion);
    final cached = _cachedInit();
    _applyConfig(cached);
    if (cached?['tracking_enabled'] == false) _status = _Status.off;
    final settings = _settings(cached);
    _store = await (_deps.openEventStore ?? _defaultStore)(
      _kv,
      settings.maxQueue,
      Duration(days: settings.expiryDays),
    );
    _batches = BatchProcessor(
      store: _store,
      api: _api,
      retry: RetryManager(random: _deps.random),
      context: () => {..._device.context(), 'device_id': _identity.deviceId},
      now: _now,
      batchSize: settings.batchSize,
      log: _debug,
    );
    _opened = true;
    if (_status == _Status.starting) _status = _Status.on;
    _debug('storage ready (queue: ${_store.kind}, ${await _store.size()} events waiting)');
    if (_deps.attachLifecycle) {
      _lifecycle = LifecycleObserver(onBackground: onAppBackground, onForeground: onAppForeground)
        ..attach();
    }
    unawaited(flush());
  }

  static Future<EventStore> _defaultStore(KeyValueStore kv, int maxSize, Duration expiry) =>
      openPlatformEventStore(kv, maxSize: maxSize, expiry: expiry);

  Map<String, Object?>? _cachedInit() {
    try {
      final raw = _kv.get('init');
      return raw == null ? null : (jsonDecode(raw) as Map).cast<String, Object?>();
    } catch (_) {
      return null;
    }
  }

  ({int batchSize, int flushSeconds, int sessionSeconds, int maxQueue, int expiryDays}) _settings(
    Map<String, Object?>? init,
  ) {
    final c = init?['config'];
    int read(String key, int fallback, int lo, int hi) {
      final v = c is Map ? c[key] : null;
      return v is int ? v.clamp(lo, hi) : fallback;
    }

    return (
      batchSize: read('batch_size', 50, 1, 50),
      flushSeconds: read('flush_interval_seconds', 30, 5, 3600),
      sessionSeconds: read('session_timeout_seconds', 1800, 60, 86400),
      maxQueue: read('max_queue_size', 5000, 100, 50000),
      expiryDays: read('queue_expiry_days', 7, 1, 7),
    );
  }

  void _applyConfig(Map<String, Object?>? init) {
    final s = _settings(init);
    _sessions.timeout = Duration(seconds: s.sessionSeconds);
    final consent = init?['consent'];
    if (consent is Map) {
      final required = consent['analytics_required_before_tracking'];
      if (required is bool) _consent.analyticsRequired = required;
      final policy = consent['policy_version'];
      if (policy is String) _consent.policyVersion = policy;
    }
  }

  /// Calls `/sdk/init`, retrying with backoff while offline. Runs inside [flush].
  Future<void> _init() async {
    if (_initialised || config == null) return;
    final response = await _api.post('sdk/init', {
      'anonymous_id': _identity.anonymousId,
      'platform': _device.platform,
    });
    if (response.result != SendResult.ok || response.json is! Map) {
      if (response.result == SendResult.drop) {
        await _shutDown('the server refused the key (${response.statusCode})');
        return;
      }
      final wait = _initRetry.onFailure(retryAfter: response.retryAfter);
      _debug('init failed; retrying in ${wait.inSeconds} s (events stay queued on the device)');
      if (_deps.startTimers) {
        _initTimer?.cancel();
        _initTimer = Timer(wait, () => unawaited(flush()));
      }
      return;
    }
    final init = (response.json! as Map).cast<String, Object?>();
    await _kv.set('init', jsonEncode(init));
    _initialised = true;
    _applyConfig(init);
    if (init['tracking_enabled'] == false) {
      await _shutDown('tracking is switched off for this application (kill switch)');
      return;
    }
    _status = _Status.on;
    final s = _settings(init);
    _batches.batchSize = s.batchSize;
    if (!_consent.analyticsAllowed) await _store.clear();
    _debug('initialised (consent required: ${_consent.analyticsRequired})');
    if (_deps.startTimers) {
      _flushTimer?.cancel();
      _flushTimer = Timer.periodic(Duration(seconds: s.flushSeconds), (_) => unawaited(flush()));
    }
  }

  Future<void> _shutDown(String reason) async {
    _status = _Status.off;
    _flushTimer?.cancel();
    try {
      await _store.clear();
    } catch (_) {}
    _log('[EngageVexa] SDK disabled: $reason');
  }

  void _debug(String message) => _log('[EngageVexa] $message');

  /// Runs [op] after storage is open, in call order, swallowing errors.
  Future<void> _enqueueOp(FutureOr<void> Function() op) {
    if (config == null) return Future.value();
    final next = _chain.then((_) => _ready).then((_) async {
      if (_status == _Status.off) return;
      await op();
    });
    _chain = next.catchError((Object e) => _debug('operation failed: ${e.runtimeType}'));
    return _chain;
  }

  Future<void> _touchSession(DateTime at) async {
    if (!_consent.analyticsAllowed) return;
    final change = _sessions.touch(at);
    if (!change.started) return;
    final events = <TrackedEvent>[];
    final endedId = change.endedSessionId;
    final endedAt = change.endedAt;
    if (endedId != null && endedAt != null && at.difference(endedAt) < const Duration(days: 7)) {
      events.add(
        TrackedEvent(
          eventId: uuidv7(endedAt),
          eventName: 'session_ended',
          eventTime: endedAt,
          sessionId: endedId,
          properties: {'duration_seconds': change.endedDuration?.inSeconds ?? 0},
        ),
      );
    }
    events.add(
      TrackedEvent(
        eventId: uuidv7(at),
        eventName: 'session_started',
        eventTime: at,
        sessionId: change.sessionId,
        properties: const {},
      ),
    );
    await _queue(events);
  }

  Future<void> _queue(List<TrackedEvent> events) async {
    final anon = _identity.anonymousId;
    final user = _identity.userId;
    await _store.add([
      for (final e in events)
        QueuedEvent(
          eventId: e.eventId,
          payload: queuedPayload(e, anon, user),
          queuedAtMs: _now().millisecondsSinceEpoch,
        ),
    ]);
    _unflushed += events.length;
    if (_unflushed >= _batches.batchSize) unawaited(flush());
  }

  void _capture(String name, Map<String, Object?>? properties, String? screenName) {
    if (_status == _Status.off) return;
    final checked = validateEvent(name, properties);
    if (!checked.ok) {
      _log('[EngageVexa] event "$name" dropped: ${checked.error}');
      return;
    }
    final at = _now();
    unawaited(
      _enqueueOp(() async {
        if (!_consent.analyticsAllowed) {
          _debug('event "$name" not recorded: no analytics consent yet');
          return;
        }
        await _touchSession(at);
        await _queue([
          TrackedEvent(
            eventId: uuidv7(at),
            eventName: name,
            eventTime: at,
            sessionId: _sessions.currentSessionId ?? 'sess_${uuidv7(at)}',
            properties: checked.properties!,
            screenName: screenName == null || screenName.length <= 100
                ? screenName
                : screenName.substring(0, 100),
          ),
        ]);
      }),
    );
  }

  /// Records a custom event, e.g. `track('checkout_started', {'plan': 'pro'})`.
  void track(String name, [Map<String, Object?>? properties]) {
    try {
      _capture(name, properties, null);
    } catch (e) {
      _debug('track failed: ${e.runtimeType}');
    }
  }

  /// Records `screen_viewed` for [screenName] (a route name, never personal data).
  void screen(String screenName, [Map<String, Object?>? properties]) {
    try {
      if (_status == _Status.off) return;
      final name = _screenName(screenName);
      // Close the previous screen first, in call order, so its time ends where this one starts.
      final left = _screenTimer.enter(name, _now());
      if (left != null) _queueScreenEnded(left);
      _capture('screen_viewed', properties, name);
    } catch (e) {
      _debug('screen failed: ${e.runtimeType}');
    }
  }

  static String _screenName(String name) => name.length <= 100 ? name : name.substring(0, 100);

  /// Queues `screen_ended` with the screen's foreground time (seconds, one decimal).
  void _queueScreenEnded(ScreenTime time) {
    final at = _now();
    final seconds = (time.duration.inMilliseconds / 100).round() / 10;
    unawaited(
      _enqueueOp(() async {
        if (!_consent.analyticsAllowed) return;
        await _queue([_screenEndedEvent(time.screenName, seconds, at)]);
      }),
    );
  }

  TrackedEvent _screenEndedEvent(String screenName, num seconds, DateTime at) => TrackedEvent(
    eventId: uuidv7(at),
    eventName: 'screen_ended',
    eventTime: at,
    sessionId: _sessions.currentSessionId ?? 'sess_${uuidv7(at)}',
    properties: {'duration_seconds': seconds},
    screenName: screenName,
  );

  /// The app went to the background: reports the visible screen's time so far, then sends the queue.
  @visibleForTesting
  void onAppBackground() {
    try {
      if (_status != _Status.off) {
        final time = _screenTimer.pause(_now());
        if (time != null) _queueScreenEnded(time);
      }
    } catch (e) {
      _debug('background handling failed: ${e.runtimeType}');
    }
    unawaited(flush());
  }

  /// The app returned to the foreground: the session and the visible screen continue.
  @visibleForTesting
  void onAppForeground() {
    final at = _now();
    _screenTimer.resume(at);
    unawaited(_enqueueOp(() => _touchSession(at)));
  }

  /// Links this device to your own opaque user id (never a name, phone number, email or record number).
  /// Pass [identityToken] when your backend issues one (required in production by default).
  Future<bool> identify(String userId, {String? identityToken}) async {
    var accepted = false;
    await _enqueueOp(() async {
      accepted = _identity.identify(userId);
      if (!accepted) {
        _log(
          '[EngageVexa] identify() needs an opaque user id (no email, phone number or record number)',
        );
        return;
      }
      _pendingIdentify = (userId: userId.trim(), token: identityToken);
      _needsRegister = true;
      await _consent.set(const {}); // re-sync choices so the user id is covered too
    });
    if (accepted) await flush();
    return accepted;
  }

  ({String userId, String? token})? _pendingIdentify;

  /// Sends a pending identify to `/users/identify`. Returns false to hold events back
  /// while the server is unreachable, so they are attributed once the link exists.
  Future<bool> _sendIdentify() async {
    final pending = _pendingIdentify;
    if (pending == null) return true;
    final token = pending.token;
    final r = await _api.post('users/identify', {
      'anonymous_id': _identity.anonymousId,
      'user_id': pending.userId,
    }, headers: token == null ? const {} : {'X-SE-Identity-Token': token});
    if (r.result == SendResult.retry) return false;
    _pendingIdentify = null;
    final json = r.json;
    if (json is Map && json['identified'] == true) {
      _debug('identified');
    } else {
      final reason = json is Map ? json['reason'] : r.statusCode;
      _log('[EngageVexa] identify() was not accepted by the server: $reason');
    }
    return true;
  }

  /// Sets approved profile properties on the signed-in user, e.g.
  /// `setUserProperties({'customer_type': 'returning'})`; `null` removes one.
  /// Call after [identify]. The server keeps only properties your Privacy
  /// Administrator approved, and refuses personal or clinical data.
  Future<bool> setUserProperties(Map<String, Object?> properties) async {
    var accepted = false;
    await _enqueueOp(() {
      if (_status == _Status.off) return;
      if (_identity.userId == null) {
        _log('[EngageVexa] setUserProperties() needs identify() first');
        return;
      }
      final checked = validateEvent('user_properties', properties);
      if (!checked.ok || checked.properties!.isEmpty) {
        _log('[EngageVexa] user properties dropped: ${checked.error ?? 'none given'}');
        return;
      }
      if (!_consent.analyticsAllowed) {
        _debug('user properties not recorded: no analytics consent yet');
        return;
      }
      final merged = {...?_pendingProperties, ...checked.properties!};
      if (merged.length > maxProperties) {
        _log('[EngageVexa] user properties dropped: at most $maxProperties at a time');
        return;
      }
      _pendingProperties = merged;
      accepted = true;
    });
    if (accepted) await flush();
    return accepted;
  }

  Map<String, Object?>? _pendingProperties;

  /// Sends pending user properties after identify. Kept in memory only, and
  /// retried while the server is unreachable.
  Future<void> _sendUserProperties() async {
    final pending = _pendingProperties;
    if (pending == null) return;
    final r = await _api.post('users/properties', {
      'anonymous_id': _identity.anonymousId,
      'properties': pending,
    });
    if (r.result == SendResult.retry) return;
    if (identical(_pendingProperties, pending)) _pendingProperties = null;
    final json = r.json;
    if (json is Map && json['updated'] == true) {
      final stripped = json['stripped'];
      if (stripped is List && stripped.isNotEmpty) {
        _log('[EngageVexa] user properties not approved for this project: ${stripped.join(', ')}');
      }
    } else {
      final reason = json is Map ? (json['reason'] ?? json['errors']) : r.statusCode;
      _log('[EngageVexa] user properties were not accepted by the server: $reason');
    }
  }

  /// Logout: sends what is queued, then forgets the user and starts a new anonymous id and session.
  Future<void> reset() async {
    final left = _screenTimer.stop(_now());
    await _enqueueOp(() async {
      // Close the screen and end the session under the old identity, so neither is left open.
      if (left != null && _consent.analyticsAllowed) {
        final seconds = (left.duration.inMilliseconds / 100).round() / 10;
        await _queue([_screenEndedEvent(left.screenName, seconds, _now())]);
      }
      final ended = await _sessions.end();
      final endedAt = ended?.endedAt;
      if (ended != null && endedAt != null && _consent.analyticsAllowed) {
        await _queue([
          TrackedEvent(
            eventId: uuidv7(endedAt),
            eventName: 'session_ended',
            eventTime: endedAt,
            sessionId: ended.sessionId,
            properties: {'duration_seconds': ended.endedDuration?.inSeconds ?? 0},
          ),
        ]);
      }
      await _batches.flush();
      _pendingIdentify = null;
      _pendingProperties = null;
      final previous = _identity.anonymousId;
      await _identity.reset();
      _pendingLogout = (previous: previous, next: _identity.anonymousId);
      _needsRegister = true;
      await _sessions.reset();
      await _consent.set(const {}); // the new anonymous id needs the device's choices too
    });
    await flush();
  }

  ({String previous, String next})? _pendingLogout;
  bool _needsRegister = true;
  String? _pendingPushToken;

  /// Passes the FCM registration token from your Firebase Messaging setup
  /// (`FirebaseMessaging.instance.getToken()` and `onTokenRefresh`). Stored
  /// encrypted on the server and used only to deliver notifications.
  Future<void> setPushToken(String token) async {
    await _enqueueOp(() {
      if (_status == _Status.off) return;
      final t = token.trim();
      if (!RegExp(r'^[A-Za-z0-9_:.-]{20,4096}$').hasMatch(t)) {
        _log('[EngageVexa] setPushToken() needs an FCM registration token');
        return;
      }
      _pendingPushToken = t;
    });
    await flush();
  }

  /// Tells the server this install logged out, so it gets no more of the user's
  /// messages (QA-007). Sent even without analytics consent: it removes data.
  Future<void> _sendLogout() async {
    final pending = _pendingLogout;
    if (pending == null) return;
    final r = await _api.post('devices/logout', {
      'device_id': _identity.deviceId,
      'previous_anonymous_id': pending.previous,
      'new_anonymous_id': pending.next,
    });
    if (r.result != SendResult.retry && identical(_pendingLogout, pending)) _pendingLogout = null;
  }

  /// Registers allowlisted device metadata once per app start and after
  /// identify or logout, then sends a pending push token.
  Future<void> _registerDevice() async {
    if (_needsRegister) {
      final context = _device.context();
      if (!const {'android', 'ios', 'web'}.contains(context['platform'])) {
        _needsRegister = false; // desktop hosts are not registered
        return;
      }
      final r = await _api.post('devices/register', {
        'anonymous_id': _identity.anonymousId,
        'device_id': _identity.deviceId,
        ...context,
      });
      if (r.result == SendResult.retry) return;
      _needsRegister = false;
      final json = r.json;
      if (json is! Map || json['registered'] != true) {
        _log(
          '[EngageVexa] device registration was not accepted: ${json is Map ? (json['reason'] ?? json['errors']) : r.statusCode}',
        );
      }
    }
    final token = _pendingPushToken;
    if (token == null) return;
    final r = await _api.post('devices/push-token', {
      'device_id': _identity.deviceId,
      'token': token,
      'provider': 'fcm',
    });
    if (r.result == SendResult.retry) return;
    if (identical(_pendingPushToken, token)) _pendingPushToken = null;
    final json = r.json;
    if (json is! Map || json['stored'] != true) {
      _log(
        '[EngageVexa] push token was not accepted: ${json is Map ? (json['reason'] ?? json['errors']) : r.statusCode}',
      );
    }
  }

  /// Records consent choices. Revoking analytics deletes queued events immediately.
  Future<void> setConsent(Map<ConsentPurpose, bool> choices) async {
    await _enqueueOp(() async {
      await _consent.set(choices);
      if (choices[ConsentPurpose.analytics] == false) {
        await _store.clear();
        _pendingProperties = null;
      }
    });
    await flush();
  }

  /// Current consent choices.
  Map<ConsentPurpose, bool> get consent => _opened ? _consent.choices : const {};

  /// Sends consent changes and queued events now.
  Future<void> flush() => _enqueueOp(() async {
    if (!_initialised) {
      await _init();
      if (!_initialised || _status == _Status.off) return;
    }
    if (_consent.needsSync) {
      final r = await _api.post(
        'consent/update',
        _consent.body(_identity.anonymousId, _identity.userId),
      );
      if (r.result != SendResult.retry) await _consent.markSynced();
      if (r.result == SendResult.retry) return; // events must not arrive before their consent
    }
    await _sendLogout();
    if (!_consent.analyticsAllowed) return;
    if (!await _sendIdentify()) return;
    await _registerDevice();
    await _sendUserProperties();
    _unflushed = 0;
    if (await _batches.flush() == FlushOutcome.killed) {
      await _kv.set('init', jsonEncode({'tracking_enabled': false}));
      await _shutDown('tracking is switched off for this application (kill switch)');
    }
  });

  /// Events waiting on the device.
  Future<int> queuedCount() async {
    await _ready;
    return _opened ? _store.size() : 0;
  }

  /// Stops timers and lifecycle listening (used when re-initialising and in tests).
  void dispose() {
    _flushTimer?.cancel();
    _initTimer?.cancel();
    _lifecycle?.detach();
  }
}

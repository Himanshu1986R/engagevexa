## 0.1.0

First public release, under the MIT licence. The entry point is `EngageVexa`.

- `EngageVexa.initialize()` with `SdkConfig` validation. It never throws: a bad configuration disables the SDK and logs one warning. Server keys (`sk_...`) are refused.
- Remote settings from `/sdk/init`, including an application kill switch, cached for offline starts.
- `track()`, `screen()` and `navigatorObserver()` for named routes. Route arguments are never read.
- Time on screens: `screen_ended` with `duration_seconds` (foreground time only).
- Sessions: `session_started` and `session_ended` after 30 minutes of inactivity.
- Offline queue (SQLite on mobile, browser storage on web): 5,000 events, 7-day expiry, recovery from a corrupt store.
- Batching (50 events, every 30 seconds and when the app goes to the background) with full-jitter retry and `Retry-After`.
- Consent: nothing is stored until analytics is allowed (when the application requires consent); declining deletes the queue. Choices sync to `/consent/update`.
- `identify(userId, identityToken:)` refuses ids that look like personal data and retries while offline.
- `setUserProperties()` for approved profile properties.
- Device registry: a random install id, `setPushToken()` for FCM tokens, and logout on `reset()`.
- `reset()` ends the session under the old identity, then starts a new anonymous id.

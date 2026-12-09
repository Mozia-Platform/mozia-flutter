## 1.2.1

Maintenance release. Fixes the package version constant (`moziaFlutterVersion`) that was left at
`1.1.0` in 1.2.0, so the realtime handshake now reports the correct package version (`version=1.2.1`)
to the transport. No API, behavior or dependency changes.

## 1.2.0

- Push notifications: additive Dart installation self-management + provider-agnostic token lifecycle helper, mapped to Core 1.3.0 errors. Public API preserved.

> **Push notifications ship as BETA / experimental.** Real-device APNs/FCM delivery has not been
> independently verified. `provider_accepted` means the provider accepted the request, not that the
> device received the notification; duplicate delivery is possible and there is no exactly-once
> guarantee. Push is not production-stable in this release.

# Changelog

All notable changes to `mozia_flutter` are documented here. The package follows semantic
versioning: from 1.0.0, a breaking change bumps the **major** version.

## [Unreleased]

For **Mozia Core 1.3.0** push notifications. Additive; existing APIs, models and REST behavior are
unchanged. Version not finalized; nothing published, tagged or bumped. The published 1.1.0 does
**not** contain these capabilities. Examples are source-level and not runtime-qualified.

### Added

- **Device-installation self-management, no server key** (`Mozia.installations`): `register`,
  `updateToken`, `updateMetadata`, `remove`, against `POST`/`PATCH`/`DELETE
  /api/apps/{app}/me/installation`, using the public app key + the app-user session token. Owner
  comes from the session (no `app_user_id` parameter exists); responses carry a masked
  `deviceTokenSuffix` only. Without a session the calls fail locally with `UNAUTHENTICATED` and send
  nothing. New typed models/enums: `PushInstallation`, `MoziaDeviceType`, `MoziaPushProvider`.
- **`MoziaPushTokenManager`** — an optional, provider-agnostic, pure-Dart token lifecycle helper.
  Keeps the installation in sync with the session (register on login, in-place rotate on refresh,
  re-register on account switch, cleanup on logout), with an observable `states` stream, `whenIdle`,
  `retry` and `dispose`. Concurrent refreshes are serialized/coalesced and a result whose session
  changed mid-flight is discarded, so a stale callback can never bind a token to the wrong session.
  The raw token is never logged.

### Security / notes

- A push token is possession, not ownership: re-registering a token owned by another logged-in user
  is refused by Core (`INSTALLATION_OWNERSHIP_CONFLICT`, 409) and surfaced as a typed `MoziaError`.
  Account switching on a shared device requires logout/removal first.
- Privileged push **sending** stays server-only: `push.send` / `push.register` remain
  `CLIENT_UNSUPPORTED`. No server key is ever used or required by the new APIs.
- The application remains responsible for native push setup. The SDK requests no permissions,
  initializes no Firebase, registers no remote/background handlers and adds no Firebase/Expo
  dependency or entitlement change. README has Android (FCM) and iOS (APNs) examples.

## [1.1.0] - 2026-11-30

Release qualifying `mozia_flutter` against Mozia Core 1.2.0. **Minimum compatible Mozia Core: 1.1.2 (qualified against 1.2.0).**
Source-level fixes for the Core response shapes, pending runtime qualification (unit tests
written, not yet run in CI; no live run). `pubspec.lock` is not committed and is refreshed from
`pubspec.yaml` at publish time (`dart pub get`).

### Fixed

- **A record `data`, `acl` or `included` sent as a JSON list no longer throws.** Core sends a map
  whose keys are exactly `0..n-1` as a list, including `data: []` for a record whose fields are
  all hidden from the caller. The `as Map?` cast threw a Dart `TypeError` (not a `MoziaError`)
  from `get`/`create`/`update`/`patch`, failed a whole `query()` page for one such row, and
  dropped the realtime event with a raw error on the stream. A list now decodes as an index-keyed
  map (`["a","b"]` -> `{"0":"a","1":"b"}`); a scalar, which Core never sends, as an empty map.
  Each included entry's `data` gets the same treatment (absent or null becomes an empty map); many-mode `included` lists stay lists,
  and values nested inside `data` are not changed. This follows the SDK response contract for
  Core 1.1.2 (§4.2, §5).
- **A record body without the expected shape is a `MoziaError`.** A missing id or a timestamp
  that is not a date fails `RecordsApi` calls with `INVALID_RESPONSE` (and is reported on the
  live-query stream as a `MoziaError` with status 0) instead of a `TypeError` or
  `FormatException`. The same now holds for `AuthApi` (`signup`, `login`, `logout`, `me`) and
  `FilesApi` (`list`, `upload`, `uploadBytes`), whose hard `as Map`/`as List` casts let a
  `TypeError` escape on a malformed 2xx body.

- **A `null` `created_at`/`updated_at` no longer fails the record.** Core may send `null` for rows
  imported without timestamps; `MoziaRecord.createdAt`/`updatedAt` are then the epoch
  in UTC (`DateTime.fromMillisecondsSinceEpoch(0, isUtc: true)`), like the parsed timestamps
  (documented fallback, contract §2.1). Realtime events without timestamps now use the same UTC
  epoch; before, they used the epoch in local time (the same instant).

### Added

- **A 409 without a body code, or with an empty one, reports `MoziaError.code` `CONFLICT`** (parity with JS, iOS and
  Android). Core itself sends `RELATION_DELETE_RESTRICTED` on a restricted delete; other code-less
  refusals still leave `code` null.
- **`MoziaRecord.readable`** (`bool`, default `true`): `false` on a Core 1.1.2 write receipt
  (`{id, app_id, collection_id, readable:false, created_at, updated_at}`, no `data`), so an app
  can tell a withheld body from an empty record. Only the JSON boolean `false` counts. The new
  constructor parameter is named and optional, so existing code compiles unchanged.

## [1.0.0]

**First public release** on pub.dev. It works with Mozia Core 1.0.0 and later and was qualified
against Mozia Core **1.1.0** (tag `v1.1.0`): unit tests, `flutter analyze`, and the live suite
against a disposable Core 1.1.0 with Reverb (34 tests, including a server without a broadcast
transport). 0.2.0 was never published; its changes, listed below relative to the unpublished
0.1.0, ship in 1.0.0.

### Changed since 0.2.0

- Version 1.0.0; the realtime handshake reports `version=1.0.0`.
- Messages of `CLIENT_UNSUPPORTED` errors and of the deprecated push and functions methods no
  longer name a Core version.
- `MoziaError.retryAfter` is filled on Core 1.1's 429 `RATE_LIMIT`, which carries `Retry-After`.

### Breaking

- **Push and Cloud Functions fail locally.** `push.send`, `push.register` and
  `functions.invoke` are deprecated and throw `MoziaError(code: 'CLIENT_UNSUPPORTED', status: 0)`
  without sending a request. Core 1.0 serves those routes only to a server key (and answers
  501/503 even then); with a client key they always returned 401.
- **Realtime needs explicit Reverb settings.** `reverbKey`, `reverbHost` and `reverbPort` have no
  defaults any more (the old key `mozia` and port 6001 matched no Reverb deployment);
  `subscribe` fails with `REALTIME_NOT_CONFIGURED` without them.
- **The public barrel exports only `Mozia` from `client.dart`.** The HTTP helpers (`appPath`,
  `moziaUri`, `moziaHeaders`, `requestJson`, `requestNoContent`, `decodeResponse`) are internal.
- Realtime and transport failures are `MoziaError`s with `status: 0`; a `pusher:error` is no
  longer reported as a synthetic 500.
- Dart SDK lower bound raised to 3.5.0, the lowest version CI runs.

- **Signup now sends the payload the server actually validates.** `SignupParams` changes from
  `{email?, username?, password, data?}` to `{name, email, password, passwordConfirmation,
  deviceInfo?}`, all required but `deviceInfo`. The old shape was rejected with 422 on every call.
  `LoginParams` becomes `{email, password, deviceInfo?}`.
- **`LiveQueryApi.subscribe` returns `MoziaLiveQuerySubscription`** instead of
  `MoziaLiveQueryUnsubscribe`, and that typedef is removed. Existing code written as
  `final unsub = await client.livequery.subscribe(...); await unsub();` does not compile; use
  `subscription.unsubscribe()`. The failure is a compile error, which is the good case.
- **New dependency: `web_socket_channel: ^3.0.1`.**
- Live-query event payloads no longer expose a record's `acl`.

### Added

- `DeviceInfo`, and optional `deviceInfo` on signup and login, mapped to the
  `device_info.{device_name,os,browser}` the server accepts.
- Signup contract tests asserting the exact serialised body.
- Real WebSocket live queries, replacing the REST registration the caller had to poll.
- `record.removed`, emitted when a record stops matching the query or stops being visible to the
  subscriber — previously indistinguishable from silence.
- Optional named `acl` on `records.create`, `records.update` and `records.patch`. Without it a
  record created through an app-user session is owner-scoped and invisible to everyone else.
- `files.downloadBytes`, which carries the configured app key and session.
- `MoziaError.retryAfter` from `Retry-After` when the server sends one.
- Optional `acl` on `files.upload` / `files.uploadBytes`, and a local 50 MiB limit
  (`FilesApi.maxUploadBytes`, Core's) that fails with `PAYLOAD_TOO_LARGE` before any request.
- `example/example.dart`, NOTICE, and package topics.

### Fixed

- **`subscribe` waits for Reverb to confirm the channel** (`pusher_internal:subscription_succeeded`)
  before resolving, so an event written right after it is not lost. A refused channel or no
  confirmation fails the call (`REALTIME_TRANSPORT_ERROR` / `REALTIME_TIMEOUT`).
- **A refused subscribe no longer leaks the socket** and its heartbeat timer.
- **An expired server-side subscription is restored.** Heartbeat `active: false` used to be
  ignored, so events silently stopped; it is now reported as `REALTIME_SUBSCRIPTION_EXPIRED`
  and the subscriptions are registered again.
- The WebSocket URL sends the package version instead of a hard-coded `0.1.0`.
- **A `serverURL` with a path prefix** (`https://host/mozia`) no longer loses the prefix.
- **A non-numeric app id is refused locally** (`INVALID_ARGUMENT`, status 0). Core binds `{app}`
  by numeric id and answered such a request with a code-less 500.
- **Decoding an error never throws.** A non-string `message`/`code`, or a 2xx body that is not
  JSON (now `INVALID_RESPONSE`), crashed inside the error path.

- **A denied subscription no longer retries forever.** 404 — the answer the server gives for a
  collection the caller may not reach — was classified as transient, so an un-granted collection
  produced an endless reconnect loop. It is now permanent for that subscription; 401 and 403 remain
  connection-wide.
- **One failed subscription no longer drops the others.** Restoring after a reconnect had no
  per-registration error handling, so the first failure aborted the loop and left every later
  registration holding a stale id on a socket that still looked healthy — receiving nothing, with
  no error raised.
- **All subscriptions denied now tears the connection down** rather than leaving a heartbeat firing
  every 60 seconds with nothing to deliver to.
- **A credential failure releases the shared connection.** It previously left a disposed instance
  in the static registry, which was handed to the next `subscribe` for the same config, disabling
  live queries for the rest of the process.

### Changed

- Realtime authorizes per connection and per app, binding `X-Connection-Id`, and consumes the
  server-issued opaque channel instead of deriving a channel name client-side.
- Storage paths are no longer surfaced on file responses.
- The error classification predicates live in `lib/src/live_query_errors.dart`, which is not
  exported. `@visibleForTesting` is analyzer-only, so leaving them in the exported barrel would
  have made them importable by consumers and published them in the API docs.

### Server requirement

Needs Mozia Core 1.0.0 or later (qualified against 1.1.0). Subscribing to a collection that has
not been granted read answers 404.

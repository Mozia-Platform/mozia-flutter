# Changelog

All notable changes to `mozia_flutter` are documented here. Pre-1.0, a breaking change bumps the
**minor** version.

## [0.2.0] — unreleased

**Not published.**

### Breaking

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
- `files.download`, which carries the configured app key and session.

### Fixed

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

Needs a server with the collection permission model (FIX-02B / FIX-02B.1). Subscribing to a
collection that has not been granted read answers 404.

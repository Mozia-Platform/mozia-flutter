# mozia_flutter

The Dart and Flutter client for Mozia Core: app-user auth, records with queries and ACLs,
files, and realtime live queries over Laravel Reverb.

It is pure Dart (no platform channels or native code) and talks to Core's REST API and its
Pusher-protocol WebSocket. Version 1.1.0 is qualified against Mozia Core 1.2.0 with Reverb;
the minimum compatible Mozia Core version is 1.1.2 (qualified against 1.2.0).

## Installation

```yaml
dependencies:
  mozia_flutter: ^1.1.0
```

or `dart pub add mozia_flutter` (`flutter pub add mozia_flutter` in a Flutter app).
Requires Dart 3.5 or later.

## Quick start

```dart
import 'package:mozia_flutter/mozia_flutter.dart';

final mozia = Mozia(
  config: const MoziaConfig(
    serverURL: 'https://your-mozia-server.example',
    appKey: 'your-client-key', // a public key type, never a server key
  ),
);

final auth = await mozia.auth.login(
  1,
  const LoginParams(email: 'user@example.com', password: 'a-strong-password'),
);
final client = mozia.withSession(auth.data.sessionToken);

final created = await client.records.create(1, 1, {'title': 'Hello'});
await client.records.patch(1, 1, created.data.id, {'status': 'archived'});

final page = await client.records.query(
  1,
  1,
  const QueryParams(where: {'status': 'archived'}, order: '-created_at', limit: 10),
);
```

A complete walkthrough is in [`example/example.dart`](example/example.dart).

`serverURL` may include a path prefix (`https://example.com/mozia`); requests go to
`<serverURL>/api/apps/<app>/...`.

## Key safety

`appKey` in a client application must be a **public** key type: `client_key`,
`javascript_key` or `dotnet_key`. Never ship a server key (`rest_api_key`, `master_key`,
`webhook_key`, `file_key`). A key compiled into an app can be read from it, and server keys
carry write access to every record in the app. This SDK never sends a server-key header.

A public key authorizes reads and realtime subscriptions **only on collections that have been
opened to public keys**. Nothing is open by default: a collection that has not been granted
`public_key_permissions.read` answers 404, the same answer it gives for a collection that does
not exist.

**Record writes and file uploads require an app-user session token.** Sign the user in, then
use the session client from `withSession(...)`. Those collections need `app_user_permissions`
too, and Core applies the record or file ACL on top of both.

## API

- `auth`: `signup`, `login`, `logout`, `me`
- `records`: `query`, `get`, `create`, `update`, `patch`, `delete` (optional `acl` on writes)
- `files`: `list`, `upload`, `uploadBytes` (optional `acl`; 50 MiB maximum), `downloadBytes`,
  `delete`, `getUrl` (deprecated: a bare URL carries no credentials)
- `livequery`: `subscribe`
- `push`: `send`, `register`, and `functions`: `invoke`. These are **deprecated and always
  fail**; see below.

With Core 1.1.2, a create, update or patch by a caller that may write a record but not read
it (a write-only ACL grant, a write-only "inbox" collection) returns a receipt:
`record.readable` is `false`, `data` is empty and `acl`/`included` are null. That does not
mean the record is empty; keep what you sent. A record whose keys are exactly `"0"`, `"1"`, ...
can arrive from Core as a JSON list; the SDK decodes it back to that index-keyed map. A body
that is not a record fails with `MoziaError` code `INVALID_RESPONSE`.

`QueryParams` supports `where` (Core's JSON filter: `$eq`, `$ne`, `$gt`, `$gte`, `$lt`,
`$lte`, `$in`, `$nin`, `$regex`, `$exists`, `$or`, `$and`), `order` (`field` or `-field`),
`limit`, `skip`, `cursor` and `cursorDirection` for keyset pagination (`meta.nextCursor` /
`meta.prevCursor`, one ordering field), and `includeTotal: false` to skip the count.

## Errors

Every failure is a `MoziaError`:

| Field | Meaning |
|---|---|
| `status` | The HTTP status, or `0` when the SDK or the realtime transport decided and no HTTP response is involved |
| `code` | Core's code (`VALIDATION_ERROR`, `UNAUTHENTICATED`, `FORBIDDEN`, `NOT_FOUND`, `RATE_LIMIT`, `PAYLOAD_TOO_LARGE`, `REALTIME_UNAVAILABLE`, ...) or an SDK code such as `CLIENT_UNSUPPORTED` |
| `message` | Human-readable; never null |
| `errors` | Field validation errors (`{field: [messages]}`) |
| `retryAfter` | The `Retry-After` delay, when the server sends one (Core 1.1 does with its 429) |

App ids must be positive integers (`1` or `'1'`); anything else fails locally with
`INVALID_ARGUMENT`, because Core addresses apps by numeric id only.

## Push and Cloud Functions are not available to client SDKs

In Mozia Core 1.0 and 1.1, push (`/push/send`), push installations and Cloud Functions are served only
to a server key or a dashboard session, and Core answers 501 `PUSH_UNAVAILABLE` / 503
`CLOUD_CODE_DISABLED` even then. A client must never hold a server key, so `push.send`,
`push.register` and `functions.invoke` are deprecated and fail immediately, **without sending a
request**, with `MoziaError(code: 'CLIENT_UNSUPPORTED', status: 0)`. Call those features from
your own server.

## Live queries

Realtime is **Beta** in Mozia Core 1.0 and 1.1: delivery is best effort and at most once, and there is
no replay. It needs a Pusher-protocol transport (Laravel Reverb) on the deployment. Set the
Reverb connection explicitly. There are no defaults, and `subscribe` fails with
`REALTIME_NOT_CONFIGURED` without them:

```dart
const config = MoziaConfig(
  serverURL: 'https://your-mozia-server.example',
  appKey: 'your-client-key',
  reverbKey: 'your-reverb-app-key', // REVERB_APP_KEY
  reverbHost: 'realtime.your-mozia-server.example',
  reverbPort: 443,
  reverbSecure: true, // defaults to the serverURL scheme
);

final subscription = await Mozia(config: config)
    .withSession(sessionToken)
    .livequery
    .subscribe(
      1,
      'posts',
      where: {'status': 'published'},
      onEnter: (record) => print('created: ${record.id}'),
      onUpdate: (record) => print('updated: ${record.id}'),
      onLeave: (record) => print('removed or deleted: ${record.id}'),
      onError: (error, _) => print('realtime: $error'),
    );

subscription.stream.listen((event) => print(event.type));
await subscription.unsubscribe();
```

`subscribe` resolves once Core has registered the subscription and Reverb has confirmed the
channel. The events are `record.created`, `record.updated`, `record.deleted` and
`record.removed`; the last means the record stopped matching the query or stopped being
visible to the subscriber.

How it works: the client opens `ws(s)://host:port/app/<key>?protocol=7`, registers the
subscription with `POST /api/apps/{app}/realtime/subscribe`, authorizes the private channel
that Core returns through `/api/apps/{app}/broadcasting/auth`, and sends a heartbeat every 60
seconds (Core expires a connection after 120 seconds without one). All subscriptions for the
same app and credentials share one socket. After a dropped socket the client reconnects with
backoff and subscribes again. A subscription the server expired is restored the same way and
reported as `REALTIME_SUBSCRIPTION_EXPIRED`. Events published while disconnected are lost. A
401 or 403 stops the connection for good.

Errors with `status: 0` come from the client or the transport: `REALTIME_NOT_CONFIGURED`,
`REALTIME_TRANSPORT_UNAVAILABLE` (socket unreachable or dropped), `REALTIME_TRANSPORT_ERROR`
(a Pusher error, such as 4001 for an unknown `reverbKey`), `REALTIME_TIMEOUT` and
`REALTIME_SUBSCRIPTION_EXPIRED`. Core's own refusals keep their HTTP status: 404 for a
collection the caller may not read, 401 for a bad session, and 503 `REALTIME_UNAVAILABLE` when
Reverb is reachable but Core has no broadcast transport configured. The client opens the
socket before it registers the subscription, so on a deployment with no Reverb running at all
the failure is `REALTIME_TRANSPORT_UNAVAILABLE` rather than Core's 503.

## Development

```sh
dart format --output=none --set-exit-if-changed .
flutter analyze --fatal-infos
flutter test                       # offline; the live suite is skipped
```

`test/live` runs against a real Core when `MOZIA_LIVE_PROVISION` points at a provisioned app.
See the header of `test/live/core_integration_live_test.dart`.

## License

Apache License 2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE).

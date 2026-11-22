<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset=".github/assets/mozia-wordmark-panel.png">
    <img src=".github/assets/mozia-wordmark.png" alt="Mozia" width="320">
  </picture>
</p>

<p align="center">
  <strong>Your Backend. Your Database. Your Hosting.</strong>
</p>

<p align="center">The Dart and Flutter client for Mozia — auth, records, files, push, functions and live queries.</p>

---

> **Availability.** **Not on pub.dev.** `flutter pub add mozia_flutter` will not resolve.

Mozia Flutter SDK for MBaaS. It mirrors the existing Mozia JS, Android, and iOS SDK surface as a thin wrapper around the Mozia API.

## Installation

```yaml
dependencies:
  mozia_flutter:
    path: ../MoziaPackages/mozia-flutter
```

Or publish/use it normally once packaged:

```yaml
dependencies:
  mozia_flutter: ^0.1.0
```

## Quick Start

```dart
import 'package:mozia_flutter/mozia_flutter.dart';

final mozia = Mozia(
  config: const MoziaConfig(
    serverURL: 'https://your-mozia-server.com',
    appKey: 'your-app-key',
  ),
);

final auth = await mozia.auth.login(
  1,
  const LoginParams(email: 'user@example.com', password: 'secret'),
);

final client = mozia.withSession(auth.data.sessionToken);

final records = await client.records.query(
  1,
  1,
  const QueryParams(
    where: {'status': 'active'},
    limit: 10,
    includeTotal: false,
  ),
);

await client.records.create(1, 1, {'title': 'Hello'});
await client.records.patch(1, 1, 1, {'status': 'archived'});
await client.functions.invoke(1, 'myFunction', params: {'foo': 'bar'});

final subscription = await client.livequery.subscribe(
  1,
  'posts',
  where: {'status': 'published'},
  onConnected: () => print('realtime connected'),
  onSubscribed: () => print('realtime subscribed'),
  onDisconnected: () => print('realtime disconnected'),
  onError: (error, stackTrace) => print('realtime error: $error'),
  onEnter: (record) => print('created: ${record.id}'),
  onUpdate: (record) => print('updated: ${record.id}'),
  onLeave: (record) => print('deleted: ${record.id}'),
);

subscription.stream.listen((event) {
  print('realtime event: ${event.type}');
});

await subscription.unsubscribe();
```

## Key safety

`appKey` in a client application must be a **public** key type — `javascript_key`,
`client_key` or `dotnet_key`. Never ship a secret key (`rest_api_key`, `master_key`,
`webhook_key`, `file_key`): a key compiled into an app or served in a bundle can be read
from it, and secret keys carry write access to every record in the app.

A public key authorizes analytics and payment intents, and reads plus realtime subscriptions
**only on collections that have been opened to public keys**. It can also list the collections it
is allowed to see. Nothing is open by default: a collection that has not been
granted `public_key_permissions.read` answers 404, the same answer it gives for a collection that
does not exist.

**Record writes and file uploads require an app-user session token** — sign the user in, then use
the session client — and those collections need `app_user_permissions` too. The server applies the
record ACL on top of both.

Grant access with `mozia collections permissions --app <id> --collection <id> --public-read`
(or `--app-user create,read`), or a `PUT /api/apps/{app}/collections/{id}` using a server-side key.

## API

- `auth`: `signup`, `login`, `logout`, `me`
- `records`: `query`, `get`, `create`, `update`, `patch`, `delete`
- `files`: `list`, `upload`, `uploadBytes`, `downloadBytes`, `getUrl` (deprecated), `delete`

Browser and mobile file operations require an authenticated app-user client created with `withSession(...)`. Public client keys alone cannot list or access files. Trusted server-side keys retain capability-scoped app-wide access.
- `push`: `send`, `register`
- `functions`: `invoke`
- `livequery`: `subscribe`

## Live Query

The Flutter SDK now follows the JS SDK's realtime model:
- REST subscribe/unsubscribe against Mozia realtime endpoints
- WebSocket connection using the Reverb/Pusher protocol
- private channel auth through the app-scoped `/api/apps/{app}/broadcasting/auth` endpoint
- live event delivery on `record.created`, `record.updated`, and `record.deleted`
- periodic TTL heartbeat to keep the server-side realtime subscription alive
- automatic reconnect with server-side subscription restore
- multiple collection subscriptions over one shared socket per app/config
- permanent authorization failures stop reconnect attempts

If needed, you can override the websocket connection details in `MoziaConfig`:

```dart
const MoziaConfig(
  serverURL: 'https://your-mozia-server.com',
  appKey: 'your-app-key',
  reverbKey: 'mozia',
  reverbHost: 'realtime.your-mozia-server.com',
  reverbPort: 443,
  reverbSecure: true,
)
```

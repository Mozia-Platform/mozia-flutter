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
```

## API

- `auth`: `signup`, `login`, `logout`, `me`
- `records`: `query`, `get`, `create`, `update`, `patch`, `delete`
- `files`: `list`, `upload`, `uploadBytes`, `getUrl`, `delete`
- `push`: `send`, `register`
- `functions`: `invoke`
- `livequery`: `subscribe`

## Live Query

This first Flutter SDK version follows the Android package approach: it performs REST subscribe/unsubscribe against Mozia's realtime endpoints and returns an unsubscribe handle.

It does **not** yet bundle a WebSocket transport for realtime event delivery. If you want full event streaming like the JS SDK, the next step is adding a Reverb/Pusher-compatible transport for Flutter.


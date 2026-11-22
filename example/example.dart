// A minimal mozia_flutter walkthrough: sign in, write and query records, upload a file and
// follow a live query. Replace the placeholders with your deployment's values.
import 'dart:convert';
import 'dart:typed_data';

import 'package:mozia_flutter/mozia_flutter.dart';

Future<void> main() async {
  const appId = 1;
  const notesCollectionId = 1;

  final mozia = Mozia(
    config: const MoziaConfig(
      serverURL: 'https://your-mozia-server.example',
      // A PUBLIC key type (client_key, javascript_key, dotnet_key). Never a server key.
      appKey: 'your-client-key',
      // Realtime only: your deployment's REVERB_APP_KEY, host and port.
      reverbKey: 'your-reverb-app-key',
      reverbHost: 'realtime.your-mozia-server.example',
      reverbPort: 443,
      reverbSecure: true,
    ),
  );

  try {
    final auth = await mozia.auth.login(
      appId,
      const LoginParams(
          email: 'user@example.com', password: 'a-strong-password'),
    );
    final client = mozia.withSession(auth.data.sessionToken);

    final created = await client.records.create(
      appId,
      notesCollectionId,
      {'title': 'Hello', 'status': 'active'},
    );
    await client.records.patch(
      appId,
      notesCollectionId,
      created.data.id,
      {'status': 'archived'},
    );

    final page = await client.records.query(
      appId,
      notesCollectionId,
      const QueryParams(
        where: {'status': 'archived'},
        order: '-created_at',
        limit: 10,
      ),
    );
    print('archived: ${page.data.length} of ${page.meta?.total}');

    final file = await client.files.uploadBytes(
      appId,
      Uint8List.fromList(utf8.encode('hello')),
      filename: 'hello.txt',
      mimeType: 'text/plain',
    );
    final bytes = await client.files.downloadBytes(appId, file.data.id);
    print('downloaded ${bytes.length} bytes');

    final subscription = await client.livequery.subscribe(
      appId,
      'notes',
      where: {'status': 'active'},
      onEnter: (record) => print('created: ${record.id}'),
      onUpdate: (record) => print('updated: ${record.id}'),
      onLeave: (record) => print('removed or deleted: ${record.id}'),
      onError: (error, _) => print('realtime: $error'),
    );
    await subscription.unsubscribe();

    await client.auth.logout(appId);
  } on MoziaError catch (error) {
    // status is 0 when the SDK refused locally; otherwise the HTTP status.
    print('${error.status} ${error.code}: ${error.message}');
  }
}

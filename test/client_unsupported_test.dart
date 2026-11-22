// Push, push installations and Cloud Functions sit behind Core's `mozia.api-key`
// middleware: only a server (REST) key in `X-Mozia-Api-Key`, or a dashboard session, gets
// through, and even then Core 1.0 answers 501 PUSH_UNAVAILABLE / 503 CLOUD_CODE_DISABLED.
// A client SDK must never hold a server key, so these methods fail locally, before any
// request, with code CLIENT_UNSUPPORTED.
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mozia_flutter/mozia_flutter.dart';
import 'package:test/test.dart';

const _config = MoziaConfig(
  serverURL: 'http://127.0.0.1:9',
  appKey: 'mz_test_client_key',
  sessionToken: 'session-token',
);

/// Runs [body] with every package:http request routed to a recorder, and returns what
/// was sent. Nothing leaves the process.
Future<List<http.BaseRequest>> recordRequests(
    Future<void> Function() body) async {
  final sent = <http.BaseRequest>[];
  final client = MockClient((request) async {
    sent.add(request);
    return http.Response(
      '{"success":true,"data":{"id":1,"app_id":1,"collection_id":1,'
      '"data":{},"created_at":"2026-01-01T00:00:00Z",'
      '"updated_at":"2026-01-01T00:00:00Z"}}',
      200,
      headers: {'content-type': 'application/json'},
    );
  });

  await http.runWithClient(body, () => client);
  return sent;
}

Matcher _unsupported(String feature) => isA<MoziaError>()
    .having((e) => e.code, 'code', 'CLIENT_UNSUPPORTED')
    .having((e) => e.status, 'status', 0)
    .having(
      (e) => e.message,
      'message',
      '$feature requires a server key and is not available to client SDKs '
          'in Mozia Core 1.0.',
    );

void main() {
  final mozia = Mozia(config: _config);

  test('the recorder sees ordinary SDK requests (self-test)', () async {
    final sent = await recordRequests(() async {
      await mozia.records.get(1, 1, 1);
    });

    expect(sent, hasLength(1));
    expect(sent.single.headers['X-Mozia-App-Key'], 'mz_test_client_key');
    expect(
      sent.single.headers.keys.map((k) => k.toLowerCase()),
      isNot(contains('x-mozia-api-key')),
    );
  });

  test('push.send fails locally with CLIENT_UNSUPPORTED and sends nothing',
      () async {
    Object? failure;
    final sent = await recordRequests(() async {
      try {
        // ignore: deprecated_member_use_from_same_package
        await mozia.push.send(1, const PushPayload(title: 't', body: 'b'));
      } catch (error) {
        failure = error;
      }
    });

    expect(failure, _unsupported('Push'));
    expect(sent, isEmpty);
  });

  test('push.register fails locally with CLIENT_UNSUPPORTED and sends nothing',
      () async {
    Object? failure;
    final sent = await recordRequests(() async {
      try {
        // ignore: deprecated_member_use_from_same_package
        await mozia.push.register(1, deviceToken: 'device-token');
      } catch (error) {
        failure = error;
      }
    });

    expect(failure, _unsupported('Push installations'));
    expect(sent, isEmpty);
  });

  test(
      'functions.invoke fails locally with CLIENT_UNSUPPORTED and sends nothing',
      () async {
    Object? failure;
    final sent = await recordRequests(() async {
      try {
        // ignore: deprecated_member_use_from_same_package
        await mozia.functions.invoke(1, 'hello', params: {'a': 1});
      } catch (error) {
        failure = error;
      }
    });

    expect(failure, _unsupported('Cloud Functions'));
    expect(sent, isEmpty);
  });

  test('no server-key header exists anywhere in the client library', () {
    final sources = Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((file) => file.path.endsWith('.dart'));

    expect(sources, isNotEmpty);

    for (final file in sources) {
      final text = file.readAsStringSync().toLowerCase();
      expect(text, isNot(contains('x-mozia-api-key')), reason: file.path);
      expect(text, isNot(contains('mozia-api-key')), reason: file.path);
    }
  });
}

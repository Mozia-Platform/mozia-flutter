// A 2xx body without the documented shape (a proxy page that happens to be JSON, a
// misrouted base URL) must fail as MoziaError INVALID_RESPONSE. Before, auth and files
// cast the body with `as Map` / `as List`, and a TypeError escaped from calls that
// promise a MoziaError.
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mozia_flutter/mozia_flutter.dart';
import 'package:test/test.dart';

const _config = MoziaConfig(
  serverURL: 'https://example.com',
  appKey: 'mz_test_client_key',
  sessionToken: 'session-token',
);

Future<T> _respond<T>(int status, String body, Future<T> Function() call) {
  return http.runWithClient(
    call,
    () => MockClient((_) async => http.Response(body, status)),
  );
}

Matcher _invalidResponse(int status) {
  return throwsA(isA<MoziaError>()
      .having((e) => e.code, 'code', 'INVALID_RESPONSE')
      .having((e) => e.status, 'status', status));
}

void main() {
  group('auth', () {
    test('login with a list for data is INVALID_RESPONSE', () async {
      final call = _respond(200, '{"success":true,"data":[]}', () {
        return const AuthApi(_config).login(
          1,
          const LoginParams(email: 'a@example.test', password: 'pw'),
        );
      });

      await expectLater(call, _invalidResponse(200));
    });

    test('me without a user is INVALID_RESPONSE', () async {
      final call = _respond(200, '{"success":true,"data":{}}', () {
        return const AuthApi(_config).me(1);
      });

      await expectLater(call, _invalidResponse(200));
    });
  });

  group('files', () {
    test('list with an object for data is INVALID_RESPONSE', () async {
      final call = _respond(200, '{"success":true,"data":{"id":1}}', () {
        return const FilesApi(_config).list(1);
      });

      await expectLater(call, _invalidResponse(200));
    });

    test('upload with a string for data is INVALID_RESPONSE', () async {
      final call =
          _respond(201, jsonEncode({'success': true, 'data': 'x'}), () {
        return const FilesApi(_config).uploadBytes(
          1,
          Uint8List.fromList(utf8.encode('abc')),
          filename: 'a.txt',
        );
      });

      await expectLater(call, _invalidResponse(201));
    });
  });
}

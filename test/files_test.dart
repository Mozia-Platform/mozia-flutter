// Files: Core accepts a multipart `file` of at most 50 MiB (`max:51200`, kilobytes) and an
// optional `acl`, sent as a JSON string (UploadFileRequest::prepareForValidation).
import 'dart:convert';
import 'dart:typed_data';

import 'package:cross_file/cross_file.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mozia_flutter/mozia_flutter.dart';
import 'package:test/test.dart';

const _config = MoziaConfig(
  serverURL: 'https://example.com/prefix',
  appKey: 'mz_test_client_key',
  sessionToken: 'session-token',
);

const _fileJson = '{"success":true,"data":{"id":5,"app_id":1,'
    '"filename":"a.txt","mime_type":"text/plain","size":3,'
    '"created_at":"2026-01-01T00:00:00Z"}}';

Future<List<http.Request>> recordRequests(Future<void> Function() body) async {
  final sent = <http.Request>[];
  await http.runWithClient(
    body,
    () => MockClient((request) async {
      sent.add(request);
      return http.Response(_fileJson, 201,
          headers: {'content-type': 'application/json'});
    }),
  );
  return sent;
}

void main() {
  final files = Mozia(config: _config).files;

  test('the 50 MiB limit is Core\'s', () {
    expect(FilesApi.maxUploadBytes, 51200 * 1024);
  });

  test('uploads a multipart `file` with the client headers', () async {
    final sent = await recordRequests(() async {
      final res = await files.uploadBytes(
        1,
        Uint8List.fromList(utf8.encode('abc')),
        filename: 'a.txt',
        mimeType: 'text/plain',
      );
      expect(res.data.id, 5);
    });

    final request = sent.single;
    expect(
        request.url.toString(), 'https://example.com/prefix/api/apps/1/files');
    expect(request.headers['X-Mozia-App-Key'], 'mz_test_client_key');
    expect(request.headers['X-Mozia-Session-Token'], 'session-token');
    final body = utf8.decode(request.bodyBytes);
    expect(body, contains('name="file"; filename="a.txt"'));
    expect(body, isNot(contains('name="acl"')));
  });

  test('sends an ACL as the JSON-string `acl` field', () async {
    final acl = <String, dynamic>{
      'read': {
        'public': false,
        'app_users': [7]
      },
      'write': {
        'app_users': [7]
      },
    };

    final sent = await recordRequests(() async {
      await files.uploadBytes(1, Uint8List.fromList([1, 2, 3]), acl: acl);
    });

    final body = utf8.decode(sent.single.bodyBytes);
    expect(body, contains('name="acl"\r\n\r\n${jsonEncode(acl)}\r\n'));
  });

  test('a file over 50 MiB fails locally, before any request', () async {
    Object? failure;
    final sent = await recordRequests(() async {
      try {
        await files.uploadBytes(1, Uint8List(FilesApi.maxUploadBytes + 1),
            filename: 'big.bin');
      } catch (error) {
        failure = error;
      }
    });

    expect(
      failure,
      isA<MoziaError>()
          .having((e) => e.code, 'code', 'PAYLOAD_TOO_LARGE')
          .having((e) => e.status, 'status', 0),
    );
    expect(sent, isEmpty);
  });

  test('an XFile over 50 MiB is refused from its length, before it is read',
      () async {
    Object? failure;
    final sent = await recordRequests(() async {
      try {
        await files.upload(
          1,
          XFile.fromData(Uint8List(FilesApi.maxUploadBytes + 1),
              name: 'big.bin'),
        );
      } catch (error) {
        failure = error;
      }
    });

    expect(failure,
        isA<MoziaError>().having((e) => e.code, 'code', 'PAYLOAD_TOO_LARGE'));
    expect(sent, isEmpty);
  });

  test('exactly 50 MiB is allowed', () async {
    final sent = await recordRequests(() async {
      await files.uploadBytes(1, Uint8List(FilesApi.maxUploadBytes));
    });

    expect(sent, hasLength(1));
  });
}

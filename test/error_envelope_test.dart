// Core's error envelope is `{success:false, message, code, errors?}` with `Retry-After`
// on 429. Whatever a server or a proxy in front of it actually sends, decoding the error
// must never throw from inside the error path.
import 'package:http/http.dart' as http;
import 'package:mozia_flutter/mozia_flutter.dart';
import 'package:mozia_flutter/src/client.dart' show decodeResponse;
import 'package:test/test.dart';

void main() {
  group('MoziaError.fromResponse', () {
    test('reads status, message, code and validation errors', () {
      final error = MoziaError.fromResponse(http.Response(
        '{"success":false,"message":"The given data was invalid.",'
        '"code":"VALIDATION_ERROR","errors":{"email":["taken"]}}',
        422,
      ));

      expect(error.status, 422);
      expect(error.message, 'The given data was invalid.');
      expect(error.code, 'VALIDATION_ERROR');
      expect(error.errors, <String, List<String>>{
        'email': <String>['taken'],
      });
      expect(error.retryAfter, isNull);
    });

    test('a non-string message or code does not crash the error path', () {
      final error = MoziaError.fromResponse(
        http.Response('{"message":42,"code":["X"]}', 500),
      );

      expect(error.status, 500);
      expect(error.message, 'Request failed: 500');
      expect(error.code, isNull);
    });

    test('a null message falls back to the status', () {
      final error = MoziaError.fromResponse(
        http.Response('{"message":null,"code":"SERVER_ERROR"}', 500),
      );

      expect(error.message, 'Request failed: 500');
      expect(error.code, 'SERVER_ERROR');
    });

    test('a code-less 500 (Core\'s generic Server Error) is a typed error', () {
      final error = MoziaError.fromResponse(
        http.Response('{"message":"Server Error"}', 500),
      );

      expect(error.status, 500);
      expect(error.message, 'Server Error');
      expect(error.code, isNull);
      expect(error.errors, isEmpty);
    });

    test('a non-JSON body (an HTML error page) is still a typed error', () {
      final error = MoziaError.fromResponse(
        http.Response('<html><body>Bad Gateway</body></html>', 502),
      );

      expect(error.status, 502);
      expect(error.message, 'Request failed: 502');
      expect(error.code, isNull);
    });

    test('a JSON array body is still a typed error', () {
      final error = MoziaError.fromResponse(http.Response('[1,2]', 400));

      expect(error.status, 400);
      expect(error.message, 'Request failed: 400');
    });

    test('a code-less 409 falls back to CONFLICT', () {
      final empty = MoziaError.fromResponse(http.Response('', 409));
      final html = MoziaError.fromResponse(
        http.Response('<html><body>Conflict</body></html>', 409),
      );

      expect(empty.status, 409);
      expect(empty.code, 'CONFLICT');
      expect(html.code, 'CONFLICT');
    });

    test('a 409 with an empty code falls back to CONFLICT', () {
      final error = MoziaError.fromResponse(http.Response(
        '{"success":false,"message":"Conflict.","code":""}',
        409,
      ));

      expect(error.code, 'CONFLICT');
      expect(error.message, 'Conflict.');
    });

    test('a 409 with a body code keeps it', () {
      final error = MoziaError.fromResponse(http.Response(
        '{"success":false,"message":"Record is still referenced.",'
        '"code":"RELATION_DELETE_RESTRICTED"}',
        409,
      ));

      expect(error.code, 'RELATION_DELETE_RESTRICTED');
      expect(error.message, 'Record is still referenced.');
    });

    test('Retry-After in seconds is exposed on a 429', () {
      final error = MoziaError.fromResponse(http.Response(
        '{"success":false,"message":"Too Many Attempts.","code":"RATE_LIMIT"}',
        429,
        headers: <String, String>{'retry-after': '17'},
      ));

      expect(error.status, 429);
      expect(error.code, 'RATE_LIMIT');
      expect(error.retryAfter, const Duration(seconds: 17));
    });

    test('an HTTP-date Retry-After is exposed as a non-negative delay', () {
      final error = MoziaError.fromResponse(http.Response(
        '{"message":"slow down"}',
        429,
        headers: <String, String>{
          'retry-after': 'Wed, 21 Oct 2015 07:28:00 GMT',
        },
      ));

      expect(error.retryAfter, Duration.zero);
    });

    test('an unparseable Retry-After is ignored', () {
      final error = MoziaError.fromResponse(http.Response(
        '{"message":"slow down"}',
        429,
        headers: <String, String>{'retry-after': 'soon'},
      ));

      expect(error.retryAfter, isNull);
    });
  });

  group('decodeResponse', () {
    test('a 2xx body that is not JSON is a typed error, not a FormatException',
        () {
      expect(
        () => decodeResponse(http.Response('<html>ok</html>', 200)),
        throwsA(isA<MoziaError>()
            .having((e) => e.status, 'status', 200)
            .having((e) => e.code, 'code', 'INVALID_RESPONSE')),
      );
    });

    test('an empty 2xx body decodes to an empty map', () {
      expect(decodeResponse(http.Response('', 204)), isEmpty);
    });
  });
}

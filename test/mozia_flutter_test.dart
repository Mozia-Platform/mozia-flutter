import 'dart:convert';

import 'package:mozia_flutter/mozia_flutter.dart';
// Internal helpers: deliberately not exported from the public barrel.
import 'package:mozia_flutter/src/client.dart' show appPath, moziaUri;
import 'package:test/test.dart';

void main() {
  group('MoziaConfig', () {
    test('trims a trailing slash from the base url', () {
      const config = MoziaConfig(
        serverURL: 'https://example.com/',
        appKey: 'test-key',
      );

      expect(config.baseUrl, 'https://example.com');
    });
  });

  group('appPath', () {
    test('builds an app-scoped API path', () {
      expect(appPath(12, '/records'), '/api/apps/12/records');
      expect(appPath('12', '/auth/login'), '/api/apps/12/auth/login');
    });

    // Core binds {app} by numeric id; a non-numeric id reaches the database and answers
    // 500 {"message":"Server Error"} with no code. Refused locally instead.
    for (final bad in <Object>['my-app', '', '12a', '1/2', -1, 0, 1.5]) {
      test('refuses the app id ${jsonEncode(bad.toString())} locally', () {
        expect(
          () => appPath(bad, '/records'),
          throwsA(isA<MoziaError>()
              .having((e) => e.code, 'code', 'INVALID_ARGUMENT')
              .having((e) => e.status, 'status', 0)),
        );
      });
    }
  });

  group('moziaUri', () {
    test('keeps a path prefix in serverURL', () {
      const config = MoziaConfig(
        serverURL: 'https://example.com/mozia/',
        appKey: 'test-key',
      );

      expect(
        moziaUri(config, appPath(3, '/records')).toString(),
        'https://example.com/mozia/api/apps/3/records',
      );
    });

    test('works without a path prefix', () {
      const config = MoziaConfig(
        serverURL: 'http://127.0.0.1:8000',
        appKey: 'test-key',
      );

      expect(
        moziaUri(config, '/api/apps/1/files', {'limit': '5'}).toString(),
        'http://127.0.0.1:8000/api/apps/1/files?limit=5',
      );
    });

    test('encodes reserved and non-ASCII query values', () {
      const config = MoziaConfig(
        serverURL: 'https://example.com/base',
        appKey: 'test-key',
      );

      final uri = moziaUri(config, '/api/apps/1/collections/2/records', {
        'where': '{"title":"مرحبا & a=b?#"}',
      });

      expect(uri.path, '/base/api/apps/1/collections/2/records');
      expect(uri.queryParameters['where'], '{"title":"مرحبا & a=b?#"}');
      expect(uri.query, isNot(contains('&a=b')));
    });
  });

  group('Mozia', () {
    test('withSession returns a client with the new token', () {
      final original = Mozia(
        config: MoziaConfig(
          serverURL: 'https://example.com',
          appKey: 'test-key',
          reverbHost: 'ws.example.com',
        ),
      );

      final sessionClient = original.withSession('session-token');

      expect(sessionClient.config.sessionToken, 'session-token');
      expect(sessionClient.config.appKey, 'test-key');
      expect(sessionClient.config.baseUrl, 'https://example.com');
      expect(sessionClient.config.reverbHost, 'ws.example.com');
    });
  });

  group('MoziaLiveQueryEvent', () {
    test('parses a safe removal payload without ACL internals', () {
      final event = MoziaLiveQueryEvent.fromJson(6, <String, dynamic>{
        'subscription_id': 'sub-safe',
        'type': 'record.removed',
        'collection_id': 4,
        'record': <String, dynamic>{'id': 9},
        'timestamp': '2026-10-26T12:00:00Z',
      });

      expect(event.type, 'record.removed');
      expect(event.record.id, 9);
      expect(event.record.data, isEmpty);
      expect(event.record.acl, isNull);
    });
  });
}

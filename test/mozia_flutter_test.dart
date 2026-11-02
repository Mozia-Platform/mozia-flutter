import 'package:mozia_flutter/mozia_flutter.dart';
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
      expect(appPath('my-app', '/auth/login'), '/api/apps/my-app/auth/login');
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

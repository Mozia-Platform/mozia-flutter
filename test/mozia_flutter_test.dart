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
      const original = Mozia(
        config: MoziaConfig(
          serverURL: 'https://example.com',
          appKey: 'test-key',
        ),
      );

      final sessionClient = original.withSession('session-token');

      expect(sessionClient.config.sessionToken, 'session-token');
      expect(sessionClient.config.appKey, 'test-key');
      expect(sessionClient.config.baseUrl, 'https://example.com');
    });
  });
}

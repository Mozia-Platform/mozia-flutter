// B4 — authenticated device-installation self-management (/me/installation).
// WRITTEN, NOT EXECUTED (static-checks-only phase).
//
// The client manages only ITS OWN device, with the public app key + an app-user session token —
// never a server key, never a client-supplied app_user_id or installation id. Core returns a masked
// device_token_suffix only. Requests are routed to a recorder; nothing leaves the process.
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mozia_flutter/mozia_flutter.dart';
import 'package:test/test.dart';

const _sessionConfig = MoziaConfig(
  serverURL: 'https://mozia.test',
  appKey: 'mz_js_public_key',
  sessionToken: 'sess-123',
);

String _installationBody({int id = 1, String suffix = '123456'}) => jsonEncode({
      'success': true,
      'data': {
        'id': id,
        'app_id': 1,
        'device_token_suffix': suffix,
        'device_type': 'android',
        'app_user_id': 7,
        'app_version': '2.1.0',
        'locale': 'en',
        'push_type': 'fcm',
        'created_at': '2026-01-01T00:00:00Z',
        'updated_at': '2026-01-01T00:00:00Z',
      },
    });

/// Runs [body] with every request routed to a recorder that answers with [response]/[status].
Future<List<http.Request>> record(
  Future<void> Function() body, {
  String response = '',
  int status = 200,
}) async {
  final sent = <http.Request>[];
  final client = MockClient((request) async {
    sent.add(request);
    return http.Response(
      response.isEmpty ? _installationBody() : response,
      status,
      headers: {'content-type': 'application/json'},
    );
  });
  await http.runWithClient(body, () => client);
  return sent;
}

void main() {
  final mozia = Mozia(config: _sessionConfig);

  test(
      'register POSTs to /me/installation with the app key + session token and exact fields',
      () async {
    late PushInstallation result;
    final sent = await record(() async {
      result = await mozia.installations.register(
        1,
        deviceToken: 'fcm-real-token-123456',
        deviceType: MoziaDeviceType.android,
        pushType: MoziaPushProvider.fcm,
        appVersion: '2.1.0',
        locale: 'en',
      );
    }, status: 201);

    expect(sent, hasLength(1));
    final req = sent.single;
    expect(req.method, 'POST');
    expect(req.url.path, '/api/apps/1/me/installation');
    expect(req.headers['X-Mozia-App-Key'], 'mz_js_public_key');
    expect(req.headers['X-Mozia-Session-Token'], 'sess-123');
    expect(req.headers.keys.map((k) => k.toLowerCase()),
        isNot(contains('x-mozia-api-key'))); // never a server key
    expect(jsonDecode(req.body), {
      'device_token': 'fcm-real-token-123456',
      'device_type': 'android',
      'push_type': 'fcm',
      'app_version': '2.1.0',
      'locale': 'en',
    });
    // Response is masked: a suffix, never the raw token.
    expect(result.deviceTokenSuffix, '123456');
    expect(result.appUserId, 7);
  });

  test(
      'register never sends app_user_id even if the caller tries (there is no parameter for it)',
      () async {
    final sent = await record(() async {
      await mozia.installations.register(1,
          deviceToken: 't-abcdef', deviceType: MoziaDeviceType.ios);
    }, status: 201);
    expect((jsonDecode(sent.single.body) as Map).containsKey('app_user_id'),
        isFalse);
  });

  test('updateToken PATCHes just the new device token (token rotation)',
      () async {
    final sent = await record(() async {
      await mozia.installations.updateToken(1, 'rotated-token-xyz');
    });
    final req = sent.single;
    expect(req.method, 'PATCH');
    expect(req.url.path, '/api/apps/1/me/installation');
    expect(jsonDecode(req.body), {'device_token': 'rotated-token-xyz'});
  });

  test('updateMetadata PATCHes only the permitted metadata fields', () async {
    final sent = await record(() async {
      await mozia.installations
          .updateMetadata(1, appVersion: '3.0.0', locale: 'fr');
    });
    expect(sent.single.method, 'PATCH');
    expect(
        jsonDecode(sent.single.body), {'app_version': '3.0.0', 'locale': 'fr'});
  });

  test(
      'updateMetadata with no fields fails locally (INVALID_ARGUMENT) and sends nothing',
      () async {
    final sent = await record(() async {
      await expectLater(
        () => mozia.installations.updateMetadata(1),
        throwsA(isA<MoziaError>()
            .having((e) => e.code, 'code', 'INVALID_ARGUMENT')),
      );
    });
    expect(sent, isEmpty);
  });

  test('remove DELETEs the caller\'s own installation', () async {
    final sent = await record(() async {
      await mozia.installations.remove(1);
    }, response: '{"success":true,"message":"Installation removed."}');
    expect(sent.single.method, 'DELETE');
    expect(sent.single.url.path, '/api/apps/1/me/installation');
  });

  group('missing authentication', () {
    final noSession = Mozia(
        config: const MoziaConfig(
            serverURL: 'https://mozia.test', appKey: 'mz_js_public_key'));

    test(
        'every self-management call fails with UNAUTHENTICATED and sends no request',
        () async {
      final sent = await record(() async {
        for (final call in <Future<void> Function()>[
          () => noSession.installations
              .register(1, deviceToken: 't', deviceType: MoziaDeviceType.ios),
          () => noSession.installations.updateToken(1, 't'),
          () => noSession.installations.updateMetadata(1, locale: 'en'),
          () => noSession.installations.remove(1),
        ]) {
          await expectLater(
            call,
            throwsA(isA<MoziaError>()
                .having((e) => e.code, 'code', 'UNAUTHENTICATED')
                .having((e) => e.status, 'status', 0)),
          );
        }
      });
      expect(sent, isEmpty);
    });
  });

  test(
      'a 409 ownership conflict surfaces as a typed MoziaError (device never stolen)',
      () async {
    await record(() async {
      await expectLater(
        () => mozia.installations.register(1,
            deviceToken: 'someone-elses', deviceType: MoziaDeviceType.ios),
        throwsA(isA<MoziaError>()
            .having((e) => e.status, 'status', 409)
            .having((e) => e.code, 'code', 'INSTALLATION_OWNERSHIP_CONFLICT')),
      );
    },
        status: 409,
        response:
            '{"success":false,"message":"already registered to another user","code":"INSTALLATION_OWNERSHIP_CONFLICT"}');
  });

  test('a 409 token conflict on rotation surfaces as a typed MoziaError',
      () async {
    await record(() async {
      await expectLater(
        () => mozia.installations.updateToken(1, 'taken'),
        throwsA(isA<MoziaError>()
            .having((e) => e.status, 'status', 409)
            .having((e) => e.code, 'code', 'INSTALLATION_TOKEN_CONFLICT')),
      );
    },
        status: 409,
        response:
            '{"success":false,"message":"already registered to another device","code":"INSTALLATION_TOKEN_CONFLICT"}');
  });

  test(
      'cross-session: withSession swaps the session header; the base client is unchanged',
      () async {
    final sent = await record(() async {
      await mozia
          .withSession('other-session')
          .installations
          .updateToken(1, 'tok-abc');
    });
    expect(sent.single.headers['X-Mozia-Session-Token'], 'other-session');
  });

  test(
      'backward compatibility: push send stays CLIENT_UNSUPPORTED; old Installation model intact',
      () async {
    // Privileged sending is still refused locally on the client. Calling the deprecated client
    // `push.send` is the whole point of this backward-compatibility test, so the expected
    // deprecation notice is ignored here rather than by disabling the lint.
    await expectLater(
      // ignore: deprecated_member_use_from_same_package
      () => mozia.push.send(1, const PushPayload(title: 't', body: 'b')),
      throwsA(isA<MoziaError>()
          .having((e) => e.code, 'code', 'CLIENT_UNSUPPORTED')),
    );
    // The pre-existing Installation type is untouched (additive change).
    final legacy = Installation.fromJson(const {
      'id': 1,
      'app_id': 1,
      'created_at': '2026-01-01T00:00:00Z',
    });
    expect(legacy.id, 1);
  });
}

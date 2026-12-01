// B4 — Flutter push-token lifecycle (MoziaPushTokenManager).
// WRITTEN, NOT EXECUTED (static-checks-only phase).
//
// Coordinates an async device token with an async app-user session, with no server key, so a stale
// callback can never bind a token to the wrong session. A real Mozia client talks to a recording
// MockClient; nothing leaves the process.
import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mozia_flutter/mozia_flutter.dart';
import 'package:test/test.dart';

Mozia clientWithSession(String? session) => Mozia(
      config: MoziaConfig(
        serverURL: 'https://mozia.test',
        appKey: 'mz_js_public_key',
        sessionToken: session,
      ),
    );

Future<void> pump() => Future<void>.delayed(Duration.zero);

/// A recording MockClient with knobs for the concurrency/error tests.
class Recorder {
  Recorder({
    this.gatePost,
    this.postStatus = 201,
    this.postBody,
    this.idBySession = const {},
    this.flakyFirstPost = false,
  });

  final List<http.Request> sent = <http.Request>[];
  final Completer<void>? gatePost;
  final int postStatus;
  final String? postBody;
  final Map<String, int> idBySession;
  final bool flakyFirstPost;
  int _postCount = 0;

  List<http.Request> get posts =>
      sent.where((r) => r.method == 'POST').toList();
  List<http.Request> get patches =>
      sent.where((r) => r.method == 'PATCH').toList();

  http.Client client() => MockClient((request) async {
        sent.add(request);
        if (gatePost != null && request.method == 'POST') {
          await gatePost!.future;
        }
        if (request.method == 'DELETE') {
          return http.Response('{"success":true,"message":"removed"}', 200,
              headers: {'content-type': 'application/json'});
        }
        if (request.method == 'POST') {
          _postCount++;
          if (flakyFirstPost && _postCount == 1) {
            return http.Response(
                '{"success":false,"message":"boom","code":"SERVER_ERROR"}', 500,
                headers: {'content-type': 'application/json'});
          }
          if (postStatus >= 400) {
            return http.Response(postBody ?? '{"success":false}', postStatus,
                headers: {'content-type': 'application/json'});
          }
        }
        final session = request.headers['X-Mozia-Session-Token'] ?? '';
        final id = idBySession[session] ?? 1;
        final status = request.method == 'POST' ? 201 : 200;
        return http.Response(
          jsonEncode({
            'success': true,
            'data': {
              'id': id,
              'app_id': 1,
              'device_token_suffix': 'abcdef',
              'device_type': 'ios',
            }
          }),
          status,
          headers: {'content-type': 'application/json'},
        );
      });
}

MoziaPushTokenManager manager() => MoziaPushTokenManager(
      appId: 1,
      deviceType: MoziaDeviceType.android,
      pushType: MoziaPushProvider.fcm,
    );

void main() {
  test('registers once a session and a token are both present', () async {
    final rec = Recorder();
    final m = manager();
    await http.runWithClient(() async {
      m.setToken('fcm-token-123456');
      m.setClient(clientWithSession('sess-a'));
      await m.whenIdle();
    }, rec.client);

    expect(rec.posts, hasLength(1));
    expect(rec.posts.single.url.path, '/api/apps/1/me/installation');
    expect(
        jsonDecode(rec.posts.single.body)['device_token'], 'fcm-token-123456');
    expect(m.isRegistered, isTrue);
    expect(m.state.status, MoziaPushRegistrationStatus.registered);
    m.dispose();
  });

  test(
      'a token obtained before authentication is held and registered after login',
      () async {
    final rec = Recorder();
    final m = manager();
    await http.runWithClient(() async {
      m.setToken('early-token');
      await m.whenIdle();
      expect(rec.sent, isEmpty); // nothing without a session
      m.setClient(clientWithSession('sess-a'));
      await m.whenIdle();
    }, rec.client);
    expect(rec.posts, hasLength(1));
    m.dispose();
  });

  test(
      'a token refresh within the same session rotates in place (PATCH), not a 2nd register',
      () async {
    final rec = Recorder();
    final m = manager();
    await http.runWithClient(() async {
      m.setToken('old-token');
      m.setClient(clientWithSession('sess-a'));
      await m.whenIdle();
      m.setToken('new-token');
      await m.whenIdle();
    }, rec.client);
    expect(rec.posts, hasLength(1));
    expect(rec.patches, hasLength(1));
    expect(jsonDecode(rec.patches.single.body)['device_token'], 'new-token');
    m.dispose();
  });

  test(
      'account switch: a new session (new client) registers afresh rather than rotating',
      () async {
    final rec = Recorder();
    final m = manager();
    await http.runWithClient(() async {
      m.setToken('shared-token');
      m.setClient(clientWithSession('sess-a'));
      await m.whenIdle();
      m.setClient(clientWithSession('sess-b'));
      await m.whenIdle();
    }, rec.client);
    expect(rec.posts, hasLength(2));
    expect(rec.patches, isEmpty);
    expect(rec.posts[0].headers['X-Mozia-Session-Token'], 'sess-a');
    expect(rec.posts[1].headers['X-Mozia-Session-Token'], 'sess-b');
    m.dispose();
  });

  test(
      'remove() performs logout cleanup (DELETE) and is a no-op without a session',
      () async {
    final rec = Recorder();
    final m = manager();
    await http.runWithClient(() async {
      m.setToken('tok');
      m.setClient(clientWithSession('sess-a'));
      await m.whenIdle();
      await m.remove();
    }, rec.client);
    expect(rec.sent.where((r) => r.method == 'DELETE'), hasLength(1));
    expect(m.isRegistered, isFalse);

    final rec2 = Recorder();
    final m2 = manager();
    await http.runWithClient(() async {
      await m2.remove(); // no client at all
    }, rec2.client);
    expect(rec2.sent, isEmpty);
    m.dispose();
    m2.dispose();
  });

  test(
      'missing authentication: a no-session client issues no request and stays idle',
      () async {
    final rec = Recorder();
    final m = manager();
    await http.runWithClient(() async {
      m.setToken('tok');
      m.setClient(clientWithSession(null)); // logged out
      await m.whenIdle();
    }, rec.client);
    expect(rec.sent, isEmpty);
    expect(m.state.status, MoziaPushRegistrationStatus.idle);
    m.dispose();
  });

  test(
      'a 409 ownership conflict surfaces through the state (failed), not a silent success',
      () async {
    final rec = Recorder(
      postStatus: 409,
      postBody:
          '{"success":false,"message":"owned by another user","code":"INSTALLATION_OWNERSHIP_CONFLICT"}',
    );
    final m = manager();
    await http.runWithClient(() async {
      m.setToken('someone-elses');
      m.setClient(clientWithSession('sess-a'));
      await m.whenIdle();
    }, rec.client);
    expect(m.state.status, MoziaPushRegistrationStatus.failed);
    expect(m.state.error?.code, 'INSTALLATION_OWNERSHIP_CONFLICT');
    expect(m.isRegistered, isFalse);
    m.dispose();
  });

  test(
      'a stale in-flight registration is discarded when the session changes mid-flight',
      () async {
    final gate = Completer<void>();
    final rec =
        Recorder(gatePost: gate, idBySession: {'sess-a': 99, 'sess-b': 1});
    final m = manager();
    await http.runWithClient(() async {
      m.setToken('tok');
      m.setClient(clientWithSession('sess-a')); // register(a) begins...
      await pump(); // ...and reaches the in-flight await
      m.setClient(
          clientWithSession('sess-b')); // session switches before a resolves
      gate.complete(); // a resolves late (discarded), then b registers
      await m.whenIdle();
    }, rec.client);
    expect(rec.posts, hasLength(2));
    // The device is registered against B exactly once; A's late id 99 was discarded.
    expect(m.state.status, MoziaPushRegistrationStatus.registered);
    expect(m.state.installation?.id, 1);
    m.dispose();
  });

  test(
      'a token refresh during an in-flight registration rotates in place (no duplicate row)',
      () async {
    final gate = Completer<void>();
    final rec = Recorder(gatePost: gate);
    final m = manager();
    await http.runWithClient(() async {
      m.setClient(clientWithSession('sess-a'));
      m.setToken('rapid-1'); // register(rapid-1) begins...
      await pump(); // ...and is in flight
      m.setToken('rapid-2'); // a second refresh arrives while rapid-1 registers
      gate.complete();
      await m.whenIdle();
    }, rec.client);
    expect(rec.posts, hasLength(1));
    expect(jsonDecode(rec.posts.single.body)['device_token'], 'rapid-1');
    expect(rec.patches, hasLength(1));
    expect(jsonDecode(rec.patches.single.body)['device_token'], 'rapid-2');
    expect(m.currentToken, 'rapid-2');
    m.dispose();
  });

  test('retry() re-attempts after a failure and reaches registered', () async {
    final rec = Recorder(flakyFirstPost: true); // first POST 500, then success
    final m = manager();
    await http.runWithClient(() async {
      m.setToken('tok');
      m.setClient(clientWithSession('sess-a'));
      await m.whenIdle();
      expect(m.state.status, MoziaPushRegistrationStatus.failed);
      m.retry();
      await m.whenIdle();
    }, rec.client);
    expect(rec.posts, hasLength(2));
    expect(m.state.status, MoziaPushRegistrationStatus.registered);
    m.dispose();
  });

  test('after dispose the manager ignores further calls and sends nothing',
      () async {
    final rec = Recorder();
    final m = manager();
    m.dispose();
    await http.runWithClient(() async {
      m.setToken('tok');
      m.setClient(clientWithSession('sess-a'));
      await m.whenIdle();
    }, rec.client);
    expect(rec.sent, isEmpty);
  });

  test('registration state changes are observable on the states stream',
      () async {
    final rec = Recorder();
    final m = manager();
    final seen = <MoziaPushRegistrationStatus>[];
    final sub = m.states.listen((s) => seen.add(s.status));
    await http.runWithClient(() async {
      m.setToken('tok');
      m.setClient(clientWithSession('sess-a'));
      await m.whenIdle();
    }, rec.client);
    await pump();
    expect(seen, contains(MoziaPushRegistrationStatus.registering));
    expect(seen.last, MoziaPushRegistrationStatus.registered);
    await sub.cancel();
    m.dispose();
  });
}

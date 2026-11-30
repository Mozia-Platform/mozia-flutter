// LIVE integration against a running Mozia Core 1.0 or 1.1 (PostgreSQL + Reverb). Real HTTP and
// a real WebSocket; nothing is mocked.
//
// Skipped unless MOZIA_LIVE_PROVISION is set, so `flutter test` stays offline and
// deterministic. The suite does NOT create its own operator: Core disables dashboard
// registration by default, so the app, its client key and its collections are provisioned
// beforehand (by an operator, `mozia:bootstrap-admin`, or a disposable instance) and
// handed over as JSON:
//
//   MOZIA_LIVE_PROVISION    path to {"base", "appId", "clientKey",
//                           "collections": {"notes": <id>, "vault": <id>, "dropbox": <id>}}
//                           `notes`: fields title:string, count:number, flag:boolean, with
//                           app-user create/read/update/delete granted.
//                           `vault`: no app-user permissions (server-only).
//                           `dropbox`: app-user create/update but NOT read (the collection
//                           gate), so a write comes back as a receipt. Optional: the receipt
//                           case skips when it is absent.
//   MOZIA_LIVE_PROVISION_B  optional second app (same shape, `notes` only) for the
//                           cross-app isolation checks.
//   MOZIA_LIVE_REVERB_KEY / MOZIA_LIVE_REVERB_PORT / MOZIA_LIVE_REVERB_HOST (default
//                           127.0.0.1)  the deployment's Reverb settings.
//   MOZIA_LIVE_REVERB_STOP / MOZIA_LIVE_REVERB_START  optional shell commands; when both
//                           are set the reconnect test stops and restarts Reverb.
//   MOZIA_LIVE_EXPECT_REALTIME_UNAVAILABLE=1  run (alone, --plain-name) against a
//                           deployment with BROADCAST_CONNECTION=null.
//
// Only the client key is used. A server (REST) key never goes through this SDK.
//
// Run: MOZIA_LIVE_PROVISION=prov.json ... flutter test test/live
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:mozia_flutter/mozia_flutter.dart';
import 'package:test/test.dart';

Map<String, dynamic>? _readProvision(String variable) {
  final path = Platform.environment[variable] ?? '';
  if (path.isEmpty) return null;
  return jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;
}

TypeMatcher<MoziaError> _moziaError({Object? status, Object? code}) {
  var matcher = isA<MoziaError>();
  if (status != null)
    matcher = matcher.having((e) => e.status, 'status', status);
  if (code != null) matcher = matcher.having((e) => e.code, 'code', code);
  return matcher;
}

Future<void> _eventually(bool Function() condition, String what,
    {Duration timeout = const Duration(seconds: 20)}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('timed out after $timeout waiting for $what');
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

Future<void> _shell(String command) async {
  final result = await Process.run('bash', ['-c', command]);
  if (result.exitCode != 0) {
    fail('`$command` exited ${result.exitCode}: ${result.stderr}');
  }
}

void main() {
  final prov = _readProvision('MOZIA_LIVE_PROVISION');

  if (prov == null) {
    test('live integration', () {}, skip: 'MOZIA_LIVE_PROVISION is not set');
    return;
  }

  final provB = _readProvision('MOZIA_LIVE_PROVISION_B');
  final env = Platform.environment;
  final baseUrl = env['MOZIA_LIVE_URL'] ?? prov['base'] as String;
  final appId = prov['appId'] as int;
  final clientKey = prov['clientKey'] as String;
  final collections = (prov['collections'] as Map).cast<String, dynamic>();
  final notesId = collections['notes'] as int;
  final vaultId = collections['vault'] as int;
  final dropboxId = collections['dropbox'] as int?;
  final reverbKey = env['MOZIA_LIVE_REVERB_KEY'];
  final reverbPort = int.tryParse(env['MOZIA_LIVE_REVERB_PORT'] ?? '');
  final reverbHost = env['MOZIA_LIVE_REVERB_HOST'] ?? '127.0.0.1';

  final config = MoziaConfig(
    serverURL: baseUrl,
    appKey: clientKey,
    reverbKey: reverbKey,
    reverbHost: reverbHost,
    reverbPort: reverbPort,
    reverbSecure: false,
  );
  final anon = Mozia(config: config);
  final stamp = DateTime.now().microsecondsSinceEpoch;
  // Every record this run writes carries a count in [marker, marker + 99], so queries
  // and realtime filters see only this run's rows even on a reused database.
  final marker = 1000000 + Random().nextInt(800000000) * 100;

  late Mozia alice;
  late Mozia bob;
  late int aliceId;

  Future<AuthResponse> signup(String who) => anon.auth.signup(
        appId,
        SignupParams(
          name: 'Live $who',
          email: '$who$stamp@example.com',
          password: 'Password123!',
          passwordConfirmation: 'Password123!',
        ),
      );

  setUpAll(() async {
    final a = await signup('alice');
    alice = anon.withSession(a.data.sessionToken);
    aliceId = a.data.user.id;
    final b = await signup('bob');
    bob = anon.withSession(b.data.sessionToken);
  });

  group('init and auth', () {
    test('signup returns a session; me() resolves the same user', () async {
      final me = await alice.auth.me(appId);
      expect(me.user.id, aliceId);
      expect(me.user.email, 'alice$stamp@example.com');
    });

    test('login with the right password returns a new working session',
        () async {
      final res = await anon.auth.login(
        appId,
        LoginParams(email: 'alice$stamp@example.com', password: 'Password123!'),
      );
      expect(res.data.sessionToken, isNotEmpty);
      expect(res.data.user.id, aliceId);
      final me = await anon.withSession(res.data.sessionToken).auth.me(appId);
      expect(me.user.id, aliceId);
    });

    test('a wrong password is a typed 4xx, not a crash or a 500', () async {
      await expectLater(
        anon.auth.login(
          appId,
          LoginParams(email: 'alice$stamp@example.com', password: 'wrong-pass'),
        ),
        throwsA(isA<MoziaError>()
            .having((e) => e.status, 'status', inInclusiveRange(400, 499))),
      );
    });

    test('a signup that fails validation carries Core\'s field errors',
        () async {
      await expectLater(
        anon.auth.signup(
          appId,
          SignupParams(
            name: 'Mismatch',
            email: 'mismatch$stamp@example.com',
            password: 'Password123!',
            passwordConfirmation: 'Different123!',
          ),
        ),
        throwsA(_moziaError(status: 422, code: 'VALIDATION_ERROR')
            .having((e) => e.errors?.keys, 'errors', contains('password'))),
      );
    });

    test('an invalid app key is 401 UNAUTHENTICATED', () async {
      final bogus = Mozia(
          config: MoziaConfig(serverURL: baseUrl, appKey: 'mz_not_a_real_key'));
      await expectLater(
        bogus.records.query(appId, notesId),
        throwsA(_moziaError(status: 401, code: 'UNAUTHENTICATED')),
      );
    });

    test('an invalid session token is 401', () async {
      await expectLater(
        anon.withSession('not-a-session').auth.me(appId),
        throwsA(_moziaError(status: 401)),
      );
    });

    test('logout revokes the session token', () async {
      final res = await signup('carol');
      final carol = anon.withSession(res.data.sessionToken);
      expect((await carol.auth.me(appId)).user.id, res.data.user.id);

      final out = await carol.auth.logout(appId);
      expect(out.success, isTrue);

      await expectLater(
        carol.auth.me(appId),
        throwsA(_moziaError(status: 401)),
      );
    });
  });

  group('access control', () {
    test('a server-only collection is closed to an app user', () async {
      await expectLater(
        alice.records.query(appId, vaultId),
        throwsA(isA<MoziaError>()
            .having((e) => e.status, 'status', anyOf(403, 404))),
      );
      await expectLater(
        alice.records.create(appId, vaultId, {'title': 'nope'}),
        throwsA(isA<MoziaError>()
            .having((e) => e.status, 'status', anyOf(403, 404))),
      );
    });

    test('a client key alone cannot write', () async {
      await expectLater(
        anon.records.create(appId, notesId, {'title': 'anon', 'count': marker}),
        throwsA(isA<MoziaError>()
            .having((e) => e.status, 'status', anyOf(401, 403))),
      );
    });

    test('a protected write returns a receipt the creator cannot read',
        () async {
      // dropbox lets app users create but never read (the collection gate), so Core 1.1.2
      // answers the write with a receipt — readable:false, the new id, and no data — instead
      // of a record the caller may not see. The SDK passes it through unchanged.
      final boxId = dropboxId;
      if (boxId == null) {
        markTestSkipped('provisioning has no dropbox collection');
        return;
      }
      final receipt =
          (await alice.records.create(appId, boxId, {'title': 'sealed'})).data;
      expect(receipt.readable, isFalse,
          reason: 'a write the caller cannot read is a receipt');
      expect(receipt.id, greaterThan(0),
          reason: 'the receipt still carries the new id');
      expect(receipt.data, isEmpty, reason: 'a receipt carries no data');
      // The gate also blocks reading the collection, confirming the body is genuinely withheld.
      await expectLater(
        alice.records.query(appId, boxId),
        throwsA(isA<MoziaError>()
            .having((e) => e.status, 'status', anyOf(403, 404))),
      );
    });

    test('an owner-scoped record is invisible to another app user', () async {
      final made = await alice.records
          .create(appId, notesId, {'title': 'private', 'count': marker + 90});
      addTearDown(() => alice.records.delete(appId, notesId, made.data.id));

      await expectLater(
        bob.records.get(appId, notesId, made.data.id),
        throwsA(isA<MoziaError>()
            .having((e) => e.status, 'status', anyOf(403, 404))),
      );
      final seen = await bob.records.query(
        appId,
        notesId,
        QueryParams(where: {'count': marker + 90}),
      );
      expect(seen.data, isEmpty);
    });

    test('an ACL grant on write makes the record readable by that user',
        () async {
      final bobId = (await bob.auth.me(appId)).user.id;
      final made = await alice.records.create(
        appId,
        notesId,
        {'title': 'shared', 'count': marker + 91},
        acl: {
          'read': {
            'app_users': [aliceId, bobId],
          },
          'write': {
            'app_users': [aliceId],
          },
        },
      );
      addTearDown(() => alice.records.delete(appId, notesId, made.data.id));

      final fetched = await bob.records.get(appId, notesId, made.data.id);
      expect(fetched.data.data['title'], 'shared');
      await expectLater(
        bob.records.update(appId, notesId, made.data.id, {'title': 'hijack'}),
        throwsA(isA<MoziaError>()
            .having((e) => e.status, 'status', anyOf(403, 404))),
      );
    });

    test('apps are isolated from each other', () async {
      if (provB == null) {
        markTestSkipped('MOZIA_LIVE_PROVISION_B is not set');
        return;
      }
      final appB = provB['appId'] as int;
      final notesB = (provB['collections'] as Map)['notes'] as int;

      // App A's session and key, aimed at app B.
      await expectLater(
        alice.records.query(appB, notesB),
        throwsA(isA<MoziaError>()
            .having((e) => e.status, 'status', anyOf(401, 403, 404))),
      );
      // App B's key with app A's session.
      final crossed = Mozia(
        config: MoziaConfig(
            serverURL: baseUrl, appKey: provB['clientKey'] as String),
      ).withSession(alice.config.sessionToken!);
      await expectLater(
        crossed.records.query(appB, notesB),
        throwsA(isA<MoziaError>()
            .having((e) => e.status, 'status', anyOf(401, 403, 404))),
      );
      // App B's key aimed at app A.
      await expectLater(
        Mozia(
          config: MoziaConfig(
              serverURL: baseUrl, appKey: provB['clientKey'] as String),
        ).records.query(appId, notesId),
        throwsA(isA<MoziaError>()
            .having((e) => e.status, 'status', anyOf(401, 403, 404))),
      );
    });
  });

  group('records', () {
    test('create, get, update, patch and delete round-trip', () async {
      final made = await alice.records.create(appId, notesId, {
        'title': 'alpha',
        'count': marker + 1,
        'flag': true,
      });
      final id = made.data.id;
      expect(made.data.appId, appId);
      expect(made.data.collectionId, notesId);
      expect(made.data.data['title'], 'alpha');

      final fetched = await alice.records.get(appId, notesId, id);
      expect(fetched.data.data, made.data.data);

      final updated = await alice.records.update(appId, notesId, id, {
        'title': 'beta',
        'count': marker + 1,
        'flag': false,
      });
      expect(updated.data.data['title'], 'beta');

      final patched =
          await alice.records.patch(appId, notesId, id, {'title': 'gamma'});
      expect(patched.data.data['title'], 'gamma');

      await alice.records.delete(appId, notesId, id);
      await expectLater(
        alice.records.get(appId, notesId, id),
        throwsA(_moziaError(status: 404, code: 'NOT_FOUND')),
      );
    });

    test('a value of the wrong type is a 422 with field errors', () async {
      await expectLater(
        alice.records
            .create(appId, notesId, {'title': 'bad', 'count': 'not a number'}),
        throwsA(_moziaError(status: 422, code: 'VALIDATION_ERROR')
            .having((e) => e.errors, 'errors', isNotEmpty)),
      );
    });

    test('a non-numeric app id is refused locally', () async {
      // Core binds {app} by numeric id and answers a code-less 500 for anything else.
      await expectLater(
        alice.records.query('not-an-id', notesId),
        throwsA(_moziaError(status: 0, code: 'INVALID_ARGUMENT')),
      );
    });

    test('a missing record is 404 NOT_FOUND', () async {
      await expectLater(
        alice.records.get(appId, notesId, 999999999),
        throwsA(_moziaError(status: 404, code: 'NOT_FOUND')),
      );
    });
  });

  group('queries', () {
    const arabic = 'مرحبا بالعالم';
    const reserved = 'a&b=c?d#e/f%g+h ;,';
    final base = marker + 10;
    final ids = <int>[];

    setUpAll(() async {
      final titles = ['one', arabic, reserved, 'four', 'five'];
      for (var i = 0; i < titles.length; i++) {
        final made = await alice.records.create(appId, notesId, {
          'title': titles[i],
          'count': base + i,
          'flag': i.isEven,
        });
        ids.add(made.data.id);
      }
    });

    tearDownAll(() async {
      for (final id in ids) {
        await alice.records.delete(appId, notesId, id);
      }
    });

    Map<String, dynamic> inRun() => {
          'count': {r'$gte': base, r'$lte': base + 4},
        };

    test('filters by range and sorts both ways', () async {
      final asc = await alice.records
          .query(appId, notesId, QueryParams(where: inRun(), order: 'count'));
      expect(asc.data.map((r) => r.data['count']),
          [base, base + 1, base + 2, base + 3, base + 4]);
      expect(asc.meta?.total, 5);

      final desc = await alice.records
          .query(appId, notesId, QueryParams(where: inRun(), order: '-count'));
      expect(desc.data.map((r) => r.data['count']).first, base + 4);
    });

    test('Arabic text round-trips and matches exactly', () async {
      final res = await alice.records.query(
        appId,
        notesId,
        QueryParams(where: {...inRun(), 'title': arabic}),
      );
      expect(res.data.single.data['title'], arabic);
    });

    test('reserved URL characters in a filter value are encoded', () async {
      final res = await alice.records.query(
        appId,
        notesId,
        QueryParams(where: {...inRun(), 'title': reserved}),
      );
      expect(res.data.single.data['title'], reserved);
    });

    test(r'$in and typed boolean equality', () async {
      final inRes = await alice.records.query(
        appId,
        notesId,
        QueryParams(where: {
          'count': {
            r'$in': [base + 1, base + 3],
          },
        }, order: 'count'),
      );
      expect(inRes.data.map((r) => r.data['count']), [base + 1, base + 3]);

      final flagged = await alice.records.query(
        appId,
        notesId,
        QueryParams(where: {...inRun(), 'flag': true}),
      );
      expect(flagged.data.map((r) => r.data['flag']).toSet(), {true});
      expect(flagged.data, hasLength(3));
    });

    test('cursor pagination walks every row once', () async {
      final seen = <int>[];
      String? cursor;
      var pages = 0;
      do {
        final page = await alice.records.query(
          appId,
          notesId,
          QueryParams(where: inRun(), order: 'count', limit: 2, cursor: cursor),
        );
        seen.addAll(page.data.map((r) => (r.data['count'] as num).toInt()));
        cursor = page.meta?.nextCursor;
        pages++;
      } while (cursor != null && pages < 10);

      expect(seen, [base, base + 1, base + 2, base + 3, base + 4]);
      expect(pages, 3);
    });

    test('skip/limit pagination and includeTotal=false', () async {
      final page = await alice.records.query(
        appId,
        notesId,
        QueryParams(where: inRun(), order: 'count', limit: 2, skip: 2),
      );
      expect(page.data.map((r) => r.data['count']), [base + 2, base + 3]);
      expect(page.meta?.total, 5);

      final noTotal = await alice.records.query(
        appId,
        notesId,
        QueryParams(where: inRun(), includeTotal: false),
      );
      expect(noTotal.meta?.total, isNull);
      expect(noTotal.data, hasLength(5));
    });

    test('an unknown operator is a 422', () async {
      await expectLater(
        alice.records.query(
          appId,
          notesId,
          const QueryParams(where: {
            'count': {r'$bogus': 1},
          }),
        ),
        throwsA(_moziaError(status: 422, code: 'VALIDATION_ERROR')),
      );
    });
  });

  group('files', () {
    test('upload, list, download the same bytes, and delete', () async {
      final bytes =
          Uint8List.fromList(utf8.encode('mozia flutter live $stamp مرحبا'));
      final up = await alice.files.uploadBytes(
        appId,
        bytes,
        filename: 'live-$stamp.txt',
        mimeType: 'text/plain',
      );
      expect(up.data.size, bytes.length);
      expect(up.data.filename, 'live-$stamp.txt');

      final listed = await alice.files.list(appId, limit: 100);
      expect(listed.data.map((f) => f.id), contains(up.data.id));

      final down = await alice.files.downloadBytes(appId, up.data.id);
      expect(down, bytes);

      await expectLater(
        bob.files.downloadBytes(appId, up.data.id),
        throwsA(_moziaError(status: 404)),
        reason: 'a file without an ACL is its uploader\'s',
      );

      await alice.files.delete(appId, up.data.id);
      await expectLater(
        alice.files.downloadBytes(appId, up.data.id),
        throwsA(_moziaError(status: 404)),
      );
    });

    test('an upload ACL grants another app user read access', () async {
      final bobId = (await bob.auth.me(appId)).user.id;
      final up = await alice.files.uploadBytes(
        appId,
        Uint8List.fromList([1, 2, 3, 4]),
        filename: 'shared-$stamp.bin',
        acl: {
          'read': {
            'app_users': [bobId],
          },
        },
      );
      addTearDown(() => alice.files.delete(appId, up.data.id));

      expect(await bob.files.downloadBytes(appId, up.data.id), [1, 2, 3, 4]);
    });
  });

  group('realtime', () {
    final realtimeConfigured = reverbKey != null && reverbPort != null;

    test('subscribe, receive created/updated/removed/deleted, unsubscribe',
        () async {
      if (!realtimeConfigured) {
        markTestSkipped('MOZIA_LIVE_REVERB_KEY / _PORT are not set');
        return;
      }
      final value = marker + 50;
      final events = <String>[];
      final errors = <Object>[];
      final sub = await alice.livequery.subscribe(
        appId,
        'notes',
        where: {'count': value},
        onError: (error, _) => errors.add(error),
      );
      final listener = sub.stream.listen(
        (event) => events.add('${event.type}:${event.record.data['title']}'),
      );

      final made = await alice.records
          .create(appId, notesId, {'title': 'rt-1', 'count': value});
      await _eventually(
          () => events.contains('record.created:rt-1'), 'record.created');

      await alice.records.update(
          appId, notesId, made.data.id, {'title': 'rt-2', 'count': value});
      await _eventually(
          () => events.contains('record.updated:rt-2'), 'record.updated');

      // Leaving the filter is a removal, not a deletion.
      await alice.records.update(
          appId, notesId, made.data.id, {'title': 'rt-3', 'count': value + 1});
      await _eventually(() => events.any((e) => e.startsWith('record.removed')),
          'record.removed');

      final second = await alice.records
          .create(appId, notesId, {'title': 'rt-4', 'count': value});
      await _eventually(() => events.contains('record.created:rt-4'),
          'second record.created');
      await alice.records.delete(appId, notesId, second.data.id);
      await _eventually(() => events.any((e) => e.startsWith('record.deleted')),
          'record.deleted');

      await sub.unsubscribe();
      await listener.cancel();
      final before = events.length;
      final after = await alice.records
          .create(appId, notesId, {'title': 'rt-5', 'count': value});
      await Future<void>.delayed(const Duration(seconds: 3));
      expect(events.length, before, reason: 'nothing after unsubscribe');
      expect(errors, isEmpty);

      await alice.records.delete(appId, notesId, after.data.id);
      await alice.records.delete(appId, notesId, made.data.id);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('another user\'s owner-scoped record is not delivered', () async {
      if (!realtimeConfigured) {
        markTestSkipped('MOZIA_LIVE_REVERB_KEY / _PORT are not set');
        return;
      }
      final value = marker + 60;
      final events = <String>[];
      final sub = await bob.livequery
          .subscribe(appId, 'notes', where: {'count': value});
      final listener = sub.stream.listen((e) => events.add(e.type));

      final mine = await bob.records
          .create(appId, notesId, {'title': 'b', 'count': value});
      await _eventually(() => events.contains('record.created'), 'own event');
      events.clear();

      final hers = await alice.records
          .create(appId, notesId, {'title': 'a', 'count': value});
      await Future<void>.delayed(const Duration(seconds: 3));
      expect(events, isEmpty, reason: 'alice\'s private record leaked to bob');

      await sub.unsubscribe();
      await listener.cancel();
      await bob.records.delete(appId, notesId, mine.data.id);
      await alice.records.delete(appId, notesId, hers.data.id);
    }, timeout: const Timeout(Duration(minutes: 1)));

    test('a server-only collection is refused (404)', () async {
      if (!realtimeConfigured) {
        markTestSkipped('MOZIA_LIVE_REVERB_KEY / _PORT are not set');
        return;
      }
      await expectLater(
        alice.livequery.subscribe(appId, 'vault'),
        throwsA(_moziaError(status: 404)),
      );
    });

    test('an invalid session is refused (401)', () async {
      if (!realtimeConfigured) {
        markTestSkipped('MOZIA_LIVE_REVERB_KEY / _PORT are not set');
        return;
      }
      await expectLater(
        anon.withSession('not-a-session').livequery.subscribe(appId, 'notes'),
        throwsA(_moziaError(status: 401)),
      );
    });

    test('a wrong Reverb key is a typed transport error', () async {
      if (!realtimeConfigured) {
        markTestSkipped('MOZIA_LIVE_REVERB_KEY / _PORT are not set');
        return;
      }
      final wrong = Mozia(config: config.copyWith(reverbKey: 'wrong-key'))
          .withSession(alice.config.sessionToken!);
      await expectLater(
        wrong.livequery
            .subscribe(appId, 'notes')
            .timeout(const Duration(seconds: 20)),
        throwsA(isA<MoziaError>().having(
            (e) => e.code,
            'code',
            anyOf(
                'REALTIME_TRANSPORT_ERROR', 'REALTIME_TRANSPORT_UNAVAILABLE'))),
      );
    });

    // Run on its own against a deployment with BROADCAST_CONNECTION=null (Reverb may
    // still be running): Core refuses before creating a channel.
    test('no broadcast transport on the server is 503 REALTIME_UNAVAILABLE',
        () async {
      if (!realtimeConfigured ||
          env['MOZIA_LIVE_EXPECT_REALTIME_UNAVAILABLE'] != '1') {
        markTestSkipped('MOZIA_LIVE_EXPECT_REALTIME_UNAVAILABLE is not 1');
        return;
      }
      await expectLater(
        alice.livequery.subscribe(appId, 'notes'),
        throwsA(_moziaError(status: 503, code: 'REALTIME_UNAVAILABLE')),
      );
    });

    test('recovers after the transport restarts', () async {
      final stop = env['MOZIA_LIVE_REVERB_STOP'] ?? '';
      final start = env['MOZIA_LIVE_REVERB_START'] ?? '';
      if (!realtimeConfigured || stop.isEmpty || start.isEmpty) {
        markTestSkipped('MOZIA_LIVE_REVERB_STOP / _START are not set');
        return;
      }
      final value = marker + 70;
      var disconnected = 0;
      var subscribed = 0;
      final events = <String>[];
      final sub = await alice.livequery.subscribe(
        appId,
        'notes',
        where: {'count': value},
        onDisconnected: () => disconnected++,
        onSubscribed: () => subscribed++,
        onError: (_, __) {},
      );
      final listener = sub.stream.listen(
        (e) => events.add('${e.type}:${e.record.data['title']}'),
        onError: (Object _) {},
      );
      expect(subscribed, 1);

      await _shell(stop);
      await _eventually(() => disconnected > 0, 'the disconnect');
      await _shell(start);
      await _eventually(() => subscribed >= 2, 'the restored subscription',
          timeout: const Duration(seconds: 60));

      final made = await alice.records
          .create(appId, notesId, {'title': 'after-restart', 'count': value});
      await _eventually(() => events.contains('record.created:after-restart'),
          'an event after the restart');

      await sub.unsubscribe();
      await listener.cancel();
      await alice.records.delete(appId, notesId, made.data.id);
    }, timeout: const Timeout(Duration(minutes: 3)));
  });

  group('server-key features', () {
    test('push and functions are refused locally, without a request', () async {
      await expectLater(
        // ignore: deprecated_member_use_from_same_package
        alice.push.send(appId, const PushPayload(title: 't', body: 'b')),
        throwsA(_moziaError(status: 0, code: 'CLIENT_UNSUPPORTED')),
      );
      await expectLater(
        // ignore: deprecated_member_use_from_same_package
        alice.push.register(appId, deviceToken: 'token'),
        throwsA(_moziaError(status: 0, code: 'CLIENT_UNSUPPORTED')),
      );
      await expectLater(
        // ignore: deprecated_member_use_from_same_package
        alice.functions.invoke(appId, 'hello'),
        throwsA(_moziaError(status: 0, code: 'CLIENT_UNSUPPORTED')),
      );
    });

    test('Core itself refuses those routes to a client key (why the SDK does)',
        () async {
      for (final path in ['/push/send', '/functions/hello', '/installations']) {
        final res = await http.post(
          Uri.parse('$baseUrl/api/apps/$appId$path'),
          headers: {
            'Accept': 'application/json',
            'Content-Type': 'application/json',
            'X-Mozia-App-Key': clientKey,
            'X-Mozia-Session-Token': alice.config.sessionToken!,
          },
          body: '{}',
        );
        expect(res.statusCode, 401, reason: '$path answered ${res.body}');
      }
    });
  });
}

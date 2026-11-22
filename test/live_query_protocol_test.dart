// The realtime protocol flow, checked frame by frame and request by request against a
// local fake (test/support/fake_realtime.dart). The flow is Core's (RealtimeController,
// BroadcastAuthController, routes/platform.php) over Reverb's Pusher protocol 7:
//
//   ws://host:port/app/<key>?protocol=7 -> pusher:connection_established {socket_id}
//   POST /realtime/subscribe {collection, where?, order?}  + X-Connection-Id
//   POST /broadcasting/auth  {socket_id, channel_name}     + the same X-Connection-Id
//   pusher:subscribe {channel, auth} -> pusher_internal:subscription_succeeded
//   POST /realtime/heartbeat (TTL 120 s; `active:false` means the server dropped it)
//   POST /realtime/unsubscribe {collection, subscription_id} + pusher:unsubscribe
import 'dart:async';
import 'dart:io';

import 'package:mozia_flutter/mozia_flutter.dart';
import 'package:mozia_flutter/src/realtime_timing.dart';
import 'package:mozia_flutter/src/version.dart';
import 'package:test/test.dart';

import 'support/fake_realtime.dart';

void main() {
  final defaultHeartbeat = realtimeHeartbeatInterval;
  final defaultAckTimeout = realtimeSubscribeTimeout;

  tearDown(() {
    realtimeHeartbeatInterval = defaultHeartbeat;
    realtimeSubscribeTimeout = defaultAckTimeout;
  });

  test('the package version constant matches pubspec.yaml', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final version =
        RegExp(r'^version:\s*(\S+)', multiLine: true).firstMatch(pubspec)!;
    expect(moziaFlutterVersion, version.group(1));
  });

  group('configuration', () {
    for (final missing in ['reverbKey', 'reverbHost', 'reverbPort']) {
      test('a missing $missing fails locally, before any connection', () async {
        final fake = await FakeRealtime.start();
        addTearDown(fake.stop);

        final config = MoziaConfig(
          serverURL: 'http://127.0.0.1:${fake.port}',
          appKey: 'mz_test_key',
          reverbKey: missing == 'reverbKey' ? null : 'mozia',
          reverbHost: missing == 'reverbHost' ? null : '127.0.0.1',
          reverbPort: missing == 'reverbPort' ? null : fake.port,
        );

        await expectLater(
          Mozia(config: config).livequery.subscribe(1, 'notes'),
          throwsA(isA<MoziaError>()
              .having((e) => e.code, 'code', 'REALTIME_NOT_CONFIGURED')
              .having((e) => e.status, 'status', 0)
              .having((e) => e.message, 'message', contains(missing))),
        );
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(fake.upgrades, isEmpty, reason: 'no socket may be opened');
        expect(fake.requests, isEmpty, reason: 'no request may be sent');
      });
    }

    test('a non-numeric app id fails locally, before any connection', () async {
      final fake = await FakeRealtime.start();
      addTearDown(fake.stop);

      await expectLater(
        Mozia(config: fake.config).livequery.subscribe('my-app', 'notes'),
        throwsA(isA<MoziaError>()
            .having((e) => e.code, 'code', 'INVALID_ARGUMENT')
            .having((e) => e.status, 'status', 0)),
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(fake.upgrades, isEmpty);
      expect(fake.requests, isEmpty);
    });

    test('the socket URL carries the key, protocol 7 and the package version',
        () async {
      final fake = await FakeRealtime.start();
      addTearDown(fake.stop);

      final sub =
          await Mozia(config: fake.config).livequery.subscribe(1, 'notes');
      addTearDown(sub.unsubscribe);

      final uri = fake.upgrades.single;
      expect(uri.path, '/app/mozia');
      expect(uri.queryParameters['protocol'], '7');
      expect(uri.queryParameters['client'], 'dart');
      expect(uri.queryParameters['version'], moziaFlutterVersion);
    });
  });

  group('subscribe', () {
    test('follows Core\'s flow with consistent headers', () async {
      final fake = await FakeRealtime.start();
      addTearDown(fake.stop);

      final client = Mozia(config: fake.config).withSession('session-1');
      final sub = await client.livequery.subscribe(
        7,
        'notes',
        where: {'title': 'مرحبا'},
        order: '-created_at',
      );
      addTearDown(sub.unsubscribe);

      final subscribe = fake.requestsTo('/realtime/subscribe').single;
      expect(subscribe.method, 'POST');
      expect(subscribe.path, '/api/apps/7/realtime/subscribe');
      expect(subscribe.body, {
        'collection': 'notes',
        'where': {'title': 'مرحبا'},
        'order': '-created_at',
      });
      expect(subscribe.header('X-Mozia-App-Key'), 'mz_test_key');
      expect(subscribe.header('X-Mozia-Session-Token'), 'session-1');
      final connectionId = subscribe.header('X-Connection-Id');
      expect(connectionId, isNotNull);

      final auth = fake.requestsTo('/broadcasting/auth').single;
      expect(auth.path, '/api/apps/7/broadcasting/auth');
      expect(auth.body, {
        'socket_id': fake.socketIdFor(0),
        'channel_name': 'private-realtime.token1',
      });
      expect(auth.header('X-Connection-Id'), connectionId,
          reason: 'Core compares the auth X-Connection-Id with the one the '
              'subscription was created with');
      expect(auth.header('X-Mozia-Session-Token'), 'session-1');

      final frame = fake.framesOf('pusher:subscribe').single;
      expect(frame['data'], {
        'auth': 'mozia:signature',
        'channel': 'private-realtime.token1',
      });
    });

    test('resolves only after the transport acknowledges the channel',
        () async {
      final fake = await FakeRealtime.start()
        ..ackSubscribe = false;
      addTearDown(fake.stop);
      realtimeSubscribeTimeout = const Duration(milliseconds: 300);

      await expectLater(
        Mozia(config: fake.config).livequery.subscribe(1, 'notes'),
        throwsA(isA<MoziaError>()
            .having((e) => e.code, 'code', 'REALTIME_TIMEOUT')
            .having((e) => e.status, 'status', 0)),
      );
      await fake.closedByClient(0).timeout(const Duration(seconds: 5));
    });

    test(
        'a channel the transport refuses fails the caller and closes the socket',
        () async {
      final fake = await FakeRealtime.start()
        ..denyChannel = true;
      addTearDown(fake.stop);

      await expectLater(
        Mozia(config: fake.config).livequery.subscribe(1, 'notes'),
        throwsA(isA<MoziaError>()
            .having((e) => e.code, 'code', 'REALTIME_TRANSPORT_ERROR')
            .having((e) => e.message, 'message', contains('4009'))),
      );
      await fake.closedByClient(0).timeout(const Duration(seconds: 5));
      expect(fake.requestsTo('/realtime/unsubscribe'), hasLength(1),
          reason: 'the server-side subscription must be released');
    });

    test('a refused REST subscribe (401) is typed and does not leak the socket',
        () async {
      final fake = await FakeRealtime.start()
        ..subscribeStatus = 401
        ..subscribeCode = 'UNAUTHENTICATED';
      addTearDown(fake.stop);

      await expectLater(
        Mozia(config: fake.config).livequery.subscribe(1, 'notes'),
        throwsA(isA<MoziaError>()
            .having((e) => e.status, 'status', 401)
            .having((e) => e.code, 'code', 'UNAUTHENTICATED')),
      );
      await fake.closedByClient(0).timeout(const Duration(seconds: 5));
      expect(fake.requestsTo('/broadcasting/auth'), isEmpty);
    });

    test('503 REALTIME_UNAVAILABLE reaches the caller as a typed error',
        () async {
      final fake = await FakeRealtime.start()
        ..subscribeStatus = 503
        ..subscribeCode = 'REALTIME_UNAVAILABLE';
      addTearDown(fake.stop);

      await expectLater(
        Mozia(config: fake.config).livequery.subscribe(1, 'notes'),
        throwsA(isA<MoziaError>()
            .having((e) => e.status, 'status', 503)
            .having((e) => e.code, 'code', 'REALTIME_UNAVAILABLE')),
      );
      await fake.closedByClient(0).timeout(const Duration(seconds: 5));
    });

    test('an unreachable transport is a typed error', () async {
      final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = socket.port;
      await socket.close();

      final config = MoziaConfig(
        serverURL: 'http://127.0.0.1:1',
        appKey: 'mz_test_key',
        reverbKey: 'mozia',
        reverbHost: '127.0.0.1',
        reverbPort: port,
      );

      await expectLater(
        Mozia(config: config).livequery.subscribe(1, 'notes'),
        throwsA(isA<MoziaError>()
            .having((e) => e.code, 'code', 'REALTIME_TRANSPORT_UNAVAILABLE')
            .having((e) => e.status, 'status', 0)),
      );
    });
  });

  group('keepalive', () {
    test('answers pusher:ping with pusher:pong', () async {
      final fake = await FakeRealtime.start();
      addTearDown(fake.stop);

      final sub =
          await Mozia(config: fake.config).livequery.subscribe(1, 'notes');
      addTearDown(sub.unsubscribe);

      fake.ping();
      await eventually(() => fake.framesOf('pusher:pong').isNotEmpty);
    });

    test('sends heartbeats with the connection id', () async {
      realtimeHeartbeatInterval = const Duration(milliseconds: 100);
      final fake = await FakeRealtime.start();
      addTearDown(fake.stop);

      final sub =
          await Mozia(config: fake.config).livequery.subscribe(1, 'notes');
      addTearDown(sub.unsubscribe);

      await eventually(
          () => fake.requestsTo('/realtime/heartbeat').length >= 2);
      final connectionId = fake
          .requestsTo('/realtime/subscribe')
          .single
          .header('X-Connection-Id');
      for (final beat in fake.requestsTo('/realtime/heartbeat')) {
        expect(beat.header('X-Connection-Id'), connectionId);
      }
    });

    test(
        'an expired server subscription (active:false) is reported and restored',
        () async {
      realtimeHeartbeatInterval = const Duration(milliseconds: 100);
      final fake = await FakeRealtime.start();
      addTearDown(fake.stop);

      final errors = <Object>[];
      final sub = await Mozia(config: fake.config).livequery.subscribe(
            1,
            'notes',
            onError: (error, _) => errors.add(error),
          );
      addTearDown(sub.unsubscribe);
      final events = <int>[];
      final listener = sub.stream.listen(
        (event) => events.add(event.record.id),
        onError: (Object _) {},
      );
      addTearDown(listener.cancel);

      fake.heartbeatActive = false;
      await eventually(
          () => fake.requestsTo('/realtime/subscribe').length == 2);
      fake.heartbeatActive = true;
      await eventually(() => fake.framesOf('pusher:subscribe').length == 2);

      expect(
        errors.whereType<MoziaError>().map((e) => e.code),
        contains('REALTIME_SUBSCRIPTION_EXPIRED'),
      );
      expect(fake.framesOf('pusher:subscribe').last['data']['channel'],
          'private-realtime.token2');
      expect(fake.framesOf('pusher:unsubscribe').single['data']['channel'],
          'private-realtime.token1',
          reason: 'the stale channel is left on the transport');

      fake.emitRecordEvent(
        id: 9,
        subscriptionId: 'sub-2',
        channel: 'private-realtime.token2',
      );
      await eventually(() => events.contains(9));
    });
  });

  group('teardown and recovery', () {
    test('unsubscribing the last subscription releases everything', () async {
      final fake = await FakeRealtime.start();
      addTearDown(fake.stop);

      final sub =
          await Mozia(config: fake.config).livequery.subscribe(3, 'notes');
      await sub.unsubscribe();

      final unsubscribe = fake.requestsTo('/realtime/unsubscribe').single;
      expect(unsubscribe.path, '/api/apps/3/realtime/unsubscribe');
      expect(unsubscribe.body,
          {'collection': 'notes', 'subscription_id': 'sub-1'});
      expect(fake.framesOf('pusher:unsubscribe').single['data'],
          {'channel': 'private-realtime.token1'});
      expect(fake.requestsTo('/realtime/disconnect'), hasLength(1));
      await fake.closedByClient(0).timeout(const Duration(seconds: 5));
    });

    test('a dropped socket reconnects and re-subscribes with the new socket id',
        () async {
      final fake = await FakeRealtime.start();
      addTearDown(fake.stop);

      var disconnected = 0;
      final sub = await Mozia(config: fake.config).livequery.subscribe(
            1,
            'notes',
            onDisconnected: () => disconnected++,
          );
      addTearDown(sub.unsubscribe);
      final events = <int>[];
      final listener =
          sub.stream.listen((event) => events.add(event.record.id));
      addTearDown(listener.cancel);

      await fake.dropSocket();
      await eventually(() => fake.framesOf('pusher:subscribe').length == 2);

      expect(disconnected, 1);
      expect(fake.upgrades, hasLength(2));
      expect(fake.requestsTo('/realtime/disconnect'), hasLength(1),
          reason: 'the stale server-side subscriptions are released first');
      expect(fake.requestsTo('/broadcasting/auth').last.body['socket_id'],
          fake.socketIdFor(1));

      fake.emitRecordEvent(
        id: 5,
        subscriptionId: 'sub-2',
        channel: 'private-realtime.token2',
      );
      await eventually(() => events.contains(5));
    });
  });
}

// Deterministic realtime tests over a LOCAL fake transport: a dart:io HTTP server
// standing in for Core's realtime endpoints, and a dart:io WebSocket speaking the few
// Pusher frames this client needs. No Core, no token, no external service -- these run
// in ordinary CI.
//
// What they do NOT prove: that a real Reverb server behaves this way. That remains
// unverified and is reported separately.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:mozia_flutter/mozia_flutter.dart';
import 'package:test/test.dart';

class FakeRealtime {
  FakeRealtime._(this._http, this.port);

  final HttpServer _http;
  final int port;
  WebSocket? socket;
  final List<String> received = <String>[];
  final _socketReady = Completer<WebSocket>();

  Future<WebSocket> get connected => _socketReady.future;

  static Future<FakeRealtime> start({
    bool refuseSubscribe = false,
    bool establish = true,
  }) async {
    final http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final fake = FakeRealtime._(http, http.port);

    http.listen((HttpRequest request) async {
      if (WebSocketTransformer.isUpgradeRequest(request)) {
        final ws = await WebSocketTransformer.upgrade(request);
        fake.socket = ws;
        if (establish) {
          ws.add(jsonEncode(<String, dynamic>{
            'event': 'pusher:connection_established',
            'data': jsonEncode(<String, dynamic>{'socket_id': '1234.5678'}),
          }));
        }
        ws.listen(
          (Object? frame) => fake.received.add(frame.toString()),
          onDone: () {},
          onError: (Object _) {},
        );
        if (!fake._socketReady.isCompleted) fake._socketReady.complete(ws);
        return;
      }

      final path = request.uri.path;
      request.response.headers.contentType = ContentType.json;

      if (path.endsWith('/realtime/subscribe')) {
        if (refuseSubscribe) {
          request.response.statusCode = 403;
          request.response.write(jsonEncode(<String, dynamic>{
            'success': false,
            'message': 'Forbidden.',
          }));
        } else {
          request.response.write(jsonEncode(<String, dynamic>{
            'success': true,
            'data': <String, dynamic>{
              'subscription_id': 'sub-1',
              'channel': 'private-app.1.collection.1',
              'collection': 'notes',
            },
          }));
        }
      } else if (path.endsWith('/broadcasting/auth')) {
        request.response.write(jsonEncode(<String, dynamic>{
          'auth': 'mozia:signature',
        }));
      } else {
        request.response.statusCode = 404;
        request.response
            .write(jsonEncode(<String, dynamic>{'message': 'not found'}));
      }
      await request.response.close();
    });

    return fake;
  }

  MoziaConfig get config => MoziaConfig(
        serverURL: 'http://127.0.0.1:$port',
        appKey: 'mz_test_key',
        reverbKey: 'mozia',
        reverbHost: '127.0.0.1',
        reverbPort: port,
        reverbSecure: false,
      );

  void emitRecordEvent({String type = 'record.created', int id = 1}) {
    socket?.add(jsonEncode(<String, dynamic>{
      'event': type,
      'data': <String, dynamic>{
        'subscription_id': 'sub-1',
        'type': type,
        'collection_id': 1,
        'record': <String, dynamic>{
          'id': id,
          'data': <String, dynamic>{'title': 'row $id'},
          'created_at': '2026-01-01T00:00:00.000Z',
          'updated_at': '2026-01-01T00:00:00.000Z',
        },
        'timestamp': '2026-01-01T00:00:00.000Z',
      },
    }));
  }

  void emitSocketError() {
    socket?.add(jsonEncode(<String, dynamic>{
      'event': 'pusher:error',
      'data': <String, dynamic>{'message': 'boom', 'code': 'TEST'},
    }));
  }

  Future<void> stop() async {
    await socket?.close();
    await _http.close(force: true);
  }
}

Future<List<Object>> escaped(Future<void> Function() body) async {
  final errors = <Object>[];
  final done = Completer<void>();
  runZonedGuarded(() async {
    try {
      await body();
    } finally {
      if (!done.isCompleted) done.complete();
    }
  }, (e, _) => errors.add(e));
  await done.future;
  await Future<void>.delayed(const Duration(milliseconds: 250));
  return errors;
}

void main() {
  test('a successful subscription returns a usable stream', () async {
    final fake = await FakeRealtime.start();
    addTearDown(fake.stop);

    final client = Mozia(config: fake.config);
    final sub = await client.livequery
        .subscribe(1, 'notes')
        .timeout(const Duration(seconds: 10));

    expect(sub.stream, isA<Stream<MoziaLiveQueryEvent>>());
    await sub.unsubscribe();
  });

  test('events reach the stream, and are not lost', () async {
    final fake = await FakeRealtime.start();
    addTearDown(fake.stop);

    final client = Mozia(config: fake.config);
    final sub = await client.livequery
        .subscribe(1, 'notes')
        .timeout(const Duration(seconds: 10));

    final seen = <int>[];
    final got3 = Completer<void>();
    final listener = sub.stream.listen((event) {
      seen.add(event.record.id);
      if (seen.length == 3 && !got3.isCompleted) got3.complete();
    });

    await Future<void>.delayed(const Duration(milliseconds: 50));
    fake.emitRecordEvent(id: 1);
    fake.emitRecordEvent(id: 2, type: 'record.updated');
    fake.emitRecordEvent(id: 3, type: 'record.deleted');

    await got3.future.timeout(const Duration(seconds: 10));
    expect(seen, <int>[1, 2, 3]);

    await listener.cancel();
    await sub.unsubscribe();
  });

  test('an event is delivered exactly once per subscription', () async {
    final fake = await FakeRealtime.start();
    addTearDown(fake.stop);

    final client = Mozia(config: fake.config);
    final sub = await client.livequery
        .subscribe(1, 'notes')
        .timeout(const Duration(seconds: 10));

    var count = 0;
    final listener = sub.stream.listen((_) => count++);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    fake.emitRecordEvent(id: 7);
    await Future<void>.delayed(const Duration(milliseconds: 400));

    expect(count, 1, reason: 'one emitted event must arrive once');
    await listener.cancel();
    await sub.unsubscribe();
  });

  test('a refused subscription fails the caller without escaping to the zone',
      () async {
    final fake = await FakeRealtime.start(refuseSubscribe: true);
    addTearDown(fake.stop);

    final client = Mozia(config: fake.config);
    var caught = 0;
    final errors = await escaped(() async {
      try {
        await client.livequery
            .subscribe(1, 'notes')
            .timeout(const Duration(seconds: 10));
      } catch (_) {
        caught++;
      }
    });

    expect(caught, 1, reason: 'the caller must observe the refusal');
    expect(errors, isEmpty,
        reason: 'a handled refusal must not also reach the zone: '
            '${errors.map((e) => e.runtimeType).toList()}');
  });

  test(
      'a socket error after a successful subscription reaches onError, not the zone',
      () async {
    final fake = await FakeRealtime.start();
    addTearDown(fake.stop);

    final client = Mozia(config: fake.config);
    final reported = <Object>[];
    final got = Completer<void>();

    final errors = await escaped(() async {
      final sub = await client.livequery.subscribe(
        1,
        'notes',
        onError: (Object error, StackTrace? _) {
          reported.add(error);
          if (!got.isCompleted) got.complete();
        },
      ).timeout(const Duration(seconds: 10));

      await Future<void>.delayed(const Duration(milliseconds: 50));
      fake.emitSocketError();
      await got.future.timeout(const Duration(seconds: 10));
      await sub.unsubscribe();
    });

    expect(reported, hasLength(1),
        reason:
            'a post-subscription error must reach the documented error channel');
    expect(errors, isEmpty, reason: 'and must not also escape to the zone');
  });

  test('unsubscribe closes the subscription and stops delivery', () async {
    final fake = await FakeRealtime.start();
    addTearDown(fake.stop);

    final client = Mozia(config: fake.config);
    final sub = await client.livequery
        .subscribe(1, 'notes')
        .timeout(const Duration(seconds: 10));

    var count = 0;
    final listener = sub.stream.listen((_) => count++);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    fake.emitRecordEvent(id: 1);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(count, 1);

    await sub.unsubscribe();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    fake.emitRecordEvent(id: 2);
    await Future<void>.delayed(const Duration(milliseconds: 300));

    expect(count, 1, reason: 'no events may arrive after unsubscribe');
    await listener.cancel();
  });

  test('unsubscribing twice is safe', () async {
    final fake = await FakeRealtime.start();
    addTearDown(fake.stop);

    final client = Mozia(config: fake.config);
    final sub = await client.livequery
        .subscribe(1, 'notes')
        .timeout(const Duration(seconds: 10));

    await sub.unsubscribe();
    await sub.unsubscribe();
  });
}

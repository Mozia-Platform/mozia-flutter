// A LOCAL fake of Core's realtime surface: a dart:io HTTP server standing in for the
// realtime REST endpoints and /broadcasting/auth, and a dart:io WebSocket speaking the
// Pusher protocol 7 frames Reverb sends (connection_established, ping,
// pusher_internal:subscription_succeeded, pusher:error, record events with a JSON-string
// `data`). No Core, no token, no external service -- these run in ordinary CI.
//
// What it does NOT prove: that a real Reverb server behaves this way. test/live does.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:mozia_flutter/mozia_flutter.dart';

class RecordedRequest {
  RecordedRequest(this.method, this.path, this.headers, this.body);

  final String method;
  final String path;
  final Map<String, String> headers;
  final Map<String, dynamic> body;

  String? header(String name) => headers[name.toLowerCase()];
}

class FakeRealtime {
  FakeRealtime._(this._http, this.port);

  final HttpServer _http;
  final int port;

  /// Every socket the client opened, in order.
  final List<WebSocket> sockets = <WebSocket>[];

  /// The upgrade request URIs, in order.
  final List<Uri> upgrades = <Uri>[];

  /// Frames received from the client, decoded.
  final List<Map<String, dynamic>> frames = <Map<String, dynamic>>[];

  /// REST requests received, in order.
  final List<RecordedRequest> requests = <RecordedRequest>[];

  final _socketReady = Completer<WebSocket>();
  final _closedByClient = <Completer<void>>[];

  // Behaviour switches.
  int subscribeStatus = 201;
  String subscribeCode = 'FORBIDDEN';
  bool heartbeatActive = true;
  bool denyChannel = false;
  bool ackSubscribe = true;
  bool establish = true;
  int _subscriptions = 0;

  WebSocket? get socket => sockets.isEmpty ? null : sockets.last;
  Future<WebSocket> get connected => _socketReady.future;

  /// Completes when the client closes socket number [index].
  Future<void> closedByClient(int index) => _closedByClient[index].future;

  String socketIdFor(int index) => '1234.${5678 + index}';

  static Future<FakeRealtime> start({
    bool refuseSubscribe = false,
    bool establish = true,
  }) async {
    final http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final fake = FakeRealtime._(http, http.port)..establish = establish;
    if (refuseSubscribe) {
      fake.subscribeStatus = 403;
    }

    http.listen((HttpRequest request) async {
      if (WebSocketTransformer.isUpgradeRequest(request)) {
        fake.upgrades.add(request.uri);
        final ws = await WebSocketTransformer.upgrade(request);
        final index = fake.sockets.length;
        fake.sockets.add(ws);
        final closed = Completer<void>();
        fake._closedByClient.add(closed);

        if (fake.establish) {
          ws.add(jsonEncode(<String, dynamic>{
            'event': 'pusher:connection_established',
            'data': jsonEncode(<String, dynamic>{
              'socket_id': fake.socketIdFor(index),
              'activity_timeout': 30,
            }),
          }));
        }
        ws.listen(
          (Object? frame) => fake._onFrame(ws, frame.toString()),
          onDone: () {
            if (!closed.isCompleted) closed.complete();
          },
          onError: (Object _) {},
        );
        if (!fake._socketReady.isCompleted) fake._socketReady.complete(ws);
        return;
      }

      final text = await utf8.decoder.bind(request).join();
      Map<String, dynamic> body = const <String, dynamic>{};
      if (text.isNotEmpty) {
        final decoded = jsonDecode(text);
        if (decoded is Map<String, dynamic>) body = decoded;
      }
      final headers = <String, String>{};
      request.headers
          .forEach((name, values) => headers[name] = values.join(','));
      final path = request.uri.path;
      fake.requests.add(RecordedRequest(request.method, path, headers, body));

      request.response.headers.contentType = ContentType.json;

      if (path.endsWith('/realtime/subscribe')) {
        if (fake.subscribeStatus != 201) {
          request.response.statusCode = fake.subscribeStatus;
          request.response.write(jsonEncode(<String, dynamic>{
            'success': false,
            'message': 'Refused.',
            'code': fake.subscribeCode,
          }));
        } else {
          fake._subscriptions += 1;
          final n = fake._subscriptions;
          request.response.statusCode = 201;
          request.response.write(jsonEncode(<String, dynamic>{
            'success': true,
            'data': <String, dynamic>{
              'subscription_id': n == 1 ? 'sub-1' : 'sub-$n',
              'channel': 'private-realtime.token$n',
              'collection': body['collection'],
            },
          }));
        }
      } else if (path.endsWith('/broadcasting/auth')) {
        request.response.write(jsonEncode(<String, dynamic>{
          'auth': 'mozia:signature',
        }));
      } else if (path.endsWith('/realtime/heartbeat')) {
        request.response.write(jsonEncode(<String, dynamic>{
          'success': true,
          'data': <String, dynamic>{
            'message': 'Heartbeat received.',
            'active': fake.heartbeatActive,
          },
        }));
      } else if (path.endsWith('/realtime/unsubscribe') ||
          path.endsWith('/realtime/disconnect')) {
        request.response.write(jsonEncode(<String, dynamic>{
          'success': true,
          'data': <String, dynamic>{'message': 'ok'},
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

  void _onFrame(WebSocket ws, String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) return;
    frames.add(decoded);

    if (decoded['event'] == 'pusher:subscribe') {
      final data = decoded['data'] as Map<String, dynamic>;
      if (denyChannel) {
        ws.add(jsonEncode(<String, dynamic>{
          'event': 'pusher:error',
          'data': jsonEncode(<String, dynamic>{
            'code': 4009,
            'message': 'Connection is unauthorized',
          }),
        }));
      } else if (ackSubscribe) {
        ws.add(jsonEncode(<String, dynamic>{
          'event': 'pusher_internal:subscription_succeeded',
          'data': '{}',
          'channel': data['channel'],
        }));
      }
    }
  }

  List<RecordedRequest> requestsTo(String suffix) =>
      requests.where((r) => r.path.endsWith(suffix)).toList();

  List<Map<String, dynamic>> framesOf(String event) =>
      frames.where((f) => f['event'] == event).toList();

  MoziaConfig get config => MoziaConfig(
        serverURL: 'http://127.0.0.1:$port',
        appKey: 'mz_test_key',
        reverbKey: 'mozia',
        reverbHost: '127.0.0.1',
        reverbPort: port,
        reverbSecure: false,
      );

  void emitRecordEvent({
    String type = 'record.created',
    int id = 1,
    String subscriptionId = 'sub-1',
    String channel = 'private-realtime.token1',
    Object? recordData,
  }) {
    // Reverb delivers `data` as a JSON string.
    socket?.add(jsonEncode(<String, dynamic>{
      'event': type,
      'channel': channel,
      'data': jsonEncode(<String, dynamic>{
        'subscription_id': subscriptionId,
        'type': type,
        'collection_id': 1,
        'record': <String, dynamic>{
          'id': id,
          'data': recordData ?? <String, dynamic>{'title': 'row $id'},
          'created_at': '2026-01-01T00:00:00.000Z',
          'updated_at': '2026-01-01T00:00:00.000Z',
        },
        'timestamp': '2026-01-01T00:00:00.000Z',
      }),
    }));
  }

  void emitSocketError() {
    socket?.add(jsonEncode(<String, dynamic>{
      'event': 'pusher:error',
      'data': <String, dynamic>{'message': 'boom', 'code': 'TEST'},
    }));
  }

  void ping() {
    socket?.add(jsonEncode(<String, dynamic>{
      'event': 'pusher:ping',
      'data': '{}',
    }));
  }

  /// Drops the current socket from the server side, as a restarted Reverb would.
  Future<void> dropSocket() async {
    await socket?.close();
  }

  Future<void> stop() async {
    for (final ws in sockets) {
      await ws.close();
    }
    await _http.close(force: true);
  }
}

/// Polls [condition] until it holds or [timeout] passes.
Future<void> eventually(bool Function() condition,
    {Duration timeout = const Duration(seconds: 10)}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('condition not met within $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

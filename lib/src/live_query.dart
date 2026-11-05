import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:meta/meta.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'client.dart';
import 'live_query_errors.dart';
import 'types.dart';

typedef MoziaLiveQueryRecordCallback = void Function(MoziaRecord record);
typedef MoziaLiveQueryStatusCallback = void Function();
typedef MoziaLiveQueryErrorCallback = void Function(
  Object error,
  StackTrace? stackTrace,
);

@immutable
class MoziaLiveQueryEvent {
  const MoziaLiveQueryEvent({
    required this.subscriptionId,
    required this.type,
    required this.collectionId,
    required this.record,
    required this.timestamp,
  });

  factory MoziaLiveQueryEvent.fromJson(
    Object appId,
    Map<String, dynamic> json,
  ) {
    final recordJson = (json['record'] as Map? ?? const <String, dynamic>{})
        .cast<String, dynamic>();

    return MoziaLiveQueryEvent(
      subscriptionId: json['subscription_id'] as String,
      type: json['type'] as String,
      collectionId: (json['collection_id'] as num).toInt(),
      record: MoziaRecord(
        id: (recordJson['id'] as num).toInt(),
        appId: appId is num ? appId.toInt() : 0,
        collectionId: (json['collection_id'] as num).toInt(),
        data: (recordJson['data'] as Map? ?? const <String, dynamic>{})
            .cast<String, dynamic>(),
        acl: null,
        included: null,
        createdAt: recordJson['created_at'] != null
            ? DateTime.parse(recordJson['created_at'] as String)
            : DateTime.fromMillisecondsSinceEpoch(0),
        updatedAt: recordJson['updated_at'] != null
            ? DateTime.parse(recordJson['updated_at'] as String)
            : DateTime.fromMillisecondsSinceEpoch(0),
      ),
      timestamp: DateTime.parse(json['timestamp'] as String),
    );
  }

  final String subscriptionId;
  final String type;
  final int collectionId;
  final MoziaRecord record;
  final DateTime timestamp;
}

class MoziaLiveQuerySubscription {
  MoziaLiveQuerySubscription({
    required this.stream,
    required Future<void> Function() onUnsubscribe,
  }) : _onUnsubscribe = onUnsubscribe;

  final Stream<MoziaLiveQueryEvent> stream;
  final Future<void> Function() _onUnsubscribe;
  bool _unsubscribed = false;

  Future<void> unsubscribe() async {
    if (_unsubscribed) {
      return;
    }

    _unsubscribed = true;
    await _onUnsubscribe();
  }
}

class LiveQueryApi {
  const LiveQueryApi(this.config);

  final MoziaConfig config;

  static final Map<String, _MoziaRealtimeConnection> _connections =
      <String, _MoziaRealtimeConnection>{};

  Future<MoziaLiveQuerySubscription> subscribe(
    Object appId,
    String collection, {
    Map<String, dynamic>? where,
    String? order,
    MoziaLiveQueryRecordCallback? onEnter,
    MoziaLiveQueryRecordCallback? onUpdate,
    MoziaLiveQueryRecordCallback? onLeave,
    MoziaLiveQueryStatusCallback? onConnected,
    MoziaLiveQueryStatusCallback? onSubscribed,
    MoziaLiveQueryStatusCallback? onDisconnected,
    MoziaLiveQueryErrorCallback? onError,
  }) async {
    final connection = _connections.putIfAbsent(
      _connectionKey(config, appId),
      () => _MoziaRealtimeConnection(
        config: config,
        appId: appId,
        onEmpty: () {
          _connections.remove(_connectionKey(config, appId));
        },
      ),
    );

    return connection.addSubscription(
      collection: collection,
      where: where,
      order: order,
      onEnter: onEnter,
      onUpdate: onUpdate,
      onLeave: onLeave,
      onConnected: onConnected,
      onSubscribed: onSubscribed,
      onDisconnected: onDisconnected,
      onError: onError,
    );
  }
}

class _MoziaRealtimeConnection {
  _MoziaRealtimeConnection({
    required this.config,
    required this.appId,
    required this.onEmpty,
  }) : connectionId = _connectionId();

  final MoziaConfig config;
  final Object appId;
  final String connectionId;
  final void Function() onEmpty;

  final Map<String, _LiveQueryRegistration> _subscriptions =
      <String, _LiveQueryRegistration>{};
  final Set<String> _subscribedChannels = <String>{};

  WebSocketChannel? _websocket;
  StreamSubscription<dynamic>? _socketSubscription;
  Timer? _heartbeatTimer;
  Timer? _reconnectTimer;
  Completer<void>? _connectCompleter;
  String? _socketId;
  bool _connected = false;
  bool _disposed = false;
  bool _reconnecting = false;
  int _reconnectAttempts = 0;

  Future<MoziaLiveQuerySubscription> addSubscription({
    required String collection,
    required Map<String, dynamic>? where,
    required String? order,
    required MoziaLiveQueryRecordCallback? onEnter,
    required MoziaLiveQueryRecordCallback? onUpdate,
    required MoziaLiveQueryRecordCallback? onLeave,
    required MoziaLiveQueryStatusCallback? onConnected,
    required MoziaLiveQueryStatusCallback? onSubscribed,
    required MoziaLiveQueryStatusCallback? onDisconnected,
    required MoziaLiveQueryErrorCallback? onError,
  }) async {
    await _ensureConnected();

    final response = await _subscribeOnServer(
      collection: collection,
      where: where,
      order: order,
    );

    final localId = _localSubscriptionId();
    final registration = _LiveQueryRegistration(
      localId: localId,
      collection: collection,
      where: where,
      order: order,
      channel: response.data.channel,
      subscriptionId: response.data.subscriptionId,
      streamController: StreamController<MoziaLiveQueryEvent>.broadcast(),
      onEnter: onEnter,
      onUpdate: onUpdate,
      onLeave: onLeave,
      onConnected: onConnected,
      onSubscribed: onSubscribed,
      onDisconnected: onDisconnected,
      onError: onError,
    );

    _subscriptions[localId] = registration;

    if (_connected) {
      registration.onConnected?.call();
    }

    await _subscribeChannel(response.data.channel);
    registration.onSubscribed?.call();

    return MoziaLiveQuerySubscription(
      stream: registration.streamController.stream,
      onUnsubscribe: () => removeSubscription(localId),
    );
  }

  Future<void> removeSubscription(String localId) async {
    final registration = _subscriptions.remove(localId);
    if (registration == null) {
      return;
    }

    try {
      await requestNoContent(
        config,
        appPath(appId, '/realtime/unsubscribe'),
        method: 'POST',
        headers: <String, String>{
          'X-Connection-Id': connectionId,
        },
        body: <String, dynamic>{
          'collection': registration.collection,
          'subscription_id': registration.subscriptionId,
        },
      );
    } catch (_) {
      // Best effort during local teardown.
    }

    await registration.streamController.close();

    if (!_subscriptions.values.any(
      (entry) => entry.channel == registration.channel,
    )) {
      _send(<String, dynamic>{
        'event': 'pusher:unsubscribe',
        'data': <String, dynamic>{
          'channel': registration.channel,
        },
      });
      _subscribedChannels.remove(registration.channel);
    }

    if (_subscriptions.isEmpty) {
      await _dispose();
      onEmpty();
    }
  }

  Future<void> _ensureConnected() async {
    if (_disposed) {
      throw StateError('Realtime connection has been disposed.');
    }

    if (_connected && _websocket != null) {
      return;
    }

    if (_connectCompleter case final completer?) {
      await completer.future;
      return;
    }

    final completer = Completer<void>();
    _connectCompleter = completer;

    try {
      _websocket = WebSocketChannel.connect(_webSocketUri(config));
      _socketSubscription = _websocket!.stream.listen(
        _handleSocketMessage,
        onError: (Object error, StackTrace stackTrace) {
          _notifyError(error, stackTrace);
          if (!completer.isCompleted) {
            completer.completeError(error, stackTrace);
          }
        },
        onDone: () {
          _heartbeatTimer?.cancel();
          final wasDisposed = _disposed;
          _connected = false;
          _socketId = null;
          _subscribedChannels.clear();

          for (final registration in _subscriptions.values) {
            registration.onDisconnected?.call();
          }

          if (!completer.isCompleted) {
            completer.completeError(
              StateError('Realtime socket closed before connecting.'),
            );
          }

          _connectCompleter = null;

          if (!wasDisposed && _subscriptions.isNotEmpty) {
            _scheduleReconnect();
          }
        },
        cancelOnError: false,
      );

      // WebSocketChannel.connect() reports a failed handshake on BOTH `ready` and the
      // stream. The stream listener above is this client's reporting path -- it notifies
      // subscribers and completes the connect future, so the caller can catch it.
      //
      // `ready` was never observed, so its copy of the same error stayed unhandled and
      // reached the zone: `FlutterError.onError` fired even when the caller had caught
      // the Future correctly. Observing it here marks that copy handled. It is not
      // discarded -- the identical error still arrives through the stream, which remains
      // the single delivery channel, so nothing is reported twice and nothing is lost.
      unawaited(_websocket!.ready.catchError((Object _, StackTrace __) {}));

      await completer.future;

      for (final registration in _subscriptions.values) {
        registration.onConnected?.call();
      }
    } finally {
      if (_connectCompleter == completer && completer.isCompleted) {
        _connectCompleter = null;
      }
    }
  }

  Future<void> _handleSocketMessage(dynamic message) async {
    try {
      final envelope = jsonDecode(message as String);
      if (envelope is! Map<String, dynamic>) {
        return;
      }

      final event = envelope['event']?.toString();
      final data = _normalizeEnvelopeData(envelope['data']);

      if (event == 'pusher:connection_established') {
        _connected = true;
        _socketId = data['socket_id']?.toString();
        await _startHeartbeat();

        if (_reconnecting) {
          await _restoreSubscriptions();
        }

        _connectCompleter?.complete();
        return;
      }

      if (event == 'pusher:ping') {
        _send(<String, dynamic>{
          'event': 'pusher:pong',
          'data': <String, dynamic>{},
        });
        return;
      }

      if (event == 'pusher:error') {
        _notifyError(
          MoziaError(
            message: data['message']?.toString() ?? 'Realtime socket error',
            status: 500,
            code: data['code']?.toString(),
          ),
          null,
        );
        return;
      }

      if (event == 'record.created' ||
          event == 'record.updated' ||
          event == 'record.deleted' ||
          event == 'record.removed') {
        final liveEvent = MoziaLiveQueryEvent.fromJson(appId, data);

        for (final registration in _subscriptions.values) {
          if (registration.subscriptionId != liveEvent.subscriptionId) {
            continue;
          }

          registration.streamController.add(liveEvent);

          if (liveEvent.type == 'record.created') {
            registration.onEnter?.call(liveEvent.record);
          } else if (liveEvent.type == 'record.updated') {
            registration.onUpdate?.call(liveEvent.record);
          } else if (liveEvent.type == 'record.deleted' ||
              liveEvent.type == 'record.removed') {
            registration.onLeave?.call(liveEvent.record);
          }
        }
      }
    } catch (error, stackTrace) {
      _notifyError(error, stackTrace);
      if (_isPermanentAuthorizationError(error)) {
        await _stopAfterAuthorizationFailure();
      }
      if (!(_connectCompleter?.isCompleted ?? true)) {
        _connectCompleter?.completeError(error, stackTrace);
      }
    }
  }

  Future<void> _startHeartbeat() async {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = Timer.periodic(const Duration(seconds: 60), (_) async {
      try {
        await requestJson(
          config,
          appPath(appId, '/realtime/heartbeat'),
          method: 'POST',
          headers: <String, String>{
            'X-Connection-Id': connectionId,
          },
        );
      } catch (error, stackTrace) {
        _notifyError(error, stackTrace);
        if (_isPermanentAuthorizationError(error)) {
          await _stopAfterAuthorizationFailure();
        }
      }
    });
  }

  Future<LiveQuerySubscribeResponse> _subscribeOnServer({
    required String collection,
    required Map<String, dynamic>? where,
    required String? order,
  }) async {
    final json = await requestJson(
      config,
      appPath(appId, '/realtime/subscribe'),
      method: 'POST',
      headers: <String, String>{
        'X-Connection-Id': connectionId,
      },
      body: <String, dynamic>{
        'collection': collection,
        if (where != null) 'where': where,
        if (order != null) 'order': order,
      },
    );

    return LiveQuerySubscribeResponse.fromJson(json);
  }

  Future<void> _subscribeChannel(String channel) async {
    if (_socketId == null || _subscribedChannels.contains(channel)) {
      return;
    }

    final auth = await requestJson(
      config,
      appPath(appId, '/broadcasting/auth'),
      method: 'POST',
      headers: <String, String>{
        'X-Connection-Id': connectionId,
      },
      body: <String, dynamic>{
        'socket_id': _socketId,
        'channel_name': channel,
      },
    );

    _send(<String, dynamic>{
      'event': 'pusher:subscribe',
      'data': <String, dynamic>{
        'auth': auth['auth'],
        'channel': channel,
      },
    });

    _subscribedChannels.add(channel);
  }

  Future<void> _restoreSubscriptions() async {
    _reconnecting = false;
    _subscribedChannels.clear();

    try {
      await requestJson(
        config,
        appPath(appId, '/realtime/disconnect'),
        method: 'POST',
        headers: <String, String>{
          'X-Connection-Id': connectionId,
        },
      );
    } catch (_) {
      // Best effort cleanup before rebuilding server-side subscriptions.
    }

    // Each registration is restored on its own. A collection that has been closed since
    // the connection dropped answers 404 forever, and letting that abort the loop left
    // every later registration holding a stale subscription id -- silently receiving
    // nothing, with no error raised against it.
    final deniedLocalIds = <String>[];
    var transientFailure = false;

    for (final registration in _subscriptions.values.toList()) {
      try {
        final response = await _subscribeOnServer(
          collection: registration.collection,
          where: registration.where,
          order: registration.order,
        );

        registration.subscriptionId = response.data.subscriptionId;
        registration.channel = response.data.channel;
      } catch (error, stackTrace) {
        // Report against the one registration that failed and keep going, whether the
        // failure is permanent or transient. Aborting the loop left every later
        // registration holding a stale subscription id on a socket that still looked
        // healthy -- silent, and not retried, because the connection was already marked
        // established.
        _notifyRegistrationError(registration, error, stackTrace);

        if (_isPermanentSubscriptionError(error)) {
          deniedLocalIds.add(registration.localId);
        } else {
          transientFailure = true;
        }
      }
    }

    for (final localId in deniedLocalIds) {
      final denied = _subscriptions.remove(localId);
      if (denied != null && !denied.streamController.isClosed) {
        await denied.streamController.close();
      }
    }

    // Everything that was open has been denied. Without this the socket stays up and
    // the 60s heartbeat keeps firing for the life of the process, with nothing left to
    // deliver to and no handle the caller can use to stop it.
    if (_subscriptions.isEmpty) {
      await _dispose();
      onEmpty();

      return;
    }

    final channels = _subscriptions.values
        .map((registration) => registration.channel)
        .toSet();

    for (final channel in channels) {
      await _subscribeChannel(channel);
    }

    for (final registration in _subscriptions.values) {
      registration.onConnected?.call();
      registration.onSubscribed?.call();
    }

    // A registration that failed for a transient reason still holds a stale id, so ask
    // for another reconnect rather than settling on a connection that is only partly
    // restored.
    if (transientFailure) {
      _scheduleReconnect();
    }
  }

  void _scheduleReconnect() {
    if (_disposed || _subscriptions.isEmpty || _reconnectTimer != null) {
      return;
    }

    _reconnecting = true;
    final delaySeconds = min(30, max(1, 1 << _reconnectAttempts));
    _reconnectAttempts += 1;

    _reconnectTimer = Timer(Duration(seconds: delaySeconds), () async {
      _reconnectTimer = null;

      try {
        await _ensureConnected();
        _reconnectAttempts = 0;
      } catch (error, stackTrace) {
        _notifyError(error, stackTrace);

        // Re-arming on a credential failure retries forever against an answer that
        // cannot change. Per-subscription denials never reach here: _restoreSubscriptions
        // handles those against the one registration they concern.
        if (_isPermanentAuthorizationError(error)) {
          await _stopAfterAuthorizationFailure();
          return;
        }

        _scheduleReconnect();
      }
    });
  }

  void _send(Map<String, dynamic> payload) {
    if (_disposed) {
      return;
    }

    _websocket?.sink.add(jsonEncode(payload));
  }

  void _notifyError(Object error, StackTrace? stackTrace) {
    for (final registration in _subscriptions.values) {
      registration.onError?.call(error, stackTrace);

      if (!registration.streamController.isClosed) {
        registration.streamController.addError(error, stackTrace);
      }
    }
  }

  bool _isPermanentAuthorizationError(Object error) {
    return isPermanentAuthorizationError(error);
  }

  bool _isPermanentSubscriptionError(Object error) {
    return isPermanentSubscriptionError(error);
  }

  void _notifyRegistrationError(
    _LiveQueryRegistration registration,
    Object error,
    StackTrace? stackTrace,
  ) {
    registration.onError?.call(error, stackTrace);

    if (!registration.streamController.isClosed) {
      registration.streamController.addError(error, stackTrace);
    }
  }

  Future<void> _stopAfterAuthorizationFailure() async {
    _disposed = true;
    _connected = false;
    _heartbeatTimer?.cancel();
    _reconnectTimer?.cancel();
    _reconnectTimer = null;

    try {
      await _websocket?.sink.close();
    } catch (_) {
      // The connection may already be closed by the gateway.
    }

    // Close every stream so listeners get a terminal event instead of hanging, and drop
    // this connection from the shared registry. Without the latter the disposed instance
    // is handed back to the next subscribe() for the same config, and one expired
    // credential disables live queries for the rest of the process.
    for (final registration in _subscriptions.values.toList()) {
      if (!registration.streamController.isClosed) {
        await registration.streamController.close();
      }
    }

    _subscriptions.clear();
    onEmpty();
  }

  Future<void> _dispose() async {
    _disposed = true;
    _connected = false;
    _heartbeatTimer?.cancel();
    _reconnectTimer?.cancel();

    try {
      await requestJson(
        config,
        appPath(appId, '/realtime/disconnect'),
        method: 'POST',
        headers: <String, String>{
          'X-Connection-Id': connectionId,
        },
      );
    } catch (_) {
      // Best effort teardown.
    }

    if (_socketSubscription != null) {
      await _socketSubscription!.cancel();
    }

    try {
      if (_websocket != null) {
        await _websocket!.sink.close();
      }
    } catch (_) {
      // Ignore close failures during teardown.
    }

    _socketSubscription = null;
    _websocket = null;
    _socketId = null;
    _subscribedChannels.clear();
  }
}

class _LiveQueryRegistration {
  _LiveQueryRegistration({
    required this.localId,
    required this.collection,
    required this.where,
    required this.order,
    required this.channel,
    required this.subscriptionId,
    required this.streamController,
    required this.onEnter,
    required this.onUpdate,
    required this.onLeave,
    required this.onConnected,
    required this.onSubscribed,
    required this.onDisconnected,
    required this.onError,
  });

  final String localId;
  final String collection;
  final Map<String, dynamic>? where;
  final String? order;
  String channel;
  String subscriptionId;
  final StreamController<MoziaLiveQueryEvent> streamController;
  final MoziaLiveQueryRecordCallback? onEnter;
  final MoziaLiveQueryRecordCallback? onUpdate;
  final MoziaLiveQueryRecordCallback? onLeave;
  final MoziaLiveQueryStatusCallback? onConnected;
  final MoziaLiveQueryStatusCallback? onSubscribed;
  final MoziaLiveQueryStatusCallback? onDisconnected;
  final MoziaLiveQueryErrorCallback? onError;
}

Map<String, dynamic> _normalizeEnvelopeData(Object? data) {
  if (data is Map<String, dynamic>) {
    return data;
  }

  if (data is String && data.isNotEmpty) {
    final decoded = jsonDecode(data);
    if (decoded is Map<String, dynamic>) {
      return decoded;
    }
  }

  return const <String, dynamic>{};
}

String _connectionKey(MoziaConfig config, Object appId) {
  return [
    config.baseUrl,
    config.appKey,
    config.sessionToken ?? '',
    appId.toString(),
    config.reverbKey ?? '',
    config.reverbHost ?? '',
    config.reverbPort?.toString() ?? '',
    config.reverbSecure?.toString() ?? '',
  ].join('|');
}

String _connectionId() {
  final random = Random();
  return 'dart-${DateTime.now().microsecondsSinceEpoch}-${random.nextInt(1 << 32)}';
}

String _localSubscriptionId() {
  final random = Random();
  return 'sub-${DateTime.now().microsecondsSinceEpoch}-${random.nextInt(1 << 32)}';
}

Uri _webSocketUri(MoziaConfig config) {
  final baseUri = Uri.parse(config.baseUrl);
  final secure = config.reverbSecure ?? baseUri.scheme == 'https';
  final host = config.reverbHost ?? baseUri.host;
  final port = config.reverbPort ?? (secure ? 443 : 6001);
  final key = config.reverbKey ?? 'mozia';

  return Uri(
    scheme: secure ? 'wss' : 'ws',
    host: host,
    port: port,
    path: '/app/$key',
    queryParameters: const <String, String>{
      'protocol': '7',
      'client': 'dart',
      'version': '0.1.0',
      'flash': 'false',
    },
  );
}

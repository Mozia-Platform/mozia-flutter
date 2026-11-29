import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:meta/meta.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'client.dart';
import 'live_query_errors.dart';
import 'realtime_timing.dart';
import 'record_json.dart';
import 'types.dart';
import 'version.dart';

typedef MoziaLiveQueryRecordCallback = void Function(MoziaRecord record);
typedef MoziaLiveQueryStatusCallback = void Function();
typedef MoziaLiveQueryErrorCallback = void Function(
  Object error,
  StackTrace? stackTrace,
);

/// A realtime change to a record matching a live query.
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
        data: asObject(recordJson['data']),
        acl: null,
        included: null,
        createdAt: recordJson['created_at'] != null
            ? DateTime.parse(recordJson['created_at'] as String)
            : DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
        updatedAt: recordJson['updated_at'] != null
            ? DateTime.parse(recordJson['updated_at'] as String)
            : DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      ),
      timestamp: DateTime.parse(json['timestamp'] as String),
    );
  }

  /// The server-side subscription the event belongs to.
  final String subscriptionId;

  /// `record.created`, `record.updated`, `record.deleted` or `record.removed`.
  final String type;

  /// The collection of the record.
  final int collectionId;

  /// The record. For a removal or deletion only [MoziaRecord.id] is meaningful.
  final MoziaRecord record;

  /// When the server emitted the event.
  final DateTime timestamp;
}

/// A live query returned by [LiveQueryApi.subscribe].
class MoziaLiveQuerySubscription {
  MoziaLiveQuerySubscription({
    required this.stream,
    required Future<void> Function() onUnsubscribe,
  }) : _onUnsubscribe = onUnsubscribe;

  /// Every event of this subscription; errors are delivered here and to `onError`.
  final Stream<MoziaLiveQueryEvent> stream;
  final Future<void> Function() _onUnsubscribe;
  bool _unsubscribed = false;

  /// Stops the subscription on the server and on the socket. Safe to call twice.
  Future<void> unsubscribe() async {
    if (_unsubscribed) {
      return;
    }

    _unsubscribed = true;
    await _onUnsubscribe();
  }
}

/// Live queries over Core's realtime API and a Pusher-protocol transport (Reverb).
///
/// [MoziaConfig.reverbKey], [MoziaConfig.reverbHost] and [MoziaConfig.reverbPort] must be
/// set to the deployment's `REVERB_APP_KEY`, the host clients reach Reverb on, and its
/// port; there are no defaults, and [subscribe] fails with `REALTIME_NOT_CONFIGURED`
/// without them. TLS follows [MoziaConfig.reverbSecure], or the scheme of `serverURL`.
///
/// Failures are [MoziaError]s. Status 0 means decided by the client or the transport:
/// `REALTIME_NOT_CONFIGURED`, `REALTIME_TRANSPORT_UNAVAILABLE` (socket unreachable or
/// dropped), `REALTIME_TRANSPORT_ERROR` (a `pusher:error`, e.g. 4009 for a refused
/// channel), `REALTIME_TIMEOUT` (no channel acknowledgement) and
/// `REALTIME_SUBSCRIPTION_EXPIRED` (the server dropped the subscription; it is restored
/// automatically, and events in between are lost). Anything else is Core's answer, for
/// example 503 `REALTIME_UNAVAILABLE` on a deployment with no broadcast transport.
///
/// Delivery is best effort and at most once; there is no replay.
class LiveQueryApi {
  /// Creates the API for [config]; normally reached through [Mozia.livequery].
  const LiveQueryApi(this.config);

  /// The configuration requests are sent with.
  final MoziaConfig config;

  static final Map<String, _MoziaRealtimeConnection> _connections =
      <String, _MoziaRealtimeConnection>{};

  /// Subscribes to changes in [collection] (by name) matching [where].
  ///
  /// Resolves once Core has registered the subscription and the transport has confirmed
  /// the channel. [onEnter] receives created records, [onUpdate] updated ones and
  /// [onLeave] deleted or removed ones.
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
    checkAppId(appId);
    _requireRealtimeConfig(config);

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
  final Map<String, Completer<void>> _pendingChannels =
      <String, Completer<void>>{};

  WebSocketChannel? _websocket;
  StreamSubscription<dynamic>? _socketSubscription;
  Timer? _heartbeatTimer;
  Timer? _reconnectTimer;
  Completer<void>? _connectCompleter;
  String? _socketId;
  bool _connected = false;
  bool _disposed = false;
  bool _reconnecting = false;
  bool _restoring = false;
  bool _serverSubscribed = false;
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
    final LiveQuerySubscribeResponse response;

    try {
      await _ensureConnected();

      response = await _subscribeOnServer(
        collection: collection,
        where: where,
        order: order,
      );
    } catch (_) {
      // Nothing was registered. Without this a refused subscribe left the socket open
      // and its heartbeat timer running for the life of the process, held by a
      // connection no caller has a handle to.
      await _disposeIfIdle();
      rethrow;
    }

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

    try {
      await _subscribeChannel(response.data.channel);
    } catch (_) {
      // The caller gets the failure from this Future; release what was created for it.
      await removeSubscription(localId);
      rethrow;
    }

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
          final typed = MoziaError(
            message: 'Realtime transport is unreachable: $error',
            status: 0,
            code: 'REALTIME_TRANSPORT_UNAVAILABLE',
          );
          _notifyError(typed, stackTrace);
          if (!completer.isCompleted) {
            completer.completeError(typed, stackTrace);
          }
        },
        onDone: () {
          _heartbeatTimer?.cancel();
          final wasDisposed = _disposed;
          _connected = false;
          _socketId = null;
          _subscribedChannels.clear();
          _failPendingChannels(MoziaError(
            message: 'Realtime socket closed before the channel was confirmed.',
            status: 0,
            code: 'REALTIME_TRANSPORT_UNAVAILABLE',
          ));

          for (final registration in _subscriptions.values) {
            registration.onDisconnected?.call();
          }

          if (!completer.isCompleted) {
            completer.completeError(MoziaError(
              message: 'Realtime socket closed before connecting.',
              status: 0,
              code: 'REALTIME_TRANSPORT_UNAVAILABLE',
            ));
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

      if (event == 'pusher_internal:subscription_succeeded') {
        final channel = envelope['channel']?.toString();
        final pending = _pendingChannels[channel];
        if (pending != null && !pending.isCompleted) {
          pending.complete();
        }
        return;
      }

      if (event == 'pusher:error') {
        // Status 0: this is the transport talking, not an HTTP response. The Pusher code
        // (4001 unknown app key, 4009 unauthorized channel, ...) is kept in the message.
        final pusherCode = data['code']?.toString();
        final error = MoziaError(
          message: '${data['message']?.toString() ?? 'Realtime socket error'}'
              '${pusherCode == null ? '' : ' (Pusher error $pusherCode)'}',
          status: 0,
          code: 'REALTIME_TRANSPORT_ERROR',
        );

        // Before the connection is established, the error belongs to whoever is
        // connecting; while a channel is awaiting its acknowledgement, to that
        // subscribe. Neither is a failure of the subscriptions already running.
        if (!(_connectCompleter?.isCompleted ?? true)) {
          _connectCompleter!.completeError(error);
        } else if (_pendingChannels.isNotEmpty) {
          _failPendingChannels(error);
        } else {
          _notifyError(error, null);
        }
        return;
      }

      if (event == 'record.created' ||
          event == 'record.updated' ||
          event == 'record.deleted' ||
          event == 'record.removed') {
        final liveEvent =
            decodeShape(() => MoziaLiveQueryEvent.fromJson(appId, data), 0);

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
    _heartbeatTimer = Timer.periodic(realtimeHeartbeatInterval, (_) async {
      if (_restoring || _disposed || !_connected) {
        return;
      }

      try {
        final response = await requestJson(
          config,
          appPath(appId, '/realtime/heartbeat'),
          method: 'POST',
          headers: <String, String>{
            'X-Connection-Id': connectionId,
          },
        );

        // 200 with `active: false`: the server already dropped this connection's
        // subscriptions (a heartbeat was missed for longer than the 120 s TTL, e.g. while
        // the app was suspended). The socket is still up, so nothing else would notice;
        // events would simply stop. Report it and subscribe again.
        final body = response['data'];
        if (body is Map && body['active'] == false && !_restoring) {
          _notifyError(
            MoziaError(
              message: 'The realtime subscription expired on the server and is '
                  'being restored; events in between were not delivered.',
              status: 0,
              code: 'REALTIME_SUBSCRIPTION_EXPIRED',
            ),
            null,
          );
          await _restoreSubscriptions();
        }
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

    _serverSubscribed = true;
    return LiveQuerySubscribeResponse.fromJson(json);
  }

  Future<void> _subscribeChannel(String channel) async {
    if (_socketId == null || _subscribedChannels.contains(channel)) {
      return;
    }

    if (_pendingChannels[channel] case final pending?) {
      return pending.future;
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

    // Resolved by `pusher_internal:subscription_succeeded` for this channel. Until then
    // the transport has not attached the socket to the channel, and an event published
    // in between is lost -- so the subscription is not reported as ready before it.
    final acknowledged = Completer<void>();
    _pendingChannels[channel] = acknowledged;

    try {
      _send(<String, dynamic>{
        'event': 'pusher:subscribe',
        'data': <String, dynamic>{
          'auth': auth['auth'],
          'channel': channel,
        },
      });

      await acknowledged.future.timeout(
        realtimeSubscribeTimeout,
        onTimeout: () => throw MoziaError(
          message: 'The realtime transport did not confirm the channel within '
              '${realtimeSubscribeTimeout.inMilliseconds} ms.',
          status: 0,
          code: 'REALTIME_TIMEOUT',
        ),
      );
    } finally {
      if (identical(_pendingChannels[channel], acknowledged)) {
        _pendingChannels.remove(channel);
      }
    }

    _subscribedChannels.add(channel);
  }

  void _failPendingChannels(MoziaError error) {
    for (final pending in _pendingChannels.values.toList()) {
      if (!pending.isCompleted) {
        pending.completeError(error);
      }
    }
  }

  Future<void> _restoreSubscriptions() async {
    _reconnecting = false;
    _restoring = true;

    try {
      await _restoreSubscriptionsOnce();
    } finally {
      _restoring = false;
    }
  }

  Future<void> _restoreSubscriptionsOnce() async {
    // After a reconnect the new socket holds no channel; after an expiry on a live
    // socket the old channels are still attached and will never carry anything again.
    for (final channel in _subscribedChannels) {
      _send(<String, dynamic>{
        'event': 'pusher:unsubscribe',
        'data': <String, dynamic>{'channel': channel},
      });
    }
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
      try {
        await _subscribeChannel(channel);
      } catch (error, stackTrace) {
        for (final registration in _subscriptions.values) {
          if (registration.channel == channel) {
            _notifyRegistrationError(registration, error, stackTrace);
          }
        }
        transientFailure = true;
      }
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

  Future<void> _disposeIfIdle() async {
    if (_subscriptions.isEmpty && !_disposed) {
      await _dispose();
      onEmpty();
    }
  }

  Future<void> _dispose() async {
    _disposed = true;
    _connected = false;
    _heartbeatTimer?.cancel();
    _reconnectTimer?.cancel();
    _failPendingChannels(MoziaError(
      message: 'Realtime connection closed.',
      status: 0,
      code: 'REALTIME_TRANSPORT_UNAVAILABLE',
    ));

    if (_serverSubscribed) {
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

/// Realtime needs the deployment's Reverb key, host and port. There are no defaults:
/// the previous ones (key `mozia`, port 6001) matched no real Reverb deployment, so a
/// client that omitted them dialled a socket that could never work.
void _requireRealtimeConfig(MoziaConfig config) {
  final missing = <String>[
    if (config.reverbKey == null || config.reverbKey!.isEmpty) 'reverbKey',
    if (config.reverbHost == null || config.reverbHost!.isEmpty) 'reverbHost',
    if (config.reverbPort == null) 'reverbPort',
  ];

  if (missing.isNotEmpty) {
    throw MoziaError(
      message: 'Realtime is not configured: set ${missing.join(', ')} in '
          'MoziaConfig to your deployment\'s Reverb settings.',
      status: 0,
      code: 'REALTIME_NOT_CONFIGURED',
    );
  }
}

Uri _webSocketUri(MoziaConfig config) {
  final secure =
      config.reverbSecure ?? Uri.parse(config.baseUrl).scheme == 'https';

  return Uri(
    scheme: secure ? 'wss' : 'ws',
    host: config.reverbHost,
    port: config.reverbPort,
    path: '/app/${config.reverbKey}',
    queryParameters: const <String, String>{
      'protocol': '7',
      'client': 'dart',
      'version': moziaFlutterVersion,
      'flash': 'false',
    },
  );
}

import 'dart:async';

import 'client.dart';
import 'installations.dart';
import 'types.dart';

/// The lifecycle state of the current device's push registration.
enum MoziaPushRegistrationStatus {
  /// No session and/or no token yet — nothing to register.
  idle,

  /// A register or token-rotation request is in flight.
  registering,

  /// The current token is registered for the current session.
  registered,

  /// The last attempt for the current session+token failed; see [MoziaPushRegistrationState.error].
  failed,
}

/// An immutable snapshot of a [MoziaPushTokenManager]'s registration state.
class MoziaPushRegistrationState {
  /// Creates a state snapshot.
  const MoziaPushRegistrationState({
    required this.status,
    this.installation,
    this.error,
  });

  /// The lifecycle status.
  final MoziaPushRegistrationStatus status;

  /// The installation Core returned on the last success, if any.
  final PushInstallation? installation;

  /// The last non-stale error for the current session+token, if any.
  final MoziaError? error;

  @override
  String toString() =>
      'MoziaPushRegistrationState(status: $status, error: ${error?.code})';
}

/// An optional, provider-agnostic helper that keeps the current device's push installation in sync
/// with the current app-user session, without a server key (Mozia Core 1.3.0).
///
/// It coordinates two independent async streams — the device's FCM/APNs token and the session —
/// and calls only [InstallationsApi] (`Mozia.installations`). The application remains responsible
/// for obtaining its native token and configuring its provider; this helper never requests
/// permissions, initializes Firebase, registers for remote notifications, or presents anything.
///
/// Correctness under concurrency:
///  - every session change (login / logout / account switch) bumps a session generation;
///  - sync operations are serialized and coalesced (one in flight at a time), so two near-
///    simultaneous token-refresh events converge to a single installation rather than racing two
///    registrations (which would create a duplicate row in Core);
///  - a result whose session generation is stale is discarded, so a late callback can never bind a
///    token to a newer user session. Discarding a stale response does NOT cancel the server-side
///    request; ownership and fencing on the server are the backstop.
///
/// The raw device token is never logged by this helper. Call [dispose] to release the state stream.
class MoziaPushTokenManager {
  /// Creates a manager for one device/app. [deviceType] is the platform; [pushType] the transport.
  MoziaPushTokenManager({
    required this.appId,
    required this.deviceType,
    this.pushType,
    this.appVersion,
    this.locale,
  });

  /// The app this device belongs to.
  final Object appId;

  /// The device platform.
  final MoziaDeviceType deviceType;

  /// The push transport, when known.
  final MoziaPushProvider? pushType;

  /// Optional application version forwarded as installation metadata.
  final String? appVersion;

  /// Optional locale forwarded as installation metadata.
  final String? locale;

  final StreamController<MoziaPushRegistrationState> _states =
      StreamController<MoziaPushRegistrationState>.broadcast();

  Mozia? _client;
  String? _token;
  String? _registeredToken;
  int _sessionGeneration = 0;
  bool _syncing = false;
  bool _pending = false;
  bool _disposed = false;
  Future<void> _current = Future<void>.value();
  MoziaPushRegistrationState _state =
      const MoziaPushRegistrationState(status: MoziaPushRegistrationStatus.idle);

  /// The current registration state.
  MoziaPushRegistrationState get state => _state;

  /// A broadcast stream of registration-state changes.
  Stream<MoziaPushRegistrationState> get states => _states.stream;

  /// Whether the current token is registered for the current session.
  bool get isRegistered =>
      _token != null && _token == _registeredToken;

  /// The token this manager currently holds.
  String? get currentToken => _token;

  /// The authenticated client changed. Pass the session-scoped client on login / account switch, or
  /// `null` on logout. A new client starts a fresh session with no prior registration, so the next
  /// sync registers rather than rotates.
  void setClient(Mozia? client) {
    if (_disposed || identical(client, _client)) return;
    _client = client;
    _registeredToken = null;
    _sessionGeneration++;
    _emit(const MoziaPushRegistrationState(
        status: MoziaPushRegistrationStatus.idle));
    _kick();
  }

  /// The device push token changed — the initial token, or a provider refresh. Pass `null` to
  /// forget it. Safe before authentication: the token is held and registered once a session exists.
  void setToken(String? token) {
    if (_disposed || token == _token) return;
    _token = token;
    _kick();
  }

  /// Re-attempt a sync, e.g. after connectivity returns following an offline failure.
  void retry() {
    if (_disposed) return;
    _kick();
  }

  /// Resolves when the current (coalesced) reconciliation settles. Useful to await on bootstrap.
  Future<void> whenIdle() => _current;

  /// Remove this device's installation for the current session — current-device logout cleanup.
  ///
  /// Waits for any in-flight registration to settle first, so a register that is already dispatched
  /// cannot resurrect the row after the delete; a request dispatched only after this point is
  /// prevented by bumping the session generation. Idempotent and never throws for an absent row.
  /// Does NOT end the auth session — call `mozia.auth.logout(appId)` (or
  /// `auth.logout(appId, deleteInstallation: true)`) for that.
  Future<void> remove() async {
    if (_disposed) return;
    await whenIdle();
    final client = _client;
    _registeredToken = null;
    _sessionGeneration++;
    if (!_hasSession(client)) {
      _emit(const MoziaPushRegistrationState(
          status: MoziaPushRegistrationStatus.idle));
      return;
    }
    try {
      await client!.installations.remove(appId);
    } on MoziaError {
      // Already gone / no session: nothing to clean up. Not surfaced as fatal.
    }
    _emit(const MoziaPushRegistrationState(
        status: MoziaPushRegistrationStatus.idle));
  }

  /// Releases the state stream. After disposal the manager ignores further calls.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _sessionGeneration++;
    _states.close();
  }

  void _kick() {
    if (_syncing) {
      _pending = true;
      return;
    }
    _current = _run();
  }

  Future<void> _run() async {
    _syncing = true;
    try {
      do {
        _pending = false;
        await _syncOnce();
      } while (_pending && !_disposed);
    } finally {
      _syncing = false;
    }
  }

  Future<void> _syncOnce() async {
    final client = _client;
    final token = _token;
    final gen = _sessionGeneration;

    if (_disposed || client == null || token == null) return;
    // Client present but no session yet (logged out / pre-auth): wait for a session.
    if (!_hasSession(client)) return;
    // Already in sync for this session.
    if (token == _registeredToken) return;

    final isRotation = _registeredToken != null;
    _emit(const MoziaPushRegistrationState(
        status: MoziaPushRegistrationStatus.registering));
    try {
      final installation = isRotation
          ? await client.installations.updateToken(appId, token)
          : await client.installations.register(
              appId,
              deviceToken: token,
              deviceType: deviceType,
              pushType: pushType,
              appVersion: appVersion,
              locale: locale,
            );

      // Stale: the session changed while this request was in flight. Discard its result so it can
      // never record a registration against the wrong session.
      if (_disposed || gen != _sessionGeneration) return;

      _registeredToken = token;
      _emit(MoziaPushRegistrationState(
        status: MoziaPushRegistrationStatus.registered,
        installation: installation,
      ));
    } on MoziaError catch (e) {
      if (_disposed || gen != _sessionGeneration) return;
      // No session yet is not a failure the app must act on; a session change will re-drive this.
      if (e.code == 'UNAUTHENTICATED') {
        _emit(const MoziaPushRegistrationState(
            status: MoziaPushRegistrationStatus.idle));
        return;
      }
      _emit(MoziaPushRegistrationState(
        status: MoziaPushRegistrationStatus.failed,
        error: e,
      ));
    }
  }

  bool _hasSession(Mozia? client) {
    final token = client?.config.sessionToken;
    return token != null && token.isNotEmpty;
  }

  void _emit(MoziaPushRegistrationState state) {
    _state = state;
    if (!_disposed && !_states.isClosed) {
      _states.add(state);
    }
  }
}

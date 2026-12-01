import 'client.dart';
import 'types.dart';

/// The platform a device installation runs on. The wire values are exactly what Core accepts
/// (`ios`, `android`, `web`, `desktop`).
enum MoziaDeviceType {
  ios,
  android,
  web,
  desktop;

  /// The value sent to Core.
  String get wire => name;
}

/// The push transport a token belongs to. An FCM registration token and a native APNs device
/// token are different things — never send one to the other provider.
enum MoziaPushProvider {
  /// Firebase Cloud Messaging registration token (Android, and iOS via Firebase).
  fcm,

  /// Apple Push Notification service device token (iOS, supplied by the OS).
  apns;

  /// The value sent to Core.
  String get wire => name;
}

/// A device push installation, as Core returns it from the self-management routes.
///
/// The raw device token is never returned by Core; only a short, non-reversible
/// [deviceTokenSuffix] (the last few characters) is, enough to recognise a device without
/// exposing a send-capable identifier. Reuses the existing [MoziaError]/model conventions.
class PushInstallation {
  /// Creates an installation model. Normally built by [PushInstallation.fromJson].
  const PushInstallation({
    required this.id,
    required this.appId,
    this.deviceTokenSuffix,
    this.deviceType,
    this.appUserId,
    this.appVersion,
    this.locale,
    this.pushType,
    this.createdAt,
    this.updatedAt,
  });

  /// Decodes Core's `InstallationResource`. Tolerant of absent optional fields.
  factory PushInstallation.fromJson(Map<String, dynamic> json) {
    return PushInstallation(
      id: (json['id'] as num).toInt(),
      appId: (json['app_id'] as num).toInt(),
      deviceTokenSuffix: json['device_token_suffix'] as String?,
      deviceType: json['device_type'] as String?,
      appUserId: (json['app_user_id'] as num?)?.toInt(),
      appVersion: json['app_version'] as String?,
      locale: json['locale'] as String?,
      pushType: json['push_type'] as String?,
      createdAt: json['created_at'] != null
          ? DateTime.parse(json['created_at'] as String)
          : null,
      updatedAt: json['updated_at'] != null
          ? DateTime.parse(json['updated_at'] as String)
          : null,
    );
  }

  /// The installation id.
  final int id;

  /// The app the installation belongs to.
  final int appId;

  /// The last characters of the device token (masked). Never the full token.
  final String? deviceTokenSuffix;

  /// The device platform (`ios`, `android`, `web`, `desktop`).
  final String? deviceType;

  /// The app user who owns this installation (the authenticated session's user).
  final int? appUserId;

  /// The application version last reported for this device.
  final String? appVersion;

  /// The device locale last reported.
  final String? locale;

  /// The push transport (`fcm`, `apns`).
  final String? pushType;

  /// When the installation row was created.
  final DateTime? createdAt;

  /// When the installation row was last updated.
  final DateTime? updatedAt;
}

/// Self-management of the current device's push installation, for an authenticated app user
/// (Mozia Core 1.3.0).
///
/// Every call uses the public app key plus the app user's session token (`X-Mozia-Session-Token`)
/// — never a server key. Core scopes every operation to the caller's own session-bound
/// installation:
///
///  - the owner is the session's app user, never a client-supplied `app_user_id`;
///  - the installation acted on is the one bound to this session, never one named by an id or by a
///    bare device token, so knowing another device's token or id grants nothing;
///  - responses carry only a masked [PushInstallation.deviceTokenSuffix].
///
/// Without a session these methods fail locally with code `UNAUTHENTICATED` and send no request.
/// Privileged sending and provider configuration are server-only and are not exposed here.
class InstallationsApi {
  /// Creates the API for [config]; normally reached through `Mozia.installations`.
  const InstallationsApi(this.config);

  /// The configuration requests are sent with.
  final MoziaConfig config;

  /// `POST /api/apps/{app}/me/installation` — register (or re-register) the caller's device.
  ///
  /// A token already owned by a different, logged-in user is NOT transferred: Core answers 409
  /// `INSTALLATION_OWNERSHIP_CONFLICT`. Account switching on a shared device therefore requires the
  /// previous user to log out (or remove the installation) first.
  Future<PushInstallation> register(
    Object appId, {
    required String deviceToken,
    required MoziaDeviceType deviceType,
    MoziaPushProvider? pushType,
    String? appVersion,
    String? locale,
  }) async {
    _requireSession();
    if (deviceToken.isEmpty) {
      throw MoziaError(
        message: 'deviceToken must not be empty.',
        status: 0,
        code: 'INVALID_ARGUMENT',
      );
    }

    final json = await requestJson(
      config,
      appPath(appId, '/me/installation'),
      method: 'POST',
      body: <String, dynamic>{
        'device_token': deviceToken,
        'device_type': deviceType.wire,
        if (pushType != null) 'push_type': pushType.wire,
        if (appVersion != null) 'app_version': appVersion,
        if (locale != null) 'locale': locale,
      },
    );

    return decodeShape(
      () => PushInstallation.fromJson(
          (json['data'] as Map).cast<String, dynamic>()),
      201,
    );
  }

  /// `PATCH /api/apps/{app}/me/installation` — rotate the caller's own device token in place.
  ///
  /// The caller's session-bound installation is updated; a token that already names another device
  /// is never adopted — Core answers 409 `INSTALLATION_TOKEN_CONFLICT`.
  Future<PushInstallation> updateToken(Object appId, String deviceToken) async {
    _requireSession();
    if (deviceToken.isEmpty) {
      throw MoziaError(
        message: 'deviceToken must not be empty.',
        status: 0,
        code: 'INVALID_ARGUMENT',
      );
    }

    final json = await requestJson(
      config,
      appPath(appId, '/me/installation'),
      method: 'PATCH',
      body: <String, dynamic>{'device_token': deviceToken},
    );

    return decodeShape(
      () => PushInstallation.fromJson(
          (json['data'] as Map).cast<String, dynamic>()),
      200,
    );
  }

  /// `PATCH /api/apps/{app}/me/installation` — update permitted, non-identifying metadata of the
  /// caller's own installation. Ownership, the session link and the device token are never changed
  /// here. At least one field must be given.
  Future<PushInstallation> updateMetadata(
    Object appId, {
    MoziaDeviceType? deviceType,
    MoziaPushProvider? pushType,
    String? appVersion,
    String? locale,
  }) async {
    _requireSession();
    final body = <String, dynamic>{
      if (deviceType != null) 'device_type': deviceType.wire,
      if (pushType != null) 'push_type': pushType.wire,
      if (appVersion != null) 'app_version': appVersion,
      if (locale != null) 'locale': locale,
    };
    if (body.isEmpty) {
      throw MoziaError(
        message: 'updateMetadata needs at least one field to change.',
        status: 0,
        code: 'INVALID_ARGUMENT',
      );
    }

    final json = await requestJson(
      config,
      appPath(appId, '/me/installation'),
      method: 'PATCH',
      body: body,
    );

    return decodeShape(
      () => PushInstallation.fromJson(
          (json['data'] as Map).cast<String, dynamic>()),
      200,
    );
  }

  /// `DELETE /api/apps/{app}/me/installation` — remove the caller's own device installation.
  /// Idempotent at the contract level: Core answers success even when there was nothing to remove.
  Future<void> remove(Object appId) async {
    _requireSession();
    await requestJson(
      config,
      appPath(appId, '/me/installation'),
      method: 'DELETE',
    );
  }

  /// Fails locally, before any request, when no session token is configured — so an unauthenticated
  /// caller never issues an unauthorized request. Use `Mozia.withSession(token)` first.
  void _requireSession() {
    if (config.sessionToken == null || config.sessionToken!.isEmpty) {
      throw MoziaError(
        message: 'Device installation management requires an app-user session. '
            'Authenticate and use Mozia.withSession(token) first.',
        status: 0,
        code: 'UNAUTHENTICATED',
      );
    }
  }
}

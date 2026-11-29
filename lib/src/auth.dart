import 'client.dart';
import 'types.dart';

/// App-user authentication. Every method works with the public app key alone.
///
/// A success body without the documented shape fails with [MoziaError] code
/// `INVALID_RESPONSE`, never a `TypeError`.
class AuthApi {
  /// Creates the API for [config]; normally reached through [Mozia.auth].
  const AuthApi(this.config);

  /// The configuration requests are sent with.
  final MoziaConfig config;

  /// Creates an app user and returns a session.
  Future<AuthResponse> signup(Object appId, SignupParams params) async {
    final json = await requestJson(
      config,
      appPath(appId, '/auth/signup'),
      method: 'POST',
      body: params.toJson(),
    );

    return decodeShape(() => AuthResponse.fromJson(json), 201);
  }

  /// Signs an app user in and returns a session. Use the token with [Mozia.withSession].
  Future<AuthResponse> login(Object appId, LoginParams params) async {
    final json = await requestJson(
      config,
      appPath(appId, '/auth/login'),
      method: 'POST',
      body: params.toJson(),
    );

    return decodeShape(() => AuthResponse.fromJson(json), 200);
  }

  /// Revokes the current session token; it answers 401 afterwards.
  Future<LogoutResponse> logout(Object appId,
      {bool deleteInstallation = false}) async {
    final json = await requestJson(
      config,
      appPath(appId, '/auth/logout'),
      method: 'POST',
      body: <String, dynamic>{
        'delete_installation': deleteInstallation,
      },
    );

    return decodeShape(() => LogoutResponse.fromJson(json), 200);
  }

  /// The app user the current session belongs to.
  Future<MeResponse> me(Object appId) async {
    final json = await requestJson(
      config,
      appPath(appId, '/auth/me'),
    );

    return decodeShape(() => MeResponse.fromJson(json), 200);
  }
}

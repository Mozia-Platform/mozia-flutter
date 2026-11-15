import 'client.dart';
import 'types.dart';

class AuthApi {
  const AuthApi(this.config);

  final MoziaConfig config;

  Future<AuthResponse> signup(Object appId, SignupParams params) async {
    final json = await requestJson(
      config,
      appPath(appId, '/auth/signup'),
      method: 'POST',
      body: params.toJson(),
    );

    return AuthResponse.fromJson(json);
  }

  Future<AuthResponse> login(Object appId, LoginParams params) async {
    final json = await requestJson(
      config,
      appPath(appId, '/auth/login'),
      method: 'POST',
      body: params.toJson(),
    );

    return AuthResponse.fromJson(json);
  }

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

    return LogoutResponse.fromJson(json);
  }

  Future<MeResponse> me(Object appId) async {
    final json = await requestJson(
      config,
      appPath(appId, '/auth/me'),
    );

    return MeResponse.fromJson(json);
  }
}

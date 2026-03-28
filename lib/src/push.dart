import 'client.dart';
import 'types.dart';

class PushApi {
  const PushApi(this.config);

  final MoziaConfig config;

  Future<PushSendResponse> send(Object appId, PushPayload payload) async {
    final json = await requestJson(
      config,
      appPath(appId, '/push/send'),
      method: 'POST',
      body: payload.toJson(),
    );

    return PushSendResponse.fromJson(json);
  }

  Future<InstallationResponse> register(
    Object appId, {
    required String deviceToken,
    String deviceType = 'android',
    int? appUserId,
    String? appVersion,
    String? locale,
    String? pushType,
  }) async {
    final json = await requestJson(
      config,
      appPath(appId, '/installations'),
      method: 'POST',
      body: <String, dynamic>{
        'device_token': deviceToken,
        'device_type': deviceType,
        if (appUserId != null) 'app_user_id': appUserId,
        if (appVersion != null) 'app_version': appVersion,
        if (locale != null) 'locale': locale,
        if (pushType != null) 'push_type': pushType,
      },
    );

    return InstallationResponse.fromJson(json);
  }
}


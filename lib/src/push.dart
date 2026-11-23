import 'types.dart';
import 'unsupported.dart';

/// Push notifications are not available to client SDKs in Mozia Core 1.0.
///
/// Core serves `POST /push/send` and `/installations` only to a server (REST) key or a
/// dashboard session, and a client must never hold a server key. Both methods are kept
/// for source compatibility and fail locally, without a request, with a [MoziaError]
/// whose code is `CLIENT_UNSUPPORTED` and status is 0. Send push from your own server.
class PushApi {
  const PushApi(this.config);

  final MoziaConfig config;

  /// Always fails with `CLIENT_UNSUPPORTED`; no request is sent.
  @Deprecated('Push requires a server key and is not available to client SDKs '
      'in Mozia Core 1.0. Send push from your own server.')
  Future<PushSendResponse> send(Object appId, PushPayload payload) async {
    throw clientUnsupported('Push');
  }

  /// Always fails with `CLIENT_UNSUPPORTED`; no request is sent.
  @Deprecated(
      'Push installations require a server key and are not available to '
      'client SDKs in Mozia Core 1.0.')
  Future<InstallationResponse> register(
    Object appId, {
    required String deviceToken,
    String deviceType = 'android',
    int? appUserId,
    String? appVersion,
    String? locale,
    String? pushType,
  }) async {
    throw clientUnsupported('Push installations');
  }
}

import 'types.dart';
import 'unsupported.dart';

/// Cloud Functions are not available to client SDKs in Mozia Core 1.0.
///
/// Core serves `/functions` only to a server (REST) key or a dashboard session, and
/// cloud code is disabled by default (`CLOUD_CODE_DISABLED`). [invoke] is kept for source
/// compatibility and fails locally, without a request, with a [MoziaError] whose code is
/// `CLIENT_UNSUPPORTED` and status is 0.
class FunctionsApi {
  const FunctionsApi(this.config);

  final MoziaConfig config;

  /// Always fails with `CLIENT_UNSUPPORTED`; no request is sent.
  @Deprecated('Cloud Functions require a server key and are not available to '
      'client SDKs in Mozia Core 1.0.')
  Future<FunctionResponse> invoke(
    Object appId,
    String name, {
    Map<String, dynamic> params = const <String, dynamic>{},
  }) async {
    throw clientUnsupported('Cloud Functions');
  }
}

import 'client.dart';
import 'types.dart';

class FunctionsApi {
  const FunctionsApi(this.config);

  final MoziaConfig config;

  Future<FunctionResponse> invoke(
    Object appId,
    String name, {
    Map<String, dynamic> params = const <String, dynamic>{},
  }) async {
    final json = await requestJson(
      config,
      appPath(appId, '/functions/$name'),
      method: 'POST',
      body: <String, dynamic>{'params': params},
    );

    return FunctionResponse.fromJson(json);
  }
}


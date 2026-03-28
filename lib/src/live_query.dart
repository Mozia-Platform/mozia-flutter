import 'client.dart';
import 'types.dart';

typedef MoziaLiveQueryUnsubscribe = Future<void> Function();

class LiveQueryApi {
  const LiveQueryApi(this.config);

  final MoziaConfig config;

  Future<MoziaLiveQueryUnsubscribe> subscribe(
    Object appId,
    String collection, {
    Map<String, dynamic>? where,
    String? order,
  }) async {
    final json = await requestJson(
      config,
      appPath(appId, '/realtime/subscribe'),
      method: 'POST',
      body: <String, dynamic>{
        'collection': collection,
        if (where != null) 'where': where,
        if (order != null) 'order': order,
      },
    );

    final response = LiveQuerySubscribeResponse.fromJson(json);

    return () async {
      await requestNoContent(
        config,
        appPath(appId, '/realtime/unsubscribe'),
        method: 'POST',
        body: <String, dynamic>{
          'collection': collection,
          'subscription_id': response.data.subscriptionId,
        },
      );
    };
  }
}


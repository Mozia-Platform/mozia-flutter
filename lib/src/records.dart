import 'client.dart';
import 'types.dart';

class RecordsApi {
  const RecordsApi(this.config);

  final MoziaConfig config;

  Future<PaginatedResponse<MoziaRecord>> query(
    Object appId,
    int collectionId, [
    QueryParams params = const QueryParams(),
  ]) async {
    final json = await requestJson(
      config,
      appPath(appId, '/collections/$collectionId/records'),
      queryParameters: params.toQueryParameters(),
    );

    return PaginatedResponse<MoziaRecord>.fromJson(
      json,
      MoziaRecord.fromJson,
    );
  }

  Future<RecordResponse> get(
      Object appId, int collectionId, int recordId) async {
    final json = await requestJson(
      config,
      appPath(appId, '/collections/$collectionId/records/$recordId'),
    );

    return RecordResponse.fromJson(json);
  }

  /// Creates a record.
  ///
  /// Requires an app-user session token — a public app key alone is not authorized
  /// to write. Without [acl] the record is owner-scoped: readable and writable by
  /// its creator only.
  Future<RecordResponse> create(
    Object appId,
    int collectionId,
    Map<String, dynamic> data, {
    Map<String, dynamic>? acl,
  }) async {
    final json = await requestJson(
      config,
      appPath(appId, '/collections/$collectionId/records'),
      method: 'POST',
      body: <String, dynamic>{
        'data': data,
        if (acl != null) 'acl': acl,
      },
    );

    return RecordResponse.fromJson(json);
  }

  /// Updates a record. Only the record's creator may pass [acl].
  Future<RecordResponse> update(
    Object appId,
    int collectionId,
    int recordId,
    Map<String, dynamic> data, {
    Map<String, dynamic>? acl,
  }) async {
    final json = await requestJson(
      config,
      appPath(appId, '/collections/$collectionId/records/$recordId'),
      method: 'PUT',
      body: <String, dynamic>{
        'data': data,
        if (acl != null) 'acl': acl,
      },
    );

    return RecordResponse.fromJson(json);
  }

  /// Partial update. Resolves to the same server-side handler as [update], so only
  /// the record's creator may pass [acl].
  Future<RecordResponse> patch(
    Object appId,
    int collectionId,
    int recordId,
    Map<String, dynamic> data, {
    Map<String, dynamic>? acl,
  }) async {
    final json = await requestJson(
      config,
      appPath(appId, '/collections/$collectionId/records/$recordId'),
      method: 'PATCH',
      body: <String, dynamic>{
        'data': data,
        if (acl != null) 'acl': acl,
      },
    );

    return RecordResponse.fromJson(json);
  }

  Future<void> delete(Object appId, int collectionId, int recordId) async {
    await requestNoContent(
      config,
      appPath(appId, '/collections/$collectionId/records/$recordId'),
      method: 'DELETE',
    );
  }
}

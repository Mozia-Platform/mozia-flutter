import 'client.dart';
import 'types.dart';

/// Records of a collection.
///
/// Reads with a public key alone need the collection opened to public keys; writes need
/// an app-user session ([Mozia.withSession]) and app-user permissions on the collection.
///
/// A create, update or patch by a caller that may write the record but not read it
/// resolves to a receipt: [MoziaRecord.readable] is `false` and [MoziaRecord.data] is
/// empty (Core 1.1.2). A body that is not a record fails with [MoziaError] code
/// `INVALID_RESPONSE`.
class RecordsApi {
  /// Creates the API for [config]; normally reached through [Mozia.records].
  const RecordsApi(this.config);

  /// The configuration requests are sent with.
  final MoziaConfig config;

  /// Lists records matching [params].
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

    return decodeShape(
      () => PaginatedResponse.fromJson(json, MoziaRecord.fromJson),
      200,
    );
  }

  /// Full-text search across the caller's readable records (`GET /search`). Returns a page
  /// in the same shape as [query]; hidden fields never contribute a match.
  Future<PaginatedResponse<MoziaRecord>> search(
    Object appId,
    String query, {
    int? limit,
    int? skip,
    int? collectionId,
  }) async {
    final params = <String, String>{'q': query};
    if (limit != null) params['limit'] = '$limit';
    if (skip != null) params['skip'] = '$skip';
    if (collectionId != null) params['collection_id'] = '$collectionId';

    final json = await requestJson(
      config,
      appPath(appId, '/search'),
      queryParameters: params,
    );

    return decodeShape(
      () => PaginatedResponse.fromJson(json, MoziaRecord.fromJson),
      200,
    );
  }

  /// Reads one record.
  Future<RecordResponse> get(
      Object appId, int collectionId, int recordId) async {
    final json = await requestJson(
      config,
      appPath(appId, '/collections/$collectionId/records/$recordId'),
    );

    return decodeShape(() => RecordResponse.fromJson(json), 200);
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

    return decodeShape(() => RecordResponse.fromJson(json), 201);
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

    return decodeShape(() => RecordResponse.fromJson(json), 200);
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

    return decodeShape(() => RecordResponse.fromJson(json), 200);
  }

  /// Deletes a record.
  Future<void> delete(Object appId, int collectionId, int recordId) async {
    await requestNoContent(
      config,
      appPath(appId, '/collections/$collectionId/records/$recordId'),
      method: 'DELETE',
    );
  }
}

import 'dart:typed_data';

import 'package:cross_file/cross_file.dart';
import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';

import 'client.dart';
import 'types.dart';

class FilesApi {
  const FilesApi(this.config);

  final MoziaConfig config;

  Future<FileListResponse> list(
    Object appId, {
    int limit = 20,
    int skip = 0,
  }) async {
    final json = await requestJson(
      config,
      appPath(appId, '/files'),
      queryParameters: <String, String>{
        'limit': '$limit',
        'skip': '$skip',
      },
    );

    return FileListResponse.fromJson(json);
  }

  Future<FileResponse> upload(
    Object appId,
    XFile file, {
    String? filename,
  }) async {
    final bytes = await file.readAsBytes();
    return uploadBytes(
      appId,
      bytes,
      filename: filename ?? file.name,
      mimeType: file.mimeType,
    );
  }

  Future<FileResponse> uploadBytes(
    Object appId,
    Uint8List bytes, {
    String filename = 'file',
    String? mimeType,
  }) async {
    final uri = moziaUri(config, appPath(appId, '/files'));
    final request = http.MultipartRequest('POST', uri)
      ..headers.addAll(moziaHeaders(config))
      ..files.add(
        http.MultipartFile.fromBytes(
          'file',
          bytes,
          filename: filename,
          contentType: mimeType == null ? null : MediaType.parse(mimeType),
        ),
      );

    final streamedResponse = await request.send();
    final response = await http.Response.fromStream(streamedResponse);
    final json = decodeResponse(response);

    return FileResponse.fromJson(json);
  }

  Future<Uint8List> downloadBytes(Object appId, int fileId) async {
    final response = await http.get(
      moziaUri(config, appPath(appId, '/files/$fileId')),
      headers: moziaHeaders(config),
    );

    if (response.statusCode < 200 || response.statusCode >= 300) {
      decodeResponse(response);
    }

    return response.bodyBytes;
  }

  @Deprecated('A bare URL is not authenticated. Use downloadBytes instead.')
  String getUrl(Object appId, int fileId) {
    return '${config.baseUrl}${appPath(appId, '/files/$fileId')}';
  }

  Future<void> delete(Object appId, int fileId) async {
    await requestNoContent(
      config,
      appPath(appId, '/files/$fileId'),
      method: 'DELETE',
    );
  }
}

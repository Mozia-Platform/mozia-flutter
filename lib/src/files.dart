import 'dart:convert';
import 'dart:typed_data';

import 'package:cross_file/cross_file.dart';
import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';

import 'client.dart';
import 'types.dart';

/// Files. Uploads need an app-user session ([Mozia.withSession]); a file without an ACL
/// is readable and writable by its uploader only.
class FilesApi {
  /// Creates the API for [config]; normally reached through [Mozia.files].
  const FilesApi(this.config);

  /// Core's upload limit: `max:51200` (kilobytes) in UploadFileRequest, i.e. 50 MiB.
  /// A proxy or PHP's `upload_max_filesize` in front of Core may be lower.
  static const int maxUploadBytes = 51200 * 1024;

  /// The configuration requests are sent with.
  final MoziaConfig config;

  /// Lists the files the caller may read.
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

    return decodeShape(() => FileListResponse.fromJson(json), 200);
  }

  /// Uploads [file]. Files over [maxUploadBytes] fail locally with
  /// `PAYLOAD_TOO_LARGE` (status 0) before they are read.
  ///
  /// [acl] restricts who can read or write the file, in Core's shape, for example
  /// `{'read': {'public': false, 'app_users': [7]}, 'write': {'app_users': [7]}}`.
  Future<FileResponse> upload(
    Object appId,
    XFile file, {
    String? filename,
    Map<String, dynamic>? acl,
  }) async {
    _checkSize(await file.length());

    final bytes = await file.readAsBytes();
    return uploadBytes(
      appId,
      bytes,
      filename: filename ?? file.name,
      mimeType: file.mimeType,
      acl: acl,
    );
  }

  /// Uploads [bytes] as a file. See [upload] for [acl] and the size limit.
  Future<FileResponse> uploadBytes(
    Object appId,
    Uint8List bytes, {
    String filename = 'file',
    String? mimeType,
    Map<String, dynamic>? acl,
  }) async {
    _checkSize(bytes.length);

    final uri = moziaUri(config, appPath(appId, '/files'));
    final request = http.MultipartRequest('POST', uri)
      ..headers.addAll(moziaHeaders(config))
      // Core decodes a string `acl` as JSON before validating it.
      ..fields.addAll(<String, String>{
        if (acl != null) 'acl': jsonEncode(acl),
      })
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

    return decodeShape(
      () => FileResponse.fromJson(json),
      response.statusCode,
    );
  }

  /// Downloads a file's bytes with the configured key and session.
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

  static void _checkSize(int length) {
    if (length > maxUploadBytes) {
      throw MoziaError(
        message: 'The file is $length bytes; Mozia Core accepts at most '
            '$maxUploadBytes bytes (50 MiB).',
        status: 0,
        code: 'PAYLOAD_TOO_LARGE',
      );
    }
  }

  @Deprecated('A bare URL is not authenticated. Use downloadBytes instead.')
  String getUrl(Object appId, int fileId) {
    return '${config.baseUrl}${appPath(appId, '/files/$fileId')}';
  }

  /// Deletes a file.
  Future<void> delete(Object appId, int fileId) async {
    await requestNoContent(
      config,
      appPath(appId, '/files/$fileId'),
      method: 'DELETE',
    );
  }
}

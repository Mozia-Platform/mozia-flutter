import 'dart:convert';

import 'package:http/http.dart' as http;

import 'auth.dart';
import 'files.dart';
import 'functions.dart';
import 'installations.dart';
import 'live_query.dart';
import 'push.dart';
import 'records.dart';
import 'types.dart';

/// A Mozia client: one entry point per feature, all sharing [config].
class Mozia {
  /// Creates a client for [config].
  Mozia({required this.config})
      : auth = AuthApi(config),
        records = RecordsApi(config),
        files = FilesApi(config),
        push = PushApi(config),
        installations = InstallationsApi(config),
        functions = FunctionsApi(config),
        livequery = LiveQueryApi(config);

  /// The server, key and realtime settings every call uses.
  final MoziaConfig config;

  /// App-user signup, login, logout and the current user.
  final AuthApi auth;

  /// Records: queries, reads and writes.
  final RecordsApi records;

  /// Files: upload, list, download and delete.
  final FilesApi files;

  /// Push. Not available to client SDKs; see [PushApi].
  final PushApi push;

  /// Self-management of the current device's push installation (Mozia Core 1.3.0). Requires an
  /// app-user session via [withSession]; see [InstallationsApi].
  final InstallationsApi installations;

  /// Cloud Functions. Not available to client SDKs; see [FunctionsApi].
  final FunctionsApi functions;

  /// Realtime live queries.
  final LiveQueryApi livequery;

  /// A client identical to this one that sends [sessionToken] as the app user's
  /// session (`X-Mozia-Session-Token`). Record writes and file uploads need one.
  Mozia withSession(String sessionToken) {
    return Mozia(
      config: config.copyWith(sessionToken: sessionToken),
    );
  }
}

final RegExp _positiveInteger = RegExp(r'^[1-9][0-9]*$');

/// Core binds `{app}` by numeric id. A non-numeric id reaches the database and answers a
/// code-less 500, so it is refused here, before any request, as `INVALID_ARGUMENT`.
void checkAppId(Object appId) {
  final valid = appId is int
      ? appId > 0
      : appId is String && _positiveInteger.hasMatch(appId);

  if (!valid) {
    throw MoziaError(
      message: 'appId must be a positive integer app id, got "$appId".',
      status: 0,
      code: 'INVALID_ARGUMENT',
    );
  }
}

String appPath(Object appId, String path) {
  checkAppId(appId);
  return '/api/apps/$appId$path';
}

Uri moziaUri(MoziaConfig config, String path,
    [Map<String, String>? queryParameters]) {
  // Joined, not resolved: `Uri.resolve('/api/...')` replaces the whole path, so a server
  // mounted under a prefix (`https://host/mozia`) lost the prefix on every request.
  final baseUri = Uri.parse(config.baseUrl);
  final prefix = baseUri.path.endsWith('/')
      ? baseUri.path.substring(0, baseUri.path.length - 1)
      : baseUri.path;
  final resolved = baseUri.replace(
    path: '$prefix${path.startsWith('/') ? path : '/$path'}',
  );

  if (queryParameters == null || queryParameters.isEmpty) {
    return resolved;
  }

  return resolved.replace(
    queryParameters: {
      ...resolved.queryParameters,
      ...queryParameters,
    },
  );
}

Map<String, String> moziaHeaders(MoziaConfig config,
    {Map<String, String>? extra}) {
  final headers = <String, String>{
    'Accept': 'application/json',
    'X-Mozia-App-Key': config.appKey,
  };

  if (config.sessionToken case final token?) {
    headers['X-Mozia-Session-Token'] = token;
  }

  if (extra != null) {
    headers.addAll(extra);
  }

  return headers;
}

Future<Map<String, dynamic>> requestJson(
  MoziaConfig config,
  String path, {
  String method = 'GET',
  Object? body,
  Map<String, String>? queryParameters,
  Map<String, String>? headers,
}) async {
  final uri = moziaUri(config, path, queryParameters);
  final requestHeaders = moziaHeaders(
    config,
    extra: {
      if (body != null) 'Content-Type': 'application/json',
      ...?headers,
    },
  );

  late final http.Response response;
  final encodedBody = body == null ? null : jsonEncode(body);

  switch (method) {
    case 'POST':
      response =
          await http.post(uri, headers: requestHeaders, body: encodedBody);
      break;
    case 'PUT':
      response =
          await http.put(uri, headers: requestHeaders, body: encodedBody);
      break;
    case 'PATCH':
      response =
          await http.patch(uri, headers: requestHeaders, body: encodedBody);
      break;
    case 'DELETE':
      response =
          await http.delete(uri, headers: requestHeaders, body: encodedBody);
      break;
    default:
      response = await http.get(uri, headers: requestHeaders);
      break;
  }

  return decodeResponse(response);
}

Future<void> requestNoContent(
  MoziaConfig config,
  String path, {
  String method = 'DELETE',
  Object? body,
  Map<String, String>? queryParameters,
  Map<String, String>? headers,
}) async {
  await requestJson(
    config,
    path,
    method: method,
    body: body,
    queryParameters: queryParameters,
    headers: headers,
  );
}

/// Runs [decode] over a body that was valid JSON, and reports a body without the expected
/// shape (a missing id, a timestamp that is not a date) as `INVALID_RESPONSE` with [status],
/// instead of letting a `TypeError` or `FormatException` escape from a call that promised a
/// [MoziaError]. Record `data`, `acl` and `included` never get here: every shape Core sends
/// for them decodes.
T decodeShape<T>(T Function() decode, int status) {
  try {
    return decode();
  } on TypeError {
    throw _unreadable(status);
  } on FormatException {
    throw _unreadable(status);
  }
}

MoziaError _unreadable(int status) {
  return MoziaError(
    message: 'The server returned a response the SDK cannot read.',
    status: status,
    code: 'INVALID_RESPONSE',
  );
}

Map<String, dynamic> decodeResponse(http.Response response) {
  if (response.statusCode < 200 || response.statusCode >= 300) {
    throw MoziaError.fromResponse(response);
  }

  if (response.body.trim().isEmpty) {
    return const <String, dynamic>{};
  }

  final Object? decoded;
  try {
    decoded = jsonDecode(response.body);
  } on FormatException {
    // A 2xx that is not JSON is not Core talking (a captive portal, a proxy page, a
    // misrouted base URL). Report it as the SDK's typed error rather than letting a
    // FormatException escape from a call that promised a MoziaError.
    throw MoziaError(
      message: 'The server returned a response that is not JSON.',
      status: response.statusCode,
      code: 'INVALID_RESPONSE',
    );
  }

  if (decoded is Map<String, dynamic>) {
    return decoded;
  }

  return <String, dynamic>{'data': decoded};
}

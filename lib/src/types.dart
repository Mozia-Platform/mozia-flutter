import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart' show parseHttpDate;
import 'package:meta/meta.dart';

@immutable
class MoziaConfig {
  const MoziaConfig({
    required this.serverURL,
    required this.appKey,
    this.sessionToken,
    this.reverbKey,
    this.reverbHost,
    this.reverbPort,
    this.reverbSecure,
  });

  final String serverURL;
  final String appKey;
  final String? sessionToken;
  final String? reverbKey;
  final String? reverbHost;
  final int? reverbPort;
  final bool? reverbSecure;

  String get baseUrl => serverURL.endsWith('/')
      ? serverURL.substring(0, serverURL.length - 1)
      : serverURL;

  MoziaConfig copyWith({
    String? serverURL,
    String? appKey,
    String? sessionToken,
    String? reverbKey,
    String? reverbHost,
    int? reverbPort,
    bool? reverbSecure,
  }) {
    return MoziaConfig(
      serverURL: serverURL ?? this.serverURL,
      appKey: appKey ?? this.appKey,
      sessionToken: sessionToken ?? this.sessionToken,
      reverbKey: reverbKey ?? this.reverbKey,
      reverbHost: reverbHost ?? this.reverbHost,
      reverbPort: reverbPort ?? this.reverbPort,
      reverbSecure: reverbSecure ?? this.reverbSecure,
    );
  }
}

/// The error every SDK call fails with.
///
/// [status] is the HTTP status, or `0` when the failure was decided locally and no
/// request was sent (for example [code] `CLIENT_UNSUPPORTED`). [code] is Core's
/// machine-readable code (`VALIDATION_ERROR`, `RATE_LIMIT`, ...) when the server sent one.
class MoziaError implements Exception {
  MoziaError({
    required this.message,
    required this.status,
    this.code,
    this.errors,
    this.retryAfter,
  });

  final String message;
  final int status;
  final String? code;
  final Map<String, List<String>>? errors;

  /// How long the server asked the client to wait, from `Retry-After`. Null when the
  /// response has none; Core 1.0 sends none with its 429 `RATE_LIMIT`.
  final Duration? retryAfter;

  factory MoziaError.fromResponse(http.Response response) {
    Map<String, dynamic> body = const <String, dynamic>{};

    if (response.body.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(response.body);
        if (decoded is Map<String, dynamic>) {
          body = decoded;
        }
      } on FormatException {
        body = const <String, dynamic>{};
      }
    }

    // Type-checked, never cast: a proxy or a misbehaving server can put anything in
    // these fields, and a failed cast would throw from inside the error path.
    final message = body['message'];
    final code = body['code'];

    return MoziaError(
      message: message is String && message.isNotEmpty
          ? message
          : 'Request failed: ${response.statusCode}',
      status: response.statusCode,
      code: code is String ? code : null,
      // Tolerant on purpose. A server that has nothing to say for a field answers
      // `"errors": []`, and a hard cast to Map turned that into a TypeError thrown
      // from inside the error path -- the client crashed instead of reporting the
      // failure it was handed.
      errors: _parseErrors(body['errors']),
      retryAfter: _parseRetryAfter(response.headers['retry-after']),
    );
  }

  /// `Retry-After` is either delay-seconds or an HTTP-date (RFC 9110 10.2.3).
  static Duration? _parseRetryAfter(String? raw) {
    if (raw == null || raw.trim().isEmpty) {
      return null;
    }

    final seconds = int.tryParse(raw.trim());
    if (seconds != null) {
      return seconds < 0 ? Duration.zero : Duration(seconds: seconds);
    }

    try {
      final delay =
          parseHttpDate(raw.trim()).difference(DateTime.now().toUtc());
      return delay.isNegative ? Duration.zero : delay;
    } on FormatException {
      return null;
    }
  }

  @override
  String toString() =>
      'MoziaError(status: $status, message: $message, code: $code)';

  /// Reads a validation-error map, accepting anything the server might send without
  /// throwing from inside the error path.
  static Map<String, List<String>> _parseErrors(Object? raw) {
    if (raw is! Map) {
      return const <String, List<String>>{};
    }

    final parsed = <String, List<String>>{};

    raw.forEach((key, value) {
      parsed[key.toString()] = value is List
          ? value.map((item) => item.toString()).toList()
          : <String>[value.toString()];
    });

    return parsed;
  }
}

@immutable
class PaginationMeta {
  const PaginationMeta({
    this.total,
    this.limit,
    this.skip,
    this.nextCursor,
    this.prevCursor,
  });

  factory PaginationMeta.fromJson(Map<String, dynamic> json) {
    return PaginationMeta(
      total: (json['total'] as num?)?.toInt(),
      limit: (json['limit'] as num?)?.toInt(),
      skip: (json['skip'] as num?)?.toInt(),
      nextCursor: json['next_cursor'] as String?,
      prevCursor: json['prev_cursor'] as String?,
    );
  }

  final int? total;
  final int? limit;
  final int? skip;
  final String? nextCursor;
  final String? prevCursor;
}

class PaginatedResponse<T> {
  const PaginatedResponse({
    required this.data,
    this.meta,
  });

  final List<T> data;
  final PaginationMeta? meta;

  factory PaginatedResponse.fromJson(
    Map<String, dynamic> json,
    T Function(Map<String, dynamic>) fromItem,
  ) {
    return PaginatedResponse<T>(
      data: ((json['data'] as List?) ?? const [])
          .map((item) => fromItem((item as Map).cast<String, dynamic>()))
          .toList(),
      meta: json['meta'] is Map<String, dynamic>
          ? PaginationMeta.fromJson(json['meta'] as Map<String, dynamic>)
          : null,
    );
  }
}

@immutable
class QueryParams {
  const QueryParams({
    this.where,
    this.order,
    this.limit,
    this.skip,
    this.cursor,
    this.cursorDirection,
    this.cursorDirectionLegacy,
    this.includeTotal,
    this.includeTotalLegacy,
  });

  final Map<String, dynamic>? where;
  final String? order;
  final int? limit;
  final int? skip;
  final String? cursor;
  final String? cursorDirection;
  final String? cursorDirectionLegacy;
  final bool? includeTotal;
  final bool? includeTotalLegacy;

  Map<String, String> toQueryParameters() {
    return <String, String>{
      if (where != null) 'where': jsonEncode(where),
      if (order != null) 'order': order!,
      if (limit != null) 'limit': '$limit',
      if (skip != null) 'skip': '$skip',
      if (cursor != null) 'cursor': cursor!,
      if (cursorDirection != null) 'cursorDirection': cursorDirection!,
      if (cursorDirectionLegacy != null)
        'cursor_direction': cursorDirectionLegacy!,
      if (includeTotal == false) 'includeTotal': 'false',
      if (includeTotalLegacy == false) 'include_total': 'false',
    };
  }
}

@immutable
class MoziaRecord {
  const MoziaRecord({
    required this.id,
    required this.appId,
    required this.collectionId,
    required this.data,
    this.acl,
    this.included,
    required this.createdAt,
    required this.updatedAt,
  });

  factory MoziaRecord.fromJson(Map<String, dynamic> json) {
    return MoziaRecord(
      id: (json['id'] as num).toInt(),
      appId: (json['app_id'] as num).toInt(),
      collectionId: (json['collection_id'] as num).toInt(),
      data: (json['data'] as Map? ?? const <String, dynamic>{})
          .cast<String, dynamic>(),
      acl: (json['acl'] as Map?)?.cast<String, dynamic>(),
      included: (json['included'] as Map?)?.cast<String, dynamic>(),
      createdAt: DateTime.parse(json['created_at'] as String),
      updatedAt: DateTime.parse(json['updated_at'] as String),
    );
  }

  final int id;
  final int appId;
  final int collectionId;
  final Map<String, dynamic> data;
  final Map<String, dynamic>? acl;
  final Map<String, dynamic>? included;
  final DateTime createdAt;
  final DateTime updatedAt;
}

@immutable
class MoziaFile {
  const MoziaFile({
    required this.id,
    required this.appId,
    required this.filename,
    this.path,
    required this.mimeType,
    required this.size,
    required this.createdAt,
    this.updatedAt,
  });

  factory MoziaFile.fromJson(Map<String, dynamic> json) {
    return MoziaFile(
      id: (json['id'] as num).toInt(),
      appId: (json['app_id'] as num).toInt(),
      filename: json['filename'] as String,
      path: json['path'] as String?,
      mimeType: json['mime_type'] as String,
      size: (json['size'] as num).toInt(),
      createdAt: DateTime.parse(json['created_at'] as String),
      updatedAt: json['updated_at'] != null
          ? DateTime.parse(json['updated_at'] as String)
          : null,
    );
  }

  final int id;
  final int appId;
  final String filename;
  final String? path;
  final String mimeType;
  final int size;
  final DateTime createdAt;
  final DateTime? updatedAt;
}

@immutable
class AppUserIdentity {
  const AppUserIdentity({
    required this.id,
    this.name,
    this.email,
  });

  factory AppUserIdentity.fromJson(Map<String, dynamic> json) {
    return AppUserIdentity(
      id: (json['id'] as num).toInt(),
      name: json['name'] as String?,
      email: json['email'] as String?,
    );
  }

  final int id;
  final String? name;
  final String? email;
}

@immutable
class SessionInfo {
  const SessionInfo({
    required this.id,
    this.expiresAt,
  });

  factory SessionInfo.fromJson(Map<String, dynamic> json) {
    return SessionInfo(
      id: (json['id'] as num).toInt(),
      expiresAt: json['expires_at'] != null
          ? DateTime.parse(json['expires_at'] as String)
          : null,
    );
  }

  final int id;
  final DateTime? expiresAt;
}

@immutable
class InstallationInfo {
  const InstallationInfo({
    required this.id,
    this.deviceType,
  });

  factory InstallationInfo.fromJson(Map<String, dynamic> json) {
    return InstallationInfo(
      id: (json['id'] as num).toInt(),
      deviceType: json['device_type'] as String?,
    );
  }

  final int id;
  final String? deviceType;
}

@immutable
class AuthPayload {
  const AuthPayload({
    required this.user,
    required this.sessionToken,
    this.session,
    this.installation,
  });

  factory AuthPayload.fromJson(Map<String, dynamic> json) {
    return AuthPayload(
      user: AppUserIdentity.fromJson(
          (json['user'] as Map).cast<String, dynamic>()),
      sessionToken: json['session_token'] as String,
      session: json['session'] is Map<String, dynamic>
          ? SessionInfo.fromJson(json['session'] as Map<String, dynamic>)
          : null,
      installation: json['installation'] is Map<String, dynamic>
          ? InstallationInfo.fromJson(
              json['installation'] as Map<String, dynamic>)
          : null,
    );
  }

  final AppUserIdentity user;
  final String sessionToken;
  final SessionInfo? session;
  final InstallationInfo? installation;
}

@immutable
class AuthResponse {
  const AuthResponse({
    required this.success,
    required this.data,
    this.message,
  });

  factory AuthResponse.fromJson(Map<String, dynamic> json) {
    return AuthResponse(
      success: json['success'] as bool? ?? false,
      data: AuthPayload.fromJson((json['data'] as Map).cast<String, dynamic>()),
      message: json['message'] as String?,
    );
  }

  final bool success;
  final AuthPayload data;
  final String? message;
}

@immutable
class MeResponse {
  const MeResponse({
    required this.success,
    required this.user,
  });

  factory MeResponse.fromJson(Map<String, dynamic> json) {
    final data = (json['data'] as Map).cast<String, dynamic>();
    return MeResponse(
      success: json['success'] as bool? ?? false,
      user: AppUserIdentity.fromJson(
          (data['user'] as Map).cast<String, dynamic>()),
    );
  }

  final bool success;
  final AppUserIdentity user;
}

@immutable
class LogoutResponse {
  const LogoutResponse({
    required this.success,
    this.message,
  });

  factory LogoutResponse.fromJson(Map<String, dynamic> json) {
    return LogoutResponse(
      success: json['success'] as bool? ?? false,
      message: json['message'] as String?,
    );
  }

  final bool success;
  final String? message;
}

/// Optional device metadata recorded against the session and used to create or
/// update a push installation. Only these three fields are accepted by the server.
@immutable
class DeviceInfo {
  const DeviceInfo({this.deviceName, this.os, this.browser});

  final String? deviceName;
  final String? os;
  final String? browser;

  Map<String, dynamic> toJson() => <String, dynamic>{
        if (deviceName != null) 'device_name': deviceName,
        if (os != null) 'os': os,
        if (browser != null) 'browser': browser,
      };
}

/// App-user signup payload.
///
/// Everything but [deviceInfo] is required, and [passwordConfirmation] is not a
/// formality: the server validates `password` with `confirmed`, so a signup without
/// it is rejected with 422 rather than quietly accepted.
@immutable
class SignupParams {
  const SignupParams({
    required this.name,
    required this.email,
    required this.password,
    required this.passwordConfirmation,
    this.deviceInfo,
  });

  final String name;
  final String email;
  final String password;

  /// Must equal [password]. Sent as `password_confirmation`.
  final String passwordConfirmation;
  final DeviceInfo? deviceInfo;

  Map<String, dynamic> toJson() {
    final device = deviceInfo?.toJson();

    return <String, dynamic>{
      'name': name,
      'email': email,
      'password': password,
      'password_confirmation': passwordConfirmation,
      if (device != null && device.isNotEmpty) 'device_info': device,
    };
  }
}

@immutable
class LoginParams {
  const LoginParams({
    required this.email,
    required this.password,
    this.deviceInfo,
  });

  final String email;
  final String password;
  final DeviceInfo? deviceInfo;

  Map<String, dynamic> toJson() {
    final device = deviceInfo?.toJson();

    return <String, dynamic>{
      'email': email,
      'password': password,
      if (device != null && device.isNotEmpty) 'device_info': device,
    };
  }
}

@immutable
class PushPayload {
  const PushPayload({
    required this.title,
    required this.body,
    this.data,
    this.userIds,
    this.channels,
  });

  final String title;
  final String body;
  final Map<String, dynamic>? data;
  final List<int>? userIds;
  final List<String>? channels;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'title': title,
        'body': body,
        if (data != null) 'data': data,
        if (userIds != null) 'user_ids': userIds,
        if (channels != null) 'channels': channels,
      };
}

@immutable
class Installation {
  const Installation({
    required this.id,
    required this.appId,
    this.platform,
    this.token,
    this.userId,
    this.channels,
    required this.createdAt,
  });

  factory Installation.fromJson(Map<String, dynamic> json) {
    return Installation(
      id: (json['id'] as num).toInt(),
      appId: (json['app_id'] as num).toInt(),
      platform: json['platform'] as String?,
      token: json['token'] as String?,
      userId: (json['user_id'] as num?)?.toInt(),
      channels:
          (json['channels'] as List?)?.map((item) => item.toString()).toList(),
      createdAt: DateTime.parse(json['created_at'] as String),
    );
  }

  final int id;
  final int appId;
  final String? platform;
  final String? token;
  final int? userId;
  final List<String>? channels;
  final DateTime createdAt;
}

@immutable
class PushSendResult {
  const PushSendResult({
    required this.queued,
    required this.message,
  });

  factory PushSendResult.fromJson(Map<String, dynamic> json) {
    return PushSendResult(
      queued: (json['queued'] as num).toInt(),
      message: json['message'] as String,
    );
  }

  final int queued;
  final String message;
}

@immutable
class PushSendResponse {
  const PushSendResponse({required this.data});

  factory PushSendResponse.fromJson(Map<String, dynamic> json) {
    return PushSendResponse(
      data: PushSendResult.fromJson(
          (json['data'] as Map).cast<String, dynamic>()),
    );
  }

  final PushSendResult data;
}

@immutable
class InstallationResponse {
  const InstallationResponse({required this.data});

  factory InstallationResponse.fromJson(Map<String, dynamic> json) {
    return InstallationResponse(
      data:
          Installation.fromJson((json['data'] as Map).cast<String, dynamic>()),
    );
  }

  final Installation data;
}

@immutable
class FunctionResult {
  const FunctionResult({this.result});

  factory FunctionResult.fromJson(Map<String, dynamic> json) {
    return FunctionResult(result: json['result']);
  }

  final dynamic result;
}

@immutable
class FunctionResponse {
  const FunctionResponse({required this.data});

  factory FunctionResponse.fromJson(Map<String, dynamic> json) {
    return FunctionResponse(
      data: FunctionResult.fromJson(
          (json['data'] as Map).cast<String, dynamic>()),
    );
  }

  final FunctionResult data;
}

@immutable
class RecordResponse {
  const RecordResponse({required this.data});

  factory RecordResponse.fromJson(Map<String, dynamic> json) {
    return RecordResponse(
      data: MoziaRecord.fromJson((json['data'] as Map).cast<String, dynamic>()),
    );
  }

  final MoziaRecord data;
}

@immutable
class FileResponse {
  const FileResponse({required this.data});

  factory FileResponse.fromJson(Map<String, dynamic> json) {
    return FileResponse(
      data: MoziaFile.fromJson((json['data'] as Map).cast<String, dynamic>()),
    );
  }

  final MoziaFile data;
}

@immutable
class FileListResponse {
  const FileListResponse({
    required this.data,
    this.meta,
  });

  factory FileListResponse.fromJson(Map<String, dynamic> json) {
    return FileListResponse(
      data: ((json['data'] as List?) ?? const [])
          .map((item) =>
              MoziaFile.fromJson((item as Map).cast<String, dynamic>()))
          .toList(),
      meta: json['meta'] is Map<String, dynamic>
          ? PaginationMeta.fromJson(json['meta'] as Map<String, dynamic>)
          : null,
    );
  }

  final List<MoziaFile> data;
  final PaginationMeta? meta;
}

@immutable
class LiveQuerySubscriptionPayload {
  const LiveQuerySubscriptionPayload({
    required this.subscriptionId,
    required this.channel,
    required this.collection,
  });

  factory LiveQuerySubscriptionPayload.fromJson(Map<String, dynamic> json) {
    return LiveQuerySubscriptionPayload(
      subscriptionId: json['subscription_id'] as String,
      channel: json['channel'] as String,
      collection: json['collection'] as String,
    );
  }

  final String subscriptionId;
  final String channel;
  final String collection;
}

@immutable
class LiveQuerySubscribeResponse {
  const LiveQuerySubscribeResponse({required this.data});

  factory LiveQuerySubscribeResponse.fromJson(Map<String, dynamic> json) {
    return LiveQuerySubscribeResponse(
      data: LiveQuerySubscriptionPayload.fromJson(
          (json['data'] as Map).cast<String, dynamic>()),
    );
  }

  final LiveQuerySubscriptionPayload data;
}

/// The Dart and Flutter client for Mozia Core (1.0 and 1.1).
///
/// Create a [Mozia] client with a [MoziaConfig] holding a public app key, sign an app user
/// in with [AuthApi.login], and use the session client from [Mozia.withSession] for
/// [RecordsApi], [FilesApi] and [LiveQueryApi]. Every failure is a [MoziaError].
library mozia_flutter;

export 'src/auth.dart';
// Only the client: the HTTP helpers in client.dart are internal and must not become
// public API.
export 'src/client.dart' show Mozia;
export 'src/files.dart';
export 'src/functions.dart';
export 'src/live_query.dart';
export 'src/push.dart';
export 'src/records.dart';
export 'src/types.dart';

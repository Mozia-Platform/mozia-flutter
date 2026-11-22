import 'types.dart';

/// The failure for a feature Core 1.0 serves only to server keys.
///
/// Built locally, with status 0, and returned before any request is made: a client SDK
/// never holds a server key, so the request could only fail and would advertise the
/// endpoint for nothing. Not exported from the public barrel.
MoziaError clientUnsupported(String feature) {
  return MoziaError(
    message:
        '$feature requires a server key and is not available to client SDKs '
        'in Mozia Core 1.0.',
    status: 0,
    code: 'CLIENT_UNSUPPORTED',
  );
}

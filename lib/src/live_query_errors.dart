import 'types.dart';

/// How a live-query failure is classified decides whether the client retries, abandons
/// one subscription, or tears the whole connection down.
///
/// Deliberately NOT exported from `package:mozia_flutter/mozia_flutter.dart`: these are
/// internal rules, and `@visibleForTesting` would not have kept them out of the public
/// API — it is analyzer-only, so exported members stay importable and show up in the
/// generated docs. Tests import this file directly, which is legal inside the package.

/// Credential-level failures: the key or session itself is no longer good, so every
/// subscription on this connection is finished and reconnecting cannot help.
bool isPermanentAuthorizationError(Object error) {
  return error is MoziaError && (error.status == 401 || error.status == 403);
}

/// Failures that are permanent for ONE subscription but say nothing about the others.
///
/// A denied subscribe answers 404 — deliberately the same answer the server gives for a
/// collection that does not exist, so that a server-only collection is not confirmed to
/// exist. Either way a retry cannot succeed, so classifying 404 as transient turned an
/// un-granted collection into an endless reconnect loop.
bool isPermanentSubscriptionError(Object error) {
  return isPermanentAuthorizationError(error) ||
      (error is MoziaError && error.status == 404);
}

import 'package:mozia_flutter/src/live_query_errors.dart';
import 'package:mozia_flutter/src/types.dart';
import 'package:test/test.dart';

/// COMPAT-01 — how a live-query failure is classified decides whether the client
/// retries, gives up on one subscription, or tears the whole connection down.
///
/// Getting 404 wrong was not cosmetic: it is the answer the server gives for a
/// collection the caller may not reach, and treating it as transient meant an
/// un-granted collection produced an endless reconnect loop in shipped apps.
void main() {
  MoziaError error(int status) =>
      MoziaError(message: 'denied', status: status, code: 'NOT_FOUND');

  group('credential-level failures stop the whole connection', () {
    test('401 is a permanent authorization failure', () {
      expect(isPermanentAuthorizationError(error(401)), isTrue);
    });

    test('403 is a permanent authorization failure', () {
      expect(isPermanentAuthorizationError(error(403)), isTrue);
    });

    test('404 is not a credential failure — it concerns one collection', () {
      expect(isPermanentAuthorizationError(error(404)), isFalse);
    });

    test('server and transport errors are not permanent', () {
      expect(isPermanentAuthorizationError(error(500)), isFalse);
      expect(isPermanentAuthorizationError(error(502)), isFalse);
      expect(
          isPermanentAuthorizationError(Exception('socket closed')), isFalse);
    });
  });

  group('subscription-level failures stop one subscription', () {
    test('404 is permanent for the subscription that received it', () {
      // The collection is absent, or closed to this caller. Either way retrying
      // cannot change the answer.
      expect(isPermanentSubscriptionError(error(404)), isTrue);
    });

    test('credential failures are permanent here too', () {
      expect(isPermanentSubscriptionError(error(401)), isTrue);
      expect(isPermanentSubscriptionError(error(403)), isTrue);
    });

    test('a 500 stays retryable so a flaky gateway still recovers', () {
      expect(isPermanentSubscriptionError(error(500)), isFalse);
      expect(isPermanentSubscriptionError(error(503)), isFalse);
    });

    test('a non-HTTP error stays retryable', () {
      expect(
          isPermanentSubscriptionError(Exception('connection reset')), isFalse);
      expect(isPermanentSubscriptionError('offline'), isFalse);
    });

    test('429 stays retryable — the rate limit lifts', () {
      expect(isPermanentSubscriptionError(error(429)), isFalse);
    });
  });
}

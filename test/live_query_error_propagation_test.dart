// Deterministic. No Core, no token, no external WebSocket service: the transport is a
// local port that is opened to find a free number and then closed, so connecting to it
// is refused immediately and identically on every machine.
//
// These cover HOW a setup failure is delivered, not what the server says.
import 'dart:async';
import 'dart:io';

import 'package:mozia_flutter/mozia_flutter.dart';
import 'package:test/test.dart';

/// A port nothing is listening on. Bound then released, so the number is real and free.
Future<int> closedPort() async {
  final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = socket.port;
  await socket.close();
  return port;
}

MoziaConfig configFor(int port) => MoziaConfig(
      serverURL: 'http://127.0.0.1:1',
      appKey: 'mz_test_key',
      reverbKey: 'mozia',
      reverbHost: '127.0.0.1',
      reverbPort: port,
      reverbSecure: false,
    );

/// Runs [body] in a guarded zone and reports every error that escaped it.
Future<List<Object>> escapedErrors(Future<void> Function() body) async {
  final escaped = <Object>[];
  final done = Completer<void>();

  runZonedGuarded(() async {
    try {
      await body();
    } finally {
      if (!done.isCompleted) done.complete();
    }
  }, (error, stack) {
    escaped.add(error);
  });

  await done.future;
  // Give any unawaited future an opportunity to deliver its error to the zone.
  await Future<void>.delayed(const Duration(milliseconds: 300));
  return escaped;
}

void main() {
  group('subscription setup failure', () {
    test('is delivered to the caller through the returned Future', () async {
      final port = await closedPort();
      final client = Mozia(config: configFor(port));

      await expectLater(
        client.livequery
            .subscribe(1, 'notes')
            .timeout(const Duration(seconds: 5)),
        throwsA(isA<Object>()),
        reason: 'the caller must be able to observe a setup failure',
      );
    });

    test('does NOT also escape as an unhandled zone error once handled',
        () async {
      final port = await closedPort();
      final client = Mozia(config: configFor(port));

      final escaped = await escapedErrors(() async {
        try {
          await client.livequery
              .subscribe(1, 'notes')
              .timeout(const Duration(seconds: 5));
        } catch (_) {
          // Handled by the caller, which is the whole point.
        }
      });

      expect(
        escaped,
        isEmpty,
        reason: 'a handled setup failure must not also reach the zone; '
            'escaped: ${escaped.map((e) => e.runtimeType).toList()}',
      );
    });

    test('delivers the failure exactly once to the caller', () async {
      final port = await closedPort();
      final client = Mozia(config: configFor(port));

      var caught = 0;
      final escaped = await escapedErrors(() async {
        try {
          await client.livequery
              .subscribe(1, 'notes')
              .timeout(const Duration(seconds: 5));
        } catch (_) {
          caught++;
        }
      });

      expect(caught, 1, reason: 'the Future must complete with the error once');
      expect(escaped, isEmpty,
          reason: 'and nothing may be reported a second time');
    });

    test('repeated failures do not accumulate unhandled errors', () async {
      final port = await closedPort();
      final client = Mozia(config: configFor(port));

      final escaped = await escapedErrors(() async {
        for (var i = 0; i < 3; i++) {
          try {
            await client.livequery.subscribe(1, 'notes$i');
          } catch (_) {
            // handled each time
          }
        }
      });

      expect(escaped, isEmpty,
          reason: 'escaped after three handled failures: '
              '${escaped.map((e) => e.runtimeType).toList()}');
    });

    test(
        'an unhandled setup failure still surfaces, rather than being swallowed',
        () async {
      final port = await closedPort();
      final client = Mozia(config: configFor(port));

      // Nothing catches it here: the error must still be observable somewhere.
      final escaped = await escapedErrors(() async {
        await client.livequery
            .subscribe(1, 'notes')
            .timeout(const Duration(seconds: 5));
      });

      expect(escaped, isNotEmpty,
          reason: 'an unhandled failure must not be silently discarded');
    });
  });
}

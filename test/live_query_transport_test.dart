// Deterministic realtime tests over a LOCAL fake transport (test/support/fake_realtime.dart):
// a dart:io HTTP server standing in for Core's realtime endpoints, and a dart:io
// WebSocket speaking the Pusher frames this client needs. No Core, no token, no external
// service -- these run in ordinary CI.
//
// What they do NOT prove: that a real Reverb server behaves this way. test/live does.
import 'dart:async';

import 'package:mozia_flutter/mozia_flutter.dart';
import 'package:test/test.dart';

import 'support/fake_realtime.dart';

Future<List<Object>> escaped(Future<void> Function() body) async {
  final errors = <Object>[];
  final done = Completer<void>();
  runZonedGuarded(() async {
    try {
      await body();
    } finally {
      if (!done.isCompleted) done.complete();
    }
  }, (e, _) => errors.add(e));
  await done.future;
  await Future<void>.delayed(const Duration(milliseconds: 250));
  return errors;
}

void main() {
  test('a successful subscription returns a usable stream', () async {
    final fake = await FakeRealtime.start();
    addTearDown(fake.stop);

    final client = Mozia(config: fake.config);
    final sub = await client.livequery
        .subscribe(1, 'notes')
        .timeout(const Duration(seconds: 10));

    expect(sub.stream, isA<Stream<MoziaLiveQueryEvent>>());
    await sub.unsubscribe();
  });

  test('events reach the stream, and are not lost', () async {
    final fake = await FakeRealtime.start();
    addTearDown(fake.stop);

    final client = Mozia(config: fake.config);
    final sub = await client.livequery
        .subscribe(1, 'notes')
        .timeout(const Duration(seconds: 10));

    final seen = <int>[];
    final got3 = Completer<void>();
    final listener = sub.stream.listen((event) {
      seen.add(event.record.id);
      if (seen.length == 3 && !got3.isCompleted) got3.complete();
    });

    await Future<void>.delayed(const Duration(milliseconds: 50));
    fake.emitRecordEvent(id: 1);
    fake.emitRecordEvent(id: 2, type: 'record.updated');
    fake.emitRecordEvent(id: 3, type: 'record.deleted');

    await got3.future.timeout(const Duration(seconds: 10));
    expect(seen, <int>[1, 2, 3]);

    await listener.cancel();
    await sub.unsubscribe();
  });

  test('an event is delivered exactly once per subscription', () async {
    final fake = await FakeRealtime.start();
    addTearDown(fake.stop);

    final client = Mozia(config: fake.config);
    final sub = await client.livequery
        .subscribe(1, 'notes')
        .timeout(const Duration(seconds: 10));

    var count = 0;
    final listener = sub.stream.listen((_) => count++);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    fake.emitRecordEvent(id: 7);
    await Future<void>.delayed(const Duration(milliseconds: 400));

    expect(count, 1, reason: 'one emitted event must arrive once');
    await listener.cancel();
    await sub.unsubscribe();
  });

  test('a refused subscription fails the caller without escaping to the zone',
      () async {
    final fake = await FakeRealtime.start(refuseSubscribe: true);
    addTearDown(fake.stop);

    final client = Mozia(config: fake.config);
    var caught = 0;
    final errors = await escaped(() async {
      try {
        await client.livequery
            .subscribe(1, 'notes')
            .timeout(const Duration(seconds: 10));
      } catch (_) {
        caught++;
      }
    });

    expect(caught, 1, reason: 'the caller must observe the refusal');
    expect(errors, isEmpty,
        reason: 'a handled refusal must not also reach the zone: '
            '${errors.map((e) => e.runtimeType).toList()}');
  });

  test(
      'a socket error after a successful subscription reaches onError, not the zone',
      () async {
    final fake = await FakeRealtime.start();
    addTearDown(fake.stop);

    final client = Mozia(config: fake.config);
    final reported = <Object>[];
    final got = Completer<void>();

    final errors = await escaped(() async {
      final sub = await client.livequery.subscribe(
        1,
        'notes',
        onError: (Object error, StackTrace? _) {
          reported.add(error);
          if (!got.isCompleted) got.complete();
        },
      ).timeout(const Duration(seconds: 10));

      await Future<void>.delayed(const Duration(milliseconds: 50));
      fake.emitSocketError();
      await got.future.timeout(const Duration(seconds: 10));
      await sub.unsubscribe();
    });

    expect(reported, hasLength(1),
        reason:
            'a post-subscription error must reach the documented error channel');
    expect(errors, isEmpty, reason: 'and must not also escape to the zone');
  });

  test('unsubscribe closes the subscription and stops delivery', () async {
    final fake = await FakeRealtime.start();
    addTearDown(fake.stop);

    final client = Mozia(config: fake.config);
    final sub = await client.livequery
        .subscribe(1, 'notes')
        .timeout(const Duration(seconds: 10));

    var count = 0;
    final listener = sub.stream.listen((_) => count++);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    fake.emitRecordEvent(id: 1);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(count, 1);

    await sub.unsubscribe();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    fake.emitRecordEvent(id: 2);
    await Future<void>.delayed(const Duration(milliseconds: 300));

    expect(count, 1, reason: 'no events may arrive after unsubscribe');
    await listener.cancel();
  });

  test('unsubscribing twice is safe', () async {
    final fake = await FakeRealtime.start();
    addTearDown(fake.stop);

    final client = Mozia(config: fake.config);
    final sub = await client.livequery
        .subscribe(1, 'notes')
        .timeout(const Duration(seconds: 10));

    await sub.unsubscribe();
    await sub.unsubscribe();
  });
}

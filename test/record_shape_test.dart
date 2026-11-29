// Record shapes Core 1.1.2 sends that 1.0.0 did not survive (SDK response contract §3-§5).
//
// Root cause: MoziaRecord.fromJson cast `data`, `acl` and `included` with `as Map?`. PHP
// sends a map whose keys are exactly `0..n-1` as a JSON list (`[]` when every field is
// hidden), so the cast threw a TypeError -- not a MoziaError -- and one such row failed a
// whole query() page. A write by a caller that may write but not read now answers with a
// receipt that has no `data`; it decoded as an ordinary empty record.
import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mozia_flutter/mozia_flutter.dart';
import 'package:test/test.dart';

import 'support/fake_realtime.dart';

const _config = MoziaConfig(
  serverURL: 'https://example.com',
  appKey: 'mz_test_client_key',
  sessionToken: 'session-token',
);

const _records = RecordsApi(_config);

const _receipt = <String, dynamic>{
  'success': true,
  'data': <String, dynamic>{
    'id': 9,
    'app_id': 1,
    'collection_id': 2,
    'readable': false,
    'created_at': '2026-11-29T10:00:00.000000Z',
    'updated_at': '2026-11-29T10:00:00.000000Z',
  },
};

Map<String, dynamic> _row(int id, Object? data) {
  return <String, dynamic>{
    'id': id,
    'app_id': 1,
    'collection_id': 2,
    'data': data,
    'created_at': '2026-11-29T10:00:00.000000Z',
    'updated_at': '2026-11-29T10:00:00.000000Z',
  };
}

Map<String, dynamic> _one(Map<String, dynamic> record) {
  return <String, dynamic>{'success': true, 'data': record};
}

Future<T> _respond<T>(int status, Object body, Future<T> Function() call) {
  return http.runWithClient(
    call,
    () => MockClient((_) async => http.Response(jsonEncode(body), status)),
  );
}

Future<MoziaRecord> _get(Map<String, dynamic> record) async {
  final res = await _respond(200, _one(record), () {
    return _records.get(1, 2, record['id'] as int);
  });
  return res.data;
}

final _invalidResponse = throwsA(
  isA<MoziaError>().having((e) => e.code, 'code', 'INVALID_RESPONSE'),
);

void main() {
  group('write receipt', () {
    test('create decodes to an empty, unreadable record', () async {
      final res = await _respond(201, _receipt, () {
        return _records.create(1, 2, <String, dynamic>{'title': 't'});
      });

      final record = res.data;
      expect(record.readable, isFalse);
      expect(record.id, 9);
      expect(record.appId, 1);
      expect(record.collectionId, 2);
      expect(record.data, isEmpty);
      expect(record.acl, isNull);
      expect(record.included, isNull);
      expect(record.createdAt, DateTime.utc(2026, 11, 29, 10));
    });

    test('update and patch receipts decode the same way', () async {
      final updated = await _respond(200, _receipt, () {
        return _records.update(1, 2, 9, <String, dynamic>{'title': 't'});
      });
      final patched = await _respond(200, _receipt, () {
        return _records.patch(1, 2, 9, <String, dynamic>{'title': 't'});
      });

      expect(updated.data.readable, isFalse);
      expect(updated.data.data, isEmpty);
      expect(patched.data.readable, isFalse);
      expect(patched.data.data, isEmpty);
    });

    test('a readable body without the flag is readable', () async {
      final res = await _respond(201, _one(_row(3, {'title': 't'})), () {
        return _records.create(1, 2, <String, dynamic>{'title': 't'});
      });

      expect(res.data.readable, isTrue);
      expect(res.data.data, <String, dynamic>{'title': 't'});
    });

    test('only the boolean false marks a receipt', () async {
      final flaggedTrue = await _get({..._row(1, {}), 'readable': true});
      final flaggedString = await _get({..._row(1, {}), 'readable': 'false'});

      expect(flaggedTrue.readable, isTrue);
      expect(flaggedString.readable, isTrue);
    });

    test('a constructed record defaults to readable', () {
      final record = MoziaRecord(
        id: 1,
        appId: 1,
        collectionId: 2,
        data: const <String, dynamic>{},
        createdAt: DateTime.utc(2026),
        updatedAt: DateTime.utc(2026),
      );

      expect(record.readable, isTrue);
    });
  });

  group('list-shaped data', () {
    test('an empty list is an empty map', () async {
      expect((await _get(_row(1, <Object?>[]))).data, isEmpty);
    });

    test('a non-empty list is keyed by index, values kept', () async {
      final record = await _get(_row(1, <Object?>[
        'a',
        null,
        {'k': 2}
      ]));

      expect(record.data, <String, dynamic>{
        '0': 'a',
        '1': null,
        '2': {'k': 2},
      });
    });

    test('numeric string keys stay string keys', () async {
      final record = await _get(_row(1, {'10': 'a', '1': 'b'}));

      expect(record.data, <String, dynamic>{'10': 'a', '1': 'b'});
    });

    test('nested values are not touched', () async {
      final data = <String, dynamic>{
        'tags': <Object?>[],
        'm': <Object?>['x'],
      };
      final record = await _get(_row(1, data));

      expect(record.data['tags'], isA<List<dynamic>>());
      expect(record.data['tags'], isEmpty);
      expect(record.data['m'], <Object?>['x']);
    });

    test('absent, null or scalar data is an empty map', () async {
      final absent = await _get(_row(1, null)..remove('data'));
      final scalar = await _get(_row(2, 'oops'));

      expect(absent.data, isEmpty);
      expect((await _get(_row(3, null))).data, isEmpty);
      expect(scalar.data, isEmpty);
    });

    test('one list-shaped row does not fail the page', () async {
      final page = await _respond(
        200,
        <String, dynamic>{
          'success': true,
          'data': [
            _row(1, {'title': 'alpha'}),
            _row(2, <Object?>[]),
            _row(3, <Object?>['zero', 'one']),
          ],
          'meta': {'total': 3, 'limit': 20, 'skip': 0},
        },
        () => _records.query(1, 2),
      );

      expect(page.data, hasLength(3));
      expect(page.data[0].data, <String, dynamic>{'title': 'alpha'});
      expect(page.data[1].data, isEmpty);
      expect(page.data[2].data, <String, dynamic>{'0': 'zero', '1': 'one'});
      expect(page.meta?.total, 3);
    });
  });

  group('acl and included', () {
    test('acl: list becomes a map, null stays null, members as sent', () async {
      final emptyAcl = await _get({..._row(1, {}), 'acl': <Object?>[]});
      final noAcl = await _get({..._row(2, {}), 'acl': null});
      final acl = await _get({
        ..._row(3, {}),
        'acl': {
          'read': {
            'app_users': [3],
          },
          'field_access': <Object?>[],
        },
      });

      expect(emptyAcl.acl, <String, dynamic>{});
      expect(noAcl.acl, isNull);
      expect(acl.acl!['read'], {
        'app_users': [3],
      });
      expect(acl.acl!['field_access'], isEmpty);
    });

    test('included: an empty list is an empty map', () async {
      final record = await _get({..._row(1, {}), 'included': <Object?>[]});

      expect(record.included, <String, dynamic>{});
    });

    test('included: entries keep null and many-mode lists', () async {
      final record = await _get({
        ..._row(1, {}),
        'included': {
          'author': {
            'id': 7,
            'app_id': 1,
            'data': <String, dynamic>{},
            'created_at': null,
            'updated_at': null,
          },
          'editor': null,
          'tags': <Object?>[],
          'refs': [
            _row(8, <Object?>['x']),
          ],
        },
      });

      final included = record.included!;
      expect(included['author']['data'], isEmpty);
      expect(included['author']['created_at'], isNull);
      expect(included['author'].containsKey('collection_id'), isFalse);
      expect(included.containsKey('editor'), isTrue);
      expect(included['editor'], isNull);
      expect(included['tags'], isA<List<dynamic>>());
      expect(included['refs'], hasLength(1));
      expect(included['refs'][0]['data'], <String, dynamic>{'0': 'x'});
    });
  });

  group('null timestamps', () {
    final nullStamps = <String, dynamic>{
      ..._row(1, {'t': 1}),
      'created_at': null,
      'updated_at': null,
    };
    final epoch = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

    test('decode as the epoch on show', () async {
      final record = await _get(nullStamps);

      expect(record.createdAt, epoch);
      expect(record.updatedAt, epoch);
      expect(record.data, <String, dynamic>{'t': 1});
    });

    test('do not fail the page', () async {
      final page = await _respond(
        200,
        <String, dynamic>{
          'success': true,
          'data': [nullStamps, _row(2, {})],
        },
        () => _records.query(1, 2),
      );

      expect(page.data.map((r) => r.id), [1, 2]);
      expect(page.data[0].createdAt, epoch);
    });

    test('decode on a realtime event', () {
      final event = MoziaLiveQueryEvent.fromJson(1, <String, dynamic>{
        'subscription_id': 'sub-1',
        'type': 'record.updated',
        'collection_id': 2,
        'record': {'id': 1, 'data': {}, 'created_at': null, 'updated_at': null},
        'timestamp': '2026-11-29T10:00:00.000000Z',
      });

      expect(event.record.createdAt, epoch);
    });
  });

  group('included entry data', () {
    test('absent or null data is an empty map', () async {
      final record = await _get({
        ..._row(1, {}),
        'included': {
          'author': {'id': 7, 'app_id': 1},
          'editor': {'id': 8, 'app_id': 1, 'data': null},
          'refs': [
            {'id': 9, 'app_id': 1, 'collection_id': 3},
          ],
        },
      });

      final included = record.included!;
      expect(included['author']['data'], <String, dynamic>{});
      expect(included['author']['id'], 7);
      expect(included['editor']['data'], <String, dynamic>{});
      expect(included['refs'][0]['data'], <String, dynamic>{});
    });
  });

  group('shape errors are MoziaErrors', () {
    test('a record without an id', () async {
      final call = _respond(200, _one(_row(1, {})..remove('id')), () {
        return _records.get(1, 2, 1);
      });

      await expectLater(call, _invalidResponse);
    });

    test('a page row with a bad timestamp', () async {
      final call = _respond(
        200,
        <String, dynamic>{
          'success': true,
          'data': [
            _row(1, {}),
            {..._row(2, {}), 'created_at': 'yesterday'},
          ],
        },
        () => _records.query(1, 2),
      );

      await expectLater(call, _invalidResponse);
    });

    test('409 RELATION_DELETE_RESTRICTED keeps its code', () async {
      final call = _respond(
        409,
        <String, dynamic>{
          'success': false,
          'message': 'Record is still referenced.',
          'code': 'RELATION_DELETE_RESTRICTED',
        },
        () => _records.delete(1, 2, 3),
      );

      await expectLater(
        call,
        throwsA(isA<MoziaError>()
            .having((e) => e.status, 'status', 409)
            .having((e) => e.code, 'code', 'RELATION_DELETE_RESTRICTED')),
      );
    });
  });

  group('realtime', () {
    Map<String, dynamic> event(Map<String, dynamic> record) {
      return <String, dynamic>{
        'subscription_id': 'sub-1',
        'type': 'record.updated',
        'collection_id': 2,
        'record': record,
        'timestamp': '2026-11-29T10:00:00.000000Z',
      };
    }

    test('list data is keyed by index; [] is empty', () {
      final listed = MoziaLiveQueryEvent.fromJson(
        1,
        event({
          'id': 4,
          'data': ['a', 'b'],
        }),
      );
      final empty = MoziaLiveQueryEvent.fromJson(
        1,
        event({'id': 5, 'data': <Object?>[]}),
      );

      expect(listed.record.data, <String, dynamic>{'0': 'a', '1': 'b'});
      expect(empty.record.data, isEmpty);
    });

    test('a list-shaped event reaches the stream', () async {
      final fake = await FakeRealtime.start();
      addTearDown(fake.stop);

      final client = Mozia(config: fake.config);
      final sub = await client.livequery
          .subscribe(1, 'notes')
          .timeout(const Duration(seconds: 10));
      final got = Completer<MoziaLiveQueryEvent>();
      final listener = sub.stream.listen(got.complete, onError: (Object _) {});

      await Future<void>.delayed(const Duration(milliseconds: 50));
      fake.emitRecordEvent(id: 6, recordData: <Object?>['a']);

      final delivered = await got.future.timeout(const Duration(seconds: 10));
      expect(delivered.record.data, <String, dynamic>{'0': 'a'});

      await listener.cancel();
      await sub.unsubscribe();
    });
  });
}

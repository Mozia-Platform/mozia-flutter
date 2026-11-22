// Converts `flutter test --machine` (package:test's JSON reporter protocol) into JUnit XML
// for CircleCI, and enforces the expected counts.
//
//   flutter test --machine > results.jsonl
//   dart run tool/ci_junit.dart results.jsonl junit.xml [--min-passed N] [--skipped N]
//
// Exits non-zero when any test failed, the run did not finish, fewer than --min-passed
// tests passed, or the number of skipped tests differs from --skipped. CI tooling only:
// excluded from the published package by .pubignore.
import 'dart:convert';
import 'dart:io';

class _Case {
  _Case(this.name, this.suite);

  final String name;
  final String suite;
  String result = 'pending';
  bool skipped = false;
  String? skipReason;
  int startMs = 0;
  int endMs = 0;
  final StringBuffer failure = StringBuffer();
}

String _xml(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

void main(List<String> args) {
  if (args.length < 2) {
    stderr.writeln('usage: ci_junit.dart <results.jsonl> <junit.xml> '
        '[--min-passed N] [--skipped N]');
    exit(64);
  }

  int? option(String name) {
    final index = args.indexOf(name);
    return index < 0 || index + 1 >= args.length
        ? null
        : int.parse(args[index + 1]);
  }

  final minPassed = option('--min-passed');
  final expectedSkipped = option('--skipped');

  final suites = <int, String>{};
  final cases = <int, _Case>{};
  bool? finishedOk;

  for (final line in File(args[0]).readAsLinesSync()) {
    if (!line.startsWith('{')) continue;
    final Object? decoded;
    try {
      decoded = jsonDecode(line);
    } on FormatException {
      continue;
    }
    if (decoded is! Map<String, dynamic>) continue;

    switch (decoded['type']) {
      case 'suite':
        final suite = decoded['suite'] as Map<String, dynamic>;
        final path = (suite['path'] as String?) ?? 'unknown';
        final root = '${Directory.current.path}/';
        suites[suite['id'] as int] =
            path.startsWith(root) ? path.substring(root.length) : path;
      case 'testStart':
        final test = decoded['test'] as Map<String, dynamic>;
        // Loading pseudo-tests have no group; they are reported only if they fail.
        final name = test['name'] as String;
        final suite = suites[test['suiteID'] as int] ?? 'unknown';
        cases[test['id'] as int] = _Case(name, suite)
          ..startMs = decoded['time'] as int;
      case 'error':
        cases[decoded['testID'] as int]?.failure
          ?..writeln(decoded['error'])
          ..writeln(decoded['stackTrace']);
      case 'testDone':
        final testCase = cases[decoded['testID'] as int];
        if (testCase == null) break;
        testCase
          ..result = decoded['result'] as String
          ..skipped = decoded['skipped'] as bool? ?? false
          ..endMs = decoded['time'] as int;
        if (decoded['hidden'] == true && testCase.result == 'success') {
          cases.remove(decoded['testID']);
        }
      case 'done':
        finishedOk = decoded['success'] as bool?;
    }
  }

  final all = cases.values.toList();
  final passed = all.where((c) => c.result == 'success' && !c.skipped).length;
  final skipped = all.where((c) => c.skipped).length;
  final failed = all.where((c) => c.result != 'success').length;

  final out =
      StringBuffer('<?xml version="1.0" encoding="UTF-8"?>\n<testsuites>\n');
  final bySuite = <String, List<_Case>>{};
  for (final c in all) {
    bySuite.putIfAbsent(c.suite, () => <_Case>[]).add(c);
  }
  bySuite.forEach((suite, list) {
    out.writeln('  <testsuite name="${_xml(suite)}" tests="${list.length}" '
        'failures="${list.where((c) => c.result != 'success').length}" '
        'skipped="${list.where((c) => c.skipped).length}">');
    for (final c in list) {
      final seconds = ((c.endMs - c.startMs) / 1000).toStringAsFixed(3);
      out.write('    <testcase classname="${_xml(suite)}" '
          'name="${_xml(c.name)}" file="${_xml(suite)}" time="$seconds"');
      if (c.result != 'success') {
        out
          ..writeln('>')
          ..writeln('      <failure message="${_xml(c.result)}">'
              '${_xml(c.failure.toString())}</failure>')
          ..writeln('    </testcase>');
      } else if (c.skipped) {
        out.writeln('>\n      <skipped/>\n    </testcase>');
      } else {
        out.writeln('/>');
      }
    }
    out.writeln('  </testsuite>');
  });
  out.writeln('</testsuites>');
  File(args[1])
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(out.toString());

  stdout.writeln('passed=$passed skipped=$skipped failed=$failed '
      'finished=${finishedOk ?? 'no'}');

  var ok = finishedOk == true && failed == 0;
  if (minPassed != null && passed < minPassed) {
    stderr.writeln('expected at least $minPassed passing tests, got $passed');
    ok = false;
  }
  if (expectedSkipped != null && skipped != expectedSkipped) {
    stderr.writeln('expected exactly $expectedSkipped skipped, got $skipped');
    ok = false;
  }
  exit(ok ? 0 : 1);
}

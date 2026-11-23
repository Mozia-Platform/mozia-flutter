#!/usr/bin/env bash
# Builds a minimal Flutter Android app that depends on this package by path, the way an
# app developer would consume it, and proves the package's code is compiled into the APK.
#
# Usage: tool/ci_android_consumer.sh <consumer dir> [--no-build]
#   --no-build  create, resolve and analyze the consumer only (for a quick local check).
set -euo pipefail

pkg=$(cd "$(dirname "$0")/.." && pwd)
dir=${1:?usage: tool/ci_android_consumer.sh <consumer dir> [--no-build]}
build=1
[ "${2:-}" = "--no-build" ] && build=0

rm -rf "$dir"
flutter create --platforms=android --org dev.mozia.ci --project-name mozia_consumer \
  "$dir"
cd "$dir"
flutter pub add "mozia_flutter:{\"path\":\"$pkg\"}"

# The template's widget test targets the template's app; this consumer replaces it.
rm -f test/widget_test.dart
cat > lib/main.dart <<'DART'
import 'package:flutter/material.dart';
import 'package:mozia_flutter/mozia_flutter.dart';

void main() => runApp(const ConsumerApp());

class ConsumerApp extends StatefulWidget {
  const ConsumerApp({super.key});

  @override
  State<ConsumerApp> createState() => _ConsumerAppState();
}

class _ConsumerAppState extends State<ConsumerApp> {
  final Mozia _mozia = Mozia(
    config: const MoziaConfig(
      serverURL: 'https://mozia.invalid/',
      appKey: 'public-client-key',
      reverbKey: 'reverb-app-key',
      reverbHost: 'mozia.invalid',
      reverbPort: 443,
    ),
  );
  String _status = 'idle';

  Future<void> _signIn() async {
    try {
      final auth = await _mozia.auth.login(
        1,
        const LoginParams(email: 'user@example.com', password: 'password'),
      );
      final client = _mozia.withSession(auth.data.sessionToken);
      final page = await client.records.query(1, 1, const QueryParams(limit: 1));
      setState(() => _status = 'records: ${page.data.length}');
    } on MoziaError catch (e) {
      setState(() => _status = 'error ${e.status} ${e.code}');
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        body: Center(child: Text('${_mozia.config.baseUrl}: $_status')),
        floatingActionButton: FloatingActionButton(
          onPressed: _signIn,
          child: const Icon(Icons.login),
        ),
      ),
    );
  }
}
DART

flutter analyze --fatal-infos --fatal-warnings
[ "$build" -eq 1 ] || exit 0

flutter build apk --debug
apk=build/app/outputs/flutter-apk/app-debug.apk
ls -l "$apk"
sha256sum "$apk" 2>/dev/null || shasum -a 256 "$apk"

# The debug APK carries the app's Dart kernel. Captured first, then matched (no SIGPIPE).
listing=$(unzip -l "$apk")
printf '%s\n' "$listing" | grep -E "assets/flutter_assets/kernel_blob.bin|lib/[^/]+/libflutter.so"
hits=$(unzip -p "$apk" assets/flutter_assets/kernel_blob.bin \
  | grep -a -o "package:mozia_flutter/src/[a-z_]*\.dart" | sort -u || true)
printf '%s\n' "$hits"
n=$(printf '%s' "$hits" | grep -c . || true)
if [ "$n" -gt 0 ]; then
  echo "ok: the APK's Dart kernel contains $n mozia_flutter library files"
else
  echo "package:mozia_flutter is not compiled into the APK"; exit 1
fi

@TestOn('vm')
library;

// The CLI (`dart run device_safety_info:env`) and the server library run on the plain Dart VM,
// where package:flutter and dart:ui don't exist. A test run under `flutter test` can't notice
// such an import, so walk the import graph instead.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

List<String> flutterImports(String entry) {
  final found = <String>[];
  final seen = <String>{};
  final directive = RegExp(r"^(?:import|export)\s+'([^']+)'", multiLine: true);
  void visit(String path, List<String> chain) {
    if (!seen.add(path)) return;
    final file = File(path);
    if (!file.existsSync()) return;
    for (final m in directive.allMatches(file.readAsStringSync())) {
      final uri = m[1]!;
      if (uri.startsWith('package:flutter/') || uri == 'dart:ui') {
        found.add('$uri <- ${[path, ...chain].join(' <- ')}');
      } else if (uri.startsWith('package:device_safety_info/')) {
        visit('lib/${uri.substring('package:device_safety_info/'.length)}', [
          path,
          ...chain,
        ]);
      } else if (!uri.contains(':')) {
        visit(File(path).parent.uri.resolve(uri).toFilePath(), [
          path,
          ...chain,
        ]);
      }
    }
  }

  visit(File(entry).absolute.path, const []);
  return found;
}

void main() {
  for (final entry in ['bin/env.dart', 'lib/env_server.dart']) {
    test('$entry does not import Flutter', () {
      expect(flutterImports(entry), isEmpty);
    });
  }
}

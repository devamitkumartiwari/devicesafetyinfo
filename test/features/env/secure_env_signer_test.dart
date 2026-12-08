// The native signer readers (src/dsi_env_signer.c) against real files and reference tools.
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:device_safety_info/src/features/env/build/secure_bundle.dart';
import 'package:device_safety_info/src/features/env/build/secure_env_build.dart';
import 'package:device_safety_info/src/features/env/domain/env_exception.dart';
import 'package:flutter_test/flutter_test.dart';

final _cc = Platform.environment['CC'] ?? 'cc';
bool get _hasCompiler {
  try {
    return Process.runSync(_cc, ['--version']).exitCode == 0;
  } on ProcessException {
    return false;
  }
}

void main() {
  final skip = _hasCompiler ? false : 'no host C compiler';
  late Directory dir;
  late String exe;

  setUpAll(() {
    if (!_hasCompiler) return;
    dir = Directory.systemTemp.createTempSync('dsi_signer_');
    exe = '${dir.path}/signer';
    final r = Process.runSync(_cc, [
      '-std=c11',
      '-O2',
      '-Wall',
      '-Wextra',
      '-Werror',
      '-Isrc',
      '-o',
      exe,
      'test/native/dsi_env_signer_test.c',
      'src/dsi_env_signer.c',
    ]);
    if (r.exitCode != 0) fail('compile failed:\n${r.stderr}');
  });
  tearDownAll(() {
    if (_hasCompiler) dir.deleteSync(recursive: true);
  });

  String run(List<String> args) =>
      (Process.runSync(exe, args).stdout as String).trim();

  test('SHA-256 matches the FIPS vectors', () {
    expect(
      run(['sha256', 'abc']),
      'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
    );
    expect(
      run(['sha256', '']),
      'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
    );
    final long = 'a' * 1000;
    final p = Process.runSync('sh', [
      '-c',
      'printf %s "$long" | shasum -a 256',
    ]);
    if (p.exitCode == 0) {
      expect(run(['sha256', long]), (p.stdout as String).split(' ').first);
    }
  }, skip: skip);

  test('APK signer matches apksigner', () {
    const apk = 'example/build/app/outputs/flutter-apk/app-release.apk';
    if (!File(apk).existsSync()) {
      return markTestSkipped('build the example APK first');
    }
    final tools = Directory(
      '${Platform.environment['HOME']}/Library/Android/sdk/build-tools',
    );
    if (!tools.existsSync()) return markTestSkipped('no Android build-tools');
    final apksigner =
        '${tools.listSync().whereType<Directory>().last.path}/apksigner';
    final out =
        Process.runSync(apksigner, ['verify', '--print-certs', apk]).stdout
            as String;
    final expected = RegExp(r'certificate SHA-256 digest: ([0-9a-f]{64})')
        .firstMatch(out)?[1];
    expect(expected, isNotNull);
    expect(run(['apk', apk]), expected);
    // Not an APK: no signer.
    expect(run(['apk', 'pubspec.yaml']), 'none');
  }, skip: skip);

  test('team id matches codesign for a signed app', () {
    final apps = [
      '/Applications/Visual Studio Code.app/Contents/MacOS/Electron',
      '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
      '/Applications/Android Studio.app/Contents/MacOS/studio',
    ].where((p) => File(p).existsSync());
    if (!Platform.isMacOS || apps.isEmpty) {
      return markTestSkipped('no signed app');
    }
    final app = apps.first;
    final info = Process.runSync('codesign', ['-dv', app]).stderr as String;
    final team = RegExp(r'TeamIdentifier=(\w+)').firstMatch(info)?[1];
    expect(run(['team', app]), team);
  }, skip: skip);

  test('bind_signer settings: Android fingerprint, iOS team id', () {
    final base = Uri.parse('file:///a/');
    const fp =
        '69:FD:2E:1F:1A:DA:AE:14:14:2D:BC:44:EE:66:E4:60:2F:1F:DA:D1:91:31:2E:F5:5A:3C:B7:20:CB:62:61:AA';
    final android = SecureEnvSettings.fromDefines(
      {
        'bind_signer': {'android': fp, 'ios': 'EQHXZ8M8AV'},
      },
      base,
      'android',
    );
    expect(envHexOf(android.signer!), fp.replaceAll(':', '').toLowerCase());
    final ios = SecureEnvSettings.fromDefines(
      {
        'bind_signer': {'android': fp, 'ios': 'EQHXZ8M8AV'},
      },
      base,
      'ios',
    );
    expect(ascii.decode(ios.signer!), 'EQHXZ8M8AV');
    expect(
      () => SecureEnvSettings.fromDefines(
        {'bind_signer': 'nope'},
        base,
        'android',
      ),
      throwsA(isA<EnvMisconfiguredException>()),
    );
    expect(
      () => SecureEnvSettings.fromDefines(
        {
          'bind_signer': {'ios': 'lower12345'},
        },
        base,
        'ios',
      ),
      throwsA(isA<EnvMisconfiguredException>()),
    );
  });

  test('a signer-bound key differs from an unbound one', () {
    final r = RecordingRandom(Random(3));
    final a = SecureBundleBuilder(random: r).seal({'A': '1'});
    final b = SecureBundleBuilder(random: r.replay())
        .seal({'A': '1'}, signer: ascii.encode('EQHXZ8M8AV'));
    expect(a.read('A'), '1');
    expect(b.read('A'), '1');
    String manifestTag(SecureBundle x) =>
        envHexOf(x.entries.firstWhere((e) => e.flags == envFlagManifest).tag);
    expect(manifestTag(a), isNot(manifestTag(b)));
  });
}

String envHexOf(List<int> b) =>
    b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:device_safety_info/env_server.dart';
import 'package:device_safety_info/src/features/env/build/secure_bundle.dart'
    show envUnwrapServerPart;
import 'package:device_safety_info/src/features/env/cli/commands.dart';
import 'package:device_safety_info/src/features/env/cli/env_cli.dart';
import 'package:device_safety_info/src/features/env/cli/zip_reader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yaml/yaml.dart';

/// Writes a ZIP with stored and deflated entries (CRC is not checked by the reader).
Uint8List makeZip(Map<String, List<int>> files, {bool deflate = true}) {
  final out = BytesBuilder();
  final central = BytesBuilder();
  var count = 0;
  void u16(BytesBuilder b, int v) => b.add([v & 0xFF, v >> 8 & 0xFF]);
  void u32(BytesBuilder b, int v) =>
      b.add([v & 0xFF, v >> 8 & 0xFF, v >> 16 & 0xFF, v >> 24 & 0xFF]);
  files.forEach((name, data) {
    final method = deflate ? 8 : 0;
    final body = deflate ? ZLibEncoder(raw: true).convert(data) : data;
    final nameBytes = utf8.encode(name);
    final offset = out.length;
    u32(out, 0x04034b50);
    u16(out, 20);
    u16(out, 0);
    u16(out, method);
    u32(out, 0);
    u32(out, 0);
    u32(out, body.length);
    u32(out, data.length);
    u16(out, nameBytes.length);
    u16(out, 0);
    out
      ..add(nameBytes)
      ..add(body);
    u32(central, 0x02014b50);
    u16(central, 20);
    u16(central, 20);
    u16(central, 0);
    u16(central, method);
    u32(central, 0);
    u32(central, 0);
    u32(central, body.length);
    u32(central, data.length);
    u16(central, nameBytes.length);
    u16(central, 0);
    u16(central, 0);
    u16(central, 0);
    u16(central, 0);
    u32(central, 0);
    u32(central, offset);
    central.add(nameBytes);
    count++;
  });
  final cdOffset = out.length;
  final cd = central.toBytes();
  out.add(cd);
  u32(out, 0x06054b50);
  u16(out, 0);
  u16(out, 0);
  u16(out, count);
  u16(out, count);
  u32(out, cd.length);
  u32(out, cdOffset);
  u16(out, 0);
  return out.toBytes();
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('dsi_env_cli_'));
  tearDown(() => dir.deleteSync(recursive: true));

  void write(String name, String text) => File('${dir.path}/$name')
    ..createSync(recursive: true)
    ..writeAsStringSync(text);
  String read(String name) => File('${dir.path}/$name').readAsStringSync();

  Future<(int, String)> run(List<String> args) async {
    final out = StringBuffer();
    final code = await runEnvCli(args, cwd: dir, out: out);
    return (code, out.toString());
  }

  const pubspec = '''
name: my_app
dependencies:
  flutter:
    sdk: flutter
  device_safety_info: ^2.3.1
flutter:
  uses-material-design: true
''';

  group('init', () {
    test('plain: creates files and lists them as assets', () async {
      write('pubspec.yaml', pubspec);
      final (code, out) = await run(['init', '--plain', '--yes']);
      expect(code, 0, reason: out);
      expect(read('config.env'), contains('API_URL='));
      expect(read('env.schema.yaml'), contains('API_URL: uri'));
      final doc = loadYaml(read('pubspec.yaml')) as Map;
      expect((doc['flutter'] as Map)['assets'], [
        'config.env',
        'env.schema.yaml',
      ]);
      expect((doc['flutter'] as Map)['uses-material-design'], isTrue);
      expect(out, contains("AppEnv.init(schemaAsset: 'env.schema.yaml')"));
      // A second run changes nothing.
      final before = read('pubspec.yaml');
      await run(['init', '--plain', '--yes']);
      expect(read('pubspec.yaml'), before);
    });

    test('secure: configures the hook and ignores the secret file', () async {
      write('pubspec.yaml', pubspec);
      write('.gitignore', 'build/');
      final (code, out) = await run(['init', '--secure', '--yes']);
      expect(code, 0, reason: out);
      final doc = loadYaml(read('pubspec.yaml')) as Map;
      expect(
        (((doc['hooks'] as Map)['user_defines'] as Map)['device_safety_info']
            as Map)['secure_env'],
        {'file': 'secrets/app.env', 'schema': 'env.schema.yaml'},
      );
      expect(
        read('.gitignore'),
        'build/\n# Secure env config (secrets): never commit.\nsecrets/app.env\n',
      );
      expect(read('env.schema.yaml'), contains('secret: true'));
      final (doctorCode, doctor) = await run(['doctor']);
      expect(doctorCode, 0, reason: doctor);
    });

    test('git hook: installed, existing hooks are not overwritten', () async {
      write('pubspec.yaml', pubspec);
      Directory('${dir.path}/.git/hooks').createSync(recursive: true);
      await run(['init', '--plain', '--yes', '--git-hook']);
      expect(read('.git/hooks/pre-commit'), contains('env scan --staged'));
      write('.git/hooks/pre-commit', '#!/bin/sh\nmy-linter\n');
      final (_, out) = await run(['init', '--plain', '--yes', '--git-hook']);
      expect(out, contains('A different pre-commit hook exists'));
      expect(read('.git/hooks/pre-commit'), contains('my-linter'));
    });
  });

  group('use', () {
    Map<dynamic, dynamic> secureEnv() =>
        (((loadYaml(read('pubspec.yaml')) as Map)['hooks']
                    as Map)['user_defines']
                as Map)['device_safety_info']['secure_env']
            as Map;

    test('switches the file and locks the flavor', () async {
      write('pubspec.yaml', pubspec);
      await run(['init', '--secure', '--yes']);
      write('secrets/app.clientA.env', 'API_URL=https://a.example.com\n');
      write('secrets/app.clientB.env', 'API_URL=https://b.example.com\n');

      var (code, out) = await run(['use', 'clientA']);
      expect(code, 0, reason: out);
      expect(secureEnv(), {
        'file': 'secrets/app.clientA.env',
        'schema': 'env.schema.yaml',
        'flavor': 'clientA',
      });
      expect(out, contains('flutter build apk --flavor clientA'));

      (code, out) = await run(['use', 'clientB']);
      expect(code, 0, reason: out);
      expect(secureEnv()['file'], 'secrets/app.clientB.env');
      expect(secureEnv()['flavor'], 'clientB');
      // Other settings and the rest of the pubspec are kept.
      expect(secureEnv()['schema'], 'env.schema.yaml');
      expect(read('pubspec.yaml'), contains('uses-material-design: true'));

      final (doctorCode, doctor) = await run(['doctor']);
      expect(doctor, contains('Locked to flavor "clientB"'));
      expect(doctorCode, isNot(64));
    });

    test('--file, the short form, and helpful errors', () async {
      write('pubspec.yaml', pubspec);
      var (code, out) = await run(['use', 'clientA']);
      expect(code, 1);
      expect(out, contains('env init --secure'));
      expect(out, contains('--file'));

      // With --file, `use` sets secure env up itself.
      write('secure/a.env', 'A=1\n');
      (code, out) = await run(['use', 'clientA', '--file', 'secure/a.env']);
      expect(code, 0, reason: out);
      expect(secureEnv(), {'file': 'secure/a.env', 'flavor': 'clientA'});

      write(
        'pubspec.yaml',
        '$pubspec'
            'hooks:\n  user_defines:\n    device_safety_info:\n'
            '      secure_env: config.env\n',
      );
      (code, out) = await run(['use', 'clientA']);
      expect(code, 1);
      expect(out, contains('config.clientA.env does not exist'));
      expect(out, contains('--file'));

      write('keys/a.env', 'A=1\n');
      (code, out) = await run(['use', 'clientA', '--file', 'keys/a.env']);
      expect(code, 0, reason: out);
      expect(secureEnv(), {'file': 'keys/a.env', 'flavor': 'clientA'});

      (code, out) = await run(['use', 'client A']);
      expect(code, 1);
      expect(out, contains('is not a valid flavor name'));
      (code, out) = await run(['use']);
      expect(code, 64);
    });

    test('a flavor file set before any lock is recognised', () async {
      write(
        'pubspec.yaml',
        '$pubspec'
            'hooks:\n  user_defines:\n    device_safety_info:\n'
            '      secure_env:\n        file: config.clientA.env\n',
      );
      write('config.clientA.env', 'A=1\n');
      write('config.clientB.env', 'A=2\n');
      final (code, out) = await run(['use', 'clientB']);
      expect(code, 0, reason: out);
      expect(secureEnv(), {'file': 'config.clientB.env', 'flavor': 'clientB'});
    });

    test('template file: env use writes the selection, not pubspec', () async {
      write(
        'pubspec.yaml',
        '$pubspec'
            'hooks:\n  user_defines:\n    device_safety_info:\n'
            '      secure_env:\n        file: secure/{flavor}.{environment}.env\n',
      );
      write('secure/casmex.uat.env', 'A=1\n');
      write('secure/casmex.prod.env', 'A=2\n');
      final before = read('pubspec.yaml');

      var (code, out) = await run(['use', 'casmex']);
      expect(code, 1);
      expect(out, contains('--environment'));

      (code, out) = await run(['use', 'casmex', '--environment', 'uat']);
      expect(code, 0, reason: out);
      expect(out, contains('pubspec.yaml is unchanged'));
      expect(read('pubspec.yaml'), before);
      final selection = read(
        '.dart_tool/device_safety_info/secure_env_selection.yaml',
      );
      expect(selection, contains('flavor: casmex'));
      expect(selection, contains('environment: uat'));

      (code, out) = await run(['use', 'casmex', '--environment', 'prod']);
      expect(code, 0, reason: out);
      expect(
        read('.dart_tool/device_safety_info/secure_env_selection.yaml'),
        contains('environment: prod'),
      );
      expect(read('pubspec.yaml'), before);

      (code, out) = await run([
        'use',
        'hamdanexchange',
        '--environment',
        'uat',
      ]);
      expect(code, 1);
      expect(out, contains('secure/hamdanexchange.uat.env does not exist'));

      final (_, doctor) = await run(['doctor']);
      expect(doctor, contains('chosen with `env use`'));
      expect(doctor, contains('Locked to environment "prod"'));
    });

    test('classic file: --environment is written to pubspec', () async {
      write('pubspec.yaml', pubspec);
      write('secure/a.env', 'A=1\n');
      final (code, out) = await run([
        'use',
        'clientA',
        '--file',
        'secure/a.env',
        '--environment',
        'prod',
      ]);
      expect(code, 0, reason: out);
      expect(secureEnv(), {
        'file': 'secure/a.env',
        'flavor': 'clientA',
        'environment': 'prod',
      });
      final (badCode, bad) = await run([
        'use',
        'clientA',
        '--environment',
        'p rod',
      ]);
      expect(badCode, 1);
      expect(bad, contains('not a valid environment name'));
    });

    test('flavorFileName swaps the flavor part', () {
      expect(flavorFileName('config.env', '', 'b'), 'config.b.env');
      expect(flavorFileName('s/app.a.env', 'a', 'b'), 's/app.b.env');
      expect(flavorFileName('s/app.env', 'a', 'b'), 's/app.b.env');
      expect(flavorFileName('.env', '', 'b'), '.env.b');
      expect(flavorFileName('a.env.a', 'a', 'b'), 'a.b.env');
      expect(
        flavorFileName('secure/sharafexchange.env', 'sharafexchange', 'casmex'),
        'secure/casmex.env',
      );
    });
  });

  group('doctor', () {
    test('finds the classic mistakes and explains the fix', () async {
      write('pubspec.yaml', '''
name: my_app
dependencies:
  device_safety_info: any
flutter:
  assets:
    - .env
    - config.env
hooks:
  user_defines:
    device_safety_info:
      secure_env:
        file: config.env
        schema: env.schema.yaml
''');
      write('.env', 'MAPS_KEY=AIzaPlainLeak123');
      write('config.env', 'MAPS_KEY=AIzaSecure456');
      write('env.schema.yaml', 'MAPS_KEY:\n  secret: true\n');
      final (code, out) = await run(['doctor']);
      expect(code, 1);
      expect(out, contains('also listed under flutter: assets'));
      expect(out, contains('.env starts with "."'));
      expect(out, contains('.env holds secret key MAPS_KEY'));
      expect(out, isNot(contains('AIza')));
    });

    test('a bad secure_env option is explained', () async {
      write(
        'pubspec.yaml',
        '$pubspec\nhooks:\n  user_defines:\n    device_safety_info:\n      secure_env:\n        fiel: x.env\n',
      );
      final (code, out) = await run(['doctor']);
      expect(code, 1);
      expect(out, contains('unknown option "fiel"'));
    });
  });

  group('keys', () {
    test('prints a KEK, a signing seed and its public key', () async {
      final (code, out) = await run(['keys']);
      expect(code, 0);
      final values = {
        for (final m in RegExp(
          r'^(ENV_\w+)=([0-9a-f]{64})$',
          multiLine: true,
        ).allMatches(out))
          m[1]!: m[2]!,
      };
      expect(values.keys, {
        'ENV_KEK',
        'ENV_REFRESH_SEED',
        'ENV_REFRESH_PUBLIC_KEY',
      });
      expect(
        out,
        contains('refresh_public_key: ${values['ENV_REFRESH_PUBLIC_KEY']}'),
      );
    });

    test(
      '--out writes files, refuses a git repo and never overwrites',
      () async {
        final (code, out) = await run(['keys', '--out', 'k']);
        expect(code, 0, reason: out);
        expect(read('k/env.kek').trim(), hasLength(64));
        expect((await run(['keys', '--out', 'k'])).$1, 1);
        if (Process.runSync('git', ['--version']).exitCode == 0) {
          Process.runSync('git', ['init', '-q'], workingDirectory: dir.path);
          final (c2, o2) = await run(['keys', '--out', 'k2']);
          expect(c2, 1);
          expect(o2, contains('inside a git repository'));
        }
      },
    );

    test('doctor flags a KEK inside the project that is not ignored', () async {
      write(
        'pubspec.yaml',
        '$pubspec\nhooks:\n  user_defines:\n    device_safety_info:\n      secure_env:\n'
            '        file: secrets/app.env\n        remote:\n          kek_file: env.kek\n',
      );
      write('secrets/app.env', 'A=1\n');
      write('.gitignore', 'secrets/app.env\n');
      write('env.kek', '00' * 32);
      if (Process.runSync('git', ['--version']).exitCode != 0) return;
      Process.runSync('git', ['init', '-q'], workingDirectory: dir.path);
      var (code, out) = await run(['doctor']);
      expect(code, 1, reason: out);
      expect(out, contains('not in .gitignore'));
      write('.gitignore', 'secrets/app.env\nenv.kek\n');
      (code, out) = await run(['doctor']);
      expect(out, contains('released by your server'));
    });
  });

  group('seal and rotate', () {
    late HttpServer http;
    final kek = Uint8List.fromList(List.generate(32, (i) => i * 7 & 0xFF));

    setUp(() async {
      final envServer = EnvKeyServer(
        crypto: StandardEnvServerCrypto(),
        attestation: _NoAttestation(),
        keks: [kek],
        sealAuthorizer: (t) => t == 'ci-ok',
      );
      http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      http.listen((req) async {
        final text = await utf8.decodeStream(req);
        final r = await envServer.handle(
          req.uri.pathSegments.last,
          text.isEmpty ? null : jsonDecode(text) as Map<String, Object?>,
          clientId: 'ci',
        );
        req.response
          ..statusCode = r.status
          ..headers.contentType = ContentType.json
          ..write(r.json);
        await req.response.close();
      });
    });
    tearDown(() => http.close(force: true));

    String url() => 'http://localhost:${http.port}/env';

    test('seal writes a seal file the build can use', () async {
      final (code, out) = await run([
        'seal',
        '--server',
        url(),
        '--token',
        'ci-ok',
        '--out',
        'ci/env.seal',
      ]);
      expect(code, 0, reason: out);
      final seal = EnvServerSeal.tryParse(read('ci/env.seal'))!;
      expect(
        envUnwrapServerPart(kek, seal.buildId, seal.wrapped),
        seal.serverPart,
      );
      expect(out, contains(envHex(seal.buildId)));
    });

    test('seal reports a refused token and needs its options', () async {
      final (code, out) = await run([
        'seal',
        '--server',
        url(),
        '--token',
        'bad',
        '--out',
        'x.seal',
      ]);
      expect(code, 1);
      expect(out, contains('403'));
      expect(File('${dir.path}/x.seal').existsSync(), isFalse);
      expect((await run(['seal'])).$1, 64);
    });

    test('seal refuses to write inside a git repository', () async {
      if (Process.runSync('git', ['--version']).exitCode != 0) return;
      Process.runSync('git', ['init', '-q'], workingDirectory: dir.path);
      final (code, out) = await run([
        'seal',
        '--server',
        url(),
        '--token',
        'ci-ok',
        '--out',
        'env.seal',
      ]);
      expect(code, 1);
      expect(out, contains('inside a git repository'));
    });

    test('rotate prints a new KEK and the steps', () async {
      final (code, out) = await run(['rotate']);
      expect(code, 0);
      expect(
        out,
        matches(RegExp(r'^ENV_KEK_NEW=[0-9a-f]{64}$', multiLine: true)),
      );
      expect(out, contains('retireKek'));
      final (_, out2) = await run(['rotate']);
      expect(out2.split('\n').first, isNot(out.split('\n').first));
    });
  });

  test('validate reports parse and schema errors with locations', () async {
    write('pubspec.yaml', '$pubspec  assets:\n    - config.env\n');
    write('config.env', 'API_URL=nope\nBAD LINE\n');
    write('env.schema.yaml', 'API_URL: uri\n');
    final (code, out) = await run(['validate']);
    expect(code, 1);
    expect(out, contains('config.env:2:5: error: Expected "=" after BAD'));
    expect(out, contains('API_URL is not a valid absolute URI'));
    expect(out, isNot(contains('nope')));
  });

  group('gen', () {
    test(
      'writes constants from the schema, never values; --check detects drift',
      () async {
        write('pubspec.yaml', pubspec);
        write('env.schema.yaml', '''
API_URL:
  type: uri
  description: Backend base URL
class: string
2FA.CODE:
  secret: true
''');
        final (code, out) = await run(['gen']);
        expect(code, 0, reason: out);
        final src = read('lib/env_keys.g.dart');
        expect(src, contains("static const String apiUrl = 'API_URL';"));
        expect(src, contains("static const String classKey = 'class';"));
        expect(src, contains("static const String k2faCode = '2FA.CODE';"));
        expect(src, contains('Backend base URL (uri)'));
        expect(src, contains('static const Set<String> secret = {k2faCode};'));
        expect((await run(['gen', '--check'])).$1, 0);
        write('env.schema.yaml', 'NEW_KEY: string\n');
        expect((await run(['gen', '--check'])).$1, 1);
      },
    );

    test('dartNameForKey', () {
      expect(dartNameForKey('API_URL'), 'apiUrl');
      expect(dartNameForKey('a.b_c'), 'aBC');
      expect(dartNameForKey('__X__'), 'x');
      expect(dartNameForKey('for'), 'forKey');
    });
  });

  group('audit', () {
    const secret = 'sk_live_AUDIT_SENTINEL_42';
    setUp(() {
      write('pubspec.yaml', '$pubspec  assets:\n    - config.env\n');
      write('config.env', 'PAY_KEY=$secret\nPORT=80\n');
      write('env.schema.yaml', 'PAY_KEY:\n  secret: true\nPORT: int\n');
    });

    for (final deflate in [true, false]) {
      test(
        'finds a plain-mode secret in an APK (${deflate ? 'deflated' : 'stored'})',
        () async {
          File('${dir.path}/app.apk').writeAsBytesSync(
            makeZip({
              'assets/flutter_assets/config.env': utf8.encode(
                'PAY_KEY=$secret',
              ),
              'lib/arm64-v8a/libapp.so': [0, 1, 2],
            }, deflate: deflate),
          );
          final (code, out) = await run(['audit', 'app.apk']);
          expect(code, 1);
          expect(
            out,
            contains(
              'PAY_KEY (value) found as text in app.apk!/assets/flutter_assets/config.env',
            ),
          );
          expect(out, isNot(contains(secret)));
        },
      );
    }

    test('finds UTF-16, hex and base64 (at every alignment)', () async {
      for (final prefix in ['', 'x', 'xy']) {
        final b64 = base64.encode(utf8.encode('$prefix$secret-padding'));
        File('${dir.path}/out/blob.bin')
          ..createSync(recursive: true)
          ..writeAsStringSync('junk $b64 junk');
        final (code, out) = await run(['audit', 'out']);
        expect(code, 1, reason: 'prefix "$prefix"');
        expect(out, contains('found as base64'));
      }
      File('${dir.path}/out/blob.bin').writeAsBytesSync([
        for (final b in utf8.encode(secret)) ...[b, 0],
      ]);
      expect((await run(['audit', 'out'])).$2, contains('found as UTF-16'));
      File('${dir.path}/out/blob.bin').writeAsStringSync(
        utf8
            .encode(secret)
            .map((b) => b.toRadixString(16).padLeft(2, '0'))
            .join(),
      );
      expect((await run(['audit', 'out'])).$2, contains('found as hex'));
    });

    test('a clean build passes', () async {
      File(
        '${dir.path}/app.apk',
      ).writeAsBytesSync(makeZip({'classes.dex': utf8.encode('nothing here')}));
      final (code, out) = await run(['audit', 'app.apk']);
      expect(code, 0, reason: out);
      expect(out, contains('No secret value found'));
    });

    test('nothing to search for is an error, not a silent pass', () async {
      write('env.schema.yaml', 'PORT: int\n');
      File('${dir.path}/app.apk').writeAsBytesSync(
        makeZip({
          'a': [1],
        }),
      );
      final (code, out) = await run(['audit', 'app.apk']);
      expect(code, 1);
      expect(out, contains('Nothing to search for'));
    });
  });

  group('scan', () {
    test('finds env values and known credential formats; honours the ignore marker', () async {
      write(
        'pubspec.yaml',
        '$pubspec\nhooks:\n  user_defines:\n    device_safety_info:\n      secure_env: secrets/app.env\n',
      );
      write('secrets/app.env', 'DB_PASSWORD=hunter2-but-longer\n');
      write('lib/main.dart', "const p = 'hunter2-but-longer';\n");
      write('lib/aws.dart', "const k = 'AKIAABCDEFGHIJKLMNOP';\n");
      write(
        'lib/ok.dart',
        "const k = 'AKIAABCDEFGHIJKLMNOP'; // dsi-env-scan: ignore\n",
      );
      write('build/out.txt', 'hunter2-but-longer');
      final (code, out) = await run(['scan']);
      expect(code, 1);
      expect(
        out,
        contains('lib/main.dart:1: contains the value of DB_PASSWORD'),
      );
      expect(out, contains('lib/aws.dart:1: looks like a AWS access key id'));
      expect(out, isNot(contains('ok.dart')));
      expect(out, isNot(contains('build/out.txt')));
      expect(out, isNot(contains('secrets/app.env')));
      expect(out, isNot(contains('hunter2')));
    });

    test('--staged blocks committing the secret file or a secret', () async {
      if (Process.runSync('git', ['--version']).exitCode != 0) return;
      write(
        'pubspec.yaml',
        '$pubspec\nhooks:\n  user_defines:\n    device_safety_info:\n      secure_env: secrets/app.env\n',
      );
      write(
        'secrets/app.env',
        'TOKEN=ghp_0123456789abcdefghijklmnopqrstuvwxyz\n',
      );
      Process.runSync('git', ['init', '-q', dir.path]);
      Process.runSync('git', [
        '-C',
        dir.path,
        'add',
        'secrets/app.env',
        'pubspec.yaml',
      ]);
      var (code, out) = await run(['scan', '--staged']);
      expect(code, 1);
      expect(out, contains('secrets/app.env (the secure env file) is staged'));
      Process.runSync('git', [
        '-C',
        dir.path,
        'rm',
        '--cached',
        '-q',
        'secrets/app.env',
      ]);
      write(
        'lib/a.dart',
        "final t = 'ghp_0123456789abcdefghijklmnopqrstuvwxyz';\n",
      );
      Process.runSync('git', ['-C', dir.path, 'add', 'lib/a.dart']);
      (code, out) = await run(['scan', '--staged']);
      expect(code, 1);
      expect(out, contains('lib/a.dart:1'));
      Process.runSync('git', [
        '-C',
        dir.path,
        'rm',
        '--cached',
        '-q',
        'lib/a.dart',
      ]);
      (code, out) = await run(['scan', '--staged']);
      expect(code, 0, reason: out);
    });
  });

  test('zip reader rejects non-zip data', () {
    expect(
      () => readZip(Uint8List.fromList([1, 2, 3])).toList(),
      throwsFormatException,
    );
    expect(() => readZip(Uint8List(100)).toList(), throwsFormatException);
  });

  test('help and unknown commands', () async {
    expect((await run([])).$1, 64);
    expect((await run(['--help'])).$2, contains('Commands:'));
    expect((await run(['audit', '--help'])).$2, contains('--min-length'));
    expect((await run(['bogus'])).$1, 64);
  });
}

final class _NoAttestation implements EnvAttestationVerifier {
  @override
  Future<bool> verify({
    required String platform,
    required String token,
    required String requestHash,
    String? keyId,
  }) async => false;
}

// End-to-end checks of the server key tier and signed refresh: the Dart server core
// (lib/env_server.dart) against the C runtime (src/dsi_env.c) in a host harness.
// Needs a host C compiler (`cc`); the native parts are skipped when there is none.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:device_safety_info/env_server.dart';
import 'package:device_safety_info/src/features/env/build/secure_bundle.dart';
import 'package:device_safety_info/src/features/env/build/secure_env_build.dart';
import 'package:flutter_test/flutter_test.dart';

final _cc = Platform.environment['CC'] ?? 'cc';
bool get _hasCompiler {
  try {
    return Process.runSync(_cc, ['--version']).exitCode == 0;
  } on ProcessException {
    return false;
  }
}

final class TestCrypto implements EnvServerCrypto {
  final _x = X25519();

  @override
  Future<(Uint8List, Uint8List)> x25519KeyPair() async {
    final kp = await _x.newKeyPair();
    final sk = await kp.extractPrivateKeyBytes();
    final pk = (await kp.extractPublicKey()).bytes;
    return (Uint8List.fromList(sk), Uint8List.fromList(pk));
  }

  @override
  Future<Uint8List> x25519(Uint8List privateKey, Uint8List publicKey) async {
    final kp = await _x.newKeyPairFromSeed(privateKey);
    final shared = await _x.sharedSecretKey(
      keyPair: kp,
      remotePublicKey: SimplePublicKey(publicKey, type: KeyPairType.x25519),
    );
    return Uint8List.fromList(await shared.extractBytes());
  }
}

final class TestSigner implements EnvRefreshSigner {
  TestSigner._(this._kp, this.publicKey);

  static Future<TestSigner> create() async {
    final kp = await Ed25519().newKeyPair();
    final pk = (await kp.extractPublicKey()).bytes;
    return TestSigner._(kp, Uint8List.fromList(pk));
  }

  final SimpleKeyPair _kp;

  @override
  final Uint8List publicKey;

  @override
  Future<Uint8List> sign(Uint8List message) async =>
      Uint8List.fromList((await Ed25519().sign(message, keyPair: _kp)).bytes);
}

/// Accepts a token equal to "ok:" + the request hash, as a real verifier checks the binding.
final class TestVerifier implements EnvAttestationVerifier {
  bool accept = true;
  final List<String> seen = [];

  @override
  Future<bool> verify({
    required String platform,
    required String token,
    required String requestHash,
    String? keyId,
  }) async {
    seen.add(platform);
    return accept && token == 'ok:$requestHash';
  }
}

/// The harness in stdin mode: one command in, one line out.
final class Harness {
  Harness._(this._p, this._lines);

  static Future<Harness> start(String exe, {int signals = 0}) async {
    final p = await Process.start(
      exe,
      const [],
      environment: {'DSI_FAKE_SIGNALS': '$signals'},
    );
    final lines = StreamIterator(
      p.stdout.transform(utf8.decoder).transform(const LineSplitter()),
    );
    return Harness._(p, lines);
  }

  final Process _p;
  final StreamIterator<String> _lines;

  Future<String> cmd(String line) async {
    _p.stdin.writeln(line);
    await _p.stdin.flush();
    if (!await _lines.moveNext()) fail('harness exited');
    return _lines.current;
  }

  Future<Uint8List> begin() async {
    final r = (await cmd('begin')).split(' ');
    expect(r[1], '112');
    return _unhex(r[2]);
  }

  Future<String> get(String name) async => cmd('get $name');

  Future<void> close() async {
    _p.stdin.writeln('quit');
    await _p.stdin.close();
    await _p.exitCode;
  }
}

String _hex(List<int> b) => envHex(b);
String _hexText(String s) => envHex(utf8.encode(s));
Uint8List _unhex(String s) => Uint8List.fromList([
  for (var i = 0; i + 1 < s.length; i += 2)
    int.parse(s.substring(i, i + 2), radix: 16),
]);

String _compile(Directory dir, String cSource) {
  final gen = File('${dir.path}/dsi_env.g.c')..writeAsStringSync(cSource);
  final exe = '${dir.path}/harness';
  final r = Process.runSync(_cc, [
    '-std=c11',
    '-O2',
    '-Wall',
    '-Wextra',
    '-Werror',
    '-Wno-unused-parameter',
    '-Isrc',
    '-o',
    exe,
    'test/native/dsi_env_host_test.c',
    'src/dsi_env.c',
    'src/dsi_env_crypto.c',
    'src/dsi_env_crypto_ed25519.c',
    'src/dsi_env_signer.c',
    gen.path,
  ]);
  if (r.exitCode != 0) fail('compile failed:\n${r.stdout}\n${r.stderr}');
  return exe;
}

Uint8List _key32(Random r) =>
    Uint8List.fromList(List.generate(32, (_) => r.nextInt(256)));

void main() {
  final skip = _hasCompiler ? false : 'no host C compiler';
  final random = Random.secure();
  late Directory dir;
  late TestCrypto crypto;
  late TestVerifier verifier;
  late TestSigner signer;
  late Uint8List kek;
  EnvRefreshPayload? nextPayload;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('dsi_env_remote_');
    crypto = TestCrypto();
    verifier = TestVerifier();
    signer = await TestSigner.create();
    kek = _key32(random);
    nextPayload = null;
  });
  tearDown(() => dir.deleteSync(recursive: true));

  EnvKeyServer server({List<Uint8List>? keks, EnvRefreshSigner? withSigner}) =>
      EnvKeyServer(
        crypto: crypto,
        attestation: verifier,
        keks: keks ?? [kek],
        signer: withSigner ?? signer,
        refreshPayload: (_, _) => nextPayload,
      );

  /// One full exchange like the app does: nonce, attestation, POST.
  Future<EnvServerResponse> call(
    EnvKeyServer s,
    String action,
    Uint8List request, {
    String? token,
    int? have,
  }) async {
    final nonce =
        (await s.handle('nonce', null, clientId: 'c')).body['nonce']! as String;
    return s.handle(action, {
      'request': base64.encode(request),
      'nonce': nonce,
      'platform': 'android',
      'token': token ?? 'ok:${envRequestHash(request, nonce)}',
      'have': ?have,
    }, clientId: 'c');
  }

  Uint8List body(EnvServerResponse r) {
    expect(r.status, 200, reason: r.json);
    return base64.decode(r.body['response']! as String);
  }

  const values = {'API_URL': 'https://a.example', 'PAY_KEY': 'sk_test_123'};

  group('protocol (pure Dart)', () {
    test('wrap/unwrap round-trips; wrong KEK or build id fails', () {
      final b = SecureBundleBuilder().seal(values, serverKek: kek);
      expect(b.remote, isTrue);
      expect(b.wrapped, hasLength(envWrappedSize));
      expect(envUnwrapServerPart(kek, b.buildId, b.wrapped!), b.serverPart);
      expect(
        envUnwrapServerPart(_key32(random), b.buildId, b.wrapped!),
        isNull,
      );
      expect(
        envUnwrapServerPart(kek, _key32(random).sublist(0, 16), b.wrapped!),
        isNull,
      );
      // Without the server part the values don't decrypt.
      expect(b.read('API_URL'), 'https://a.example');
      expect(b.read('API_URL', serverPart: Uint8List(32)), isNull);
    });

    test('payload encodes and decodes', () {
      final p = EnvRefreshPayload(
        version: 9,
        values: {'A': 'ä€', 'B': ''},
        secretKeys: {'B'},
        expires: DateTime.utc(2030),
      );
      final d = EnvRefreshPayload.decode(p.encode());
      expect(d.version, 9);
      expect(d.values, {'A': 'ä€', 'B': ''});
      expect(d.secretKeys, {'B'});
      expect(d.expires, DateTime.utc(2030));
      expect(
        () => EnvRefreshPayload(version: 0, values: {}),
        throwsArgumentError,
      );
      expect(
        () => EnvRefreshPayload(version: 1, values: {'a\u0000': 'x'}),
        throwsArgumentError,
      );
    });

    test('request hash binds request and nonce', () {
      final r = Uint8List(112);
      expect(envRequestHash(r, 'n1'), isNot(envRequestHash(r, 'n2')));
      expect(envRequestHash(r, 'n1'), isNot(contains('=')));
    });

    test('settings: remote options parse; bad keys are explained', () {
      final base = Uri.parse('file:///app/');
      final pk = _hex(List.filled(32, 7));
      final s = SecureEnvSettings.fromDefines(
        {
          'file': 'a.env',
          'remote': {'kek_file': '/ci/env.kek', 'refresh_public_key': pk},
        },
        base,
        'android',
      );
      expect(s.kekFile, Uri.parse('file:///ci/env.kek'));
      expect(s.refreshPublicKey, List.filled(32, 7));
      expect(
        () => SecureEnvSettings.fromDefines(
          {
            'remote': {'refresh_public_key': 'short'},
          },
          base,
          'android',
        ),
        throwsA(
          isA<Exception>().having((e) => '$e', 'msg', contains('32-byte')),
        ),
      );
      expect(
        () => SecureEnvSettings.fromDefines(
          {'remote': <String, Object?>{}},
          base,
          'ios',
        ),
        throwsA(isA<Exception>()),
      );
      expect(
        decodeKey32(base64.encode(List.filled(32, 1))),
        List.filled(32, 1),
      );
      expect(decodeKey32('zz'), isNull);
    });

    test('build reads the KEK file (hex) and fails clearly when missing', () {
      final env = File('${dir.path}/a.env')..writeAsStringSync('A=1\n');
      final kekFile = File('${dir.path}/env.kek')..writeAsStringSync(_hex(kek));
      final build = buildSecureEnv(
        SecureEnvSettings(file: env.uri, kekFile: kekFile.uri),
      );
      expect(build.cSource, contains('dsi_env_g_remote = 1u'));
      expect(build.dependencies, contains(kekFile.uri));
      expect(
        () => buildSecureEnv(
          SecureEnvSettings(
            file: env.uri,
            kekFile: Uri.file('${dir.path}/none'),
          ),
        ),
        throwsA(isA<Exception>()),
      );
    });
  });

  group('server', () {
    late SecureBundle bundle;
    late Uint8List request;

    setUp(() {
      bundle = SecureBundleBuilder().seal(values, serverKek: kek);
      // A well-formed request for this build (the client key doesn't matter here).
      request = Uint8List.fromList([
        ...ascii.encode('DSR1'),
        ...bundle.buildId,
        ...bundle.wrapped!,
        ..._key32(random),
      ]);
    });

    test('releases a key for an attested request', () async {
      final r = await call(server(), 'key', request);
      expect(body(r), hasLength(envKeyResponseSize));
    });

    test('refuses a failed or unbound attestation', () async {
      verifier.accept = false;
      expect(
        (await call(server(), 'key', request)).body['error'],
        'attestation_failed',
      );
      verifier.accept = true;
      // A token for another request/nonce doesn't verify.
      final r = await call(server(), 'key', request, token: 'ok:other');
      expect(r.status, 403);
    });

    test('nonces are single-use and expire', () async {
      var now = DateTime(2026);
      final s = EnvKeyServer(
        crypto: crypto,
        attestation: verifier,
        keks: [kek],
        clock: () => now,
      );
      final nonce =
          (await s.handle('nonce', null, clientId: 'c')).body['nonce']!
              as String;
      Map<String, Object?> req() => {
        'request': base64.encode(request),
        'nonce': nonce,
        'platform': 'android',
        'token': 'ok:${envRequestHash(request, nonce)}',
      };
      expect((await s.handle('key', req(), clientId: 'c')).status, 200);
      expect(
        (await s.handle('key', req(), clientId: 'c')).body['error'],
        'bad_nonce',
      );

      final late =
          (await s.handle('nonce', null, clientId: 'c')).body['nonce']!
              as String;
      now = now.add(const Duration(seconds: 61));
      final r = await s.handle('key', {
        ...req(),
        'nonce': late,
        'token': 'ok:${envRequestHash(request, late)}',
      }, clientId: 'c');
      expect(r.body['error'], 'bad_nonce');
    });

    test(
      'revoked builds, unknown KEKs and the kill switch are refused',
      () async {
        final s = server();
        s.revokedBuilds.add(envHex(bundle.buildId));
        expect((await call(s, 'key', request)).status, 410);
        s.revokedBuilds.clear();

        final other = server(keks: [_key32(random)]);
        expect(
          (await call(other, 'key', request)).body['error'],
          'unknown_build',
        );

        // Rotation: an old KEK kept second still serves its builds.
        final rotated = server(keks: [_key32(random), kek]);
        expect((await call(rotated, 'key', request)).status, 200);

        s.paused = true;
        expect((await call(s, 'key', request)).status, 503);
      },
    );

    test('malformed bodies and unknown actions', () async {
      final s = server();
      expect((await s.handle('key', null, clientId: 'c')).status, 400);
      expect(
        (await s.handle('key', {'request': 1}, clientId: 'c')).status,
        400,
      );
      expect((await s.handle('x', {}, clientId: 'c')).status, 404);
      final short = Uint8List(10);
      expect((await call(s, 'key', short)).status, 400);
    });

    test('rate limit per client', () async {
      final s = EnvKeyServer(
        crypto: crypto,
        attestation: verifier,
        maxRequestsPerMinute: 3,
      );
      for (var i = 0; i < 3; i++) {
        expect((await s.handle('nonce', null, clientId: 'x')).status, 200);
      }
      expect((await s.handle('nonce', null, clientId: 'x')).status, 429);
      expect((await s.handle('nonce', null, clientId: 'y')).status, 200);
    });

    test('refresh answers 204 when the app already has the version', () async {
      nextPayload = EnvRefreshPayload(version: 3, values: {'A': '1'});
      expect((await call(server(), 'refresh', request, have: 3)).status, 204);
      expect((await call(server(), 'refresh', request, have: 2)).status, 200);
    });
  });

  group('CI seal and KEK rotation', () {
    EnvKeyServer sealing({List<Uint8List>? keks}) => EnvKeyServer(
      crypto: crypto,
      attestation: verifier,
      keks: keks ?? [kek],
      sealAuthorizer: (t) => t == 'ci-ok',
    );

    test('seal needs an authorizer and a valid CI token', () async {
      expect((await server().handle('seal', {}, clientId: 'c')).status, 404);
      final s = sealing();
      expect((await s.handle('seal', {}, clientId: 'c')).status, 403);
      expect(
        (await s.handle('seal', {'ciToken': 'nope'}, clientId: 'c')).status,
        403,
      );
      final r = await s.handle('seal', {'ciToken': 'ci-ok'}, clientId: 'c');
      expect(r.status, 200, reason: r.json);
      final seal = EnvServerSeal.tryParse(r.json)!;
      expect(seal.buildId, hasLength(16));
      expect(
        envUnwrapServerPart(kek, seal.buildId, seal.wrapped),
        seal.serverPart,
      );
      // Every seal is a fresh build.
      final again = EnvServerSeal.tryParse(
        (await s.handle('seal', {'ciToken': 'ci-ok'}, clientId: 'c')).json,
      )!;
      expect(again.buildId, isNot(seal.buildId));
    });

    test(
      'a seal file builds without the KEK and the server opens it',
      () async {
        final r = await sealing().handle('seal', {
          'ciToken': 'ci-ok',
        }, clientId: 'c');
        final sealFile = File('${dir.path}/env.seal')
          ..writeAsStringSync(r.json);
        final env = File('${dir.path}/a.env')..writeAsStringSync('A=1\n');
        final build = buildSecureEnv(
          SecureEnvSettings(file: env.uri, sealFile: sealFile.uri),
        );
        expect(build.cSource, contains('dsi_env_g_remote = 1u'));
        expect(build.dependencies, contains(sealFile.uri));
        expect(build.cSource, isNot(contains(_hex(kek))));
        sealFile.writeAsStringSync('{"broken":');
        expect(
          () => buildSecureEnv(
            SecureEnvSettings(file: env.uri, sealFile: sealFile.uri),
          ),
          throwsA(isA<Exception>()),
        );
      },
    );

    test('old KEKs keep working until retired, then get 410', () async {
      final oldKek = _key32(random);
      final oldBundle = SecureBundleBuilder().seal(values, serverKek: oldKek);
      final oldRequest = Uint8List.fromList([
        ...ascii.encode('DSR1'),
        ...oldBundle.buildId,
        ...oldBundle.wrapped!,
        ..._key32(random),
      ]);
      var now = DateTime.utc(2026, 1, 1);
      final s = EnvKeyServer(
        crypto: crypto,
        attestation: verifier,
        keks: [kek, oldKek],
        clock: () => now,
      );
      expect((await call(s, 'key', oldRequest)).status, 200);
      s.retireKek(oldKek, DateTime.utc(2026, 2, 1));
      expect((await call(s, 'key', oldRequest)).status, 200);
      now = DateTime.utc(2026, 2, 2);
      final r = await call(s, 'key', oldRequest);
      expect(r.status, 410);
      expect(r.body['error'], 'retired');
    });

    test(
      'envKekFromCommand reads hex or raw output and explains failures',
      () async {
        if (Platform.isWindows) return;
        final hex = _hex(kek);
        expect(await envKekFromCommand(['sh', '-c', 'echo $hex']), kek);
        final raw = File('${dir.path}/raw.bin')..writeAsBytesSync(kek);
        expect(await envKekFromCommand(['cat', raw.path]), kek);
        await expectLater(
          envKekFromCommand(['sh', '-c', 'echo short']),
          throwsA(isA<StateError>()),
        );
        await expectLater(
          envKekFromCommand(['sh', '-c', 'exit 3']),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              contains('exit 3'),
            ),
          ),
        );
        expect(() => envKekFromCommand([]), throwsArgumentError);
      },
    );
  });

  group('C runtime', () {
    Future<(Harness, SecureBundle)> start({
      bool remote = true,
      bool refresh = true,
      int signals = 0,
    }) async {
      final b = SecureBundleBuilder();
      final bundle = b.seal(
        values,
        secretKeys: {'PAY_KEY'},
        serverKek: remote ? kek : null,
        refreshPublicKey: refresh ? signer.publicKey : null,
      );
      final h = await Harness.start(
        _compile(dir, b.emitC(bundle)),
        signals: signals,
      );
      addTearDown(h.close);
      return (h, bundle);
    }

    Future<void> openRemote(Harness h, EnvKeyServer s) async {
      final response = body(await call(s, 'key', await h.begin()));
      expect(await h.cmd('ropen 0 - ${_hex(response)}'), 'ropen 0 0');
    }

    test('a remote build only opens with the server key', () async {
      final (h, _) = await start();
      expect(await h.cmd('open 0 -'), 'open -7 0');
      expect(await h.cmd('info'), 'info ${1 | 8 | 16}');
      await openRemote(h, server());
      expect(
        await h.get('API_URL'),
        'get 17 0 0 ${_hexText('https://a.example')}',
      );
      expect(await h.get('PAY_KEY'), 'get 11 1 0 ${_hexText('sk_test_123')}');
    }, skip: skip);

    test('a key response is single-use and tied to its request', () async {
      final (h, _) = await start();
      final s = server();
      final response = body(await call(s, 'key', await h.begin()));
      final hex = _hex(response);
      expect(await h.cmd('ropen 0 - $hex'), 'ropen 0 0');
      // Replayed without a request: no session.
      expect(await h.cmd('ropen 0 - $hex'), 'ropen -10 0');
      // Replayed against a new request: different key pair, fails authentication.
      await h.begin();
      expect(await h.cmd('ropen 0 - $hex'), 'ropen -3 0');
      expect(await h.get('API_URL'), 'get -5 0 0 ');
    }, skip: skip);

    test('a modified key response fails', () async {
      final (h, _) = await start();
      final response = body(await call(server(), 'key', await h.begin()));
      response[50] ^= 1;
      expect(await h.cmd('ropen 0 - ${_hex(response)}'), 'ropen -3 0');
    }, skip: skip);

    test('the guard runs before the server key is used', () async {
      final (h, _) = await start(signals: 1);
      final response = body(await call(server(), 'key', await h.begin()));
      expect(await h.cmd('ropen 1 - ${_hex(response)}'), 'ropen -2 1');
      expect(await h.cmd('ropen 1 - ${_hex(response)}'), 'ropen -10 0');
    }, skip: skip);

    test('refresh: signed newer values take precedence', () async {
      final (h, _) = await start();
      final s = server();
      await openRemote(h, s);
      nextPayload = EnvRefreshPayload(
        version: 2,
        values: {'API_URL': 'https://b.example', 'NEW_SECRET': 'n3w'},
        secretKeys: {'NEW_SECRET'},
      );
      final r = body(await call(s, 'refresh', await h.begin()));
      expect(await h.cmd('refresh ${_hex(r)}'), 'refresh 2');
      expect(
        await h.get('API_URL'),
        'get 17 0 0 ${_hexText('https://b.example')}',
      );
      expect(await h.get('NEW_SECRET'), 'get 3 1 0 ${_hexText('n3w')}');
      expect(await h.get('PAY_KEY'), 'get 11 1 0 ${_hexText('sk_test_123')}');
      expect(await h.cmd('info'), 'info ${1 | 4 | 8 | 16 | 32}');
      // Closing wipes refreshed values too.
      await h.cmd('close');
      expect(await h.cmd('info'), 'info ${1 | 8 | 16}');
    }, skip: skip);

    test(
      'refresh: wrong signer, tampering, replay and downgrade are refused',
      () async {
        final (h, _) = await start();
        final s = server();
        await openRemote(h, s);

        // Signed by another key.
        final rogue = server(withSigner: await TestSigner.create());
        nextPayload = EnvRefreshPayload(
          version: 5,
          values: {'API_URL': 'https://evil'},
        );
        var r = body(await call(rogue, 'refresh', await h.begin()));
        expect(await h.cmd('refresh ${_hex(r)}'), 'refresh -8');

        // A flipped ciphertext byte breaks the signature.
        r = body(await call(s, 'refresh', await h.begin()));
        r[r.length - 1] ^= 1;
        expect(await h.cmd('refresh ${_hex(r)}'), 'refresh -8');

        // Without a pending request.
        expect(await h.cmd('refresh ${_hex(r)}'), 'refresh -10');

        // A valid response replayed against a newer request.
        final good = body(await call(s, 'refresh', await h.begin()));
        await h.begin();
        expect(await h.cmd('refresh ${_hex(good)}'), 'refresh -8');

        // Apply v5, then v4 is a downgrade.
        final v5 = body(await call(s, 'refresh', await h.begin()));
        expect(await h.cmd('refresh ${_hex(v5)}'), 'refresh 1');
        nextPayload = EnvRefreshPayload(
          version: 4,
          values: {'API_URL': 'https://old'},
        );
        final v4 = body(await call(s, 'refresh', await h.begin()));
        expect(await h.cmd('refresh ${_hex(v4)}'), 'refresh -9');
        expect(
          await h.get('API_URL'),
          'get 12 0 0 ${_hexText('https://evil')}',
        );
      },
      skip: skip,
    );

    test('refresh: an expired bundle is refused', () async {
      final (h, _) = await start();
      final s = server();
      await openRemote(h, s);
      nextPayload = EnvRefreshPayload(
        version: 2,
        values: {'A': '1'},
        expires: DateTime.now().subtract(const Duration(minutes: 1)),
      );
      final r = body(await call(s, 'refresh', await h.begin()));
      expect(await h.cmd('refresh ${_hex(r)}'), 'refresh -9');
    }, skip: skip);

    test('refresh works on an offline build with a refresh key', () async {
      final (h, _) = await start(remote: false);
      expect(await h.cmd('open 0 -'), 'open 0 0');
      nextPayload = EnvRefreshPayload(
        version: 1,
        values: {'API_URL': 'https://c'},
      );
      final r = body(await call(server(), 'refresh', await h.begin()));
      expect(await h.cmd('refresh ${_hex(r)}'), 'refresh 1');
      expect(await h.get('API_URL'), 'get 9 0 0 ${_hexText('https://c')}');
    }, skip: skip);

    test('without a refresh key, refresh bundles are refused', () async {
      final (h, _) = await start(refresh: false);
      expect(await h.cmd('begin'), startsWith('begin 112'));
      expect(await h.cmd('refresh ${'00' * 200}'), 'refresh -8');
    }, skip: skip);
  });
}

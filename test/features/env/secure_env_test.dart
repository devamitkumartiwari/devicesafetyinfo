import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:device_safety_info/device_safety_info.dart'
    show DeviceSafety, DeviceSafetyClient, ThreatEvent, CheckType;
import 'package:device_safety_info/env.dart';
import 'package:device_safety_info/src/core/platform/generated/dsi_bindings.g.dart'
    as dsi;
import 'package:device_safety_info/src/features/env/build/secure_bundle.dart';
import 'package:device_safety_info/src/features/env/build/secure_env_build.dart';
import 'package:device_safety_info/src/features/env/data/secure_env_native.dart';
import 'package:device_safety_info/src/features/env/remote/env_protocol.dart'
    show envRequestHash;
import 'package:flutter_test/flutter_test.dart';

import '../../support/fakes.dart';

Uint8List _hex(String s) => Uint8List.fromList([
  for (var i = 0; i < s.length; i += 2)
    int.parse(s.substring(i, i + 2), radix: 16),
]);

/// A backend that decrypts a real [SecureBundle] in Dart, following the native rules.
class BundleNative implements SecureEnvNative {
  BundleNative(this.bundle, {this.signals = 0});
  final SecureBundle bundle;
  int signals;
  String? _binding;
  int _guard = 0;
  int opens = 0;

  @override
  int info() =>
      EnvNativeInfo.configured |
      (bundle.bound ? EnvNativeInfo.bound : 0) |
      (bundle.remote ? EnvNativeInfo.remote : 0) |
      (_binding != null ? EnvNativeInfo.open : 0);

  /// The server part supplied through [remoteOpen] (the fake's "response" is the part itself;
  /// the real exchange is covered by secure_env_remote_test.dart).
  Uint8List? _serverPart;
  Uint8List? lastRequest;

  @override
  ({int code, Uint8List? request}) remoteBegin() {
    if (!bundle.remote) return (code: EnvNativeCode.invalid, request: null);
    return (
      code: 0,
      request: lastRequest = Uint8List.fromList([
        ...ascii.encode('DSR1'),
        ...bundle.buildId,
        ...bundle.wrapped!,
        ...List.filled(32, 9),
      ]),
    );
  }

  @override
  ({int code, int fired}) remoteOpen(
    int guardMask,
    Uint8List binding,
    Uint8List response,
  ) {
    _serverPart = response;
    return _open(guardMask, binding);
  }

  @override
  int refreshApply(Uint8List response) => EnvNativeCode.signature;

  bool _unlocked = false;
  int unlocks = 0;

  @override
  int unlock(int seconds) {
    if (_binding == null) return EnvNativeCode.notOpen;
    unlocks++;
    _unlocked = true;
    return 0;
  }

  @override
  int checkSignals(int mask) {
    final fired = signals & mask;
    if (fired & _guard != 0) _binding = null;
    return fired;
  }

  @override
  ({int code, int fired}) open(int guardMask, Uint8List binding) {
    if (bundle.remote) return (code: EnvNativeCode.remoteRequired, fired: 0);
    return _open(guardMask, binding);
  }

  ({int code, int fired}) _open(int guardMask, Uint8List binding) {
    opens++;
    final mask = guardMask | bundle.guardMask;
    final fired = signals & mask;
    if (fired != 0) return (code: EnvNativeCode.guardRefused, fired: fired);
    final b = utf8.decode(binding);
    if (bundle.read(envManifestName, binding: b, serverPart: _serverPart) ==
        null) {
      return (code: EnvNativeCode.integrity, fired: 0);
    }
    _binding = b;
    _guard = mask;
    return (code: 0, fired: 0);
  }

  @override
  EnvNativeValue get(String name) {
    final b = _binding;
    if (b == null) {
      return (code: EnvNativeCode.notOpen, flags: 0, fired: 0, value: null);
    }
    final key = envDeriveKey(
      bundle.master(),
      bundle.buildId,
      utf8.encode(b),
      serverPart: _serverPart,
    );
    final tag = envNameTag(key, name);
    final entry = bundle.entries.where((e) => _eq(e.tag, tag)).firstOrNull;
    if (entry == null) {
      return (code: EnvNativeCode.notFound, flags: 0, fired: 0, value: null);
    }
    final flags =
        (entry.flags & envFlagSecret) |
        (entry.flags & envFlagBiometric != 0 ? 3 : 0);
    if (flags != 0 && signals & _guard & 0x65 != 0) {
      _binding = null;
      return (
        code: EnvNativeCode.guardRefused,
        flags: flags,
        fired: signals & _guard & 0x65,
        value: null,
      );
    }
    if (entry.flags & envFlagBiometric != 0) {
      if (!_unlocked) {
        return (
          code: EnvNativeCode.locked,
          flags: flags,
          fired: 0,
          value: null,
        );
      }
      _unlocked = false;
    }
    final value = utf8.encode(
      bundle.read(name, binding: b, serverPart: _serverPart)!,
    );
    return (code: value.length, flags: flags, fired: 0, value: value);
  }

  @override
  void close() => _binding = null;

  static bool _eq(Uint8List a, Uint8List b) =>
      a.length == b.length &&
      Iterable<int>.generate(a.length).every((i) => a[i] == b[i]);
}

void main() {
  group('crypto primitives', () {
    test('ChaCha20-Poly1305 matches RFC 8439 2.8.2', () {
      final key = Uint8List.fromList(List.generate(32, (i) => 0x80 + i));
      final sealed = aeadSeal(
        key,
        _hex('070000004041424344454647'),
        _hex('50515253c0c1c2c3c4c5c6c7'),
        Uint8List.fromList(
          utf8.encode(
            "Ladies and Gentlemen of the class of '99: If I could offer you only one tip "
            'for the future, sunscreen would be it.',
          ),
        ),
      );
      expect(sealed.sublist(0, 4), _hex('d31a8d34'));
      expect(
        sealed.sublist(sealed.length - 16),
        _hex('1ae10b594f09e26a7e902ecbd0600691'),
      );
    });

    test('keyed BLAKE2b matches the reference test vector', () {
      final key = Uint8List.fromList(List.generate(64, (i) => i));
      expect(
        blake2bKeyed(key, [Uint8List(0)], 64),
        _hex(
          '10ebb67700b1868efb4417987acf4690ae9d972fb7a590c2f02871799aaa4786'
          'b5e996e8f0f4eb981fc214b005f42d2ff4233499391653df7aefcbc13fc51568',
        ),
      );
    });
  });

  group('bundle', () {
    final b = SecureBundleBuilder();
    final values = {
      'API_URL': 'https://api.example.com',
      'PAYMENT_KEY': 'sk_9f3cSENTINEL',
    };

    test('round trip, binding and tamper detection', () {
      final bundle = b.seal(values, binding: 'com.example.app');
      expect(
        bundle.read('PAYMENT_KEY', binding: 'com.example.app'),
        'sk_9f3cSENTINEL',
      );
      expect(bundle.read('PAYMENT_KEY', binding: 'com.other'), isNull);
      expect(bundle.read('NOPE', binding: 'com.example.app'), isNull);
    });

    test('a modified entry, or an entry moved under another name, fails', () {
      final bundle = b.seal(values);
      SecureBundle withEntries(List<SealedEntry> entries) => SecureBundle(
        buildId: bundle.buildId,
        initial: bundle.initial,
        steps: bundle.steps,
        decoyShares: bundle.decoyShares,
        entries: entries,
        guardMask: 0,
        bound: false,
      );
      final key = envDeriveKey(bundle.master(), bundle.buildId, Uint8List(0));
      final urlTag = envNameTag(key, 'API_URL');
      final payTag = envNameTag(key, 'PAYMENT_KEY');
      bool isTag(SealedEntry e, Uint8List t) =>
          List.generate(16, (i) => e.tag[i] == t[i]).every((x) => x);
      // One flipped ciphertext bit.
      final flipped = [
        for (final e in bundle.entries)
          if (isTag(e, urlTag))
            SealedEntry(
              e.tag,
              e.nonce,
              e.mac,
              e.flags,
              Uint8List.fromList(e.cipherText)..[0] ^= 1,
            )
          else
            e,
      ];
      expect(withEntries(flipped).read('API_URL'), isNull);
      // A flipped flag (e.g. trying to make a secret readable as non-secret).
      final reflagged = [
        for (final e in bundle.entries)
          if (isTag(e, urlTag))
            SealedEntry(e.tag, e.nonce, e.mac, e.flags ^ 1, e.cipherText)
          else
            e,
      ];
      expect(withEntries(reflagged).read('API_URL'), isNull);
      // PAYMENT_KEY's ciphertext placed under API_URL's tag.
      final pay = bundle.entries.firstWhere((e) => isTag(e, payTag));
      final swapped = [
        for (final e in bundle.entries)
          if (isTag(e, urlTag))
            SealedEntry(e.tag, pay.nonce, pay.mac, pay.flags, pay.cipherText)
          else
            e,
      ];
      expect(withEntries(swapped).read('API_URL'), isNull);
    });

    test('emitted C contains no key names and no values', () {
      final c = b.emitC(b.seal(values, secretKeys: {'PAYMENT_KEY'}));
      for (final s in [...values.keys, ...values.values, 'SENTINEL', 'keys']) {
        expect(c, isNot(contains(s)), reason: s);
      }
      // Not even as hex bytes.
      final hex = utf8
          .encode('SENTINEL')
          .map((x) => '0x${x.toRadixString(16).padLeft(2, '0')}')
          .join(',');
      expect(c, isNot(contains(hex)));
    });

    test('every build has a new key, layout and array names', () {
      final c1 = b.emitC(b.seal(values));
      final c2 = b.emitC(b.seal(values));
      String names(String c) =>
          RegExp(r'uint8_t (k\w+)\[').allMatches(c).map((m) => m[1]).join(',');
      expect(names(c1), isNot(names(c2)));
      final s1 = b.seal(values), s2 = b.seal(values);
      expect(s1.master(), isNot(s2.master()));
      expect(s1.buildId, isNot(s2.buildId));
    });

    test('entries carry decoys and are shuffled', () {
      final bundle = b.seal(values);
      expect(bundle.entries.length, greaterThan(values.length + 1));
      expect(bundle.decoyShares, isNotEmpty);
    });
  });

  group('SecureEnv over a real bundle', () {
    SecureBundle seal({String binding = '', int guard = 0}) =>
        SecureBundleBuilder().seal(
          {
            'API_URL': 'https://api.example.com',
            'TIMEOUT': '30',
            'PAYMENT_KEY': 'sk_live_1',
          },
          secretKeys: {'PAYMENT_KEY'},
          binding: binding,
          guardMask: guard,
        );

    test('reads typed values; secrets only through secret()', () async {
      final env = await SecureEnv.open(native: BundleNative(seal()));
      expect(env.uri('API_URL').host, 'api.example.com');
      expect(env.integer('TIMEOUT'), 30);
      expect(env.keys, {'API_URL', 'TIMEOUT'});
      expect(env.secretKeys, {'PAYMENT_KEY'});
      expect(env.has('PAYMENT_KEY'), isTrue);
      expect(
        () => env.string('PAYMENT_KEY'),
        throwsA(
          isA<EnvMisconfiguredException>().having(
            (e) => e.hint,
            'hint',
            contains("secret('PAYMENT_KEY')"),
          ),
        ),
      );
      final s = await env.secret('PAYMENT_KEY');
      expect(s.unsafeString(), 'sk_live_1');
      expect('$s', 'SecretValue(***)');
      s.dispose();
      expect(() => env.secret('NOPE'), throwsA(isA<EnvMissingKeysException>()));
      expect(env.toString(), isNot(contains('sk_live')));
    });

    test('flavor lock: opens only as the flavor it was built for', () async {
      final bundle = SecureBundleBuilder().seal({
        'API_URL': 'https://a.example.com',
      }, flavor: 'clientA');
      expect(bundle.read(envFlavorName), 'clientA');
      // The hidden entry is not a key.
      final env = await SecureEnv.open(
        native: BundleNative(bundle),
        flavor: 'clientA',
      );
      expect(env.keys, {'API_URL'});

      final other = BundleNative(bundle);
      await expectLater(
        SecureEnv.open(native: other, flavor: 'clientB'),
        throwsA(
          isA<EnvMisconfiguredException>()
              .having((e) => e.message, 'message', contains('"clientA"'))
              .having((e) => e.message, 'message', contains('"clientB"'))
              .having((e) => e.hint, 'hint', contains('env use clientB')),
        ),
      );
      // Refused builds are closed again (the key is wiped).
      expect(other.info() & EnvNativeInfo.open, 0);
      // No flavor at all (built without --flavor; appFlavor is null in tests).
      await expectLater(
        SecureEnv.open(native: BundleNative(bundle)),
        throwsA(
          isA<EnvMisconfiguredException>()
              .having((e) => e.message, 'message', contains('without a flavor'))
              .having((e) => e.hint, 'hint', contains('--flavor clientA')),
        ),
      );
    });

    test('flavor lock ignores case (Android flavor vs iOS scheme)', () async {
      final bundle = SecureBundleBuilder().seal({
        'A': '1',
      }, flavor: 'sharafexchange');
      await SecureEnv.open(
        native: BundleNative(bundle),
        flavor: 'sharafExchange',
      );
      await SecureEnv.open(
        native: BundleNative(bundle),
        flavor: 'sharafexchange',
      );
      await expectLater(
        SecureEnv.open(native: BundleNative(bundle), flavor: 'cityExchange'),
        throwsA(isA<EnvMisconfiguredException>()),
      );
    });

    test('environment lock: opt-in, checked when the app names it', () async {
      final bundle = SecureBundleBuilder().seal({
        'A': '1',
      }, environment: 'prod');
      expect(bundle.read(envEnvironmentName), 'prod');
      expect(bundle.read(envEnvironmentRequiredName), isNull);
      await SecureEnv.open(native: BundleNative(bundle), environment: 'prod');
      await SecureEnv.open(native: BundleNative(bundle), environment: 'PROD');
      // Not named: opens (require_environment is off).
      await SecureEnv.open(native: BundleNative(bundle));
      final uat = BundleNative(bundle);
      await expectLater(
        SecureEnv.open(native: uat, environment: 'uat'),
        throwsA(
          isA<EnvMisconfiguredException>()
              .having((e) => e.message, 'message', contains('"prod"'))
              .having((e) => e.message, 'message', contains('"uat"'))
              .having((e) => e.hint, 'hint', contains('--environment uat')),
        ),
      );
      expect(uat.info() & EnvNativeInfo.open, 0);
    });

    test('require_environment: the app must name its environment', () async {
      final bundle = SecureBundleBuilder().seal(
        {'A': '1'},
        environment: 'prod',
        requireEnvironment: true,
      );
      await SecureEnv.open(native: BundleNative(bundle), environment: 'prod');
      await expectLater(
        SecureEnv.open(native: BundleNative(bundle)),
        throwsA(
          isA<EnvMisconfiguredException>().having(
            (e) => e.hint,
            'hint',
            contains('environment:'),
          ),
        ),
      );
    });

    test('flavor and environment locks together', () async {
      final bundle = SecureBundleBuilder().seal(
        {'A': '1'},
        flavor: 'casmex',
        environment: 'uat',
      );
      await SecureEnv.open(
        native: BundleNative(bundle),
        flavor: 'casmex',
        environment: 'uat',
      );
      await expectLater(
        SecureEnv.open(
          native: BundleNative(bundle),
          flavor: 'casmex',
          environment: 'prod',
        ),
        throwsA(isA<EnvMisconfiguredException>()),
      );
      await expectLater(
        SecureEnv.open(
          native: BundleNative(bundle),
          flavor: 'hamdanexchange',
          environment: 'uat',
        ),
        throwsA(isA<EnvMisconfiguredException>()),
      );
    });

    test('builds without a flavor lock open under any flavor', () async {
      final bundle = seal();
      expect(bundle.read(envFlavorName), isNull);
      await SecureEnv.open(native: BundleNative(bundle), flavor: 'anything');
      await SecureEnv.open(native: BundleNative(bundle));
    });

    test('bound builds need the right application id', () async {
      final bundle = seal(binding: 'com.example.app');
      await SecureEnv.open(
        native: BundleNative(bundle),
        appId: 'com.example.app',
      );
      await expectLater(
        SecureEnv.open(native: BundleNative(bundle), appId: 'com.repackaged'),
        throwsA(isA<EnvIntegrityException>()),
      );
    });

    test(
      'the guard refuses on a hooked device and names the signals',
      () async {
        await expectLater(
          SecureEnv.open(native: BundleNative(seal(), signals: 1 | 4)),
          throwsA(
            isA<EnvGuardRefusedException>().having(
              (e) => e.signals,
              'signals',
              ['hooking.frida_maps', 'debugger.traced'],
            ),
          ),
        );
        // EnvGuard.none at runtime can't undo a build-time guard.
        await expectLater(
          SecureEnv.open(
            native: BundleNative(seal(guard: 1), signals: 1),
            guard: EnvGuard.none,
          ),
          throwsA(isA<EnvGuardRefusedException>()),
        );
        // Root alone is fine under standard, refused under strict.
        await SecureEnv.open(native: BundleNative(seal(), signals: 8));
        await expectLater(
          SecureEnv.open(
            native: BundleNative(seal(), signals: 8),
            guard: EnvGuard.strict,
          ),
          throwsA(isA<EnvGuardRefusedException>()),
        );
      },
    );

    test(
      'a debugger attaching mid-session blocks secrets and closes the env',
      () async {
        final native = BundleNative(seal());
        final env = await SecureEnv.open(native: native);
        native.signals = 4;
        await expectLater(
          env.secret('PAYMENT_KEY'),
          throwsA(isA<EnvGuardRefusedException>()),
        );
        // Locked until opened again; reads keep saying why.
        expect(env.isLocked, isTrue);
        expect(
          () => env.string('TIMEOUT'),
          throwsA(isA<EnvGuardRefusedException>()),
        );
      },
    );

    test('close wipes and blocks reads', () async {
      final env = await SecureEnv.open(native: BundleNative(seal()));
      env.close();
      expect(
        () => env.string('API_URL'),
        throwsA(isA<EnvMisconfiguredException>()),
      );
    });

    test('not configured explains the setup', () async {
      await expectLater(
        SecureEnv.open(native: _Unconfigured()),
        throwsA(
          isA<EnvFileNotFoundException>().having(
            (e) => e.hint,
            'hint',
            contains('secure_env'),
          ),
        ),
      );
      expect(SecureEnv.isAvailable, isFalse); // host: no native library
    });

    test('forTesting behaves like the real thing', () async {
      final env = SecureEnv.forTesting({'A': '1', 'S': 'x'}, secretKeys: {'S'});
      expect(env.integer('A'), 1);
      expect(() => env.string('S'), throwsA(isA<EnvMisconfiguredException>()));
      expect((await env.secret('S')).unsafeString(), 'x');
    });

    test(
      'AppEnv falls back to plain config when secure env is not built in',
      () async {
        AppEnv.forTesting({'A': '1'});
        expect(AppEnv.isSecure, isFalse);
        AppEnv.use(SecureEnv.forTesting({'A': '1'}));
        expect(AppEnv.isSecure, isTrue);
        AppEnv.reset();
      },
    );
  });

  test('EnvGuard bits stay in sync with src/dsi.h', () {
    const hooking =
        dsi.DSI_FRIDA_MAPS |
        dsi.DSI_FRIDA_PORT |
        dsi.DSI_DYLD_INJECTION |
        dsi.DSI_FRIDA_THREADS |
        dsi.DSI_FRIDA_FDS |
        dsi.DSI_TEXT_PATCHED;
    expect(EnvGuard.standard.mask, hooking | dsi.DSI_DEBUGGER);
    expect(
      EnvGuard.strict.mask,
      hooking |
          dsi.DSI_DEBUGGER |
          dsi.DSI_ROOT_FILES_HIGH |
          dsi.DSI_ROOT_MOUNTS |
          dsi.DSI_JB_FILES,
    );
    // The fast re-check set in src/dsi_env.h (DEBUGGER | FRIDA_MAPS | DYLD | FRIDA_THREADS).
    expect(
      dsi.DSI_DEBUGGER |
          dsi.DSI_FRIDA_MAPS |
          dsi.DSI_DYLD_INJECTION |
          dsi.DSI_FRIDA_THREADS,
      0x65,
    );
  });

  group('build config (hook)', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('dsi_env_build_'));
    tearDown(() => dir.deleteSync(recursive: true));

    Uri base() => Uri.directory(dir.path);
    void write(String name, String text) => File('${dir.path}/$name')
      ..createSync(recursive: true)
      ..writeAsStringSync(text);

    test('settings: defaults, options and helpful errors', () {
      final s = SecureEnvSettings.fromDefines(
        {'file': 'secrets/app.env'},
        base(),
        'android',
      );
      expect(s.file.path, endsWith('/secrets/app.env'));
      expect(s.guard, EnvGuard.standard);
      expect(s.binding, '');
      final bound = SecureEnvSettings.fromDefines(
        {
          'guard': 'strict',
          'bind_app_id': {'android': 'com.a', 'ios': 'com.i'},
        },
        base(),
        'ios',
      );
      expect(bound.guard, EnvGuard.strict);
      expect(bound.binding, 'com.i');
      expect(bound.file.path, endsWith('/config.env'));
      expect(
        () => SecureEnvSettings.fromDefines({'fiel': 'x'}, base(), 'ios'),
        throwsA(
          isA<EnvMisconfiguredException>().having(
            (e) => e.message,
            'message',
            contains('unknown option "fiel"'),
          ),
        ),
      );
      expect(
        () => SecureEnvSettings.fromDefines({'guard': 'max'}, base(), 'ios'),
        throwsA(isA<EnvMisconfiguredException>()),
      );
    });

    test('settings: flavor', () {
      expect(
        SecureEnvSettings.fromDefines(
          <String, Object?>{},
          base(),
          'ios',
        ).flavor,
        '',
      );
      expect(
        SecureEnvSettings.fromDefines(
          {'file': 'config.clientA.env', 'flavor': 'clientA'},
          base(),
          'android',
        ).flavor,
        'clientA',
      );
      for (final bad in ['client A', '-x', 'a/b', 42]) {
        expect(
          () => SecureEnvSettings.fromDefines({'flavor': bad}, base(), 'ios'),
          throwsA(
            isA<EnvMisconfiguredException>().having(
              (e) => e.message,
              'message',
              contains('"flavor"'),
            ),
          ),
          reason: '$bad',
        );
      }
      expect(isValidFlavor('client_b-2'), isTrue);
    });

    test('settings: environment and require_environment', () {
      final s = SecureEnvSettings.fromDefines(
        {'environment': 'prod', 'require_environment': true},
        base(),
        'ios',
      );
      expect(s.environment, 'prod');
      expect(s.requireEnvironment, isTrue);
      expect(s.selectionFile, isNull);
      expect(
        () => SecureEnvSettings.fromDefines(
          {'require_environment': true},
          base(),
          'ios',
        ),
        throwsA(isA<EnvMisconfiguredException>()),
      );
      expect(
        () => SecureEnvSettings.fromDefines(
          {'environment': 'p rod'},
          base(),
          'ios',
        ),
        throwsA(isA<EnvMisconfiguredException>()),
      );
    });

    test(
      'settings: {flavor}/{environment} filled from the env use selection',
      () {
        const defines = {'file': 'secure/{flavor}.{environment}.env'};
        // No selection yet: the build explains how to make one.
        expect(
          () => SecureEnvSettings.fromDefines(defines, base(), 'android'),
          throwsA(
            isA<EnvMisconfiguredException>().having(
              (e) => e.hint,
              'hint',
              contains('env use <flavor> --environment <environment>'),
            ),
          ),
        );
        final selection = envSelectionUri(base());
        writeEnvSelection(selection, (flavor: 'casmex', environment: 'uat'));
        final s = SecureEnvSettings.fromDefines(defines, base(), 'android');
        expect(s.file.path, endsWith('/secure/casmex.uat.env'));
        expect(s.flavor, 'casmex');
        expect(s.environment, 'uat');
        expect(s.selectionFile, selection);

        // A flavor selected without an environment can't fill {environment}.
        writeEnvSelection(selection, (flavor: 'casmex', environment: ''));
        expect(
          () => SecureEnvSettings.fromDefines(defines, base(), 'android'),
          throwsA(
            isA<EnvMisconfiguredException>().having(
              (e) => e.message,
              'message',
              contains('no environment is selected'),
            ),
          ),
        );
        // A pinned flavor must match the selection.
        writeEnvSelection(selection, (flavor: 'casmex', environment: 'uat'));
        expect(
          () => SecureEnvSettings.fromDefines(
            {...defines, 'flavor': 'hamdanexchange'},
            base(),
            'android',
          ),
          throwsA(
            isA<EnvMisconfiguredException>().having(
              (e) => e.message,
              'message',
              contains('does not match'),
            ),
          ),
        );
      },
    );

    test('the selection is a build dependency and the bundle is locked', () {
      write('pubspec.yaml', 'name: app\n');
      write('secure/casmex.uat.env', 'A=1\n');
      writeEnvSelection(envSelectionUri(base()), (
        flavor: 'casmex',
        environment: 'uat',
      ));
      final result = buildSecureEnv(
        SecureEnvSettings.fromDefines(
          {'file': 'secure/{flavor}.{environment}.env'},
          base(),
          'android',
        ),
        random: Random(4),
      );
      expect(
        result.dependencies.map((u) => u.pathSegments.last),
        containsAll(['casmex.uat.env', 'secure_env_selection.yaml']),
      );
    });

    test('builds C from the env file and records dependencies', () {
      write('pubspec.yaml', 'name: app\n');
      write('config.env', 'API_URL=https://x.dev\nKEY=secret_value_42');
      write('env.schema.yaml', 'API_URL: uri\nKEY:\n  secret: true\n');
      final result = buildSecureEnv(
        SecureEnvSettings.fromDefines(
          {'schema': 'env.schema.yaml'},
          base(),
          'android',
        ),
        random: Random(3),
      );
      expect(result.keyCount, 2);
      expect(result.cSource, contains('dsi_env_g_entries'));
      expect(result.cSource, isNot(contains('secret_value_42')));
      expect(
        result.dependencies.map((u) => u.pathSegments.last),
        containsAll(['config.env', 'pubspec.yaml', 'env.schema.yaml']),
      );
    });

    test(
      'fails the build on a bad env file, schema violation or missing file',
      () {
        write('pubspec.yaml', 'name: app\n');
        write('config.env', 'API_URL=not a url\nBROKEN');
        expect(
          () => buildSecureEnv(
            SecureEnvSettings.fromDefines(<String, Object?>{}, base(), 'ios'),
          ),
          throwsA(isA<EnvParseException>()),
        );
        write('config.env', 'API_URL=not-a-url');
        write('env.schema.yaml', 'API_URL: uri\nMISSING: string\n');
        expect(
          () => buildSecureEnv(
            SecureEnvSettings.fromDefines(
              {'schema': 'env.schema.yaml'},
              base(),
              'ios',
            ),
          ),
          throwsA(
            isA<EnvSchemaException>().having(
              (e) => e.toString(),
              'message',
              allOf(
                contains('API_URL'),
                contains('MISSING'),
                isNot(contains('not-a-url')),
              ),
            ),
          ),
        );
        expect(
          () => buildSecureEnv(
            SecureEnvSettings.fromDefines({'file': 'nope.env'}, base(), 'ios'),
          ),
          throwsA(isA<EnvFileNotFoundException>()),
        );
      },
    );

    test('refuses when the secure file is also a Flutter asset', () {
      write('config.env', 'A=1');
      for (final assets in ['- config.env', '- ./', '- path: config.env']) {
        write('pubspec.yaml', 'name: app\nflutter:\n  assets:\n    $assets\n');
        expect(
          () => buildSecureEnv(
            SecureEnvSettings.fromDefines('config.env', base(), 'ios'),
          ),
          throwsA(
            isA<EnvMisconfiguredException>().having(
              (e) => e.message,
              'message',
              contains('readable text'),
            ),
          ),
          reason: assets,
        );
      }
      write('pubspec.yaml', 'name: app\nflutter:\n  assets:\n    - images/\n');
      buildSecureEnv(
        SecureEnvSettings.fromDefines('config.env', base(), 'ios'),
      );
    });
  });

  group('SecureEnv with a server key (Dart flow)', () {
    late SecureBundle bundle;
    setUp(() {
      bundle = SecureBundleBuilder().seal(
        {'API_URL': 'https://x.example', 'K': 's3cr3t'},
        secretKeys: {'K'},
        serverKek: Uint8List(32)..fillRange(0, 32, 5),
      );
    });

    test('without remote: explains what to pass', () async {
      await expectLater(
        SecureEnv.open(native: BundleNative(bundle)),
        throwsA(
          isA<EnvMisconfiguredException>().having(
            (e) => e.hint,
            'hint',
            contains('RemoteKeyConfig'),
          ),
        ),
      );
    });

    test('nonce, attestation over the request, key, open', () async {
      final native = BundleNative(bundle);
      final transport = _FakeTransport((uri, body) {
        if (uri.path.endsWith('/nonce')) return (200, {'nonce': 'N1'});
        expect(uri.toString(), 'https://srv.example/env/key');
        expect(body!['nonce'], 'N1');
        expect(body['platform'], 'test');
        expect(base64.decode(body['request']! as String), native.lastRequest);
        return (200, {'response': base64.encode(bundle.serverPart!)});
      });
      final hashes = <String>[];
      final env = await SecureEnv.open(
        native: native,
        remote: RemoteKeyConfig(
          server: Uri.parse('https://srv.example/env'),
          transport: transport,
          attestor: EnvAttestor.custom((hash) async {
            hashes.add(hash);
            return EnvAttestation(platform: 'test', token: 't');
          }),
        ),
      );
      expect(env.string('API_URL'), 'https://x.example');
      expect((await env.secret('K')).unsafeString(), 's3cr3t');
      expect(hashes, [envRequestHash(native.lastRequest!, 'N1')]);
    });

    test('a refusal becomes EnvRemoteException with the reason', () async {
      final transport = _FakeTransport(
        (uri, body) => uri.path.endsWith('/nonce')
            ? (200, {'nonce': 'N'})
            : (403, {'error': 'attestation_failed'}),
      );
      await expectLater(
        SecureEnv.open(
          native: BundleNative(bundle),
          remote: RemoteKeyConfig(
            server: Uri.parse('https://srv.example/env/'),
            transport: transport,
            attestor: EnvAttestor.custom(
              (_) async => const EnvAttestation(platform: 'p', token: 't'),
            ),
          ),
        ),
        throwsA(
          isA<EnvRemoteException>()
              .having((e) => e.statusCode, 'status', 403)
              .having((e) => e.reason, 'reason', 'attestation_failed'),
        ),
      );
    });

    test('a wrong server part fails integrity', () async {
      final transport = _FakeTransport(
        (uri, body) => uri.path.endsWith('/nonce')
            ? (200, {'nonce': 'N'})
            : (200, {'response': base64.encode(Uint8List(32))}),
      );
      await expectLater(
        SecureEnv.open(
          native: BundleNative(bundle),
          remote: RemoteKeyConfig(
            server: Uri.parse('https://srv.example/env'),
            transport: transport,
            attestor: EnvAttestor.custom(
              (_) async => const EnvAttestation(platform: 'p', token: 't'),
            ),
          ),
        ),
        throwsA(isA<EnvIntegrityException>()),
      );
    });

    test('the default transport refuses plain http to remote hosts', () async {
      await expectLater(
        EnvTransport.http().send(
          Uri.parse('http://srv.example/env/nonce'),
          null,
        ),
        throwsA(isA<EnvRemoteException>()),
      );
    });

    test('refresh needs a server and a refresh key', () async {
      final plain = SecureEnv.forTesting({'A': '1'});
      await expectLater(
        plain.refresh(),
        throwsA(isA<EnvMisconfiguredException>()),
      );
    });
  });

  group('biometric secrets, continuous guard, threat events', () {
    late DeviceSafetyClient client;
    setUp(() => client = DeviceSafety.forTesting(platform: Fakes().platform()));
    tearDown(() async {
      await client.dispose();
      DeviceSafety.resetForTesting();
    });

    SecureBundle sealBio() => SecureBundleBuilder().seal(
      {'URL': 'https://x', 'PIN_KEY': '4321', 'K': 'k'},
      secretKeys: {'K'},
      biometricKeys: {'PIN_KEY'},
      guardMask: EnvGuard.standard.mask,
    );

    test('a biometric secret asks first; cancel keeps it locked', () async {
      final prompt = _FakePrompt();
      final native = BundleNative(sealBio());
      final env = await SecureEnv.open(native: native, biometricPrompt: prompt);
      expect(env.biometricKeys, {'PIN_KEY'});
      expect(env.secretKeys, containsAll(['PIN_KEY', 'K']));
      final v = await env.secret('PIN_KEY', title: 'T', reason: 'R');
      expect(v.unsafeString(), '4321');
      expect(prompt.calls, [('T', 'R')]);
      // Plain secrets don't prompt.
      await env.secret('K');
      expect(prompt.calls, hasLength(1));

      prompt.fail = 'cancelled';
      await expectLater(
        env.secret('PIN_KEY'),
        throwsA(
          isA<EnvLockedException>().having(
            (e) => e.reason,
            'reason',
            'cancelled',
          ),
        ),
      );
      expect(native.unlocks, 1);
    });

    test(
      'the native gate refuses a biometric read without an unlock',
      () async {
        final native = BundleNative(sealBio());
        await SecureEnv.open(native: native, biometricPrompt: _FakePrompt());
        expect(native.get('PIN_KEY').code, EnvNativeCode.locked);
      },
    );

    test(
      'recheck locks the env when a fast check fires, and reports it',
      () async {
        final native = BundleNative(sealBio());
        final env = await SecureEnv.open(native: native);
        final events = <ThreatEvent>[];
        final sub = DeviceSafety.threats.listen(events.add);
        addTearDown(sub.cancel);
        expect(await env.recheck(), isTrue);
        native.signals = 1; // Frida maps
        expect(await env.recheck(), isFalse);
        expect(env.isLocked, isTrue);
        expect(
          () => env.string('URL'),
          throwsA(isA<EnvGuardRefusedException>()),
        );
        await Future<void>.delayed(Duration.zero);
        expect(events.single.type, CheckType.hooking);
        expect(events.single.detail, 'env_guard_refused');
      },
    );

    test('integrity failures are reported as tampering', () async {
      final events = <ThreatEvent>[];
      final sub = DeviceSafety.threats.listen(events.add);
      addTearDown(sub.cancel);
      final bundle = SecureBundleBuilder().seal({
        'A': '1',
      }, binding: 'com.real.app');
      await expectLater(
        SecureEnv.open(native: BundleNative(bundle), appId: 'com.fake.app'),
        throwsA(isA<EnvIntegrityException>()),
      );
      await Future<void>.delayed(Duration.zero);
      expect(events.map((e) => (e.type, e.detail)), [
        (CheckType.tampering, 'env_integrity'),
      ]);
    });
  });

  group('security levels', () {
    final base = Uri.parse('file:///x/');
    test('schema: levels, shorthand names, contradictions', () {
      final schema = EnvSchema.parse('''
A: string
B:
  secret: true
C:
  level: L3
D:
  level: server
E:
  biometric: true
''');
      expect(schema.specs['A']!.level, EnvSecurityLevel.plain);
      expect(schema.specs['B']!.level, EnvSecurityLevel.sealed);
      expect(schema.specs['C']!.level, EnvSecurityLevel.attested);
      expect(schema.specs['D']!.level, EnvSecurityLevel.serverOnly);
      expect(schema.specs['E']!.level, EnvSecurityLevel.sealed);
      expect(schema.secretKeys, {'B', 'C', 'D', 'E'});
      expect(schema.biometricKeys, {'E'});
      expect(
        () => EnvSchema.parse('X:\n  level: L1\n  secret: true\n'),
        throwsA(isA<EnvSchemaException>()),
      );
      expect(
        () => EnvSchema.parse('X:\n  level: L9\n'),
        throwsA(isA<EnvSchemaException>()),
      );
    });

    test('an L4 key in the app config is an error; absent is fine', () {
      final schema = EnvSchema.parse('MASTER:\n  level: L4\n');
      expect(schema.validate({}).where((i) => i.isError), isEmpty);
      final issues = schema.validate({'MASTER': 'x'});
      expect(issues.single.message, contains('L4'));
      expect(issues.single.message, isNot(contains('x\'')));
    });

    test('the build refuses L3 keys without the server tier, and L4 keys', () {
      final dir = Directory.systemTemp.createTempSync('lvl');
      addTearDown(() => dir.deleteSync(recursive: true));
      File('${dir.path}/a.env').writeAsStringSync('PAY=1\n');
      File('${dir.path}/s.yaml').writeAsStringSync('PAY:\n  level: L3\n');
      final settings = SecureEnvSettings.fromDefines(
        {'file': 'a.env', 'schema': 's.yaml'},
        dir.uri,
        'android',
      );
      expect(
        () => buildSecureEnv(settings),
        throwsA(
          isA<EnvMisconfiguredException>().having(
            (e) => e.message,
            'm',
            contains('L3'),
          ),
        ),
      );
      File('${dir.path}/s.yaml').writeAsStringSync('PAY:\n  level: L4\n');
      expect(
        () => buildSecureEnv(settings),
        throwsA(isA<EnvSchemaException>()),
      );
      expect(base, isNotNull);
    });

    test('biometric keys get their own manifest marker', () {
      final b = SecureBundleBuilder().seal({'P': '1'}, biometricKeys: {'P'});
      expect(b.read(envManifestName), 'b:P');
    });
  });
}

class _Unconfigured implements SecureEnvNative {
  @override
  int info() => 0;
  @override
  ({int code, int fired}) open(int guardMask, Uint8List binding) =>
      (code: -1, fired: 0);
  @override
  EnvNativeValue get(String name) =>
      (code: -1, flags: 0, fired: 0, value: null);
  @override
  void close() {}
  @override
  ({int code, Uint8List? request}) remoteBegin() => (code: -1, request: null);
  @override
  ({int code, int fired}) remoteOpen(int m, Uint8List b, Uint8List r) =>
      (code: -1, fired: 0);
  @override
  int refreshApply(Uint8List response) => -1;
  @override
  int unlock(int seconds) => -1;
  @override
  int checkSignals(int mask) => 0;
}

typedef _Handler = (int, Map<String, Object?>) Function(
  Uri uri,
  Map<String, Object?>? body,
);

final class _FakeTransport implements EnvTransport {
  _FakeTransport(this.handler);
  final _Handler handler;

  @override
  Future<(int, Map<String, Object?>)> send(
    Uri uri,
    Map<String, Object?>? body,
  ) async => handler(uri, body);
}

final class _FakePrompt implements EnvBiometricPrompt {
  final List<(String, String)> calls = [];
  String? fail;

  @override
  Future<void> confirm({required String title, required String reason}) async {
    if (fail case final f?) throw EnvLockedException('no', reason: f);
    calls.add((title, reason));
  }

  @override
  Future<void> reset() async {}
}

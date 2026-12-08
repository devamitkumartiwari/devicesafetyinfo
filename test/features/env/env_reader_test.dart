import 'dart:convert';
import 'dart:isolate';

import 'package:device_safety_info/env.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

enum Mode { light, dark }

/// Serves assets from memory.
class MemoryBundle extends CachingAssetBundle {
  MemoryBundle(this.files);
  final Map<String, List<int>> files;

  @override
  Future<ByteData> load(String key) async {
    final bytes = files[key];
    if (bytes == null) throw Exception('Unable to load asset: $key');
    return ByteData.sublistView(Uint8List.fromList(bytes));
  }
}

MemoryBundle bundleOf(Map<String, String> files) =>
    MemoryBundle({for (final e in files.entries) e.key: utf8.encode(e.value)});

void main() {
  group('typed getters', () {
    final env = Env.fromString('''
NAME=demo
COUNT=42
HEX=0x1F
RATIO=1.5
ON=Yes
OFF=off
URL=https://api.example.com/v1
BAD_URL=api.example.com
MODE=DARK
JSON='{"a": [1, 2]}'
''');

    test('string, integer, decimal, boolean', () {
      expect(env.string('NAME'), 'demo');
      expect(env.integer('COUNT'), 42);
      expect(env.integer('HEX'), 31);
      expect(env.decimal('RATIO'), 1.5);
      expect(env.boolean('ON'), isTrue);
      expect(env.boolean('OFF'), isFalse);
    });

    test('uri, enumOf, json', () {
      expect(env.uri('URL').host, 'api.example.com');
      expect(env.enumOf('MODE', Mode.values), Mode.dark);
      expect(env.json('JSON'), {
        'a': [1, 2],
      });
    });

    test('fallbacks apply only to missing keys', () {
      expect(env.integer('MISSING', fallback: 7), 7);
      expect(env.string('MISSING', fallback: 'x'), 'x');
      expect(
        () => env.integer('NAME', fallback: 7),
        throwsA(isA<EnvTypeException>()),
      );
    });

    test('type errors name the key, never the value', () {
      for (final read in <void Function()>[
        () => env.integer('NAME'),
        () => env.decimal('NAME'),
        () => env.boolean('NAME'),
        () => env.uri('BAD_URL'),
        () => env.enumOf('NAME', Mode.values),
        () => env.json('NAME'),
      ]) {
        expect(
          read,
          throwsA(
            isA<EnvTypeException>().having(
              (e) => e.toString(),
              'message',
              allOf(
                anyOf(contains('NAME'), contains('BAD_URL')),
                isNot(contains('demo')),
              ),
            ),
          ),
        );
      }
    });

    test('missing keys suggest close matches', () {
      expect(
        () => env.string('NAEM'),
        throwsA(
          isA<EnvMissingKeysException>().having(
            (e) => e.toString(),
            'message',
            contains('did you mean NAME?'),
          ),
        ),
      );
      expect(
        () => env.string('count'),
        throwsA(
          isA<EnvMissingKeysException>().having(
            (e) => e.suggestions,
            'suggestions',
            {'count': 'COUNT'},
          ),
        ),
      );
    });

    test('requireAll lists every missing key at once', () {
      expect(
        () => env.requireAll(['NAME', 'A', 'B']),
        throwsA(
          isA<EnvMissingKeysException>().having((e) => e.keys, 'keys', [
            'A',
            'B',
          ]),
        ),
      );
      env.requireAll(['NAME', 'COUNT']);
    });

    test('maybe, has, keys', () {
      expect(env.maybe('NAME'), 'demo');
      expect(env.maybe('NOPE'), isNull);
      expect(env.has('COUNT'), isTrue);
      expect(env.keys, contains('URL'));
      expect(env.toString(), isNot(contains('demo')));
    });
  });

  group('layered sources', () {
    final bundle = bundleOf({
      'config.env': 'HOST=prod.example.com\nURL=https://\$HOST\nLEVEL=info',
      'config.staging.env': 'HOST=staging.example.com',
      'extra.env': 'LEVEL=debug',
    });

    test(
      'profile file overrides base, and references see the final values',
      () async {
        final env = await Env.load(profile: 'staging', bundle: bundle);
        expect(env.string('URL'), 'https://staging.example.com');
        expect(env.originOf('HOST'), 'config.staging.env');
        expect(env.originOf('URL'), 'config.env');
      },
    );

    test('order: base < profile < overrides < mergeWith', () async {
      final env = await Env.load(
        profile: 'staging',
        overrides: ['extra.env'],
        mergeWith: {'HOST': 'local'},
        bundle: bundle,
      );
      expect(env.string('LEVEL'), 'debug');
      expect(env.string('HOST'), 'local');
      expect(env.string('URL'), 'https://local');
      expect(env.originOf('HOST'), 'mergeWith');
    });

    test('a missing profile file is fine', () async {
      final env = await Env.load(profile: 'qa', bundle: bundle);
      expect(env.string('HOST'), 'prod.example.com');
    });

    test('a missing base asset explains the fix', () async {
      await expectLater(
        Env.load(asset: '.env', bundle: bundle),
        throwsA(
          isA<EnvFileNotFoundException>().having(
            (e) => e.hint,
            'hint',
            allOf(contains('flutter: assets'), contains('rename')),
          ),
        ),
      );
      final env = await Env.load(
        asset: 'none.env',
        optional: true,
        bundle: bundle,
      );
      expect(env.keys, isEmpty);
    });

    test('map values are literal', () async {
      final env = await Env.fromSources([
        const EnvSource.text('A=1'),
        const EnvSource.map({'B': r'${A}'}),
      ]);
      expect(env.string('B'), r'${A}');
    });

    test('invalid UTF-8 is reported with its line', () async {
      final bad = MemoryBundle({
        'config.env': [...utf8.encode('A=1\nB='), 0xFF, 0xFE],
      });
      await expectLater(
        Env.load(bundle: bad),
        throwsA(
          isA<EnvParseException>().having(
            (e) => e.issues.single.location,
            'location',
            'config.env:2',
          ),
        ),
      );
    });

    test('profileFileName', () {
      expect(Env.profileFileName('config.env', 'prod'), 'config.prod.env');
      expect(Env.profileFileName('assets/app.env', 'qa'), 'assets/app.qa.env');
      expect(Env.profileFileName('env', 'qa'), 'env.qa');
      expect(Env.profileFileName('.env', 'qa'), '.env.qa');
      expect(Env.profileFileName('a.b/env', 'qa'), 'a.b/env.qa');
    });
  });

  group('AppEnv', () {
    tearDown(AppEnv.reset);

    test('throws a helpful error before init', () {
      expect(
        () => AppEnv.string('A'),
        throwsA(
          isA<EnvNotInitializedException>().having(
            (e) => e.hint,
            'hint',
            contains('AppEnv.init()'),
          ),
        ),
      );
    });

    test('forTesting and getters', () async {
      AppEnv.forTesting({'A': '1', 'URL': 'https://x.dev'});
      expect(AppEnv.integer('A'), 1);
      expect(AppEnv.uri('URL').host, 'x.dev');
      final secret = await AppEnv.secret('A');
      expect(secret.unsafeString(), '1');
    });

    test('init loads config.env', () async {
      await AppEnv.init(bundle: bundleOf({'config.env': 'A=from-asset'}));
      expect(AppEnv.isInitialized, isTrue);
      expect(AppEnv.string('A'), 'from-asset');
    });

    test('use installs any reader', () {
      AppEnv.use(Env.fromString('B=2'));
      expect(AppEnv.integer('B'), 2);
    });
  });

  group('SecretValue', () {
    test('redacted, usable, comparable, wiped on dispose', () {
      final s = SecretValue.fromString('hunter2');
      expect(s.toString(), 'SecretValue(***)');
      expect('$s', isNot(contains('hunter2')));
      expect(s.use((b) => utf8.decode(b)), 'hunter2');
      expect(s.matches(utf8.encode('hunter2')), isTrue);
      expect(s.matches(utf8.encode('hunter3')), isFalse);
      expect(s.matches(utf8.encode('short')), isFalse);

      late Uint8List leaked;
      s.use((b) => leaked = b);
      s.dispose();
      expect(leaked.every((b) => b == 0), isTrue);
      expect(s.isDisposed, isTrue);
      expect(() => s.use((b) => b), throwsStateError);
      s.dispose(); // idempotent
    });
  });

  test('the parser works in a background isolate', () async {
    final value = await Isolate.run(
      () => Env.fromString('A=1\nB=\${A}2').string('B'),
    );
    expect(value, '12');
  });
}

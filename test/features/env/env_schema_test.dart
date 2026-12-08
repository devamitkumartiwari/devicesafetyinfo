import 'package:device_safety_info/env.dart';
import 'package:flutter_test/flutter_test.dart';

const _schema = '''
API_URL: uri
TIMEOUT:
  type: int
  required: false
RATIO: double
DEBUG: bool
THEME:
  type: enum
  values: [light, dark]
EXTRA: json
MAPS_KEY:
  secret: true
  pattern: 'AIza[0-9A-Za-z_-]{6}'
  description: Maps SDK key
''';

void main() {
  final schema = EnvSchema.parse(_schema, source: 'env.schema.yaml');

  test('parses shorthand and full specs', () {
    expect(schema.specs.keys, [
      'API_URL',
      'TIMEOUT',
      'RATIO',
      'DEBUG',
      'THEME',
      'EXTRA',
      'MAPS_KEY',
    ]);
    expect(schema.specs['API_URL']!.type, EnvValueType.uri);
    expect(schema.specs['TIMEOUT']!.required, isFalse);
    expect(schema.specs['THEME']!.values, ['light', 'dark']);
    expect(schema.secretKeys, {'MAPS_KEY'});
    expect(schema.specs['MAPS_KEY']!.line, 11);
  });

  const good = {
    'API_URL': 'https://x.dev',
    'RATIO': '0.5',
    'DEBUG': 'off',
    'THEME': 'Dark',
    'EXTRA': '{"a":1}',
    'MAPS_KEY': 'AIzaABC_12',
  };

  test('valid values pass', () {
    expect(schema.validate(good), isEmpty);
  });

  test('every problem is reported, without values', () {
    final issues = schema.validate({
      'API_URL': 'internal.host.lan',
      'TIMEOUT': 'soon',
      'DEBUG': 'maybe',
      'THEME': 'blue',
      'EXTRA': '{oops',
      'MAPS_KEY': 'wrong-key-value',
      'UNKNOWN': '1',
    });
    final text = issues.join('\n');
    expect(issues.where((i) => i.isError).map((i) => i.message), [
      contains('API_URL is not a valid absolute URI'),
      contains('TIMEOUT is not a valid int'),
      contains('Missing required key RATIO'),
      contains('DEBUG is not a valid bool'),
      contains('THEME is not a valid choice'),
      contains('EXTRA is not a valid JSON value'),
      contains('MAPS_KEY does not match its pattern'),
    ]);
    expect(
      issues.where((i) => !i.isError).single.message,
      contains('UNKNOWN is not declared'),
    );
    for (final secret in [
      'internal.host.lan',
      'soon',
      'wrong-key-value',
      'oops',
    ]) {
      expect(text, isNot(contains(secret)));
    }
  });

  test('bad schemas are rejected with every problem listed', () {
    expect(
      () => EnvSchema.parse(
        'A: colour\nB:\n  type: enum\nC:\n  secret: sure\n  colour: red\nD:\n  pattern: "("',
      ),
      throwsA(
        isA<EnvSchemaException>().having(
          (e) => e.issues.map((i) => i.message).join('\n'),
          'messages',
          allOf(
            contains('Unknown type "colour" for A'),
            contains('B is an enum but has no "values"'),
            contains('"secret" for C must be true or false'),
            contains('Unknown option "colour" for C'),
            contains('pattern for D is not a valid regular expression'),
          ),
        ),
      ),
    );
    expect(
      () => EnvSchema.parse('- a\n- b'),
      throwsA(isA<EnvSchemaException>()),
    );
    expect(
      () => EnvSchema.parse('a: [unclosed'),
      throwsA(isA<EnvSchemaException>()),
    );
    expect(EnvSchema.parse('').specs, isEmpty);
  });

  group('plain mode with a schema', () {
    tearDown(() => Env.debugAssumeRelease = false);

    test(
      'strict load throws on violations; lenient load reports them',
      () async {
        await expectLater(
          Env.fromSources([const EnvSource.text('API_URL=x')], schema: schema),
          throwsA(isA<EnvSchemaException>()),
        );
        final env = await Env.fromSources(
          [const EnvSource.text('API_URL=x')],
          schema: schema,
          strict: false,
        );
        expect(env.issues.where((i) => i.isError), isNotEmpty);
      },
    );

    test(
      'release safety net: secrets may not come from plain config',
      () async {
        Env.debugAssumeRelease = true;
        final text = good.entries
            .map((e) => "${e.key}='${e.value}'")
            .join('\n');
        await expectLater(
          Env.fromSources([EnvSource.text(text)], schema: schema),
          throwsA(
            isA<EnvMisconfiguredException>().having(
              (e) => e.toString(),
              'message',
              allOf(
                contains('MAPS_KEY'),
                contains('secure env'),
                isNot(contains('AIza')),
              ),
            ),
          ),
        );
        final env = await Env.fromSources(
          [EnvSource.text(text)],
          schema: schema,
          allowPlainSecretsInRelease: true,
        );
        expect(env.string('MAPS_KEY'), 'AIzaABC_12');
      },
    );
  });
}

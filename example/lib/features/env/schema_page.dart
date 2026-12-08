import 'package:device_safety_info/env.dart';
import 'package:material_ui/material_ui.dart';

import '../../common/demo_scaffold.dart';
import 'env_demo.dart';

/// Schema checks: types, required keys, patterns, levels, and typo suggestions.
class SchemaPage extends StatefulWidget {
  const SchemaPage({super.key});

  @override
  State<SchemaPage> createState() => _SchemaPageState();
}

class _SchemaPageState extends State<SchemaPage> with StatusMessage {
  Future<void> _strict() => run(
    () => guarded(() async {
      await Env.load(schemaAsset: 'env.schema.yaml');
      return 'Valid.';
    }),
  );

  Future<void> _lenient() => run(
    () => guarded(() async {
      final env = await Env.load(
        schemaAsset: 'env.schema.yaml',
        strict: false,
        mergeWith: const {'THEME': 'blue'},
      );
      return 'Loaded with ${env.issues.length} issue(s):\n'
          '${env.issues.map((i) => '• $i').join('\n')}';
    }),
  );

  Future<void> _typo() => run(
    () => guarded(() async {
      final env = await Env.load();
      return env.string('API_URI');
    }),
  );

  Future<void> _levels() => run(
    () => guarded(() async {
      final schema = await Env.loadSchemaAsset('env.schema.yaml');
      return [
        for (final level in EnvSecurityLevel.values)
          '${level.label} ${level.name}: ${schema.keysAt(level).join(', ')}',
      ].join('\n');
    }),
  );

  @override
  Widget build(BuildContext context) {
    return DemoScaffold(
      title: 'Schema & typed keys',
      about:
          'env.schema.yaml says what each key must be. In secure mode the build fails on a '
          'problem; in plain mode loading reports it with the file and line. The example '
          'schema expects DEMO_VAULT_PIN, which config.env lacks, so the strict load fails.',
      platforms: 'Everywhere',
      code: '''
# env.schema.yaml
API_URL: uri
THEME: { type: enum, values: [light, dark] }
DEMO_PAYMENT_KEY: { secret: true, pattern: 'sk_demo_[A-Za-z0-9_]+' }
PAYMENTS_SECRET: { level: L4 }        # must never be in the app

await Env.load(schemaAsset: 'env.schema.yaml');

# Typed key names, so a typo is a compile error:
dart run device_safety_info:env gen   # → lib/env_keys.g.dart: EnvKeys.apiUrl''',
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton(onPressed: _strict, child: const Text('Strict load')),
            OutlinedButton(
              onPressed: _lenient,
              child: const Text('Lenient + THEME=blue'),
            ),
            OutlinedButton(
              onPressed: _typo,
              child: const Text("Read 'API_URI' (typo)"),
            ),
            OutlinedButton(
              onPressed: _levels,
              child: const Text('Keys by level'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        statusText(),
      ],
    );
  }
}

import 'package:device_safety_info/env.dart';
import 'package:material_ui/material_ui.dart';

import '../../common/demo_scaffold.dart';
import 'env_demo.dart';

/// Every error says what went wrong, where, and how to fix it, and never contains a value.
class ErrorsPage extends StatefulWidget {
  const ErrorsPage({super.key});

  @override
  State<ErrorsPage> createState() => _ErrorsPageState();
}

class _ErrorsPageState extends State<ErrorsPage> with StatusMessage {
  late final Map<String, Future<Object?> Function()> _cases = {
    'File not found': () => Env.load(asset: 'missing.env'),
    'Parse error': () async =>
        Env.fromString('API_URL https://x\nA="open', strict: true),
    'Missing keys': () async =>
        Env.forTesting({}).requireAll(['API_URL', 'THEME']),
    'Wrong type': () async =>
        Env.forTesting({'TIMEOUT_SECONDS': 'soon'}).integer('TIMEOUT_SECONDS'),
    'Schema': () => Env.fromSources(
      const [EnvSource.text('PORT=http', label: 'demo.env')],
      schema: EnvSchema.parse('PORT: int', source: 'demo.schema.yaml'),
      strict: true,
    ),
    'Not initialized': () async {
      final previous = AppEnv.isInitialized ? AppEnv.instance : null;
      AppEnv.reset();
      try {
        return AppEnv.string('API_URL');
      } finally {
        if (previous != null) AppEnv.use(previous);
      }
    },
    'Secret read as text': () async => SecureEnv.forTesting(
      const {'PAY_KEY': 'x'},
      secretKeys: const {'PAY_KEY'},
    ).string('PAY_KEY'),
    'Server unreachable': () => RemoteKeyConfig(
      server: Uri.parse('http://localhost:9/env'),
      attestor: EnvAttestor.custom(
        (h) async => EnvAttestation(platform: 'android', token: 'demo:$h'),
      ),
    ).call('PAYMENTS'),
  };

  @override
  Widget build(BuildContext context) {
    return DemoScaffold(
      title: 'Errors',
      about:
          'Each button causes a real error. All of them are EnvException subtypes, so one '
          'catch handles config problems. EnvGuardRefusedException, EnvIntegrityException and '
          'EnvLockedException appear on the Tamper guard, Server key and Biometric pages.',
      platforms: 'Everywhere',
      code: '''
try {
  await AppEnv.init();
} on EnvException catch (e) {
  print(e.message);   // what went wrong (and where)
  print(e.hint);      // how to fix it
}''',
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final MapEntry(:key, :value) in _cases.entries)
              OutlinedButton(
                onPressed: () => run(
                  () => guarded(() async => 'No error: ${await value()}'),
                ),
                child: Text(key),
              ),
          ],
        ),
        const SizedBox(height: 12),
        statusText(),
      ],
    );
  }
}

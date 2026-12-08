import 'package:device_safety_info/env.dart';
import 'package:material_ui/material_ui.dart';

import '../../common/demo_scaffold.dart';
import 'env_demo.dart';

enum _Theme { light, dark }

/// Typed getters, fallbacks, maybe/has/requireAll: the same code in every mode.
class PlainEnvPage extends StatefulWidget {
  const PlainEnvPage({super.key});

  @override
  State<PlainEnvPage> createState() => _PlainEnvPageState();
}

class _PlainEnvPageState extends State<PlainEnvPage> with StatusMessage {
  List<(String, String)> rows = const [];

  Future<void> _read() => run(
    () => guarded(() async {
      final env = await openEnv(envMode.value);
      AppEnv.use(env); // what AppEnv.init() does for you
      env.requireAll(['API_URL', 'THEME']);
      setState(
        () => rows = [
          ('string', AppEnv.string('API_URL')),
          ('integer', '${AppEnv.integer('TIMEOUT_SECONDS', fallback: 15)}'),
          ('decimal', '${AppEnv.decimal('RETRY_FACTOR', fallback: 2.0)}'),
          ('boolean', '${AppEnv.boolean('FEATURE_CHAT', fallback: false)}'),
          (
            'uri',
            '${AppEnv.uri('STATUS_URL', fallback: Uri.parse('https://fallback.example'))}',
          ),
          ('enumOf', '${AppEnv.enumOf('THEME', _Theme.values)}'),
          (
            'json',
            '${AppEnv.json('LIMITS', fallback: const {'upload_mb': 10})}',
          ),
          ('maybe', '${AppEnv.maybe('NOT_SET')}'),
          (
            'has',
            'API_URL: ${AppEnv.has('API_URL')}, NOT_SET: ${AppEnv.has('NOT_SET')}',
          ),
          ('keys', env.keys.join(', ')),
        ],
      );
      return 'Loaded ${env.keys.length} readable keys (${envMode.value.label} mode).';
    }),
  );

  @override
  Widget build(BuildContext context) {
    return DemoScaffold(
      title: 'Read config',
      about:
          'One line to load, typed getters to read. The same code works in plain and secure '
          'mode: switching is a pubspec change, not a code change.',
      platforms: 'Plain: everywhere. Secure: Android and iOS',
      code: '''
await AppEnv.init();                    // secure if built with secure_env, else config.env
final url = AppEnv.uri('API_URL');
final timeout = AppEnv.integer('TIMEOUT_SECONDS', fallback: 15);
final chat = AppEnv.boolean('FEATURE_CHAT', fallback: false);   // true/false/1/0/yes/no
final theme = AppEnv.enumOf('THEME', AppTheme.values);
AppEnv.requireAll(['API_URL', 'THEME']); // lists every missing key at once''',
      children: [
        const EnvModeBar(),
        FilledButton.icon(
          key: const ValueKey('env_read'),
          onPressed: _read,
          icon: const Icon(Icons.play_arrow),
          label: const Text('Load and read'),
        ),
        const SizedBox(height: 12),
        statusText(),
        if (rows.isNotEmpty) EnvTable(rows),
      ],
    );
  }
}

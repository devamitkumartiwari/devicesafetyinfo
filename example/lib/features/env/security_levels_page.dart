import 'package:device_safety_info/env.dart';
import 'package:material_ui/material_ui.dart';

import '../../common/demo_scaffold.dart';
import 'env_demo.dart';

/// One key at each level, from readable config to a secret the app never holds.
class SecurityLevelsPage extends StatefulWidget {
  const SecurityLevelsPage({super.key});

  @override
  State<SecurityLevelsPage> createState() => _SecurityLevelsPageState();
}

class _SecurityLevelsPageState extends State<SecurityLevelsPage>
    with StatusMessage {
  final Map<EnvSecurityLevel, String> _results = {};

  Future<void> _try(EnvSecurityLevel level) async {
    final text = await guarded(() async {
      switch (level) {
        case EnvSecurityLevel.plain:
          return 'API_URL = ${(await Env.load()).string('API_URL')}';
        case EnvSecurityLevel.sealed:
          final key = await (await SecureEnv.open()).secret('DEMO_PAYMENT_KEY');
          try {
            return 'DEMO_PAYMENT_KEY = ${key.use((b) => mask(String.fromCharCodes(b)))}';
          } finally {
            key.dispose();
          }
        case EnvSecurityLevel.attested:
          final env = await openEnv(EnvDemoMode.server);
          return 'Key released by the server; API_URL = ${env.string('API_URL')}';
        case EnvSecurityLevel.serverOnly:
          final remote = demoRemote();
          if (remote == null) {
            throw const EnvMisconfiguredException('No demo server set.');
          }
          final r = await remote.call(
            'PAYMENTS',
            path: '/v1/charges',
            body: {'amount': 500},
          );
          return 'HTTP ${r.statusCode}: ${r.text}\n(PAYMENTS_SECRET stayed on the server)';
      }
    });
    if (mounted) setState(() => _results[level] = text);
  }

  static const _about = {
    EnvSecurityLevel.plain: 'Readable asset. Public config: URLs, flags.',
    EnvSecurityLevel.sealed:
        'Encrypted in the native library. Restricted client keys.',
    EnvSecurityLevel.attested:
        'Key released by your server to attested installs only.',
    EnvSecurityLevel.serverOnly:
        'Never shipped. The server uses it for the app (AppEnv.call).',
  };

  @override
  Widget build(BuildContext context) {
    return DemoScaffold(
      title: 'Security levels',
      about:
          'Choose per key: if losing it would hurt, use L3; if it must never leak, use L4. An '
          'L4 value cannot be taken from the app because it is not in it. The build fails if '
          'an L4 key appears in the app\'s env file.',
      code: '''
# env.schema.yaml
API_URL:          { level: L1 }
MAPS_KEY:         { level: L2 }          # = secret: true
PARTNER_KEY:      { level: L3 }          # needs remote: in pubspec
PAYMENTS_SECRET:  { level: L4 }          # only on your server

final r = await AppEnv.call('PAYMENTS', path: '/v1/charges', body: {'amount': 500});''',
      children: [
        for (final level in EnvSecurityLevel.values)
          Card(
            child: ListTile(
              title: Text('${level.label} · ${level.name}'),
              subtitle: Text([_about[level]!, ?_results[level]].join('\n\n')),
              isThreeLine: true,
              trailing: IconButton(
                icon: const Icon(Icons.play_arrow),
                onPressed: () => _try(level),
              ),
            ),
          ),
      ],
    );
  }
}

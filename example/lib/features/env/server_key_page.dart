import 'package:device_safety_info/env.dart';
import 'package:material_ui/material_ui.dart';

import '../../common/demo_scaffold.dart';
import 'env_demo.dart';

/// L3: the build can't be decrypted until your server releases its key to an attested install.
class ServerKeyPage extends StatefulWidget {
  const ServerKeyPage({super.key});

  @override
  State<ServerKeyPage> createState() => _ServerKeyPageState();
}

class _ServerKeyPageState extends State<ServerKeyPage> with StatusMessage {
  Future<void> _open() => run(
    () => guarded(() async {
      final watch = Stopwatch()..start();
      final env = await openEnv(EnvDemoMode.server);
      return 'Server released the key in ${watch.elapsedMilliseconds} ms.\n'
          'API_URL: ${env.string('API_URL')}';
    }),
  );

  Future<void> _offline() => run(
    () => guarded(() async {
      await SecureEnv.open();
      return 'Opened without a server: this build is not sealed with a server key (L2). '
          'Build with remote: seal_file / kek_file to try L3.';
    }),
  );

  @override
  Widget build(BuildContext context) {
    return DemoScaffold(
      title: 'Server key (L3)',
      about:
          'The app holds only a wrapped key part. On open it makes a one-time key pair, gets a '
          'Play Integrity / App Attest token bound to the request, and your server releases '
          'the part sealed to that key pair. A copied, modified or rooted app gets nothing.',
      code: '''
# pubspec.yaml (CI writes the seal: dart run device_safety_info:env seal ...)
secure_env: { file: secrets/app.env, remote: { seal_file: /tmp/ci/env.seal } }

await AppEnv.init(
  remote: RemoteKeyConfig(
    server: Uri.parse('https://api.example.com/env'),
    attestor: Platform.isAndroid
        ? EnvAttestor.playIntegrity(DeviceSafety.integrity, cloudProjectNumber: 123)
        : EnvAttestor.appAttest(DeviceSafety.integrity),
  ),
);''',
      children: [
        Card(
          child: ListTile(
            leading: const Icon(Icons.dns_outlined),
            title: Text(envServer.isEmpty ? 'No demo server set' : envServer),
            subtitle: const Text(
              'Run example/server_dart with DSI_ENV_DEMO=1, then '
              '--dart-define=ENV_SERVER=http://10.0.2.2:8787/env',
            ),
          ),
        ),
        Wrap(
          spacing: 8,
          children: [
            FilledButton(
              onPressed: _open,
              child: const Text('Open via server'),
            ),
            OutlinedButton(
              onPressed: _offline,
              child: const Text('Open without server'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        statusText(),
      ],
    );
  }
}

import 'package:device_safety_info/env.dart';
import 'package:material_ui/material_ui.dart';

import '../../common/demo_scaffold.dart';
import 'env_demo.dart';

/// Secure mode: non-secret keys read like plain config; secrets only as a wipeable SecretValue.
class SecureEnvPage extends StatefulWidget {
  const SecureEnvPage({super.key});

  @override
  State<SecureEnvPage> createState() => _SecureEnvPageState();
}

class _SecureEnvPageState extends State<SecureEnvPage> with StatusMessage {
  EnvGuard _guard = EnvGuard.standard;
  List<(String, String)> rows = const [];

  Future<void> _open() => run(
    () => guarded(() async {
      final mode = envMode.value == EnvDemoMode.plain
          ? EnvDemoMode.secure
          : envMode.value;
      final env = await openEnv(mode, guard: _guard) as SecureEnv;
      final key = await env.secret('DEMO_PAYMENT_KEY');
      String shown;
      try {
        shown = key.use((bytes) => mask(String.fromCharCodes(bytes)));
      } finally {
        key.dispose();
      }
      String plainRead;
      try {
        plainRead = env.string('DEMO_PAYMENT_KEY');
      } on EnvMisconfiguredException catch (e) {
        plainRead = 'refused: ${e.message}';
      }
      setState(
        () => rows = [
          ('API_URL', env.string('API_URL')),
          ('readable keys', env.keys.join(', ')),
          ('secret keys', env.secretKeys.join(', ')),
          ('biometric keys', env.biometricKeys.join(', ')),
          ('secret (masked)', shown),
          ('toString()', '$key'),
          ('after dispose()', 'isDisposed: ${key.isDisposed}'),
          ("string('DEMO_PAYMENT_KEY')", plainRead),
        ],
      );
      return 'Opened ${mode.label} with guard ${_guard.name}.';
    }),
  );

  @override
  Widget build(BuildContext context) {
    return DemoScaffold(
      title: 'Secure config',
      about:
          'secrets/app.env is encrypted into the native library at build time; the file never '
          'ships. Each value is decrypted only when read, after native checks for hooking and '
          'debuggers. Secrets come back as a SecretValue you dispose.',
      code: '''
# pubspec.yaml
hooks: { user_defines: { device_safety_info: { secure_env: { file: secrets/app.env } } } }

final env = await SecureEnv.open(guard: EnvGuard.standard);
final key = await env.secret('DEMO_PAYMENT_KEY');
try {
  key.use((bytes) => client.authorize(bytes));
} finally {
  key.dispose();                       // zeroes the bytes
}''',
      children: [
        const EnvModeBar(modes: [EnvDemoMode.secure, EnvDemoMode.server]),
        SegmentedButton<EnvGuard>(
          segments: [
            for (final g in EnvGuard.values)
              ButtonSegment(value: g, label: Text(g.name)),
          ],
          selected: {_guard},
          onSelectionChanged: (s) => setState(() => _guard = s.single),
        ),
        const SizedBox(height: 8),
        FilledButton(
          key: const ValueKey('env_secure_open'),
          onPressed: _open,
          child: const Text('Open and read'),
        ),
        const SizedBox(height: 12),
        statusText(),
        if (rows.isNotEmpty) EnvTable(rows),
      ],
    );
  }
}

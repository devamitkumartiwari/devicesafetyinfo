import 'package:device_safety_info/env.dart';
import 'package:material_ui/material_ui.dart';

import '../../common/demo_scaffold.dart';
import 'env_demo.dart';

/// A `biometric: true` secret: the user confirms with Face ID / fingerprint before each read.
class BiometricSecretPage extends StatefulWidget {
  const BiometricSecretPage({super.key});

  @override
  State<BiometricSecretPage> createState() => _BiometricSecretPageState();
}

class _BiometricSecretPageState extends State<BiometricSecretPage>
    with StatusMessage {
  Future<void> _read() => run(
    () => guarded(() async {
      final env = await SecureEnv.open();
      final pin = await env.secret(
        'DEMO_VAULT_PIN',
        title: 'Show vault PIN',
        reason: 'Confirm it\'s you to read the demo PIN',
      );
      try {
        return 'Unlocked: ${pin.use((b) => mask(String.fromCharCodes(b)))} '
            '(fingerprint ${pin.use(fingerprint)}). The unlock was single-use.';
      } finally {
        pin.dispose();
      }
    }),
  );

  @override
  Widget build(BuildContext context) {
    return DemoScaffold(
      title: 'Biometric secret',
      about:
          'Mark a key "biometric: true" in the schema. Reading it shows the system prompt; '
          'native code then allows exactly one decryption within 30 s. Cancel to see '
          'EnvLockedException. This proves the user is present; it is not a separate key.',
      code: '''
# env.schema.yaml
DEMO_VAULT_PIN: { biometric: true }

try {
  final pin = await AppEnv.secret('DEMO_VAULT_PIN', reason: 'Show your PIN');
} on EnvLockedException {
  // cancelled, no biometrics enrolled, or locked out
}''',
      children: [
        FilledButton.icon(
          key: const ValueKey('env_biometric_read'),
          onPressed: _read,
          icon: const Icon(Icons.fingerprint),
          label: const Text('Read DEMO_VAULT_PIN'),
        ),
        const SizedBox(height: 12),
        statusText(),
      ],
    );
  }
}

import 'package:device_safety_info/env.dart';
import 'package:material_ui/material_ui.dart';

import 'biometric_secret_page.dart';
import 'env_demo.dart';
import 'errors_page.dart';
import 'isolate_page.dart';
import 'native_access_page.dart';
import 'parser_playground_page.dart';
import 'plain_env_page.dart';
import 'profiles_page.dart';
import 'remote_refresh_page.dart';
import 'schema_page.dart';
import 'secure_env_page.dart';
import 'security_levels_page.dart';
import 'server_key_page.dart';
import 'tamper_guard_page.dart';

/// One env demo.
typedef EnvDemo = ({String id, String title, String subtitle, Widget page});

/// Every env demo.
const List<EnvDemo> envDemos = [
  (
    id: 'read',
    title: 'Read config',
    subtitle: 'Typed getters, same code in every mode',
    page: PlainEnvPage(),
  ),
  (
    id: 'playground',
    title: 'Parser playground',
    subtitle: 'Type env text, see values or errors',
    page: ParserPlaygroundPage(),
  ),
  (
    id: 'profiles',
    title: 'Profiles & layers',
    subtitle: 'staging/prod files, mergeWith, origins',
    page: ProfilesPage(),
  ),
  (
    id: 'schema',
    title: 'Schema & typed keys',
    subtitle: 'Types, required, patterns, typos',
    page: SchemaPage(),
  ),
  (
    id: 'secure',
    title: 'Secure config',
    subtitle: 'Encrypted values, SecretValue',
    page: SecureEnvPage(),
  ),
  (
    id: 'guard',
    title: 'Tamper guard',
    subtitle: 'Native checks before decrypting',
    page: TamperGuardPage(),
  ),
  (
    id: 'biometric',
    title: 'Biometric secret',
    subtitle: 'Face ID / fingerprint per read',
    page: BiometricSecretPage(),
  ),
  (
    id: 'server',
    title: 'Server key (L3)',
    subtitle: 'Key released after attestation',
    page: ServerKeyPage(),
  ),
  (
    id: 'refresh',
    title: 'Remote refresh',
    subtitle: 'Signed updates without an app release',
    page: RemoteRefreshPage(),
  ),
  (
    id: 'native',
    title: 'Native access',
    subtitle: 'Same secret from Kotlin / Swift',
    page: NativeAccessPage(),
  ),
  (
    id: 'isolate',
    title: 'Isolates',
    subtitle: 'Config in background isolates',
    page: IsolatePage(),
  ),
  (
    id: 'errors',
    title: 'Errors',
    subtitle: 'What, where and how to fix',
    page: ErrorsPage(),
  ),
  (
    id: 'levels',
    title: 'Security levels',
    subtitle: 'L1 to L4, incl. the server vault',
    page: SecurityLevelsPage(),
  ),
];

/// The env demos, with the mode switch that all of them follow.
class EnvHomePage extends StatelessWidget {
  const EnvHomePage({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Env config')),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 12),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Plain mode reads config.env, a readable asset. Secure mode reads '
                  'secrets/app.env, encrypted into the app at build time. Secure + server '
                  'also needs your server to release the key.',
                  style: theme.textTheme.bodyLarge,
                ),
                const SizedBox(height: 12),
                const EnvModeBar(),
                ValueListenableBuilder(
                  valueListenable: envMode,
                  builder: (_, mode, _) => Text(
                    '${mode.label}: ${mode.subtitle}.  This build has secure env: '
                    '${SecureEnv.isAvailable ? 'yes' : 'no'}.  Demo server: '
                    '${envServer.isEmpty ? 'not set' : envServer}.',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 24),
          for (final d in envDemos)
            ListTile(
              key: ValueKey('env_menu_${d.id}'),
              title: Text(d.title),
              subtitle: Text(d.subtitle),
              trailing: const Icon(Icons.chevron_right),
              onTap: () =>
                  Navigator.of(context)
                      .push(MaterialPageRoute<void>(builder: (_) => d.page)),
            ),
        ],
      ),
    );
  }
}

import 'dart:async';

import 'package:device_safety_info/env.dart';
import 'package:material_ui/material_ui.dart';

import '../../common/demo_scaffold.dart';
import 'env_demo.dart';

/// Signed refresh: newer values from your server, checked in native code, UI updates live.
class RemoteRefreshPage extends StatefulWidget {
  const RemoteRefreshPage({super.key});

  @override
  State<RemoteRefreshPage> createState() => _RemoteRefreshPageState();
}

class _RemoteRefreshPageState extends State<RemoteRefreshPage>
    with StatusMessage {
  StreamSubscription<Set<String>>? _sub;
  String _apiUrl = '—';
  int? _version;

  @override
  void initState() {
    super.initState();
    _sub = AppEnv.changes.listen((keys) {
      if (!mounted) return;
      setState(() => _apiUrl = AppEnv.maybe('API_URL') ?? '—');
      status = 'changes fired: ${keys.join(', ')}';
    });
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }

  Future<void> _refresh() => run(
    () => guarded(() async {
      final remote = demoRemote();
      if (remote == null) {
        throw const EnvMisconfiguredException(
          'No demo server set.',
          hint: 'Run with --dart-define=ENV_SERVER=... (see the Server key page).',
        );
      }
      if (!AppEnv.isSecure) await AppEnv.init(remote: remote);
      setState(() => _apiUrl = AppEnv.string('API_URL'));
      final changed = await AppEnv.refresh();
      final env = AppEnv.instance as SecureEnv;
      setState(() {
        _apiUrl = AppEnv.string('API_URL');
        _version = env.refreshVersion;
      });
      return changed
          ? 'Applied version $_version.'
          : 'Already up to date (version $_version).';
    }),
  );

  @override
  Widget build(BuildContext context) {
    return DemoScaffold(
      title: 'Remote refresh',
      about:
          'Rotate values without an app update. Bundles are Ed25519-signed by your server, '
          'encrypted to this session and tied to this request; native code refuses a bad '
          'signature, a replay, an older version or an expired bundle. Refreshed values stay '
          'in memory only.',
      code: '''
# pubspec.yaml
secure_env: { remote: { refresh_public_key: <ENV_REFRESH_PUBLIC_KEY> } }

AppEnv.changes.listen((keys) => setState(() {}));   // rebuild on new values
final changed = await AppEnv.refresh();''',
      children: [
        EnvTable([('API_URL', _apiUrl), ('version', '${_version ?? '—'}')]),
        FilledButton.icon(
          onPressed: _refresh,
          icon: const Icon(Icons.sync),
          label: const Text('Refresh from server'),
        ),
        const SizedBox(height: 12),
        statusText(),
      ],
    );
  }
}

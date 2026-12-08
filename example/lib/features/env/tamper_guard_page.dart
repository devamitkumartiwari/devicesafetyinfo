import 'dart:async';

import 'package:device_safety_info/device_safety_info.dart';
import 'package:device_safety_info/env.dart';
import 'package:material_ui/material_ui.dart';

import '../../common/demo_scaffold.dart';
import 'env_demo.dart';

/// The guard: checks before decrypting, repeated while open; refusals reach DeviceSafety.threats.
class TamperGuardPage extends StatefulWidget {
  const TamperGuardPage({super.key});

  @override
  State<TamperGuardPage> createState() => _TamperGuardPageState();
}

class _TamperGuardPageState extends State<TamperGuardPage> with StatusMessage {
  SecureEnv? _env;
  final List<String> _events = [];
  StreamSubscription<ThreatEvent>? _sub;

  @override
  void initState() {
    super.initState();
    _sub = DeviceSafety.threats.listen((e) {
      if (!(e.detail ?? '').startsWith('env_')) return;
      if (!mounted) return;
      setState(
        () => _events.insert(0, '${e.at.toIso8601String()}  ${e.detail}'),
      );
    });
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    _env?.close();
    super.dispose();
  }

  Future<void> _open(EnvGuard guard) => run(
    () => guarded(() async {
      _env?.close();
      _env = await SecureEnv.open(
        guard: guard,
        guardInterval: const Duration(seconds: 5),
      );
      return 'Opened with guard ${guard.name}: no blocking signals on this device. The '
          'fast checks now repeat every 5 s; if one fires, the key is wiped and reads throw.';
    }),
  );

  Future<void> _recheck() => run(
    () => guarded(() async {
      final env = _env ?? (throw const EnvNotInitializedException());
      final ok = await env.recheck();
      return ok
          ? 'Still clean; reading API_URL: ${env.string('API_URL')}'
          : 'Locked: ${env.isLocked}';
    }),
  );

  @override
  Widget build(BuildContext context) {
    return DemoScaffold(
      title: 'Tamper guard',
      about:
          'Native code checks for Frida, injected libraries, patched code and debuggers right '
          'before decrypting, so patching Dart cannot skip it. Strict also refuses rooted or '
          'jailbroken devices. Run this on a hooked or debugged device to see a refusal and '
          'its threat event.',
      code: '''
try {
  final env = await SecureEnv.open(guard: EnvGuard.strict);
} on EnvGuardRefusedException catch (e) {
  showBlockedScreen(e.message);           // which checks fired
}
DeviceSafety.threats.listen((e) {          // env_guard_refused, env_integrity, ...
  if (e.detail?.startsWith('env_') ?? false) report(e);
});''',
      children: [
        Wrap(
          spacing: 8,
          children: [
            for (final g in EnvGuard.values)
              OutlinedButton(
                onPressed: () => _open(g),
                child: Text('Open: ${g.name}'),
              ),
            FilledButton(
              onPressed: _recheck,
              child: const Text('Re-check now'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        statusText(),
        const SizedBox(height: 8),
        Text(
          'Env threat events',
          style: Theme.of(context).textTheme.titleSmall,
        ),
        if (_events.isEmpty) const Text('None so far.'),
        for (final e in _events)
          Text(e, style: const TextStyle(fontFamily: 'monospace')),
      ],
    );
  }
}

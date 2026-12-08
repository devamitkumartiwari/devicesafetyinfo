import 'package:device_safety_info/env.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../common/demo_scaffold.dart';
import 'env_demo.dart';

/// The example's own channel to MainActivity.kt / AppDelegate.swift, which read the secret with
/// DsiEnv (no Dart involved) and return only a fingerprint.
const _channel = MethodChannel('device_safety_info_example/env');

/// The same secret read by Kotlin/Swift and by Dart; only fingerprints are compared.
class NativeAccessPage extends StatefulWidget {
  const NativeAccessPage({super.key});

  @override
  State<NativeAccessPage> createState() => _NativeAccessPageState();
}

class _NativeAccessPageState extends State<NativeAccessPage>
    with StatusMessage {
  Future<void> _compare() => run(
    () => guarded(() async {
      final native = await _channel.invokeMethod<String>('fingerprint', {
        'key': 'DEMO_PAYMENT_KEY',
      });
      final env = await SecureEnv.open();
      final secret = await env.secret('DEMO_PAYMENT_KEY');
      final dart = secret.use(fingerprint);
      secret.dispose();
      final match = native == dart ? '✔ match' : '✘ different';
      return 'Native: $native\nDart:   $dart\n$match';
    }),
  );

  @override
  Widget build(BuildContext context) {
    return DemoScaffold(
      title: 'Native access',
      about:
          'Kotlin and Swift read the same encrypted values through the same native code and '
          'guard, for SDKs you set up natively. Manifest and Info.plist placeholders are plain '
          'text by design, so pass keys to SDKs in code.',
      code: '''
// Kotlin
val key: ByteArray = DsiEnv.secret(context, "DEMO_PAYMENT_KEY")
try { Sdk.init(String(key)) } finally { key.fill(0) }

// Swift
let key = try DsiEnv.secret("DEMO_PAYMENT_KEY")
Sdk.start(apiKey: String(decoding: key, as: UTF8.self))''',
      children: [
        FilledButton(
          onPressed: _compare,
          child: const Text('Compare native and Dart'),
        ),
        const SizedBox(height: 12),
        statusText(),
      ],
    );
  }
}

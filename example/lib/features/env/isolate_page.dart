import 'dart:isolate';

import 'package:device_safety_info/env.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../common/demo_scaffold.dart';
import 'env_demo.dart';

/// Config in background isolates: the parser is pure Dart and secure reads go through FFI.
class IsolatePage extends StatefulWidget {
  const IsolatePage({super.key});

  @override
  State<IsolatePage> createState() => _IsolatePageState();
}

class _IsolatePageState extends State<IsolatePage> with StatusMessage {
  Future<void> _plain() => run(
    () => guarded(() async {
      // Assets load on the main isolate; parsing and reading work anywhere.
      final text = await rootBundle.loadString('config.env');
      final url = await Isolate.run(
        () => Env.fromString(text).string('API_URL'),
      );
      return 'Plain, in an isolate: $url';
    }),
  );

  Future<void> _secure() => run(
    () => guarded(() async {
      final url = await Isolate.run(() async {
        final env = await SecureEnv.open(guardInterval: null);
        try {
          return env.string('API_URL');
        } finally {
          env.close();
        }
      });
      return 'Secure, in an isolate: $url';
    }),
  );

  @override
  Widget build(BuildContext context) {
    return DemoScaffold(
      title: 'Isolates',
      about:
          'Read config in Isolate.run, compute(), or background tasks. Secure mode opens '
          'straight through native code, with no platform channel.',
      platforms: 'Plain: everywhere. Secure: Android and iOS',
      code: '''
final url = await Isolate.run(() async {
  final env = await SecureEnv.open(guardInterval: null);
  try { return env.string('API_URL'); } finally { env.close(); }
});''',
      children: [
        Wrap(
          spacing: 8,
          children: [
            FilledButton(
              onPressed: _plain,
              child: const Text('Plain in isolate'),
            ),
            FilledButton(
              onPressed: _secure,
              child: const Text('Secure in isolate'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        statusText(),
      ],
    );
  }
}

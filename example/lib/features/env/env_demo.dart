// Shared pieces of the env demos: the mode switch, how each mode opens config, and the
// demo server settings.
import 'package:device_safety_info/env.dart';
import 'package:material_ui/material_ui.dart';

/// The three ways the example can load config.
enum EnvDemoMode {
  /// `config.env`, a readable asset (L1).
  plain('Plain', 'config.env, readable'),

  /// `secrets/app.env`, encrypted into the native library at build time (L2).
  secure('Secure', 'encrypted at build time'),

  /// Secure, and the key is released by your server after attestation (L3).
  server('Secure + server', 'key from your server');

  const EnvDemoMode(this.label, this.subtitle);
  final String label;
  final String subtitle;
}

/// The mode chosen on the Env page; every env demo follows it.
final envMode = ValueNotifier(EnvDemoMode.plain);

/// The demo server: `flutter run --dart-define=ENV_SERVER=http://10.0.2.2:8787/env`
/// (Android emulator → your computer) with example/server_dart started with DSI_ENV_DEMO=1.
const envServer = String.fromEnvironment('ENV_SERVER');

/// Server settings for the demo server, or `null` when ENV_SERVER isn't set.
///
/// The demo server accepts `demo:<requestHash>` instead of a real attestation. In your app use
/// `EnvAttestor.playIntegrity(DeviceSafety.integrity, ...)` / `EnvAttestor.appAttest(...)`.
RemoteKeyConfig? demoRemote() => envServer.isEmpty
    ? null
    : RemoteKeyConfig(
        server: Uri.parse(envServer),
        attestor: EnvAttestor.custom(
          (hash) async =>
              EnvAttestation(platform: 'android', token: 'demo:$hash'),
        ),
      );

/// Opens config the way [mode] does.
Future<EnvReader> openEnv(
  EnvDemoMode mode, {
  EnvGuard guard = EnvGuard.standard,
}) {
  return switch (mode) {
    EnvDemoMode.plain => Env.load(),
    EnvDemoMode.secure => SecureEnv.open(guard: guard),
    EnvDemoMode.server => SecureEnv.open(
      guard: guard,
      remote:
          demoRemote() ??
          (throw const EnvMisconfiguredException(
            'No demo server set.',
            hint:
                'Start example/server_dart (DSI_ENV_DEMO=1) and run the app with '
                '--dart-define=ENV_SERVER=http://10.0.2.2:8787/env.',
          )),
    ),
  };
}

/// The plain-words text for any error an env call can throw.
String describeEnvError(Object e) => switch (e) {
  EnvException(:final message, :final hint) =>
    'Error: ${e.runtimeType}\n$message${hint == null ? '' : '\nFix: $hint'}',
  _ => 'Error: $e',
};

/// Mode chips shown at the top of each env demo.
class EnvModeBar extends StatelessWidget {
  const EnvModeBar({super.key, this.modes = EnvDemoMode.values});

  /// The modes this demo supports.
  final List<EnvDemoMode> modes;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: envMode,
      builder: (context, mode, _) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: SegmentedButton<EnvDemoMode>(
          segments: [
            for (final m in modes)
              ButtonSegment(value: m, label: Text(m.label)),
          ],
          selected: {modes.contains(mode) ? mode : modes.first},
          onSelectionChanged: (s) => envMode.value = s.single,
        ),
      ),
    );
  }
}

/// A key/value table. Secret values are never passed in: callers mask them first.
class EnvTable extends StatelessWidget {
  const EnvTable(this.rows, {super.key});

  final List<(String, String)> rows;

  @override
  Widget build(BuildContext context) {
    final mono = const TextStyle(fontFamily: 'monospace', fontSize: 13);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final (k, v) in rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 150,
                      child: Text(
                        k,
                        style: mono.copyWith(fontWeight: FontWeight.bold),
                      ),
                    ),
                    Expanded(child: SelectableText(v, style: mono)),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Shows only the first and last characters of [value].
String mask(String value) => value.length <= 6
    ? '•' * value.length
    : '${value.substring(0, 3)}${'•' * (value.length - 5)}${value.substring(value.length - 2)}';

/// A small, non-secret fingerprint of bytes (FNV-1a), to compare a secret across Dart and
/// native code without showing it.
String fingerprint(List<int> bytes) {
  var h = 0x811c9dc5;
  for (final b in bytes) {
    h = ((h ^ b) * 0x01000193) & 0xFFFFFFFF;
  }
  return h.toRadixString(16).padLeft(8, '0');
}

/// Runs [action] and turns any error into the text [describeEnvError] gives.
Future<String> guarded(Future<String> Function() action) async {
  try {
    return await action();
  } on Object catch (e) {
    return describeEnvError(e);
  }
}

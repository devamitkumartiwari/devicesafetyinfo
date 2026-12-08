/// How strictly secure config checks the device before decrypting.
///
/// The checks run in native code next to the decryption, so patching Dart can't skip them.
/// A level chosen at build time (`guard:` in pubspec.yaml) is a minimum: asking for a lower
/// level at runtime has no effect.
enum EnvGuard {
  /// No checks. For local debugging only.
  none(0),

  /// Refuse when hooking (Frida, injected libraries, patched code) or a debugger is detected.
  /// Root alone is allowed, so rooted enthusiasts aren't locked out. The default.
  standard(_hooking | _debugger),

  /// [standard], plus refuse on strong root or jailbreak evidence.
  strict(_hooking | _debugger | _root);

  const EnvGuard(this.mask);

  /// The native check bits (`DSI_*` in src/dsi.h).
  final int mask;

  /// Parses a pubspec value: `none`, `standard` or `strict`.
  static EnvGuard? tryParse(String name) {
    for (final g in values) {
      if (g.name == name.trim().toLowerCase()) return g;
    }
    return null;
  }

  // Mirrors src/dsi.h; test/features/env checks they stay in sync.
  static const int _hooking = 1 | 2 | 32 | 64 | 128 | 256;
  static const int _debugger = 4;
  static const int _root = 8 | 512 | 1024;
}

/// Names of the `DSI_*` bits, for messages.
List<String> envGuardSignalNames(int bits) => [
  for (final (bit, name) in const [
    (1, 'hooking.frida_maps'),
    (2, 'hooking.frida_port'),
    (4, 'debugger.traced'),
    (8, 'root.native_files'),
    (32, 'hooking.dyld_injection'),
    (64, 'hooking.frida_threads'),
    (128, 'hooking.frida_fds'),
    (256, 'hooking.text_patched'),
    (512, 'root.native_mounts'),
    (1024, 'root.native_jailbreak_files'),
  ])
    if (bits & bit != 0) name,
];

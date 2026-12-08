// Builds src/dsi.c for the target platform (Android .so, iOS framework) as a native code
// asset. The Dart side binds to it with @Native in dsi_bindings.g.dart; no DynamicLibrary.open.
import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:device_safety_info/src/features/env/build/code_section.dart';
import 'package:device_safety_info/src/features/env/build/secure_bundle.dart';
import 'package:device_safety_info/src/features/env/build/secure_env_build.dart';
import 'package:hooks/hooks.dart';
import 'package:logging/logging.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';

void main(List<String> args) async {
  await build(args, (input, output) async {
    // The checks only exist for Android and iOS. Building nothing elsewhere keeps host-side
    // `flutter test` working without a C toolchain; the Dart side reports "unsupported".
    if (!input.config.buildCodeAssets) return;
    final os = input.config.code.targetOS;
    if (os != OS.android && os != OS.iOS) return;

    final logger = Logger('')
      ..level = Level.WARNING
      // ignore: avoid_print
      ..onRecord.listen((record) => print(record.message));

    final defines = input.userDefines['secure_env'];
    if (defines == null) {
      await _library(os, const [
        'src/dsi_env_stub.c',
        'src/dsi_env_jni.c',
      ]).run(input: input, output: output, logger: logger);
      return;
    }

    // Secure env: fails the build with a message that explains the fix.
    final settings = SecureEnvSettings.fromDefines(
      defines,
      input.userDefines.baseUri(['secure_env'])!,
      os == OS.android ? 'android' : 'ios',
    );
    // In the hook's output directory, never in the source tree. It holds this build's key.
    final generated = File.fromUri(
      input.outputDirectory.resolve('dsi_env.g.c'),
    );
    final builder = _library(os, [
      'src/dsi_env.c',
      'src/dsi_env_crypto.c',
      'src/dsi_env_crypto_ed25519.c',
      'src/dsi_env_jni.c',
      'src/dsi_env_signer.c',
      generated.path,
    ], env: true);
    final libFile = File.fromUri(
      input.outputDirectory.resolve(
        os.libraryFileName('dsi', DynamicLoadingBundled()),
      ),
    );

    // Pass 1 (probe): same layout, placeholder key. Its code section is what pass 2 binds the
    // key to; the replayed random choices keep every size and name identical.
    final random = RecordingRandom();
    final probe = buildSecureEnv(settings, random: random);
    output.dependencies.addAll(probe.dependencies);
    generated.writeAsStringSync(probe.cSource);
    await builder.run(
      input: input,
      output: BuildOutputBuilder(),
      logger: logger,
    );
    final probeSection = libFile.existsSync()
        ? envCodeSection(libFile.readAsBytesSync())
        : null;

    // Pass 2 (real): the key includes the hash of that code.
    final codeHash = probeSection == null ? null : envCodeHash(probeSection);
    final result = buildSecureEnv(
      settings,
      random: random.replay(),
      codeHash: codeHash,
    );
    generated.writeAsStringSync(result.cSource);
    await builder.run(input: input, output: output, logger: logger);

    // The shipped code must be the code the key was bound to; if the toolchain didn't
    // reproduce it exactly, ship an unbound (still encrypted) bundle rather than one that can
    // never be opened.
    final finalSection = envCodeSection(libFile.readAsBytesSync());
    if (codeHash == null ||
        finalSection == null ||
        !_same(envCodeHash(finalSection), codeHash)) {
      logger.warning(
        'device_safety_info: secure env could not bind the key to the native code on this '
        'toolchain; the config is still encrypted, without the code binding.',
      );
      generated.writeAsStringSync(
        buildSecureEnv(settings, random: random.replay()).cSource,
      );
      // Same file as the asset registered above.
      await builder.run(
        input: input,
        output: BuildOutputBuilder(),
        logger: logger,
      );
    }
  });
}

CBuilder _library(
  OS os,
  List<String> envSources, {
  bool env = false,
}) => CBuilder.library(
  // Not named after the package: on iOS a `device_safety_info` framework would clash with
  // the plugin's own SwiftPM module.
  name: 'dsi',
  assetName: 'src/core/platform/generated/dsi_bindings.g.dart',
  sources: ['src/dsi.c', ...envSources],
  includes: ['src'],
  // With secure env, the guard checks join the code section bound into the key.
  defines: {if (env) 'DSI_ENV_CODE': null},
  flags: [
    '-fvisibility=hidden',
    '-O2',
    '-fstack-protector-strong',
    '-D_FORTIFY_SOURCE=2',
    '-ffunction-sections',
    '-fdata-sections',
    if (os == OS.android) ...[
      // Give each function in the env code section its own input section, so
      // --gc-sections can drop the crypto library functions secure env doesn't call
      // (they would otherwise all stay in the hashed section).
      if (env) '-fseparate-named-sections',
      // Drop the local symbol table (exported dsi_* symbols stay in .dynsym), unused
      // sections, and make the GOT read-only after load.
      '-Wl,--strip-all',
      '-Wl,--gc-sections',
      '-Wl,-z,relro,-z,now',
    ],
    // Apple's linker drops unused functions per symbol, also inside the env code section.
    if (os == OS.iOS || os == OS.macOS) '-Wl,-dead_strip',
  ],
);

bool _same(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var d = 0;
  for (var i = 0; i < a.length; i++) {
    d |= a[i] ^ b[i];
  }
  return d == 0;
}

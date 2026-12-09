// Turns `hooks.user_defines.device_safety_info.secure_env` from the app's pubspec.yaml into the
// generated C bundle. Pure Dart; called by hook/build.dart.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:yaml/yaml.dart';

import '../domain/env_exception.dart';
import '../domain/env_guard.dart';
import '../domain/env_parser.dart';
import '../domain/env_resolver.dart';
import '../domain/env_schema.dart';
import 'secure_bundle.dart';

/// The parsed `secure_env` settings.
final class SecureEnvSettings {
  /// Creates settings.
  const SecureEnvSettings({
    required this.file,
    this.schema,
    this.guard = EnvGuard.standard,
    this.binding = '',
    this.pubspec,
    this.kekFile,
    this.sealFile,
    this.refreshPublicKey,
    this.signer,
    this.flavor = '',
    this.environment = '',
    this.requireEnvironment = false,
    this.selectionFile,
  });

  /// Reads the `secure_env` map. [base] is the folder of the pubspec that defines it. [os] is
  /// `android` or `ios` (for a per-platform `bind_app_id`).
  ///
  /// A `{flavor}` / `{environment}` placeholder in `file` or `schema` is filled from the
  /// selection `env use` wrote ([envSelectionUri]); the build is then locked to it.
  factory SecureEnvSettings.fromDefines(Object? options, Uri base, String os) {
    Never bad(String message) => throw EnvMisconfiguredException(
      'hooks.user_defines.device_safety_info.secure_env: $message',
      hint: _example,
    );
    final defines = options is String ? {'file': options} : options;
    if (defines is! Map) bad('expected a map or a file path.');
    const known = {
      'file',
      'schema',
      'guard',
      'bind_app_id',
      'bind_signer',
      'remote',
      'flavor',
      'environment',
      'require_environment',
    };
    for (final k in defines.keys) {
      if (!known.contains(k)) {
        bad('unknown option "$k" (options: ${known.join(', ')}).');
      }
    }
    var file = defines['file'] ?? 'config.env';
    if (file is! String) bad('"file" must be a path.');
    var schema = defines['schema'];
    if (schema != null && schema is! String) bad('"schema" must be a path.');
    var flavor = defines['flavor'] ?? '';
    if (flavor is! String || (flavor.isNotEmpty && !isValidFlavor(flavor))) {
      bad(
        '"flavor" must be the flavor name you build with (--flavor), using letters, '
        'digits, "_" or "-".',
      );
    }
    var environment = defines['environment'] ?? '';
    if (environment is! String ||
        (environment.isNotEmpty && !isValidFlavor(environment))) {
      bad(
        '"environment" must be a name such as uat or prod (letters, digits, "_" or "-").',
      );
    }
    final requireEnvironment = defines['require_environment'] ?? false;
    if (requireEnvironment is! bool) {
      bad('"require_environment" must be true or false.');
    }
    if (requireEnvironment && environment.isEmpty) {
      final templated = envTemplateKeys(file).contains('environment');
      if (!templated) {
        bad(
          '"require_environment" needs "environment" (or {environment} in "file").',
        );
      }
    }

    // {flavor} / {environment}: filled from the `env use` selection, which also locks them.
    Uri? selectionFile;
    final placeholders = {
      ...envTemplateKeys(file),
      ...envTemplateKeys(schema as String?),
    };
    if (placeholders.isNotEmpty) {
      selectionFile = envSelectionUri(base);
      final needs = placeholders.contains('environment')
          ? ' --environment <environment>'
          : '';
      final use = '`dart run device_safety_info:env use <flavor>$needs`';
      final selection = readEnvSelection(selectionFile);
      if (selection == null) {
        throw EnvMisconfiguredException(
          'secure_env "file" uses ${placeholders.map((p) => '{$p}').join(' and ')}, but no '
          'flavor is selected.',
          hint: 'Run $use before building (again after `flutter clean`).',
        );
      }
      for (final p in placeholders) {
        final value = p == 'flavor' ? selection.flavor : selection.environment;
        if (value.isEmpty) {
          throw EnvMisconfiguredException(
            'secure_env "file" uses {$p}, but no $p is selected.',
            hint: 'Run $use before building.',
          );
        }
      }
      for (final (name, pinned, selected) in [
        ('flavor', flavor, selection.flavor),
        ('environment', environment, selection.environment),
      ]) {
        if (pinned.isNotEmpty &&
            selected.isNotEmpty &&
            pinned.toLowerCase() != selected.toLowerCase()) {
          bad(
            '"$name: $pinned" does not match the selected $name "$selected" '
            '(from `env use`).',
          );
        }
      }
      if (selection.flavor.isNotEmpty) flavor = selection.flavor;
      if (selection.environment.isNotEmpty) environment = selection.environment;
      file = fillEnvTemplate(file, selection);
      if (schema != null) schema = fillEnvTemplate(schema, selection);
    }
    final guardName = defines['guard'] ?? 'standard';
    final guard = guardName is String ? EnvGuard.tryParse(guardName) : null;
    if (guard == null) bad('"guard" must be none, standard or strict.');
    final bind = defines['bind_app_id'];
    final String binding;
    if (bind == null) {
      binding = '';
    } else if (bind is String) {
      binding = bind;
    } else if (bind is Map) {
      final v = bind[os];
      if (v != null && v is! String) bad('"bind_app_id.$os" must be a string.');
      binding = (v as String?) ?? '';
    } else {
      bad('"bind_app_id" must be an id or a map of android/ios ids.');
    }
    Uint8List? signer;
    final bindSigner = defines['bind_signer'];
    if (bindSigner != null) {
      final value = bindSigner is Map ? bindSigner[os] : bindSigner;
      if (value != null && value is! String) {
        bad(
          '"bind_signer${bindSigner is Map ? '.$os' : ''}" must be a string.',
        );
      }
      if (value is String) {
        signer = os == 'ios' ? decodeTeamId(value) : decodeCertSha256(value);
        if (signer == null) {
          bad(
            os == 'ios'
                ? '"bind_signer.ios" must be your 10-character Apple team id.'
                : '"bind_signer.android" must be the SHA-256 of the app signing certificate '
                      '(64 hex digits, colons allowed), as the Play Console shows it.',
          );
        }
      }
    }
    Uri? kekFile;
    Uri? sealFile;
    Uint8List? refreshKey;
    final remote = defines['remote'];
    if (remote != null) {
      if (remote is! Map) bad('"remote" must be a map.');
      const remoteKnown = {'kek_file', 'seal_file', 'refresh_public_key'};
      for (final k in remote.keys) {
        if (!remoteKnown.contains(k)) {
          bad(
            'unknown option "remote.$k" (options: ${remoteKnown.join(', ')}).',
          );
        }
      }
      final kek = remote['kek_file'];
      if (kek != null && kek is! String) {
        bad('"remote.kek_file" must be a path.');
      }
      if (kek is String) kekFile = base.resolve(kek);
      final seal = remote['seal_file'];
      if (seal != null && seal is! String) {
        bad('"remote.seal_file" must be a path.');
      }
      if (seal is String) sealFile = base.resolve(seal);
      if (kekFile != null && sealFile != null) {
        bad('use either remote.kek_file or remote.seal_file, not both.');
      }
      final pk = remote['refresh_public_key'];
      if (pk != null) {
        refreshKey = pk is String ? decodeKey32(pk) : null;
        if (refreshKey == null) {
          bad(
            '"remote.refresh_public_key" must be a 32-byte Ed25519 public key in hex or '
            'base64 (print it with `dart run device_safety_info:env keys`).',
          );
        }
      }
      if (kekFile == null && sealFile == null && refreshKey == null) {
        bad('"remote" needs kek_file or seal_file, and/or refresh_public_key.');
      }
    }
    return SecureEnvSettings(
      file: base.resolve(file),
      schema: schema == null ? null : base.resolve(schema),
      guard: guard,
      binding: binding,
      pubspec: base.resolve('pubspec.yaml'),
      kekFile: kekFile,
      sealFile: sealFile,
      refreshPublicKey: refreshKey,
      signer: signer,
      flavor: flavor,
      environment: environment,
      requireEnvironment: requireEnvironment,
      selectionFile: selectionFile,
    );
  }

  /// The env file.
  final Uri file;

  /// The schema file, if any.
  final Uri? schema;

  /// The minimum guard level.
  final EnvGuard guard;

  /// The application id the bundle is bound to ('' = unbound).
  final String binding;

  /// The app's pubspec.yaml (checked so the env file isn't also bundled as an asset).
  final Uri? pubspec;

  /// Remote tier: file holding the server's 32-byte key-encryption key (raw, hex or base64).
  /// Written by CI from a secret store; never committed.
  final Uri? kekFile;

  /// Remote tier without a KEK in CI: the file `env seal` wrote (a server part your server
  /// issued for this build).
  final Uri? sealFile;

  /// Whether the key is released by a server.
  bool get remote => kekFile != null || sealFile != null;

  /// Signed refresh: the server's Ed25519 public key.
  final Uint8List? refreshPublicKey;

  /// The app signer the key is bound to: the signing certificate's SHA-256 (Android) or the
  /// team id (iOS). Read by native code at runtime; a re-signed app can't decrypt.
  final Uint8List? signer;

  /// The Flutter flavor this file is for ('' = any). The app refuses to open the bundle when
  /// it runs as another flavor, so one client's secrets can't ship in another client's app.
  final String flavor;

  /// The environment this file is for ('' = any), e.g. uat or prod. The app passes the
  /// environment it runs as; a different one can't open the bundle.
  final String environment;

  /// Whether the app must pass its environment (otherwise an app that doesn't is not checked).
  final bool requireEnvironment;

  /// The `env use` selection the file name was filled from, if the file uses placeholders.
  final Uri? selectionFile;

  static const _example = '''
Example:
  hooks:
    user_defines:
      device_safety_info:
        secure_env:
          file: secrets/app.env        # not listed under flutter: assets
          flavor: clientA              # optional; switch with `env use <flavor>`
          environment: prod            # optional; the app passes its environment
          schema: env.schema.yaml      # optional
          guard: standard              # none | standard | strict
          bind_app_id: com.example.app # optional
          bind_signer:                 # optional, release builds only
            android: <cert SHA-256>    # Play Console > App integrity > App signing
            ios: ABCDE12345            # your team id
          remote:                      # optional server tier
            kek_file: /ci/env.kek      # key released only by your server
            refresh_public_key: <hex>  # accept signed refresh bundles''';
}

/// The generated C source and the files it was built from (to rebuild when they change).
final class SecureEnvBuild {
  /// Creates a result.
  const SecureEnvBuild(this.cSource, this.dependencies, this.keyCount);

  /// Contents of `dsi_env.g.c`.
  final String cSource;

  /// Input files.
  final List<Uri> dependencies;

  /// Number of keys sealed.
  final int keyCount;
}

/// Reads, validates and seals the env described by [settings]. Throws an [EnvException] that
/// explains the fix when anything is wrong; the build then fails with that message.
///
/// [codeHash] binds the key to the native code section (see `code_section.dart`).
SecureEnvBuild buildSecureEnv(
  SecureEnvSettings settings, {
  Random? random,
  Uint8List? codeHash,
}) {
  final deps = <Uri>[settings.file, ?settings.selectionFile];
  final file = File.fromUri(settings.file);
  final label = settings.file.pathSegments.last;
  if (!file.existsSync()) {
    throw EnvFileNotFoundException(
      settings.file.toFilePath(),
      hint: 'Create it, or fix "file:" under secure_env in pubspec.yaml.',
    );
  }

  final pubspec = settings.pubspec;
  if (pubspec != null && File.fromUri(pubspec).existsSync()) {
    deps.add(pubspec);
    checkNotAnAsset(File.fromUri(pubspec), settings.file);
  }

  final parsed = const EnvParser().parse(
    file.readAsStringSync(),
    source: label,
  );
  final resolved = resolveEnv([EnvLayer.parsed(label, parsed.entries)]);
  final issues = [...parsed.issues, ...resolved.issues];
  if (issues.any((i) => i.isError)) throw EnvParseException(issues);

  var secretKeys = <String>{};
  var biometricKeys = <String>{};
  EnvSchema? schema;
  if (settings.schema case final schemaUri?) {
    deps.add(schemaUri);
    final schemaFile = File.fromUri(schemaUri);
    if (!schemaFile.existsSync()) {
      throw EnvFileNotFoundException(
        schemaUri.toFilePath(),
        hint:
            'Create it, or remove "schema:" under secure_env in pubspec.yaml.',
      );
    }
    final parsedSchema = schema = EnvSchema.parse(
      schemaFile.readAsStringSync(),
      source: schemaUri.pathSegments.last,
    );
    final problems = parsedSchema
        .validate(resolved.values, origins: resolved.origins)
        .where((i) => i.isError)
        .toList();
    if (problems.isNotEmpty) throw EnvSchemaException(problems);
    secretKeys = parsedSchema.secretKeys;
    biometricKeys = parsedSchema.biometricKeys;
  }

  // L3 keys are only as strong as the server key tier they need.
  final attested = [
    for (final k
        in schema?.keysAt(EnvSecurityLevel.attested) ?? const <String>{})
      if (resolved.values.containsKey(k)) k,
  ];
  if (attested.isNotEmpty && !settings.remote) {
    throw EnvMisconfiguredException(
      '${attested.join(', ')} ${attested.length == 1 ? 'is' : 'are'} level L3 (attested), but '
      'this build has no server key tier.',
      hint:
          'Add remote: kek_file: under secure_env in pubspec.yaml (see `env keys`), or lower '
          'the level to L2 in the schema.',
    );
  }

  Uint8List? kek;
  if (settings.kekFile case final kekUri?) {
    deps.add(kekUri);
    final kekFile = File.fromUri(kekUri);
    if (!kekFile.existsSync()) {
      throw EnvFileNotFoundException(
        kekUri.toFilePath(),
        hint:
            'Write the server key-encryption key there in CI (32 bytes, raw/hex/base64), '
            '(make one with `dart run device_safety_info:env keys`).',
      );
    }
    final raw = kekFile.readAsBytesSync();
    kek = raw.length == 32
        ? raw
        : decodeKey32(utf8.decode(raw, allowMalformed: true));
    if (kek == null) {
      throw EnvMisconfiguredException(
        'The key-encryption key in "${kekUri.pathSegments.last}" is not 32 bytes.',
        hint:
            'Store 32 random bytes as raw bytes, 64 hex characters, or base64.',
      );
    }
  }

  EnvServerSeal? seal;
  if (settings.sealFile case final sealUri?) {
    deps.add(sealUri);
    final f = File.fromUri(sealUri);
    if (!f.existsSync()) {
      throw EnvFileNotFoundException(
        sealUri.toFilePath(),
        hint:
            'Run `dart run device_safety_info:env seal --server <url> --out '
            '${sealUri.pathSegments.last}` in CI before building.',
      );
    }
    seal = EnvServerSeal.tryParse(f.readAsStringSync());
    if (seal == null) {
      throw EnvMisconfiguredException(
        '${sealUri.pathSegments.last} is not a seal written by `env seal`.',
      );
    }
  }

  final builder = SecureBundleBuilder(random: random);
  final bundle = builder.seal(
    resolved.values,
    secretKeys: secretKeys,
    biometricKeys: biometricKeys,
    binding: settings.binding,
    guardMask: settings.guard.mask,
    serverKek: kek,
    serverSeal: seal,
    refreshPublicKey: settings.refreshPublicKey,
    codeHash: codeHash,
    signer: settings.signer,
    flavor: settings.flavor,
    environment: settings.environment,
    requireEnvironment: settings.requireEnvironment,
  );
  return SecureEnvBuild(builder.emitC(bundle), deps, resolved.values.length);
}

/// Where `env use` records the selected flavor and environment, for a `secure_env` file with
/// `{flavor}` / `{environment}` placeholders. In `.dart_tool/`, so it is never committed.
Uri envSelectionUri(Uri base) =>
    base.resolve('.dart_tool/device_safety_info/secure_env_selection.yaml');

/// A flavor and environment chosen with `env use` ('' = not chosen).
typedef EnvSelection = ({String flavor, String environment});

/// Reads the selection at [uri]; `null` when there is none or it is unreadable.
EnvSelection? readEnvSelection(Uri uri) {
  final f = File.fromUri(uri);
  if (!f.existsSync()) return null;
  try {
    final doc = loadYaml(f.readAsStringSync());
    if (doc is! Map) return null;
    final flavor = '${doc['flavor'] ?? ''}';
    final environment = '${doc['environment'] ?? ''}';
    for (final v in [flavor, environment]) {
      if (v.isNotEmpty && !isValidFlavor(v)) return null;
    }
    return (flavor: flavor, environment: environment);
  } on YamlException {
    return null;
  }
}

/// Writes [selection] to [uri] (creating the folder).
void writeEnvSelection(Uri uri, EnvSelection selection) {
  File.fromUri(uri)
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(
      '# Written by `dart run device_safety_info:env use`; read by the build.\n'
      'flavor: ${selection.flavor}\n'
      '${selection.environment.isEmpty ? '' : 'environment: ${selection.environment}\n'}',
    );
}

/// The placeholders (`flavor`, `environment`) used in [path].
Set<String> envTemplateKeys(String? path) => {
  for (final m in RegExp(r'\{(flavor|environment)\}').allMatches(path ?? ''))
    m[1]!,
};

/// [path] with `{flavor}` and `{environment}` filled from [selection].
String fillEnvTemplate(String path, EnvSelection selection) => path
    .replaceAll('{flavor}', selection.flavor)
    .replaceAll('{environment}', selection.environment);

/// Whether [name] can be a `secure_env: flavor:` value: letters, digits, `_` and `-`, starting
/// with a letter or digit (Android flavor and iOS scheme names).
bool isValidFlavor(String name) =>
    RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$').hasMatch(name);

/// Fails when [envFile] is also listed under `flutter: assets:`, which would ship it as
/// readable text next to the encrypted copy.
void checkNotAnAsset(File pubspec, Uri envFile) {
  final Object? doc;
  try {
    doc = loadYaml(pubspec.readAsStringSync());
  } on YamlException {
    return;
  }
  final assets = doc is Map && doc['flutter'] is Map
      ? (doc['flutter'] as Map)['assets']
      : null;
  if (assets is! List) return;
  final root = pubspec.parent.uri;
  for (final a in assets) {
    final path = a is Map ? a['path'] : a;
    if (path is! String) continue;
    final asset = root.resolve(path);
    final isDir = path.endsWith('/');
    if (asset == envFile ||
        (isDir && envFile.toString().startsWith(asset.toString()))) {
      throw EnvMisconfiguredException(
        'The secure env file "${envFile.pathSegments.last}" is also listed under '
        'flutter: assets: ("$path"), so it would ship as readable text.',
        hint:
            'Remove it from flutter: assets (or move it out of that folder). Secure env is '
            'compiled into the app encrypted; it does not need to be an asset.',
      );
    }
  }
}

/// Decodes a 32-byte key written as hex (64 characters) or base64/base64url; `null` otherwise.
Uint8List? decodeKey32(String text) {
  final t = text.trim();
  if (RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(t)) {
    return Uint8List.fromList([
      for (var i = 0; i < 64; i += 2)
        int.parse(t.substring(i, i + 2), radix: 16),
    ]);
  }
  try {
    final b = base64.decode(
      base64.normalize(t.replaceAll('-', '+').replaceAll('_', '/')),
    );
    return b.length == 32 ? b : null;
  } on FormatException {
    return null;
  }
}

/// The 32 bytes of a SHA-256 fingerprint (hex, colons or spaces allowed); `null` otherwise.
Uint8List? decodeCertSha256(String text) {
  final hex = text.replaceAll(RegExp(r'[\s:]'), '');
  return RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(hex) ? decodeKey32(hex) : null;
}

/// An Apple team id (10 uppercase letters or digits) as bytes; `null` otherwise.
Uint8List? decodeTeamId(String text) {
  final t = text.trim();
  return RegExp(r'^[A-Z0-9]{10}$').hasMatch(t)
      ? Uint8List.fromList(ascii.encode(t))
      : null;
}

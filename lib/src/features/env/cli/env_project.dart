import 'dart:io';

import 'package:yaml/yaml.dart';

import '../build/secure_env_build.dart';
import '../domain/env_exception.dart';
import '../domain/env_parser.dart';
import '../domain/env_resolver.dart';
import '../domain/env_schema.dart';

/// The app project the CLI works on: its pubspec and env setup.
final class EnvProject {
  EnvProject._(this.root, this.pubspecText, this.pubspec);

  /// Finds the nearest pubspec.yaml at or above [start]. Returns `null` when there is none.
  static EnvProject? find(Directory start) {
    var dir = start.absolute;
    while (true) {
      final file = File('${dir.path}/pubspec.yaml');
      if (file.existsSync()) {
        final text = file.readAsStringSync();
        final doc = loadYaml(text);
        return EnvProject._(dir, text, doc is YamlMap ? doc : YamlMap());
      }
      final parent = dir.parent;
      if (parent.path == dir.path) return null;
      dir = parent;
    }
  }

  /// The folder of pubspec.yaml.
  final Directory root;

  /// pubspec.yaml as text.
  final String pubspecText;

  /// pubspec.yaml parsed.
  final YamlMap pubspec;

  /// The pubspec file.
  File get pubspecFile => File('${root.path}/pubspec.yaml');

  /// Root folder as a URI ending in `/`.
  Uri get rootUri => Uri.directory(root.path);

  /// The package name.
  String get name => '${pubspec['name'] ?? ''}';

  /// `hooks.user_defines.device_safety_info.secure_env`, if set.
  Object? get secureDefines {
    final hooks = pubspec['hooks'];
    if (hooks is! Map) return null;
    final defines = hooks['user_defines'];
    if (defines is! Map) return null;
    final ours = defines['device_safety_info'];
    return ours is Map ? ours['secure_env'] : null;
  }

  /// The secure env settings. Throws an [EnvException] when they are invalid; `null` when not
  /// configured.
  SecureEnvSettings? get secureSettings {
    final defines = secureDefines;
    if (defines == null) return null;
    return SecureEnvSettings.fromDefines(defines, rootUri, 'android');
  }

  /// Entries under `flutter: assets:` that look like env files (`*.env`, `*.env.*`, `.env*`).
  List<String> get plainEnvAssets {
    final flutter = pubspec['flutter'];
    final assets = flutter is Map ? flutter['assets'] : null;
    if (assets is! List) return const [];
    return [
      for (final a in assets)
        if ((a is Map ? a['path'] : a) case final String path)
          if (_looksLikeEnv(path)) path,
    ];
  }

  static bool _looksLikeEnv(String path) {
    final name = path.split('/').last;
    return name.endsWith('.env') ||
        name.contains('.env.') ||
        name.startsWith('.env');
  }

  /// The schema: the one named in `secure_env`, else `env.schema.yaml` in the root if present.
  File? get schemaFile {
    try {
      final s = secureSettings?.schema;
      if (s != null) return File.fromUri(s);
    } on EnvException {
      // Reported by doctor/validate.
    }
    final f = File('${root.path}/env.schema.yaml');
    return f.existsSync() ? f : null;
  }

  /// The parsed schema, or `null`. Throws [EnvSchemaException] when it's invalid.
  EnvSchema? loadSchema() {
    final f = schemaFile;
    if (f == null || !f.existsSync()) return null;
    return EnvSchema.parse(f.readAsStringSync(), source: _relative(f.path));
  }

  /// Parses and resolves an env file leniently, returning its values and every issue.
  (ResolvedEnv, List<EnvIssue>) readEnv(File file) {
    final label = _relative(file.path);
    final parsed = const EnvParser().parse(
      file.readAsStringSync(),
      source: label,
    );
    final resolved = resolveEnv([EnvLayer.parsed(label, parsed.entries)]);
    return (resolved, [...parsed.issues, ...resolved.issues]);
  }

  /// [path] relative to the project root, for messages.
  String relative(String path) => _relative(path);

  String _relative(String path) {
    final rootPath = root.path.endsWith('/') ? root.path : '${root.path}/';
    return path.startsWith(rootPath) ? path.substring(rootPath.length) : path;
  }

  /// Whether [file] is tracked by git (`null` when git isn't available).
  bool? isTracked(File file) =>
      _git(['ls-files', '--error-unmatch', file.path]);

  /// Whether [path] is ignored by git (`null` when git isn't available).
  bool? isIgnored(String path) => _git(['check-ignore', '-q', path]);

  bool? _git(List<String> args) {
    try {
      final r = Process.runSync('git', [
        '-C',
        root.path,
        ...args,
      ], runInShell: Platform.isWindows);
      if (r.exitCode == 128) return null; // not a repository
      return r.exitCode == 0;
    } on ProcessException {
      return null;
    }
  }
}

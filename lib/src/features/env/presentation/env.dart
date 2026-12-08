import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../data/file_reader.dart';
import '../domain/env_exception.dart';
import '../domain/env_parser.dart';
import '../domain/env_reader.dart';
import '../domain/env_resolver.dart';
import '../domain/env_schema.dart';
import '../domain/secret_value.dart';

/// Where a layer of config comes from. Layers listed later override earlier ones.
sealed class EnvSource {
  const EnvSource();

  /// A Flutter asset, listed under `flutter: assets:` in the app's pubspec.yaml.
  const factory EnvSource.asset(String path, {bool optional}) = AssetEnvSource;

  /// A file on disk (not on web).
  const factory EnvSource.file(String path, {bool optional}) = FileEnvSource;

  /// Env text, such as a string built in code or received from elsewhere.
  const factory EnvSource.text(String text, {String label}) = TextEnvSource;

  /// Literal values, used as-is (no `${...}` expansion). Handy for `--dart-define` values:
  ///
  /// ```dart
  /// EnvSource.map({'API_URL': const String.fromEnvironment('API_URL')})
  /// ```
  const factory EnvSource.map(Map<String, String> values, {String label}) =
      MapEnvSource;
}

/// See [EnvSource.asset].
final class AssetEnvSource extends EnvSource {
  /// Creates the source.
  const AssetEnvSource(this.path, {this.optional = false});

  /// The asset path, e.g. `config.env`.
  final String path;

  /// Skip it quietly when it doesn't exist.
  final bool optional;
}

/// See [EnvSource.file].
final class FileEnvSource extends EnvSource {
  /// Creates the source.
  const FileEnvSource(this.path, {this.optional = false});

  /// The file path.
  final String path;

  /// Skip it quietly when it doesn't exist.
  final bool optional;
}

/// See [EnvSource.text].
final class TextEnvSource extends EnvSource {
  /// Creates the source.
  const TextEnvSource(this.text, {this.label = '<string>'});

  /// The env text.
  final String text;

  /// Name used in error messages and by [Env.originOf].
  final String label;
}

/// See [EnvSource.map].
final class MapEnvSource extends EnvSource {
  /// Creates the source.
  const MapEnvSource(this.values, {this.label = '<map>'});

  /// The values.
  final Map<String, String> values;

  /// Name used in error messages and by [Env.originOf].
  final String label;
}

/// Readable (plain-text) config.
///
/// ```dart
/// final env = await Env.load();                 // config.env, plus config.<flavor>.env if any
/// final url = env.uri('API_URL');
/// final timeout = env.integer('TIMEOUT_SECONDS', fallback: 30);
/// ```
///
/// Plain config is readable by anyone who unpacks the app. Use it for values that aren't
/// secret; use secure mode for the rest.
final class Env with EnvValueReader implements EnvReader, SecretReader {
  Env._(this._values, this._origins, this.issues, this.sourceLabel);

  /// Loads [asset] (default `config.env`), then the profile file next to it, then [overrides],
  /// then [mergeWith]. Later layers win.
  ///
  /// The profile file is `<name>.<profile>.<ext>`, e.g. `config.staging.env`. [profile]
  /// defaults to the Flutter flavor (`--flavor`); the profile file is optional.
  ///
  /// When [strict] (the default outside release builds), any problem throws an
  /// [EnvParseException] listing all of them. Otherwise bad lines are skipped and reported in
  /// [issues].
  static Future<Env> load({
    String asset = 'config.env',
    String? profile,
    List<String> overrides = const [],
    Map<String, String> mergeWith = const {},
    bool optional = false,
    bool? strict,
    String? schemaAsset,
    bool allowPlainSecretsInRelease = false,
    AssetBundle? bundle,
  }) async {
    final schema = schemaAsset == null
        ? null
        : await loadSchemaAsset(schemaAsset, bundle: bundle);
    final flavor = profile ?? appFlavor;
    return fromSources(
      [
        EnvSource.asset(asset, optional: optional),
        if (flavor != null && flavor.isNotEmpty)
          EnvSource.asset(profileFileName(asset, flavor), optional: true),
        for (final o in overrides) EnvSource.asset(o),
        if (mergeWith.isNotEmpty) EnvSource.map(mergeWith, label: 'mergeWith'),
      ],
      strict: strict,
      schema: schema,
      allowPlainSecretsInRelease: allowPlainSecretsInRelease,
      bundle: bundle,
    );
  }

  /// Loads and layers [sources] in order; later sources win.
  ///
  /// With a [schema], values are type-checked and required keys enforced (problems throw an
  /// [EnvSchemaException] when strict, otherwise they are added to [issues]). In release
  /// builds, a schema key marked `secret: true` can't come from plain config: loading throws
  /// [EnvMisconfiguredException] unless [allowPlainSecretsInRelease], because plain config is
  /// readable by anyone who unpacks the app. Use secure mode for secrets.
  static Future<Env> fromSources(
    List<EnvSource> sources, {
    bool? strict,
    EnvSchema? schema,
    bool allowPlainSecretsInRelease = false,
    AssetBundle? bundle,
  }) async {
    final isStrict = strict ?? !kReleaseMode;
    final layers = <EnvLayer>[];
    final issues = <EnvIssue>[];
    for (final source in sources) {
      switch (source) {
        case AssetEnvSource(:final path, :final optional):
          final bytes = await _loadAsset(bundle ?? rootBundle, path);
          if (bytes == null) {
            if (optional) continue;
            throw EnvFileNotFoundException(path, hint: _assetHint(path));
          }
          _addText(
            layers,
            issues,
            _decode(bytes, path, issues),
            path,
            isStrict,
          );
        case FileEnvSource(:final path, :final optional):
          final bytes = await readEnvFile(path);
          if (bytes == null) {
            if (optional) continue;
            throw EnvFileNotFoundException(
              path,
              hint: 'Check the path; relative paths start at the working directory.',
            );
          }
          _addText(
            layers,
            issues,
            _decode(bytes, path, issues),
            path,
            isStrict,
          );
        case TextEnvSource(:final text, :final label):
          _addText(layers, issues, text, label, isStrict);
        case MapEnvSource(:final values, :final label):
          layers.add(EnvLayer.literal(label, values));
      }
    }
    return _finish(
      layers,
      issues,
      isStrict,
      _label(sources),
      schema: schema,
      allowPlainSecrets:
          allowPlainSecretsInRelease || !(kReleaseMode || debugAssumeRelease),
    );
  }

  /// Parses [text] directly.
  factory Env.fromString(
    String text, {
    String label = '<string>',
    Map<String, String> mergeWith = const {},
    bool? strict,
  }) {
    final isStrict = strict ?? !kReleaseMode;
    final layers = <EnvLayer>[];
    final issues = <EnvIssue>[];
    _addText(layers, issues, text, label, isStrict);
    if (mergeWith.isNotEmpty) {
      layers.add(EnvLayer.literal('mergeWith', mergeWith));
    }
    return _finish(layers, issues, isStrict, label);
  }

  /// Fixed [values], for tests.
  factory Env.forTesting(Map<String, String> values) => Env._(
    Map.unmodifiable(values),
    {for (final k in values.keys) k: 'forTesting'},
    const [],
    'forTesting',
  );

  /// Makes loading behave as in a release build (for tests of the release safety net).
  @visibleForTesting
  static bool debugAssumeRelease = false;

  final Map<String, String> _values;
  final Map<String, String> _origins;

  /// Problems found while loading. Empty after a strict load (problems throw instead).
  final List<EnvIssue> issues;

  @override
  final String sourceLabel;

  @override
  String? lookup(String key) => _values[key];

  @override
  Set<String> get keys => _values.keys.toSet();

  /// The source that supplied the final value of [key], e.g. `config.staging.env`.
  String? originOf(String key) => _origins[key];

  /// Every value. Plain config is readable by design; don't log it if it holds anything
  /// sensitive.
  Map<String, String> toMap() => Map.unmodifiable(_values);

  /// The value of [key] wrapped as a [SecretValue], so code written for secure mode also runs
  /// against plain config.
  @override
  Future<SecretValue> secret(String key) async =>
      SecretValue.fromString(string(key));

  @override
  String toString() => 'Env(${_values.length} keys from $sourceLabel)';

  /// `config.env` + `staging` → `config.staging.env`.
  @visibleForTesting
  static String profileFileName(String asset, String profile) {
    final slash = asset.lastIndexOf('/');
    final dot = asset.lastIndexOf('.');
    if (dot <= slash + 1) return '$asset.$profile';
    return '${asset.substring(0, dot)}.$profile${asset.substring(dot)}';
  }

  /// Loads and parses a schema asset (YAML).
  static Future<EnvSchema> loadSchemaAsset(
    String path, {
    AssetBundle? bundle,
  }) async {
    final bytes = await _loadAsset(bundle ?? rootBundle, path);
    if (bytes == null) {
      throw EnvFileNotFoundException(path, hint: _assetHint(path));
    }
    return EnvSchema.parse(utf8.decode(bytes), source: path);
  }

  static Env _finish(
    List<EnvLayer> layers,
    List<EnvIssue> issues,
    bool strict,
    String label, {
    EnvSchema? schema,
    bool allowPlainSecrets = true,
  }) {
    final resolved = resolveEnv(layers, strict: strict);
    final all = [...issues, ...resolved.issues];
    if (strict && all.any((i) => i.isError)) throw EnvParseException(all);
    if (schema != null) {
      final leaked = schema.secretKeys
          .where(resolved.values.containsKey)
          .toList();
      if (leaked.isNotEmpty && !allowPlainSecrets) {
        throw EnvMisconfiguredException(
          'Secret key${leaked.length == 1 ? '' : 's'} ${leaked.join(', ')} '
          'would be read from plain-text config in a release build.',
          hint:
              'Plain config is readable by anyone who unpacks the app. Move secrets to secure '
              'env (hooks: user_defines: device_safety_info: secure_env), or pass '
              'allowPlainSecretsInRelease: true if you accept that.',
        );
      }
      final problems = schema.validate(
        resolved.values,
        origins: resolved.origins,
      );
      if (strict && problems.any((i) => i.isError)) {
        throw EnvSchemaException(problems.where((i) => i.isError).toList());
      }
      all.addAll(problems);
    }
    return Env._(
      Map.unmodifiable(resolved.values),
      Map.unmodifiable(resolved.origins),
      List.unmodifiable(all),
      label,
    );
  }

  static void _addText(
    List<EnvLayer> layers,
    List<EnvIssue> issues,
    String? text,
    String source,
    bool strict,
  ) {
    if (text == null) return;
    final result = const EnvParser().parse(
      text,
      source: source,
      strict: strict,
    );
    issues.addAll(result.issues);
    layers.add(EnvLayer.parsed(source, result.entries));
  }

  static Future<Uint8List?> _loadAsset(AssetBundle bundle, String path) async {
    try {
      final data = await bundle.load(path);
      return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    } on Object {
      return null;
    }
  }

  /// Decodes strict UTF-8; invalid bytes become one issue with the line number.
  static String? _decode(
    Uint8List bytes,
    String source,
    List<EnvIssue> issues,
  ) {
    try {
      return utf8.decode(bytes);
    } on FormatException catch (e) {
      final offset = e.offset ?? 0;
      var line = 1;
      for (var i = 0; i < offset && i < bytes.length; i++) {
        if (bytes[i] == 0x0A) line++;
      }
      issues.add(
        EnvIssue(
          source: source,
          line: line,
          column: 0,
          message: 'The file is not valid UTF-8.',
          hint: 'Save it as UTF-8 in your editor.',
        ),
      );
      return null;
    }
  }

  static String _assetHint(String path) {
    final name = path.split('/').last;
    return [
      'List it in pubspec.yaml under flutter: assets: - $path, then rebuild the app '
          '(a hot reload is not enough).',
      if (name.startsWith('.'))
        'Some Flutter versions drop asset files whose name starts with "."; rename it, '
            'e.g. to config.env.',
    ].join(' ');
  }

  static String _label(List<EnvSource> sources) {
    for (final s in sources) {
      switch (s) {
        case AssetEnvSource(:final path) || FileEnvSource(:final path):
          return path;
        case TextEnvSource(:final label) || MapEnvSource(:final label):
          return label;
      }
    }
    return '<empty>';
  }
}

import 'dart:convert';

import 'package:yaml/yaml.dart';

import 'env_exception.dart';

/// The type a schema entry expects.
enum EnvValueType {
  /// Any text.
  string,

  /// An integer (decimal, or hex with `0x`).
  int,

  /// A number.
  double,

  /// `true/false`, `1/0`, `yes/no` or `on/off`.
  bool,

  /// An absolute URI (with a scheme).
  uri,

  /// A JSON value.
  json,

  /// One of the entry's `values`.
  enumeration,
}

/// How well a value is protected: pick per key by what losing it would cost.
enum EnvSecurityLevel {
  /// L1: readable config (URLs, feature flags). Public by definition.
  plain('L1'),

  /// L2: encrypted into the app's native code; readable only as a `SecretValue`. For client
  /// keys that are also restricted on the provider's side.
  sealed('L2'),

  /// L3: encrypted, and the key is released by your server only to attested installs
  /// (`remote: kek_file`). For valuable client keys.
  attested('L3'),

  /// L4: never shipped. The value stays on your server, which uses it on the app's behalf
  /// (`AppEnv.call`). For payment secrets, admin tokens, master API keys.
  serverOnly('L4');

  const EnvSecurityLevel(this.label);

  /// `L1`..`L4`.
  final String label;

  /// Parses `L1`..`L4` or a name (`plain`, `sealed`, `attested`, `server`).
  static EnvSecurityLevel? tryParse(String text) =>
      switch (text.trim().toLowerCase()) {
        'l1' || 'plain' => plain,
        'l2' || 'sealed' => sealed,
        'l3' || 'attested' => attested,
        'l4' || 'server' || 'server-only' || 'serveronly' => serverOnly,
        _ => null,
      };
}

/// One key in an [EnvSchema].
final class EnvKeySpec {
  /// Creates a spec.
  const EnvKeySpec(
    this.key, {
    this.type = EnvValueType.string,
    this.required = true,
    bool secret = false,
    EnvSecurityLevel? level,
    this.biometric = false,
    this.pattern,
    this.values = const [],
    this.description,
    this.line = 0,
  }) : level =
           level ??
           (secret || biometric
               ? EnvSecurityLevel.sealed
               : EnvSecurityLevel.plain);

  /// The security level (default: [EnvSecurityLevel.sealed] for secrets, else
  /// [EnvSecurityLevel.plain]).
  final EnvSecurityLevel level;

  /// Whether reading the value needs the user's biometrics first (secure mode).
  final bool biometric;

  /// The key.
  final String key;

  /// The expected type.
  final EnvValueType type;

  /// Whether the key must be present (default `true`).
  final bool required;

  /// Whether the value is secret (level L2 or higher). In secure mode, a secret is only
  /// readable as a `SecretValue`; in release builds a secret can't come from plain-text config.
  bool get secret => level.index >= EnvSecurityLevel.sealed.index;

  /// A regular expression the whole value must match.
  final RegExp? pattern;

  /// The allowed values, for [EnvValueType.enumeration].
  final List<String> values;

  /// What the key is for (shown by tools).
  final String? description;

  /// The line in the schema file, for messages.
  final int line;
}

/// Declares the expected keys: their type, whether they are required and whether they are
/// secret. Written in YAML:
///
/// ```yaml
/// API_URL: uri                       # shorthand: just the type
/// TIMEOUT_SECONDS:
///   type: int
///   required: false
/// MAPS_KEY:
///   secret: true
///   pattern: '^AIza[0-9A-Za-z_-]{35}$'
/// THEME:
///   type: enum
///   values: [light, dark]
/// PAYMENT_KEY:
///   level: L3                        # L1 plain .. L4 server-only
///   biometric: true                  # ask for Face ID / fingerprint before reading
/// ```
///
/// Types: `string` (default), `int`, `double`, `bool`, `uri`, `json`, `enum`.
/// Levels: see [EnvSecurityLevel]; `secret: true` means L2.
final class EnvSchema {
  /// Creates a schema from [specs].
  EnvSchema(Iterable<EnvKeySpec> specs, {this.source = '<schema>'})
    : specs = {for (final s in specs) s.key: s};

  /// Parses YAML [text]. Throws [EnvSchemaException] listing every problem.
  factory EnvSchema.parse(String text, {String source = '<schema>'}) {
    final issues = <EnvIssue>[];
    void problem(String message, int line, [String? hint]) => issues.add(
      EnvIssue(
        source: source,
        line: line,
        column: 0,
        message: message,
        hint: hint,
      ),
    );

    final YamlNode root;
    try {
      root = loadYamlNode(text, sourceUrl: Uri.file(source));
    } on YamlException catch (e) {
      problem(
        'The schema is not valid YAML: ${e.message}',
        (e.span?.start.line ?? -1) + 1,
      );
      throw EnvSchemaException(issues);
    }
    if (root is YamlScalar && root.value == null) {
      return EnvSchema(const [], source: source);
    }
    if (root is! YamlMap) {
      problem(
        'The schema must be a map of KEY: spec.',
        1,
        'Write e.g. "API_URL: uri".',
      );
      throw EnvSchemaException(issues);
    }

    final specs = <EnvKeySpec>[];
    for (final MapEntry(:key, :value) in root.nodes.entries) {
      final keyNode = key as YamlNode;
      final name = '${keyNode.value}';
      final line = keyNode.span.start.line + 1;
      final spec = value;
      if (spec.value == null || spec.value is String) {
        final type = _type(spec.value as String? ?? 'string');
        if (type == null) {
          problem('Unknown type "${spec.value}" for $name.', line, _typesHint);
          continue;
        }
        specs.add(EnvKeySpec(name, type: type, line: line));
        continue;
      }
      if (spec is! YamlMap) {
        problem('The spec for $name must be a type name or a map.', line);
        continue;
      }
      const known = {
        'type',
        'required',
        'secret',
        'level',
        'biometric',
        'pattern',
        'values',
        'description',
      };
      for (final k in spec.keys) {
        if (!known.contains(k)) {
          problem(
            'Unknown option "$k" for $name.',
            line,
            'Options: ${known.join(', ')}.',
          );
        }
      }
      final typeName = spec['type'] ?? 'string';
      final type = typeName is String ? _type(typeName) : null;
      if (type == null) {
        problem('Unknown type "$typeName" for $name.', line, _typesHint);
        continue;
      }
      bool flag(String option, bool fallback) {
        final v = spec[option];
        if (v == null) return fallback;
        if (v is bool) return v;
        problem('"$option" for $name must be true or false.', line);
        return fallback;
      }

      RegExp? pattern;
      final rawPattern = spec['pattern'];
      if (rawPattern != null) {
        try {
          pattern = RegExp('^(?:$rawPattern)\$');
        } on FormatException catch (e) {
          problem(
            'The pattern for $name is not a valid regular expression: ${e.message}',
            line,
          );
        }
      }
      final values = <String>[];
      final rawValues = spec['values'];
      if (rawValues is YamlList) {
        values.addAll(rawValues.map((v) => '$v'));
      } else if (rawValues != null) {
        problem('"values" for $name must be a list.', line);
      }
      if (type == EnvValueType.enumeration && values.isEmpty) {
        problem(
          '$name is an enum but has no "values".',
          line,
          'Add e.g. values: [light, dark].',
        );
      }
      EnvSecurityLevel? level;
      final rawLevel = spec['level'];
      if (rawLevel != null) {
        level = EnvSecurityLevel.tryParse('$rawLevel');
        if (level == null) {
          problem(
            'Unknown level "$rawLevel" for $name.',
            line,
            'Levels: L1 (plain), L2 (sealed), L3 (attested), L4 (server-only).',
          );
        }
      }
      final secret = flag('secret', false);
      final biometric = flag('biometric', false);
      if (spec['secret'] == false &&
          level != null &&
          level.index >= EnvSecurityLevel.sealed.index) {
        problem(
          '$name says secret: false but level ${level.label} is secret.',
          line,
          'Remove "secret: false".',
        );
      }
      if (level == EnvSecurityLevel.plain && (secret || biometric)) {
        problem(
          '$name is level L1 (plain) but marked ${secret ? 'secret' : 'biometric'}.',
          line,
          'Use level L2 or higher, or remove the flag.',
        );
      }
      if (biometric && level == EnvSecurityLevel.serverOnly) {
        problem(
          '$name is L4 (never on the device), so biometric: true has no effect.',
          line,
        );
      }
      specs.add(
        EnvKeySpec(
          name,
          type: type,
          required: flag('required', true),
          secret: secret,
          level: level,
          biometric: biometric,
          pattern: pattern,
          values: values,
          description: spec['description']?.toString(),
          line: line,
        ),
      );
    }
    if (issues.isNotEmpty) throw EnvSchemaException(issues);
    return EnvSchema(specs, source: source);
  }

  /// The schema file or label.
  final String source;

  /// Specs by key.
  final Map<String, EnvKeySpec> specs;

  /// Keys marked `secret: true` (or level L2+).
  Set<String> get secretKeys => {
    for (final s in specs.values)
      if (s.secret) s.key,
  };

  /// Keys whose value needs biometrics.
  Set<String> get biometricKeys => {
    for (final s in specs.values)
      if (s.biometric) s.key,
  };

  /// Keys at [level].
  Set<String> keysAt(EnvSecurityLevel level) => {
    for (final s in specs.values)
      if (s.level == level) s.key,
  };

  /// Checks [values] against the schema. Returns every problem; messages never contain a value.
  /// Keys not in the schema are reported as warnings. [origins] (key → file) improves the
  /// location of messages.
  List<EnvIssue> validate(
    Map<String, String> values, {
    Map<String, String> origins = const {},
  }) {
    final issues = <EnvIssue>[];
    for (final spec in specs.values) {
      final value = values[spec.key];
      final where = origins[spec.key] ?? source;
      if (spec.level == EnvSecurityLevel.serverOnly) {
        if (value != null) {
          issues.add(
            EnvIssue(
              source: where,
              line: 0,
              column: 0,
              message:
                  '${spec.key} is level L4 (server-only) but is in the app\'s config, so it '
                  'would ship inside the app.',
              hint:
                  'Remove it from the env file and keep it on your server; the app calls '
                  'it through AppEnv.call (see $source:${spec.line}).',
            ),
          );
        }
        continue;
      }
      if (value == null) {
        if (spec.required) {
          issues.add(
            EnvIssue(
              source: source,
              line: spec.line,
              column: 0,
              message: 'Missing required key ${spec.key}.',
              hint:
                  'Add ${spec.key}=... to your env file, or mark it "required: false" in the schema.',
            ),
          );
        }
        continue;
      }
      final typeError = _checkType(spec, value);
      if (typeError != null) {
        issues.add(
          EnvIssue(
            source: where,
            line: 0,
            column: 0,
            message: 'The value of ${spec.key} is not a valid $typeError.',
            hint:
                'The schema ($source:${spec.line}) expects ${_typeLabel(spec)}.',
          ),
        );
        continue;
      }
      if (spec.pattern != null && !spec.pattern!.hasMatch(value)) {
        issues.add(
          EnvIssue(
            source: where,
            line: 0,
            column: 0,
            message: 'The value of ${spec.key} does not match its pattern.',
            hint: 'See the pattern at $source:${spec.line}.',
          ),
        );
      }
    }
    for (final key in values.keys) {
      if (!specs.containsKey(key)) {
        issues.add(
          EnvIssue(
            source: origins[key] ?? '<env>',
            line: 0,
            column: 0,
            message: '$key is not declared in the schema.',
            hint: 'Add it to $source, or remove it if it is unused.',
            severity: EnvIssueSeverity.warning,
          ),
        );
      }
    }
    return issues;
  }

  static const _typesHint =
      'Types: string, int, double, bool, uri, json, enum.';

  static EnvValueType? _type(String name) => switch (name.toLowerCase()) {
    'string' || 'str' => EnvValueType.string,
    'int' || 'integer' => EnvValueType.int,
    'double' || 'number' || 'decimal' => EnvValueType.double,
    'bool' || 'boolean' => EnvValueType.bool,
    'uri' || 'url' => EnvValueType.uri,
    'json' => EnvValueType.json,
    'enum' => EnvValueType.enumeration,
    _ => null,
  };

  static String _typeLabel(EnvKeySpec spec) => switch (spec.type) {
    EnvValueType.enumeration => 'one of ${spec.values.join(', ')}',
    EnvValueType.uri => 'an absolute URI such as https://api.example.com',
    EnvValueType.int => 'an integer',
    EnvValueType.double => 'a number',
    EnvValueType.bool => 'true/false, 1/0, yes/no or on/off',
    EnvValueType.json => 'a JSON value',
    EnvValueType.string => 'text',
  };

  /// The type name if [value] is invalid for [spec], else `null`.
  static String? _checkType(EnvKeySpec spec, String value) {
    final v = value.trim();
    switch (spec.type) {
      case EnvValueType.string:
        return null;
      case EnvValueType.int:
        return int.tryParse(v) == null ? 'int' : null;
      case EnvValueType.double:
        return double.tryParse(v) == null ? 'number' : null;
      case EnvValueType.bool:
        return const {
              'true',
              'false',
              '1',
              '0',
              'yes',
              'no',
              'on',
              'off',
            }.contains(v.toLowerCase())
            ? null
            : 'bool';
      case EnvValueType.uri:
        final uri = Uri.tryParse(v);
        return uri == null || !uri.hasScheme ? 'absolute URI' : null;
      case EnvValueType.json:
        try {
          jsonDecode(value);
          return null;
        } on FormatException {
          return 'JSON value';
        }
      case EnvValueType.enumeration:
        final lower = v.toLowerCase();
        return spec.values.any((e) => e.toLowerCase() == lower)
            ? null
            : 'choice';
    }
  }
}

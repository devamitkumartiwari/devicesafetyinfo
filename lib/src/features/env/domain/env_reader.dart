import 'dart:convert';

import 'env_exception.dart';
import 'secret_value.dart';

/// Reads config values by key. Implemented by plain-text and encrypted config alike, so app code
/// doesn't change when the mode does.
///
/// For each typed getter: when the key is missing, [fallback] is returned if given, otherwise an
/// [EnvMissingKeysException] is thrown. When the key exists but its value isn't valid for the
/// type, an [EnvTypeException] is thrown, even if a fallback was given, so a typo in the file
/// doesn't go unnoticed.
abstract interface class EnvReader {
  /// The value of [key].
  String string(String key, {String? fallback});

  /// The value of [key] as an `int` (decimal, or hex with `0x`).
  int integer(String key, {int? fallback});

  /// The value of [key] as a `double`.
  double decimal(String key, {double? fallback});

  /// The value of [key] as a `bool`: `true/false`, `1/0`, `yes/no` or `on/off`, any case.
  bool boolean(String key, {bool? fallback});

  /// The value of [key] as an absolute [Uri] (it must have a scheme, such as `https`).
  Uri uri(String key, {Uri? fallback});

  /// The value in [values] whose name matches the value of [key], ignoring case.
  T enumOf<T extends Enum>(String key, List<T> values, {T? fallback});

  /// The value of [key] decoded as JSON.
  Object? json(String key, {Object? fallback});

  /// The value of [key], or `null` if it's missing.
  String? maybe(String key);

  /// Whether [key] exists.
  bool has(String key);

  /// Throws one [EnvMissingKeysException] that lists every key in [keys] that is missing.
  void requireAll(Iterable<String> keys);

  /// Every readable key.
  Set<String> get keys;
}

/// Reads secret values.
abstract interface class SecretReader {
  /// The secret [key]. Call [SecretValue.dispose] when done.
  Future<SecretValue> secret(String key);
}

/// Implements [EnvReader] on top of [lookup].
mixin EnvValueReader implements EnvReader {
  /// The raw value of [key], or `null`.
  String? lookup(String key);

  /// A label for error messages, such as the file name.
  String get sourceLabel;

  String _require(String key) {
    final value = lookup(key);
    if (value != null) return value;
    throw missingKeys([key]);
  }

  /// Builds an [EnvMissingKeysException] for [missing], with typo suggestions.
  EnvMissingKeysException missingKeys(List<String> missing) =>
      EnvMissingKeysException(
        missing,
        suggestions: {for (final k in missing) k: ?suggestKey(k, keys)},
        source: sourceLabel,
      );

  @override
  String string(String key, {String? fallback}) =>
      lookup(key) ?? fallback ?? _require(key);

  @override
  int integer(String key, {int? fallback}) {
    final raw = lookup(key);
    if (raw == null) return fallback ?? (throw missingKeys([key]));
    return int.tryParse(raw.trim()) ??
        (throw EnvTypeException(key, 'int', hint: 'Use digits, e.g. $key=30.'));
  }

  @override
  double decimal(String key, {double? fallback}) {
    final raw = lookup(key);
    if (raw == null) return fallback ?? (throw missingKeys([key]));
    return double.tryParse(raw.trim()) ??
        (throw EnvTypeException(
          key,
          'number',
          hint: 'Use a number, e.g. $key=1.5.',
        ));
  }

  @override
  bool boolean(String key, {bool? fallback}) {
    final raw = lookup(key);
    if (raw == null) return fallback ?? (throw missingKeys([key]));
    return switch (raw.trim().toLowerCase()) {
      'true' || '1' || 'yes' || 'on' => true,
      'false' || '0' || 'no' || 'off' => false,
      _ => throw EnvTypeException(
        key,
        'bool',
        hint: 'Use true/false, 1/0, yes/no or on/off.',
      ),
    };
  }

  @override
  Uri uri(String key, {Uri? fallback}) {
    final raw = lookup(key);
    if (raw == null) return fallback ?? (throw missingKeys([key]));
    final parsed = Uri.tryParse(raw.trim());
    if (parsed == null || !parsed.hasScheme) {
      throw EnvTypeException(
        key,
        'absolute URI',
        hint: 'Include the scheme, e.g. $key=https://api.example.com.',
      );
    }
    return parsed;
  }

  @override
  T enumOf<T extends Enum>(String key, List<T> values, {T? fallback}) {
    final raw = lookup(key);
    if (raw == null) return fallback ?? (throw missingKeys([key]));
    final wanted = raw.trim().toLowerCase();
    for (final v in values) {
      if (v.name.toLowerCase() == wanted) return v;
    }
    throw EnvTypeException(
      key,
      'one of ${values.map((v) => v.name).join(', ')}',
      hint: 'Set $key to one of: ${values.map((v) => v.name).join(', ')}.',
    );
  }

  @override
  Object? json(String key, {Object? fallback}) {
    final raw = lookup(key);
    if (raw == null) return fallback ?? (throw missingKeys([key]));
    try {
      return jsonDecode(raw);
    } on FormatException {
      throw EnvTypeException(
        key,
        'JSON value',
        hint: 'Quote JSON with single quotes, e.g. $key=\'{"a": 1}\'.',
      );
    }
  }

  @override
  String? maybe(String key) => lookup(key);

  @override
  bool has(String key) => lookup(key) != null;

  @override
  void requireAll(Iterable<String> keys) {
    final missing = [
      for (final k in keys)
        if (lookup(k) == null) k,
    ];
    if (missing.isNotEmpty) throw missingKeys(missing);
  }
}

/// The key in [candidates] closest to [key], if it's close enough to be a likely typo.
String? suggestKey(String key, Iterable<String> candidates) {
  String? best;
  var bestDistance = 1 << 30;
  final limit = key.length <= 4 ? 1 : 2;
  final lower = key.toLowerCase();
  for (final c in candidates) {
    if (c == key) continue;
    final d = c.toLowerCase() == lower ? 0 : _distance(lower, c.toLowerCase());
    if (d <= limit && d < bestDistance) {
      best = c;
      bestDistance = d;
    }
  }
  return best;
}

/// Edit distance where an insertion, deletion, substitution or swap of two neighbouring
/// characters each count as one edit.
int _distance(String a, String b) {
  if ((a.length - b.length).abs() > 2) return 1 << 30;
  final d = List.generate(
    a.length + 1,
    (i) =>
        List<int>.generate(b.length + 1, (j) => i == 0 ? j : (j == 0 ? i : 0)),
  );
  for (var i = 1; i <= a.length; i++) {
    for (var j = 1; j <= b.length; j++) {
      final cost = a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1) ? 0 : 1;
      var best = d[i - 1][j] + 1;
      if (d[i][j - 1] + 1 < best) best = d[i][j - 1] + 1;
      if (d[i - 1][j - 1] + cost < best) best = d[i - 1][j - 1] + cost;
      if (i > 1 &&
          j > 1 &&
          a.codeUnitAt(i - 1) == b.codeUnitAt(j - 2) &&
          a.codeUnitAt(i - 2) == b.codeUnitAt(j - 1) &&
          d[i - 2][j - 2] + 1 < best) {
        best = d[i - 2][j - 2] + 1;
      }
      d[i][j] = best;
    }
  }
  return d[a.length][b.length];
}

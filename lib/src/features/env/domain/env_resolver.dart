import 'env_exception.dart';
import 'env_parser.dart';

/// One layer of config: the parsed entries of a file, or literal values from a map.
final class EnvLayer {
  /// A layer of parsed [entries].
  const EnvLayer.parsed(this.source, this.entries) : values = const {};

  /// A layer of literal [values]; they are used as-is, without `${...}` expansion.
  const EnvLayer.literal(this.source, this.values) : entries = const [];

  /// Where the layer came from; reported by `originOf`.
  final String source;

  /// Parsed entries (for [EnvLayer.parsed]).
  final List<EnvEntry> entries;

  /// Literal values (for [EnvLayer.literal]).
  final Map<String, String> values;
}

/// The final key/value map, where each key came from, and every issue found.
final class ResolvedEnv {
  /// Creates a resolved env.
  const ResolvedEnv(this.values, this.origins, this.issues);

  /// Final values.
  final Map<String, String> values;

  /// The layer each key's final value came from.
  final Map<String, String> origins;

  /// Problems found while resolving references.
  final List<EnvIssue> issues;
}

/// Merges [layers] (later layers win) and expands `${...}` references.
///
/// References are expanded after merging, against the final values, so an override of
/// `API_HOST` also changes `API_URL=https://${API_HOST}/v1` from an earlier layer, and a
/// reference may point to a key defined later in the file. Cycles are reported, not followed.
/// An undefined reference is an error when [strict], otherwise a warning that inserts `''`.
ResolvedEnv resolveEnv(List<EnvLayer> layers, {bool strict = true}) {
  final templates = <String, EnvEntry>{};
  final literals = <String, String>{};
  final origins = <String, String>{};
  for (final layer in layers) {
    for (final entry in layer.entries) {
      templates[entry.key] = entry;
      literals.remove(entry.key);
      origins[entry.key] = layer.source;
    }
    layer.values.forEach((key, value) {
      literals[key] = value;
      templates.remove(key);
      origins[key] = layer.source;
    });
  }
  return _Resolver(templates, literals, strict).run(origins);
}

final class _Resolver {
  _Resolver(this.templates, this.literals, this.strict);

  final Map<String, EnvEntry> templates;
  final Map<String, String> literals;
  final bool strict;
  final Map<String, String> done = {};
  final List<String> path = [];
  final Set<String> reportedCycles = {};
  final List<EnvIssue> issues = [];

  ResolvedEnv run(Map<String, String> origins) {
    final values = <String, String>{};
    for (final key in origins.keys) {
      values[key] = resolve(key)!;
    }
    return ResolvedEnv(values, origins, issues);
  }

  String? resolve(String key) {
    final literal = literals[key];
    if (literal != null) return literal;
    final cached = done[key];
    if (cached != null) return cached;
    final entry = templates[key];
    if (entry == null) return null;
    if (path.contains(key)) {
      final cycle = [...path.sublist(path.indexOf(key)), key];
      final id = ([...cycle]..sort()).join(',');
      if (reportedCycles.add(id)) {
        issues.add(
          EnvIssue(
            source: entry.source,
            line: entry.line,
            column: entry.column,
            message: 'Circular reference: ${cycle.join(' -> ')}.',
            hint: 'Break the loop by giving one of these keys a plain value.',
          ),
        );
      }
      return '';
    }
    path.add(key);
    final value = render(entry.parts, entry);
    path.removeLast();
    return done[key] = value;
  }

  String render(List<EnvTemplatePart> parts, EnvEntry owner) {
    if (parts.length == 1 && parts.single is EnvLiteral) {
      return (parts.single as EnvLiteral).text;
    }
    final out = StringBuffer();
    for (final part in parts) {
      switch (part) {
        case EnvLiteral(:final text):
          out.write(text);
        case EnvReference(:final name, :final op, :final argument):
          final value = resolve(name);
          switch (op) {
            case EnvReferenceOp.plain:
              if (value == null) {
                issues.add(
                  EnvIssue(
                    source: owner.source,
                    line: part.line,
                    column: part.column,
                    message:
                        '${owner.key} references $name, which is not defined.',
                    hint: 'Define $name, or write \${$name:-default}.',
                    severity: strict
                        ? EnvIssueSeverity.error
                        : EnvIssueSeverity.warning,
                  ),
                );
              } else {
                out.write(value);
              }
            case EnvReferenceOp.fallback:
              out.write(
                value == null || value.isEmpty
                    ? render(argument, owner)
                    : value,
              );
            case EnvReferenceOp.require:
              if (value == null || value.isEmpty) {
                final custom = render(argument, owner);
                issues.add(
                  EnvIssue(
                    source: owner.source,
                    line: part.line,
                    column: part.column,
                    message:
                        '$name is required by ${owner.key}'
                        '${custom.isEmpty ? '' : ': $custom'}.',
                    hint: 'Set $name to a non-empty value.',
                  ),
                );
              } else {
                out.write(value);
              }
          }
      }
    }
    return out.toString();
  }
}

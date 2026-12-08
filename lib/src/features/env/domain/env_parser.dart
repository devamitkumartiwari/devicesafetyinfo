import 'env_exception.dart';

/// A piece of a value: literal text or a reference to another key.
sealed class EnvTemplatePart {
  const EnvTemplatePart();
}

/// Literal text inside a value.
final class EnvLiteral extends EnvTemplatePart {
  /// Creates a literal part.
  const EnvLiteral(this.text);

  /// The text.
  final String text;
}

/// How a `${NAME...}` reference treats an unset or empty key.
enum EnvReferenceOp {
  /// `$NAME` or `${NAME}`: insert the value.
  plain,

  /// `${NAME:-default}`: insert `default` when NAME is unset or empty.
  fallback,

  /// `${NAME:?message}`: fail with `message` when NAME is unset or empty.
  require,
}

/// A reference to another key, such as `${API_HOST}`.
final class EnvReference extends EnvTemplatePart {
  /// Creates a reference.
  const EnvReference(
    this.name, {
    required this.line,
    required this.column,
    this.op = EnvReferenceOp.plain,
    this.argument = const [],
  });

  /// The referenced key.
  final String name;

  /// What to do when the key is unset or empty.
  final EnvReferenceOp op;

  /// The default value or error message (for [EnvReferenceOp.fallback] and
  /// [EnvReferenceOp.require]).
  final List<EnvTemplatePart> argument;

  /// 1-based position of the `$`.
  final int line, column;
}

/// One `KEY=value` line.
final class EnvEntry {
  /// Creates an entry.
  const EnvEntry({
    required this.key,
    required this.parts,
    required this.source,
    required this.line,
    required this.column,
  });

  /// The key.
  final String key;

  /// The value, as literal text and references.
  final List<EnvTemplatePart> parts;

  /// Where the entry came from.
  final String source;

  /// 1-based position of the key.
  final int line, column;

  /// The value when it has no references, otherwise `null`.
  String? get literalValue {
    if (parts.isEmpty) return '';
    if (parts.length == 1 && parts.single is EnvLiteral) {
      return (parts.single as EnvLiteral).text;
    }
    if (parts.every((p) => p is EnvLiteral)) {
      return parts.map((p) => (p as EnvLiteral).text).join();
    }
    return null;
  }
}

/// The result of [EnvParser.parse]: the entries in file order, and every issue found.
final class EnvParseResult {
  /// Creates a result.
  const EnvParseResult(this.entries, this.issues);

  /// The entries, in file order (duplicates included; the last one wins).
  final List<EnvEntry> entries;

  /// Every problem found. Lines with errors are not in [entries].
  final List<EnvIssue> issues;

  /// Whether any issue is an error.
  bool get hasErrors => issues.any((i) => i.isError);
}

/// Parses env text. Pure Dart: works in isolates, CLIs and build hooks.
///
/// Rules:
/// * `KEY=value`, one per line. Keys match `[A-Za-z_][A-Za-z0-9_.]*`. An `export ` prefix is
///   allowed.
/// * Blank lines and lines starting with `#` are ignored. In an unquoted value, `#` starts a
///   comment only when whitespace comes before it, so `COLOR=#ff0000` keeps its value.
/// * Unquoted values are trimmed. `$NAME`, `${NAME}`, `${NAME:-default}` and `${NAME:?message}`
///   insert other keys; write `\$` for a literal `$`.
/// * `'single'` and `` `backtick` `` quotes are literal (no escapes, no references) and may span
///   lines.
/// * `"double"` quotes may span lines, support references and the escapes `\n \t \r \\ \" \$`,
///   `\uXXXX` and `\u{X...}`.
/// * A UTF-8 byte-order mark is skipped; CRLF and CR line endings are accepted.
final class EnvParser {
  /// Creates a parser with size limits.
  const EnvParser({this.maxLength = 1 << 20, this.maxValueLength = 64 * 1024});

  /// The longest accepted text, in UTF-16 code units (default 1 MiB).
  final int maxLength;

  /// The longest accepted value, in UTF-16 code units (default 64 KiB).
  final int maxValueLength;

  /// Parses [text]. [source] labels issues. When [strict], a duplicate key is an error;
  /// otherwise it is a warning and the last definition wins.
  EnvParseResult parse(
    String text, {
    String source = '<string>',
    bool strict = true,
  }) {
    if (text.length > maxLength) {
      return EnvParseResult(const [], [
        EnvIssue(
          source: source,
          line: 0,
          column: 0,
          message: 'The env text is larger than ${maxLength ~/ 1024} KiB.',
          hint: 'Split it into several files, or keep large data out of env config.',
        ),
      ]);
    }
    if (text.startsWith('﻿')) text = text.substring(1);
    text = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    return _Parser(text, source, strict, maxValueLength).run();
  }
}

const int _nl = 0x0A, _space = 0x20, _tab = 0x09, _hash = 0x23, _eq = 0x3D;
const int _sq = 0x27, _dq = 0x22, _bt = 0x60, _bs = 0x5C, _dollar = 0x24;
const int _lbrace = 0x7B, _rbrace = 0x7D, _colon = 0x3A, _dash = 0x2D;
const int _question = 0x3F;

bool _isKeyStart(int c) =>
    (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F;
bool _isKeyChar(int c) =>
    _isKeyStart(c) || (c >= 0x30 && c <= 0x39) || c == 0x2E;
bool _isBareRefChar(int c) => _isKeyChar(c) && c != 0x2E;
bool _isInlineSpace(int c) => c == _space || c == _tab;

/// Thrown inside a value; the parser records it and skips the line.
final class _ValueError implements Exception {
  _ValueError(this.message, this.line, this.column, [this.hint]);
  final String message;
  final int line, column;
  final String? hint;
}

enum _Mode { unquoted, doubleQuoted }

final class _Parser {
  _Parser(this.text, this.source, this.strict, this.maxValueLength);

  final String text;
  final String source;
  final bool strict;
  final int maxValueLength;

  int pos = 0;
  int line = 1;
  int lineStart = 0;

  final List<EnvEntry> entries = [];
  final List<EnvIssue> issues = [];
  final Map<String, int> firstLine = {};

  bool get atEnd => pos >= text.length;
  int get peek => atEnd ? -1 : text.codeUnitAt(pos);
  int peekAt(int offset) =>
      pos + offset < text.length ? text.codeUnitAt(pos + offset) : -1;
  int get column => pos - lineStart + 1;

  int next() {
    final c = text.codeUnitAt(pos++);
    if (c == _nl) {
      line++;
      lineStart = pos;
    }
    return c;
  }

  void skipInlineSpace() {
    while (_isInlineSpace(peek)) {
      next();
    }
  }

  /// Moves to the start of the next line.
  void skipLine() {
    while (!atEnd && peek != _nl) {
      next();
    }
    if (!atEnd) next();
  }

  void issue(
    String message, {
    int? atLine,
    int? atColumn,
    String? hint,
    EnvIssueSeverity severity = EnvIssueSeverity.error,
  }) => issues.add(
    EnvIssue(
      source: source,
      line: atLine ?? line,
      column: atColumn ?? column,
      message: message,
      hint: hint,
      severity: severity,
    ),
  );

  EnvParseResult run() {
    while (!atEnd) {
      skipInlineSpace();
      if (atEnd) break;
      if (peek == _nl) {
        next();
        continue;
      }
      if (peek == _hash) {
        skipLine();
        continue;
      }
      parseLine();
    }
    return EnvParseResult(entries, issues);
  }

  void parseLine() {
    if (text.startsWith('export', pos) && _isInlineSpace(peekAt(6))) {
      for (var i = 0; i < 6; i++) {
        next();
      }
      skipInlineSpace();
    }
    final keyLine = line, keyColumn = column;
    if (!_isKeyStart(peek)) {
      issue(
        'Expected a key name such as API_URL.',
        hint: 'A key starts with a letter or "_" and contains letters, digits, "_" or ".".',
      );
      skipLine();
      return;
    }
    final keyStart = pos;
    while (_isKeyChar(peek)) {
      next();
    }
    final key = text.substring(keyStart, pos);
    skipInlineSpace();
    if (peek != _eq) {
      issue('Expected "=" after $key.', hint: 'Write $key=value.');
      skipLine();
      return;
    }
    next();
    final hadSpace = _isInlineSpace(peek);
    skipInlineSpace();

    // State at the start of the value, to recover from an unterminated quote.
    final saved = (pos, line, lineStart);
    final List<EnvTemplatePart> parts;
    try {
      final c = peek;
      if (c == _sq || c == _bt) {
        parts = [EnvLiteral(literalQuoted())];
        finishAfterQuote(key);
      } else if (c == _dq) {
        final openLine = line, openColumn = column;
        next();
        parts = template(_Mode.doubleQuoted, inBraces: false);
        if (atEnd) {
          throw _ValueError(
            'The double quote opened here for $key is never closed.',
            openLine,
            openColumn,
            'Add a closing ".',
          );
        }
        next(); // closing quote
        finishAfterQuote(key);
      } else {
        parts = trimEnd(
          template(_Mode.unquoted, inBraces: false, lastWasSpace: hadSpace),
        );
        if (peek == _hash) skipLine();
        if (!atEnd && peek == _nl) next();
      }
    } on _ValueError catch (e) {
      issue(e.message, atLine: e.line, atColumn: e.column, hint: e.hint);
      // Rewind to the value's line so later lines are still parsed.
      pos = saved.$1;
      line = saved.$2;
      lineStart = saved.$3;
      skipLine();
      return;
    }

    final length = parts.fold<int>(
      0,
      (n, p) => n + (p is EnvLiteral ? p.text.length : 0),
    );
    if (length > maxValueLength) {
      issue(
        'The value of $key is longer than ${maxValueLength ~/ 1024} KiB.',
        atLine: keyLine,
        atColumn: keyColumn,
        hint: 'Keep large data out of env config.',
      );
      return;
    }

    final previous = firstLine[key];
    if (previous != null) {
      issue(
        'Duplicate key $key (first defined on line $previous).',
        atLine: keyLine,
        atColumn: keyColumn,
        hint: strict
            ? 'Remove one of the definitions.'
            : 'The last definition wins. Remove one to silence this warning.',
        severity: strict ? EnvIssueSeverity.error : EnvIssueSeverity.warning,
      );
    } else {
      firstLine[key] = keyLine;
    }
    entries.add(
      EnvEntry(
        key: key,
        parts: parts,
        source: source,
        line: keyLine,
        column: keyColumn,
      ),
    );
  }

  /// Reads a `'...'` or `` `...` `` value: no escapes, may span lines.
  String literalQuoted() {
    final openLine = line, openColumn = column;
    final quote = next();
    final start = pos;
    while (!atEnd && peek != quote) {
      next();
    }
    if (atEnd) {
      final q = String.fromCharCode(quote);
      throw _ValueError(
        'The $q quote opened here is never closed.',
        openLine,
        openColumn,
        'Add a closing $q.',
      );
    }
    final value = text.substring(start, pos);
    next();
    return value;
  }

  /// After a closing quote only whitespace and a `# comment` may follow.
  void finishAfterQuote(String key) {
    skipInlineSpace();
    if (atEnd) return;
    if (peek == _nl) {
      next();
      return;
    }
    if (peek == _hash) {
      skipLine();
      return;
    }
    throw _ValueError(
      'Unexpected text after the closing quote of $key.',
      line,
      column,
      'Put the whole value inside the quotes, or start a comment with "#".',
    );
  }

  /// Reads a value with references. Stops before the end of line or comment (unquoted), the
  /// closing `"` (double-quoted) or the closing `}` (inside `${...}`).
  List<EnvTemplatePart> template(
    _Mode mode, {
    required bool inBraces,
    bool lastWasSpace = false,
  }) {
    final parts = <EnvTemplatePart>[];
    final buffer = StringBuffer();
    void flush() {
      if (buffer.isEmpty) return;
      parts.add(EnvLiteral(buffer.toString()));
      buffer.clear();
    }

    while (!atEnd) {
      final c = peek;
      if (mode == _Mode.unquoted) {
        if (c == _nl) break;
        if (c == _hash && lastWasSpace && !inBraces) break;
      } else if (c == _dq) {
        if (!inBraces) break;
        throw _ValueError(
          'A "\${" reference is not closed before the closing quote.',
          line,
          column,
          'Add "}".',
        );
      }
      if (inBraces && c == _rbrace) break;
      if (inBraces && c == _nl && mode == _Mode.unquoted) break;

      if (c == _bs) {
        escape(mode, buffer);
        lastWasSpace = false;
        continue;
      }
      if (c == _dollar) {
        final ref = reference(mode);
        if (ref == null) {
          buffer.writeCharCode(next());
        } else {
          flush();
          parts.add(ref);
        }
        lastWasSpace = false;
        continue;
      }
      buffer.writeCharCode(next());
      lastWasSpace = _isInlineSpace(c);
    }
    flush();
    return parts;
  }

  void escape(_Mode mode, StringBuffer out) {
    final escLine = line, escColumn = column;
    next(); // backslash
    final c = peek;
    if (mode == _Mode.unquoted) {
      // Only \$ is special outside quotes; other backslashes are kept (Windows paths, regexes).
      if (c == _dollar) {
        out.writeCharCode(next());
      } else {
        out.writeCharCode(_bs);
      }
      return;
    }
    if (atEnd) {
      throw _ValueError(
        'The value ends with a lone "\\".',
        escLine,
        escColumn,
        'Write "\\\\" for a backslash.',
      );
    }
    next();
    switch (c) {
      case 0x6E: // n
        out.write('\n');
      case 0x74: // t
        out.write('\t');
      case 0x72: // r
        out.write('\r');
      case _bs || _dq || _dollar:
        out.writeCharCode(c);
      case 0x75: // u
        out.write(unicodeEscape(escLine, escColumn));
      default:
        issue(
          'Unknown escape "\\${String.fromCharCode(c)}"; it was kept as written.',
          atLine: escLine,
          atColumn: escColumn,
          hint: r'Supported escapes: \n \t \r \\ \" \$ \uXXXX \u{X...}.',
          severity: EnvIssueSeverity.warning,
        );
        out
          ..writeCharCode(_bs)
          ..writeCharCode(c);
    }
  }

  String unicodeEscape(int escLine, int escColumn) {
    String hex;
    if (peek == _lbrace) {
      next();
      final start = pos;
      while (!atEnd && peek != _rbrace && pos - start <= 6) {
        next();
      }
      hex = text.substring(start, pos);
      if (peek != _rbrace) hex = '';
      if (!atEnd) next();
    } else {
      final end = pos + 4 > text.length ? text.length : pos + 4;
      hex = text.substring(pos, end);
      while (pos < end) {
        next();
      }
      if (hex.length != 4) hex = '';
    }
    final code = int.tryParse(hex, radix: 16);
    if (hex.isEmpty || code == null || code > 0x10FFFF) {
      throw _ValueError(
        'Invalid unicode escape.',
        escLine,
        escColumn,
        r'Write \uXXXX with 4 hex digits, or \u{X...} with 1 to 6.',
      );
    }
    return String.fromCharCode(code);
  }

  /// Parses `$NAME`, `${NAME}`, `${NAME:-x}` or `${NAME:?x}` at the current `$`. Returns `null`
  /// (consuming nothing) when the `$` doesn't start a reference.
  EnvReference? reference(_Mode mode) {
    final refLine = line, refColumn = column;
    if (peekAt(1) == _lbrace) {
      next();
      next();
      if (!_isKeyStart(peek)) {
        throw _ValueError(
          r'Expected a key name after "${".',
          refLine,
          refColumn,
          r'Write ${NAME}, or \$ for a literal "$".',
        );
      }
      final start = pos;
      while (_isKeyChar(peek)) {
        next();
      }
      final name = text.substring(start, pos);
      var op = EnvReferenceOp.plain;
      var argument = const <EnvTemplatePart>[];
      if (peek == _colon && (peekAt(1) == _dash || peekAt(1) == _question)) {
        op = peekAt(1) == _dash
            ? EnvReferenceOp.fallback
            : EnvReferenceOp.require;
        next();
        next();
        argument = template(mode, inBraces: true);
      }
      if (peek != _rbrace) {
        throw _ValueError(
          '"\${$name" is not closed.',
          refLine,
          refColumn,
          'Add "}". Supported forms: \${$name}, \${$name:-default}, \${$name:?message}.',
        );
      }
      next();
      return EnvReference(
        name,
        line: refLine,
        column: refColumn,
        op: op,
        argument: argument,
      );
    }
    if (_isKeyStart(peekAt(1))) {
      next();
      final start = pos;
      while (_isBareRefChar(peek)) {
        next();
      }
      return EnvReference(
        text.substring(start, pos),
        line: refLine,
        column: refColumn,
      );
    }
    return null;
  }

  /// Trims trailing whitespace from an unquoted value.
  static List<EnvTemplatePart> trimEnd(List<EnvTemplatePart> parts) {
    if (parts.isEmpty || parts.last is! EnvLiteral) return parts;
    final trimmed = (parts.last as EnvLiteral).text.trimRight();
    return [
      ...parts.take(parts.length - 1),
      if (trimmed.isNotEmpty) EnvLiteral(trimmed),
    ];
  }
}

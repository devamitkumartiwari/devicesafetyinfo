import 'dart:convert';
import 'dart:typed_data';

/// Something that must not appear in a build or a commit, such as a secret value.
final class Needle {
  /// Creates a needle. [label] is printed instead of the value, e.g. `PAYMENT_KEY (value)`.
  Needle(this.label, String value, {this.isError = true})
    : _forms = _encodings(utf8.encode(value));

  /// What is printed when it is found. Never the value itself.
  final String label;

  /// Whether a hit is an error (values) or only a warning (key names, which can collide with
  /// ordinary words).
  final bool isError;

  final List<(String, String)> _forms;

  /// The encodings searched for: `(form, latin1 text)`.
  List<(String, String)> get forms => _forms;

  static List<(String, String)> _encodings(List<int> bytes) {
    final forms = <(String, String)>[
      ('text', latin1.decode(bytes)),
      (
        'UTF-16',
        latin1.decode([
          for (final b in bytes) ...[b, 0],
        ]),
      ),
      ('hex', bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join()),
    ];
    // Base64 of the value inside a longer base64 stream depends on where it starts, so search
    // the part that is the same for each of the three alignments.
    for (var shift = 0; shift < 3; shift++) {
      final rest = bytes.sublist(shift.clamp(0, bytes.length));
      final whole = rest.length - rest.length % 3;
      if (whole < 6) continue;
      forms.add(('base64', base64.encode(rest.sublist(0, whole))));
    }
    return forms;
  }
}

/// A [Needle] found in a file.
final class Hit {
  /// Creates a hit.
  const Hit(this.file, this.needle, this.form);

  /// The file (or archive entry).
  final String file;

  /// What was found.
  final Needle needle;

  /// The encoding it was found in.
  final String form;
}

/// Searches [bytes] (named [file]) for every needle in every encoding.
List<Hit> searchBytes(String file, Uint8List bytes, List<Needle> needles) {
  if (needles.isEmpty) return const [];
  final haystack = latin1.decode(bytes);
  return [
    for (final n in needles)
      for (final (form, text) in n.forms)
        if (haystack.contains(text)) Hit(file, n, form),
  ];
}

/// A well-known secret format, recognised without knowing the value.
final class SecretPattern {
  /// Creates a pattern.
  const SecretPattern(this.label, this.pattern);

  /// What kind of secret it is.
  final String label;

  /// The regular expression.
  final String pattern;
}

/// Formats of common credentials.
const List<SecretPattern> knownSecretPatterns = [
  SecretPattern('AWS access key id', r'\bAKIA[0-9A-Z]{16}\b'),
  SecretPattern('Stripe live secret key', r'\b[sr]k_live_[0-9a-zA-Z]{16,}'),
  SecretPattern('Google API key', r'\bAIza[0-9A-Za-z_\-]{35}\b'),
  SecretPattern('GitHub token', r'\bgh[pousr]_[A-Za-z0-9]{36,}\b'),
  SecretPattern('Slack token', r'\bxox[baprs]-[A-Za-z0-9-]{10,}'),
  SecretPattern('Anthropic API key', r'\bsk-ant-[A-Za-z0-9_\-]{20,}'),
  SecretPattern('OpenAI API key', r'\bsk-(?:proj-)?[A-Za-z0-9]{32,}\b'),
  SecretPattern(
    'private key',
    r'-----BEGIN (?:RSA |EC |DSA |OPENSSH |ENCRYPTED )?PRIVATE KEY-----',
  ),
];

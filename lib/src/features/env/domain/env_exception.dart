/// Errors raised by the env-config feature (`package:device_safety_info/env.dart`).
///
/// Every message says *what* went wrong, *where* (file:line:column when known) and *how to fix
/// it*. Messages never contain a configuration value, so they are safe to log or report.
///
/// This family is separate from `DeviceSafetyException` on purpose: adding subtypes to that
/// sealed class would break exhaustive `switch` statements in existing apps.
sealed class EnvException implements Exception {
  const EnvException(this.message, {this.hint});

  /// What went wrong.
  final String message;

  /// How to fix it, if there is a known fix.
  final String? hint;

  String get _name;

  @override
  String toString() =>
      '$_name: $message${hint == null ? '' : '\n  Fix: $hint'}';
}

/// How serious an [EnvIssue] is.
enum EnvIssueSeverity {
  /// The line was skipped (lenient mode) or loading failed (strict mode).
  error,

  /// Loading continued, but the input is probably not what was intended.
  warning,
}

/// One problem found in an env source, with its location.
final class EnvIssue {
  /// Creates an issue.
  const EnvIssue({
    required this.source,
    required this.line,
    required this.column,
    required this.message,
    this.severity = EnvIssueSeverity.error,
    this.hint,
  });

  /// The file, asset or label the text came from.
  final String source;

  /// 1-based line number (0 when the issue isn't tied to a line).
  final int line;

  /// 1-based column number (0 when the issue isn't tied to a column).
  final int column;

  /// What is wrong. Never contains a value.
  final String message;

  /// Error or warning.
  final EnvIssueSeverity severity;

  /// How to fix it, if known.
  final String? hint;

  /// Whether this is an [EnvIssueSeverity.error].
  bool get isError => severity == EnvIssueSeverity.error;

  /// `source:line:column`, or just `source` when there is no position.
  String get location => line == 0
      ? source
      : column == 0
      ? '$source:$line'
      : '$source:$line:$column';

  @override
  String toString() =>
      '$location: ${severity.name}: $message${hint == null ? '' : ' ($hint)'}';
}

/// The env source (asset, file, secure bundle) doesn't exist.
final class EnvFileNotFoundException extends EnvException {
  /// Creates the exception for [source].
  const EnvFileNotFoundException(this.source, {super.hint})
    : super('Env source "$source" was not found.');

  /// The missing source.
  final String source;

  @override
  String get _name => 'EnvFileNotFoundException';
}

/// The env text has syntax errors. [issues] lists every one of them, not only the first.
final class EnvParseException extends EnvException {
  /// Creates the exception from [issues].
  EnvParseException(this.issues)
    : super(
        '${issues.where((i) => i.isError).length} problem(s) in env config:\n'
        '${issues.where((i) => i.isError).map((i) => '  - $i').join('\n')}',
      );

  /// Every problem found (errors and warnings).
  final List<EnvIssue> issues;

  @override
  String get _name => 'EnvParseException';
}

/// Required keys are missing.
final class EnvMissingKeysException extends EnvException {
  /// Creates the exception for [keys]; [suggestions] maps a missing key to a close existing one.
  EnvMissingKeysException(
    this.keys, {
    this.suggestions = const {},
    String? source,
  }) : super(
         'Missing key${keys.length == 1 ? '' : 's'} '
         '${keys.map((k) => suggestions[k] == null ? k : '$k (did you mean ${suggestions[k]}?)').join(', ')}'
         '${source == null ? '' : ' in $source'}.',
         hint:
             'Add ${keys.map((k) => '$k=...').join(', ')} to your env file, or pass a fallback.',
       );

  /// The missing keys.
  final List<String> keys;

  /// A close existing key for each missing key that looks like a typo.
  final Map<String, String> suggestions;

  @override
  String get _name => 'EnvMissingKeysException';
}

/// A value exists but can't be read as the requested type.
final class EnvTypeException extends EnvException {
  /// Creates the exception. The offending value is deliberately not included.
  EnvTypeException(this.key, this.expected, {String? hint})
    : super(
        'The value of $key is not a valid $expected.',
        hint: hint ?? 'Check the value of $key in your env file.',
      );

  /// The key that was read.
  final String key;

  /// The type that was expected, e.g. `int`.
  final String expected;

  @override
  String get _name => 'EnvTypeException';
}

/// The env doesn't match its schema.
final class EnvSchemaException extends EnvException {
  /// Creates the exception from [issues].
  EnvSchemaException(this.issues)
    : super(
        'Env config does not match its schema:\n'
        '${issues.map((i) => '  - $i').join('\n')}',
      );

  /// Every schema violation.
  final List<EnvIssue> issues;

  @override
  String get _name => 'EnvSchemaException';
}

/// The env was used before it was loaded.
final class EnvNotInitializedException extends EnvException {
  /// Creates the exception.
  const EnvNotInitializedException()
    : super(
        'AppEnv was used before it was initialized.',
        hint:
            'Call `await AppEnv.init();` in main() before runApp(), '
            'or AppEnv.forTesting({...}) in tests.',
      );

  @override
  String get _name => 'EnvNotInitializedException';
}

/// The env is set up in a way that would leak secrets, such as a secret key served from a
/// readable plain-text file in a release build.
final class EnvMisconfiguredException extends EnvException {
  /// Creates the exception.
  const EnvMisconfiguredException(super.message, {super.hint});

  @override
  String get _name => 'EnvMisconfiguredException';
}

/// Encrypted config failed authentication: it was modified, belongs to another app or build, or
/// the app itself was tampered with.
final class EnvIntegrityException extends EnvException {
  /// Creates the exception.
  const EnvIntegrityException(super.message, {super.hint});

  @override
  String get _name => 'EnvIntegrityException';
}

/// The tamper guard refused to decrypt because the device or app looks compromised.
final class EnvGuardRefusedException extends EnvException {
  /// Creates the exception; [signals] are the signal ids that caused the refusal.
  EnvGuardRefusedException(this.signals)
    : super(
        'Secure config was not decrypted because the app environment looks compromised '
        '(${signals.join(', ')}).',
        hint:
            'This is expected on hooked or debugged devices. Lower the guard '
            '(EnvGuard.none) only for local debugging.',
      );

  /// The signal ids that caused the refusal.
  final List<String> signals;

  @override
  String get _name => 'EnvGuardRefusedException';
}

/// The env server could not be reached, or refused the request.
final class EnvRemoteException extends EnvException {
  /// Creates the exception.
  const EnvRemoteException(
    super.message, {
    this.statusCode,
    this.reason,
    super.hint,
  });

  /// HTTP status, when the server answered.
  final int? statusCode;

  /// The server's error code (e.g. `attestation_failed`, `revoked`), when it sent one.
  final String? reason;

  @override
  String get _name => 'EnvRemoteException';
}

/// A biometric secret was read without a successful biometric prompt, or the prompt failed.
final class EnvLockedException extends EnvException {
  /// Creates the exception. [reason] is the biometric failure (e.g. `cancelled`,
  /// `enrollmentChanged`), when there was one.
  const EnvLockedException(super.message, {this.reason, super.hint});

  /// Why the unlock failed, when known.
  final String? reason;

  @override
  String get _name => 'EnvLockedException';
}

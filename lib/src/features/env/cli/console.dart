/// Output for CLI commands, with problem counts for the exit code.
final class Console {
  /// Writes to [out].
  Console(this.out);

  /// Where text goes.
  final StringSink out;

  /// Errors reported.
  int errors = 0;

  /// Warnings reported.
  int warnings = 0;

  /// A heading.
  void section(String title) => out.writeln('\n$title');

  /// Something that's fine.
  void ok(String message) => out.writeln('  ✔ $message');

  /// Neutral information.
  void info(String message) => out.writeln('  • $message');

  /// A problem that doesn't fail the command.
  void warn(String message, {String? fix}) {
    warnings++;
    out.writeln('  ! $message');
    if (fix != null) out.writeln('    Fix: $fix');
  }

  /// A problem that fails the command.
  void error(String message, {String? fix}) {
    errors++;
    out.writeln('  ✖ $message');
    if (fix != null) out.writeln('    Fix: $fix');
  }

  /// Plain text.
  void line([String text = '']) => out.writeln(text);

  /// 1 when there were errors, else 0.
  int get exitCode => errors > 0 ? 1 : 0;

  /// One-line summary.
  void summary() => out.writeln(
    '\n${errors == 0 ? 'Done' : 'Failed'}: $errors error${errors == 1 ? '' : 's'}, '
    '$warnings warning${warnings == 1 ? '' : 's'}.',
  );
}

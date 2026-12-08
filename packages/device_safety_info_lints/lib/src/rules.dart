// Rules for SecretValue from package:device_safety_info/env.dart.
import 'package:analyzer/analysis_rule/analysis_rule.dart';
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';

/// Whether [type] is device_safety_info's `SecretValue`.
bool isSecretValue(DartType? type) {
  if (type is! InterfaceType) return false;
  final element = type.element;
  return element.name == 'SecretValue' &&
      element.library.uri.toString().startsWith('package:device_safety_info/');
}

/// Whether [node] is `<SecretValue>.unsafeString()`.
bool isUnsafeString(MethodInvocation node) =>
    node.methodName.name == 'unsafeString' &&
    isSecretValue(node.realTarget?.staticType);

/// The parameters of callbacks passed to `<SecretValue>.use(...)` that enclose [node]: those
/// are the raw secret bytes.
Set<Element> _secretCallbackParams(AstNode node) {
  final result = <Element>{};
  for (AstNode? n = node; n != null; n = n.parent) {
    if (n is FunctionExpression) {
      final call = n.parent?.parent;
      if (call is MethodInvocation &&
          call.methodName.name == 'use' &&
          isSecretValue(call.realTarget?.staticType)) {
        for (final p in n.parameters?.parameters ?? const <FormalParameter>[]) {
          final e = p.declaredFragment?.element;
          if (e != null) result.add(e);
        }
      }
    }
  }
  return result;
}

const _logFunctions = {'print', 'debugPrint', 'log', 'debugPrintStack'};

/// Flags `print`, `debugPrint` and `log` calls whose arguments include a secret's text
/// (`unsafeString()`) or its raw bytes (the `use` callback's parameter).
class SecretInLog extends AnalysisRule {
  /// The diagnostic.
  static const LintCode code = LintCode(
    'env_secret_in_log',
    'A secret value is written to a log.',
    correctionMessage:
        'Remove it. A SecretValue prints as SecretValue(***); log that, or log the key name.',
    severity: DiagnosticSeverity.WARNING,
  );

  /// Creates the rule.
  SecretInLog()
    : super(
        name: 'env_secret_in_log',
        description: 'Secret values must not reach print, debugPrint or log.',
      );

  @override
  DiagnosticCode get diagnosticCode => code;

  @override
  void registerNodeProcessors(
    RuleVisitorRegistry registry,
    RuleContext context,
  ) {
    registry.addMethodInvocation(this, _LogVisitor(this));
  }
}

class _LogVisitor extends SimpleAstVisitor<void> {
  _LogVisitor(this.rule);
  final SecretInLog rule;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (!_logFunctions.contains(node.methodName.name)) return;
    final secretParams = _secretCallbackParams(node);
    for (final arg in node.argumentList.arguments) {
      final finder = _SecretFinder(secretParams);
      arg.accept(finder);
      if (finder.found) {
        rule.reportAtNode(arg);
        return;
      }
    }
  }
}

/// Reading only these from a secret's text or bytes reveals nothing worth hiding.
const _harmless = {'length', 'isEmpty', 'isNotEmpty', 'runtimeType'};

bool _onlyHarmless(AstNode node) {
  final parent = node.parent;
  return switch (parent) {
    PropertyAccess(:final propertyName) => _harmless.contains(
      propertyName.name,
    ),
    PrefixedIdentifier(:final prefix, :final identifier) =>
      prefix == node && _harmless.contains(identifier.name),
    _ => false,
  };
}

class _SecretFinder extends RecursiveAstVisitor<void> {
  _SecretFinder(this.secretParams);
  final Set<Element> secretParams;
  bool found = false;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (isUnsafeString(node)) {
      if (!_onlyHarmless(node)) found = true;
      return;
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final e = node.element;
    if (e != null && secretParams.contains(e) && !_onlyHarmless(node)) {
      found = true;
    }
  }
}

/// Flags `unsafeString()`: the copy is a Dart `String` that can't be wiped from memory.
class UnsafeSecretString extends AnalysisRule {
  /// The diagnostic.
  static const LintCode code = LintCode(
    'env_unsafe_secret_string',
    "unsafeString() makes a copy of the secret that can't be wiped.",
    correctionMessage:
        'Prefer secret.use((bytes) => ...) when the consumer accepts bytes; otherwise keep '
        'the string short-lived and ignore this line.',
  );

  /// Creates the rule.
  UnsafeSecretString()
    : super(
        name: 'env_unsafe_secret_string',
        description: 'Prefer SecretValue.use over unsafeString().',
      );

  @override
  DiagnosticCode get diagnosticCode => code;

  @override
  void registerNodeProcessors(
    RuleVisitorRegistry registry,
    RuleContext context,
  ) {
    registry.addMethodInvocation(this, _UnsafeVisitor(this));
  }
}

class _UnsafeVisitor extends SimpleAstVisitor<void> {
  _UnsafeVisitor(this.rule);
  final UnsafeSecretString rule;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (isUnsafeString(node)) rule.reportAtNode(node.methodName);
  }
}

/// Flags a local `SecretValue` that is never disposed (and never handed elsewhere).
class SecretNotDisposed extends AnalysisRule {
  /// The diagnostic.
  static const LintCode code = LintCode(
    'env_secret_not_disposed',
    "The secret '{0}' is never disposed.",
    correctionMessage:
        "Call '{0}.dispose()' in a finally block when you're done with it.",
    severity: DiagnosticSeverity.WARNING,
  );

  /// Creates the rule.
  SecretNotDisposed()
    : super(
        name: 'env_secret_not_disposed',
        description: 'Local SecretValues must be disposed.',
      );

  @override
  DiagnosticCode get diagnosticCode => code;

  @override
  void registerNodeProcessors(
    RuleVisitorRegistry registry,
    RuleContext context,
  ) {
    registry.addVariableDeclaration(this, _DisposeVisitor(this));
  }
}

class _DisposeVisitor extends SimpleAstVisitor<void> {
  _DisposeVisitor(this.rule);
  final SecretNotDisposed rule;

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    final element = node.declaredFragment?.element;
    if (element is! LocalVariableElement || !isSecretValue(element.type)) {
      return;
    }
    final body = node.thisOrAncestorOfType<FunctionBody>();
    if (body == null) return;
    final usage = _UsageFinder(element);
    body.accept(usage);
    if (!usage.disposedOrEscapes) {
      rule.reportAtToken(node.name, arguments: [node.name.lexeme]);
    }
  }
}

/// Finds `x.dispose()`, or a use that hands `x` to other code (returned, passed as an
/// argument, assigned, stored in a collection), which then owns disposing it.
class _UsageFinder extends RecursiveAstVisitor<void> {
  _UsageFinder(this.variable);
  final LocalVariableElement variable;
  bool disposedOrEscapes = false;

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (node.element != variable) return;
    final parent = node.parent;
    if (parent is MethodInvocation && parent.realTarget == node) {
      if (parent.methodName.name == 'dispose') disposedOrEscapes = true;
      return;
    }
    if (parent is PropertyAccess || parent is PrefixedIdentifier) return;
    if (parent is CascadeExpression) {
      for (final s in parent.cascadeSections) {
        if (s is MethodInvocation && s.methodName.name == 'dispose') {
          disposedOrEscapes = true;
        }
      }
      return;
    }
    if (parent is VariableDeclaration && parent.name == node.token) return;
    // Anything else (return, argument, assignment, collection element, closure capture
    // in an expression): someone else may own it now.
    disposedOrEscapes = true;
  }
}

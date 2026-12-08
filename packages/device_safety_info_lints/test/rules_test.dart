import 'package:analyzer_testing/analysis_rule/analysis_rule.dart';
import 'package:device_safety_info_lints/src/rules.dart';
import 'package:test_reflective_loader/test_reflective_loader.dart';

void main() {
  defineReflectiveSuite(() {
    defineReflectiveTests(SecretInLogTest);
    defineReflectiveTests(UnsafeSecretStringTest);
    defineReflectiveTests(SecretNotDisposedTest);
  });
}

/// A stand-in for package:device_safety_info's SecretValue.
const _secretValue = r'''
final class SecretValue {
  T use<T>(T Function(List<int> bytes) action) => throw 0;
  String unsafeString() => '';
  void dispose() {}
  @override
  String toString() => 'SecretValue(***)';
}
SecretValue secret(String key) => SecretValue();
''';

mixin _Package on AnalysisRuleTest {
  void addPackage() {
    newPackage('device_safety_info').addFile('lib/env.dart', _secretValue);
  }
}

@reflectiveTest
class SecretInLogTest extends AnalysisRuleTest with _Package {
  @override
  void setUp() {
    rule = SecretInLog();
    addPackage();
    super.setUp();
  }

  void test_unsafeString_printed() async {
    await assertDiagnostics(
      r'''
import 'package:device_safety_info/env.dart';
void f() {
  final s = secret('K');
  print('key ${s.unsafeString()}');
  s.dispose();
}
''',
      [lint(90, 25)],
    );
  }

  void test_bytes_from_use_printed() async {
    await assertDiagnostics(
      r'''
import 'package:device_safety_info/env.dart';
void f(SecretValue s) {
  s.use((bytes) => print(bytes));
}
''',
      [lint(95, 5)],
    );
  }

  void test_secretValue_itself_is_fine() async {
    await assertNoDiagnostics(r'''
import 'package:device_safety_info/env.dart';
void f(SecretValue s) {
  print('loaded $s');
  print(s.unsafeString().length > 0 ? 'set' : 'unset');
  s.use((bytes) => print(bytes.length));
}
''');
  }
}

@reflectiveTest
class UnsafeSecretStringTest extends AnalysisRuleTest with _Package {
  @override
  void setUp() {
    rule = UnsafeSecretString();
    addPackage();
    super.setUp();
  }

  void test_flags_unsafeString() async {
    await assertDiagnostics(
      r'''
import 'package:device_safety_info/env.dart';
String f(SecretValue s) => s.unsafeString();
''',
      [lint(75, 12)],
    );
  }

  void test_other_unsafeString_ignored() async {
    await assertNoDiagnostics(r'''
class Other { String unsafeString() => ''; }
String f(Other o) => o.unsafeString();
''');
  }
}

@reflectiveTest
class SecretNotDisposedTest extends AnalysisRuleTest with _Package {
  @override
  void setUp() {
    rule = SecretNotDisposed();
    addPackage();
    super.setUp();
  }

  void test_never_disposed() async {
    await assertDiagnostics(
      r'''
import 'package:device_safety_info/env.dart';
void f() {
  final key = secret('K');
  key.use((b) => b);
}
''',
      [lint(65, 3)],
    );
  }

  void test_disposed_in_finally() async {
    await assertNoDiagnostics(r'''
import 'package:device_safety_info/env.dart';
void f() {
  final key = secret('K');
  try {
    key.use((b) => b);
  } finally {
    key.dispose();
  }
}
''');
  }

  void test_handed_off() async {
    await assertNoDiagnostics(r'''
import 'package:device_safety_info/env.dart';
SecretValue f() {
  final key = secret('K');
  return key;
}
void g(void Function(SecretValue) sink) {
  final key = secret('K');
  sink(key);
}
''');
  }
}

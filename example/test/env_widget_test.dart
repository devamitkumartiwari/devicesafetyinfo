// Env demos in widget tests: plain mode runs for real (the example's config.env asset);
// secure mode has no native library here, so those pages show a clear error instead.
import 'package:device_safety_info/device_safety_info.dart';
import 'package:device_safety_info/env.dart';
import 'package:device_safety_info/testing.dart';
import 'package:device_safety_info_example/features/env/env_demo.dart';
import 'package:device_safety_info_example/features/env/env_home_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  setUp(() {
    DeviceSafety.forTesting(
      platform: DeviceSafetyPlatform(ffi: const FakeNativeChecks()),
    );
    envMode.value = EnvDemoMode.plain;
  });
  tearDown(() {
    AppEnv.reset();
    DeviceSafety.resetForTesting();
  });

  Future<void> show(WidgetTester tester, Widget page) async {
    await tester.binding.setSurfaceSize(const Size(500, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(home: page));
  }

  /// Taps [finder] and waits for real async work (asset loading, isolates).
  Future<void> tapAndWait(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.tap(finder);
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
  }

  String status(WidgetTester tester) =>
      tester.widget<Text>(find.byKey(const ValueKey('status_message'))).data!;

  testWidgets('env home lists every demo and the mode switch', (tester) async {
    await show(tester, const EnvHomePage());
    expect(envDemos, hasLength(13));
    for (final d in envDemos) {
      expect(find.byKey(ValueKey('env_menu_${d.id}')), findsOneWidget);
    }
    await tester.tap(find.text('Secure'));
    await tester.pump();
    expect(envMode.value, EnvDemoMode.secure);
  });

  for (final d in envDemos) {
    testWidgets('${d.title} renders', (tester) async {
      await show(tester, d.page);
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);
      expect(find.text(d.title), findsWidgets);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('plain mode reads typed values from config.env', (tester) async {
    await show(tester, envDemos.firstWhere((d) => d.id == 'read').page);
    await tapAndWait(tester, find.byKey(const ValueKey('env_read')));
    expect(status(tester), startsWith('Loaded'));
    expect(find.text('https://api.demo.example/status'), findsOneWidget);
    expect(find.text('{upload_mb: 25, daily: 100}'), findsOneWidget);
  });

  testWidgets('secure mode explains that this build has no secure env', (
    tester,
  ) async {
    envMode.value = EnvDemoMode.secure;
    await show(tester, envDemos.firstWhere((d) => d.id == 'read').page);
    await tapAndWait(tester, find.byKey(const ValueKey('env_read')));
    expect(status(tester), contains('Error'));
  });

  testWidgets('profiles show where each value came from', (tester) async {
    await show(tester, envDemos.firstWhere((d) => d.id == 'profiles').page);
    await tester.tap(find.text('Staging'));
    await tester.pump();
    await tapAndWait(tester, find.byKey(const ValueKey('env_profiles_load')));
    expect(find.textContaining('staging.api.demo.example'), findsOneWidget);
    expect(find.textContaining('config.staging.env'), findsWidgets);
  });

  testWidgets('parser playground shows values, then a located error', (
    tester,
  ) async {
    await show(tester, envDemos.firstWhere((d) => d.id == 'playground').page);
    expect(find.text('a#b'), findsOneWidget);
    expect(find.text('localhost'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('env_playground_text')),
      'A=1\nnot a line',
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('env_parse_error')), findsOneWidget);
    expect(find.textContaining('playground:2'), findsOneWidget);
  });

  testWidgets('every error button shows an EnvException with a fix', (
    tester,
  ) async {
    await show(tester, envDemos.firstWhere((d) => d.id == 'errors').page);
    for (final label in [
      'File not found',
      'Parse error',
      'Missing keys',
      'Wrong type',
      'Schema',
      'Not initialized',
      'Secret read as text',
    ]) {
      await tapAndWait(tester, find.text(label));
      expect(status(tester), startsWith('Error: Env'), reason: label);
    }
  });

  testWidgets('schema page lists keys by level', (tester) async {
    await show(tester, envDemos.firstWhere((d) => d.id == 'schema').page);
    await tapAndWait(tester, find.text('Keys by level'));
    expect(status(tester), contains('L4 serverOnly: PAYMENTS_SECRET'));
    await tapAndWait(tester, find.text('Strict load'));
    expect(status(tester), contains('DEMO_VAULT_PIN'));
  });
}

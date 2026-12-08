// On-device checks of secure env: the example's secrets/app.env is encrypted into the app at
// build time (see hooks: in pubspec.yaml); these tests decrypt it through the real native code.
// Run: flutter test integration_test/env_test.dart -d <device>
import 'dart:convert';
import 'dart:isolate';

import 'package:device_safety_info/env.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  tearDown(AppEnv.reset);

  testWidgets('the build contains the encrypted bundle', (_) async {
    expect(SecureEnv.isAvailable, isTrue);
  });

  testWidgets('non-secret values read like plain config', (_) async {
    final env = await SecureEnv.open();
    expect(env.uri('API_URL').host, 'api.demo.example');
    expect(env.integer('TIMEOUT_SECONDS'), 30);
    expect(env.keys, containsAll(['API_URL', 'TIMEOUT_SECONDS', 'THEME']));
    expect(env.secretKeys, {'DEMO_PAYMENT_KEY', 'DEMO_VAULT_PIN'});
    expect(env.biometricKeys, {'DEMO_VAULT_PIN'});
    // L4 keys are never in the app.
    expect(env.has('PAYMENTS_SECRET'), isFalse);
  });

  testWidgets('secrets only as a SecretValue, wiped on dispose', (_) async {
    final env = await SecureEnv.open();
    expect(
      () => env.string('DEMO_PAYMENT_KEY'),
      throwsA(isA<EnvMisconfiguredException>()),
    );
    final secret = await env.secret('DEMO_PAYMENT_KEY');
    expect(
      secret.matches(utf8.encode('sk_demo_DSI_SENTINEL_9f3c71ab')),
      isTrue,
    );
    expect('$secret', 'SecretValue(***)');
    secret.dispose();
    expect(secret.isDisposed, isTrue);
  });

  testWidgets('AppEnv picks secure mode by itself', (_) async {
    await AppEnv.init();
    expect(AppEnv.isSecure, isTrue);
    expect(AppEnv.enumOf('THEME', _Theme.values), _Theme.dark);
  });

  testWidgets('opens in a background isolate', (_) async {
    final url = await Isolate.run(() async {
      final env = await SecureEnv.open(guardInterval: null);
      try {
        return env.string('API_URL');
      } finally {
        env.close();
      }
    });
    expect(url, 'https://api.demo.example');
  });

  testWidgets('a biometric secret needs the user first', (_) async {
    final env = await SecureEnv.open(biometricPrompt: _Declines());
    await expectLater(
      env.secret('DEMO_VAULT_PIN'),
      throwsA(isA<EnvLockedException>()),
    );
  });

  testWidgets('closing wipes the key', (_) async {
    final env = await SecureEnv.open();
    env.close();
    expect(
      () => env.string('API_URL'),
      throwsA(isA<EnvMisconfiguredException>()),
    );
  });
}

enum _Theme { light, dark }

/// A user who cancels the prompt.
final class _Declines implements EnvBiometricPrompt {
  @override
  Future<void> confirm({required String title, required String reason}) async =>
      throw const EnvLockedException('Cancelled.', reason: 'cancelled');

  @override
  Future<void> reset() async {}
}

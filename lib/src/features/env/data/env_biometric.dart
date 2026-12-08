// The biometric prompt in front of `biometric: true` secrets.
import 'dart:math';

import 'package:flutter/services.dart';

import '../../../core/platform/generated/device_safety_api.g.dart' as api;
import '../domain/env_exception.dart';

/// Asks the user to confirm with biometrics before a `biometric: true` secret is decrypted.
abstract interface class EnvBiometricPrompt {
  /// The platform prompt: a strong fingerprint or face match that releases a hardware-bound
  /// key (the same mechanism as `DeviceSafety.biometric.approve`). If a new fingerprint or face
  /// was enrolled since the first use, it fails with reason `enrollmentChanged` until
  /// [reset] is called (do that after the user signs in again).
  factory EnvBiometricPrompt.platform({String alias}) = _PlatformPrompt;

  /// Throws [EnvLockedException] unless the user confirms.
  Future<void> confirm({required String title, required String reason});

  /// Forgets the enrolled key (after re-authenticating the user another way).
  Future<void> reset();
}

final class _PlatformPrompt implements EnvBiometricPrompt {
  _PlatformPrompt({this.alias = 'dsi_env'});
  final String alias;
  final api.BiometricHostApi _api = api.BiometricHostApi();

  EnvLockedException _locked(String reason, [String? hint]) =>
      EnvLockedException(
        'Biometric confirmation failed ($reason).',
        reason: reason,
        hint: hint,
      );

  @override
  Future<void> confirm({required String title, required String reason}) async {
    try {
      switch (await _api.keyState(alias)) {
        case api.BiometricKeyStateMsg.missing:
          await _api.enroll(alias);
        case api.BiometricKeyStateMsg.invalidated:
          throw _locked(
            'enrollmentChanged',
            'A fingerprint or face was added or removed. Sign the user in again, then call '
                'reset() on the prompt (SecureEnv.biometric.reset()).',
          );
        case api.BiometricKeyStateMsg.valid:
          break;
      }
      final r = Random.secure();
      final challenge = Uint8List.fromList(
        List.generate(32, (_) => r.nextInt(256)),
      );
      // The OS releases the key only after a match; a hooked "success" callback can't sign.
      final signature = await _api.approve(alias, challenge, title, reason);
      if (signature.isEmpty) throw _locked('failed');
    } on PlatformException catch (e) {
      throw _locked(switch (e.code) {
        'CANCELLED' => 'cancelled',
        'LOCKED_OUT' => 'lockedOut',
        'NOT_ENROLLED' => 'notEnrolled',
        'ENROLLMENT_CHANGED' => 'enrollmentChanged',
        'UNSUPPORTED' => 'unavailable',
        _ => 'failed',
      });
    } on MissingPluginException {
      throw _locked('unavailable');
    }
  }

  @override
  Future<void> reset() async {
    try {
      await _api.delete(alias);
    } on PlatformException {
      // Already gone.
    }
  }
}

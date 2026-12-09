import '../../../core/result/check_result.dart';
import '../../../core/result/check_type.dart';
import '../../../core/result/risk_signal.dart';

/// A detected check, in plain language, suitable for showing to the user before a sensitive
/// action.
final class RiskFlag {
  /// Creates a flag.
  const RiskFlag({
    required this.type,
    required this.title,
    required this.description,
    this.signals = const [],
  });

  /// The check that raised it.
  final CheckType type;

  /// Short summary, e.g. "Device is rooted or jailbroken".
  final String title;

  /// Why it matters.
  final String description;

  /// The signals that raised it (empty for [RiskFlag.forType]). Log these to see exactly what
  /// a user's device reported.
  final List<RiskSignal> signals;

  /// The flag for a detected [result], worded for the signal that actually fired: "USB
  /// debugging is on" rather than "Developer options enabled", or "This is a debuggable
  /// (test) build" when that's the only debugger signal. Other checks use [RiskFlag.forType].
  factory RiskFlag.forResult(CheckResult result) {
    final keys = {for (final s in result.signals) s.key};
    const fixHidden =
        ' If Developer options isn\'t shown in Settings, tap Build number 7 times '
        '(Settings › About phone) to show it, turn this off, then turn Developer options off.';
    final specific = switch (result.type) {
      CheckType.developerMode
          when keys.contains('developer_mode.usb_connected') =>
        (
          'A computer is connected with USB debugging',
          'A computer connected by cable can install, inspect and control apps. Unplug the '
              'cable, or turn off USB debugging in Settings › Developer options.$fixHidden',
        ),
      CheckType.developerMode
          when keys.contains('developer_mode.adb_wifi_enabled') =>
        (
          'Wireless debugging is on',
          'A computer on the same network can install, inspect and control apps. Turn off '
              'Wireless debugging in Settings › Developer options.$fixHidden',
        ),
      CheckType.developerMode
          when keys.contains('developer_mode.adb_enabled') =>
        (
          'USB debugging is on',
          'A connected computer can install, inspect and control apps. Turn off USB debugging '
              'in Settings › Developer options.$fixHidden',
        ),
      CheckType.developerMode when keys.contains('developer_mode.enabled') => (
        'Developer options are on',
        'Developer options make it easier to inspect and control apps. Turn them off with '
            'the switch at the top of Settings › Developer options.',
      ),
      CheckType.debugger
          when keys.length == 1 && keys.contains('debugger.debuggable_build') =>
        (
          'This is a debuggable (test) build',
          'Debuggable builds can be inspected and changed while they run. Store builds '
              'aren\'t debuggable.',
        ),
      _ => null,
    };
    final standard = RiskFlag.forType(result.type);
    return RiskFlag(
      type: result.type,
      title: specific?.$1 ?? standard.title,
      description: specific?.$2 ?? standard.description,
      signals: result.signals,
    );
  }

  /// The standard flag for [type].
  factory RiskFlag.forType(CheckType type) {
    final (title, description) = switch (type) {
      CheckType.root => (
        'Device is rooted or jailbroken',
        'Rooted devices can bypass normal app sandboxing protections.',
      ),
      CheckType.emulator => (
        'Running on an emulator',
        'Emulators are commonly used to automate fraud and analyze apps.',
      ),
      CheckType.hooking => (
        'Hooking framework detected',
        'Tools like Frida or Xposed can intercept or change app behavior while it runs.',
      ),
      CheckType.debugger => (
        'Debugger attached',
        'A debugger can inspect or modify the app while it runs.',
      ),
      CheckType.developerMode => (
        'Developer options or debugging enabled',
        'Developer options and USB or Wireless debugging let a computer inspect and control '
            'apps.',
      ),
      CheckType.screenLock => (
        'No screen lock configured',
        'Anyone with physical access to the device can use it.',
      ),
      CheckType.storeInstall => (
        'Not installed from an official store',
        'The app may have been modified before it was installed.',
      ),
      CheckType.externalStorage => (
        'Installed on external storage',
        'Apps on external storage are easier to tamper with.',
      ),
      CheckType.unknownSources => (
        'Can install apps from unknown sources',
        'Malware is usually installed from outside the official store.',
      ),
      CheckType.playProtect => (
        'Google Play Protect is off',
        'Play Protect scans the device for harmful apps.',
      ),
      CheckType.accessibility => (
        'Untrusted accessibility service',
        'Accessibility services can read the screen and act on your behalf.',
      ),
      CheckType.notificationListener => (
        'Untrusted notification access',
        'Apps with notification access can read one-time passwords.',
      ),
      CheckType.vpn => (
        'VPN or proxy active',
        'Network traffic is routed through a third party.',
      ),
      CheckType.screenCapture => (
        'Screen is being recorded or mirrored',
        'Sensitive content may be visible to another device or app.',
      ),
      CheckType.overlayAttack => (
        'Screen overlay detected',
        'Another app tried to draw over this one to capture taps.',
      ),
      CheckType.malware => (
        'Known harmful app installed',
        'An app on the configured malware list is installed.',
      ),
      CheckType.tampering => (
        'App has been modified',
        'This copy of the app was re-signed, possibly after being altered.',
      ),
      CheckType.remoteAccess => (
        'Remote-control app on this device',
        'Scammers use remote-control apps to operate a victim\'s phone during a "support" call.',
      ),
      CheckType.locationSpoofing => (
        'Location is being faked',
        'A mock-location app can make the device report a location it isn\'t at.',
      ),
      CheckType.appCloning => (
        'App is running in a cloned space',
        'Cloned or dual-app spaces are often used to run several accounts for fraud.',
      ),
      CheckType.mitm => (
        'Network traffic can be intercepted',
        'A user-installed certificate lets another party read encrypted traffic.',
      ),
      CheckType.keyboard => (
        'Third-party keyboard in use',
        'The keyboard sees everything typed, including passwords and one-time codes.',
      ),
    };
    return RiskFlag(type: type, title: title, description: description);
  }

  @override
  String toString() => 'RiskFlag(${type.name}: $title)';
}

/// The result of `DeviceSafety.assess`: every requested check, evaluated under the current
/// policy.
final class RiskAssessment {
  /// Creates the assessment.
  RiskAssessment(Map<CheckType, CheckResult> results)
    : results = Map.unmodifiable(results);

  /// Every check, in the requested order.
  final Map<CheckType, CheckResult> results;

  /// Whether any check is detected.
  bool get detected => results.values.any((r) => r.detected);

  /// The detected checks.
  List<CheckResult> get detectedResults => [
    for (final r in results.values)
      if (r.detected) r,
  ];

  /// The highest signal level across all checks.
  RiskLevel get level =>
      results.values.fold(RiskLevel.none, (m, r) => m.max(r.level));

  /// Plain-language flags for the detected checks.
  List<RiskFlag> get flags => [
    for (final r in detectedResults) RiskFlag.forResult(r),
  ];

  /// Checks that failed or timed out (their `detected` follows the fail mode).
  List<CheckResult> get failed => [
    for (final r in results.values)
      if (r.status == CheckStatus.error || r.status == CheckStatus.timedOut) r,
  ];

  @override
  String toString() =>
      'RiskAssessment(detected: $detected, flags: ${flags.map((f) => f.type.name).toList()})';
}

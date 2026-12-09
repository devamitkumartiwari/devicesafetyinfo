import 'dart:convert';

import 'package:device_safety_info/device_safety_info.dart';
import 'package:device_safety_info/src/core/platform/generated/dsi_bindings.g.dart'
    as dsi;
import 'package:device_safety_info/src/features/ioc_domain/domain/ioc_domain_matcher.dart';
import 'package:device_safety_info/testing.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';

void main() {
  late Fakes f;
  late DeviceSafetyClient client;

  DeviceSafetyClient make([DeviceSafetyConfig? config]) =>
      client = DeviceSafety.forTesting(platform: f.platform(), config: config);

  setUp(() {
    f = Fakes();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    make();
  });

  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    await client.dispose();
    DeviceSafety.resetForTesting();
  });

  group('developer mode is high risk', () {
    for (final id in [
      'developer_mode.enabled',
      'developer_mode.adb_enabled',
      'developer_mode.adb_wifi_enabled',
      'developer_mode.usb_connected',
    ]) {
      test('$id is detected under the default policy', () async {
        f.posture.reports['developerMode'] = report([high(id)]);
        final r = await DeviceSafety.posture.developerMode.check();
        expect(r.detected, isTrue);
        expect(r.level, RiskLevel.high);
      });
    }

    test('policy off skips the check', () async {
      f.posture.reports['developerMode'] = report([
        high('developer_mode.adb_enabled'),
      ]);
      make(DeviceSafetyConfig(policies: {CheckType.developerMode: .off}));
      final r = await DeviceSafety.posture.developerMode.check();
      expect(r.status, CheckStatus.skipped);
      expect(r.detected, isFalse);
    });

    test('a signal override lowers it', () async {
      f.posture.reports['developerMode'] = report([
        high('developer_mode.enabled'),
      ]);
      make(
        DeviceSafetyConfig(
          signalOverrides: {'developer_mode.enabled': RiskLevel.low},
        ),
      );
      expect(await DeviceSafety.posture.developerMode.isDetected(), isFalse);
    });
  });

  group('every check gives the same answer standalone and in assess()', () {
    // Report-based checks: the platform answer is the same for both paths.
    final setters = <CheckType, void Function(Fakes, CheckReportMsg)>{
      CheckType.root: (f, r) => f.root.root = r,
      CheckType.emulator: (f, r) => f.root.emulator = r,
      CheckType.hooking: (f, r) => f.hooking.hook = r,
      CheckType.debugger: (f, r) => f.hooking.debugger = r,
      CheckType.developerMode: (f, r) => f.posture.reports['developerMode'] = r,
      CheckType.screenLock: (f, r) => f.posture.reports['screenLock'] = r,
      CheckType.storeInstall: (f, r) => f.posture.reports['storeInstall'] = r,
      CheckType.externalStorage: (f, r) =>
          f.posture.reports['externalStorage'] = r,
      CheckType.unknownSources: (f, r) =>
          f.posture.reports['unknownSources'] = r,
      CheckType.playProtect: (f, r) => f.posture.reports['playProtect'] = r,
      CheckType.vpn: (f, r) => f.vpn.vpn = r,
      CheckType.screenCapture: (f, r) => f.screen.capture = r,
      CheckType.remoteAccess: (f, r) => f.environment.remote = r,
      CheckType.locationSpoofing: (f, r) => f.environment.location = r,
      CheckType.appCloning: (f, r) => f.environment.cloning = r,
      CheckType.mitm: (f, r) => f.environment.mitmReport = r,
      CheckType.keyboard: (f, r) => f.environment.keyboardReport = r,
    };

    DetectionApi apiFor(CheckType type) => switch (type) {
      CheckType.root => DeviceSafety.root,
      CheckType.emulator => DeviceSafety.emulator,
      CheckType.hooking => DeviceSafety.hooking,
      CheckType.debugger => DeviceSafety.debugger,
      CheckType.developerMode => DeviceSafety.posture.developerMode,
      CheckType.screenLock => DeviceSafety.posture.screenLock,
      CheckType.storeInstall => DeviceSafety.posture.storeInstall,
      CheckType.externalStorage => DeviceSafety.posture.externalStorage,
      CheckType.unknownSources => DeviceSafety.posture.unknownSources,
      CheckType.playProtect => DeviceSafety.posture.playProtect,
      CheckType.vpn => DeviceSafety.vpn,
      CheckType.screenCapture => DeviceSafety.screen,
      CheckType.remoteAccess => DeviceSafety.remoteAccess,
      CheckType.locationSpoofing => DeviceSafety.locationSpoofing,
      CheckType.appCloning => DeviceSafety.appCloning,
      CheckType.mitm => DeviceSafety.mitm,
      CheckType.keyboard => DeviceSafety.keyboard,
      _ => throw StateError('no report-based API for $type'),
    };

    for (final policy in [
      RiskPolicy.light,
      RiskPolicy.standard,
      RiskPolicy.strict,
    ]) {
      for (final type in setters.keys) {
        test('${type.name} (${policy.name})', () async {
          final msg = report([high('${type.id}.a'), low('${type.id}.b:x')]);
          final config = DeviceSafetyConfig(defaultPolicy: policy);

          setters[type]!(f, msg);
          make(config);
          final single = await apiFor(type).check();

          f = Fakes();
          f.batch.result = BatchResultMsg(
            reports: {type.id: msg},
            accessibilityServices: [],
            notificationListeners: [],
            installedPackages: [],
            failedLists: [],
          );
          await client.dispose();
          make(config);
          final batch = (await DeviceSafety.assess(checks: [type]))
              .results[type]!;

          expect(single.status, CheckStatus.completed);
          expect(batch.status, single.status);
          expect(batch.detected, single.detected);
          expect(batch.level, single.level);
          expect(
            batch.signals.map((s) => s.id),
            single.signals.map((s) => s.id),
          );
        });
      }
    }

    test('works without initialize()', () async {
      // forTesting without a config is the same state as never calling initialize().
      f.posture.reports['screenLock'] = report([high('screen_lock.none')]);
      client = DeviceSafety.forTesting(platform: f.platform());
      expect(await DeviceSafety.posture.screenLock.isDetected(), isTrue);
    });
  });

  group('returning to the foreground', () {
    test('drops cached results without re-emitting threats', () async {
      f.vpn.vpn = report([high('vpn.test')]);
      final events = <ThreatEvent>[];
      final sub = client.threats.listen(events.add);

      expect(await DeviceSafety.vpn.isDetected(), isTrue);
      expect(await DeviceSafety.vpn.isDetected(), isTrue);
      expect(f.vpn.calls, 1, reason: 'second call is cached');

      client.handleAppResumed();
      expect(await DeviceSafety.vpn.isDetected(), isTrue);
      expect(f.vpn.calls, 2, reason: 'cache dropped on resume');

      await pumpEventQueue();
      expect(events.where((e) => e.type == CheckType.vpn), hasLength(1));
      await sub.cancel();
    });
  });

  group('RiskFlag.forResult', () {
    Future<RiskFlag> flagFor(List<SignalMsg> signals) async {
      f.posture.reports['developerMode'] = report(signals);
      make();
      return RiskFlag.forResult(
        await DeviceSafety.posture.developerMode.check(),
      );
    }

    test('names the setting that fired', () async {
      expect(
        (await flagFor([high('developer_mode.enabled')])).title,
        'Developer options are on',
      );
      expect(
        (await flagFor([
          high('developer_mode.enabled'),
          high('developer_mode.adb_enabled'),
        ])).title,
        'USB debugging is on',
      );
      final wifi = await flagFor([high('developer_mode.adb_wifi_enabled')]);
      expect(wifi.title, 'Wireless debugging is on');
      expect(wifi.description, contains('Build number'));
      expect(wifi.signals.single.id, 'developer_mode.adb_wifi_enabled');
      expect(
        (await flagFor([
          high('developer_mode.adb_enabled'),
          high('developer_mode.usb_connected'),
        ])).title,
        'A computer is connected with USB debugging',
      );
    });

    test('block only a live USB connection: lower adb_enabled', () async {
      make(
        DeviceSafetyConfig(
          signalOverrides: {'developer_mode.adb_enabled': RiskLevel.low},
        ),
      );
      f.posture.reports['developerMode'] = report([
        high('developer_mode.adb_enabled'),
      ]);
      expect(
        (await DeviceSafety.posture.developerMode.check(refresh: true))
            .detected,
        isFalse,
      );
      f.posture.reports['developerMode'] = report([
        high('developer_mode.adb_enabled'),
        high('developer_mode.usb_connected'),
      ]);
      expect(
        (await DeviceSafety.posture.developerMode.check(refresh: true))
            .detected,
        isTrue,
      );
    });

    test('a debuggable build is not called an attached debugger', () async {
      f.hooking.debugger = report([low('debugger.debuggable_build')]);
      make(DeviceSafetyConfig(policies: {CheckType.debugger: .strict}));
      final r = await DeviceSafety.debugger.check();
      expect(r.detected, isTrue);
      expect(RiskFlag.forResult(r).title, 'This is a debuggable (test) build');

      f.hooking.debugger = report([
        low('debugger.debuggable_build'),
        high('debugger.attached'),
      ]);
      make();
      final attached = await DeviceSafety.debugger.check();
      expect(RiskFlag.forResult(attached).title, 'Debugger attached');
    });

    test('assess() flags use the signal-aware text', () async {
      f.batch.result = BatchResultMsg(
        reports: {
          'developerMode': report([high('developer_mode.adb_enabled')]),
        },
        accessibilityServices: [],
        notificationListeners: [],
        installedPackages: [],
        failedLists: [],
      );
      make();
      final a = await DeviceSafety.assess(checks: [CheckType.developerMode]);
      expect(a.flags.single.title, 'USB debugging is on');
    });

    test('forType is unchanged for every check', () {
      for (final t in CheckType.values) {
        expect(RiskFlag.forType(t).title, isNotEmpty);
        expect(RiskFlag.forType(t).signals, isEmpty);
      }
    });
  });

  group('iPhone app on a Mac', () {
    setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.iOS);

    final macRoot = report([low('root.ios_app_on_mac')], supported: false);

    test('native jailbreak files are ignored', () async {
      f.root.root = macRoot;
      f.ffi = const FakeNativeChecks(dsi.DSI_JB_FILES);
      make();
      final r = await DeviceSafety.root.check();
      expect(r.status, CheckStatus.unsupported);
      expect(r.detected, isFalse);
      expect(r.signals.map((s) => s.id), ['root.ios_app_on_mac']);
    });

    test('same in assess()', () async {
      f.batch.result = BatchResultMsg(
        reports: {'root': macRoot},
        accessibilityServices: [],
        notificationListeners: [],
        installedPackages: [],
        failedLists: [],
      );
      f.ffi = const FakeNativeChecks(dsi.DSI_JB_FILES);
      make();
      final r = (await DeviceSafety.assess(checks: [CheckType.root]))
          .results[CheckType.root]!;
      expect(r.detected, isFalse);
      expect(r.status, CheckStatus.unsupported);
    });

    test('a jailbroken iPhone is still detected', () async {
      f.root.root = report([]);
      f.ffi = const FakeNativeChecks(dsi.DSI_JB_FILES);
      make();
      expect(await DeviceSafety.root.isDetected(), isTrue);
    });
  });

  group('trailing-dot host names', () {
    test('IOC blocklist', () {
      final m = IocDomainMatcher()..replace(['evil.example.', '*.bad.example']);
      expect(m.isBlocked('EVIL.example'), isTrue);
      expect(m.isBlocked('evil.example.'), isTrue);
      expect(m.isBlocked('x.bad.example.'), isTrue);
      expect(m.isBlocked('good.example.'), isFalse);
    });

    test('pinning', () {
      final pins = {
        base64.encode(List.filled(32, 0)),
        base64.encode(List.filled(32, 1)),
      };
      final config = PinningConfig({'api.example.com': pins});
      expect(config.pinsFor('api.example.com.'), pins);
      expect(config.pinsFor('API.example.com'), pins);
      expect(config.pinsFor('other.example.com.'), isNull);
    });
  });

  group('IdleTimeoutGuard', () {
    // Widget tests verify debug overrides are unset before tearDown runs.
    setUp(() => debugDefaultTargetPlatformOverride = null);

    late DateTime now;
    late int timeouts;
    late BuildContext inner;

    Future<void> pumpGuard(WidgetTester tester) async {
      now = DateTime(2026);
      timeouts = 0;
      await tester.pumpWidget(
        IdleTimeoutGuard(
          timeout: const Duration(minutes: 1),
          onTimeout: () => timeouts++,
          clock: () => now,
          child: Builder(
            builder: (context) {
              inner = context;
              return const SizedBox.expand();
            },
          ),
        ),
      );
    }

    void background(WidgetTester tester) {
      tester.binding
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.hidden)
        ..handleAppLifecycleStateChanged(AppLifecycleState.paused);
    }

    void resume(WidgetTester tester) {
      tester.binding
        ..handleAppLifecycleStateChanged(AppLifecycleState.hidden)
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    }

    testWidgets('fires on the timer', (tester) async {
      await pumpGuard(tester);
      now = now.add(const Duration(seconds: 61));
      await tester.pump(const Duration(seconds: 61));
      expect(timeouts, 1);
      await tester.pump(const Duration(minutes: 5));
      expect(timeouts, 1, reason: 'fires once until the next activity');
    });

    testWidgets('time in the background counts', (tester) async {
      await pumpGuard(tester);
      background(tester);
      // The app was suspended: the wall clock moved, Dart timers didn't.
      now = now.add(const Duration(minutes: 2));
      resume(tester);
      await tester.pump();
      expect(timeouts, 1);
    });

    testWidgets('reset() and key presses count as activity', (tester) async {
      await pumpGuard(tester);
      now = now.add(const Duration(seconds: 50));
      IdleTimeoutGuard.reset(inner);
      now = now.add(const Duration(seconds: 50));
      background(tester);
      resume(tester);
      await tester.pump();
      expect(timeouts, 0, reason: '50 s since reset()');

      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      now = now.add(const Duration(seconds: 50));
      background(tester);
      resume(tester);
      await tester.pump();
      expect(timeouts, 0, reason: '50 s since the key press');

      now = now.add(const Duration(seconds: 20));
      background(tester);
      resume(tester);
      await tester.pump();
      expect(timeouts, 1);
    });

    testWidgets('typing in SecureEditableText counts as activity', (
      tester,
    ) async {
      now = DateTime(2026);
      timeouts = 0;
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: IdleTimeoutGuard(
            timeout: const Duration(minutes: 1),
            onTimeout: () => timeouts++,
            clock: () => now,
            child: SecureEditableText(
              controller: controller,
              style: const TextStyle(),
              cursorColor: const Color(0xFF000000),
            ),
          ),
        ),
      );
      now = now.add(const Duration(seconds: 50));
      await tester.showKeyboard(find.byType(EditableText));
      await tester.enterText(find.byType(EditableText), 'abc');
      now = now.add(const Duration(seconds: 50));
      background(tester);
      resume(tester);
      await tester.pump();
      expect(timeouts, 0);
    });
  });
}

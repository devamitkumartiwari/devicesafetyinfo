# device_safety_info

[![pub package](https://img.shields.io/pub/v/device_safety_info.svg)](https://pub.dev/packages/device_safety_info)
[![pub points](https://img.shields.io/pub/points/device_safety_info)](https://pub.dev/packages/device_safety_info/score)
[![license: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![platform](https://img.shields.io/badge/platform-android%20%7C%20ios-lightgrey.svg)](docs/advanced.md#platform-support)

Security checks for Flutter apps that handle money, health or identity.

- Find rooted phones, hacking tools and scam setups.
- Protect sensitive screens and keep app secrets out of the app package.
- Prove the device to your server.

Checks only report what they find. **Your app decides** what to do. The package never closes or uninstalls your app.

> Upgrading from 1.x? See [MIGRATION.md](MIGRATION.md).

## Install

```yaml
dependencies:
  device_safety_info: ^2.2.0
```

Needs Flutter 3.50+, Android minSdk 24, and iOS 16 (Swift Package Manager).

## Quick start

```dart
import 'package:device_safety_info/device_safety_info.dart';

// Everything at once, e.g. before a payment:
final report = await DeviceSafety.assess();
if (report.detected) showWarning(report.flags.first.title);

// Or one check:
if (await DeviceSafety.root.isDetected()) blockPayments();
```

To read a full result instead of yes/no, use `check()`:

```dart
final r = await DeviceSafety.root.check();
r.detected; // the answer to use
r.signals;  // what was found
r.level;    // none / low / medium / high
r.status;   // completed / unsupported / error / timedOut
```

- Checks never throw.
- Results are cached for 30 s. Pass `refresh: true` to run again.
- `DeviceSafety.initialize(...)` is optional; without it, safe defaults apply.

## Device checks

| Check | Finds | Android | iOS |
|---|---|:-:|:-:|
| `root` | Rooted or jailbroken phone | ✅ | ✅ |
| `emulator` | Emulator or simulator (incl. BlueStacks, Genymotion, Waydroid) | ✅ | ✅ |
| `hooking` | Frida, Xposed, Zygisk | ✅ | ✅ |
| `debugger` | An attached debugger | ✅ | ✅ |
| `tampering` | A re-signed copy of your app (set `expectedSigningCertificates` / `expectedIosTeamId`) | ✅ | ✅ |
| `posture.screenLock`, `.storeInstall` | No screen lock; not installed from a store | ✅ | ✅ |
| `posture.developerMode`, `.unknownSources`, `.playProtect`, `.externalStorage` | Weak phone settings | ✅ | — |
| `accessibility` | Apps that can read and tap the screen (allow trusted ones with `accessibilityAllowlist`) | ✅ | — |
| `notificationListeners` | Apps that can read SMS codes | ✅ | — |
| `vpn` | VPN or proxy (a weak sign) | ✅ | ✅ |
| `malware` | Apps from your `malwarePackages` list | ✅ | — |

## Fraud signals (Android)

| Check | Finds |
|---|---|
| `remoteAccess` | AnyDesk, TeamViewer and similar remote-control apps |
| `locationSpoofing` | Fake GPS |
| `appCloning` | App running in a cloner or a second profile |
| `mitm` | User-installed certificates that let someone read your HTTPS traffic |
| `keyboard` | Third-party keyboards |

All checks share the same API: `DeviceSafety.<check>.isDetected()` or `.check()`.

## Protect your screens

```dart
await DeviceSafety.screen.blockScreenshots();                 // screenshots and recording
await DeviceSafety.appSwitcher.setOverlay(argbColor: 0xFF000000); // hide in recent apps
await DeviceSafety.clipboard.copySecure(code, clearAfter: const Duration(seconds: 30));
await DeviceSafety.overlayAttack.blockTouchesWhenObscured();  // tapjacking (Android)
IdleTimeoutGuard(timeout: const Duration(minutes: 5), onTimeout: logOut, child: app);
```

### Secure text fields

For PINs, passwords and one-time codes: no suggestions, autofill, copying or screenshots.

```dart
const pin = SecureInputConfig.pin(); // or .password(), .otp()
SecureFieldGuard(config: pin, child: TextField(obscureText: pin.obscureText, /* ... */));
```

To block third-party keyboards on iOS, call `DeviceSafety.keyboard.blockCustomKeyboards(true)` and add this to your `AppDelegate`:

```swift
override func application(_ application: UIApplication,
    shouldAllowExtensionPointIdentifier id: UIApplication.ExtensionPointIdentifier) -> Bool {
  DeviceSafetyInfoPlugin.shouldAllowExtension(id)
}
```

## Prove device & user

| Feature | Use |
|---|---|
| Certificate pinning | `DeviceSafety.pinning.createHttpClient(PinningConfig({'api.example.com': {pin, backupPin}}))` |
| Device-bound key | `deviceKey.create(...)`, then `deviceKey.sign(...)`. The key never leaves the chip. |
| Biometric approval | `biometric.enroll(...)`, then `biometric.approve(...)` returns a signature your server verifies. |
| App integrity | Play Integrity, App Attest and DeviceCheck tokens. Verify them on your server ([sample](example/server_dotnet)). |

## Live events & tools

```dart
DeviceSafety.threats.listen((e) => print(e.type));     // screenshots, recording, VPN, ...
DeviceSafety.ioc.isBlocked(uri.host);                  // your phishing-domain list
await DeviceSafety.calls.isCallActive();               // warn during scam calls
await DeviceSafety.versionCheck.status(minAppVersion: '2.0.0'); // force updates
```

## App config (env)

Read config by key from a plain file, or keep secrets encrypted inside the app.

```yaml
# pubspec.yaml: pick one
flutter:
  assets: [config.env]                                     # plain (readable)
hooks:
  user_defines:
    device_safety_info:
      secure_env: { file: secrets/app.env }                # secure (encrypted at build time)
```

```dart
import 'package:device_safety_info/env.dart';

await AppEnv.init();                          // picks the mode for you
final url = AppEnv.uri('API_URL');
final key = await AppEnv.secret('MAPS_KEY');  // use it, then key.dispose()
```

Choose a level per key in `env.schema.yaml`:

| Level | Where the value lives | Use for |
|---|---|---|
| L1 | A readable asset | URLs, feature flags |
| L2 | Encrypted in the app, read only after tamper checks | Keys your provider also restricts to your app |
| L3 | Encrypted; your server releases the key to genuine installs only | Valuable keys |
| L4 | Only on your server (`AppEnv.call`) | Payment and admin secrets |

The CLI helps you set up and check it:

- `dart run device_safety_info:env init` sets up the files.
- `env doctor` finds setup problems and explains the fix.
- `env audit <apk|ipa>` finds secrets left readable in a build.

Details and limits: [Secure configuration](docs/advanced.md#secure-configuration).

## Settings

| Policy | Detected when | Use for |
|---|---|---|
| `light` (default) | A strong sign (root tool, Frida, emulator) | No genuine phone blocked |
| `standard` | Also medium signs | Stronger, but may block some budget phones |
| `strict` | Any sign | Maximum security |
| `off` | Never | Turn a check off |

```dart
await DeviceSafety.initialize(DeviceSafetyConfig(
  policies: {CheckType.root: .standard, if (!kReleaseMode) CheckType.developerMode: .off},
  failModes: {CheckType.root: .closed}, // treat an error as detected
));
```

If a user is wrongly blocked, log `result.signals`. Then lower that signal with `signalOverrides` ([signal list](docs/advanced.md#signal-catalogue)).

## Platform setup

Most features need no setup. Some need one line:

| Feature | Add |
|---|---|
| Malware apps (Android) | Each package under `<queries>` in `AndroidManifest.xml` |
| SIM call detection (Android) | `READ_PHONE_STATE` permission |
| Play Integrity (Android) | `com.google.android.play:integrity:1.6.0` |
| Biometric approval (iOS) | `NSFaceIDUsageDescription` in `Info.plist` |
| App Attest (iOS) | The `appattest-environment` entitlement |

Full list: [Android](docs/advanced.md#android-setup) · [iOS](docs/advanced.md#ios-setup).

## Testing

```dart
import 'package:device_safety_info/testing.dart';

setUp(() => DeviceSafety.forTesting(platform: DeviceSafetyPlatform(ffi: const FakeNativeChecks())));
tearDown(DeviceSafety.resetForTesting);
// Env: AppEnv.forTesting({'API_URL': 'https://test'});
```

## Good to know

- A skilled attacker who controls the phone can get around on-device checks. For anything valuable, also verify on your server ([why](docs/advanced.md#limits-of-on-device-checks)).
- A check that doesn't exist on a platform returns `unsupported` rather than a wrong answer.
- The [example app](example) has one page per feature, with the code to copy (`cd example && flutter run`).

## More

[Advanced guide](docs/advanced.md) · [MIGRATION.md](MIGRATION.md) · [CHANGELOG.md](CHANGELOG.md) · [Device test matrix](docs/testing.md) · [Contributing](https://github.com/devamitkumartiwari/devicesafetyinfo/blob/main/CONTRIBUTING.md) · MIT [License](LICENSE)

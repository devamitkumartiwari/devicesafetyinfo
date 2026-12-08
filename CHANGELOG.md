## 2.2.0

### New: detection tiers

Choose how strict each check is:

* `light` (new default): only strong signs, such as a root tool, Frida or an emulator.
  Genuine phones are not blocked.
* `standard`: also medium signs, such as an `su` file, a writable `/system`, SELinux off or an
  x86-only CPU. This is stronger, but it may block some budget phones.
* `strict`: any sign, even weak ones. This is the most secure; expect some normal phones to be
  blocked.

New: `RiskLevel.medium` and `CheckResult.medium`.

### New: app config (env)

Read config values by key with `import 'package:device_safety_info/env.dart'`.

* **Plain mode:** reads a `config.env` file from your assets.
* **Secure mode:** your env file is encrypted into the app at build time, so it can't be read
  from the APK or IPA. Turn it on in `pubspec.yaml` (`secure_env:`). Your code stays the same.
* **Easy reading:** `AppEnv.string('API_URL')`, plus `integer`, `boolean`, `uri` and more,
  with fallbacks.
* **Secrets:** `await AppEnv.secret('KEY')` gives a value you can wipe from memory, optionally
  after Face ID or a fingerprint.
* **Protection:** values are not decrypted on a hooked or debugged device.
* **Security levels L1–L4:** from public values (L1) to secrets that stay on your server (L4).
* **Server support** (`env_server.dart`): release keys only to genuine apps, and update values
  without an app release.
* **Tools:** `dart run device_safety_info:env init`, `doctor` and `audit` (checks a build for
  readable secrets).

## 2.1.1

### Fixes

Genuine phones were flagged as rooted or emulators. These are now low risk (reported, not blocking):

* Root: OEM partitions layered onto system folders (`root.system_overlay`; Xiaomi, Oppo, vivo,
  Samsung and other stock ROMs) and read-write vendor/product partitions
  (`root.system_rw_partition`). The native `root.native_mounts` check no longer flags them.
* Root: `ro.debuggable=1` on a `user` build, SELinux permissive/disabled, LineageOS root access.
* Root: an `su` binary, even an executable one (`root.su_executable`, `su`/`apd` in `PATH`, native
  `root.native_su_present`). Engineering, carrier and budget ROMs ship `su`. Magisk, KernelSU,
  APatch and SuperSU files, mounts and apps stay high.
* Root: one-click root apps and the legacy Xposed/Substrate installers (`root.root_tool_app`).
* Emulator: `qemu.hw.mainkeys` (`emulator.qemu_prop_weak`) and the old QEMU malloc-debug library
  (`emulator.file_weak`).
* Emulator: hardware markers match as a prefix; emulator names are no longer matched inside the
  build fingerprint.
* App cloning: an unrecognised data folder (`clone.virtual_container:unknown_path`).
* Play Protect: `play_protect.disabled`, which reads a setting that can be stale.

## 2.1.0

### Behavior changes

* Developer options, USB debugging and Wireless debugging are **high risk** (detected by default).
* Emulator: a `generic` fingerprint alone is low risk; high only next to other emulator evidence.
* iOS app on a Mac: `root` and `hooking` report `unsupported` instead of jailbroken.
* Cached results are dropped when the app returns to the foreground.

### New

* Signal `developer_mode.adb_wifi_enabled` (Wireless debugging, Android 11+).
* Emulator detection for Cuttlefish, Windows Subsystem for Android and Waydroid.
* `RiskFlag.forResult()` and `RiskFlag.signals`: flags name the signal that fired.
* `IdleTimeoutGuard.reset(context)`; `SecureEditableText` calls it while typing.

### Fixes

* Android: screenshot blocking, touch filtering, capture overlay and screenshot events survive
  activity recreation and apply to a late-attached activity.
* Idle timeout counts time in the background and hardware key presses.
* Clipboard auto-clear removes only the plugin's own copy (Android, iOS).
* Screen capture: foldable cover screens and switched-off displays no longer count as mirroring.
* App cloning: an empty or trailing-slash data directory is no longer a virtual container.
* Keyboard and accessibility checks read the system-app flag from the platform service, so
  hidden OEM packages aren't reported as third-party.
* `libshadowhook.so` / `libshadow.so` in system folders are low risk (`hooking.inline_hook_library`),
  not high: ShadowHook is also used by legitimate SDKs.
* StrongBox key generation falls back to the TEE on `ProviderException`.
* iOS: call end is reported when an audio interruption ends.
* IOC blocklist and pinning match host names with a trailing dot.
* Android screenshot stream below 14 reports `permission_denied` without media permission.

## 2.0.0

A rewrite around one entry point, `DeviceSafety`, with typed results, configurable policies,
stronger native detection and a type-safe platform layer.

**This is a breaking release.** See [MIGRATION.md](MIGRATION.md) for every 1.x API and its 2.0
replacement.

### Breaking changes

* **Minimum Flutter 3.50 / Dart 3.14.**
* **iOS: Swift Package Manager only.** The podspec is gone; CocoaPods is no longer supported.
* **iOS: IOSSecuritySuite 2.3.0 or newer** (was 1.9.11). 2.x ships its own privacy manifest
  for the `stat`/`statfs` calls it makes, which App Store uploads require; the API this plugin
  uses is unchanged.
* **Android: built-in Kotlin.** The plugin no longer applies the Kotlin Gradle plugin, ships no
  Gradle wrapper and no longer filters ABIs (Flutter decides).
* **`READ_PHONE_STATE` is no longer declared by the plugin.** Apps that want SIM call detection
  declare and request it themselves; without it, call detection uses VoIP and audio signals only.
* **One entry point.** `DeviceSafetyInfo`, `VPNCheck`, `RiskSummary`, `NewVersionChecker`,
  `IOCDomainBlocker`, `MalwarePackageDetector`, `ScreenCapture`, `ScreenRecordingDetector`,
  `AppIntegrity` and the top-level `lib/*.dart` libraries are removed. Use `DeviceSafety.*` from
  `package:device_safety_info/device_safety_info.dart`.
* **Results instead of booleans.** Detection APIs return a `CheckResult` and never throw. Failures
  are reported as `CheckStatus.error` or `timedOut` instead of silently returning `false`.
* **`isRealDevice`, `isScreenLock` and `isInstalledFromStore` flip meaning.** They became the risk
  checks `emulator`, `posture.screenLock` and `posture.storeInstall`, which are *detected* in the
  risky state.
* **The plugin never closes or uninstalls the app.** `exitProcessIfTrue` and `uninstallIfTrue` are
  removed. Listen to `DeviceSafety.threats`; `DeviceSafety.terminateApp()` exists as an explicit
  opt-in.
* `checkFridaByMaps()`, `checkRootFilesNative()` and the per-check FFI symbols are removed. The
  native checks are part of `root`, `hooking` and `debugger`.
* Signal ids are stable `check.signal[:detail]` strings (`root.su_executable:/sbin/su`) instead of
  1.x's `su:/sbin/su` style.

### New

* **`DeviceSafetyConfig`**: per-check policy (`off` / `standard` / `strict`), per-signal level
  overrides, per-check fail mode (`open` / `closed`), cache TTL, timeout, allowlists for
  accessibility services and notification listeners, `trustSystemApps`, malware package list,
  IOC blocklist, expected signing certificates / iOS team id, and a logger.
* **Tiered results everywhere.** Every detection check (root, emulator, hooking, debugger,
  tampering, developer mode, screen lock, store install, external storage, unknown sources, Play
  Protect, accessibility, notification listeners, VPN/proxy, screen capture, malware) reports high
  and low signals and honors the policy.
* **`DeviceSafety.assess()`**: every check in one platform round trip, run in parallel natively
  and alongside the C checks, returning a `RiskAssessment` with plain-language `flags`.
* **`DeviceSafety.threats`**: a stream of checks that became detected plus live events
  (screenshot, capture or recording started, tapjacking touch, VPN connected).
* **`DeviceSafety.tampering`** (`CheckType.tampering`): detects a repackaged or re-signed app by
  its signing certificate (Android, `expectedSigningCertificates`) or provisioning-profile team
  (iOS, `expectedIosTeamId`). `signingInfo()` returns the values to configure.
* **Caching and de-duplication.** Results are cached (30 s by default), concurrent calls share one
  native call, and every check has a timeout (5 s by default). `hooking` and `debugger` are never
  cached.
* **`trustSystemApps`** (default `true`): the accessibility and notification-listener checks don't
  report preinstalled system apps, which were false positives on stock phones (for example the
  Samsung launcher's notification listener). `enabledListeners()` returns
  `NotificationListenerInfo`, and `AccessibilityService` has `isSystemApp`.
* **Typed exceptions** for action APIs: a sealed `DeviceSafetyException` with
  `UnsupportedPlatformException`, `PermissionMissingException`, `NativeFailureException` and
  `AttestationException`.
* **Testing support**: `package:device_safety_info/testing.dart` and `DeviceSafety.forTesting`
  fake the platform side in app tests.
* `PrivacyInfo.xcprivacy` for the iOS plugin, declaring its `UserDefaults` use (reason
  `CA92.1`: the stored "block third-party keyboards" setting).

### Fraud signals (Android; iOS reports unsupported)

* **`DeviceSafety.remoteAccess`** (`CheckType.remoteAccess`): remote-control apps used in
  "support call" scams (AnyDesk, TeamViewer QuickSupport, RustDesk, AirDroid...). High risk when
  one has an enabled accessibility service, which lets the remote side tap and type.
  `DeviceSafetyConfig.remoteAccessAllowlist` for your own support or MDM tool.
* **`DeviceSafety.locationSpoofing`** (`CheckType.locationSpoofing`): a mock-location app
  selected in developer options, or a mock last-known fix (only if the app already holds a
  location permission).
* **`DeviceSafety.appCloning`** (`CheckType.appCloning`): the app running inside a cloner
  (Parallel Space, VirtualXposed), a second user or dual-app space, or a work profile.
* **`DeviceSafety.mitm`** (`CheckType.mitm`): user-installed CA certificates; high risk while a
  VPN or proxy routes the traffic.
* **`DeviceSafety.keyboard`** (`CheckType.keyboard`): a third-party default keyboard; high risk
  when it also runs an accessibility service. System keyboards, Gboard and SwiftKey are trusted;
  `DeviceSafetyConfig.keyboardAllowlist` for others. On iOS, `blockCustomKeyboards(true)` plus
  one `AppDelegate` line refuses third-party keyboards.
* All five are included in `assess()` and have plain-language `RiskFlag`s.

### Protection and strong authentication

* **`DeviceSafety.deviceKey`**: EC P-256 signing keys in StrongBox / TEE (Android, with key
  attestation for a server challenge) or the Secure Enclave (iOS). `create`, `sign` (DER ECDSA /
  SHA-256), `info`, `exists`, `delete`.
* **`DeviceSafety.biometric`**: biometric-approved actions. `approve` returns a signature that
  only a strong fingerprint or face match can produce, so hooking a success callback can't fake
  it. Adding a fingerprint or face invalidates the key (`keyState` = `invalidated`, `approve`
  throws `BiometricException(enrollmentChanged)`). Android 10+ and iOS; the plugin now declares
  the normal `USE_BIOMETRIC` permission.
* **Secure text fields**: `SecureInputConfig` (`.password()`, `.pin()`, `.otp()`) turns off
  autocorrect, suggestions, IME learning, autofill and the clipboard menu; `SecureFieldGuard`
  blocks screenshots while a field is focused (sharing `SecureScreen`'s block); and
  `SecureEditableText` applies all of it.
* **`DeviceSafety.pinning`**: an `HttpClient` that checks SPKI SHA-256 pins during the TLS
  handshake, before any request bytes are sent. Works with `package:http` and dio. A mismatch
  throws `PinningException` and emits a `pin_mismatch:<host>` threat event; `spkiPinOf` reads a
  server's pin.
* New exceptions in the sealed hierarchy: `BiometricException` (with `BiometricErrorCode`) and
  `PinningException`.
* New dependency: `crypto`.

### Platform attestation (developed as 1.7.0, first released here)

Google Play Integrity on Android and Apple App Attest / DeviceCheck on iOS. The plugin gets the
tokens; your server verifies them.

* `DeviceSafety.integrity`:
  * Android: `isPlayIntegrityAvailable()`, `preparePlayIntegrity(cloudProjectNumber:)`,
    `requestPlayIntegrityToken(requestHash:)` (standard requests).
  * iOS: `isAppAttestSupported()`, `generateAppAttestKey()`,
    `attestAppAttestKey(keyId:, challenge:)`, `generateAppAttestAssertion(keyId:, clientData:)`,
    `isDeviceCheckSupported()`, `generateDeviceCheckToken()`.
* `AttestationException` / `AttestationErrorCode`: `unsupported`, `notPrepared`,
  `providerInvalid`, `playServicesUnavailable`, `network`, `tooManyRequests`, `invalidKey`,
  `invalidInput`, `serverUnavailable`, `unknown`.
* **Play Integrity is opt-in.** The plugin compiles against `com.google.android.play:integrity` but
  doesn't ship it; apps that use it add
  `implementation("com.google.android.play:integrity:1.6.0")`. Without it the calls throw
  `AttestationErrorCode.unsupported`; nothing crashes.
* **App Attest** needs the `com.apple.developer.devicecheck.appattest-environment` entitlement.
  iOS links the system `DeviceCheck` framework; there's no third-party dependency.
* `example/server_dotnet` is a reference ASP.NET Core verifier: Play Integrity decoding and policy
  (including optional licensing, Play Protect, app access risk and recent device activity
  verdicts), App Attest attestation and assertion validation, and the DeviceCheck APIs.

### Stronger detection

* **Modern root (Android):** KernelSU, APatch and Magisk 24+ files and binaries (`ksud`, `apd`,
  `resetprop`); systemless-root mounts and read-write system partitions (`root.mount_marker`,
  `root.system_rw`, `root.system_overlay`); installed root-manager apps (`root.manager_app`,
  high) and root-cloaking or patching apps (`root.cloak_app`, low); build properties
  `service.adb.root`, SELinux permissive, LineageOS root access and `ro.debuggable=1` on a `user`
  build (high), and `ro.build.type` eng/userdebug, unlocked vbmeta and
  `ro.allow.mock.location` (low).
* **Frida, Xposed and Zygisk (Android):** the C library finds Frida's agent threads
  (`hooking.frida_threads`), injector file descriptors (`hooking.frida_fds`) and inline hooks in
  libc by comparing its code with the file on disk (`hooking.text_patched`). Kotlin finds
  LSPosed, EdXposed, Riru, Zygisk and Shamiko mappings (`hooking.framework_mapped`), Xposed frames
  in the call stack (`hooking.stack_frame`), Xposed classes in the process
  (`hooking.xposed_class`) and libraries mapped writable and executable (`hooking.rwx_library`,
  low). Frida server probes in `/data/local/tmp`, which apps can't see on Android 10+, were
  removed. `hooking.xposed`, `hooking.substrate` and `hooking.shadowhook` became one signal,
  `hooking.system_library:<lib>`.
* **Emulators:** QEMU pipes and vendor emulator files (Genymotion, BlueStacks, Nox, MEmu,
  LDPlayer, ttVM) and QEMU-only properties (high); x86-only CPU, no motion sensors and a network
  operator named "Android" (low).
* **iOS:** a C jailbreak-file check (`root.native_jailbreak_files`) running off the main thread,
  a dyld image scan for injected libraries and `DYLD_INSERT_LIBRARIES` detection
  (`hooking.dyld_injection`).
* **Other new signals:** ADB enabled, HTTP proxy, external presentation display, debuggable
  build, and accessibility services that can read window content.
* **Hardened C library:** on arm64 and x86_64 Android it reads files with direct system calls, so
  hooking libc doesn't blind it. Detection strings for Kotlin and C come from one source
  (`tool/signatures.json`) and are stored encoded, so they don't appear in `strings libdsi.so` or
  the DEX. It's built with stack protector, `_FORTIFY_SOURCE`, full RELRO and a stripped symbol
  table. C ABI version 2.

### Hardening against bypasses

* `root`, `hooking` and `debugger`: if the Kotlin/Swift half of a check fails but the C half found
  high-risk evidence, the check still completes as detected (adding
  `integrity.platform_check_failed`) instead of discarding the evidence with the error. This also
  applies to `assess()`.
* Android root: a checker that throws adds `root.checker_error:<checker>` instead of silently
  counting as clean; if every checker throws, the check reports `CheckStatus.error`.
* `integrity.layer_mismatch:root_files` (low) when the Kotlin and C root-file checks disagree,
  which means one layer is being hooked.
* `integrity.native_unavailable` (low) when the bundled C library can't run on Android or iOS.
* `assess()`: an accessibility, notification-listener or malware list the platform couldn't read
  is an error, never an empty (clean) list.
* Android system properties no longer spawn a `getprop` process when a property is simply unset,
  and a `getprop` that times out is no longer read.

### Example app and docs

* **One small page per feature** (31 pages in `example/lib/features/`), grouped like the
  README: device checks, fraud signals, screen protection, proving the device and user, live
  events and tools, and policy settings. Each page shows what the feature does, the code to copy,
  and a live demo. The app is plain Material.
* App integrity runs the full server round trip with
  `--dart-define=INTEGRITY_SERVER_URL=...` (plus `PLAY_CLOUD_PROJECT_NUMBER` on Android).
* **Simpler README:** install, a three-step quick start, then one short example per feature.
  Reference material (every option, every signal, fail modes, platform setup, limits,
  performance) moved to [docs/advanced.md](docs/advanced.md).

### Internals

* Platform calls go through Pigeon-generated, type-checked APIs (one host API per feature) and
  event channels, replacing about 50 string-dispatched method names and 7 hand-wired event
  channels.
* Dart code is organized as `lib/src/core` plus
  `lib/src/features/<feature>/{domain,data,presentation}`; Kotlin and Swift as `core/` plus
  `features/<feature>/`.
* The C checks are one `dsi_collect_signals(mask)` call (`src/dsi.c`), built for Android and iOS
  by a Dart build hook and bound with FFIgen `@Native` bindings. They run on a background isolate
  and are ABI-version checked.
* All blocking Android work runs on one shared, bounded background pool; nothing blocking runs on
  the Android main thread or the Flutter UI isolate.

### Performance

Measured with `example/integration_test/perf_test.dart` in profile mode on a Galaxy S21 FE
(Android 16); full numbers and method in `example/integration_test/PERF_BASELINE.md`.

* A cold assessment of the 6 checks 1.x's `RiskSummary` ran takes about the same as 1.x (about
  108 ms).
* Repeat calls within the cache TTL take about 0.01 ms.
* All 15 detection checks, uncached, take about 45 ms in one round trip.
* A single uncached check is slower than 1.x (about 5 ms vs 1.5 ms), because checks now run on a
  background pool instead of the Android main thread.

## 1.6.0

Root and emulator detection are now **tiered**: every signal is high or low risk, and the app
chooses whether low-risk signals count. Fixes unrooted Xiaomi, Redmi and Samsung phones being
blocked as "rooted" since 1.5.4.

### New API

* `RiskLevel` (`none` / `low` / `high`), `RiskPolicy` (`standard` / `strict`) and
  `RiskCheckResult` (`level`, `highRiskSignals`, `lowRiskSignals`, `signals`, `isHighRisk`,
  `isDetected({policy})`, `withSignal`, `fromMap`), shared by root and emulator checks.
* `DeviceSafetyInfo.rootCheck` returns a `RiskCheckResult` with the root signals found, e.g.
  `path:/system/bin/su` or `prop:ro.boot.verifiedbootstate=orange`.
* `DeviceSafetyInfo.isRooted({RiskPolicy policy = RiskPolicy.standard})`: `standard` counts only
  high-risk root signals (same as `isRootedDevice`); `strict` also counts low-risk ones.
* `DeviceSafetyInfo.emulatorCheck` and `DeviceSafetyInfo.isEmulator({RiskPolicy policy})`: the
  same model for emulator/simulator detection.
* Native (Android): `dsi_root_files_level()` returns `0` none / `1` low / `2` high.

```dart
await DeviceSafetyInfo.isRooted();                            // standard: high-risk only
await DeviceSafetyInfo.isRooted(policy: RiskPolicy.strict);   // strict: low + high
final root = await DeviceSafetyInfo.rootCheck;                // level + signals
await DeviceSafetyInfo.isEmulator(policy: RiskPolicy.strict);
final emulator = await DeviceSafetyInfo.emulatorCheck;
```

### Behavior changes / fixes

* **Android – `isRootedDevice`** now returns `true` only for **high-risk** signals. 1.5.4
  reported many stock, unrooted Xiaomi, Redmi and Samsung devices as rooted: its in-process
  `PATH` lookup counted files that merely *exist* (the old `which` only matched files the app
  can execute) and counted a stock `busybox`.
  * High-risk: executable `su` / `magisk` / `daemonsu`, Magisk / SuperSU / Superuser
    artifacts, `frida-server`, `ro.secure=0`.
  * Low-risk (only via `rootCheck` or `RiskPolicy.strict`): `busybox`, a non-executable `su`,
    unlocked bootloader (`ro.boot.verifiedbootstate` `orange`/`yellow`), `test-keys` builds,
    `ro.bootmode` `recovery`/`fastboot`.
  * The native FFI file check (`checkRootFilesNative`) follows the same rule.
* **Android – `isRealDevice`** now returns `false` only for **high-risk** emulator signals. It
  used to match `unknown`, `generic` and `nox` anywhere in fingerprint / model / manufacturer /
  brand / device / product, which flagged some real budget phones and GSI ROMs as emulators.
  * High-risk: emulator hardware (`goldfish`, `ranchu`, `vbox86`, `nox`), `ro.kernel.qemu=1` /
    `ro.boot.qemu=1` (new check), SDK / emulator / Genymotion build names, a fingerprint
    starting with `generic`, or `generic` brand **and** device.
  * Low-risk (only via `emulatorCheck` or `RiskPolicy.strict`): `unknown`, `generic` or `nox`
    inside a single build field.
* **iOS:** `rootCheck` reports any IOSSecuritySuite jailbreak hit as high-risk, with
  IOSSecuritySuite's failure reasons as signals; `emulatorCheck` reports the Simulator as
  high-risk. `isRootedDevice` / `isRealDevice` are unchanged on iOS.
* **Migration:** no code changes required. To keep the old, stricter results use
  `isRooted(policy: RiskPolicy.strict)` and `isEmulator(policy: RiskPolicy.strict)`.

### Example app

* **Detection** section (`example/lib/src/sections/detection_section.dart`):
  * New **Root risk level** card (`rootCheck`) and **Emulator risk level** card
    (`emulatorCheck`): a `None` / `Low` / `High` chip, the suggested handling, and every signal
    tagged `HIGH` / `LOW`.
  * New **Strict policy (root + emulator)** switch: off = `RiskPolicy.standard`, on =
    `RiskPolicy.strict`.
  * New **Rooted (selected policy)** and **Emulator (selected policy)** tiles showing
    `isRooted(policy:)` / `isEmulator(policy:)` for the selected policy.
  * Updated subtitles: **Device is rooted / jailbroken** and **Real device** now state that
    they count high-risk signals only.
  * `rootCheck` / `emulatorCheck` results are printed to the console for diagnostics.
* New reusable widget `example/lib/src/widgets/risk_check_tile.dart` (`RiskCheckTile`).

### Docs & tests

* README: new **Root & emulator risk levels** section (signal tables, policies, usage),
  **Migrating from 1.5.x**, and **Example app: tiered checks** with a self-contained example
  screen.
* New `test/risk_check_result_test.dart` (parsing, policies, signal merging, `rootCheck` /
  `emulatorCheck` platform fallbacks) and a `rootCheck` test in
  `test/device_safety_info_test.dart`.

## 1.5.5

* **Fix (iOS):** `copyToClipboard(sensitive: false)` was ignored — the pasteboard item was always
  marked `.localOnly`, so it never synced via Universal Clipboard. `.localOnly` is now set only
  when `sensitive` is `true` (the default), matching the documented behavior and Android.
* iOS: replaced deprecated `kUTTypePlainText` (`MobileCoreServices`) with
  `UTType.plainText` (`UniformTypeIdentifiers`).

## 1.5.4

* **Fix:** `isRootedDevice` could crash the app on Android with
  `java.io.InterruptedIOException: read interrupted by close() on another thread` or
  `java.io.IOException: Stream closed`. `ShellExecutor` spawned `which su` (and `magisk`,
  `busybox`, `daemonsu`) and read its stdout/stderr on raw background threads; when the
  200 ms timeout destroyed the process, those streams were closed mid-read and the exception
  escaped on a thread with no handler, killing the process. The root-command check now looks
  the binaries up in `PATH` directly (the same lookup `which` performs), so no subprocess or
  reader thread is created at all, and it is faster. The redundant stderr thread in the
  `getprop` fallback was removed as well.
* `isRootedDevice` / `isHooked` now return `false` instead of throwing if a native check
  fails unexpectedly, so the Dart `Future` always completes. Failed checks are not cached.


## 1.5.3

* **Breaking:** `REQUEST_INSTALL_PACKAGES` is no longer declared by the plugin's own
  `AndroidManifest.xml`, so it no longer merges into every consuming app by default —
  previously every integrator paid the Play Console sensitive-permission review cost for
  this permission whether or not they used `isUnknownSourcesEnabled`, and had to know to
  opt out via `tools:node="remove"` if they didn't want it. Apps that call
  `isUnknownSourcesEnabled` must now add `<uses-permission android:name=
  "android.permission.REQUEST_INSTALL_PACKAGES" />` to their own `AndroidManifest.xml` (see
  README's [Permissions (Android)](README.md#platform-setup) section). Apps that don't
  use the feature need no manifest change. Without the permission,
  `isUnknownSourcesEnabled` already degraded to `false` via the existing
  `SecurityException` catch in `UnknownSourcesCheck.kt`, so no native code changed.

## 1.5.2

* **Fix:** `blockScreenshots(true)` crashed on iOS with `CALayerInvalid` ("layer ... is a part of
  cycle in its layer tree") on the very first call, a guaranteed, 100%-reproducible crash on real
  devices and simulators alike. `ScreenshotProtectionHandler.enableScreenshotBlocking()` added the
  secure `UITextField` as a subview of the key window, then re-parented the window's own `CALayer`
  into that field's secure sublayer — but since the field already lived inside the window's view
  hierarchy, its secure sublayer was already a descendant of `window.layer`, so the re-parent made
  the window layer its own ancestor, an illegal CoreAnimation cycle. The secure field is now hosted
  in its own separate `UIWindow` so its layer tree never overlaps the target window's before the
  re-parent happens.

## 1.5.1

* **Fix:** `isRootedDevice()` crashed with a fatal `NoSuchMethodError` on real Android 7.0/7.1
  (API 24/25) devices — the exact floor this package's README lists as the minimum supported
  version (#19). `ShellExecutor.kt` called `Process.destroyForcibly()` and
  `Process.waitFor(long, TimeUnit)` unconditionally; both were added in API 26. Since
  `isRootedDevice()` typically runs unconditionally at app startup, this was a guaranteed,
  100%-reproducible crash on API 24/25 hardware, not an edge case. Both calls are now guarded by
  `Build.VERSION.SDK_INT`, with a polling-based bounded wait on API 24/25 so the 200ms timeout
  behavior is preserved instead of falling back to an unbounded `waitFor()`. Thanks to
  [@Enrrique-Rojas](https://github.com/Enrrique-Rojas) for the detailed report and diagnosis!

## 1.5.0

**Internal restructuring — feature modules, not a rewrite.** `lib/`, the Android Kotlin plugin, and
the iOS Swift plugin are now organized as one vertical slice per feature (root detection, screen
capture, screenshot, clipboard, overlay-attack, call activity, VPN, etc.) instead of a handful of
large files implementing everything inline. This is purely structural — every existing top-level
import (e.g. `package:device_safety_info/vpn_check.dart`) and every existing `DeviceSafetyInfo`
member keeps its exact signature and behavior; nothing here is a breaking change. `compileSdk`
(and the example app's `targetSdk`) are bumped to 37.

**New — screenshot overlay modes:**
* `DeviceSafetyInfo.setScreenshotOverlayMode(mode: ScreenshotOverlayMode, ...)` /
  `clearScreenshotOverlayMode()` show a real, visible blur/color/image overlay over the active
  screen whenever a capture or recording is detected — a branded "content hidden" placeholder
  instead of the plain black rectangle `blockScreenshots` alone produces. FLAG_SECURE (Android) and
  the iOS secure-layer trick prevent the OS from rendering anything at all *into* a capture, so this
  overlay is a visible, on-screen-only effect, shown reactively while a capture/recording is active.
  Android blur requires API 31+ (degrades to a translucent scrim below that); iOS blur uses a system
  material blur style. Android + iOS.
* `DeviceSafetyInfo.isScreenshotBlocked` / `toggleScreenshotBlocking()` — convenience query/toggle
  alongside the existing `blockScreenshots`.

**New — screen-recording detection:**
* `ScreenRecordingDetector.isSupported` / `onScreenRecordingChanged` (plus
  `onScreenRecordingStarted`/`onScreenRecordingStopped` convenience filters) detect an active
  screen-recording *session*, distinct from `isScreenCaptured`/`onScreenCapturedChanged` (which
  covers screen mirroring/external-display capture). Android: backed by the real
  `WindowManager.addScreenRecordingCallback` API, API 35+ only — `isSupported` reports `false`
  below that rather than guessing. iOS has no API distinguishing "recording" from
  "mirroring/AirPlay" — both surface through the same `UIScreen.isCaptured` signal
  `isScreenCaptured` already uses, so `isSupported` is always `true` there and the two streams
  report identically; this is documented on `ScreenRecordingDetector` itself.
* **Fix:** declared the `android.permission.DETECT_SCREEN_RECORDING` manifest permission this
  feature requires (missing in the initial implementation), and made registration fail soft —
  some OEM builds deny it at runtime even when declared (observed on a Samsung device), which
  previously crashed with an uncaught `SecurityException` instead of delivering a
  `permission_denied` stream error like the plugin's other permission-gated streams do.

**New — `SecureScreen` widget**: a declarative, ref-counted wrapper (`SecureScreen(child: ...)`)
that engages `blockScreenshots` while mounted and releases it once no `SecureScreen` remains in the
tree — pure Dart, no native code of its own. Nested/sibling `SecureScreen`s compose correctly.

**`NewVersionChecker`/`VersionStatus` hardening:**
* **Fix:** `VersionStatus.canUpdate` no longer throws on a non-purely-numeric version segment
  (e.g. `"1.2.3-beta"`) — version comparison now degrades unparseable segments to `0` instead of
  crashing.
* **New:** `NewVersionChecker(minAppVersion: ...)` + `VersionStatus.urgency`
  (`UpdateUrgency.none`/`optional`/`required`) — force/required-update support. The threshold is
  always developer-supplied (your own remote config, or hardcoded), never scraped from the store,
  since anything parsed out of store HTML/metadata is one layout change away from breaking.
* **New:** `NewVersionChecker(iOSAppStoreId: ...)` — an optional numeric App Store ID fallback,
  retried when the bundle-ID-keyed lookup returns no results (a reported failure mode even for
  live, published apps).
* **Fix:** both store lookups now fail soft (return `null`) on any unexpected response shape,
  instead of letting a `TypeError`/`FormatException` escape `getVersionStatus()`.
* **Fix:** `simpleHttpGet` now has a 10s timeout; a hung store endpoint could previously hang
  `getVersionStatus()` indefinitely.
* Deliberately not implemented: release-notes/"what's new" extraction — this field is unreliable
  and inconsistently formatted across both stores; documented as a known limitation in the README
  instead of shipping a frequently-broken scraper for it.

## 1.4.1

* **Fix:** iOS builds failing under Flutter's Swift Package Manager integration with
  `product 'device-safety-info' ... not found in package 'device_safety_info'` (#17). Flutter's
  generated `FlutterGeneratedPluginSwiftPackage` requests each plugin's SPM library product by its
  pubspec name with underscores replaced by hyphens (`device-safety-info`), but `Package.swift`
  declared the product with an underscore. The product name now matches the convention used by
  every other Flutter plugin. Thanks to [@jey-avono](https://github.com/jey-avono) for reporting
  and diagnosing this!

## 1.4.0

**New checks — Android banking-malware defenses** (added in response to advisory coverage of
Android banking trojans like TrickMo/PhantomCall):
* **New:** Notification Listener enumeration — `enabledNotificationListeners` /
  `isAnyNotificationListenerEnabled` surface which apps currently hold notification-listener access
  (the mechanism banking trojans commonly abuse to intercept OTP/SMS notifications). Android only.
* **New:** Unknown-sources / sideloading check — `isUnknownSourcesEnabled`. On Android 8+ this can only
  answer "has *this app* been granted install rights" (not "has some other app"), a real API limitation
  documented in the getter's own doc comment. Requires `REQUEST_INSTALL_PACKAGES` (query-only, never
  installs anything) — strip it via `tools:node="remove"` in your manifest if you don't use this check.
* **New:** Call-screening role — `isCallScreeningRoleAvailable`, `isCallScreeningRoleHeldByThisApp`,
  `openCallScreeningRoleSettings()`. Android's `RoleManager.getRoleHolders()` (which would reveal which
  app holds the role) is a privileged system API unavailable to third-party apps — these three cover
  what's actually achievable: capability check, self-check, and a settings deep-link so the user can
  review the current holder themselves. Android only, API 29+.
* **New:** Call activity detection — `onCallActivityChanged` stream + `isCallActive` getter detect when
  *any* call (native SIM or a VoIP call from WhatsApp/Teams/Skype/Meet/imo/etc.) starts or ends, without
  identifying which app is calling (not achievable on either platform). Android: `TelephonyManager` (SIM,
  needs `READ_PHONE_STATE`) + system-wide `AudioManager` routing state (any VoIP app, generically). iOS:
  `CXCallObserver` (CallKit) + `AVAudioSession` interruption notifications. Detect-only, like every other
  stream in this plugin — no lockdown/navigation policy is embedded. Native listeners only run while the
  stream has an active subscriber.

**Dependency removal** (eliminates consumer version-conflict risk from this plugin's own
`dependencies:`):
* Removed `connectivity_plus`, `package_info_plus`, and `http` — replaced with a native
  `device_safety_info/connectivity_events` EventChannel, a native `getPackageInfo` MethodChannel call,
  and a minimal `dart:io HttpClient`-based helper (`lib/src/http/simple_http_get.dart`) respectively.
  `VPNCheck`, `NewVersionChecker`, and `IOCDomainBlocker` are unaffected from the outside.

**Toolchain modernization** (Flutter 3.47 plugin-template baseline):
* **Breaking (iOS):** minimum iOS version raised `13.0` → `16.0`.
* **Fix (iOS — Swift Package Manager):** `Package.swift` moved from the flat `ios/Package.swift` to
  `ios/device_safety_info/Package.swift` — the path Flutter's tooling actually scans for plugin SPM
  support (`Plugin.pluginSwiftPackageManifestPath` in `flutter_tools`). The previous flat location was
  never discovered by Flutter's build system, so SPM support was silently non-functional despite being
  present; only the CocoaPods path was ever exercised. The native C FFI source now lives in its own SPM
  target (`device_safety_ffi`) since SwiftPM doesn't support mixed Swift+C sources in one target.
* **Dependency:** Android toolchain baseline bumped to match the Flutter 3.47 plugin template — Gradle
  `8.14` → `9.3.1`, Android Gradle Plugin `8.12.1` → `9.1.0`, Kotlin `2.2.20` → `2.4.0`.
* **Dependency:** `flutter_lints` `any` → `^6.0.0`.
* Removed the plugin's Kotlin-level (`android/src/test/kotlin`) unit test in favor of relying solely on
  the Dart-level test suite (`test/device_safety_info_test.dart`) — one less native test dependency
  (`kotlin-test`, `mockito-core`) to keep in sync, and this plugin's actual public surface is the Dart API.

## 1.3.0
* **Fix (Android — 16 KB page size):** `libdevice_safety_ffi.so` is now linked with
  `-Wl,-z,max-page-size=16384` / `common-page-size=16384`, fixing Google Play Console's "native library
  not 16 KB compatible" warning for `arm64-v8a` and `x86_64`.
* **Fix (Android — build):** the plugin module now declares its own self-contained `buildscript`
  classpath and explicitly applies the Kotlin Android Gradle plugin, instead of relying on transitive
  application via Flutter's Gradle plugin — that assumption didn't hold under all AGP/Gradle
  declarative-`plugins{}` configurations, causing Kotlin sources to silently not compile and
  `cannot find symbol DeviceSafetyInfoPlugin` build failures (#14).
* **New:** Overlay Attack Detection — `onOverlayAttackDetected` stream and `blockTouchesWhenObscured()`
  detect/block touches delivered while another app is drawing an overlay on top of yours (tapjacking).
  Android only; throws `PlatformException('UNSUPPORTED_PLATFORM', ...)` on iOS, where app sandboxing
  makes cross-app overlays structurally impossible.
* **New:** Clipboard Protection — `copyToClipboard()` (with `sensitive` + `autoClear` options),
  `clearClipboard()`, and `onClipboardChanged` stream. Android: `ClipDescription.EXTRA_IS_SENSITIVE`
  (API 33+). iOS: `UIPasteboard` `.expirationDate`/`.localOnly`. Android + iOS.
* **New:** `IOCDomainBlocker` — lightweight IOC/C2 domain-reputation lookup (`isBlocked`,
  `updateBlocklist`, `loadRemoteBlocklist`) to wire into your own HTTP client or WebView guard.
  Pure Dart, no native dependency. Android + iOS.
* **New:** Malware Package Detection — `MalwarePackageDetector.isPackageInstalled()` /
  `scanKnownMalware()` check specific package names against a list you supply. Android only.
  Requires declaring each package name in your app's own `<queries>` manifest block (Android 11+
  package visibility filtering) — this plugin deliberately doesn't request the broader
  `QUERY_ALL_PACKAGES` permission, which Google Play gates behind manual approval and would be
  merged into every app depending on this plugin.
* **New:** Accessibility Abuse Detection — `DeviceSafetyInfo.enabledAccessibilityServices` /
  `isAnyAccessibilityServiceEnabled` read `Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES`. Android
  only, no new permission.
* **New:** Play Protect Status — `DeviceSafetyInfo.playProtectStatus` reads the `package_verifier_user_consent`
  OS setting Play Protect's toggle controls. Android only, no new permission or dependency. (SafetyNet's
  Verify Apps API, the old documented way to read this, was fully retired in January 2025.)
* **New:** Idle Session Timeout — `IdleTimeoutGuard` widget fires a callback after a period of no
  touch activity anywhere in the wrapped subtree. Pure Dart, no native code, Android + iOS.
* **New:** Risk Summary — `RiskSummary.evaluate()` aggregates the rooted/hooked/debugger/screen-capture/VPN/
  screen-lock checks into a list of plain-language `RiskFlag`s. Pure Dart, no new platform channel calls.

## 1.2.0
* **Fix (Android — ANR):** `isRootedDevice` and `isHooked` now run on a background thread pool — eliminates main-thread shell spawning and ANR risk.
* **Fix (Android — Performance):** `SystemPropsChecker` now reads system properties via `android.os.SystemProperties` reflection (zero-cost cache read) before falling back to `getprop` shell spawn — worst-case latency for 4 property checks drops from ~800 ms to near-zero.
* **Fix (Android):** `ShellExecutor` migrated from `Runtime.exec()` to `ProcessBuilder` — stdout is now drained concurrently with `waitFor`, eliminating a race condition where `readLine()` blocked after the timeout expired.
* **Fix (Android):** API-34 `ScreenCaptureCallback` executor was never shut down on `stopScreenshotDetection()` — fixed resource leak.
* **New (Android):** 30-second TTL result cache for `isRootedDevice` and `isHooked` — repeated polls within the window return immediately without spawning any processes.
* **Dependency (Android):** Kotlin updated `1.9.22` → `2.2.0`; Android Gradle Plugin `8.2.2` → `8.12.1`.
* **Dependency (iOS SPM):** `swift-tools-version` bumped `5.9` → `6.0` (compiles in Swift 5 language mode — no source changes needed).
* **Dependency (iOS SPM):** IOSSecuritySuite minimum version raised from `1.9.0` to `1.9.11`.
* **Dependency (Dart):** Dart SDK floor raised to `>=3.5.0`; Flutter floor raised to `>=3.24.0` — this also fixes the "Swift Package Manager not supported" flag on pub.dev (pub.dev requires Flutter ≥ 3.19.0 to recognise SPM support). `flutter_lints` pinned to `^6.0.0`.

## 1.1.0
* **New:** `onScreenshotTaken` stream — fires when the user takes a screenshot. Android API 34+: uses `Activity.ScreenshotCallback` (no permission needed). Android API 24–33: uses `MediaStore` `ContentObserver` (host app must hold `READ_MEDIA_IMAGES` at runtime). iOS: `UIApplication.userDidTakeScreenshotNotification` (no permission needed).
* **New:** `setRecentsOverlay({int argbColor})` — shows a solid-color overlay over the app thumbnail in the recent-apps switcher. Automatically shown on background, hidden on foreground. Android + iOS.
* **New:** `clearRecentsOverlay()` — removes the recents overlay.
* **Fix:** `blockScreenshots()` now works on iOS via the `UITextField.isSecureTextEntry` layer trick — the key window's `CALayer` is re-parented into the text field's secure sublayer, which the system protects from screenshots and recordings.
* **New:** `dart:ffi` native C/C++ layer — Frida `/proc/self/maps` scan + port scan (27042/27043), root `stat()` check, and debugger `TracerPid` check all run below the JVM/Swift runtime, making them significantly harder to hook
* **New:** Swift Package Manager (SPM) support via `Package.swift` — Flutter 3.19+ projects can now resolve the plugin without CocoaPods
* **New:** `isDebuggerAttached` API — detects attached debuggers via native sysctl (iOS) and TracerPid (Android)
* **New:** `isHooked` now implemented on iOS via `IOSSecuritySuite.amIReverseEngineered()`
* **New:** `checkFridaByMaps()` and `checkRootFilesNative()` exposed as standalone public APIs
* **Fix:** `isRootedDevice` now combines native C `stat()` check with JVM-level check — false negatives from hooked `File.exists()` no longer silently bypass detection
* **Fix:** `isVPNCheck` and `isRootedDevice` were returning `true` as default on null/error — corrected to `false`
* **Fix:** `ScreenCaptureDetector` was flagging HDMI monitors and Chromecast as screen captures — fixed with `FLAG_PRESENTATION` check
* **Fix:** `ro.debuggable=1` was incorrectly flagging all developer/debug builds as rooted — removed from root detection
* **Fix:** `com.google.android.packageinstaller` was listed as a trusted store — it is the APK sideload installer; removed
* **Fix:** iOS `#if TARGET_OS_SIMULATOR` C macro silently had no effect in Swift — corrected to `#if targetEnvironment(simulator)`
* **Fix:** iOS `UIScreen.main.isCaptured` deprecated in iOS 16 — replaced with scene-based API with fallback
* **Fix:** `blockScreenshots`/`hideMenu` returned success silently when `Activity` was null — now returns `error("NO_ACTIVITY")`
* **Fix:** `exitProcess(0)` was called before `result.success()` — Dart Future now resolves before process exits
* **Fix:** `DisplayListener` was not unregistered on engine detach — memory leak fixed
* **Fix:** `VPNCheck` stream now emits initial VPN state immediately on creation
* **Fix:** `ShellExecutor` timeout increased from 50 ms to 200 ms; stderr now drained to prevent process hangs
* **Fix:** Production `print()` calls replaced with `debugPrint()` throughout
* **Fix:** Podspec metadata (version, description, homepage, author) updated from placeholder values
* **Removed:** `ro.debuggable` false-positive root indicator
* **Removed:** `com.google.android.packageinstaller` from trusted stores
* **Removed:** Unused `LaunchModeVersion` enum
* **Removed:** Dead pre-API-17 code path in `DevelopmentModeCheck` (minSdk is 24)

## 1.0.3
* @magnus-lpa thank you for contributing screen lock issue in iOS
* @UADACID thank you for pointing out 16KB issue in Android fixed


## 1.0.2
> Note: This release has breaking changes.
> On Android plugin now requires the following:
> - Android Gradle Plugin >=8.12.1
> - Gradle wrapper >=8.13
> - Kotlin 2.2.0


## 1.0.1
* Android isRealDevice check issue fixed


## 1.0.0
* Dependency updated
* iOS issue fixed
* Application is installed from store check feature added
* Local and store version check feature added


## 0.0.9
* Dependency updated
* iOS issue fixed
* @jiazeh thank you for contributing
* AndroidManifest.xml issue fixed


## 0.0.8
* iOS issue fixed


## 0.0.7
* Dependency updated
* iOS issue fixed


## 0.0.6
* Dependency updated
* VPN module modification


## 0.0.5
* Dependency updated
* AGP version updated
* Kotlin version updated
* Code refactoring


## 0.0.4
* Dependency updated
* AGP version updated
* Kotlin version updated
* Code refactoring


## 0.0.3
* VPN detection issue fixed in iOS


## 0.0.2
* Example project and documentation updated


## 0.0.1
* Flutter JailBreak, Rooted, Emulator/Simulator, External storage, VPN Detector, Application Update Checker and Screen Lock  detection.


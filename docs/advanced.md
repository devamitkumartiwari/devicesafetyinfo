# device_safety_info: advanced guide

The [README](../README.md) shows how to use each feature. This page has the details: how results
and policies work, every configuration option, every signal, platform setup, and the limits of
on-device checks.

## Contents

- [How checks work](#how-checks-work)
- [Configuration](#configuration)
- [Detection details](#detection-details)
- [Signal catalogue](#signal-catalogue)
- [Threat stream](#threat-stream)
- [Protection details](#protection-details) (exceptions, certificate pinning)
- [Strong authentication](#strong-authentication)
- [Attestation](#attestation)
- [Other tools](#other-tools)
- [Secure configuration](#secure-configuration) (env files, levels L1–L4, server tier)
- [Limits of on-device checks](#limits-of-on-device-checks)
- [Android setup](#android-setup)
- [iOS setup](#ios-setup)
- [Testing your app](#testing-your-app)
- [Platform support](#platform-support)
- [Performance](#performance)

## How checks work

### One shape for every check

Every detection API has the same two methods:

```dart
Future<CheckResult> check({bool refresh = false});
Future<bool> isDetected({bool refresh = false});
```

A `CheckResult` tells you what happened and why:

| Field | Meaning |
|---|---|
| `status` | `completed`, `unsupported` (not on this platform), `error`, `timedOut`, or `skipped` (policy `off`) |
| `signals` | every indicator found, each with an `id`, a `RiskLevel` (`low` / `medium` / `high`) and a `source` |
| `level` | the highest signal level |
| `detected` | the decision, with your policy already applied |
| `policy`, `error`, `elapsed` | what was applied, why it failed, how long it took |

Detection APIs **never throw**. A check that fails reports `CheckStatus.error` or `timedOut`
instead of pretending the device is clean.

### Signals, levels and policies

Each signal is **high** (clear evidence only an attack tool or emulator produces, such as Magisk
files or Frida in memory), **medium** (a meaningful hint that some genuine phones still show,
such as an executable `su` or a read-write `/system`) or **low** (weak evidence that normal
devices also show, such as a stock `busybox`, an unlocked bootloader or a VPN). The policy
decides which count:

| Policy | Detected when |
|---|---|
| `RiskPolicy.light` (default) | any **high** signal. Genuine phones aren't flagged |
| `RiskPolicy.standard` | any **medium** or **high** signal. Catches more; some genuine budget phones and Chromebooks are flagged |
| `RiskPolicy.strict` | any signal |
| `RiskPolicy.off` | never; the check doesn't run |

### Fail modes

What a check reports when it errors or times out:

| Fail mode | An error or timeout counts as |
|---|---|
| `FailMode.open` (default) | not detected |
| `FailMode.closed` | detected |

`open` is the default so a flaky platform call never locks honest users out. Under `open`, an
attacker who makes a check *fail* (for example by hooking the platform call so it throws) gets
"not detected". For banking-grade apps, close the security-critical checks:

```dart
failModes: {CheckType.root: .closed, CheckType.hooking: .closed, CheckType.debugger: .closed},
```

Two defences apply in either mode:

- `root`, `hooking` and `debugger` each combine a Kotlin/Swift half with a C half. If the platform
  half fails but the C half found **high** evidence, the check still completes as detected and
  adds `integrity.platform_check_failed`.
- On Android, a root checker that throws adds `root.checker_error:<checker>` (low) instead of
  counting as clean. If every checker throws, the check reports an error.

### Caching and speed

- Results are cached for 30 s by default (`cacheTtl`); pass `refresh: true` to bypass the cache.
  The cache is also dropped when the app returns to the foreground, where the user may have
  changed a setting.
  `hooking` and `debugger` are never cached, because Frida or a debugger can attach at any moment.
- Concurrent calls for the same check share one native call.
- Every check has a timeout (5 s by default).
- `DeviceSafety.assess()` runs many checks in **one platform round trip**, in parallel on the
  native side and alongside the C checks.
- Nothing blocking runs on the Flutter UI isolate or the Android main thread.

## Configuration

`initialize` is optional: without it, the defaults below apply. It can be called again at any
time, which clears cached results.

```dart
await DeviceSafety.initialize(DeviceSafetyConfig(
  defaultPolicy: .light,           // the default: only high signals count
  policies: {CheckType.root: .standard, CheckType.vpn: .strict, CheckType.developerMode: .off},
  signalOverrides: {
    'vpn.active': .high,             // count VPNs under every policy
    'emulator.generic_build': .none, // ignore this signal entirely
  },
  failMode: .open,
  failModes: {CheckType.root: .closed, CheckType.hooking: .closed},
  cacheTtl: Duration(seconds: 30),
  timeout: Duration(seconds: 5),
  accessibilityAllowlist: {'com.google.android.marvin.talkback'},
  notificationListenerAllowlist: {'com.google.android.projection.gearhead'},
  trustSystemApps: true,
  malwarePackages: {'com.example.known.malware'},
  iocBlocklist: {'evil.example', '*.phishing.example'},
  expectedSigningCertificates: {'AB:CD:...'}, // tampering check (Android)
  expectedIosTeamId: 'ABCDE12345',            // tampering check (iOS)
  remoteAccessAllowlist: {'com.teamviewer.host.market'}, // your own support tool
  keyboardAllowlist: {'com.corp.securekeyboard'},
  logger: (message, {error, stackTrace}) => log(message, error: error),
));
```

| Option | Default | Purpose |
|---|---|---|
| `defaultPolicy` | `light` | Policy for checks not listed in `policies` |
| `policies` | empty | Per-check policy |
| `signalOverrides` | empty | Change one signal's level by id; `.none` ignores it |
| `failMode` / `failModes` | `open` | What errors and timeouts count as |
| `cacheTtl` | 30 s | How long results are reused; `Duration.zero` disables caching |
| `timeout` | 5 s | When a check is reported as `timedOut` |
| `accessibilityAllowlist` | empty | Trusted accessibility services (component or package name) |
| `notificationListenerAllowlist` | empty | Trusted notification listeners (component or package name) |
| `trustSystemApps` | `true` | Don't report services and listeners from preinstalled system apps |
| `malwarePackages` | empty | Packages the malware check looks for |
| `iocBlocklist` | empty | Initial IOC domain blocklist |
| `expectedSigningCertificates` | empty | SHA-256 of your Android signing certificates |
| `expectedIosTeamId` | none | Your Apple team id, for re-signed iOS builds |
| `remoteAccessAllowlist` | empty | Remote-control apps (package names) not to report, e.g. your MDM or support tool |
| `keyboardAllowlist` | empty | Keyboards (package names) not to report; system keyboards, Gboard and SwiftKey are already trusted |
| `logger` | none | Receives diagnostic messages |

Signal overrides match the part of the id before `:`, so `'malware.installed'` matches
`malware.installed:com.example.app`.

### Allowlists and system apps

The accessibility and notification-listener checks report every enabled service or listener that
isn't allowlisted. Preinstalled system apps (and updates to them) are trusted by default, because
nearly every phone has some; set `trustSystemApps: false` to report them too.

Some legitimate apps are installed from Play rather than preinstalled, so they aren't system apps
and need allowlisting. Common ones are Android Auto (`com.google.android.projection.gearhead`),
Wear OS (`com.google.android.wearable.app`), Galaxy Wearable
(`com.samsung.android.app.watchmanager`) and TalkBack (`com.google.android.marvin.talkback`). The
package doesn't allowlist them for you: a sideloaded app could reuse a package name, so allowlist
only what fits your users.

## Detection details

### Assessing everything at once

```dart
final report = await DeviceSafety.assess();            // every detection check
final login = await DeviceSafety.assess(checks: [
  CheckType.root, CheckType.hooking, CheckType.tampering,
]);

report.detected;  // any check detected?
report.flags;     // plain-language title and description per detected check
report.results;   // Map<CheckType, CheckResult>
report.level;     // highest signal level overall
report.failed;    // checks that errored or timed out
```

### Tampering (repackaged apps)

A repackaged app is signed with someone else's key. Configure the certificates you sign with:

```dart
// Find your certificate's SHA-256 once (or copy it from Play Console > App integrity):
print((await DeviceSafety.tampering.signingInfo()).certificateSha256);

await DeviceSafety.initialize(DeviceSafetyConfig(
  expectedSigningCertificates: {'AB:CD:...'}, // Play app signing key (+ upload key for sideloads)
  expectedIosTeamId: 'ABCDE12345',
));
```

Without `expectedSigningCertificates`, the Android check reports `unsupported`.

### Fraud signals

`remoteAccess`, `locationSpoofing`, `appCloning`, `mitm` and `keyboard` target account-takeover
and fraud-farm setups rather than a compromised OS. They are Android checks; on iOS they report
`unsupported`, because apps can't see other apps, the trust store or the active keyboard there.

- A remote-control app that is merely installed is low risk (IT staff use them). Its
  accessibility service being enabled is high risk: that's what lets the other side tap and type.
- `location.mock_fix` reads the last known location only if your app already holds a location
  permission; the package never asks for one.
- Cloned spaces from phone makers (Samsung Dual Messenger, Xiaomi Second Space, Secure Folder)
  are low risk; running inside another app's container is high risk.
- Pair `mitm` with [certificate pinning](#certificate-pinning), which protects your own traffic
  whatever CA is installed.

## Signal catalogue

Every signal id has the form `check.signal`, optionally followed by `:detail` (a path, a
property value, a library or a package name).

| Check | High (every policy) | Medium (standard and strict) | Low (strict only) |
|---|---|---|---|
| `root` (Android) | `root.binary_executable` (`magisk`, `ksud`, `resetprop` in `PATH`), `root.manager_file` (Magisk, KernelSU, APatch, SuperSU files), `root.manager_app` (Magisk, KernelSU, APatch, SuperSU, LSPosed installed), `root.mount_marker` (Magisk, KernelSU, APatch mounts), `root.ro_secure_off`, `root.adb_root`, `root.native_files`, `root.native_mounts` | `root.su_executable` and `root.binary_executable` for `su`/`apd` (some stock ROMs ship `su`), `root.system_rw` (`/` or `/system` read-write), `root.selinux_permissive`, `root.selinux_disabled`, `root.debuggable_user_build`, `root.lineage_root_access`, `root.root_tool_app` (one-click root apps, legacy Xposed/Substrate installers) | `root.su_present`, `root.binary_present`, `root.busybox`, `root.cloak_app` (RootCloak, Hide My Applist, Lucky Patcher...), `root.system_overlay` and `root.system_rw_partition` (OEM partitions layered onto system folders, read-write vendor/product: stock Xiaomi, Oppo, Samsung... ROMs do this), `root.test_keys`, `root.debug_build`, `root.recovery_boot`, `root.verifiedboot_unlocked`, `root.bootloader_unlocked`, `root.mock_location_allowed`, `root.native_su_present`, `root.checker_error` |
| `root` (iOS) | `root.jailbreak_<check>` for each failed IOSSecuritySuite check, `root.native_jailbreak_files` (`/var/jb`, Sileo, Substrate... checked from C) | | `root.jailbreak_urlSchemes`, `root.ios_app_on_mac` (an iPhone app on a Mac; the check reports `unsupported`) |
| `emulator` | `emulator.hardware` (incl. Cuttlefish), `emulator.qemu`, `emulator.qemu_prop`, `emulator.file` (QEMU pipes; Genymotion, BlueStacks, Nox, MEmu, LDPlayer files), `emulator.build_name` (incl. Cuttlefish, Windows Subsystem for Android, Waydroid), `emulator.generic_fingerprint` (next to other emulator evidence), `emulator.generic_brand_device`, `emulator.simulator` | `emulator.generic_fingerprint` (alone, as on some AOSP phones and GSI ROMs), `emulator.x86_only` (also Chromebooks), `emulator.qemu_prop_weak` (`qemu.hw.mainkeys`, set by many real ROMs), `emulator.file_weak` (a QEMU library old phones ship) | `emulator.generic_build`, `emulator.no_motion_sensors`, `emulator.network_operator` |
| `hooking` | `hooking.frida_maps`, `hooking.frida_threads`, `hooking.frida_fds`, `hooking.frida_port`, `hooking.frida_server`, `hooking.text_patched` (libc code differs from disk: an inline hook), `hooking.framework_mapped` (LSPosed, EdXposed, Riru, Zygisk modules, Shamiko in memory), `hooking.xposed_class`, `hooking.stack_frame`, `hooking.system_library`, `hooking.dyld_injection`, iOS `hooking.<check>` | `hooking.inline_hook_library` (ShadowHook in a system folder) | `hooking.rwx_library` (a library mapped writable and executable outside system and app paths), `hooking.ios_app_on_mac` |
| `debugger` | `debugger.attached`, `debugger.traced` | | `debugger.debuggable_build` |
| `tampering` | `tampering.signature_mismatch`, `tampering.signature_unreadable` (Android), `tampering.team_id_mismatch` (iOS) | | `tampering.provisioning_profile` (iOS) |
| `developerMode` | `developer_mode.enabled`, `developer_mode.adb_enabled` (USB debugging), `developer_mode.adb_wifi_enabled` (Wireless debugging, Android 11+), `developer_mode.usb_connected` (a computer attached by cable with USB debugging on, right now) | | |
| `screenLock` | `screen_lock.none` | | |
| `storeInstall` | | | `store_install.unknown_installer` |
| `externalStorage` | | | `external_storage.installed` |
| `unknownSources` | | | `unknown_sources.allowed` |
| `playProtect` | | `play_protect.disabled` (the setting can be stale; Play Integrity's `playProtectVerdict` is reliable) | `play_protect.unknown` |
| `accessibility` | `accessibility.window_reader` (can read other apps' screens) | | `accessibility.service` |
| `notificationListener` | `notification_listener.untrusted` | | |
| `vpn` | | | `vpn.active`, `vpn.http_proxy` |
| `screenCapture` | `screen_capture.recording`, `screen_capture.mirroring` | | `screen_capture.external_display` |
| `malware` | `malware.installed` | | |
| `remoteAccess` | `remote_access.control_service:<package>` | | `remote_access.app_installed:<package>` |
| `locationSpoofing` | `location.mock_app_selected:<package>`, `location.mock_fix` | | `location.mock_app_installed:<package>` |
| `appCloning` | `clone.virtual_container:<host>` | `clone.virtual_container:unknown_path` (an unrecognised data folder) | `clone.secondary_user`, `clone.work_profile`, `clone.cloner_installed:<package>` |
| `mitm` | `mitm.user_ca_with_proxy` | | `mitm.user_ca:<certificate name>` |
| `keyboard` | `keyboard.third_party:<package>` (with an accessibility service) | | `keyboard.third_party:<package>` |
| `root`, `hooking`, `debugger` | | | `integrity.native_unavailable` (the C library didn't load), `integrity.platform_check_failed` (reported next to high C evidence), `integrity.layer_mismatch:root_files` (Kotlin and C disagree: one layer is being hooked) |

Signals whose `source` is `SignalSource.ffi` come from C code (`src/dsi.c`) that runs on a
background isolate. On arm64 and x86_64 Android it reads files with direct system calls, so
hooking libc (what most Frida root-bypass scripts do) doesn't hide anything from it, and its
detection strings are stored encoded.

## Threat stream

```dart
DeviceSafety.threats.listen((ThreatEvent e) {
  // e.type: the CheckType
  // e.detail: 'screenshot', 'capture_started', 'recording_started', 'obscured_touch',
  //           'vpn_connected', 'pin_mismatch:<host>', or null when a check became detected
  // e.result: the CheckResult that triggered it, for detections
  analytics.log('threat', e.type.name);
});
```

Events fire when a check **becomes** detected, and, while the stream is listened to, for live
events: screenshots, capture or recording starting, tapjacking touches and a VPN connecting. A
failed [pin check](#certificate-pinning) always emits `CheckType.mitm` with
`pin_mismatch:<host>`.

The package never terminates the app. If you decide to, call `DeviceSafety.terminateApp()`.

## Protection details

Action APIs throw typed exceptions: `UnsupportedPlatformException`, `PermissionMissingException`,
`NativeFailureException`, and for the features below `BiometricException` and
`PinningException` (all `DeviceSafetyException`).

### Certificate pinning

`DeviceSafety.pinning` creates a `dart:io` `HttpClient` that checks the server's public key
during the TLS handshake, before any request bytes are sent. A proxy with a trusted CA can then
no longer read your API traffic.

```dart
final pins = PinningConfig({
  // base64 SHA-256 of the leaf certificate's SubjectPublicKeyInfo: current key + backup key
  'api.example.com': {'fk9XHhHbogE9XGaAfesn/HnyYWU7bGalXhRCxlOPYMI=', 'BACKUP...='},
});

final http = IOClient(DeviceSafety.pinning.createHttpClient(pins));   // package:http
dio.httpClientAdapter = IOHttpClientAdapter(                           // dio
  createHttpClient: () => DeviceSafety.pinning.createHttpClient(pins),
);
```

- A mismatch throws `PinningException` and emits a `pin_mismatch:<host>` threat event.
- Plain HTTP to a pinned host is refused. Hosts that aren't listed get normal TLS validation.
- Each host needs at least two pins, so you can change keys without locking users out. Renew
  certificates with the same key (for example certbot `--reuse-key`), or ship the new pin in an
  app update before you switch.
- Only the leaf key can be pinned (Dart exposes only the peer certificate), and the client
  never uses a proxy.

Get a server's pin:

```sh
openssl s_client -connect api.example.com:443 </dev/null 2>/dev/null \
  | openssl x509 -pubkey -noout | openssl pkey -pubin -outform der \
  | openssl dgst -sha256 -binary | base64
```

or in a debug build, `await DeviceSafety.pinning.spkiPinOf(Uri.https('api.example.com'))`.

## Strong authentication

### Device-bound keys

A session token can be copied to another device; a key in secure hardware can't.
`DeviceSafety.deviceKey` creates an EC P-256 key in StrongBox or the TEE (Android) or the Secure
Enclave (iOS), and signs with it.

```dart
// At login: create the key and register it with your server.
final key = await DeviceSafety.deviceKey.create('session', challenge: serverChallenge);
key.publicKey;          // DER SubjectPublicKeyInfo
key.securityLevel;      // strongBox, tee, secureEnclave or software
key.attestationChain;   // Android: X.509 chain proving the key lives in secure hardware

// For each sensitive request: sign a server nonce plus the request.
final signature = await DeviceSafety.deviceKey.sign('session', utf8.encode(nonce + body));
```

Signatures are DER-encoded ECDSA with SHA-256 (`SHA256withECDSA` in Java/Kotlin,
`ECDsa.VerifyData(..., DSASignatureFormat.Rfc3279DerSequence)` in .NET). On Android, verify the
attestation chain on your server up to Google's root and read the key description extension: it
states the security level, the challenge, and the device's verified-boot state.

### Biometric-approved actions

A plain "authenticate" call returns `true`, which a hooking tool can fake. Here the approval is a
**signature** made by a key the OS releases only after a strong fingerprint or face match, which
your server verifies.

```dart
final key = await DeviceSafety.biometric.enroll('payments');   // register key.publicKey

try {
  final signature = await DeviceSafety.biometric.approve(
    'payments',
    utf8.encode('$serverNonce|$paymentJson'),
    title: 'Confirm payment',
    reason: 'Pay 500 to Alice',
  );
  await api.confirmPayment(paymentJson, signature);
} on BiometricException catch (e) {
  switch (e.code) {
    case .enrollmentChanged: // a fingerprint or face was added: re-verify, then enroll again
    case .cancelled:
    case .lockedOut:
    case .notEnrolled:
    case .unavailable:
    case .keyMissing:
    case .failed:
  }
}
```

Adding a fingerprint or face permanently invalidates the key, so someone who adds their own
finger to an unlocked phone can't approve anything. `keyState('payments')` reports `valid`,
`invalidated` or `missing`. Android 10+ (strong biometrics), and iOS with Face ID or Touch ID.

## Attestation

Tokens prove nothing on the device. **Always verify them on your server.**
[`example/server_dotnet`](../example/server_dotnet) is a reference ASP.NET Core verifier.

```dart
// Android: Play Integrity (your app adds com.google.android.play:integrity)
await DeviceSafety.integrity.preparePlayIntegrity(cloudProjectNumber: 123456789012);
final token = await DeviceSafety.integrity.requestPlayIntegrityToken(requestHash: hash);

// iOS: App Attest (needs the appattest-environment entitlement)
final keyId = await DeviceSafety.integrity.generateAppAttestKey();
final attestation = await DeviceSafety.integrity.attestAppAttestKey(
  keyId: keyId, challenge: serverChallenge);
final assertion = await DeviceSafety.integrity.generateAppAttestAssertion(
  keyId: keyId, clientData: requestJson);

// iOS: DeviceCheck
final dcToken = await DeviceSafety.integrity.generateDeviceCheckToken();
```

Failures throw `AttestationException` with an `AttestationErrorCode` (`unsupported`,
`notPrepared`, `providerInvalid`, `playServicesUnavailable`, `network`, `tooManyRequests`,
`invalidKey`, `invalidInput`, `serverUnavailable`, `unknown`). After `providerInvalid`, call
`preparePlayIntegrity` again; after `invalidKey`, generate and attest a new key.

### Binding a token to a request

1. Your server issues a random, single-use challenge for the action (login, payment).
2. The app computes `requestHash = base64url(SHA-256(challenge + canonical request body))`,
   requests the token with it, and sends the token with the request.
3. The server decodes the token and checks the request hash, package name, signing certificate
   and timestamp before applying its verdict policy.

A typical policy requires `MEETS_DEVICE_INTEGRITY` for normal use and `MEETS_STRONG_INTEGRITY`
for high-risk actions. Root-hiding modules can spoof the former but not the latter, which is
backed by hardware key attestation. Also consider rejecting an `appRecognitionVerdict` other
than `PLAY_RECOGNIZED`, and the optional environment verdicts (Play Protect, app access risk,
recent device activity). The example server implements all of these.

Play Integrity needs a network connection, so decide what an offline client may do; the
on-device checks still apply there.

## Other tools

```dart
// IOC domain blocklist: exact hosts and *.suffix wildcards
if (DeviceSafety.ioc.isBlocked(uri.host)) return;
await DeviceSafety.ioc.loadRemoteBlocklist(Uri.parse('https://example.com/ioc.txt'));

// Calls: pause OTP entry or payments while a (possibly scam) call is live
if (await DeviceSafety.calls.isCallActive()) pauseSensitiveFlow();
DeviceSafety.calls.changes.listen((e) => e.started ? pause() : resume());

// Android call screening role
await DeviceSafety.callScreening.requestRole();

// App info and store update check
final info = await DeviceSafety.versionCheck.appInfo();
final status = await DeviceSafety.versionCheck.status(minAppVersion: '2.0.0');
if (status?.urgency == UpdateUrgency.required) forceUpdate(status!.storeLink);
```

The store lookups use public endpoints that Apple and Google don't document, so `status()`
returns `null` when they can't be reached or parsed. A `null` result never proves that no update
exists.

## Secure configuration

`package:device_safety_info/env.dart` reads config by key. In **plain mode** it reads an asset (`config.env`). In **secure mode** the build hook encrypts an env file into the native `dsi` library. `AppEnv` picks the mode on its own, so app code is the same in both.

### Which mode and level?

| Question | Answer |
|---|---|
| Is the value public (URL, flag)? | L1, plain mode is fine. |
| Would a leak cost little, and can the provider restrict the key to your app id / signing cert? | L2, `secret: true`. |
| Would a leak hurt? | L3, `level: L3` plus `remote:` (your server releases the key after Play Integrity / App Attest). |
| Must it never leak? | L4, `level: L4`. It stays on your server; the app calls `AppEnv.call(route, ...)`. |

The build fails if an L3 key has no `remote:` setting, or if an L4 key appears in the app's env file.

### Env file format

`KEY=value`, one per line, with `#` comments. Details:

- `export KEY=value` is accepted.
- `'single'` quotes are literal. `"double"` quotes support `\n \t \r \\ \" \$ \uXXXX` and can span lines.
- `#` starts a comment only after whitespace, so `a#b` is a value.
- `${VAR}`, `$VAR`, `${VAR:-default}` and `${VAR:?message}` are expanded after the whole file is read, so order doesn't matter. Cycles are reported.
- Duplicate keys are errors in strict mode, the default outside release builds.
- Every problem names the file, line and column, and says how to fix it. Errors never contain values.

Layers: `config.env` < `config.<profile>.env` (profile = Flutter flavor) < `overrides` < `mergeWith`. `Env.originOf(key)` says where a value came from.

### Schema

```yaml
# env.schema.yaml
API_URL: uri
TIMEOUT_SECONDS: { type: int, required: false }
THEME: { type: enum, values: [light, dark] }
MAPS_KEY: { secret: true, pattern: 'AIza[0-9A-Za-z_-]+' }
VAULT_PIN: { biometric: true }
PAYMENTS_SECRET: { level: L4 }
```

Types are `string`, `int`, `double`, `bool`, `uri`, `enum` and `json`. In secure mode the schema is checked at build time. In release builds, plain mode refuses to load a `secret: true` key (it would be readable in the app), unless you pass `allowPlainSecretsInRelease: true`.

### Secure mode settings

```yaml
hooks:
  user_defines:
    device_safety_info:
      secure_env:
        file: secrets/app.env            # don't also list it under flutter: assets
        schema: env.schema.yaml
        flavor: clientA                  # optional: only opens when the app runs as this flavor
        environment: prod                # optional: refuses an app that says it runs as another
        require_environment: false       # optional: true = the app must say its environment
        guard: standard                  # none | standard | strict (a minimum)
        bind_app_id: com.example.app     # only this application id can decrypt (or {android, ios})
        bind_signer:                     # only your signing identity can decrypt
          android: <SHA-256 of your release signing cert>
          ios: <your Team ID>
        remote:                          # L3 and refresh (optional)
          seal_file: /tmp/ci/env.seal    # or kek_file:, written by CI, never in git
          refresh_public_key: <hex>
```

**Flavors.** The build can't see which flavor is being built (Flutter doesn't tell build
hooks), so the file is chosen in `pubspec.yaml`. `flavor:` makes a wrong choice impossible to
ship unnoticed: the flavor is sealed into the build, and `SecureEnv.open` / `AppEnv.init` throw
`EnvMisconfiguredException` when the app runs as any other flavor (or without one). Names
match ignoring case, so an Android flavor `sharafexchange` and an iOS scheme `sharafExchange`
are the same flavor. Switch
before each build, locally or in CI:

```sh
dart run device_safety_info:env use clientB   # file: config.clientB.env, flavor: clientB
flutter build apk --flavor clientB
```

`env use` swaps the flavor part of the file name (`--file` to pick another file). The check
runs in Dart at startup; the native `DsiEnv` readers don't repeat it.

**Environments (optional).** `environment: prod` seals the environment too. The app says which
environment it runs as, and a different one is refused, so a prod build can't run with uat
secrets:

```dart
await AppEnv.init(environment: AppConfigs.env.name); // e.g. 'uat' or 'prod'
```

An app that doesn't pass `environment:` is not checked, unless `require_environment: true`.

**No pubspec edits (optional).** Put `{flavor}` and/or `{environment}` in `file:`. `env use`
then only records the choice in `.dart_tool/device_safety_info/` (never committed), and the
build fills the name and locks both:

```yaml
secure_env:
  file: secure/{flavor}.{environment}.env
```

```sh
dart run device_safety_info:env use casmex --environment prod   # secure/casmex.prod.env
flutter build apk --flavor casmex
```

With no choice recorded (a fresh clone, or after `flutter clean`), the build fails and says
which `env use` command to run.

What the build does:

- Every value is encrypted with ChaCha20-Poly1305 under a fresh key for each build.
- Key names are stored only as keyed hashes.
- The key is split into shares inside generated C code, whose layout changes every build.
- The key also depends on a hash of the library's own env code, so patching that code breaks decryption. If the code isn't byte-identical across two compile passes, the build warns and builds without this binding.

At runtime:

- Native code checks for Frida, injected libraries, patched code and debuggers (and root with `strict`) before decrypting. The fast checks repeat every 30 s while the config is open; when one fires, the key is wiped and reads throw `EnvGuardRefusedException`.
- Refusals and integrity failures are also sent on `DeviceSafety.threats` with details `env_guard_refused`, `env_integrity` and `env_refresh_rejected`.

`bind_signer` makes debug builds fail to open, because they are signed with a different key. Set it only in release configuration.

### Secrets in memory

`secret()` returns a `SecretValue`. `toString()` prints `SecretValue(***)`. Read it inside `use((bytes) => ...)`, then call `dispose()`, which zeroes the bytes. A Dart `String` made from it (`unsafeString()`) can't be wiped, so keep such strings short-lived. The analyzer rules in `packages/device_safety_info_lints` flag secrets that are logged, never disposed, or turned into strings.

`biometric: true` keys ask for Face ID or a fingerprint before each read. Native code then allows one decryption within 30 s. This proves the user is present. It does not add a separate encryption key.

Kotlin and Swift can read the same values through the same checks: `DsiEnv.secret(context, "KEY")` on Android and `try DsiEnv.secret("KEY")` on iOS. Manifest and Info.plist placeholders are plain text by design, so pass keys to SDKs in code.

### Server tier (L3, L4, refresh)

`package:device_safety_info/env_server.dart` contains `EnvKeyServer`, a framework-free server you plug into any Dart HTTP server. A runnable sample is in `example/server_dart`. What it does:

- **Key release (L3):** the app sends a one-time X25519 public key and an attestation bound to that exact request. The server verifies it, then seals the build's key part to that public key. Nonces are single-use and expire after 60 s. Clients are rate-limited, and you can revoke a build id or pause the server.
- **Refresh:** `AppEnv.refresh()` fetches newer values signed with Ed25519, encrypted to the session and tied to the request. Native code rejects a bad signature, a replay, an older version and an expired bundle. Refreshed values live only in memory. `AppEnv.changes` fires with the changed keys.
- **Vault (L4):** `AppEnv.call('PAYMENTS', path: '/v1/charges', body: ...)`. The attestation covers the route, method, path, body and nonce. The server allows only listed routes, methods and path prefixes, adds the secret from `{{NAME}}` header templates, and returns only the provider's answer.
- **CI without the KEK:** `dart run device_safety_info:env seal --server <url> --token <ci token> --out $RUNNER_TEMP/env.seal` gets a per-build seal from the server (`sealAuthorizer`), so the key-encryption key never reaches CI. `env rotate` prints a new KEK and the rotation steps; `retireKek(old, after: date)` returns `410 retired` to old builds after that date. `envKekFromCommand([...])` reads the KEK from AWS KMS, Google Cloud KMS, Azure Key Vault or any command.

### Release checks

```sh
dart run device_safety_info:env doctor     # setup problems, KEK in the repo, env file listed as an asset
dart run device_safety_info:env audit <apk|ipa|folder>   # finds any secret value or key name in plain, UTF-16 or base64
dart run device_safety_info:env scan --staged   # staged files: env values and high-entropy strings
dart run device_safety_info:env init --git-hook          # run scan before every commit
```

### What secure mode does not do

Secure mode makes extracting a value expensive. It does not make it impossible.

- On a device the attacker fully controls (kernel access, memory dumps), an L2 value can be read when the app uses it. That is why the levels exist: restrict L2 keys at the provider, and move anything valuable to L3 or L4.
- L3 relies on Play Integrity and App Attest verdicts, verified by your server.
- Only L4 keeps a value off the device entirely.

## Limits of on-device checks

Every on-device check, this package's included, can eventually be bypassed by someone who
controls the device:

- Magisk's DenyList and Shamiko unmount root from the processes they hide it from.
- Magisk can reinstall itself under a random package name.
- A determined attacker can patch this package's code inside your app.

A clean result is not proof of a clean device. Treat the on-device checks as fast, offline
signals, and a server-verified Play Integrity or App Attest verdict as the authority for
anything valuable.

### Setups that look like an attack

Some legitimate setups trigger a check. If one applies to your app, lower that signal with
`signalOverrides` (keys are exact signal ids) or turn the check off:

| Setup | Signal | Why |
|---|---|---|
| An SDK that inline-hooks libc (some APM and crash SDKs built on ShadowHook) | `hooking.text_patched` | it rewrites libc code in memory, like Frida does |
| Another protection SDK that `ptrace`s its own process | `debugger.traced` | the process has a tracer |
| Debug and test builds | `developer_mode.enabled`, `developer_mode.adb_enabled`, `developer_mode.adb_wifi_enabled`, `developer_mode.usb_connected`, `debugger.debuggable_build` | expected while developing; easiest is `policies: {if (!kReleaseMode) CheckType.developerMode: .off}` |

## Android setup

The plugin declares `ACCESS_NETWORK_STATE`, `DETECT_SCREEN_CAPTURE`, `DETECT_SCREEN_RECORDING`
and `USE_BIOMETRIC`, all normal permissions granted at install, and `<queries>` entries for the
root, remote-access, mock-location and cloner apps it looks for. Add these to your app's manifest
only for the features you use:

- **SIM call detection** (`DeviceSafety.calls`): `READ_PHONE_STATE`, a dangerous permission your
  app must also request at runtime. Without it, VoIP and audio-based detection still work.
  ```xml
  <uses-permission android:name="android.permission.READ_PHONE_STATE" />
  ```
- **Screenshot events on Android 10 to 13** (Android 14+ needs nothing). Without the
  permission, `onScreenshot` reports a `permission_denied` error instead of staying silent:
  ```xml
  <uses-permission android:name="android.permission.READ_EXTERNAL_STORAGE" android:maxSdkVersion="32" />
  <uses-permission android:name="android.permission.READ_MEDIA_IMAGES" />
  ```
- **Malware package detection**: declare each package you check (Android 11+ package
  visibility):
  ```xml
  <queries>
    <package android:name="com.example.known.malware" />
  </queries>
  ```
- **Unknown sources check**: `REQUEST_INSTALL_PACKAGES`. Google Play asks you to justify it.
  Without it the check reports nothing on Android 8+.
- **Version check, IOC feeds and pinned requests**: `INTERNET`.
- **Mock location fix** (`location.mock_fix`): only checked when your app already holds
  `ACCESS_FINE_LOCATION` or `ACCESS_COARSE_LOCATION`.
- **Play Integrity**: add `implementation("com.google.android.play:integrity:1.6.0")` to your app.
  The plugin compiles against it but doesn't ship it.

## iOS setup

- **Swift Package Manager** is required.
- **App Attest** needs the `com.apple.developer.devicecheck.appattest-environment` entitlement.
- **Biometric approval** needs `NSFaceIDUsageDescription` in `Info.plist`:
  ```xml
  <key>NSFaceIDUsageDescription</key>
  <string>Face ID confirms payments.</string>
  ```
- **Blocking third-party keyboards** needs the `AppDelegate` override shown in
  [Secure text fields](../README.md#secure-text-fields).
- **Jailbreak URL schemes**: iOS only answers `canOpenURL` for schemes your app declares, so add
  them to `Info.plist` or the URL-scheme test (`root.jailbreak_urlSchemes`) never fires:
  ```xml
  <key>LSApplicationQueriesSchemes</key>
  <array>
    <string>sileo</string>
    <string>zbra</string>
    <string>filza</string>
    <string>undecimus</string>
  </array>
  ```
- IOSSecuritySuite runs its jailbreak checks in one call that includes `canOpenURL`, so the `root`
  check briefly runs on the main thread on iOS. The C jailbreak-file check runs on a background
  isolate.

## Testing your app

`package:device_safety_info/testing.dart` exports the platform interfaces, so your tests can fake
the native side:

```dart
import 'package:device_safety_info/device_safety_info.dart';
import 'package:device_safety_info/testing.dart';
import 'package:flutter_test/flutter_test.dart';

class RootedDevice extends Fake implements RootHostApi {
  @override
  Future<CheckReportMsg> rootCheck() async => CheckReportMsg(
    signals: [SignalMsg(id: 'root.su_executable', level: SignalLevelMsg.high)],
    supported: true,
  );
}

void main() {
  setUp(() => DeviceSafety.forTesting(
    platform: DeviceSafetyPlatform(root: RootedDevice(), ffi: const FakeNativeChecks()),
  ));
  tearDown(DeviceSafety.resetForTesting);

  test('blocks payments on a rooted device', () async {
    expect(await DeviceSafety.root.isDetected(), isTrue);
  });
}
```

## Platform support

| Feature | Android | iOS |
|---|---|---|
| Root / jailbreak, emulator, hooking, debugger | ✅ | ✅ |
| Tampering (re-signed app) | ✅ (needs `expectedSigningCertificates`) | ✅ |
| Screen lock, store install | ✅ | ✅ |
| Developer mode, external storage, unknown sources, Play Protect | ✅ | unsupported |
| Accessibility and notification-listener abuse, malware packages | ✅ | unsupported |
| Remote access, GPS spoofing, app cloning, MITM certificates, keyboard check | ✅ | unsupported |
| Blocking third-party keyboards | — | ✅ (`AppDelegate` line) |
| Device-bound keys | ✅ (StrongBox / TEE, attestation) | ✅ (Secure Enclave) |
| Biometric-approved actions | Android 10+ | ✅ |
| Secure text fields, certificate pinning | ✅ | ✅ |
| VPN / proxy, screen capture | ✅ | ✅ |
| Recording state | Android 15+ | ✅ (same as capture) |
| Screenshot blocking, capture overlay, app-switcher overlay | ✅ | ✅ |
| Hide from recents, tapjacking protection, call screening role | ✅ | unsupported |
| Secure clipboard, call activity, version check, IOC blocklist | ✅ | ✅ |
| Play Integrity | ✅ | — |
| App Attest, DeviceCheck | — | ✅ |

Unsupported checks return `CheckStatus.unsupported`; unsupported actions throw
`UnsupportedPlatformException`.

## Performance

Measured in profile mode on a Galaxy S21 FE (Android 16):

| Scenario | Time |
|---|---|
| Assessment of 6 checks, first call | about 108 ms |
| The same, served from the cache | about 0.01 ms |
| All 15 detection checks, uncached, one round trip (before the five fraud checks were added) | about 45 ms |
| One uncached check | about 5 ms |

Method and full numbers, including the 1.x comparison:
[`example/integration_test/PERF_BASELINE.md`](../example/integration_test/PERF_BASELINE.md).


import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show appFlavor;

import '../../../core/platform/generated/device_safety_api.g.dart' as api;
import '../../../core/result/check_type.dart';
import '../../../core/threats/threat_bus.dart';
import '../../../core/threats/threat_relay.dart';
import '../data/env_biometric.dart';
import '../../../core/utils/platform_guard.dart';
import '../data/secure_env_native.dart';
import '../domain/env_exception.dart';
import '../domain/env_guard.dart';
import '../domain/env_reader.dart';
import '../domain/secret_value.dart';
import '../remote/env_protocol.dart' show envRequestHash;
import '../remote/env_remote_client.dart';

/// Encrypted config, for Android and iOS.
///
/// Set it up in the app's pubspec.yaml; the build encrypts the file into the app's native code,
/// so it never ships as readable text:
///
/// ```yaml
/// hooks:
///   user_defines:
///     device_safety_info:
///       secure_env:
///         file: secrets/app.env          # don't list it under flutter: assets
///         schema: env.schema.yaml        # optional; `secret: true` keys need secret()
/// ```
///
/// ```dart
/// final env = await SecureEnv.open();
/// final url = env.uri('API_URL');                 // non-secret keys read like plain config
/// final key = await env.secret('PAYMENT_KEY');    // secret keys only as a SecretValue
/// ```
///
/// Each value is decrypted only when read. Before opening, and before each secret read, native
/// code checks for hooking and debuggers ([EnvGuard]) and refuses to decrypt when it finds
/// them.
///
/// Anything an app can decrypt, a determined attacker with full control of a device can in
/// principle recover. Use secure mode for client keys that are also restricted on the
/// provider's side; keep high-value secrets on your server.
final class SecureEnv with EnvValueReader implements EnvReader, SecretReader {
  SecureEnv._(
    this._native,
    this._basePublic,
    this._baseSecret, {
    this.remote,
    this.binding,
    Set<String> biometric = const {},
    EnvBiometricPrompt? biometricPrompt,
    int guardMask = 0,
    Duration? guardInterval,
  }) : _public = {..._basePublic},
       _secret = {..._baseSecret},
       _biometric = {...biometric},
       _baseBiometric = {...biometric},
       _prompt = biometricPrompt,
       _guardMask = guardMask {
    if (guardInterval != null && guardMask & _fastGuard != 0) {
      _monitor = Timer.periodic(guardInterval, (_) => _recheck());
    }
  }

  /// `DSI_ENV_FAST_GUARD`: the checks cheap enough to repeat.
  static const int _fastGuard = 0x65;

  /// Whether this app was built with secure env (Android/iOS with `secure_env` configured).
  static bool get isAvailable =>
      PlatformGuard.isSupported &&
      (const SecureEnvFfi().info() & EnvNativeInfo.configured) != 0;

  /// Opens the encrypted config. Runs the [guard] checks off the UI isolate.
  ///
  /// When the build is bound to an application id (`bind_app_id`), the app's own id is read
  /// from the platform, or taken from [appId].
  ///
  /// Builds sealed with a server key (`remote: kek_file:`) need [remote]: the key is then
  /// released by your server after it verifies the device's attestation, so the config can't
  /// be decrypted from the app package alone. [remote] also enables [refresh].
  ///
  /// Throws [EnvFileNotFoundException] when secure env isn't set up,
  /// [EnvGuardRefusedException] when a guard check fires, [EnvIntegrityException] when the
  /// data or the app was modified (or the application id doesn't match), and
  /// [EnvRemoteException] when the server can't be reached or refuses.
  ///
  /// When the build is locked to a flavor (`secure_env: flavor:`), the app must run as that
  /// flavor, ignoring case: [flavor] (default: the Flutter flavor, `appFlavor`). Otherwise it throws
  /// [EnvMisconfiguredException], so one flavor's secrets never run in another flavor's app.
  ///
  /// A build locked to an environment (`secure_env: environment: prod`) refuses an app that
  /// passes another [environment] (e.g. uat), so prod builds can't run with uat secrets. An
  /// app that passes none is not checked, unless the build set `require_environment: true`.
  ///
  /// While open, the fast guard checks are repeated every [guardInterval] (`null` turns this
  /// off); when one fires, the key is wiped and reads throw [EnvGuardRefusedException] until
  /// the app opens the config again. Refusals and integrity failures are also reported on
  /// `DeviceSafety.threats`.
  ///
  /// `biometric: true` secrets ask the user through [biometricPrompt] (default: the platform
  /// prompt) before each read.
  static Future<SecureEnv> open({
    EnvGuard guard = EnvGuard.standard,
    String? appId,
    RemoteKeyConfig? remote,
    Duration? guardInterval = const Duration(seconds: 30),
    EnvBiometricPrompt? biometricPrompt,
    String? flavor,
    String? environment,
    @visibleForTesting SecureEnvNative? native,
  }) async {
    final backend = native ?? const SecureEnvFfi();
    final info = backend.info();
    if (info & EnvNativeInfo.configured == 0) {
      throw const EnvFileNotFoundException(
        'secure env',
        hint:
            'Add hooks: user_defines: device_safety_info: secure_env: file: <your env file> '
            'to the app\'s pubspec.yaml and rebuild (Android or iOS). For tests, use '
            'SecureEnv.forTesting.',
      );
    }
    var binding = '';
    if (info & EnvNativeInfo.bound != 0) {
      binding = appId ?? (await api.AppInfoHostApi().packageInfo()).packageName;
    }
    final bindingBytes = Uint8List.fromList(utf8.encode(binding));
    final mask = guard.mask;
    final ({int code, int fired}) result;
    if (info & EnvNativeInfo.remote != 0) {
      if (remote == null) {
        throw const EnvMisconfiguredException(
          'This build\'s config key is released by your server.',
          hint:
              'Pass remote: RemoteKeyConfig(server: ..., attestor: ...) to SecureEnv.open '
              '(or AppEnv.init).',
        );
      }
      final begin = backend.remoteBegin();
      _check(begin.code, 0);
      final exchange = await remote.exchange(
        'key',
        begin.request!,
        envRequestHash,
      );
      final response = exchange.response;
      if (response == null) {
        throw const EnvRemoteException('The env server sent no key.');
      }
      result = native == null
          ? await Isolate.run(
              () =>
                  const SecureEnvFfi().remoteOpen(mask, bindingBytes, response),
            )
          : backend.remoteOpen(mask, bindingBytes, response);
    } else {
      result = native == null
          ? await Isolate.run(
              () => const SecureEnvFfi().open(mask, bindingBytes),
            )
          : backend.open(mask, bindingBytes);
    }
    _check(result.code, result.fired);

    _checkFlavor(backend, flavor ?? appFlavor);
    _checkEnvironment(backend, environment);
    final (public, secret, biometric) = _manifest(backend, '\u0000keys');
    return SecureEnv._(
      backend,
      public,
      secret,
      remote: remote,
      binding: binding,
      biometric: biometric,
      biometricPrompt: biometricPrompt,
      guardMask: mask,
      guardInterval: native == null ? guardInterval : null,
    );
  }

  /// Refuses a bundle sealed for another flavor. The entry name matches `envFlavorName` in
  /// build/secure_bundle.dart; builds without `flavor:` don't have it.
  static void _checkFlavor(SecureEnvNative backend, String? running) {
    final sealed = backend.get('\u0000flavor');
    if (sealed.code == EnvNativeCode.notFound) return;
    _check(sealed.code, sealed.fired);
    final built = utf8.decode(sealed.value!);
    final current = running ?? '';
    // Ignoring case: Android and iOS can spell one flavor differently (an Android flavor
    // `sharafexchange`, an iOS scheme `sharafExchange`).
    if (built.toLowerCase() == current.toLowerCase()) return;
    backend.close();
    throw EnvMisconfiguredException(
      current.isEmpty
          ? 'This secure config was built for flavor "$built", but the app runs without a '
                'flavor.'
          : 'This secure config was built for flavor "$built", but the app runs as flavor '
                '"$current".',
      hint: current.isEmpty
          ? 'Build with --flavor $built, or run `dart run device_safety_info:env use <flavor>` '
                'for the flavor you build.'
          : 'Run `dart run device_safety_info:env use $current`, then build again with '
                '--flavor $current.',
    );
  }

  /// Refuses a bundle sealed for another environment (`secure_env: environment:`). Entry names
  /// match `envEnvironmentName` / `envEnvironmentRequiredName` in build/secure_bundle.dart.
  static void _checkEnvironment(SecureEnvNative backend, String? running) {
    final sealed = backend.get('\u0000environment');
    if (sealed.code == EnvNativeCode.notFound) return;
    _check(sealed.code, sealed.fired);
    final built = utf8.decode(sealed.value!);
    final current = running ?? '';
    if (current.isEmpty) {
      final required = backend.get('\u0000envreq');
      if (required.code == EnvNativeCode.notFound) {
        if (kDebugMode) {
          debugPrint(
            'device_safety_info: secure config is for environment "$built"; pass '
            'environment: to AppEnv.init / SecureEnv.open to check it.',
          );
        }
        return;
      }
      _check(required.code, required.fired);
      backend.close();
      throw EnvMisconfiguredException(
        'This secure config is for environment "$built", and the app must say which '
        'environment it runs as.',
        hint:
            "Pass environment: (e.g. AppEnv.init(environment: 'prod')) to AppEnv.init or "
            'SecureEnv.open.',
      );
    }
    if (built.toLowerCase() == current.toLowerCase()) return;
    backend.close();
    throw EnvMisconfiguredException(
      'This secure config was built for environment "$built", but the app runs as '
      '"$current".',
      hint:
          'Run `dart run device_safety_info:env use <flavor> --environment $current` (or set '
          'environment: $current), then build again.',
    );
  }

  static (Set<String>, Set<String>, Set<String>) _manifest(
    SecureEnvNative backend,
    String name,
  ) {
    final manifest = backend.get(name);
    _check(manifest.code, manifest.fired);
    final public = <String>{}, secret = <String>{}, biometric = <String>{};
    for (final line in utf8.decode(manifest.value!).split('\n')) {
      if (line.length < 3 || line[1] != ':') continue;
      final key = line.substring(2);
      switch (line[0]) {
        case 'b':
          secret.add(key);
          biometric.add(key);
        case 's':
          secret.add(key);
        default:
          public.add(key);
      }
    }
    return (public, secret, biometric);
  }

  /// Fixed [values], for tests and host-side runs. Keys in [secretKeys] behave like secret
  /// keys.
  factory SecureEnv.forTesting(
    Map<String, String> values, {
    Set<String> secretKeys = const {},
  }) => SecureEnv._(
    _MemoryNative(values),
    values.keys.where((k) => !secretKeys.contains(k)).toSet(),
    values.keys.where(secretKeys.contains).toSet(),
  );

  final SecureEnvNative _native;
  final Set<String> _basePublic;
  final Set<String> _baseSecret;
  final Set<String> _public;
  final Set<String> _secret;
  final Set<String> _biometric;
  final Set<String> _baseBiometric;
  final EnvBiometricPrompt? _prompt;
  final int _guardMask;
  Timer? _monitor;
  List<String>? _lockedBy;
  final Map<String, String> _cache = {};
  bool _closed = false;
  final StreamController<Set<String>> _changes = StreamController.broadcast();

  /// The server config this env was opened with; needed for [refresh].
  final RemoteKeyConfig? remote;

  /// The application id the bundle was opened with ('' when unbound).
  final String? binding;

  /// The version of the applied refresh bundle, as reported by the server.
  int? get refreshVersion => _refreshVersion;
  int? _refreshVersion;

  /// Fires with the changed keys after [refresh] applied new values.
  Stream<Set<String>> get changes => _changes.stream;

  /// Whether this build accepts signed refresh bundles.
  bool get canRefresh => _native.info() & EnvNativeInfo.refresh != 0;

  /// Fetches newer values from your server (`<server>/refresh`). The bundle must be signed with
  /// the key in `remote: refresh_public_key`, must answer this request (no replays), and must
  /// be newer than the applied one; refreshed values then take precedence and live in native
  /// memory only. Returns whether anything changed.
  ///
  /// Throws [EnvIntegrityException] for a bad signature or tampered bundle (nothing changes)
  /// and [EnvRemoteException] when the server can't be reached or refuses.
  Future<bool> refresh() async {
    final config = remote;
    if (config == null) {
      throw const EnvMisconfiguredException(
        'refresh() needs a server.',
        hint: 'Open with SecureEnv.open(remote: RemoteKeyConfig(...)).',
      );
    }
    if (!canRefresh) {
      throw const EnvMisconfiguredException(
        'This build does not accept refresh bundles.',
        hint:
            'Add remote: refresh_public_key: <key> under secure_env in pubspec.yaml and '
            'rebuild.',
      );
    }
    _ensureOpen();
    final begin = _native.remoteBegin();
    _check(begin.code, 0);
    final exchange = await config.exchange(
      'refresh',
      begin.request!,
      envRequestHash,
      extra: {'have': ?_refreshVersion},
    );
    final response = exchange.response;
    if (response == null) return false;
    final code = _native.refreshApply(response);
    if (code == EnvNativeCode.stale) return false;
    _check(code, 0, report: true);
    _refreshVersion = exchange.version ?? _refreshVersion;

    final before = {for (final k in _public) k: _cache[k]};
    final (public, secret, bio) = _manifest(_native, '\u0000rkeys');
    _public
      ..clear()
      ..addAll({..._basePublic, ...public}.difference(secret));
    _secret
      ..clear()
      ..addAll({..._baseSecret, ...secret}.difference(public));
    final refreshed = {...public, ...secret};
    _biometric
      ..clear()
      ..addAll({..._baseBiometric.difference(refreshed), ...bio});
    _cache.clear();
    final changed = {
      ...public,
      ...secret,
      ...before.keys.where((k) => !_public.contains(k)),
    };
    if (changed.isNotEmpty) _changes.add(changed);
    return true;
  }

  @override
  String get sourceLabel => 'secure env';

  /// Non-secret keys.
  @override
  Set<String> get keys => Set.unmodifiable(_public);

  /// Secret keys (readable only with [secret]).
  Set<String> get secretKeys => Set.unmodifiable(_secret);

  /// Secret keys that need the user's biometrics before each read.
  Set<String> get biometricKeys => Set.unmodifiable(_biometric);

  /// The prompt used for [biometricKeys].
  EnvBiometricPrompt get biometric =>
      _prompt ?? (_defaultPrompt ??= EnvBiometricPrompt.platform());
  static EnvBiometricPrompt? _defaultPrompt;

  /// Whether the continuous guard wiped the key; reads throw until [open] is called again.
  bool get isLocked => _lockedBy != null;

  /// Runs the fast guard checks now (also done every `guardInterval`). Returns whether the
  /// env is still usable.
  Future<bool> recheck() async {
    await _recheck();
    return _lockedBy == null;
  }

  Future<void> _recheck() async {
    if (_closed || _lockedBy != null) return;
    final mask = _guardMask & _fastGuard;
    final native = _native;
    final fired = native is SecureEnvFfi
        ? await Isolate.run(() => const SecureEnvFfi().checkSignals(mask))
        : native.checkSignals(mask);
    if (fired != 0) _lock(fired);
  }

  void _lock(int fired) {
    _lockedBy = envGuardSignalNames(fired);
    _cache.clear();
    _monitor?.cancel();
    _native.close();
    _report(EnvNativeCode.guardRefused, fired);
  }

  @override
  bool has(String key) => _public.contains(key) || _secret.contains(key);

  @override
  void requireAll(Iterable<String> keys) {
    final missing = [
      for (final k in keys)
        if (!has(k)) k,
    ];
    if (missing.isNotEmpty) throw missingKeys(missing);
  }

  @override
  String? lookup(String key) {
    if (_secret.contains(key)) {
      throw EnvMisconfiguredException(
        '$key is marked secret, so it can only be read as a SecretValue.',
        hint:
            "Use `await secret('$key')` (or AppEnv.secret), and dispose() it after use.",
      );
    }
    if (!_public.contains(key)) return null;
    return _cache[key] ??= utf8.decode(_read(key));
  }

  /// The secret [key]. For a `biometric: true` key the user is asked first ([title] and
  /// [reason] are shown in the prompt); throws [EnvLockedException] if they don't confirm.
  @override
  Future<SecretValue> secret(
    String key, {
    String title = 'Confirm it\'s you',
    String reason = 'Unlock protected data',
  }) async {
    if (!has(key)) throw missingKeys([key]);
    if (_biometric.contains(key)) {
      _ensureOpen();
      await biometric.confirm(title: title, reason: reason);
      _check(_native.unlock(30), 0);
    }
    return SecretValue.fromBytes(_read(key));
  }

  /// Wipes the key from native memory. Reads then throw until a new [open].
  void close() {
    _closed = true;
    _monitor?.cancel();
    _cache.clear();
    _native.close();
    unawaited(_changes.close());
  }

  void _ensureOpen() {
    if (_lockedBy case final signals?) {
      throw EnvGuardRefusedException(signals);
    }
    if (_closed) {
      throw const EnvMisconfiguredException(
        'This SecureEnv was closed.',
        hint: 'Call SecureEnv.open() (or AppEnv.init()) again.',
      );
    }
  }

  Uint8List _read(String key) {
    _ensureOpen();
    final r = _native.get(key);
    if (r.code == EnvNativeCode.guardRefused) {
      _lockedBy = envGuardSignalNames(r.fired);
      _monitor?.cancel();
      _cache.clear();
    }
    _check(r.code, r.fired, report: true);
    return r.value!;
  }

  /// Reports security-relevant failures on `DeviceSafety.threats` (as hooking, debugger, root
  /// or tampering events with an `env_*` detail).
  static void _report(int code, int fired) {
    final ThreatEvent? event = switch (code) {
      EnvNativeCode.guardRefused => ThreatEvent(
        fired & 4 != 0
            ? CheckType.debugger
            : fired & (8 | 16 | 512 | 1024) != 0 &&
                  fired & (1 | 32 | 64 | 128 | 256) == 0
            ? CheckType.root
            : CheckType.hooking,
        detail: 'env_guard_refused',
      ),
      EnvNativeCode.integrity => ThreatEvent(
        CheckType.tampering,
        detail: 'env_integrity',
      ),
      EnvNativeCode.signature || EnvNativeCode.noSession => ThreatEvent(
        CheckType.tampering,
        detail: 'env_refresh_rejected',
      ),
      _ => null,
    };
    if (event != null) ThreatRelay.emit(event);
  }

  static void _check(int code, int fired, {bool report = true}) {
    if (code >= 0) return;
    if (report) _report(code, fired);
    throw switch (code) {
      EnvNativeCode.guardRefused => EnvGuardRefusedException(
        envGuardSignalNames(fired),
      ),
      EnvNativeCode.integrity => const EnvIntegrityException(
        'Secure config failed its integrity check.',
        hint:
            'The app or its data was modified, or bind_app_id does not match this app\'s id. '
            'Rebuild the app; check bind_app_id in pubspec.yaml.',
      ),
      EnvNativeCode.notOpen => const EnvMisconfiguredException(
        'Secure config is closed (a guard check fired, or it was closed).',
        hint: 'Call SecureEnv.open() again.',
      ),
      EnvNativeCode.notConfigured => const EnvFileNotFoundException(
        'secure env',
      ),
      EnvNativeCode.signature => const EnvIntegrityException(
        'A refresh bundle was not signed by your server\'s key.',
        hint:
            'Check remote: refresh_public_key in pubspec.yaml matches the server\'s signing '
            'key. If they match, the response was tampered with.',
      ),
      EnvNativeCode.stale => const EnvIntegrityException(
        'A refresh bundle is expired or older than the applied one.',
      ),
      EnvNativeCode.remoteRequired => const EnvMisconfiguredException(
        'This build\'s config key is released by your server.',
        hint: 'Pass remote: RemoteKeyConfig(...) to SecureEnv.open.',
      ),
      EnvNativeCode.noSession => const EnvIntegrityException(
        'A server response arrived without a matching request.',
      ),
      EnvNativeCode.locked => const EnvLockedException(
        'This secret needs biometric confirmation.',
        hint: 'Read it with secret(); the prompt is shown automatically.',
      ),
      _ => EnvIntegrityException('Secure config read failed (code $code).'),
    };
  }

  @override
  String toString() =>
      'SecureEnv(${_public.length} keys, ${_secret.length} secret)';
}

/// In-memory backend for [SecureEnv.forTesting].
final class _MemoryNative implements SecureEnvNative {
  _MemoryNative(this.values);
  final Map<String, String> values;

  @override
  int info() => EnvNativeInfo.configured | EnvNativeInfo.open;

  @override
  ({int code, int fired}) open(int guardMask, Uint8List binding) =>
      (code: 0, fired: 0);

  @override
  EnvNativeValue get(String name) {
    final v = values[name];
    if (v == null) {
      return (code: EnvNativeCode.notFound, flags: 0, fired: 0, value: null);
    }
    final bytes = Uint8List.fromList(utf8.encode(v));
    return (code: bytes.length, flags: 0, fired: 0, value: bytes);
  }

  @override
  void close() {}

  @override
  ({int code, Uint8List? request}) remoteBegin() =>
      (code: EnvNativeCode.invalid, request: null);

  @override
  ({int code, int fired}) remoteOpen(
    int guardMask,
    Uint8List binding,
    Uint8List response,
  ) => (code: EnvNativeCode.invalid, fired: 0);

  @override
  int refreshApply(Uint8List response) => EnvNativeCode.invalid;

  @override
  int unlock(int seconds) => 0;

  @override
  int checkSignals(int mask) => 0;
}

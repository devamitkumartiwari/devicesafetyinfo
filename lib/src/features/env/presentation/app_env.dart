import 'dart:async';

import 'package:flutter/services.dart';

import '../domain/env_exception.dart';
import '../domain/env_guard.dart';
import '../domain/env_reader.dart';
import '../domain/secret_value.dart';
import '../remote/env_remote_client.dart';
import 'env.dart';
import 'secure_env.dart';

/// App-wide config in one line.
///
/// ```dart
/// Future<void> main() async {
///   WidgetsFlutterBinding.ensureInitialized();
///   await AppEnv.init();                        // reads config.env
///   runApp(const MyApp());
/// }
///
/// final api = AppEnv.uri('API_URL');
/// final key = await AppEnv.secret('MAPS_KEY');  // SecretValue; call dispose() when done
/// ```
///
/// Behind the facade is an [EnvReader]. Pass [instance] to your own code (Riverpod, Provider,
/// get_it, constructors) when you'd rather not use statics, or install your own reader with
/// [use].
abstract final class AppEnv {
  static EnvReader? _instance;

  /// The active reader. Throws [EnvNotInitializedException] before [init], [use] or
  /// [forTesting].
  static EnvReader get instance =>
      _instance ?? (throw const EnvNotInitializedException());

  /// Whether config has been loaded.
  static bool get isInitialized => _instance != null;

  /// Loads config, choosing the mode for you:
  ///
  /// * **Secure** when the app was built with `secure_env` (Android/iOS): opens [SecureEnv]
  ///   with [guard]. A build locked to a flavor (`secure_env: flavor:`) only opens when the
  ///   app runs as that flavor ([profile], default: the Flutter flavor). A build locked to an
  ///   environment (`secure_env: environment:`) is checked against [environment] (e.g. uat or
  ///   prod). Plain mode ignores [environment].
  /// * **Plain** otherwise: loads [asset] (default `config.env`), the [profile] file (default:
  ///   the Flutter flavor), [overrides] and [mergeWith], as [Env.load] does, checked against
  ///   [schemaAsset] if given.
  ///
  /// The same app code works in both modes. Set [preferSecure] to `false` to always use
  /// plain config. [remote] is needed for builds whose key is released by your server, and
  /// enables [refresh].
  static Future<EnvReader> init({
    String asset = 'config.env',
    String? profile,
    List<String> overrides = const [],
    Map<String, String> mergeWith = const {},
    bool optional = false,
    bool? strict,
    String? schemaAsset,
    bool allowPlainSecretsInRelease = false,
    EnvGuard guard = EnvGuard.standard,
    bool preferSecure = true,
    RemoteKeyConfig? remote,
    AssetBundle? bundle,
    String? environment,
  }) async {
    _remote = remote;
    if (preferSecure && SecureEnv.isAvailable) {
      return _setInstance(
        await SecureEnv.open(
          guard: guard,
          remote: remote,
          flavor: profile,
          environment: environment,
        ),
      );
    }
    return _setInstance(
      await Env.load(
        asset: asset,
        profile: profile,
        overrides: overrides,
        mergeWith: mergeWith,
        optional: optional,
        strict: strict,
        schemaAsset: schemaAsset,
        allowPlainSecretsInRelease: allowPlainSecretsInRelease,
        bundle: bundle,
      ),
    );
  }

  static final StreamController<Set<String>> _changes =
      StreamController.broadcast();
  static StreamSubscription<Set<String>>? _forward;

  static EnvReader _setInstance(EnvReader reader) {
    unawaited(_forward?.cancel());
    _forward = null;
    if (reader is SecureEnv) {
      _forward = reader.changes.listen(_changes.add);
    }
    if (_instance != null && !identical(_instance, reader)) {
      _changes.add({...?_instance?.keys, ...reader.keys});
    }
    return _instance = reader;
  }

  static RemoteKeyConfig? _remote;

  /// Calls [route] through your server with an L4 (server-only) secret that never reaches the
  /// device: the server checks the app's attestation, adds the secret, calls the provider and
  /// returns its answer. Needs `remote:` in [init] (works in plain and secure mode).
  ///
  /// ```dart
  /// final r = await AppEnv.call('payments', path: '/charges', body: {'amount': 500});
  /// if (r.ok) print(r.json);
  /// ```
  static Future<EnvCallResponse> call(
    String route, {
    String method = 'POST',
    String path = '',
    Object? body,
    String? contentType,
  }) {
    final remote =
        _remote ??
        (throw const EnvMisconfiguredException(
          'AppEnv.call needs your server.',
          hint: 'Pass remote: RemoteKeyConfig(...) to AppEnv.init.',
        ));
    return remote.call(
      route,
      method: method,
      path: path,
      body: body,
      contentType: contentType,
    );
  }

  /// Fires with the changed keys when values change: after [refresh] applied new values, or
  /// when [use] / [init] replaced the config. Rebuild what depends on them.
  static Stream<Set<String>> get changes => _changes.stream;

  /// Fetches newer values from your server (secure mode with `remote:`; see
  /// [SecureEnv.refresh]). Returns whether anything changed; `false` in plain mode.
  static Future<bool> refresh() async {
    final reader = instance;
    if (reader is SecureEnv && reader.remote != null) return reader.refresh();
    return false;
  }

  /// Whether the active config is the encrypted [SecureEnv].
  static bool get isSecure => _instance is SecureEnv;

  /// Makes [reader] the active config, e.g. one built with [Env.fromSources].
  static void use(EnvReader reader) => _setInstance(reader);

  /// Makes fixed [values] the active config, for tests.
  static void forTesting(Map<String, String> values) =>
      _setInstance(Env.forTesting(values));

  /// Forgets the active config.
  static void reset() {
    _remote = null;
    unawaited(_forward?.cancel());
    _forward = null;
    _instance = null;
  }

  /// See [EnvReader.string].
  static String string(String key, {String? fallback}) =>
      instance.string(key, fallback: fallback);

  /// See [EnvReader.integer].
  static int integer(String key, {int? fallback}) =>
      instance.integer(key, fallback: fallback);

  /// See [EnvReader.decimal].
  static double decimal(String key, {double? fallback}) =>
      instance.decimal(key, fallback: fallback);

  /// See [EnvReader.boolean].
  static bool boolean(String key, {bool? fallback}) =>
      instance.boolean(key, fallback: fallback);

  /// See [EnvReader.uri].
  static Uri uri(String key, {Uri? fallback}) =>
      instance.uri(key, fallback: fallback);

  /// See [EnvReader.enumOf].
  static T enumOf<T extends Enum>(String key, List<T> values, {T? fallback}) =>
      instance.enumOf(key, values, fallback: fallback);

  /// See [EnvReader.json].
  static Object? json(String key, {Object? fallback}) =>
      instance.json(key, fallback: fallback);

  /// See [EnvReader.maybe].
  static String? maybe(String key) => instance.maybe(key);

  /// See [EnvReader.has].
  static bool has(String key) => instance.has(key);

  /// See [EnvReader.requireAll].
  static void requireAll(Iterable<String> keys) => instance.requireAll(keys);

  /// See [EnvReader.keys].
  static Set<String> get keys => instance.keys;

  /// The secret [key] as a [SecretValue]. With plain config this wraps the plain value, so the
  /// same code works in both modes. Call [SecretValue.dispose] when done.
  ///
  /// For `biometric: true` keys in secure mode the user is asked first, with [title] and
  /// [reason] in the prompt.
  static Future<SecretValue> secret(
    String key, {
    String? title,
    String? reason,
  }) {
    final reader = instance;
    if (reader is SecureEnv) {
      return reader.secret(
        key,
        title: title ?? 'Confirm it\'s you',
        reason: reason ?? 'Unlock protected data',
      );
    }
    if (reader is SecretReader) return (reader as SecretReader).secret(key);
    return Future.value(SecretValue.fromString(reader.string(key)));
  }
}

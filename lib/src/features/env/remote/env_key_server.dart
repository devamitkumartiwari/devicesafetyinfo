// The server side of the secure env protocol, framework-free: plug [EnvKeyServer.handle] into
// any HTTP server (example/server_dart uses dart:io).
import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import '../build/secure_bundle.dart';
import 'env_protocol.dart';
import 'env_server_keys.dart' show envRandomBytes;
import 'env_vault.dart';

/// Checks an attestation token. Implement it with Google's Play Integrity decode API and
/// Apple's App Attest verification (see `example/server_dotnet` for full verifiers).
abstract interface class EnvAttestationVerifier {
  /// Whether [token] is a genuine, untampered install of your app on a trustworthy device,
  /// bound to [requestHash]. [platform] is `android` or `ios`; [keyId] is the App Attest key
  /// id on iOS. Return `false` on any doubt.
  Future<bool> verify({
    required String platform,
    required String token,
    required String requestHash,
    String? keyId,
  });
}

/// What the server answers: an HTTP status and a JSON body.
final class EnvServerResponse {
  /// Creates a response.
  const EnvServerResponse(this.status, this.body);

  /// HTTP status.
  final int status;

  /// JSON body.
  final Map<String, Object?> body;

  /// [body] as JSON text.
  String get json => jsonEncode(body);

  static EnvServerResponse _error(int status, String code) =>
      EnvServerResponse(status, {'error': code});
}

/// Releases the server part of remote-tier builds and signs refresh bundles.
///
/// ```dart
/// final server = EnvKeyServer(
///   crypto: MyCrypto(),                // X25519 from your crypto library
///   attestation: MyVerifier(),         // Play Integrity / App Attest
///   keks: [currentKek, previousKek],   // newest first; old ones until their builds retire
///   signer: mySigner,                  // optional: enables /env/refresh
///   refreshPayload: (request, have) => EnvRefreshPayload(version: 7, values: {...}),
/// );
/// // GET  /env/nonce   -> server.handle('nonce', null, clientId: ip)
/// // POST /env/key     -> server.handle('key', jsonBody, clientId: ip)
/// // POST /env/refresh -> server.handle('refresh', jsonBody, clientId: ip)
/// ```
///
/// Protections: single-use nonces that expire, attestation bound to the exact request,
/// revocation of builds, a kill switch, and a per-client rate limit. Run it behind TLS.
final class EnvKeyServer {
  /// Creates a server.
  EnvKeyServer({
    required this.crypto,
    required this.attestation,
    List<Uint8List> keks = const [],
    this.signer,
    this.refreshPayload,
    this.vault,
    this.sealAuthorizer,
    this.nonceTtl = const Duration(seconds: 60),
    this.maxRequestsPerMinute = 30,
    DateTime Function()? clock,
  }) : keks = List.unmodifiable(keks),
       _clock = clock ?? DateTime.now {
    for (final k in keks) {
      if (k.length != 32) throw ArgumentError('Each KEK must be 32 bytes');
    }
  }

  /// X25519 provider.
  final EnvServerCrypto crypto;

  /// Attestation verifier.
  final EnvAttestationVerifier attestation;

  /// Key-encryption keys, newest first. Keep an old one while builds sealed with it are in
  /// use; remove it to cut them off.
  final List<Uint8List> keks;

  /// Signs refresh bundles; `null` disables refresh.
  final EnvRefreshSigner? signer;

  /// Values for a refresh request. [have] is the version the app says it has (unverified;
  /// the app itself refuses anything not newer). Return `null` when there is nothing newer.
  final FutureOr<EnvRefreshPayload?> Function(EnvKeyRequest request, int? have)?
  refreshPayload;

  /// L4 secrets and the calls the app may make with them (`AppEnv.call`); `null` disables
  /// the `call` action.
  final EnvVault? vault;

  /// Decides whether a CI job may get a build seal (`env seal`): check its [ciToken] (e.g. a
  /// GitHub Actions or GitLab OIDC token) here. `null` disables the `seal` action.
  final FutureOr<bool> Function(String? ciToken)? sealAuthorizer;

  final Map<String, DateTime> _retired = {};

  /// Stops serving builds sealed with [kek] after [after] (they get `retired`), e.g. some
  /// weeks after the app update that uses a new KEK. The KEK stays in [keks] until then.
  void retireKek(Uint8List kek, DateTime after) =>
      _retired[envHex(kek)] = after;

  /// How long a nonce stays valid.
  final Duration nonceTtl;

  /// Requests per client per minute.
  final int maxRequestsPerMinute;

  final DateTime Function() _clock;

  /// Build ids (hex) that are refused. Revoke a leaked or retired build here.
  final Set<String> revokedBuilds = {};

  /// Kill switch: when set, every key release and refresh is refused.
  bool paused = false;

  final Map<String, DateTime> _nonces = {};
  final Map<String, List<DateTime>> _hits = {};
  final Random _random = Random.secure();

  /// A single-use nonce for the next request.
  String issueNonce() {
    _sweep();
    final bytes = List.generate(24, (_) => _random.nextInt(256));
    final nonce = base64Url.encode(bytes).replaceAll('=', '');
    _nonces[nonce] = _clock().add(nonceTtl);
    return nonce;
  }

  void _sweep() {
    final now = _clock();
    _nonces.removeWhere((_, expiry) => !expiry.isAfter(now));
    if (_hits.length > 10000) _hits.clear();
  }

  bool _consumeNonce(String nonce) {
    final expiry = _nonces.remove(nonce);
    return expiry != null && expiry.isAfter(_clock());
  }

  bool _allow(String clientId) {
    final now = _clock();
    final window = now.subtract(const Duration(minutes: 1));
    final hits = _hits.putIfAbsent(clientId, () => [])
      ..removeWhere((t) => t.isBefore(window));
    if (hits.length >= maxRequestsPerMinute) return false;
    hits.add(now);
    return true;
  }

  Future<EnvServerResponse> _seal(Map<String, Object?>? body) async {
    final authorize = sealAuthorizer;
    if (authorize == null || keks.isEmpty) {
      return EnvServerResponse._error(404, 'seal_disabled');
    }
    final token = body?['ciToken'];
    bool ok;
    try {
      ok = await authorize(token is String ? token : null);
    } on Object {
      ok = false;
    }
    if (!ok) return EnvServerResponse._error(403, 'unauthorized');
    final buildId = envRandomBytes(16);
    final part = envRandomBytes(32);
    final seal = EnvServerSeal(
      buildId,
      part,
      envWrapServerPart(keks.first, buildId, part, envRandomBytes(12)),
    );
    return EnvServerResponse(
      200,
      jsonDecode(seal.toJson()) as Map<String, Object?>,
    );
  }

  Future<EnvServerResponse> _call(Map<String, Object?>? body) async {
    final v = vault;
    if (v == null) return EnvServerResponse._error(404, 'vault_disabled');
    if (body == null) return EnvServerResponse._error(400, 'bad_request');
    final route = body['route'];
    final method = body['method'];
    final path = body['path'] ?? '';
    final payload = body['body'] ?? '';
    final contentType = body['contentType'];
    final nonce = body['nonce'];
    final platform = body['platform'];
    final token = body['token'];
    final keyId = body['keyId'];
    if (route is! String ||
        method is! String ||
        path is! String ||
        payload is! String ||
        (contentType != null && contentType is! String) ||
        nonce is! String ||
        platform is! String ||
        token is! String ||
        (keyId != null && keyId is! String)) {
      return EnvServerResponse._error(400, 'bad_request');
    }
    final Uint8List bytes;
    try {
      bytes = base64.decode(base64.normalize(payload));
    } on FormatException {
      return EnvServerResponse._error(400, 'bad_request');
    }
    if (!_consumeNonce(nonce)) {
      return EnvServerResponse._error(401, 'bad_nonce');
    }
    final bool attested;
    try {
      attested = await attestation.verify(
        platform: platform,
        token: token,
        requestHash: envVaultRequestHash(
          route: route,
          method: method,
          path: path,
          body: bytes,
          nonce: nonce,
        ),
        keyId: keyId as String?,
      );
    } on Object {
      return EnvServerResponse._error(403, 'attestation_failed');
    }
    if (!attested) return EnvServerResponse._error(403, 'attestation_failed');
    final (status, json) = await v.perform(
      route: route,
      method: method.toUpperCase(),
      path: path,
      body: bytes,
      contentType: contentType as String?,
    );
    return EnvServerResponse(status, json);
  }

  /// Handles one call. [action] is `nonce`, `key`, `refresh`, `call` or `seal`; [body] is the decoded JSON
  /// body (`request`, `nonce`, `platform`, `token`, optional `keyId`); [clientId] identifies
  /// the caller for rate limiting (e.g. the IP address).
  Future<EnvServerResponse> handle(
    String action,
    Map<String, Object?>? body, {
    required String clientId,
  }) async {
    if (!_allow(clientId)) return EnvServerResponse._error(429, 'rate_limited');
    switch (action) {
      case 'nonce':
        return EnvServerResponse(200, {
          'nonce': issueNonce(),
          'ttl': nonceTtl.inSeconds,
        });
      case 'key':
      case 'refresh':
        break;
      case 'call':
        if (paused) return EnvServerResponse._error(503, 'paused');
        return _call(body);
      case 'seal':
        return _seal(body);
      default:
        return EnvServerResponse._error(404, 'unknown_action');
    }
    if (paused) return EnvServerResponse._error(503, 'paused');
    if (body == null) return EnvServerResponse._error(400, 'bad_request');
    final requestText = body['request'];
    final nonce = body['nonce'];
    final platform = body['platform'];
    final token = body['token'];
    final keyId = body['keyId'];
    if (requestText is! String ||
        nonce is! String ||
        platform is! String ||
        token is! String ||
        (keyId != null && keyId is! String)) {
      return EnvServerResponse._error(400, 'bad_request');
    }
    final Uint8List raw;
    try {
      raw = base64.decode(base64.normalize(requestText));
    } on FormatException {
      return EnvServerResponse._error(400, 'bad_request');
    }
    final request = EnvKeyRequest.tryParse(raw);
    if (request == null) return EnvServerResponse._error(400, 'bad_request');
    // Burn the nonce before anything slow, so it can't be raced.
    if (!_consumeNonce(nonce)) {
      return EnvServerResponse._error(401, 'bad_nonce');
    }
    if (revokedBuilds.contains(request.buildIdHex)) {
      return EnvServerResponse._error(410, 'revoked');
    }
    final bool attested;
    try {
      attested = await attestation.verify(
        platform: platform,
        token: token,
        requestHash: envRequestHash(request.bytes, nonce),
        keyId: keyId as String?,
      );
    } on Object {
      return EnvServerResponse._error(403, 'attestation_failed');
    }
    if (!attested) return EnvServerResponse._error(403, 'attestation_failed');

    // Only builds sealed with one of our keys get anything.
    Uint8List? serverPart;
    if (request.hasWrapped) {
      for (final kek in keks) {
        serverPart = envUnwrapServerPart(kek, request.buildId, request.wrapped);
        if (serverPart == null) continue;
        final retire = _retired[envHex(kek)];
        if (retire != null && !_clock().isBefore(retire)) {
          serverPart.fillRange(0, serverPart.length, 0);
          return EnvServerResponse._error(410, 'retired');
        }
        break;
      }
      if (serverPart == null) {
        return EnvServerResponse._error(403, 'unknown_build');
      }
    } else if (action == 'key') {
      return EnvServerResponse._error(400, 'not_remote_build');
    }

    try {
      if (action == 'key') {
        final response = await envSealKeyResponse(crypto, request, serverPart!);
        return EnvServerResponse(200, {'response': base64.encode(response)});
      }
      final s = signer;
      final source = refreshPayload;
      if (s == null || source == null) {
        return EnvServerResponse._error(404, 'refresh_disabled');
      }
      final have = body['have'];
      final payload = await source(request, have is int ? have : null);
      if (payload == null || (have is int && payload.version <= have)) {
        return const EnvServerResponse(204, {});
      }
      final response = await envSealRefresh(crypto, s, request, payload);
      return EnvServerResponse(200, {
        'response': base64.encode(response),
        'version': payload.version,
      });
    } on FormatException {
      return EnvServerResponse._error(400, 'bad_request');
    } finally {
      serverPart?.fillRange(0, serverPart.length, 0);
    }
  }
}

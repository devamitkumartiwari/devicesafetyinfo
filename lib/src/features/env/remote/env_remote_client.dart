// App side of the secure env server protocol: fetches a nonce, attests the request and posts
// it. The cryptography itself happens in native code (src/dsi_env.c).
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../../app_integrity/presentation/integrity_api.dart';
import '../domain/env_exception.dart';
import 'env_transport.dart';
import 'env_vault.dart' show envVaultRequestHash;

export 'env_transport.dart';

/// Proof from the platform that the request comes from your genuine app.
final class EnvAttestation {
  /// Creates an attestation. [platform] tells your server how to verify [token]:
  /// `android` (Play Integrity), `ios-attestation` / `ios-assertion` (App Attest), or your
  /// own scheme.
  const EnvAttestation({
    required this.platform,
    required this.token,
    this.keyId,
  });

  /// How to verify [token].
  final String platform;

  /// The token.
  final String token;

  /// App Attest key id.
  final String? keyId;
}

/// Produces an [EnvAttestation] bound to a request hash.
abstract interface class EnvAttestor {
  /// Play Integrity (Android). Warms the token provider on first use.
  factory EnvAttestor.playIntegrity(
    IntegrityApi integrity, {
    required int cloudProjectNumber,
  }) = _PlayIntegrityAttestor;

  /// App Attest (iOS). The first request attests a new hardware key (Apple limits how often
  /// that may happen, so persist the id with [loadKeyId]/[saveKeyId]); later ones send
  /// assertions signed by it.
  factory EnvAttestor.appAttest(
    IntegrityApi integrity, {
    Future<String?> Function()? loadKeyId,
    Future<void> Function(String keyId)? saveKeyId,
  }) = _AppAttestAttestor;

  /// Your own attestation, e.g. a signed session token for tests or other platforms.
  factory EnvAttestor.custom(
    Future<EnvAttestation> Function(String requestHash) attest,
  ) = _CustomAttestor;

  /// Attests [requestHash].
  Future<EnvAttestation> attest(String requestHash);
}

final class _PlayIntegrityAttestor implements EnvAttestor {
  _PlayIntegrityAttestor(this._api, {required this.cloudProjectNumber});
  final IntegrityApi _api;
  final int cloudProjectNumber;
  Future<void>? _prepared;

  @override
  Future<EnvAttestation> attest(String requestHash) async {
    await (_prepared ??= _api.preparePlayIntegrity(
      cloudProjectNumber: cloudProjectNumber,
    ));
    final token = await _api.requestPlayIntegrityToken(
      requestHash: requestHash,
    );
    return EnvAttestation(platform: 'android', token: token);
  }
}

final class _AppAttestAttestor implements EnvAttestor {
  _AppAttestAttestor(this._api, {this.loadKeyId, this.saveKeyId});
  final IntegrityApi _api;
  final Future<String?> Function()? loadKeyId;
  final Future<void> Function(String keyId)? saveKeyId;
  String? _keyId;

  @override
  Future<EnvAttestation> attest(String requestHash) async {
    _keyId ??= await loadKeyId?.call();
    final existing = _keyId;
    if (existing != null) {
      final assertion = await _api.generateAppAttestAssertion(
        keyId: existing,
        clientData: requestHash,
      );
      return EnvAttestation(
        platform: 'ios-assertion',
        token: assertion,
        keyId: existing,
      );
    }
    final keyId = await _api.generateAppAttestKey();
    final attestation = await _api.attestAppAttestKey(
      keyId: keyId,
      challenge: requestHash,
    );
    _keyId = keyId;
    await saveKeyId?.call(keyId);
    return EnvAttestation(
      platform: 'ios-attestation',
      token: attestation,
      keyId: keyId,
    );
  }
}

final class _CustomAttestor implements EnvAttestor {
  _CustomAttestor(this._attest);
  final Future<EnvAttestation> Function(String requestHash) _attest;

  @override
  Future<EnvAttestation> attest(String requestHash) => _attest(requestHash);
}

/// Where and how a remote-tier build gets its key, and where refresh bundles come from.
final class RemoteKeyConfig {
  /// Creates a config. [server] is the base URL; the endpoints are `<server>/nonce`,
  /// `<server>/key` and `<server>/refresh`.
  RemoteKeyConfig({
    required this.server,
    required this.attestor,
    EnvTransport? transport,
  }) : transport = transport ?? EnvTransport.http();

  /// Base URL, e.g. `https://api.example.com/env`.
  final Uri server;

  /// Proves the request comes from your app.
  final EnvAttestor attestor;

  /// The HTTP layer.
  final EnvTransport transport;

  Uri _endpoint(String name) {
    final base = server.path.endsWith('/')
        ? server
        : server.replace(path: '${server.path}/');
    return base.resolve(name);
  }

  /// Runs one exchange: nonce, attestation over [request], POST to [action]. Returns the
  /// server's binary response, or `null` for 204 (nothing new).
  Future<({Uint8List? response, int? version})> exchange(
    String action,
    Uint8List request,
    String Function(Uint8List request, String nonce) requestHash, {
    Map<String, Object?> extra = const {},
  }) async {
    final (nonceStatus, nonceBody) = await transport.send(
      _endpoint('nonce'),
      null,
    );
    final nonce = nonceBody['nonce'];
    if (nonceStatus != 200 || nonce is! String) {
      throw _statusError(nonceStatus, nonceBody);
    }
    final attestation = await attestor.attest(requestHash(request, nonce));
    final (status, body) = await transport.send(_endpoint(action), {
      'request': base64.encode(request),
      'nonce': nonce,
      'platform': attestation.platform,
      'token': attestation.token,
      'keyId': ?attestation.keyId,
      ...extra,
    });
    if (status == 204) return (response: null, version: null);
    final encoded = body['response'];
    if (status != 200 || encoded is! String) {
      throw _statusError(status, body);
    }
    try {
      final version = body['version'];
      return (
        response: base64.decode(encoded),
        version: version is int ? version : null,
      );
    } on FormatException {
      throw const EnvRemoteException(
        'The env server sent a malformed response.',
      );
    }
  }
}

/// The result of `AppEnv.call`: what the provider answered, relayed by your server.
final class EnvCallResponse {
  /// Creates a response.
  const EnvCallResponse(this.statusCode, this.body, {this.contentType});

  /// The provider's HTTP status.
  final int statusCode;

  /// The provider's body.
  final Uint8List body;

  /// The provider's content type, if any.
  final String? contentType;

  /// Whether [statusCode] is 2xx.
  bool get ok => statusCode >= 200 && statusCode < 300;

  /// [body] as UTF-8 text.
  String get text => utf8.decode(body, allowMalformed: true);

  /// [body] decoded as JSON.
  Object? get json => jsonDecode(text);
}

/// The L4 call: nonce, attestation over the exact request, POST to `<server>/call`.
extension EnvVaultCall on RemoteKeyConfig {
  /// Asks your server to call [route] (configured there with its secret) with [method],
  /// [path] and [body] (bytes, a string, or a JSON-encodable value).
  Future<EnvCallResponse> call(
    String route, {
    String method = 'POST',
    String path = '',
    Object? body,
    String? contentType,
  }) async {
    final Uint8List bytes;
    String? type = contentType;
    switch (body) {
      case null:
        bytes = Uint8List(0);
      case Uint8List b:
        bytes = b;
      case String t:
        bytes = Uint8List.fromList(utf8.encode(t));
        type ??= 'text/plain; charset=utf-8';
      default:
        bytes = Uint8List.fromList(utf8.encode(jsonEncode(body)));
        type ??= 'application/json';
    }
    final m = method.toUpperCase();
    final (nonceStatus, nonceBody) = await transport.send(
      _endpoint('nonce'),
      null,
    );
    final nonce = nonceBody['nonce'];
    if (nonceStatus != 200 || nonce is! String) {
      throw _statusError(nonceStatus, nonceBody);
    }
    final attestation = await attestor.attest(
      envVaultRequestHash(
        route: route,
        method: m,
        path: path,
        body: bytes,
        nonce: nonce,
      ),
    );
    final (status, res) = await transport.send(_endpoint('call'), {
      'route': route,
      'method': m,
      'path': path,
      'body': base64.encode(bytes),
      'contentType': ?type,
      'nonce': nonce,
      'platform': attestation.platform,
      'token': attestation.token,
      'keyId': ?attestation.keyId,
    });
    final upstream = res['status'];
    final data = res['body'];
    if (status != 200 || upstream is! int || data is! String) {
      throw _statusError(status, res);
    }
    final type2 = res['contentType'];
    return EnvCallResponse(
      upstream,
      base64.decode(data),
      contentType: type2 is String ? type2 : null,
    );
  }
}

EnvRemoteException _statusError(int status, Map<String, Object?> body) {
  final code = body['error'];
  final reason = code is String ? code : 'http_$status';
  return EnvRemoteException(
    'The env server refused the request ($reason).',
    statusCode: status,
    reason: reason,
    hint: switch (reason) {
      'attestation_failed' =>
        'The device or app failed attestation (modified app, rooted/jailbroken device, or '
            'a misconfigured verifier on the server).',
      'revoked' => 'This app build was revoked. Update the app.',
      'unknown_build' => 'The server doesn\'t have the key this build was sealed with (rotated out?).',
      'rate_limited' => 'Too many requests; retry later.',
      'paused' => 'Key release is paused on the server.',
      _ => null,
    },
  );
}

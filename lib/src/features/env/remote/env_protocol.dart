// The secure env server protocol (version 1). Pure Dart; shared by the app-side client, the
// server core (lib/env_server.dart) and tests. Mirrored by src/dsi_env.c.
//
// request       = "DSR1" ‖ build_id(16) ‖ wrapped(60) ‖ client_pk(32)            112 bytes
// request hash  = base64url-nopad(SHA-256(request ‖ utf8(nonce)))   bound into the attestation
// session key   = BLAKE2b-256(key: X25519(server_sk, client_pk),
//                             label ‖ client_pk ‖ server_pk ‖ build_id)
// key response  = server_pk(32) ‖ nonce(12) ‖ ct(32) ‖ mac(16)                     92 bytes
//                 ChaCha20-Poly1305(session("DSR1-KEY"), aad "DSR1-KEY" ‖ build_id, server_part)
// refresh       = server_pk(32) ‖ nonce(12) ‖ sig(64) ‖ mac(16) ‖ ct
//                 ct = ChaCha20-Poly1305(session("DSR1-REFRESH"),
//                                        aad "DSR1-REFRESH" ‖ build_id, payload)
//                 sig = Ed25519("DSR1-REFRESH" ‖ build_id ‖ client_pk ‖ server_pk ‖ nonce ‖
//                               mac ‖ ct)
// payload       = "DSRP" ‖ version u32 ‖ expires u64 (unix seconds, 0 = never) ‖ count u16 ‖
//                 count × (flags u8 ‖ name_len u16 ‖ name ‖ value_len u32 ‖ value)   big-endian
//
// Every client key pair is single-use, so a response answers exactly one request: a captured
// response can't be replayed to another install or later.
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hash;

import '../build/secure_bundle.dart';

/// Size of a request.
const int envRequestSize = 112;

/// Size of a key response.
const int envKeyResponseSize = 92;

/// Header size of a refresh response (before the ciphertext).
const int envRefreshHeaderSize = 124;

final Uint8List _requestMagic = ascii.encode('DSR1');
final Uint8List _keyLabel = ascii.encode('DSR1-KEY');
final Uint8List _refreshLabel = ascii.encode('DSR1-REFRESH');
final Uint8List _payloadMagic = ascii.encode('DSRP');

/// Lowercase hex of [bytes].
String envHex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

/// The value an attestation token must be bound to for [request] and the server's [nonce]:
/// Play Integrity's `requestHash`, or App Attest's client data.
String envRequestHash(Uint8List request, String nonce) => base64Url
    .encode(hash.sha256.convert([...request, ...utf8.encode(nonce)]).bytes)
    .replaceAll('=', '');

/// A parsed request.
final class EnvKeyRequest {
  EnvKeyRequest._(this.bytes, this.buildId, this.wrapped, this.clientPublicKey);

  /// Parses [bytes]; `null` when it isn't a version 1 request.
  static EnvKeyRequest? tryParse(Uint8List bytes) {
    if (bytes.length != envRequestSize) return null;
    for (var i = 0; i < 4; i++) {
      if (bytes[i] != _requestMagic[i]) return null;
    }
    return EnvKeyRequest._(
      Uint8List.fromList(bytes),
      Uint8List.sublistView(bytes, 4, 20),
      Uint8List.sublistView(bytes, 20, 80),
      Uint8List.sublistView(bytes, 80, 112),
    );
  }

  /// The raw request.
  final Uint8List bytes;

  /// The app build's id (16 bytes).
  final Uint8List buildId;

  /// The wrapped server part (all zero for a build without the server key tier).
  final Uint8List wrapped;

  /// The client's single-use X25519 public key.
  final Uint8List clientPublicKey;

  /// [buildId] in hex.
  String get buildIdHex => envHex(buildId);

  /// Whether [wrapped] is present (not all zero).
  bool get hasWrapped => wrapped.any((b) => b != 0);
}

/// X25519 and Ed25519 for the server. Inject an implementation backed by your crypto library
/// (`example/server_dart` uses `package:cryptography`).
abstract interface class EnvServerCrypto {
  /// A fresh X25519 key pair: (private key, public key), 32 bytes each.
  Future<(Uint8List, Uint8List)> x25519KeyPair();

  /// The X25519 shared secret of [privateKey] and [publicKey].
  Future<Uint8List> x25519(Uint8List privateKey, Uint8List publicKey);
}

/// Signs refresh bundles with the server's Ed25519 key (keep it in a KMS/HSM where you can).
abstract interface class EnvRefreshSigner {
  /// The 32-byte public key compiled into the app (`remote: refresh_public_key`).
  Uint8List get publicKey;

  /// A 64-byte Ed25519 signature of [message].
  Future<Uint8List> sign(Uint8List message);
}

/// Values pushed to apps by a refresh.
final class EnvRefreshPayload {
  /// Creates a payload. [version] must grow with every release of new values; apps refuse
  /// anything not newer than what they have. After [expires] apps drop the values again.
  EnvRefreshPayload({
    required this.version,
    required this.values,
    this.secretKeys = const {},
    this.expires,
  }) {
    if (version <= 0 || version > 0xFFFFFFFF) {
      throw ArgumentError.value(version, 'version', 'must be 1..2^32-1');
    }
    if (values.length > 0xFFFF) {
      throw ArgumentError.value(values.length, 'values', 'too many');
    }
    for (final k in values.keys) {
      if (k.isEmpty || k.contains('\u0000') || utf8.encode(k).length > 1024) {
        throw ArgumentError.value(k, 'values', 'invalid key');
      }
    }
  }

  /// Release counter.
  final int version;

  /// Key → value.
  final Map<String, String> values;

  /// Keys only readable as secrets.
  final Set<String> secretKeys;

  /// When apps stop using these values (`null` = never).
  final DateTime? expires;

  /// The wire encoding.
  Uint8List encode() {
    final b = BytesBuilder(copy: false)
      ..add(_payloadMagic)
      ..add(_u32(version))
      ..add(_u64(expires == null ? 0 : expires!.millisecondsSinceEpoch ~/ 1000))
      ..add(_u16(values.length));
    for (final MapEntry(:key, :value) in values.entries) {
      final name = utf8.encode(key);
      final v = utf8.encode(value);
      b
        ..addByte(secretKeys.contains(key) ? envFlagSecret : 0)
        ..add(_u16(name.length))
        ..add(name)
        ..add(_u32(v.length))
        ..add(v);
    }
    return b.toBytes();
  }

  /// Decodes [bytes] (tests and tools).
  static EnvRefreshPayload decode(Uint8List bytes) {
    final d = ByteData.sublistView(bytes);
    for (var i = 0; i < 4; i++) {
      if (bytes[i] != _payloadMagic[i]) throw const FormatException('magic');
    }
    final version = d.getUint32(4);
    final expires = d.getUint64(8);
    final count = d.getUint16(16);
    var off = 18;
    final values = <String, String>{};
    final secret = <String>{};
    for (var i = 0; i < count; i++) {
      final flags = bytes[off];
      final nameLen = d.getUint16(off + 1);
      final name = utf8.decode(bytes.sublist(off + 3, off + 3 + nameLen));
      off += 3 + nameLen;
      final valueLen = d.getUint32(off);
      values[name] = utf8.decode(bytes.sublist(off + 4, off + 4 + valueLen));
      off += 4 + valueLen;
      if (flags & envFlagSecret != 0) secret.add(name);
    }
    if (off != bytes.length) throw const FormatException('trailing bytes');
    return EnvRefreshPayload(
      version: version,
      values: values,
      secretKeys: secret,
      expires: expires == 0
          ? null
          : DateTime.fromMillisecondsSinceEpoch(expires * 1000, isUtc: true),
    );
  }
}

Uint8List _u16(int v) => Uint8List(2)..buffer.asByteData().setUint16(0, v);
Uint8List _u32(int v) => Uint8List(4)..buffer.asByteData().setUint32(0, v);
Uint8List _u64(int v) => Uint8List(8)..buffer.asByteData().setUint64(0, v);

final Random _random = Random.secure();
Uint8List _bytes(int n) =>
    Uint8List.fromList(List.generate(n, (_) => _random.nextInt(256)));

Future<(Uint8List serverPublicKey, Uint8List key)> _session(
  EnvServerCrypto crypto,
  EnvKeyRequest request,
  Uint8List label,
) async {
  final (sk, pk) = await crypto.x25519KeyPair();
  final shared = await crypto.x25519(sk, request.clientPublicKey);
  sk.fillRange(0, sk.length, 0);
  if (shared.every((b) => b == 0)) {
    throw const FormatException('low-order client key');
  }
  final key = blake2bKeyed(shared, [
    label,
    request.clientPublicKey,
    pk,
    request.buildId,
  ], 32);
  shared.fillRange(0, shared.length, 0);
  return (pk, key);
}

/// Seals [serverPart] for [request] (server side).
Future<Uint8List> envSealKeyResponse(
  EnvServerCrypto crypto,
  EnvKeyRequest request,
  Uint8List serverPart,
) async {
  final (pk, key) = await _session(crypto, request, _keyLabel);
  final nonce = _bytes(12);
  final sealed = aeadSeal(
    key,
    nonce,
    Uint8List.fromList([..._keyLabel, ...request.buildId]),
    serverPart,
  );
  key.fillRange(0, key.length, 0);
  return Uint8List.fromList([...pk, ...nonce, ...sealed]);
}

/// Seals and signs [payload] for [request] (server side).
Future<Uint8List> envSealRefresh(
  EnvServerCrypto crypto,
  EnvRefreshSigner signer,
  EnvKeyRequest request,
  EnvRefreshPayload payload,
) async {
  final (pk, key) = await _session(crypto, request, _refreshLabel);
  final nonce = _bytes(12);
  final sealed = aeadSeal(
    key,
    nonce,
    Uint8List.fromList([..._refreshLabel, ...request.buildId]),
    payload.encode(),
  );
  key.fillRange(0, key.length, 0);
  final ct = Uint8List.sublistView(sealed, 0, sealed.length - 16);
  final mac = Uint8List.sublistView(sealed, sealed.length - 16);
  final signature = await signer.sign(
    envRefreshSignedMessage(request, pk, nonce, mac, ct),
  );
  if (signature.length != 64) {
    throw StateError('Ed25519 signatures are 64 bytes');
  }
  return Uint8List.fromList([...pk, ...nonce, ...signature, ...mac, ...ct]);
}

/// What a refresh signature covers.
Uint8List envRefreshSignedMessage(
  EnvKeyRequest request,
  Uint8List serverPublicKey,
  Uint8List nonce,
  Uint8List mac,
  Uint8List cipherText,
) => Uint8List.fromList([
  ..._refreshLabel,
  ...request.buildId,
  ...request.clientPublicKey,
  ...serverPublicKey,
  ...nonce,
  ...mac,
  ...cipherText,
]);

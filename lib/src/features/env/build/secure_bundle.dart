// Builds the encrypted env bundle that is compiled into the native `dsi` library.
//
// Pure Dart (no Flutter): runs inside hook/build.dart and in host tests.
//
// Format v1 (mirrored by src/dsi_env.c):
//   master  = chain(shares)                      reconstructed in C; never stored whole
//   key     = BLAKE2b-256(key: master, "dsi.env.v1" ‖ build_id ‖ binding [‖ server_part])
//   wrapped = nonce ‖ ChaCha20-Poly1305(KEK, nonce, "DSIENV-WRAP" ‖ build_id, server_part)
//             (remote tier only: the 32-byte server part is released by the app's server)
//   tag     = BLAKE2b-128(key: key, "name" ‖ 0x00 ‖ utf8(name))
//   aad     = "DSIENV" ‖ format ‖ build_id ‖ tag ‖ flags
//   entry   = ChaCha20-Poly1305 (RFC 8439, 96-bit random nonce) of utf8(value)
// Key names never appear: only their tags. The manifest entry (name "\0keys") lists every
// key with its flags, so the runtime can enumerate keys and check that the key is right.
// Optional "\0flavor" / "\0environment" entries name the flavor and environment the bundle was
// built for; "\0envreq" makes the app's environment mandatory.
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

/// Bundle format version.
const int envBundleFormat = 1;

/// Entry flag: the value is secret (only readable as a `SecretValue`).
const int envFlagSecret = 1;

/// Entry flag: the manifest.
const int envFlagManifest = 2;

/// Entry flag: a decoy with random content (never matches a real name).
const int envFlagDecoy = 4;

/// Entry flag: reading needs a biometric unlock (implies secret).
const int envFlagBiometric = 8;

/// The manifest's name; can't clash with a real key (keys never contain NUL).
const String envManifestName = '\u0000keys';

/// The entry holding the Flutter flavor the bundle was built for (`secure_env: flavor:`).
/// Only present when a flavor was set; the app refuses to open the bundle under another one.
const String envFlavorName = '\u0000flavor';

/// The entry holding the environment the bundle was built for (`secure_env: environment:`).
const String envEnvironmentName = '\u0000environment';

/// Present (value "1") when the app must say which environment it runs as
/// (`secure_env: require_environment: true`).
const String envEnvironmentRequiredName = '\u0000envreq';

final Uint8List _domain = ascii.encode('dsi.env.v1');
final Uint8List _namePrefix = Uint8List.fromList([...ascii.encode('name'), 0]);
final Uint8List _aadPrefix = ascii.encode('DSIENV');
final Uint8List _wrapLabel = ascii.encode('DSIENV-WRAP');

/// Size of the wrapped server part: nonce (12) ‖ ciphertext (32) ‖ tag (16).
const int envWrappedSize = 60;

/// Plain BLAKE2b, as `crypto_blake2b` in Monocypher.
Uint8List blake2bUnkeyed(Uint8List data, int size) {
  final digest = Blake2bDigest(digestSize: size);
  digest.update(data, 0, data.length);
  final out = Uint8List(size);
  digest.doFinal(out, 0);
  return out;
}

/// A [Random] that records what it returns, so a second build pass can replay exactly the same
/// choices (shares, nonces, names, order) and get the same layout. Backed by [Random.secure].
final class RecordingRandom implements Random {
  /// Records numbers from [source] (default [Random.secure]).
  RecordingRandom([Random? source]) : _source = source ?? Random.secure();

  final Random _source;
  final List<int> _ints = [];

  /// A random that returns the recorded numbers again, in order.
  Random replay() => _ReplayRandom(List.unmodifiable(_ints));

  @override
  int nextInt(int max) {
    final v = _source.nextInt(max);
    _ints.add(v);
    return v;
  }

  @override
  bool nextBool() => nextInt(2) == 1;

  @override
  double nextDouble() => throw UnsupportedError('not used');
}

final class _ReplayRandom implements Random {
  _ReplayRandom(this._ints);
  final List<int> _ints;
  var _i = 0;

  @override
  int nextInt(int max) {
    if (_i >= _ints.length) throw StateError('replay ran past the recording');
    final v = _ints[_i++];
    if (v >= max) throw StateError('replay diverged');
    return v;
  }

  @override
  bool nextBool() => nextInt(2) == 1;

  @override
  double nextDouble() => throw UnsupportedError('not used');
}

/// Keyed BLAKE2b, as `crypto_blake2b_keyed` in Monocypher.
Uint8List blake2bKeyed(Uint8List key, List<Uint8List> parts, int size) {
  final digest = Blake2bDigest(digestSize: size, key: key);
  for (final p in parts) {
    digest.update(p, 0, p.length);
  }
  final out = Uint8List(size);
  digest.doFinal(out, 0);
  return out;
}

/// ChaCha20-Poly1305 (RFC 8439). Returns ciphertext ‖ 16-byte tag.
Uint8List aeadSeal(
  Uint8List key,
  Uint8List nonce,
  Uint8List aad,
  Uint8List plain,
) {
  final cipher = ChaCha20Poly1305(ChaCha7539Engine(), Poly1305())
    ..init(true, AEADParameters(KeyParameter(key), 128, nonce, aad));
  final out = Uint8List(cipher.getOutputSize(plain.length));
  final n = cipher.processBytes(plain, 0, plain.length, out, 0);
  final total = n + cipher.doFinal(out, n);
  return out.sublist(0, total);
}

/// Opens [sealed] (ciphertext ‖ tag), or returns `null` when authentication fails.
Uint8List? aeadOpen(
  Uint8List key,
  Uint8List nonce,
  Uint8List aad,
  Uint8List sealed,
) {
  final cipher = ChaCha20Poly1305(ChaCha7539Engine(), Poly1305())
    ..init(false, AEADParameters(KeyParameter(key), 128, nonce, aad));
  final out = Uint8List(cipher.getOutputSize(sealed.length));
  try {
    final n = cipher.processBytes(sealed, 0, sealed.length, out, 0);
    final total = n + cipher.doFinal(out, n);
    return out.sublist(0, total);
  } on InvalidCipherTextException {
    return null;
  } on ArgumentError {
    return null;
  }
}

/// The data key for [master], [buildId], [binding] (e.g. the application id), for
/// signer-bound builds the app's [signer] (certificate SHA-256 or team id, read natively), in
/// the remote tier the [serverPart] released by the server, and for code-bound builds the
/// [codeHash] of the native code section.
Uint8List envDeriveKey(
  Uint8List master,
  Uint8List buildId,
  Uint8List binding, {
  Uint8List? signer,
  Uint8List? serverPart,
  Uint8List? codeHash,
}) => blake2bKeyed(master, [
  _domain,
  buildId,
  binding,
  if (signer != null) Uint8List.fromList([signer.length, ...signer]),
  ?serverPart,
  ?codeHash,
], 32);

/// The additional data of the wrapped server part.
Uint8List envWrapAad(Uint8List buildId) =>
    Uint8List.fromList([..._wrapLabel, ...buildId]);

/// Wraps [serverPart] with the server's key-encryption key [kek] (32 bytes).
Uint8List envWrapServerPart(
  Uint8List kek,
  Uint8List buildId,
  Uint8List serverPart,
  Uint8List nonce,
) => Uint8List.fromList([
  ...nonce,
  ...aeadSeal(kek, nonce, envWrapAad(buildId), serverPart),
]);

/// Unwraps a server part (server side), or `null` when [wrapped] isn't from [kek].
Uint8List? envUnwrapServerPart(
  Uint8List kek,
  Uint8List buildId,
  Uint8List wrapped,
) {
  if (wrapped.length != envWrappedSize || kek.length != 32) return null;
  return aeadOpen(
    kek,
    Uint8List.sublistView(wrapped, 0, 12),
    envWrapAad(buildId),
    Uint8List.sublistView(wrapped, 12),
  );
}

/// The tag that stands in for [name].
Uint8List envNameTag(Uint8List key, String name) =>
    blake2bKeyed(key, [_namePrefix, utf8.encode(name)], 16);

/// The additional authenticated data of an entry.
Uint8List envEntryAad(Uint8List buildId, Uint8List tag, int flags) =>
    Uint8List.fromList([
      ..._aadPrefix,
      envBundleFormat,
      ...buildId,
      ...tag,
      flags,
    ]);

/// A server part issued by your server for one build (`env seal`), so CI never holds the
/// key-encryption key.
final class EnvServerSeal {
  /// Creates a seal.
  EnvServerSeal(this.buildId, this.serverPart, this.wrapped) {
    if (buildId.length != 16 ||
        serverPart.length != 32 ||
        wrapped.length != envWrappedSize) {
      throw ArgumentError(
        'A seal is a 16-byte build id, 32-byte part and 60-byte wrap.',
      );
    }
  }

  /// Reads the JSON written by `env seal`; `null` when malformed.
  static EnvServerSeal? tryParse(String text) {
    try {
      final j = jsonDecode(text);
      if (j is! Map) return null;
      Uint8List? hex(Object? v) {
        if (v is! String ||
            v.length.isOdd ||
            !RegExp(r'^[0-9a-f]*$').hasMatch(v)) {
          return null;
        }
        return Uint8List.fromList([
          for (var i = 0; i < v.length; i += 2)
            int.parse(v.substring(i, i + 2), radix: 16),
        ]);
      }

      final b = hex(j['buildId']),
          p = hex(j['serverPart']),
          w = hex(j['wrapped']);
      if (b == null || p == null || w == null) return null;
      return EnvServerSeal(b, p, w);
    } on FormatException {
      return null;
    } on ArgumentError {
      return null;
    }
  }

  /// The build id the part was wrapped for.
  final Uint8List buildId;

  /// The part mixed into the key.
  final Uint8List serverPart;

  /// The part wrapped with the server's KEK.
  final Uint8List wrapped;

  /// The JSON form.
  String toJson() {
    String hex(List<int> b) =>
        b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
    return jsonEncode({
      'buildId': hex(buildId),
      'serverPart': hex(serverPart),
      'wrapped': hex(wrapped),
    });
  }
}

/// One encrypted entry.
final class SealedEntry {
  /// Creates an entry.
  const SealedEntry(
    this.tag,
    this.nonce,
    this.mac,
    this.flags,
    this.cipherText,
  );

  /// Name tag (16 bytes).
  final Uint8List tag;

  /// Nonce (12 bytes).
  final Uint8List nonce;

  /// Poly1305 tag (16 bytes).
  final Uint8List mac;

  /// `envFlag*` bits.
  final int flags;

  /// Ciphertext, as long as the value.
  final Uint8List cipherText;
}

/// How the master key is rebuilt from shares in C: `v = op(v, share)` per byte.
enum ShareOp {
  /// `v ^= s`
  xor,

  /// `v += s`
  add,

  /// `v -= s`
  sub,

  /// `v = rotl(v, r) ^ s`
  rotXor,
}

/// One step of the master-key chain.
final class ShareStep {
  /// Creates a step.
  const ShareStep(this.op, this.share, this.rotation);

  /// The operation.
  final ShareOp op;

  /// The share (32 bytes).
  final Uint8List share;

  /// Rotation for [ShareOp.rotXor] (1–7).
  final int rotation;
}

/// Everything needed to emit the C file. Kept separate from code generation so tests can
/// check the cryptography in Dart.
final class SecureBundle {
  /// Creates a bundle.
  const SecureBundle({
    required this.buildId,
    required this.initial,
    required this.steps,
    required this.decoyShares,
    required this.entries,
    required this.guardMask,
    required this.bound,
    this.wrapped,
    this.serverPart,
    this.refreshPublicKey,
    this.codeHash,
    this.signer,
  });

  /// Random per-build id (16 bytes).
  final Uint8List buildId;

  /// The chain's starting share.
  final Uint8List initial;

  /// The chain steps.
  final List<ShareStep> steps;

  /// Unused random arrays emitted alongside the shares.
  final List<Uint8List> decoyShares;

  /// Entries in emission order (shuffled, decoys included).
  final List<SealedEntry> entries;

  /// Minimum guard mask (`DSI_*` bits) enforced by the native code.
  final int guardMask;

  /// Whether opening requires the binding (application id).
  final bool bound;

  /// Remote tier: the server part wrapped with the server's KEK ([envWrappedSize] bytes).
  final Uint8List? wrapped;

  /// Remote tier: the server part itself. Never emitted; kept for tests and tooling.
  final Uint8List? serverPart;

  /// The Ed25519 public key that refresh bundles must be signed with (32 bytes).
  final Uint8List? refreshPublicKey;

  /// Whether the key is released by a server.
  bool get remote => wrapped != null;

  /// Hash of the native code section the key is bound to (`null` = not code-bound).
  final Uint8List? codeHash;

  /// The app signer the key is bound to (`null` = not signer-bound).
  final Uint8List? signer;

  /// The master key, by running the chain (what the C code computes).
  Uint8List master() {
    final v = Uint8List.fromList(initial);
    for (final step in steps) {
      for (var i = 0; i < 32; i++) {
        final s = step.share[i];
        v[i] = switch (step.op) {
          ShareOp.xor => v[i] ^ s,
          ShareOp.add => (v[i] + s) & 0xFF,
          ShareOp.sub => (v[i] - s) & 0xFF,
          ShareOp.rotXor =>
            (((v[i] << step.rotation) | (v[i] >> (8 - step.rotation))) & 0xFF) ^
                s,
        };
      }
    }
    return v;
  }

  /// Decrypts [name] the way the native code does. For tests and tooling.
  String? read(String name, {String binding = '', Uint8List? serverPart}) {
    final key = envDeriveKey(
      master(),
      buildId,
      utf8.encode(binding),
      signer: signer,
      serverPart: serverPart ?? this.serverPart,
      codeHash: codeHash,
    );
    final tag = envNameTag(key, name);
    for (final e in entries) {
      if (_equal(e.tag, tag)) {
        final plain = aeadOpen(
          key,
          e.nonce,
          envEntryAad(buildId, e.tag, e.flags),
          Uint8List.fromList([...e.cipherText, ...e.mac]),
        );
        return plain == null ? null : utf8.decode(plain);
      }
    }
    return null;
  }

  static bool _equal(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    var d = 0;
    for (var i = 0; i < a.length; i++) {
      d |= a[i] ^ b[i];
    }
    return d == 0;
  }
}

/// Encrypts env values into a [SecureBundle] and emits it as C.
final class SecureBundleBuilder {
  /// Creates a builder. [random] defaults to [Random.secure]; pass a seeded one only in tests.
  SecureBundleBuilder({Random? random}) : _random = random ?? Random.secure();

  final Random _random;

  Uint8List _bytes(int n) =>
      Uint8List.fromList(List.generate(n, (_) => _random.nextInt(256)));

  /// Seals [values]. Keys in [secretKeys] get [envFlagSecret]. [binding] (e.g. the application
  /// id) must be supplied again at runtime to decrypt; empty means unbound.
  ///
  /// With [serverKek] (32 bytes) the bundle can only be opened with a server part that the
  /// app's server releases (remote tier). [refreshPublicKey] (Ed25519, 32 bytes) enables
  /// signed refresh bundles. A non-empty [flavor] is sealed too: the app checks it against the
  /// flavor it runs as; likewise [environment] ([requireEnvironment]: the app must name it).
  SecureBundle seal(
    Map<String, String> values, {
    Set<String> secretKeys = const {},
    Set<String> biometricKeys = const {},
    String binding = '',
    int guardMask = 0,
    Uint8List? serverKek,
    EnvServerSeal? serverSeal,
    Uint8List? refreshPublicKey,
    Uint8List? codeHash,
    Uint8List? signer,
    String flavor = '',
    String environment = '',
    bool requireEnvironment = false,
  }) {
    if (signer != null && (signer.isEmpty || signer.length > 64)) {
      throw ArgumentError.value(
        '${signer.length} bytes',
        'signer',
        'must be 1-64 bytes',
      );
    }
    if (codeHash != null && codeHash.length != 32) {
      throw ArgumentError.value(
        '${codeHash.length} bytes',
        'codeHash',
        'must be 32 bytes',
      );
    }
    if (serverKek != null && serverKek.length != 32) {
      throw ArgumentError.value(
        '${serverKek.length} bytes',
        'serverKek',
        'must be 32 bytes',
      );
    }
    if (refreshPublicKey != null && refreshPublicKey.length != 32) {
      throw ArgumentError.value(
        '${refreshPublicKey.length} bytes',
        'refreshPublicKey',
        'must be 32 bytes',
      );
    }
    if (serverKek != null && serverSeal != null) {
      throw ArgumentError('Pass serverKek or serverSeal, not both.');
    }
    final buildId = serverSeal?.buildId ?? _bytes(16);
    final initial = _bytes(32);
    final steps = [
      for (var i = 0; i < 3 + _random.nextInt(4); i++)
        ShareStep(
          ShareOp.values[_random.nextInt(ShareOp.values.length)],
          _bytes(32),
          1 + _random.nextInt(7),
        ),
    ];
    final decoys = [
      for (var i = 0; i < 1 + _random.nextInt(3); i++) _bytes(32),
    ];
    final partial = SecureBundle(
      buildId: buildId,
      initial: initial,
      steps: steps,
      decoyShares: decoys,
      entries: const [],
      guardMask: guardMask,
      bound: binding.isNotEmpty,
    );
    final serverPart =
        serverSeal?.serverPart ?? (serverKek == null ? null : _bytes(32));
    final wrapped =
        serverSeal?.wrapped ??
        (serverKek == null
            ? null
            : envWrapServerPart(serverKek, buildId, serverPart!, _bytes(12)));
    final key = envDeriveKey(
      partial.master(),
      buildId,
      utf8.encode(binding),
      signer: signer,
      serverPart: serverPart,
      codeHash: codeHash,
    );

    SealedEntry sealOne(String name, String value, int flags) {
      final tag = envNameTag(key, name);
      final nonce = _bytes(12);
      final sealed = aeadSeal(
        key,
        nonce,
        envEntryAad(buildId, tag, flags),
        Uint8List.fromList(utf8.encode(value)),
      );
      return SealedEntry(
        tag,
        nonce,
        sealed.sublist(sealed.length - 16),
        flags,
        sealed.sublist(0, sealed.length - 16),
      );
    }

    int flagsOf(String k) => biometricKeys.contains(k)
        ? envFlagSecret | envFlagBiometric
        : secretKeys.contains(k)
        ? envFlagSecret
        : 0;
    final manifest = [
      for (final k in values.keys)
        '${biometricKeys.contains(k)
            ? 'b'
            : secretKeys.contains(k)
            ? 's'
            : 'p'}:$k',
    ].join('\n');
    final entries = <SealedEntry>[
      sealOne(envManifestName, manifest, envFlagManifest),
      if (flavor.isNotEmpty) sealOne(envFlavorName, flavor, envFlagManifest),
      if (environment.isNotEmpty)
        sealOne(envEnvironmentName, environment, envFlagManifest),
      if (environment.isNotEmpty && requireEnvironment)
        sealOne(envEnvironmentRequiredName, '1', envFlagManifest),
      for (final MapEntry(:key, :value) in values.entries)
        sealOne(key, value, flagsOf(key)),
      // Decoys look like entries but have random tags and content.
      for (var i = 0; i < 1 + _random.nextInt(3); i++)
        SealedEntry(
          _bytes(16),
          _bytes(12),
          _bytes(16),
          _random.nextInt(2),
          _bytes(8 + _random.nextInt(40)),
        ),
    ]..shuffle(_random);

    return SecureBundle(
      buildId: buildId,
      initial: initial,
      steps: steps,
      decoyShares: decoys,
      entries: entries,
      guardMask: guardMask,
      bound: binding.isNotEmpty,
      wrapped: wrapped,
      serverPart: serverPart,
      refreshPublicKey: refreshPublicKey,
      codeHash: codeHash,
      signer: signer,
    );
  }

  /// Emits [bundle] as C for `src/dsi_env.c`. Names of the share arrays and their order are
  /// random per build.
  String emitC(SecureBundle bundle) {
    final names = <String>{};
    String name() {
      while (true) {
        final n = 'k${_random.nextInt(1 << 30).toRadixString(36)}';
        if (names.add(n)) return n;
      }
    }

    String bytes(List<int> b) => b.isEmpty
        ? '0'
        : b.map((x) => '0x${x.toRadixString(16).padLeft(2, '0')}').join(',');

    final shareNames = [for (var i = 0; i <= bundle.steps.length; i++) name()];
    final arrays = <String>[
      'static volatile const uint8_t ${shareNames[0]}[32] = {${bytes(bundle.initial)}};',
      for (var i = 0; i < bundle.steps.length; i++)
        'static volatile const uint8_t ${shareNames[i + 1]}[32] = {${bytes(bundle.steps[i].share)}};',
      for (final d in bundle.decoyShares)
        'DSI_ENV_UNUSED static volatile const uint8_t ${name()}[32] = {${bytes(d)}};',
    ]..shuffle(_random);

    final chain = StringBuffer();
    for (var i = 0; i < bundle.steps.length; i++) {
      final s = '${shareNames[i + 1]}[i]';
      final step = bundle.steps[i];
      chain.writeln(switch (step.op) {
        ShareOp.xor => '    v = (uint8_t)(v ^ $s);',
        ShareOp.add => '    v = (uint8_t)(v + $s);',
        ShareOp.sub => '    v = (uint8_t)(v - $s);',
        ShareOp.rotXor =>
          '    v = (uint8_t)((uint8_t)((v << ${step.rotation}) | (v >> ${8 - step.rotation})) ^ $s);',
      });
    }

    final cipherArrays = StringBuffer();
    final rows = StringBuffer();
    for (final e in bundle.entries) {
      final ct = name();
      cipherArrays.writeln(
        'static const uint8_t $ct[${e.cipherText.isEmpty ? 1 : e.cipherText.length}] = {${bytes(e.cipherText)}};',
      );
      rows.writeln(
        '  {{${bytes(e.tag)}}, {${bytes(e.nonce)}}, {${bytes(e.mac)}}, ${e.flags}u, '
        '${e.cipherText.length}u, $ct},',
      );
    }

    return '''
// GENERATED by device_safety_info's build hook for this build only. Do not edit or commit.
#include "dsi_env_bundle.h"

${arrays.join('\n')}

// The master-key code is part of the hashed code section.
#include "dsi_env_section.h"

void dsi_env_g_master(uint8_t out[32]) {
  for (int i = 0; i < 32; i++) {
    uint8_t v = ${shareNames[0]}[i];
$chain    out[i] = v;
  }
}

$cipherArrays
const dsi_env_entry dsi_env_g_entries[] = {
$rows};
const uint32_t dsi_env_g_count = ${bundle.entries.length}u;
const uint8_t dsi_env_g_build_id[16] = {${bytes(bundle.buildId)}};
const uint32_t dsi_env_g_guard_mask = ${bundle.guardMask}u;
const uint32_t dsi_env_g_bound = ${bundle.bound ? 1 : 0}u;
const uint32_t dsi_env_g_remote = ${bundle.remote ? 1 : 0}u;
const uint8_t dsi_env_g_wrapped[60] = {${bytes(bundle.wrapped ?? Uint8List(envWrappedSize))}};
const uint32_t dsi_env_g_has_refresh_pk = ${bundle.refreshPublicKey == null ? 0 : 1}u;
const uint8_t dsi_env_g_refresh_pk[32] = {${bytes(bundle.refreshPublicKey ?? Uint8List(32))}};
const uint32_t dsi_env_g_code_bound = ${bundle.codeHash == null ? 0 : 1}u;
const uint32_t dsi_env_g_signer_bound = ${bundle.signer == null ? 0 : 1}u;
''';
  }
}

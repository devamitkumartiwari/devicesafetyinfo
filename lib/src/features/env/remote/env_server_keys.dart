// Ready-made X25519 / Ed25519 for the env server and the `env keys` command.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../build/secure_env_build.dart' show decodeKey32;
import 'env_protocol.dart';

/// [EnvServerCrypto] backed by `package:cryptography` (pure Dart).
final class StandardEnvServerCrypto implements EnvServerCrypto {
  /// Creates the provider.
  StandardEnvServerCrypto();

  final X25519 _x = X25519();

  @override
  Future<(Uint8List, Uint8List)> x25519KeyPair() async {
    final kp = await _x.newKeyPair();
    final sk = await kp.extractPrivateKeyBytes();
    final pk = await kp.extractPublicKey();
    return (Uint8List.fromList(sk), Uint8List.fromList(pk.bytes));
  }

  @override
  Future<Uint8List> x25519(Uint8List privateKey, Uint8List publicKey) async {
    final shared = await _x.sharedSecretKey(
      keyPair: await _x.newKeyPairFromSeed(privateKey),
      remotePublicKey: SimplePublicKey(publicKey, type: KeyPairType.x25519),
    );
    return Uint8List.fromList(await shared.extractBytes());
  }
}

/// [EnvRefreshSigner] holding an Ed25519 seed in memory. Load the seed from your secret store;
/// for keys in a KMS/HSM implement [EnvRefreshSigner] yourself.
final class SeedEnvRefreshSigner implements EnvRefreshSigner {
  SeedEnvRefreshSigner._(this._keyPair, this.publicKey);

  /// The signer for a 32-byte [seed] (as printed by `env keys --signing`).
  static Future<SeedEnvRefreshSigner> fromSeed(List<int> seed) async {
    if (seed.length != 32) {
      throw ArgumentError.value(seed.length, 'seed', 'must be 32 bytes');
    }
    final kp = await Ed25519().newKeyPairFromSeed(seed);
    final pk = await kp.extractPublicKey();
    return SeedEnvRefreshSigner._(kp, Uint8List.fromList(pk.bytes));
  }

  final SimpleKeyPair _keyPair;

  @override
  final Uint8List publicKey;

  @override
  Future<Uint8List> sign(Uint8List message) async => Uint8List.fromList(
    (await Ed25519().sign(message, keyPair: _keyPair)).bytes,
  );
}

/// 32 random bytes from a secure source.
Uint8List envRandomKey() => envRandomBytes(32);

/// [n] random bytes from a secure source.
Uint8List envRandomBytes(int n) {
  final r = Random.secure();
  return Uint8List.fromList(List.generate(n, (_) => r.nextInt(256)));
}

/// Loads a key-encryption key by running [command] — your KMS or secret store's CLI — and
/// reading 32 bytes (hex, base64 or raw) from its output, so the KEK is never in a file or
/// environment variable. Examples:
///
/// ```dart
/// // AWS KMS (KEK stored encrypted in kek.enc):
/// envKekFromCommand(['sh', '-c',
///     'aws kms decrypt --ciphertext-blob fileb://kek.enc --query Plaintext --output text']);
/// // Google Cloud KMS:
/// envKekFromCommand(['sh', '-c', 'gcloud kms decrypt --key env-kek --keyring env '
///     '--location global --ciphertext-file kek.enc --plaintext-file - | xxd -p -c 64']);
/// // Azure Key Vault secret:
/// envKekFromCommand(['az', 'keyvault', 'secret', 'show', '--vault-name', 'my-vault',
///     '--name', 'env-kek', '--query', 'value', '-o', 'tsv']);
/// ```
Future<Uint8List> envKekFromCommand(List<String> command) async {
  if (command.isEmpty) throw ArgumentError('empty command');
  final r = await Process.run(
    command.first,
    command.sublist(1),
    stdoutEncoding: null,
  );
  if (r.exitCode != 0) {
    throw StateError(
      'KEK command failed (exit ${r.exitCode}); see its error output.',
    );
  }
  final raw = Uint8List.fromList(r.stdout as List<int>);
  final key = raw.length == 32
      ? raw
      : decodeKey32(utf8.decode(raw, allowMalformed: true).trim());
  if (key == null) {
    throw StateError(
      'KEK command did not print a 32-byte key (hex, base64 or raw).',
    );
  }
  return key;
}

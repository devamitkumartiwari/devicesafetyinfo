// The sample env key server: configuration and HTTP wiring around EnvKeyServer.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:device_safety_info/env_server.dart';

/// Server settings, from environment variables (see README.md).
final class ServerConfig {
  ServerConfig({
    required this.keks,
    this.refreshSeed,
    this.refreshFile,
    this.refreshVersion = 1,
    this.verifyUrl,
    this.verifyKey,
    this.demo = false,
    this.revoked = const {},
    this.port = 8787,
    this.sealToken,
    this.vaultFile,
    this.vaultSecretsFile,
  });

  /// Reads the environment. Throws [StateError] explaining what is missing.
  factory ServerConfig.fromEnvironment(Map<String, String> env) {
    List<int> hex(String name, String value) {
      final t = value.trim();
      if (!RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(t)) {
        throw StateError('$name must be 64 hex characters (32 bytes).');
      }
      return [
        for (var i = 0; i < 64; i += 2)
          int.parse(t.substring(i, i + 2), radix: 16),
      ];
    }

    final kekText = env['ENV_KEK'] ?? '';
    final keks = [
      for (final k in kekText.split(',').where((k) => k.trim().isNotEmpty))
        Uint8List.fromList(hex('ENV_KEK', k)),
    ];
    final seed = env['ENV_REFRESH_SEED'];
    final demo = env['DSI_ENV_DEMO'] == '1';
    final verifyUrl = env['ENV_VERIFY_URL'];
    if (!demo && verifyUrl == null) {
      throw StateError(
        'Set ENV_VERIFY_URL (+ ENV_VERIFY_KEY) to the attestation verifier, e.g. '
        'example/server_dotnet\'s /env/verify, or DSI_ENV_DEMO=1 for a local demo.',
      );
    }
    return ServerConfig(
      keks: keks,
      refreshSeed: seed == null ? null : hex('ENV_REFRESH_SEED', seed),
      refreshFile: env['ENV_REFRESH_FILE'],
      refreshVersion: int.tryParse(env['ENV_REFRESH_VERSION'] ?? '') ?? 1,
      verifyUrl: verifyUrl == null ? null : Uri.parse(verifyUrl),
      verifyKey: env['ENV_VERIFY_KEY'],
      demo: demo,
      revoked: {
        for (final b in (env['ENV_REVOKED_BUILDS'] ?? '').split(','))
          if (b.trim().isNotEmpty) b.trim().toLowerCase(),
      },
      port: int.tryParse(env['PORT'] ?? '') ?? 8787,
      sealToken: env['ENV_SEAL_TOKEN'],
      vaultFile: env['ENV_VAULT_FILE'],
      vaultSecretsFile: env['ENV_VAULT_SECRETS_FILE'],
    );
  }

  final List<Uint8List> keks;
  final List<int>? refreshSeed;
  final String? refreshFile;
  final int refreshVersion;
  final Uri? verifyUrl;
  final String? verifyKey;
  final bool demo;
  final Set<String> revoked;
  final int port;

  /// Shared token CI sends to `POST /env/seal` (use OIDC in production). Unset: seal is off.
  final String? sealToken;

  /// JSON file with the L4 vault routes. Unset: `POST /env/call` is off.
  final String? vaultFile;

  /// `.env` file with the L4 secret values the routes use (`{{NAME}}`).
  final String? vaultSecretsFile;
}

/// Constant-time string comparison, so the seal token can't be guessed byte by byte.
bool _sameToken(String? a, String b) {
  if (a == null) return false;
  final x = utf8.encode(a), y = utf8.encode(b);
  var diff = x.length ^ y.length;
  for (var i = 0; i < x.length; i++) {
    diff |= x[i] ^ (i < y.length ? y[i] : 0);
  }
  return diff == 0;
}

/// Reads the vault: [routesFile] is JSON like
/// `{"PAYMENTS": {"upstream": "https://api.pay.example", "headers": {"Authorization":
/// "Bearer {{PAY_SECRET}}"}, "methods": ["POST"], "paths": ["/v1/charges"]}}`;
/// [secretsFile] is a `.env` with the secret values.
EnvVault loadVault(String routesFile, String secretsFile) {
  final json =
      jsonDecode(File(routesFile).readAsStringSync()) as Map<String, Object?>;
  final parsed = const EnvParser().parse(File(secretsFile).readAsStringSync());
  final secrets = resolveEnv([EnvLayer.parsed(secretsFile, parsed.entries)])
      .values;
  return EnvVault(
    secrets: secrets,
    routes: {
      for (final MapEntry(:key, :value) in json.entries)
        if (value case final Map<String, Object?> r)
          key: EnvVaultRoute(
            upstream: Uri.parse(r['upstream']! as String),
            headers: {
              for (final h in ((r['headers'] as Map?) ?? const {}).entries)
                '${h.key}': '${h.value}',
            },
            methods: {
              for (final m in (r['methods'] as List?) ?? const ['POST']) '$m',
            },
            pathPrefixes: {
              for (final p in (r['paths'] as List?) ?? const ['/']) '$p',
            },
          ),
    },
  );
}

/// Accepts `demo:<requestHash>` tokens. For local development only: anyone can make one.
final class DemoVerifier implements EnvAttestationVerifier {
  @override
  Future<bool> verify({
    required String platform,
    required String token,
    required String requestHash,
    String? keyId,
  }) async => token == 'demo:$requestHash';
}

/// Asks an attestation service (example/server_dotnet `/env/verify`) about each token.
final class HttpVerifier implements EnvAttestationVerifier {
  HttpVerifier(this.url, this.key);
  final Uri url;
  final String? key;

  @override
  Future<bool> verify({
    required String platform,
    required String token,
    required String requestHash,
    String? keyId,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await client.postUrl(url);
      req.headers.contentType = ContentType.json;
      if (key != null) req.headers.set('X-Env-Verify-Key', key!);
      req.write(
        jsonEncode({
          'platform': platform,
          'token': token,
          'requestHash': requestHash,
          'keyId': keyId,
        }),
      );
      final res = await req.close().timeout(const Duration(seconds: 15));
      await res.drain<void>();
      return res.statusCode == 200;
    } finally {
      client.close(force: true);
    }
  }
}

/// Builds the [EnvKeyServer] for [config].
Future<EnvKeyServer> createEnvServer(ServerConfig config) async {
  final signer = config.refreshSeed == null
      ? null
      : await SeedEnvRefreshSigner.fromSeed(config.refreshSeed!);
  final server = EnvKeyServer(
    crypto: StandardEnvServerCrypto(),
    attestation: config.demo
        ? DemoVerifier()
        : HttpVerifier(config.verifyUrl!, config.verifyKey),
    keks: config.keks,
    signer: signer,
    sealAuthorizer: config.sealToken == null
        ? null
        : (token) => _sameToken(token, config.sealToken!),
    vault: config.vaultFile == null || config.vaultSecretsFile == null
        ? null
        : loadVault(config.vaultFile!, config.vaultSecretsFile!),
    refreshPayload: (request, have) {
      final file = config.refreshFile;
      if (file == null || !File(file).existsSync()) return null;
      final parsed = const EnvParser().parse(File(file).readAsStringSync());
      final values = resolveEnv([EnvLayer.parsed(file, parsed.entries)]).values;
      return EnvRefreshPayload(
        version: config.refreshVersion,
        values: values,
        // Convention for the sample: keys ending in _SECRET or _KEY are secret.
        secretKeys: {
          for (final k in values.keys)
            if (k.endsWith('_SECRET') || k.endsWith('_KEY')) k,
        },
        expires: DateTime.now().add(const Duration(days: 7)),
      );
    },
  );
  server.revokedBuilds.addAll(config.revoked);
  return server;
}

/// Serves [server] on [http]: GET /env/nonce and POST /env/key, /env/refresh, /env/call
/// (L4 vault) and /env/seal (CI).
Future<void> serve(HttpServer http, EnvKeyServer server) async {
  await for (final request in http) {
    try {
      final segments = request.uri.pathSegments;
      final action = segments.length == 2 && segments[0] == 'env'
          ? segments[1]
          : '';
      final isPost = request.method == 'POST';
      if (!(action == 'nonce' && request.method == 'GET') &&
          !(const {'key', 'refresh', 'call', 'seal'}.contains(action) &&
              isPost)) {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
        continue;
      }
      Map<String, Object?>? body;
      if (isPost) {
        if ((request.contentLength) > 64 * 1024) {
          request.response.statusCode = HttpStatus.requestEntityTooLarge;
          await request.response.close();
          continue;
        }
        final text = await utf8.decodeStream(request);
        final decoded = text.isEmpty ? null : jsonDecode(text);
        body = decoded is Map<String, Object?> ? decoded : null;
      }
      final clientId = request.connectionInfo?.remoteAddress.address ?? '?';
      final result = await server.handle(action, body, clientId: clientId);
      request.response
        ..statusCode = result.status
        ..headers.contentType = ContentType.json
        ..headers.set('Cache-Control', 'no-store');
      if (result.status != 204) request.response.write(result.json);
      await request.response.close();
    } on FormatException {
      request.response.statusCode = HttpStatus.badRequest;
      await request.response.close();
    }
  }
}

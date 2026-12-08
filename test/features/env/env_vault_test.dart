// L4 vault calls: the server adds the secret and relays the provider's answer.
import 'dart:convert';
import 'dart:typed_data';

import 'package:device_safety_info/env.dart';
import 'package:device_safety_info/env_server.dart';
import 'package:flutter_test/flutter_test.dart';

final class _Verifier implements EnvAttestationVerifier {
  @override
  Future<bool> verify({
    required String platform,
    required String token,
    required String requestHash,
    String? keyId,
  }) async => token == 'ok:$requestHash';
}

final class _Upstream implements EnvUpstream {
  final List<(String, Uri, Map<String, String>, String)> calls = [];

  @override
  Future<(int, String?, Uint8List)> send(
    String method,
    Uri uri,
    Map<String, String> headers,
    Uint8List body,
  ) async {
    calls.add((method, uri, headers, utf8.decode(body)));
    return (
      201,
      'application/json',
      Uint8List.fromList(utf8.encode('{"id":"ch_1"}')),
    );
  }
}

/// Talks to an in-process EnvKeyServer, like the app talks to the real one over HTTPS.
final class _Loopback implements EnvTransport {
  _Loopback(this.server, {this.tamper});
  final EnvKeyServer server;
  final Map<String, Object?> Function(Map<String, Object?>)? tamper;

  @override
  Future<(int, Map<String, Object?>)> send(
    Uri uri,
    Map<String, Object?>? body,
  ) async {
    final action = uri.pathSegments.last;
    final b = body == null ? null : (tamper?.call(body) ?? body);
    final r = await server.handle(action, b, clientId: 'app');
    return (r.status, r.body);
  }
}

void main() {
  late _Upstream upstream;
  late EnvKeyServer server;

  setUp(() {
    upstream = _Upstream();
    server = EnvKeyServer(
      crypto: StandardEnvServerCrypto(),
      attestation: _Verifier(),
      vault: EnvVault(
        routes: {
          'payments': EnvVaultRoute(
            upstream: Uri.parse('https://pay.example/v1'),
            headers: {'Authorization': 'Bearer {{PAY_SECRET}}'},
            pathPrefixes: {'/charges'},
          ),
        },
        secrets: {'PAY_SECRET': 'sk_live_never_on_device'},
        upstream: upstream,
      ),
    );
  });

  RemoteKeyConfig config({
    Map<String, Object?> Function(Map<String, Object?>)? tamper,
  }) => RemoteKeyConfig(
    server: Uri.parse('https://srv.example/env'),
    transport: _Loopback(server, tamper: tamper),
    attestor: EnvAttestor.custom(
      (hash) async => EnvAttestation(platform: 'test', token: 'ok:$hash'),
    ),
  );

  test('the server adds the secret; the app gets only the answer', () async {
    final r = await config().call(
      'payments',
      path: '/charges',
      body: {'amount': 500},
    );
    expect(r.ok, isTrue);
    expect(r.statusCode, 201);
    expect(r.json, {'id': 'ch_1'});
    final (method, uri, headers, body) = upstream.calls.single;
    expect(method, 'POST');
    expect(uri.toString(), 'https://pay.example/v1/charges');
    expect(headers['Authorization'], 'Bearer sk_live_never_on_device');
    expect(headers['content-type'], 'application/json');
    expect(jsonDecode(body), {'amount': 500});
    expect(r.text, isNot(contains('sk_live')));
  });

  test(
    'AppEnv.call uses the init config and explains when it is missing',
    () async {
      AppEnv.reset();
      expect(
        () => AppEnv.call('payments'),
        throwsA(isA<EnvMisconfiguredException>()),
      );
    },
  );

  test('a body changed after attestation is refused', () async {
    await expectLater(
      config(
        tamper: (b) => {
          ...b,
          'body': base64.encode(utf8.encode('{"amount":1}')),
        },
      ).call('payments', path: '/charges', body: {'amount': 500}),
      throwsA(
        isA<EnvRemoteException>().having(
          (e) => e.reason,
          'reason',
          'attestation_failed',
        ),
      ),
    );
    expect(upstream.calls, isEmpty);
  });

  test('routes, methods and paths are allow-listed', () async {
    Future<String?> reason(Future<Object?> f) async {
      try {
        await f;
        return null;
      } on EnvRemoteException catch (e) {
        return e.reason;
      }
    }

    expect(await reason(config().call('admin')), 'unknown_route');
    expect(
      await reason(
        config().call('payments', method: 'DELETE', path: '/charges'),
      ),
      'method_not_allowed',
    );
    expect(
      await reason(config().call('payments', path: '/refunds')),
      'path_not_allowed',
    );
    expect(
      await reason(config().call('payments', path: '/charges/../admin')),
      'path_not_allowed',
    );
    expect(
      await reason(config().call('payments', path: 'https://evil.example/x')),
      'path_not_allowed',
    );
    expect(upstream.calls, isEmpty);
  });

  test('a route that names an unknown secret is rejected at startup', () {
    expect(
      () => EnvVault(
        routes: {
          'x': EnvVaultRoute(
            upstream: Uri.parse('https://a'),
            headers: {'X-Key': '{{MISSING}}'},
          ),
        },
        secrets: const {},
      ),
      throwsArgumentError,
    );
  });

  test('the kill switch stops calls too', () async {
    server.paused = true;
    await expectLater(
      config().call('payments', path: '/charges'),
      throwsA(isA<EnvRemoteException>()),
    );
  });
}

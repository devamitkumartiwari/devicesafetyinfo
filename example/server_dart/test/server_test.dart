// Boots the sample server on a free port and runs the protocol over real HTTP.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:device_safety_info/env_server.dart';
// The bundle builder is what the app's build hook uses; tests use it to make a real build.
// ignore: implementation_imports
import 'package:device_safety_info/src/features/env/build/secure_bundle.dart';
import 'package:env_server_example/env_server_app.dart';
import 'package:test/test.dart';

void main() {
  late HttpServer http;
  late Uri base;
  late Uint8List kek;
  late SecureBundle bundle;
  late HttpServer upstream;
  final upstreamSeen = <String>[];

  setUp(() async {
    kek = envRandomKey();
    bundle = SecureBundleBuilder().seal({'A': '1'}, serverKek: kek);
    final dir = Directory.systemTemp.createTempSync('env_srv_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final refresh = File('${dir.path}/refresh.env')
      ..writeAsStringSync('API_URL=https://new.example\nPAY_KEY=sk_2\n');
    // A stand-in for a payment provider: records what the vault sends it.
    upstreamSeen.clear();
    upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    upstream.listen((r) async {
      upstreamSeen.add(
        '${r.method} ${r.uri} ${r.headers.value('authorization')}',
      );
      r.response.write('{"charged":true}');
      await r.response.close();
    });
    addTearDown(() => upstream.close(force: true));
    final routes = File('${dir.path}/vault.json')
      ..writeAsStringSync(
        jsonEncode({
          'PAYMENTS': {
            'upstream': 'http://127.0.0.1:${upstream.port}/api',
            'headers': {'Authorization': 'Bearer {{PAY_SECRET}}'},
            'paths': ['/v1/charges'],
          },
        }),
      );
    final secrets = File('${dir.path}/vault.env')
      ..writeAsStringSync('PAY_SECRET=sk_live_x\n');
    final config = ServerConfig.fromEnvironment({
      'ENV_SEAL_TOKEN': 'ci-token',
      'ENV_VAULT_FILE': routes.path,
      'ENV_VAULT_SECRETS_FILE': secrets.path,
      'ENV_KEK': envHex(kek),
      'ENV_REFRESH_SEED': envHex(envRandomKey()),
      'ENV_REFRESH_FILE': refresh.path,
      'ENV_REFRESH_VERSION': '4',
      'DSI_ENV_DEMO': '1',
    });
    http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = Uri.parse('http://127.0.0.1:${http.port}/env/');
    serve(http, await createEnvServer(config));
  });
  tearDown(() => http.close(force: true));

  Future<(int, Map<String, Object?>)> send(String path, [Object? body]) async {
    final client = HttpClient();
    try {
      final req = body == null
          ? await client.getUrl(base.resolve(path))
          : await client.postUrl(base.resolve(path));
      if (body != null) req.write(jsonEncode(body));
      final res = await req.close();
      final text = await utf8.decodeStream(res);
      return (
        res.statusCode,
        text.isEmpty
            ? <String, Object?>{}
            : jsonDecode(text) as Map<String, Object?>,
      );
    } finally {
      client.close();
    }
  }

  Future<(SimpleKeyPair, Uint8List)> clientRequest() async {
    final kp = await X25519().newKeyPair();
    final pk = (await kp.extractPublicKey()).bytes;
    return (
      kp,
      Uint8List.fromList([
        ...ascii.encode('DSR1'),
        ...bundle.buildId,
        ...bundle.wrapped!,
        ...pk,
      ]),
    );
  }

  Future<Map<String, Object?>> body(Uint8List request) async {
    final (_, n) = await send('nonce');
    final nonce = n['nonce']! as String;
    return {
      'request': base64.encode(request),
      'nonce': nonce,
      'platform': 'android',
      'token': 'demo:${envRequestHash(request, nonce)}',
    };
  }

  test('releases the server part sealed to the client key', () async {
    final (kp, request) = await clientRequest();
    final (status, res) = await send('key', await body(request));
    expect(status, 200, reason: '$res');
    final r = base64.decode(res['response']! as String);
    expect(r, hasLength(envKeyResponseSize));
    // Open it the way the app's native code does.
    final serverPk = r.sublist(0, 32);
    final shared = await (await X25519().sharedSecretKey(
      keyPair: kp,
      remotePublicKey: SimplePublicKey(serverPk, type: KeyPairType.x25519),
    )).extractBytes();
    final clientPk = request.sublist(80);
    final key = blake2bKeyed(Uint8List.fromList(shared), [
      ascii.encode('DSR1-KEY'),
      clientPk,
      serverPk,
      bundle.buildId,
    ], 32);
    final part = aeadOpen(
      key,
      r.sublist(32, 44),
      Uint8List.fromList([...ascii.encode('DSR1-KEY'), ...bundle.buildId]),
      r.sublist(44),
    );
    expect(part, bundle.serverPart);
  });

  test('refuses a forged demo token and a reused nonce', () async {
    final (_, request) = await clientRequest();
    final b = await body(request);
    expect((await send('key', {...b, 'token': 'demo:x'})).$1, 403);
    expect((await send('key', b)).$1, 401); // nonce already used
  });

  test('serves a signed refresh, 204 when the app is current', () async {
    final (_, request) = await clientRequest();
    final (status, res) = await send('refresh', await body(request));
    expect(status, 200, reason: '$res');
    expect(res['version'], 4);
    final (s2, _) = await send('refresh', {...await body(request), 'have': 4});
    expect(s2, 204);
  });

  test('seals a build for CI with the right token only', () async {
    expect((await send('seal', {'ciToken': 'wrong'})).$1, 403);
    expect((await send('seal', {})).$1, 403);
    final (status, res) = await send('seal', {'ciToken': 'ci-token'});
    expect(status, 200, reason: '$res');
    final seal = EnvServerSeal.tryParse(jsonEncode(res))!;
    expect(
      envUnwrapServerPart(kek, seal.buildId, seal.wrapped),
      seal.serverPart,
    );
  });

  test('vault: attested call reaches the provider with the secret added', () async {
    final payload = utf8.encode('{"amount":5}');
    final (_, n) = await send('nonce');
    final nonce = n['nonce']! as String;
    final hash = envVaultRequestHash(
      route: 'PAYMENTS',
      method: 'POST',
      path: '/v1/charges',
      body: Uint8List.fromList(payload),
      nonce: nonce,
    );
    final call = {
      'route': 'PAYMENTS',
      'method': 'POST',
      'path': '/v1/charges',
      'body': base64.encode(payload),
      'nonce': nonce,
      'platform': 'android',
      'token': 'demo:$hash',
    };
    final (status, res) = await send('call', call);
    expect(status, 200, reason: '$res');
    expect(res['status'], 200);
    expect(
      utf8.decode(base64.decode(res['body']! as String)),
      '{"charged":true}',
    );
    expect(upstreamSeen, ['POST /api/v1/charges Bearer sk_live_x']);
    // The secret never comes back to the app.
    expect(jsonEncode(res), isNot(contains('sk_live_x')));
    // Replay and a path outside the route are refused.
    expect((await send('call', call)).$1, 401);
    final (_, n2) = await send('nonce');
    final other = n2['nonce']! as String;
    expect(
      (await send('call', {
        ...call,
        'path': '/v1/refunds',
        'nonce': other,
        'token':
            'demo:${envVaultRequestHash(route: 'PAYMENTS', method: 'POST', path: '/v1/refunds', body: Uint8List.fromList(payload), nonce: other)}',
      })).$1,
      403,
    );
  });

  test('unknown routes are 404', () async {
    expect((await send('nope')).$1, 404);
    expect((await send('key')).$1, 404); // GET
  });

  test('config explains what is missing', () {
    expect(
      () => ServerConfig.fromEnvironment({}),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'm',
          contains('ENV_VERIFY_URL'),
        ),
      ),
    );
    expect(
      () =>
          ServerConfig.fromEnvironment({'DSI_ENV_DEMO': '1', 'ENV_KEK': 'abc'}),
      throwsStateError,
    );
  });
}

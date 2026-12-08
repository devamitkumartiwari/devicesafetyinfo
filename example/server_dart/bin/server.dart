// Sample env key server. Run from this folder:
//   flutter pub get
//   DSI_ENV_DEMO=1 ENV_KEK=<hex> ENV_REFRESH_SEED=<hex> dart run bin/server.dart
// See README.md. Put it behind TLS (a reverse proxy) for anything but local testing.
import 'dart:io';

import 'package:env_server_example/env_server_app.dart';

Future<void> main() async {
  final ServerConfig config;
  try {
    config = ServerConfig.fromEnvironment(Platform.environment);
  } on StateError catch (e) {
    stderr.writeln(e.message);
    exitCode = 64;
    return;
  }
  final server = await createEnvServer(config);
  final http = await HttpServer.bind(InternetAddress.anyIPv4, config.port);
  stdout.writeln(
    'Env key server on :${config.port} '
    '(${config.keks.length} KEK(s), refresh ${config.refreshSeed == null ? 'off' : 'on'}'
    '${config.demo ? ', DEMO attestation: never use in production' : ''}).',
  );
  await serve(http, server);
}

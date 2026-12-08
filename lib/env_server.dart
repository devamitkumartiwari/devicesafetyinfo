/// Server side of device_safety_info's secure env: releases the key of remote-tier builds to
/// attested installs and signs refresh bundles. Pure Dart; no Flutter needed at runtime.
///
/// ```dart
/// import 'package:device_safety_info/env_server.dart';
/// ```
///
/// See `example/server_dart` for a runnable server.
library;

export 'src/features/env/remote/env_key_server.dart';
export 'src/features/env/remote/env_protocol.dart'
    show
        EnvKeyRequest,
        EnvRefreshPayload,
        EnvRefreshSigner,
        EnvServerCrypto,
        envHex,
        envRequestHash,
        envSealKeyResponse,
        envSealRefresh,
        envRefreshSignedMessage,
        envRequestSize,
        envKeyResponseSize;
export 'src/features/env/remote/env_server_keys.dart';
export 'src/features/env/domain/env_parser.dart' show EnvParser, EnvParseResult;
export 'src/features/env/domain/env_resolver.dart'
    show EnvLayer, ResolvedEnv, resolveEnv;
export 'src/features/env/remote/env_vault.dart';
export 'src/features/env/build/secure_bundle.dart' show EnvServerSeal;

/// App configuration from env files: readable plain-text config, and (on Android and iOS)
/// encrypted config that never ships as readable text.
///
/// ```dart
/// import 'package:device_safety_info/env.dart';
///
/// await AppEnv.init();                       // loads config.env
/// final url = AppEnv.uri('API_URL');
/// final timeout = AppEnv.integer('TIMEOUT_SECONDS', fallback: 30);
/// ```
///
/// This library is separate from `package:device_safety_info/device_safety_info.dart`; apps
/// that don't import it don't pay for it.
library;

export 'src/features/env/data/env_biometric.dart' show EnvBiometricPrompt;
export 'src/features/env/domain/env_exception.dart';
export 'src/features/env/domain/env_guard.dart' show EnvGuard;
export 'src/features/env/domain/env_parser.dart'
    show
        EnvParser,
        EnvParseResult,
        EnvEntry,
        EnvTemplatePart,
        EnvLiteral,
        EnvReference,
        EnvReferenceOp;
export 'src/features/env/domain/env_reader.dart'
    show EnvReader, SecretReader, EnvValueReader;
export 'src/features/env/domain/env_resolver.dart'
    show EnvLayer, ResolvedEnv, resolveEnv;
export 'src/features/env/domain/env_schema.dart';
export 'src/features/env/domain/secret_value.dart';
export 'src/features/env/presentation/app_env.dart';
export 'src/features/env/presentation/env.dart';
export 'src/features/env/presentation/secure_env.dart';
export 'src/features/env/remote/env_remote_client.dart'
    show
        EnvAttestation,
        EnvAttestor,
        EnvCallResponse,
        EnvTransport,
        EnvVaultCall,
        RemoteKeyConfig;

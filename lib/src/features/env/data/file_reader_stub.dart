import 'dart:typed_data';

/// Reads [path] as bytes, or `null` if it doesn't exist. Files can't be read on this platform.
Future<Uint8List?> readEnvFile(String path) =>
    throw UnsupportedError('Env files can only be read where dart:io exists.');

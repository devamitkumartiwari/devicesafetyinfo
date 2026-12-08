import 'dart:io';
import 'dart:typed_data';

/// Reads [path] as bytes, or `null` if it doesn't exist.
Future<Uint8List?> readEnvFile(String path) async {
  final file = File(path);
  if (!await file.exists()) return null;
  return file.readAsBytes();
}

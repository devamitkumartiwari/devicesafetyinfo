// The HTTP side of the env protocol, kept free of Flutter so the CLI and servers can use it.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../domain/env_exception.dart';

/// Sends JSON to the server. Replace it to add certificate pinning, auth headers or a
/// different HTTP stack.
abstract interface class EnvTransport {
  /// The default, using `dart:io`'s [HttpClient].
  factory EnvTransport.http({
    Map<String, String> headers,
    Duration timeout,
    HttpClient Function()? createClient,
  }) = _HttpTransport;

  /// GET [uri] (body `null`) or POST [body] to it; returns the status and JSON body.
  Future<(int, Map<String, Object?>)> send(Uri uri, Map<String, Object?>? body);
}

final class _HttpTransport implements EnvTransport {
  _HttpTransport({
    this.headers = const {},
    this.timeout = const Duration(seconds: 15),
    this.createClient,
  });
  final Map<String, String> headers;
  final Duration timeout;
  final HttpClient Function()? createClient;

  @override
  Future<(int, Map<String, Object?>)> send(
    Uri uri,
    Map<String, Object?>? body,
  ) async {
    if (uri.scheme != 'https' && !_isLoopback(uri)) {
      throw EnvRemoteException(
        'Refusing to talk to ${uri.origin} without TLS.',
        hint:
            'Use an https:// server URL (http is allowed for localhost only).',
      );
    }
    final client = (createClient ?? HttpClient.new)()
      ..connectionTimeout = timeout;
    try {
      final request = await (body == null
          ? client.getUrl(uri)
          : client.postUrl(uri));
      headers.forEach(request.headers.set);
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.add(utf8.encode(jsonEncode(body)));
      }
      final response = await request.close().timeout(timeout);
      final bytes = await response
          .fold<BytesBuilder>(BytesBuilder(copy: false), (b, d) => b..add(d))
          .timeout(timeout);
      if (bytes.length > 4 << 20) {
        throw const EnvRemoteException('The server response is too large.');
      }
      final text = utf8.decode(bytes.takeBytes(), allowMalformed: true);
      final json = text.isEmpty ? null : jsonDecode(text);
      return (
        response.statusCode,
        json is Map<String, Object?> ? json : const <String, Object?>{},
      );
    } on EnvRemoteException {
      rethrow;
    } on TimeoutException {
      throw EnvRemoteException('The env server at ${uri.origin} timed out.');
    } on Object catch (e) {
      throw EnvRemoteException(
        'Could not reach the env server at ${uri.origin} (${e.runtimeType}).',
        hint: 'Check the server URL and the device\'s network connection.',
      );
    } finally {
      client.close(force: true);
    }
  }

  static bool _isLoopback(Uri uri) =>
      uri.scheme == 'http' &&
      (uri.host == 'localhost' ||
          uri.host == '127.0.0.1' ||
          uri.host == '10.0.2.2' || // Android emulator's host
          uri.host == '::1');
}

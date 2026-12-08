// L4 (server-only) secrets: the app asks your server to make a call; the server adds the
// secret and returns only the result. The secret is never on the device.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hash;

/// The value an attestation token must be bound to for a vault call.
String envVaultRequestHash({
  required String route,
  required String method,
  required String path,
  required Uint8List body,
  required String nonce,
}) {
  final b = BytesBuilder(copy: false)
    ..add(ascii.encode('DSIV1'))
    ..addByte(0)
    ..add(utf8.encode(route))
    ..addByte(0)
    ..add(utf8.encode(method))
    ..addByte(0)
    ..add(utf8.encode(path))
    ..addByte(0)
    ..add(utf8.encode('${body.length}'))
    ..addByte(0)
    ..add(body)
    ..add(utf8.encode(nonce));
  return base64Url
      .encode(hash.sha256.convert(b.toBytes()).bytes)
      .replaceAll('=', '');
}

/// One upstream the app may call through the vault.
final class EnvVaultRoute {
  /// Creates a route. [headers] may contain `{{NAME}}` placeholders, replaced with the server
  /// secret `NAME`, e.g. `{'Authorization': 'Bearer {{PAYMENT_SECRET}}'}`. Only [methods] and
  /// paths starting with one of [pathPrefixes] are allowed.
  EnvVaultRoute({
    required this.upstream,
    this.headers = const {},
    this.methods = const {'POST'},
    this.pathPrefixes = const {'/'},
    this.maxBodyBytes = 1 << 20,
  });

  /// Base URL of the provider, e.g. `https://api.payments.example/v1`.
  final Uri upstream;

  /// Headers added on the server.
  final Map<String, String> headers;

  /// Allowed HTTP methods.
  final Set<String> methods;

  /// Allowed path prefixes (relative to [upstream]).
  final Set<String> pathPrefixes;

  /// Largest request body accepted from the app.
  final int maxBodyBytes;
}

/// Sends the upstream request. Replace it for tests or a different HTTP stack.
abstract interface class EnvUpstream {
  /// The default, using `dart:io`.
  factory EnvUpstream.http({Duration timeout}) = _HttpUpstream;

  /// Sends; returns the status, content type and body.
  Future<(int, String?, Uint8List)> send(
    String method,
    Uri uri,
    Map<String, String> headers,
    Uint8List body,
  );
}

final class _HttpUpstream implements EnvUpstream {
  _HttpUpstream({this.timeout = const Duration(seconds: 30)});
  final Duration timeout;

  @override
  Future<(int, String?, Uint8List)> send(
    String method,
    Uri uri,
    Map<String, String> headers,
    Uint8List body,
  ) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final req = await client.openUrl(method, uri);
      headers.forEach(req.headers.set);
      if (body.isNotEmpty) req.add(body);
      final res = await req.close().timeout(timeout);
      final bytes = await res
          .fold<BytesBuilder>(BytesBuilder(copy: false), (b, d) => b..add(d))
          .timeout(timeout);
      return (
        res.statusCode,
        res.headers.contentType?.mimeType,
        bytes.takeBytes(),
      );
    } finally {
      client.close(force: true);
    }
  }
}

/// The routes and secrets behind `AppEnv.call`. Pass it to `EnvKeyServer(vault: ...)`.
final class EnvVault {
  /// Creates a vault. [secrets] holds the L4 values (load them from your secret store).
  EnvVault({
    required this.routes,
    required Map<String, String> secrets,
    EnvUpstream? upstream,
  }) : _secrets = Map.unmodifiable(secrets),
       upstream = upstream ?? EnvUpstream.http() {
    for (final MapEntry(:key, :value) in routes.entries) {
      for (final h in value.headers.values) {
        for (final m in _placeholder.allMatches(h)) {
          if (!secrets.containsKey(m[1])) {
            throw ArgumentError(
              'Route "$key" uses {{${m[1]}}}, which is not in secrets.',
            );
          }
        }
      }
    }
  }

  /// Route name → route.
  final Map<String, EnvVaultRoute> routes;
  final Map<String, String> _secrets;

  /// The HTTP layer.
  final EnvUpstream upstream;

  static final _placeholder = RegExp(r'\{\{(\w+)\}\}');

  /// Checks and performs a call; the attestation was already verified. Returns the JSON body
  /// for the app, or an error code.
  Future<(int, Map<String, Object?>)> perform({
    required String route,
    required String method,
    required String path,
    required Uint8List body,
    String? contentType,
  }) async {
    final r = routes[route];
    if (r == null) return (404, {'error': 'unknown_route'});
    if (!r.methods.contains(method)) {
      return (405, {'error': 'method_not_allowed'});
    }
    final clean = Uri.parse(path.isEmpty ? '/' : path);
    if (path.contains('..') ||
        clean.hasScheme ||
        clean.hasAuthority ||
        !r.pathPrefixes.any((p) => clean.path.startsWith(p))) {
      return (403, {'error': 'path_not_allowed'});
    }
    if (body.length > r.maxBodyBytes) return (413, {'error': 'too_large'});
    final base = r.upstream.path.endsWith('/')
        ? r.upstream.path.substring(0, r.upstream.path.length - 1)
        : r.upstream.path;
    final uri = r.upstream.replace(
      path: '$base${clean.path}',
      query: clean.hasQuery ? clean.query : null,
    );
    final headers = {
      HttpHeaders.contentTypeHeader: ?contentType,
      for (final MapEntry(:key, :value) in r.headers.entries)
        key: value.replaceAllMapped(_placeholder, (m) => _secrets[m[1]]!),
    };
    try {
      final (status, type, data) = await upstream.send(
        method,
        uri,
        headers,
        body,
      );
      return (
        200,
        {'status': status, 'contentType': ?type, 'body': base64.encode(data)},
      );
    } on Object {
      return (502, {'error': 'upstream_failed'});
    }
  }
}

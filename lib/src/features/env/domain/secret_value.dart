import 'dart:convert';
import 'dart:typed_data';

final Finalizer<Uint8List> _wipeOnCollect = Finalizer(
  (bytes) => bytes.fillRange(0, bytes.length, 0),
);

/// A secret config value that keeps its bytes out of logs and can be wiped from memory.
///
/// Read it inside [use], then call [dispose]:
///
/// ```dart
/// final key = await AppEnv.secret('PAYMENT_KEY');
/// try {
///   key.use((bytes) => client.authorize(utf8.decode(bytes)));
/// } finally {
///   key.dispose();
/// }
/// ```
///
/// [toString] always prints `SecretValue(***)`. A Dart `String` made from the bytes (as above, or
/// by [unsafeString]) is a copy the app can't wipe, so keep such strings short-lived.
final class SecretValue {
  /// Wraps [bytes]. The [SecretValue] takes ownership and wipes them on [dispose].
  SecretValue.fromBytes(Uint8List bytes) : _bytes = bytes {
    _wipeOnCollect.attach(this, bytes, detach: this);
  }

  /// Encodes [value] as UTF-8.
  factory SecretValue.fromString(String value) =>
      SecretValue.fromBytes(Uint8List.fromList(utf8.encode(value)));

  final Uint8List _bytes;
  bool _disposed = false;

  /// Whether [dispose] has been called.
  bool get isDisposed => _disposed;

  /// The length in bytes.
  int get length => _bytes.length;

  /// Runs [action] with the secret bytes. Don't keep a reference to the list after [action]
  /// returns: it is wiped on [dispose].
  T use<T>(T Function(Uint8List bytes) action) {
    _checkLive();
    return action(
      Uint8List.view(_bytes.buffer, _bytes.offsetInBytes, _bytes.length),
    );
  }

  /// The secret as a UTF-8 string.
  ///
  /// The returned string can't be wiped from memory. Prefer [use] where the consumer accepts
  /// bytes.
  String unsafeString() {
    _checkLive();
    return utf8.decode(_bytes);
  }

  /// Compares with [other] in constant time (for the same length), so timing doesn't reveal how
  /// many leading bytes match.
  bool matches(List<int> other) {
    _checkLive();
    if (other.length != _bytes.length) return false;
    var diff = 0;
    for (var i = 0; i < _bytes.length; i++) {
      diff |= _bytes[i] ^ other[i];
    }
    return diff == 0;
  }

  /// Overwrites the bytes with zeros. Later calls to [use] throw a [StateError].
  void dispose() {
    if (_disposed) return;
    _bytes.fillRange(0, _bytes.length, 0);
    _disposed = true;
    _wipeOnCollect.detach(this);
  }

  void _checkLive() {
    if (_disposed) throw StateError('SecretValue was used after dispose().');
  }

  @override
  String toString() => 'SecretValue(***)';
}

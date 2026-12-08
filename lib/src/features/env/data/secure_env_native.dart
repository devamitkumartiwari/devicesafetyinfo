// ignore_for_file: non_constant_identifier_names
@DefaultAsset(
  'package:device_safety_info/src/core/platform/generated/dsi_bindings.g.dart',
)
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

// Bindings for src/dsi_env.h, in the same native library as the other checks (hook/build.dart).

@Native<Int32 Function(Uint32, Pointer<Uint8>, Uint32, Pointer<Uint32>)>()
external int dsi_env_open(
  int guardMask,
  Pointer<Uint8> binding,
  int bindingLen,
  Pointer<Uint32> firedOut,
);

@Native<
  Int32 Function(
    Pointer<Uint8>,
    Uint32,
    Pointer<Uint8>,
    Uint32,
    Pointer<Uint32>,
    Pointer<Uint32>,
  )
>()
external int dsi_env_get(
  Pointer<Uint8> name,
  int nameLen,
  Pointer<Uint8> out,
  int cap,
  Pointer<Uint32> flagsOut,
  Pointer<Uint32> firedOut,
);

@Native<Void Function()>()
external void dsi_env_close();

@Native<Uint32 Function()>()
external int dsi_env_info();

@Native<Int32 Function(Pointer<Uint8>, Uint32)>()
external int dsi_env_remote_begin(Pointer<Uint8> out, int cap);

@Native<
  Int32 Function(
    Uint32,
    Pointer<Uint8>,
    Uint32,
    Pointer<Uint8>,
    Uint32,
    Pointer<Uint32>,
  )
>()
external int dsi_env_remote_open(
  int guardMask,
  Pointer<Uint8> binding,
  int bindingLen,
  Pointer<Uint8> response,
  int responseLen,
  Pointer<Uint32> firedOut,
);

@Native<Int32 Function(Pointer<Uint8>, Uint32)>()
external int dsi_env_refresh_apply(Pointer<Uint8> response, int responseLen);

@Native<Int32 Function(Uint32)>()
external int dsi_env_unlock(int seconds);

@Native<Uint32 Function(Uint32)>()
external int dsi_env_signals(int mask);

@Native<Pointer<Uint8> Function(Uint32)>()
external Pointer<Uint8> dsi_env_buf_new(int size);

@Native<Void Function(Pointer<Uint8>, Uint32)>()
external void dsi_env_buf_free(Pointer<Uint8> buf, int size);

/// Result codes of src/dsi_env.h.
abstract final class EnvNativeCode {
  static const int ok = 0;
  static const int notConfigured = -1;
  static const int guardRefused = -2;
  static const int integrity = -3;
  static const int notFound = -4;
  static const int notOpen = -5;
  static const int invalid = -6;
  static const int remoteRequired = -7;
  static const int signature = -8;
  static const int stale = -9;
  static const int noSession = -10;
  static const int locked = -11;
}

/// `dsi_env_get` flag bits.
abstract final class EnvNativeFlag {
  static const int secret = 1;
  static const int biometric = 2;
}

/// `dsi_env_info` bits.
abstract final class EnvNativeInfo {
  static const int configured = 1;
  static const int bound = 2;
  static const int open = 4;
  static const int remote = 8;
  static const int refresh = 16;
  static const int refreshed = 32;
}

/// Size of a remote request (src/dsi_env.h).
const int envNativeRequestSize = 112;

/// The result of [SecureEnvNative.get]: [code] is the value's length (≥ 0) on success.
typedef EnvNativeValue = ({int code, int flags, int fired, Uint8List? value});

/// The native side of secure env. An interface so tests can substitute a backend.
abstract interface class SecureEnvNative {
  /// `DSI_ENV_INFO_*` bits; 0 when the native library isn't available.
  int info();

  /// Runs the guard and opens the bundle. Blocking: call off the UI isolate.
  ({int code, int fired}) open(int guardMask, Uint8List binding);

  /// Decrypts [name].
  EnvNativeValue get(String name);

  /// Wipes the key and refreshed values.
  void close();

  /// Starts a server request (a fresh single-use key pair). On success [code] is 0.
  ({int code, Uint8List? request}) remoteBegin();

  /// Opens with the server's key response. Blocking: call off the UI isolate.
  ({int code, int fired}) remoteOpen(
    int guardMask,
    Uint8List binding,
    Uint8List response,
  );

  /// Applies a signed refresh bundle; returns the value count or an error code.
  int refreshApply(Uint8List response);

  /// Allows one biometric read within [seconds].
  int unlock(int seconds);

  /// Runs the guard checks in [mask] (`DSI_*` bits); returns those that fired, wiping the key when one is in the open guard.
  int checkSignals(int mask);
}

/// Calls src/dsi_env.c through FFI.
final class SecureEnvFfi implements SecureEnvNative {
  /// Creates the binding.
  const SecureEnvFfi();

  @override
  int info() {
    try {
      return dsi_env_info();
    } on ArgumentError {
      return 0; // The native library isn't bundled (host tests, unsupported platform).
    }
  }

  @override
  ({int code, int fired}) open(int guardMask, Uint8List binding) {
    final out = dsi_env_buf_new(4);
    final bind = dsi_env_buf_new(binding.length);
    try {
      bind.asTypedList(binding.length).setAll(0, binding);
      final code = dsi_env_open(
        guardMask,
        bind,
        binding.length,
        out.cast<Uint32>(),
      );
      return (code: code, fired: out.cast<Uint32>().value);
    } finally {
      dsi_env_buf_free(bind, binding.length);
      dsi_env_buf_free(out, 4);
    }
  }

  @override
  EnvNativeValue get(String name) {
    final nameBytes = utf8.encode(name);
    final namePtr = dsi_env_buf_new(nameBytes.length);
    final meta = dsi_env_buf_new(8); // flags, fired
    var cap = 256;
    var out = dsi_env_buf_new(cap);
    try {
      namePtr.asTypedList(nameBytes.length).setAll(0, nameBytes);
      var code = 0;
      for (var attempt = 0; attempt < 2; attempt++) {
        code = dsi_env_get(
          namePtr,
          nameBytes.length,
          out,
          cap,
          meta.cast<Uint32>(),
          (meta + 4).cast<Uint32>(),
        );
        if (code <= cap) break;
        dsi_env_buf_free(out, cap);
        cap = code;
        out = dsi_env_buf_new(cap);
      }
      final flags = meta.cast<Uint32>().value;
      final fired = (meta + 4).cast<Uint32>().value;
      if (code < 0 || code > cap) {
        return (
          code: code < 0 ? code : EnvNativeCode.invalid,
          flags: flags,
          fired: fired,
          value: null,
        );
      }
      // Copy out of native memory; the native buffer is wiped by dsi_env_buf_free.
      final value = Uint8List.fromList(out.asTypedList(code));
      return (code: code, flags: flags, fired: fired, value: value);
    } finally {
      dsi_env_buf_free(out, cap);
      dsi_env_buf_free(meta, 8);
      dsi_env_buf_free(namePtr, nameBytes.length);
    }
  }

  @override
  void close() {
    try {
      dsi_env_close();
    } on ArgumentError {
      // Not available; nothing to close.
    }
  }

  @override
  ({int code, Uint8List? request}) remoteBegin() {
    final out = dsi_env_buf_new(envNativeRequestSize);
    try {
      final code = dsi_env_remote_begin(out, envNativeRequestSize);
      if (code != envNativeRequestSize) {
        return (code: code < 0 ? code : EnvNativeCode.invalid, request: null);
      }
      return (
        code: EnvNativeCode.ok,
        request: Uint8List.fromList(out.asTypedList(code)),
      );
    } finally {
      dsi_env_buf_free(out, envNativeRequestSize);
    }
  }

  @override
  ({int code, int fired}) remoteOpen(
    int guardMask,
    Uint8List binding,
    Uint8List response,
  ) {
    final fired = dsi_env_buf_new(4);
    final bind = dsi_env_buf_new(binding.length);
    final resp = dsi_env_buf_new(response.length);
    try {
      bind.asTypedList(binding.length).setAll(0, binding);
      resp.asTypedList(response.length).setAll(0, response);
      final code = dsi_env_remote_open(
        guardMask,
        bind,
        binding.length,
        resp,
        response.length,
        fired.cast<Uint32>(),
      );
      return (code: code, fired: fired.cast<Uint32>().value);
    } finally {
      dsi_env_buf_free(resp, response.length);
      dsi_env_buf_free(bind, binding.length);
      dsi_env_buf_free(fired, 4);
    }
  }

  @override
  int unlock(int seconds) => dsi_env_unlock(seconds);

  @override
  int checkSignals(int mask) {
    try {
      return dsi_env_signals(mask);
    } on ArgumentError {
      return 0;
    }
  }

  @override
  int refreshApply(Uint8List response) {
    final resp = dsi_env_buf_new(response.length);
    try {
      resp.asTypedList(response.length).setAll(0, response);
      return dsi_env_refresh_apply(resp, response.length);
    } finally {
      dsi_env_buf_free(resp, response.length);
    }
  }
}

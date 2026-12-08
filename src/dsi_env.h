// Encrypted env config for device_safety_info.
//
// The build hook encrypts the app's env file into a generated C file that is linked into this
// library; these functions decrypt one entry at a time. Values never exist as plain text in the
// app package. See lib/src/features/env/build/secure_bundle.dart for the format.
#ifndef DSI_ENV_H_
#define DSI_ENV_H_

#include <stdint.h>

#include "dsi.h"

#ifdef __cplusplus
extern "C" {
#endif

// Results (negative) of dsi_env_open / dsi_env_get.
#define DSI_ENV_OK 0
// The app didn't configure secure env (no hooks.user_defines.device_safety_info.secure_env).
#define DSI_ENV_NOT_CONFIGURED (-1)
// A guard check fired; `fired_out` has the DSI_* bits. The key is wiped.
#define DSI_ENV_GUARD_REFUSED (-2)
// Authentication failed: wrong binding, modified data, or a tampered library.
#define DSI_ENV_INTEGRITY (-3)
// No entry with that name.
#define DSI_ENV_NOT_FOUND (-4)
// dsi_env_open hasn't succeeded (or the env was closed).
#define DSI_ENV_NOT_OPEN (-5)
// A null pointer or oversized argument.
#define DSI_ENV_INVALID (-6)
// This build needs the server: use dsi_env_remote_begin / dsi_env_remote_open.
#define DSI_ENV_REMOTE_REQUIRED (-7)
// A refresh bundle's signature is wrong (or the build has no refresh key).
#define DSI_ENV_SIGNATURE (-8)
// A refresh bundle is expired, or not newer than the one applied.
#define DSI_ENV_STALE (-9)
// No pending request: call dsi_env_remote_begin first (each response is single-use).
#define DSI_ENV_NO_SESSION (-10)
// The entry needs the user's biometrics: prompt, then dsi_env_unlock, then read again.
#define DSI_ENV_LOCKED (-11)

// dsi_env_info bits.
#define DSI_ENV_INFO_CONFIGURED (1u << 0)
#define DSI_ENV_INFO_BOUND (1u << 1)
#define DSI_ENV_INFO_OPEN (1u << 2)
// The key is released by a server (remote tier).
#define DSI_ENV_INFO_REMOTE (1u << 3)
// The build accepts signed refresh bundles.
#define DSI_ENV_INFO_REFRESH (1u << 4)
// A refresh bundle is applied and not expired.
#define DSI_ENV_INFO_REFRESHED (1u << 5)

// Sizes of the remote protocol messages (see lib/src/features/env/remote/env_protocol.dart).
#define DSI_ENV_REQUEST_SIZE 112u
#define DSI_ENV_KEY_RESPONSE_SIZE 92u

// Entry flags reported by dsi_env_get.
#define DSI_ENV_FLAG_SECRET (1u << 0)
#define DSI_ENV_FLAG_BIOMETRIC (1u << 1)

// Checks re-run before each secret read: fast ones only (no port probe, no libc compare).
#define DSI_ENV_FAST_GUARD \
  (DSI_DEBUGGER | DSI_FRIDA_MAPS | DSI_DYLD_INJECTION | DSI_FRIDA_THREADS)

// Runs the guard checks in `guard_mask` (plus the minimum chosen at build time; it can't be
// lowered from Dart), then derives the key using `binding` (the application id when the build
// is bound to one, else empty) and verifies it. Blocking like dsi_collect_signals; call it off
// the UI thread. `fired_out` may be null.
DSI_EXPORT int32_t dsi_env_open(uint32_t guard_mask, const uint8_t* binding,
                                uint32_t binding_len, uint32_t* fired_out);

// Decrypts the entry `name` into `out`. Returns its length. When the length is greater than
// `cap`, nothing is decrypted: call again with a buffer of that size. Secret entries re-run the
// fast guard checks first. `flags_out` (may be null) receives DSI_ENV_FLAG_* bits.
DSI_EXPORT int32_t dsi_env_get(const uint8_t* name, uint32_t name_len, uint8_t* out,
                               uint32_t cap, uint32_t* flags_out, uint32_t* fired_out);

// Wipes the key and any refreshed values. dsi_env_get then returns DSI_ENV_NOT_OPEN.
DSI_EXPORT void dsi_env_close(void);

// Remote tier. Starts a request: makes a single-use X25519 key pair and writes the request
// (DSI_ENV_REQUEST_SIZE bytes: magic, build id, wrapped server part, public key) to `out`.
// Send it, with an attestation token over it, to your server. Returns the size or an error.
DSI_EXPORT int32_t dsi_env_remote_begin(uint8_t* out, uint32_t cap);

// Runs the guard, opens the server's key response (DSI_ENV_KEY_RESPONSE_SIZE bytes) with the
// pending request's private key (then wiped), and opens the bundle as dsi_env_open does.
DSI_EXPORT int32_t dsi_env_remote_open(uint32_t guard_mask, const uint8_t* binding,
                                       uint32_t binding_len, const uint8_t* response,
                                       uint32_t response_len, uint32_t* fired_out);

// Applies a signed refresh bundle answering the pending request: checks the Ed25519 signature
// with the public key compiled in at build time, decrypts it, and requires a version newer
// than the applied one and no expiry. Refreshed values then take precedence in dsi_env_get.
// Returns the number of values or an error. The env must be open.
DSI_EXPORT int32_t dsi_env_refresh_apply(const uint8_t* response, uint32_t response_len);

// After a successful biometric prompt: lets the next read of one biometric entry through within
// `seconds` (at most 60). Single use; a new prompt is needed for the next read. This is a
// user-presence gate; on a compromised device rely on the guard and the server tiers.
DSI_EXPORT int32_t dsi_env_unlock(uint32_t seconds);

// Runs the guard checks in `mask` (as dsi_collect_signals) and, when one fires while the env
// is open with it in its guard, wipes the key: the continuous guard.
DSI_EXPORT uint32_t dsi_env_signals(uint32_t mask);

// DSI_ENV_INFO_* bits.
DSI_EXPORT uint32_t dsi_env_info(void);

// A zeroed buffer for passing data across FFI, and its release (wipes before freeing), so Dart
// doesn't need an allocator package.
DSI_EXPORT uint8_t* dsi_env_buf_new(uint32_t size);
DSI_EXPORT void dsi_env_buf_free(uint8_t* buf, uint32_t size);

#ifdef __cplusplus
}
#endif

#endif  // DSI_ENV_H_

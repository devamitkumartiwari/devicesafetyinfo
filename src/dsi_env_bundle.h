// Internal: the layout of the generated bundle (dsi_env.g.c, written by the build hook into
// its output directory). Not exported from the library.
#ifndef DSI_ENV_BUNDLE_H_
#define DSI_ENV_BUNDLE_H_

#include <stdint.h>

#if defined(__GNUC__) || defined(__clang__)
#define DSI_ENV_UNUSED __attribute__((unused))
#else
#define DSI_ENV_UNUSED
#endif

typedef struct {
  uint8_t tag[16];
  uint8_t nonce[12];
  uint8_t mac[16];
  uint32_t flags;
  uint32_t len;
  const uint8_t* ct;
} dsi_env_entry;

#define DSI_ENV_FORMAT 1u
#define DSI_ENV_ENTRY_MANIFEST (1u << 1)
#define DSI_ENV_ENTRY_BIOMETRIC (1u << 3)

void dsi_env_g_master(uint8_t out[32]);
extern const dsi_env_entry dsi_env_g_entries[];
extern const uint32_t dsi_env_g_count;
extern const uint8_t dsi_env_g_build_id[16];
extern const uint32_t dsi_env_g_guard_mask;
extern const uint32_t dsi_env_g_bound;
// Remote tier: the server part, wrapped with the server's key-encryption key.
extern const uint32_t dsi_env_g_remote;
extern const uint8_t dsi_env_g_wrapped[60];
// Signed refresh: the server's Ed25519 public key.
extern const uint32_t dsi_env_g_has_refresh_pk;
extern const uint8_t dsi_env_g_refresh_pk[32];
// Whether the key includes the hash of the code section (dsi_env_section.h).
extern const uint32_t dsi_env_g_code_bound;
// Whether the key includes the app's signer (dsi_env_signer.h).
extern const uint32_t dsi_env_g_signer_bound;

#endif  // DSI_ENV_BUNDLE_H_

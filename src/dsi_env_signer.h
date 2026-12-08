// Internal: who signed the running app (see dsi_env_signer.c). Not exported.
#ifndef DSI_ENV_SIGNER_H_
#define DSI_ENV_SIGNER_H_

#include <stddef.h>
#include <stdint.h>

// Reads `len` bytes at `offset` into `out`; 0 on success.
typedef int (*dsi_env_read_at)(void* ctx, uint64_t offset, uint8_t* out, uint32_t len);

void dsi_sha256(const uint8_t* data, size_t len, uint8_t out[32]);

// SHA-256 of the first v3 (else v2) signer certificate of an APK. 0 on success.
int dsi_env_apk_signer(dsi_env_read_at read_at, void* ctx, uint64_t file_size, uint8_t out[32]);

// The team id in a code signature SuperBlob, as a C string in `out`. Returns its length or -1.
int dsi_env_team_id(const uint8_t* blob, size_t len, char* out, size_t cap);

// The running app's signer: 32 bytes (Android) or the team id (iOS). Returns its length or -1.
int dsi_env_signer(uint8_t* out, uint32_t cap);

#endif  // DSI_ENV_SIGNER_H_

// Runtime of the encrypted env config. Linked only when the app configures secure env;
// otherwise dsi_env_stub.c provides the same symbols. Format and protocol:
// lib/src/features/env/build/secure_bundle.dart and lib/src/features/env/remote/env_protocol.dart.
#include "dsi_env.h"

#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "dsi_env_bundle.h"
#include "dsi_env_signer.h"
#include "third_party/monocypher/monocypher-ed25519.h"
#include "third_party/monocypher/monocypher.h"

// Bounds of the hashed code section (this file, Monocypher, the guard checks and the generated
// master-key code). Declared before the section pragma takes effect.
#if defined(__clang__) && defined(__APPLE__)
extern const uint8_t dsi_env_code_start __asm("section$start$__TEXT$__dsienv");
extern const uint8_t dsi_env_code_end __asm("section$end$__TEXT$__dsienv");
#define DSI_ENV_CODE_START (&dsi_env_code_start)
#define DSI_ENV_CODE_END (&dsi_env_code_end)
#elif defined(__clang__)
extern const uint8_t __start_dsienv_text[] __attribute__((visibility("hidden")));
extern const uint8_t __stop_dsienv_text[] __attribute__((visibility("hidden")));
#define DSI_ENV_CODE_START (__start_dsienv_text)
#define DSI_ENV_CODE_END (__stop_dsienv_text)
#endif

#include "dsi_env_section.h"

static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static uint8_t g_key[32];
static int g_open = 0;
static uint32_t g_guard = 0;

// The pending remote request's X25519 key pair (single use).
static uint8_t g_eph_sk[32];
static uint8_t g_eph_pk[32];
static int g_eph = 0;

// Values from the applied refresh bundle.
typedef struct {
  uint8_t* name;
  uint32_t name_len;
  uint8_t* value;
  uint32_t value_len;
  uint32_t flags;
} refreshed_entry;
static refreshed_entry* g_rt = NULL;
static uint32_t g_rt_count = 0;
static uint32_t g_rt_version = 0;
static uint64_t g_rt_expires = 0;
static uint8_t* g_rt_manifest = NULL;
static uint32_t g_rt_manifest_len = 0;

// Biometric unlock: one read allowed until this monotonic time (seconds); 0 = locked.
static uint64_t g_unlock_until = 0;

static uint64_t now_monotonic(void) {
  struct timespec ts;
  if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return UINT64_MAX;
  return (uint64_t)ts.tv_sec;
}

static const uint8_t k_domain[10] = {'d', 's', 'i', '.', 'e', 'n', 'v', '.', 'v', '1'};
static const uint8_t k_name_prefix[5] = {'n', 'a', 'm', 'e', 0};
static const uint8_t k_aad_prefix[6] = {'D', 'S', 'I', 'E', 'N', 'V'};
static const uint8_t k_manifest[5] = {0, 'k', 'e', 'y', 's'};
static const uint8_t k_rt_manifest[6] = {0, 'r', 'k', 'e', 'y', 's'};
static const uint8_t k_req_magic[4] = {'D', 'S', 'R', '1'};
static const uint8_t k_key_label[8] = {'D', 'S', 'R', '1', '-', 'K', 'E', 'Y'};
static const uint8_t k_refresh_label[12] = {'D', 'S', 'R', '1', '-', 'R',
                                            'E', 'F', 'R', 'E', 'S', 'H'};
static const uint8_t k_payload_magic[4] = {'D', 'S', 'R', 'P'};

static void random_bytes(uint8_t* out, size_t n) { arc4random_buf(out, n); }

static void wipe_eph_locked(void) {
  crypto_wipe(g_eph_sk, sizeof g_eph_sk);
  crypto_wipe(g_eph_pk, sizeof g_eph_pk);
  g_eph = 0;
}

static void free_refresh_locked(void) {
  for (uint32_t i = 0; i < g_rt_count; i++) {
    crypto_wipe(g_rt[i].name, g_rt[i].name_len);
    crypto_wipe(g_rt[i].value, g_rt[i].value_len);
    free(g_rt[i].name);
    free(g_rt[i].value);
  }
  free(g_rt);
  if (g_rt_manifest) {
    crypto_wipe(g_rt_manifest, g_rt_manifest_len);
    free(g_rt_manifest);
  }
  g_rt = NULL;
  g_rt_count = 0;
  g_rt_manifest = NULL;
  g_rt_manifest_len = 0;
}

static void close_locked(void) {
  crypto_wipe(g_key, sizeof g_key);
  g_open = 0;
  g_guard = 0;
  g_unlock_until = 0;
  free_refresh_locked();
  g_rt_version = 0;
  g_rt_expires = 0;
}

// BLAKE2b-256 of the code section as it is in memory. A patched or inline-hooked function
// changes it, and with it the key (when the build is code-bound). Returns -1 when the section
// isn't available (non-clang build).
static int code_hash(uint8_t out[32]) {
#if defined(DSI_ENV_CODE_START)
  const uint8_t* start = DSI_ENV_CODE_START;
  const uint8_t* end = DSI_ENV_CODE_END;
  if (end <= start) return -1;
  crypto_blake2b(out, 32, start, (size_t)(end - start));
  return 0;
#else
  (void)out;
  return -1;
#endif
}

static void derive_key(uint8_t key[32], const uint8_t* binding, uint32_t binding_len,
                       const uint8_t* server_part) {
  uint8_t master[32];
  // A code-bound build without a readable section hashes zeros: a key that can't be right.
  uint8_t code[32] = {0};
  if (dsi_env_g_code_bound && code_hash(code) != 0) crypto_wipe(code, sizeof code);
  crypto_blake2b_ctx ctx;
  dsi_env_g_master(master);
  crypto_blake2b_keyed_init(&ctx, 32, master, sizeof master);
  crypto_blake2b_update(&ctx, k_domain, sizeof k_domain);
  crypto_blake2b_update(&ctx, dsi_env_g_build_id, 16);
  if (binding_len > 0) crypto_blake2b_update(&ctx, binding, binding_len);
  if (dsi_env_g_signer_bound) {
    // Read here, not passed in: a re-signed app gets its own signer and the wrong key.
    uint8_t signer[1 + 64];
    const int n = dsi_env_signer(signer + 1, 64);
    signer[0] = (uint8_t)(n > 0 ? n : 0);
    crypto_blake2b_update(&ctx, signer, n > 0 ? (size_t)n + 1 : 1);
    crypto_wipe(signer, sizeof signer);
  }
  if (server_part != NULL) crypto_blake2b_update(&ctx, server_part, 32);
  if (dsi_env_g_code_bound) crypto_blake2b_update(&ctx, code, sizeof code);
  crypto_blake2b_final(&ctx, key);
  crypto_wipe(master, sizeof master);
  crypto_wipe(code, sizeof code);
  crypto_wipe(&ctx, sizeof ctx);
}

static void name_tag(const uint8_t key[32], const uint8_t* name, uint32_t len, uint8_t tag[16]) {
  crypto_blake2b_ctx ctx;
  crypto_blake2b_keyed_init(&ctx, 16, key, 32);
  crypto_blake2b_update(&ctx, k_name_prefix, sizeof k_name_prefix);
  crypto_blake2b_update(&ctx, name, len);
  crypto_blake2b_final(&ctx, tag);
  crypto_wipe(&ctx, sizeof ctx);
}

// Scans every entry so the time taken doesn't depend on where (or whether) the name matches.
static const dsi_env_entry* find(const uint8_t tag[16]) {
  const dsi_env_entry* found = NULL;
  for (uint32_t i = 0; i < dsi_env_g_count; i++) {
    if (crypto_verify16(dsi_env_g_entries[i].tag, tag) == 0) found = &dsi_env_g_entries[i];
  }
  return found;
}

static int decrypt(const dsi_env_entry* e, const uint8_t key[32], uint8_t* out) {
  uint8_t ad[sizeof k_aad_prefix + 1 + 16 + 16 + 1];
  size_t n = 0;
  memcpy(ad + n, k_aad_prefix, sizeof k_aad_prefix);
  n += sizeof k_aad_prefix;
  ad[n++] = (uint8_t)DSI_ENV_FORMAT;
  memcpy(ad + n, dsi_env_g_build_id, 16);
  n += 16;
  memcpy(ad + n, e->tag, 16);
  n += 16;
  ad[n++] = (uint8_t)e->flags;

  crypto_aead_ctx ctx;
  crypto_aead_init_ietf(&ctx, key, e->nonce);
  int r = crypto_aead_read(&ctx, out, e->mac, ad, sizeof ad, e->ct, e->len);
  crypto_wipe(&ctx, sizeof ctx);
  return r;
}

static int is_zero32(const uint8_t b[32]) {
  uint8_t acc = 0;
  for (int i = 0; i < 32; i++) acc |= b[i];
  return acc == 0;
}

// Session key for a server response: BLAKE2b(key: X25519 shared, label ‖ eph_pk ‖ server_pk ‖
// build id). Returns -1 for a low-order server key (all-zero shared secret).
static int session_key(const uint8_t* label, size_t label_len, const uint8_t server_pk[32],
                       uint8_t key[32]) {
  uint8_t shared[32];
  crypto_x25519(shared, g_eph_sk, server_pk);
  if (is_zero32(shared)) {
    crypto_wipe(shared, sizeof shared);
    return -1;
  }
  crypto_blake2b_ctx ctx;
  crypto_blake2b_keyed_init(&ctx, 32, shared, sizeof shared);
  crypto_blake2b_update(&ctx, label, label_len);
  crypto_blake2b_update(&ctx, g_eph_pk, 32);
  crypto_blake2b_update(&ctx, server_pk, 32);
  crypto_blake2b_update(&ctx, dsi_env_g_build_id, 16);
  crypto_blake2b_final(&ctx, key);
  crypto_wipe(shared, sizeof shared);
  crypto_wipe(&ctx, sizeof ctx);
  return 0;
}

static int32_t open_locked(uint32_t guard_mask, const uint8_t* binding, uint32_t binding_len,
                           const uint8_t* server_part, uint32_t* fired_out) {
  close_locked();
  // The build-time minimum can't be lowered from Dart.
  const uint32_t mask = guard_mask | dsi_env_g_guard_mask;
  const uint32_t fired = mask ? (dsi_collect_signals(mask) & mask) : 0;
  if (fired_out) *fired_out = fired;
  if (fired) return DSI_ENV_GUARD_REFUSED;

  uint8_t key[32];
  uint8_t tag[16];
  derive_key(key, binding, binding_len, server_part);
  name_tag(key, k_manifest, sizeof k_manifest, tag);
  const dsi_env_entry* manifest = find(tag);
  int32_t result = DSI_ENV_INTEGRITY;
  if (manifest != NULL && (manifest->flags & DSI_ENV_ENTRY_MANIFEST)) {
    uint8_t* scratch = (uint8_t*)calloc(manifest->len ? manifest->len : 1, 1);
    if (scratch != NULL) {
      if (decrypt(manifest, key, scratch) == 0) {
        memcpy(g_key, key, sizeof g_key);
        g_open = 1;
        g_guard = mask;
        result = DSI_ENV_OK;
      }
      crypto_wipe(scratch, manifest->len);
      free(scratch);
    }
  }
  crypto_wipe(key, sizeof key);
  crypto_wipe(tag, sizeof tag);
  return result;
}

int32_t dsi_env_open(uint32_t guard_mask, const uint8_t* binding, uint32_t binding_len,
                     uint32_t* fired_out) {
  if (fired_out) *fired_out = 0;
  if (dsi_env_g_count == 0) return DSI_ENV_NOT_CONFIGURED;
  if (dsi_env_g_remote) return DSI_ENV_REMOTE_REQUIRED;
  if ((binding_len > 0 && binding == NULL) || binding_len > 4096) return DSI_ENV_INVALID;
  pthread_mutex_lock(&g_lock);
  int32_t r = open_locked(guard_mask, binding, binding_len, NULL, fired_out);
  pthread_mutex_unlock(&g_lock);
  return r;
}

int32_t dsi_env_remote_begin(uint8_t* out, uint32_t cap) {
  if (dsi_env_g_count == 0) return DSI_ENV_NOT_CONFIGURED;
  // Used both to fetch the key (remote tier) and to fetch a refresh bundle.
  if (!dsi_env_g_remote && !dsi_env_g_has_refresh_pk) return DSI_ENV_INVALID;
  if (out == NULL || cap < DSI_ENV_REQUEST_SIZE) return (int32_t)DSI_ENV_REQUEST_SIZE;
  pthread_mutex_lock(&g_lock);
  random_bytes(g_eph_sk, sizeof g_eph_sk);
  crypto_x25519_public_key(g_eph_pk, g_eph_sk);
  g_eph = 1;
  size_t n = 0;
  memcpy(out + n, k_req_magic, 4);
  n += 4;
  memcpy(out + n, dsi_env_g_build_id, 16);
  n += 16;
  memcpy(out + n, dsi_env_g_wrapped, 60);
  n += 60;
  memcpy(out + n, g_eph_pk, 32);
  n += 32;
  pthread_mutex_unlock(&g_lock);
  return (int32_t)n;
}

int32_t dsi_env_remote_open(uint32_t guard_mask, const uint8_t* binding, uint32_t binding_len,
                            const uint8_t* response, uint32_t response_len,
                            uint32_t* fired_out) {
  if (fired_out) *fired_out = 0;
  if (dsi_env_g_count == 0) return DSI_ENV_NOT_CONFIGURED;
  if (!dsi_env_g_remote) return DSI_ENV_INVALID;
  if ((binding_len > 0 && binding == NULL) || binding_len > 4096) return DSI_ENV_INVALID;
  if (response == NULL || response_len != DSI_ENV_KEY_RESPONSE_SIZE) return DSI_ENV_INVALID;
  pthread_mutex_lock(&g_lock);
  if (!g_eph) {
    pthread_mutex_unlock(&g_lock);
    return DSI_ENV_NO_SESSION;
  }
  // Guard before touching the server's answer.
  const uint32_t mask = guard_mask | dsi_env_g_guard_mask;
  const uint32_t fired = mask ? (dsi_collect_signals(mask) & mask) : 0;
  if (fired) {
    if (fired_out) *fired_out = fired;
    wipe_eph_locked();
    close_locked();
    pthread_mutex_unlock(&g_lock);
    return DSI_ENV_GUARD_REFUSED;
  }
  const uint8_t* server_pk = response;
  const uint8_t* nonce = response + 32;
  const uint8_t* ct = response + 44;
  const uint8_t* mac = response + 76;
  uint8_t key[32], server_part[32];
  uint8_t ad[sizeof k_key_label + 16];
  memcpy(ad, k_key_label, sizeof k_key_label);
  memcpy(ad + sizeof k_key_label, dsi_env_g_build_id, 16);
  int32_t result = DSI_ENV_INTEGRITY;
  if (session_key(k_key_label, sizeof k_key_label, server_pk, key) == 0) {
    crypto_aead_ctx ctx;
    crypto_aead_init_ietf(&ctx, key, nonce);
    if (crypto_aead_read(&ctx, server_part, mac, ad, sizeof ad, ct, 32) == 0) {
      result = open_locked(guard_mask, binding, binding_len, server_part, fired_out);
    }
    crypto_wipe(&ctx, sizeof ctx);
  }
  // A forged or mismatched response fails closed: whatever was open is wiped too.
  if (result != DSI_ENV_OK) close_locked();
  wipe_eph_locked();
  crypto_wipe(key, sizeof key);
  crypto_wipe(server_part, sizeof server_part);
  pthread_mutex_unlock(&g_lock);
  return result;
}

static uint32_t be32(const uint8_t* p) {
  return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | p[3];
}

// Parses a refresh payload into a new table. Returns the entry count or an error.
static int32_t install_payload_locked(const uint8_t* p, uint32_t len) {
  if (len < 18 || memcmp(p, k_payload_magic, 4) != 0) return DSI_ENV_INTEGRITY;
  const uint32_t version = be32(p + 4);
  const uint64_t expires = ((uint64_t)be32(p + 8) << 32) | be32(p + 12);
  const uint32_t count = ((uint32_t)p[16] << 8) | p[17];
  if (version <= g_rt_version) return DSI_ENV_STALE;
  if (expires != 0 && expires <= (uint64_t)time(NULL)) return DSI_ENV_STALE;

  refreshed_entry* table = (refreshed_entry*)calloc(count ? count : 1, sizeof *table);
  if (table == NULL) return DSI_ENV_INVALID;
  uint32_t manifest_len = 0;
  uint32_t off = 18;
  uint32_t i = 0;
  int ok = 1;
  for (; i < count && ok; i++) {
    if (off + 3 > len) { ok = 0; break; }
    const uint32_t flags = p[off];
    const uint32_t name_len = ((uint32_t)p[off + 1] << 8) | p[off + 2];
    off += 3;
    if (name_len == 0 || name_len > 1024 || off + name_len + 4 > len) { ok = 0; break; }
    const uint8_t* name = p + off;
    off += name_len;
    const uint32_t value_len = be32(p + off);
    off += 4;
    if (value_len > (1u << 20) || off + value_len > len) { ok = 0; break; }
    table[i].name = (uint8_t*)malloc(name_len);
    table[i].value = (uint8_t*)malloc(value_len ? value_len : 1);
    if (!table[i].name || !table[i].value) { ok = 0; i++; break; }
    memcpy(table[i].name, name, name_len);
    memcpy(table[i].value, p + off, value_len);
    table[i].name_len = name_len;
    table[i].value_len = value_len;
    table[i].flags = flags & (DSI_ENV_FLAG_SECRET | DSI_ENV_ENTRY_BIOMETRIC);
    off += value_len;
    manifest_len += name_len + 3;
  }
  if (!ok || off != len) {
    for (uint32_t k = 0; k < i && k < count; k++) {
      if (table[k].value) crypto_wipe(table[k].value, table[k].value_len);
      free(table[k].name);
      free(table[k].value);
    }
    free(table);
    return DSI_ENV_INTEGRITY;
  }
  // "s:NAME\n" / "p:NAME\n" lines, like the bundle's own manifest.
  uint8_t* manifest = (uint8_t*)malloc(manifest_len ? manifest_len : 1);
  if (manifest == NULL) {
    free(table);
    return DSI_ENV_INVALID;
  }
  uint32_t m = 0;
  for (uint32_t k = 0; k < count; k++) {
    manifest[m++] = (table[k].flags & DSI_ENV_ENTRY_BIOMETRIC) ? 'b'
                    : (table[k].flags & DSI_ENV_FLAG_SECRET)   ? 's'
                                                               : 'p';
    manifest[m++] = ':';
    memcpy(manifest + m, table[k].name, table[k].name_len);
    m += table[k].name_len;
    manifest[m++] = '\n';
  }
  free_refresh_locked();
  g_rt = table;
  g_rt_count = count;
  g_rt_version = version;
  g_rt_expires = expires;
  g_rt_manifest = manifest;
  g_rt_manifest_len = manifest_len;
  return (int32_t)count;
}

int32_t dsi_env_refresh_apply(const uint8_t* response, uint32_t response_len) {
  if (dsi_env_g_count == 0) return DSI_ENV_NOT_CONFIGURED;
  if (!dsi_env_g_has_refresh_pk) return DSI_ENV_SIGNATURE;
  if (response == NULL || response_len < 32 + 12 + 64 + 16 + 18 || response_len > (8u << 20)) {
    return DSI_ENV_INVALID;
  }
  pthread_mutex_lock(&g_lock);
  if (!g_open) {
    pthread_mutex_unlock(&g_lock);
    return DSI_ENV_NOT_OPEN;
  }
  if (!g_eph) {
    pthread_mutex_unlock(&g_lock);
    return DSI_ENV_NO_SESSION;
  }
  const uint8_t* server_pk = response;
  const uint8_t* nonce = response + 32;
  const uint8_t* sig = response + 44;
  const uint8_t* mac = response + 108;
  const uint8_t* ct = response + 124;
  const uint32_t ct_len = response_len - 124;

  // Signed: label ‖ build id ‖ our request key ‖ server key ‖ nonce ‖ mac ‖ ciphertext. The
  // request key makes every answer single-use: an old bundle can't be replayed later.
  const size_t msg_len = sizeof k_refresh_label + 16 + 32 + 32 + 12 + 16 + ct_len;
  uint8_t* msg = (uint8_t*)malloc(msg_len);
  uint8_t* plain = (uint8_t*)malloc(ct_len ? ct_len : 1);
  int32_t result = DSI_ENV_INVALID;
  if (msg != NULL && plain != NULL) {
    size_t n = 0;
    memcpy(msg + n, k_refresh_label, sizeof k_refresh_label);
    n += sizeof k_refresh_label;
    memcpy(msg + n, dsi_env_g_build_id, 16);
    n += 16;
    memcpy(msg + n, g_eph_pk, 32);
    n += 32;
    memcpy(msg + n, server_pk, 32);
    n += 32;
    memcpy(msg + n, nonce, 12);
    n += 12;
    memcpy(msg + n, mac, 16);
    n += 16;
    memcpy(msg + n, ct, ct_len);
    if (crypto_ed25519_check(sig, dsi_env_g_refresh_pk, msg, msg_len) != 0) {
      result = DSI_ENV_SIGNATURE;
    } else {
      uint8_t key[32];
      uint8_t ad[sizeof k_refresh_label + 16];
      memcpy(ad, k_refresh_label, sizeof k_refresh_label);
      memcpy(ad + sizeof k_refresh_label, dsi_env_g_build_id, 16);
      result = DSI_ENV_INTEGRITY;
      if (session_key(k_refresh_label, sizeof k_refresh_label, server_pk, key) == 0) {
        crypto_aead_ctx ctx;
        crypto_aead_init_ietf(&ctx, key, nonce);
        if (crypto_aead_read(&ctx, plain, mac, ad, sizeof ad, ct, ct_len) == 0) {
          result = install_payload_locked(plain, ct_len);
        }
        crypto_wipe(&ctx, sizeof ctx);
      }
      crypto_wipe(key, sizeof key);
    }
  }
  wipe_eph_locked();
  if (plain) {
    crypto_wipe(plain, ct_len);
    free(plain);
  }
  free(msg);
  pthread_mutex_unlock(&g_lock);
  return result;
}

static const refreshed_entry* find_refreshed_locked(const uint8_t* name, uint32_t len) {
  if (g_rt_expires != 0 && g_rt_expires <= (uint64_t)time(NULL)) return NULL;
  for (uint32_t i = 0; i < g_rt_count; i++) {
    if (g_rt[i].name_len == len && memcmp(g_rt[i].name, name, len) == 0) return &g_rt[i];
  }
  return NULL;
}

// Entry flags as dsi_env_get reports them.
static uint32_t public_flags(uint32_t entry_flags) {
  uint32_t f = entry_flags & DSI_ENV_FLAG_SECRET;
  if (entry_flags & DSI_ENV_ENTRY_BIOMETRIC) f |= DSI_ENV_FLAG_SECRET | DSI_ENV_FLAG_BIOMETRIC;
  return f;
}

// Consumes the biometric unlock; DSI_ENV_LOCKED when there is none.
static int32_t biometric_gate_locked(void) {
  const uint64_t until = g_unlock_until;
  g_unlock_until = 0;
  if (until == 0 || now_monotonic() > until) return DSI_ENV_LOCKED;
  return DSI_ENV_OK;
}

// Re-runs the fast guard before a secret read; on a hit, wipes everything.
static int32_t secret_guard_locked(uint32_t* fired_out) {
  if (!(g_guard & DSI_ENV_FAST_GUARD)) return DSI_ENV_OK;
  const uint32_t fast = g_guard & DSI_ENV_FAST_GUARD;
  const uint32_t fired = dsi_collect_signals(fast) & fast;
  if (!fired) return DSI_ENV_OK;
  if (fired_out) *fired_out = fired;
  close_locked();
  return DSI_ENV_GUARD_REFUSED;
}

int32_t dsi_env_get(const uint8_t* name, uint32_t name_len, uint8_t* out, uint32_t cap,
                    uint32_t* flags_out, uint32_t* fired_out) {
  if (flags_out) *flags_out = 0;
  if (fired_out) *fired_out = 0;
  if (name == NULL || name_len == 0 || name_len > 1024) return DSI_ENV_INVALID;
  pthread_mutex_lock(&g_lock);
  if (!g_open) {
    pthread_mutex_unlock(&g_lock);
    return DSI_ENV_NOT_OPEN;
  }

  // The refreshed-keys manifest.
  if (name_len == sizeof k_rt_manifest && memcmp(name, k_rt_manifest, name_len) == 0) {
    const int live = g_rt_count > 0 && !(g_rt_expires != 0 && g_rt_expires <= (uint64_t)time(NULL));
    const uint32_t len = live ? g_rt_manifest_len : 0;
    if (len <= cap && out != NULL && len > 0) memcpy(out, g_rt_manifest, len);
    pthread_mutex_unlock(&g_lock);
    return (int32_t)len;
  }

  // Refreshed values take precedence over the built-in bundle.
  const refreshed_entry* r = find_refreshed_locked(name, name_len);
  if (r != NULL) {
    if (flags_out) *flags_out = public_flags(r->flags);
    const uint32_t len = r->value_len;
    // Size queries don't consume the biometric unlock.
    if (len > cap || out == NULL) {
      pthread_mutex_unlock(&g_lock);
      return (int32_t)len;
    }
    if (r->flags & (DSI_ENV_FLAG_SECRET | DSI_ENV_ENTRY_BIOMETRIC)) {
      int32_t g = secret_guard_locked(fired_out);
      if (g == DSI_ENV_OK && (r->flags & DSI_ENV_ENTRY_BIOMETRIC)) g = biometric_gate_locked();
      if (g != DSI_ENV_OK) {
        pthread_mutex_unlock(&g_lock);
        return g;
      }
    }
    memcpy(out, r->value, len);
    pthread_mutex_unlock(&g_lock);
    return (int32_t)len;
  }

  uint8_t tag[16];
  name_tag(g_key, name, name_len, tag);
  const dsi_env_entry* e = find(tag);
  crypto_wipe(tag, sizeof tag);
  if (e == NULL) {
    pthread_mutex_unlock(&g_lock);
    return DSI_ENV_NOT_FOUND;
  }
  if (flags_out) *flags_out = public_flags(e->flags);
  if (e->len > cap || out == NULL) {
    pthread_mutex_unlock(&g_lock);
    return (int32_t)e->len;
  }
  if (e->flags & (DSI_ENV_FLAG_SECRET | DSI_ENV_ENTRY_BIOMETRIC)) {
    int32_t g = secret_guard_locked(fired_out);
    if (g == DSI_ENV_OK && (e->flags & DSI_ENV_ENTRY_BIOMETRIC)) g = biometric_gate_locked();
    if (g != DSI_ENV_OK) {
      pthread_mutex_unlock(&g_lock);
      return g;
    }
  }
  int32_t result = (int32_t)e->len;
  if (decrypt(e, g_key, out) != 0) {
    crypto_wipe(out, e->len);
    result = DSI_ENV_INTEGRITY;
  }
  pthread_mutex_unlock(&g_lock);
  return result;
}

void dsi_env_close(void) {
  pthread_mutex_lock(&g_lock);
  close_locked();
  wipe_eph_locked();
  pthread_mutex_unlock(&g_lock);
}

int32_t dsi_env_unlock(uint32_t seconds) {
  if (seconds == 0) seconds = 1;
  if (seconds > 60) seconds = 60;
  pthread_mutex_lock(&g_lock);
  if (!g_open) {
    pthread_mutex_unlock(&g_lock);
    return DSI_ENV_NOT_OPEN;
  }
  g_unlock_until = now_monotonic() + seconds;
  pthread_mutex_unlock(&g_lock);
  return DSI_ENV_OK;
}

uint32_t dsi_env_signals(uint32_t mask) {
  const uint32_t fired = dsi_collect_signals(mask) & mask;
  if (fired) {
    pthread_mutex_lock(&g_lock);
    if (g_open && (fired & g_guard)) close_locked();
    pthread_mutex_unlock(&g_lock);
  }
  return fired;
}

uint32_t dsi_env_info(void) {
  uint32_t info = 0;
  if (dsi_env_g_count > 0) info |= DSI_ENV_INFO_CONFIGURED;
  if (dsi_env_g_bound) info |= DSI_ENV_INFO_BOUND;
  if (dsi_env_g_remote) info |= DSI_ENV_INFO_REMOTE;
  if (dsi_env_g_has_refresh_pk) info |= DSI_ENV_INFO_REFRESH;
  pthread_mutex_lock(&g_lock);
  if (g_open) info |= DSI_ENV_INFO_OPEN;
  if (g_rt_count > 0 && !(g_rt_expires != 0 && g_rt_expires <= (uint64_t)time(NULL))) {
    info |= DSI_ENV_INFO_REFRESHED;
  }
  pthread_mutex_unlock(&g_lock);
  return info;
}

uint8_t* dsi_env_buf_new(uint32_t size) { return (uint8_t*)calloc(size ? size : 1, 1); }

void dsi_env_buf_free(uint8_t* buf, uint32_t size) {
  if (buf == NULL) return;
  crypto_wipe(buf, size);
  free(buf);
}

// Linked instead of dsi_env.c when the app hasn't configured secure env, so apps that don't
// use it don't carry the crypto code. Same symbols; everything reports "not configured".
#include <stdlib.h>
#include <string.h>

#include "dsi_env.h"

int32_t dsi_env_open(uint32_t guard_mask, const uint8_t* binding, uint32_t binding_len,
                     uint32_t* fired_out) {
  (void)guard_mask;
  (void)binding;
  (void)binding_len;
  if (fired_out) *fired_out = 0;
  return DSI_ENV_NOT_CONFIGURED;
}

int32_t dsi_env_get(const uint8_t* name, uint32_t name_len, uint8_t* out, uint32_t cap,
                    uint32_t* flags_out, uint32_t* fired_out) {
  (void)name;
  (void)name_len;
  (void)out;
  (void)cap;
  if (flags_out) *flags_out = 0;
  if (fired_out) *fired_out = 0;
  return DSI_ENV_NOT_CONFIGURED;
}

void dsi_env_close(void) {}

int32_t dsi_env_remote_begin(uint8_t* out, uint32_t cap) {
  (void)out;
  (void)cap;
  return DSI_ENV_NOT_CONFIGURED;
}

int32_t dsi_env_remote_open(uint32_t guard_mask, const uint8_t* binding, uint32_t binding_len,
                            const uint8_t* response, uint32_t response_len,
                            uint32_t* fired_out) {
  (void)guard_mask;
  (void)binding;
  (void)binding_len;
  (void)response;
  (void)response_len;
  if (fired_out) *fired_out = 0;
  return DSI_ENV_NOT_CONFIGURED;
}

int32_t dsi_env_refresh_apply(const uint8_t* response, uint32_t response_len) {
  (void)response;
  (void)response_len;
  return DSI_ENV_NOT_CONFIGURED;
}

uint32_t dsi_env_info(void) { return 0; }

uint8_t* dsi_env_buf_new(uint32_t size) { return (uint8_t*)calloc(size ? size : 1, 1); }

void dsi_env_buf_free(uint8_t* buf, uint32_t size) {
  if (buf == NULL) return;
  volatile uint8_t* p = buf;
  for (uint32_t i = 0; i < size; i++) p[i] = 0;
  free(buf);
}

int32_t dsi_env_unlock(uint32_t seconds) {
  (void)seconds;
  return DSI_ENV_NOT_CONFIGURED;
}

uint32_t dsi_env_signals(uint32_t mask) { return dsi_collect_signals(mask); }

// Host harness for src/dsi_env_signer.c. Driven by test/features/env/secure_env_signer_test.dart.
//   sha256 <text>      prints the SHA-256 of <text> in hex
//   apk <file>         prints the signer certificate SHA-256 of an APK
//   team <file>        prints the team id of a (thin or fat, first slice) Mach-O file
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "dsi_env_signer.h"

static int file_read_at(void* ctx, uint64_t offset, uint8_t* out, uint32_t len) {
  FILE* f = (FILE*)ctx;
  if (fseeko(f, (off_t)offset, SEEK_SET) != 0) return -1;
  return fread(out, 1, len, f) == len ? 0 : -1;
}

static uint32_t rd32(const uint8_t* p, int big) {
  return big ? ((uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3])
             : ((uint32_t)p[3] << 24 | (uint32_t)p[2] << 16 | (uint32_t)p[1] << 8 | p[0]);
}

static void hex(const uint8_t* b, size_t n) {
  for (size_t i = 0; i < n; i++) printf("%02x", b[i]);
  printf("\n");
}

int main(int argc, char** argv) {
  if (argc != 3) return 2;
  if (strcmp(argv[1], "sha256") == 0) {
    uint8_t h[32];
    dsi_sha256((const uint8_t*)argv[2], strlen(argv[2]), h);
    hex(h, 32);
    return 0;
  }
  FILE* f = fopen(argv[2], "rb");
  if (!f) return 3;
  fseeko(f, 0, SEEK_END);
  const uint64_t size = (uint64_t)ftello(f);
  if (strcmp(argv[1], "apk") == 0) {
    uint8_t h[32];
    if (dsi_env_apk_signer(file_read_at, f, size, h) != 0) {
      printf("none\n");
    } else {
      hex(h, 32);
    }
  } else if (strcmp(argv[1], "team") == 0) {
    uint8_t* buf = malloc(size);
    fseeko(f, 0, SEEK_SET);
    if (fread(buf, 1, size, f) != size) return 4;
    uint64_t base = 0;
    if (rd32(buf, 1) == 0xcafebabeu) base = rd32(buf + 8 + 8, 1);  // first slice offset
    const uint8_t* h = buf + base;
    uint32_t ncmds = rd32(h + 16, 0);
    const uint8_t* c = h + 32;
    int found = 0;
    for (uint32_t i = 0; i < ncmds; i++) {
      uint32_t cmd = rd32(c, 0), cmdsize = rd32(c + 4, 0);
      if (cmd == 0x1d) {
        uint32_t off = rd32(c + 8, 0), len = rd32(c + 12, 0);
        char team[64];
        int n = dsi_env_team_id(h + off, len, team, sizeof team);
        printf("%s\n", n > 0 ? team : "none");
        found = 1;
      }
      c += cmdsize;
    }
    if (!found) printf("unsigned\n");
    free(buf);
  }
  fclose(f);
  return 0;
}

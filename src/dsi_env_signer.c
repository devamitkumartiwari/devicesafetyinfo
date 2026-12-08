// Reads who signed the running app, in native code, so secure env can bind its key to the
// signer: a repackaged and re-signed app derives a different key and can't decrypt.
//   Android: SHA-256 of the first certificate in the APK Signature Scheme v3 (else v2) block of
//            base.apk (the same fingerprint the Play Console shows for the app signing key).
//   iOS:     the team identifier in the main executable's code signature.
#include "dsi_env_signer.h"

#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "dsi_env_section.h"

// ---------------------------------------------------------------------------------------------
// SHA-256 (FIPS 180-4)
// ---------------------------------------------------------------------------------------------

static const uint32_t k_sha256[64] = {
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4,
    0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe,
    0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f,
    0x4a7484aa, 0x5cb0a9dc, 0x76f988da, 0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7,
    0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc,
    0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b,
    0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070, 0x19a4c116,
    0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7,
    0xc67178f2};

#define ROR32(x, n) (((x) >> (n)) | ((x) << (32 - (n))))

static void sha256_block(uint32_t h[8], const uint8_t* p) {
  uint32_t w[64];
  for (int i = 0; i < 16; i++) {
    w[i] = ((uint32_t)p[4 * i] << 24) | ((uint32_t)p[4 * i + 1] << 16) |
           ((uint32_t)p[4 * i + 2] << 8) | p[4 * i + 3];
  }
  for (int i = 16; i < 64; i++) {
    const uint32_t s0 = ROR32(w[i - 15], 7) ^ ROR32(w[i - 15], 18) ^ (w[i - 15] >> 3);
    const uint32_t s1 = ROR32(w[i - 2], 17) ^ ROR32(w[i - 2], 19) ^ (w[i - 2] >> 10);
    w[i] = w[i - 16] + s0 + w[i - 7] + s1;
  }
  uint32_t a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7];
  for (int i = 0; i < 64; i++) {
    const uint32_t t1 =
        hh + (ROR32(e, 6) ^ ROR32(e, 11) ^ ROR32(e, 25)) + ((e & f) ^ (~e & g)) + k_sha256[i] + w[i];
    const uint32_t t2 = (ROR32(a, 2) ^ ROR32(a, 13) ^ ROR32(a, 22)) + ((a & b) ^ (a & c) ^ (b & c));
    hh = g;
    g = f;
    f = e;
    e = d + t1;
    d = c;
    c = b;
    b = a;
    a = t1 + t2;
  }
  h[0] += a;
  h[1] += b;
  h[2] += c;
  h[3] += d;
  h[4] += e;
  h[5] += f;
  h[6] += g;
  h[7] += hh;
}

void dsi_sha256(const uint8_t* data, size_t len, uint8_t out[32]) {
  uint32_t h[8] = {0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
                   0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19};
  size_t i = 0;
  for (; i + 64 <= len; i += 64) sha256_block(h, data + i);
  uint8_t tail[128];
  const size_t rest = len - i;
  memset(tail, 0, sizeof tail);
  if (rest) memcpy(tail, data + i, rest);
  tail[rest] = 0x80;
  const size_t blocks = rest + 9 > 64 ? 2 : 1;
  const uint64_t bits = (uint64_t)len * 8;
  for (int k = 0; k < 8; k++) tail[blocks * 64 - 1 - k] = (uint8_t)(bits >> (8 * k));
  sha256_block(h, tail);
  if (blocks == 2) sha256_block(h, tail + 64);
  for (int k = 0; k < 8; k++) {
    out[4 * k] = (uint8_t)(h[k] >> 24);
    out[4 * k + 1] = (uint8_t)(h[k] >> 16);
    out[4 * k + 2] = (uint8_t)(h[k] >> 8);
    out[4 * k + 3] = (uint8_t)h[k];
  }
}

// ---------------------------------------------------------------------------------------------
// APK Signing Block (pure: works on a reader callback, so it is testable on the host)
// ---------------------------------------------------------------------------------------------

static uint32_t le32(const uint8_t* p) {
  return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static uint64_t le64(const uint8_t* p) { return (uint64_t)le32(p) | ((uint64_t)le32(p + 4) << 32); }

// Takes a u32-length-prefixed slice from [*p, end). Returns 0 when it doesn't fit.
static int take(const uint8_t** p, const uint8_t* end, const uint8_t** out, uint32_t* out_len) {
  if (end - *p < 4) return 0;
  const uint32_t n = le32(*p);
  if ((uint64_t)(end - *p - 4) < n) return 0;
  *out = *p + 4;
  *out_len = n;
  *p += 4 + n;
  return 1;
}

// The first certificate of the first signer in a v2/v3 scheme block value.
static int first_certificate(const uint8_t* v, uint32_t v_len, const uint8_t** cert,
                             uint32_t* cert_len) {
  const uint8_t* p = v;
  const uint8_t* end = v + v_len;
  const uint8_t *signers, *signer, *signed_data, *digests, *certs;
  uint32_t n;
  if (!take(&p, end, &signers, &n)) return 0;
  p = signers;
  end = signers + n;
  if (!take(&p, end, &signer, &n)) return 0;
  p = signer;
  end = signer + n;
  if (!take(&p, end, &signed_data, &n)) return 0;
  p = signed_data;
  end = signed_data + n;
  if (!take(&p, end, &digests, &n)) return 0;
  if (!take(&p, end, &certs, &n)) return 0;
  p = certs;
  end = certs + n;
  return take(&p, end, cert, cert_len) && *cert_len > 0;
}

int dsi_env_apk_signer(dsi_env_read_at read_at, void* ctx, uint64_t file_size, uint8_t out[32]) {
  if (file_size < 22) return -1;
  // End of central directory: the last 22 bytes plus a comment of at most 64 KiB.
  const uint32_t tail_len = (uint32_t)(file_size < 22 + 65535 ? file_size : 22 + 65535);
  uint8_t* tail = (uint8_t*)malloc(tail_len);
  if (tail == NULL) return -1;
  int result = -1;
  if (read_at(ctx, file_size - tail_len, tail, tail_len) == 0) {
    for (int64_t i = (int64_t)tail_len - 22; i >= 0; i--) {
      if (le32(tail + i) != 0x06054b50u) continue;
      const uint64_t cd_offset = le32(tail + i + 16);
      uint8_t footer[24];
      if (cd_offset < 32 || read_at(ctx, cd_offset - 24, footer, 24) != 0) break;
      if (memcmp(footer + 8, "APK Sig Block 42", 16) != 0) break;
      const uint64_t block_size = le64(footer);
      if (block_size < 24 || block_size > (16u << 20) || block_size + 8 > cd_offset) break;
      const uint64_t start = cd_offset - block_size - 8;
      uint8_t* block = (uint8_t*)malloc((size_t)block_size + 8);
      if (block == NULL) break;
      if (read_at(ctx, start, block, (uint32_t)block_size + 8) == 0 && le64(block) == block_size) {
        const uint8_t* v2 = NULL;
        const uint8_t* v3 = NULL;
        uint32_t v2_len = 0, v3_len = 0;
        const uint8_t* p = block + 8;
        const uint8_t* end = block + 8 + block_size - 24;
        while (end - p >= 12) {
          const uint64_t len = le64(p);
          if (len < 4 || len > (uint64_t)(end - p - 8)) break;
          const uint32_t id = le32(p + 8);
          if (id == 0xf05368c0u) {
            v3 = p + 12;
            v3_len = (uint32_t)len - 4;
          } else if (id == 0x7109871au) {
            v2 = p + 12;
            v2_len = (uint32_t)len - 4;
          }
          p += 8 + len;
        }
        const uint8_t* cert;
        uint32_t cert_len;
        if ((v3 && first_certificate(v3, v3_len, &cert, &cert_len)) ||
            (v2 && first_certificate(v2, v2_len, &cert, &cert_len))) {
          dsi_sha256(cert, cert_len, out);
          result = 0;
        }
      }
      free(block);
      break;
    }
  }
  free(tail);
  return result;
}

// ---------------------------------------------------------------------------------------------
// Code signature team id (pure: parses an embedded signature SuperBlob)
// ---------------------------------------------------------------------------------------------

static uint32_t be32(const uint8_t* p) {
  return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | p[3];
}

int dsi_env_team_id(const uint8_t* blob, size_t len, char* out, size_t cap) {
  if (len < 12 || cap < 2 || be32(blob) != 0xfade0cc0u) return -1;
  const uint32_t count = be32(blob + 8);
  if (count > 64 || 12 + (size_t)count * 8 > len) return -1;
  for (uint32_t i = 0; i < count; i++) {
    const uint32_t type = be32(blob + 12 + i * 8);
    const uint32_t off = be32(blob + 16 + i * 8);
    if (type != 0 || (size_t)off + 0x34 > len) continue;  // 0 = the CodeDirectory slot
    const uint8_t* cd = blob + off;
    if (be32(cd) != 0xfade0c02u) continue;
    const uint32_t cd_len = be32(cd + 4);
    const uint32_t version = be32(cd + 8);
    if (version < 0x20200 || cd_len < 0x34 || (size_t)off + cd_len > len) return -1;
    const uint32_t team = be32(cd + 0x30);
    if (team == 0 || team >= cd_len) return -1;  // ad-hoc: no team
    size_t n = 0;
    while (team + n < cd_len && cd[team + n] != 0 && n + 1 < cap) {
      out[n] = (char)cd[team + n];
      n++;
    }
    out[n] = 0;
    return n > 0 ? (int)n : -1;
  }
  return -1;
}

// ---------------------------------------------------------------------------------------------
// The running app
// ---------------------------------------------------------------------------------------------

#if defined(__ANDROID__)
#include <fcntl.h>
#include <stdio.h>
#include <sys/stat.h>
#include <unistd.h>

static int fd_read_at(void* ctx, uint64_t offset, uint8_t* out, uint32_t len) {
  const int fd = *(int*)ctx;
  uint32_t done = 0;
  while (done < len) {
    const ssize_t r = pread(fd, out + done, len - done, (off_t)(offset + done));
    if (r <= 0) return -1;
    done += (uint32_t)r;
  }
  return 0;
}

int dsi_env_signer(uint8_t* out, uint32_t cap) {
  if (cap < 32) return -1;
  // base.apk is mapped (resources, dex, and maybe this library), so its path is in maps.
  FILE* maps = fopen("/proc/self/maps", "re");
  if (maps == NULL) return -1;
  char line[1024];
  char path[512] = {0};
  while (fgets(line, sizeof line, maps)) {
    char* p = strchr(line, '/');
    if (p == NULL) continue;
    size_t n = strcspn(p, "\n");
    if (n >= sizeof path || n < 9 || memcmp(p + n - 9, "/base.apk", 9) != 0) continue;
    memcpy(path, p, n);
    path[n] = 0;
    break;
  }
  fclose(maps);
  if (path[0] == 0) return -1;
  int fd = open(path, O_RDONLY | O_CLOEXEC);
  if (fd < 0) return -1;
  struct stat st;
  int r = -1;
  if (fstat(fd, &st) == 0) r = dsi_env_apk_signer(fd_read_at, &fd, (uint64_t)st.st_size, out);
  close(fd);
  return r == 0 ? 32 : -1;
}

#elif defined(__APPLE__)
#include <mach-o/dyld.h>
#include <mach-o/loader.h>

int dsi_env_signer(uint8_t* out, uint32_t cap) {
  // Image 0 is the main executable.
  const struct mach_header_64* header = (const struct mach_header_64*)_dyld_get_image_header(0);
  if (header == NULL || header->magic != MH_MAGIC_64) return -1;
  const intptr_t slide = _dyld_get_image_vmaddr_slide(0);
  const uint8_t* cmd = (const uint8_t*)(header + 1);
  const struct segment_command_64* linkedit = NULL;
  const struct linkedit_data_command* signature = NULL;
  for (uint32_t i = 0; i < header->ncmds; i++) {
    const struct load_command* lc = (const struct load_command*)cmd;
    if (lc->cmd == LC_SEGMENT_64 &&
        strncmp(((const struct segment_command_64*)lc)->segname, "__LINKEDIT", 16) == 0) {
      linkedit = (const struct segment_command_64*)lc;
    } else if (lc->cmd == LC_CODE_SIGNATURE) {
      signature = (const struct linkedit_data_command*)lc;
    }
    cmd += lc->cmdsize;
  }
  if (linkedit == NULL || signature == NULL || signature->dataoff < linkedit->fileoff) return -1;
  const uint8_t* blob = (const uint8_t*)(uintptr_t)(linkedit->vmaddr + (uint64_t)slide +
                                                     (signature->dataoff - linkedit->fileoff));
  char team[64];
  const int n = dsi_env_team_id(blob, signature->datasize, team, sizeof team);
  if (n <= 0 || (uint32_t)n > cap) return -1;
  memcpy(out, team, (size_t)n);
  return n;
}

#else
int dsi_env_signer(uint8_t* out, uint32_t cap) {
  (void)out;
  (void)cap;
  return -1;
}
#endif

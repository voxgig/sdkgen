// The binary feature's digest plugin (mirrors DigestPlugin.ts): SHA-256 and
// SHA-512 for a download's digest field and an upload's Repr-Digest, with
// the SDK's own hashes (utility/sha2.c), so a build without OpenSSL has them
// too; the suite checks the published test vectors.

#include "../../BinaryFeature.h"

#include <stdlib.h>
#include <string.h>

static void sha_update(void* state, const uint8_t* data, size_t len) {
  sha2_update((Sha2*)state, data, len);
}

static char* sha_finish(void* state) {
  uint8_t out[64];
  size_t n = sha2_finish((Sha2*)state, out);
  return base64_encode(out, n);
}

// Digest field algorithm names. MD5 is not one.
static bool hasher(const char* algorithm, BinaryHasher* out) {
  Sha2* s = sha2_new(algorithm);
  if (NULL == s) return false;
  out->state = s;
  out->update = sha_update;
  out->finish = sha_finish;
  return true;
}

static const BinaryPlugin DIGEST_PLUGIN = {
  "digest", NULL, NULL, NULL, NULL, NULL, NULL, hasher, NULL, NULL, NULL, NULL,
};

void* binary_digest_plugin(void) {
  return (void*)&DIGEST_PLUGIN;
}

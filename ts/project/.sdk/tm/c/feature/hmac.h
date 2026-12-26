// The hmac feature's surface (feature/hmac.c), and the names its vendored
// SHA-256 (feature/hmac/sha256.c) is built under. That file is sekreto's,
// which the secrets feature also carries, so each of its global names is
// renamed here: two copies then link into one library.

#ifndef PROJECTNAME_FEATURE_HMAC_H
#define PROJECTNAME_FEATURE_HMAC_H

#include <stddef.h>
#include <stdlib.h>

#include "sdk.h"

Feature* feature_hmac_new(void);

// HMAC-SHA256 of data under key: the one digest the vendored crypto carries.
void feature_hmac_sha256(const unsigned char* key, size_t keylen, const unsigned char* data,
                         size_t datalen, unsigned char out[32]);

// Where the secrets feature is built too, the SDK's prefix has renamed its copy.
#undef sek_alloc
#undef sek_sha256
#undef sek_hmac_sha256
#undef sek_hex
#undef sek_sha256hex

#define SEK_SHA256_LEN 32
#define sek_pool void
#define sek_alloc(pool, size) ((void)(pool), malloc(size))
#define sek_sha256 hmac_sek_sha256
#define sek_hmac_sha256 hmac_sek_hmac_sha256
#define sek_hex hmac_sek_hex
#define sek_sha256hex hmac_sek_sha256hex

void sek_sha256(const unsigned char* data, size_t len, unsigned char out[SEK_SHA256_LEN]);
void sek_hmac_sha256(const unsigned char* key, size_t keylen, const unsigned char* data,
                     size_t datalen, unsigned char out[SEK_SHA256_LEN]);
char* sek_hex(sek_pool* pool, const unsigned char* bytes, size_t len);
char* sek_sha256hex(sek_pool* pool, const char* text);

#endif // PROJECTNAME_FEATURE_HMAC_H

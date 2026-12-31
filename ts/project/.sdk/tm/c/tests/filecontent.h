// The content a file flow's steps move, by the rule apidef writes beside the
// flow: k = (seed + 7 * floor(i / 2)) mod n. Bytes take n = 256 and byte k;
// text takes n = 96 and the character 32 + k, or a line feed where k is 95.

#ifndef PROJECTNAME_FILECONTENT_H
#define PROJECTNAME_FILECONTENT_H

#include "sdk.h"

#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// `size` bytes of the content, NUL-terminated past them; malloc'd.
static inline uint8_t* file_content(const char* content, size_t size, int seed) {
  bool text = 0 == strcmp(content, "text");
  size_t n = text ? 96 : 256;
  uint8_t* out = (uint8_t*)malloc(size + 1);
  for (size_t i = 0; i < size; i++) {
    size_t k = ((size_t)seed + 7 * (i / 2)) % n;
    out[i] = text ? (95 == k ? '\n' : (uint8_t)(32 + k)) : (uint8_t)k;
  }
  out[size] = '\0';
  return out;
}

// The SHA-256 of the data in lowercase hex, into out (65 bytes).
static inline void file_sha256(const uint8_t* data, size_t len, char* out) {
  Sha2* h = sha2_new("sha-256");
  sha2_update(h, data, len);
  uint8_t sum[64];
  sha2_finish(h, sum);
  for (int i = 0; i < 32; i++) snprintf(out + 2 * i, 3, "%02x", sum[i]);
}

// A step's binding: n pairs of a key and a value, as a map.
static inline voxgig_value* ff_match(int n, ...) {
  voxgig_value* out = v_map();
  va_list ap;
  va_start(ap, n);
  for (int i = 0; i < n; i++) {
    const char* key = va_arg(ap, const char*);
    setp(out, key, va_arg(ap, voxgig_value*));
  }
  va_end(ap);
  return out;
}

// The step's record afresh: a new entity, its data the record and the
// binding, its match the binding.
static inline Entity* ff_at(ProjectNameSDK* sdk, const char* name, voxgig_value* record,
                            voxgig_value* match) {
  Entity* e = sdk_entity(sdk, name, NULL);
  voxgig_value* data = voxgig_is_map(record) ? voxgig_clone(record) : v_map();
  voxgig_map* mm = voxgig_as_map(match);
  for (size_t i = 0; i < mm->len; i++) setp(data, mm->entries[i].key, mm->entries[i].value);
  e->vt->data(e, data);
  e->vt->matchv(e, match);
  return e;
}

// What the mock serves for a slot the flow did not write: 64 bytes of the content
// rule, under the record the binding names, or with no id under each there is.
static inline voxgig_value* ff_seed(const char* entity, voxgig_value* match, voxgig_value* own,
                                    const char* slot) {
  voxgig_value* named = getp(match, "id");
  voxgig_list* ids = voxgig_as_list(voxgig_is_string(named) ? clist(1, named) : own);
  voxgig_value* held = v_map();
  uint8_t* c = file_content("bytes", 64, 0);
  for (size_t i = 0; i < ids->len; i++) {
    voxgig_value* id = ids->items[i];
    if (!voxgig_is_string(id)) continue;
    setp(held, voxgig_as_string(id), cmap(1, '\0' == slot[0] ? "$body" : slot,
      voxgig_new_string_n((const char*)c, 64)));
  }
  free(c);
  return cmap(1, entity, held);
}

#endif

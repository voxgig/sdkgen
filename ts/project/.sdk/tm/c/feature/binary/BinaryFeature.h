// The binary feature's plugin interface (mirrors the plugin objects of
// tm/ts/src/feature/binary/). The feature reads its plugins from the
// generated feature_plugins("binary") table and never names a plugin file.

#ifndef PROJECTNAME_BINARY_FEATURE_H
#define PROJECTNAME_BINARY_FEATURE_H

#include "sdk.h"

// Where a download is copied: each chunk (borrowed for the call), then
// commit or abort. The state is the sink maker's, released by commit or abort.
typedef struct BinarySink {
  void* state;
  PNError* (*write)(void* state, const uint8_t* chunk, size_t len);
  PNError* (*commit)(void* state);
  void (*abort)(void* state);
} BinarySink;

// A hash fed chunk by chunk; finish answers it as base64, malloc'd for the
// caller, and releases the state.
typedef struct BinaryHasher {
  void* state;
  void (*update)(void* state, const uint8_t* data, size_t len);
  char* (*finish)(void* state);
} BinaryHasher;

typedef struct BinaryPlugin {
  const char* name;
  // stream: a source read once from the caller's callback.
  BinarySource (*stream_source)(Context* ctx, BinaryReadFn read, void* user, int64_t size,
                                const char* name, const char* type, PNError** err);
  // fs: a file named in code, the destination checks, and the atomic sink.
  // The paths it answers are malloc'd for the caller.
  BinarySource (*path_source)(Context* ctx, const char* path, const char* name,
                              const char* type, PNError** err);
  char* (*target)(Context* ctx, const char* path, bool overwrite, PNError** err);
  char* (*directory)(Context* ctx, const char* dir, PNError** err);
  char* (*inside)(Context* ctx, const char* dir, const char* name, PNError** err);
  PNError* (*sink)(Context* ctx, const char* file, bool overwrite, BinarySink* out);
  // digest: false for an algorithm it does not hash.
  bool (*hasher)(const char* algorithm, BinaryHasher* out);
} BinaryPlugin;

#endif

// The binary feature's plugin interface (mirrors the plugin objects of
// tm/ts/src/feature/binary/). The feature reads its plugins from the
// generated feature_plugins("binary") table and never names a plugin file.

#ifndef PROJECTNAME_BINARY_FEATURE_H
#define PROJECTNAME_BINARY_FEATURE_H

#include "sdk.h"

// Where a download is copied: each chunk (borrowed for the call), then
// commit or abort. The state is the sink maker's, released by commit, abort
// or keep.
typedef struct BinarySink {
  void* state;
  PNError* (*write)(void* state, const uint8_t* chunk, size_t len);
  PNError* (*commit)(void* state);
  void (*abort)(void* state);
  // The fs plugin's partial, which the resume plugin continues or keeps;
  // NULL in every other sink. keep closes it and leaves the file; part is
  // its base name; size is the bytes it holds; read hands each chunk of what
  // it holds to `each`; sha256 is the running digest of what it holds, as
  // base64, malloc'd.
  void (*keep)(void* state);
  const char* (*part)(void* state);
  int64_t (*size)(void* state);
  PNError* (*truncate)(void* state);
  PNError* (*read)(void* state, void (*each)(void* user, const uint8_t* chunk, size_t len),
                   void* user);
  char* (*sha256)(void* state);
} BinarySink;

// The calls the fs plugin's sink writes, cuts, syncs and closes its partial
// through: the platform's own where NULL, replaced only by this SDK's suite.
extern int64_t (*binary_file_write)(int fd, const uint8_t* buf, size_t len, int64_t at);
extern int (*binary_file_truncate)(int fd, int64_t len);
extern int (*binary_file_sync)(int fd);
extern int (*binary_file_close)(int fd);

// What a body must add up to: its declared length (-1: undeclared), else a
// cap named by the option that sets it; the digest to verify ("" for none,
// value malloc'd), and whether the answer was coded.
typedef struct BinaryExpect {
  int64_t length;
  int64_t cap;
  const char* cap_name;
  char algorithm[16];
  char* value;
  bool coded;
} BinaryExpect;

// A hash fed chunk by chunk; finish answers it as base64, malloc'd for the
// caller, and releases the state.
typedef struct BinaryHasher {
  void* state;
  void (*update)(void* state, const uint8_t* data, size_t len);
  char* (*finish)(void* state);
} BinaryHasher;

// A kept partial, opened and checked by the fs plugin; its sink takes it.
typedef struct BinaryKept BinaryKept;

// What the resume plugin's loop needs of the feature, as plain values: the
// plugin never names the feature. `call` is the feature's, passed back.
typedef struct BinaryResumeEnv {
  void* call;
  const char* entity;
  const char* match;
  voxgig_value* options;
  bool digest;
  // The checks a whole answer passes before a byte of it is taken.
  PNError* (*expect)(void* call, Context* ctx, Response* response, BinaryExpect* out);
  bool (*offered_digest)(const char* header, char* algorithm, char** value, bool* invalid);
  bool (*hasher)(void* call, const char* algorithm, BinaryHasher* out);
  // The slot's token: kept (taken), or dropped where it names this partial.
  void (*keep_token)(void* call, BinaryResumeToken* token);
  void (*drop_token)(void* call, const char* part);
} BinaryResumeEnv;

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
  PNError* (*sink)(Context* ctx, const char* file, bool overwrite, BinaryKept* kept,
                   BinarySink* out);
  // digest: false for an algorithm it does not hash.
  bool (*hasher)(const char* algorithm, BinaryHasher* out);
  // fs: the partial a token names, checked before any request; release
  // closes one no sink took.
  PNError* (*resume_part)(Context* ctx, const char* file, const BinaryResumeToken* token,
                          BinaryKept** out);
  void (*release)(BinaryKept* kept);
  // resume: a token checked against the call, and a save()'s receive step,
  // which takes the sink and releases it.
  PNError* (*check)(Context* ctx, const BinaryResumeToken* token, const char* entity,
                    const char* match, const char* slot);
  PNError* (*receive)(const BinaryResumeEnv* env, Context* ctx, Response* response,
                      BinaryTransfer* t, BinaryExpect* expect, BinarySink* out);
  // session-tus, session-rufh: an upload session's wire dialect, over
  // headers named in lower case. offset_of and size_of answer TRANSFER_INT_*.
  const char* dialect;
  const char* revision;
  void (*offset_headers)(BinaryHeaders* out);
  void (*append_headers)(int64_t offset, int64_t length, bool last, BinaryHeaders* out);
  int (*offset_of)(const BinaryHeaders* answer, int64_t* out);
  int (*size_of)(const BinaryHeaders* answer, int64_t* out);
  // Only a dialect that has them: the largest append a server takes (-1:
  // none), and whether it holds the upload complete (1, 0, -1: not said).
  int64_t (*limit_of)(const BinaryHeaders* answer);
  int (*complete_of)(const BinaryHeaders* answer);
} BinaryPlugin;

// What the session driver needs of the feature, as plain values: the
// driver never names the feature, nor a plugin.
typedef struct BinarySessionHost {
  void* feature;
  voxgig_value* options;
  // The plugin of that name, else NULL.
  const BinaryPlugin* (*plugin)(void* feature, const char* name);
  // A transfer record the feature's hooks treat as their own.
  void (*own)(BinaryTransfer* t);
} BinarySessionHost;

// The driver (session.c). send(), token() and resume() of a session entity;
// done() is PreDone's, where a create says where its session is.
Entity* binary_session_send(const BinarySessionHost* host, Entity* entity, BinarySource source,
                            voxgig_value* opts, voxgig_value* ctrl, PNError** err);
BinarySessionToken* binary_session_token(const BinarySessionHost* host, Entity* entity,
                                         PNError** err);
Entity* binary_session_resume(const BinarySessionHost* host, Entity* entity,
                              const BinarySessionToken* token, PNError** err);
void binary_session_done(Context* ctx);
void binary_session_forget(Entity* entity);

#endif

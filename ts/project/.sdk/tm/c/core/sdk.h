// ProjectName SDK — umbrella runtime header (template; ProjectName tokens
// are substituted at generation time). Mirrors the rust core/ pipeline
// types, but flat C with explicit heap structs + function-pointer vtables.
//
// MEMORY MODEL (read this before editing any *.c):
//   The SDK data model is the vendored voxgig struct `voxgig_value*`, counted
//   by reference (see utility/struct/voxgig_struct.h). What a function
//   answers its caller owns: one reference, given back with voxgig_release;
//   pn_error_free, entity_free, entity_list_free and projectname_sdk_free
//   give back the rest. What a function takes stays the caller's.
//   What a call makes for itself ends with the call. So a callback (a
//   transport, a hook, a function value) that keeps a value it was given, or
//   one it answers with, takes a reference of its own with voxgig_retain. One
//   that leaves its call by longjmp leaves behind what the call made.
//   The SDK's own sources release nothing by hand: core/scope.h.
//   Reads treat null as absent, as voxgig_getprop does.
//
// ERROR MODEL:
//   Fallible functions return a voxgig_value* (or a struct pointer) and take
//   a trailing `PNError** err` out-param. On success *err is left NULL; on
//   error *err is set to a heap PNError and the return value is unspecified
//   (usually NULL). NULL PNError* == no error everywhere.

#ifndef PROJECTNAME_SDK_H
#define PROJECTNAME_SDK_H

// Written by `make` beside this header: each global name the SDK's headers
// declare, renamed to carry its own prefix. The SDK itself is compiled with
// prefix.h, which renames every name it defines. First, so the vendored
// headers below are renamed as well.
#ifndef PROJECTNAME_SDK_UNPREFIXED
#include "prefix_api.h"
#endif

#include "voxgig_struct.h"
#ifndef PROJECTNAME_SCOPE_H
#include "noted.h"
#endif

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// Forward decls.
typedef struct Context Context;
typedef struct Utility Utility;
typedef struct ProjectNameSDK ProjectNameSDK;
typedef struct Feature Feature;
typedef struct Entity Entity;
typedef struct Operation Operation;
typedef struct Spec Spec;
typedef struct Response Response;
typedef struct SdkResult SdkResult;
typedef struct Point Point;
typedef struct Fetcher Fetcher;

// ===========================================================================
// Error (mirrors core/error.rs ProjectNameError)
// ===========================================================================

typedef struct BinaryResumeToken BinaryResumeToken;

typedef struct PNError {
  char* sdk;   // "ProjectName"
  char* code;  // machine code
  char* msg;   // human message
  voxgig_value* result; // cleaned snapshot (NULL until makeError)
  voxgig_value* spec;   // cleaned snapshot (NULL until makeError)
  int status;           // HTTP status, -1 when there was no response
  voxgig_value* timeout; // a file transfer's lapsed limit: {kind, ms}, else NULL
  struct PNError* cause; // the failure this error reports, else NULL
  // A failed save()'s token, where it kept its partial: owned by the error.
  BinaryResumeToken* resume;
  size_t shared; // references beside the first
} PNError;

PNError* pn_error_new(const char* code, const char* msg);
void pn_error_free(PNError* e);
bool pn_error_not_found(const PNError* e);
// The error as a record and as its default print: the message and the
// cleaned snapshots, nothing the pipeline holds live. Malloc'd string.
voxgig_value* pn_error_to_value(PNError* e);
char* pn_error_str(PNError* e);

// ===========================================================================
// Value helpers (mirrors core/helpers.rs). What one answers is the caller's
// to release, unless noted.
// ===========================================================================

// Constructors.
voxgig_value* v_map(void);
voxgig_value* v_list(void);
voxgig_value* v_str(const char* s);
voxgig_value* v_int(int64_t n);
voxgig_value* v_num(double n);
voxgig_value* v_bool(bool b);
voxgig_value* v_null(void);
voxgig_value* v_undef(void);

// Variadic literal builders. cmap(n, key0, val0, key1, val1, ...) with n
// PAIRS; clist(n, val0, val1, ...) with n items.
voxgig_value* cmap(int npairs, ...);
voxgig_value* clist(int nitems, ...);

// Property read: Noval (undef) when absent (Group A). Owned ref.
voxgig_value* getp(voxgig_value* val, const char* key);
// Path read: keys is a NULL-terminated array of const char*.
voxgig_value* getpath_c(voxgig_value* store, const char** keys);
// Convenience: up to a few string keys.
voxgig_value* getpath2(voxgig_value* store, const char* a, const char* b);
voxgig_value* getpath3(voxgig_value* store, const char* a, const char* b, const char* c);
// Property write (no-op when val is not a node). Borrows newval.
void setp(voxgig_value* val, const char* key, voxgig_value* newval);

// Typed reads. get_str returns a const char* or NULL, borrowed from the map:
// copy one that is read after the map is released. get_bool/get_i64 return via
// out-params (return true when present & of the right type).
const char* get_str(voxgig_value* m, const char* key);
bool get_bool(voxgig_value* m, const char* key, bool* out);
bool get_i64(voxgig_value* m, const char* key, int64_t* out);

// to_map: the value if a map, else Noval, borrowed. to_int: numeric or -1.
voxgig_value* to_map(voxgig_value* v);
int64_t to_int(voxgig_value* v);

// Predicates on voxgig_value (thin wrappers, NULL-safe).
bool v_is_noval(voxgig_value* v);  // undef
bool v_is_null(voxgig_value* v);
bool v_is_map(voxgig_value* v);
bool v_is_list(voxgig_value* v);
bool v_is_str(voxgig_value* v);
bool v_is_num(voxgig_value* v);
bool v_is_func(voxgig_value* v);
bool v_eq(voxgig_value* a, voxgig_value* b);  // deep equals

// String equality helper: v is a string equal to s.
bool v_str_eq(voxgig_value* v, const char* s);

// Whether two values read as the same text, as the number 7 and "7" do.
bool v_text_eq(voxgig_value* a, voxgig_value* b);

// Clock / sleep / rand (mirrors helpers.rs).
int64_t now_ms(void);
int64_t monotonic_ms(void);
void sleep_ms(int64_t ms);
int64_t rand_int(int64_t n);

// Callables. A voxgig_value FUNC (injector-shaped) called with one arg.
voxgig_value* call_vfn(voxgig_value* f, voxgig_value* arg);
voxgig_value* call_json(voxgig_value* json);
// Wrap a plain C fn(void* ud, voxgig_value* arg)->voxgig_value* as a FUNC value.
typedef voxgig_value* (*v_simple_fn)(void* ud, voxgig_value* arg);
voxgig_value* vfn(v_simple_fn fn, void* ud);
// A json thunk returning a fixed (retained) value.
voxgig_value* json_thunk(voxgig_value* data);
// The json of an answer whose transport read this value of its text, a body.
voxgig_value* text_thunk(voxgig_value* text, voxgig_value* data);
// Whether to read an answer's text would give what its json gives.
bool text_unread(voxgig_value* answer);

PNError* unsupported_op(const char* opname, const char* entityname);

// Deep clone (vs::clone) and shallow share (retain) shortcuts.
voxgig_value* v_clone(voxgig_value* v);   // deep
voxgig_value* v_share(voxgig_value* v);   // retain (shallow)

// ===========================================================================
// Binary sources (utility/binary.c)
// ===========================================================================
//
// `voxgig_value` has no variant for a source or for bytes held as bytes, so
// a source travels as a typed argument BESIDE the data (entity_create_with
// and friends), never inside it. A string value is content, never a path.

// The content of a stream or path source, read one attempt at a time. Made
// by a plugin of the binary feature; binary_source_free releases it.
typedef struct BinaryReader BinaryReader;
struct BinaryReader {
  const char* kind; // "stream" | "path"
  int64_t size;     // -1: not known
  bool replayable;  // may be read again for another attempt
  bool spent;       // not replayable, and read
  // Starts one attempt: NULL, or why it cannot.
  PNError* (*start)(BinaryReader* r, Context* ctx);
  // Starts one attempt at a byte offset; NULL for a reader read once.
  PNError* (*start_at)(BinaryReader* r, Context* ctx, int64_t offset);
  // Up to n bytes into buf: their count, 0 at the end, *err on a failure.
  size_t (*read)(BinaryReader* r, Context* ctx, uint8_t* buf, size_t n, PNError** err);
  void (*close)(BinaryReader* r);
  void (*destroy)(BinaryReader* r);
};

// File content a caller hands the SDK. Borrowed: data, name and type must
// outlive the operation call that takes the source. A stream or path source
// carries its reader instead of data; the caller owns it.
typedef struct BinarySource {
  const uint8_t* data;
  size_t len;
  const char* name; // NULL: none
  const char* type; // NULL: none
  BinaryReader* reader;
} BinarySource;

// A source for a binary field of a create, update or patch. A repeated name
// is a list of files; the name `$body` is a raw body.
typedef struct BinaryField {
  const char* name;
  BinarySource source;
} BinaryField;

// The one source core builds: data and len as given (a string's bytes are
// its UTF-8); an empty type is no type. Nothing is copied.
BinarySource binary_bytes(const void* data, size_t len, const char* name, const char* type);

// A source as it serialises: {binary$: <kind>, size?, type?}, never its
// bytes, its path or its name.
voxgig_value* binary_source_describe(const BinarySource* src);

// Releases a stream or path source's reader; a bytes source holds none.
void binary_source_free(BinarySource* src);

// A caller's stream: up to n bytes into buf, their count, 0 at the end, and
// SIZE_MAX on a failure. `user` is the caller's, borrowed.
typedef size_t (*BinaryReadFn)(void* user, uint8_t* buf, size_t n);

// The client's constructors beyond bytes, each a plugin's of the binary
// feature: binary_feature_inactive unless the feature and plugin are active.
// The name and type are borrowed; the path is read only by the fs plugin.
BinarySource binary_stream(ProjectNameSDK* client, BinaryReadFn read, void* user, int64_t size,
                           const char* name, const char* type, PNError** err);
BinarySource binary_path(ProjectNameSDK* client, const char* path, const char* name,
                         const char* type, PNError** err);

// Whether the client's active binary feature holds a plugin.
bool binary_has_plugin(ProjectNameSDK* client, const char* name);

// A cancellation flag for ctrl.signal: the transfer stops at its next chunk
// once *flag is non-zero. The flag is borrowed.
voxgig_value* binary_signal(volatile int* flag);

// A sink for pipe(): a chunk of len bytes, borrowed for the call; non-zero
// stops the transfer. `user` is the caller's, borrowed.
typedef int (*BinarySinkFn)(void* user, const uint8_t* chunk, size_t len);

// What the server said of a transfer: plain data, copied out.
typedef struct BinaryInfo {
  int64_t status;
  char name[256];      // "" when none
  int64_t size;        // -1 when not known
  char type[128];
  char etag[128];
  char digest[16];     // "" when none was offered
  char digest_reason[16]; // "coded" when the answer's coding kept it unverified
  bool verified;
  bool ranged;
  int64_t start, end, total; // total -1 when not known
} BinaryInfo;

// A download as it arrives (the stream plugin). Its last read verifies the
// length and the digest. Owned by the caller: binary_read_stream_free.
typedef struct BinaryReadStream BinaryReadStream;
// Up to n bytes into buf: their count, 0 at the end, *err on a failure.
size_t binary_read_stream_read(BinaryReadStream* rs, uint8_t* buf, size_t n, PNError** err);
bool binary_read_stream_info(BinaryReadStream* rs, BinaryInfo* out);
void binary_read_stream_cancel(BinaryReadStream* rs);
void binary_read_stream_free(BinaryReadStream* rs);

// A slot the entity component derived from the model: the action whose
// points move its bytes ("" for the entity's own), and the operations that
// read and write them (NULL for none).
typedef struct BinarySlotDef {
  const char* name;
  const char* action;
  const char* read;
  const char* write;
} BinarySlotDef;

// An entity's named bytes (utility/codec/handle.c). Holds the entity,
// borrowed; each call is one run of the entity's own operation.
typedef struct BinaryHandle {
  Entity* entity;
  const char* slot;
  const BinarySlotDef* def; // NULL: the entity has no such slot
} BinaryHandle;

// The handle of slot `slot` (NULL: the entity's own, "").
BinaryHandle entity_binary(Entity* e, const char* slot);
// `opts` and `ctrl` are maps, each may be NULL. opts: range ({start,
// length} or {last}), acceptWhole, ifMatch, ifNoneMatch, overwrite, name,
// digest. ctrl: the caller's explain and throw, `progress` (a function
// value given {slot, direction, count, total, attempt, restarted}) and
// `signal` (binary_signal). Without the binary feature only bytes() and
// put() of in-memory content answer.

// The whole body, or one range of it, within limit.buffer. Malloc'd, *len
// bytes, owned by the caller; an empty body is a zero-length buffer, NULL
// only with *err set.
uint8_t* binary_handle_bytes(BinaryHandle* h, voxgig_value* opts, voxgig_value* ctrl,
                             size_t* len, PNError** err);
// Sends the source as the slot's body; resolves to the entity.
Entity* binary_handle_put(BinaryHandle* h, BinarySource source, voxgig_value* opts,
                          voxgig_value* ctrl, PNError** err);
// The body as it arrives (stream plugin); binary_handle_open is the same reader.
BinaryReadStream* binary_handle_stream(BinaryHandle* h, voxgig_value* opts, voxgig_value* ctrl,
                                       PNError** err);
BinaryReadStream* binary_handle_open(BinaryHandle* h, voxgig_value* opts, voxgig_value* ctrl,
                                     PNError** err);
// The body handed to sink a chunk at a time (stream plugin).
Entity* binary_handle_pipe(BinaryHandle* h, BinarySinkFn sink, void* user, voxgig_value* opts,
                           voxgig_value* ctrl, PNError** err);
// The body written to the caller's path, or under the server's name made
// safe inside dir (fs plugin). Both paths are borrowed.
Entity* binary_handle_save(BinaryHandle* h, const char* path, voxgig_value* opts,
                           voxgig_value* ctrl, PNError** err);
Entity* binary_handle_save_into(BinaryHandle* h, const char* dir, voxgig_value* opts,
                                voxgig_value* ctrl, PNError** err);
// A kept partial's resume token: plain data, never bytes or a path. Every
// string is malloc'd and owned by the token; match is the record's match as
// JSON text, its keys sorted; part is the partial's base name.
struct BinaryResumeToken {
  char* entity;
  char* match;
  char* slot;
  char* part;
  int64_t offset;
  int64_t size;
  char* etag;
  char* sha256;
};
BinaryResumeToken* binary_resume_token_copy(const BinaryResumeToken* t);
void binary_resume_token_free(BinaryResumeToken* t);
// The token as JSON text and back: malloc'd; parse answers NULL for text
// that is not a resume token's.
char* binary_resume_token_json(const BinaryResumeToken* t);
BinaryResumeToken* binary_resume_token_parse(const char* json);
// A match as the token holds it, malloc'd.
char* binary_match_json(voxgig_value* match);
// save() continuing the partial a token names (resume plugin): checked
// before any request, then asked from its offset with If-Range. opts and
// ctrl as save()'s; the token is borrowed.
Entity* binary_handle_save_resume(BinaryHandle* h, const char* path,
                                  const BinaryResumeToken* token, voxgig_value* opts,
                                  voxgig_value* ctrl, PNError** err);
// A copy of the token of this slot's last kept partial, the caller's to
// free; NULL when there is none, and for a slot the entity does not have,
// with binary_slot_unknown in *err (err may be NULL).
BinaryResumeToken* binary_handle_token(BinaryHandle* h, PNError** err);
// The last completed transfer of this slot: false when there is none, and
// for a slot the entity does not have, with binary_slot_unknown in *err
// (err may be NULL).
bool binary_handle_info(BinaryHandle* h, BinaryInfo* out, PNError** err);

// ---- upload sessions ---------------------------------------------------------

// Header names and values as plain strings, each malloc'd and owned by the
// list: what a session run sends, and what its answer said (names lower case).
typedef struct BinaryHeader {
  char* name;
  char* value;
} BinaryHeader;
typedef struct BinaryHeaders {
  BinaryHeader* items;
  size_t n;
} BinaryHeaders;
// Adds a header, replacing one of the same name in any case.
void binary_headers_set(BinaryHeaders* h, const char* name, const char* value);
// The value of a header, any case; NULL when absent.
const char* binary_headers_get(const BinaryHeaders* h, const char* name);
void binary_headers_clear(BinaryHeaders* h);

// An offset or a length a session states: digits only, around spaces.
// TRANSFER_INT_* as transfer_header_integer, but a value fits when it fits
// an int64_t, the transfer record's own integer.
int binary_session_integer(const char* text, int64_t* out);

// An upload session entity's model fact (entitySession): its dialect ("tus"
// or "ietf") and the operations that append and read the offset.
typedef struct BinarySessionDef {
  const char* dialect;
  const char* append;
  const char* offset;
} BinarySessionDef;

// What the binary feature keeps of one session entity instance; the
// feature's own type, held on the instance.
typedef struct BinarySessionState BinarySessionState;

// An upload session's token: plain data, a capability. Every string is
// malloc'd and owned by the token; match is the record's match as JSON text,
// keys sorted, scalar values only. size -1: not known; url and sha256 NULL:
// none; refused the status its target refused the upload with, else 0.
typedef struct BinarySessionToken {
  char* entity;
  char* dialect;
  char* match;
  int64_t offset;
  int64_t size;
  char* url;
  char* sha256;
  int refused;
} BinarySessionToken;
BinarySessionToken* binary_session_token_copy(const BinarySessionToken* t);
void binary_session_token_free(BinarySessionToken* t);
// The token as JSON text, malloc'd, and back from len bytes of text: NULL
// for text that is not a session token's, or whose numbers do not fit.
char* binary_session_token_json(const BinarySessionToken* t);
BinarySessionToken* binary_session_token_parse(const char* json, size_t len);
// JSON text of len bytes as a value, read within them: NULL for anything
// that is not one JSON value, or holds an integer that does not fit.
voxgig_value* binary_json_scan(const char* json, size_t len);

// An upload session entity's driver, through the binary feature. send()
// sends the whole source from the server's offset and resolves to the
// entity; opts: size, chunk; ctrl: signal, explain, progress. token() is
// the caller's to free. resume() answers a new instance of the entity.
// Without the feature each fails binary_feature_inactive; on an entity
// that is no session, unsupported_op.
Entity* entity_session_send(Entity* e, BinarySource source, voxgig_value* opts,
                            voxgig_value* ctrl, PNError** err);
BinarySessionToken* entity_session_token(Entity* e, PNError** err);
Entity* entity_session_resume(Entity* e, const BinarySessionToken* token, PNError** err);

// ---- the binary feature's seam ----------------------------------------------

// A handle's call, as the feature receives it.
typedef struct BinaryCall {
  Entity* entity;
  const char* slot;
  const char* op;
  voxgig_value* select;
  const char* direction; // "read" | "write"
} BinaryCall;

// What the active binary feature answers on the client; NULL without it.
typedef struct BinaryApi {
  void* feature;
  bool (*has)(void* feature, const char* plugin);
  BinarySource (*stream_source)(void* feature, Context* ctx, BinaryReadFn read, void* user,
                                int64_t size, const char* name, const char* type, PNError** err);
  BinarySource (*path_source)(void* feature, Context* ctx, const char* path, const char* name,
                              const char* type, PNError** err);
  uint8_t* (*bytes)(void* feature, BinaryCall* call, voxgig_value* opts, voxgig_value* ctrl,
                    size_t* len, PNError** err);
  Entity* (*put)(void* feature, BinaryCall* call, BinarySource source, voxgig_value* opts,
                 voxgig_value* ctrl, PNError** err);
  BinaryReadStream* (*stream)(void* feature, BinaryCall* call, voxgig_value* opts,
                              voxgig_value* ctrl, PNError** err);
  Entity* (*pipe)(void* feature, BinaryCall* call, BinarySinkFn sink, void* user,
                  voxgig_value* opts, voxgig_value* ctrl, PNError** err);
  Entity* (*save)(void* feature, BinaryCall* call, const char* path, voxgig_value* opts,
                  voxgig_value* ctrl, PNError** err);
  Entity* (*save_into)(void* feature, BinaryCall* call, const char* dir, voxgig_value* opts,
                       voxgig_value* ctrl, PNError** err);
  bool (*info)(void* feature, Entity* entity, const char* slot, BinaryInfo* out);
  Entity* (*save_resume)(void* feature, BinaryCall* call, const char* path,
                         const BinaryResumeToken* token, voxgig_value* opts, voxgig_value* ctrl,
                         PNError** err);
  BinaryResumeToken* (*token)(void* feature, Entity* entity, const char* slot);
  Entity* (*session_send)(void* feature, Entity* entity, BinarySource source, voxgig_value* opts,
                          voxgig_value* ctrl, PNError** err);
  BinarySessionToken* (*session_token)(void* feature, Entity* entity, PNError** err);
  Entity* (*session_resume)(void* feature, Entity* entity, const BinarySessionToken* token,
                            PNError** err);
  // An entity is about to be freed, with what is kept of it here.
  void (*forget)(void* feature, Entity* entity);
} BinaryApi;

// The transfer record: the handle's call, as the operation's own pipeline
// sees it (ctx->transfer). Owned by the call that made it.
typedef struct BinaryTransfer BinaryTransfer;
struct BinaryTransfer {
  const char* slot;
  const char* direction;
  int64_t count;
  int64_t total;   // -1: not known
  int attempt;
  int64_t status;
  bool ranged;
  int64_t start, length, last; // last > 0: the last bytes
  const char* if_match;
  const char* if_none_match;
  bool accept_whole;
  char* repr_digest;
  BinaryInfo info;
  bool has_info;
  // A stream() handed to the caller: the bytes are read after the record,
  // so it carries no count.
  bool streamed;
  // A resume: the If-Range validator sent, whether a final failure keeps
  // the partial, restarted as the resume plugin set it (-1: not set), and
  // the token continued (borrowed).
  const char* if_range;
  bool keep_partial;
  int restarted;
  const BinaryResumeToken* resume_from;
  // The feature's copy of a response body, called by the raw reader.
  PNError* (*receive)(BinaryTransfer* t, Context* ctx, Response* response);
  void (*tick)(BinaryTransfer* t, bool final);
  void* feature;
  // An upload session's run: its dialect, its phase ("offset" or "append"),
  // the headers it sends, and the answer's headers, kept as they arrive.
  const char* session_dialect; // NULL: not a session's run
  const char* session_phase;
  BinaryHeaders session_headers;
  BinaryHeaders session_answer;
};

// The record as a function value for ctrl.transfer, and back: NULL for any
// other value. The value holds the record, borrowed.
voxgig_value* binary_transfer_value(BinaryTransfer* t);
BinaryTransfer* binary_transfer_of(voxgig_value* v);

// Whether ctrl.signal says stop.
bool binary_aborted(Context* ctx);

// A response body as it arrives: a transport's `stream`, else its whole body.
// Up to n bytes into buf: their count, 0 at the end, *err on a failure.
size_t response_body_read(Response* r, uint8_t* buf, size_t n, PNError** err);
void response_body_cancel(Response* r);
// Lets go of the stream of a transport's answer that is not handed on.
void answer_body_cancel(voxgig_value* answer);

// A body streamed from its parts, part by part per attempt (7.4). Literal
// parts are owned by the plan; sources are the caller's.
typedef struct BodyPlanPart {
  const uint8_t* data;
  size_t len;
  BinarySource source; // reader set: a source part
} BodyPlanPart;
typedef struct BodyPlan {
  BodyPlanPart* parts;
  size_t n;
  char* type;
  // What a source failed with while the transport read it.
  PNError* failure;
  Context* ctx;
  size_t at;
  size_t off;
  bool opened;
} BodyPlan;

BodyPlan* body_plan_new(const char* type);
// A literal part, copied; a source part, borrowed.
void body_plan_add_bytes(BodyPlan* plan, const void* data, size_t len);
void body_plan_add_source(BodyPlan* plan, BinarySource source);
int64_t body_plan_size(const BodyPlan* plan); // -1: not known
bool body_plan_replayable(const BodyPlan* plan);
bool body_plan_spent(const BodyPlan* plan);
// One attempt: counts into ctx->transfer as it reads.
PNError* body_plan_open(BodyPlan* plan, Context* ctx);
size_t body_plan_read(BodyPlan* plan, uint8_t* buf, size_t n, PNError** err);
// Closes the reader an attempt left open: a request answered before its body
// was read lets its source go.
void body_plan_release(BodyPlan* plan);
voxgig_value* body_plan_describe(const BodyPlan* plan);

// ===========================================================================
// Control (mirrors core/control.rs)
// ===========================================================================

typedef struct Control {
  bool has_throw;
  bool throw_v;
  PNError* err;      // NULL until set
  voxgig_value* explain; // Map when supplied, else Noval
  char* actor;
  voxgig_value* paging;  // Map when supplied, else Noval
  // A binary feature transfer's record, else NULL (borrowed from the handle).
  BinaryTransfer* record;
  // A binary handle's {slot, direction}: Map when supplied, else Noval. A
  // read leaves the body under `bytes`, a string holding them.
  voxgig_value* transfer;
  // Cancels the request: a function value answering true once cancelled,
  // such as cancel_signal() over a flag another thread sets. Else Noval.
  voxgig_value* signal;
  char* accept;          // One of the point's declared response types; NULL when none.
  // Headers for this call alone, over the client's: Map when supplied, else Noval.
  voxgig_value* headers;
} Control;

Control* control_new(void);
bool control_has_explain(Control* c);
bool control_cancelled(Control* c);
// True once `signal` (a function value, as above) answers true.
bool signal_cancelled(voxgig_value* signal);
// A signal reading *flag: set it non-zero, from any thread, to cancel.
voxgig_value* cancel_signal(volatile int* flag);

// ===========================================================================
// Operation (mirrors core/operation.rs)
// ===========================================================================

struct Operation {
  char* entity;
  char* name;
  char* input;
  voxgig_value* points; // List
  voxgig_value* alias;  // Map or Noval
};

Operation* operation_new(voxgig_value* opmap);

// ===========================================================================
// Point (mirrors core/point.rs)
// ===========================================================================

struct Point {
  voxgig_value* args;
  voxgig_value* rename;
  char* method;
  char* orig;
  voxgig_value* parts;
  voxgig_value* params;
  voxgig_value* select;
  bool active;
  voxgig_value* relations;
  voxgig_value* alias;
  voxgig_value* transform;
  // The operation's declared servers, which the request goes to the first of
  // unless the caller gave a base: origins of the API for this point alone.
  voxgig_value* servers;
  voxgig_value* links;
};

Point* point_new(voxgig_value* altmap);

// One entry of a point's `args.params`, as the model declares it. The strings
// and the example are borrowed from the tree it was read from.
typedef struct ParamDef {
  const char* name;
  const char* orig;
  const char* type;
  const char* kind;
  bool reqd;
  voxgig_value* example;  // NULL when the model gives none
} ParamDef;

ParamDef param_def_from_value(voxgig_value* pd);

// ===========================================================================
// Spec (mirrors core/spec.rs)
// ===========================================================================

struct Spec {
  voxgig_value* parts;
  voxgig_value* headers;
  voxgig_value* alias;
  char* base;
  char* prefix;
  char* suffix;
  voxgig_value* params;
  voxgig_value* query;
  char* step;
  char* method;
  voxgig_value* body;
  char* url;
  char* path;
  // List: the query parameters prepare_auth placed, the credential the
  // request sends and the entity's match leaves out.
  voxgig_value* authquery;
  // Whether the path is a followed link's, not the route's.
  bool followed;
  // A body that streams from its sources, in place of `body`.
  BodyPlan* plan;
};

Spec* spec_new(voxgig_value* specmap);
voxgig_value* spec_to_value(Spec* s);
bool spec_authquery_has(Spec* s, const char* key);
// mutable string setters (free old, dup new)
void spec_set_step(Spec* s, const char* v);
void spec_set_method(Spec* s, const char* v);
void spec_set_url(Spec* s, const char* v);
void spec_set_path(Spec* s, const char* v);

// ===========================================================================
// Response (mirrors core/response.rs)
// ===========================================================================

struct Response {
  int64_t status;
  char* status_text;
  voxgig_value* headers;
  voxgig_value* json;
  voxgig_value* body;
  // An answer that names no body is read by its json alone.
  bool json_only;
  PNError* err;
  // Set by a transport that could not read a non-blank body as JSON.
  bool unreadable;
  // Set by a transport that stopped reading a success body past limit.buffer.
  bool overflow;
  // The transport contract's reader of the body (a function value: each
  // call answers the next chunk, or Noval at the end; called with "cancel"
  // it releases the body), else Noval.
  voxgig_value* stream;
  // Where response_body_read is in the chunk it holds.
  voxgig_value* pending;
  size_t pending_at;
  bool body_taken;
};

Response* response_new(voxgig_value* resmap);

// Whether an answer has a body to read. A null one is no content; one left
// out is read by the answer's json, unless its status or its length says none.
bool response_has_body(voxgig_value* res);

// A body that is not JSON. An HTTP failure keeps its own error (failed, whose
// message is extended in place), with the response described; otherwise the
// code tells a wrong content type from malformed JSON.
PNError* unreadable_body(Context* ctx, int64_t status, voxgig_value* headers,
                         voxgig_value* text, voxgig_value* sent, PNError* failed);

// A header's value under its name in any case; "" when it has none.
const char* response_header(voxgig_value* headers, const char* name);

// A response whose body is bytes: by the model, or by the type it declares.
bool response_is_binary(voxgig_value* point, const char* type);

// ===========================================================================
// SdkResult (mirrors core/result.rs)
// ===========================================================================

// Stream producer, attached by the streaming feature when it is active.
typedef voxgig_value* (*StreamFn)(void* ud); // returns a List of items

struct SdkResult {
  bool ok;
  int64_t status;
  char* status_text;
  voxgig_value* headers;
  voxgig_value* body;
  voxgig_value* text;     // The body verbatim, where the transport read it as text.
  PNError* err;
  voxgig_value* resdata;
  voxgig_value* resmatch;
  voxgig_value* paging;   // Noval unless paging feature
  bool streaming;
  StreamFn stream;
  void* stream_ud;
};

SdkResult* result_new(voxgig_value* resmap);
voxgig_value* result_to_value(SdkResult* r);

// ===========================================================================
// Feature (vtable; mirrors core/types.rs Feature trait)
// ===========================================================================

typedef struct FeatureVT {
  const char* (*name)(Feature*);
  bool (*active)(Feature*);
  voxgig_value* (*add_options)(Feature*); // NULL if none
  void (*init)(Feature*, Context* ctx, voxgig_value* options);
  // Hook dispatch by name (PostConstruct, PrePoint, ...). Default no-op.
  void (*hook)(Feature*, const char* name, Context* ctx);
  // Test-support: return a fresh snapshot Map of the feature's activity
  // counters (mirrors the rust feature `track`/state fields the behavioural
  // tests inspect). Optional — a feature that tracks nothing leaves this NULL,
  // and feature_track() then returns Noval.
  voxgig_value* (*track)(Feature*);
} FeatureVT;

struct Feature {
  const FeatureVT* vt;
  // subtype-specific state follows in the concrete allocation.
};

// ===========================================================================
// Fetcher (swappable transport; features wrap it in init)
// ===========================================================================

typedef voxgig_value* (*FetchFn)(Fetcher* self, Context* ctx, const char* url,
                                 voxgig_value* fetchdef, PNError** err);
struct Fetcher {
  FetchFn fn;
  void* state; // wrapping features store {inner, options, track} here
};

// The default live transport.
voxgig_value* fetcher_util(Fetcher* self, Context* ctx, const char* url,
                           voxgig_value* fetchdef, PNError** err);

// The GET-only guard: its refusal of a request with this method, or NULL.
PNError* fetcher_getonly_refusal(Context* ctx, const char* fullurl, const char* method);

// The SDK's own HTTP/1.1 client (utility/http.c), which fetcher_util calls
// when no system.fetch is supplied: a transport-shaped response map, or
// NULL with a coded error.
voxgig_value* http_fetch(Context* ctx, const char* url, voxgig_value* fetchdef, PNError** err);
// The same for one hop of the chain of redirects that began at `first`.
voxgig_value* http_fetch_hop(Context* ctx, const char* first, const char* url,
                             voxgig_value* fetchdef, PNError** err);

// The API's origins, and the bare request sent to any other (utility/origin.c).
char* origin_of(const char* url); // malloc'd, "" for no http or https origin
voxgig_value* link_origins(voxgig_value* link);
voxgig_value* server_url(Context* ctx, voxgig_value* server); // { url, missing }
bool api_origin(Context* ctx, const char* url, voxgig_value* link); // link may be NULL
// A bare request's record is a function value, which answers a copy of the
// { url, method, headers } it was built with.
voxgig_value* mark_bare(const char* url, voxgig_value* fetchdef);
bool is_bare(voxgig_value* fetchdef);
// The client's own tls trust judges the API's origins, and where a request that
// is not bare began, as its credentials went there.
bool trust_holds(Context* ctx, const char* url, const char* first, voxgig_value* fetchdef);
voxgig_value* bare_of(Context* ctx, const char* url, voxgig_value* fetchdef); // NULL when none
PNError* bare_refusal(Context* ctx, const char* url, voxgig_value* fetchdef, voxgig_value* bare);
voxgig_value* bare_checked(Context* ctx, const char* url, voxgig_value* fetchdef, PNError** err);
Fetcher* bare_guard(Fetcher* inner);
// What is given holds the method, headers, body, reopen, signal and transfer.
voxgig_value* bare_request(Context* ctx, const char* url, voxgig_value* given, PNError** err);

// ===========================================================================
// Utility bundle (mirrors core/utility_type.rs)
// ===========================================================================

// A multipart boundary, malloc'd; the caller frees it.
typedef char* (*BoundaryFn)(Context* ctx);

struct Utility {
  Fetcher* fetcher;      // swappable
  voxgig_value* custom;  // Map of caller-supplied utility callables
  // Swappable; NULL when this SDK was generated without a multipart encoder.
  BoundaryFn multipart_boundary;
};

Utility* utility_new(void);
Utility* utility_copy(Utility* src);
voxgig_value* utility_fetch(Utility* u, Context* ctx, const char* url,
                            voxgig_value* fetchdef, PNError** err);

// ===========================================================================
// Entity (vtable; mirrors core/types.rs Entity + ProjectNameEntityBase)
// ===========================================================================

// Every operation resolves to the ENTITY, not the raw data. `list` resolves
// to a NULL-terminated array of them, one per record; the record is reached
// through `data`.
//
// `voxgig_value` cannot carry an entity - it is a closed data union
// (UNDEF|NULL|BOOL|INT|DOUBLE|STRING|LIST|MAP|FUNC|SENTINEL), and adding a
// variant to a general-purpose struct library to hold SDK objects would be
// wrong - so the CONTRACT lives in these signatures instead.
typedef struct EntityVT {
  const char* (*get_name)(Entity*);
  Entity* (*make)(Entity*);
  voxgig_value* (*data)(Entity*, voxgig_value* args);   // args NULL => none
  voxgig_value* (*matchv)(Entity*, voxgig_value* args); // args NULL => none

  // A remove resolves to the entity, marked deleted. The instance KEEPS the
  // data it held - a caller can still read what was deleted - but it is no
  // longer a live record.
  void (*mark_deleted)(Entity*);
  bool (*deleted)(Entity*);

  // CRUD ops (ProjectNameEntityBase). On error set *err and return NULL.
  Entity* (*load)(Entity*, voxgig_value* reqmatch, voxgig_value* ctrl, PNError** err);
  // Returns a NULL-terminated Entity* array (never NULL on success).
  Entity** (*list)(Entity*, voxgig_value* reqmatch, voxgig_value* ctrl, PNError** err);
  Entity* (*create)(Entity*, voxgig_value* reqdata, voxgig_value* ctrl, PNError** err);
  Entity* (*update)(Entity*, voxgig_value* reqdata, voxgig_value* ctrl, PNError** err);
  Entity* (*patch)(Entity*, voxgig_value* reqdata, voxgig_value* ctrl, PNError** err);
  Entity* (*remove)(Entity*, voxgig_value* reqmatch, voxgig_value* ctrl, PNError** err);

  // A create, update or patch with sources for binary fields beside the
  // data: n of them, borrowed for the call.
  Entity* (*create_with)(Entity*, voxgig_value* reqdata, const BinaryField* sources, size_t n,
                         voxgig_value* ctrl, PNError** err);
  Entity* (*update_with)(Entity*, voxgig_value* reqdata, const BinaryField* sources, size_t n,
                         voxgig_value* ctrl, PNError** err);
  Entity* (*patch_with)(Entity*, voxgig_value* reqdata, const BinaryField* sources, size_t n,
                        voxgig_value* ctrl, PNError** err);
  // The entity's binary slots, sorted by name: *n of them, NULL when none.
  const BinarySlotDef* (*binary_slots)(Entity*, size_t* n);
  // The client the entity is bound to.
  ProjectNameSDK* (*client)(Entity*);
  // An upload session entity's fact, else NULL; and where the binary
  // feature keeps its record of this instance.
  const BinarySessionDef* session;
  BinarySessionState** (*session_state)(Entity*);
  void (*end)(Entity*); // entity_free
  // The record itself, borrowed: `data` copies it, and runs a hook that can
  // clean in its turn. NULL where the entity holds none.
  voxgig_value* (*held_data)(Entity*);
} EntityVT;

// An entity is its maker's to free, and one an operation resolves to is the
// entity the operation was called on. Each keeps its client, so either may go
// first. Neither is freed while a call of it runs.
void entity_free(Entity* e);
void entity_list_free(Entity** list);

// The vtable calls, NULL-safe for an entity whose vtable predates them.
Entity* entity_create_with(Entity* e, voxgig_value* data, const BinaryField* sources, size_t n,
                           voxgig_value* ctrl, PNError** err);
Entity* entity_update_with(Entity* e, voxgig_value* data, const BinaryField* sources, size_t n,
                           voxgig_value* ctrl, PNError** err);
Entity* entity_patch_with(Entity* e, voxgig_value* data, const BinaryField* sources, size_t n,
                          voxgig_value* ctrl, PNError** err);

struct Entity {
  const EntityVT* vt;
  size_t readers; // BinaryReadStreams not yet freed, each of which keeps it
  // subtype-specific state follows.
};

// ===========================================================================
// Context (mirrors core/context.rs). Plain heap struct — single threaded;
// fields are mutated in place. A call's ends with the call.
// ===========================================================================

// Construction spec (rust CtxSpec). Unset fields are NULL / empty string.
typedef struct CtxSpec {
  const char* opname;       // NULL => ""
  ProjectNameSDK* client;
  Utility* utility;
  voxgig_value* ctrl;       // caller ctrl map (NULL => none)
  Control* ctrl_obj;        // existing control (NULL => none)
  voxgig_value* meta;
  voxgig_value* config;
  voxgig_value* entopts;
  voxgig_value* options;
  voxgig_value* cleancfg;
  voxgig_value* optable;    // NULL => the base context's
  Entity* entity;
  voxgig_value* shared;
  voxgig_value* data;
  voxgig_value* reqdata;
  voxgig_value* mtch;
  voxgig_value* reqmatch;
  voxgig_value* point;
  Spec* spec;
  SdkResult* result;
  Response* response;
  // The sources a create, update or patch was given: borrowed for the call.
  const BinaryField* sources;
  size_t nsources;
} CtxSpec;

// ctx.out staging kinds.
enum { OUT_NONE = 0, OUT_VAL = 1, OUT_ERR = 2 };

struct Context {
  char* id;
  // ctx.out staging (typed slots the pipeline stages read/write).
  int out_point_kind;         // OUT_NONE/OUT_VAL/OUT_ERR
  voxgig_value* out_point_val;
  PNError* out_point_err;
  Spec* out_spec;
  // A PreSpec hook (e.g. validate) rejecting the operation. `out_spec` above
  // is a Spec, so it cannot carry the error the way go's `out["spec"]` map
  // slot does; this is the same seam as out_point_err, one stage later.
  PNError* out_spec_err;
  Response* out_request;
  Response* out_response;
  SdkResult* out_result;
  voxgig_value* out_extra;    // Map for arbitrary feature-stashed values

  Control* ctrl;
  voxgig_value* meta;
  ProjectNameSDK* client;
  Utility* utility;
  Operation* op;
  voxgig_value* point;
  voxgig_value* config;
  voxgig_value* entopts;
  // The validated options, as a hook sees them. C cannot stop a write here;
  // a context made from a client reads its option table instead.
  voxgig_value* options;
  // The clean registry, beside the options rather than in them.
  voxgig_value* cleancfg;
  // The option table make_options builds, a List; NULL on a context built by hand.
  voxgig_value* optable;
  Response* response;
  SdkResult* result;
  Spec* spec;
  voxgig_value* data;
  voxgig_value* reqdata;
  voxgig_value* mtch;
  voxgig_value* reqmatch;
  Entity* entity;
  voxgig_value* shared;

  // The sources the call was given (borrowed), never inherited.
  const BinaryField* given;
  size_t ngiven;
  // Set once the binary values of the point are lifted out of reqdata;
  // `lifted` then maps each name lifted from the data to its value.
  bool sources_lifted;
  voxgig_value* lifted;
  // A binary feature transfer's record (ctrl->record), else NULL.
  BinaryTransfer* transfer;
};

Context* context_new(CtxSpec spec, Context* basectx);
PNError* context_make_error(Context* ctx, const char* code, const char* msg);
Utility* context_util(Context* ctx);
// The context as a record, CLEANED: it leaves the pipeline (a logger, an
// error dump), while the live fields stay raw for the pipeline's own use.
// context_str is its JSON, malloc'd.
voxgig_value* context_to_value(Context* ctx);
char* context_str(Context* ctx);

// ctx.out helpers. A value or an error that a hook sets is its answer, which
// the call takes over.
void ctx_out_set_point_val(Context* ctx, voxgig_value* v);
void ctx_out_set_point_err(Context* ctx, PNError* e);
void ctx_out_set_spec_err(Context* ctx, PNError* e);
voxgig_value* ctx_out_extra_get(Context* ctx, const char* key);
void ctx_out_extra_set(Context* ctx, const char* key, voxgig_value* v);

// ===========================================================================
// SDK client (mirrors Main.fragment ProjectNameSDK) — generic fields.
// ===========================================================================

struct ProjectNameSDK {
  char* mode;             // "live" | "test"
  // The validated options, the client's own: the option table shares their
  // maps, and sdk_options copies them. C cannot stop a write here.
  voxgig_value* _options;
  Utility* utility;
  // feature list (dynamic array of Feature*).
  Feature** features;
  size_t features_len;
  size_t features_cap;
  Context* rootctx;
  // The active binary feature's answers, else NULL.
  BinaryApi* binary;
  // A signing feature's signer, which the base transport asks to sign each
  // redirect hop it follows itself; NULL where none is installed.
  Fetcher* signer;
  // What the client made, freed with the last that holds it: the program,
  // until projectname_sdk_free, and each entity.
  struct v_scope* memory;
  size_t holders;
};

// Feature-list mutation (used by feature_add).
void sdk_features_push(ProjectNameSDK* sdk, Feature* f);
void sdk_features_insert(ProjectNameSDK* sdk, size_t i, Feature* f);
void sdk_features_replace(ProjectNameSDK* sdk, size_t i, Feature* f);

voxgig_value* sdk_options(ProjectNameSDK* sdk); // a copy of what the client reads
Utility* sdk_get_utility(ProjectNameSDK* sdk);      // utility_copy
Context* sdk_get_root_ctx(ProjectNameSDK* sdk);

// Constructors / prepare / direct are in the generated client.c:
ProjectNameSDK* projectname_sdk_new(voxgig_value* options, PNError** err);
void projectname_sdk_free(ProjectNameSDK* sdk);
ProjectNameSDK* test_sdk(voxgig_value* testopts, voxgig_value* sdkopts);
voxgig_value* sdk_prepare(ProjectNameSDK* sdk, voxgig_value* fetchargs, PNError** err);
voxgig_value* sdk_direct(ProjectNameSDK* sdk, voxgig_value* fetchargs, PNError** err);
voxgig_value* sdk_graphql(ProjectNameSDK* sdk, const char* query,
                          voxgig_value* variables, voxgig_value* ctrl,
                          PNError** err);

// Generated config (core/config.c).
voxgig_value* make_config(void);
voxgig_value* shared_config(void);

// Generated schemas (core/schema.c): the model's option spec, which
// make_options validates client options against, and the per-entity field
// specs. The shared_* accessors parse once and hand back a value that is
// READ-ONLY to the caller, exactly as shared_config does.
voxgig_value* make_optspec(void);
voxgig_value* shared_optspec(void);
voxgig_value* make_entityspec(void);
voxgig_value* shared_entityspec(void);
Feature* make_feature(const char* name);

// ===========================================================================
// Option table (core/schema.c, utility/option.c)
// ===========================================================================

// A former form of an option, refused before validation: where it was set,
// the kind of value it took there, and the code and words of the refusal.
typedef struct OptionEarlier {
  const char* at;
  const char* from;
  const char* code;
  const char* text;
} OptionEarlier;

// An option as the generated table holds it, by its record: its slot in the
// table make_options builds, the path a caller sets it at, and, where the
// model moved it, the generator's path as `home`.
typedef struct OptionEntry {
  const char* id;
  size_t slot;
  const char* path;
  const char* home;        // NULL: not moved
  const char* const* was;  // Earlier paths a caller is refused at, NULL-terminated; or NULL
  bool active;
  bool required;
  bool secret;
  const char* retired;     // Why a caller may not set it, else NULL
  const char* unused;      // Why no scheme of the SDK reads it, else NULL
  const OptionEarlier* earlier; // A former form a caller is refused, else NULL
  const char* dflt;        // An off option's default, or the list or integer an
                           // active one holds where the caller gives none, as JSON
  const char* example;     // What a test gives it where the model requires it,
                           // as JSON
  const char* feature;     // A feature option's feature, and the key its source reads
  const char* key;
  int derived;             // 1 + the place of a derived value; 0 for an option
} OptionEntry;

extern const OptionEntry OPTION_ENTRIES[];
extern const size_t OPTION_COUNT;

// The values make_options derives, read as an option is:
// option_value(ctx, DERIVED.testmode) says whether the client is in test mode.
typedef struct OptionDerivedEntries {
  const OptionEntry* featureorder;
  const OptionEntry* testmode;
  const OptionEntry* set;
  const OptionEntry* allowmethod;
  const OptionEntry* allowop;
  const OptionEntry* server;
} OptionDerivedEntries;

extern const OptionDerivedEntries DERIVED;

typedef struct OptionDerived {
  voxgig_value* featureorder;
  voxgig_value* testmode;
  voxgig_value* set;
  voxgig_value* allowmethod;
  voxgig_value* allowop;
  voxgig_value* server;
} OptionDerived;

// The entry of an option by its id; NULL where the SDK carries none.
const OptionEntry* option_entry(const char* id);
// The path a caller sets an option at, by its id.
const char* option_path(const char* id);
// Each read answers Noval where the option is unset.
voxgig_value* option_value(Context* ctx, const OptionEntry* entry);
voxgig_value* config_option(Context* ctx, const OptionEntry* entry);
voxgig_value* option_at(Context* ctx, const char* path);
voxgig_value* feature_option(Context* ctx, const char* name, const char* key);
// The path of a feature's option, malloc'd.
char* feature_path(const char* name, const char* key);
bool feature_on(Context* ctx, const char* name);
bool secrets_active(Context* ctx);
// A feature's options keyed as its source reads them: what its init receives.
voxgig_value* feature_options(Context* ctx, const char* name);
voxgig_value* make_option_table(voxgig_value* opts, OptionDerived derived);

// A refusal of an option set in a former form or path, retired or unused: its
// code, the path a caller set, and the words that follow it, malloc'd.
typedef struct OptionRefusal {
  const char* code;
  const char* at;
  char* text;
} OptionRefusal;

// The refusal for the deepest path a caller set in a former form or path, or
// at all where retired or unused, the first by slot of paths as deep.
bool refused_option(voxgig_value* opts, OptionRefusal* out);
// A value's kind as the table's former forms name it.
const char* option_kind(voxgig_value* val);
// The client's set of schemes, borrowed: NULL where auth is off, the first
// for a context built by hand.
voxgig_value* option_auth_set(Context* ctx);
// The client's set whether or not auth is off, borrowed. NULL where the API
// declares none.
voxgig_value* option_declared_set(Context* ctx);
// A credential's value, owned: what the secrets feature resolved, else the option's.
voxgig_value* option_held(Context* ctx, const char* id);
// Unused here, kept for a project's own code: the set's first scheme, borrowed.
voxgig_value* option_auth_scheme(Context* ctx);
voxgig_value* option_declared_scheme(Context* ctx);
// The id of the option a slot of a scheme reads, borrowed; the credential's
// slot where slot is NULL. NULL where the scheme has none.
const char* option_slot_id(voxgig_value* scheme, const char* slot);
// The value of the option a slot of a scheme reads, owned.
voxgig_value* option_slot_value(Context* ctx, voxgig_value* scheme, const char* slot);
// A map of the names an allow option lists, upper-cased.
voxgig_value* allow_set(voxgig_value* list);
bool allows(voxgig_value* set, const char* item);
// An allow option's names joined by commas, as a refusal quotes them; malloc'd.
char* allow_text(voxgig_value* list);
// A value at a dotted path: borrowed by option_lookup, which says whether it
// is set, null included; owned from option_walk.
bool option_lookup(voxgig_value* node, const char* path, voxgig_value** out);
voxgig_value* option_walk(voxgig_value* node, const char* path);
void option_place(voxgig_value* map, const char* path, voxgig_value* val);

// The plugin DEFINITIONS the model selected for one feature's chain - the c
// peer of go's core.FeaturePlugins(name). Each entry is a `Definition*` from
// the vendored voxgig/plugin (feature/secrets/plugin/catalog.h), typed void*
// here because core/ must never name a gated feature's types: the accessor
// exists in every generated config.c, and answers *n = 0 / NULL for a
// feature with no plugins or an SDK that never selected the feature. A
// feature casts the array back at the one place it hands the list to the
// vendored library.
void** feature_plugins(const char* name, size_t* n);

// ===========================================================================
// Utility builder prototypes (utility/*.c). Fallible ones take PNError** err.
// ===========================================================================

voxgig_value* clean_util(Context* ctx, voxgig_value* val);
char* clean_str(Context* ctx, const char* val); // returns malloc'd
// Register a secret value the SDK will mask from now on, through a context
// or straight against the clean registry a feature holds.
void clean_add_util(Context* ctx, const char* value);
void clean_add_cfg(voxgig_value* cleancfg, const char* value);
// Register a value that is a secret of the context's call, with which it ends.
void clean_add_call_util(Context* ctx, const char* value);
bool clean_key_util(Context* ctx, const char* key);
bool clean_secret_util(Context* ctx, const char* key, const char* value);
voxgig_value* clean_cfg(voxgig_value* cleancfg, voxgig_value* val);
voxgig_value* clean_make_config(voxgig_value* cleanopts);
// The strings a list holds; anything else holds none.
voxgig_value* clean_values(voxgig_value* values);
// Each clean setting's default, by the key after `clean.`.
voxgig_value* clean_defaults(void);
void clean_add_sensitive_cfg(voxgig_value* cleancfg, voxgig_value* val);
void clean_add_secret_cfg(voxgig_value* cleancfg, voxgig_value* val);
void clean_add_sensitive_util(Context* ctx, voxgig_value* val);
void clean_error_util(Context* ctx, PNError* err);
char* clean_base64(const char* in); // returns malloc'd
voxgig_value* done_util(Context* ctx, PNError** err);
void clean_explain_util(Context* ctx);
voxgig_value* make_error_util(Context* ctx, PNError* err, PNError** out);
void feature_add_util(Context* ctx, Feature* f);
void feature_hook_util(Context* ctx, const char* name);
void feature_init_util(Context* ctx, Feature* f);
voxgig_value* make_fetch_def_util(Context* ctx, PNError** err);
Context* make_context_util(CtxSpec spec, Context* basectx);
voxgig_value* make_options_util(Context* ctx, PNError** err);
// The secrets and station features supply the credential at the transport,
// after the construction check and the auth step.
bool make_options_secrets_active(voxgig_value* options);
// The first digest a signing scheme needs that this SDK cannot compute, or NULL.
const char* make_options_uncarried_digest(voxgig_value* scheme);
char* make_options_digest_refusal(const char* sdkname, const char* scheme, const char* digest);
Response* make_request_util(Context* ctx, PNError** err);
Response* make_response_util(Context* ctx, PNError** err);
SdkResult* make_result_util(Context* ctx, PNError** err);
voxgig_value* make_point_util(Context* ctx, PNError** err);

// The custom action a call names: `$action` in its own request argument
// (reqdata for a data op, else reqmatch), never in a response. Borrowed from
// that request map; NULL when there is none.
const char* op_action(Context* ctx);

// The keys an operation is looked up and filed by, most specific first:
// `<entity>.<op>:<action>`, `<entity>.<op>`, `<op>`, `*`. Each item is
// malloc'd and owned by the OpKeys; op_keys_free releases them.
typedef struct {
  char* items[4];
  size_t len;
} OpKeys;
OpKeys op_keys(Context* ctx);
void op_keys_free(OpKeys* keys);

// The key a call is filed under where a consumer reads it: the first op key
// with the action cleaned. Malloc'd; the caller frees it.
char* op_file_key(Context* ctx);
Spec* make_spec_util(Context* ctx, PNError** err);
char* make_url_util(Context* ctx, PNError** err); // malloc'd
// The lengths of a URL's or a path's route and of its query with the ?; a fragment is the rest.
void part_url(const char* url, size_t* route, size_t* query);
voxgig_value* param_util(Context* ctx, const ParamDef* paramdef);
voxgig_value* param_value(Context* ctx, voxgig_value* point, const char* key);
const char* param_alias(voxgig_value* point, const char* key); // NULL when none
voxgig_value* param_default(Context* ctx, const char* name, const char* orig); // orig may be NULL
voxgig_value* direct_args(Context* ctx, voxgig_value* passed, PNError** err);
voxgig_value* direct_params(Context* ctx, const char* path, voxgig_value* params);
voxgig_value* call_args(Context* ctx, const char* kind); // list of [name, wire, val, held]
bool through_handle(Context* ctx); // whether an entity's binary handle makes the call
voxgig_value* handle_arg(Context* ctx, voxgig_value* point, const char* kind, voxgig_value* arg);
Spec* prepare_auth_util(Context* ctx, PNError** err);
voxgig_value* prepare_body_util(Context* ctx, PNError** err);
char* header_lower(const char* name); // malloc'd
void drop_header(voxgig_value* headers, const char* name);
// What the simple style of a path or a header sends: a list's items, or a map's
// names and values in turn, without a null one.
voxgig_strvec simple_items(voxgig_value* val);
// The text a value goes out as in a URL, a header or a cookie, malloc'd: its
// own, or the JSON text of a list or a map.
char* wire_text(voxgig_value* val);
bool is_flat(voxgig_value* val); // whether it is a list that holds no list or map
voxgig_value* deep_pairs(const char* name, voxgig_value* val); // list of [name, val]
char* header_text(const char* name, voxgig_value* val); // malloc'd
voxgig_value* map_copied(voxgig_value* val);
voxgig_value* direct_ctrl(voxgig_value* fetchargs);
// Names, each after the place it is sent in, as header:x-key; the caller
// frees a list it is given (utility/prepare_headers.c).
void names_add(voxgig_strvec* names, const char* where, const char* name);
bool names_hold(const voxgig_strvec* names, const char* where, const char* name);
voxgig_strvec own_names(Context* ctx);
voxgig_strvec sent_names(Context* ctx);
voxgig_strvec credential_names(Context* ctx, size_t most);
bool scheme_carried(Context* ctx, voxgig_value* scheme, bool lone, const voxgig_strvec* names);
voxgig_strvec drop_caller(Context* ctx, voxgig_value* headers, const voxgig_strvec* own,
                          voxgig_value** lacking, size_t nlacking);
void register_caller(Context* ctx, const voxgig_strvec* own);
void register_query(Context* ctx, const char* url, voxgig_value* params);
voxgig_strvec sent_cookies(voxgig_value* headers, const voxgig_strvec* names);
void set_cookie(voxgig_value* headers, const char* name, const char* value);
// The media types a point declares (utility/media.c).
bool media_is_json(const char* media);
char* media_accept_of(voxgig_value* point);
// Every response type a point declares, in model order, as a list.
voxgig_value* media_declared(voxgig_value* point);
// The declared type a call names, in its declared spelling; NULL when undeclared.
const char* media_chosen(voxgig_value* point, const char* accept);
bool media_is_raw_request(voxgig_value* point);
bool media_is_json_request(voxgig_value* point);
void media_headers(voxgig_value* point, voxgig_value* headers);
voxgig_value* media_raw_body(voxgig_value* reqdata);
// The bytes sent for a definition's body, NULL for none. `made` is the caller's to free.
const char* media_sent_bytes(voxgig_value* body, size_t* len, char** made);
// A server's event stream: text, and no record. A 204 or a 304 has no body.
bool media_is_event_stream(int64_t status, voxgig_value* headers);
voxgig_value* prepare_headers_util(Context* ctx);
const char* prepare_method_util(Context* ctx); // lives as long as the call
voxgig_value* prepare_params_util(Context* ctx);
char* prepare_path_util(Context* ctx); // malloc'd
voxgig_value* prepare_query_util(Context* ctx);
const char* graphql_error_code(voxgig_value* gqlerr);
voxgig_value* graphql_body_util(Context* ctx);
bool graphql_errors_util(Context* ctx);
#define GRAPHQL_CONTENT_TYPE "application/json"
SdkResult* result_basic_util(Context* ctx);
SdkResult* result_body_util(Context* ctx);
// An event stream where the model gives JSON. A list keeps its error: a stream
// is no list of records.
bool result_is_event_answer(Context* ctx, int64_t status, voxgig_value* headers);
// Whether the record is an event stream's text, which no response transform reads.
bool result_is_event_record(Context* ctx);
// The whole body as text, within limit.buffer; NULL with *err set past it.
voxgig_value* result_read_text(Context* ctx, PNError** err);
// A body past its bound, by its declared length or, where that is -1, its count.
PNError* result_too_large(Context* ctx, const char* code, size_t max, long long declared);

// ---- body codecs (utility/binary.c, utility/codec/*.c) ----------------------

// An encoder: the content type in *type (malloc'd) and the body, a string
// holding the bytes; NULL with *err set on a refusal.
typedef voxgig_value* (*CodecEncodeFn)(Context* ctx, voxgig_value* data, char** type,
                                       PNError** err);
// The bounded raw read of a success response into ctx->result or the
// transfer; an error on a refusal.
typedef PNError* (*CodecReadFn)(Context* ctx);

// The codecs this model's points use, GENERATED per model
// (utility/codec/index.c): a codec the model does not use is NULL.
typedef struct CodecTable {
  CodecEncodeFn form;
  CodecEncodeFn multipart;
  BoundaryFn multipart_boundary;
  CodecReadFn raw;
} CodecTable;
extern const CodecTable codec_table;

// One value a form or multipart body carries, in wire order. The content
// is `bytes` (len of them): borrowed from the source or the value, or owned
// by `own` when it had to be written.
typedef struct BodyItem {
  const char* name;
  bool binary;
  const char* media;          // the field's declared media, or NULL
  const BinarySource* source; // the given source, or NULL
  const char* bytes;
  size_t len;
  char* own;
} BodyItem;

// The items of the point's body, malloc'd (*n of them); free with
// binary_body_items_free.
BodyItem* binary_body_items(Context* ctx, voxgig_value* data, size_t* n);
void binary_body_items_free(BodyItem* items, size_t n);
// A plain value as the text of a form pair or a multipart part, malloc'd.
char* binary_item_text(voxgig_value* val, size_t* len);
// The data keys whose values are file content, as a List of strings.
voxgig_value* binary_names(voxgig_value* point);
PNError* binary_lift_sources(Context* ctx);
PNError* binary_bytes_refused(Context* ctx);
// The client option limit.buffer, else the option spec's default.
size_t binary_max_buffer(Context* ctx);
// Whether a successful response to this point is read raw, to limit.buffer.
bool binary_raw_response(voxgig_value* point);
// The lifted value under a name (the given source wins), NULL for none.
const BinarySource* binary_lifted_source(Context* ctx, const char* name);
SdkResult* result_headers_util(Context* ctx);
voxgig_value* transform_request_util(Context* ctx);
voxgig_value* canonical_request(voxgig_value* point, voxgig_value* data);
voxgig_value* transform_response_util(Context* ctx);
voxgig_value* form_path(voxgig_value* form);

// A file transfer, wherever the transport sees one (utility/transfer.c).
// The view borrows what it names: the fetch definition's transfer, else the
// call's (ctx->transfer, else ctrl->transfer).
typedef struct {
  bool present;
  const char* direction; // "read" or "write"
  const char* slot;
  BinaryTransfer* record; // the binary feature's, else NULL
  voxgig_value* map;      // a core handle's {slot, direction}, else NULL
} TransferView;
bool transfer_view(Context* ctx, voxgig_value* fetchdef, TransferView* out);
// A numeric option: a whole number within a safe integer, at least min;
// anything else, a string included, takes the fallback, never "no limit".
int64_t transfer_numeric_option(voxgig_value* v, int64_t fallback, int64_t min);
// options.feature.binary.connect / .idle in ms, with their defaults; 0 is off.
int64_t transfer_limit(Context* ctx, const char* name);
// A numeric header, digits only: absent when missing or not all digits,
// unfit when it does not fit a safe integer.
typedef enum { TRANSFER_INT_ABSENT, TRANSFER_INT_VALUE, TRANSFER_INT_UNFIT } TransferInt;
TransferInt transfer_header_integer(voxgig_value* headers, const char* name, int64_t* out);
// `bytes <first>-<last>/<total or *>`, digits only within a safe integer,
// first <= last < total (total -1 when `*`); false for anything else.
typedef struct { int64_t first, last, total; } TransferRange;
bool transfer_content_range(const char* header, TransferRange* out);
// A 206's range is the one the transfer asked for: { start, length } to its
// end or the file's, { last } the file's last bytes, all of them.
bool transfer_range_answered(const BinaryTransfer* t, const TransferRange* answered);
// A failure while a body was read, as the SDK's own: a binary_, timeout or
// request_aborted error stands; any other is binary_truncated, its cause kept.
PNError* transfer_body_failure(Context* ctx, PNError* err, int64_t count, int64_t total);
void transfer_essence(const char* type, char* out, size_t cap);
// The codings an answer lists, "" where it lists none but identity.
void transfer_content_coding(voxgig_value* headers, char* out, size_t cap);
bool transfer_declared_type(voxgig_value* point, const char* answered);
// What a file answer must be before a byte of it is taken: uncoded where
// identity holds, and of a type the operation declares. Its essence into type.
PNError* transfer_answered_file(Context* ctx, voxgig_value* headers, bool identity, char* type,
                                size_t cap);
// A body's count against its declared length (-1: none): past it as it
// arrives, short of it at the end.
PNError* transfer_length_failure(Context* ctx, int64_t count, int64_t length, bool ended);
// How much of text fits max bytes, cut at a UTF-8 character boundary.
size_t transfer_cut_utf8(const char* text, size_t max);
// The binary feature's clock: its `now` option, else the process clock.
int64_t transfer_now(Context* ctx);
PNError* transfer_timeout_error(Context* ctx, const char* kind, int64_t ms);
// A request outlived the limit its definition sets.
PNError* request_timeout_error(Context* ctx, int64_t ms);
// Why a transfer may not take a redirect hop from one URL to another, or
// NULL. A static string.
const char* transfer_hop_refusal(Context* ctx, bool upload, const char* from, const char* to);
bool transfer_same_origin(const char* a, const char* b);
// A request whose body was built from a binary source.
bool transfer_carries_file(Context* ctx);
// A transfer, or a request that carries a file: held to the hop rule
// whatever fetch sends it.
bool transfer_governed(Context* ctx);
PNError* transfer_redirect_refused(Context* ctx, int64_t status, const char* why);
// What a capability URL holds that is a secret, each part given to `add`: the
// whole of it, its host, path and query, its query, and each value there that
// may be one.
void transfer_capability_forms(Context* ctx, const char* url,
                               void (*add)(Context* ctx, const char* form));
void transfer_register_capability(Context* ctx, const char* url);
// A Location an answer gives on another origin than the request's is a
// capability from the moment the answer arrives; a same-origin one is not.
void transfer_register_location(Context* ctx, const char* requested, voxgig_value* headers);
// A Location resolved against the URL that answered with it, malloc'd; NULL
// when the base has no scheme.
char* transfer_resolve_location(const char* base, const char* location);
// A URL's scheme://host[:port] (lower case, no default port, no userinfo)
// into out; false when it is not a URL with a host.
bool transfer_origin(const char* url, char* out, size_t cap);
// A URL whose host the binary feature's hosts option names.
bool transfer_host_listed(Context* ctx, const char* url);
// A method that may be sent again, or a request the idempotency feature keyed.
bool transfer_idempotent(Context* ctx, voxgig_value* fetchdef);
// The error of a request that failed and cannot go again, with its failure,
// an error or else the answer, as the cause.
PNError* transfer_body_spent(Context* ctx, voxgig_value* out, PNError* e, const char* again);
// The definition for another attempt: a body that streams is a fresh copy,
// NULL where its sources can be read only once.
voxgig_value* transfer_resend(voxgig_value* fetchdef);
// The bytes the call's transfer moved, never the bytes; false for none;
// -1 for a stream() handed to the caller, whose bytes are read after.
bool transfer_moved(Context* ctx, const char** slot, const char** direction, int64_t* bytes);
// A supplied fetch called under the transfer's limits, checked at each
// request body pull, at its return and at each response chunk.
typedef voxgig_value* (*TransferSend)(void* user, voxgig_value* fetchdef, PNError** err);
voxgig_value* transfer_timed_fetch(Context* ctx, voxgig_value* fetchdef,
                                   TransferSend send, void* user, PNError** err);

// Faults inside a body: `spec` is { cut: { after, times }, stall: { after,
// ms, times }, corrupt: { at, times } }, each counted down per answer it
// applied to; a stall sleeps through options' `sleep` where it has one.
typedef struct TransferFaults TransferFaults;
TransferFaults* transfer_faults_new(voxgig_value* spec, voxgig_value* options);
voxgig_value* transfer_faults_apply(TransferFaults* f, Context* ctx, voxgig_value* res,
                                    voxgig_value* fetchdef);

// SHA-256 and SHA-512 (utility/sha2.c). sha2_new answers NULL for any other
// algorithm name; sha2_finish writes the digest, answers its length and
// frees the state. The strings are malloc'd for the caller.
typedef struct Sha2 Sha2;
Sha2* sha2_new(const char* algorithm);
void sha2_update(Sha2* h, const uint8_t* data, size_t len);
size_t sha2_finish(Sha2* h, uint8_t out[64]);
// A copy of the running state, to finish while the original goes on.
Sha2* sha2_copy(const Sha2* h);
char* sha2_base64(const char* algorithm, const uint8_t* data, size_t len);
char* base64_encode(const uint8_t* in, size_t n);

// json parse (utility/jsonparse.c) — wraps voxgig_parse_json.
voxgig_value* json_parse(const char* text); // returns Noval on error
const char* json_text(const char* text); // a body's text past a byte-order mark at its start

// ===========================================================================
// Feature option readers (feature/support.c; mirrors feature/support.rs)
// ===========================================================================

bool fopt_bool(voxgig_value* options, const char* key, bool def);
int64_t fopt_int(voxgig_value* options, const char* key, int64_t def);
double fopt_num(voxgig_value* options, const char* key, double def);
const char* fopt_str(voxgig_value* options, const char* key, const char* def); // borrowed
voxgig_value* fopt_map(voxgig_value* options, const char* key); // Map or Noval
voxgig_value* fopt_list(voxgig_value* options, const char* key); // List or Noval
// Injectable clock/sleep read from options; call these directly.
int64_t fopt_now_call(voxgig_value* options);       // now()
void fopt_sleep_call(voxgig_value* options, int64_t ms);
// Sleeps as fopt_sleep_call does, polling fetchdef's signal; true once it is
// cancelled.
bool fwait(voxgig_value* options, voxgig_value* fetchdef, int64_t ms);
voxgig_value* fheader_get(voxgig_value* headers, const char* name); // Noval if none
void fheader_set_default(voxgig_value* headers, const char* name, const char* value);
// Names a header a feature wrote anew for this call: the cache leaves it out
// of its key.
void fpercall(Context* ctx, const char* name);
bool fis_percall(Context* ctx, const char* name);
bool fres_status(voxgig_value* res, int64_t* out);
const char* fres_header(voxgig_value* res, const char* name); // borrowed or NULL
int64_t fparse_int(const char* s, int64_t def);

// ===========================================================================
// Feature constructors (feature/*.c).
// ===========================================================================

Feature* feature_base_new(void);
Feature* feature_log_new(void);
Feature* feature_test_new(void);
// The test feature's byte store: its slots described, never their bytes
// ({entity: {id: {slot: {size, type, etag}}}}, the unnamed slot as `$body`),
// and seeds added in the shape of the `binary` test option. Noval, or
// nothing, for a client without the test feature.
voxgig_value* test_slots(ProjectNameSDK* client);
void test_seed_slots(ProjectNameSDK* client, voxgig_value* seeds);
Feature* feature_retry_new(void);
Feature* feature_timeout_new(void);
Feature* feature_ratelimit_new(void);
Feature* feature_cache_new(void);
Feature* feature_cost_new(void);
Feature* feature_idempotency_new(void);
Feature* feature_paging_new(void);
Feature* feature_streaming_new(void);
Feature* feature_proxy_new(void);
Feature* feature_telemetry_new(void);
Feature* feature_metrics_new(void);
Feature* feature_debug_new(void);
Feature* feature_audit_new(void);
Feature* feature_clienttrack_new(void);
Feature* feature_rbac_new(void);
Feature* feature_netsim_new(void);
Feature* feature_binary_new(void);

// Test-support: snapshot a feature's activity counters (Noval if the feature
// exposes none). Backed by the optional FeatureVT.track slot.
voxgig_value* feature_track(Feature* f);

#endif // PROJECTNAME_SDK_H

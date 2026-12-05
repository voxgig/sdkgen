// ProjectName SDK — umbrella runtime header (template; ProjectName tokens
// are substituted at generation time). Mirrors the rust core/ pipeline
// types, but flat C with explicit heap structs + function-pointer vtables.
//
// MEMORY MODEL (read this before editing any *.c):
//   The SDK data model is the vendored voxgig struct `voxgig_value*` (see
//   utility/struct/voxgig_struct.h). Pipeline code uses a RETAIN-HEAVY,
//   NEVER-FREE discipline: values are never voxgig_release()d in pipeline
//   code. This is safe (no use-after-free / double-free) and leaks are
//   acceptable for the short-lived SDK + test binaries.
//     * rust `value.clone()` (shallow Rc share)  -> voxgig_retain / share ptr
//     * rust `vs::clone(&value)` (deep clone)     -> voxgig_clone
//   Reads go through voxgig_getprop (Group A: null == absent) which returns
//   an owned (unreleased) ref. Writes go through voxgig_setprop (borrows +
//   retains its val). Both are wrapped by the helpers below.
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

typedef struct PNError {
  char* sdk;   // "ProjectName"
  char* code;  // machine code
  char* msg;   // human message
  voxgig_value* result; // cleaned snapshot (NULL until makeError)
  voxgig_value* spec;   // cleaned snapshot (NULL until makeError)
  int status;           // HTTP status, -1 when there was no response
} PNError;

PNError* pn_error_new(const char* code, const char* msg);
bool pn_error_not_found(const PNError* e);
// The error as a record and as its default print: the message and the
// cleaned snapshots, nothing the pipeline holds live. Malloc'd string.
voxgig_value* pn_error_to_value(PNError* e);
char* pn_error_str(PNError* e);

// ===========================================================================
// Value helpers (mirrors core/helpers.rs). All return owned (unreleased)
// refs unless noted. Never release the results in pipeline code.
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
// Whether a comma-separated allow option names the item: whole names, any case.
bool allow_list_has(voxgig_value* names, const char* item);
// Property write (no-op when val is not a node). Borrows newval.
void setp(voxgig_value* val, const char* key, voxgig_value* newval);

// Typed reads. get_str returns a borrowed const char* or NULL; get_bool/get_i64
// return via out-params (return true when present & of the right type).
const char* get_str(voxgig_value* m, const char* key);
bool get_bool(voxgig_value* m, const char* key, bool* out);
bool get_i64(voxgig_value* m, const char* key, int64_t* out);

// to_map: the value if a map, else Noval. to_int: numeric or -1.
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

// Clock / sleep / rand (mirrors helpers.rs).
int64_t now_ms(void);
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

// File content a caller hands the SDK. Borrowed: data, name and type must
// outlive the operation call that takes the source.
typedef struct BinarySource {
  const uint8_t* data;
  size_t len;
  const char* name; // NULL: none
  const char* type; // NULL: none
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

// A source as it serialises: {binary$: "bytes", size, type?}, never its bytes.
voxgig_value* binary_source_describe(const BinarySource* src);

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
// The whole body, within maxBuffer. Malloc'd, *len bytes, owned by the
// caller; an empty body is a zero-length buffer, NULL only with *err set.
// `opts` may be NULL; a `range` in it needs the binary feature.
uint8_t* binary_handle_bytes(BinaryHandle* h, voxgig_value* opts, voxgig_value* ctrl,
                             size_t* len, PNError** err);
// Sends the source as the slot's body; resolves to the entity.
Entity* binary_handle_put(BinaryHandle* h, BinarySource source, voxgig_value* ctrl,
                          PNError** err);
// Each needs the binary feature: always an error in core.
PNError* binary_handle_save(BinaryHandle* h);
PNError* binary_handle_stream(BinaryHandle* h);
PNError* binary_handle_open(BinaryHandle* h);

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
  // A binary handle's {slot, direction}: Map when supplied, else Noval. A
  // read leaves the body under `bytes`, a string holding them.
  voxgig_value* transfer;
  // Cancels the request: a function value answering true once cancelled,
  // such as cancel_signal() over a flag another thread sets. Else Noval.
  voxgig_value* signal;
  char* accept;          // One of the point's declared response types; NULL when none.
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
  PNError* err;
  // Set by a transport that could not read a non-blank body as JSON.
  bool unreadable;
  // Set by a transport that stopped reading a success body past maxBuffer.
  bool overflow;
};

Response* response_new(voxgig_value* resmap);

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
// NULL with a fetch_transport error.
voxgig_value* http_fetch(Context* ctx, const char* url, voxgig_value* fetchdef, PNError** err);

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
} EntityVT;

// The vtable calls, NULL-safe for an entity whose vtable predates them.
Entity* entity_create_with(Entity* e, voxgig_value* data, const BinaryField* sources, size_t n,
                           voxgig_value* ctrl, PNError** err);
Entity* entity_update_with(Entity* e, voxgig_value* data, const BinaryField* sources, size_t n,
                           voxgig_value* ctrl, PNError** err);
Entity* entity_patch_with(Entity* e, voxgig_value* data, const BinaryField* sources, size_t n,
                          voxgig_value* ctrl, PNError** err);

struct Entity {
  const EntityVT* vt;
  // subtype-specific state follows.
};

// ===========================================================================
// Context (mirrors core/context.rs). Plain heap struct — single threaded,
// never-free; fields are mutated in place.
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
  voxgig_value* options;
  // The clean registry, beside the options rather than in them.
  voxgig_value* cleancfg;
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
};

Context* context_new(CtxSpec spec, Context* basectx);
PNError* context_make_error(Context* ctx, const char* code, const char* msg);
Utility* context_util(Context* ctx);
// The context as a record, CLEANED: it leaves the pipeline (a logger, an
// error dump), while the live fields stay raw for the pipeline's own use.
// context_str is its JSON, malloc'd.
voxgig_value* context_to_value(Context* ctx);
char* context_str(Context* ctx);

// ctx.out helpers.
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
  voxgig_value* options;
  Utility* utility;
  // feature list (dynamic array of Feature*).
  Feature** features;
  size_t features_len;
  size_t features_cap;
  Context* rootctx;
  // A signing feature's signer, which the base transport asks to sign each
  // redirect hop it follows itself; NULL where none is installed.
  Fetcher* signer;
};

// Feature-list mutation (used by feature_add).
void sdk_features_push(ProjectNameSDK* sdk, Feature* f);
void sdk_features_insert(ProjectNameSDK* sdk, size_t i, Feature* f);
void sdk_features_replace(ProjectNameSDK* sdk, size_t i, Feature* f);

voxgig_value* sdk_options_map(ProjectNameSDK* sdk); // deep clone of options
Utility* sdk_get_utility(ProjectNameSDK* sdk);      // utility_copy
Context* sdk_get_root_ctx(ProjectNameSDK* sdk);

// Constructors / prepare / direct are in the generated client.c:
ProjectNameSDK* projectname_sdk_new(voxgig_value* options, PNError** err);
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
bool clean_key_util(Context* ctx, const char* key);
bool clean_secret_util(Context* ctx, const char* key, const char* value);
voxgig_value* clean_cfg(voxgig_value* cleancfg, voxgig_value* val);
voxgig_value* clean_make_config(voxgig_value* cleanopts);
voxgig_value* clean_split_values(voxgig_value* values);
void clean_add_sensitive_cfg(voxgig_value* cleancfg, voxgig_value* val);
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
voxgig_value* param_util(Context* ctx, const ParamDef* paramdef);
voxgig_value* param_value(Context* ctx, voxgig_value* point, const char* key);
voxgig_value* param_default(Context* ctx, const char* name, const char* orig); // orig may be NULL
voxgig_value* direct_params(Context* ctx, const char* path, voxgig_value* params);
voxgig_value* call_args(Context* ctx, const char* kind); // list of [name, wire, val]
Spec* prepare_auth_util(Context* ctx, PNError** err);
voxgig_value* prepare_body_util(Context* ctx, PNError** err);
// The caller's cookie pieces with every owned cookie removed (utility/prepare_headers.c).
char* cookie_keep(const char* header, bool (*named)(const char* name, size_t nlen, void* ud), void* ud); // malloc'd, NULL when none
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
voxgig_value* prepare_headers_util(Context* ctx);
const char* prepare_method_util(Context* ctx); // static string
voxgig_value* prepare_params_util(Context* ctx);
char* prepare_path_util(Context* ctx); // malloc'd
voxgig_value* prepare_query_util(Context* ctx);
const char* graphql_error_code(voxgig_value* gqlerr);
voxgig_value* graphql_body_util(Context* ctx);
bool graphql_errors_util(Context* ctx);
#define GRAPHQL_CONTENT_TYPE "application/json"
SdkResult* result_basic_util(Context* ctx);
SdkResult* result_body_util(Context* ctx);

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
// The client option maxBuffer, else the option spec's default.
size_t binary_max_buffer(Context* ctx);
// Whether a successful response to this point is read raw, to maxBuffer.
bool binary_raw_response(voxgig_value* point);
// The lifted value under a name (the given source wins), NULL for none.
const BinarySource* binary_lifted_source(Context* ctx, const char* name);
SdkResult* result_headers_util(Context* ctx);
voxgig_value* transform_request_util(Context* ctx);
voxgig_value* canonical_request(voxgig_value* point, voxgig_value* data);
voxgig_value* transform_response_util(Context* ctx);

// json parse (utility/jsonparse.c) — wraps voxgig_parse_json.
voxgig_value* json_parse(const char* text); // returns Noval on error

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
bool fres_status(voxgig_value* res, int64_t* out);
const char* fres_header(voxgig_value* res, const char* name); // borrowed or NULL
int64_t fparse_int(const char* s, int64_t def);

// ===========================================================================
// Feature constructors (feature/*.c).
// ===========================================================================

Feature* feature_base_new(void);
Feature* feature_log_new(void);
Feature* feature_test_new(void);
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

// Test-support: snapshot a feature's activity counters (Noval if the feature
// exposes none). Backed by the optional FeatureVT.track slot.
voxgig_value* feature_track(Feature* f);

#endif // PROJECTNAME_SDK_H

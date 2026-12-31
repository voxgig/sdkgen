// The memory of a call. What a source of the SDK is handed while a call runs
// is recorded in the call's scope, and released once, when the call ends.
// Such a source includes this in place of sdk.h; a program never does.

#ifndef PROJECTNAME_SCOPE_H
#define PROJECTNAME_SCOPE_H

#ifdef PROJECTNAME_SDK_H
#error "scope.h comes before every other header of the SDK"
#endif

#ifndef PROJECTNAME_SDK_UNPREFIXED
#include "prefix_api.h"
#endif

// V_SCOPE_RAW is for the sources that define both forms of these functions.
#ifndef V_SCOPE_RAW
#include "scope_names.h"
#endif
#include "sdk.h"

#ifndef V_SCOPE_RAW
#undef voxgig_release
#define voxgig_release(v) \
  _Static_assert(0, "the scope releases " #v ": a source that includes scope.h does not")
#endif

typedef struct v_scope v_scope;

// A call's scope, and a step's inside a call: the turn of a loop, or a
// function value called. Each is closed once, by the function that opened it.
v_scope* scope_open(void);
v_scope* scope_step(void);
void scope_close(v_scope* s);
// Closes it, with a reference of the value and one of *err for the receiver.
voxgig_value* scope_out(v_scope* s, voxgig_value* v, PNError** err);
// Leaves it open for what outlives the call, a client or an entity, which
// ends it.
v_scope* scope_rest(v_scope* s);
void scope_end(v_scope* kept);
// The same for the call that runs, once it closes: a reader it answers reads on.
void scope_leave(v_scope** kept);
// Closes it into one left open, which ends what it holds.
void scope_join(v_scope* s, v_scope* kept);
// Whether a call or a construction runs on this thread.
bool scope_runs(void);
// Frees the function values and the copies that hold themselves which were
// still held when their call ended, and are no more.
void scope_sweep(void);

// The body of a function a program calls: `call` in a scope of its own, which
// puts its error in `failed`.
#define V_CALL(type, call) \
  PNError* failed = NULL; \
  v_scope* scope = scope_open(); \
  type answer = call; \
  scope_out(scope, NULL, &failed); \
  if (NULL != err) *err = failed; \
  else pn_error_free(failed); \
  return answer;

// Records in the current scope a reference its caller owns, memory of malloc's
// or a struct with the function that frees it. Outside every scope nothing is
// recorded, and the caller keeps what it owns.
voxgig_value* v_own(voxgig_value* v);
char* v_text(char* text);
void* v_defer(void* ptr, void (*end)(void* ptr));

// A reference for a receiver outside the scope, and one for a field that keeps it.
voxgig_value* v_give(voxgig_value* v);
voxgig_value* v_keep(voxgig_value* v);
// What a scoped function answered, from its public form. Outside every scope
// nothing has recorded it, and it is the caller's as it is.
voxgig_value* v_handed(voxgig_value* v);
PNError* pn_error_handed(PNError* e);
// A field written while a call runs and read after it: every write of it, and
// once, where its struct is made, what releases the last.
void v_hold(voxgig_value** slot, voxgig_value* v);
void v_slot(voxgig_value** slot);

// Noval, one for every reader: it is never freed.
voxgig_value* v_noval(void);
// A value built once for every client, which no count can free.
voxgig_value* v_pin(voxgig_value* v);

PNError* pn_error_own(PNError* e);
PNError* pn_error_give(PNError* e);
PNError* pn_error_keep(PNError* e);

// A function value over a struct of the call's. `end` frees the struct when
// the call ends, after which the function answers Noval.
voxgig_value* v_closure(v_simple_fn fn, void* ud, void (*end)(void* ud));
// The struct of a function value made of `fn`, while its call runs; else NULL.
void* v_closure_of(voxgig_value* f, v_simple_fn fn);

// A value that holds itself (core/ring.c), which the struct library follows
// without end. The SDK's own copy of a value holds itself in the same places,
// and is freed once nobody else holds a part of it: ring_sweep looks at every
// such copy, ring_free at one.
voxgig_value* ring_copy(voxgig_value* v);
void ring_sweep(void);
void ring_free(const voxgig_value* copy);
// The value itself, or a copy with a mark wherever it holds itself: what a
// call works with.
voxgig_value* ring_cut(voxgig_value* v);
bool ring_mark(const voxgig_value* v);
// The dotted place where a value first holds itself or has the mark, else NULL.
const char* ring_at(voxgig_value* v);

// A transport whose function is a source's of the SDK, and the call of any.
Fetcher* fetcher_new(FetchFn fn, void* state);
voxgig_value* fetcher_call(Fetcher* f, Context* ctx, const char* url, voxgig_value* fetchdef,
                           PNError** err);

// Around a call of a function that may be the program's: what the helpers of
// sdk.h hand out meanwhile is noted, so that an answer made for this call is
// taken over, and one the program keeps is not. The function may also leave by
// longjmp, or be a coroutine beside which another call begins or ends.
typedef struct v_window v_window;

v_window* window_open(void);
// One reference of what the function answered, for the scope that is again the
// current one once the window is closed.
voxgig_value* window_take(v_window* w, voxgig_value* v);
PNError* window_take_error(v_window* w, PNError* e);
void window_close(v_window* w);
voxgig_value* v_note(voxgig_value* v);
PNError* pn_error_note(PNError* e);
// What a function of a feature's table answers of the feature.
voxgig_value* feature_ask(Feature* f, voxgig_value* (*of)(Feature*));

#endif

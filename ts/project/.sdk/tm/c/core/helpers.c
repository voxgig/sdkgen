// Shared Value helpers for the ProjectName SDK pipeline (mirrors
// core/helpers.rs). The data model is the vendored voxgig struct value. Each
// that answers a value has two forms: a program is handed a reference of its
// own, and the SDK's sources one their scope releases (core/scope.h).

// rand_s is declared only when asked for, before the first <stdlib.h>.
#if defined(_WIN32)
#define _CRT_RAND_S
#endif

#define V_SCOPE_RAW
#include "scope.h"

#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define BOTH(name, params, made) \
  voxgig_value* name params { return v_note(made); } \
  voxgig_value* scoped_##name params { return v_own(made); }

// ---- constructors ---------------------------------------------------------

BOTH(v_map, (void), voxgig_new_map())
BOTH(v_list, (void), voxgig_new_list())
BOTH(v_str, (const char* s), voxgig_new_string(s ? s : ""))
BOTH(v_int, (int64_t n), voxgig_new_int(n))
BOTH(v_num, (double n), voxgig_new_double(n))
BOTH(v_bool, (bool b), voxgig_new_bool(b))
BOTH(v_null, (void), voxgig_new_null())
BOTH(v_undef, (void), v_noval())

static voxgig_value* map_of(int npairs, va_list ap) {
  voxgig_value* m = voxgig_new_map();
  for (int i = 0; i < npairs; i++) {
    const char* k = va_arg(ap, const char*);
    voxgig_value* v = va_arg(ap, voxgig_value*);
    setp(m, k, v);
  }
  return m;
}

voxgig_value* cmap(int npairs, ...) {
  va_list ap;
  va_start(ap, npairs);
  voxgig_value* m = map_of(npairs, ap);
  va_end(ap);
  return v_note(m);
}

voxgig_value* scoped_cmap(int npairs, ...) {
  va_list ap;
  va_start(ap, npairs);
  voxgig_value* m = map_of(npairs, ap);
  va_end(ap);
  return v_own(m);
}

static voxgig_value* list_of(int nitems, va_list ap) {
  voxgig_value* l = voxgig_new_list();
  for (int i = 0; i < nitems; i++) {
    voxgig_value* v = va_arg(ap, voxgig_value*);
    voxgig_list_push(voxgig_as_list(l), voxgig_retain(v ? v : v_noval()));
  }
  return l;
}

voxgig_value* clist(int nitems, ...) {
  va_list ap;
  va_start(ap, nitems);
  voxgig_value* l = list_of(nitems, ap);
  va_end(ap);
  return v_note(l);
}

voxgig_value* scoped_clist(int nitems, ...) {
  va_list ap;
  va_start(ap, nitems);
  voxgig_value* l = list_of(nitems, ap);
  va_end(ap);
  return v_own(l);
}

// ---- reads / writes -------------------------------------------------------

// What a node holds at a key, borrowed; NULL when it holds nothing there.
static voxgig_value* at_key(voxgig_value* val, const char* key) {
  if (voxgig_is_map(val)) return voxgig_map_get(voxgig_as_map(val), key ? key : "");
  voxgig_value* k = voxgig_new_string(key);
  voxgig_value* v = voxgig_lookup(val, k);
  voxgig_release(k);
  return v;
}

static voxgig_value* read_key(voxgig_value* val, const char* key) {
  voxgig_value* v = at_key(val, key);
  return voxgig_is_undef(v) || voxgig_is_null(v) ? v_noval() : voxgig_retain(v);
}

static voxgig_value* read_path(voxgig_value* store, const char** keys) {
  voxgig_value* p = voxgig_new_list();
  for (size_t i = 0; keys[i] != NULL; i++) {
    voxgig_list_push(voxgig_as_list(p), voxgig_new_string(keys[i]));
  }
  voxgig_value* r = voxgig_getpath(store, p, NULL);
  voxgig_release(p);
  return r;
}

BOTH(getp, (voxgig_value* val, const char* key), read_key(val, key))
BOTH(getpath_c, (voxgig_value* store, const char** keys), read_path(store, keys))
BOTH(getpath2, (voxgig_value* store, const char* a, const char* b),
     read_path(store, (const char*[]){a, b, NULL}))
BOTH(getpath3, (voxgig_value* store, const char* a, const char* b, const char* c),
     read_path(store, (const char*[]){a, b, c, NULL}))

void setp(voxgig_value* val, const char* key, voxgig_value* newval) {
  if (!val) return;
  voxgig_value* k = voxgig_new_string(key);
  voxgig_setprop(val, k, newval ? newval : v_noval());
  voxgig_release(k);
}

void scoped_setp(voxgig_value* val, const char* key, voxgig_value* newval) {
  if (scope_runs()) v_own(voxgig_retain(at_key(val, key)));
  setp(val, key, newval);
}

// The map holds the string; while a call runs its scope does too.
const char* get_str(voxgig_value* m, const char* key) {
  voxgig_value* v = at_key(m, key);
  if (!voxgig_is_string(v)) return NULL;
  if (scope_runs()) v_own(voxgig_retain(v));
  return voxgig_as_string(v);
}

bool get_bool(voxgig_value* m, const char* key, bool* out) {
  voxgig_value* v = at_key(m, key);
  if (voxgig_is_bool(v)) {
    if (out) *out = voxgig_as_bool(v);
    return true;
  }
  return false;
}

bool get_i64(voxgig_value* m, const char* key, int64_t* out) {
  voxgig_value* v = at_key(m, key);
  if (voxgig_is_int(v)) {
    if (out) *out = voxgig_as_int(v);
    return true;
  }
  if (voxgig_is_double(v)) {
    if (out) *out = (int64_t)voxgig_as_double(v);
    return true;
  }
  return false;
}

voxgig_value* to_map(voxgig_value* v) {
  if (voxgig_is_map(v)) return v;
  return v_noval();
}

int64_t to_int(voxgig_value* v) {
  if (voxgig_is_int(v)) return voxgig_as_int(v);
  if (voxgig_is_double(v)) return (int64_t)voxgig_as_double(v);
  return -1;
}

// ---- predicates -----------------------------------------------------------

bool v_is_noval(voxgig_value* v) { return !v || voxgig_is_undef(v); }
bool v_is_null(voxgig_value* v) { return v && voxgig_is_null(v); }
bool v_is_map(voxgig_value* v) { return v && voxgig_is_map(v); }
bool v_is_list(voxgig_value* v) { return v && voxgig_is_list(v); }
bool v_is_str(voxgig_value* v) { return v && voxgig_is_string(v); }
bool v_is_num(voxgig_value* v) { return v && voxgig_is_number(v); }
bool v_is_func(voxgig_value* v) { return v && voxgig_is_func(v); }
bool v_eq(voxgig_value* a, voxgig_value* b) { return voxgig_equals(a, b); }

bool v_str_eq(voxgig_value* v, const char* s) {
  return voxgig_is_string(v) && strcmp(voxgig_as_string(v), s ? s : "") == 0;
}

bool v_text_eq(voxgig_value* a, voxgig_value* b) {
  char* left = voxgig_stringify(a, -1);
  char* right = voxgig_stringify(b, -1);
  bool eq = 0 == strcmp(left, right);
  free(left);
  free(right);
  return eq;
}

BOTH(v_clone, (voxgig_value* v), voxgig_clone(v))
BOTH(v_share, (voxgig_value* v), voxgig_retain(v ? v : v_noval()))

// ---- clock / sleep / rand -------------------------------------------------

int64_t now_ms(void) {
  struct timespec ts;
  clock_gettime(CLOCK_REALTIME, &ts);
  return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

int64_t monotonic_ms(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

void sleep_ms(int64_t ms) {
  if (ms > 0) {
    struct timespec ts;
    ts.tv_sec = ms / 1000;
    ts.tv_nsec = (ms % 1000) * 1000000L;
    nanosleep(&ts, NULL);
  }
}

// The system's random source, since two programs that start together would
// share a seed taken from the clock. Without one, the clock at each call.
static uint64_t rand_bits(void) {
  uint64_t bits = 0;
#if defined(_WIN32)
  unsigned int half[2];
  if (0 == rand_s(&half[0]) && 0 == rand_s(&half[1])) {
    memcpy(&bits, half, sizeof(bits));
    return bits;
  }
#else
  FILE* source = fopen("/dev/urandom", "rb");
  if (NULL != source) {
    setvbuf(source, NULL, _IONBF, 0);
    size_t got = fread(&bits, sizeof(bits), 1, source);
    fclose(source);
    if (1 == got) return bits;
  }
#endif
  struct timespec ts;
  clock_gettime(CLOCK_REALTIME, &ts);
  bits = ((uint64_t)ts.tv_sec << 32) ^ (uint64_t)ts.tv_nsec ^ (uint64_t)(uintptr_t)&ts;
  bits *= 0x9e3779b97f4a7c15u;
  return bits ^ (bits >> 32);
}

int64_t rand_int(int64_t n) {
  return n <= 0 ? 0 : (int64_t)(rand_bits() % (uint64_t)n);
}

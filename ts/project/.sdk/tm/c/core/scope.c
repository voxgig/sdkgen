// The scopes of the calls that run on this thread, the function values bound
// to them, and both forms of the functions scope_names.h names.

#define V_SCOPE_RAW
#include "scope.h"

#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// Far from zero and from an overflow, so no count of references gets to either.
#define V_PINNED (SIZE_MAX / 2)

typedef struct v_item {
  void* ptr;
  void (*end)(void* ptr);
} v_item;

// Both of these are on the heap and counted, since a program's function may
// leave a call for good, and those of coroutines end in any order.
struct v_scope {
  v_scope* outer; // The call it is a part of
  v_scope* from;  // What ran when it was opened
  size_t holders; // Itself until it is over, its steps and its windows
  bool over;
  bool step;
  bool grown;
  v_scope** kept; // scope_leave's
  v_item* items;
  size_t len;
  size_t cap;
  v_item few[24];
};

struct v_window {
  v_window* outer;
  v_scope* scope; // Of the call that asks
  v_scope* from;
  size_t holders; // Itself until it is over, and those opened in it
  bool over;
  void** made;
  size_t len;
  size_t cap;
  void* few[32];
};

// The scope of the source that runs, NULL while a program's function does, and
// the window that function was called in.
static _Thread_local v_scope* current = NULL;
static _Thread_local v_window* window = NULL;

static v_scope* unless_over(v_scope* s) { return NULL == s || s->over ? NULL : s; }

static v_scope* running(void) {
  if (NULL != current) return current;
  return NULL == window ? NULL : unless_over(window->scope);
}

static void* resized(void* ptr, size_t size) {
  void* out = realloc(ptr, size);
  if (NULL == out) {
    fputs("ProjectName SDK: out of memory\n", stderr);
    abort();
  }
  return out;
}

// ---- function values ------------------------------------------------------

typedef struct closure {
  v_simple_fn fn; // NULL once the call it was bound to has ended
  void* ud;
  void (*end)(void* ud);
  bool bound;
  voxgig_value* value; // The scope's own reference; NULL for a program's function
  struct closure* next;
} closure;

typedef struct thunk {
  voxgig_value* text; // The body `data` was read from, else NULL
  voxgig_value* data;
  bool taken;
} thunk;

static voxgig_value* closure_run(voxgig_injection* inj, voxgig_value* val, const char* ref,
                                 voxgig_value* store, void* ud) {
  (void)inj;
  (void)ref;
  (void)store;
  closure* c = (closure*)ud;
  if (NULL == c->fn) return v_noval();
  if (!c->bound) return c->fn(c->ud, val);
  v_scope* step = scope_step();
  return scope_out(step, c->fn(c->ud, val), NULL);
}

static closure* closure_new(v_simple_fn fn, void* ud, void (*end)(void*), bool bound) {
  closure* c = (closure*)resized(NULL, sizeof(closure));
  *c = (closure){.fn = fn, .ud = ud, .end = end, .bound = bound};
  return c;
}

static void closure_finish(closure* c) {
  if (NULL != c->end) c->end(c->ud);
  c->end = NULL;
  c->fn = NULL;
}

static bool closure_free(closure* c) {
  if (1 < c->value->refcount) return false;
  closure_finish(c);
  voxgig_release(c->value);
  free(c);
  return true;
}

// Those something outside every call still holds, looked through again each
// time their number doubles.
static _Thread_local struct {
  closure** items;
  size_t len;
  size_t cap;
  size_t sweep;
} held;

void scope_sweep(void) {
  size_t len = 0;
  for (size_t i = 0; i < held.len; i++) {
    if (!closure_free(held.items[i])) held.items[len++] = held.items[i];
  }
  held.len = len;
  held.sweep = len < 32 ? 64 : 2 * len;
  if (0 < len) return;
  free(held.items);
  held.items = NULL;
  held.cap = 0;
}

static void closure_hold(closure* c) {
  if (held.sweep <= held.len) scope_sweep();
  if (held.len == held.cap) {
    held.cap = 0 == held.cap ? 16 : 2 * held.cap;
    held.items = (closure**)resized(held.items, held.cap * sizeof(closure*));
  }
  held.items[held.len++] = c;
}

// ---- the scope ------------------------------------------------------------

static void push(v_scope* s, void* ptr, void (*end)(void*)) {
  if (s->len == s->cap) {
    v_item* items = (v_item*)resized(s->grown ? s->items : NULL, 2 * s->cap * sizeof(v_item));
    if (!s->grown) memcpy(items, s->items, s->len * sizeof(v_item));
    s->items = items;
    s->cap *= 2;
    s->grown = true;
  }
  s->items[s->len++] = (v_item){ptr, end};
}

static void end_value(void* v) { voxgig_release((voxgig_value*)v); }

static void end_error(void* e) { pn_error_free((PNError*)e); }

static void end_slot(void* ptr) {
  voxgig_value** slot = (voxgig_value**)ptr;
  voxgig_value* v = *slot;
  *slot = NULL;
  voxgig_release(v);
}

// One that is still held goes to the scope around this one, or past them all.
static void end_closure(void* ptr) {
  closure* c = (closure*)ptr;
  v_scope* outer = unless_over(current->outer);
  if (c->bound && (!current->step || NULL == outer)) closure_finish(c);
  if (NULL != outer) push(outer, c, end_closure);
  else closure_hold(c);
}

static v_scope* counted(v_scope* s) {
  if (NULL != s) s->holders++;
  return s;
}

static void let_go(v_scope* s) {
  while (NULL != s && 0 == --s->holders) {
    v_scope* outer = s->outer;
    if (s->grown) free(s->items);
    free(s);
    s = outer;
  }
}

static v_scope* begin(bool step) {
  v_scope* s = (v_scope*)resized(NULL, sizeof(v_scope));
  s->outer = counted(running());
  s->from = current;
  s->holders = 1;
  s->over = false;
  s->step = step;
  s->grown = false;
  s->kept = NULL;
  s->items = s->few;
  s->len = 0;
  s->cap = sizeof(s->few) / sizeof(s->few[0]);
  current = s;
  return s;
}

static void gone(v_scope* s) {
  current = s->from;
  s->over = true;
  let_go(s);
}

static void end_item(v_scope* s, size_t i) {
  v_item it = s->items[i];
  s->items[i].ptr = NULL;
  it.end(it.ptr);
}

// References first, last made first released; then the function values they
// held; then the structs those read. What ending these records is the next round's.
static void drain(v_scope* s) {
  while (0 < s->len) {
    size_t n = s->len;
    for (size_t i = n; i-- > 0;) {
      void (*end)(void*) = s->items[i].end;
      if (end_value == end || end_slot == end || end_error == end) end_item(s, i);
    }
    for (bool more = true; more;) {
      more = false;
      for (size_t i = n; i-- > 0;) {
        if (end_closure != s->items[i].end || NULL == s->items[i].ptr) continue;
        if (!closure_free((closure*)s->items[i].ptr)) continue;
        s->items[i].ptr = NULL;
        more = true;
      }
    }
    for (size_t i = n; i-- > 0;) {
      if (NULL != s->items[i].ptr) end_item(s, i);
    }
    s->len -= n;
    memmove(s->items, s->items + n, s->len * sizeof(v_item));
  }
}

v_scope* scope_open(void) { return begin(false); }

v_scope* scope_step(void) { return begin(true); }

void scope_close(v_scope* s) {
  if (NULL != s->kept) {
    v_scope** kept = s->kept;
    *kept = scope_rest(s);
    return;
  }
  drain(s);
  gone(s);
}

voxgig_value* scope_out(v_scope* s, voxgig_value* v, PNError** err) {
  voxgig_retain(v);
  if (NULL != err) pn_error_keep(*err);
  scope_close(s);
  if (NULL != err) pn_error_note(*err);
  return v_note(v);
}

v_scope* scope_rest(v_scope* s) {
  current = s->from;
  let_go(s->outer);
  s->outer = NULL;
  s->kept = NULL;
  return s;
}

void scope_end(v_scope* kept) {
  if (NULL == kept) return;
  kept->outer = counted(running());
  kept->from = current;
  current = kept;
  scope_close(kept);
}

void scope_leave(v_scope** kept) {
  v_scope* s = current;
  while (s->step && NULL != unless_over(s->outer)) s = s->outer;
  s->kept = kept;
}

void scope_join(v_scope* s, v_scope* kept) {
  for (size_t i = 0; i < s->len; i++) push(kept, s->items[i].ptr, s->items[i].end);
  gone(s);
}

bool scope_runs(void) { return NULL != running(); }

// ---- what a scope records -------------------------------------------------

static struct voxgig_value noval = {.kind = VOXGIG_VAL_UNDEF, .refcount = V_PINNED};

voxgig_value* v_noval(void) { return &noval; }

voxgig_value* v_pin(voxgig_value* v) {
  if (NULL == v || V_PINNED / 2 < v->refcount) return v;
  v->refcount += V_PINNED;
  if (voxgig_is_list(v)) {
    voxgig_list* l = voxgig_as_list(v);
    for (size_t i = 0; i < l->len; i++) v_pin(l->items[i]);
  } else if (voxgig_is_map(v)) {
    voxgig_map* m = voxgig_as_map(v);
    for (size_t i = 0; i < m->len; i++) v_pin(m->entries[i].value);
  }
  return v;
}

voxgig_value* v_own(voxgig_value* v) {
  v_scope* s = running();
  if (&noval == v) noval.refcount = V_PINNED;
  else if (NULL != v && NULL != s) push(s, v, end_value);
  return v;
}

void* v_defer(void* ptr, void (*end)(void*)) {
  v_scope* s = running();
  if (NULL != ptr && NULL != s) push(s, ptr, end);
  return ptr;
}

char* v_text(char* text) { return (char*)v_defer(text, free); }

voxgig_value* v_keep(voxgig_value* v) { return voxgig_retain(v); }

voxgig_value* v_give(voxgig_value* v) { return v_note(voxgig_retain(v)); }

voxgig_value* v_handed(voxgig_value* v) { return scope_runs() ? v_give(v) : v_note(v); }

void v_hold(voxgig_value** slot, voxgig_value* v) {
  voxgig_value* was = *slot;
  *slot = voxgig_retain(v);
  v_own(was);
}

void v_slot(voxgig_value** slot) { v_defer(slot, end_slot); }

PNError* pn_error_own(PNError* e) { return (PNError*)v_defer(e, end_error); }

PNError* pn_error_keep(PNError* e) {
  if (NULL != e) e->shared++;
  return e;
}

PNError* pn_error_give(PNError* e) { return pn_error_note(pn_error_keep(e)); }

PNError* pn_error_handed(PNError* e) {
  return scope_runs() ? pn_error_give(e) : pn_error_note(e);
}

// ---- calls of a program's functions ---------------------------------------

v_window* window_open(void) {
  v_window* w = (v_window*)resized(NULL, sizeof(v_window));
  w->outer = window;
  w->scope = counted(running());
  w->from = current;
  w->holders = 1;
  w->over = false;
  w->made = w->few;
  w->len = 0;
  w->cap = sizeof(w->few) / sizeof(w->few[0]);
  if (NULL != window) window->holders++;
  window = w;
  current = NULL;
  return w;
}

void window_close(v_window* w) {
  current = w->from;
  let_go(w->scope);
  w->over = true;
  window = w->outer;
  while (NULL != window && window->over) window = window->outer;
  while (NULL != w && 0 == --w->holders) {
    v_window* outer = w->outer;
    if (w->made != w->few) free(w->made);
    free(w);
    w = outer;
  }
}

// What a program's function is handed; not what a source of the SDK is.
static void* note(void* ptr) {
  v_window* w = window;
  if (NULL == w || NULL == ptr || NULL != current) return ptr;
  if (w->len == w->cap) {
    void** made = (void**)resized(w->made == w->few ? NULL : w->made, 2 * w->cap * sizeof(void*));
    if (w->made == w->few) memcpy(made, w->few, w->len * sizeof(void*));
    w->made = made;
    w->cap *= 2;
  }
  w->made[w->len++] = ptr;
  return ptr;
}

static bool noted(const v_window* w, const void* ptr) {
  for (size_t i = w->len; i-- > 0;) {
    if (ptr == w->made[i]) return true;
  }
  return false;
}

voxgig_value* v_note(voxgig_value* v) { return (voxgig_value*)note(v); }

PNError* pn_error_note(PNError* e) { return (PNError*)note(e); }

voxgig_value* window_take(v_window* w, voxgig_value* v) {
  return noted(w, v) ? v : voxgig_retain(v);
}

PNError* window_take_error(v_window* w, PNError* e) { return noted(w, e) ? e : pn_error_keep(e); }

voxgig_value* feature_ask(Feature* f, voxgig_value* (*of)(Feature*)) {
  v_window* w = window_open();
  voxgig_value* out = window_take(w, of(f));
  window_close(w);
  return v_own(out);
}

// ---- callables ------------------------------------------------------------

static voxgig_value* called(voxgig_value* f, voxgig_value* arg) {
  if (!voxgig_is_func(f)) return v_noval();
  // The struct library has no call of its own for a function value.
  const voxgig_func* nf = &f->as.fn;
  if (VOXGIG_FUNC_INJECTOR != nf->kind || NULL == nf->fn.inj) return v_noval();
  v_window* w = window_open();
  voxgig_value* out = window_take(w, nf->fn.inj(NULL, arg, "", v_noval(), nf->ud));
  window_close(w);
  return out;
}

voxgig_value* call_vfn(voxgig_value* f, voxgig_value* arg) { return v_note(called(f, arg)); }
voxgig_value* call_json(voxgig_value* json) { return v_note(called(json, v_noval())); }
voxgig_value* scoped_call_vfn(voxgig_value* f, voxgig_value* arg) { return v_own(called(f, arg)); }
voxgig_value* scoped_call_json(voxgig_value* json) { return v_own(called(json, v_noval())); }

// A copy of the value holds the same closure, so no count of references says
// when the last goes: a program's functions stay, one for each it makes on
// whichever thread. A long list is not read to its end.
voxgig_value* vfn(v_simple_fn fn, void* ud) {
  static closure* _Atomic made[64];
  uintptr_t mixed = (uintptr_t)fn / 16 + (uintptr_t)ud / 16;
  closure* _Atomic* list = &made[(mixed ^ mixed / 64) % 64];
  closure* c = *list;
  for (int i = 0; i < 64 && NULL != c && (fn != c->fn || ud != c->ud); i++) c = c->next;
  if (NULL == c || fn != c->fn || ud != c->ud) {
    c = closure_new(fn, ud, NULL, false);
    c->next = *list;
    while (!atomic_compare_exchange_weak(list, &c->next, c)) {}
  }
  return v_note(voxgig_new_injector(closure_run, c));
}

static voxgig_value* flag_read(void* ud, voxgig_value* arg) {
  (void)arg;
  return v_note(voxgig_new_bool(0 != *(volatile int*)ud));
}

voxgig_value* cancel_signal(volatile int* flag) { return vfn(flag_read, (void*)flag); }

// Where a call runs, the value's one reference is the scope's.
static voxgig_value* scoped_closure(closure* c) {
  c->value = voxgig_new_injector(closure_run, c);
  if (scope_runs()) {
    push(running(), c, end_closure);
    return c->value;
  }
  closure_hold(c);
  return voxgig_retain(c->value);
}

voxgig_value* v_closure(v_simple_fn fn, void* ud, void (*end)(void*)) {
  return scoped_closure(closure_new(fn, ud, end, true));
}

voxgig_value* scoped_vfn(v_simple_fn fn, void* ud) { return v_closure(fn, ud, NULL); }

static voxgig_value* thunk_run(void* ud, voxgig_value* arg) {
  (void)arg;
  thunk* t = (thunk*)ud;
  t->taken = true;
  return v_give(t->data);
}

static void thunk_end(void* ud) {
  thunk* t = (thunk*)ud;
  voxgig_release(t->text);
  voxgig_release(t->data);
  free(t);
}

voxgig_value* scoped_text_thunk(voxgig_value* text, voxgig_value* data) {
  thunk* t = (thunk*)resized(NULL, sizeof(thunk));
  *t = (thunk){.text = voxgig_retain(text), .data = voxgig_retain(data)};
  return scoped_closure(closure_new(thunk_run, t, thunk_end, false));
}

voxgig_value* scoped_json_thunk(voxgig_value* data) { return scoped_text_thunk(NULL, data); }

voxgig_value* text_thunk(voxgig_value* text, voxgig_value* data) {
  return v_handed(scoped_text_thunk(text, data));
}

voxgig_value* json_thunk(voxgig_value* data) { return text_thunk(NULL, data); }

void* v_closure_of(voxgig_value* f, v_simple_fn fn) {
  if (!voxgig_is_func(f) || closure_run != f->as.fn.fn.inj) return NULL;
  const closure* c = (const closure*)f->as.fn.ud;
  return fn == c->fn ? c->ud : NULL;
}

// One who took the value may have changed it, so not once it is taken.
bool text_unread(voxgig_value* answer) {
  if (!voxgig_is_map(answer)) return false;
  voxgig_value* json = voxgig_map_get(voxgig_as_map(answer), "json");
  const thunk* t = (const thunk*)v_closure_of(json, thunk_run);
  return NULL != t && NULL != t->text && !t->taken &&
         t->text == voxgig_map_get(voxgig_as_map(answer), "body");
}

// ---- the struct library's functions, scoped ---------------------------------

// What leaves a node lives as long as one who saw it there may read it.
static void outgoing(voxgig_value* v) {
  if (NULL != v && scope_runs()) v_own(voxgig_retain(v));
}

#define V_OWNED(name, params, args) \
  voxgig_value* scoped_##name params { return v_own(name args); }

voxgig_value* scoped_voxgig_new_undef(void) { return v_noval(); }
V_OWNED(voxgig_new_null, (void), ())
V_OWNED(voxgig_new_bool, (bool b), (b))
V_OWNED(voxgig_new_int, (int64_t v), (v))
V_OWNED(voxgig_new_double, (double v), (v))
V_OWNED(voxgig_new_string, (const char* s), (s))
V_OWNED(voxgig_new_string_n, (const char* s, size_t n), (s, n))
V_OWNED(voxgig_new_string_take, (char* s, size_t n), (s, n))
V_OWNED(voxgig_new_list, (void), ())
V_OWNED(voxgig_new_map, (void), ())
V_OWNED(voxgig_new_injector, (voxgig_injector_fn fn, void* ud), (fn, ud))
V_OWNED(voxgig_retain, (voxgig_value* v), (v))
V_OWNED(voxgig_clone, (voxgig_value* v), (v))
V_OWNED(voxgig_parse_json, (const char* text, size_t len), (text, len))
V_OWNED(voxgig_getelem, (voxgig_value* val, voxgig_value* key, voxgig_value* alt), (val, key, alt))
V_OWNED(voxgig_getprop, (voxgig_value* val, voxgig_value* key, voxgig_value* alt), (val, key, alt))
V_OWNED(voxgig_getpath, (voxgig_value* store, voxgig_value* path, voxgig_injection* injdef),
        (store, path, injdef))
V_OWNED(voxgig_walk, (voxgig_value* val, voxgig_walkapply_fn before, voxgig_walkapply_fn after,
                      int maxdepth, void* ud), (val, before, after, maxdepth, ud))
V_OWNED(voxgig_merge, (voxgig_value* val, int maxdepth), (val, maxdepth))
V_OWNED(voxgig_transform, (voxgig_value* data, voxgig_value* spec, voxgig_injection* injdef),
        (data, spec, injdef))
V_OWNED(voxgig_validate, (voxgig_value* data, voxgig_value* spec, voxgig_injection* injdef),
        (data, spec, injdef))
V_OWNED(voxgig_select, (voxgig_value* children, voxgig_value* query), (children, query))

void scoped_voxgig_list_push(voxgig_list* l, voxgig_value* v) {
  voxgig_list_push(l, voxgig_retain(v));
}
void scoped_voxgig_list_set(voxgig_list* l, size_t i, voxgig_value* v) {
  outgoing(voxgig_list_get(l, i));
  voxgig_list_set(l, i, voxgig_retain(v));
}
void scoped_voxgig_list_insert(voxgig_list* l, size_t i, voxgig_value* v) {
  voxgig_list_insert(l, i, voxgig_retain(v));
}
void scoped_voxgig_list_erase(voxgig_list* l, size_t i) {
  outgoing(voxgig_list_get(l, i));
  voxgig_list_erase(l, i);
}
void scoped_voxgig_map_set(voxgig_map* m, const char* key, voxgig_value* v) {
  outgoing(voxgig_map_get(m, key));
  voxgig_map_set(m, key, voxgig_retain(v));
}
void scoped_voxgig_map_set_n(voxgig_map* m, const char* key, size_t n, voxgig_value* v) {
  outgoing(voxgig_map_get_n(m, key, n));
  voxgig_map_set_n(m, key, n, voxgig_retain(v));
}
bool scoped_voxgig_map_erase(voxgig_map* m, const char* key) {
  outgoing(voxgig_map_get(m, key));
  return voxgig_map_erase(m, key);
}
void scoped_voxgig_map_clear(voxgig_map* m) {
  for (size_t i = 0; NULL != m && i < m->len; i++) outgoing(m->entries[i].value);
  voxgig_map_clear(m);
}
voxgig_value* scoped_voxgig_setprop(voxgig_value* parent, voxgig_value* key, voxgig_value* val) {
  outgoing(voxgig_lookup(parent, key));
  return voxgig_setprop(parent, key, val);
}
voxgig_value* scoped_voxgig_delprop(voxgig_value* parent, voxgig_value* key) {
  outgoing(voxgig_lookup(parent, key));
  return voxgig_delprop(parent, key);
}

// ---- its constructors, for a program (core/noted.h) --------------------------

#define V_NOTED(name, params, args) \
  voxgig_value* noted_##name params { return v_note(name args); }

V_NOTED(voxgig_new_undef, (void), ())
V_NOTED(voxgig_new_null, (void), ())
V_NOTED(voxgig_new_bool, (bool b), (b))
V_NOTED(voxgig_new_int, (int64_t v), (v))
V_NOTED(voxgig_new_double, (double v), (v))
V_NOTED(voxgig_new_string, (const char* s), (s))
V_NOTED(voxgig_new_string_n, (const char* s, size_t n), (s, n))
V_NOTED(voxgig_new_string_take, (char* s, size_t n), (s, n))
V_NOTED(voxgig_new_list, (void), ())
V_NOTED(voxgig_new_map, (void), ())
V_NOTED(voxgig_new_injector, (voxgig_injector_fn fn, void* ud), (fn, ud))
V_NOTED(voxgig_new_modify, (voxgig_modify_fn fn, void* ud), (fn, ud))
V_NOTED(voxgig_new_sentinel, (const voxgig_sentinel* s), (s))
V_NOTED(voxgig_new_skip, (void), ())
V_NOTED(voxgig_new_delete, (void), ())
V_NOTED(voxgig_clone, (voxgig_value* v), (v))
V_NOTED(voxgig_parse_json, (const char* text, size_t len), (text, len))
V_NOTED(voxgig_parse_json_file, (const char* path), (path))

// ---- the SDK's own functions, for a program ---------------------------------

// The public form of a function a source defines in its scoped one. V_OUT is
// for one that stores nothing of what it makes; V_GIVE leaves that to the
// call, whose context holds it.
#define V_OUT(name, params, args) \
  voxgig_value* scoped_##name params; \
  voxgig_value* name params { \
    v_scope* step = scope_step(); \
    return scope_out(step, scoped_##name args, NULL); \
  }
#define V_GIVE(name, params, args) \
  voxgig_value* scoped_##name params; \
  voxgig_value* name params { return v_handed(scoped_##name args); }
#define V_GIVE_ERR(name, params, args) \
  voxgig_value* scoped_##name params; \
  voxgig_value* name params { \
    PNError* failed = NULL; \
    voxgig_value* out = v_handed(scoped_##name args); \
    if (NULL != err) *err = pn_error_handed(failed); \
    return out; \
  }
#define V_ERROR(name, params, args) \
  PNError* scoped_##name params; \
  PNError* name params { return pn_error_handed(scoped_##name args); }
#define V_STEP(type, name, params, args) \
  type scoped_##name params; \
  type name params { \
    PNError* failed = NULL; \
    type out = scoped_##name args; \
    if (NULL != err) *err = pn_error_handed(failed); \
    return out; \
  }

V_OUT(context_to_value, (Context* ctx), (ctx))
V_OUT(ctx_out_extra_get, (Context* ctx, const char* key), (ctx, key))
V_OUT(spec_to_value, (Spec* s), (s))
V_OUT(result_to_value, (SdkResult* r), (r))
V_OUT(sdk_options, (ProjectNameSDK* sdk), (sdk))
V_OUT(option_value, (Context* ctx, const OptionEntry* entry), (ctx, entry))
V_OUT(config_option, (Context* ctx, const OptionEntry* entry), (ctx, entry))
V_OUT(option_at, (Context* ctx, const char* path), (ctx, path))
V_OUT(feature_option, (Context* ctx, const char* name, const char* key), (ctx, name, key))
V_OUT(feature_options, (Context* ctx, const char* name), (ctx, name))
V_OUT(make_option_table, (voxgig_value* opts, OptionDerived derived), (opts, derived))
V_OUT(option_held, (Context* ctx, const char* id), (ctx, id))
V_OUT(option_slot_value, (Context* ctx, voxgig_value* scheme, const char* slot), (ctx, scheme, slot))
V_OUT(allow_set, (voxgig_value* list), (list))
V_OUT(option_walk, (voxgig_value* node, const char* path), (node, path))
V_OUT(clean_util, (Context* ctx, voxgig_value* val), (ctx, val))
V_OUT(clean_cfg, (voxgig_value* cleancfg, voxgig_value* val), (cleancfg, val))
V_OUT(clean_make_config, (voxgig_value* cleanopts), (cleanopts))
V_OUT(clean_values, (voxgig_value* values), (values))
V_OUT(clean_defaults, (void), ())
V_OUT(param_value, (Context* ctx, voxgig_value* point, const char* key), (ctx, point, key))
V_OUT(param_default, (Context* ctx, const char* name, const char* orig), (ctx, name, orig))
V_OUT(direct_params, (Context* ctx, const char* path, voxgig_value* params), (ctx, path, params))
V_OUT(call_args, (Context* ctx, const char* kind), (ctx, kind))
V_OUT(handle_arg, (Context* ctx, voxgig_value* point, const char* kind, voxgig_value* arg),
      (ctx, point, kind, arg))
V_OUT(map_copied, (voxgig_value* val), (val))
V_OUT(direct_ctrl, (voxgig_value* fetchargs), (fetchargs))
V_OUT(link_origins, (voxgig_value* link), (link))
V_OUT(server_url, (Context* ctx, voxgig_value* server), (ctx, server))
V_OUT(bare_of, (Context* ctx, const char* url, voxgig_value* fetchdef), (ctx, url, fetchdef))
V_OUT(media_declared, (voxgig_value* point), (point))
V_OUT(media_raw_body, (voxgig_value* reqdata), (reqdata))
V_OUT(deep_pairs, (const char* name, voxgig_value* val), (name, val))
V_OUT(binary_names, (voxgig_value* point), (point))
V_OUT(binary_source_describe, (const BinarySource* src), (src))
V_OUT(body_plan_describe, (const BodyPlan* plan), (plan))
V_OUT(form_path, (voxgig_value* form), (form))
V_OUT(canonical_request, (voxgig_value* point, voxgig_value* data), (point, data))
V_OUT(json_parse, (const char* text), (text))
V_OUT(binary_json_scan, (const char* json, size_t len), (json, len))
V_OUT(fopt_map, (voxgig_value* options, const char* key), (options, key))
V_OUT(fopt_list, (voxgig_value* options, const char* key), (options, key))
V_OUT(fheader_get, (voxgig_value* headers, const char* name), (headers, name))
V_OUT(feature_track, (Feature* f), (f))

V_GIVE(mark_bare, (const char* url, voxgig_value* fetchdef), (url, fetchdef))
V_GIVE(param_util, (Context* ctx, const ParamDef* paramdef), (ctx, paramdef))
V_GIVE(prepare_headers_util, (Context* ctx), (ctx))
V_GIVE(prepare_params_util, (Context* ctx), (ctx))
V_GIVE(prepare_query_util, (Context* ctx), (ctx))
V_GIVE(graphql_body_util, (Context* ctx), (ctx))
V_GIVE(transform_request_util, (Context* ctx), (ctx))
V_GIVE(transform_response_util, (Context* ctx), (ctx))
V_GIVE(binary_transfer_value, (BinaryTransfer* t), (t))
V_GIVE(transfer_resend, (voxgig_value* fetchdef), (fetchdef))
V_GIVE(transfer_faults_apply, (TransferFaults* f, Context* ctx, voxgig_value* res,
                               voxgig_value* fetchdef), (f, ctx, res, fetchdef))
V_GIVE_ERR(fetcher_util, (Fetcher* self, Context* ctx, const char* url, voxgig_value* fetchdef,
                          PNError** err), (self, ctx, url, fetchdef, &failed))
V_GIVE_ERR(http_fetch, (Context* ctx, const char* url, voxgig_value* fetchdef, PNError** err),
           (ctx, url, fetchdef, &failed))
V_GIVE_ERR(http_fetch_hop, (Context* ctx, const char* first, const char* url,
                            voxgig_value* fetchdef, PNError** err),
           (ctx, first, url, fetchdef, &failed))
V_GIVE_ERR(utility_fetch, (Utility* u, Context* ctx, const char* url, voxgig_value* fetchdef,
                           PNError** err), (u, ctx, url, fetchdef, &failed))
V_GIVE_ERR(bare_checked, (Context* ctx, const char* url, voxgig_value* fetchdef, PNError** err),
           (ctx, url, fetchdef, &failed))
V_GIVE_ERR(bare_request, (Context* ctx, const char* url, voxgig_value* given, PNError** err),
           (ctx, url, given, &failed))
V_GIVE_ERR(done_util, (Context* ctx, PNError** err), (ctx, &failed))
V_GIVE_ERR(direct_args, (Context* ctx, voxgig_value* passed, PNError** err), (ctx, passed, &failed))
V_GIVE_ERR(make_fetch_def_util, (Context* ctx, PNError** err), (ctx, &failed))
V_GIVE_ERR(make_options_util, (Context* ctx, PNError** err), (ctx, &failed))
V_GIVE_ERR(prepare_body_util, (Context* ctx, PNError** err), (ctx, &failed))
V_GIVE_ERR(result_read_text, (Context* ctx, PNError** err), (ctx, &failed))
V_GIVE_ERR(transfer_timed_fetch, (Context* ctx, voxgig_value* fetchdef, TransferSend send,
                                  void* user, PNError** err), (ctx, fetchdef, send, user, &failed))

V_ERROR(context_make_error, (Context* ctx, const char* code, const char* msg), (ctx, code, msg))
V_ERROR(unreadable_body, (Context* ctx, int64_t status, voxgig_value* headers, voxgig_value* text,
                          voxgig_value* sent, PNError* failed),
        (ctx, status, headers, text, sent, failed))
V_ERROR(fetcher_getonly_refusal, (Context* ctx, const char* fullurl, const char* method),
        (ctx, fullurl, method))
V_ERROR(bare_refusal, (Context* ctx, const char* url, voxgig_value* fetchdef, voxgig_value* bare),
        (ctx, url, fetchdef, bare))
V_ERROR(body_plan_open, (BodyPlan* plan, Context* ctx), (plan, ctx))
V_ERROR(result_too_large, (Context* ctx, const char* code, size_t max, long long declared),
        (ctx, code, max, declared))
V_ERROR(binary_lift_sources, (Context* ctx), (ctx))
V_ERROR(binary_bytes_refused, (Context* ctx), (ctx))
V_ERROR(transfer_body_failure, (Context* ctx, PNError* err, int64_t count, int64_t total),
        (ctx, err, count, total))
V_ERROR(transfer_answered_file, (Context* ctx, voxgig_value* headers, bool identity, char* type,
                                 size_t cap), (ctx, headers, identity, type, cap))
V_ERROR(transfer_length_failure, (Context* ctx, int64_t count, int64_t length, bool ended),
        (ctx, count, length, ended))
V_ERROR(transfer_timeout_error, (Context* ctx, const char* kind, int64_t ms), (ctx, kind, ms))
V_ERROR(request_timeout_error, (Context* ctx, int64_t ms), (ctx, ms))
V_ERROR(transfer_body_spent, (Context* ctx, voxgig_value* out, PNError* e, const char* again),
        (ctx, out, e, again))
V_ERROR(transfer_redirect_refused, (Context* ctx, int64_t status, const char* why),
        (ctx, status, why))

V_STEP(voxgig_value*, make_point_util, (Context* ctx, PNError** err), (ctx, &failed))
V_STEP(Spec*, make_spec_util, (Context* ctx, PNError** err), (ctx, &failed))
V_STEP(Response*, make_request_util, (Context* ctx, PNError** err), (ctx, &failed))
V_STEP(Response*, make_response_util, (Context* ctx, PNError** err), (ctx, &failed))
V_STEP(SdkResult*, make_result_util, (Context* ctx, PNError** err), (ctx, &failed))
V_STEP(char*, make_url_util, (Context* ctx, PNError** err), (ctx, &failed))
V_STEP(Spec*, prepare_auth_util, (Context* ctx, PNError** err), (ctx, &failed))
V_STEP(size_t, response_body_read, (Response* r, uint8_t* buf, size_t n, PNError** err),
       (r, buf, n, &failed))
V_STEP(size_t, body_plan_read, (BodyPlan* plan, uint8_t* buf, size_t n, PNError** err),
       (plan, buf, n, &failed))

voxgig_value* scoped_make_error_util(Context* ctx, PNError* err, PNError** out);
voxgig_value* make_error_util(Context* ctx, PNError* err, PNError** out) {
  PNError* failed = NULL;
  voxgig_value* v = v_handed(scoped_make_error_util(ctx, err, &failed));
  if (NULL != out) *out = pn_error_handed(failed);
  return v;
}

// Values that hold themselves. The struct library follows every reference, so
// what a program gives is looked at here before it goes there.

#define V_SCOPE_RAW
#include "scope.h"

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// A value nested deeper than this is read again by a walk that remembers where
// it has been, as one that holds itself has no end.
#define RING_DEPTH 64

static const voxgig_sentinel CIRCULAR = {"circular"};

bool ring_mark(const voxgig_value* v) {
  return voxgig_is_sentinel(v) && &CIRCULAR == voxgig_as_sentinel(v);
}

// Whether a value is nested deeper than this many levels, or has the mark. Each
// call takes this walk, so it leaves out a leaf without a call of its own.
static bool suspect(const voxgig_value* v, int levels) {
  if (!voxgig_is_node(v)) return ring_mark(v);
  const voxgig_map* m = voxgig_is_map(v) ? voxgig_as_map(v) : NULL;
  const voxgig_list* l = NULL == m ? voxgig_as_list(v) : NULL;
  size_t len = NULL != m ? m->len : l->len;
  for (size_t i = 0; i < len; i++) {
    const voxgig_value* item = NULL != m ? m->entries[i].value : l->items[i];
    if (NULL == item || item->kind <= VOXGIG_VAL_STRING) continue;
    if (0 == levels || suspect(item, levels - 1)) return true;
  }
  return false;
}

// ---- a walk that remembers ------------------------------------------------

typedef struct met {
  voxgig_value* node; // A map or a list
  voxgig_value* made; // Its copy
  size_t held;        // The references to it that the walk has met
  bool open;          // The walk is within it
  bool live;          // Somebody else holds it, or what holds it
} met;

typedef struct walk {
  met* nodes;
  size_t len;
  size_t* slots; // Where each node is, one up; 0 in an empty one
  size_t cap;    // How many slots, a power of two
  bool cut;
  bool ring;
} walk;

static size_t* slot_of(const walk* w, const voxgig_value* v) {
  uint64_t mixed = (uint64_t)(uintptr_t)v * 0x9E3779B97F4A7C15u >> 32;
  for (size_t i = (size_t)mixed;; i++) {
    size_t* slot = &w->slots[i & (w->cap - 1)];
    if (0 == *slot || v == w->nodes[*slot - 1].node) return slot;
  }
}

static void grow(walk* w) {
  w->cap = 0 == w->cap ? 256 : 2 * w->cap;
  w->nodes = (met*)realloc(w->nodes, w->cap / 2 * sizeof(met));
  free(w->slots);
  w->slots = (size_t*)calloc(w->cap, sizeof(size_t));
  for (size_t i = 0; i < w->len; i++) *slot_of(w, w->nodes[i].node) = i + 1;
}

// Where the walk has a node, and whether it had met it before.
static size_t meet(walk* w, voxgig_value* v, bool* before) {
  if (w->cap / 2 <= w->len) grow(w);
  size_t* slot = slot_of(w, v);
  *before = 0 != *slot;
  if (!*before) {
    w->nodes[w->len] = (met){.node = v};
    *slot = ++w->len;
  }
  return *slot - 1;
}

static void forget(walk* w) {
  free(w->nodes);
  free(w->slots);
}

static size_t size_of(const voxgig_value* v) {
  return voxgig_is_map(v) ? voxgig_as_map(v)->len : voxgig_as_list(v)->len;
}

static voxgig_value* item_of(const voxgig_value* v, size_t i) {
  return voxgig_is_map(v) ? voxgig_as_map(v)->entries[i].value : voxgig_as_list(v)->items[i];
}

// ---- copies ---------------------------------------------------------------

static voxgig_value* copied(walk* w, voxgig_value* v) {
  if (!voxgig_is_node(v)) return voxgig_clone(v);
  bool before;
  size_t at = meet(w, v, &before);
  if (before) {
    bool open = w->nodes[at].open;
    if (open) w->ring = true;
    return open && w->cut ? voxgig_new_sentinel(&CIRCULAR) : voxgig_retain(w->nodes[at].made);
  }
  voxgig_value* out = voxgig_is_map(v) ? voxgig_new_map() : voxgig_new_list();
  w->nodes[at].made = out;
  w->nodes[at].open = true;
  for (size_t i = 0; i < size_of(v); i++) {
    voxgig_value* item = copied(w, item_of(v, i));
    if (voxgig_is_list(v)) {
      voxgig_list_push(voxgig_as_list(out), item);
    } else {
      const voxgig_map_entry* entry = &voxgig_as_map(v)->entries[i];
      voxgig_map_set_n(voxgig_as_map(out), entry->key, entry->klen, item);
    }
  }
  w->nodes[at].open = false;
  return out;
}

static void copy_keep(voxgig_value* copy);

voxgig_value* ring_copy(voxgig_value* v) {
  if (!suspect(v, RING_DEPTH)) return v_own(voxgig_clone(v));
  walk w = {0};
  voxgig_value* out = copied(&w, v);
  forget(&w);
  if (w.ring) copy_keep(out);
  return v_own(out);
}

voxgig_value* ring_cut(voxgig_value* v) {
  if (!suspect(v, RING_DEPTH)) return v;
  walk w = {.cut = true};
  voxgig_value* out = v_own(copied(&w, v));
  forget(&w);
  return w.ring ? out : v;
}

// ---- the place --------------------------------------------------------------

static char* under(const voxgig_value* v, size_t i, char* rest) {
  char index[24];
  snprintf(index, sizeof(index), "%zu", i);
  const char* name = voxgig_is_map(v) ? voxgig_as_map(v)->entries[i].key : index;
  size_t size = strlen(name) + strlen(rest) + 2;
  char* out = (char*)malloc(size);
  snprintf(out, size, "%s%s%s", name, '\0' == rest[0] ? "" : ".", rest);
  free(rest);
  return out;
}

static char* place(walk* w, voxgig_value* v) {
  if (!voxgig_is_node(v)) return ring_mark(v) ? strdup("") : NULL;
  bool before;
  size_t at = meet(w, v, &before);
  if (before) return w->nodes[at].open ? strdup("") : NULL;
  w->nodes[at].open = true;
  for (size_t i = 0; i < size_of(v); i++) {
    char* rest = place(w, item_of(v, i));
    if (NULL != rest) return under(v, i, rest);
  }
  w->nodes[at].open = false;
  return NULL;
}

const char* ring_at(voxgig_value* v) {
  if (!suspect(v, RING_DEPTH)) return NULL;
  walk w = {0};
  char* at = place(&w, v);
  forget(&w);
  return v_text(at);
}

// ---- what no count of references frees --------------------------------------

// The copies that hold themselves, each with a reference of this list's own,
// looked through each time their number doubles.
static _Thread_local struct {
  voxgig_value** items;
  size_t len;
  size_t cap;
  size_t sweep;
} copies;

static void count(walk* w, voxgig_value* v) {
  if (!voxgig_is_node(v)) return;
  bool before;
  size_t at = meet(w, v, &before);
  w->nodes[at].held++;
  for (size_t i = 0; !before && i < size_of(v); i++) count(w, item_of(v, i));
}

static void keep_alive(walk* w, voxgig_value* v) {
  if (!voxgig_is_node(v)) return;
  met* node = &w->nodes[*slot_of(w, v) - 1];
  if (node->live) return;
  node->live = true;
  for (size_t i = 0; i < size_of(v); i++) keep_alive(w, item_of(v, i));
}

// Frees each copy, from this one on, that nothing but the copies themselves
// and this list hold a part of.
static void sweep(size_t from) {
  walk w = {0};
  for (size_t i = from; i < copies.len; i++) count(&w, copies.items[i]);
  for (size_t i = 0; i < w.len; i++) {
    if (w.nodes[i].held < w.nodes[i].node->refcount) keep_alive(&w, w.nodes[i].node);
  }
  for (size_t i = 0; i < w.len; i++) {
    if (!w.nodes[i].live) voxgig_retain(w.nodes[i].node);
  }
  size_t len = from;
  for (size_t i = from; i < copies.len; i++) {
    voxgig_value* copy = copies.items[i];
    if (w.nodes[*slot_of(&w, copy) - 1].live) copies.items[len++] = copy;
    else voxgig_release(copy);
  }
  copies.len = len;
  for (size_t i = 0; i < w.len; i++) {
    voxgig_value* node = w.nodes[i].node;
    if (w.nodes[i].live) continue;
    if (voxgig_is_map(node)) voxgig_map_clear(voxgig_as_map(node));
    else voxgig_list_clear(voxgig_as_list(node));
  }
  for (size_t i = 0; i < w.len; i++) {
    if (!w.nodes[i].live) voxgig_release(w.nodes[i].node);
  }
  forget(&w);
}

void ring_sweep(void) {
  if (0 < copies.len) sweep(0);
  copies.sweep = 8 + 2 * copies.len;
  if (0 < copies.len) return;
  free(copies.items);
  copies.items = NULL;
  copies.cap = 0;
}

static void copy_keep(voxgig_value* copy) {
  if (copies.sweep <= copies.len) ring_sweep();
  if (copies.len == copies.cap) {
    copies.cap = 0 == copies.cap ? 16 : 2 * copies.cap;
    copies.items = (voxgig_value**)realloc(copies.items, copies.cap * sizeof(voxgig_value*));
  }
  copies.items[copies.len++] = voxgig_retain(copy);
}

void ring_free(const voxgig_value* copy) {
  for (size_t i = copies.len; i-- > 0;) {
    if (copy != copies.items[i]) continue;
    voxgig_value* last = copies.items[copies.len - 1];
    copies.items[copies.len - 1] = copies.items[i];
    copies.items[i] = last;
    sweep(copies.len - 1);
    return;
  }
}

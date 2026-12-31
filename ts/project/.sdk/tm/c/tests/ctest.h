// Minimal C test harness for the ProjectName SDK test binaries. Each test
// file #includes this and "api.h", runs checks via CHECK/CHECK_EQ_STR/etc.,
// and ends its main() with TEST_SUMMARY(name) which prints a
// "<name>: N checks, M failed" line and returns non-zero on any failure.

#ifndef PROJECTNAME_CTEST_H
#define PROJECTNAME_CTEST_H

#include "api.h"
#include "ascii.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int CT_CHECKS = 0;
static int CT_FAILS = 0;

#define CHECK(cond, msg)                                                        \
  do {                                                                         \
    CT_CHECKS++;                                                               \
    if (!(cond)) {                                                             \
      CT_FAILS++;                                                              \
      fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg));        \
    }                                                                          \
  } while (0)

#define CHECK_TRUE(cond) CHECK((cond), #cond)

#define CHECK_STR_EQ(got, want, msg)                                            \
  do {                                                                         \
    CT_CHECKS++;                                                               \
    const char* _g = (got);                                                   \
    const char* _w = (want);                                                  \
    if (!_g || !_w || strcmp(_g, _w) != 0) {                                   \
      CT_FAILS++;                                                              \
      fprintf(stderr, "FAIL [%s:%d]: %s (got '%s' want '%s')\n", __FILE__,     \
              __LINE__, (msg), _g ? _g : "(null)", _w ? _w : "(null)");        \
    }                                                                          \
  } while (0)

#define CHECK_INT_EQ(got, want, msg)                                           \
  do {                                                                         \
    CT_CHECKS++;                                                               \
    long long _g = (long long)(got);                                          \
    long long _w = (long long)(want);                                         \
    if (_g != _w) {                                                           \
      CT_FAILS++;                                                              \
      fprintf(stderr, "FAIL [%s:%d]: %s (got %lld want %lld)\n", __FILE__,     \
              __LINE__, (msg), _g, _w);                                        \
    }                                                                          \
  } while (0)

#define TEST_SUMMARY(name)                                                     \
  do {                                                                         \
    printf("%s: %d checks, %d failed\n", (name), CT_CHECKS, CT_FAILS);         \
    return CT_FAILS == 0 ? 0 : 1;                                             \
  } while (0)

// ---- options where this SDK's model sets them ----------------------------------

// Each option the model sets elsewhere than the generator: from where, to where.
typedef struct {
  const char* from;
  const char* to;
} CtMove;

static CtMove* CT_TO_PATH = NULL;
static CtMove* CT_TO_HOME = NULL;
static size_t CT_MOVES = 0;

static inline size_t ct_depth(const char* path) {
  size_t n = 0;
  for (; '\0' != *path; path++) n += '.' == *path;
  return n;
}

// Deepest first, in record order among equals.
static inline void ct_deepest(CtMove* moves) {
  for (size_t i = 1; i < CT_MOVES; i++) {
    CtMove m = moves[i];
    size_t j = i;
    for (; 0 < j && ct_depth(moves[j - 1].from) < ct_depth(m.from); j--) moves[j] = moves[j - 1];
    moves[j] = m;
  }
}

static inline void ct_option_table(void) {
  if (NULL != CT_TO_PATH) return;
  CT_TO_PATH = (CtMove*)calloc(OPTION_COUNT + 1, sizeof(CtMove));
  CT_TO_HOME = (CtMove*)calloc(OPTION_COUNT + 1, sizeof(CtMove));
  for (size_t i = 0; i < OPTION_COUNT; i++) {
    if (NULL == OPTION_ENTRIES[i].home) continue;
    CT_TO_PATH[CT_MOVES] = (CtMove){ OPTION_ENTRIES[i].home, OPTION_ENTRIES[i].path };
    CT_TO_HOME[CT_MOVES] = (CtMove){ OPTION_ENTRIES[i].path, OPTION_ENTRIES[i].home };
    CT_MOVES++;
  }
  ct_deepest(CT_TO_PATH);
  ct_deepest(CT_TO_HOME);
}

// strndup is POSIX, not C: mingw has none.
static inline char* ct_part(const char* text, size_t len) {
  char* out = (char*)malloc(len + 1);
  memcpy(out, text, len);
  out[len] = '\0';
  return out;
}

static inline size_t ct_keys(const char* path, char** keys) {
  size_t n = 0;
  for (;;) {
    size_t len = strcspn(path, ".");
    keys[n++] = ct_part(path, len);
    if ('\0' == path[len] || 16 == n) return n;
    path += len + 1;
  }
}

// A map's maps copied, at any depth; every other value shared.
static inline voxgig_value* ct_copied(voxgig_value* val) {
  if (!voxgig_is_map(val)) return voxgig_retain(val);
  voxgig_value* out = voxgig_new_map();
  voxgig_map* m = voxgig_as_map(val);
  for (size_t i = 0; i < m->len; i++) {
    voxgig_value* v = ct_copied(m->entries[i].value);
    setp(out, m->entries[i].key, v);
    voxgig_release(v);
  }
  return out;
}

// Whether a value was at the path; it leaves the maps it emptied.
static inline bool ct_take(voxgig_value* root, const char* path, voxgig_value** val) {
  char* keys[16];
  size_t n = ct_keys(path, keys);
  voxgig_value* chain[16] = { root };
  size_t at = 0;
  while (at + 1 < n) {
    voxgig_value* next = voxgig_map_get(voxgig_as_map(chain[at]), keys[at]);
    if (!voxgig_is_map(next)) break;
    chain[++at] = next;
  }
  voxgig_value* got = at + 1 == n ? voxgig_map_get(voxgig_as_map(chain[at]), keys[at]) : NULL;
  if (NULL != got) {
    *val = voxgig_retain(got);
    voxgig_map_erase(voxgig_as_map(chain[at]), keys[at]);
    for (size_t i = at; 0 < i && 0 == voxgig_as_map(chain[i])->len; i--) {
      voxgig_map_erase(voxgig_as_map(chain[i - 1]), keys[i - 1]);
    }
  }
  for (size_t i = 0; i < n; i++) free(keys[i]);
  return NULL != got;
}

// A map merges into a map already at the path, beneath what it holds.
static inline void ct_put(voxgig_value* node, const char* path, voxgig_value* val) {
  char* keys[16];
  size_t n = ct_keys(path, keys);
  for (size_t i = 0; i + 1 < n; i++) {
    voxgig_value* next = voxgig_map_get(voxgig_as_map(node), keys[i]);
    if (!voxgig_is_map(next)) {
      next = voxgig_new_map();
      setp(node, keys[i], next);
      voxgig_release(next);
    }
    node = next;
  }
  voxgig_value* held = voxgig_map_get(voxgig_as_map(node), keys[n - 1]);
  if (voxgig_is_map(held) && voxgig_is_map(val)) {
    voxgig_map* vm = voxgig_as_map(val);
    for (size_t i = 0; i < vm->len; i++) {
      if (NULL == voxgig_map_get(voxgig_as_map(held), vm->entries[i].key)) {
        setp(held, vm->entries[i].key, vm->entries[i].value);
      }
    }
  } else {
    setp(node, keys[n - 1], val);
  }
  for (size_t i = 0; i < n; i++) free(keys[i]);
}

static inline bool ct_named(voxgig_value* item) {
  return voxgig_is_map(item) && voxgig_is_string(voxgig_map_get(voxgig_as_map(item), "name"));
}

// A copy of options, changed while a feature list is the map it names.
static inline voxgig_value* ct_changed(voxgig_value* opts, void (*change)(voxgig_value*, const void*),
                                       const void* given) {
  if (!voxgig_is_map(opts)) return opts;
  voxgig_value* out = ct_copied(opts);
  voxgig_value* list = voxgig_map_get(voxgig_as_map(out), "feature");
  list = voxgig_is_list(list) ? voxgig_retain(list) : NULL;
  if (NULL != list) {
    voxgig_value* fmap = voxgig_new_map();
    for (size_t i = 0; i < voxgig_as_list(list)->len; i++) {
      voxgig_value* item = voxgig_as_list(list)->items[i];
      if (!ct_named(item)) continue;
      voxgig_value* rest = ct_copied(item);
      voxgig_map_erase(voxgig_as_map(rest), "name");
      setp(fmap, get_str(item, "name"), rest);
      voxgig_release(rest);
    }
    setp(out, "feature", fmap);
    voxgig_release(fmap);
  }
  change(out, given);
  if (NULL != list) {
    voxgig_value* fmap = voxgig_map_get(voxgig_as_map(out), "feature");
    voxgig_map* fm = voxgig_is_map(fmap) ? voxgig_as_map(fmap) : NULL;
    voxgig_value* back = voxgig_new_list();
    for (size_t i = 0; i < voxgig_as_list(list)->len; i++) {
      voxgig_value* item = voxgig_as_list(list)->items[i];
      if (!ct_named(item)) {
        voxgig_list_push(voxgig_as_list(back), voxgig_retain(item));
        continue;
      }
      voxgig_value* held = NULL == fm ? NULL : voxgig_map_get(fm, get_str(item, "name"));
      voxgig_value* named = cmap(1, "name", v_str(get_str(item, "name")));
      if (voxgig_is_map(held)) {
        for (size_t k = 0; k < voxgig_as_map(held)->len; k++) {
          setp(named, voxgig_as_map(held)->entries[k].key, voxgig_as_map(held)->entries[k].value);
        }
      }
      voxgig_list_push(voxgig_as_list(back), named);
    }
    for (size_t k = 0; NULL != fm && k < fm->len; k++) {
      bool listed = false;
      for (size_t i = 0; i < voxgig_as_list(list)->len && !listed; i++) {
        voxgig_value* item = voxgig_as_list(list)->items[i];
        listed = ct_named(item) && 0 == strcmp(get_str(item, "name"), fm->entries[k].key);
      }
      if (listed) continue;
      voxgig_value* named = cmap(1, "name", v_str(fm->entries[k].key));
      voxgig_value* held = fm->entries[k].value;
      for (size_t j = 0; voxgig_is_map(held) && j < voxgig_as_map(held)->len; j++) {
        setp(named, voxgig_as_map(held)->entries[j].key, voxgig_as_map(held)->entries[j].value);
      }
      voxgig_list_push(voxgig_as_list(back), named);
    }
    setp(out, "feature", back);
    voxgig_release(back);
    voxgig_release(list);
  }
  return out;
}

// Deepest first, each value leaves the maps it emptied and merges into a map
// already at its new path.
static inline void ct_move(voxgig_value* out, const void* given) {
  const CtMove* moves = (const CtMove*)given;
  for (size_t i = 0; i < CT_MOVES; i++) {
    voxgig_value* val = NULL;
    if (ct_take(out, moves[i].from, &val)) {
      ct_put(out, moves[i].to, val);
      voxgig_release(val);
    }
  }
}

static inline voxgig_value* ct_moved(voxgig_value* opts, const CtMove* moves) {
  return 0 == CT_MOVES ? opts : ct_changed(opts, ct_move, moves);
}

// Options at their paths, with the example of each required one a live client
// lacks but those whose ids `left` lists: a feature's only where they, or the
// model, turn the feature on, and for the scheme the set their own credential
// chooses.
static inline voxgig_value* filled(voxgig_value* opts, const char* const* left);

// Options a test writes at the generator's paths, at this SDK's model paths,
// with nothing added: for a test whose subject is an option left out.
static inline voxgig_value* as_given(voxgig_value* opts) {
  ct_option_table();
  return ct_moved(opts, CT_TO_PATH);
}

static inline void ct_clear(voxgig_value* out, const void* given) {
  (void)given;
  for (size_t i = 0; i < OPTION_COUNT; i++) {
    const OptionEntry* e = &OPTION_ENTRIES[i];
    voxgig_value* val = NULL;
    if (NULL == e->retired || !option_lookup(out, e->path, &val)) continue;
    bool off = voxgig_is_bool(val) && !voxgig_as_bool(val);
    bool empty = voxgig_is_string(val) && '\0' == *voxgig_as_string(val);
    if ((off || empty) && ct_take(out, e->path, &val)) voxgig_release(val);
  }
}

// Options less each retired one they only clear, which this SDK refuses in any form.
static inline voxgig_value* ct_cleared(voxgig_value* opts) {
  for (size_t i = 0; i < OPTION_COUNT; i++) {
    if (NULL != OPTION_ENTRIES[i].retired) return ct_changed(opts, ct_clear, NULL);
  }
  return opts;
}

// The same, with each option this SDK requires that the test leaves out.
static inline voxgig_value* at_path(voxgig_value* opts) {
  return filled(ct_cleared(as_given(opts)), NULL);
}

// Options this SDK hands back, where the generator sets them.
static inline voxgig_value* at_home(voxgig_value* opts) {
  ct_option_table();
  return ct_moved(opts, CT_TO_HOME);
}

static inline char* ct_renamed(const char* path, const CtMove* moves) {
  const CtMove* found = NULL;
  for (size_t i = 0; i < CT_MOVES; i++) {
    size_t n = strlen(moves[i].from);
    if (0 == strncmp(path, moves[i].from, n) && ('\0' == path[n] || '.' == path[n]) &&
        (NULL == found || strlen(found->from) < n)) {
      found = &moves[i];
    }
  }
  if (NULL == found) return strdup(path);
  size_t len = strlen(found->to) + strlen(path) - strlen(found->from) + 1;
  char* out = (char*)malloc(len);
  snprintf(out, len, "%s%s", found->to, path + strlen(found->from));
  return out;
}

// Where this SDK's model sets what the generator sets at a path.
static inline char* home_of(const char* path) {
  ct_option_table();
  return ct_renamed(path, CT_TO_HOME);
}

// ---- options by name -------------------------------------------------------

// The option ids a scheme binds, a key or user slot before a secret.
static const char* const CT_SLOTS[] = { "key", "token", "user", "id", "pass", "secret", NULL };

// The schemes this SDK declares, the primary first.
static inline voxgig_list* ct_schemes(void) {
  voxgig_value* schemes = getp(shared_config(), "schemes");
  return v_is_list(schemes) ? voxgig_as_list(schemes) : NULL;
}

static inline voxgig_value* ct_primary(void) {
  voxgig_list* l = ct_schemes();
  return NULL != l && 0 < l->len ? l->items[0] : NULL;
}

// A scheme's options by slot, the credential's slot first, and a slot of no
// such kind before either; NULL-terminated.
static inline size_t slot_ids(voxgig_value* scheme, const char* ids[7]) {
  size_t n = 0;
  voxgig_value* slots = NULL == scheme ? NULL : getp(scheme, "slot");
  voxgig_map* sm = v_is_map(slots) ? voxgig_as_map(slots) : NULL;
  for (size_t i = 0; NULL != sm && i < sm->len && n < 6; i++) {
    bool known = false;
    for (size_t k = 0; NULL != CT_SLOTS[k]; k++) known = known || 0 == strcmp(CT_SLOTS[k], sm->entries[i].key);
    if (!known && voxgig_is_string(sm->entries[i].value)) ids[n++] = voxgig_as_string(sm->entries[i].value);
  }
  for (size_t i = 0; NULL != sm && NULL != CT_SLOTS[i] && n < 6; i++) {
    const char* id = get_str(slots, CT_SLOTS[i]);
    if (NULL != id) ids[n++] = id;
  }
  ids[n] = NULL;
  return n;
}

// The sets of schemes this SDK chooses between, the first the default.
static inline voxgig_list* ct_sets(void) {
  voxgig_value* sets = getp(shared_config(), "sets");
  return v_is_list(sets) ? voxgig_as_list(sets) : NULL;
}

// The schemes of a set; NULL where none.
static inline voxgig_list* ct_set_schemes(voxgig_value* set) {
  voxgig_value* held = NULL == set ? NULL : getp(set, "scheme");
  return v_is_list(held) ? voxgig_as_list(held) : NULL;
}

#define CT_SET_IDS 16

// A set's options, scheme by scheme; of a scheme that refreshes its token, the
// token. NULL-terminated.
static inline size_t set_ids(voxgig_value* set, const char* ids[CT_SET_IDS + 1]) {
  size_t n = 0;
  voxgig_list* held = ct_set_schemes(set);
  for (size_t s = 0; NULL != held && s < held->len; s++) {
    voxgig_value* scheme = held->items[s];
    const char* kind = get_str(scheme, "kind");
    const char* each[7] = { NULL };
    if (NULL != kind && (0 == strcmp(kind, "client") || 0 == strcmp(kind, "refresh"))) {
      each[0] = get_str(getp(scheme, "slot"), "token");
    } else {
      slot_ids(scheme, each);
    }
    for (size_t i = 0; NULL != each[i] && n < CT_SET_IDS; i++) {
      bool known = false;
      for (size_t k = 0; k < n; k++) known = known || 0 == strcmp(ids[k], each[i]);
      if (!known) ids[n++] = each[i];
    }
  }
  ids[n] = NULL;
  return n;
}

// The option ids the first set binds, a key or user slot before a secret.
static inline size_t ct_bound(const char* ids[CT_SET_IDS + 1]) {
  voxgig_list* sets = ct_sets();
  if (NULL != sets && 0 < sets->len) return set_ids(sets->items[0], ids);
  return slot_ids(ct_primary(), ids);
}

typedef struct {
  const char* name;
  const OptionEntry* entry;
} CtName;

static CtName* CT_BYNAME = NULL;
static size_t CT_NAMES = 0;

static inline CtName* ct_name(const char* name) {
  for (size_t i = 0; i < CT_NAMES; i++) {
    if (0 == strcmp(CT_BYNAME[i].name, name)) return &CT_BYNAME[i];
  }
  return NULL;
}

// Each option by its id, and each active one by each path it was set at. A
// former path several options list names the one the first set binds, else
// the first.
static inline void ct_names(void) {
  if (NULL != CT_BYNAME) return;
  size_t cap = OPTION_COUNT;
  for (size_t i = 0; i < OPTION_COUNT; i++) {
    for (size_t w = 0; NULL != OPTION_ENTRIES[i].was && NULL != OPTION_ENTRIES[i].was[w]; w++) cap++;
  }
  CT_BYNAME = (CtName*)calloc(cap + 1, sizeof(CtName));
  for (size_t i = 0; i < OPTION_COUNT; i++) {
    CT_BYNAME[CT_NAMES++] = (CtName){ OPTION_ENTRIES[i].id, &OPTION_ENTRIES[i] };
  }
  const char* bound[CT_SET_IDS + 1];
  ct_bound(bound);
  for (int claimed = 1; 0 <= claimed; claimed--) {
    for (size_t i = 0; i < OPTION_COUNT; i++) {
      const OptionEntry* e = &OPTION_ENTRIES[i];
      bool binds = false;
      for (size_t b = 0; NULL != bound[b]; b++) binds = binds || 0 == strcmp(bound[b], e->id);
      if (binds != (1 == claimed) || !e->active) continue;
      for (size_t w = 0; NULL != e->was && NULL != e->was[w]; w++) {
        CtName* held = ct_name(e->was[w]);
        if (NULL == held) CT_BYNAME[CT_NAMES++] = (CtName){ e->was[w], e };
        else if (!held->entry->active) held->entry = e;
      }
    }
  }
}

static inline char* ct_join(const char* a, const char* b) {
  size_t len = strlen(a) + strlen(b) + 2;
  char* out = (char*)malloc(len);
  snprintf(out, len, "%s%s%s", a, '\0' == a[0] || '\0' == b[0] ? "" : ".", b);
  return out;
}

static inline bool ct_heads(const char* name, const char* path) {
  size_t n = strlen(name);
  return 0 == strncmp(path, name, n) && ('\0' == path[n] || '.' == path[n]);
}

// Whether an option is named at the path or beneath it; beneath only, with strict.
static inline bool ct_named_at(const char* path, bool strict) {
  ct_names();
  size_t n = strlen(path);
  for (size_t i = 0; i < CT_NAMES; i++) {
    const char* name = CT_BYNAME[i].name;
    if (0 == strncmp(name, path, n) && (('\0' == name[n] && !strict) || '.' == name[n])) return true;
  }
  return false;
}

// A value at a dotted path, merged with a map already there unless it replaces it.
static inline void place(voxgig_value* node, const char* path, voxgig_value* value, bool replace) {
  voxgig_value* here = NULL;
  if (!replace && voxgig_is_map(value) && option_lookup(node, path, &here) && voxgig_is_map(here)) {
    voxgig_map* vm = voxgig_as_map(value);
    for (size_t i = 0; i < vm->len; i++) setp(here, vm->entries[i].key, vm->entries[i].value);
    return;
  }
  option_place(node, path, value);
}

static inline const char* ct_setting_path(const char* id) {
  for (size_t i = 0; i < OPTION_COUNT; i++) {
    const OptionEntry* e = &OPTION_ENTRIES[i];
    if (0 == strcmp(e->id, id)) return NULL != e->home ? e->home : e->path;
  }
  return id;
}

// The options giving a scheme (the first set's where NULL) value and second by
// slot, placed into opts, which is returned.
static inline voxgig_value* with_credential(voxgig_value* opts, const char* value, const char* second,
                                            voxgig_value* scheme) {
  const char* ids[CT_SET_IDS + 1];
  if (NULL == scheme) ct_bound(ids);
  else slot_ids(scheme, ids);
  if (NULL != value && NULL != ids[0]) place(opts, ct_setting_path(ids[0]), v_str(value), false);
  if (NULL != second && NULL != ids[0] && NULL != ids[1]) {
    place(opts, ct_setting_path(ids[1]), v_str(second), false);
  }
  return opts;
}

static inline voxgig_value* credential(const char* value, const char* second, voxgig_value* scheme) {
  return with_credential(v_map(), value, second, scheme);
}

// Where this SDK sets an option a test names by its id or by a path it was
// set at. A name no option has, beneath one that has, follows it.
static inline char* path_of(const char* name) {
  ct_names();
  const CtName* head = NULL;
  for (size_t i = 0; i < CT_NAMES; i++) {
    if (ct_heads(CT_BYNAME[i].name, name) && (NULL == head || strlen(head->name) < strlen(CT_BYNAME[i].name))) {
      head = &CT_BYNAME[i];
    }
  }
  if (NULL == head) {
    ct_option_table();
    return ct_renamed(name, CT_TO_PATH);
  }
  return ct_join(head->entry->path, name + strlen(head->name) + ('.' == name[strlen(head->name)]));
}

// Whether a value put at a path would replace none.
static inline bool ct_vacant(voxgig_value* opts, const char* path) {
  char* keys[16];
  size_t n = ct_keys(path, keys);
  bool vacant = false;
  for (size_t i = 0; i < n && !vacant && voxgig_is_map(opts); i++) {
    opts = voxgig_map_get(voxgig_as_map(opts), keys[i]);
    vacant = NULL == opts;
  }
  for (size_t i = 0; i < n; i++) free(keys[i]);
  return vacant;
}

static inline bool ct_turned_on(voxgig_value* opts, const char* name) {
  char id[256];
  snprintf(id, sizeof(id), "feature.%s.active", name);
  char* path = path_of(id);
  voxgig_value* on = NULL;
  if (!option_lookup(opts, path, &on) || voxgig_is_null(on)) {
    // The options of a client that sets none, read once.
    static voxgig_value* started = NULL;
    if (NULL == started) started = sdk_options(test_sdk(NULL, NULL));
    on = NULL;
    option_lookup(started, path, &on);
  }
  free(path);
  return NULL != on && voxgig_is_bool(on) && voxgig_as_bool(on);
}

static inline bool ct_set_true(voxgig_value* opts, const char* id) {
  char* path = path_of(id);
  voxgig_value* on = NULL;
  bool held = option_lookup(opts, path, &on) && voxgig_is_bool(on) && voxgig_as_bool(on);
  free(path);
  return held;
}

static inline voxgig_value* set_of(voxgig_value* opts);

static inline void ct_fill(voxgig_value* out, const void* given) {
  const char* const* left = (const char* const*)given;
  if (ct_set_true(out, "test.active") || ct_set_true(out, "feature.test.active")) return;
  for (size_t i = 0; i < OPTION_COUNT; i++) {
    const OptionEntry* e = &OPTION_ENTRIES[i];
    bool kept = false;
    for (size_t l = 0; NULL != left && NULL != left[l]; l++) kept = kept || 0 == strcmp(left[l], e->id);
    if (kept || NULL == e->example || !ct_vacant(out, e->path)) continue;
    if (NULL != e->feature && !ct_turned_on(out, e->feature)) continue;
    const char* name = 0 == strcmp("auth.scheme", e->id) ? get_str(set_of(out), "name") : NULL;
    voxgig_value* val = NULL == name || 0 == strlen(name) ? json_parse(e->example) : v_str(name);
    ct_put(out, e->path, val);
    voxgig_release(val);
  }
}

static inline voxgig_value* filled(voxgig_value* opts, const char* const* left) {
  // An example is the value a test that leaves the option out gives.
  for (size_t i = 0; i < OPTION_COUNT; i++) {
    if (NULL == OPTION_ENTRIES[i].example) continue;
    return ct_changed(NULL == opts || v_is_noval(opts) ? v_map() : opts, ct_fill, left);
  }
  return opts;
}

// A feature's option by the key its source reads, where no id or former path names it.
static inline const char* ct_by_key(const char* name) {
  for (size_t i = OPTION_COUNT; 0 < i; i--) {
    const OptionEntry* e = &OPTION_ENTRIES[i - 1];
    if (!e->active || NULL == e->feature || NULL == e->key) continue;
    size_t len = strlen(e->feature) + strlen(e->key) + 10;
    char* key = (char*)malloc(len);
    snprintf(key, len, "feature.%s.%s", e->feature, e->key);
    bool found = 0 == strcmp(key, name) && NULL == ct_name(key);
    free(key);
    if (found) return e->id;
  }
  return NULL;
}

static inline char* ct_option_at(const char* name) {
  const char* id = ct_by_key(name);
  return path_of(NULL == id ? name : id);
}

typedef void (*CtInto)(void* ud, const char* name, voxgig_value* value);

// A corpus value in a former form, given to into in today's; true where it was one.
// A map holding keys no option has replaced a scalar: a number sets each leaf; a string
// sets a list of its comma-separated parts, or a number; null switches it off.
static inline bool ct_former(const char* name, voxgig_value* value, CtInto into, void* ud) {
  const char* kind = option_kind(value);
  bool map = 0 != strcmp("map", kind);
  for (size_t i = 0; !map && i < voxgig_as_map(value)->len; i++) {
    char* full = ct_join(name, voxgig_as_map(value)->entries[i].key);
    map = !ct_named_at(full, false);
    free(full);
  }
  char* at = path_of(name);
  const OptionEntry* found = NULL;
  for (size_t i = 0; map && NULL == found && i < OPTION_COUNT; i++) {
    const OptionEarlier* earlier = OPTION_ENTRIES[i].earlier;
    if (NULL != earlier && (0 == strcmp(name, earlier->at) || 0 == strcmp(at, earlier->at)) &&
        0 == strcmp(kind, earlier->from)) {
      found = &OPTION_ENTRIES[i];
    }
  }
  free(at);
  if (NULL == found) return false;
  if (0 == strcmp("option_moved", found->earlier->code)) {
    into(ud, found->id, value);
  } else if (0 == strcmp("null", kind)) {
    char* off = ct_join(name, "active");
    into(ud, off, v_bool(false));
    free(off);
  } else if (0 != strcmp(found->id, name)) {
    for (size_t i = 0; i < OPTION_COUNT; i++) {
      const OptionEntry* e = &OPTION_ENTRIES[i];
      if (e->active && ct_heads(name, e->id) && 0 != strcmp(name, e->id)) into(ud, e->id, value);
    }
  } else {
    voxgig_value* dflt = NULL == found->dflt ? NULL : json_parse(found->dflt);
    const char* text = voxgig_is_string(value) ? voxgig_as_string(value) : "";
    if (v_is_list(dflt)) {
      voxgig_value* parts = v_list();
      for (const char* p = text; '\0' != *p;) {
        size_t len = strcspn(p, ",");
        const char* s = p;
        const char* e = p + len;
        while (s < e && ascii_space((unsigned char)*s)) s++;
        while (e > s && ascii_space((unsigned char)e[-1])) e--;
        if (e > s) {
          char* part = ct_part(s, (size_t)(e - s));
          voxgig_list_push(voxgig_as_list(parts), v_str(part));
          free(part);
        }
        p += len + (',' == p[len]);
      }
      into(ud, found->id, parts);
    } else {
      char* end = NULL;
      double num = voxgig_is_int(value) ? (double)voxgig_as_int(value)
        : voxgig_is_double(value) ? voxgig_as_double(value) : voxgig_strtod(text, &end);
      if (!voxgig_is_number(value) && NULL != end && '\0' != *end) num = NAN;
      into(ud, found->id, v_num(num));
    }
  }
  return true;
}

static inline void ct_visit(voxgig_value* node, const char* prefix, CtInto into, void* ud) {
  if (!voxgig_is_map(node)) return;
  voxgig_map* m = voxgig_as_map(node);
  for (size_t i = 0; i < m->len; i++) {
    voxgig_value* value = m->entries[i].value;
    char* name = ct_join(prefix, m->entries[i].key);
    if (v_is_noval(value) || ct_former(name, value, into, ud)) {
      free(name);
      continue;
    }
    if (voxgig_is_map(value) && 0 < voxgig_as_map(value)->len && ct_named_at(name, true)) {
      ct_visit(value, name, into, ud);
    } else {
      CtName* held = ct_name(name);
      if (NULL == held || held->entry->active) into(ud, name, value);
    }
    free(name);
  }
}

static inline void ct_into_out(void* ud, const char* name, voxgig_value* value) {
  char* path = ct_option_at(name);
  place((voxgig_value*)ud, path, value, false);
  free(path);
}

typedef struct {
  voxgig_value* out;
  voxgig_value* entry;
  const char* own;
} CtFeatureInto;

static inline void ct_into_feature(void* ud, const char* name, voxgig_value* value) {
  CtFeatureInto* to = (CtFeatureInto*)ud;
  char* path = ct_option_at(name);
  size_t n = strlen(to->own);
  if (0 == strncmp(path, to->own, n)) place(to->entry, path + n, value, false);
  else place(to->out, path, value, false);
  free(path);
}

// The options a corpus case writes, where this SDK sets them: by id or former path,
// in today's form, less any it does not take, a retired one among them. A feature's
// options in the array form of `feature` stay in its entry.
static inline voxgig_value* translated(voxgig_value* opts) {
  voxgig_value* out = v_map();
  if (!voxgig_is_map(opts)) return out;
  voxgig_value* feature = getp(opts, "feature");
  bool listed = v_is_list(feature);
  voxgig_value* top = v_map();
  voxgig_map* om = voxgig_as_map(opts);
  for (size_t i = 0; i < om->len; i++) {
    if (!listed || 0 != strcmp("feature", om->entries[i].key)) {
      setp(top, om->entries[i].key, om->entries[i].value);
    }
  }
  ct_visit(top, "", ct_into_out, out);
  if (listed) {
    char* fpath = path_of("feature");
    voxgig_value* items = v_list();
    voxgig_list* fl = voxgig_as_list(feature);
    for (size_t i = 0; i < fl->len; i++) {
      voxgig_value* item = fl->items[i];
      if (!ct_named(item)) {
        voxgig_list_push(voxgig_as_list(items), voxgig_retain(item));
        continue;
      }
      const char* fname = get_str(item, "name");
      voxgig_value* entry = cmap(1, "name", v_str(fname));
      size_t len = strlen(fpath) + strlen(fname) + 3;
      char* own = (char*)malloc(len);
      snprintf(own, len, "%s.%s.", fpath, fname);
      voxgig_value* rest = v_map();
      voxgig_map* im = voxgig_as_map(item);
      for (size_t k = 0; k < im->len; k++) {
        if (0 != strcmp("name", im->entries[k].key)) setp(rest, im->entries[k].key, im->entries[k].value);
      }
      char* prefix = ct_join("feature", fname);
      CtFeatureInto to = { out, entry, own };
      ct_visit(rest, prefix, ct_into_feature, &to);
      free(prefix);
      free(own);
      voxgig_list_push(voxgig_as_list(items), entry);
    }
    place(out, fpath, items, true);
    free(fpath);
  }
  return out;
}

static inline bool ct_word(char c) {
  return ascii_alnum((unsigned char)c) || '_' == c || '$' == c;
}

// Each match of name standing as a whole name replaced: no word character or
// dot before it, no word character after. Malloc'd.
static inline char* ct_replace_name(const char* text, const char* name, const char* with) {
  size_t n = strlen(name), w = strlen(with), cap = strlen(text) + 1;
  for (const char* p = strstr(text, name); NULL != p; p = strstr(p + 1, name)) cap += w;
  char* out = (char*)malloc(cap);
  size_t at = 0;
  for (const char* p = text; '\0' != *p;) {
    bool whole = 0 == strncmp(p, name, n) && (p == text || !(ct_word(p[-1]) || '.' == p[-1])) &&
      !ct_word(p[n]);
    if (whole) {
      memcpy(out + at, with, w);
      at += w;
      p += n;
    } else {
      out[at++] = *p++;
    }
  }
  out[at] = '\0';
  return out;
}

// A message naming an option by a former name, renamed as this SDK sets it. Malloc'd.
static inline char* renamed_text(const char* text) {
  ct_names();
  char* out = strdup(NULL == text ? "" : text);
  bool* done = (bool*)calloc(CT_NAMES + 1, sizeof(bool));
  for (;;) {
    // The earlier names a message can quote, camel-cased or dotted, longest first.
    const CtName* next = NULL;
    for (size_t i = 0; i < CT_NAMES; i++) {
      const CtName* c = &CT_BYNAME[i];
      bool quoted = 0 != strcmp(c->name, c->entry->id) &&
        (NULL != strchr(c->name, '.') || NULL != strpbrk(c->name, "ABCDEFGHIJKLMNOPQRSTUVWXYZ"));
      if (!done[i] && quoted && (NULL == next || strlen(next->name) < strlen(c->name))) next = c;
    }
    if (NULL == next) break;
    done[next - CT_BYNAME] = true;
    char* renamed = ct_replace_name(out, next->name, next->entry->path);
    free(out);
    out = renamed;
  }
  free(done);
  return out;
}

// The set a client of these options uses: borrowed, NULL where none. A set is
// chosen by the values its schemes' records hold too.
static inline voxgig_value* set_of(voxgig_value* opts) {
  voxgig_value* scope = v_map();
  const char* ids[] = { "auth.active", "auth.scheme", "server.name", "base", NULL };
  for (size_t i = 0; NULL != ids[i]; i++) {
    char* path = path_of(ids[i]);
    voxgig_value* val = NULL;
    if (option_lookup(opts, path, &val)) place(scope, path, val, false);
    free(path);
  }
  voxgig_list* sets = ct_sets();
  for (size_t i = 0; NULL != sets && i < sets->len; i++) {
    voxgig_list* held = ct_set_schemes(sets->items[i]);
    for (size_t s = 0; NULL != held && s < held->len; s++) {
      voxgig_value* slot = getp(held->items[s], "slot");
      voxgig_map* sm = v_is_map(slot) ? voxgig_as_map(slot) : NULL;
      for (size_t k = 0; NULL != sm && k < sm->len; k++) {
        if (!voxgig_is_string(sm->entries[k].value)) continue;
        char* path = path_of(voxgig_as_string(sm->entries[k].value));
        voxgig_value* val = NULL;
        if (option_lookup(opts, path, &val)) place(scope, path, val, false);
        free(path);
      }
    }
  }
  voxgig_value* held = sdk_options(test_sdk(NULL, scope));
  char* spath = path_of("auth.scheme");
  voxgig_value* name = NULL;
  bool named = option_lookup(held, spath, &name) && voxgig_is_string(name);
  free(spath);
  for (size_t i = 0; named && NULL != sets && i < sets->len; i++) {
    if (v_str_eq(getp(sets->items[i], "name"), voxgig_as_string(name))) return sets->items[i];
  }
  return NULL;
}

// The scheme of the set of one scheme a client of these options uses:
// borrowed, NULL where its set holds several, or none.
static inline voxgig_value* scheme_of(voxgig_value* opts) {
  voxgig_list* held = ct_set_schemes(set_of(opts));
  if (NULL == held || 1 != held->len) return NULL;
  voxgig_list* all = ct_schemes();
  for (size_t i = 0; NULL != all && i < all->len; i++) {
    const char* name = get_str(all->items[i], "name");
    if (NULL != name && v_str_eq(getp(held->items[0], "name"), name)) return all->items[i];
  }
  return NULL;
}

// Whether a client of these options would sign.
static inline bool signs(voxgig_value* opts) {
  voxgig_list* held = ct_set_schemes(set_of(opts));
  for (size_t i = 0; NULL != held && i < held->len; i++) {
    if (v_str_eq(getp(held->items[i], "kind"), "hmac")) return true;
  }
  return false;
}

// The kinds of scheme that place a credential, and those that send it as given.
static const char* const PLACING[] = { "apikey", "bearer", "basic", NULL };
static const char* const RAW[] = { "apikey", "bearer", NULL };

static inline bool ct_kinded(voxgig_value* scheme, const char* const* kinds) {
  const char* kind = get_str(scheme, "kind");
  for (size_t i = 0; NULL != kind && NULL != kinds[i]; i++) {
    if (0 == strcmp(kind, kinds[i])) return true;
  }
  return false;
}

static inline const char* ct_placed(voxgig_value* scheme) {
  const char* at = get_str(getp(scheme, "auth"), "in");
  return NULL == at || '\0' == at[0] ? "header" : at;
}

// The name a scheme sends its credential under.
static inline const char* sent_as(voxgig_value* scheme) {
  const char* name = get_str(getp(scheme, "auth"), "name");
  return NULL == name || '\0' == name[0] ? "Authorization" : name;
}

static inline voxgig_value* scheme_at(const char* in, const char* name) {
  return cmap(1, "auth", cmap(2, "in", v_str(in), "name", v_str(name)));
}

// A header name in lower case, or with its first letter upper case. Malloc'd.
static inline char* spelled(const char* name, bool upper) {
  char* out = strdup(name);
  for (char* c = out; '\0' != *c; c++) *c = (char)ascii_lower((unsigned char)*c);
  if (upper) out[0] = (char)ascii_upper((unsigned char)out[0]);
  return out;
}

static inline int way_count(voxgig_value* scheme) {
  return 0 == strcmp("query", ct_placed(scheme)) ? 1 : 2;
}

// Options with a value set under a scheme's name for every call, the i-th way:
// a header or a cookie, in each spelling of the header, or a parameter's default.
static inline voxgig_value* with_way(voxgig_value* opts, voxgig_value* scheme, const char* value, int i) {
  const char* name = sent_as(scheme);
  if (1 == way_count(scheme)) {
    setp(opts, "params", cmap(1, name, v_str(value)));
    return opts;
  }
  bool cookie = 0 == strcmp("cookie", ct_placed(scheme));
  char pair[256];
  snprintf(pair, sizeof(pair), "theme=dark; %s=%s", name, value);
  char* own = spelled(cookie ? "cookie" : name, 1 == i);
  setp(opts, "headers", cmap(1, own, v_str(cookie ? pair : value)));
  free(own);
  return opts;
}

// An operation's point that declares the scheme's name as an argument.
static inline voxgig_value* point_with(voxgig_value* scheme) {
  voxgig_value* args = cmap(1, "params", v_list());
  if (NULL != scheme) {
    const char* in = ct_placed(scheme);
    voxgig_value* name = v_str(sent_as(scheme));
    setp(args, in, clist(1, cmap(3, "name", name, "orig", name, "kind", v_str(in))));
  }
  return cmap(5,
    "parts", clist(1, v_str("thing")),
    "args", args,
    "params", v_list(),
    "alias", v_map(),
    "transform", v_map());
}

// Whether both schemes send under one name in one place, a header's in any case.
static inline bool ct_alike(voxgig_value* one, voxgig_value* two) {
  const char* in = ct_placed(one);
  if (0 != strcmp(in, ct_placed(two))) return false;
  return 0 == strcmp("header", in) ? 0 == ascii_casecmp(sent_as(one), sent_as(two))
    : 0 == strcmp(sent_as(one), sent_as(two));
}

// Whether a scheme of each of these sets sends its credential under one name.
static inline bool shares_name(voxgig_list* one, voxgig_list* other) {
  for (size_t i = 0; i < one->len; i++) {
    for (size_t k = 0; k < other->len; k++) {
      if (v_str_eq(getp(one->items[i], "kind"), "hmac")) continue;
      if (ct_alike(one->items[i], other->items[k])) return true;
    }
  }
  return false;
}

// Whether the scheme at an index of a set is alike to another, from an index on.
static inline bool ct_shared(voxgig_list* held, size_t at, size_t from) {
  for (size_t i = from; i < held->len; i++) {
    if (i != at && ct_alike(held->items[at], held->items[i])) return true;
  }
  return false;
}

static inline int hex_digit(char c) {
  if ('0' <= c && c <= '9') return c - '0';
  if ('a' <= c && c <= 'f') return c - 'a' + 10;
  if ('A' <= c && c <= 'F') return c - 'A' + 10;
  return -1;
}

// n bytes of a query, percent-decoded, malloc'd.
static inline char* pct_decode(const char* text, size_t n) {
  char* out = (char*)malloc(n + 1);
  size_t len = 0;
  for (size_t i = 0; i < n; i++) {
    if ('%' == text[i] && i + 2 < n && 0 <= hex_digit(text[i + 1]) && 0 <= hex_digit(text[i + 2])) {
      out[len++] = (char)(hex_digit(text[i + 1]) * 16 + hex_digit(text[i + 2]));
      i += 2;
    } else {
      out[len++] = text[i];
    }
  }
  out[len] = '\0';
  return out;
}

// n bytes of text after *found, a malloc'd text or NULL, joined with ", ".
static inline void found_add(char** found, const char* text, size_t n) {
  size_t have = NULL == *found ? 0 : strlen(*found) + 2;
  char* next = (char*)realloc(*found, have + n + 1);
  if (0 < have) memcpy(next + have - 2, ", ", 2);
  memcpy(next + have, text, n);
  next[have + n] = '\0';
  *found = next;
}

static inline void found_in_query(char** found, const char* url, const char* name) {
  const char* at = NULL == url ? NULL : strchr(url, '?');
  for (const char* pair = NULL == at ? NULL : at + 1; NULL != pair;) {
    size_t plen = strcspn(pair, "&");
    size_t klen = strcspn(pair, "=&");
    char* key = pct_decode(pair, klen);
    if (0 == strcmp(key, name)) {
      size_t from = klen < plen ? klen + 1 : plen;
      char* value = pct_decode(pair + from, plen - from);
      found_add(found, value, strlen(value));
      free(value);
    }
    free(key);
    pair = '\0' == pair[plen] ? NULL : pair + plen + 1;
  }
}

static inline void found_in_cookie(char** found, const char* header, const char* name) {
  for (const char* piece = header; NULL != piece;) {
    size_t plen = strcspn(piece, ";");
    size_t from = 0;
    while (from < plen && ' ' == piece[from]) from++;
    size_t to = plen;
    while (from < to && ' ' == piece[to - 1]) to--;
    size_t klen = strcspn(piece + from, "=;");
    if (klen > to - from) klen = to - from;
    if (strlen(name) == klen && 0 == strncmp(piece + from, name, klen)) {
      size_t vfrom = from + klen < to ? from + klen + 1 : to;
      found_add(found, piece + vfrom, to - vfrom);
    }
    piece = '\0' == piece[plen] ? NULL : piece + plen + 1;
  }
}

// What a request carries under a name where it is placed, a header's name in
// any case: every copy, joined, so one still holding a refused credential
// fails. Malloc'd; NULL where none.
static inline char* found_at(const char* url, voxgig_value* headers, const char* where, const char* name) {
  char* found = NULL;
  if (0 == strcmp(where, "query")) {
    found_in_query(&found, url, name);
    return found;
  }
  bool cookie = 0 == strcmp(where, "cookie");
  voxgig_map* hm = voxgig_is_map(headers) ? voxgig_as_map(headers) : NULL;
  for (size_t i = 0; NULL != hm && i < hm->len; i++) {
    voxgig_value* value = hm->entries[i].value;
    if (0 != ascii_casecmp(hm->entries[i].key, cookie ? "cookie" : name) || !voxgig_is_string(value)) continue;
    if (cookie) found_in_cookie(&found, voxgig_as_string(value), name);
    else found_add(&found, voxgig_as_string(value), strlen(voxgig_as_string(value)));
  }
  return found;
}

static inline bool ct_holds(voxgig_value* opts, const char* id) {
  voxgig_value* val = NULL;
  return option_lookup(opts, option_path(id), &val) && NULL != val && !voxgig_is_undef(val);
}

// A test of where the credential goes needs a scheme of one of kinds, sent
// alone: options whose client would use another set, or that hold no value its
// scheme reads but one another scheme of those kinds reads, are pinned to the
// first such scheme placing it where the primary does, each value moved by
// position to the option of its slot; NULL where none.
static inline voxgig_value* keyed(voxgig_value* opts, const char* const* kinds) {
  voxgig_value* given = voxgig_is_map(opts) ? v_clone(opts) : v_map();
  voxgig_value* set = set_of(given);
  voxgig_value* chosen = scheme_of(given);
  if (NULL == set) return given;
  const char* own[CT_SET_IDS + 1];
  if (NULL != chosen) slot_ids(chosen, own);
  else set_ids(set, own);
  bool held = false;
  for (size_t i = 0; NULL != own[i] && !held; i++) held = ct_holds(given, own[i]);
  voxgig_value* from = NULL;
  voxgig_list* sets = ct_sets();
  for (size_t i = 0; !held && NULL == from && NULL != sets && i < sets->len; i++) {
    voxgig_list* schemes = ct_set_schemes(sets->items[i]);
    for (size_t s = 0; NULL == from && NULL != schemes && s < schemes->len; s++) {
      const char* ids[7];
      slot_ids(schemes->items[s], ids);
      bool holds = false;
      for (size_t k = 0; NULL != ids[k] && !holds; k++) holds = ct_holds(given, ids[k]);
      if (ct_kinded(schemes->items[s], kinds) && holds) from = schemes->items[s];
    }
  }
  if (NULL != chosen && ct_kinded(chosen, kinds) && NULL == from) return given;
  voxgig_list* all = ct_schemes();
  const char* primary = NULL == all || 0 == all->len ? "header" : ct_placed(all->items[0]);
  voxgig_value* scheme = NULL;
  for (size_t i = 0; NULL == scheme && NULL != all && i < all->len; i++) {
    bool alone = false;
    for (size_t k = 0; !alone && NULL != sets && k < sets->len; k++) {
      voxgig_list* schemes = ct_set_schemes(sets->items[k]);
      alone = NULL != schemes && 1 == schemes->len &&
        v_str_eq(getp(schemes->items[0], "name"), get_str(all->items[i], "name"));
    }
    if (alone && ct_kinded(all->items[i], kinds) && 0 == strcmp(ct_placed(all->items[i]), primary)) {
      scheme = all->items[i];
    }
  }
  if (NULL == scheme) return NULL;
  const char* moved[CT_SET_IDS + 1];
  const char* to[7];
  if (NULL != from) slot_ids(from, moved);
  else memcpy(moved, own, sizeof(moved));
  slot_ids(scheme, to);
  voxgig_value* values[CT_SET_IDS] = { NULL };
  for (size_t i = 0; NULL != moved[i]; i++) {
    if (!ct_take(given, option_path(moved[i]), &values[i])) values[i] = NULL;
  }
  char* spath = path_of("auth.scheme");
  place(given, spath, getp(scheme, "name"), false);
  free(spath);
  for (size_t i = 0; NULL != moved[i] && NULL != to[i]; i++) {
    if (NULL != values[i]) place(given, option_path(to[i]), values[i], false);
  }
  return given;
}

// Why a test of where the credential goes skips: no scheme places one alone where
// the client signs or sends several, or each encodes the key a raw case sends as given.
#define UNKEYED "a client of these options signs or sends several credentials, and this SDK declares no scheme placing one " \
  "alone where its primary does"
#define UNRAW "this SDK declares no scheme sending a key as given where its primary places one"

#endif // PROJECTNAME_CTEST_H

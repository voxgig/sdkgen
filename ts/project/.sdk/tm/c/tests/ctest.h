// Minimal C test harness for the ProjectName SDK test binaries. Each test
// file #includes this and "api.h", runs checks via CHECK/CHECK_EQ_STR/etc.,
// and ends its main() with TEST_SUMMARY(name) which prints a
// "<name>: N checks, M failed" line and returns non-zero on any failure.

#ifndef PROJECTNAME_CTEST_H
#define PROJECTNAME_CTEST_H

#include "api.h"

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

static inline size_t ct_keys(const char* path, char** keys) {
  size_t n = 0;
  for (;;) {
    size_t len = strcspn(path, ".");
    keys[n++] = strndup(path, len);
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

// Deepest first, each value leaves the maps it emptied and merges into a map
// already at its new path. A feature list is moved as the map it names.
static inline voxgig_value* ct_moved(voxgig_value* opts, const CtMove* moves) {
  if (0 == CT_MOVES || !voxgig_is_map(opts)) return opts;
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
  for (size_t i = 0; i < CT_MOVES; i++) {
    voxgig_value* val = NULL;
    if (ct_take(out, moves[i].from, &val)) {
      ct_put(out, moves[i].to, val);
      voxgig_release(val);
    }
  }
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

// Options a test writes at the generator's paths, at this SDK's model paths.
static inline voxgig_value* at_path(voxgig_value* opts) {
  ct_option_table();
  return ct_moved(opts, CT_TO_PATH);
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

// Where this SDK's model sets what the generator sets at a path, and back.
static inline char* path_of(const char* path) {
  ct_option_table();
  return ct_renamed(path, CT_TO_PATH);
}

static inline char* home_of(const char* path) {
  ct_option_table();
  return ct_renamed(path, CT_TO_HOME);
}

#endif // PROJECTNAME_CTEST_H

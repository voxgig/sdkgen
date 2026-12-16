// option utility (mirrors utility/OptionUtility.ts): the table make_options
// builds, and the accessors every read of an option goes through.

#include "sdk.h"

#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// What make_options derives, in the slots after the options.
static const OptionEntry DERIVED_ENTRIES[] = {
  { .id = "featureorder", .derived = 1 },
  { .id = "testmode", .derived = 2 },
  { .id = "scheme", .derived = 3 },
  { .id = "allowmethod", .derived = 4 },
  { .id = "allowop", .derived = 5 },
};

const OptionDerivedEntries DERIVED = {
  &DERIVED_ENTRIES[0], &DERIVED_ENTRIES[1], &DERIVED_ENTRIES[2],
  &DERIVED_ENTRIES[3], &DERIVED_ENTRIES[4],
};

static size_t entry_slot(const OptionEntry* entry) {
  return 0 < entry->derived ? OPTION_COUNT + (size_t)(entry->derived - 1) : entry->slot;
}

const OptionEntry* option_entry(const char* id) {
  for (size_t i = 0; NULL != id && i < OPTION_COUNT; i++) {
    if (0 == strcmp(id, OPTION_ENTRIES[i].id)) return &OPTION_ENTRIES[i];
  }
  return NULL;
}

const char* option_path(const char* id) {
  const OptionEntry* entry = option_entry(id);
  return NULL == entry ? id : entry->path;
}

// The value at a dotted path through nested maps, and whether it is set, to
// null included. The value is borrowed.
bool option_lookup(voxgig_value* node, const char* path, voxgig_value** out) {
  if (NULL != out) *out = NULL;
  if (NULL == path) return false;
  const char* at = path;
  for (;;) {
    if (!v_is_map(node)) return false;
    size_t len = strcspn(at, ".");
    node = voxgig_map_get_n(voxgig_as_map(node), at, len);
    if (NULL == node || voxgig_is_undef(node)) return false;
    if ('\0' == at[len]) break;
    at += len + 1;
  }
  if (NULL != out) *out = node;
  return true;
}

voxgig_value* option_walk(voxgig_value* node, const char* path) {
  voxgig_value* found = NULL;
  return option_lookup(node, path, &found) ? voxgig_retain(found) : voxgig_new_undef();
}

// Sets a value at a dotted path, making the maps on the way; undef removes it.
void option_place(voxgig_value* map, const char* path, voxgig_value* val) {
  if (!v_is_map(map) || NULL == path) return;
  bool remove = NULL == val || voxgig_is_undef(val);
  voxgig_value* node = map;
  const char* at = path;
  for (;;) {
    size_t len = strcspn(at, ".");
    char* key = (char*)malloc(len + 1);
    memcpy(key, at, len);
    key[len] = '\0';
    if ('\0' == at[len]) {
      if (remove) voxgig_map_erase(voxgig_as_map(node), key);
      else setp(node, key, val);
      free(key);
      return;
    }
    voxgig_value* next = voxgig_map_get(voxgig_as_map(node), key);
    if (!v_is_map(next)) {
      if (remove || v_is_list(next)) {
        free(key);
        return;
      }
      next = voxgig_new_map();
      setp(node, key, next);
      voxgig_release(next);
    }
    free(key);
    node = next;
    at += len + 1;
  }
}

static voxgig_value* slot_value(voxgig_value* table, size_t slot) {
  voxgig_list* l = v_is_list(table) ? voxgig_as_list(table) : NULL;
  return NULL != l && slot < l->len ? voxgig_retain(l->items[slot]) : voxgig_new_undef();
}

// A context built by hand has no table: its options map is read as
// make_options would read it, else its client's table, else its client's options.
static voxgig_value* untabled(Context* ctx, const OptionEntry* entry) {
  voxgig_value* options = NULL;
  if (NULL != ctx) {
    ProjectNameSDK* client = ctx->client;
    bool none = v_is_noval(ctx->options);
    if (none && NULL != client && NULL != client->rootctx && NULL != client->rootctx->optable) {
      return slot_value(client->rootctx->optable, entry_slot(entry));
    }
    options = none && NULL != client ? client->_options : ctx->options;
  }
  if (DERIVED.allowmethod == entry || DERIVED.allowop == entry) {
    voxgig_value* list = option_walk(options,
      option_path(DERIVED.allowmethod == entry ? "allow.method" : "allow.op"));
    voxgig_value* set = allow_set(list);
    voxgig_release(list);
    return set;
  }
  if (0 < entry->derived) return voxgig_new_undef();
  if (!entry->active) {
    return NULL == entry->dflt ? voxgig_new_undef() : json_parse(entry->dflt);
  }
  return option_walk(options, entry->path);
}

// The option's value, from the table the client's context carries. Named
// option_value, not option: the SDK's headers rename each name they declare,
// and `option` would rename getopt's `struct option` in a caller's program.
voxgig_value* option_value(Context* ctx, const OptionEntry* entry) {
  if (NULL == entry) return voxgig_new_undef();
  if (NULL != ctx && NULL != ctx->optable) return slot_value(ctx->optable, entry_slot(entry));
  return untabled(ctx, entry);
}

voxgig_value* config_option(Context* ctx, const OptionEntry* entry) {
  if (NULL == ctx || NULL == entry) return voxgig_new_undef();
  return option_walk(getp(ctx->config, "options"), entry->path);
}

// The option a caller sets at a path, as the config's `needs` names it.
voxgig_value* option_at(Context* ctx, const char* path) {
  for (size_t i = 0; NULL != path && i < OPTION_COUNT; i++) {
    if (OPTION_ENTRIES[i].active && 0 == strcmp(path, OPTION_ENTRIES[i].path)) {
      return option_value(ctx, &OPTION_ENTRIES[i]);
    }
  }
  return voxgig_new_undef();
}

static const OptionEntry* feature_entry(const char* name, const char* key) {
  for (size_t i = 0; NULL != name && NULL != key && i < OPTION_COUNT; i++) {
    const OptionEntry* entry = &OPTION_ENTRIES[i];
    if (NULL != entry->feature && NULL != entry->key &&
        0 == strcmp(name, entry->feature) && 0 == strcmp(key, entry->key)) {
      return entry;
    }
  }
  return NULL;
}

// A feature's option by the key its source reads.
voxgig_value* feature_option(Context* ctx, const char* name, const char* key) {
  const OptionEntry* entry = feature_entry(name, key);
  if (NULL != entry) return option_value(ctx, entry);
  voxgig_value* features = option_value(ctx, option_entry("feature"));
  voxgig_value* feature = getp(features, name);
  voxgig_value* val = getp(feature, key);
  voxgig_release(feature);
  voxgig_release(features);
  return val;
}

char* feature_path(const char* name, const char* key) {
  const OptionEntry* entry = feature_entry(name, key);
  if (NULL != entry) return strdup(entry->path);
  const char* base = option_path("feature");
  size_t len = strlen(base) + strlen(name) + strlen(key) + 3;
  char* path = (char*)malloc(len);
  snprintf(path, len, "%s.%s.%s", base, name, key);
  return path;
}

// One predicate for the constructor's credential check and the mark a call carries.
bool secrets_active(Context* ctx) {
  voxgig_value* active = feature_option(ctx, "secrets", "active");
  bool on = voxgig_is_bool(active) && voxgig_as_bool(active);
  voxgig_release(active);
  return on;
}

// A feature's options in the shape its own model declares, wherever a
// project sets them.
voxgig_value* feature_options(Context* ctx, const char* name) {
  voxgig_value* out = voxgig_new_map();
  voxgig_value* features = option_value(ctx, option_entry("feature"));
  voxgig_value* given = getp(features, name);
  voxgig_release(features);
  if (v_is_map(given)) {
    voxgig_map* gm = voxgig_as_map(given);
    for (size_t i = 0; i < gm->len; i++) setp(out, gm->entries[i].key, gm->entries[i].value);
  }
  const char* base = option_path("feature");
  size_t plen = strlen(base) + strlen(name) + 2;
  char* prefix = (char*)malloc(plen);
  snprintf(prefix, plen, "%s.%s.", base, name);
  plen = strlen(prefix);
  // Every moved key goes before any is restored, since options may swap paths.
  for (size_t i = 0; i < OPTION_COUNT; i++) {
    const OptionEntry* entry = &OPTION_ENTRIES[i];
    if (NULL == entry->feature || 0 != strcmp(name, entry->feature) ||
        0 != strncmp(entry->path, prefix, plen) || 0 == strcmp(entry->path + plen, entry->key)) {
      continue;
    }
    const char* rest = entry->path + plen;
    size_t len = strcspn(rest, ".");
    char* key = (char*)malloc(len + 1);
    memcpy(key, rest, len);
    key[len] = '\0';
    voxgig_map_erase(voxgig_as_map(out), key);
    free(key);
  }
  for (size_t i = 0; i < OPTION_COUNT; i++) {
    const OptionEntry* entry = &OPTION_ENTRIES[i];
    if (NULL == entry->feature || 0 != strcmp(name, entry->feature)) continue;
    voxgig_value* val = option_value(ctx, entry);
    if (!v_is_noval(val)) setp(out, entry->key, val);
    voxgig_release(val);
  }
  free(prefix);
  voxgig_release(given);
  return out;
}

// Each option read once at its path, or its default where it is off, then
// the derived values, which the table takes.
voxgig_value* make_option_table(voxgig_value* opts, OptionDerived derived) {
  voxgig_value* table = voxgig_new_list();
  voxgig_list* l = voxgig_as_list(table);
  for (size_t i = 0; i < OPTION_COUNT; i++) {
    const OptionEntry* entry = &OPTION_ENTRIES[i];
    voxgig_value* val = NULL;
    if (entry->active) {
      if (!option_lookup(opts, entry->path, &val)) val = NULL;
      voxgig_list_push(l, NULL == val ? voxgig_new_undef() : voxgig_retain(val));
    } else {
      voxgig_list_push(l, NULL == entry->dflt ? voxgig_new_undef() : json_parse(entry->dflt));
    }
  }
  voxgig_value* values[] = { derived.featureorder, derived.testmode, derived.scheme,
    derived.allowmethod, derived.allowop };
  for (size_t i = 0; i < sizeof(values) / sizeof(values[0]); i++) {
    voxgig_list_push(l, NULL == values[i] ? voxgig_new_undef() : values[i]);
  }
  return table;
}

// Where a caller set a moved or retired option: the first, by id.
bool refused_option(voxgig_value* opts, OptionRefusal* out) {
  for (size_t i = 0; i < OPTION_COUNT; i++) {
    const OptionEntry* entry = &OPTION_ENTRIES[i];
    for (size_t w = 0; NULL != entry->was && NULL != entry->was[w]; w++) {
      if (option_lookup(opts, entry->was[w], NULL)) {
        *out = (OptionRefusal){ entry, entry->was[w], true };
        return true;
      }
    }
    if (NULL != entry->retired && option_lookup(opts, entry->path, NULL)) {
      *out = (OptionRefusal){ entry, entry->path, false };
      return true;
    }
  }
  return false;
}

// The names a comma-separated allow option lists, upper-cased.
voxgig_value* allow_set(voxgig_value* list) {
  voxgig_value* set = voxgig_new_map();
  if (!v_is_str(list)) return set;
  const char* at = voxgig_as_string(list);
  for (;;) {
    size_t len = strcspn(at, ",");
    const char* s = at;
    const char* e = at + len;
    while (s < e && isspace((unsigned char)*s)) s++;
    while (e > s && isspace((unsigned char)e[-1])) e--;
    if (s < e) {
      char* name = (char*)malloc((size_t)(e - s) + 1);
      for (size_t i = 0; s + i < e; i++) name[i] = (char)toupper((unsigned char)s[i]);
      name[e - s] = '\0';
      setp(set, name, voxgig_new_bool(true));
      free(name);
    }
    if ('\0' == at[len]) return set;
    at += len + 1;
  }
}

bool allows(voxgig_value* set, const char* item) {
  if (!v_is_map(set) || NULL == item) return false;
  size_t len = strlen(item);
  char* name = (char*)malloc(len + 1);
  for (size_t i = 0; i <= len; i++) name[i] = (char)toupper((unsigned char)item[i]);
  voxgig_value* found = voxgig_map_get(voxgig_as_map(set), name);
  free(name);
  return NULL != found && voxgig_is_bool(found) && voxgig_as_bool(found);
}

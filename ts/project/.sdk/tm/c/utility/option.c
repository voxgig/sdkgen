// option utility (mirrors utility/OptionUtility.ts): the table make_options
// builds, and the accessors every read of an option goes through.

#include "sdk.h"
#include "ascii.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// What make_options derives, in the slots after the options.
static const OptionEntry DERIVED_ENTRIES[] = {
  { .id = "featureorder", .derived = 1 },
  { .id = "testmode", .derived = 2 },
  { .id = "set", .derived = 3 },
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

// Sets a value at a dotted path, making the maps absent on the way; undef
// removes it. A value on the way that is not a map is left for validation to
// refuse.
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
      if (remove || !(v_is_noval(next) || v_is_null(next))) {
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

// The value at an option's path, else the default make_options fills there.
static voxgig_value* given(voxgig_value* options, const OptionEntry* entry) {
  voxgig_value* found = NULL;
  if (option_lookup(options, entry->path, &found)) return voxgig_retain(found);
  return entry->active && NULL != entry->dflt ? json_parse(entry->dflt) : voxgig_new_undef();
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
    const OptionEntry* list = option_entry(DERIVED.allowmethod == entry ? "allow.method" : "allow.op");
    voxgig_value* names = NULL == list ? voxgig_new_undef() : given(options, list);
    voxgig_value* set = allow_set(names);
    voxgig_release(names);
    return set;
  }
  if (0 < entry->derived) return voxgig_new_undef();
  if (!entry->active) {
    return NULL == entry->dflt ? voxgig_new_undef() : json_parse(entry->dflt);
  }
  return given(options, entry);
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

static bool feature_on(Context* ctx, const char* name) {
  voxgig_value* active = feature_option(ctx, name, "active");
  bool on = voxgig_is_bool(active) && voxgig_as_bool(active);
  voxgig_release(active);
  return on;
}

// One predicate for the constructor's credential check and the mark a call carries.
bool secrets_active(Context* ctx) {
  return feature_on(ctx, "secrets") || feature_on(ctx, "station");
}

// A copy of a map without the value at a path, and without a map that held only it.
static voxgig_value* without(voxgig_value* map, const char* path) {
  size_t len = strcspn(path, ".");
  voxgig_value* at = v_is_map(map) ? voxgig_map_get_n(voxgig_as_map(map), path, len) : NULL;
  if (NULL == at) return voxgig_retain(map);
  voxgig_value* inner = '\0' == path[len] ? NULL : without(at, path + len + 1);
  voxgig_value* out = voxgig_new_map();
  voxgig_map* m = voxgig_as_map(map);
  for (size_t i = 0; i < m->len; i++) {
    const char* k = m->entries[i].key;
    if (strlen(k) != len || 0 != strncmp(k, path, len)) {
      setp(out, k, m->entries[i].value);
    } else if (NULL != inner && !(v_is_map(inner) && 0 == voxgig_as_map(inner)->len)) {
      setp(out, k, inner);
    }
  }
  if (NULL != inner) voxgig_release(inner);
  return out;
}

// A copy of a map with a value at a path, making the maps on the way.
static voxgig_value* within(voxgig_value* map, const char* path, voxgig_value* val) {
  voxgig_value* out = voxgig_new_map();
  if (v_is_map(map)) {
    voxgig_map* m = voxgig_as_map(map);
    for (size_t i = 0; i < m->len; i++) setp(out, m->entries[i].key, m->entries[i].value);
  }
  size_t len = strcspn(path, ".");
  char* key = (char*)malloc(len + 1);
  memcpy(key, path, len);
  key[len] = '\0';
  if ('\0' == path[len]) {
    setp(out, key, val);
  } else {
    voxgig_value* placed = within(voxgig_map_get(voxgig_as_map(out), key), path + len + 1, val);
    setp(out, key, placed);
    voxgig_release(placed);
  }
  free(key);
  return out;
}

// A feature's options by the keys its source reads, a dotted key as a member.
voxgig_value* feature_options(Context* ctx, const char* name) {
  voxgig_value* features = option_value(ctx, option_entry("feature"));
  voxgig_value* given = getp(features, name);
  voxgig_release(features);
  voxgig_value* out = v_is_map(given) ? voxgig_retain(given) : voxgig_new_map();
  const char* base = option_path("feature");
  size_t plen = strlen(base) + strlen(name) + 2;
  char* prefix = (char*)malloc(plen);
  snprintf(prefix, plen, "%s.%s.", base, name);
  plen = strlen(prefix);
  // Every path a key replaces goes before any key is placed: a key may be another's path.
  for (size_t i = 0; i < OPTION_COUNT; i++) {
    const OptionEntry* entry = &OPTION_ENTRIES[i];
    if (NULL == entry->feature || 0 != strcmp(name, entry->feature) ||
        0 != strncmp(entry->path, prefix, plen) || 0 == strcmp(entry->path + plen, entry->key)) {
      continue;
    }
    voxgig_value* less = without(out, entry->path + plen);
    voxgig_release(out);
    out = less;
  }
  for (size_t i = 0; i < OPTION_COUNT; i++) {
    const OptionEntry* entry = &OPTION_ENTRIES[i];
    if (NULL == entry->feature || 0 != strcmp(name, entry->feature)) continue;
    voxgig_value* val = option_value(ctx, entry);
    if (!v_is_noval(val)) {
      voxgig_value* more = within(out, entry->key, val);
      voxgig_release(out);
      out = more;
    }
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
  voxgig_value* values[] = { derived.featureorder, derived.testmode, derived.set,
    derived.allowmethod, derived.allowop };
  for (size_t i = 0; i < sizeof(values) / sizeof(values[0]); i++) {
    voxgig_list_push(l, NULL == values[i] ? voxgig_new_undef() : values[i]);
  }
  return table;
}

static size_t depth(const char* path) {
  size_t n = 1;
  for (; '\0' != *path; path++) n += '.' == *path;
  return n;
}

const char* option_kind(voxgig_value* val) {
  if (NULL == val || v_is_noval(val)) return "other";
  if (voxgig_is_null(val)) return "null";
  if (voxgig_is_list(val)) return "list";
  if (voxgig_is_map(val)) return "map";
  if (voxgig_is_string(val)) return "string";
  if (voxgig_is_number(val)) return "number";
  if (voxgig_is_bool(val)) return "boolean";
  return "other";
}

// A value of the kind an option's former form took. A map where the options
// now sit beneath the same path is the former form only with a key of its own.
static bool former(voxgig_value* opts, const char* at, const char* from) {
  voxgig_value* val = NULL;
  if (!option_lookup(opts, at, &val) || 0 != strcmp(from, option_kind(val))) return false;
  if (0 != strcmp("map", from)) return true;
  size_t alen = strlen(at);
  bool beneath = false;
  for (size_t i = 0; !beneath && i < OPTION_COUNT; i++) {
    const OptionEntry* entry = &OPTION_ENTRIES[i];
    beneath = entry->active && 0 == strncmp(entry->path, at, alen) && '.' == entry->path[alen];
  }
  if (!beneath) return true;
  voxgig_map* m = voxgig_as_map(val);
  for (size_t k = 0; k < m->len; k++) {
    const char* key = m->entries[k].key;
    bool own = true;
    for (size_t i = 0; own && i < OPTION_COUNT; i++) {
      const OptionEntry* entry = &OPTION_ENTRIES[i];
      if (!entry->active || 0 != strncmp(entry->path, at, alen) || '.' != entry->path[alen]) {
        continue;
      }
      const char* rest = entry->path + alen + 1;
      size_t len = strcspn(rest, ".");
      own = !(strlen(key) == len && 0 == strncmp(key, rest, len));
    }
    if (own) return true;
  }
  return false;
}

static int path_cmp(const void* a, const void* b) {
  return strcmp(*(const char* const*)a, *(const char* const*)b);
}

// Where an option set at a former path is set now: each option that names it.
static char* moved_to(const char* at) {
  const char** paths = (const char**)malloc(sizeof(char*) * (OPTION_COUNT + 1));
  size_t n = 0;
  size_t len = 1;
  for (size_t i = 0; i < OPTION_COUNT; i++) {
    const OptionEntry* entry = &OPTION_ENTRIES[i];
    for (size_t w = 0; entry->active && NULL != entry->was && NULL != entry->was[w]; w++) {
      if (0 == strcmp(at, entry->was[w])) {
        paths[n++] = entry->path;
        len += strlen(entry->path) + 4;
        break;
      }
    }
  }
  qsort(paths, n, sizeof(char*), path_cmp);
  char* out = (char*)malloc(len);
  out[0] = '\0';
  for (size_t i = 0; i < n; i++) {
    if (0 < i) strcat(out, " or ");
    strcat(out, paths[i]);
  }
  free(paths);
  return out;
}

static char* joined(const char* a, const char* b, const char* c) {
  size_t len = strlen(a) + strlen(b) + strlen(c) + 1;
  char* out = (char*)malloc(len);
  snprintf(out, len, "%s%s%s", a, b, c);
  return out;
}

static void refusal(OptionRefusal* out, const char* code, const char* at, char* text) {
  free(out->text);
  *out = (OptionRefusal){ code, at, text };
}

bool refused_option(voxgig_value* opts, OptionRefusal* out) {
  *out = (OptionRefusal){ NULL, NULL, NULL };
#define DEEPER(path) (NULL == out->at || depth(out->at) < depth(path))
  for (size_t i = 0; i < OPTION_COUNT; i++) {
    const OptionEntry* entry = &OPTION_ENTRIES[i];
    const OptionEarlier* earlier = entry->earlier;
    if (NULL != earlier && DEEPER(earlier->at) && former(opts, earlier->at, earlier->from)) {
      refusal(out, earlier->code, earlier->at, strdup(earlier->text));
    }
    for (size_t w = 0; NULL != entry->was && NULL != entry->was[w]; w++) {
      if (entry->active && DEEPER(entry->was[w]) && option_lookup(opts, entry->was[w], NULL)) {
        char* to = moved_to(entry->was[w]);
        refusal(out, "option_moved", entry->was[w], joined("has moved: set ", to, " instead"));
        free(to);
      }
    }
    if (NULL != entry->retired && DEEPER(entry->path) && option_lookup(opts, entry->path, NULL)) {
      refusal(out, "option_retired", entry->path, joined("is retired: ", entry->retired, ""));
    }
    for (size_t w = 0; NULL != entry->unused && (0 == w || (NULL != entry->was && NULL != entry->was[w - 1])); w++) {
      const char* at = 0 == w ? entry->path : entry->was[w - 1];
      if (!DEEPER(at) || !option_lookup(opts, at, NULL)) continue;
      char* to = moved_to(at);
      if ('\0' == to[0]) refusal(out, "option_unused", at, joined("is not used: ", entry->unused, ""));
      free(to);
    }
  }
#undef DEEPER
  return NULL != out->at;
}

// The slot carrying a kind's credential: Basic's `user`, a signing key's `id`.
static const char* credential_slot(const char* kind) {
  if (NULL == kind) return NULL;
  if (0 == strcmp("apikey", kind)) return "key";
  if (0 == strcmp("bearer", kind) || 0 == strcmp("client", kind) || 0 == strcmp("refresh", kind)) {
    return "token";
  }
  if (0 == strcmp("basic", kind)) return "user";
  if (0 == strcmp("hmac", kind)) return "id";
  return NULL;
}

static bool auth_off(Context* ctx) {
  voxgig_value* active = option_value(ctx, option_entry("auth.active"));
  bool off = voxgig_is_bool(active) && !voxgig_as_bool(active);
  voxgig_release(active);
  return off;
}

voxgig_value* option_auth_set(Context* ctx) {
  return auth_off(ctx) ? NULL : option_declared_set(ctx);
}

voxgig_value* option_declared_set(Context* ctx) {
  voxgig_value* set = option_value(ctx, DERIVED.set);
  bool held = v_is_map(set);
  // Only the table yields a map, and it holds the set for the client's life.
  voxgig_release(set);
  if (held) return set;
  voxgig_value* sets = NULL == ctx ? NULL : getp(ctx->config, "sets");
  return v_is_list(sets) && 0 < voxgig_as_list(sets)->len ? voxgig_as_list(sets)->items[0] : NULL;
}

// The secrets feature is gated, so its state is read where it keeps it for
// the signer: the client's shared map, `secrets: { credential, tokenid, held }`.
voxgig_value* option_held(Context* ctx, const char* id) {
  if (NULL == id || '\0' == id[0]) return voxgig_new_undef();
  voxgig_value* shared = NULL == ctx ? NULL : ctx->shared;
  if (!v_is_map(shared) && NULL != ctx && NULL != ctx->client && NULL != ctx->client->rootctx) {
    shared = ctx->client->rootctx->shared;
  }
  voxgig_value* secrets = getp(shared, "secrets");
  const char* tokenid = get_str(secrets, "tokenid");
  const char* held = NULL != tokenid && 0 == strcmp(tokenid, id)
    ? get_str(secrets, "credential") : get_str(getp(secrets, "held"), id);
  if (NULL != held && '\0' != held[0]) return voxgig_new_string(held);
  return option_value(ctx, option_entry(id));
}

voxgig_value* option_auth_scheme(Context* ctx) {
  return auth_off(ctx) ? NULL : option_declared_scheme(ctx);
}

voxgig_value* option_declared_scheme(Context* ctx) {
  voxgig_value* held = getp(option_declared_set(ctx), "scheme");
  voxgig_value* first = v_is_list(held) && 0 < voxgig_as_list(held)->len
    ? voxgig_as_list(held)->items[0] : NULL;
  voxgig_value* schemes = NULL == ctx ? NULL : getp(ctx->config, "schemes");
  for (size_t i = 0; NULL != first && v_is_list(schemes) && i < voxgig_as_list(schemes)->len; i++) {
    voxgig_value* s = voxgig_as_list(schemes)->items[i];
    const char* a = get_str(s, "name");
    const char* b = get_str(first, "name");
    if (NULL != a && NULL != b && 0 == strcmp(a, b)) return s;
  }
  return first;
}

const char* option_slot_id(voxgig_value* scheme, const char* slot) {
  if (!v_is_map(scheme)) return NULL;
  const char* which = NULL != slot ? slot : credential_slot(get_str(scheme, "kind"));
  return NULL == which ? NULL : get_str(getp(scheme, "slot"), which);
}

voxgig_value* option_slot_value(Context* ctx, voxgig_value* scheme, const char* slot) {
  const char* id = option_slot_id(scheme, slot);
  return NULL == id ? voxgig_new_undef() : option_value(ctx, option_entry(id));
}

// An allow option as a refusal quotes it: its names joined by commas. Malloc'd.
char* allow_text(voxgig_value* list) {
  voxgig_list* l = v_is_list(list) ? voxgig_as_list(list) : NULL;
  size_t len = 1;
  for (size_t i = 0; NULL != l && i < l->len; i++) {
    len += (voxgig_is_string(l->items[i]) ? strlen(voxgig_as_string(l->items[i])) : 0) + 1;
  }
  char* out = (char*)malloc(len);
  out[0] = '\0';
  for (size_t i = 0; NULL != l && i < l->len; i++) {
    if (0 < i) strcat(out, ",");
    if (voxgig_is_string(l->items[i])) strcat(out, voxgig_as_string(l->items[i]));
  }
  return out;
}

// The names an allow option lists, upper-cased.
voxgig_value* allow_set(voxgig_value* list) {
  voxgig_value* set = voxgig_new_map();
  if (!v_is_list(list)) return set;
  voxgig_list* l = voxgig_as_list(list);
  for (size_t n = 0; n < l->len; n++) {
    if (!voxgig_is_string(l->items[n])) continue;
    const char* s = voxgig_as_string(l->items[n]);
    const char* e = s + strlen(s);
    while (s < e && ascii_space((unsigned char)*s)) s++;
    while (e > s && ascii_space((unsigned char)e[-1])) e--;
    if (s < e) {
      char* name = (char*)malloc((size_t)(e - s) + 1);
      for (size_t i = 0; s + i < e; i++) name[i] = (char)ascii_upper((unsigned char)s[i]);
      name[e - s] = '\0';
      setp(set, name, voxgig_new_bool(true));
      free(name);
    }
  }
  return set;
}

bool allows(voxgig_value* set, const char* item) {
  if (!v_is_map(set) || NULL == item) return false;
  size_t len = strlen(item);
  char* name = (char*)malloc(len + 1);
  for (size_t i = 0; i <= len; i++) name[i] = (char)ascii_upper((unsigned char)item[i]);
  voxgig_value* found = voxgig_map_get(voxgig_as_map(set), name);
  free(name);
  return NULL != found && voxgig_is_bool(found) && voxgig_as_bool(found);
}

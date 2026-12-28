// make_options utility (mirrors utility/MakeOptionsUtility.ts).

#include "sdk.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static const char* const CLEAN[] = {
  "clean.active", "clean.keys", "clean.values", "clean.mask", "clean.hint", "clean.min", NULL,
};

// The auth options a scheme sets, by the key after `auth.` in each option's id.
static const char* const SCHEME_AUTH[] = { "auth.prefix", "auth.name", NULL };

static int mo_cmp_cstr(const void* a, const void* b) {
  return strcmp(*(const char* const*)a, *(const char* const*)b);
}

static voxgig_value* mo_plain(voxgig_value* val, const char* name) {
  if (!voxgig_is_map(val)) return voxgig_retain(val);
  voxgig_value* out = v_map();
  voxgig_map* m = voxgig_as_map(val);
  int rbac = NULL != name && 0 == strcmp(name, "rbac");
  for (size_t i = 0; i < m->len; i++) {
    const char* k = m->entries[i].key;
    if (0 != strcmp(k, "entity") && !(rbac && 0 == strcmp(k, "rules"))) {
      setp(out, k, voxgig_retain(m->entries[i].value));
    }
  }
  return out;
}

// A copy of the map without the value at the path; the given map is untouched.
static voxgig_value* mo_less(voxgig_value* map, const char* path) {
  size_t len = strcspn(path, ".");
  voxgig_value* at = v_is_map(map) ? voxgig_map_get_n(voxgig_as_map(map), path, len) : NULL;
  if (NULL == at) return voxgig_retain(map);
  voxgig_value* out = v_map();
  voxgig_map* m = voxgig_as_map(map);
  for (size_t i = 0; i < m->len; i++) {
    const char* k = m->entries[i].key;
    if (strlen(k) != len || 0 != strncmp(k, path, len)) {
      setp(out, k, m->entries[i].value);
    } else if ('\0' != path[len]) {
      voxgig_value* less = mo_less(at, path + len + 1);
      setp(out, k, less);
      voxgig_release(less);
    }
  }
  return out;
}

// The options to scan for secrets. The feature map is keyed by feature
// names, not field names, so it is scanned as a list: `secrets` must not
// make every setting of that feature a secret. Entity blocks hold entity
// settings and seeded records, never a credential, so none is scanned, and
// nor are rbac's rules, keyed by entity and operation names, or the clean
// settings, wherever the model places them.
static voxgig_value* mo_settings(voxgig_value* opts) {
  voxgig_value* val = mo_less(opts, "clean");
  for (size_t i = 0; NULL != CLEAN[i]; i++) {
    voxgig_value* less = mo_less(val, option_path(CLEAN[i]));
    voxgig_release(val);
    val = less;
  }
  voxgig_value* out = v_map();
  voxgig_map* m = voxgig_is_map(val) ? voxgig_as_map(val) : NULL;
  for (size_t i = 0; NULL != m && i < m->len; i++) {
    const char* k = m->entries[i].key;
    voxgig_value* v = m->entries[i].value;
    if (0 == strcmp(k, "entity")) continue;
    if (0 == strcmp(k, "feature") && (voxgig_is_map(v) || voxgig_is_list(v))) {
      voxgig_value* list = v_list();
      if (voxgig_is_map(v)) {
        voxgig_map* fm = voxgig_as_map(v);
        for (size_t f = 0; f < fm->len; f++) {
          voxgig_list_push(voxgig_as_list(list), mo_plain(fm->entries[f].value, fm->entries[f].key));
        }
      } else {
        voxgig_list* fl = voxgig_as_list(v);
        for (size_t f = 0; f < fl->len; f++) {
          voxgig_list_push(voxgig_as_list(list), mo_plain(fl->items[f], get_str(fl->items[f], "name")));
        }
      }
      v = list;
    } else if (0 == strcmp(k, "test")) {
      v = mo_plain(v, NULL);
    } else {
      voxgig_retain(v);
    }
    setp(out, k, v);
    voxgig_release(v);
  }
  voxgig_release(val);
  return out;
}

// The value at a path in a map: borrowed, NULL where unset.
static voxgig_value* mo_at(voxgig_value* map, const char* path) {
  voxgig_value* found = NULL;
  option_lookup(map, path, &found);
  return found;
}

// An option's value at its path in a map, by its id.
static voxgig_value* mo_read(voxgig_value* map, const char* id) {
  return mo_at(map, option_path(id));
}

// A credential is one by its record, wherever the model moves it.
static void mo_add_secrets(voxgig_value* cleancfg, voxgig_value* opts) {
  for (size_t i = 0; i < OPTION_COUNT; i++) {
    if (!OPTION_ENTRIES[i].active || !OPTION_ENTRIES[i].secret) continue;
    voxgig_value* val = mo_at(opts, OPTION_ENTRIES[i].path);
    if (NULL != val) clean_add_secret_cfg(cleancfg, val);
  }
}

static bool mo_true(voxgig_value* v) {
  return voxgig_is_bool(v) && voxgig_as_bool(v);
}

static bool mo_filled(voxgig_value* v) {
  return voxgig_is_string(v) && '\0' != voxgig_as_string(v)[0];
}

// A value as a caller passes it at a path: `{ a: { b: value } }`.
static char* mo_passed(const char* path, const char* value) {
  char* out = strdup(value);
  const char* end = path + strlen(path);
  while (end > path) {
    const char* start = end;
    while (start > path && '.' != start[-1]) start--;
    size_t len = strlen(out) + (size_t)(end - start) + 8;
    char* next = (char*)malloc(len);
    snprintf(next, len, "{ %.*s: %s }", (int)(end - start), start, out);
    free(out);
    out = next;
    end = start > path ? start - 1 : path;
  }
  return out;
}

// The over values on base, which it changes: maps merge at every depth, and
// anything else, a list among them, replaces what is beneath it. Returns base,
// or a new reference to over.
static voxgig_value* mo_overlay(voxgig_value* base, voxgig_value* over) {
  if (NULL == over || v_is_noval(over)) return base;
  if (!v_is_map(base) || !v_is_map(over)) {
    if (NULL != base) voxgig_release(base);
    return voxgig_retain(over);
  }
  voxgig_map* om = voxgig_as_map(over);
  for (size_t i = 0; i < om->len; i++) {
    voxgig_value* here = voxgig_map_get(voxgig_as_map(base), om->entries[i].key);
    voxgig_value* merged = mo_overlay(NULL == here ? NULL : voxgig_retain(here), om->entries[i].value);
    setp(base, om->entries[i].key, merged);
    voxgig_release(merged);
  }
  return base;
}

// Whether a feature starts: its switch may sit outside the feature map.
static bool mo_starts(const char* name, voxgig_value* dflt, voxgig_value* opts, voxgig_value* cfgopts) {
  char* path = feature_path(name, "active");
  voxgig_value* on = NULL;
  if (!option_lookup(opts, path, &on) || voxgig_is_null(on)) option_lookup(cfgopts, path, &on);
  free(path);
  return mo_true(NULL == on || voxgig_is_null(on) ? getp(dflt, "active") : on);
}

// The model's options for a feature sit beneath the caller's.
static void mo_feature_defaults(voxgig_value* opts, voxgig_value* cfgopts, voxgig_value* cfgfeature) {
  const char* fpath = option_path("feature");
  voxgig_value* feature = NULL;
  bool given = option_lookup(opts, fpath, &feature);
  if (!voxgig_is_map(cfgfeature) || (given && !voxgig_is_map(feature) && !voxgig_is_null(feature))) {
    return;
  }
  voxgig_value* out = voxgig_is_map(feature) ? feature : NULL;
  voxgig_map* cm = voxgig_as_map(cfgfeature);
  for (size_t i = 0; i < cm->len; i++) {
    const char* name = cm->entries[i].key;
    voxgig_value* dflt = getp(cm->entries[i].value, "options");
    voxgig_value* fgiven = NULL == out ? NULL : voxgig_map_get(voxgig_as_map(out), name);
    if (NULL != fgiven && voxgig_is_null(fgiven)) fgiven = NULL;
    if (!voxgig_is_map(dflt) || (NULL == fgiven && !mo_starts(name, dflt, opts, cfgopts)) ||
        (NULL != fgiven && !voxgig_is_map(fgiven))) {
      continue;
    }
    voxgig_value* merged = mo_overlay(voxgig_clone(dflt), fgiven);
    if (NULL == out) {
      out = v_map();
      option_place(opts, fpath, out);
    }
    setp(out, name, merged);
  }
}

// A copy of the config's options with the primary's auth options replaced by
// the scheme's, each at its option's path.
static voxgig_value* mo_scheme_auth(voxgig_value* cfgopts, voxgig_value* auth) {
  voxgig_value* out = voxgig_clone(cfgopts);
  for (size_t i = 0; NULL != SCHEME_AUTH[i]; i++) {
    voxgig_value* val = NULL;
    option_lookup(auth, SCHEME_AUTH[i] + strlen("auth."), &val);
    option_place(out, option_path(SCHEME_AUTH[i]), val);
  }
  return out;
}

static bool mo_namechar(char c) {
  return ('a' <= c && c <= 'z') || ('A' <= c && c <= 'Z') || ('0' <= c && c <= '9') || '_' == c;
}

static void mo_append(char** out, size_t* len, size_t* cap, const char* s, size_t n) {
  while (*len + n + 1 > *cap) {
    *cap *= 2;
    *out = (char*)realloc(*out, *cap);
  }
  memcpy(*out + *len, s, n);
  *len += n;
  (*out)[*len] = '\0';
}

/* A refusal's message, cleaned as every error is. */
static PNError* mo_refuse(voxgig_value* cleancfg, const char* code, const char* msg) {
  voxgig_value* cleaned = clean_cfg(cleancfg, v_str(msg));
  return pn_error_new(code, voxgig_is_string(cleaned) ? voxgig_as_string(cleaned) : msg);
}

static bool mo_refuse_fmt(voxgig_value* cleancfg, const char* code, PNError** err,
    const char* fmt, const char* a, const char* b, const char* c, const char* d) {
  int mlen = snprintf(NULL, 0, fmt, a, b, c, d);
  char* msg = (char*)malloc((size_t)mlen + 1);
  snprintf(msg, (size_t)mlen + 1, fmt, a, b, c, d);
  if (err) *err = mo_refuse(cleancfg, code, msg);
  free(msg);
  return false;
}

/* A server named by the caller gives the base URL, unless the caller gave
 * one, and its variables' defaults, beneath the caller's. */
static bool mo_named_server(voxgig_value* given, voxgig_value* opts, voxgig_value* config,
    voxgig_value* cleancfg, const char* sdkname, voxgig_value** variables, PNError** err) {
  *variables = mo_read(opts, "server.variable");
  voxgig_value* namedv = mo_read(given, "server.name");
  if (!voxgig_is_string(namedv)) return true;
  const char* named = voxgig_as_string(namedv);

  voxgig_value* servers = getp(config, "servers");
  voxgig_list* sl = v_is_list(servers) ? voxgig_as_list(servers) : NULL;
  voxgig_value* found = NULL;
  size_t nl = 0;
  for (size_t i = 0; NULL != sl && i < sl->len; i++) {
    const char* sn = get_str(sl->items[i], "name");
    if (NULL == sn) continue;
    nl += strlen(sn) + 2;
    if (NULL == found && 0 == strcmp(sn, named)) found = sl->items[i];
  }

  if (NULL == found) {
    char* names = (char*)malloc(nl + 5);
    names[0] = '\0';
    for (size_t i = 0; NULL != sl && i < sl->len; i++) {
      const char* sn = get_str(sl->items[i], "name");
      if (NULL == sn) continue;
      if ('\0' != names[0]) strcat(names, ", ");
      strcat(names, sn);
    }
    if ('\0' == names[0]) strcpy(names, "none");
    mo_refuse_fmt(cleancfg, "server_unknown", err,
      "%s: no server is named '%s': the API declares %s%s", sdkname, named, names, "");
    free(names);
    return false;
  }

  if (!mo_filled(mo_read(given, "base"))) {
    option_place(opts, option_path("base"), getp(found, "url"));
  }
  voxgig_value* defaults = getp(found, "variables");
  voxgig_value* merged = mo_overlay(v_is_map(defaults) ? voxgig_clone(defaults) : v_map(),
    mo_read(given, "server.variable"));
  option_place(opts, option_path("server.variable"), merged);
  voxgig_release(merged);
  *variables = mo_read(opts, "server.variable");
  return true;
}

/* An active feature is one this SDK generates. The options are pure data, so
 * no extend instance can carry another. */
static bool mo_require_known_features(voxgig_value* opts, voxgig_value* config,
    voxgig_value* cleancfg, const char* sdkname, PNError** err) {
  voxgig_value* fval = mo_read(opts, "feature");
  if (!v_is_map(fval)) return true;
  voxgig_value* gval = getp(config, "feature");
  voxgig_map* gm = v_is_map(gval) ? voxgig_as_map(gval) : NULL;
  voxgig_map* fm = voxgig_as_map(fval);

  const char* unknown = NULL;
  for (size_t i = 0; i < fm->len; i++) {
    const char* fname = fm->entries[i].key;
    if (!mo_true(getp(fm->entries[i].value, "active"))) continue;
    if (NULL != gm && NULL != voxgig_map_get(gm, fname)) continue;
    if (NULL == unknown || 0 > strcmp(fname, unknown)) unknown = fname;
  }
  if (NULL == unknown) return true;

  size_t gn = NULL == gm ? 0 : gm->len;
  const char** names = (const char**)malloc(sizeof(char*) * (gn + 1));
  size_t nl = 5;
  for (size_t i = 0; i < gn; i++) {
    names[i] = gm->entries[i].key;
    nl += strlen(names[i]) + 2;
  }
  qsort(names, gn, sizeof(char*), mo_cmp_cstr);
  char* generated = (char*)malloc(nl);
  strcpy(generated, 0 == gn ? "none" : "");
  for (size_t i = 0; i < gn; i++) {
    if (0 < i) strcat(generated, ", ");
    strcat(generated, names[i]);
  }
  mo_refuse_fmt(cleancfg, "feature_unknown", err,
    "%s: no feature is named '%s': the SDK generates %s%s", sdkname, unknown, generated, "");
  free(generated);
  free(names);
  return false;
}

static const char* mo_text(voxgig_value* val, const char* key) {
  const char* text = get_str(val, key);
  return NULL == text ? "" : text;
}

bool make_options_secrets_active(voxgig_value* options) {
  Context bare;
  memset(&bare, 0, sizeof(bare));
  bare.options = options;
  return secrets_active(&bare);
}

// Whether the constructor turns a feature on, asked before there is a table.
static bool mo_feature_active(voxgig_value* options, const char* name) {
  Context bare;
  memset(&bare, 0, sizeof(bare));
  bare.options = options;
  voxgig_value* active = feature_option(&bare, name, "active");
  bool on = mo_true(active);
  voxgig_release(active);
  return on;
}

/* The digests the signer carries: the vendored crypto has SHA-256 alone. */
static const char* const SIGN_DIGESTS[] = { "sha256", NULL };

const char* make_options_uncarried_digest(voxgig_value* scheme) {
  const char* digests[2] = {
    get_str(getp(scheme, "hmac"), "digest"),
    get_str(getpath2(scheme, "hmac", "body"), "digest"),
  };
  for (int d = 0; d < 2; d++) {
    if (NULL == digests[d]) continue;
    bool carried = false;
    for (int i = 0; NULL != SIGN_DIGESTS[i]; i++) {
      if (0 == strcmp(SIGN_DIGESTS[i], digests[d])) carried = true;
    }
    if (!carried) return digests[d];
  }
  return NULL;
}

char* make_options_digest_refusal(const char* sdkname, const char* scheme, const char* digest) {
  const char* fmt = "%s: the auth scheme '%s' signs with %s, which this SDK's language does not"
    " carry yet: choose another scheme with %s";
  const char* path = option_path("auth.scheme");
  int mlen = snprintf(NULL, 0, fmt, sdkname, scheme, digest, path);
  char* msg = (char*)malloc((size_t)mlen + 1);
  snprintf(msg, (size_t)mlen + 1, fmt, sdkname, scheme, digest, path);
  return msg;
}

// A growing string: empty until something is added.
typedef struct MoBuf {
  char* s;
  size_t len;
  size_t cap;
} MoBuf;

static void mo_add(MoBuf* b, const char* s) {
  if (NULL == b->s) {
    b->cap = 64;
    b->s = (char*)malloc(b->cap);
    b->s[0] = '\0';
    b->len = 0;
  }
  mo_append(&b->s, &b->len, &b->cap, s, strlen(s));
}

static const char* mo_str(MoBuf* b) {
  return NULL == b->s ? "" : b->s;
}

static size_t mo_len(voxgig_value* list) {
  return v_is_list(list) ? voxgig_as_list(list)->len : 0;
}

static voxgig_value* mo_item(voxgig_value* list, size_t i) {
  return voxgig_as_list(list)->items[i];
}

// A new map holding the same values; the map is untouched.
static voxgig_value* mo_shallow(voxgig_value* map) {
  voxgig_value* out = v_map();
  voxgig_map* m = v_is_map(map) ? voxgig_as_map(map) : NULL;
  for (size_t i = 0; NULL != m && i < m->len; i++) setp(out, m->entries[i].key, m->entries[i].value);
  return out;
}

// Whether the option a record names has a value, the caller's else the model's.
static bool mo_valued(voxgig_value* opts, voxgig_value* cfgopts, voxgig_value* id) {
  if (!voxgig_is_string(id)) return false;
  const char* at = option_path(voxgig_as_string(id));
  voxgig_value* val = mo_at(opts, at);
  if (NULL == val || voxgig_is_null(val)) val = mo_at(cfgopts, at);
  return mo_filled(val);
}

// A scheme has what it sends with: every slot's credential, or for a kind
// that buys its token, the token or what buys one.
static bool mo_scheme_met(voxgig_value* scheme, voxgig_value* opts, voxgig_value* cfgopts) {
  voxgig_value* slot = getp(scheme, "slot");
  const char* kind = mo_text(scheme, "kind");
#define MO_MET(key) mo_valued(opts, cfgopts, getp(slot, key))
  if (0 == strcmp("client", kind)) return MO_MET("token") || (MO_MET("id") && MO_MET("secret"));
  if (0 == strcmp("refresh", kind)) return MO_MET("token") || MO_MET("refresh");
#undef MO_MET
  voxgig_map* m = v_is_map(slot) ? voxgig_as_map(slot) : NULL;
  for (size_t i = 0; NULL != m && i < m->len; i++) {
    if (!mo_valued(opts, cfgopts, m->entries[i].value)) return false;
  }
  return true;
}

// A set's name as its schemes' names joined by + in sorted order. Malloc'd.
static char* mo_setkey(const char* name) {
  char* copy = strdup(name);
  size_t n = 1;
  for (const char* c = name; '\0' != *c; c++) n += '+' == *c;
  char** parts = (char**)malloc(n * sizeof(char*));
  size_t k = 0;
  parts[k++] = copy;
  for (char* c = copy; '\0' != *c; c++) {
    if ('+' == *c) {
      *c = '\0';
      parts[k++] = c + 1;
    }
  }
  qsort(parts, k, sizeof(char*), mo_cmp_cstr);
  char* out = (char*)malloc(strlen(name) + 1);
  out[0] = '\0';
  for (size_t i = 0; i < k; i++) {
    if (0 < i) strcat(out, "+");
    strcat(out, parts[i]);
  }
  free(parts);
  free(copy);
  return out;
}

// Whether a set holds a scheme of one of the names.
static bool mo_holds(voxgig_value* set, const char** names, size_t count) {
  voxgig_value* schemes = getp(set, "scheme");
  for (size_t j = 0; j < mo_len(schemes); j++) {
    const char* sn = mo_text(mo_item(schemes, j), "name");
    for (size_t k = 0; k < count; k++) {
      if (0 == strcmp(sn, names[k])) return true;
    }
  }
  return false;
}

// The names of the sets holding a scheme of one of the names, comma
// separated, each quoted where asked; answers how many there are.
static size_t mo_holding(MoBuf* out, voxgig_value* sets, const char** names, size_t count,
    bool quote) {
  size_t held = 0;
  for (size_t i = 0; i < mo_len(sets); i++) {
    voxgig_value* set = mo_item(sets, i);
    if (!mo_holds(set, names, count)) continue;
    if (0 < held++) mo_add(out, ", ");
    if (quote) mo_add(out, "'");
    mo_add(out, mo_text(set, "name"));
    if (quote) mo_add(out, "'");
  }
  return held;
}

/* A set by its name, its schemes' names joined by + in any order, else the
 * set a declared scheme, or a kind only one scheme has, is sent alone in.
 * NULL, with *err set, where none is. */
static voxgig_value* mo_named_set(voxgig_value* sets, const char* name, voxgig_value* cleancfg,
    const char* sdkname, PNError** err) {
  char* want = mo_setkey(name);
  for (size_t i = 0; i < mo_len(sets); i++) {
    char* key = mo_setkey(mo_text(mo_item(sets, i), "name"));
    bool same = 0 == strcmp(want, key);
    free(key);
    if (same) {
      free(want);
      return mo_item(sets, i);
    }
  }
  free(want);

  size_t total = 0;
  for (size_t i = 0; i < mo_len(sets); i++) total += mo_len(getp(mo_item(sets, i), "scheme"));
  const char** kinded = (const char**)calloc(total + 1, sizeof(char*));
  size_t kinds = 0;
  bool declared = false;
  for (size_t i = 0; i < mo_len(sets); i++) {
    voxgig_value* schemes = getp(mo_item(sets, i), "scheme");
    for (size_t j = 0; j < mo_len(schemes); j++) {
      voxgig_value* s = mo_item(schemes, j);
      const char* sn = mo_text(s, "name");
      if (0 == strcmp(name, sn)) declared = true;
      if (0 != strcmp(name, mo_text(s, "kind"))) continue;
      bool seen = false;
      for (size_t k = 0; k < kinds && !seen; k++) seen = 0 == strcmp(kinded[k], sn);
      if (!seen) kinded[kinds++] = sn;
    }
  }
  const char* scheme = declared ? name : 1 == kinds ? kinded[0] : NULL;
  MoBuf names = {0};

  if (NULL != scheme) {
    for (size_t i = 0; i < mo_len(sets); i++) {
      voxgig_value* held = getp(mo_item(sets, i), "scheme");
      if (1 == mo_len(held) && 0 == strcmp(scheme, mo_text(mo_item(held, 0), "name"))) {
        free(kinded);
        return mo_item(sets, i);
      }
    }
    size_t sending = mo_holding(&names, sets, &scheme, 1, true);
    mo_refuse_fmt(cleancfg, "scheme_unknown", err, "%s: no set sends the auth scheme '%s' alone: name %s%s",
      sdkname, scheme, 1 == sending ? "the set " : "one of the sets ", mo_str(&names));
  } else if (1 < kinds) {
    mo_holding(&names, sets, kinded, kinds, false);
    char count[24];
    snprintf(count, sizeof(count), "%zu", kinds);
    mo_refuse_fmt(cleancfg, "scheme_ambiguous", err,
      "%s: the API declares %s '%s' schemes: name one of %s", sdkname, count, name, mo_str(&names));
  } else {
    for (size_t i = 0; i < mo_len(sets); i++) {
      const char* sn = mo_text(mo_item(sets, i), "name");
      if ('\0' == sn[0]) continue;
      if (0 < names.len) mo_add(&names, ", ");
      mo_add(&names, sn);
    }
    mo_refuse_fmt(cleancfg, "scheme_unknown", err,
      "%s: no auth scheme is named '%s': the API declares %s%s", sdkname, name,
      0 == names.len ? "none" : mo_str(&names), "");
  }
  free(names.s);
  free(kinded);
  return NULL;
}

/* The set the caller names, else the server in use's, else the first whose
 * every credential has a value, else the first. *by says which: "name",
 * "met" or "first". No set where auth is off or the API declares none. */
static bool mo_auth_set(voxgig_value* config, voxgig_value* given, voxgig_value* opts,
    voxgig_value* cfgopts, voxgig_value* cleancfg, const char* sdkname, voxgig_value** set,
    const char** by, PNError** err) {
  *set = NULL;
  *by = NULL;
  voxgig_value* sets = getp(config, "sets");
  voxgig_value* active = mo_read(given, "auth.active");
  if ((voxgig_is_bool(active) && !voxgig_as_bool(active)) || 0 == mo_len(sets)) return true;

  voxgig_value* servers = getp(config, "servers");
  voxgig_list* vl = v_is_list(servers) ? voxgig_as_list(servers) : NULL;
  voxgig_value* server = NULL;
  voxgig_value* named = mo_read(given, "server.name");
  if (voxgig_is_string(named)) {
    for (size_t i = 0; NULL != vl && i < vl->len && NULL == server; i++) {
      if (0 == strcmp(voxgig_as_string(named), mo_text(vl->items[i], "name"))) server = vl->items[i];
    }
  } else if (!mo_filled(mo_read(given, "base")) && NULL != vl && 0 < vl->len) {
    server = vl->items[0];
  }
  voxgig_value* asked = mo_read(given, "auth.scheme");
  const char* name = mo_filled(asked) ? voxgig_as_string(asked) : "";
  if ('\0' == name[0] && NULL != server) {
    name = mo_text(server, voxgig_is_string(getp(server, "set")) ? "set" : "scheme");
  }
  if ('\0' != name[0]) {
    *set = mo_named_set(sets, name, cleancfg, sdkname, err);
    *by = "name";
    return NULL != *set;
  }

  for (size_t i = 0; i < mo_len(sets); i++) {
    voxgig_value* schemes = getp(mo_item(sets, i), "scheme");
    bool met = true;
    for (size_t j = 0; j < mo_len(schemes) && met; j++) {
      met = mo_scheme_met(mo_item(schemes, j), opts, cfgopts);
    }
    if (met) {
      *set = mo_item(sets, i);
      *by = "met";
      return true;
    }
  }
  *set = mo_item(sets, 0);
  *by = "first";
  return true;
}

/* The chosen set's exchange in the feature's options, where the model's hold
 * the primary's. A key bound to an option of its own goes to that option, in
 * a copy of *cfgopts. Answers the config to read on: the one given where the
 * set has no exchange. */
static voxgig_value* mo_set_exchange(voxgig_value* config, voxgig_value** cfgopts,
    voxgig_value* set) {
  voxgig_value* exchange = NULL;
  voxgig_value* scheme = NULL;
  voxgig_value* schemes = getp(set, "scheme");
  for (size_t i = 0; i < mo_len(schemes) && NULL == exchange; i++) {
    voxgig_value* x = getp(mo_item(schemes, i), "exchange");
    if (v_is_map(x)) {
      exchange = x;
      scheme = mo_item(schemes, i);
    }
  }
  voxgig_value* fopts = getpath3(config, "feature", "secrets", "options");
  if (NULL == exchange || !v_is_map(fopts)) return config;
  char* block = feature_path("secrets", "exchange");
  size_t blen = strlen(block);
  voxgig_value* own = v_map();
  bool copied = false;
  voxgig_map* xm = voxgig_as_map(exchange);
  for (size_t i = 0; i < xm->len; i++) {
    const char* key = xm->entries[i].key;
    const char* bound = 0 == strcmp("scope", key) ? get_str(getp(scheme, "slot"), "scope") : NULL;
    size_t klen = strlen("exchange.") + strlen(key) + 1;
    char* sub = (char*)malloc(klen);
    snprintf(sub, klen, "exchange.%s", key);
    char* at = NULL != bound ? strdup(option_path(bound)) : feature_path("secrets", sub);
    free(sub);
    if (0 == strncmp(at, block, blen) && '.' == at[blen] && 0 == strcmp(at + blen + 1, key)) {
      setp(own, key, voxgig_clone(xm->entries[i].value));
    } else {
      if (!copied) {
        *cfgopts = voxgig_clone(*cfgopts);
        copied = true;
      }
      option_place(*cfgopts, at, voxgig_clone(xm->entries[i].value));
    }
    free(at);
  }
  free(block);
  voxgig_value* beneath = getp(fopts, "exchange");
  voxgig_value* options = mo_shallow(fopts);
  setp(options, "exchange", mo_overlay(v_is_map(beneath) ? voxgig_clone(beneath) : v_map(), own));
  voxgig_value* secrets = mo_shallow(getpath2(config, "feature", "secrets"));
  setp(secrets, "options", options);
  voxgig_value* feature = mo_shallow(getp(config, "feature"));
  setp(feature, "secrets", secrets);
  voxgig_value* out = mo_shallow(config);
  setp(out, "feature", feature);
  return out;
}

/* Where the project requires its credential, a client is refused without the
 * chosen set's, unless auth is off, the client is in test mode, or the
 * secrets or station feature supplies it later. With none chosen, every set
 * is named. */
static bool mo_require_credential(voxgig_value* opts, voxgig_value* config, voxgig_value* set,
    const char* by, voxgig_value* cleancfg, const char* sdkname, bool exempt, PNError** err) {
  if (exempt) return true;
  voxgig_value* ids = NULL == set ? getp(config, "credential") : getp(set, "credential");
  MoBuf missing = {0};
  size_t count = 0;
  for (size_t i = 0; i < mo_len(ids); i++) {
    voxgig_value* id = mo_item(ids, i);
    if (!voxgig_is_string(id)) continue;
    const char* path = NULL == set ? voxgig_as_string(id) : option_path(voxgig_as_string(id));
    if (mo_filled(mo_at(opts, path))) continue;
    if (0 < count++) mo_add(&missing, " and ");
    mo_add(&missing, path);
  }
  if (0 == count) return true;

  voxgig_value* sets = getp(config, "sets");
  size_t required = 0;
  for (size_t i = 0; i < mo_len(sets); i++) required += 0 < mo_len(getp(mo_item(sets, i), "credential"));
  MoBuf words = {0};
  if (NULL != by && 0 == strcmp("first", by) && 1 < required) {
    mo_add(&words, "set ");
    size_t named = 0;
    for (size_t i = 0; i < mo_len(sets); i++) {
      voxgig_value* cids = getp(mo_item(sets, i), "credential");
      if (0 == mo_len(cids)) continue;
      if (0 < named++) mo_add(&words, ", or ");
      for (size_t j = 0; j < mo_len(cids); j++) {
        voxgig_value* id = mo_item(cids, j);
        if (0 < j) mo_add(&words, " and ");
        mo_add(&words, "`");
        mo_add(&words, voxgig_is_string(id) ? option_path(voxgig_as_string(id)) : "");
        mo_add(&words, "`");
      }
    }
  } else {
    mo_add(&words, "set the ");
    mo_add(&words, mo_str(&missing));
    mo_add(&words, 1 < count ? " options" : " option");
  }
  mo_refuse_fmt(cleancfg, "auth_required", err,
    "%s: the API requires a credential: %s, or, for a client that calls only endpoints needing"
    " no credential, set %s to false%s", sdkname, mo_str(&words), option_path("auth.active"), "");
  free(words.s);
  free(missing.s);
  return false;
}

/* A templated base URL takes each {name} from the server option. An empty
 * value cannot make a working URL, so construction is refused, except in
 * test mode, where it becomes test-<name>. */
static bool mo_resolve_base(voxgig_value* opts, voxgig_value* variables, voxgig_value* cleancfg,
    const char* sdkname, bool testmode, PNError** err) {
  voxgig_value* basev = mo_read(opts, "base");
  const char* base = voxgig_is_string(basev) ? voxgig_as_string(basev) : NULL;
  if (NULL == base || NULL == strchr(base, '{')) return true;

  size_t blen = strlen(base);
  size_t len = 0;
  size_t cap = blen + 1;
  char* out = (char*)malloc(cap);
  out[0] = '\0';
  size_t i = 0;
  while (i < blen) {
    size_t j = i + 1;
    if ('{' == base[i]) {
      while (j < blen && mo_namechar(base[j])) j++;
    }
    // A placeholder only when it closes and the name is [A-Za-z0-9_]+.
    if ('{' != base[i] || j == i + 1 || j >= blen || '}' != base[j]) {
      mo_append(&out, &len, &cap, base + i, 1);
      i++;
      continue;
    }
    size_t nlen = j - i - 1;
    char* name = (char*)malloc(nlen + 1);
    memcpy(name, base + i + 1, nlen);
    name[nlen] = '\0';
    const char* val = get_str(variables, name);
    if (NULL != val && '\0' != val[0]) {
      mo_append(&out, &len, &cap, val, strlen(val));
    } else if (testmode) {
      mo_append(&out, &len, &cap, "test-", 5);
      mo_append(&out, &len, &cap, name, nlen);
    } else {
      size_t vlen = nlen + 16;
      char* value = (char*)malloc(vlen);
      snprintf(value, vlen, "{ %s: '...' }", name);
      char* pass = mo_passed(option_path("server.variable"), value);
      mo_refuse_fmt(cleancfg, "server_var_required", err,
        "%s: the server variable '%s' is required: the API base URL is '%s' \u2014 pass %s"
        " in the SDK options", sdkname, name, base, pass);
      free(pass);
      free(value);
      free(name);
      free(out);
      return false;
    }
    free(name);
    i = j + 1;
  }
  option_place(opts, option_path("base"), v_str(out));
  free(out);
  return true;
}


/* [`$NOF`, {min: 1}, ..., `$NIL`]: an absent value passes it and stays absent. */
static bool mo_optional_entry(voxgig_value* spec) {
  if (!voxgig_is_list(spec)) return false;
  voxgig_value* first = voxgig_getelem(spec, v_int(0), NULL);
  voxgig_value* last = voxgig_getelem(spec, v_int(-1), NULL);
  voxgig_value* count = voxgig_getelem(spec, v_int(1), NULL);
  if (!voxgig_is_string(first) || 0 != strcmp("`$NOF`", voxgig_as_string(first)) ||
      !voxgig_is_string(last) || 0 != strcmp("`$NIL`", voxgig_as_string(last)) ||
      !voxgig_is_map(count)) {
    return false;
  }
  voxgig_strvec names = voxgig_keysof(count);
  size_t len = names.len;
  voxgig_strvec_free(&names);
  voxgig_value* least = getp(count, "min");
  return 1 == len && voxgig_is_number(least) && 1.0 == voxgig_as_double(least);
}

/* An absent value gives no keys. A map spec left with no named key validates
 * as open, unless its `$CHILD` names every given key anyway. */
static void mo_unused_optional(voxgig_value* spec, voxgig_value* given, voxgig_strvec* drop) {
  if (v_is_noval(given) || v_is_null(given)) given = v_map();
  if (!voxgig_is_map(spec) || !voxgig_is_map(given)) return;
  voxgig_strvec names = voxgig_keysof(given);
  voxgig_strvec keys = voxgig_keysof(spec);
  bool named = false;
  for (size_t i = 0; i < keys.len; i++) {
    if (NULL != strchr(keys.data[i], '$')) continue;
    bool absent = true;
    for (size_t j = 0; absent && j < names.len; j++) {
      absent = 0 != strcmp(keys.data[i], names.data[j]);
    }
    if (absent && mo_optional_entry(getp(spec, keys.data[i]))) {
      voxgig_strvec_push(drop, keys.data[i]);
    } else {
      named = true;
    }
  }
  voxgig_strvec_free(&names);
  voxgig_strvec_free(&keys);
  if (!named && !voxgig_haskey(spec, v_str("`$CHILD`"))) voxgig_strvec_clear(drop);
}

/* The spec less the optional entries the options leave out, one per set:
 * validating their alternatives is the bulk of a client's construction. Per
 * thread, so no lock: each thread validates against copies only it reads. */
typedef struct mo_given {
  char* key;
  voxgig_value* spec;
} mo_given;

static _Thread_local mo_given* mo_given_memo = NULL;
static _Thread_local size_t mo_given_len = 0;

static voxgig_value* mo_given_optspec(voxgig_value* optspec, voxgig_value* opts) {
  voxgig_strvec top;
  voxgig_strvec named;
  voxgig_strvec_init(&top);
  voxgig_strvec_init(&named);
  mo_unused_optional(optspec, opts, &top);
  mo_unused_optional(getp(optspec, "feature"), getp(opts, "feature"), &named);
  if (0 == top.len && 0 == named.len) {
    voxgig_strvec_free(&top);
    voxgig_strvec_free(&named);
    return optspec;
  }

  size_t len = 0;
  size_t cap = 64;
  char* key = (char*)malloc(cap);
  key[0] = '\0';
  for (size_t i = 0; i < top.len; i++) {
    mo_append(&key, &len, &cap, top.data[i], strlen(top.data[i]));
    mo_append(&key, &len, &cap, "\x1f", 1);
  }
  mo_append(&key, &len, &cap, "\x1e", 1);
  for (size_t i = 0; i < named.len; i++) {
    mo_append(&key, &len, &cap, named.data[i], strlen(named.data[i]));
    mo_append(&key, &len, &cap, "\x1f", 1);
  }
  for (size_t i = 0; i < mo_given_len; i++) {
    if (0 == strcmp(key, mo_given_memo[i].key)) {
      free(key);
      voxgig_strvec_free(&top);
      voxgig_strvec_free(&named);
      return mo_given_memo[i].spec;
    }
  }

  voxgig_value* spec = voxgig_clone(optspec);
  for (size_t i = 0; i < top.len; i++) voxgig_delprop(spec, v_str(top.data[i]));
  voxgig_value* feature = getp(spec, "feature");
  for (size_t i = 0; i < named.len; i++) voxgig_delprop(feature, v_str(named.data[i]));
  voxgig_strvec_free(&top);
  voxgig_strvec_free(&named);
  mo_given* grown = (mo_given*)realloc(mo_given_memo, (mo_given_len + 1) * sizeof(mo_given));
  if (NULL == grown) {
    free(key);
    return spec;
  }
  mo_given_memo = grown;
  mo_given_memo[mo_given_len].key = key;
  mo_given_memo[mo_given_len].spec = spec;
  mo_given_len++;
  return spec;
}


// Names an explicit list order leaves out follow it test-first, then sorted,
// so the outcome is deterministic and `test` is the base transport of a map.
// A feature this SDK generates is placed too where its switch sits outside
// the map.
static void mo_feature_order(voxgig_value* opts, voxgig_value* config, voxgig_value* order) {
  voxgig_value* fmap = mo_read(opts, "feature");
  voxgig_map* fm = v_is_map(fmap) ? voxgig_as_map(fmap) : NULL;
  voxgig_value* gval = getp(config, "feature");
  voxgig_map* gm = v_is_map(gval) ? voxgig_as_map(gval) : NULL;
  size_t fn = NULL == fm ? 0 : fm->len;
  size_t gn = NULL == gm ? 0 : gm->len;
  voxgig_list* given = voxgig_as_list(order);
  size_t ordered = given->len;

  const char** names = (const char**)malloc(sizeof(char*) * (fn + gn + 1));
  size_t n = 0;
  for (size_t i = 0; i < fn + gn; i++) {
    const char* name = i < fn ? fm->entries[i].key : gm->entries[i - fn].key;
    if (fn <= i) {
      if (NULL != fm && NULL != voxgig_map_get(fm, name)) continue;
      size_t idlen = strlen(name) + 16;
      char* id = (char*)malloc(idlen);
      snprintf(id, idlen, "feature.%s.active", name);
      bool on = mo_true(mo_read(opts, id));
      free(id);
      if (!on) continue;
    }
    bool listed = false;
    for (size_t g = 0; g < ordered && !listed; g++) {
      listed = 0 == strcmp(voxgig_as_string(given->items[g]), name);
    }
    if (!listed) names[n++] = name;
  }
  qsort(names, n, sizeof(char*), mo_cmp_cstr);

  // Station sits immediately outside the base transport, inside every other
  // transport wrap, so it follows test, or leads where no test entry exists.
  const char* const FIRST[] = { "test", "station", NULL };
  for (size_t f = 0; NULL != FIRST[f]; f++) {
    for (size_t i = 0; i < n; i++) {
      if (0 == strcmp(FIRST[f], names[i])) voxgig_list_push(given, v_str(names[i]));
    }
  }
  for (size_t i = 0; i < n; i++) {
    if (0 != strcmp("test", names[i]) && 0 != strcmp("station", names[i])) {
      voxgig_list_push(given, v_str(names[i]));
    }
  }
  free(names);
}

voxgig_value* make_options_util(Context* ctx, PNError** err) {
  voxgig_value* options = voxgig_is_map(ctx->options) ? ctx->options : voxgig_new_map();
  voxgig_value* given = options;

  voxgig_value* opts = voxgig_clone(options);

  voxgig_value* config = ctx->config;
  voxgig_value* cfgopts = to_map(getp(config, "options"));
  if (!voxgig_is_map(cfgopts)) cfgopts = voxgig_new_map();
  const char* sdkname = get_str(getp(config, "main"), "name");
  if (NULL == sdkname || '\0' == sdkname[0]) sdkname = "SDK";

  /* Registered BEFORE validation, so refusing a mistyped credential is clean
   * too. Its block is shared by pointer: what is registered here is what the
   * context's `cleancfg` carries out below. */
  voxgig_value* cleanopts = clean_defaults();
  voxgig_value* layers[2] = { cfgopts, opts };
  for (int b = 0; b < 2; b++) {
    for (size_t i = 0; NULL != CLEAN[i]; i++) {
      const char* key = CLEAN[i] + strlen("clean.");
      voxgig_value* val = mo_read(layers[b], CLEAN[i]);
      if (NULL != val && 0 == strcmp(option_kind(val), option_kind(getp(cleanopts, key)))) {
        voxgig_value* copy = voxgig_clone(val);
        setp(cleanopts, key, copy);
        voxgig_release(copy);
      }
    }
  }
  voxgig_value* cleancfg = clean_make_config(cleanopts);
  voxgig_release(cleanopts);
  voxgig_value* settings = mo_settings(opts);
  clean_add_sensitive_cfg(cleancfg, settings);
  voxgig_release(settings);
  for (int b = 0; b < 2; b++) {
    voxgig_value* rawvals = clean_values(mo_read(layers[b], "clean.values"));
    voxgig_list* rl = voxgig_as_list(rawvals);
    for (size_t i = 0; i < rl->len; i++) clean_add_cfg(cleancfg, voxgig_as_string(rl->items[i]));
    voxgig_release(rawvals);
  }

  // Feature add-order. The feature option may be an ordered list of
  // { name, active, ...opts } entries (the list position IS the order in which
  // features are added), or a { name: {opts} } map. A list is normalized to
  // a map (so merge/validate are unchanged) and its order remembered.
  const char* fpath = option_path("feature");
  voxgig_value* feature_order = v_list();
  voxgig_value* raw_feature = mo_at(opts, fpath);
  if (v_is_list(raw_feature)) {
    voxgig_value* fmap = v_map();
    voxgig_list* fl = voxgig_as_list(raw_feature);
    for (size_t i = 0; i < fl->len; i++) {
      voxgig_value* entry = fl->items[i];
      const char* nm = v_is_map(entry) ? get_str(entry, "name") : NULL;
      if (NULL != nm) {
        voxgig_value* fopts = v_clone(entry);
        voxgig_delprop(fopts, v_str("name"));
        setp(fmap, nm, fopts);
        voxgig_list_push(voxgig_as_list(feature_order), v_str(nm));
      }
    }
    option_place(opts, fpath, fmap);
  }
  mo_add_secrets(cleancfg, opts);

  // Refused before validation: an option in a former form, at a former path,
  // or retired, naming what to set now.
  OptionRefusal refused;
  if (refused_option(opts, &refused)) {
    mo_refuse_fmt(cleancfg, refused.code, err, "%s: the %s option %s%s",
      sdkname, refused.at, refused.text, "");
    free(refused.text);
    return NULL;
  }

  // Either switch puts the client in test mode; the mock transport is on
  // unless the caller switched the feature off itself.
  char* testswitch = feature_path("test", "active");
  if (mo_true(mo_read(opts, "test.active")) && v_is_map(getpath2(config, "feature", "test")) &&
      !option_lookup(opts, testswitch, NULL)) {
    option_place(opts, testswitch, voxgig_new_bool(true));
  }

  // The chosen set's auth options and exchange sit beneath the caller's, as
  // the primary's do. A set of several schemes places each where the API
  // declares it.
  voxgig_value* set = NULL;
  const char* by = NULL;
  if (!mo_auth_set(config, given, opts, cfgopts, cleancfg, sdkname, &set, &by, err)) {
    free(testswitch);
    return NULL;
  }
  if (NULL != set) {
    voxgig_value* held = getp(set, "scheme");
    voxgig_value* lone = 1 == mo_len(held) ? mo_item(held, 0) : NULL;
    for (size_t i = 0; NULL == lone && NULL != SCHEME_AUTH[i]; i++) {
      voxgig_value* asked = mo_read(given, SCHEME_AUTH[i]);
      if (NULL == asked || voxgig_is_null(asked) ||
          (voxgig_is_string(asked) && '\0' == voxgig_as_string(asked)[0])) {
        continue;
      }
      mo_refuse_fmt(cleancfg, "set_placement", err,
        "%s: the auth set '%s' places each of its schemes where the API declares it, so it takes"
        " no %s option%s", sdkname, mo_text(set, "name"), option_path(SCHEME_AUTH[i]), "");
      free(testswitch);
      return NULL;
    }
    char* namepath = feature_path("secrets", "name");
    bool renamed = NULL == lone && v_is_map(getpath2(config, "feature", "secrets")) &&
      mo_filled(mo_at(opts, namepath));
    if (renamed) {
      mo_refuse_fmt(cleancfg, "secrets_name", err,
        "%s: the auth set '%s' asks the secrets feature for each of its credentials by its"
        " option's id, so it takes no %s option%s", sdkname, mo_text(set, "name"), namepath, "");
      free(namepath);
      free(testswitch);
      return NULL;
    }
    free(namepath);
    if (NULL == lone) {
      cfgopts = mo_scheme_auth(cfgopts, v_map());
    } else if (v_is_map(getp(lone, "auth"))) {
      cfgopts = mo_scheme_auth(cfgopts, getp(lone, "auth"));
    }
    config = mo_set_exchange(config, &cfgopts, set);
  }

  mo_feature_defaults(opts, cfgopts, getp(config, "feature"));

  // C's utility is a struct of functions with no member a value can
  // replace, so each entry is kept in `custom`, as before.
  voxgig_value* custom_utils = mo_read(opts, "utility");
  if (voxgig_is_map(custom_utils) && ctx->utility) {
    voxgig_value* custom = ctx->utility->custom;
    voxgig_map* cm = voxgig_as_map(custom_utils);
    for (size_t i = 0; i < cm->len; i++) {
      setp(custom, cm->entries[i].key, voxgig_retain(cm->entries[i].value));
    }
  }

  /* THE OPTION SPEC IS GENERATED, NOT WRITTEN HERE.
   *
   * Built from the model: the option records for the standard options, plus
   * one entry per feature this target carries, from that feature's own
   * `config.options` / `config.optspec`. Editing this file to add an option
   * would put it back where it was - one of twenty hand-maintained copies of
   * a schema nothing cross-checked - so add it to the model instead and every
   * ported target validates it.
   *
   * Parsed once and shared: make_options validates AGAINST the spec and
   * writes into the options, never into the spec. */
  voxgig_value* optspec = shared_optspec();

  // Validation strips a function, so a fetch the caller gives is put back after.
  voxgig_value* sys_fetch = voxgig_retain(mo_read(opts, "system.fetch"));

  /* CLONE the config side: `config` is a process-wide singleton
   * (shared_config), so without this one client's options (headers, server,
   * ...) are written into the shared config and inherited by every client
   * built afterwards. */
  voxgig_value* beneath = voxgig_clone(cfgopts);
  // A header of the caller's replaces the default of its name in any case.
  voxgig_value* own = mo_read(opts, "headers");
  for (size_t i = 0; voxgig_is_map(own) && i < voxgig_as_map(own)->len; i++) {
    voxgig_map_entry* given = &voxgig_as_map(own)->entries[i];
    if (!v_is_noval(given->value)) drop_header(mo_read(beneath, "headers"), given->key);
  }
  voxgig_value* merged = mo_overlay(beneath, opts);
  for (size_t i = 0; i < OPTION_COUNT; i++) {
    const OptionEntry* entry = &OPTION_ENTRIES[i];
    if (entry->active && NULL != entry->dflt && !option_lookup(merged, entry->path, NULL)) {
      voxgig_value* dflt = json_parse(entry->dflt);
      option_place(merged, entry->path, dflt);
      voxgig_release(dflt);
    }
  }
  mo_add_secrets(cleancfg, merged);
  voxgig_injection* vinj = voxgig_inj_new(NULL, NULL);
  vinj->mode = 0;
  voxgig_release(vinj->errs);
  vinj->errs = voxgig_new_list();
  voxgig_value* validated = voxgig_validate(merged, mo_given_optspec(optspec, merged), vinj);
  voxgig_list* verrs = voxgig_as_list(vinj->errs);
  if (0 < verrs->len) {
    size_t mlen = 1;
    for (size_t i = 0; i < verrs->len; i++) {
      const char* e = voxgig_is_string(verrs->items[i]) ? voxgig_as_string(verrs->items[i]) : "";
      mlen += strlen(e) + 3;
    }
    char* msg = (char*)malloc(mlen);
    msg[0] = '\0';
    for (size_t i = 0; i < verrs->len; i++) {
      if (0 < i) strcat(msg, " | ");
      strcat(msg, voxgig_is_string(verrs->items[i]) ? voxgig_as_string(verrs->items[i]) : "");
    }
    voxgig_value* cleaned = clean_cfg(cleancfg, v_str(msg));
    if (err) {
      *err = pn_error_new("options_invalid",
        voxgig_is_string(cleaned) ? voxgig_as_string(cleaned) : "invalid options");
    }
    free(msg);
    voxgig_inj_free(vinj);
    free(testswitch);
    return NULL;
  }
  voxgig_inj_free(vinj);
  if (voxgig_is_map(validated)) {
    opts = validated;
  }

  // C has no runtime fetch to place as a default: the transport is its own
  // where the option is unset.
  if (!v_is_noval(sys_fetch)) option_place(opts, option_path("system.fetch"), sys_fetch);
  voxgig_release(sys_fetch);

  voxgig_value* activev = mo_read(opts, "auth.active");
  bool authoff = voxgig_is_bool(activev) && !voxgig_as_bool(activev);

  bool testmode = mo_true(mo_read(opts, "test.active")) || mo_true(mo_at(opts, testswitch));
  free(testswitch);

  for (size_t i = 0; !testmode && i < OPTION_COUNT; i++) {
    const OptionEntry* entry = &OPTION_ENTRIES[i];
    voxgig_value* val = NULL;
    // A feature's option is required only where that feature is active.
    if (entry->required && (!option_lookup(opts, entry->path, &val) || voxgig_is_null(val) ||
        (voxgig_is_string(val) && '\0' == voxgig_as_string(val)[0])) &&
        (NULL == entry->feature || mo_feature_active(opts, entry->feature))) {
      mo_refuse_fmt(cleancfg, "option_required", err, "%s: the %s option is required%s%s",
        sdkname, entry->path, "", "");
      return NULL;
    }
  }

  voxgig_value* variables = NULL;
  if (!mo_named_server(given, opts, config, cleancfg, sdkname, &variables, err)) return NULL;
  if (!mo_resolve_base(opts, variables, cleancfg, sdkname, testmode, err)) return NULL;
  if (!mo_require_known_features(opts, config, cleancfg, sdkname, err)) return NULL;
  bool exempt = authoff || testmode || make_options_secrets_active(opts);
  if (!mo_require_credential(opts, config, set, by, cleancfg, sdkname, exempt, err)) return NULL;

  if (NULL != set && !authoff) {
    option_place(opts, option_path("auth.scheme"), v_str(mo_text(set, "name")));
    voxgig_value* signs = NULL;
    voxgig_value* held = getp(set, "scheme");
    for (size_t i = 0; i < mo_len(held) && NULL == signs; i++) {
      if (0 == strcmp("hmac", mo_text(mo_item(held, i), "kind"))) signs = mo_item(held, i);
    }
    if (NULL != signs && !testmode) {
      const char* name = mo_text(signs, "name");
      bool hmacon = mo_true(mo_read(opts, "feature.hmac.active"));
      if (!hmacon && 0 < mo_len(getp(set, "credential"))) {
        char* active = feature_path("hmac", "active");
        size_t wlen = strlen(active) + 32;
        char* which = (char*)malloc(wlen);
        if (v_is_map(getpath2(config, "feature", "hmac"))) {
          snprintf(which, wlen, "is not active: set %s, or", active);
        } else {
          snprintf(which, wlen, "is not in this SDK:");
        }
        mo_refuse_fmt(cleancfg, "hmac_inactive", err,
          "%s: the auth scheme '%s' signs every request, and the hmac feature that signs %s"
          " choose another scheme with %s", sdkname, name, which, option_path("auth.scheme"));
        free(which);
        free(active);
        return NULL;
      }
      // Only a signer that signs needs the digest: the vendored crypto has SHA-256 alone.
      const char* digest = hmacon ? make_options_uncarried_digest(signs) : NULL;
      if (NULL != digest) {
        char* msg = make_options_digest_refusal(sdkname, name, digest);
        if (err) *err = mo_refuse(cleancfg, "hmac_digest", msg);
        free(msg);
        return NULL;
      }
    }
  }

  mo_feature_order(opts, config, feature_order);

  // Beside the options, not in them: sdk_options hands them to callers.
  ctx->cleancfg = v_share(cleancfg);

  // Again over the merged result: the config's own defaults can carry one.
  settings = mo_settings(opts);
  clean_add_sensitive_cfg(cleancfg, settings);
  voxgig_release(settings);

  // Last, once the options are final: each is read here, once, by its path.
  ctx->optable = make_option_table(opts, (OptionDerived){
    .featureorder = feature_order,
    .testmode = voxgig_new_bool(testmode),
    .set = NULL == set || authoff ? NULL : voxgig_clone(set),
    .allowmethod = allow_set(mo_read(opts, "allow.method")),
    .allowop = allow_set(mo_read(opts, "allow.op")),
  });

  return opts;
}

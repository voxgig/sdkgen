// make_options utility (mirrors utility/MakeOptionsUtility.ts).

#include "sdk.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static const char* const CLEAN[] = {
  "clean.active", "clean.keys", "clean.values", "clean.mask", "clean.hint", "clean.min", NULL,
};

// The auth options a scheme sets, by the key after `auth.` in each option's id.
static const char* const SCHEME_AUTH[] = {
  "auth.prefix", "auth.basic", "auth.in", "auth.name", NULL,
};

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

// The clean settings a map holds, by key, each read at its option's path.
// An absent setting is left out, or merge would erase the defaults.
static voxgig_value* mo_clean_layer(voxgig_value* map) {
  voxgig_value* out = v_map();
  for (size_t i = 0; NULL != CLEAN[i]; i++) {
    voxgig_value* val = mo_read(map, CLEAN[i]);
    if (NULL != val) setp(out, CLEAN[i] + strlen("clean."), val);
  }
  return out;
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

// A value as a caller passes it at a path: cmap(1, "a", cmap(1, "b", value)).
static char* mo_passed(const char* path, const char* value) {
  char* out = strdup(value);
  const char* end = path + strlen(path);
  while (end > path) {
    const char* start = end;
    while (start > path && '.' != start[-1]) start--;
    size_t len = strlen(out) + (size_t)(end - start) + 16;
    char* next = (char*)malloc(len);
    snprintf(next, len, "cmap(1, \"%.*s\", %s)", (int)(end - start), start, out);
    free(out);
    out = next;
    end = start > path ? start - 1 : path;
  }
  return out;
}

// The model's options for a feature sit beneath the caller's, key by key: a
// key the caller sets replaces the default whole, so a list is never merged.
static void mo_feature_defaults(voxgig_value* opts, voxgig_value* cfgfeature) {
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
    if (!voxgig_is_map(dflt) || (NULL == fgiven && !mo_true(getp(dflt, "active"))) ||
        (NULL != fgiven && !voxgig_is_map(fgiven))) {
      continue;
    }
    voxgig_value* merged = v_clone(dflt);
    if (NULL != fgiven) {
      voxgig_map* gm = voxgig_as_map(fgiven);
      for (size_t g = 0; g < gm->len; g++) {
        setp(merged, gm->entries[g].key, voxgig_retain(gm->entries[g].value));
      }
    }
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
  option_place(out, option_path("auth"), v_map());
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
 * one, and its own variables' defaults. */
static bool mo_named_server(voxgig_value* given, voxgig_value* opts, voxgig_value* config,
    voxgig_value* cleancfg, const char* sdkname, voxgig_value** server, PNError** err) {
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
  *server = to_map(getp(found, "variables"));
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

/* Refused without the credential the API's scheme needs, unless auth is off,
 * the client is in test mode, or the secrets feature supplies it later. */
static bool mo_require_credential(voxgig_value* opts, voxgig_value* credential,
    voxgig_value* cleancfg, const char* sdkname, bool exempt, PNError** err) {
  if (exempt || !v_is_list(credential)) return true;

  voxgig_list* cl = voxgig_as_list(credential);
  size_t ml = 1;
  size_t count = 0;
  for (size_t i = 0; i < cl->len; i++) {
    if (!voxgig_is_string(cl->items[i])) continue;
    const char* path = voxgig_as_string(cl->items[i]);
    if (!mo_filled(mo_at(opts, path))) {
      ml += strlen(path) + 5;
      count++;
    }
  }
  if (0 == count) return true;

  char* missing = (char*)malloc(ml);
  missing[0] = '\0';
  for (size_t i = 0; i < cl->len; i++) {
    if (!voxgig_is_string(cl->items[i])) continue;
    const char* path = voxgig_as_string(cl->items[i]);
    if (!mo_filled(mo_at(opts, path))) {
      if ('\0' != missing[0]) strcat(missing, " and ");
      strcat(missing, path);
    }
  }
  char* off = mo_passed(option_path("auth"), "v_null()");
  mo_refuse_fmt(cleancfg, "auth_required", err,
    "%s: the API requires a credential: set the %s option%s, or, for a client"
    " that calls only endpoints needing no credential, pass %s",
    sdkname, missing, 1 < count ? "s" : "", off);
  free(off);
  free(missing);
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

/* The schemes' names, comma separated: those of one kind, where a kind is given. */
static char* mo_names(voxgig_list* list, const char* kind) {
  size_t nl = 5;
  for (size_t i = 0; i < list->len; i++) nl += strlen(mo_text(list->items[i], "name")) + 2;
  char* names = (char*)malloc(nl);
  names[0] = '\0';
  for (size_t i = 0; i < list->len; i++) {
    const char* name = mo_text(list->items[i], "name");
    if ('\0' == name[0] || (NULL != kind && 0 != strcmp(kind, mo_text(list->items[i], "kind")))) {
      continue;
    }
    if ('\0' != names[0]) strcat(names, ", ");
    strcat(names, name);
  }
  if ('\0' == names[0]) strcpy(names, "none");
  return names;
}

static const char* mo_place(voxgig_value* in) {
  return voxgig_is_string(in) && '\0' != voxgig_as_string(in)[0] ? voxgig_as_string(in) : "header";
}

/* The caller's scheme, else the named server's, else the default server's
 * where the caller gave no base, else the primary. */
static bool mo_auth_scheme(voxgig_value* config, voxgig_value* given, bool suppressed,
    voxgig_value* cleancfg, const char* sdkname, voxgig_value** scheme, PNError** err) {
  *scheme = NULL;
  voxgig_value* schemes = getp(config, "schemes");
  if (suppressed || !v_is_list(schemes) || 0 == voxgig_as_list(schemes)->len) return true;
  voxgig_list* sl = voxgig_as_list(schemes);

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
  if ('\0' == name[0] && NULL != server) name = mo_text(server, "scheme");
  if ('\0' == name[0]) {
    *scheme = sl->items[0];
    return true;
  }

  // A declared name, else a kind exactly one scheme has.
  voxgig_value* found = NULL;
  voxgig_value* kinded = NULL;
  size_t kinds = 0;
  for (size_t i = 0; i < sl->len; i++) {
    if (NULL == found && 0 == strcmp(name, mo_text(sl->items[i], "name"))) found = sl->items[i];
    if (0 == strcmp(name, mo_text(sl->items[i], "kind"))) {
      kinds++;
      if (NULL == kinded) kinded = sl->items[i];
    }
  }
  if (NULL == found && 1 == kinds) found = kinded;
  if (NULL == found) {
    char* names = mo_names(sl, 1 < kinds ? name : NULL);
    char count[24];
    snprintf(count, sizeof(count), "%zu", kinds);
    if (1 < kinds) {
      mo_refuse_fmt(cleancfg, "scheme_ambiguous", err,
        "%s: the API declares %s '%s' schemes: name one of %s", sdkname, count, name, names);
    } else {
      mo_refuse_fmt(cleancfg, "scheme_unknown", err,
        "%s: no auth scheme is named '%s': the API declares %s%s", sdkname, name, names, "");
    }
    free(names);
    return false;
  }

  // prepare_auth places a credential where the primary scheme does, and nowhere else.
  const char* own = mo_place(getpath2(found, "auth", "in"));
  const char* primary = mo_place(mo_read(getp(config, "options"), "auth.in"));
  if (0 != strcmp("hmac", mo_text(found, "kind")) && 0 != strcmp(own, primary)) {
    return mo_refuse_fmt(cleancfg, "scheme_placement", err,
      "%s: the auth scheme '%s' sends its credential in the %s, and this client places one in the %s",
      sdkname, name, own, primary);
  }

  *scheme = found;
  return true;
}

/* A templated base URL takes each {name} from the server option. An empty
 * value cannot make a working URL, so construction is refused, except in
 * test mode, where it becomes test-<name>. */
static bool mo_resolve_base(voxgig_value* opts, voxgig_value* server, const char* sdkname,
    bool testmode, PNError** err) {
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
    const char* val = get_str(server, name);
    if (NULL != val && '\0' != val[0]) {
      mo_append(&out, &len, &cap, val, strlen(val));
    } else if (testmode) {
      mo_append(&out, &len, &cap, "test-", 5);
      mo_append(&out, &len, &cap, name, nlen);
    } else {
      size_t vlen = nlen + 32;
      char* value = (char*)malloc(vlen);
      snprintf(value, vlen, "cmap(1, \"%s\", v_str(\"...\"))", name);
      char* pass = mo_passed(option_path("server.name"), value);
      const char* fmt = "%s: the server variable '%s' is required: the API base URL is '%s'"
        " - pass %s in the SDK options";
      int mlen = snprintf(NULL, 0, fmt, sdkname, name, base, pass);
      char* msg = (char*)malloc((size_t)mlen + 1);
      snprintf(msg, (size_t)mlen + 1, fmt, sdkname, name, base, pass);
      if (err) *err = pn_error_new("server_var_required", msg);
      free(msg);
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

  /* `auth: null` is the documented way to disable auth outright, and
   * prepare_auth honours it before it ever reads the apikey. validate would
   * erase it: this port follows the Group A rule, so a stored null reads as
   * "no value" and the optspec's `auth` default fires instead - transmitting
   * the credential the caller withheld. Put the null back afterwards.
   *
   * Unlike js, no delete-before-validate is needed here: Group A means
   * validate DEFAULTS rather than rejecting, so the key can travel through.
   *
   * Read the map DIRECTLY rather than through getp, which applies that same
   * rule and so cannot tell an absent auth from a suppressed one. */
  voxgig_value* authval = NULL;
  bool auth_suppressed = option_lookup(options, option_path("auth"), &authval) &&
    voxgig_is_null(authval);

  voxgig_value* opts = voxgig_clone(options);

  voxgig_value* config = ctx->config;
  voxgig_value* cfgopts = to_map(getp(config, "options"));
  if (!voxgig_is_map(cfgopts)) cfgopts = voxgig_new_map();
  const char* sdkname = get_str(getp(config, "main"), "name");
  if (NULL == sdkname || '\0' == sdkname[0]) sdkname = "SDK";

  /* The secret registry exists BEFORE validation, fed from the raw input, so
   * rejecting a mistyped credential is clean too. Its block is shared by
   * pointer: what is registered here is what the context's `cleancfg`
   * carries out below. */
  voxgig_value* cfglayer = mo_clean_layer(cfgopts);
  voxgig_value* cleancfg = clean_make_config(voxgig_merge(
    clist(4, v_map(), mo_clean_layer(shared_optspec()),
          voxgig_clone(cfglayer), mo_clean_layer(opts)),
    VOXGIG_MAXDEPTH));
  voxgig_release(cfglayer);
  voxgig_value* settings = mo_settings(opts);
  clean_add_sensitive_cfg(cleancfg, settings);
  voxgig_release(settings);
  voxgig_value* valueblocks[2] = { cfgopts, opts };
  for (int b = 0; b < 2; b++) {
    voxgig_list* rawvals =
      voxgig_as_list(clean_split_values(mo_read(valueblocks[b], "clean.values")));
    for (size_t i = 0; i < rawvals->len; i++) {
      clean_add_cfg(cleancfg, voxgig_as_string(rawvals->items[i]));
    }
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

  // Refused before validation: a moved or retired option, naming where it is set now.
  OptionRefusal refused;
  if (refused_option(opts, &refused)) {
    const OptionEntry* entry = refused.entry;
    const char* retired = NULL == entry->retired ? "" : entry->retired;
    if (refused.moved) {
      mo_refuse_fmt(cleancfg, "option_moved", err, "%s: the %s option has moved: set %s instead%s",
        sdkname, refused.at, entry->path, "");
    } else {
      mo_refuse_fmt(cleancfg, "option_retired", err, "%s: the %s option is retired%s%s",
        sdkname, refused.at, '\0' == retired[0] ? "" : ": ", retired);
    }
    return NULL;
  }

  mo_feature_defaults(opts, getp(config, "feature"));

  // The chosen scheme's auth options sit beneath the caller's, as the primary's do.
  voxgig_value* scheme = NULL;
  if (!mo_auth_scheme(config, given, auth_suppressed, cleancfg, sdkname, &scheme, err)) {
    return NULL;
  }
  if (NULL != scheme && v_is_map(getp(scheme, "auth"))) {
    cfgopts = mo_scheme_auth(cfgopts, getp(scheme, "auth"));
  }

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

  /* CLONE the config side, do not v_share it: `config` is a process-wide
   * singleton (shared_config) and merge uses its nested maps as merge TARGETS,
   * so sharing lets one client's options (headers, server, ...) be written into
   * the shared config and inherited by every client built afterwards. */
  voxgig_value* mergelist = clist(3, v_map(), voxgig_clone(cfgopts), v_share(opts));
  voxgig_value* merged = voxgig_merge(mergelist, VOXGIG_MAXDEPTH);
  mo_add_secrets(cleancfg, merged);
  voxgig_injection* vinj = voxgig_inj_new(NULL, NULL);
  vinj->mode = 0;
  voxgig_release(vinj->errs);
  vinj->errs = voxgig_new_list();
  voxgig_value* validated = voxgig_validate(merged, mo_given_optspec(optspec, merged), vinj);
  voxgig_list* verrs = voxgig_as_list(vinj->errs);
  if (0 < verrs->len) {
    size_t mlen = strlen("invalid options: ") + 1;
    for (size_t i = 0; i < verrs->len; i++) {
      const char* e = voxgig_is_string(verrs->items[i]) ? voxgig_as_string(verrs->items[i]) : "";
      mlen += strlen(e) + 3;
    }
    char* msg = (char*)malloc(mlen);
    strcpy(msg, "invalid options: ");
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

  /* Restore the suppression the optspec default would otherwise erase. */
  if (auth_suppressed) option_place(opts, option_path("auth"), voxgig_new_null());

  bool testmode = mo_true(mo_read(opts, "test.active")) ||
    mo_true(mo_read(opts, "feature.test.active"));

  for (size_t i = 0; !testmode && i < OPTION_COUNT; i++) {
    const OptionEntry* entry = &OPTION_ENTRIES[i];
    voxgig_value* val = NULL;
    if (entry->required && (!option_lookup(opts, entry->path, &val) || voxgig_is_null(val) ||
        (voxgig_is_string(val) && '\0' == voxgig_as_string(val)[0]))) {
      mo_refuse_fmt(cleancfg, "option_required", err, "%s: the %s option is required%s%s",
        sdkname, entry->path, "", "");
      return NULL;
    }
  }

  voxgig_value* server = to_map(mo_read(opts, "server.name"));
  if (!mo_named_server(given, opts, config, cleancfg, sdkname, &server, err)) return NULL;
  if (!mo_resolve_base(opts, server, sdkname, testmode, err)) return NULL;
  if (!mo_require_known_features(opts, config, cleancfg, sdkname, err)) return NULL;
  bool exempt = auth_suppressed || testmode || make_options_secrets_active(opts);
  voxgig_value* credential = NULL == scheme || !v_is_list(getp(scheme, "credential"))
    ? getp(config, "credential") : getp(scheme, "credential");
  if (!mo_require_credential(opts, credential, cleancfg, sdkname, exempt, err)) return NULL;

  if (NULL != scheme) {
    const char* name = mo_text(scheme, "name");
    option_place(opts, option_path("auth.scheme"), v_str(name));
    if (0 == strcmp("hmac", mo_text(scheme, "kind")) && !testmode) {
      if (!mo_true(mo_read(opts, "feature.hmac.active"))) {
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
      const char* digest = make_options_uncarried_digest(scheme);
      if (NULL != digest) {
        char* msg = make_options_digest_refusal(sdkname, name, digest);
        if (err) *err = mo_refuse(cleancfg, "hmac_digest", msg);
        free(msg);
        return NULL;
      }
    }
  }

  mo_feature_order(opts, config, feature_order);

  // Beside the options, not in them: options_map hands them to callers.
  ctx->cleancfg = v_share(cleancfg);

  // Again over the merged result: the config's own defaults can carry one.
  settings = mo_settings(opts);
  clean_add_sensitive_cfg(cleancfg, settings);
  voxgig_release(settings);

  // Last, once the options are final: each is read here, once, by its path.
  ctx->optable = make_option_table(opts, (OptionDerived){
    .featureorder = feature_order,
    .testmode = voxgig_new_bool(testmode),
    .scheme = NULL == scheme ? NULL : voxgig_clone(scheme),
    .allowmethod = allow_set(mo_read(opts, "allow.method")),
    .allowop = allow_set(mo_read(opts, "allow.op")),
  });

  return opts;
}

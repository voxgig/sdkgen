// make_options utility (mirrors utility/make_options.rs).

#include "sdk.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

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

// The options to scan for secrets. The feature map is keyed by feature
// names, not field names, so it is scanned as a list: `secrets` must not
// make every setting of that feature a secret. Entity blocks hold entity
// settings and seeded records, never a credential, so none is scanned, and
// nor are rbac's rules, keyed by entity and operation names.
static voxgig_value* mo_without(voxgig_value* val, const char* k1, const char* k2) {
  voxgig_value* out = v_map();
  if (!voxgig_is_map(val)) return out;
  voxgig_map* m = voxgig_as_map(val);
  for (size_t i = 0; i < m->len; i++) {
    const char* k = m->entries[i].key;
    voxgig_value* v = m->entries[i].value;
    if (0 == strcmp(k, "entity")) continue;
    if ((k1 && 0 == strcmp(k, k1)) || (k2 && 0 == strcmp(k, k2))) continue;
    if (0 == strcmp(k, "feature") && voxgig_is_map(v)) {
      voxgig_value* list = v_list();
      voxgig_map* fm = voxgig_as_map(v);
      for (size_t f = 0; f < fm->len; f++) {
        voxgig_list_push(voxgig_as_list(list), mo_plain(fm->entries[f].value, fm->entries[f].key));
      }
      v = list;
    } else if (0 == strcmp(k, "test")) {
      v = mo_plain(v, NULL);
    } else {
      voxgig_retain(v);
    }
    setp(out, k, v);
  }
  return out;
}

// A copy of the clean block, or an empty one: merge lets a missing value
// replace everything merged before it, schema defaults included.
static voxgig_value* mo_clean_block(voxgig_value* opts) {
  voxgig_value* block = getp(opts, "clean");
  return voxgig_is_map(block) ? voxgig_clone(block) : v_map();
}

static bool mo_true(voxgig_value* v) {
  return voxgig_is_bool(v) && voxgig_as_bool(v);
}

// The model's options for a feature sit beneath the caller's, key by key: a
// key the caller sets replaces the default whole, so a list is never merged.
static void mo_feature_defaults(voxgig_value* opts, voxgig_value* cfgfeature) {
  voxgig_value* feature = getp(opts, "feature");
  if (!voxgig_is_map(cfgfeature) || (voxgig_is_map(opts) && !voxgig_is_map(feature) &&
      NULL != voxgig_map_get(voxgig_as_map(opts), "feature") && !voxgig_is_null(feature))) {
    return;
  }
  voxgig_value* out = voxgig_is_map(feature) ? feature : NULL;
  voxgig_map* cm = voxgig_as_map(cfgfeature);
  for (size_t i = 0; i < cm->len; i++) {
    const char* name = cm->entries[i].key;
    voxgig_value* dflt = getp(cm->entries[i].value, "options");
    voxgig_value* given = NULL == out ? NULL : voxgig_map_get(voxgig_as_map(out), name);
    if (NULL != given && voxgig_is_null(given)) given = NULL;
    if (!voxgig_is_map(dflt) || (NULL == given && !mo_true(getp(dflt, "active"))) ||
        (NULL != given && !voxgig_is_map(given))) {
      continue;
    }
    voxgig_value* merged = v_clone(dflt);
    if (NULL != given) {
      voxgig_map* gm = voxgig_as_map(given);
      for (size_t g = 0; g < gm->len; g++) {
        setp(merged, gm->entries[g].key, voxgig_retain(gm->entries[g].value));
      }
    }
    if (NULL == out) {
      out = v_map();
      setp(opts, "feature", out);
    }
    setp(out, name, merged);
  }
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

/* A templated base URL takes each {name} from options.server. An empty value
 * cannot make a working URL, so construction is refused, except in test mode,
 * where it becomes test-<name>. */
/* A refusal's message, cleaned as every error is. */
static PNError* mo_refuse(voxgig_value* cleancfg, const char* code, const char* msg) {
  voxgig_value* cleaned = clean_cfg(cleancfg, v_str(msg));
  return pn_error_new(code, voxgig_is_string(cleaned) ? voxgig_as_string(cleaned) : msg);
}

/* A server named by the caller gives the base URL, unless the caller gave
 * one, and its own variables' defaults. */
static bool mo_named_server(voxgig_value* options, voxgig_value* opts, voxgig_value* config,
    voxgig_value* cleancfg, const char* sdkname, voxgig_value** server, PNError** err) {
  const char* given = get_str(options, "server");
  if (NULL == given) return true;

  voxgig_value* servers = getp(config, "servers");
  voxgig_list* sl = v_is_list(servers) ? voxgig_as_list(servers) : NULL;
  voxgig_value* named = NULL;
  size_t nl = 0;
  for (size_t i = 0; NULL != sl && i < sl->len; i++) {
    const char* sn = get_str(sl->items[i], "name");
    if (NULL == sn) continue;
    nl += strlen(sn) + 2;
    if (NULL == named && 0 == strcmp(sn, given)) named = sl->items[i];
  }

  if (NULL == named) {
    char* names = (char*)malloc(nl + 5);
    names[0] = '\0';
    for (size_t i = 0; NULL != sl && i < sl->len; i++) {
      const char* sn = get_str(sl->items[i], "name");
      if (NULL == sn) continue;
      if ('\0' != names[0]) strcat(names, ", ");
      strcat(names, sn);
    }
    if ('\0' == names[0]) strcpy(names, "none");
    const char* fmt = "%s: no server is named '%s': the API declares %s";
    int mlen = snprintf(NULL, 0, fmt, sdkname, given, names);
    char* msg = (char*)malloc((size_t)mlen + 1);
    snprintf(msg, (size_t)mlen + 1, fmt, sdkname, given, names);
    if (err) *err = mo_refuse(cleancfg, "server_unknown", msg);
    free(msg);
    free(names);
    return false;
  }

  const char* base = get_str(options, "base");
  if (NULL == base || '\0' == base[0]) {
    setp(opts, "base", v_share(getp(named, "url")));
  }
  *server = to_map(getp(named, "variables"));
  return true;
}

/* An active feature is one this SDK generates. The options are pure data, so
 * no extend instance can carry another. */
static bool mo_require_known_features(voxgig_value* opts, voxgig_value* config,
    voxgig_value* cleancfg, const char* sdkname, PNError** err) {
  voxgig_value* fval = getp(opts, "feature");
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
  const char* fmt = "%s: no feature is named '%s': the SDK generates %s";
  int mlen = snprintf(NULL, 0, fmt, sdkname, unknown, generated);
  char* msg = (char*)malloc((size_t)mlen + 1);
  snprintf(msg, (size_t)mlen + 1, fmt, sdkname, unknown, generated);
  if (err) *err = mo_refuse(cleancfg, "feature_unknown", msg);
  free(msg);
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
    const char* val = get_str(opts, voxgig_as_string(cl->items[i]));
    if (NULL == val || '\0' == val[0]) {
      ml += strlen(voxgig_as_string(cl->items[i])) + 5;
      count++;
    }
  }
  if (0 == count) return true;

  char* missing = (char*)malloc(ml);
  missing[0] = '\0';
  for (size_t i = 0; i < cl->len; i++) {
    if (!voxgig_is_string(cl->items[i])) continue;
    const char* name = voxgig_as_string(cl->items[i]);
    const char* val = get_str(opts, name);
    if (NULL == val || '\0' == val[0]) {
      if ('\0' != missing[0]) strcat(missing, " and ");
      strcat(missing, name);
    }
  }
  const char* fmt = "%s: the API requires a credential: set the %s option%s, or, for a client"
    " that calls only endpoints needing no credential, pass cmap(1, \"auth\", v_null())";
  const char* plural = 1 < count ? "s" : "";
  int mlen = snprintf(NULL, 0, fmt, sdkname, missing, plural);
  char* msg = (char*)malloc((size_t)mlen + 1);
  snprintf(msg, (size_t)mlen + 1, fmt, sdkname, missing, plural);
  if (err) *err = mo_refuse(cleancfg, "auth_required", msg);
  free(msg);
  free(missing);
  return false;
}

static const char* mo_text(voxgig_value* val, const char* key) {
  const char* text = get_str(val, key);
  return NULL == text ? "" : text;
}

bool make_options_secrets_active(voxgig_value* options) {
  return mo_true(getpath3(options, "feature", "secrets", "active"));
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
    " carry yet: choose another scheme with auth.scheme";
  int mlen = snprintf(NULL, 0, fmt, sdkname, scheme, digest);
  char* msg = (char*)malloc((size_t)mlen + 1);
  snprintf(msg, (size_t)mlen + 1, fmt, sdkname, scheme, digest);
  return msg;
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

static const char* mo_place(voxgig_value* auth) {
  const char* in = get_str(auth, "in");
  return NULL == in || '\0' == in[0] ? "header" : in;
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
  const char* named = get_str(given, "server");
  if (NULL != named) {
    for (size_t i = 0; NULL != vl && i < vl->len && NULL == server; i++) {
      if (0 == strcmp(named, mo_text(vl->items[i], "name"))) server = vl->items[i];
    }
  } else if ('\0' == mo_text(given, "base")[0] && NULL != vl && 0 < vl->len) {
    server = vl->items[0];
  }
  const char* name = mo_text(getp(given, "auth"), "scheme");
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
  const char* own = mo_place(getp(found, "auth"));
  const char* primary = mo_place(getpath2(config, "options", "auth"));
  if (0 != strcmp("hmac", mo_text(found, "kind")) && 0 != strcmp(own, primary)) {
    return mo_refuse_fmt(cleancfg, "scheme_placement", err,
      "%s: the auth scheme '%s' sends its credential in the %s, and this client places one in the %s",
      sdkname, name, own, primary);
  }

  *scheme = found;
  return true;
}

static bool mo_resolve_base(voxgig_value* opts, voxgig_value* server, const char* sdkname,
    bool testmode, PNError** err) {
  const char* base = get_str(opts, "base");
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
      const char* fmt = "%s: the server variable '%s' is required: the API base URL is '%s'"
        " - pass cmap(1, \"server\", cmap(1, \"%s\", v_str(\"...\"))) in the SDK options";
      int mlen = snprintf(NULL, 0, fmt, sdkname, name, base, name);
      char* msg = (char*)malloc((size_t)mlen + 1);
      snprintf(msg, (size_t)mlen + 1, fmt, sdkname, name, base, name);
      if (err) *err = pn_error_new("server_var_required", msg);
      free(msg);
      free(name);
      free(out);
      return false;
    }
    free(name);
    i = j + 1;
  }
  setp(opts, "base", v_str(out));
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

voxgig_value* make_options_util(Context* ctx, PNError** err) {
  voxgig_value* options = voxgig_is_map(ctx->options) ? ctx->options : voxgig_new_map();

  // Merge custom utility overrides onto the utility object.
  voxgig_value* custom_utils = to_map(getp(options, "utility"));
  if (voxgig_is_map(custom_utils) && ctx->utility) {
    voxgig_value* custom = ctx->utility->custom;
    voxgig_map* cm = voxgig_as_map(custom_utils);
    for (size_t i = 0; i < cm->len; i++) {
      setp(custom, cm->entries[i].key, voxgig_retain(cm->entries[i].value));
    }
  }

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
  bool auth_suppressed = false;
  if (voxgig_is_map(options)) {
    voxgig_value* authval = voxgig_map_get(voxgig_as_map(options), "auth");
    auth_suppressed = (NULL != authval && voxgig_is_null(authval));
  }

  voxgig_value* opts = voxgig_clone(options);

  // Feature add-order. options.feature may be an ordered list of
  // { name, active, ...opts } entries (the list position IS the order in which
  // features are added), or a { name: {opts} } map. Normalize a list to a map
  // (so merge/validate are unchanged) and remember the explicit order; a map
  // defaults to test-first so the `test` mock transport is installed as the
  // base of the transport wrapper chain.
  voxgig_value* feature_order = v_list();
  voxgig_value* raw_feature = getp(opts, "feature");
  if (v_is_list(raw_feature)) {
    voxgig_value* fmap = v_map();
    voxgig_list* fl = voxgig_as_list(raw_feature);
    for (size_t i = 0; i < fl->len; i++) {
      voxgig_value* entry = fl->items[i];
      if (v_is_map(entry)) {
        const char* nm = get_str(entry, "name");
        if (nm) {
          voxgig_value* fopts = v_clone(entry);
          voxgig_delprop(fopts, v_str("name"));
          setp(fmap, nm, fopts);
          voxgig_list_push(voxgig_as_list(feature_order), v_str(nm));
        }
      }
    }
    setp(opts, "feature", fmap);
  }

  voxgig_value* config = ctx->config;
  voxgig_value* cfgopts = to_map(getp(config, "options"));
  if (!voxgig_is_map(cfgopts)) cfgopts = voxgig_new_map();

  mo_feature_defaults(opts, getp(config, "feature"));

  /* THE OPTION SPEC IS GENERATED, NOT WRITTEN HERE.
   *
   * Built from the model: `main.kit.optspec` for the standard options, plus
   * one entry per feature this target carries, from that feature's own
   * `config.options` / `config.optspec`. Editing this file to add an option
   * would put it back where it was - one of twenty hand-maintained copies of
   * a schema nothing cross-checked - so add it to the model instead and every
   * ported target validates it.
   *
   * Parsed once and shared: make_options validates AGAINST the spec and
   * writes into the options, never into the spec. */
  voxgig_value* optspec = shared_optspec();

  /* The secret registry exists BEFORE validation, fed from the raw input.
   * Its block is shared by pointer: what is registered here is what the
   * context's `cleancfg` carries out below. */
  voxgig_value* cleancfg = clean_make_config(voxgig_merge(
    clist(4, v_map(), voxgig_clone(getp(optspec, "clean")),
          mo_clean_block(cfgopts), mo_clean_block(opts)),
    VOXGIG_MAXDEPTH));
  clean_add_sensitive_cfg(cleancfg, mo_without(opts, "clean", NULL));
  voxgig_value* valueblocks[2] = { cfgopts, opts };
  for (int b = 0; b < 2; b++) {
    voxgig_list* rawvals =
      voxgig_as_list(clean_split_values(getpath2(valueblocks[b], "clean", "values")));
    for (size_t i = 0; i < rawvals->len; i++) {
      clean_add_cfg(cleancfg, voxgig_as_string(rawvals->items[i]));
    }
  }

  const char* sdkname = get_str(getp(config, "main"), "name");
  if (NULL == sdkname || '\0' == sdkname[0]) sdkname = "SDK";

  // The chosen scheme's auth options sit beneath the caller's, as the primary's do.
  voxgig_value* scheme = NULL;
  if (!mo_auth_scheme(config, options, auth_suppressed, cleancfg, sdkname, &scheme, err)) {
    return NULL;
  }
  if (NULL != scheme && v_is_map(getp(scheme, "auth"))) {
    cfgopts = voxgig_clone(cfgopts);
    setp(cfgopts, "auth", voxgig_clone(getp(scheme, "auth")));
  }

  // Preserve system.fetch before merge/validate (validation strips it).
  voxgig_value* sys_fetch = getpath2(opts, "system", "fetch");

  /* CLONE the config side, do not v_share it: `config` is a process-wide
   * singleton (shared_config) and merge uses its nested maps as merge TARGETS,
   * so sharing lets one client's options (headers, server, ...) be written into
   * the shared config and inherited by every client built afterwards. */
  voxgig_value* mergelist = clist(3, v_map(), voxgig_clone(cfgopts), v_share(opts));
  voxgig_value* merged = voxgig_merge(mergelist, VOXGIG_MAXDEPTH);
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

  /* Restore the suppression the optspec default would otherwise erase. */
  if (auth_suppressed) {
    setp(opts, "auth", voxgig_new_null());
  }

  // Restore system.fetch.
  if (!v_is_noval(sys_fetch)) {
    voxgig_value* sys = getp(opts, "system");
    if (voxgig_is_map(sys)) {
      setp(sys, "fetch", v_share(sys_fetch));
    } else {
      setp(opts, "system", cmap(1, "fetch", v_share(sys_fetch)));
    }
  }

  bool testmode = mo_true(getpath2(opts, "test", "active"))
    || mo_true(getpath3(opts, "feature", "test", "active"));
  voxgig_value* server = to_map(getp(opts, "server"));

  if (!mo_named_server(options, opts, config, cleancfg, sdkname, &server, err)) return NULL;
  if (!mo_resolve_base(opts, server, sdkname, testmode, err)) return NULL;
  if (!mo_require_known_features(opts, config, cleancfg, sdkname, err)) return NULL;
  bool exempt = auth_suppressed || testmode || make_options_secrets_active(opts);
  voxgig_value* credential = NULL == scheme || !v_is_list(getp(scheme, "credential"))
    ? getp(config, "credential") : getp(scheme, "credential");
  if (!mo_require_credential(opts, credential, cleancfg, sdkname, exempt, err)) return NULL;

  if (NULL != scheme) {
    const char* name = mo_text(scheme, "name");
    if (v_is_map(getp(opts, "auth"))) setp(getp(opts, "auth"), "scheme", v_str(name));
    if (0 == strcmp("hmac", mo_text(scheme, "kind")) && !testmode) {
      if (!mo_true(getpath3(opts, "feature", "hmac", "active"))) {
        mo_refuse_fmt(cleancfg, "hmac_inactive", err,
          "%s: the auth scheme '%s' signs every request, and the hmac feature that signs %s"
          " choose another scheme with auth.scheme%s", sdkname, name,
          v_is_map(getpath2(config, "feature", "hmac"))
            ? "is not active: set feature.hmac.active, or" : "is not in this SDK:", "");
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

  // Resolve the feature add-order: an explicit list order (above) wins, and
  // the names it leaves out follow it test-first, then sorted, so the outcome
  // is deterministic and `test` is the base transport of a map.
  {
    voxgig_value* fmap = getp(opts, "feature");
    if (v_is_map(fmap)) {
      voxgig_map* fm = voxgig_as_map(fmap);
      voxgig_list* given = voxgig_as_list(feature_order);
      size_t gn = given->len;
      const char** names = (const char**)malloc(sizeof(char*) * (fm->len + 1));
      size_t fn = 0;
      for (size_t i = 0; i < fm->len; i++) {
        bool listed = false;
        for (size_t g = 0; g < gn; g++) {
          if (0 == strcmp(voxgig_as_string(given->items[g]), fm->entries[i].key)) listed = true;
        }
        if (!listed) names[fn++] = fm->entries[i].key;
      }
      if (fn > 0) {
        qsort(names, fn, sizeof(char*), mo_cmp_cstr);
        bool has_test = false;
        for (size_t i = 0; i < fn; i++) {
          if (strcmp(names[i], "test") == 0) has_test = true;
        }
        if (has_test) {
          voxgig_list_push(voxgig_as_list(feature_order), v_str("test"));
        }
        // Station special case, mirroring test's: its transport wrap must
        // sit immediately outside the base transport (inside every other
        // transport wrap), so map-form activation hoists it to just after
        // test - or first, when no test entry exists. Without this the
        // sorted default would init station last and wrap OUTSIDE the
        // recording features, turning its wire-truth events into fiction.
        for (size_t i = 0; i < fn; i++) {
          if (strcmp(names[i], "station") == 0) {
            voxgig_list_push(voxgig_as_list(feature_order), v_str("station"));
          }
        }
        for (size_t i = 0; i < fn; i++) {
          if (strcmp(names[i], "test") != 0 && strcmp(names[i], "station") != 0) {
            voxgig_list_push(voxgig_as_list(feature_order), v_str(names[i]));
          }
        }
      }
      free(names);
    }
  }

  voxgig_value* derived = cmap(2, "featureorder", feature_order, "testmode", v_bool(testmode));
  if (NULL != scheme) setp(derived, "scheme", voxgig_clone(scheme));
  setp(opts, "__derived__", derived);

  // Beside the options, not in them: options_map hands them to callers.
  ctx->cleancfg = v_share(cleancfg);

  // Again over the merged result: the config's own defaults can carry one.
  clean_add_sensitive_cfg(cleancfg, mo_without(opts, "clean", "__derived__"));

  return opts;
}

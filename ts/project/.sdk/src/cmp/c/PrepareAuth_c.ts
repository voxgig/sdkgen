
import {
  Content,
  File,
  Folder,
  cmp,
  fact,
} from '@voxgig/sdkgen'


import {
  KIT,
} from '@voxgig/apidef'


const PrepareAuth = cmp(async function PrepareAuth(props: any) {
  const { model } = props.ctx$
  const authFact = fact(model.main[KIT], 'auth')

  // Every scheme a set names is placed as its entry says, so each placement
  // one of them uses needs its code. A project's auth alone is the primary's.
  const placed = fact(model.main[KIT], 'schemes').filter((s: any) => 'hmac' !== s.kind)
  const wheres = [...new Set([authFact.in, ...placed.map((s: any) => s.in)])] as string[]
  const basic = (authFact.basic && 'header' === authFact.in) ||
    placed.some((s: any) => 'basic' === s.kind && 'header' === s.in)

  Folder({ name: 'utility' }, () => {
    File({ name: 'prepare_auth.c' }, () => {
      Content(render({ suppressed: authFact.suppressed, wheres, basic }))
    })
  })
})


type AuthSpec = {
  suppressed: boolean
  wheres: string[]
  basic: boolean
}


function render(spec: AuthSpec): string {

  if (spec.suppressed) {
    return `// prepare_auth utility (mirrors utility/PrepareAuthUtility.ts).
//
// GENERATED, not templated - see PrepareAuth_c.
//
// This SDK is configured with authentication off, so there is no credential
// to place. The function stays in the pipeline because make_spec calls it
// unconditionally.

#include "sdk.h"

Spec* prepare_auth_util(Context* ctx, PNError** err) {
  *err = NULL;
  Spec* spec = ctx->spec;
  if (!spec) {
    *err = context_make_error(ctx, "auth_no_spec", "Expected context spec property to be defined.");
    return NULL;
  }

  return spec;
}
`
  }

  const header = spec.wheres.includes('header')
  const query = spec.wheres.includes('query')
  const cookie = spec.wheres.includes('cookie')

  return `// prepare_auth utility (mirrors utility/PrepareAuthUtility.ts).
//
// GENERATED, not templated: where each credential goes - header, query or
// cookie, and under what name - is a fact about THIS API, and tm/ can only
// hold one answer. See PrepareAuth_c.

#include "sdk.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
${cookie ? `
#define COOKIE_HEADER "cookie"
` : ''}
// Where a scheme sends its credential, and under what name; each name malloc'd.
typedef struct Placement {
  const char* where;
  char* declared;
  char* name;
  char* prefix;
} Placement;

// A name a scheme's credential may sit under, malloc'd.
typedef struct Named {
  const char* where;
  char* name;
} Named;

static const char* text(voxgig_value* val, const char* key) {
  const char* found = get_str(val, key);
  return NULL == found ? "" : found;
}

static size_t count_of(voxgig_value* list) {
  return v_is_list(list) ? voxgig_as_list(list)->len : 0;
}

static voxgig_value* item_of(voxgig_value* list, size_t i) {
  return voxgig_as_list(list)->items[i];
}

// ASCII rules, as a field name is ASCII: tolower follows the C locale. Malloc'd.
static char* lowered(const char* s) {
  char* out = strdup(s);
  for (char* c = out; '\\0' != *c; c++) {
    if ('A' <= *c && *c <= 'Z') *c = (char)(*c - 'A' + 'a');
  }
  return out;
}

static bool listed(char** list, size_t n, const char* name) {
  for (size_t i = 0; i < n; i++) {
    if (0 == strcmp(list[i], name)) return true;
  }
  return false;
}

static void free_list(char** list, size_t n) {
  for (size_t i = 0; NULL != list && i < n; i++) free(list[i]);
  free(list);
}

// a, sep and b joined, in a buffer allocated to fit.
static char* auth_join(const char* a, const char* sep, const char* b) {
  size_t n = strlen(a) + strlen(sep) + strlen(b) + 1;
  char* out = (char*)malloc(n);
  if (NULL != out) snprintf(out, n, "%s%s%s", a, sep, b);
  return out;
}

// A set of one scheme takes the client's auth.name and auth.prefix options,
// beneath which make_options sets the scheme's own.
static Placement placement(Context* ctx, voxgig_value* scheme, bool lone) {
  voxgig_value* auth = getp(scheme, "auth");
  const char* in = text(auth, "in");
  Placement at;
  at.where = 0 == strcmp("query", in) ? "query" : 0 == strcmp("cookie", in) ? "cookie" : "header";
  bool fold = 0 == strcmp("header", at.where);
  at.declared = fold ? lowered(text(auth, "name")) : strdup(text(auth, "name"));
  voxgig_value* asked = lone ? option_value(ctx, option_entry("auth.name")) : NULL;
  voxgig_value* prefix = lone ? option_value(ctx, option_entry("auth.prefix")) : getp(auth, "prefix");
  if (voxgig_is_string(asked) && '\\0' != voxgig_as_string(asked)[0]) {
    at.name = fold ? lowered(voxgig_as_string(asked)) : strdup(voxgig_as_string(asked));
  } else {
    at.name = strdup(at.declared);
  }
  at.prefix = strdup(voxgig_is_string(prefix) ? voxgig_as_string(prefix) : "");
  return at;
}

static void placement_free(Placement* at) {
  free(at->declared);
  free(at->name);
  free(at->prefix);
}

// The names a scheme's credential may sit under: the declared one and the
// client's own; a signature's header, which the hmac feature writes.
static size_t names(Context* ctx, voxgig_value* scheme, bool lone, Named out[2]) {
  if (0 == strcmp("hmac", text(scheme, "kind"))) {
    const char* name = text(getp(scheme, "hmac"), "header");
    if ('\\0' == name[0]) return 0;
    out[0] = (Named){ "header", lowered(name) };
    return 1;
  }
  Placement at = placement(ctx, scheme, lone);
  out[0] = (Named){ at.where, at.declared };
  out[1] = (Named){ at.where, at.name };
  free(at.prefix);
  return 2;
}
${cookie ? COOKIE_HELPER : ''}
// Sets the credential under a name, or with none removes it. False only when
// the cookie header could not be allocated.
static bool place(Spec* spec, const char* where, const char* name, const char* value) {
${query ? `  if (0 == strcmp("query", where)) {
    if (NULL == value) {
      voxgig_value* k = voxgig_new_string(name);
      voxgig_delprop(spec->query, k);
      voxgig_release(k);
    } else {
      setp(spec->query, name, v_str(value));
    }
    return true;
  }
` : ''}${cookie ? `  // A cookie has no header of its own: its pair sits in the cookie header.
  if (0 == strcmp("cookie", where)) return auth_cookie_set(spec->headers, name, value);
` : ''}${query || cookie ? '' : `  (void)where;
`}  if (NULL == value) {
    voxgig_value* k = voxgig_new_string(name);
    voxgig_delprop(spec->headers, k);
    voxgig_release(k);
  } else {
    setp(spec->headers, name, v_str(value));
  }
  return true;
}

// A record's option. Where ts reads the secrets feature's value first, here
// the feature asks its chain at the transport, after this step, and places
// what that resolves there: a value it held from an earlier call would
// outlive the chain withdrawing it.
static const char* given(Context* ctx, const char* id) {
  voxgig_value* v = NULL == id ? NULL : option_value(ctx, option_entry(id));
  return voxgig_is_string(v) && '\\0' != voxgig_as_string(v)[0] ? voxgig_as_string(v) : NULL;
}

// What a scheme sends, malloc'd; NULL where it has nothing to send.
static char* credential(Context* ctx, voxgig_value* scheme) {${spec.basic ? `
  // HTTP Basic joins the user and the password, base64-encoded. The password
  // may be empty (RFC 7617): Lob, for one, documents the key as the user with
  // a blank password (\`curl -u key:\`).
  if (0 == strcmp("basic", text(scheme, "kind"))) {
    voxgig_value* slot = getp(scheme, "slot");
    const char* user = given(ctx, get_str(slot, "user"));
    if (NULL == user) return NULL;
    const char* pass = given(ctx, get_str(slot, "pass"));
    char* pair = auth_join(user, ":", NULL == pass ? "" : pass);
    char* b64 = NULL == pair ? NULL : clean_base64(pair);
    free(pair);
    // The joined, encoded pair is a wire form neither credential's own
    // registration covers.
    if (NULL != b64) clean_add_util(ctx, b64);
    return b64;
  }
` : ''}
  const char* cred = given(ctx, option_slot_id(scheme, NULL));
  return NULL == cred ? NULL : strdup(cred);
}
${header ? OWN_HELPER : ''}
// A call's own header under the scheme's name is its credential.
static bool own_carries(Context* ctx, voxgig_value* scheme, bool lone, char** own, size_t nown) {
  Named at[2];
  size_t k = names(ctx, scheme, lone, at);
  bool carries = false;
  for (size_t j = 0; j < k; j++) {
    carries = carries || (0 == strcmp("header", at[j].where) && listed(own, nown, at[j].name));
    free(at[j].name);
  }
  return carries;
}

// Whether the set's credential went onto this request, kept on the call's
// context for the error a 401 or 403 becomes, with the feature it needed and
// lacked. A scheme this step did not place counts as sent where the caller's
// own header carries it, and with every one so carried there is no mark. None
// where the secrets or station feature places the credential, later and
// perhaps on another thread.
static void credential_mark(Context* ctx, voxgig_value* set, voxgig_value** lacking,
                            size_t nlacking, char** carried, size_t ncarried, const char* feature) {
  if (secrets_active(ctx)) return;
  bool lone = 1 == count_of(getp(set, "scheme"));
  voxgig_value** missing = (voxgig_value**)calloc(nlacking + 1, sizeof(voxgig_value*));
  size_t nmissing = 0;
  for (size_t i = 0; i < nlacking; i++) {
    Named at[2];
    size_t k = names(ctx, lacking[i], lone, at);
    bool held = false;
    for (size_t j = 0; j < k; j++) {
      held = held || (0 == strcmp("header", at[j].where) && listed(carried, ncarried, at[j].name));
      free(at[j].name);
    }
    if (!held) missing[nmissing++] = lacking[i];
  }
  if (0 == nmissing) {
    if (0 == nlacking) ctx_out_extra_set(ctx, "credential", cmap(1, "sent", v_bool(true)));
    free(missing);
    return;
  }
  voxgig_value* ids = getp(set, "option");
  voxgig_value* needs = v_list();
  voxgig_value* unset = v_list();
  for (size_t i = 0; i < count_of(ids); i++) {
    voxgig_value* id = item_of(ids, i);
    if (!voxgig_is_string(id)) continue;
    const char* need = option_path(voxgig_as_string(id));
    voxgig_list_push(voxgig_as_list(needs), v_str(need));
    bool theirs = false;
    for (size_t m = 0; m < nmissing && !theirs; m++) {
      voxgig_value* slot = getp(missing[m], "slot");
      voxgig_map* sm = v_is_map(slot) ? voxgig_as_map(slot) : NULL;
      for (size_t e = 0; NULL != sm && e < sm->len && !theirs; e++) {
        voxgig_value* sid = sm->entries[e].value;
        theirs = voxgig_is_string(sid) && 0 == strcmp(need, option_path(voxgig_as_string(sid)));
      }
    }
    voxgig_value* value = option_at(ctx, need);
    if (theirs && (!voxgig_is_string(value) || '\\0' == voxgig_as_string(value)[0])) {
      voxgig_list_push(voxgig_as_list(unset), v_str(need));
    }
  }
  free(missing);
  voxgig_value* active = option_value(ctx, option_entry("auth.active"));
  voxgig_value* mark = cmap(4,
    "sent", v_bool(false),
    "off", v_bool(voxgig_is_bool(active) && !voxgig_as_bool(active)),
    "needs", needs,
    "unset", unset);
  if (NULL != feature) setp(mark, "feature", v_str(feature));
  ctx_out_extra_set(ctx, "credential", mark);
}

Spec* prepare_auth_util(Context* ctx, PNError** err) {
  *err = NULL;
  Spec* spec = ctx->spec;
  if (!spec) {
    *err = context_make_error(ctx, "auth_no_spec", "Expected context spec property to be defined.");
    return NULL;
  }

  voxgig_value* set = option_declared_set(ctx);
  voxgig_value* schemes = getp(set, "scheme");
  size_t n = count_of(schemes);
  bool lone = 1 == n;
  voxgig_value* active = option_value(ctx, option_entry("auth.active"));
  bool off = voxgig_is_bool(active) && !voxgig_as_bool(active);
  size_t nown = 0;
  char** own = ${header ? 'own_headers(ctx, schemes, &nown)' : 'NULL'};

  // Every name the API's first set and this set send under is this step's,
  // and what it does not send there goes: a credential left under one would
  // travel beside the set's.
  voxgig_value* sets = getp(ctx->config, "sets");
  voxgig_value* each[2] = { 0 < count_of(sets) ? getp(item_of(sets, 0), "scheme") : NULL, schemes };
  for (int pass = 0; pass < 2; pass++) {
    for (size_t i = 0; i < count_of(each[pass]); i++) {
      Named at[2];
      size_t k = names(ctx, item_of(each[pass], i), lone && 1 == pass, at);
      for (size_t j = 0; j < k; j++) {
        bool ok = (0 == strcmp("header", at[j].where) && listed(own, nown, at[j].name)) ||
          place(spec, at[j].where, at[j].name, NULL);
        free(at[j].name);
        if (!ok) {
          *err = context_make_error(ctx, "auth_alloc", "Could not allocate the cookie header.");
          return NULL;
        }
      }
    }
  }

  size_t ncarried = 0;
  char** carried = ${header ? 'carried_headers(spec, &ncarried)' : 'NULL'};

  // A client with auth switched off sends no credential, and is marked
  // before its set is read.
  bool marked = off;
  voxgig_value** lacking = (voxgig_value**)calloc(n + 1, sizeof(voxgig_value*));
  size_t nlacking = 0;
  const char* feature = NULL;
  for (size_t i = 0; i < n; i++) {
    voxgig_value* scheme = item_of(schemes, i);
    bool carries = own_carries(ctx, scheme, lone, own, nown);
    if (off) {
      if (!carries) lacking[nlacking++] = scheme;
      continue;
    }
    if (carries) {
      marked = true;
      continue;
    }

    // The hmac feature writes the signature on each attempt, after this step.
    if (0 == strcmp("hmac", text(scheme, "kind"))) {
      voxgig_value* on = feature_option(ctx, "hmac", "active");
      if (!(voxgig_is_bool(on) && voxgig_as_bool(on))) {
        marked = true;
        lacking[nlacking++] = scheme;
        if (NULL == feature) feature = "hmac";
      }
      continue;
    }

    marked = true;
    Placement at = placement(ctx, scheme, lone);
    char* cred = credential(ctx, scheme);
    bool ok = true;
    if (NULL == cred) {
      lacking[nlacking++] = scheme;
      // A token is bought by the secrets feature where the caller holds none.
      if (NULL == feature && 0 == strcmp("secrets", text(scheme, "feature"))) feature = "secrets";
    } else {
      // A raw credential (empty prefix, e.g. an apiKey scheme) goes in as-is;
      // only a non-empty prefix (Bearer/Basic/OAuth) is space-joined.
      bool join = 0 == strcmp("header", at.where) && '\\0' != at.prefix[0];
      char* value = join ? auth_join(at.prefix, " ", cred) : strdup(cred);
      ok = NULL != value && place(spec, at.where, at.name, value);
      free(value);
      free(cred);
    }
    placement_free(&at);
    if (!ok) {
      *err = context_make_error(ctx, "auth_alloc", "Could not allocate the credential.");
      return NULL;
    }
  }

  if (marked) credential_mark(ctx, set, lacking, nlacking, carried, ncarried, feature);
  free(lacking);
  free_list(own, nown);
  free_list(carried, ncarried);
  return spec;
}
`
}


const OWN_HELPER = `
// The header names of a set's schemes, declared and the client's own; each malloc'd.
static char** header_names(Context* ctx, voxgig_value* schemes, size_t* count) {
  size_t n = count_of(schemes);
  char** out = (char**)calloc(2 * n + 1, sizeof(char*));
  *count = 0;
  for (size_t i = 0; i < n; i++) {
    Named at[2];
    size_t k = names(ctx, item_of(schemes, i), 1 == n, at);
    for (size_t j = 0; j < k; j++) {
      if (0 == strcmp("header", at[j].where)) {
        out[(*count)++] = at[j].name;
      } else {
        free(at[j].name);
      }
    }
  }
  return out;
}

// A call's own header under a scheme's name is the caller's credential: each
// is registered, since a redirect to another origin drops what the registry knows.
static char** own_headers(Context* ctx, voxgig_value* schemes, size_t* count) {
  size_t nnamed = 0;
  char** named = header_names(ctx, schemes, &nnamed);
  voxgig_value* hargs = call_args(ctx, "header");
  voxgig_list* hl = voxgig_as_list(hargs);
  voxgig_value* call = NULL == ctx->ctrl ? NULL : ctx->ctrl->headers;
  voxgig_map* cm = v_is_map(call) ? voxgig_as_map(call) : NULL;
  char** own = (char**)calloc(hl->len + (NULL == cm ? 0 : cm->len) + 1, sizeof(char*));
  *count = 0;
  for (size_t i = 0; i < hl->len + (NULL == cm ? 0 : cm->len); i++) {
    bool arg = i < hl->len;
    voxgig_list* pair = arg ? voxgig_as_list(hl->items[i]) : NULL;
    const char* wire = arg ? voxgig_as_string(pair->items[1]) : cm->entries[i - hl->len].key;
    voxgig_value* val = arg ? pair->items[2] : cm->entries[i - hl->len].value;
    char* name = lowered(wire);
    if (v_is_noval(val) || v_is_null(val) || !listed(named, nnamed, name)) {
      free(name);
      continue;
    }
    own[(*count)++] = name;
    char* shown = voxgig_stringify(val, -1);
    clean_add_util(ctx, shown);
    free(shown);
  }
  voxgig_release(hargs);
  free_list(named, nnamed);
  return own;
}

// The header names the request carries before this step places a credential:
// a caller's header under a scheme's name in another case is not cleared, and
// goes out. Each malloc'd.
static char** carried_headers(Spec* spec, size_t* count) {
  voxgig_map* m = v_is_map(spec->headers) ? voxgig_as_map(spec->headers) : NULL;
  char** out = (char**)calloc((NULL == m ? 0 : m->len) + 1, sizeof(char*));
  *count = 0;
  for (size_t i = 0; NULL != m && i < m->len; i++) out[(*count)++] = lowered(m->entries[i].key);
  return out;
}
`


// Spliced rather than appended, in a buffer sized to fit the whole header.
const COOKIE_HELPER = `
static bool cred_named(const char* name, size_t nlen, void* ud) {
  const char* cred = (const char*)ud;
  return strlen(cred) == nlen && 0 == strncmp(cred, name, nlen);
}

// Rewrite the cookie header with the named pair removed, then set to value
// when value is not NULL; every other cookie is kept in order. False only
// when the new header could not be allocated.
static bool auth_cookie_set(voxgig_value* headers, const char* name, const char* value) {
  const char* existing = get_str(headers, COOKIE_HEADER);
  char* kept = NULL == existing ? NULL : cookie_keep(existing, cred_named, (void*)name);
  size_t klen = NULL == kept ? 0 : strlen(kept);
  size_t name_len = strlen(name);
  size_t value_len = NULL == value ? 0 : strlen(value);
  char* out = (char*)malloc(klen + name_len + value_len + 4);
  if (NULL == out) {
    free(kept);
    return false;
  }
  size_t used = klen;
  if (0 != klen) memcpy(out, kept, klen);
  free(kept);
  if (NULL != value) {
    if (0 != used) { out[used++] = ';'; out[used++] = ' '; }
    memcpy(out + used, name, name_len);
    used += name_len;
    out[used++] = '=';
    memcpy(out + used, value, value_len);
    used += value_len;
  }
  out[used] = '\\0';
  if (0 != used) {
    setp(headers, COOKIE_HEADER, v_str(out));
  } else {
    voxgig_value* k = voxgig_new_string(COOKIE_HEADER);
    voxgig_delprop(headers, k);
    voxgig_release(k);
  }
  free(out);
  return true;
}
`


export {
  PrepareAuth
}

// The offline `test` feature (mirrors feature/test.rs): an in-memory mock
// transport that serves entity CRUD from a fixture, so generated tests run
// with no live server. An optional `net` block wraps the mock with simulated
// network conditions (latency, first-N failures, connection errors, offline)
// — see make_netsim below.

#include "scope.h"
#include "ascii.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// The key a list's response transform
// ["`$EACH`", "body", {"`$MERGE`": "`.<key>`"}] reads each item's record under,
// copied into buf; NULL for any other transform.
static const char* item_envelope_key(voxgig_value* restf, char* buf, size_t cap) {
  if (!voxgig_is_list(restf)) {
    return NULL;
  }
  voxgig_list* spec = voxgig_as_list(restf);
  if (3 != spec->len || !v_str_eq(spec->items[0], "`$EACH`") ||
      !v_str_eq(spec->items[1], "body")) {
    return NULL;
  }
  const char* merge = get_str(spec->items[2], "`$MERGE`");
  if (NULL == merge) {
    return NULL;
  }
  size_t n = strlen(merge);
  if (n < 4 || 0 != strncmp(merge, "`.", 2) || '`' != merge[n - 1] || n - 3 >= cap) {
    return NULL;
  }
  for (size_t i = 2; i < n - 1; i++) {
    if ('.' == merge[i] || '`' == merge[i] || '$' == merge[i]) {
      return NULL;
    }
  }
  memcpy(buf, merge + 2, n - 3);
  buf[n - 3] = '\0';
  return buf;
}

// THE MOCK HAS TO AGREE WITH THE MODEL.
//
// A point carrying `transform.res: `body.item`` describes an API that answers
// {"item": {...}}, and the response transform unwraps that key on the way
// back. Handing back the bare payload means the transform unwraps a property
// that is not there and the caller gets nothing — a mock that only ever
// simulates APIs whose responses happen to be unwrapped.
//
// univec's list op declares `body.data`, so every list returned zero items
// while the fixture plainly held two. Mirrors the go/ts/lua/php mocks, which
// already wrap; rust, c and zig were the three that did not.
static voxgig_value* envelope(Context* ctx, voxgig_value* data) {
  if (v_is_noval(data) || v_is_null(data)) {
    return data;
  }
  voxgig_value* tm = getp(ctx->point, "transform");
  char keybuf[256];
  const char* key = item_envelope_key(getp(tm, "res"), keybuf, sizeof(keybuf));
  if (NULL != key && voxgig_is_list(data)) {
    voxgig_list* items = voxgig_as_list(data);
    voxgig_value* out = v_list();
    for (size_t i = 0; i < items->len; i++) {
      voxgig_list_push(voxgig_as_list(out), cmap(1, key, items->items[i]));
    }
    return out;
  }
  const char* spec = get_str(tm, "res");
  if (NULL == spec) {
    return data;
  }
  // Rebuild whatever nesting the transform unwraps. Multi-segment on purpose:
  // GraphQL ops unwrap `body.data.<field>` (and `body.data.<field>.<entity>`
  // for mutation payloads), not just a single envelope property.
  size_t n = strlen(spec);
  if (n < 8 || 0 != strncmp(spec, "`body.", 6) || '`' != spec[n - 1]) {
    return data;
  }
  size_t inner_len = n - 7;
  if (0 == inner_len) {
    return data;
  }
  char* inner = (char*)malloc(inner_len + 1);
  memcpy(inner, spec + 6, inner_len);
  inner[inner_len] = '\0';
  // Innermost segment first, so walk back from the end, terminating each
  // segment in place as it is consumed. cmap copies the key.
  voxgig_value* out = data;
  size_t pos = inner_len;
  while (1) {
    size_t start = pos;
    while (start > 0 && '.' != inner[start - 1]) {
      start--;
    }
    inner[pos] = '\0';
    out = cmap(1, inner + start, out);
    if (0 == start) {
      break;
    }
    pos = start - 1;
  }
  free(inner);
  return out;
}

// respond builds a transport-shaped response the result pipeline understands.
// Its body is chunks, not text: the mock offers no text.
static voxgig_value* respond(Context* ctx, int64_t status, voxgig_value* data) {
  return cmap(4, "status", v_num((double)status), "statusText", v_str("OK"), "json",
              json_thunk(envelope(ctx, data)), "body", clist(1, v_str("not-used")));
}

static bool held(voxgig_value* src, const char* key) {
  voxgig_value* v = getp(src, key);
  return !v_is_noval(v) && !v_is_null(v) && !v_str_eq(v, "__UNDEFINED__");
}

// The action an endpoint belongs to, NULL where it has none.
static const char* action_of(voxgig_value* point) {
  return get_str(getp(point, "select"), "$action");
}

static bool names_has(voxgig_value* names, const char* key) {
  voxgig_list* l = voxgig_as_list(names);
  for (size_t i = 0; i < l->len; i++) {
    if (0 == strcmp(voxgig_as_string(l->items[i]), key)) return true;
  }
  return false;
}

static const char* test_entity_name(Context* ctx) {
  if (ctx->entity) return ctx->entity->vt->get_name(ctx->entity);
  return ctx->op->entity;
}

static bool point_terminal(voxgig_value* p) {
  voxgig_value* parts = getp(p, "parts");
  if (!voxgig_is_list(parts)) return false;
  voxgig_list* l = voxgig_as_list(parts);
  if (0 == l->len) return false;
  voxgig_value* last = l->items[l->len - 1];
  return voxgig_is_string(last) && '{' == voxgig_as_string(last)[0];
}

static size_t point_depth(voxgig_value* p) {
  voxgig_value* parts = getp(p, "parts");
  return voxgig_is_list(parts) ? voxgig_as_list(parts)->len : 0;
}

// The entity's own endpoint: one that no action names, then a terminal
// `{param}`, which marks a record route, then the shallower path (the same
// rule as make_point).
static voxgig_value* pick_point(voxgig_value* points) {
  if (!voxgig_is_list(points)) return NULL;
  voxgig_list* l = voxgig_as_list(points);
  if (0 == l->len) return NULL;
  voxgig_value* point = l->items[0];
  for (size_t i = 1; i < l->len; i++) {
    voxgig_value* cand = l->items[i];
    if ((NULL == action_of(cand)) != (NULL == action_of(point))) {
      if (NULL == action_of(cand)) point = cand;
    } else if (point_terminal(cand) != point_terminal(point)) {
      if (point_terminal(cand)) point = cand;
    } else if (point_depth(cand) < point_depth(point)) {
      point = cand;
    }
  }
  return point;
}

static bool requires_arg(voxgig_value* point, const char* kind, const char* name) {
  voxgig_value* list = getpath2(point, "args", kind);
  for (size_t i = 0; voxgig_is_list(list) && i < voxgig_as_list(list)->len; i++) {
    voxgig_value* arg = voxgig_as_list(list)->items[i];
    bool on = false;
    if (get_bool(arg, "reqd", &on) && on && v_str_eq(getp(arg, "name"), name)) return true;
  }
  return false;
}

// The record the mock keeps: the request data without `$body`, which only the
// wire carries, and `$action`.
static voxgig_value* record(Context* ctx) {
  voxgig_value* out = voxgig_clone(ctx->reqdata);
  if (voxgig_is_map(out)) {
    voxgig_delprop(out, v_str("$body"));
    voxgig_delprop(out, v_str("$action"));
  }
  return out;
}

static void clear_lists(voxgig_value* held, voxgig_value* given) {
  voxgig_map* sent = voxgig_as_map(given);
  for (size_t i = 0; i < sent->len; i++) {
    const char* key = sent->entries[i].key;
    voxgig_value* val = sent->entries[i].value;
    voxgig_value* old = getp(held, key);
    if (voxgig_is_list(val) && voxgig_is_list(old)) {
      setp(held, key, v_list());
    } else if (voxgig_is_map(val) && voxgig_is_map(old)) {
      clear_lists(old, val);
    }
  }
}

// Merges what a call gives into a stored record. A list takes the stored one's
// place, where struct's merge joins the two item by item.
static voxgig_value* take_over(voxgig_value* held, voxgig_value* given) {
  clear_lists(held, given);
  return voxgig_merge(clist(2, v_share(held), given), VOXGIG_MAXDEPTH);
}

// An id is compared as text: the call or the record may hold it as a number.
static voxgig_value* id_forms(voxgig_value* val) {
  char* text = voxgig_stringify(val, -1);
  size_t n = strspn(text, "0123456789");
  voxgig_value* forms = voxgig_is_number(val) ? clist(2, val, v_str(text)) : clist(1, val);
  if (0 < n && '\0' == text[n]) {
    char* like = (char*)malloc(n + 3);
    snprintf(like, n + 3, "^%s$", text);
    forms = clist(1, cmap(1, "`$LIKE`", v_str(like)));
    free(like);
  }
  free(text);
  return forms;
}

static voxgig_value* build_args(Context* ctx, voxgig_value* args) {
  Operation* op = ctx->op;
  const char* opname = op->name;
  const char* entname = test_entity_name(ctx);

  const char* ppath[6] = {"entity", entname, "op", opname, "points", NULL};
  voxgig_value* points = getpath_c(ctx->config, ppath);
  voxgig_value* point = pick_point(points);

  voxgig_value* qand = v_list();
  voxgig_value* q = cmap(1, "`$AND`", qand);

  const char* frompath[5] = {"entity", entname, "id", "from", NULL};
  voxgig_value* idfrom = getpath_c(ctx->config, frompath);

  voxgig_value* names = v_list();
  if (voxgig_is_map(args)) {
    voxgig_strvec keys = voxgig_keysof(args);
    for (size_t ki = 0; ki < keys.len; ki++) {
      voxgig_list_push(voxgig_as_list(names), v_str(keys.data[ki]));
    }
    voxgig_strvec_free(&keys);
  }

  // With no id in the call, the entity's held id (or composite parts) stands in.
  if (!held(args, "id")) {
    const char* partspath[5] = {"entity", entname, "id", "parts", NULL};
    voxgig_value* parts = getpath_c(ctx->config, partspath);
    if (!voxgig_is_list(parts)) {
      parts = 0 == strcmp(opname, "list") ? v_list() : clist(1, v_str("id"));
    }
    voxgig_list* pl = voxgig_as_list(parts);
    for (size_t i = 0; i < pl->len; i++) {
      if (!voxgig_is_string(pl->items[i])) continue;
      const char* pname = voxgig_as_string(pl->items[i]);
      if (!names_has(names, pname) && (held(ctx->mtch, pname) || held(ctx->data, pname))) {
        voxgig_list_push(voxgig_as_list(names), v_str(pname));
      }
    }
  }

  voxgig_list* nl = voxgig_as_list(names);
  for (size_t ki = 0; ki < nl->len; ki++) {
    const char* key = voxgig_as_string(nl->items[ki]);
    // Path AND query: a path-only read misses a query-addressed record
    // (e.g. GET /result?trace_id=), which has no path param at all.
    if (0 == strcmp(key, "id") || requires_arg(point, "params", key) || requires_arg(point, "query", key)) {
      voxgig_value* v = param_value(ctx, ctx->point, key);
      voxgig_value* ka = getp(op->alias, key);

      voxgig_value* kf = getp(idfrom, key);

      voxgig_value* qor = v_list();
      voxgig_list* forms = voxgig_as_list(id_forms(v));
      for (size_t fi = 0; fi < forms->len; fi++) {
        voxgig_value* form = forms->items[fi];
        voxgig_list_push(voxgig_as_list(qor), cmap(1, key, form));
        if (voxgig_is_string(ka)) {
          const char* kas = voxgig_as_string(ka);
          voxgig_list_push(voxgig_as_list(qor), cmap(1, kas, form));
        }

        // An alternative, never a replacement: a seed keeping the parameter
        // flat is still found.
        if (voxgig_is_string(kf) && 0 != strcmp(voxgig_as_string(kf), key)) {
          const char* path = voxgig_as_string(kf);
          voxgig_value* nest = form;
          const char* end = path + strlen(path);
          while (end > path) {
            const char* start = end;
            while (start > path && '.' != start[-1]) start--;
            char seg[256];
            size_t n = (size_t)(end - start) < sizeof(seg) - 1 ? (size_t)(end - start) : sizeof(seg) - 1;
            memcpy(seg, start, n);
            seg[n] = '\0';
            nest = cmap(1, seg, nest);
            end = start > path ? start - 1 : path;
          }
          voxgig_list_push(voxgig_as_list(qor), nest);
        }
      }

      voxgig_list_push(voxgig_as_list(qand), cmap(1, "`$OR`", qor));
    }
  }

  Control* c = ctx->ctrl;
  if (control_has_explain(c)) {
    setp(c->explain, "test", cmap(1, "query", v_share(q)));
  }

  return q;
}

// Whether a record holds a value under a name, or none there at all.
static bool agrees(voxgig_value* ent, const char* name, voxgig_value* from, voxgig_value* want) {
  voxgig_value* found[] = {
    getp(ent, name), voxgig_is_string(from) ? voxgig_getpath(ent, from, NULL) : v_undef(),
  };
  bool none = true;
  for (size_t i = 0; i < 2; i++) {
    if (v_is_noval(found[i]) || v_is_null(found[i]) || voxgig_isnode(found[i])) continue;
    if (v_text_eq(found[i], want)) return true;
    none = false;
  }
  return none;
}

// The stored records a call means. The route it took may ask for more than the
// one build_args reads, or take it from the entity. Most seeds name no parent, so
// that rules out only a record that holds another value.
static voxgig_value* matching(Context* ctx, voxgig_value* entmap, voxgig_value* args) {
  voxgig_value* found = voxgig_select(entmap, build_args(ctx, args));
  if (!voxgig_is_list(found) || !v_is_map(ctx->point) || NULL != action_of(ctx->point)) {
    return found;
  }

  const char* frompath[5] = {"entity", ctx->op->entity, "id", "from", NULL};
  voxgig_value* idfrom = getpath_c(ctx->config, frompath);
  const char* kinds[] = { "params", "query" };
  for (size_t k = 0; k < 2; k++) {
    voxgig_value* list = getpath2(ctx->point, "args", kinds[k]);
    for (size_t i = 0; voxgig_is_list(list) && i < voxgig_as_list(list)->len; i++) {
      voxgig_value* arg = voxgig_as_list(list)->items[i];
      const char* name = get_str(arg, "name");
      bool reqd = false;
      if (!name || 0 == strcmp(name, "id") || !get_bool(arg, "reqd", &reqd) || !reqd) continue;
      voxgig_value* want = 1 == k ? getp(args, name) : param_value(ctx, ctx->point, name);
      if (v_is_noval(want) || v_is_null(want)) continue;
      voxgig_value* kept = v_list();
      voxgig_list* ents = voxgig_as_list(found);
      for (size_t e = 0; e < ents->len; e++) {
        if (!agrees(ents->items[e], name, getp(idfrom, name), want)) continue;
        voxgig_list_push(voxgig_as_list(kept), v_share(ents->items[e]));
      }
      found = kept;
    }
  }
  return found;
}

// The entity's declared identity field (`entity.id.field`), where it names
// one other than the `id` every record already carries; NULL otherwise.
static const char* declared_id_field(voxgig_value* config, const char* entname) {
  if (entname == NULL) return NULL;
  const char* keys[5] = {"entity", entname, "id", "field", NULL};
  voxgig_value* field = getpath_c(config, keys);
  if (!voxgig_is_string(field)) return NULL;
  const char* f = voxgig_as_string(field);
  return ('\0' == f[0] || 0 == strcmp(f, "id")) ? NULL : f;
}

static const char* part_text(voxgig_value* part) {
  return voxgig_is_string(part) ? voxgig_as_string(part) : "";
}

// The names of a route's path parameters, in order.
static voxgig_value* path_params(voxgig_value* point) {
  voxgig_value* out = v_list();
  voxgig_value* parts = getp(point, "parts");
  for (size_t i = 0; voxgig_is_list(parts) && i < voxgig_as_list(parts)->len; i++) {
    voxgig_list* names = voxgig_as_list(path_names(part_text(voxgig_as_list(parts)->items[i])));
    for (size_t n = 0; n < names->len; n++) {
      voxgig_list_push(voxgig_as_list(out), v_share(names->items[n]));
    }
  }
  return out;
}

// The parameter each part of a path starts with, where it starts with one.
static voxgig_value* lead_params(voxgig_value* point) {
  voxgig_value* out = v_list();
  voxgig_value* parts = getp(point, "parts");
  for (size_t i = 0; voxgig_is_list(parts) && i < voxgig_as_list(parts)->len; i++) {
    const char* text = part_text(voxgig_as_list(parts)->items[i]);
    voxgig_list* names = voxgig_as_list(path_names(text));
    if ('{' != text[0] || 0 == names->len) continue;
    voxgig_list_push(voxgig_as_list(out), v_share(names->items[0]));
  }
  return out;
}

// The parameter the entity's own route ends in, else the one query parameter
// it requires. A route that ends in a literal gives its last parameter, where
// no operation has a better answer.
static voxgig_value* route_id_field(voxgig_value* config, const char* entname) {
  static const char* const ops[4] = {"load", "remove", "update", "patch"};
  voxgig_value* fallback = NULL;
  for (size_t oi = 0; oi < 4; oi++) {
    const char* keys[6] = {"entity", entname, "op", ops[oi], "points", NULL};
    voxgig_value* points = getpath_c(config, keys);
    if (!voxgig_is_list(points)) continue;
    voxgig_value* best = pick_point(points);
    voxgig_value* names = lead_params(best);
    size_t count = voxgig_as_list(names)->len;
    voxgig_value* last = 0 < count ? voxgig_as_list(names)->items[count - 1] : NULL;
    if (NULL != last && point_terminal(best)) return last;

    voxgig_value* query = getpath2(best, "args", "query");
    voxgig_value* asked = NULL;
    size_t reqd = 0;
    for (size_t i = 0; voxgig_is_list(query) && i < voxgig_as_list(query)->len; i++) {
      voxgig_value* arg = voxgig_as_list(query)->items[i];
      bool on = false;
      if (!get_bool(arg, "reqd", &on) || !on) continue;
      asked = getp(arg, "name");
      reqd++;
    }
    if (1 == reqd && voxgig_is_string(asked)) return asked;
    if (NULL == fallback) fallback = last;
  }
  return NULL == fallback ? v_str("id") : fallback;
}

// The keys besides `id` a record is found by: declared field, then route
// parameter.
static voxgig_value* own_id_fields(voxgig_value* config, const char* entname) {
  voxgig_value* out = v_list();
  const char* declared = declared_id_field(config, entname);
  if (NULL != declared) voxgig_list_push(voxgig_as_list(out), v_str(declared));
  const char* route = NULL == entname ? "id" : voxgig_as_string(route_id_field(config, entname));
  if (0 != strcmp(route, "id") && !names_has(out, route)) {
    voxgig_list_push(voxgig_as_list(out), v_str(route));
  }
  return out;
}


// ---- the byte store ---------------------------------------------------------
//
// A slot's bytes, kept beside the records and never inside one: owned by the
// store, keyed (entity, record id, slot). The unnamed slot is "".

#define SLOT_CHUNK 65536

typedef struct {
  char* entity;
  char* id;
  char* slot;
  uint8_t* data;
  size_t len;
  char* type;
  bool untyped; // seeded with no type: answered as the point's declared media
  char* etag;   // NULL until first used
  char* digest; // as seeded, else computed with the etag
} StoredSlot;

typedef struct {
  voxgig_value* entity;
  StoredSlot* slots;
  size_t nslots;
  size_t cap;
} TestState;

static void state_free(void* ptr) {
  TestState* ts = (TestState*)ptr;
  for (size_t i = 0; i < ts->nslots; i++) {
    StoredSlot* s = &ts->slots[i];
    void* held[] = { s->entity, s->id, s->slot, s->data, s->type, s->etag, s->digest };
    for (size_t j = 0; j < sizeof(held) / sizeof(held[0]); j++) free(held[j]);
  }
  free(ts->slots);
  free(ts);
}

static char* dup_n(const void* data, size_t n) {
  char* out = (char*)malloc(n + 1);
  if (0 < n) memcpy(out, data, n);
  out[n] = '\0';
  return out;
}

static StoredSlot* slot_find(TestState* ts, const char* entity, const char* id, const char* slot) {
  for (size_t i = 0; i < ts->nslots; i++) {
    StoredSlot* s = &ts->slots[i];
    if (0 == strcmp(s->entity, entity) && 0 == strcmp(s->id, id) && 0 == strcmp(s->slot, slot)) {
      return s;
    }
  }
  return NULL;
}

// Keeps a copy of the bytes, replacing what the slot held.
static StoredSlot* slot_put(TestState* ts, const char* entity, const char* id, const char* slot,
                            const uint8_t* data, size_t len, const char* type, const char* digest,
                            bool seeded) {
  StoredSlot* s = slot_find(ts, entity, id, slot);
  if (NULL == s) {
    if (ts->nslots == ts->cap) {
      ts->cap = 0 == ts->cap ? 8 : ts->cap * 2;
      ts->slots = (StoredSlot*)realloc(ts->slots, ts->cap * sizeof(StoredSlot));
    }
    s = &ts->slots[ts->nslots++];
    memset(s, 0, sizeof(*s));
    s->entity = strdup(entity);
    s->id = strdup(id);
    s->slot = strdup(slot);
  } else {
    free(s->data);
    free(s->type);
    free(s->etag);
    free(s->digest);
  }
  s->data = (uint8_t*)dup_n(data, len);
  s->len = len;
  bool none = NULL == type || '\0' == type[0];
  s->untyped = seeded && none;
  s->type = strdup(none ? "application/octet-stream" : type);
  s->etag = NULL;
  s->digest = NULL == digest ? NULL : strdup(digest);
  return s;
}

// The strong etag (the first half of the SHA-256, in hex) and the digest.
static StoredSlot* tagged(StoredSlot* s) {
  if (NULL != s->etag) return s;
  Sha2* h = sha2_new("sha-256");
  sha2_update(h, s->data, s->len);
  uint8_t sum[64];
  sha2_finish(h, sum);
  if (NULL == s->digest) {
    char* b64 = base64_encode(sum, 32);
    size_t n = strlen(b64) + 16;
    s->digest = (char*)malloc(n);
    snprintf(s->digest, n, "sha-256=:%s:", b64);
    free(b64);
  }
  s->etag = (char*)malloc(35);
  s->etag[0] = '"';
  for (int i = 0; i < 16; i++) snprintf(s->etag + 1 + 2 * i, 3, "%02x", sum[i]);
  s->etag[33] = '"';
  s->etag[34] = '\0';
  return s;
}

static voxgig_value* describe_slot(StoredSlot* s) {
  return cmap(3, "size", v_num((double)s->len), "type", v_str(s->type), "etag", v_str(s->etag));
}

// `binary: { <entity>: { <id>: { <slot>: content | { data, type, digest } } } }`:
// content is a string (its bytes) or a list of byte values; the unnamed slot
// is seeded as `$body`. A seeded digest is answered as given.
static void seed_slots(TestState* ts, voxgig_value* seeds) {
  if (!voxgig_is_map(seeds)) return;
  voxgig_map* em = voxgig_as_map(seeds);
  for (size_t e = 0; e < em->len; e++) {
    if (!voxgig_is_map(em->entries[e].value)) continue;
    voxgig_map* im = voxgig_as_map(em->entries[e].value);
    for (size_t i = 0; i < im->len; i++) {
      if (!voxgig_is_map(im->entries[i].value)) continue;
      voxgig_map* sm = voxgig_as_map(im->entries[i].value);
      for (size_t k = 0; k < sm->len; k++) {
        voxgig_value* seed = sm->entries[k].value;
        const char* type = NULL;
        const char* digest = NULL;
        if (voxgig_is_map(seed)) {
          type = get_str(seed, "type");
          digest = get_str(seed, "digest");
          seed = getp(seed, "data");
        }
        uint8_t* data = NULL;
        size_t len = 0;
        if (voxgig_is_string(seed)) {
          len = voxgig_string_len(seed);
          data = (uint8_t*)dup_n(voxgig_as_string(seed), len);
        } else if (voxgig_is_list(seed)) {
          voxgig_list* bl = voxgig_as_list(seed);
          data = (uint8_t*)malloc(bl->len + 1);
          for (size_t b = 0; b < bl->len; b++) data[len++] = (uint8_t)to_int(bl->items[b]);
        }
        const char* slot = 0 == strcmp(sm->entries[k].key, "$body") ? "" : sm->entries[k].key;
        slot_put(ts, em->entries[e].key, im->entries[i].key, slot, data, len, type, digest, true);
        free(data);
      }
    }
  }
}

typedef enum { SLOT_NONE, SLOT_READ, SLOT_WRITE, SLOT_PARTS } SlotKind;

static bool side_binary(voxgig_value* side, const char* kind) {
  bool binary = false;
  return v_str_eq(getp(side, "kind"), kind) && get_bool(side, "binary", &binary) && binary;
}

// Whether the entity answers its own bytes: an unnamed load point whose
// response is raw and binary.
static bool unnamed_read(voxgig_value* config, const char* entname) {
  const char* lpath[6] = {"entity", entname, "op", "load", "points", NULL};
  voxgig_value* points = getpath_c(config, lpath);
  voxgig_list* pl = voxgig_is_list(points) ? voxgig_as_list(points) : NULL;
  for (size_t i = 0; NULL != pl && i < pl->len; i++) {
    if (side_binary(getp(pl->items[i], "response"), "raw") && NULL == action_of(pl->items[i])) {
      return true;
    }
  }
  return false;
}

// What a point moves: bytes out of a slot, bytes into one, or a multipart
// body whose binary fields each fill a slot. A raw binary body is a slot
// write only when the slot is named, or is the entity's own bytes; any
// other is the plain operation's body, not kept.
static SlotKind slot_kind(voxgig_value* config, const char* entname, voxgig_value* point,
                          const char* opname) {
  bool writes = 0 == strcmp(opname, "create") || 0 == strcmp(opname, "update") ||
    0 == strcmp(opname, "patch");
  if (0 == strcmp(opname, "load") && side_binary(getp(point, "response"), "raw")) return SLOT_READ;
  voxgig_value* body = getp(point, "body");
  if (writes && side_binary(body, "raw") &&
      (NULL != action_of(point) || unnamed_read(config, entname))) {
    return SLOT_WRITE;
  }
  if (writes && v_str_eq(getp(body, "kind"), "multipart")) {
    voxgig_value* fields = getp(body, "fields");
    if (voxgig_is_list(fields)) {
      voxgig_list* fl = voxgig_as_list(fields);
      for (size_t i = 0; i < fl->len; i++) {
        bool binary = false;
        if (get_bool(fl->items[i], "binary", &binary) && binary) return SLOT_PARTS;
      }
    }
  }
  return SLOT_NONE;
}

// The whole request body, as the server reads it: a string's bytes, or a
// body function's chunks. Malloc'd.
static uint8_t* body_bytes(voxgig_value* body, size_t* len) {
  *len = 0;
  if (voxgig_is_string(body)) {
    *len = voxgig_string_len(body);
    return (uint8_t*)dup_n(voxgig_as_string(body), *len);
  }
  uint8_t* out = (uint8_t*)malloc(1);
  if (!voxgig_is_func(body)) return out;
  for (;;) {
    v_scope* step = scope_step();
    voxgig_value* chunk = call_vfn(body, v_noval());
    size_t n = voxgig_is_string(chunk) ? voxgig_string_len(chunk) : 0;
    if (0 < n) {
      out = (uint8_t*)realloc(out, *len + n + 1);
      memcpy(out + *len, voxgig_as_string(chunk), n);
      *len += n;
    }
    scope_close(step);
    if (0 == n) break;
  }
  return out;
}

static const char* find_bytes(const char* hay, size_t n, const char* needle, size_t m) {
  for (size_t i = 0; m <= n && i <= n - m; i++) {
    if (0 == memcmp(hay + i, needle, m)) return hay + i;
  }
  return NULL;
}

static char* trimmed(const char* s) {
  while (ascii_space((unsigned char)*s)) s++;
  size_t n = strlen(s);
  while (0 < n && ascii_space((unsigned char)s[n - 1])) n--;
  return dup_n(s, n);
}

// Whether a comma list of etags holds the tag: strongly, or ignoring W/.
static bool etag_in(const char* list, const char* etag, bool weak) {
  const char* want = weak && 0 == strncmp(etag, "W/", 2) ? etag + 2 : etag;
  for (const char* p = list; '\0' != *p;) {
    size_t n = strcspn(p, ",");
    char* raw = dup_n(p, n);
    char* tag = trimmed(raw);
    free(raw);
    const char* got = weak && 0 == strncmp(tag, "W/", 2) ? tag + 2 : tag;
    bool same = 0 == strcmp(got, want);
    free(tag);
    if (same) return true;
    p += n;
    if (',' == *p) p++;
  }
  return false;
}

// The 412 or 304 a request's conditions call for (RFC 9110 13.2.2), or 0.
static int precondition(StoredSlot* s, voxgig_value* headers, bool read) {
  char* if_match = trimmed(response_header(headers, "if-match"));
  int out = 0;
  if ('\0' != if_match[0] &&
      (NULL == s || (0 != strcmp(if_match, "*") && !etag_in(if_match, s->etag, false)))) {
    out = 412;
  }
  free(if_match);
  if (0 != out) return out;
  char* if_none = trimmed(response_header(headers, "if-none-match"));
  if ('\0' != if_none[0] && NULL != s &&
      (0 == strcmp(if_none, "*") || etag_in(if_none, s->etag, true))) {
    out = read ? 304 : 412;
  }
  free(if_none);
  return out;
}

// Digits only, and no larger than a size can be: -1 for anything else.
static int64_t digits(const char* s, size_t n) {
  if (0 == n || 18 < n) return -1;
  int64_t v = 0;
  for (size_t i = 0; i < n; i++) {
    if (!ascii_digit((unsigned char)s[i])) return -1;
    v = v * 10 + (s[i] - '0');
  }
  return v;
}

// One range of `bytes=a-b`, `bytes=a-` or `bytes=-n`: 1 with the range, -1
// when it cannot be satisfied, 0 when it is ignored and the whole answers.
static int range_of(const char* header, size_t size, size_t* start, size_t* end) {
  const char* p = header;
  while (ascii_space((unsigned char)*p)) p++;
  if (0 != ascii_ncasecmp(p, "bytes", 5)) return 0;
  p += 5;
  while (ascii_space((unsigned char)*p)) p++;
  if ('=' != *p) return 0;
  p++;
  while (ascii_space((unsigned char)*p)) p++;
  size_t an = strspn(p, "0123456789");
  const char* a = p;
  p += an;
  while (ascii_space((unsigned char)*p)) p++;
  if ('-' != *p) return 0;
  p++;
  while (ascii_space((unsigned char)*p)) p++;
  size_t bn = strspn(p, "0123456789");
  const char* b = p;
  p += bn;
  while (ascii_space((unsigned char)*p)) p++;
  if ('\0' != *p || (0 == an && 0 == bn)) return 0;
  if (0 == an) {
    int64_t last = digits(b, bn);
    if (last < 0) return 0;
    if (0 == last || 0 == size) return -1;
    *start = (size_t)last < size ? size - (size_t)last : 0;
    *end = size - 1;
    return 1;
  }
  int64_t from = digits(a, an);
  int64_t to = 0 == bn ? (int64_t)size - 1 : digits(b, bn);
  if (from < 0 || (0 < bn && to < 0)) return 0;
  if ((int64_t)size <= from) return -1;
  if (to < from) return 0;
  *start = (size_t)from;
  *end = (size_t)(to < (int64_t)size - 1 ? to : (int64_t)size - 1);
  return 1;
}

// An upload's Repr-Digest in SHA-256 or SHA-512, where it sends one, must
// match what arrived.
static bool digest_holds(const char* header, const uint8_t* data, size_t len) {
  static const char* ALGS[] = { "sha-256", "sha-512", NULL };
  for (size_t a = 0; NULL != ALGS[a]; a++) {
    size_t an = strlen(ALGS[a]);
    for (const char* p = header; '\0' != *p; p++) {
      if ((p == header || ',' == p[-1] || ascii_space((unsigned char)p[-1])) &&
          0 == ascii_ncasecmp(p, ALGS[a], an)) {
        const char* q = p + an;
        while (ascii_space((unsigned char)*q)) q++;
        if ('=' != *q) continue;
        q++;
        while (ascii_space((unsigned char)*q)) q++;
        if (':' != *q) continue;
        q++;
        size_t vn = strcspn(q, ":");
        char* want = sha2_base64(ALGS[a], data, len);
        bool same = strlen(want) == vn && 0 == strncmp(want, q, vn);
        free(want);
        return same;
      }
    }
  }
  return true;
}

typedef struct {
  uint8_t* data;
  size_t len;
  size_t at;
} SlotStream;

static voxgig_value* slot_next(void* ud, voxgig_value* arg) {
  SlotStream* st = (SlotStream*)ud;
  if (v_str_eq(arg, "cancel") || st->len <= st->at) {
    st->at = st->len;
    return voxgig_new_undef();
  }
  size_t n = st->len - st->at < SLOT_CHUNK ? st->len - st->at : SLOT_CHUNK;
  voxgig_value* out = voxgig_new_string_n((const char*)st->data + st->at, n);
  st->at += n;
  return out;
}

static void slot_stream_free(void* ud) {
  free(((SlotStream*)ud)->data);
  free(ud);
}

// An answer of bytes: a stream in chunks, as a streaming transport gives
// one, and the whole as the body.
static voxgig_value* bytes_answer(int64_t status, const char* text, voxgig_value* headers,
                                  const uint8_t* data, size_t len) {
  voxgig_value* out = cmap(4, "status", v_num((double)status), "statusText", v_str(text),
    "headers", headers, "json", json_thunk(v_undef()));
  if (NULL != data) {
    SlotStream* st = (SlotStream*)calloc(1, sizeof(SlotStream));
    st->data = (uint8_t*)dup_n(data, len);
    st->len = len;
    setp(out, "body", voxgig_new_string_n((const char*)data, len));
    setp(out, "stream", v_closure(slot_next, st, slot_stream_free));
  }
  return out;
}

static void explain_slot(Context* ctx, StoredSlot* s) {
  Control* c = ctx->ctrl;
  if (!control_has_explain(c)) return;
  voxgig_value* test = getp(c->explain, "test");
  if (!voxgig_is_map(test)) {
    test = v_map();
    setp(c->explain, "test", test);
  }
  setp(test, "slot", describe_slot(s));
}

static voxgig_value* not_found(Context* ctx) {
  voxgig_value* r = respond(ctx, 404, v_undef());
  setp(r, "statusText", v_str("Not found"));
  return r;
}

static const char* id_text(voxgig_value* id, char* buf, size_t cap) {
  if (voxgig_is_string(id)) return voxgig_as_string(id);
  snprintf(buf, cap, "%lld", (long long)to_int(id));
  return buf;
}

// The record a slot point names by its path parameters. A point with none
// names the entity's one record: the first by key, where more are held.
static voxgig_value* slot_record(Context* ctx, voxgig_value* entmap) {
  voxgig_list* names = voxgig_as_list(path_params(ctx->point));
  voxgig_value* args = v_map();
  for (size_t i = 0; i < names->len; i++) {
    const char* name = voxgig_as_string(names->items[i]);
    setp(args, name, param_value(ctx, ctx->point, name));
  }
  voxgig_value* ent = NULL;
  if (0 == names->len) {
    voxgig_strvec keys = voxgig_keysof(entmap);
    ent = 0 < keys.len ? getp(entmap, keys.data[0]) : NULL;
    voxgig_strvec_free(&keys);
  } else {
    ent = voxgig_getelem(matching(ctx, entmap, args), v_int(0), NULL);
  }
  if (!voxgig_is_map(ent)) return NULL;
  voxgig_delprop(ent, v_str("$KEY"));
  return ent;
}

// A slot with no type, or with one that its read does not declare, is answered
// as the type that the read declares.
static const char* answered_type(Context* ctx, StoredSlot* s) {
  const char* media = get_str(getp(ctx->point, "response"), "media");
  char type[128];
  transfer_essence(s->type, type, sizeof(type));
  bool undeclared = s->untyped || !transfer_declared_type(ctx->point, type);
  return undeclared && NULL != media && '\0' != media[0] ? media : s->type;
}

static voxgig_value* slot_answer(TestState* ts, Context* ctx, voxgig_value* entmap,
                                 voxgig_value* fetchdef, SlotKind way) {
  voxgig_value* ent = slot_record(ctx, entmap);
  if (NULL == ent) return not_found(ctx);
  char idbuf[32];
  const char* id = id_text(getp(ent, "id"), idbuf, sizeof(idbuf));
  const char* slot = action_of(ctx->point);
  if (NULL == slot) slot = "";
  voxgig_value* headers = getp(fetchdef, "headers");
  StoredSlot* stored = slot_find(ts, ctx->op->entity, id, slot);
  if (NULL != stored) tagged(stored);

  if (SLOT_WRITE == way) {
    size_t len = 0;
    uint8_t* data = body_bytes(getp(fetchdef, "body"), &len);
    voxgig_value* answer = NULL;
    if (0 != precondition(stored, headers, false)) {
      answer = respond(ctx, 412, v_undef());
      setp(answer, "statusText", v_str("Precondition Failed"));
    } else if (!digest_holds(response_header(headers, "repr-digest"), data, len)) {
      answer = respond(ctx, 400, v_undef());
      setp(answer, "statusText", v_str("Digest Mismatch"));
    } else {
      char* type = trimmed(response_header(headers, "content-type"));
      stored = tagged(slot_put(ts, ctx->op->entity, id, slot, data, len, type, NULL, false));
      free(type);
      explain_slot(ctx, stored);
      answer = respond(ctx, 200, voxgig_clone(ent));
      setp(answer, "headers", cmap(1, "etag", v_str(stored->etag)));
    }
    free(data);
    return answer;
  }

  if (NULL == stored) return not_found(ctx);
  explain_slot(ctx, stored);

  int failed = precondition(stored, headers, true);
  if (412 == failed) return bytes_answer(412, "Precondition Failed", v_map(), NULL, 0);
  if (304 == failed) {
    return bytes_answer(304, "Not Modified", cmap(1, "etag", v_str(stored->etag)), NULL, 0);
  }

  char* if_range = trimmed(response_header(headers, "if-range"));
  size_t start = 0, end = 0;
  int ranged = '\0' == if_range[0] || 0 == strcmp(if_range, stored->etag)
    ? range_of(response_header(headers, "range"), stored->len, &start, &end) : 0;
  free(if_range);

  char text[64];
  if (ranged < 0) {
    snprintf(text, sizeof(text), "bytes */%zu", stored->len);
    return bytes_answer(416, "Range Not Satisfiable", cmap(1, "content-range", v_str(text)),
      NULL, 0);
  }
  voxgig_value* tags = cmap(4, "etag", v_str(stored->etag), "accept-ranges", v_str("bytes"),
    "repr-digest", v_str(stored->digest), "content-type", v_str(answered_type(ctx, stored)));
  if (0 < ranged) {
    snprintf(text, sizeof(text), "%zu", end - start + 1);
    setp(tags, "content-length", v_str(text));
    snprintf(text, sizeof(text), "bytes %zu-%zu/%zu", start, end, stored->len);
    setp(tags, "content-range", v_str(text));
    return bytes_answer(206, "Partial Content", tags, stored->data + start, end - start + 1);
  }
  snprintf(text, sizeof(text), "%zu", stored->len);
  setp(tags, "content-length", v_str(text));
  return bytes_answer(200, "OK", tags, stored->data, stored->len);
}

// A multipart write fills a slot per binary field, named for the field: a
// list field keeps its last part.
static bool parts_stored(TestState* ts, Context* ctx, const char* id, voxgig_value* fetchdef) {
  voxgig_value* headers = getp(fetchdef, "headers");
  const char* type = response_header(headers, "content-type");
  const char* b = strstr(type, "boundary=");
  if (NULL == b) return false;
  b += 9;
  bool quoted = '"' == *b;
  if (quoted) b++;
  size_t bn = strcspn(b, quoted ? "\"" : "; \t");
  char* delim = (char*)malloc(bn + 3);
  snprintf(delim, bn + 3, "--%.*s", (int)bn, b);
  size_t dn = strlen(delim);

  size_t len = 0;
  uint8_t* raw = body_bytes(getp(fetchdef, "body"), &len);
  const char* text = (const char*)raw;
  voxgig_value* fields = getp(getp(ctx->point, "body"), "fields");
  bool ok = false;

  const char* at = find_bytes(text, len, delim, dn);
  while (NULL != at) {
    const char* start = at + dn;
    size_t left = len - (size_t)(start - text);
    if (2 <= left && 0 == strncmp(start, "--", 2)) {
      ok = true;
      break;
    }
    if (left < 2) break;
    const char* part = start + 2;
    size_t pleft = len - (size_t)(part - text);
    char* close = (char*)malloc(dn + 3);
    snprintf(close, dn + 3, "\r\n%s", delim);
    const char* next = find_bytes(part, pleft, close, dn + 2);
    free(close);
    if (NULL == next) break;
    const char* split = find_bytes(part, (size_t)(next - part), "\r\n\r\n", 4);
    if (NULL == split) break;
    char* head = dup_n(part, (size_t)(split - part));
    char* lower = strdup(head);
    for (char* c = lower; *c; c++) *c = (char)ascii_lower((unsigned char)*c);
    char* name = NULL;
    char* ptype = NULL;
    const char* disp = strstr(lower, "content-disposition:");
    if (NULL != disp) {
      const char* nm = strstr(head + (disp - lower), "name=\"");
      while (NULL != nm && nm > head && ('_' == nm[-1] || ascii_alnum((unsigned char)nm[-1]))) {
        nm = strstr(nm + 1, "name=\"");
      }
      if (NULL != nm) name = dup_n(nm + 6, strcspn(nm + 6, "\""));
    }
    const char* ct = strstr(lower, "content-type:");
    if (NULL != ct) {
      const char* v = head + (ct - lower) + 13;
      char* line = dup_n(v, strcspn(v, "\r\n"));
      ptype = trimmed(line);
      free(line);
    }
    if (NULL != name && voxgig_is_list(fields)) {
      voxgig_list* fl = voxgig_as_list(fields);
      for (size_t i = 0; i < fl->len; i++) {
        bool binary = false;
        if (v_str_eq(getp(fl->items[i], "name"), name) &&
            get_bool(fl->items[i], "binary", &binary) && binary) {
          const uint8_t* from = (const uint8_t*)split + 4;
          tagged(slot_put(ts, ctx->op->entity, id, name, from, (size_t)((const uint8_t*)next - from),
            ptype, NULL, false));
        }
      }
    }
    free(name);
    free(ptype);
    free(head);
    free(lower);
    at = next + 2;
  }
  free(delim);
  free(raw);
  return ok;
}

static voxgig_value* parts_answer(TestState* ts, Context* ctx, voxgig_value* ent,
                                  voxgig_value* fetchdef, voxgig_value* answer) {
  char idbuf[32];
  if (!parts_stored(ts, ctx, id_text(getp(ent, "id"), idbuf, sizeof(idbuf)), fetchdef)) {
    voxgig_value* r = respond(ctx, 400, v_undef());
    setp(r, "statusText", v_str("Bad Request"));
    return r;
  }
  return answer;
}

static voxgig_value* test_fetch(TestState* ts, Context* ctx, const char* fullurl,
                                voxgig_value* fetchdef, PNError** err) {
  (void)fullurl;
  *err = NULL;

  Operation* op = ctx->op;
  // A record created for an entity nothing seeded is kept for the next call.
  voxgig_value* entmap = getp(ts->entity, op->entity);
  if (!voxgig_is_map(entmap)) {
    entmap = v_map();
    setp(ts->entity, op->entity, entmap);
  }

  const char* opname = op->name;
  SlotKind slotkind = slot_kind(ctx->config, op->entity, ctx->point, opname);
  if (SLOT_READ == slotkind || SLOT_WRITE == slotkind) {
    return slot_answer(ts, ctx, entmap, fetchdef, slotkind);
  }

  if (strcmp(opname, "load") == 0) {
    voxgig_value* found = matching(ctx, entmap, ctx->reqmatch);
    voxgig_value* ent = voxgig_getelem(found, v_int(0), NULL);
    if (v_is_noval(ent) || v_is_null(ent)) {
      voxgig_value* r = respond(ctx, 404, v_undef());
      setp(r, "statusText", v_str("Not found"));
      return r;
    }
    voxgig_delprop(ent, v_str("$KEY"));
    return respond(ctx, 200, voxgig_clone(ent));
  }

  if (strcmp(opname, "list") == 0) {
    voxgig_value* found = matching(ctx, entmap, ctx->reqmatch);
    if (v_is_noval(found) || v_is_null(found)) {
      voxgig_value* r = respond(ctx, 404, v_undef());
      setp(r, "statusText", v_str("Not found"));
      return r;
    }
    if (voxgig_is_list(found)) {
      voxgig_list* l = voxgig_as_list(found);
      for (size_t i = 0; i < l->len; i++) {
        voxgig_delprop(l->items[i], v_str("$KEY"));
      }
    }
    return respond(ctx, 200, voxgig_clone(found));
  }

  if (strcmp(opname, "update") == 0 || strcmp(opname, "patch") == 0) {
    voxgig_value* reqdata = ctx->reqdata;
    voxgig_value* rec = voxgig_is_map(reqdata) ? record(ctx) : v_map();
    voxgig_value* found = matching(ctx, entmap, rec);
    voxgig_value* ent = voxgig_getelem(found, v_int(0), NULL);
    if (v_is_noval(ent) || v_is_null(ent)) {
      // update miss: 404, never another record
      voxgig_value* r = respond(ctx, 404, v_undef());
      setp(r, "statusText", v_str("Not found"));
      return r;
    }
    if (voxgig_is_map(ent) && voxgig_is_map(reqdata)) {
      ent = take_over(ent, rec);
    }
    voxgig_delprop(ent, v_str("$KEY"));
    voxgig_value* answer = respond(ctx, 200, voxgig_clone(ent));
    return SLOT_PARTS == slotkind ? parts_answer(ts, ctx, ent, fetchdef, answer) : answer;
  }

  if (strcmp(opname, "remove") == 0) {
    voxgig_value* found = matching(ctx, entmap, ctx->reqmatch);
    voxgig_value* ent = voxgig_getelem(found, v_int(0), NULL);
    // Remove only the first matched entity; a miss succeeds as a no-op. An
    // action has an endpoint of its own, which leaves the record.
    if (voxgig_is_map(ent) && NULL == action_of(ctx->point)) {
      voxgig_value* id = getp(ent, "id");
      voxgig_delprop(entmap, id);
    }
    return respond(ctx, 200, v_undef());
  }

  if (strcmp(opname, "create") == 0) {
    (void)build_args(ctx, ctx->reqdata);
    voxgig_value* id = param_value(ctx, ctx->point, "id");
    if (v_is_noval(id) || v_is_null(id)) {
      int64_t r0 = rand_int(0x10000);
      int64_t r1 = rand_int(0x10000);
      int64_t r2 = rand_int(0x10000);
      int64_t r3 = rand_int(0x10000);
      char buf[32];
      snprintf(buf, sizeof(buf), "%04x%04x%04x%04x", (unsigned)r0, (unsigned)r1,
               (unsigned)r2, (unsigned)r3);
      id = v_str(buf);
    }

    voxgig_value* ent = record(ctx);
    if (voxgig_is_map(ent)) {
      voxgig_value* stored = NULL == action_of(ctx->point) ? NULL : voxgig_getprop(entmap, id, NULL);
      if (voxgig_is_map(stored)) ent = take_over(stored, ent);
      setp(ent, "id", id);
      voxgig_list* own = voxgig_as_list(own_id_fields(ctx->config, op->entity));
      for (size_t i = 0; i < own->len; i++) {
        const char* id_field = voxgig_as_string(own->items[i]);
        voxgig_value* had = getp(ent, id_field);
        if (v_is_noval(had) || v_is_null(had)) setp(ent, id_field, v_share(id));
      }
      voxgig_setprop(entmap, id, ent);
      voxgig_delprop(ent, v_str("$KEY"));
      voxgig_value* answer = respond(ctx, 200, voxgig_clone(ent));
      return SLOT_PARTS == slotkind ? parts_answer(ts, ctx, ent, fetchdef, answer) : answer;
    }
    return respond(ctx, 200, ent);
  }

  voxgig_value* r = respond(ctx, 404, v_undef());
  setp(r, "statusText", v_str("Unknown operation"));
  return r;
}

// ---- transport wiring -----------------------------------------------------

static voxgig_value* test_transport_fn(Fetcher* self, Context* ctx, const char* url,
                                       voxgig_value* fetchdef, PNError** err) {
  TestState* ts = (TestState*)self->state;
  return test_fetch(ts, ctx, url, fetchdef, err);
}

// make_netsim: simulated network conditions over the mock transport. Latency
// (fixed or {min,max}), a budget of first-N failures (`failTimes` ->
// `failStatus`), first-N connection errors (`errorTimes`), or a hard
// `offline` outage. Counter-driven, so simulations are deterministic.
typedef struct {
  voxgig_value* net;
  Fetcher* inner;
  int64_t calls;
  TransferFaults* faults;
} TestNetsimState;

static int64_t test_pick_latency(voxgig_value* net) {
  voxgig_value* l = getp(net, "latency");
  if (v_is_noval(l) || v_is_null(l)) {
    return 0;
  }
  if (voxgig_is_map(l)) {
    int64_t min = fopt_int(l, "min", 0);
    int64_t max = fopt_int(l, "max", min);
    if (max <= min) {
      return min;
    }
    return min + ((max - min) >> 1);
  }
  int64_t v = fopt_int(net, "latency", 0);
  return v > 0 ? v : 0;
}

static voxgig_value* test_netsim_fn(Fetcher* self, Context* ctx, const char* url,
                                    voxgig_value* fetchdef, PNError** err) {
  TestNetsimState* st = (TestNetsimState*)self->state;
  voxgig_value* net = st->net;
  *err = NULL;

  int64_t call = ++st->calls;

  if (fopt_bool(net, "offline", false)) {
    if (fwait(net, fetchdef, test_pick_latency(net))) {
      *err = context_make_error(ctx, "request_aborted", "request aborted");
      return NULL;
    }
    char msg[640];
    snprintf(msg, sizeof(msg), "Simulated network offline (URL was: \"%s\")", url);
    *err = context_make_error(ctx, "netsim_offline", msg);
    return NULL;
  }
  if (call <= fopt_int(net, "errorTimes", 0)) {
    if (fwait(net, fetchdef, test_pick_latency(net))) {
      *err = context_make_error(ctx, "request_aborted", "request aborted");
      return NULL;
    }
    char msg[128];
    snprintf(msg, sizeof(msg), "Simulated connection error (call %lld)", (long long)call);
    *err = context_make_error(ctx, "netsim_conn", msg);
    return NULL;
  }
  if (call <= fopt_int(net, "failTimes", 0)) {
    if (fwait(net, fetchdef, test_pick_latency(net))) {
      *err = context_make_error(ctx, "request_aborted", "request aborted");
      return NULL;
    }
    int64_t status = fopt_int(net, "failStatus", 503);
    return cmap(5, "status", v_num((double)status), "statusText",
                v_str("Simulated Failure"), "body", clist(1, v_str("not-used")), "json",
                json_thunk(v_undef()), "headers", v_map());
  }
  if (fwait(net, fetchdef, test_pick_latency(net))) {
    *err = context_make_error(ctx, "request_aborted", "request aborted");
    return NULL;
  }
  voxgig_value* res = fetcher_call(st->inner, ctx, url, fetchdef, err);
  return NULL == *err ? transfer_faults_apply(st->faults, ctx, res, fetchdef) : res;
}

// ---- fixture id normalisation (walk callback) -----------------------------

static void fix_id(voxgig_value* key, voxgig_value* val, voxgig_value* path, voxgig_value* config) {
  setp(val, "id", v_str(voxgig_as_string(key)));
  voxgig_value* entname = voxgig_getelem(path, v_int(0), NULL);
  if (!voxgig_is_string(entname)) return;
  const char* declared = declared_id_field(config, voxgig_as_string(entname));
  voxgig_list* own = voxgig_as_list(own_id_fields(config, voxgig_as_string(entname)));
  for (size_t i = 0; i < own->len; i++) {
    const char* id_field = voxgig_as_string(own->items[i]);
    voxgig_value* had = getp(val, id_field);
    // A seed that says what its route's parameter holds keeps it.
    bool given = !v_is_noval(had) && !v_is_null(had);
    if (given && (NULL == declared || 0 != strcmp(declared, id_field))) continue;
    setp(val, id_field, v_str(voxgig_as_string(key)));
  }
}

static voxgig_value* fix_ids(voxgig_value* key, voxgig_value* val, voxgig_value* parent,
                             voxgig_value* path, void* ud) {
  (void)parent;
  if (2 == voxgig_size(path) && voxgig_is_map(val) && voxgig_is_string(key)) {
    v_scope* step = scope_step();
    fix_id(key, val, path, (voxgig_value*)ud);
    scope_close(step);
  }
  return v_keep(val);
}

// ---- feature vtable -------------------------------------------------------

typedef struct {
  Feature base;
  const char* name;
  bool active;
  voxgig_value* add_opts;
  voxgig_value* options;
  TestState* state;
} TestFeature;

static const char* test_name(Feature* f) { return ((TestFeature*)f)->name; }
static bool test_active(Feature* f) { return ((TestFeature*)f)->active; }
static voxgig_value* test_add_options(Feature* f) { return ((TestFeature*)f)->add_opts; }

static void test_init(Feature* f, Context* ctx, voxgig_value* options) {
  TestFeature* tf = (TestFeature*)f;
  tf->options = options;

  voxgig_value* entity = to_map(getp(options, "entity"));
  if (!voxgig_is_map(entity)) entity = v_map();

  if (ctx->client) {
    free(ctx->client->mode);
    ctx->client->mode = strdup("test");
  }

  // Ensure entity ids are correct.
  voxgig_walk(entity, fix_ids, NULL, VOXGIG_MAXDEPTH, ctx->config);

  TestState* ts = (TestState*)v_defer(calloc(1, sizeof(TestState)), state_free);
  ts->entity = entity;
  seed_slots(ts, getp(options, "binary"));
  tf->state = ts;
  Fetcher* test_fetcher = fetcher_new(test_transport_fn, ts);

  // Optional network behaviour simulation over the mock transport. Enabled
  // per test via test_sdk({"net": ...}, ...). When `net` is absent the mock
  // behaves exactly as before (no wrapping).
  voxgig_value* net = to_map(getp(options, "net"));
  Utility* util = context_util(ctx);
  if (v_is_noval(net)) {
    util->fetcher = test_fetcher;
  } else {
    TestNetsimState* ns = (TestNetsimState*)v_defer(calloc(1, sizeof(TestNetsimState)), free);
    ns->net = net;
    ns->inner = test_fetcher;
    ns->calls = 0;
    ns->faults = transfer_faults_new(getp(net, "body"), net);
    util->fetcher = fetcher_new(test_netsim_fn, ns);
  }
}

static void test_hook(Feature* f, const char* name, Context* ctx) {
  (void)f; (void)name; (void)ctx;
}

// Slots described, never their bytes: `{ slots: { entity: { id: { slot:
// { size, type, etag } } } } }`. The unnamed slot is described as `$body`,
// as it is seeded: a map holds no empty key.
static voxgig_value* test_track(Feature* f) {
  TestState* ts = ((TestFeature*)f)->state;
  voxgig_value* out = v_map();
  for (size_t i = 0; NULL != ts && i < ts->nslots; i++) {
    StoredSlot* s = tagged(&ts->slots[i]);
    voxgig_value* ent = getp(out, s->entity);
    if (!voxgig_is_map(ent)) {
      ent = v_map();
      setp(out, s->entity, ent);
    }
    voxgig_value* rec = getp(ent, s->id);
    if (!voxgig_is_map(rec)) {
      rec = v_map();
      setp(ent, s->id, rec);
    }
    setp(rec, '\0' == s->slot[0] ? "$body" : s->slot, describe_slot(s));
  }
  return v_handed(cmap(1, "slots", out));
}

static TestFeature* test_feature_of(ProjectNameSDK* client) {
  for (size_t i = 0; NULL != client && i < client->features_len; i++) {
    Feature* f = client->features[i];
    if (0 == strcmp(f->vt->name(f), "test")) return (TestFeature*)f;
  }
  return NULL;
}

voxgig_value* test_slots(ProjectNameSDK* client) {
  TestFeature* tf = test_feature_of(client);
  v_scope* scope = scope_open();
  return scope_out(scope, NULL == tf ? v_noval() : getp(feature_track((Feature*)tf), "slots"),
    NULL);
}

void test_seed_slots(ProjectNameSDK* client, voxgig_value* seeds) {
  TestFeature* tf = test_feature_of(client);
  if (NULL == tf || NULL == tf->state) return;
  v_scope* scope = scope_open();
  seed_slots(tf->state, seeds);
  scope_close(scope);
}

static const FeatureVT TEST_VT = {
  test_name, test_active, test_add_options, test_init, test_hook, test_track,
};

Feature* feature_test_new(void) {
  TestFeature* tf = (TestFeature*)v_defer(calloc(1, sizeof(TestFeature)), free);
  tf->base.vt = &TEST_VT;
  tf->name = "test";
  tf->active = true; // matches rust new()
  tf->add_opts = NULL;
  tf->options = voxgig_new_undef();
  return (Feature*)tf;
}

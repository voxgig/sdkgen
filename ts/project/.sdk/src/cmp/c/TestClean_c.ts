import type {
  ModelEntity
} from '@voxgig/apidef'

import {
  cleanSkips,
  cmp,
  configDefinition,
  each,
  File,
  Content,
  entityCollection,
  targetFeatures,
  fact,
  codecsUsed, linkedSlotOptions,
} from '@voxgig/sdkgen'

import {
  KIT,
} from '@voxgig/apidef'


import { cIdent } from './utility_c'
import { cEntityName } from './Language_c'


// A custom action is not a vtable slot the sweep can call by name.
const CRUD = ['list', 'load', 'create', 'update', 'patch', 'remove']

const DIAGNOSTIC = ['log', 'debug', 'audit', 'telemetry', 'cost', 'metrics', 'clienttrack']


// The canary sweep (twin of TestClean_ts). C is statically typed, so the
// operation candidates the ts sweep finds by reflection are enumerated here
// at generation time, each with the path parameters its config points
// declare; the sweep still DRIVES them to find the first that completes.
// A second sweep does the same for a body of bytes.
const TestClean = cmp(function TestClean(props: any) {
  const { model } = props.ctx$
  const authFact = fact(model.main[KIT], 'auth')
  const { target } = props

  const Name = model.const.Name
  const ident = cIdent(model)

  const auth = {
    suppressed: authFact.suppressed,
    where: authFact.in,
    name: 'header' === authFact.in
      ? authFact.name.toLowerCase() : authFact.name,
    basic: authFact.basic,
  }

  const features = Object.keys(targetFeatures(model, target))
    .filter((name) => DIAGNOSTIC.includes(name))
    .sort()

  const configEntity = configDefinition(model, target.name).def.entity || {}

  const candidates: Candidate[] = []
  const entities = each(entityCollection(model)).filter((e: any) => false !== e.active)
  each(entities, (entity: ModelEntity) => {
    const evar = cEntityName(entity.name)
    const ops = Object.keys((entity as any).op || {})
      .filter((op) => CRUD.includes(op))
      .sort((a, b) => CRUD.indexOf(a) - CRUD.indexOf(b))
    for (const op of ops) {
      candidates.push({
        name: entity.name + '.' + op, fn: 'drive_' + evar + '_' + op, evar, op,
        params: pointParams(configEntity[entity.name]?.op?.[op]),
      })
    }
  })

  File({ name: 'clean_test.c' }, () => {
    Content(render({
      Name, ident, auth, features, candidates, handled: codecsUsed(model, linkedSlotOptions(model, target)).handle, skips: cleanSkips(model),
    }))
  })
})


type Candidate = { name: string, fn: string, evar: string, op: string, params: string[] }


// Every path parameter an operation's points declare, as the generated
// config carries them (points[].args.params[].name).
function pointParams(opdef: any): string[] {
  const names: string[] = []
  for (const point of opdef?.points || []) {
    for (const p of point?.args?.params || []) {
      if ('string' === typeof p?.name && !names.includes(p.name)) names.push(p.name)
    }
  }
  return names
}


function render(spec: {
  Name: string,
  ident: string,
  auth: { suppressed: boolean, where: string, name: string, basic: boolean },
  features: string[],
  candidates: Candidate[],
  handled: boolean,
  skips: { body: string, raw: string[], answer: string },
}): string {
  const { Name, ident, auth, features, candidates, handled, skips } = spec

  const capability = handled ? capabilityCode(Name, ident) : `// This SDK ships no binary handle: no slot moves bytes.
static void capability_sweep(void) {
  printf("clean: capability skipped, this SDK declares no binary slot\\n");
  printf("clean: capability swept 0 surface(s), 0 leak(s)\\n");
}

`

  const drivers = candidates.map((c) => 'list' === c.op
    ? `static PNError* ${c.fn}(${Name}SDK* sdk, voxgig_value* mtch, voxgig_value* ctrl, voxgig_value** out,
    voxgig_value** match) {
  PNError* err = NULL;
  Entity* e = ${ident}_${c.evar}(sdk, NULL);
  Entity** items = e->vt->list(e, mtch, ctrl, &err);
  if (match) *match = e->vt->matchv(e, NULL);
  if (err) return err;
  voxgig_value* list = v_list();
  for (size_t i = 0; items && items[i]; i++) {
    voxgig_list_push(voxgig_as_list(list), items[i]->vt->data(items[i], NULL));
  }
  *out = list;
  return NULL;
}
`
    : `static PNError* ${c.fn}(${Name}SDK* sdk, voxgig_value* mtch, voxgig_value* ctrl, voxgig_value** out,
    voxgig_value** match) {
  PNError* err = NULL;
  Entity* e = ${ident}_${c.evar}(sdk, NULL);
  Entity* r = e->vt->${c.op}(e, mtch, ctrl, &err);
  if (match) *match = e->vt->matchv(e, NULL);
  if (err) return err;
  *out = r ? r->vt->data(r, NULL) : v_undef();
  return NULL;
}
`).join('\n') + '\n' + candidates.map((c) =>
    `static voxgig_value* ${c.fn}_stream(${Name}SDK* sdk, voxgig_value* mtch, voxgig_value* callopts, PNError** err) {
  return ${c.evar}_stream(${ident}_${c.evar}(sdk, NULL), "${c.op}", mtch, callopts, err);
}
`).join('\n')

  const table = candidates.map((c) => `  { "${c.name}", ${c.fn}, ${c.fn}_stream, { ${
    c.params.map((p) => '"' + cstr(p) + '", ').join('')}NULL } },`).join('\n')

  return `// Generated canary sweep (see TestClean_c): no credential and no body of
// bytes leaves the SDK in any form, and the sweep can see either when clean
// is switched off.

#include "ctest.h"
#include "ascii.h"

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// Generated: the credential's wire placement is fixed when the SDK is built.
static const bool AUTH_SUPPRESSED = ${auth.suppressed};
static const char* AUTH_WHERE = "${cstr(auth.where)}";
static const char* AUTH_NAME = "${cstr(auth.name)}";

// The diagnostic features this SDK ships.
static const char* FEATURES[] = { ${features.map((f) => '"' + f + '"').join(', ')}${0 < features.length ? ', ' : ''}NULL };

static const char* CANARY_APIKEY = "CANARY-APIKEY-k9x2m7q4p1";
static const char* CANARY_SECRET = "CANARY-SECRET-w3e8r5t2y6";
static const char* CANARY_HEADER = "CANARY-HEADER-z1x4c7v0b3";
static const char* CANARY_VALUE = "CANARY-VALUE-n5m8b2v9c4";

static const char* MASK = "[redacted]";

// The marker a body of bytes carries.
static const char* CONTENT = "CANARY-CONTENT-b7n3v9x1c5";

// The marker a response of bytes carries, as the default transport hands
// such a body on: read into text, and marked unreadable.
static const char* RESPONSE = "CANARY-RESPONSE-k2m8q4w6z0";

// A secret that the SDK is never told of, which only its field's name gives away.
#define FIELD "CANARY-FIELD-h4g7j2k9l1"

// The sweep's own encoders: a leak of an encoded form must not hide behind
// the SDK's encoder.
static char* b64(const char* in) {
  static const char ALPHABET[] =
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  size_t n = strlen(in);
  char* out = (char*)malloc((n + 2) / 3 * 4 + 1);
  size_t o = 0;
  for (size_t i = 0; i < n; i += 3) {
    unsigned int v = (unsigned char)in[i] << 16;
    if (i + 1 < n) v |= (unsigned int)(unsigned char)in[i + 1] << 8;
    if (i + 2 < n) v |= (unsigned int)(unsigned char)in[i + 2];
    out[o++] = ALPHABET[(v >> 18) & 0x3f];
    out[o++] = ALPHABET[(v >> 12) & 0x3f];
    out[o++] = (i + 1 < n) ? ALPHABET[(v >> 6) & 0x3f] : '=';
    out[o++] = (i + 2 < n) ? ALPHABET[v & 0x3f] : '=';
  }
  out[o] = '\\0';
  return out;
}

static char* pct(const char* in) {
  size_t n = strlen(in);
  char* out = (char*)malloc(n * 3 + 1);
  size_t o = 0;
  for (size_t i = 0; i < n; i++) {
    unsigned char c = (unsigned char)in[i];
    if (ascii_alnum(c) || strchr("-_.!~*'()", c)) {
      out[o++] = (char)c;
    } else {
      o += (size_t)sprintf(out + o, "%%%02X", c);
    }
  }
  out[o] = '\\0';
  return out;
}

// Every other credential record holds a canary of its own, which the client
// registers by the record's secret flag, wherever the model moves it.
#define MAX_RECORDS 16
static const char* RECORD_IDS[MAX_RECORDS];
static char* RECORDS[MAX_RECORDS];
static size_t NRECORDS = 0;

static void build_records(void) {
  voxgig_value* filled = credential(CANARY_APIKEY, CANARY_SECRET, NULL);
  for (size_t i = 0; i < OPTION_COUNT && NRECORDS < MAX_RECORDS; i++) {
    const OptionEntry* e = &OPTION_ENTRIES[i];
    if (!e->active || !e->secret || option_lookup(filled, ct_setting_path(e->id), NULL)) continue;
    char bare[128];
    size_t n = 0;
    for (const char* c = e->id; '\\0' != *c && n + 1 < sizeof(bare); c++) {
      if (ascii_alnum((unsigned char)*c)) bare[n++] = *c;
    }
    bare[n] = '\\0';
    char* canary = (char*)malloc(n + 40);
    sprintf(canary, "CANARY-RECORD%zu-%s-q7w3e1", NRECORDS, bare);
    RECORD_IDS[NRECORDS] = e->id;
    RECORDS[NRECORDS++] = canary;
  }
}

// The same options with every other credential record's canary.
static voxgig_value* recorded(voxgig_value* opts) {
  for (size_t i = 0; i < NRECORDS; i++) {
    place(opts, ct_setting_path(RECORD_IDS[i]), v_str(RECORDS[i]), false);
  }
  return opts;
}

// Every form a canary can travel in.
static const char* FORMS[13 + 3 * MAX_RECORDS];
static size_t NFORMS = 0;

static void build_forms(void) {
  const char* canaries[4] = { CANARY_APIKEY, CANARY_SECRET, CANARY_HEADER, CANARY_VALUE };
  for (int i = 0; i < 4; i++) {
    FORMS[NFORMS++] = canaries[i];
    FORMS[NFORMS++] = b64(canaries[i]);
    FORMS[NFORMS++] = pct(canaries[i]);
  }
  char pair[256];
  snprintf(pair, sizeof(pair), "%s:%s", CANARY_APIKEY, CANARY_SECRET);
  FORMS[NFORMS++] = b64(pair);
  build_records();
  for (size_t i = 0; i < NRECORDS; i++) {
    FORMS[NFORMS++] = RECORDS[i];
    FORMS[NFORMS++] = b64(RECORDS[i]);
    FORMS[NFORMS++] = pct(RECORDS[i]);
  }
}

// A marker as bytes are copied: a list of byte values, hex, base64.
typedef struct {
  const char* text;
  char values[128];
  char hex[64];
  char hex_upper[64];
  char* b64;
} Marker;

static Marker CONTENT_FORMS;
static Marker RESPONSE_FORMS;
static Marker FIELD_FORMS;

static void build_marker(Marker* m, const char* text) {
  size_t n = strlen(text);
  size_t v = 0;
  m->text = text;
  for (size_t i = 0; i < n; i++) {
    unsigned int c = (unsigned char)text[i];
    v += (size_t)sprintf(m->values + v, i ? ",%u" : "%u", c);
    sprintf(m->hex + 2 * i, "%02x", c);
    sprintf(m->hex_upper + 2 * i, "%02X", c);
  }
  m->b64 = b64(text);
}

static void build_content_forms(void) {
  build_marker(&CONTENT_FORMS, CONTENT);
  build_marker(&RESPONSE_FORMS, RESPONSE);
  build_marker(&FIELD_FORMS, FIELD);
}

typedef struct {
  const char* name;
  char* text;
} Sink;

static Sink* SINKS = NULL;
static size_t NSINKS = 0;
static size_t CAPSINKS = 0;

static void push(const char* name, char* text) {
  if (NSINKS == CAPSINKS) {
    CAPSINKS = CAPSINKS ? CAPSINKS * 2 : 64;
    SINKS = (Sink*)realloc(SINKS, CAPSINKS * sizeof(Sink));
  }
  SINKS[NSINKS].name = name;
  SINKS[NSINKS].text = text ? text : strdup("");
  NSINKS++;
}

static void push_value(const char* name, voxgig_value* val) {
  push(name, voxgig_jsonify(val, NULL));
  push(name, voxgig_stringify(val, -1));
}

static void push_error(const char* name, PNError* err) {
  push(name, strdup(err->msg ? err->msg : ""));
  push(name, pn_error_str(err));
  push(name, voxgig_jsonify(err->spec, NULL));
  push(name, voxgig_jsonify(err->result, NULL));
}

// The name a capture files its records under.
static void* tag(const char* name) {
  return (void*)name;
}

static voxgig_value* capture_fn(void* ud, voxgig_value* arg) {
  push_value((const char*)ud, arg);
  return v_undef();
}

// Captures the serialised context from inside the pipeline: what a hook
// author would hand to a logger.
typedef struct {
  Feature base;
} CaptureFeature;

static const char* capture_name(Feature* f) { (void)f; return "capture"; }
static bool capture_active(Feature* f) { (void)f; return true; }
static voxgig_value* capture_add_options(Feature* f) { (void)f; return NULL; }
static void capture_init(Feature* f, Context* ctx, voxgig_value* options) {
  (void)f; (void)ctx; (void)options;
}
static void capture_hook(Feature* f, const char* name, Context* ctx) {
  (void)f;
  if (0 == strcmp(name, "PreRequest") || 0 == strcmp(name, "PreResponse") ||
      0 == strcmp(name, "PreUnexpected")) {
    push("ctx", context_str(ctx));
    push_value("ctx", context_to_value(ctx));
  }
}

static const FeatureVT CAPTURE_VT = {
  capture_name, capture_active, capture_add_options, capture_init, capture_hook, NULL,
};

// A feature that fails the operation from inside the pipeline, quoting the
// request it saw. A C hook has no error return, so it fails the result: an
// error make_error receives from a hook, not from the pipeline. For the same
// reason there is no variant failing in PreUnexpected: make_error has built
// and cleaned the error it returns before that hook runs.
static const char* throw_name(Feature* f) { (void)f; return "throwhook"; }
static void throw_hook(Feature* f, const char* name, Context* ctx) {
  (void)f;
  if (0 != strcmp(name, "PreResponse") || !ctx->result) return;
  char* spec = voxgig_jsonify(ctx->spec ? spec_to_value(ctx->spec) : v_undef(), NULL);
  char msg[4096];
  snprintf(msg, sizeof(msg), "hook saw %s", spec ? spec : "");
  ctx->result->err = context_make_error(ctx, "hook", msg);
}

static const FeatureVT THROW_VT = {
  throw_name, capture_active, capture_add_options, capture_init, throw_hook, NULL,
};

// A feature that refuses the operation with the SDK's own error, as rbac
// does, whose code quotes a registered value; it records the error
// PreUnexpected hands a hook.
static const char* deny_name(Feature* f) { (void)f; return "denyhook"; }
static void deny_hook(Feature* f, const char* name, Context* ctx) {
  (void)f;
  if (0 == strcmp(name, "PrePoint")) {
    char code[128];
    snprintf(code, sizeof(code), "denied:%s", CANARY_VALUE);
    ctx_out_set_point_err(ctx, context_make_error(ctx, code, "denied"));
  } else if (0 == strcmp(name, "PreUnexpected") && ctx->ctrl && ctx->ctrl->err) {
    push_error("error", ctx->ctrl->err);
  }
}

static const FeatureVT DENY_VT = {
  deny_name, capture_active, capture_add_options, capture_init, deny_hook, NULL,
};

// A stream that succeeds, so the pipeline's terminal step never runs. A C
// stream producer has no error channel, so no stream fails.
static voxgig_value* streamok_items(void* ud) {
  voxgig_value* data = (voxgig_value*)ud;
  voxgig_value* out = v_list();
  if (voxgig_is_list(data)) {
    voxgig_list* l = voxgig_as_list(data);
    for (size_t i = 0; i < l->len; i++) {
      voxgig_list_push(voxgig_as_list(out), voxgig_retain(l->items[i]));
    }
  } else if (!v_is_noval(data) && !v_is_null(data)) {
    voxgig_list_push(voxgig_as_list(out), voxgig_retain(data));
  }
  return out;
}

static const char* streamok_name(Feature* f) { (void)f; return "streamok"; }
static void streamok_hook(Feature* f, const char* name, Context* ctx) {
  (void)f;
  if (0 != strcmp(name, "PreDone") || !ctx->result) return;
  ctx->result->stream = streamok_items;
  ctx->result->stream_ud = v_share(ctx->result->resdata);
}

static const FeatureVT STREAMOK_VT = {
  streamok_name, capture_active, capture_add_options, capture_init, streamok_hook, NULL,
};

// SC_BYTES plus a status answers with that status and a body of bytes, and
// SC_HANDED with what HANDED holds.
enum { SC_OK = 0, SC_NOTFOUND, SC_SERVER, SC_TRANSPORT, SC_NOTJSON, SC_COUNT, SC_HANDED, SC_BYTES = 1000 };
static const char* SC_NAMES[] = { "ok", "notfound", "server", "transport", "notjson" };
static voxgig_value* HANDED = NULL;

static voxgig_value* response(int status, voxgig_value* data, const char* hk, const char* hv) {
  voxgig_value* headers = cmap(1, "content-type", v_str("application/json"));
  if (hk) setp(headers, hk, v_str(hv));
  return cmap(5,
    "status", v_num((double)status),
    "statusText", v_str(status < 400 ? "OK" : "ERR"),
    "headers", headers,
    "body", v_str(voxgig_jsonify(data, NULL)),
    "json", json_thunk(data));
}

// A response under the type it declares, as the default transport hands one
// on: read into text, and marked where it did not read as JSON.
static voxgig_value* text_response(int status, const char* type, const char* text) {
  voxgig_value* data = json_parse(text);
  return cmap(6,
    "status", v_num((double)status),
    "statusText", v_str(status < 400 ? "OK" : "ERR"),
    "headers", cmap(1, "content-type", v_str(type)),
    "body", v_str(text),
    "json", json_thunk(data),
    "unreadable", v_bool(v_is_noval(data)));
}

static voxgig_value* bytes_response(int status, const char* type) {
  return text_response(status, type, RESPONSE);
}

static voxgig_value* respond(int sc, const char* url) {
  if (SC_BYTES <= sc) return bytes_response(sc - SC_BYTES, "audio/wav");
  switch (sc) {
    case SC_OK:
      return response(200, cmap(2, "id", v_str("i1"), "name", v_str("n1")),
                      "x-session-token", "RESP-TOKEN-a1b2c3d4e5");
    case SC_NOTFOUND:
      return response(404, cmap(1, "error", v_str("no such record")), NULL, NULL);
    case SC_SERVER:
      return response(500, cmap(1, "error", v_str("boom")), NULL, NULL);
    case SC_HANDED:
      return v_share(HANDED);
    case SC_TRANSPORT: {
      char msg[2048];
      snprintf(msg, sizeof(msg), "socket hang up (URL was: \\"%s\\")", url);
      return cmap(1, "__err__", v_str(msg));
    }
    default:
      return cmap(5,
        "status", v_num(200),
        "statusText", v_str("OK"),
        "headers", v_map(),
        "body", v_str("<html>"),
        "json", json_thunk(v_undef()));
  }
}

// The body the transport was last handed: where the bytes are meant to
// arrive, whole.
static voxgig_value* SENT = NULL;

// The transport seam: system.fetch is called with [url, fetchdef].
static voxgig_value* transport_fn(void* ud, voxgig_value* args) {
  int sc = (int)(intptr_t)ud;
  const char* url = "";
  if (voxgig_is_list(args) && 0 < voxgig_as_list(args)->len) {
    voxgig_value* u = voxgig_as_list(args)->items[0];
    if (voxgig_is_string(u)) url = voxgig_as_string(u);
  }
  if (voxgig_is_list(args) && 1 < voxgig_as_list(args)->len) {
    SENT = getp(voxgig_as_list(args)->items[1], "body");
  }
  return respond(sc, url);
}

// The options the set of a default client binds, its credential's first.
static size_t keys(const char* ids[CT_SET_IDS + 1]) {
  return set_ids(set_of(v_map()), ids);
}

// The values a sweep's client registers. Where the client takes no
// credential, nothing else registers the credential canary the scenarios quote.
static voxgig_value* values(void) {
  const char* ids[CT_SET_IDS + 1];
  voxgig_value* out = clist(1, v_str(CANARY_VALUE));
  if (0 == keys(ids)) voxgig_list_push(voxgig_as_list(out), v_str(CANARY_APIKEY));
  return out;
}

// The credential canaries at the options the first set binds, the second
// only where asked, and the rest.
static voxgig_value* canaried(bool second, voxgig_value* rest) {
  voxgig_value* opts = credential(CANARY_APIKEY, second ? CANARY_SECRET : NULL, NULL);
  voxgig_map* m = voxgig_is_map(rest) ? voxgig_as_map(rest) : NULL;
  for (size_t i = 0; NULL != m && i < m->len; i++) place(opts, m->entries[i].key, m->entries[i].value, false);
  return opts;
}

// Offline, as every generated suite is: test mode resolves a required server
// variable to test-<name>, and with the test feature off the scenario's own
// transport answers. A construction that fails aborts, which no harness can
// catch, so the option is the guard.
static voxgig_value* offline(voxgig_value* opts) {
  if (voxgig_is_map(getpath2(shared_config(), "feature", "test")) &&
      !option_lookup(opts, "feature.test.active", NULL)) {
    place(opts, "feature.test.active", v_bool(false), false);
  }
  setp(opts, "test", cmap(1, "active", v_bool(true)));
  return at_path(opts);
}

// A set that only signs places no credential in the request: its signature
// is written on the transport's own copy, which no diagnostic reads.
static bool signing(void) {
  ${Name}SDK* sdk = ${ident}_sdk_new(offline(canaried(true, NULL)), NULL);
  voxgig_value* opts = at_home(sdk_options(sdk));
  voxgig_value* name = getpath2(opts, "auth", "scheme");
  voxgig_list* all = ct_sets();
  for (size_t i = 0; NULL != all && i < all->len; i++) {
    if (!voxgig_is_string(name) || !v_str_eq(getp(all->items[i], "name"), voxgig_as_string(name))) continue;
    voxgig_list* held = ct_set_schemes(all->items[i]);
    bool signs = NULL != held;
    for (size_t j = 0; signs && j < held->len; j++) signs = v_str_eq(getp(held->items[j], "kind"), "hmac");
    return signs;
  }
  return false;
}

// The diagnostic features, each with a capturing sink.
static voxgig_value* diagnostics(void) {
  voxgig_value* feature = v_map();
  for (size_t i = 0; FEATURES[i]; i++) {
    const char* name = FEATURES[i];
    voxgig_value* fopts = cmap(1, "active", v_bool(true));
    if (0 == strcmp(name, "log")) setp(fopts, "logger", vfn(capture_fn, tag("log")));
    else if (0 == strcmp(name, "debug")) {
      setp(fopts, "sink", vfn(capture_fn, tag("debug")));
      setp(fopts, "trace", v_bool(true));
    }
    else if (0 == strcmp(name, "audit")) setp(fopts, "sink", vfn(capture_fn, tag("audit")));
    else if (0 == strcmp(name, "telemetry")) setp(fopts, "exporter", vfn(capture_fn, tag("telemetry")));
    else if (0 == strcmp(name, "cost")) setp(fopts, "sink", vfn(capture_fn, tag("cost")));
    setp(feature, name, fopts);
  }
  return feature;
}

static voxgig_value* clean_block(voxgig_value* cleanopts) {
  voxgig_value* clean = cmap(1, "values", values());
  if (voxgig_is_map(cleanopts)) {
    voxgig_map* m = voxgig_as_map(cleanopts);
    for (size_t i = 0; i < m->len; i++) {
      setp(clean, m->entries[i].key, voxgig_retain(m->entries[i].value));
    }
  }
  return clean;
}

static void extend(${Name}SDK* sdk, Feature* extra) {
  // C options are pure data, so the extension feature is added after
  // construction (the \`extend\` option of the ts client).
  CaptureFeature* cf = (CaptureFeature*)calloc(1, sizeof(CaptureFeature));
  cf->base.vt = &CAPTURE_VT;
  sdk_features_push(sdk, (Feature*)cf);
  if (extra) sdk_features_push(sdk, extra);
}

static ${Name}SDK* make_sdk_with(int sc, voxgig_value* cleanopts, Feature* extra,
    voxgig_value* auth) {
  voxgig_value* feature = diagnostics();
  voxgig_value* clean = clean_block(cleanopts);

  voxgig_value* opts = recorded(canaried(true, cmap(4,
    "headers", cmap(1, "X-Custom-Token", v_str(CANARY_HEADER)),
    "clean", clean,
    "feature", feature,
    "system", cmap(1, "fetch", vfn(transport_fn, (void*)(intptr_t)sc)))));
  if (auth) setp(opts, "auth", auth);
  ${Name}SDK* sdk = ${ident}_sdk_new(offline(opts), NULL);
  extend(sdk, extra);
  return sdk;
}

static ${Name}SDK* make_sdk(int sc, voxgig_value* cleanopts, Feature* extra) {
  return make_sdk_with(sc, cleanopts, extra, NULL);
}

// What the operation returned, and the match its entity then holds.
typedef PNError* (*Drive)(${Name}SDK* sdk, voxgig_value* mtch, voxgig_value* ctrl, voxgig_value** out,
    voxgig_value** match);
typedef voxgig_value* (*Streamer)(${Name}SDK* sdk, voxgig_value* mtch, voxgig_value* callopts, PNError** err);

${drivers}
// Generated: every CRUD operation of every active entity, list and load
// first (they need no body), with the path parameters its points declare.
static const struct { const char* name; Drive fn; Streamer stream; const char* params[16]; } CANDIDATES[] = {
${table}
  { NULL, NULL, NULL, { NULL } },
};

typedef struct {
  const char* name;
  Drive fn;
  Streamer stream;
  voxgig_value* mtch;
} Target;

// Generated: why no body of bytes is swept, "" where a write sends one, and why
// no answer is.
static const char* NO_BODY = "${cstr(skips.body)}";
static const char* NO_ANSWER = "${cstr(skips.answer)}";

// The points a candidate's operation has in the client's config.
static voxgig_value* op_points(${Name}SDK* sdk, const char* name, const char** op) {
  const char* dot = strchr(name, '.');
  if (!dot) return voxgig_new_undef();
  char entity[256];
  snprintf(entity, sizeof(entity), "%.*s", (int)(dot - name), name);
  *op = dot + 1;
  voxgig_value* entities = getp(sdk_get_root_ctx(sdk)->config, "entity");
  return getp(getp(getp(getp(entities, entity), "op"), dot + 1), "points");
}

// Generated: the operations that answer a plain call with text or bytes.
static const char* RAW_ANSWERS[] = { ${skips.raw.map((name) => '"' + cstr(name) + '", ').join('')}NULL };

static bool answers_raw(const char* name) {
  for (size_t i = 0; RAW_ANSWERS[i]; i++) {
    if (0 == strcmp(RAW_ANSWERS[i], name)) return true;
  }
  return false;
}

// The first operation that completes against a plain 200: with no
// arguments, else with every path parameter its points declare filled in.
// With data asked for, the first whose answer the SDK reads.
static bool usable_op(bool data, Target* target) {
  ${Name}SDK* plain = ${ident}_sdk_new(offline(canaried(false, cmap(1,
    "system", cmap(1, "fetch", vfn(transport_fn, (void*)(intptr_t)SC_OK))))), NULL);
  for (size_t i = 0; CANDIDATES[i].name; i++) {
    if (data && answers_raw(CANDIDATES[i].name)) continue;
    voxgig_value* filled = v_map();
    for (size_t p = 0; CANDIDATES[i].params[p]; p++) {
      setp(filled, CANDIDATES[i].params[p], v_str("p1"));
    }
    voxgig_value* tries[2] = { v_map(), filled };
    for (int t = 0; t < 2; t++) {
      voxgig_value* out = NULL;
      PNError* err = CANDIDATES[i].fn(plain, voxgig_clone(tries[t]), NULL, &out, NULL);
      if (!err) {
        target->name = CANDIDATES[i].name;
        target->fn = CANDIDATES[i].fn;
        target->stream = CANDIDATES[i].stream;
        target->mtch = tries[t];
        return true;
      }
    }
  }
  return false;
}

// What a call on the point must carry: its path parameters, and the fields
// its selector requires.
static voxgig_value* call_match(voxgig_value* point) {
  voxgig_value* mtch = v_map();
  voxgig_value* params = getp(getp(point, "args"), "params");
  for (size_t a = 0; v_is_list(params) && a < voxgig_as_list(params)->len; a++) {
    const char* pname = get_str(voxgig_as_list(params)->items[a], "name");
    if (pname) setp(mtch, pname, v_str("p1"));
  }
  voxgig_value* exist = getp(getp(point, "select"), "exist");
  for (size_t a = 0; v_is_list(exist) && a < voxgig_as_list(exist)->len; a++) {
    voxgig_value* f = voxgig_as_list(exist)->items[a];
    if (voxgig_is_string(f) && v_is_noval(getp(mtch, voxgig_as_string(f)))) {
      setp(mtch, voxgig_as_string(f), v_str("p1"));
    }
  }
  return mtch;
}

// The first operation with a point that is wanted, with every path parameter
// of that point filled in, and that point.
static bool point_op(Target* target, bool (*wanted)(voxgig_value*, const char*), voxgig_value** point) {
  ${Name}SDK* plain = ${ident}_sdk_new(offline(canaried(false, NULL)), NULL);
  for (size_t i = 0; CANDIDATES[i].name; i++) {
    const char* op = "";
    voxgig_value* points = op_points(plain, CANDIDATES[i].name, &op);
    if (!v_is_list(points)) continue;
    voxgig_list* pl = voxgig_as_list(points);
    for (size_t p = 0; p < pl->len; p++) {
      if (!wanted(pl->items[p], op)) continue;
      voxgig_value* mtch = call_match(pl->items[p]);
      voxgig_value* action = getp(getp(pl->items[p], "select"), "$action");
      if (!v_is_noval(action) && !v_is_null(action)) setp(mtch, "$action", action);
      target->name = CANDIDATES[i].name;
      target->fn = CANDIDATES[i].fn;
      target->stream = CANDIDATES[i].stream;
      target->mtch = mtch;
      *point = pl->items[p];
      return true;
    }
  }
  return false;
}

// A write that sends a raw body the model marks binary.
static bool sends_bytes(voxgig_value* point, const char* op) {
  if (strcmp(op, "create") && strcmp(op, "patch") && strcmp(op, "update")) return false;
  voxgig_value* body = getp(point, "body");
  bool binary = false;
  return v_str_eq(getp(body, "kind"), "raw") && get_bool(body, "binary", &binary) && binary;
}

// One whose answer hands out a link to a file.
static bool hands_link(voxgig_value* point, const char* op) {
  (void)op;
  return v_is_list(getp(point, "links"));
}

// With a raw body beside the match, when one is given.
static PNError* drive_with(${Name}SDK* sdk, Target* target, voxgig_value* ctrl, voxgig_value* body) {
  // A caller may keep the record it passed rather than read ctrl.explain.
  voxgig_value* held = ctrl ? getp(ctrl, "explain") : NULL;
  voxgig_value* out = NULL;
  voxgig_value* match = NULL;
  voxgig_value* args = voxgig_clone(target->mtch);
  if (body) setp(args, "$body", body);
  PNError* err = target->fn(sdk, args, ctrl, &out, &match);
  if (err) {
    push_error("error", err);
  } else {
    push_value("result", out ? out : v_undef());
  }
  // Raw, as a caller copying the match into another query reads it.
  push_value("match", match ? match : v_undef());
  voxgig_value* explain = ctrl ? getp(ctrl, "explain") : NULL;
  if (v_is_map(explain)) push_value("explain", explain);
  if (v_is_map(held) && held != explain) push_value("explain:held", held);
  return err;
}

static PNError* drive(${Name}SDK* sdk, Target* target, voxgig_value* ctrl) {
  return drive_with(sdk, target, ctrl, NULL);
}

// Header maps keep the caller's spelling; the assertion should not care.
static const char* header(voxgig_value* map, const char* name) {
  if (!voxgig_is_map(map)) return NULL;
  voxgig_map* m = voxgig_as_map(map);
  for (size_t i = 0; i < m->len; i++) {
    if (0 == ascii_casecmp(m->entries[i].key, name)) {
      voxgig_value* v = m->entries[i].value;
      return voxgig_is_string(v) ? voxgig_as_string(v) : voxgig_stringify(v, -1);
    }
  }
  return NULL;
}

static size_t leaks(const char* text, char* found, size_t cap) {
  size_t n = 0;
  found[0] = '\\0';
  for (size_t i = 0; i < NFORMS; i++) {
    if (strstr(text, FORMS[i])) {
      if (n) strncat(found, ", ", cap - strlen(found) - 1);
      strncat(found, FORMS[i], cap - strlen(found) - 1);
      n++;
    }
  }
  return n;
}

static bool ends_with(const char* s, const char* suffix) {
  size_t sl = strlen(s);
  size_t xl = strlen(suffix);
  return sl >= xl && 0 == strcmp(s + sl - xl, suffix);
}

// The forms bytes travel in once copied: the text, and with the whitespace
// of a pretty print dropped, a list of byte values, hex, base64.
static size_t content_leaks(const Marker* m, const char* text, char* found, size_t cap) {
  char* flat = (char*)malloc(strlen(text) + 1);
  size_t o = 0;
  for (const char* p = text; *p; p++) {
    if (!ascii_space((unsigned char)*p)) flat[o++] = *p;
  }
  flat[o] = '\\0';
  const char* names[4] = { "text", "byte values", "hex", "base64" };
  bool hit[4] = {
    NULL != strstr(text, m->text),
    NULL != strstr(flat, m->values),
    NULL != strstr(flat, m->hex) || NULL != strstr(flat, m->hex_upper),
    NULL != strstr(flat, m->b64),
  };
  free(flat);
  size_t n = 0;
  found[0] = '\\0';
  for (int i = 0; i < 4; i++) {
    if (!hit[i]) continue;
    if (n) strncat(found, ", ", cap - strlen(found) - 1);
    strncat(found, names[i], cap - strlen(found) - 1);
    n++;
  }
  return n;
}

// The second sweep: a body of bytes through the outcomes that reach the
// transport, every surface searched for the marker, then the control.
static void content_sweep(Target* op, const char* media) {
  size_t first = NSINKS;
  size_t size = strlen(CONTENT);
  voxgig_value* sent = NULL;
  PNError* failed = NULL;
  voxgig_value* explained = NULL;

  for (int sc = 0; sc <= SC_TRANSPORT; sc++) {
    for (int variant = 0; variant < 3; variant++) {
      ${Name}SDK* sdk = make_sdk(sc, NULL, NULL);
      voxgig_value* explain = v_map();
      voxgig_value* ctrl = NULL;
      if (1 == variant) ctrl = cmap(1, "explain", explain);
      if (2 == variant) ctrl = cmap(2, "throw", v_bool(false), "explain", explain);
      SENT = NULL;
      PNError* err = drive_with(sdk, op, ctrl, voxgig_new_string_n(CONTENT, size));
      if (SC_NOTFOUND == sc && 0 == variant) {
        failed = err;
        sent = SENT;
      }
      if (SC_OK == sc && 1 == variant) explained = explain;
    }
  }

  size_t nleaks = 0;
  char found[64];
  for (size_t i = first; i < NSINKS; i++) {
    if (content_leaks(&CONTENT_FORMS, SINKS[i].text, found, sizeof(found))) {
      fprintf(stderr, "a body of bytes leaked through: %s [%s]\\n", SINKS[i].name, found);
      nleaks++;
    }
  }

  printf("clean: content swept %zu surface(s), %zu leak(s)\\n", NSINKS - first, nleaks);
  CHECK(0 == nleaks, "a body of bytes leaked (see above)");

  // The request itself is untouched: what the transport was handed is the body.
  CHECK(voxgig_is_string(sent) && voxgig_string_len(sent) == size &&
        0 == memcmp(voxgig_as_string(sent), CONTENT, size),
        "the transport was handed something other than the body");

  // The positive half: where the body was, what describes it now is.
  voxgig_value* desc = cmap(2, "binary$", v_str("bytes"), "size", v_int((int64_t)size));
  if (media) setp(desc, "type", v_str(media));
  CHECK(failed != NULL, "the 404 scenario must throw");
  CHECK(failed != NULL && v_eq(getp(failed->spec, "body"), desc),
        "the thrown spec describes the body");
  CHECK(explained != NULL && v_eq(getp(getp(explained, "spec"), "body"), desc),
        "the explain record describes the body");

  // The negative control: with clean switched off the bytes MUST show, or
  // the sweep is blind.
  size_t before = NSINKS;
  PNError* rawerr = drive_with(make_sdk(SC_NOTFOUND, cmap(1, "active", v_bool(false)), NULL),
                               op, NULL, voxgig_new_string_n(CONTENT, size));
  CHECK(rawerr != NULL, "the 404 scenario must throw with clean off");
  size_t shown = 0;
  for (size_t i = before; i < NSINKS; i++) {
    if (content_leaks(&CONTENT_FORMS, SINKS[i].text, found, sizeof(found))) shown++;
  }
  CHECK(0 < shown, "with clean off, nothing showed the bytes: the sweep is blind");
}

// Run whether or not the credential sweep found an operation to drive.
static void sweep_content(void) {
  Target binary;
  voxgig_value* point = NULL;
  if (point_op(&binary, sends_bytes, &point)) {
    content_sweep(&binary, get_str(getp(point, "body"), "media"));
  } else {
    CHECK('\\0' != NO_BODY[0], "a write of this SDK sends a binary body, and no accessor reaches it");
    printf("SKIP: %s\\n", NO_BODY);
  }
}

// What a hook that cleans the response body it holds is handed back.
static voxgig_value* carried(const char* type, bool active) {
  ${Name}SDK* sdk = ${ident}_sdk_new(offline(cmap(1, "clean", cmap(1, "active", v_bool(active)))), NULL);
  CtxSpec cs;
  memset(&cs, 0, sizeof(cs));
  cs.response = response_new(bytes_response(200, type));
  Context* ctx = make_context_util(cs, sdk_get_root_ctx(sdk));
  return getp(clean_util(ctx, cmap(1, "body", v_str(RESPONSE))), "body");
}

// The third sweep: an operation answered with bytes, every surface searched
// for the marker.
static void response_sweep(Target* op) {
  static const int STATUS[3] = { 200, 404, 500 };
  size_t first = NSINKS;
  PNError* failed = NULL;

  for (int s = 0; s < 3; s++) {
    for (int variant = 0; variant < 3; variant++) {
      ${Name}SDK* sdk = make_sdk(SC_BYTES + STATUS[s], NULL, NULL);
      voxgig_value* ctrl = NULL;
      if (1 == variant) ctrl = cmap(1, "explain", v_map());
      if (2 == variant) ctrl = cmap(2, "throw", v_bool(false), "explain", v_map());
      PNError* err = drive(sdk, op, ctrl);
      if (0 == s && 0 == variant) failed = err;
    }
  }

  size_t nleaks = 0;
  char found[64];
  for (size_t i = first; i < NSINKS; i++) {
    if (content_leaks(&RESPONSE_FORMS, SINKS[i].text, found, sizeof(found))) {
      fprintf(stderr, "a response of bytes leaked through: %s [%s]\\n", SINKS[i].name, found);
      nleaks++;
    }
  }

  printf("clean: response swept %zu surface(s), %zu leak(s)\\n", NSINKS - first, nleaks);
  CHECK(0 == nleaks, "a response of bytes leaked (see above)");

  // The failure still names what it could not read.
  CHECK(failed != NULL, "a response of bytes must fail the operation");
  CHECK_STR_EQ(failed ? failed->code : NULL, "response_content_type",
               "a response of bytes fails by its content type");
  CHECK(failed && failed->msg && strstr(failed->msg, "audio/wav"),
        "the error does not name the type");

  // No sweep control: no surface of this SDK carries the response body, even
  // with clean off. The rule is held for a hook that cleans one itself.
  voxgig_value* desc = cmap(2, "binary$", v_str("bytes"), "type", v_str("audio/wav"));
  CHECK(v_eq(carried("audio/wav", true), desc), "a carried response of bytes is described");
  CHECK(v_str_eq(carried("", true), RESPONSE), "a carried response with no type stays");
  CHECK(v_str_eq(carried("application/json", true), RESPONSE),
        "a carried response that is text stays");
  CHECK(v_str_eq(carried("audio/wav", false), RESPONSE),
        "with clean off a carried response of bytes stays");
}

typedef struct {
  const char* name;
  const char* type;
  const char* text;
} Answer;

// Each text states the canary in a field that a cleaned structure masks by name.
static const Answer ANSWERS[] = {
  { "json", "application/json",
    "{ \\"id\\":\\"i1\\", \\"access_token\\" : \\"" FIELD "\\", \\"size\\": 12345678901234567890 }" },
  { "nested", "application/json",
    "{\\"id\\":\\"i1\\",\\"note\\":\\"{\\\\\\"password\\\\\\":\\\\\\"" FIELD "\\\\\\"}\\"}" },
  { "events", "text/event-stream",
    "data: {\\"token\\":\\"" FIELD "\\"}\\n\\ndata: {\\"id\\":\\"i1\\"}\\n" },
  { "lines", "application/json",
    "{\\"id\\":\\"i1\\"}\\n{\\"apikey\\":\\"" FIELD "\\"}\\n" },
  { "cut", "application/json", "{\\"id\\":\\"i1\\",\\"access_token\\":\\"" FIELD },
};
static const size_t NANSWERS = sizeof(ANSWERS) / sizeof(ANSWERS[0]);

// The three ways a caller asks for its diagnostics.
static voxgig_value* variant_ctrl(int variant) {
  if (0 == variant) return NULL;
  if (1 == variant) return cmap(1, "explain", v_map());
  return cmap(2, "throw", v_bool(false), "explain", v_map());
}

typedef struct {
  size_t swept;
  size_t leaks;
} Diagnosed;

// How many surfaces were swept, and how many of them show what is looked for,
// each named where it is a leak. The entity that a call resolves to is the
// caller's data, not a diagnostic.
static Diagnosed diagnosed(size_t first, size_t (*shows)(const char*, char*, size_t), const char* leak) {
  Diagnosed out = { 0, 0 };
  char found[512];
  for (size_t i = first; i < NSINKS; i++) {
    if (0 == strcmp(SINKS[i].name, "result")) continue;
    out.swept++;
    if (!shows(SINKS[i].text, found, sizeof(found))) continue;
    out.leaks++;
    if (leak) fprintf(stderr, "%s leaked through: %s [%s]\\n", leak, SINKS[i].name, found);
  }
  return out;
}

static size_t field_leaks(const char* text, char* found, size_t cap) {
  return content_leaks(&FIELD_FORMS, text, found, cap);
}

// The fourth sweep: a secret that only a field's name gives away, in the text
// of an answer, every surface searched for it, then the control.
static void answer_sweep(Target* op) {
  static const int STATUS[2] = { 200, 404 };
  size_t first = NSINKS;

  // The rest of the text is kept as the server wrote it.
  const char* text = ANSWERS[0].text;
  const char* at = strstr(text, FIELD);
  char kept[256];
  snprintf(kept, sizeof(kept), "%.*s%s%s", (int)(at - text), text, MASK, at + strlen(FIELD));

  for (size_t a = 0; a < NANSWERS; a++) {
    for (int s = 0; s < 2; s++) {
      for (int variant = 0; variant < 3; variant++) {
        voxgig_value* ctrl = variant_ctrl(variant);
        HANDED = text_response(STATUS[s], ANSWERS[a].type, ANSWERS[a].text);
        drive(make_sdk(SC_HANDED, NULL, NULL), op, ctrl);
        if (0 == a && NULL != ctrl) {
          CHECK_STR_EQ(get_str(getp(getp(ctrl, "explain"), "result"), "text"), kept,
                       "the text of the explain record");
        }
      }
    }
  }

  Diagnosed found = diagnosed(first, field_leaks, "a field of an answer");
  printf("clean: answer swept %zu surface(s), %zu leak(s)\\n", found.swept, found.leaks);
  CHECK(0 == found.leaks, "a field of an answer leaked (see above)");

  for (size_t a = 0; a < NANSWERS; a++) {
    size_t before = NSINKS;
    HANDED = text_response(404, ANSWERS[a].type, ANSWERS[a].text);
    drive(make_sdk(SC_HANDED, cmap(1, "active", v_bool(false)), NULL), op, variant_ctrl(1));
    char label[128];
    snprintf(label, sizeof(label), "%s: with clean off, nothing showed the field: the sweep is blind",
             ANSWERS[a].name);
    CHECK(0 < diagnosed(before, field_leaks, NULL).leaks, label);
  }
}

// A capability URL: another origin's presigned address, with a marker in its
// path and in a query value.
#define CAP_HOST "files.example.net"
#define CAP_PATH "CANARY-CAPPATH-r6t1y8u3i5"
#define CAP_SIG "CANARY-CAPSIG-o2p7a4s9d3"
static char CAPABILITY[512];

// What a signed URL states beside its signature, which no mask may hide.
static const char* PLAIN[] = { "host", "3600", "application/x-canary-plain", "attachment; filename=plain.bin" };
static const size_t NPLAIN = sizeof(PLAIN) / sizeof(PLAIN[0]);

static const char* CAP_FORMS[6];

static void build_cap_forms(void) {
  size_t n = (size_t)snprintf(CAPABILITY, sizeof(CAPABILITY), "https://%s/%s/object.bin?sig=%s",
                              CAP_HOST, CAP_PATH, CAP_SIG);
  for (size_t i = 0; i < NPLAIN; i++) {
    n += (size_t)snprintf(CAPABILITY + n, sizeof(CAPABILITY) - n, "&x%zu=%s", i, pct(PLAIN[i]));
  }
  const char* markers[2] = { CAP_PATH, CAP_SIG };
  for (int i = 0; i < 2; i++) {
    CAP_FORMS[3 * i] = markers[i];
    CAP_FORMS[3 * i + 1] = b64(markers[i]);
    CAP_FORMS[3 * i + 2] = pct(markers[i]);
  }
}

static size_t cap_leaks(const char* text, char* found, size_t cap) {
  size_t n = 0;
  found[0] = '\\0';
  for (size_t i = 0; i < 6; i++) {
    if (strstr(text, CAP_FORMS[i])) {
      if (n) strncat(found, ", ", cap - strlen(found) - 1);
      strncat(found, CAP_FORMS[i], cap - strlen(found) - 1);
      n++;
    }
  }
  return n;
}

// How many of the texts a client masks are ones that the capability URL holds.
static size_t cap_kept(${Name}SDK* sdk) {
  voxgig_list* values = voxgig_as_list(clean_values(getp(sdk_get_root_ctx(sdk)->cleancfg, "values")));
  size_t kept = 0;
  for (size_t i = 0; i < values->len; i++) {
    const char* value = voxgig_as_string(values->items[i]);
    bool holds = NULL != strstr(CAPABILITY, value);
    for (size_t p = 0; !holds && p < NPLAIN; p++) holds = NULL != strstr(PLAIN[p], value);
    if (holds) kept++;
  }
  return kept;
}

// An answer that holds the link wherever the point says one stands, in the
// record its response transform takes.
static voxgig_value* handed(const char* op, voxgig_value* point, int status) {
  voxgig_value* record = cmap(1, "id", v_str("i1"));
  voxgig_value* headers = v_map();
  // Another URL than the record's, which its mask would hide.
  char other[sizeof(CAPABILITY)];
  snprintf(other, sizeof(other), "https://other.example.net%s", CAPABILITY + strlen("https://" CAP_HOST));
  voxgig_list* links = voxgig_as_list(getp(point, "links"));
  for (size_t i = 0; i < links->len; i++) {
    const char* url = get_str(links->items[i], "url");
    if (0 == strncmp(url, "header:", 7)) setp(headers, url + 7, v_str(other));
    else place(record, url, v_str(CAPABILITY), false);
  }
  voxgig_value* body = ends_with(op, ".list") ? clist(1, record) : record;
  const char* res = get_str(getp(point, "transform"), "res");
  if (NULL != res && 0 == strncmp(res, "\`body.", 6) && ends_with(res, "\`")) {
    char path[256];
    snprintf(path, sizeof(path), "%.*s", (int)(strlen(res) - 7), res + 6);
    voxgig_value* whole = v_map();
    place(whole, path, body, false);
    body = whole;
  }
  voxgig_value* out = response(status, body, NULL, NULL);
  voxgig_map* named = voxgig_as_map(headers);
  for (size_t i = 0; i < named->len; i++) {
    setp(getp(out, "headers"), named->entries[i].key, v_share(named->entries[i].value));
  }
  return out;
}

// The fifth sweep: an answer that hands out a link to a file, every surface
// searched for its markers, then the control.
static void link_sweep(void) {
  static const int STATUS[2] = { 200, 404 };
  Target linked;
  voxgig_value* point = NULL;
  if (!point_op(&linked, hands_link, &point)) {
    printf("clean: link skipped, no answer of this SDK hands out a link to a file\\n");
    printf("clean: link swept 0 surface(s), 0 leak(s)\\n");
    return;
  }

  size_t first = NSINKS;
  size_t kept = 0;
  for (int s = 0; s < 2; s++) {
    for (int variant = 0; variant < 3; variant++) {
      ${Name}SDK* sdk = make_sdk(SC_HANDED, NULL, NULL);
      HANDED = handed(linked.name, point, STATUS[s]);
      drive(sdk, &linked, variant_ctrl(variant));
      kept += cap_kept(sdk);
    }
  }

  Diagnosed found = diagnosed(first, cap_leaks, "a link to a file");
  printf("clean: link swept %zu surface(s), %zu leak(s)\\n", found.swept, found.leaks);
  CHECK(0 == found.leaks, "a link to a file leaked (see above)");
  CHECK_INT_EQ(kept, 0, "a client kept what a link holds after its call");

  size_t before = NSINKS;
  HANDED = handed(linked.name, point, 200);
  drive(make_sdk(SC_HANDED, cmap(1, "active", v_bool(false)), NULL), &linked, variant_ctrl(1));
  CHECK(0 < diagnosed(before, cap_leaks, NULL).leaks,
        "with clean off, nothing showed the link: the sweep is blind");
}

// The sweeps of what an operation is answered, which need one that the SDK reads.
static void sweep_answers(void) {
  Target answering;
  if (usable_op(true, &answering)) {
    response_sweep(&answering);
    answer_sweep(&answering);
  } else {
    printf("SKIP: %s\\n", NO_ANSWER);
  }
}

${capability}int main(void) {
  build_forms();
  build_content_forms();
  build_cap_forms();

  Target target;
  if (!usable_op(false, &target)) {
    printf("SKIP: no operation of this SDK completes against a plain 200; nothing to sweep\\n");
    sweep_content();
    link_sweep();
    capability_sweep();
    TEST_SUMMARY("clean_test");
  }
  Target* op = &target;

  PNError* notfound = NULL;
  voxgig_value* explained = NULL;

  for (int sc = 0; sc < SC_COUNT; sc++) {
    for (int variant = 0; variant < 3; variant++) {
      ${Name}SDK* sdk = make_sdk(sc, NULL, NULL);
      voxgig_value* explain = v_map();
      voxgig_value* ctrl = NULL;
      if (1 == variant) ctrl = cmap(1, "explain", explain);
      if (2 == variant) ctrl = cmap(2, "throw", v_bool(false), "explain", explain);
      PNError* err = drive(sdk, op, ctrl);
      if (SC_NOTFOUND == sc && 0 == variant) notfound = err;
      if (SC_OK == sc && 1 == variant) explained = explain;
      (void)SC_NAMES;
    }
  }

  // A name given at run time replaces the declared one: the match leaves
  // out whichever name prepare_auth placed. A set of several schemes takes
  // no name.
  voxgig_list* chosen = ct_set_schemes(set_of(v_map()));
  if (NULL == chosen || chosen->len < 2) {
    drive(make_sdk_with(SC_OK, NULL, NULL, cmap(1, "name", v_str("zzcred"))), op, NULL);
  }

  // A credential mistyped as a map is rejected by validation, whose message
  // quotes the value it rejected; with and without a clean block.
  const char* ids[CT_SET_IDS + 1];
  for (int c = 0; 0 < keys(ids) && c < 2; c++) {
    PNError* rejected = NULL;
    voxgig_value* opts = v_map();
    place(opts, ids[0], cmap(1, "value", v_str(CANARY_APIKEY)), false);
    if (0 == c) place(opts, "clean", cmap(1, "values", clist(1, v_str(CANARY_VALUE))), false);
    ${Name}SDK* refused = ${ident}_sdk_new(offline(opts), &rejected);
    CHECK(NULL == refused && NULL != rejected, "a credential mistyped as a map should be rejected");
    if (rejected) push_error("rejected", rejected);
  }
  ${Name}SDK* mistyped = ${ident}_sdk_new(offline(cmap(1,
    "clean", cmap(1, "values", clist(1, v_str(CANARY_VALUE))))), NULL);

  // An error a feature hook raises, quoting the request, with explain on.
  Feature* thrower = (Feature*)calloc(1, sizeof(CaptureFeature));
  thrower->vt = &THROW_VT;
  PNError* hookerr = drive(make_sdk(SC_OK, NULL, thrower), op, cmap(1, "explain", v_map()));
  CHECK(hookerr != NULL, "the throwing hook should fail the operation");

  // The explain record a stream call is passed is cleaned however the stream
  // ends: from a feature's producer, or materialised by done.
  for (int s = 0; s < 2; s++) {
    const char* name = 0 == s ? "stream-ok" : "stream-plain";
    Feature* extra = NULL;
    if (0 == s) {
      extra = (Feature*)calloc(1, sizeof(CaptureFeature));
      extra->vt = &STREAMOK_VT;
    }
    voxgig_value* explain = v_map();
    PNError* serr = NULL;
    op->stream(make_sdk(SC_OK, NULL, extra), voxgig_clone(op->mtch),
               cmap(1, "ctrl", cmap(1, "explain", explain)), &serr);
    char label[64];
    snprintf(label, sizeof(label), "%s: only a failing stream raises", name);
    CHECK(NULL == serr, label);
    snprintf(label, sizeof(label), "%s: the explain record was not filled", name);
    CHECK(0 < voxgig_as_map(explain)->len, label);
    push_value(0 == s ? "stream-ok:explain" : "stream-plain:explain", explain);
  }

  // A feature's own error keeps its code, which is cleaned like the message:
  // returned, handed to a hook, and cleaned where a step's error skips
  // make_error.
  Feature* denier = (Feature*)calloc(1, sizeof(CaptureFeature));
  denier->vt = &DENY_VT;
  PNError* denied = drive(make_sdk(SC_OK, NULL, denier), op, NULL);
  CHECK(denied != NULL, "the refusing hook should fail the operation");
  char steppedcode[128];
  snprintf(steppedcode, sizeof(steppedcode), "stepped:%s", CANARY_VALUE);
  PNError* stepped = pn_error_new(steppedcode, "stepped");
  clean_error_util(sdk_get_root_ctx(mistyped), stepped);
  push("stepped", pn_error_str(stepped));

  // A client given no clean block at all masks by the schema defaults.
  ${Name}SDK* bare = ${ident}_sdk_new(offline(recorded(canaried(true, cmap(2,
    "headers", cmap(1, "X-Custom-Token", v_str(CANARY_HEADER)),
    "system", cmap(1, "fetch", vfn(transport_fn, (void*)(intptr_t)SC_NOTFOUND)))))), NULL);
  PNError* barerr = drive(bare, op, NULL);
  CHECK(barerr != NULL, "the 404 scenario must throw without a clean block");

  // The raw path returns its failure rather than an error.
  PNError* directerr = NULL;
  voxgig_value* direct = sdk_direct(make_sdk(SC_TRANSPORT, NULL, NULL),
                                    cmap(1, "path", v_str("raw")), &directerr);
  bool directok = true;
  CHECK(NULL == directerr && get_bool(direct, "ok", &directok) && !directok,
        "a transport failure should fail direct()");
  push_value("direct", direct);

  // The clean registry holds every credential in plain form, and is no option.
  {
    voxgig_value* held = at_home(sdk_options(${ident}_sdk_new(offline(canaried(false, NULL)), NULL)));
    char* heldjson = voxgig_jsonify(held, NULL);
    voxgig_value* kept = NULL;
    CHECK(0 == keys(ids) || (option_lookup(held, ids[0], &kept) && v_str_eq(kept, CANARY_APIKEY)),
          "sdk_options keeps the caller's credential");
    char* at = strstr(heldjson, CANARY_APIKEY);
    if (at) memmove(at, at + strlen(CANARY_APIKEY), strlen(at + strlen(CANARY_APIKEY)) + 1);
    char heldfound[4096];
    CHECK(0 == leaks(heldjson, heldfound, sizeof(heldfound)),
          "sdk_options carries a credential beyond the option the caller set");
    if (heldfound[0]) fprintf(stderr, "sdk_options: [%s]\\n", heldfound);
  }

  size_t nleaks = 0;
  char found[4096];
  for (size_t i = 0; i < NSINKS; i++) {
    if (leaks(SINKS[i].text, found, sizeof(found))) {
      fprintf(stderr, "credential leaked through: %s [%s]\\n", SINKS[i].name, found);
      nleaks++;
    }
  }

  printf("clean: swept %zu surface(s), %zu leak(s)\\n", NSINKS, nleaks);
  printf("clean: %zu other credential record(s) carried a canary", NRECORDS);
  for (size_t i = 0; i < NRECORDS; i++) {
    char* path = path_of(RECORD_IDS[i]);
    printf("%s%s", 0 == i ? ": " : ", ", path);
    free(path);
  }
  printf("\\n");
  CHECK(0 == nleaks, "a credential leaked (see above)");

  // The positive half: the slot the credential travelled in is masked, and
  // an unregistered token in a response header is masked by name.
  CHECK(notfound != NULL, "the 404 scenario must throw");
  if (notfound) {
    CHECK_INT_EQ(to_int(getp(notfound->result, "status")), 404, "the 404 error carries its status");
    voxgig_value* headers = getp(notfound->spec, "headers");
    if (!AUTH_SUPPRESSED && !signing()) {
      if (0 == strcmp(AUTH_WHERE, "query")) {
        CHECK_STR_EQ(header(getp(notfound->spec, "query"), AUTH_NAME), MASK, "the query credential is masked");
      } else if (0 == strcmp(AUTH_WHERE, "cookie")) {
        const char* cookie = header(headers, "cookie");
        CHECK(cookie && strstr(cookie, MASK), "the cookie credential is masked");
      } else {
        const char* cred = header(headers, AUTH_NAME);
        CHECK(cred && ends_with(cred, MASK), "the header credential is masked");
      }
    }
    CHECK_STR_EQ(header(headers, "x-custom-token"), MASK, "a custom token header is masked by name");
  }

  {
    char want[64];
    snprintf(want, sizeof(want), "denied:%s", MASK);
    CHECK_STR_EQ(denied ? denied->code : NULL, want, "a feature's own error code is masked");
    snprintf(want, sizeof(want), "stepped:%s", MASK);
    CHECK_STR_EQ(stepped->code, want, "clean_error masks the code");
  }
  CHECK_STR_EQ(barerr ? header(getp(barerr->spec, "headers"), "x-custom-token") : NULL, MASK,
               "a client with no clean block masks by the schema defaults");

  CHECK(explained != NULL && voxgig_is_map(getp(explained, "result")),
        "the explain record should carry the result");
  if (explained) {
    CHECK_STR_EQ(header(getp(getp(explained, "result"), "headers"), "x-session-token"), MASK,
                 "a response token header is masked by name");
  }

  // The negative control: with clean switched off the canary MUST show, or
  // the sweep is blind.
  size_t before = NSINKS;
  ${Name}SDK* raw = make_sdk(SC_NOTFOUND, cmap(1, "active", v_bool(false)), NULL);
  PNError* rawerr = drive(raw, op, NULL);
  CHECK(rawerr != NULL, "the 404 scenario must throw with clean off");
  size_t shown = 0;
  for (size_t i = before; i < NSINKS; i++) {
    if (leaks(SINKS[i].text, found, sizeof(found))) shown++;
  }
  CHECK(0 < shown, "with clean off, nothing showed the canary: the sweep is blind");
  if (rawerr && !AUTH_SUPPRESSED && !signing()) {
    char* text = voxgig_jsonify(rawerr->spec, NULL);
    char pair[256];
    snprintf(pair, sizeof(pair), "%s:%s", CANARY_APIKEY, CANARY_SECRET);
    char* pairb64 = b64(pair);
    bool record = false;
    for (size_t i = 0; i < NRECORDS; i++) record = record || NULL != strstr(text, RECORDS[i]);
    // Of two schemes that share a name, only the later one's value goes out.
    CHECK(strstr(text, CANARY_APIKEY) || strstr(text, CANARY_SECRET) || record || strstr(text, pairb64),
          "the raw spec should carry the credential when clean is off");
  }

  // Explaining a failure must not cost it its error.
  {
    voxgig_value* out = NULL;
    PNError* explained = op->fn(make_sdk(SC_NOTFOUND, cmap(1, "active", v_bool(false)), NULL),
                                voxgig_clone(op->mtch), cmap(1, "explain", v_map()), &out, NULL);
    CHECK_STR_EQ(explained ? explained->msg : NULL, rawerr ? rawerr->msg : NULL,
                 "with clean off, explain lost the error");
  }

  // A registered value used as a property name is masked; names that mask
  // alike are all kept.
  ${Name}SDK* named = ${ident}_sdk_new(offline(cmap(1,
    "clean", cmap(1, "values", clist(2, v_str("ZZVAL-abc123"), v_str("ZZVAL-xyz789"))))), NULL);
  voxgig_value* renamed = clean_util(sdk_get_root_ctx(named), cmap(3,
    "ZZVAL-abc123", v_num(1), "ZZVAL-xyz789", v_num(2), "plain", v_num(3)));
  voxgig_map* rm = voxgig_as_map(renamed);
  CHECK(3 == rm->len, "every masked name is kept");
  if (3 == rm->len) {
    char alt[64];
    snprintf(alt, sizeof(alt), "%s#1", MASK);
    CHECK_STR_EQ(rm->entries[0].key, MASK, "a registered value used as a name is masked");
    CHECK_STR_EQ(rm->entries[1].key, alt, "a colliding masked name takes a counter");
    CHECK_STR_EQ(rm->entries[2].key, "plain", "an ordinary name is kept");
  }

  // The generated config's own clean block is honoured, and left unchanged. In
  // test mode, where a required option is not asked for.
  {
    voxgig_value* config = cmap(1, "options", at_path(cmap(1, "clean", cmap(2,
      "keys", clist(1, v_str("zzsens")), "values", clist(1, v_str("CONFIG-SEEDED-1"))))));
    CtxSpec cs;
    memset(&cs, 0, sizeof(cs));
    cs.options = at_path(cmap(2, "clean", cmap(1, "values", clist(1, v_str("CALLER-SEEDED-2"))),
      "test", cmap(1, "active", v_bool(true))));
    cs.config = config;
    Context* cctx = make_context_util(cs, NULL);
    cctx->options = make_options_util(cctx, NULL);
    char want[128];
    snprintf(want, sizeof(want), "a %s b %s", MASK, MASK);
    CHECK_STR_EQ(clean_str(cctx, "a CONFIG-SEEDED-1 b CALLER-SEEDED-2"), want,
                 "the config's and the caller's values are both masked");
    voxgig_value* out = clean_util(cctx, cmap(2, "my_zzsens", v_str("x"), "other", v_str("y")));
    CHECK_STR_EQ(get_str(out, "my_zzsens"), MASK, "the config's key name is sensitive");
    CHECK_STR_EQ(get_str(out, "other"), "y", "an ordinary name is kept");
    voxgig_value* cfgclean = getp(at_home(getp(config, "options")), "clean");
    CHECK(voxgig_equals(getp(cfgclean, "keys"), clist(1, v_str("zzsens"))), "the config's keys are left alone");
    CHECK(voxgig_equals(getp(cfgclean, "values"), clist(1, v_str("CONFIG-SEEDED-1"))),
          "the config's values are left alone");
  }

  // A clean setting registers nothing as a secret, wherever the model places it.
  {
    CtxSpec cs;
    memset(&cs, 0, sizeof(cs));
    cs.options = at_path(cmap(1, "clean", cmap(1, "keys", clist(2, v_str("key"), v_str("pass")))));
    cs.config = cmap(1, "options", v_map());
    Context* kctx = make_context_util(cs, NULL);
    kctx->options = make_options_util(kctx, NULL);
    CHECK_STR_EQ(clean_str(kctx, "a key pass b"), "a key pass b",
                 "the clean keys are no secret");
    CHECK_STR_EQ(get_str(clean_util(kctx, cmap(1, "pass", v_str("v"))), "pass"), MASK,
                 "a key name the clean keys list is masked");
  }

  // A feature's name is not a field name: a feature called secrets does not
  // make its settings secret, though a sensitive field inside it still is. The
  // test feature's records, keyed by entity name and id, are not read at all,
  // and nor are rbac's rules, keyed by entity and operation names.
  {
    voxgig_value* providers = v_list();
    voxgig_list_push(voxgig_as_list(providers),
                     cmap(2, "name", v_str("ZZNAME-feat123"), "token", v_str("ZZTOKEN-feat456")));
    ${Name}SDK* featured = ${ident}_sdk_new(offline(canaried(false, cmap(1,
      "feature", cmap(3,
        "secrets", cmap(2,
          "active", v_bool(false),
          "providers", providers),
        "rbac", cmap(2,
          "active", v_bool(false),
          "rules", cmap(1, "zztoken.load", v_str("PLAINRULE-k7j5h3g1"))),
        "test", cmap(2,
          "active", v_bool(false),
          "entity", cmap(1, "zztoken", cmap(1, "ZZTOKEN01",
            cmap(1, "note", v_str("PLAINRECORD-t5r3e1w9"))))))))), NULL);
    Context* fctx = sdk_get_root_ctx(featured);
    char want[128];
    snprintf(want, sizeof(want), "ZZNAME-feat123 %s", MASK);
    CHECK_STR_EQ(clean_str(fctx, "ZZNAME-feat123 ZZTOKEN-feat456"), want,
                 "only the sensitive field of a feature is registered");
    CHECK_STR_EQ(clean_str(fctx, "record PLAINRECORD-t5r3e1w9"), "record PLAINRECORD-t5r3e1w9",
                 "a record seeded under an entity block is not registered");
    CHECK_STR_EQ(clean_str(fctx, "rule PLAINRULE-k7j5h3g1"), "rule PLAINRULE-k7j5h3g1",
                 "an rbac rule keyed by entity and operation is not registered");
  }

  // No body of bytes leaves the SDK in any form.
  sweep_content();

  // Nor a response of bytes, nor a field of an answer in its text.
  sweep_answers();

  // Nor a link that an answer hands out.
  link_sweep();

  // Nor a capability URL a transfer was redirected to.
  capability_sweep();

  TEST_SUMMARY("clean_test");
}
`
}


// The capability canary, for an SDK that ships the binary handle.
function capabilityCode(Name: string, ident: string): string {
  return `// Every transfer this SDK can make, from its config: a slot's read and a
// slot's write.
typedef struct {
  const char* entity;
  const char* slot;
  bool read;
  voxgig_value* match;
  const char* media;
} CapSlot;

static CapSlot* CAP_SLOTS = NULL;
static size_t NCAP = 0;

static bool slotted(Entity* inst, const char* op, const char* action) {
  size_t n = 0;
  const BinarySlotDef* defs = NULL == inst->vt->binary_slots ? NULL : inst->vt->binary_slots(inst, &n);
  for (size_t i = 0; NULL != defs && i < n; i++) {
    const char* way = 0 == strcmp(op, "load") ? defs[i].read : defs[i].write;
    if (0 == strcmp(defs[i].action, action) && NULL != way && 0 == strcmp(way, op)) return true;
  }
  return false;
}

static void binary_slots(void) {
  static const char* OPS[4] = { "load", "update", "patch", "create" };
  ${Name}SDK* plain = ${ident}_sdk_new(offline(canaried(false, NULL)), NULL);
  voxgig_value* entities = getp(sdk_get_root_ctx(plain)->config, "entity");
  if (!voxgig_is_map(entities)) return;
  voxgig_map* em = voxgig_as_map(entities);
  for (size_t e = 0; e < em->len; e++) {
    const char* entity = em->entries[e].key;
    Entity* inst = sdk_entity(plain, entity, NULL);
    if (NULL == inst) continue;
    for (int o = 0; o < 4; o++) {
      voxgig_value* points = getp(getp(getp(em->entries[e].value, "op"), OPS[o]), "points");
      if (!v_is_list(points)) continue;
      voxgig_list* pl = voxgig_as_list(points);
      for (size_t p = 0; p < pl->len; p++) {
        bool rb = false;
        bool wb = false;
        voxgig_value* res = getp(pl->items[p], "response");
        voxgig_value* body = getp(pl->items[p], "body");
        bool read = 0 == o && v_str_eq(getp(res, "kind"), "raw") && get_bool(res, "binary", &rb) && rb;
        bool write = 0 != o && v_str_eq(getp(body, "kind"), "raw") &&
          get_bool(body, "binary", &wb) && wb;
        if (!read && !write) continue;
        voxgig_value* mtch = call_match(pl->items[p]);
        const char* slot = get_str(getp(pl->items[p], "select"), "$action");
        // A slot is the entity's own table's: a raw write it does not name
        // is a plain body or a session's append.
        if (!slotted(inst, OPS[o], NULL == slot ? "" : slot)) continue;
        CAP_SLOTS = (CapSlot*)realloc(CAP_SLOTS, (NCAP + 1) * sizeof(CapSlot));
        CAP_SLOTS[NCAP].entity = entity;
        CAP_SLOTS[NCAP].slot = NULL == slot ? "" : slot;
        CAP_SLOTS[NCAP].read = read;
        CAP_SLOTS[NCAP].match = mtch;
        CAP_SLOTS[NCAP].media = get_str(read ? res : body, "media");
        NCAP++;
      }
    }
  }
}

// What the other origin answers once the redirect is followed.
enum { FAR_OK = 0, FAR_DENIED, FAR_TRANSPORT, FAR_COUNT };

typedef struct {
  int far;
  const CapSlot* slot;
} CapScript;

static bool CAP_REACHED = false;

// The SDK's own transport seam, scripted: the API redirects every transfer
// to the capability URL, and that origin answers as the script says. The
// SDK's redirect loop runs around it, as around its own sender.
static voxgig_value* capability_fn(void* ud, voxgig_value* args) {
  CapScript* s = (CapScript*)ud;
  voxgig_list* al = voxgig_as_list(args);
  const char* url = voxgig_as_string(al->items[0]);
  if (0 == strcmp(url, CAPABILITY)) CAP_REACHED = true;
  if (0 != strncmp(url, "https://" CAP_HOST "/", strlen("https://" CAP_HOST "/"))) {
    const char* method = get_str(al->items[1], "method");
    bool get = NULL == method || 0 == ascii_casecmp(method, "GET");
    return cmap(4,
      "status", v_num(get ? 302 : 307),
      "statusText", v_str("Found"),
      "headers", cmap(1, "location", v_str(CAPABILITY)),
      "body", v_str(""));
  }
  voxgig_value* headers = cmap(1, "content-location", v_str(url));
  if (FAR_TRANSPORT == s->far) {
    char msg[2048];
    snprintf(msg, sizeof(msg), "fetch failed (URL was: \\"%s\\")", url);
    return cmap(1, "__err__", v_str(msg));
  }
  if (FAR_OK == s->far && s->slot->read) {
    setp(headers, "content-type", v_str(s->slot->media ? s->slot->media : "application/octet-stream"));
    return cmap(5,
      "status", v_num(200),
      "statusText", v_str("OK"),
      "headers", headers,
      "body", v_str(CONTENT),
      "url", v_str(url));
  }
  setp(headers, "content-type", v_str("application/json"));
  voxgig_value* data = FAR_OK == s->far ? cmap(1, "id", v_str("p1")) :
    cmap(2, "error", v_str("signature expired"), "url", v_str(url));
  // Written unescaped: the URL stands in the body exactly as it is.
  char text[2048];
  if (FAR_OK == s->far) snprintf(text, sizeof(text), "{\\"id\\":\\"p1\\"}");
  else snprintf(text, sizeof(text), "{\\"error\\":\\"signature expired\\",\\"url\\":\\"%s\\"}", url);
  return cmap(6,
    "status", v_num(FAR_OK == s->far ? 200 : 403),
    "statusText", v_str(FAR_OK == s->far ? "OK" : "Forbidden"),
    "headers", headers,
    "body", v_str(text),
    "json", json_thunk(data),
    "url", v_str(url));
}

// Asks each call, once it has its answer, whether it hides the plain words.
static size_t PLAIN_SEEN = 0;
static size_t PLAIN_HID = 0;

static const char* plain_name(Feature* f) { (void)f; return "plain"; }
static void plain_hook(Feature* f, const char* name, Context* ctx) {
  (void)f;
  if (0 != strcmp(name, "PreResponse")) return;
  char words[256] = "";
  for (size_t i = 0; i < NPLAIN; i++) {
    size_t n = strlen(words);
    snprintf(words + n, sizeof(words) - n, "%s%s", 0 == i ? "" : " ", PLAIN[i]);
  }
  char* shown = clean_str(ctx, words);
  PLAIN_SEEN++;
  if (0 != strcmp(shown, words)) {
    PLAIN_HID++;
    fprintf(stderr, "a call hides plain words: %s\\n", shown);
  }
  free(shown);
}

static const FeatureVT PLAIN_VT = {
  plain_name, capture_active, capture_add_options, capture_init, plain_hook, NULL,
};

// A live client, built the ordinary way: a transfer's redirect is followed
// only on the SDK's own transport. The other origin is one a write may
// follow to when listed.
static ${Name}SDK* capability_sdk(int far, const CapSlot* slot, bool listed,
    voxgig_value* cleanopts, Feature* extra) {
  CapScript* s = (CapScript*)calloc(1, sizeof(CapScript));
  s->far = far;
  s->slot = slot;
  voxgig_value* feature = diagnostics();
  setp(feature, "binary", cmap(2,
    "active", v_bool(false),
    "hosts", listed ? clist(1, v_str(CAP_HOST)) : v_list()));
  if (signing()) setp(feature, "hmac", cmap(1, "active", v_bool(true)));
  PNError* err = NULL;
  ${Name}SDK* sdk = ${ident}_sdk_new(at_path(canaried(true, cmap(4,
    "base", v_str("https://api.example.test"),
    "clean", clean_block(cleanopts),
    "feature", feature,
    "system", cmap(1, "fetch", vfn(capability_fn, s))))), &err);
  if (NULL == sdk) {
    fprintf(stderr, "the capability client was refused: %s\\n", err ? err->msg : "");
    exit(1);
  }
  extend(sdk, extra);
  return sdk;
}

static PNError* transfer(${Name}SDK* sdk, const CapSlot* slot, voxgig_value* ctrl) {
  voxgig_value* held = ctrl ? getp(ctrl, "explain") : NULL;
  Entity* e = sdk_entity(sdk, slot->entity, NULL);
  e->vt->data(e, voxgig_clone(slot->match));
  e->vt->matchv(e, voxgig_clone(slot->match));
  BinaryHandle h = entity_binary(e, '\\0' == slot->slot[0] ? NULL : slot->slot);
  PNError* err = NULL;
  if (slot->read) {
    size_t n = 0;
    uint8_t* got = binary_handle_bytes(&h, NULL, ctrl, &n, &err);
    if (got) push_value("result", voxgig_new_string_n((const char*)got, n));
    free(got);
  } else {
    Entity* r = binary_handle_put(&h, binary_bytes(CONTENT, strlen(CONTENT), NULL, slot->media),
                                  NULL, ctrl, &err);
    if (r) push_value("result", r->vt->data(r, NULL));
  }
  for (PNError* x = err; x; x = x->cause) {
    push_error("error", x);
    push("error:code", strdup(x->code ? x->code : ""));
  }
  push_value("match", e->vt->matchv(e, NULL));
  voxgig_value* explain = ctrl ? getp(ctrl, "explain") : NULL;
  if (v_is_map(explain)) push_value("explain", explain);
  if (v_is_map(held) && held != explain) push_value("explain:held", held);
  return err;
}

// The last sweep: every slot's transfer redirected to a capability URL on
// another origin, every surface searched for its markers, then the control.
static void capability_sweep(void) {
  binary_slots();
  if (0 == NCAP) {
    printf("clean: capability skipped, this SDK declares no binary slot\\n");
    printf("clean: capability swept 0 surface(s), 0 leak(s)\\n");
    return;
  }
  size_t first = NSINKS;
  size_t kept = 0;
  CAP_REACHED = false;
  for (size_t i = 0; i < NCAP; i++) {
    const CapSlot* slot = &CAP_SLOTS[i];
    // A write follows to another origin only where its host is listed.
    for (int l = slot->read ? 1 : 0; l < 2; l++) {
      bool listed = 0 == l;
      for (int far = 0; far < FAR_COUNT; far++) {
        for (int variant = 0; variant < 3; variant++) {
          voxgig_value* ctrl = NULL;
          if (1 == variant) ctrl = cmap(1, "explain", v_map());
          if (2 == variant) ctrl = cmap(2, "throw", v_bool(false), "explain", v_map());
          Feature* plain = (Feature*)calloc(1, sizeof(CaptureFeature));
          plain->vt = &PLAIN_VT;
          ${Name}SDK* sdk = capability_sdk(far, slot, listed, NULL, plain);
          PNError* err = transfer(sdk, slot, ctrl);
          kept += cap_kept(sdk);
          if (!slot->read && !listed && FAR_OK == far && 0 == variant) {
            char label[256];
            snprintf(label, sizeof(label), "an unlisted write of %s/%s must refuse the redirect",
                     slot->entity, slot->slot);
            CHECK_STR_EQ(err ? err->code : NULL, "binary_redirect_refused", label);
          }
        }
      }
    }
  }

  size_t nleaks = 0;
  char found[512];
  for (size_t i = first; i < NSINKS; i++) {
    if (cap_leaks(SINKS[i].text, found, sizeof(found))) {
      fprintf(stderr, "a capability URL leaked through: %s [%s]\\n", SINKS[i].name, found);
      nleaks++;
    }
  }
  printf("clean: capability swept %zu surface(s), %zu leak(s)\\n", NSINKS - first, nleaks);
  CHECK(0 == nleaks, "a capability URL leaked (see above)");
  CHECK(CAP_REACHED, "no transfer reached the other origin: the sweep followed nothing");

  // The URL is a secret of its call: the client keeps none of it, and the
  // plain words beside its signature stay readable.
  printf("clean: capability left %zu value(s) with the client, hid plain words in %zu call(s)\\n",
         kept, PLAIN_HID);
  CHECK_INT_EQ(kept, 0, "a client kept what a capability URL holds after its call");
  CHECK(0 < PLAIN_SEEN, "no call was asked what it hides");
  CHECK(0 == PLAIN_HID, "a call hides plain words (see above)");

  // The negative control: with clean switched off the markers MUST show, or
  // the sweep is blind.
  size_t before = NSINKS;
  PNError* rawerr = transfer(capability_sdk(FAR_TRANSPORT, &CAP_SLOTS[0], true,
                                            cmap(1, "active", v_bool(false)), NULL),
                             &CAP_SLOTS[0], cmap(1, "explain", v_map()));
  CHECK(rawerr != NULL, "a transport failure at the other origin must fail the transfer");
  size_t shown = 0;
  for (size_t i = before; i < NSINKS; i++) {
    if (cap_leaks(SINKS[i].text, found, sizeof(found))) shown++;
  }
  CHECK(0 < shown, "with clean off, nothing showed the capability URL: the sweep is blind");
}

`
}


function cstr(s: string): string {
  return String(s).replace(/\\/g, '\\\\').replace(/"/g, '\\"')
}


export {
  TestClean
}

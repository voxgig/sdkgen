import {
  Content,
  File,
  cleanSkips,
  cmp,
  configDefinition,
  each,
  entityCollection,
  fact,
} from '@voxgig/sdkgen'

import {
  KIT,
} from '@voxgig/apidef'


import { cppAccessor } from './Language_cpp'


// The canary sweep (see TestClean_ts). cpp has no reflection, so the
// operations the ts sweep discovers from the client are emitted from the
// model, each with the path parameters its config points declare, and the
// transport is scripted through `system.fetch`, the seam a closed options
// union leaves for it. A second sweep does the same for a body of bytes.
const TestClean = cmp(function TestClean(props: any) {
  const { model } = props.ctx$
  const authFact = fact(model.main[KIT], 'auth')
  const { target } = props

  const ProjectName = model.const.Name

  const auth = {
    suppressed: authFact.suppressed,
    where: authFact.in,
    name: 'header' === authFact.in
      ? authFact.name.toLowerCase() : authFact.name,
    basic: authFact.basic,
  }

  const configEntity = configDefinition(model, target.name).def.entity || {}

  const rank: Record<string, number> = { list: 0, load: 1 }
  const candidates: Candidate[] = []
  each(entityCollection(model))
    .filter((e: any) => false !== e.active)
    .forEach((entity: any) => {
      const ops = Object.keys(entity.op || {})
        .filter((op) => ['list', 'load', 'create', 'update', 'patch', 'remove'].includes(op))
        .sort((a, b) => (rank[a] ?? 2) - (rank[b] ?? 2))
      for (const op of ops) {
        candidates.push({
          name: entity.name + '.' + op, accessor: cppAccessor(entity.name), op,
          params: pointParams(configEntity[entity.name]?.op?.[op]),
        })
      }
    })

  File({ name: 'clean_test.cpp' }, () =>
    Content(render(ProjectName, auth, candidates, cleanSkips(model))))
})


type Candidate = { name: string, accessor: string, op: string, params: string[] }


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


function candidate(ProjectName: string, c: Candidate): string {
  const call = 'list' === c.op
    ? `auto ents = ent->list(m, ctrl);
        Value out = vlist();
        for (const auto& e : ents) out.as_list()->push_back(e->data());`
    : `Value out = ent->${c.op}(m, ctrl)->data();`
  return `    {"${c.name}", {${c.params.map(cppstr).join(', ')}},
     [](${ProjectName}SDK& c, const Value& m, const Value& ctrl, Value* match) -> Value {
      auto ent = c.${c.accessor}();
      try {
        ${call}
        if (match) *match = ent->match();
        return out;
      } catch (...) {
        if (match) *match = ent->match();
        throw;
      }
    },
     [](${ProjectName}SDK& c, const Value& m, const Value& callopts) -> std::vector<Value> {
      return c.${c.accessor}()->stream(${cppstr(c.op)}, m, callopts);
    }},`
}


function render(
  ProjectName: string,
  auth: { suppressed: boolean, where: string, name: string, basic: boolean },
  candidates: Candidate[],
  skips: { body: string, raw: string[], answer: string },
): string {
  return `// Generated canary sweep: no credential and no body of bytes leaves this
// SDK in any form. Mirrors test/clean.test.ts in the ts reference. Do not
// hand-edit.

#include <algorithm>
#include <functional>
#include <iostream>
#include <stdexcept>
#include <map>
#include <string>
#include <vector>

#include "testlib.hpp"

using namespace sdk;

// Generated: the credential's wire placement is fixed when the SDK is built.
static const bool AUTH_SUPPRESSED = ${auth.suppressed ? 'true' : 'false'};
static const std::string AUTH_WHERE = ${cppstr(auth.where)};
static const std::string AUTH_NAME = ${cppstr(auth.name)};

static const std::string CANARY_APIKEY = "CANARY-APIKEY-k9x2m7q4p1";
static const std::string CANARY_SECRET = "CANARY-SECRET-w3e8r5t2y6";
static const std::string CANARY_HEADER = "CANARY-HEADER-z1x4c7v0b3";
static const std::string CANARY_VALUE = "CANARY-VALUE-n5m8b2v9c4";

static const std::string MASK = "[redacted]";

// The marker a body of bytes carries.
static const std::string CONTENT = "CANARY-CONTENT-b7n3v9x1c5";

// The marker a response of bytes carries, read into text and marked
// unreadable, as a transport answering through the fetch seam hands it on.
static const std::string RESPONSE = "CANARY-RESPONSE-k2m8q4w6z0";

// A secret that the SDK is never told of, which only its field's name gives away.
static const std::string FIELD = "CANARY-FIELD-h4g7j2k9l1";


struct Sink {
  std::string name;
  std::string text;
};


// Every other credential record holds a canary of its own, which the client
// registers by the record's secret flag, wherever the model moves it.
static std::vector<std::pair<std::string, std::string>> records() {
  Value filled = sdktest::credential(CANARY_APIKEY.c_str(), CANARY_SECRET.c_str());
  std::vector<std::pair<std::string, std::string>> out;
  for (const OptionEntry* e : util::optionEntries()) {
    if (!e->active || !e->secret || sdktest::lookupAt(filled, sdktest::settingPath(e->id), nullptr)) continue;
    std::string bare;
    for (char c : e->id) {
      if (ascii::alnum(c)) bare += c;
    }
    out.push_back({e->id, "CANARY-RECORD" + std::to_string(out.size()) + "-" + bare + "-q7w3e1"});
  }
  return out;
}

// Every form a canary can travel in.
static std::vector<std::string> canaryForms() {
  std::vector<std::string> out;
  for (const std::string& v : {CANARY_APIKEY, CANARY_SECRET, CANARY_HEADER, CANARY_VALUE}) {
    out.push_back(v);
    out.push_back(util::cleanBase64(v));
    out.push_back(Struct::escurl(Value(v)));
  }
  out.push_back(util::cleanBase64(CANARY_APIKEY + ":" + CANARY_SECRET));
  for (const auto& record : records()) {
    out.push_back(record.second);
    out.push_back(util::cleanBase64(record.second));
    out.push_back(Struct::escurl(Value(record.second)));
  }
  return out;
}


static std::vector<std::string> leaks(const std::string& text) {
  std::vector<std::string> out;
  for (const auto& f : canaryForms()) {
    if (std::string::npos != text.find(f)) out.push_back(f);
  }
  return out;
}


// The forms bytes travel in once copied: the text, and with the whitespace
// of a pretty print dropped, a list of byte values, hex, base64.
static std::vector<std::string> contentLeaks(const std::string& text,
                                             const std::string& marker = CONTENT) {
  static const char* DIGITS[2] = {"0123456789abcdef", "0123456789ABCDEF"};
  std::string flat;
  for (char c : text) {
    if (!ascii::space(c)) flat.push_back(c);
  }
  std::string values;
  std::string hex[2];
  for (unsigned char c : marker) {
    values += (values.empty() ? "" : ",") + std::to_string(static_cast<int>(c));
    for (int i = 0; i < 2; i++) {
      hex[i].push_back(DIGITS[i][c >> 4]);
      hex[i].push_back(DIGITS[i][c & 0x0f]);
    }
  }
  std::vector<std::string> found;
  if (std::string::npos != text.find(marker)) found.push_back("text");
  if (std::string::npos != flat.find(values)) found.push_back("byte values");
  if (std::string::npos != flat.find(hex[0]) || std::string::npos != flat.find(hex[1])) {
    found.push_back("hex");
  }
  if (std::string::npos != flat.find(util::cleanBase64(marker))) found.push_back("base64");
  return found;
}


// Header maps keep the caller's spelling; the assertion should not care.
static Value header(const Value& map, const std::string& name) {
  if (!map.is_map()) return Value::undef();
  std::string lname = name;
  for (auto& c : lname) c = ascii::lower(c);
  for (const auto& kv : *map.as_map()) {
    std::string k = kv.first;
    for (auto& c : k) c = ascii::lower(c);
    if (k == lname) return kv.second;
  }
  return Value::undef();
}


static bool endsWith(const std::string& s, const std::string& suf) {
  return s.size() >= suf.size() && 0 == s.compare(s.size() - suf.size(), suf.size(), suf);
}


static void addForms(std::vector<Sink>& sinks, const std::string& name, const Value& val) {
  sinks.push_back({name + ":json", vs::jsonify(val, 0)});
  sinks.push_back({name + ":string", Struct::stringify(val)});
}


static void addError(std::vector<Sink>& sinks, const std::string& name, const SdkErrorPtr& err) {
  sinks.push_back({name + ":what", std::string(err->what())});
  sinks.push_back({name + ":string", err->to_string()});
  addForms(sinks, name + ":value", err->toValue());
  addForms(sinks, name + ":spec", err->spec);
  addForms(sinks, name + ":result", err->result);
}


// Captures the serialised context from inside the pipeline: what a hook
// author would hand to a logger.
class CaptureFeature : public BaseFeature {
public:
  std::vector<Sink>* sinks;
  explicit CaptureFeature(std::vector<Sink>* sinks_)
      : BaseFeature("capture", "0.0.1", true), sinks(sinks_) {}
  void preRequest(CtxPtr ctx) override { sinks->push_back({"ctx@PreRequest", ctx->to_string()}); }
  void preResponse(CtxPtr ctx) override { sinks->push_back({"ctx@PreResponse", ctx->to_string()}); }
  void preUnexpected(CtxPtr ctx) override { sinks->push_back({"ctx@PreUnexpected", ctx->to_string()}); }
};


// A feature that throws from inside the pipeline, quoting the request it
// saw: an exception makeError never handled. Its variant throws again from
// PreUnexpected, which makeError fires once it has cleaned its own error.
class ThrowFeature : public BaseFeature {
public:
  bool unexpected;
  explicit ThrowFeature(bool unexpected_ = false)
      : BaseFeature("throwhook", "0.0.1", true), unexpected(unexpected_) {}
  void preResponse(CtxPtr ctx) override {
    throw std::runtime_error("hook saw " + vs::jsonify(ctx->spec ? ctx->spec->toValue() : Value::undef(), 0));
  }
  void preUnexpected(CtxPtr ctx) override {
    if (unexpected) {
      throw std::runtime_error("hook saw " + vs::jsonify(ctx->spec ? ctx->spec->toValue() : Value::undef(), 0));
    }
  }
};


// Features that fail the operation with the SDK's own error, whose code
// quotes a registered value: one refuses it as rbac does, and records the
// error PreUnexpected hands a hook; the other throws it.
class DenyFeature : public BaseFeature {
public:
  std::vector<Sink>* sinks;
  explicit DenyFeature(std::vector<Sink>* sinks_)
      : BaseFeature("denyhook", "0.0.1", true), sinks(sinks_) {}
  void prePoint(CtxPtr ctx) override {
    ctx->out.pointError = ctx->makeError("denied:" + CANARY_VALUE, "denied");
  }
  void preUnexpected(CtxPtr ctx) override {
    if (ctx->ctrl->err) addError(*sinks, "error", ctx->ctrl->err);
  }
};

class RaiseFeature : public BaseFeature {
public:
  RaiseFeature() : BaseFeature("raisehook", "0.0.1", true) {}
  void preResponse(CtxPtr) override {
    throw std::make_shared<SdkError>("raised:" + CANARY_VALUE, "raised", nullptr);
  }
};


// A stream whose producer fails while the caller consumes it, quoting a
// credential.
class StreamThrowFeature : public BaseFeature {
public:
  StreamThrowFeature() : BaseFeature("streamthrow", "0.0.1", true) {}
  void preDone(CtxPtr ctx) override {
    if (!ctx->result) return;
    ctx->result->stream = []() -> std::vector<Value> {
      throw std::runtime_error("stream saw " + CANARY_APIKEY);
    };
  }
};


// A stream that succeeds, so the pipeline's terminal step never runs.
class StreamOkFeature : public BaseFeature {
public:
  StreamOkFeature() : BaseFeature("streamok", "0.0.1", true) {}
  void preDone(CtxPtr ctx) override {
    if (!ctx->result) return;
    std::vector<Value> items;
    Value data = ctx->result->resdata;
    if (data.is_list()) {
      for (const auto& item : *data.as_list()) items.push_back(item);
    } else if (!is_nullish(data)) {
      items.push_back(data);
    }
    ctx->result->stream = [items]() { return items; };
  }
};


// A sink callable: records every form of the record it receives.
static Value capture(std::vector<Sink>* sinks, const std::string& name, int at) {
  vs::Injector fn = [sinks, name, at](vs::Injection&, const Value& args, const std::string&,
                                      const Value&) -> Value {
    addForms(*sinks, name, vs::getelem(args, Value(int64_t(at))));
    return Value::undef();
  };
  return Value(fn);
}


static Value response(int status, const Value& data, const Value& headers) {
  Value h = vmap({{"content-type", Value("application/json")}});
  if (headers.is_map()) {
    for (const auto& kv : *headers.as_map()) map_put(h, kv.first, kv.second);
  }
  Value out = vmap();
  map_put(out, "status", Value(status));
  map_put(out, "statusText", Value(status < 400 ? "OK" : "ERR"));
  map_put(out, "body", Value(vs::jsonify(data, 0)));
  map_put(out, "json", json_thunk(data));
  map_put(out, "headers", h);
  return out;
}


// A response under the type it declares, as a transport hands one on: read
// into text, and marked where it did not read as JSON.
static Value textResponse(int status, const std::string& type, const std::string& text) {
  Value data = Value::undef();
  try {
    data = vs::parse_json(text);
  } catch (const std::exception&) {
  }
  Value out = vmap();
  map_put(out, "status", Value(status));
  map_put(out, "statusText", Value(status < 400 ? "OK" : "ERR"));
  map_put(out, "body", Value(text));
  map_put(out, "json", json_thunk(data));
  map_put(out, "unreadable", Value(data.is_undef()));
  map_put(out, "headers", vmap({{"content-type", Value(type)}}));
  return out;
}

static Value bytesResponse(int status, const std::string& type) {
  return textResponse(status, type, RESPONSE);
}


struct Scenario {
  std::string name;
  std::function<Value(const std::string&, const Value&)> respond;
};


static std::vector<Scenario> scenarios() {
  return {
    {"ok", [](const std::string&, const Value&) {
      return response(200, vmap({{"id", Value("i1")}, {"name", Value("n1")}}),
                      vmap({{"x-session-token", Value("RESP-TOKEN-a1b2c3d4e5")}}));
    }},
    {"notfound", [](const std::string&, const Value&) {
      return response(404, vmap({{"error", Value("no such record")}}), Value::undef());
    }},
    {"server", [](const std::string&, const Value&) {
      return response(500, vmap({{"error", Value("boom")}}), Value::undef());
    }},
    {"transport", [](const std::string& url, const Value&) -> Value {
      throw std::make_shared<SdkError>("fetch_fail",
        "socket hang up (URL was: \\"" + url + "\\")", nullptr);
    }},
    {"notjson", [](const std::string&, const Value&) {
      vs::Injector broken = [](vs::Injection&, const Value&, const std::string&,
                               const Value&) -> Value {
        throw std::make_shared<SdkError>("json_parse", "Unexpected token < in JSON", nullptr);
      };
      Value out = vmap();
      map_put(out, "status", Value(200));
      map_put(out, "statusText", Value("OK"));
      map_put(out, "body", Value("<html>"));
      map_put(out, "json", Value(broken));
      map_put(out, "headers", vmap());
      return out;
    }},
  };
}


static bool hasFeature(const std::string& name) {
  Value fm = Helpers::toMapAny(getp(sharedConfig(), "feature"));
  return fm.is_map() && !getp(fm, name).is_undef();
}


// The options the set of a default client binds, its credential's first.
static std::vector<std::string> keys() { return sdktest::setIds(sdktest::setOf(vmap())); }

// The values a sweep's client registers. Where the client takes no
// credential, nothing else registers the credential canary the scenarios quote.
static Value values() {
  Value out = vlist({Value(CANARY_VALUE)});
  if (keys().empty()) out.as_list()->push_back(Value(CANARY_APIKEY));
  return out;
}

// The credential canaries at the options the first set binds, the second
// only where asked, and the rest.
static Value canaried(bool second, const Value& rest = Value::undef()) {
  Value opts = sdktest::credential(CANARY_APIKEY.c_str(), second ? CANARY_SECRET.c_str() : nullptr);
  if (rest.is_map()) {
    for (const auto& kv : *rest.as_map()) sdktest::placeAt(opts, kv.first, kv.second);
  }
  return opts;
}

// The same with every other credential record's canary.
static Value recorded(const Value& opts) {
  for (const auto& record : records()) {
    sdktest::placeAt(opts, sdktest::settingPath(record.first), Value(record.second));
  }
  return opts;
}

// Offline, as every generated suite is: test mode resolves a required server
// variable to test-<name>, and with the test feature off the scenario's own
// transport answers.
static Value offline(const Value& opts) {
  Value out = vmap();
  if (opts.is_map()) {
    for (const auto& kv : *opts.as_map()) map_put(out, kv.first, kv.second);
  }
  if (hasFeature("test") && !sdktest::lookupAt(out, "feature.test.active", nullptr)) {
    sdktest::placeAt(out, "feature.test.active", Value(false));
  }
  map_put(out, "test", vmap({{"active", Value(true)}}));
  return out;
}

// A client the sweep cannot build leaves nothing swept: a harness error, not
// a leak.
static std::shared_ptr<${ProjectName}SDK> construct(const Value& opts) {
  const std::string harness = "clean harness: the client could not be constructed, so nothing was swept: ";
  try {
    return std::make_shared<${ProjectName}SDK>(sdktest::atPath(offline(opts)));
  } catch (const SdkErrorPtr& e) {
    throw std::runtime_error(harness + e->msg);
  } catch (const std::exception& e) {
    throw std::runtime_error(harness + e.what());
  }
}

// A set that only signs places no credential in the request: its signature
// is written on the transport's own copy, which no diagnostic reads.
static bool signing() {
  auto sdk = construct(canaried(true));
  Value name = Struct::getpath(sdktest::atHome(sdk->options()), {"auth", "scheme"});
  Value sets = getp(sdk->getRootCtx()->config, "sets");
  if (!sets.is_list()) return false;
  for (const auto& set : *sets.as_list()) {
    Value held = getp(set, "scheme");
    if (name != getp(set, "name") || !held.is_list()) continue;
    return std::all_of(held.as_list()->begin(), held.as_list()->end(),
                       [](const Value& s) { return "hmac" == as_str(getp(s, "kind")); });
  }
  return false;
}

// The diagnostic features this SDK has, each with a capturing sink.
static Value diagnostics(std::vector<Sink>* sinks) {
  Value feature = vmap();
  if (hasFeature("log")) {
    // The log feature hands [level, record] to its logger.
    map_put(feature, "log", vmap({{"active", Value(true)}, {"logger", capture(sinks, "log", 1)}}));
  }
  if (hasFeature("debug")) {
    map_put(feature, "debug", vmap({{"active", Value(true)}, {"trace", Value(true)}, {"sink", capture(sinks, "debug", 0)}}));
  }
  if (hasFeature("audit")) {
    map_put(feature, "audit", vmap({{"active", Value(true)}, {"sink", capture(sinks, "audit", 0)}}));
  }
  if (hasFeature("telemetry")) {
    map_put(feature, "telemetry", vmap({{"active", Value(true)}, {"exporter", capture(sinks, "telemetry", 0)}}));
  }
  if (hasFeature("cost")) {
    map_put(feature, "cost", vmap({{"active", Value(true)}, {"sink", capture(sinks, "cost", 0)}}));
  }
  if (hasFeature("metrics")) map_put(feature, "metrics", vmap({{"active", Value(true)}}));
  if (hasFeature("clienttrack")) map_put(feature, "clienttrack", vmap({{"active", Value(true)}}));
  return feature;
}

static std::shared_ptr<${ProjectName}SDK> makeSdk(const Scenario& scenario, std::vector<Sink>* sinks,
                                              const Value& cleanopts,
                                              FeaturePtr extra = nullptr,
                                              const Value& auth = Value::undef()) {
  Value feature = diagnostics(sinks);

  Scenario sc = scenario;
  vs::Injector fetch = [sc](vs::Injection&, const Value& args, const std::string&,
                            const Value&) -> Value {
    Value url = vs::getelem(args, Value(int64_t(0)));
    Value fetchdef = vs::getelem(args, Value(int64_t(1)));
    return sc.respond(url.is_string() ? url.as_string() : "", fetchdef);
  };

  Value clean = vmap({{"values", values()}});
  if (cleanopts.is_map()) {
    for (const auto& kv : *cleanopts.as_map()) map_put(clean, kv.first, kv.second);
  }

  Value opts = recorded(canaried(true, vmap({
    {"headers", vmap({{"X-Custom-Token", Value(CANARY_HEADER)}})},
    {"clean", clean},
    {"feature", feature},
    {"system", vmap({{"fetch", Value(fetch)}})},
  })));
  if (auth.is_map()) map_put(opts, "auth", auth);
  auto sdk = construct(opts);
  sdk->getRootCtx()->utility->featureAdd(sdk->getRootCtx(), std::make_shared<CaptureFeature>(sinks));
  if (extra) sdk->getRootCtx()->utility->featureAdd(sdk->getRootCtx(), extra);
  return sdk;
}


struct Candidate {
  std::string name;
  std::vector<std::string> params;
  // The operation's data, and the match its entity then holds.
  std::function<Value(${ProjectName}SDK&, const Value&, const Value&, Value*)> run;
  std::function<std::vector<Value>(${ProjectName}SDK&, const Value&, const Value&)> stream;
};


struct Target {
  int index;
  Value match;
};


// Generated from the model: every operation the active entities declare,
// with the path parameters its points declare.
static std::vector<Candidate> candidates() {
  return {
${candidates.map((c) => candidate(ProjectName, c)).join('\n')}
  };
}


// The operation a candidate names, and the points it has in the client's config.
static std::pair<std::string, Value> opPoints(${ProjectName}SDK& sdk, const Candidate& cand) {
  size_t dot = cand.name.find('.');
  if (std::string::npos == dot) return {"", Value::undef()};
  std::string op = cand.name.substr(dot + 1);
  Value entities = getp(sdk.getRootCtx()->config, "entity");
  return {op, getp(getp(getp(getp(entities, cand.name.substr(0, dot)), "op"), op), "points")};
}


// Generated: the operations that answer a plain call with text or bytes.
static const std::vector<std::string> RAW_ANSWERS = {${skips.raw.map(cppstr).join(', ')}};


// The first operation that completes against a plain 200: with no
// arguments, else with every path parameter its points declare filled in.
// With data asked for, the first whose answer the SDK reads.
static Target usableOp(const std::vector<Candidate>& cands, bool data = false) {
  vs::Injector fetch = [](vs::Injection&, const Value&, const std::string&, const Value&) -> Value {
    return response(200, vmap({{"id", Value("i1")}}), Value::undef());
  };
  auto plain = construct(canaried(false, vmap({{"system", vmap({{"fetch", Value(fetch)}})}})));
  for (size_t i = 0; i < cands.size(); i++) {
    if (data && 0 < std::count(RAW_ANSWERS.begin(), RAW_ANSWERS.end(), cands[i].name)) continue;
    Value filled = vmap();
    for (const auto& p : cands[i].params) map_put(filled, p, Value("p1"));
    for (const Value& match : {vmap(), filled}) {
      try {
        cands[i].run(*plain, Struct::clone(match), vmap(), nullptr);
        return {static_cast<int>(i), match};
      } catch (const SdkErrorPtr&) {
        continue;
      } catch (const std::exception&) {
        continue;
      }
    }
  }
  return {-1, Value::undef()};
}


static const char* NOTHING_TO_SWEEP =
  "SKIP: no operation of this SDK completes against a plain 200; nothing to sweep";

// Generated: why no body of bytes is swept, "" where a write sends one, and why
// no answer is.
static const std::string NO_BODY = ${cppstr(skips.body)};
static const std::string NO_ANSWER = ${cppstr(skips.answer)};

// Skips a sweep of a body of bytes, where no write sends one.
static void skipBody() {
  ASSERT_TRUE(!NO_BODY.empty(), "a write of this SDK sends a binary body, and no accessor reaches it");
  std::cout << "SKIP: " << NO_BODY << std::endl;
}

static const char* NO_LINK =
  "SKIP: no answer of this SDK hands out a link to a file; nothing to sweep";


struct PointTarget {
  Target target;
  Value point;
};


// What a call on the point must carry: its path parameters, and the fields
// its selector requires.
static Value callMatch(const Value& point) {
  Value match = vmap();
  Value params = getp(getp(point, "args"), "params");
  if (params.is_list()) {
    for (const Value& p : *params.as_list()) {
      Value pname = getp(p, "name");
      if (pname.is_string()) map_put(match, pname.as_string(), Value("p1"));
    }
  }
  Value exist = getp(getp(point, "select"), "exist");
  if (exist.is_list()) {
    for (const Value& f : *exist.as_list()) {
      if (f.is_string() && getp(match, f.as_string()).is_undef()) map_put(match, f.as_string(), Value("p1"));
    }
  }
  return match;
}

// The first operation with a point that is wanted, with every path parameter
// of that point filled in, and that point.
static PointTarget pointOp(const std::vector<Candidate>& cands,
                           const std::function<bool(const Value&, const std::string&)>& wanted) {
  auto plain = construct(canaried(false));
  for (size_t i = 0; i < cands.size(); i++) {
    std::pair<std::string, Value> found = opPoints(*plain, cands[i]);
    if (!found.second.is_list()) continue;
    for (const Value& point : *found.second.as_list()) {
      if (!wanted(point, found.first)) continue;
      Value match = callMatch(point);
      Value action = getp(getp(point, "select"), "$action");
      if (!is_nullish(action)) map_put(match, "$action", action);
      return {{static_cast<int>(i), match}, point};
    }
  }
  return {{-1, Value::undef()}, Value::undef()};
}

// The first write that sends a raw body the model marks binary.
static PointTarget binaryOp(const std::vector<Candidate>& cands) {
  return pointOp(cands, [](const Value& point, const std::string& op) {
    Value body = getp(point, "body");
    return ("create" == op || "patch" == op || "update" == op) &&
      getp(body, "kind") == Value("raw") && is_true(getp(body, "binary"));
  });
}

// One whose answer hands out a link to a file.
static PointTarget linkOp(const std::vector<Candidate>& cands) {
  return pointOp(cands, [](const Value& point, const std::string&) { return getp(point, "links").is_list(); });
}


// A raw body, when one is given, travels beside the match.
static SdkErrorPtr drive(${ProjectName}SDK& sdk, const Candidate& cand, const Target& target,
                         const Value& ctrl, std::vector<Sink>& sinks,
                         const Value& body = Value::undef()) {
  // A caller may keep the record it passed rather than read ctrl.explain.
  Value held = getp(ctrl, "explain");
  SdkErrorPtr err;
  Value out = Value::undef();
  Value match = Value::undef();
  bool got = false;
  Value args = Struct::clone(target.match);
  if (!body.is_undef()) map_put(args, "$body", body);
  try {
    out = cand.run(sdk, args, ctrl, &match);
    got = true;
  } catch (const SdkErrorPtr& e) {
    err = e;
  } catch (const std::exception& e) {
    // Escaped the pipeline raw: swept as it is.
    err = std::make_shared<SdkError>("escaped", e.what(), nullptr);
  }
  if (err) addError(sinks, "error", err);
  if (got) addForms(sinks, "result", out);
  // Raw, as a caller copying the match into another query reads it.
  addForms(sinks, "match", match);
  Value explain = getp(ctrl, "explain");
  if (explain.is_map()) addForms(sinks, "explain", explain);
  if (held.is_map() && (!explain.is_map() || held.as_map() != explain.as_map())) {
    addForms(sinks, "explain:held", held);
  }
  return err;
}


struct Variant {
  std::string name;
  std::function<Value()> ctrl;
};


static std::vector<Variant> variants() {
  return {
    {"throw", []() { return vmap(); }},
    {"explain", []() { return vmap({{"explain", vmap()}}); }},
    {"nothrow", []() { return vmap({{"throw", Value(false)}, {"explain", vmap()}}); }},
  };
}


static void no_credential_leaves_the_sdk() {
  std::vector<Candidate> cands = candidates();
  Target target = usableOp(cands);
  if (0 > target.index) {
    std::cout << NOTHING_TO_SWEEP << std::endl;
    return;
  }
  const Candidate& cand = cands[target.index];

  std::vector<Sink> sinks;
  std::map<std::string, SdkErrorPtr> errors;
  std::map<std::string, Value> explains;

  for (const Scenario& scenario : scenarios()) {
    for (const Variant& variant : variants()) {
      auto sdk = makeSdk(scenario, &sinks, Value::undef());
      Value ctrl = variant.ctrl();
      SdkErrorPtr err = drive(*sdk, cand, target, ctrl, sinks);
      std::string key = scenario.name + "/" + variant.name;
      if (err) errors[key] = err;
      Value explain = getp(ctrl, "explain");
      if (explain.is_map()) explains[key] = explain;
      sinks.push_back({"sdk:string", sdk->to_string()});
    }
  }

  // A name given at run time replaces the declared one: the match leaves out
  // whichever name prepareAuth placed. A set of several schemes takes no
  // name.
  if (sdktest::setSchemes(sdktest::setOf(vmap())).size() < 2) {
    drive(*makeSdk(scenarios()[0], &sinks, Value::undef(), nullptr, vmap({{"name", Value("zzcred")}})),
          cand, target, vmap(), sinks);
  }

  // A credential mistyped as a map is rejected by validation, whose message
  // quotes the value it rejected; with and without a clean block.
  for (int c = 0; !keys().empty() && c < 2; c++) {
    SdkErrorPtr rejected;
    Value mistyped = vmap();
    sdktest::placeAt(mistyped, keys()[0], vmap({{"value", Value(CANARY_APIKEY)}}));
    if (0 == c) sdktest::placeAt(mistyped, "clean", vmap({{"values", vlist({Value(CANARY_VALUE)})}}));
    try {
      std::make_shared<${ProjectName}SDK>(sdktest::atPath(offline(mistyped)));
    } catch (const SdkErrorPtr& e) {
      rejected = e;
    }
    ASSERT_TRUE((bool)rejected, "a credential mistyped as a map should be rejected");
    if (rejected) addError(sinks, "rejected", rejected);
  }

  // An exception a feature hook throws, quoting the request, skips makeError;
  // the variant throws again from PreUnexpected. Both run with explain on.
  for (bool unexpected : {false, true}) {
    auto hooked = makeSdk(scenarios()[0], &sinks, Value::undef(), std::make_shared<ThrowFeature>(unexpected));
    SdkErrorPtr hookerr = drive(*hooked, cand, target, vmap({{"explain", vmap()}}), sinks);
    ASSERT_TRUE((bool)hookerr, "the throwing hook should fail the operation");
  }

  // A feature's own error keeps its code, which is cleaned like the message:
  // returned, handed to a hook, thrown by a hook, and cleaned by cleanError.
  auto denier = makeSdk(scenarios()[0], &sinks, Value::undef(), std::make_shared<DenyFeature>(&sinks));
  SdkErrorPtr denied = drive(*denier, cand, target, vmap(), sinks);
  ASSERT_TRUE((bool)denied, "the refusing hook should fail the operation");
  auto raiser = makeSdk(scenarios()[0], &sinks, Value::undef(), std::make_shared<RaiseFeature>());
  SdkErrorPtr raised = drive(*raiser, cand, target, vmap(), sinks);
  ASSERT_TRUE((bool)raised, "the raising hook should fail the operation");
  auto stepped = std::make_shared<SdkError>("stepped:" + CANARY_VALUE, "stepped", nullptr);
  util::cleanError(denier->getRootCtx(), stepped);
  addError(sinks, "stepped", stepped);

  // Consuming a stream runs inside the same catch path as the operation, and
  // the explain record the caller passed is cleaned however the stream ends.
  const std::vector<std::pair<std::string, FeaturePtr>> streams = {
    {"stream", std::make_shared<StreamThrowFeature>()},
    {"stream-ok", std::make_shared<StreamOkFeature>()},
    {"stream-plain", nullptr},
  };
  for (const auto& [name, extra] : streams) {
    auto streamed = makeSdk(scenarios()[0], &sinks, Value::undef(), extra);
    Value explain = vmap();
    Value callopts = vmap({{"ctrl", vmap({{"explain", explain}})}});
    bool streamraised = false;
    try {
      for (const Value& item : cand.stream(*streamed, Struct::clone(target.match), callopts)) (void)item;
    } catch (const SdkErrorPtr& e) {
      streamraised = true;
      addError(sinks, name, e);
    } catch (const std::exception& e) {
      streamraised = true;
      sinks.push_back({name + ":what", std::string(e.what())});
    }
    ASSERT_TRUE(("stream" == name) == streamraised, name + ": only the failing stream throws");
    ASSERT_TRUE(0 < explain.as_map()->size(), name + ": the explain record was not filled");
    addForms(sinks, name + ":explain", explain);
  }

  // A client given no clean block at all masks by the schema defaults.
  Scenario notfoundsc = scenarios()[1];
  vs::Injector barefetch = [notfoundsc](vs::Injection&, const Value& args, const std::string&,
                                        const Value&) -> Value {
    Value url = vs::getelem(args, Value(int64_t(0)));
    return notfoundsc.respond(url.is_string() ? url.as_string() : "", vs::getelem(args, Value(int64_t(1))));
  };
  auto bare = construct(recorded(canaried(true, vmap({
    {"headers", vmap({{"X-Custom-Token", Value(CANARY_HEADER)}})},
    {"system", vmap({{"fetch", Value(barefetch)}})},
  }))));
  SdkErrorPtr barerr = drive(*bare, cand, target, vmap(), sinks);
  ASSERT_TRUE((bool)barerr, "the 404 scenario must throw without a clean block");

  // The raw path returns its failure rather than throwing it.
  Value direct = makeSdk(scenarios()[3], &sinks, Value::undef())->direct(vmap({{"path", Value("raw")}}));
  ASSERT_TRUE(is_false(getp(direct, "ok")), "a transport failure should fail direct()");
  addForms(sinks, "direct", direct);

  // The clean registry holds every credential in plain form, and is no option.
  {
    Value held = sdktest::atHome(construct(canaried(false))->options());
    std::string heldjson = vs::jsonify(held, 0);
    Value kept;
    ASSERT_TRUE(keys().empty() || (sdktest::lookupAt(held, keys()[0], &kept) && kept.is_string() &&
                                   CANARY_APIKEY == kept.as_string()),
                "options() keeps the caller's credential");
    std::string heldrest = heldjson;
    size_t at = heldrest.find(CANARY_APIKEY);
    if (std::string::npos != at) heldrest.erase(at, CANARY_APIKEY.size());
    ASSERT_TRUE(leaks(heldrest).empty(),
                "options() carries a credential beyond the option the caller set: " + heldjson);
  }

  std::string leaked;
  int leakcount = 0;
  for (const Sink& s : sinks) {
    std::vector<std::string> found = leaks(s.text);
    if (found.empty()) continue;
    leakcount++;
    if (!leaked.empty()) leaked += "; ";
    leaked += s.name + " [";
    for (size_t i = 0; i < found.size(); i++) leaked += (0 < i ? ", " : "") + found[i];
    leaked += "]";
  }

  std::cout << "clean: swept " << sinks.size() << " surface(s), " << leakcount << " leak(s)"
            << std::endl;
  std::vector<std::pair<std::string, std::string>> carried = records();
  std::string paths;
  for (const auto& record : carried) paths += (paths.empty() ? ": " : ", ") + sdktest::pathOf(record.first);
  std::cout << "clean: " << carried.size() << " other credential record(s) carried a canary" << paths
            << std::endl;

  ASSERT_EQ(leakcount, 0, "credential leaked through: " + leaked);

  // The positive half: the slot the credential travelled in is masked, and
  // an unregistered token in a response header is masked by name.
  auto nf = errors.find("notfound/throw");
  ASSERT_TRUE(errors.end() != nf, "the 404 scenario must throw");
  if (errors.end() != nf) {
    SdkErrorPtr notfound = nf->second;
    ASSERT_EQ(notfound->status, 404, "the 404 scenario reports its status");
    Value spec = notfound->spec;
    if (!AUTH_SUPPRESSED && !signing()) {
      if ("query" == AUTH_WHERE) {
        ASSERT_EQ_VAL(header(getp(spec, "query"), AUTH_NAME), Value(MASK), "query credential masked");
      } else if ("cookie" == AUTH_WHERE) {
        std::string cookie = Struct::stringify(header(getp(spec, "headers"), "cookie"));
        ASSERT_TRUE(std::string::npos != cookie.find(MASK), "cookie: " + cookie);
      } else {
        std::string cred = Struct::stringify(header(getp(spec, "headers"), AUTH_NAME));
        ASSERT_TRUE(endsWith(cred, MASK), AUTH_NAME + ": " + cred);
      }
    }
    ASSERT_EQ_VAL(header(getp(spec, "headers"), "x-custom-token"), Value(MASK),
                  "custom token header masked");
  }
  if (denied) ASSERT_TRUE(denied->code == "denied:" + MASK, "refusal code: " + denied->code);
  if (raised) ASSERT_TRUE(raised->code == "raised:" + MASK, "raised code: " + raised->code);
  ASSERT_TRUE(stepped->code == "stepped:" + MASK, "stepped code: " + stepped->code);
  if (barerr) {
    ASSERT_EQ_VAL(header(getp(barerr->spec, "headers"), "x-custom-token"), Value(MASK),
                  "no clean block: custom token header masked");
  }

  auto ex = explains.find("ok/explain");
  Value result = explains.end() == ex ? Value::undef() : getp(ex->second, "result");
  ASSERT_TRUE(result.is_map(), "the explain record should carry the result");
  ASSERT_EQ_VAL(header(getp(result, "headers"), "x-session-token"), Value(MASK),
                "response token header masked");
}


static void the_sweep_can_see_a_leak() {
  std::vector<Candidate> cands = candidates();
  Target target = usableOp(cands);
  if (0 > target.index) {
    std::cout << NOTHING_TO_SWEEP << std::endl;
    return;
  }

  std::vector<Sink> sinks;
  auto sdk = makeSdk(scenarios()[1], &sinks, vmap({{"active", Value(false)}}));
  SdkErrorPtr err = drive(*sdk, cands[target.index], target, vmap(), sinks);
  ASSERT_TRUE((bool)err, "the 404 scenario must throw");
  if (!err) return;

  int leaked = 0;
  for (const Sink& s : sinks) {
    if (!leaks(s.text).empty()) leaked++;
  }
  ASSERT_TRUE(0 < leaked, "with clean off, nothing showed the canary: the sweep is blind");

  if (!AUTH_SUPPRESSED && !signing()) {
    std::string text = vs::jsonify(err->spec, 0);
    // Of two schemes that share a name, only the later one's value goes out.
    std::vector<std::string> given = {CANARY_APIKEY, CANARY_SECRET, util::cleanBase64(CANARY_APIKEY + ":" + CANARY_SECRET)};
    for (const auto& record : records()) given.push_back(record.second);
    ASSERT_TRUE(std::any_of(given.begin(), given.end(),
                            [&](const std::string& value) { return std::string::npos != text.find(value); }),
                "the raw spec should carry the credential when clean is off");
  }

  // Explaining a failure must not cost it its error.
  std::vector<Sink> quiet;
  auto explainer = makeSdk(scenarios()[1], &quiet, vmap({{"active", Value(false)}}));
  SdkErrorPtr explained = drive(*explainer, cands[target.index], target,
                                vmap({{"explain", vmap()}}), quiet);
  ASSERT_TRUE(explained && explained->msg == err->msg,
              "with clean off, explain lost the error: " + (explained ? explained->msg : "<none>"));
}


// A registered value used as a property name is masked; names that mask
// alike are all kept.
static void a_registered_value_used_as_a_name_is_masked() {
  auto sdk = construct(vmap({
    {"clean", vmap({{"values", vlist({Value("ZZVAL-abc123"), Value("ZZVAL-xyz789")})}})},
  }));
  Value out = util::clean(sdk->getRootCtx(), vmap({
    {"ZZVAL-abc123", Value(1)}, {"ZZVAL-xyz789", Value(2)}, {"plain", Value(3)},
  }));
  std::vector<std::string> keys;
  for (const auto& kv : *out.as_map()) keys.push_back(kv.first);
  ASSERT_TRUE((keys == std::vector<std::string>{MASK, MASK + "#1", "plain"}),
              "masked names: " + Struct::stringify(out));
}


// The generated config's own clean block is honoured, and left unchanged. In
// test mode, where a required option is not asked for.
static void the_generated_configs_own_clean_block_is_honoured() {
  auto client = construct(vmap());
  UtilityPtr utility = client->getUtility();
  Value config = vmap({{"options", sdktest::atPath(vmap({{"clean", vmap({
    {"keys", vlist({Value("zzsens")})}, {"values", vlist({Value("CONFIG-SEEDED-1")})},
  })}}))}});
  CtxSpec cs;
  cs.utility = utility;
  cs.options = sdktest::atPath(vmap({{"clean", vmap({{"values", vlist({Value("CALLER-SEEDED-2")})}})},
                                     {"test", vmap({{"active", Value(true)}})}}));
  cs.config = config;
  CtxPtr ctx = utility->makeContext(cs, nullptr);
  utility->makeOptions(ctx);
  ASSERT_EQ_VAL(util::clean(ctx, Value("a CONFIG-SEEDED-1 b CALLER-SEEDED-2")),
                Value("a " + MASK + " b " + MASK), "both seeded values are masked");
  Value out = util::clean(ctx, vmap({{"my_zzsens", Value("x")}, {"other", Value("y")}}));
  ASSERT_EQ_VAL(getp(out, "my_zzsens"), Value(MASK), "the config's key name is sensitive");
  ASSERT_EQ_VAL(getp(out, "other"), Value("y"), "an ordinary name is kept");
  Value cfgopts = sdktest::atHome(getp(config, "options"));
  ASSERT_EQ_VAL(Struct::getpath(cfgopts, {"clean", "keys"}), vlist({Value("zzsens")}),
                "the config's keys are left alone");
  ASSERT_EQ_VAL(Struct::getpath(cfgopts, {"clean", "values"}), vlist({Value("CONFIG-SEEDED-1")}),
                "the config's values are left alone");
}


// The key list is read where the model places it, and is no value to mask.
static void a_clean_setting_registers_nothing_where_the_model_places_it() {
  auto client = construct(vmap());
  UtilityPtr utility = client->getUtility();
  CtxSpec cs;
  cs.utility = utility;
  cs.options = sdktest::atPath(vmap({{"clean", vmap({{"keys", vlist({Value("key"), Value("pass")})}})}}));
  cs.config = vmap({{"options", vmap()}});
  CtxPtr ctx = utility->makeContext(cs, nullptr);
  utility->makeOptions(ctx);
  ASSERT_EQ_VAL(util::clean(ctx, Value("a key pass b")), Value("a key pass b"),
                "the key list is not masked");
  ASSERT_EQ_VAL(getp(util::clean(ctx, vmap({{"pass", Value("v")}})), "pass"), Value(MASK),
                "a listed name is sensitive");
}


// A feature's name is not a field name: a feature called secrets does not
// make its settings secret, though a sensitive field inside it still is. The
// test feature's records, keyed by entity name and id, are not read at all,
// and nor are rbac's rules, keyed by entity and operation names.
static void a_feature_name_is_read_as_a_name() {
  auto client = construct(canaried(false, vmap({
    {"feature", vmap({
      {"secrets", vmap({
        {"active", Value(false)},
        {"providers", vlist({vmap({{"name", Value("ZZNAME-feat123")}, {"token", Value("ZZTOKEN-feat456")}})})},
      })},
      {"rbac", vmap({
        {"active", Value(false)}, {"rules", vmap({{"zztoken.load", Value("PLAINRULE-k7j5h3g1")}})},
      })},
      {"test", vmap({
        {"active", Value(false)},
        {"entity", vmap({{"zztoken", vmap({{"ZZTOKEN01", vmap({{"note", Value("PLAINRECORD-t5r3e1w9")}})}})}})},
      })},
    })},
  })));
  CtxPtr ctx = client->getRootCtx();
  ASSERT_EQ_VAL(util::clean(ctx, Value("ZZNAME-feat123 ZZTOKEN-feat456")),
                Value("ZZNAME-feat123 " + MASK), "only the sensitive field is registered");
  ASSERT_EQ_VAL(util::clean(ctx, Value("record PLAINRECORD-t5r3e1w9")),
                Value("record PLAINRECORD-t5r3e1w9"), "a record seeded under an entity block is not registered");
  ASSERT_EQ_VAL(util::clean(ctx, Value("rule PLAINRULE-k7j5h3g1")),
                Value("rule PLAINRULE-k7j5h3g1"), "an rbac rule keyed by entity and operation is not registered");
}


static void no_body_of_bytes_leaves_the_sdk() {
  std::vector<Candidate> cands = candidates();
  PointTarget binary = binaryOp(cands);
  if (0 > binary.target.index) {
    skipBody();
    return;
  }
  const Candidate& cand = cands[binary.target.index];

  std::vector<Sink> sinks;
  std::map<std::string, Value> sent;
  std::map<std::string, SdkErrorPtr> errors;
  std::map<std::string, Value> explains;

  // A std::string holding the bytes is the one raw body this SDK accepts.
  std::vector<Scenario> reaching = scenarios();
  reaching.resize(4);
  for (const Scenario& scenario : reaching) {
    for (const Variant& variant : variants()) {
      std::string key = scenario.name + "/" + variant.name;
      // The transport is where the bytes are meant to arrive, whole.
      Scenario seen{scenario.name, [&sent, key, scenario](const std::string& url, const Value& fetchdef) {
        sent[key] = getp(fetchdef, "body");
        return scenario.respond(url, fetchdef);
      }};
      auto sdk = makeSdk(seen, &sinks, Value::undef());
      Value ctrl = variant.ctrl();
      SdkErrorPtr err = drive(*sdk, cand, binary.target, ctrl, sinks, Value(CONTENT));
      if (err) errors[key] = err;
      Value explain = getp(ctrl, "explain");
      if (explain.is_map()) explains[key] = explain;
      sinks.push_back({"sdk:string", sdk->to_string()});
    }
  }

  std::string leaked;
  int leakcount = 0;
  for (const Sink& s : sinks) {
    std::vector<std::string> found = contentLeaks(s.text);
    if (found.empty()) continue;
    leakcount++;
    if (!leaked.empty()) leaked += "; ";
    leaked += s.name + " [";
    for (size_t i = 0; i < found.size(); i++) leaked += (0 < i ? ", " : "") + found[i];
    leaked += "]";
  }

  std::cout << "clean: content swept " << sinks.size() << " surface(s), " << leakcount
            << " leak(s)" << std::endl;

  ASSERT_EQ(leakcount, 0, "a body of bytes leaked through: " + leaked);

  // The request itself is untouched: what the transport was handed is the body.
  ASSERT_EQ_VAL(sent["notfound/throw"], Value(CONTENT), "the transport was handed something else");

  // The positive half: where the body was, what describes it now is.
  Value desc = vmap({
    {"binary$", Value("bytes")},
    {"size", Value(static_cast<long long>(CONTENT.size()))},
  });
  Value media = getp(getp(binary.point, "body"), "media");
  if (media.is_string()) map_put(desc, "type", media);
  auto failed = errors.find("notfound/throw");
  ASSERT_TRUE(errors.end() != failed, "the 404 scenario must throw");
  if (errors.end() != failed) {
    ASSERT_EQ_VAL(getp(failed->second->spec, "body"), desc, "the thrown spec");
  }
  auto ex = explains.find("ok/explain");
  ASSERT_EQ_VAL(explains.end() == ex ? Value::undef() : getp(getp(ex->second, "spec"), "body"),
                desc, "the explain record");
}


static void the_sweep_can_see_a_body() {
  std::vector<Candidate> cands = candidates();
  PointTarget binary = binaryOp(cands);
  if (0 > binary.target.index) {
    skipBody();
    return;
  }

  std::vector<Sink> sinks;
  auto sdk = makeSdk(scenarios()[1], &sinks, vmap({{"active", Value(false)}}));
  SdkErrorPtr err = drive(*sdk, cands[binary.target.index], binary.target, vmap(), sinks,
                          Value(CONTENT));
  ASSERT_TRUE((bool)err, "the 404 scenario must throw");

  int leaked = 0;
  for (const Sink& s : sinks) {
    if (!contentLeaks(s.text).empty()) leaked++;
  }
  ASSERT_TRUE(0 < leaked, "with clean off, nothing showed the bytes: the sweep is blind");
}


static void no_response_of_bytes_leaves_the_sdk() {
  std::vector<Candidate> cands = candidates();
  Target target = usableOp(cands, true);
  if (0 > target.index) {
    std::cout << "SKIP: " << NO_ANSWER << std::endl;
    return;
  }
  const Candidate& cand = cands[target.index];

  std::vector<Sink> sinks;
  std::map<std::string, SdkErrorPtr> errors;

  for (int status : {200, 404, 500}) {
    Scenario scenario{"bytes", [status](const std::string&, const Value&) {
      return bytesResponse(status, "audio/wav");
    }};
    for (const Variant& variant : variants()) {
      auto sdk = makeSdk(scenario, &sinks, Value::undef());
      SdkErrorPtr err = drive(*sdk, cand, target, variant.ctrl(), sinks);
      if (err) errors[std::to_string(status) + "/" + variant.name] = err;
      sinks.push_back({"sdk:string", sdk->to_string()});
    }
  }

  std::string leaked;
  int leakcount = 0;
  for (const Sink& s : sinks) {
    std::vector<std::string> found = contentLeaks(s.text, RESPONSE);
    if (found.empty()) continue;
    leakcount++;
    if (!leaked.empty()) leaked += "; ";
    leaked += s.name + " [";
    for (size_t i = 0; i < found.size(); i++) leaked += (0 < i ? ", " : "") + found[i];
    leaked += "]";
  }

  std::cout << "clean: response swept " << sinks.size() << " surface(s), " << leakcount
            << " leak(s)" << std::endl;

  ASSERT_EQ(leakcount, 0, "a response of bytes leaked through: " + leaked);

  // The failure still names what it could not read.
  auto failed = errors.find("200/throw");
  ASSERT_TRUE(errors.end() != failed, "a response of bytes must fail the operation");
  if (errors.end() != failed) {
    ASSERT_TRUE("response_content_type" == failed->second->code, "code: " + failed->second->code);
    ASSERT_TRUE(std::string::npos != failed->second->msg.find("audio/wav"),
                "the error does not name the type: " + failed->second->msg);
  }
}


static void the_sweep_can_see_a_response() {
  std::vector<Candidate> cands = candidates();
  Target target = usableOp(cands, true);
  if (0 > target.index) {
    std::cout << "SKIP: " << NO_ANSWER << std::endl;
    return;
  }

  std::vector<Sink> sinks;
  Scenario scenario{"bytes", [](const std::string&, const Value&) {
    return bytesResponse(200, "audio/wav");
  }};
  auto sdk = makeSdk(scenario, &sinks, vmap({{"active", Value(false)}}));
  SdkErrorPtr err = drive(*sdk, cands[target.index], target, vmap(), sinks);
  ASSERT_TRUE((bool)err, "a response of bytes must fail the operation");

  int leaked = 0;
  for (const Sink& s : sinks) {
    if (!contentLeaks(s.text, RESPONSE).empty()) leaked++;
  }
  ASSERT_TRUE(0 < leaked, "with clean off, nothing showed the response: the sweep is blind");
}


struct Answer {
  std::string name;
  std::string type;
  std::string text;
};

// Each text states the canary in a field that a cleaned structure masks by name.
static std::vector<Answer> answers() {
  return {
    {"json", "application/json",
     R"({ "id":"i1", "access_token" : ")" + FIELD + R"(", "size": 12345678901234567890 })"},
    {"nested", "application/json", R"({"id":"i1","note":"{\\"password\\":\\")" + FIELD + R"(\\"}"})"},
    {"events", "text/event-stream",
     R"(data: {"token":")" + FIELD + "\\"}\\n\\ndata: {\\"id\\":\\"i1\\"}\\n"},
    {"lines", "application/json", "{\\"id\\":\\"i1\\"}\\n{\\"apikey\\":\\"" + FIELD + "\\"}\\n"},
    {"cut", "application/json", R"({"id":"i1","access_token":")" + FIELD},
  };
}

struct Diagnosed {
  int swept = 0;
  int leaks = 0;
  std::string leaked;
};

// How many surfaces were swept, and which of them show what is looked for. The
// entity that a call resolves to is the caller's data, not a diagnostic.
static Diagnosed diagnosed(const std::vector<Sink>& sinks,
                           const std::function<std::vector<std::string>(const std::string&)>& found) {
  Diagnosed out;
  for (const Sink& s : sinks) {
    if (0 == s.name.compare(0, 7, "result:")) continue;
    out.swept++;
    const std::vector<std::string> shown = found(s.text);
    if (shown.empty()) continue;
    if (0 < out.leaks++) out.leaked += "; ";
    out.leaked += s.name + " [";
    for (size_t i = 0; i < shown.size(); i++) out.leaked += (0 < i ? ", " : "") + shown[i];
    out.leaked += "]";
  }
  return out;
}

static std::vector<std::string> fieldLeaks(const std::string& text) { return contentLeaks(text, FIELD); }


static void no_field_of_an_answer_leaves_the_sdk() {
  std::vector<Candidate> cands = candidates();
  Target target = usableOp(cands, true);
  if (0 > target.index) {
    std::cout << "SKIP: " << NO_ANSWER << std::endl;
    return;
  }

  std::vector<Sink> sinks;
  std::map<std::string, std::vector<Value>> texts;

  for (const Answer& answer : answers()) {
    for (int status : {200, 404}) {
      Scenario scenario{answer.name, [answer, status](const std::string&, const Value&) {
        return textResponse(status, answer.type, answer.text);
      }};
      for (const Variant& variant : variants()) {
        auto sdk = makeSdk(scenario, &sinks, Value::undef());
        Value ctrl = variant.ctrl();
        drive(*sdk, cands[target.index], target, ctrl, sinks);
        texts[answer.name + "/" + std::to_string(status)].push_back(
          Struct::getpath(ctrl, {"explain", "result", "text"}));
      }
    }
  }

  const Diagnosed found = diagnosed(sinks, fieldLeaks);
  std::cout << "clean: answer swept " << found.swept << " surface(s), " << found.leaks << " leak(s)"
            << std::endl;
  ASSERT_EQ(found.leaks, 0, "a field of an answer leaked through: " + found.leaked);

  // The rest of the text is kept as the server wrote it.
  std::string kept = answers()[0].text;
  kept.replace(kept.find(FIELD), FIELD.size(), MASK);
  for (const char* key : {"json/200", "json/404"}) {
    const std::vector<Value>& explained = texts[key];
    for (size_t i = 1; i < explained.size(); i++) {
      ASSERT_EQ_VAL(explained[i], Value(kept), std::string(key) + ": the text of the explain record");
    }
  }
}


static void the_sweep_can_see_a_field() {
  std::vector<Candidate> cands = candidates();
  Target target = usableOp(cands, true);
  if (0 > target.index) {
    std::cout << "SKIP: " << NO_ANSWER << std::endl;
    return;
  }

  for (const Answer& answer : answers()) {
    std::vector<Sink> sinks;
    Scenario scenario{answer.name, [answer](const std::string&, const Value&) {
      return textResponse(404, answer.type, answer.text);
    }};
    auto sdk = makeSdk(scenario, &sinks, vmap({{"active", Value(false)}}));
    drive(*sdk, cands[target.index], target, vmap({{"explain", vmap()}}), sinks);
    ASSERT_TRUE(0 < diagnosed(sinks, fieldLeaks).leaks,
                answer.name + ": with clean off, nothing showed the field: the sweep is blind");
  }
}


// A capability URL: another origin's presigned address, with a marker in its
// path and in a query value.
static const std::string CAP_HOST = "files.example.net";
static const std::string CAP_PATH = "CANARY-CAPPATH-r6t1y8u3i5";
static const std::string CAP_SIG = "CANARY-CAPSIG-o2p7a4s9d3";

// What a signed URL states beside its signature, which no mask may hide.
static const std::vector<std::string> PLAIN = {
  "host", "3600", "application/x-canary-plain", "attachment; filename=plain.bin"};

static std::string plainWords() {
  std::string out;
  for (const std::string& word : PLAIN) out += (out.empty() ? "" : " ") + word;
  return out;
}

static std::string capabilityUrl() {
  std::string url = "https://" + CAP_HOST + "/" + CAP_PATH + "/object.bin?sig=" + CAP_SIG;
  for (size_t i = 0; i < PLAIN.size(); i++) {
    url += "&x" + std::to_string(i) + "=" + Struct::escurl(Value(PLAIN[i]));
  }
  return url;
}

static const std::string CAPABILITY = capabilityUrl();

static const char* NO_SLOT = "SKIP: no slot of this SDK moves bytes; nothing to sweep";


static std::vector<std::string> capabilityLeaks(const std::string& text) {
  std::vector<std::string> found;
  for (const std::string& v : {CAP_PATH, CAP_SIG}) {
    for (const std::string& f : {v, util::cleanBase64(v), Struct::escurl(Value(v))}) {
      if (std::string::npos != text.find(f)) found.push_back(f);
    }
  }
  return found;
}


// How many of the texts a client masks are ones that the capability URL holds.
static int capabilityKept(${ProjectName}SDK& sdk) {
  int kept = 0;
  for (const std::string& value : util::cleanStrings(util::cleanValues(sdk.getRootCtx()->cleancfg))) {
    if (std::string::npos != CAPABILITY.find(value) ||
        std::any_of(PLAIN.begin(), PLAIN.end(),
                    [&](const std::string& word) { return std::string::npos != word.find(value); })) {
      kept++;
    }
  }
  return kept;
}


// An answer that holds the link wherever the point says one stands, in the
// record its response transform takes.
static Value handed(const std::string& op, const Value& point, int status) {
  Value record = vmap({{"id", Value("i1")}});
  Value headers = vmap();
  // Another URL than the record's, which its mask would hide.
  std::string other = CAPABILITY;
  other.replace(other.find(CAP_HOST), CAP_HOST.size(), "other.example.net");
  for (const Value& link : *getp(point, "links").as_list()) {
    const std::string url = as_str(getp(link, "url"));
    if (0 == url.compare(0, 7, "header:")) map_put(headers, url.substr(7), Value(other));
    else sdktest::placeAt(record, url, Value(CAPABILITY));
  }
  Value body = endsWith(op, ".list") ? vlist({record}) : record;
  const std::string res = as_str(getp(getp(point, "transform"), "res"));
  if (0 == res.compare(0, 6, "\`body.") && endsWith(res, "\`")) {
    Value whole = vmap();
    sdktest::placeAt(whole, res.substr(6, res.size() - 7), body);
    body = whole;
  }
  return response(status, body, headers);
}


static void no_link_to_a_file_leaves_the_sdk() {
  std::vector<Candidate> cands = candidates();
  PointTarget linked = linkOp(cands);
  if (0 > linked.target.index) {
    std::cout << "clean: link skipped, no answer of this SDK hands out a link to a file" << std::endl;
    std::cout << "clean: link swept 0 surface(s), 0 leak(s)" << std::endl;
    return;
  }
  const Candidate& cand = cands[linked.target.index];

  std::vector<Sink> sinks;
  int kept = 0;

  for (int status : {200, 404}) {
    Scenario scenario{"link", [&](const std::string&, const Value&) {
      return handed(cand.name, linked.point, status);
    }};
    for (const Variant& variant : variants()) {
      auto sdk = makeSdk(scenario, &sinks, Value::undef());
      drive(*sdk, cand, linked.target, variant.ctrl(), sinks);
      sinks.push_back({"sdk:string", sdk->to_string()});
      kept += capabilityKept(*sdk);
    }
  }

  const Diagnosed found = diagnosed(sinks, capabilityLeaks);
  std::cout << "clean: link swept " << found.swept << " surface(s), " << found.leaks << " leak(s)"
            << std::endl;
  ASSERT_EQ(found.leaks, 0, "a link to a file leaked through: " + found.leaked);
  ASSERT_EQ(kept, 0, "a client kept what a link holds after its call");
}


static void the_sweep_can_see_a_link() {
  std::vector<Candidate> cands = candidates();
  PointTarget linked = linkOp(cands);
  if (0 > linked.target.index) {
    std::cout << NO_LINK << std::endl;
    return;
  }
  const Candidate& cand = cands[linked.target.index];

  std::vector<Sink> sinks;
  Scenario scenario{"link", [&](const std::string&, const Value&) {
    return handed(cand.name, linked.point, 200);
  }};
  auto sdk = makeSdk(scenario, &sinks, vmap({{"active", Value(false)}}));
  drive(*sdk, cand, linked.target, vmap({{"explain", vmap()}}), sinks);
  ASSERT_TRUE(0 < diagnosed(sinks, capabilityLeaks).leaks,
              "with clean off, nothing showed the link: the sweep is blind");
}


// Every transfer this SDK can make: a slot's read and a slot's write, as the
// entity's own slot table names them, located in the generated config.
struct Slot {
  std::string entity;
  std::string slot;
  std::string way;
  Value match;
  std::string media;
};

static std::vector<Slot> binarySlots() {
  std::vector<Slot> out;
#if CODEC_HAS_HANDLE
  auto plain = construct(canaried(false));
  Value entities = getp(plain->getRootCtx()->config, "entity");
  if (!entities.is_map()) return out;
  for (const auto& ent : *entities.as_map()) {
    SdkEntityPtr probe = plain->entityByName(ent.first);
    if (nullptr == probe) continue;
    std::vector<BinarySlotDef> defs = probe->binarySlots();
    for (const std::string op : {"load", "update", "patch", "create"}) {
      Value points = getp(getp(getp(ent.second, "op"), op), "points");
      if (!points.is_list()) continue;
      for (const Value& point : *points.as_list()) {
        Value rs = getp(point, "response");
        Value rb = getp(point, "body");
        Value action = getp(getp(point, "select"), "$action");
        std::string name = action.is_string() ? action.as_string() : std::string();
        bool slotted = std::any_of(defs.begin(), defs.end(), [&](const BinarySlotDef& d) {
          return d.action == name && ("load" == op ? "load" == d.read : op == d.write);
        });
        bool read = "load" == op && Value("raw") == getp(rs, "kind") && is_true(getp(rs, "binary"));
        bool write = "load" != op && Value("raw") == getp(rb, "kind") && is_true(getp(rb, "binary"));
        if (!slotted || (!read && !write)) continue;
        out.push_back({ent.first, name, read ? "read" : "write", callMatch(point),
                       as_str(getp(read ? rs : rb, "media"))});
      }
    }
  }
#endif
  return out;
}


// What the other origin answers once the redirect is followed.
struct Far {
  std::string name;
  std::function<Value(const std::string&, const Slot&)> answer;
};

// A response the supplied fetch hands back from that origin.
static Value farResponse(int status, const std::string& body, const Value& json,
                         const std::string& type, const std::string& url) {
  Value out = vmap();
  map_put(out, "status", Value(status));
  map_put(out, "statusText", Value(status < 400 ? "OK" : "ERR"));
  map_put(out, "url", Value(url));
  map_put(out, "headers", vmap({{"content-type", Value(type)}, {"content-location", Value(url)}}));
  map_put(out, "body", Value(body));
  map_put(out, "json", json_thunk(json));
  return out;
}

static std::vector<Far> farAnswers() {
  return {
    {"ok", [](const std::string& url, const Slot& slot) {
      return "read" == slot.way ? farResponse(200, CONTENT, Value::undef(), slot.media, url)
        : farResponse(200, "{\\"id\\":\\"p1\\"}", vmap({{"id", Value("p1")}}), "application/json", url);
    }},
    // The body is written unescaped, so the URL appears in it as it is.
    {"denied", [](const std::string& url, const Slot&) {
      return farResponse(403, "{\\"error\\":\\"signature expired\\",\\"url\\":\\"" + url + "\\"}",
        vmap({{"error", Value("signature expired")}, {"url", Value(url)}}), "application/json", url);
    }},
    {"transport", [](const std::string& url, const Slot&) -> Value {
      throw std::make_shared<SdkError>("fetch_fail", "fetch failed (URL was: \\"" + url + "\\")", nullptr);
    }},
  };
}


// The supplied fetch, scripted: the API redirects every transfer to the
// capability URL, and that origin answers as far does. The SDK's own hop
// rule runs around a supplied fetch, so it decides each redirect.
static Value capabilityFetch(const Far& far, const Slot& slot, std::vector<std::string>* hops) {
  return Value(vs::Injector([far, slot, hops](vs::Injection&, const Value& args, const std::string&,
                                              const Value&) -> Value {
    std::string url = as_str(vs::getelem(args, Value(int64_t(0))));
    Value def = vs::getelem(args, Value(int64_t(1)));
    hops->push_back(url);
    if (0 != url.compare(0, CAP_HOST.size() + 9, "https://" + CAP_HOST + "/")) {
      std::string method = as_str(getp(def, "method"));
      bool get = method.empty() || "GET" == method;
      Value out = vmap();
      map_put(out, "status", Value(get ? 302 : 307));
      map_put(out, "statusText", Value("Found"));
      map_put(out, "headers", vmap({{"location", Value(CAPABILITY)}}));
      map_put(out, "json", json_thunk(Value::undef()));
      return out;
    }
    return far.answer(url, slot);
  }));
}


// Asks each call, once it has its answer, whether it hides the plain words.
class PlainFeature : public BaseFeature {
public:
  std::vector<std::string>* seen;
  explicit PlainFeature(std::vector<std::string>* seen_) : BaseFeature("plain", "0.0.1", true), seen(seen_) {}
  void preResponse(CtxPtr ctx) override {
    seen->push_back(as_str(ctx->utility->clean(ctx, Value(plainWords()))));
  }
};


// A live client, as a transfer's redirect is followed only live; the other
// origin is one a write may follow to when listed.
static std::shared_ptr<${ProjectName}SDK> capabilitySdk(std::vector<Sink>* sinks, bool listed,
                                                    const Value& fetch, const Value& cleanopts,
                                                    FeaturePtr extra = nullptr) {
  Value feature = diagnostics(sinks);
  map_put(feature, "binary", vmap({{"active", Value(false)},
    {"hosts", listed ? vlist({Value(CAP_HOST)}) : vlist()}}));
  // Live, a signing scheme is refused without its feature.
  if (signing()) map_put(feature, "hmac", vmap({{"active", Value(true)}}));
  Value clean = vmap({{"values", values()}});
  if (cleanopts.is_map()) {
    for (const auto& kv : *cleanopts.as_map()) map_put(clean, kv.first, kv.second);
  }
  std::shared_ptr<${ProjectName}SDK> sdk;
  try {
    sdk = std::make_shared<${ProjectName}SDK>(sdktest::atPath(canaried(true, vmap({
      {"base", Value("https://api.example.test")},
      {"feature", feature},
      {"clean", clean},
      {"system", vmap({{"fetch", fetch}})},
    }))));
  } catch (const SdkErrorPtr& e) {
    throw std::runtime_error("clean harness: the live client could not be constructed: " + e->msg);
  }
  sdk->getRootCtx()->utility->featureAdd(sdk->getRootCtx(), std::make_shared<CaptureFeature>(sinks));
  if (extra) sdk->getRootCtx()->utility->featureAdd(sdk->getRootCtx(), extra);
  return sdk;
}


static SdkErrorPtr transfer(${ProjectName}SDK& sdk, const Slot& slot, const Value& ctrl,
                            std::vector<Sink>& sinks) {
  SdkErrorPtr err;
#if CODEC_HAS_HANDLE
  Value held = getp(ctrl, "explain");
  SdkEntityPtr entity = sdk.entityByName(slot.entity);
  entity->data(Struct::clone(slot.match));
  entity->match(Struct::clone(slot.match));
  BinaryHandle handle = binaryHandle(entity, slot.slot);
  Value out = Value::undef();
  bool got = false;
  try {
    if ("read" == slot.way) {
      std::vector<uint8_t> bytes = handle.bytes(Value::undef(), ctrl);
      out = Value(std::string(bytes.begin(), bytes.end()));
    } else {
      out = handle.put(binary::bytes(CONTENT, std::nullopt, slot.media), Value::undef(), ctrl)->data();
    }
    got = true;
  } catch (const SdkErrorPtr& e) {
    err = e;
  } catch (const std::exception& e) {
    err = std::make_shared<SdkError>("escaped", e.what(), nullptr);
  }
  if (err) addError(sinks, "error", err);
  if (got) addForms(sinks, "result", out);
  addForms(sinks, "match", entity->match());
  Value explain = getp(ctrl, "explain");
  if (explain.is_map()) addForms(sinks, "explain", explain);
  if (held.is_map() && (!explain.is_map() || held.as_map() != explain.as_map())) {
    addForms(sinks, "explain:held", held);
  }
  sinks.push_back({"sdk:string", sdk.to_string()});
#else
  (void)sdk; (void)slot; (void)ctrl; (void)sinks;
#endif
  return err;
}


static void no_capability_url_leaves_the_sdk() {
  std::vector<Slot> slots = binarySlots();
  if (slots.empty()) {
    std::cout << "clean: capability skipped, this SDK declares no binary slot" << std::endl;
    std::cout << "clean: capability swept 0 surface(s), 0 leak(s)" << std::endl;
    return;
  }

  std::vector<Sink> sinks;
  std::vector<std::string> hops;
  std::vector<std::string> seen;
  int kept = 0;
  std::map<std::string, SdkErrorPtr> errors;

  for (const Slot& slot : slots) {
    // A write follows to another origin only where its host is listed.
    std::vector<bool> lists = "write" == slot.way ? std::vector<bool>{true, false} : std::vector<bool>{false};
    for (bool listed : lists) {
      for (const Far& far : farAnswers()) {
        for (const Variant& variant : variants()) {
          std::string key = slot.way + "/" + slot.slot + "/" + (listed ? "listed" : "unlisted") + "/" +
            far.name + "/" + variant.name;
          auto sdk = capabilitySdk(&sinks, listed, capabilityFetch(far, slot, &hops), Value::undef(),
                                   std::make_shared<PlainFeature>(&seen));
          SdkErrorPtr err = transfer(*sdk, slot, variant.ctrl(), sinks);
          if (err) errors[key] = err;
          kept += capabilityKept(*sdk);
        }
      }
    }
  }

  std::string leaked;
  int leakcount = 0;
  for (const Sink& s : sinks) {
    std::vector<std::string> found = capabilityLeaks(s.text);
    if (found.empty()) continue;
    leakcount++;
    if (!leaked.empty()) leaked += "; ";
    leaked += s.name + " [";
    for (size_t i = 0; i < found.size(); i++) leaked += (0 < i ? ", " : "") + found[i];
    leaked += "]";
  }

  std::cout << "clean: capability swept " << sinks.size() << " surface(s), " << leakcount
            << " leak(s)" << std::endl;

  ASSERT_EQ(leakcount, 0, "a capability URL leaked through: " + leaked);

  // The URL is a secret of its call: the client keeps none of it, and the
  // plain words beside its signature stay readable.
  const auto hides = [](const std::string& text) { return plainWords() != text; };
  const auto hid = std::count_if(seen.begin(), seen.end(), hides);
  std::cout << "clean: capability left " << kept << " value(s) with the client, hid plain words in "
            << hid << " call(s)" << std::endl;
  ASSERT_EQ(kept, 0, "a client kept what a capability URL holds after its call");
  ASSERT_TRUE(!seen.empty(), "no call was asked what it hides");
  ASSERT_TRUE(0 == hid, "a call hides plain words: " +
              (0 == hid ? std::string() : *std::find_if(seen.begin(), seen.end(), hides)));

  // The positive half: the redirect was followed, and what was refused says so.
  bool reached = false;
  for (const auto& h : hops) reached = reached || CAPABILITY == h;
  ASSERT_TRUE(reached, "no transfer reached the other origin: the sweep followed nothing");
  for (const Slot& slot : slots) {
    if ("write" != slot.way) continue;
    auto refused = errors.find("write/" + slot.slot + "/unlisted/ok/throw");
    ASSERT_TRUE(errors.end() != refused && "binary_redirect_refused" == refused->second->code,
                "an unlisted write must refuse the redirect");
  }
}


static void the_sweep_can_see_a_capability_url() {
  std::vector<Slot> slots = binarySlots();
  if (slots.empty()) {
    std::cout << NO_SLOT << std::endl;
    return;
  }

  std::vector<Sink> sinks;
  std::vector<std::string> hops;
  const Slot& slot = slots[0];
  Far far = farAnswers()[2];
  auto sdk = capabilitySdk(&sinks, true, capabilityFetch(far, slot, &hops),
                           vmap({{"active", Value(false)}}));
  SdkErrorPtr err = transfer(*sdk, slot, vmap({{"explain", vmap()}}), sinks);
  ASSERT_TRUE((bool)err, "a transport failure at the other origin must fail the transfer");

  int leaked = 0;
  for (const Sink& s : sinks) {
    if (!capabilityLeaks(s.text).empty()) leaked++;
  }
  ASSERT_TRUE(0 < leaked, "with clean off, nothing showed the capability URL: the sweep is blind");
}


int main() {
  T_RUN(no_credential_leaves_the_sdk);
  T_RUN(the_sweep_can_see_a_leak);
  T_RUN(a_registered_value_used_as_a_name_is_masked);
  T_RUN(the_generated_configs_own_clean_block_is_honoured);
  T_RUN(a_clean_setting_registers_nothing_where_the_model_places_it);
  T_RUN(a_feature_name_is_read_as_a_name);
  T_RUN(no_body_of_bytes_leaves_the_sdk);
  T_RUN(the_sweep_can_see_a_body);
  T_RUN(no_response_of_bytes_leaves_the_sdk);
  T_RUN(the_sweep_can_see_a_response);
  T_RUN(no_field_of_an_answer_leaves_the_sdk);
  T_RUN(the_sweep_can_see_a_field);
  T_RUN(no_link_to_a_file_leaves_the_sdk);
  T_RUN(the_sweep_can_see_a_link);
  T_RUN(no_capability_url_leaves_the_sdk);
  T_RUN(the_sweep_can_see_a_capability_url);
  return sdktest::summary("clean_test");
}
`
}


function cppstr(s: string): string {
  return '"' + String(s).replace(/\\/g, '\\\\').replace(/"/g, '\\"') + '"'
}


export {
  TestClean
}

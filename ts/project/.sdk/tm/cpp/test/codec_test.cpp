// Every form, multipart and raw point this SDK has, driven through a real
// entity operation. This SDK ships no transport, so the request is taken
// where it leaves the SDK, at system.fetch, which records it and answers.
// The cases come from the client's own config, so no case names an entity.

#include <algorithm>
#include <cstdlib>
#include <iostream>
#include <map>
#include <optional>
#include <set>
#include <string>
#include <vector>

#include "../core/sdk.hpp"
#include "harness.hpp"

using namespace sdk;

namespace {

struct Answer {
  std::string type = "application/json";
  std::string body = "{\"id\":\"p1\"}";
};

struct Arrived {
  bool seen = false;
  std::string type;
  std::string body;
};

Answer ANSWER;
Arrived ARRIVED;

std::string headerOf(const Value& headers, const std::string& name) {
  if (!headers.is_map()) return "";
  for (const auto& kv : *headers.as_map()) {
    std::string key = kv.first;
    std::transform(key.begin(), key.end(), key.begin(), ascii::lower);
    if (key == name && kv.second.is_string()) return kv.second.as_string();
  }
  return "";
}

Value fetchValue() {
  vs::Injector fetch = [](vs::Injection&, const Value& args, const std::string&,
                          const Value&) -> Value {
    Value def = vs::getelem(args, Value(int64_t(1)));
    ARRIVED.seen = true;
    ARRIVED.type = headerOf(getp(def, "headers"), "content-type");
    Value body = getp(def, "body");
    ARRIVED.body = body.is_string() ? body.as_string() : "";
    Value out = vmap();
    map_put(out, "status", Value(200));
    map_put(out, "statusText", Value("OK"));
    map_put(out, "headers", vmap({ { "content-type", Value(ANSWER.type) },
      { "content-length", Value(std::to_string(ANSWER.body.size())) } }));
    map_put(out, "body", Value(ANSWER.body));
    Value parsed = Value::undef();
    if (ANSWER.type == "application/json") parsed = vs::parse_json(ANSWER.body);
    map_put(out, "json", json_thunk(parsed));
    return out;
  };
  return Value(fetch);
}

// `file:<name>` NUL 0xFF CR LF `--`: a part that ends early, or is read as a
// C string, loses its tail.
std::string content(const std::string& name) {
  return "file:" + name + std::string("\0\xFF\r\n--", 6);
}

struct Part {
  std::string name;
  std::string value;
  bool file = false;
  std::string filename;
  std::string type;
  bool typed = false;

  bool operator==(const Part& o) const {
    return name == o.name && value == o.value && file == o.file && filename == o.filename &&
      typed == o.typed && type == o.type;
  }
};

Part textPart(const std::string& name, const std::string& value) {
  Part p;
  p.name = name;
  p.value = value;
  return p;
}

std::string paramOf(const std::string& head, const std::string& key, bool* found) {
  std::size_t at = head.find(key);
  *found = std::string::npos != at;
  if (!*found) return "";
  at += key.size();
  return head.substr(at, head.find('"', at) - at);
}

bool multipartParts(std::vector<Part>& out) {
  std::size_t b = ARRIVED.type.find("boundary=");
  if (std::string::npos == b) return false;
  std::string delim = "--" + ARRIVED.type.substr(b + 9);
  const std::string& body = ARRIVED.body;
  std::string close = delim + "--\r\n";
  if (body.size() < close.size() || 0 != body.compare(body.size() - close.size(), close.size(), close)) {
    return false;
  }
  std::size_t at = body.find(delim);
  while (std::string::npos != at) {
    std::size_t start = at + delim.size();
    std::size_t next = body.find(delim, start);
    if (std::string::npos == next) break;
    if (0 != body.compare(start, 2, "\r\n")) return false;
    start += 2;
    std::size_t hend = body.find("\r\n\r\n", start);
    if (std::string::npos == hend || hend > next) return false;
    std::string head = body.substr(start, hend - start);
    Part p;
    bool found = false;
    p.name = paramOf(head, "; name=\"", &found);
    p.filename = paramOf(head, "; filename=\"", &p.file);
    std::size_t ct = head.find("Content-Type: ");
    if (std::string::npos != ct) {
      p.typed = true;
      p.type = head.substr(ct + 14, head.find('\r', ct) - ct - 14);
    }
    p.value = body.substr(hend + 4, next - (hend + 4) - 2);
    out.push_back(p);
    at = next;
  }
  return true;
}

int hexv(char c) {
  return '0' <= c && c <= '9' ? c - '0' : 'A' <= c && c <= 'F' ? c - 'A' + 10 :
    'a' <= c && c <= 'f' ? c - 'a' + 10 : -1;
}

std::string formDecode(const std::string& s) {
  std::string out;
  for (std::size_t i = 0; i < s.size(); i++) {
    if ('+' == s[i]) out += ' ';
    else if ('%' == s[i] && i + 2 < s.size() + 0 && 0 <= hexv(s[i + 1]) && 0 <= hexv(s[i + 2])) {
      out += static_cast<char>(hexv(s[i + 1]) * 16 + hexv(s[i + 2]));
      i += 2;
    } else out += s[i];
  }
  return out;
}

void formParts(std::vector<Part>& out) {
  const std::string& s = ARRIVED.body;
  std::size_t at = 0;
  while (at < s.size()) {
    std::size_t amp = s.find('&', at);
    std::string pair = s.substr(at, std::string::npos == amp ? std::string::npos : amp - at);
    std::size_t eq = pair.find('=');
    Part p;
    p.name = formDecode(pair.substr(0, eq));
    p.value = std::string::npos == eq ? "" : formDecode(pair.substr(eq + 1));
    out.push_back(p);
    if (std::string::npos == amp) break;
    at = amp + 1;
  }
}

// The arrived parts the case declares, in order, against the expected ones.
bool partsMatch(const std::vector<Part>& got, const std::vector<Part>& expect,
                const std::string& label) {
  std::vector<Part> kept;
  for (const auto& g : got) {
    if (std::any_of(expect.begin(), expect.end(), [&](const Part& e) { return e.name == g.name; })) {
      kept.push_back(g);
    }
  }
  if (kept == expect) return true;
  std::cerr << "codec: " << label << ": " << kept.size() << " part(s) arrived, " <<
    expect.size() << " expected\n";
  return false;
}

int RAN = 0;
int FAILED = 0;
// The endpoints a case ran for, and those left out.
std::set<std::string> REACHED;
std::shared_ptr<ProjectNameSDK> CLIENT;

void report(bool ok, const std::string& label, const std::string& why = "") {
  RAN++;
  if (!ok) {
    FAILED++;
    std::cerr << "codec: FAIL " << label << (why.empty() ? "" : ": " + why) << "\n";
  }
}

// Headers that state a transfer's length, range or condition. A value of a
// test's own there would spoil it, so a point that requires one goes without.
const std::vector<std::string> TRANSFER_HEADERS = { "accept-encoding", "content-length", "if-match",
  "if-none-match", "if-range", "range" };

// What a call on the point must carry: its path parameters, and the fields
// its selector requires.
Value params(const Value& point) {
  Value out = vmap();
  Value parts = getp(point, "parts");
  if (parts.is_list()) {
    for (const auto& p : *parts.as_list()) {
      if (!p.is_string()) continue;
      const std::string& s = p.as_string();
      if (2 < s.size() && '{' == s.front() && '}' == s.back()) {
        map_put(out, s.substr(1, s.size() - 2), Value("p1"));
      }
    }
  }
  Value exist = getp(getp(point, "select"), "exist");
  if (exist.is_list()) {
    for (const auto& f : *exist.as_list()) {
      if (f.is_string() && getp(out, f.as_string()).is_undef()) map_put(out, f.as_string(), Value("p1"));
    }
  }
  Value headers = getp(getp(point, "args"), "header");
  for (const auto& arg : headers.is_list() ? *headers.as_list() : std::vector<Value>{}) {
    std::string name = as_str(getp(arg, "name"));
    std::string wire = lowerOf(as_str(getp(arg, "orig")));
    if (wire.empty()) wire = lowerOf(name);
    if (TRANSFER_HEADERS.end() != std::find(TRANSFER_HEADERS.begin(), TRANSFER_HEADERS.end(), wire)) {
      map_remove(out, name);
    }
  }
  return out;
}

std::optional<std::string> actionOf(const Value& point) {
  Value a = getp(getp(point, "select"), "$action");
  if (a.is_string()) return a.as_string();
  return std::nullopt;
}

std::string labelOf(const std::string& ename, const std::string& op, const Value& point) {
  auto action = actionOf(point);
  return ename + "." + op + (action ? ":" + *action : "");
}

bool isWrite(const std::string& op) { return "create" == op || "update" == op || "patch" == op; }

bool isCoded(const Value& side) {
  std::string kind = as_str(getp(side, "kind"));
  return "form" == kind || "multipart" == kind || "raw" == kind;
}

// The transfer header a call must give to reach an endpoint. The suite has no value for
// one, so it leaves the endpoint out and says so. A call reaches its operation's only
// endpoint, and the only one without an action, whatever it lacks.
std::string transferHeader(const std::vector<Value>& points, const Value& point) {
  auto rivals = std::count_if(points.begin(), points.end(), [&](const Value& one) {
    return actionOf(point) || !actionOf(one);
  });
  Value exist = getp(getp(point, "select"), "exist");
  Value headers = getp(getp(point, "args"), "header");
  if (2 > rivals || !exist.is_list() || !headers.is_list()) return "";
  for (const auto& arg : *headers.as_list()) {
    std::string name = as_str(getp(arg, "name"));
    std::string wire = as_str(getp(arg, "orig"));
    if (wire.empty()) wire = name;
    bool needed = std::any_of(exist.as_list()->begin(), exist.as_list()->end(),
      [&](const Value& one) { return name == as_str(one); });
    if (needed && 0 < std::count(TRANSFER_HEADERS.begin(), TRANSFER_HEADERS.end(), lowerOf(wire))) return wire;
  }
  return "";
}

Value callData(const Value& point) {
  Value data = params(point);
  if (auto a = actionOf(point)) map_put(data, "$action", Value(*a));
  return data;
}

// The point's slot in the entity's own table, the generator's.
std::optional<BinarySlotDef> slotOf(const std::string& ename, const Value& point) {
  std::string action = actionOf(point).value_or("");
  for (const auto& def : CLIENT->entityByName(ename)->binarySlots()) {
    if (def.action == action) return def;
  }
  return std::nullopt;
}

// A load point answering bytes, or the write point of a slot of the same name.
bool isSlot(const std::string& ename, const std::string& op, const Value& point) {
  bool read = "load" == op;
  Value side = getp(point, read ? "response" : "body");
  if ("raw" != as_str(getp(side, "kind")) || !is_true(getp(side, "binary"))) return false;
  auto def = slotOf(ename, point);
  return def && op == (read ? def->read : def->write);
}

SdkEntityPtr fresh(const std::string& ename, const Value& point) {
  SdkEntityPtr e = CLIENT->entityByName(ename);
  e->data(params(point));
  e->match(params(point));
  return e;
}

SdkEntityPtr sendWith(SdkEntityPtr e, const std::string& op, const Value& data,
                      BinarySources sources) {
  if ("update" == op) return e->updateWith(data, std::move(sources), Value::undef());
  if ("patch" == op) return e->patchWith(data, std::move(sources), Value::undef());
  return e->createWith(data, std::move(sources), Value::undef());
}

void encodedCase(const std::string& ename, const std::string& op, const Value& point,
                 const std::string& label) {
  Value rb = getp(point, "body");
  bool form = "form" == as_str(getp(rb, "kind"));
  Value data = callData(point);
  BinarySources sources;
  std::vector<Part> expect;

  Value fields = getp(rb, "fields");
  if (fields.is_list()) {
    for (const auto& field : *fields.as_list()) {
      std::string name = as_str(getp(field, "name"));
      Value media = getp(field, "media");
      if (is_true(getp(field, "binary"))) {
        std::optional<std::string> type;
        if (!form) type = media.is_string() ? media.as_string() : "application/octet-stream";
        sources.push_back({ name, binary::bytes(content(name), "/local/dir/" + name + ".bin", type) });
        Part p;
        p.name = name;
        p.value = content(name);
        if (!form) {
          p.file = true;
          p.filename = name.substr(name.find_last_of("/\\") + 1) + ".bin";
          p.typed = true;
          p.type = *type;
        }
        expect.push_back(p);
      } else if ("deepObject" == as_str(getp(field, "style"))) {
        const Value list = vlist({ Value("a"), Value("b c") });
        const Value map = vmap({ { "a", Value("b c") },
          { "d", vlist({ vmap({ { "e", vlist({ Value("f") }) } }) }) } });
        const bool listed = is_true(getp(field, "list"));
        map_put(data, name, listed ? list : map);
        expect.push_back(listed ? textPart(name + "[]", "a") : textPart(name + "[a]", "b c"));
        expect.push_back(listed ? textPart(name + "[]", "b c") : textPart(name + "[d][0][e][]", "f"));
      } else if (is_true(getp(field, "list"))) {
        map_put(data, name, vlist({ Value("a"), Value("b c") }));
        expect.push_back(textPart(name, "a"));
        expect.push_back(textPart(name, "b c"));
      } else if (getp(field, "join").is_string()) {
        map_put(data, name, vlist({ Value("a"), Value("b") }));
        expect.push_back(textPart(name, "a" + getp(field, "join").as_string() + "b"));
      } else {
        std::string text = "v\"" + name + "\r\n";
        map_put(data, name, Value(text));
        Part p;
        p.name = name;
        p.value = text;
        if (!form && media.is_string()) {
          p.typed = true;
          p.type = media.as_string();
        }
        expect.push_back(p);
      }
    }
  }

  ANSWER = Answer();
  ARRIVED = Arrived();
  SdkEntityPtr e = CLIENT->entityByName(ename);
  SdkEntityPtr got = sendWith(e, op, data, std::move(sources));
  std::vector<Part> parts;
  bool ok = got == e && ARRIVED.seen;
  if (ok && form) {
    ok = ARRIVED.type == as_str(getp(rb, "media"));
    formParts(parts);
  } else if (ok) {
    ok = multipartParts(parts);
  }
  report(ok && partsMatch(parts, expect, label), label);
}

void rawSendCase(const std::string& ename, const std::string& op, const Value& point,
                 const std::string& label) {
  Value rb = getp(point, "body");
  std::string media = as_str(getp(rb, "media"));
  SdkEntityPtr e = fresh(ename, point);
  ANSWER = Answer();
  ARRIVED = Arrived();
  std::string want;
  bool ok = true;
  if (isSlot(ename, op, point)) {
#if CODEC_HAS_HANDLE
    want = content(label);
    SdkEntityPtr got = binaryHandle(e, actionOf(point)).put(binary::bytes(want, std::nullopt, media));
    ok = got == e;
#else
    ok = false;
#endif
  } else if (is_true(getp(rb, "binary"))) {
    want = content(label);
    Value data = callData(point);
    SdkEntityPtr got = sendWith(e, op, data, BinarySources{ { "$body",
      binary::bytes(want, std::nullopt, media) } });
    ok = got == e;
  } else {
    want = "text \"" + label + "\"\n";
    Value data = callData(point);
    map_put(data, "$body", Value(want));
    sendWith(e, op, data, BinarySources());
  }
  report(ok && ARRIVED.seen && ARRIVED.body == want && ARRIVED.type == media, label);
}

void rawReadCase(const std::string& ename, const Value& point, const std::string& label) {
  Value rs = getp(point, "response");
  std::string media = as_str(getp(rs, "media"));
  SdkEntityPtr e = fresh(ename, point);
  bool ok = false;
  ANSWER.type = media;
  if (is_true(getp(rs, "binary"))) {
#if CODEC_HAS_HANDLE
    ANSWER.body = content(label);
    std::vector<uint8_t> got = binaryHandle(e, actionOf(point)).bytes();
    ok = std::string(got.begin(), got.end()) == ANSWER.body;
    if (ok) {
      std::string code;
      try {
        e->load(callData(point), Value::undef());
      } catch (const SdkErrorPtr& err) {
        code = err->code;
      }
      ok = "binary_sink_required" == code;
    }
#endif
  } else {
    ANSWER.body = "caf\xC3\xA9 " + label;
    Value explain = vmap();
    SdkEntityPtr got = e->load(callData(point), vmap({ { "explain", explain } }));
    Value body = getp(e->data(), "$body");
    Value text = getp(getp(explain, "result"), "text");
    ok = got == e && body.is_string() && body.as_string() == ANSWER.body &&
      text.is_string() && text.as_string() == ANSWER.body;
  }
  report(ok, label);
}

// A raw point's bare stream past limit.buffer is refused before any request,
// read no further; one within it is sent whole.
void bareStreamCase(const std::string& ename, const std::string& op, const Value& point,
                    const std::string& label) {
  auto small = std::make_shared<ProjectNameSDK>(sdktest::atPath(vmap({ { "base", Value("http://127.0.0.1:1") },
    { "auth", vmap({ { "active", Value(false) } }) }, { "limit", vmap({ { "buffer", Value(1024) } }) },
    { "system", vmap({ { "fetch", fetchValue() } }) } })));
  auto bare = [](int count, std::size_t size, std::shared_ptr<int> pulled) {
    return Value(vs::Injector([count, size, pulled](vs::Injection&, const Value& arg,
                                                    const std::string&, const Value&) -> Value {
      if ((arg.is_string() && "cancel" == arg.as_string()) || *pulled >= count) return Value::undef();
      (*pulled)++;
      return Value(std::string(size, 'b'));
    }));
  };
  ANSWER = Answer();
  ARRIVED = Arrived();
  auto pulled = std::make_shared<int>(0);
  Value data = callData(point);
  map_put(data, "$body", bare(64, 512, pulled));
  SdkErrorPtr err;
  try {
    sendWith(small->entityByName(ename), op, data, BinarySources());
  } catch (const SdkErrorPtr& e) {
    err = e;
  }
  bool ok = err && "binary_too_large" == err->code &&
    std::string::npos != err->msg.find("binary::stream(") && *pulled <= 4 && !ARRIVED.seen;
  auto fits = std::make_shared<int>(0);
  data = callData(point);
  map_put(data, "$body", bare(1, 1024, fits));
  sendWith(small->entityByName(ename), op, data, BinarySources());
  report(ok && 1024 == ARRIVED.body.size(), label + " refuses a bare stream past limit.buffer, read no further",
    err ? err->code + ": " + err->msg : "it was not refused");
}

// A raw binary body that is no slot is the operation's own: in test mode it
// answers as declared, a record or text, and no bytes are kept.
std::vector<std::shared_ptr<ProjectNameSDK>> PLAIN_CLIENTS;

void plainCase(const std::string& ename, const std::string& op, const Value& point,
               const std::string& label) {
  PLAIN_CLIENTS.push_back(ProjectNameSDK::testSDK(vmap({ { "entity", vmap({ { ename,
    vmap({ { "p1", params(point) } }) } }) } }), Value::undef()));
  auto sdk = PLAIN_CLIENTS.back();
  SdkEntityPtr e = sdk->entityByName(ename);
  if ("create" != op) {
    e->data(params(point));
    e->match(params(point));
  }
  std::string bytes = "plain " + op;
  SdkEntityPtr got = sendWith(e, op, callData(point), BinarySources{ { "$body",
    binary::bytes(bytes, std::nullopt, as_str(getp(getp(point, "body"), "media"))) } });
  std::string record = vs::jsonify(e->data(), 0);
  Value kept = Value::undef();
  for (const auto& f : sdk->features) {
    if (auto t = std::dynamic_pointer_cast<TestFeature>(f)) kept = getp(t->slots(), ename);
  }
  bool text = "raw" == as_str(getp(getp(point, "response"), "kind"));
  report(got == e && (text || !as_str(getp(e->data(), "id")).empty()) && std::string::npos == record.find(bytes) &&
    (!kept.is_map() || kept.as_map()->empty()), label + ": a plain raw binary body answers a record offline",
    record);
}

// ---- connect and idle limits, around a supplied fetch, on a virtual clock ----

long long CLOCK = 0;
int ASKED = 0;

Value chunks(std::function<Value()> next) {
  return Value(vs::Injector([next](vs::Injection&, const Value& arg, const std::string&,
                                   const Value&) -> Value {
    if (arg.is_string() && "cancel" == arg.as_string()) return Value::undef();
    return next();
  }));
}

Value limitFetch() {
  return Value(vs::Injector([](vs::Injection&, const Value& args, const std::string&,
                               const Value&) -> Value {
    ASKED++;
    std::string url = as_str(vs::getelem(args, Value(int64_t(0))));
    Value def = vs::getelem(args, Value(int64_t(1)));
    auto ends = [&url](const std::string& p) {
      return url.size() >= p.size() && 0 == url.compare(url.size() - p.size(), p.size(), p);
    };
    auto answer = [](Value stream) {
      return vmap({ { "status", Value(200) }, { "statusText", Value("OK") },
        { "headers", vmap({ { "content-type", Value("application/octet-stream") } }) },
        { "json", json_thunk(Value::undef()) }, { "stream", stream } });
    };
    if (ends("/silent")) {
      CLOCK += 100;
      return answer(chunks([]() { return Value::undef(); }));
    }
    if (ends("/stall-headers")) return answer(chunks([]() { CLOCK += 100; return Value("late"); }));
    if (ends("/stall-body")) {
      auto n = std::make_shared<int>(0);
      return answer(chunks([n]() {
        if (1 == ++*n) return Value("abc");
        CLOCK += 100;
        return Value("late");
      }));
    }
    if (ends("/stall-upload")) {
      Value body = getp(def, "body");
      if (body.is_injector()) {
        vs::Injection inj(Value::undef(), Value::undef());
        body.as_injector()(inj, Value::undef(), std::string(""), Value::undef());
        CLOCK += 200;
        body.as_injector()(inj, Value::undef(), std::string(""), Value::undef());
      }
      return answer(chunks([]() { return Value::undef(); }));
    }
    if (ends("/trickle")) {
      auto n = std::make_shared<int>(0);
      return answer(chunks([n]() {
        if (8 <= *n) return Value::undef();
        (*n)++;
        CLOCK += 25;
        return Value("x");
      }));
    }
    return answer(chunks([]() { return Value::undef(); }));
  }));
}

std::vector<std::shared_ptr<ProjectNameSDK>> LIMIT_CLIENTS;

std::shared_ptr<ProjectNameSDK> limitClient(const Value& binary, const Value& timeout = Value::undef(),
                                            bool retried = false) {
  CLOCK = 0;
  ASKED = 0;
  Value now = Value(vs::Injector([](vs::Injection&, const Value&, const std::string&,
                                    const Value&) -> Value { return Value(CLOCK); }));
  Value b = vmap({ { "now", now } });
  for (const auto& kv : *binary.as_map()) map_put(b, kv.first, kv.second);
  // With retry off: another attempt would find an upload's stream spent.
  Value feature = vmap({ { "binary", b }, { "retry", vmap({ { "active", Value(retried) } }) } });
  if (timeout.is_map()) {
    Value t = vmap({ { "now", now } });
    for (const auto& kv : *timeout.as_map()) map_put(t, kv.first, kv.second);
    map_put(feature, "timeout", t);
  }
  LIMIT_CLIENTS.push_back(std::make_shared<ProjectNameSDK>(sdktest::atPath(vmap({ { "base", Value("http://limits.test") },
    { "auth", vmap({ { "active", Value(false) } }) }, { "system", vmap({ { "fetch", limitFetch() } }) },
    { "feature", feature } }))));
  return LIMIT_CLIENTS.back();
}

struct Exchanged {
  std::string body;
  SdkErrorPtr err;
};

Exchanged exchange(const std::shared_ptr<ProjectNameSDK>& sdk, const std::string& path,
                   bool transfer = true, Value body = Value::undef()) {
  CtxPtr ctx = sdk->getUtility()->makeContext(CtxSpec(), sdk->getRootCtx());
  Value def = vmap({ { "method", Value(body.is_undef() ? "GET" : "PUT") }, { "headers", vmap() } });
  if (transfer) map_put(def, "transfer", vmap({ { "direction", Value(body.is_undef() ? "read" : "write") } }));
  if (!body.is_undef()) map_put(def, "body", body);
  Exchanged out;
  try {
    Value res = sdk->getUtility()->fetcher(ctx, "http://limits.test" + path, def);
    Value stream = getp(res, "stream");
    // A body that never ends without its limits is read no further than this.
    for (int reads = 0; reads < 1000; reads++) {
      vs::Injection inj(Value::undef(), Value::undef());
      Value chunk = stream.as_injector()(inj, Value::undef(), std::string(""), Value::undef());
      if (!chunk.is_string() || chunk.as_string().empty()) break;
      out.body += chunk.as_string();
    }
  } catch (const SdkErrorPtr& err) {
    out.err = err;
  }
  return out;
}

bool lapsed(const Exchanged& x, const std::string& kind, long long ms) {
  return x.err && "timeout" == x.err->code && kind == as_str(getp(x.err->timeout, "kind")) &&
    ms == getp(x.err->timeout, "ms").as_int() &&
    std::string::npos != x.err->msg.find(kind + " timeout of " + std::to_string(ms) + "ms");
}

std::string why(const Exchanged& x) {
  return x.err ? x.err->code + ": " + x.err->msg : "body " + x.body;
}

void limitCases() {
  Exchanged x = exchange(limitClient(vmap({ { "connect", Value(60) } })), "/silent");
  report(lapsed(x, "connect", 60), "limits: no answer within connect", why(x));
  x = exchange(limitClient(vmap({ { "idle", Value(60) } })), "/stall-headers");
  report(lapsed(x, "idle", 60), "limits: headers, then no byte within idle", why(x));
  x = exchange(limitClient(vmap({ { "idle", Value(60) } })), "/stall-body");
  report(lapsed(x, "idle", 60), "limits: some body, then no byte within idle", why(x));
  Value endless = Value(vs::Injector([](vs::Injection&, const Value&, const std::string&,
                                        const Value&) -> Value { return Value("xxxx"); }));
  x = exchange(limitClient(vmap({ { "idle", Value(100) } })), "/stall-upload", true, endless);
  report(lapsed(x, "idle", 100), "limits: an upload the server stops reading", why(x));
  x = exchange(limitClient(vmap({ { "idle", Value(80) } })), "/trickle");
  report(!x.err && "xxxxxxxx" == x.body, "limits: a trickle within idle arrives whole", why(x));
  x = exchange(limitClient(vmap({ { "connect", Value(1) }, { "idle", Value(1) } })), "/trickle", false);
  report(!x.err && "xxxxxxxx" == x.body, "limits: a record request is not timed by them", why(x));
  if ("timeout" == makeFeature("timeout")->getName()) {
    Value t = vmap({ { "active", Value(true) }, { "ms", Value(50) } });
    x = exchange(limitClient(vmap({ { "idle", Value(80) } }), t), "/trickle");
    report(!x.err && "xxxxxxxx" == x.body, "limits: the timeout feature leaves a transfer to them", why(x));
    x = exchange(limitClient(vmap({ { "idle", Value(80) } }), t), "/stall-body");
    report(lapsed(x, "idle", 80), "limits: a stalled transfer still fails idle", why(x));
    x = exchange(limitClient(vmap({ { "idle", Value(80) } }), t), "/silent", false);
    report(x.err && "timeout" == x.err->code && x.err->timeout.is_undef() &&
      std::string::npos != x.err->msg.find("exceeded timeout"),
      "limits: a record request fails the feature's own timeout", why(x));
    if ("retry" == makeFeature("retry")->getName()) {
      x = exchange(limitClient(vmap({ { "connect", Value(60) } }), t, true), "/silent");
      report(lapsed(x, "connect", 60) && 1 == ASKED, "limits: a lapse ends the retry beneath timeout",
        why(x) + " after " + std::to_string(ASKED) + " requests");
    }
  }
}

// ---- the core read: the binary feature off, a scripted system.fetch -----------

struct CoreAnswer {
  std::string type;
  std::optional<std::string> coding;
  std::optional<std::string> length;
  int status = 200;
  std::string body;
  std::size_t failAt = std::string::npos;
  std::string asked;
};

CoreAnswer CORE;

Value coreFetch() {
  return Value(vs::Injector([](vs::Injection&, const Value& args, const std::string&,
                               const Value&) -> Value {
    Value def = vs::getelem(args, Value(int64_t(1)));
    CORE.asked = headerOf(getp(def, "headers"), "accept-encoding");
    Value h = vmap({ { "content-type", Value(CORE.type) } });
    if (CORE.coding) map_put(h, "content-encoding", Value(*CORE.coding));
    if (CORE.length) map_put(h, "content-length", Value(*CORE.length));
    auto at = std::make_shared<std::size_t>(0);
    std::string body = CORE.body;
    std::size_t failAt = CORE.failAt;
    Value stream = Value(vs::Injector([at, body, failAt](vs::Injection&, const Value& arg,
                                                         const std::string&, const Value&) -> Value {
      if (arg.is_string() && "cancel" == arg.as_string()) return Value::undef();
      if (failAt <= *at) return vmap({ { "error", Value("ECONNRESET socket hang up") } });
      if (body.size() <= *at) return Value::undef();
      std::size_t n = std::min(body.size(), failAt) - *at;
      std::string chunk = body.substr(*at, n);
      *at += n;
      return Value(chunk);
    }));
    return vmap({ { "status", Value(CORE.status) },
      { "statusText", Value(200 == CORE.status ? "OK" : "Partial Content") }, { "headers", h },
      { "json", json_thunk(Value::undef()) }, { "stream", stream } });
  }));
}

std::vector<std::shared_ptr<ProjectNameSDK>> CORE_CLIENTS;

void coreCase(const std::string& ename, const Value& point, const std::string& label,
              const std::string& code, const std::string& says) {
#if CODEC_HAS_HANDLE
  CORE_CLIENTS.push_back(std::make_shared<ProjectNameSDK>(sdktest::atPath(vmap({ { "base", Value("http://api.test") },
    { "auth", vmap({ { "active", Value(false) } }) },
    { "feature", vmap({ { "binary", vmap({ { "active", Value(false) } }) } }) },
    { "system", vmap({ { "fetch", coreFetch() } }) } }))));
  SdkEntityPtr e = CORE_CLIENTS.back()->entityByName(ename);
  e->data(params(point));
  e->match(params(point));
  std::vector<uint8_t> got;
  SdkErrorPtr err;
  try {
    got = binaryHandle(e, actionOf(point)).bytes();
  } catch (const SdkErrorPtr& e2) {
    err = e2;
  }
  bool ok = code.empty()
    ? !err && std::string(got.begin(), got.end()) == CORE.body && "identity" == CORE.asked
    : err && code == err->code && std::string::npos != err->msg.find(says) &&
      std::string::npos == err->msg.find("ECONNRESET");
  report(ok, label, err ? err->code + ": " + err->msg : std::string());
#endif
}

void coreCases(const std::string& ename, const Value& point, const std::string& base) {
  std::string media = as_str(getp(getp(point, "response"), "media"));
  CORE = CoreAnswer();
  CORE.type = media;
  CORE.body = "core-read-bytes";
  CORE.coding = std::string("identity, IDENTITY");
  coreCase(ename, point, base + ": the core read asks for identity, and takes it listed twice", "", "");
  CORE.coding.reset();
  CORE.status = 206;
  coreCase(ename, point, base + ": the core read takes a 200 and nothing else", "request_status",
    "request: 206: Partial Content");
  CORE.status = 200;
  CORE.coding = std::string("gzip");
  coreCase(ename, point, base + ": the core read refuses a coded answer", "binary_type_unexpected",
    "content-encoding gzip");
  CORE.coding.reset();
  CORE.type = "text/html";
  coreCase(ename, point, base + ": the core read refuses an undeclared type", "binary_type_unexpected",
    "text/html");
  CORE.type = media;
  CORE.body = std::string(100, 'h');
  CORE.length = std::string("200");
  coreCase(ename, point, base + ": the core read refuses a body short of its length", "binary_truncated",
    "100 of the 200 bytes");
  CORE.length.reset();
  CORE.failAt = 40;
  coreCase(ename, point, base + ": the core read fails a broken body as truncated", "binary_truncated",
    "stopped after 40 bytes");
}

// ---- another origin, through the client's own handle and a scripted fetch ------
//
// Two logical origins: a download follows bare of every credential, an upload
// is refused, and the Location's query never reaches a diagnostic.

const std::string ORIGIN_SECRET = "ORIGIN-SECRET-w2e3r4t5";
const std::string CAPABILITY = "CAPSIG-q1w2e3r4t5";
const std::string API = "http://127.0.0.1:1";
const std::string OTHER = "http://localhost:2";

struct Seen {
  std::string where;
  std::string method;
  std::string url;
  Value headers;
  std::string authorization;
};

// RFC 4648 base64; other bytes are skipped.
std::string unbase64(const std::string& in) {
  static const std::string A = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  std::string out;
  unsigned acc = 0;
  int bits = 0;
  for (char c : in) {
    size_t at = A.find(c);
    if (std::string::npos == at) continue;
    acc = ((acc << 6) | static_cast<unsigned>(at)) & 0xFFFFu;
    bits += 6;
    if (8 <= bits) {
      bits -= 8;
      out.push_back(static_cast<char>((acc >> bits) & 0xFFu));
    }
  }
  return out;
}

// The credential where a hop may carry it: where this API's own auth puts it
// (a header, a Basic pair, a cookie, the query), or in the header these cases
// set, which is all an API declaring no auth carries.
bool carries(const Seen& s) {
  std::string basic = s.authorization.substr(0, 6);
  std::transform(basic.begin(), basic.end(), basic.begin(), ascii::lower);
  return std::string::npos != vs::jsonify(s.headers, 0).find(ORIGIN_SECRET) ||
    std::string::npos != s.url.find(ORIGIN_SECRET) ||
    ("basic " == basic && std::string::npos != unbase64(s.authorization.substr(6)).find(ORIGIN_SECRET));
}

std::vector<Seen> SEEN;
int REFUSED = 0;
int FOLLOWED = 0;
int LEAKED = 0;
int ORIGIN_CASES = 0;
int ORIGIN_READS = 0;
int ORIGIN_WRITES = 0;

Value originFetch(bool self) {
  return Value(vs::Injector([self](vs::Injection&, const Value& args, const std::string&,
                                   const Value&) -> Value {
    std::string url = as_str(vs::getelem(args, Value(int64_t(0))));
    Value def = vs::getelem(args, Value(int64_t(1)));
    Value headers = getp(def, "headers");
    std::string method = as_str(getp(def, "method"));
    if (method.empty()) method = "GET";
    std::string where = 0 == url.compare(0, OTHER.size(), OTHER) ? "other" : "api";
    SEEN.push_back({ where, method, url, headers, headerOf(headers, "authorization") });
    if ("other" == where && carries(SEEN.back())) LEAKED++;
    if (self) {
      return vmap({ { "status", Value(200) }, { "statusText", Value("OK") }, { "redirected", Value(true) },
        { "url", Value(OTHER + "/far") },
        { "headers", vmap({ { "content-type", Value(headerOf(headers, "x-want")) } }) },
        { "body", Value("FAR-BYTES") }, { "json", json_thunk(Value::undef()) } });
    }
    if ("other" == where) {
      return vmap({ { "status", Value(200) }, { "statusText", Value("OK") },
        { "headers", vmap({ { "content-type", Value(headerOf(headers, "x-want")) } }) },
        { "body", Value("GET" == method ? "FAR-BYTES" : "{}") }, { "json", json_thunk(vmap()) } });
    }
    return vmap({ { "status", Value("GET" == method ? 302 : 307) }, { "statusText", Value("Found") },
      { "headers", vmap({ { "location", Value(OTHER + "/far?sig=" + CAPABILITY) } }) },
      { "json", json_thunk(Value::undef()) } });
  }));
}

std::vector<std::shared_ptr<ProjectNameSDK>> ORIGIN_CLIENTS;

// Retry, where this SDK carries it: it repeats no refusal.
Value retryOn() {
  return fh::fhHasFeature("retry")
    ? vmap({ { "retry", vmap({ { "active", Value(true) }, { "delay", vmap({ { "min", Value(1) } }) } }) } }) : vmap();
}

SdkEntityPtr originEntity(const std::string& ename, const Value& point, const std::string& want,
                          bool self = false) {
  ORIGIN_CLIENTS.push_back(std::make_shared<ProjectNameSDK>(sdktest::atPath(fh::fhSigned(sdktest::withCredential(
    vmap({ { "base", Value(API) }, { "feature", retryOn() },
    { "system", vmap({ { "fetch", originFetch(self) } }) },
    { "clean", vmap({ { "values", vlist({ Value(ORIGIN_SECRET) }) } }) },
    { "headers", vmap({ { "authorization", Value("Bearer " + ORIGIN_SECRET) },
                        { "x-want", Value(want) } }) } }), ORIGIN_SECRET.c_str(), ORIGIN_SECRET.c_str())))));
  SdkEntityPtr e = ORIGIN_CLIENTS.back()->entityByName(ename);
  e->data(params(point));
  e->match(params(point));
  return e;
}

void originCases(const std::string& ename, const std::string& op, const Value& point,
                 const std::string& label) {
#if CODEC_HAS_HANDLE
  Value rs = getp(point, "response");
  Value rb = getp(point, "body");
  bool read = "load" == op && isSlot(ename, op, point);
  bool write = "load" != op && isSlot(ename, op, point);
  if (read) {
    ORIGIN_READS++;
    ORIGIN_CASES++;
    SEEN.clear();
    std::string why;
    bool ok = false;
    try {
      std::vector<uint8_t> got = binaryHandle(originEntity(ename, point, as_str(getp(rs, "media"))),
        actionOf(point)).bytes();
      bool api = 2 == SEEN.size() && "api" == SEEN[0].where &&
        carries(SEEN[0]) && "other" == SEEN[1].where &&
        SEEN[1].authorization.empty();
      ok = "FAR-BYTES" == std::string(got.begin(), got.end()) && api;
      why = "the hops: " + std::to_string(SEEN.size());
    } catch (const SdkErrorPtr& err) {
      why = err->code + ": " + err->msg;
    }
    if (ok) FOLLOWED++;
    report(ok && 0 == LEAKED, label + ": a download follows to another origin, bare", why);

    ORIGIN_CASES++;
    SEEN.clear();
    SdkErrorPtr err;
    try {
      binaryHandle(originEntity(ename, point, as_str(getp(rs, "media")), true), actionOf(point)).bytes();
    } catch (const SdkErrorPtr& e2) {
      err = e2;
    }
    ok = err && "binary_redirect_refused" == err->code;
    if (ok) REFUSED++;
    report(ok, label + ": a fetch that followed a redirect by itself is refused",
      err ? err->code + ": " + err->msg : std::string("it was taken"));
  }
  if (write) {
    ORIGIN_WRITES++;
    ORIGIN_CASES++;
    SEEN.clear();
    Value explain = vmap();
    SdkErrorPtr err;
    try {
      binaryHandle(originEntity(ename, point, "application/json"), actionOf(point))
        .put(binary::bytes(std::string("UP"), std::nullopt, as_str(getp(rb, "media"))), Value::undef(),
             vmap({ { "explain", explain } }));
    } catch (const SdkErrorPtr& e2) {
      err = e2;
    }
    std::string shown = vs::jsonify(explain, 0) + (err ? err->msg + err->to_string() : std::string());
    bool ok = err && "binary_redirect_refused" == err->code &&
      std::string::npos != err->msg.find("an upload never follows") && 1 == SEEN.size() &&
      "api" == SEEN[0].where && !explain.as_map()->empty() && std::string::npos == shown.find(CAPABILITY);
    if (ok) REFUSED++;
    report(ok, label + ": an upload never follows to another origin",
      err ? err->code + ": " + err->msg : std::string("it was sent"));
  }
#endif
}

std::vector<std::string> sortedKeys(const Value& m) {
  std::vector<std::string> out;
  if (m.is_map()) {
    for (const auto& kv : *m.as_map()) out.push_back(kv.first);
  }
  std::sort(out.begin(), out.end());
  return out;
}

// Whether a case ran for every endpoint the suite can drive. Of those whose body or answer
// is no JSON it sends the body of a write and reads the answer of a load; an SDK with none
// of these says so.
bool drivesEveryPoint(const Value& entities) {
  std::string coded, missed;
  bool driven = false;
  for (const auto& ename : sortedKeys(entities)) {
    Value ops = getp(getp(entities, ename), "op");
    for (const auto& op : sortedKeys(ops)) {
      Value points = getp(getp(ops, op), "points");
      for (const auto& point : points.is_list() ? *points.as_list() : std::vector<Value>{}) {
        bool sends = isCoded(getp(point, "body"));
        bool answers = isCoded(getp(point, "response"));
        if (!sends && !answers) continue;
        std::string label = labelOf(ename, op, point);
        coded += (coded.empty() ? "" : ", ") + label;
        if (!(sends && isWrite(op)) && !(answers && "load" == op)) continue;
        driven = true;
        if (0 == REACHED.count(label)) missed += (missed.empty() ? "" : ", ") + label;
      }
    }
  }
  if (coded.empty()) std::cerr << "codec: no form, multipart or raw point was found\n";
  if (!missed.empty()) std::cerr << "codec: no case drives " << missed << "\n";
  if (!coded.empty() && !driven) {
    std::cout << "codec: skipped, the suite sends what a write sends and reads what a load reads, "
      "so it drives none of " << coded << "\n";
  }
  return !coded.empty() && missed.empty();
}

}  // namespace

int main() {
  CLIENT = std::make_shared<ProjectNameSDK>(sdktest::atPath(vmap({ { "base", Value("http://127.0.0.1:1") },
    { "auth", vmap({ { "active", Value(false) } }) },
    { "system", vmap({ { "fetch", fetchValue() } }) } })));

  Value entities = getp(sharedConfig(), "entity");
  for (const auto& ename : sortedKeys(entities)) {
    SdkEntityPtr probe = CLIENT->entityByName(ename);
    if (!probe) continue;
    bool session = nullptr != binarySessionOf(probe.get());
    Value ops = getp(getp(entities, ename), "op");
    for (const auto& op : sortedKeys(ops)) {
      bool writes = isWrite(op);
      Value points = getp(getp(ops, op), "points");
      if (!points.is_list()) continue;
      for (const auto& point : *points.as_list()) {
        std::string label = labelOf(ename, op, point);
        std::string rbk = as_str(getp(getp(point, "body"), "kind"));
        std::string header = transferHeader(*points.as_list(), point);
        if (!header.empty()) {
          if (isCoded(getp(point, "body")) || isCoded(getp(point, "response"))) {
            REACHED.insert(label);
            std::cout << "codec: " << label << " left out, its endpoint requires " << header << "\n";
          }
          continue;
        }
        int before = RAN;
        try {
          if (writes && ("form" == rbk || "multipart" == rbk)) encodedCase(ename, op, point, label);
          if (writes && "raw" == rbk) {
            // On a session entity a raw write that is no slot is the
            // session's append, its driver's.
            if (!session || isSlot(ename, op, point)) rawSendCase(ename, op, point, label);
            if (!session && !slotOf(ename, point) && is_true(getp(getp(point, "body"), "binary"))) {
              plainCase(ename, op, point, label);
            }
            bareStreamCase(ename, op, point, label);
          }
          if ("load" == op && "raw" == as_str(getp(getp(point, "response"), "kind"))) {
            rawReadCase(ename, point, label);
            if (isSlot(ename, op, point)) coreCases(ename, point, label);
          }
          if (before < RAN) REACHED.insert(label);
          originCases(ename, op, point, label);
        } catch (const SdkErrorPtr& err) {
          report(false, label, err->code + ": " + err->msg);
        }
      }
    }
  }

  std::cout << "binary: this SDK ships no transport: the hop rule and the limits are applied "
    "around a supplied system.fetch\n";
  if (0 < ORIGIN_CASES) {
    std::vector<std::string> lack;
    if (0 == ORIGIN_READS) lack.push_back("no read slot to follow");
    if (0 == ORIGIN_WRITES) lack.push_back("no write slot to refuse");
    if (!lack.empty()) std::cout << "binary: origins has " << lack[0] << (1 < lack.size() ? " and " + lack[1] : "") << "\n";
    std::cout << "binary: origins refused " << REFUSED << " redirect(s), followed " << FOLLOWED <<
      ", leaked " << LEAKED << " credential(s)\n";
  } else {
    std::cout << "binary: origins skipped, this SDK declares no binary slot\n";
    std::cout << "binary: origins refused 0 redirect(s), followed 0, leaked 0 credential(s)\n";
  }
  limitCases();

  std::cout << "codec: ran " << RAN << " case(s), " << FAILED << " failed\n";
  return drivesEveryPoint(entities) && 0 == FAILED ? 0 : 1;
}

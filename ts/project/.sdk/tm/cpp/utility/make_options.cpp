#include "make_options.hpp"

#include <algorithm>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "clean.hpp"
#include "option.hpp"
#include "prepare_headers.hpp"
#include "ring.hpp"
#include "../core/schema.hpp"
#include "../core/sdk.hpp"

namespace sdk {
namespace util {

namespace {

const char* const CLEAN[] = {"active", "keys", "values", "mask", "hint", "min"};

// The auth options a scheme sets, by the key after `auth.` in each option's id.
const char* const SCHEME_AUTH[] = {"prefix", "name"};

// An option's value at its path in a map, by its id.
Value read(const Value& map, const std::string& id) {
  return optionWalk(map, optionPath(id));
}

std::vector<std::string> keysOf(const std::string& path) {
  std::vector<std::string> keys;
  size_t start = 0;
  for (;;) {
    size_t dot = path.find('.', start);
    keys.push_back(path.substr(start, std::string::npos == dot ? std::string::npos : dot - start));
    if (std::string::npos == dot) return keys;
    start = dot + 1;
  }
}

// Sets a value at a path, making the maps absent on the way; undef removes it.
// A value on the way that is not a map is left for validation to refuse.
void place(const Value& map, const std::string& path, const Value& value) {
  std::vector<std::string> keys = keysOf(path);
  Value node = map;
  for (size_t i = 0; i + 1 < keys.size(); i++) {
    Value next = mapget(node, keys[i]);
    if (!next.is_map()) {
      if (value.is_undef() || !is_nullish(next)) return;
      next = vmap();
      map_put(node, keys[i], next);
    }
    node = next;
  }
  if (value.is_undef()) {
    map_remove(node, keys.back());
  } else {
    map_put(node, keys.back(), value);
  }
}

// A copy of the map without the value at a path, copying only the maps on the way.
Value without(const Value& map, const std::string& path) {
  size_t dot = path.find('.');
  std::string key = path.substr(0, dot);
  if (!map.is_map() || !map_contains(map, key)) return map;
  Value out = vmap();
  for (const auto& kv : *map.as_map()) map_put(out, kv.first, kv.second);
  if (std::string::npos == dot) {
    map_remove(out, key);
  } else {
    map_put(out, key, without(mapget(map, key), path.substr(dot + 1)));
  }
  return out;
}

// A value as a caller passes it at a path: `{ a: { b: value } }`.
std::string passed(const std::string& path, const std::string& value) {
  std::vector<std::string> keys = keysOf(path);
  std::string inner = value;
  for (size_t i = keys.size(); 0 < i; i--) inner = "{ " + keys[i - 1] + ": " + inner + " }";
  return inner;
}

// The over values on base, which it changes: maps merge at every depth, and
// anything else, a list among them, replaces what is beneath it.
Value overlay(const Value& base, const Value& over) {
  if (!base.is_map() || !over.is_map()) return over.is_undef() ? base : over;
  for (const auto& kv : *over.as_map()) map_put(base, kv.first, overlay(mapget(base, kv.first), kv.second));
  return base;
}

void addSecrets(const Value& cleancfg, const Value& opts) {
  for (const OptionEntry* entry : optionEntries()) {
    if (entry->active && entry->secret) {
      cleanAddSensitive(cleancfg, optionWalk(opts, entry->path), true);
    }
  }
}

// A copy of the config's options with the primary's auth options replaced by
// the scheme's, each at its option's path.
Value schemeAuth(const Value& cfgopts, const Value& auth) {
  Value out = Struct::clone(cfgopts);
  for (const char* key : SCHEME_AUTH) {
    place(out, optionPath(std::string("auth.") + key), Struct::clone(mapget(auth, key)));
  }
  return out;
}

Value plain(const Value& block, const std::string& name) {
  if (!block.is_map()) return block;
  Value out = vmap();
  for (const auto& kv : *block.as_map()) {
    if ("entity" != kv.first && !("rbac" == name && "rules" == kv.first)) {
      map_put(out, kv.first, kv.second);
    }
  }
  return out;
}

// The options to scan for secrets. The feature map is keyed by feature
// names, not field names, so it is scanned as a list: `secrets` must not
// make every setting of that feature a secret. A feature's entity block,
// rbac's rules and the clean settings, wherever the model places them, are skipped.
Value settings(const Value& opts) {
  Value out = vmap();
  if (!opts.is_map()) return out;
  for (const auto& kv : *opts.as_map()) {
    if ("feature" == kv.first && (kv.second.is_map() || kv.second.is_list())) {
      Value list = vlist();
      if (kv.second.is_map()) {
        for (const auto& f : *kv.second.as_map()) list.as_list()->push_back(plain(f.second, f.first));
      } else {
        for (const auto& f : *kv.second.as_list()) {
          Value name = f.is_map() ? getp(f, "name") : Value::undef();
          list.as_list()->push_back(plain(f, name.is_string() ? name.as_string() : ""));
        }
      }
      map_put(out, kv.first, list);
    } else {
      map_put(out, kv.first, kv.second);
    }
  }
  out = without(out, "clean");
  for (const char* key : CLEAN) out = without(out, optionPath(std::string("clean.") + key));
  return out;
}

// Whether a feature starts: its switch may sit outside the feature map.
bool starts(const std::string& name, const Value& dflt, const Value& opts, const Value& cfgopts) {
  std::string path = featurePath(name, "active");
  Value on = optionWalk(opts, path);
  if (is_nullish(on)) on = optionWalk(cfgopts, path);
  return is_true(is_nullish(on) ? getp(dflt, "active") : on);
}

// The model's options for a feature sit beneath the caller's. Undef when there
// is nothing to merge.
Value featureDefaults(const Value& cfgfeature, const Value& opts, const Value& cfgopts) {
  Value feature = mapget(opts, "feature");
  if (!cfgfeature.is_map() || !(feature.is_map() || is_nullish(feature))) return Value::undef();
  Value out = vmap();
  if (feature.is_map()) {
    for (const auto& g : *feature.as_map()) map_put(out, g.first, g.second);
  }
  for (const auto& c : *cfgfeature.as_map()) {
    Value dflt = getp(c.second, "options");
    Value fopts = mapget(out, c.first);
    if (!dflt.is_map() || (is_nullish(fopts) && !starts(c.first, dflt, opts, cfgopts)) ||
        (!is_nullish(fopts) && !fopts.is_map())) {
      continue;
    }
    map_put(out, c.first, overlay(Struct::clone(dflt), fopts));
  }
  return out;
}

// A templated base URL takes each {name} from the server variables. An empty value
// cannot make a working URL, so it fails construction, except in test mode,
// where it becomes test-<name>.
std::string resolveServerBase(const std::string& base, const Value& server, bool testmode,
                              const std::string& sdkname, const Value& cleancfg, CtxPtr ctx) {
  auto namechar = [](char c) {
    return ('a' <= c && c <= 'z') || ('A' <= c && c <= 'Z') || ('0' <= c && c <= '9') || '_' == c;
  };

  std::string out;
  size_t i = 0;
  while (i < base.size()) {
    size_t j = i + 1;
    if ('{' == base[i]) {
      while (j < base.size() && namechar(base[j])) j++;
    }
    // A placeholder only when it closes and the name is [A-Za-z0-9_]+.
    if ('{' != base[i] || j == i + 1 || j >= base.size() || '}' != base[j]) {
      out += base[i];
      i++;
      continue;
    }
    std::string name = base.substr(i + 1, j - i - 1);
    Value val = server.is_map() ? getp(server, name) : Value::undef();
    if (val.is_string() && !val.as_string().empty()) {
      out += val.as_string();
    } else if (testmode) {
      out += "test-" + name;
    } else {
      throw std::make_shared<SdkError>("server_var_required", cleanString(cleancfg,
          sdkname + ": the server variable '" + name + "' is required: the API base URL is '" +
          base + "' \u2014 pass " + passed(optionPath("server.variable"), "{ " + name + ": '...' }") +
          " in the SDK options"), ctx.get());
    }
    i = j + 1;
  }
  return out;
}

std::string text(const Value& val, const std::string& key) {
  Value found = val.is_map() ? getp(val, key) : Value::undef();
  return found.is_string() ? found.as_string() : "";
}

std::vector<Value> listOf(const Value& val) {
  return val.is_list() ? *val.as_list() : std::vector<Value>{};
}

std::vector<std::string> strings(const Value& val) {
  std::vector<std::string> out;
  for (const Value& item : listOf(val)) {
    if (item.is_string()) out.push_back(item.as_string());
  }
  return out;
}

std::string joinOf(const std::vector<std::string>& parts, const std::string& sep) {
  std::string out;
  for (size_t i = 0; i < parts.size(); i++) out += (0 == i ? "" : sep) + parts[i];
  return out;
}

// A new map holding the same values; the map is untouched.
Value shallow(const Value& map) {
  Value out = vmap();
  if (map.is_map()) {
    for (const auto& kv : *map.as_map()) map_put(out, kv.first, kv.second);
  }
  return out;
}

// The set a client uses, and how it was chosen: by name, by its values, or first.
struct Chosen {
  Value set = Value::undef();
  std::string by;
};

// A scheme has what it sends with: every slot's credential, or for a kind
// that refreshes its token, the token or what refreshes it.
bool schemeMet(const Value& scheme, const std::function<bool(const Value&)>& value) {
  Value slot = getp(scheme, "slot");
  std::string kind = text(scheme, "kind");
  if ("client" == kind) {
    return value(getp(slot, "token")) || (value(getp(slot, "id")) && value(getp(slot, "secret")));
  }
  if ("refresh" == kind) return value(getp(slot, "token")) || value(getp(slot, "refresh"));
  if (slot.is_map()) {
    for (const auto& kv : *slot.as_map()) {
      if (!value(kv.second)) return false;
    }
  }
  return true;
}

// A set by its name, its schemes' names joined by + in any order, else the
// set a declared scheme, or a kind only one scheme has, is sent alone in.
Value namedSet(const std::vector<Value>& sets, const std::string& name, const std::string& sdkname,
               const Value& cleancfg, CtxPtr ctx) {
  auto key = [](const std::string& n) {
    std::vector<std::string> parts;
    size_t start = 0;
    for (;;) {
      size_t plus = n.find('+', start);
      parts.push_back(n.substr(start, std::string::npos == plus ? std::string::npos : plus - start));
      if (std::string::npos == plus) break;
      start = plus + 1;
    }
    std::sort(parts.begin(), parts.end());
    return joinOf(parts, "+");
  };
  for (const Value& set : sets) {
    if (key(name) == key(text(set, "name"))) return set;
  }

  std::vector<Value> schemes;
  for (const Value& set : sets) {
    for (const Value& s : listOf(getp(set, "scheme"))) schemes.push_back(s);
  }
  std::vector<std::string> kinded;
  bool declared = false;
  for (const Value& s : schemes) {
    if (text(s, "name") == name) declared = true;
    if (text(s, "kind") == name &&
        kinded.end() == std::find(kinded.begin(), kinded.end(), text(s, "name"))) {
      kinded.push_back(text(s, "name"));
    }
  }
  auto holding = [&sets](const std::vector<std::string>& names) {
    std::vector<std::string> out;
    for (const Value& set : sets) {
      for (const Value& s : listOf(getp(set, "scheme"))) {
        if (names.end() != std::find(names.begin(), names.end(), text(s, "name"))) {
          out.push_back(text(set, "name"));
          break;
        }
      }
    }
    return out;
  };

  if (declared || 1 == kinded.size()) {
    const std::string scheme = declared ? name : kinded[0];
    for (const Value& set : sets) {
      std::vector<Value> held = listOf(getp(set, "scheme"));
      if (1 == held.size() && scheme == text(held[0], "name")) return set;
    }
    std::vector<std::string> sending = holding({scheme});
    std::vector<std::string> quoted;
    for (const auto& n : sending) quoted.push_back("'" + n + "'");
    throw std::make_shared<SdkError>("scheme_unknown", cleanString(cleancfg,
        sdkname + ": no set sends the auth scheme '" + scheme + "' alone: name " +
        (1 == sending.size() ? "the set " : "one of the sets ") + joinOf(quoted, ", ")), ctx.get());
  }

  if (1 < kinded.size()) {
    throw std::make_shared<SdkError>("scheme_ambiguous", cleanString(cleancfg,
        sdkname + ": the API declares " + std::to_string(kinded.size()) + " '" + name +
        "' schemes: name one of " + joinOf(holding(kinded), ", ")), ctx.get());
  }

  std::vector<std::string> names;
  for (const Value& set : sets) {
    if (!text(set, "name").empty()) names.push_back(text(set, "name"));
  }
  throw std::make_shared<SdkError>("scheme_unknown", cleanString(cleancfg,
      sdkname + ": no auth scheme is named '" + name + "': the API declares " +
      (names.empty() ? std::string("none") : joinOf(names, ", "))), ctx.get());
}

// The set the caller names, else the server in use's, else the first whose
// every credential has a value, else the first.
Chosen authSet(const Value& config, const Value& given, const Value& opts, const Value& cfgopts,
               const std::string& sdkname, const Value& cleancfg, CtxPtr ctx) {
  std::vector<Value> sets = listOf(getp(config, "sets"));
  Value active = read(given, "auth.active");
  if ((active.is_bool() && !active.as_bool()) || sets.empty()) return Chosen{};

  std::vector<Value> servers = listOf(getp(config, "servers"));
  Value named = read(given, "server.name");
  Value givenbase = read(given, "base");
  Value server = Value::undef();
  if (named.is_string()) {
    for (const Value& s : servers) {
      if (!server.is_map() && text(s, "name") == named.as_string()) server = s;
    }
  } else if ((!givenbase.is_string() || givenbase.as_string().empty()) && !servers.empty()) {
    server = servers[0];
  }
  std::string name = as_str(read(given, "auth.scheme"));
  if (name.empty() && server.is_map()) {
    Value own = getp(server, "set");
    name = as_str(is_nullish(own) ? getp(server, "scheme") : own);
  }
  if (!name.empty()) return Chosen{namedSet(sets, name, sdkname, cleancfg, ctx), "name"};

  auto value = [&](const Value& id) {
    if (!id.is_string()) return false;
    std::string at = optionPath(id.as_string());
    Value val = optionWalk(opts, at);
    if (is_nullish(val)) val = optionWalk(cfgopts, at);
    return val.is_string() && !val.as_string().empty();
  };
  for (const Value& set : sets) {
    bool met = true;
    for (const Value& s : listOf(getp(set, "scheme"))) met = met && schemeMet(s, value);
    if (met) return Chosen{set, "met"};
  }
  return Chosen{sets[0], "first"};
}

// The chosen set's exchange in the feature's options, where the model's hold
// the primary's. A key bound to an option of its own goes to that option.
std::pair<Value, Value> setExchange(const Value& config, const Value& cfgopts, const Value& set) {
  Value scheme = Value::undef();
  for (const Value& s : listOf(getp(set, "scheme"))) {
    if (!scheme.is_map() && getp(s, "exchange").is_map()) scheme = s;
  }
  Value exchange = getp(scheme, "exchange");
  Value fopts = getp(getp(getp(config, "feature"), "secrets"), "options");
  if (!exchange.is_map() || !fopts.is_map()) return {config, cfgopts};
  std::string block = featurePath("secrets", "exchange");
  Value own = vmap();
  Value placed = cfgopts;
  bool copied = false;
  for (const auto& kv : *exchange.as_map()) {
    Value bound = "scope" == kv.first ? getp(getp(scheme, "slot"), "scope") : Value::undef();
    std::string at = bound.is_string() ? optionPath(bound.as_string()) :
      featurePath("secrets", "exchange." + kv.first);
    if (block + "." + kv.first == at) {
      map_put(own, kv.first, Struct::clone(kv.second));
    } else {
      if (!copied) {
        placed = Struct::clone(cfgopts);
        copied = true;
      }
      place(placed, at, Struct::clone(kv.second));
    }
  }
  Value beneath = getp(fopts, "exchange");
  Value options = shallow(fopts);
  map_put(options, "exchange", overlay(beneath.is_map() ? Struct::clone(beneath) : vmap(), own));
  Value secrets = shallow(getp(getp(config, "feature"), "secrets"));
  map_put(secrets, "options", options);
  Value feature = shallow(getp(config, "feature"));
  map_put(feature, "secrets", secrets);
  Value out = shallow(config);
  map_put(out, "feature", feature);
  return {out, placed};
}

// [`$NOF`, {min: 1}, ..., `$NIL`]: an absent value passes it and stays absent.
bool optionalEntry(const Value& spec) {
  Value count = Struct::getelem(spec, 1);
  Value first = Struct::getelem(spec, 0);
  Value last = Struct::getelem(spec, -1);
  Value least = getp(count, "min");
  return Struct::islist(spec) && first.is_string() && "`$NOF`" == first.as_string() &&
    last.is_string() && "`$NIL`" == last.as_string() && Struct::ismap(count) &&
    1 == Struct::keysof(count).size() && least.is_number() && 1.0 == least.as_double();
}

// An absent value gives no keys. A map spec left with no named key validates
// as open, unless its `$CHILD` names every given key anyway.
std::vector<std::string> unusedOptional(const Value& spec, Value given) {
  if (is_nullish(given)) given = vmap();
  if (!Struct::ismap(spec) || !Struct::ismap(given)) return {};
  std::vector<std::string> names = Struct::keysof(given);
  std::vector<std::string> drop;
  bool named = false;
  for (const auto& key : Struct::keysof(spec)) {
    if (std::string::npos != key.find('$')) continue;
    if (names.end() == std::find(names.begin(), names.end(), key) &&
        optionalEntry(getp(spec, key))) {
      drop.push_back(key);
    } else {
      named = true;
    }
  }
  return named || Struct::haskey(spec, "`$CHILD`") ? drop : std::vector<std::string>();
}

// The spec less the optional entries the options leave out, one per set:
// validating their alternatives is the bulk of a client's construction.
const Value& givenOptspec(const Value& optspec, const Value& opts) {
  std::vector<std::string> top = unusedOptional(optspec, opts);
  std::vector<std::string> named = unusedOptional(getp(optspec, "feature"), getp(opts, "feature"));
  if (top.empty() && named.empty()) return optspec;
  static std::mutex lock;
  static std::map<std::pair<std::vector<std::string>, std::vector<std::string>>, Value> memo;
  std::lock_guard<std::mutex> guard(lock);
  auto found = memo.find({top, named});
  if (memo.end() != found) return found->second;
  Value spec = Struct::clone(optspec);
  for (const auto& name : top) Struct::delprop(spec, name);
  for (const auto& name : named) Struct::delprop(getp(spec, "feature"), name);
  return memo.emplace(std::make_pair(top, named), spec).first->second;
}

}  // namespace

// The digests the signer carries: the vendored crypto has SHA-256 alone.
static const std::vector<std::string> SIGN_DIGESTS = {"sha256"};

std::string uncarriedDigest(const Value& scheme) {
  for (const Value& d : {Struct::getpath(scheme, {"hmac", "digest"}),
                         Struct::getpath(scheme, {"hmac", "body", "digest"})}) {
    if (d.is_string() &&
        std::find(SIGN_DIGESTS.begin(), SIGN_DIGESTS.end(), d.as_string()) == SIGN_DIGESTS.end()) {
      return d.as_string();
    }
  }
  return "";
}

std::string digestRefusal(const std::string& sdkname, const std::string& scheme,
                          const std::string& digest) {
  return sdkname + ": the auth scheme '" + scheme + "' signs with " + digest +
    ", which this SDK's language does not carry yet: choose another scheme with " +
    optionPath("auth.scheme");
}

bool secretsActive(const Value& options) {
  CtxSpec cs;
  cs.options = options;
  return secretsActive(std::make_shared<Context>(cs, nullptr));
}

// Whether the constructor turns a feature on, asked before there is a table.
static bool featureActive(const Value& options, const std::string& name) {
  CtxSpec cs;
  cs.options = options;
  return is_true(featureOption(std::make_shared<Context>(cs, nullptr), name, "active"));
}

// The caller's own variables, else the option's own default; never the base URL's.
static Value ownVariables(const Value& given) {
  Value own = read(given, "server.variable");
  const OptionEntry* entry = OPTION("server.variable");
  return own.is_undef() && nullptr != entry && entry->active ? entry->dflt : own;
}

Value makeOptions(CtxPtr ctx) {
  Value options = ctx->options();
  if (!options.is_map()) options = vmap();

  Value opts = Struct::clone(options);

  Value config = ctx->config;
  if (!config.is_map()) config = vmap();
  Value cfgopts = Helpers::toMapAny(getp(config, "options"));
  if (!cfgopts.is_map()) cfgopts = vmap();
  Value nameV = Struct::getpath(config, {"main", "name"});
  std::string sdkname = nameV.is_string() && !nameV.as_string().empty()
    ? nameV.as_string() : "SDK";
  const Value& given = options;
  if (const std::optional<std::string> at = ringAt(options)) {
    throw ctx->makeError("options_invalid", sdkname + ": the " + *at + " option is a circular reference");
  }

  // Registered BEFORE validation, so refusing a mistyped credential is clean too.
  Value cleanopts = cleanDefaults();
  for (const Value& layer : {cfgopts, opts}) {
    for (const char* key : CLEAN) {
      Value val = read(layer, std::string("clean.") + key);
      if (!val.is_undef() && kindOf(val) == kindOf(getp(cleanopts, key))) {
        map_put(cleanopts, key, Struct::clone(val));
      }
    }
  }
  Value derivedClean = makeCleanConfig(cleanopts);
  cleanAddSensitive(derivedClean, settings(opts));
  for (const Value& src : {cfgopts, opts}) {
    for (const auto& raw : cleanStrings(read(src, "clean.values"))) {
      cleanAdd(derivedClean, Value(raw));
    }
  }

  // A feature list is a map in add-order: its position is the order the
  // features are added in.
  std::vector<std::string> featureOrder;
  {
    Value rawFeature = getp(opts, "feature");
    if (rawFeature.is_list()) {
      Value fmap = vmap();
      for (const auto& entry : *rawFeature.as_list()) {
        if (entry.is_map()) {
          Value fname = getp(entry, "name");
          if (fname.is_string()) {
            std::string nm = fname.as_string();
            Value fopts = Struct::clone(entry);
            map_remove(fopts, "name");
            map_put(fmap, nm, fopts);
            featureOrder.push_back(nm);
          }
        }
      }
      map_put(opts, "feature", fmap);
    }
  }
  addSecrets(derivedClean, opts);

  // Refused before validation: an option in a former form, at a former path,
  // or retired, naming what to set now.
  OptionRefusal refused = refusedOption(opts);
  if (!refused.code.empty()) {
    throw std::make_shared<SdkError>(refused.code, cleanString(derivedClean,
        sdkname + ": the " + refused.at + " option " + refused.text), ctx.get());
  }

  // Either switch puts the client in test mode; the mock transport is on
  // unless the caller switched the feature off itself.
  std::string testswitch = featurePath("test", "active");
  if (is_true(read(opts, "test.active")) && !is_nullish(getp(getp(config, "feature"), "test")) &&
      optionWalk(opts, testswitch).is_undef()) {
    place(opts, testswitch, Value(true));
  }

  // The chosen set's auth options and exchange sit beneath the caller's, as
  // the primary's do. A set of several schemes places each where the API
  // declares it.
  Chosen chosen = authSet(config, given, opts, cfgopts, sdkname, derivedClean, ctx);
  const Value& set = chosen.set;
  if (set.is_map()) {
    std::vector<Value> held = listOf(getp(set, "scheme"));
    Value lone = 1 == held.size() ? held[0] : Value::undef();
    for (const char* key : SCHEME_AUTH) {
      Value asked = read(given, std::string("auth.") + key);
      if (!lone.is_map() && !is_nullish(asked) && !(asked.is_string() && asked.as_string().empty())) {
        throw std::make_shared<SdkError>("set_placement", cleanString(derivedClean,
            sdkname + ": the auth set '" + text(set, "name") + "' places each of its schemes where the "
            "API declares it, so it takes no " + optionPath(std::string("auth.") + key) + " option"),
            ctx.get());
      }
    }
    Value secretname = optionWalk(opts, featurePath("secrets", "name"));
    if (!lone.is_map() && !is_nullish(getp(getp(config, "feature"), "secrets")) &&
        secretname.is_string() && !secretname.as_string().empty()) {
      throw std::make_shared<SdkError>("secrets_name", cleanString(derivedClean,
          sdkname + ": the auth set '" + text(set, "name") + "' asks the secrets feature for each of "
          "its credentials by its option's id, so it takes no " + featurePath("secrets", "name") +
          " option"), ctx.get());
    }
    if (!lone.is_map()) {
      cfgopts = schemeAuth(cfgopts, vmap());
    } else if (getp(lone, "auth").is_map()) {
      cfgopts = schemeAuth(cfgopts, getp(lone, "auth"));
    }
    std::pair<Value, Value> exchanged = setExchange(config, cfgopts, set);
    config = exchanged.first;
    cfgopts = exchanged.second;
  }

  Value fdefaults = featureDefaults(getp(config, "feature"), opts, cfgopts);
  if (!fdefaults.is_undef()) map_put(opts, "feature", fdefaults);

  // A feature option given as null or no value is absent, as the ts reference
  // validates it. This port's validate refuses such a key of an open map
  // under `$ONE` ("Unexpected keys"), so it is dropped first.
  {
    Value fmap = mapget(opts, "feature");
    if (fmap.is_map()) {
      for (const auto& fentry : *fmap.as_map()) {
        const Value& fopts = fentry.second;
        if (!fopts.is_map()) continue;
        std::vector<std::string> absent;
        for (const auto& oentry : *fopts.as_map()) {
          if (is_nullish(oentry.second)) absent.push_back(oentry.first);
        }
        for (const auto& key : absent) map_remove(fopts, key);
      }
    }
  }

  // A utility here is a typed member, not an entry a map can replace: each
  // given one is kept by name in `custom`, from the caller's own map.
  Value customUtils = Helpers::toMapAny(read(options, "utility"));
  if (customUtils.is_map() && ctx->utility) {
    for (const auto& item : Struct::items(customUtils)) {
      map_put(ctx->utility->custom, as_str(pair_key(item)), pair_val(item));
    }
  }

  // Generated from the model's option records, parsed once and shared.
  const Value& optspec = sharedOptspec();

  // A fetch is kept aside: validate may drop a function value.
  Value sysFetch = read(opts, "system.fetch");

  // CLONE the config side: `config` is a process-wide singleton (sharedConfig)
  // and the overlay writes into what it is given.
  Value beneath = Struct::clone(cfgopts);
  // A header of the caller's replaces the default of its name in any case.
  Value headed = read(opts, "headers");
  if (headed.is_map()) {
    std::vector<std::string> names;
    for (const auto& kv : *headed.as_map()) {
      if (!kv.second.is_undef()) names.push_back(kv.first);
    }
    dropHeaders(read(beneath, "headers"), names);
  }
  Value merged = overlay(beneath, opts);
  for (const OptionEntry* entry : optionEntries()) {
    if (entry->active && !entry->dflt.is_undef() && optionWalk(merged, entry->path).is_undef()) {
      place(merged, entry->path, Struct::clone(entry->dflt));
    }
  }
  addSecrets(derivedClean, merged);

  Value vopts = vmap();
  Value verrs = vlist();
  map_put(vopts, "errs", verrs);
  Value validated = Struct::validate(merged, givenOptspec(optspec, merged), vopts);
  if (!verrs.as_list()->empty()) {
    std::string vmsg;
    for (const auto& e : *verrs.as_list()) {
      if (!vmsg.empty()) vmsg += " | ";
      vmsg += Struct::stringify(e);
    }
    throw std::make_shared<SdkError>("options_invalid",
        cleanString(derivedClean, vmsg), ctx.get());
  }
  opts = validated;

  // No transport default to place: the struct value carries no native
  // function, so a fetch is the caller's or a feature's.
  if (!is_nullish(sysFetch)) place(opts, optionPath("system.fetch"), sysFetch);

  Value activeV = read(opts, "auth.active");
  bool authoff = activeV.is_bool() && !activeV.as_bool();

  bool testmode = is_true(read(opts, "test.active")) ||
    is_true(read(opts, "feature.test.active"));

  if (!testmode) {
    for (const OptionEntry* entry : optionEntries()) {
      // A feature's option is required only where that feature is active.
      if (!entry->required || (!entry->feature.empty() && !featureActive(opts, entry->feature))) continue;
      Value val = optionWalk(opts, entry->path);
      if (is_nullish(val) || (val.is_string() && val.as_string().empty())) {
        throw std::make_shared<SdkError>("option_required", cleanString(derivedClean,
            sdkname + ": the " + entry->path + " option is required"), ctx.get());
      }
    }
  }

  // A server named by the caller gives the base URL, unless the caller gave
  // one, and its variables' defaults, beneath the caller's.
  Value named = read(given, "server.name");
  Value givenbase = read(given, "base");
  Value variables = read(opts, "server.variable");
  if (named.is_string()) {
    Value found = Value::undef();
    std::string names;
    for (const Value& s : listOf(getp(config, "servers"))) {
      Value sn = s.is_map() ? getp(s, "name") : Value::undef();
      if (!sn.is_string()) continue;
      names += (names.empty() ? "" : ", ") + sn.as_string();
      if (!found.is_map() && sn.as_string() == named.as_string()) found = s;
    }
    if (!found.is_map()) {
      throw std::make_shared<SdkError>("server_unknown", cleanString(derivedClean,
          sdkname + ": no server is named '" + named.as_string() + "': the API declares " +
          (names.empty() ? "none" : names)), ctx.get());
    }
    if (!givenbase.is_string() || givenbase.as_string().empty()) {
      place(opts, optionPath("base"), getp(found, "url"));
    }
    Value own = getp(found, "variables");
    variables = overlay(Struct::clone(own.is_map() ? own : vmap()), read(given, "server.variable"));
    place(opts, optionPath("server.variable"), variables);
  }

  Value baseV = read(opts, "base");
  if (baseV.is_string() && std::string::npos != baseV.as_string().find('{')) {
    place(opts, optionPath("base"), Value(resolveServerBase(baseV.as_string(),
        variables.is_map() ? variables : vmap(), testmode, sdkname, derivedClean, ctx)));
  }

  // An active feature is one this SDK generates. The options are pure data,
  // so no extend instance can carry another.
  std::vector<std::string> generated;
  {
    Value genMap = Helpers::toMapAny(getp(config, "feature"));
    if (genMap.is_map()) {
      for (const auto& item : Struct::items(genMap)) generated.push_back(as_str(pair_key(item)));
    }
    std::sort(generated.begin(), generated.end());
    Value fmap = Helpers::toMapAny(getp(opts, "feature"));
    std::string unknown;
    if (fmap.is_map()) {
      for (const auto& item : Struct::items(fmap)) {
        std::string n = as_str(pair_key(item));
        Value fo = Helpers::toMapAny(pair_val(item));
        if (fo.is_map() && is_true(getp(fo, "active"))
            && std::find(generated.begin(), generated.end(), n) == generated.end()
            && (unknown.empty() || n < unknown)) {
          unknown = n;
        }
      }
    }
    if (!unknown.empty()) {
      std::string names;
      for (const auto& n : generated) names += (names.empty() ? "" : ", ") + n;
      throw std::make_shared<SdkError>("feature_unknown", cleanString(derivedClean,
          sdkname + ": no feature is named '" + unknown + "': the SDK generates " +
          (names.empty() ? "none" : names)), ctx.get());
    }
  }

  // Where the project requires its credential, a client is refused without
  // the chosen set's, unless auth is off, the client is in test mode, or the
  // secrets or station feature supplies it later. With none chosen, every set
  // is named.
  std::vector<Value> required;
  for (const Value& s : listOf(getp(config, "sets"))) {
    if (!strings(getp(s, "credential")).empty()) required.push_back(s);
  }
  std::vector<std::string> credential;
  if (set.is_map()) {
    for (const auto& id : strings(getp(set, "credential"))) credential.push_back(optionPath(id));
  } else {
    credential = strings(getp(config, "credential"));
  }
  std::vector<std::string> missing;
  for (const auto& at : credential) {
    Value val = optionWalk(opts, at);
    if (!val.is_string() || val.as_string().empty()) missing.push_back(at);
  }
  if (!missing.empty() && !authoff && !testmode && !secretsActive(opts)) {
    std::string words;
    if ("first" == chosen.by && 1 < required.size()) {
      std::vector<std::string> each;
      for (const Value& s : required) {
        std::vector<std::string> ids;
        for (const auto& id : strings(getp(s, "credential"))) ids.push_back("`" + optionPath(id) + "`");
        each.push_back(joinOf(ids, " and "));
      }
      words = "set " + joinOf(each, ", or ");
    } else {
      words = "set the " + joinOf(missing, " and ") + " option" + (1 < missing.size() ? "s" : "");
    }
    throw std::make_shared<SdkError>("auth_required", cleanString(derivedClean,
        sdkname + ": the API requires a credential: " + words + ", or, for a client that calls "
        "only endpoints needing no credential, set " + optionPath("auth.active") + " to false"),
        ctx.get());
  }

  if (set.is_map() && !authoff) {
    place(opts, optionPath("auth.scheme"), Value(text(set, "name")));
    Value signs = Value::undef();
    for (const Value& s : listOf(getp(set, "scheme"))) {
      if (!signs.is_map() && "hmac" == text(s, "kind")) signs = s;
    }
    if (signs.is_map() && !testmode) {
      std::string name = text(signs, "name");
      bool hmacon = is_true(read(opts, "feature.hmac.active"));
      if (!hmacon && !strings(getp(set, "credential")).empty()) {
        bool inside = generated.end() != std::find(generated.begin(), generated.end(), "hmac");
        throw std::make_shared<SdkError>("hmac_inactive", cleanString(derivedClean,
            sdkname + ": the auth scheme '" + name + "' signs every request, and the hmac "
            "feature that signs " + (inside ? "is not active: set " +
            featurePath("hmac", "active") + ", or" : std::string("is not in this SDK:")) +
            " choose another scheme with " + optionPath("auth.scheme")), ctx.get());
      }
      // Only a signer that signs needs the digest: the vendored crypto has SHA-256 alone.
      std::string digest = hmacon ? uncarriedDigest(signs) : "";
      if (!digest.empty()) {
        throw std::make_shared<SdkError>("hmac_digest",
            cleanString(derivedClean, digestRefusal(sdkname, name, digest)), ctx.get());
      }
    }
  }

  // Names an explicit list order leaves out follow it test-first, then sorted,
  // so the outcome is deterministic and `test` is the base transport of a map.
  // Station's transport wrap sits just outside the base transport, so it
  // follows test, or leads where there is none.
  {
    std::vector<std::string> listed;
    Value featureMap = Helpers::toMapAny(getp(opts, "feature"));
    if (featureMap.is_map()) {
      for (const auto& item : Struct::items(featureMap)) listed.push_back(as_str(pair_key(item)));
    }
    std::vector<std::string> names;
    auto has = [](const std::vector<std::string>& list, const std::string& n) {
      return list.end() != std::find(list.begin(), list.end(), n);
    };
    for (const auto& n : listed) {
      if (!has(featureOrder, n)) names.push_back(n);
    }
    // A feature this SDK generates is placed too where its switch sits outside the map.
    for (const auto& n : generated) {
      if (!has(listed, n) && !has(featureOrder, n) &&
          is_true(read(opts, "feature." + n + ".active"))) {
        names.push_back(n);
      }
    }
    std::sort(names.begin(), names.end());
    if (has(names, "test")) featureOrder.push_back("test");
    if (has(names, "station")) featureOrder.push_back("station");
    for (const auto& n : names) {
      if (n != "test" && n != "station") featureOrder.push_back(n);
    }
  }

  // Beside the options, not in them: options() hands them to callers.
  ctx->cleancfg = derivedClean;

  // Again over the merged result: the config's own defaults can carry one.
  cleanAddSensitive(derivedClean, settings(opts));

  // Last, once the options are final: each is read here, once, by its path.
  OptionDerived derived;
  derived.featureorder = vlist();
  for (const auto& n : featureOrder) derived.featureorder.as_list()->push_back(Value(n));
  derived.testmode = testmode;
  if (set.is_map() && !authoff) derived.set = Struct::clone(set);
  derived.allowmethod = allowSet(read(opts, "allow.method"));
  derived.allowop = allowSet(read(opts, "allow.op"));
  derived.server = vmap({ { "base", Value(givenbase.is_string() && !givenbase.as_string().empty()) },
    { "variable", Struct::clone(ownVariables(given)) } });
  ctx->optable = makeOptionTable(opts, derived);

  return opts;
}

}  // namespace util
}  // namespace sdk

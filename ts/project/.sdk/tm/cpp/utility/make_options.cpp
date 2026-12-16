#include "make_options.hpp"

#include <algorithm>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <utility>
#include <vector>

#include "clean.hpp"
#include "option.hpp"
#include "../core/schema.hpp"
#include "../core/sdk.hpp"

namespace sdk {
namespace util {

namespace {

const char* const CLEAN[] = {"active", "keys", "values", "mask", "hint", "min"};

// The auth options a scheme sets, by the key after `auth.` in each option's id.
const char* const SCHEME_AUTH[] = {"prefix", "basic", "in", "name"};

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

// Sets a value at a path, making the maps on the way; undef removes it.
void place(const Value& map, const std::string& path, const Value& value) {
  std::vector<std::string> keys = keysOf(path);
  Value node = map;
  for (size_t i = 0; i + 1 < keys.size(); i++) {
    Value next = mapget(node, keys[i]);
    if (!next.is_map()) {
      if (value.is_undef()) return;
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

// A value as a caller passes it at a path: {"a", vmap({{"b", value}})}.
std::string passed(const std::string& path, const std::string& value) {
  std::vector<std::string> keys = keysOf(path);
  std::string inner = value;
  for (size_t i = keys.size() - 1; 0 < i; i--) {
    inner = "vmap({{\"" + keys[i] + "\", " + inner + "}})";
  }
  return "{\"" + keys[0] + "\", " + inner + "}";
}

// The clean settings in one map, each read at its option's path.
Value layer(const Value& from) {
  Value out = vmap();
  for (const char* key : CLEAN) {
    Value val = read(from, std::string("clean.") + key);
    if (!val.is_undef()) map_put(out, key, val);
  }
  return out;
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
  place(out, optionPath("auth"), vmap());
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
// make every setting of that feature a secret. Entity blocks, rbac's rules
// and the clean settings, wherever the model places them, are skipped.
Value settings(const Value& opts) {
  Value out = vmap();
  if (!opts.is_map()) return out;
  for (const auto& kv : *opts.as_map()) {
    if ("entity" == kv.first) continue;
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
    } else if ("test" == kv.first) {
      map_put(out, kv.first, plain(kv.second, ""));
    } else {
      map_put(out, kv.first, kv.second);
    }
  }
  out = without(out, "clean");
  for (const char* key : CLEAN) out = without(out, optionPath(std::string("clean.") + key));
  return out;
}

// The model's options for a feature sit beneath the caller's, key by key: a
// key the caller sets replaces the default whole, so a list is never merged.
// Undef when there is nothing to merge.
Value featureDefaults(const Value& cfgfeature, const Value& feature) {
  if (!cfgfeature.is_map() || !(feature.is_map() || is_nullish(feature))) return Value::undef();
  Value out = vmap();
  if (feature.is_map()) {
    for (const auto& g : *feature.as_map()) map_put(out, g.first, g.second);
  }
  for (const auto& c : *cfgfeature.as_map()) {
    Value dflt = getp(c.second, "options");
    Value fopts = mapget(out, c.first);
    if (!dflt.is_map() || (is_nullish(fopts) && !is_true(getp(dflt, "active"))) ||
        (!is_nullish(fopts) && !fopts.is_map())) {
      continue;
    }
    Value merged = Struct::clone(dflt);
    if (fopts.is_map()) {
      for (const auto& f : *fopts.as_map()) map_put(merged, f.first, f.second);
    }
    map_put(out, c.first, merged);
  }
  return out;
}

// A templated base URL takes each {name} from the server variables. An empty value
// cannot make a working URL, so it fails construction, except in test mode,
// where it becomes test-<name>.
std::string resolveServerBase(const std::string& base, const Value& server,
                              bool testmode, const std::string& sdkname, CtxPtr ctx) {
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
      throw std::make_shared<SdkError>("server_var_required",
          sdkname + ": the server variable '" + name + "' is required: the API base URL is '" +
          base + "' - pass " + passed(optionPath("server.name"),
          "vmap({{\"" + name + "\", Value(\"...\")}})") + " in the SDK options", ctx.get());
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

std::string where(const Value& scheme) {
  std::string in = text(getp(scheme, "auth"), "in");
  return in.empty() ? "header" : in;
}

// The caller's scheme, else the named server's, else the default server's
// where the caller gave no base, else the primary.
Value authScheme(const Value& config, const Value& given, const std::string& sdkname,
                 const Value& cleancfg, CtxPtr ctx) {
  std::vector<Value> schemes = listOf(getp(config, "schemes"));
  if (read(given, "auth").is_null() || schemes.empty()) return Value::undef();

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
  if (name.empty() && server.is_map()) name = text(server, "scheme");
  if (name.empty()) return schemes[0];

  // A declared name, else a kind exactly one scheme has.
  Value found = Value::undef();
  std::vector<Value> kinded;
  for (const Value& s : schemes) {
    if (!found.is_map() && text(s, "name") == name) found = s;
    if (text(s, "kind") == name) kinded.push_back(s);
  }
  if (!found.is_map() && 1 == kinded.size()) found = kinded[0];
  if (!found.is_map()) {
    std::string names;
    for (const Value& s : 1 < kinded.size() ? kinded : schemes) {
      if (!text(s, "name").empty()) names += (names.empty() ? "" : ", ") + text(s, "name");
    }
    if (1 < kinded.size()) {
      throw std::make_shared<SdkError>("scheme_ambiguous", cleanString(cleancfg,
          sdkname + ": the API declares " + std::to_string(kinded.size()) + " '" + name +
          "' schemes: name one of " + names), ctx.get());
    }
    throw std::make_shared<SdkError>("scheme_unknown", cleanString(cleancfg,
        sdkname + ": no auth scheme is named '" + name + "': the API declares " +
        (names.empty() ? "none" : names)), ctx.get());
  }

  // prepareAuth places a credential where the primary scheme does, and nowhere else.
  std::string own = where(found);
  std::string primary = as_str(read(getp(config, "options"), "auth.in"));
  if (primary.empty()) primary = "header";
  if ("hmac" != text(found, "kind") && own != primary) {
    throw std::make_shared<SdkError>("scheme_placement", cleanString(cleancfg,
        sdkname + ": the auth scheme '" + name + "' sends its credential in the " + own +
        ", and this client places one in the " + primary), ctx.get());
  }
  return found;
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

Value makeOptions(CtxPtr ctx) {
  Value options = ctx->options;
  if (!options.is_map()) options = vmap();

  Value opts = Struct::clone(options);

  // read keeps a stored null: only an explicit null suppresses auth.
  bool authSuppressed = read(options, "auth").is_null();

  Value config = ctx->config;
  if (!config.is_map()) config = vmap();
  Value cfgopts = Helpers::toMapAny(getp(config, "options"));
  if (!cfgopts.is_map()) cfgopts = vmap();
  Value nameV = Struct::getpath(config, {"main", "name"});
  std::string sdkname = nameV.is_string() && !nameV.as_string().empty()
    ? nameV.as_string() : "SDK";
  const Value& given = options;

  // The registry exists BEFORE validation, so rejecting a mistyped credential
  // is clean too. An absent setting is left out, or merge would erase the defaults.
  Value derivedClean = makeCleanConfig(Struct::merge(vlist({vmap(), layer(sharedOptspec()),
      Struct::clone(layer(cfgopts)), layer(opts)})));
  cleanAddSensitive(derivedClean, settings(opts));
  for (const Value& src : {cfgopts, opts}) {
    for (const auto& raw : splitvalues(read(src, "clean.values"))) {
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

  // Refused before validation: a moved or retired option, naming where it is set now.
  OptionRefusal refused = refusedOption(opts);
  if (nullptr != refused.entry) {
    const OptionEntry* entry = refused.entry;
    if (refused.moved) {
      throw std::make_shared<SdkError>("option_moved", cleanString(derivedClean,
          sdkname + ": the " + refused.at + " option has moved: set " + entry->path +
          " instead"), ctx.get());
    }
    std::string reason = as_str(entry->retired);
    throw std::make_shared<SdkError>("option_retired", cleanString(derivedClean,
        sdkname + ": the " + refused.at + " option is retired" +
        (reason.empty() ? "" : ": " + reason)), ctx.get());
  }

  Value fdefaults = featureDefaults(getp(config, "feature"), mapget(opts, "feature"));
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

  // The chosen scheme's auth options sit beneath the caller's, as the primary's do.
  Value scheme = authScheme(config, given, sdkname, derivedClean, ctx);
  if (scheme.is_map() && getp(scheme, "auth").is_map()) {
    cfgopts = schemeAuth(cfgopts, getp(scheme, "auth"));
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

  // validate reads a stored null as no value and would fill the default, so
  // a suppressed auth is withheld until it is restored below. A fetch is
  // kept aside too: validate may drop a function value.
  if (authSuppressed) place(opts, optionPath("auth"), Value::undef());
  Value sysFetch = read(opts, "system.fetch");

  // CLONE the config side: `config` is a process-wide singleton (sharedConfig)
  // and merge uses its nested maps as merge TARGETS.
  Value merged = Struct::merge(vlist({vmap(), Struct::clone(cfgopts), opts}));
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
        cleanString(derivedClean, "ProjectNameSDK: invalid options: " + vmsg), ctx.get());
  }
  opts = validated;

  // No transport default to place: the struct value carries no native
  // function, so a fetch is the caller's or a feature's.
  if (!is_nullish(sysFetch)) place(opts, optionPath("system.fetch"), sysFetch);

  // Restore the suppression the optspec default would otherwise erase.
  if (authSuppressed) place(opts, optionPath("auth"), Value(nullptr));

  bool testmode = is_true(read(opts, "test.active")) ||
    is_true(read(opts, "feature.test.active"));

  if (!testmode) {
    for (const OptionEntry* entry : optionEntries()) {
      if (!entry->required) continue;
      Value val = optionWalk(opts, entry->path);
      if (is_nullish(val) || (val.is_string() && val.as_string().empty())) {
        throw std::make_shared<SdkError>("option_required", cleanString(derivedClean,
            sdkname + ": the " + entry->path + " option is required"), ctx.get());
      }
    }
  }

  // A server named by the caller gives the base URL, unless the caller gave
  // one, and its own variables' defaults.
  Value named = read(given, "server.name");
  Value givenbase = read(given, "base");
  Value server = read(opts, "server.name");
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
    server = getp(found, "variables");
  }

  Value baseV = read(opts, "base");
  if (baseV.is_string() && std::string::npos != baseV.as_string().find('{')) {
    place(opts, optionPath("base"),
          Value(resolveServerBase(baseV.as_string(), server, testmode, sdkname, ctx)));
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

  // Refused without the credential the scheme needs, unless auth is off,
  // the client is in test mode, or the secrets feature supplies it later.
  std::string missing;
  int count = 0;
  Value credential = scheme.is_map() && getp(scheme, "credential").is_list()
    ? getp(scheme, "credential") : getp(config, "credential");
  for (const Value& n : listOf(credential)) {
    if (!n.is_string()) continue;
    Value val = optionWalk(opts, n.as_string());
    if (!val.is_string() || val.as_string().empty()) {
      missing += (missing.empty() ? "" : " and ") + n.as_string();
      count++;
    }
  }
  if (0 < count && !authSuppressed && !testmode && !secretsActive(opts)) {
    throw std::make_shared<SdkError>("auth_required", cleanString(derivedClean,
        sdkname + ": the API requires a credential: set the " + missing + " option" +
        (1 < count ? "s" : "") + ", or, for a client that calls only endpoints needing no "
        "credential, pass " + passed(optionPath("auth"), "Value(nullptr)")), ctx.get());
  }

  if (scheme.is_map() && !authSuppressed) {
    std::string name = text(scheme, "name");
    place(opts, optionPath("auth.scheme"), Value(name));
    if ("hmac" == text(scheme, "kind") && !testmode) {
      if (!is_true(read(opts, "feature.hmac.active"))) {
        bool inside = generated.end() != std::find(generated.begin(), generated.end(), "hmac");
        throw std::make_shared<SdkError>("hmac_inactive", cleanString(derivedClean,
            sdkname + ": the auth scheme '" + name + "' signs every request, and the hmac "
            "feature that signs " + (inside ? "is not active: set " +
            featurePath("hmac", "active") + ", or" : std::string("is not in this SDK:")) +
            " choose another scheme with " + optionPath("auth.scheme")), ctx.get());
      }
      std::string digest = uncarriedDigest(scheme);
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

  // Beside the options, not in them: optionsMap hands them to callers.
  ctx->cleancfg = derivedClean;

  // Again over the merged result: the config's own defaults can carry one.
  cleanAddSensitive(derivedClean, settings(opts));

  // Last, once the options are final: each is read here, once, by its path.
  OptionDerived derived;
  derived.featureorder = vlist();
  for (const auto& n : featureOrder) derived.featureorder.as_list()->push_back(Value(n));
  derived.testmode = testmode;
  if (scheme.is_map() && !authSuppressed) derived.scheme = Struct::clone(scheme);
  derived.allowmethod = allowSet(read(opts, "allow.method"));
  derived.allowop = allowSet(read(opts, "allow.op"));
  ctx->optable = makeOptionTable(opts, derived);

  return opts;
}

}  // namespace util
}  // namespace sdk

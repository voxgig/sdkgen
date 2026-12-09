#include "make_options.hpp"

#include <algorithm>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <utility>
#include <vector>

#include "clean.hpp"
#include "../core/schema.hpp"
#include "../core/sdk.hpp"

namespace sdk {
namespace util {

namespace {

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
// make every setting of that feature a secret. Entity blocks hold entity
// settings and seeded records, never a credential, so none is scanned, and
// nor are rbac's rules, keyed by entity and operation names. The raw scan
// still sees the feature list form, whose entries each carry `name`.
Value settings(const Value& opts) {
  Value out = vmap();
  if (!opts.is_map()) return out;
  for (const auto& kv : *opts.as_map()) {
    if ("entity" == kv.first || "clean" == kv.first || "__derived__" == kv.first) continue;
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
          base + "' - pass {\"server\", vmap({{\"" + name + "\", Value(\"...\")}})} in the SDK options",
          ctx.get());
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

std::string place(const Value& auth) {
  std::string in = text(auth, "in");
  return in.empty() ? "header" : in;
}

// The caller's scheme, else the named server's, else the default server's
// where the caller gave no base, else the primary.
Value authScheme(const Value& config, const Value& given, bool suppressed,
                 const std::string& sdkname, const Value& cleancfg, CtxPtr ctx) {
  std::vector<Value> schemes = listOf(getp(config, "schemes"));
  if (suppressed || schemes.empty()) return Value::undef();

  std::vector<Value> servers = listOf(getp(config, "servers"));
  Value server = Value::undef();
  Value named = mapget(given, "server");
  if (named.is_string()) {
    for (const Value& s : servers) {
      if (!server.is_map() && text(s, "name") == named.as_string()) server = s;
    }
  } else if (text(given, "base").empty() && !servers.empty()) {
    server = servers[0];
  }
  std::string name = text(mapget(given, "auth"), "scheme");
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
  std::string own = place(getp(found, "auth"));
  std::string primary = place(Struct::getpath(config, {"options", "auth"}));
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
    ", which this SDK's language does not carry yet: choose another scheme with auth.scheme";
}

bool secretsActive(const Value& options) {
  return is_true(Struct::getpath(options, {"feature", "secrets", "active"}));
}

Value makeOptions(CtxPtr ctx) {
  Value options = ctx->options;
  if (!options.is_map()) options = vmap();

  // Merge custom utility overrides onto the utility object BEFORE clone —
  // struct clone preserves function Values, but we read from the original
  // to match the donors and keep the (function) values intact.
  Value customUtils = Helpers::toMapAny(getp(options, "utility"));
  if (customUtils.is_map() && ctx->utility) {
    for (const auto& item : Struct::items(customUtils)) {
      map_put(ctx->utility->custom, as_str(pair_key(item)), pair_val(item));
    }
  }

  // `auth: null` is the documented way to disable auth outright, and
  // prepareAuth honours it before it ever reads the apikey. It cannot survive
  // validate: this port follows the Group A rule, so a stored null reads as
  // "no value" and the optspec's `auth` default fires instead - transmitting
  // the credential the caller withheld. Withhold the key for validate, then
  // put the null back. Same fix as ts/js/go makeOptions.
  //
  // mapget rather than getp: getp applies Group A and collapses a stored null
  // to undef, so it cannot tell an ABSENT auth from a suppressed one. And the
  // test is is_null, NOT is_nullish - a present-but-UNDEF auth is a missing
  // value, which the ts/js reference lets the optspec default fill in. Only an
  // explicit null is a suppression.
  bool authSuppressed = mapget(options, "auth").is_null();

  Value opts = Struct::clone(options);

  if (authSuppressed) {
    map_remove(opts, "auth");
  }

  Value config = ctx->config;
  if (!config.is_map()) config = vmap();
  Value cfgopts = Helpers::toMapAny(getp(config, "options"));
  if (!cfgopts.is_map()) cfgopts = vmap();

  // The secret registry exists BEFORE validation, fed from the raw input, so
  // the constructor's own rejection of a mistyped credential is clean too.
  Value cleanraw = vlist({vmap()});
  for (const Value& src : {getp(sharedOptspec(), "clean"), getp(cfgopts, "clean"), getp(opts, "clean")}) {
    if (src.is_map()) cleanraw.as_list()->push_back(Struct::clone(src));
  }
  Value derivedClean = makeCleanConfig(Struct::merge(cleanraw));
  cleanAddSensitive(derivedClean, settings(opts));
  for (const Value& src : {cfgopts, opts}) {
    for (const auto& raw : splitvalues(Struct::getpath(src, {"clean", "values"}))) {
      cleanAdd(derivedClean, Value(raw));
    }
  }

  // Feature add-order. options.feature may be an ordered list of
  // { name, active, ...opts } entries (the list position IS the order in which
  // features are added), or a { name: {opts} } map. Normalize a list to a map
  // (so merge/validate are unchanged) and remember the explicit order; a map
  // defaults to test-first so the `test` mock transport is installed as the
  // base of the transport wrapper chain.
  std::vector<std::string> featureOrder;
  {
    Value rawFeature = getp(opts, "feature");
    if (rawFeature.is_list()) {
      Value fmap = vmap();
      for (const auto& entry : *rawFeature.as_list()) {
        if (entry.is_map()) {
          Value nameV = getp(entry, "name");
          if (nameV.is_string()) {
            std::string nm = nameV.as_string();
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

  // THE OPTION SPEC IS GENERATED, NOT WRITTEN HERE.
  //
  // Built from the model: `main.kit.optspec` for the standard options, plus
  // one entry per feature this target carries, from that feature's own
  // `config.options` / `config.optspec`. This file used to carry its own
  // OPTSPEC_JSON() - one of twenty hand-maintained copies of a schema nothing
  // cross-checked, and it had already drifted (no `extend`, no `server`, no
  // `auth.basic`). Add an option to the model instead and every ported target
  // validates it.
  //
  // Parsed once and shared: makeOptions validates AGAINST the spec and writes
  // into the options, never into the spec.
  const Value& optspec = sharedOptspec();

  Value nameV = Struct::getpath(config, {"main", "name"});
  std::string sdkname = nameV.is_string() && !nameV.as_string().empty()
    ? nameV.as_string() : "SDK";

  // The chosen scheme's auth options sit beneath the caller's, as the primary's do.
  Value scheme = authScheme(config, options, authSuppressed, sdkname, derivedClean, ctx);
  if (scheme.is_map() && getp(scheme, "auth").is_map()) {
    cfgopts = Struct::clone(cfgopts);
    map_put(cfgopts, "auth", Struct::clone(getp(scheme, "auth")));
  }

  // Preserve system.fetch before merge/validate (a function Value may be
  // dropped by validate).
  Value sysFetch = Struct::getpath(opts, {"system", "fetch"});

  // CLONE the config side: `config` is a process-wide singleton (sharedConfig)
  // and merge uses its nested maps as merge TARGETS, so without this one
  // client's options (headers, server, ...) are written into the shared config
  // and inherited by every client constructed afterwards.
  Value mergeList = vlist({vmap(), Struct::clone(cfgopts), opts});
  Value merged = Struct::merge(mergeList);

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

  // Restore the suppression the optspec default would otherwise erase.
  if (authSuppressed) {
    map_put(opts, "auth", Value(nullptr));
  }

  if (!is_nullish(sysFetch)) {
    Value sys = Helpers::toMapAny(getp(opts, "system"));
    if (sys.is_map()) {
      map_put(sys, "fetch", sysFetch);
    } else {
      Value sm = vmap();
      map_put(sm, "fetch", sysFetch);
      map_put(opts, "system", sm);
    }
  }

  bool testmode = is_true(Struct::getpath(opts, {"test", "active"}))
    || is_true(Struct::getpath(opts, {"feature", "test", "active"}));
  // A server named by the caller gives the base URL, unless the caller gave
  // one, and its own variables' defaults.
  Value server = Helpers::toMapAny(getp(opts, "server"));
  Value given = mapget(options, "server");
  if (given.is_string()) {
    Value named = Value::undef();
    std::string names;
    Value servers = getp(config, "servers");
    if (servers.is_list()) {
      for (const Value& s : *servers.as_list()) {
        Value sn = s.is_map() ? getp(s, "name") : Value::undef();
        if (!sn.is_string()) continue;
        names += (names.empty() ? "" : ", ") + sn.as_string();
        if (!named.is_map() && sn.as_string() == given.as_string()) named = s;
      }
    }
    if (!named.is_map()) {
      throw std::make_shared<SdkError>("server_unknown", cleanString(derivedClean,
          sdkname + ": no server is named '" + given.as_string() + "': the API declares " +
          (names.empty() ? "none" : names)), ctx.get());
    }
    Value givenBase = mapget(options, "base");
    if (!givenBase.is_string() || givenBase.as_string().empty()) {
      map_put(opts, "base", getp(named, "url"));
    }
    server = Helpers::toMapAny(getp(named, "variables"));
  }

  Value baseV = getp(opts, "base");
  if (baseV.is_string() && std::string::npos != baseV.as_string().find('{')) {
    map_put(opts, "base", Value(resolveServerBase(baseV.as_string(), server, testmode, sdkname, ctx)));
  }

  // An active feature is one this SDK generates. The options are pure data,
  // so no extend instance can carry another.
  {
    Value fmap = Helpers::toMapAny(getp(opts, "feature"));
    Value genMap = Helpers::toMapAny(getp(config, "feature"));
    std::vector<std::string> generated;
    if (genMap.is_map()) {
      for (const auto& item : Struct::items(genMap)) generated.push_back(as_str(pair_key(item)));
    }
    std::sort(generated.begin(), generated.end());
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
  if (credential.is_list()) {
    for (const Value& n : *credential.as_list()) {
      if (!n.is_string()) continue;
      Value val = getp(opts, n);
      if (!val.is_string() || val.as_string().empty()) {
        missing += (missing.empty() ? "" : " and ") + n.as_string();
        count++;
      }
    }
  }
  if (0 < count && !authSuppressed && !testmode && !secretsActive(opts)) {
    throw std::make_shared<SdkError>("auth_required", cleanString(derivedClean,
        sdkname + ": the API requires a credential: set the " + missing + " option" +
        (1 < count ? "s" : "") + ", or, for a client that calls only endpoints needing no "
        "credential, pass {\"auth\", Value(nullptr)}"), ctx.get());
  }

  if (scheme.is_map()) {
    std::string name = text(scheme, "name");
    if (getp(opts, "auth").is_map()) map_put(getp(opts, "auth"), "scheme", Value(name));
    if ("hmac" == text(scheme, "kind") && !testmode) {
      if (!is_true(Struct::getpath(opts, {"feature", "hmac", "active"}))) {
        bool inside = Struct::getpath(config, {"feature", "hmac"}).is_map();
        throw std::make_shared<SdkError>("hmac_inactive", cleanString(derivedClean,
            sdkname + ": the auth scheme '" + name + "' signs every request, and the hmac "
            "feature that signs " + (inside ? "is not active: set feature.hmac.active, or"
            : "is not in this SDK:") + " choose another scheme with auth.scheme"), ctx.get());
      }
      std::string digest = uncarriedDigest(scheme);
      if (!digest.empty()) {
        throw std::make_shared<SdkError>("hmac_digest",
            cleanString(derivedClean, digestRefusal(sdkname, name, digest)), ctx.get());
      }
    }
  }

  // Resolve the feature add-order: an explicit list order (above) wins, and
  // the names it leaves out follow it test-first, then sorted, so the outcome
  // is deterministic and `test` is the base transport of a map.
  {
    Value featureMap = Helpers::toMapAny(getp(opts, "feature"));
    if (featureMap.is_map()) {
      std::vector<std::string> names;
      for (const auto& item : Struct::items(featureMap)) {
        std::string n = as_str(pair_key(item));
        if (std::find(featureOrder.begin(), featureOrder.end(), n) == featureOrder.end()) {
          names.push_back(n);
        }
      }
      std::sort(names.begin(), names.end());
      bool hasTest = std::find(names.begin(), names.end(), "test") != names.end();
      if (hasTest) featureOrder.push_back("test");
      // Station special case, mirroring test's: its transport wrap must
      // sit immediately outside the base transport (inside every other
      // transport wrap), so map-form activation hoists it to just after
      // test - or first, when no test entry exists. Without this the
      // sorted default would init station last and wrap OUTSIDE the
      // recording features, turning its wire-truth events into fiction.
      bool hasStation = std::find(names.begin(), names.end(), "station") != names.end();
      if (hasStation) featureOrder.push_back("station");
      for (const auto& n : names) {
        if (n != "test" && n != "station") featureOrder.push_back(n);
      }
    }
  }
  Value orderList = vlist();
  for (const auto& n : featureOrder) orderList.as_list()->push_back(Value(n));

  Value derived = vmap();
  map_put(derived, "featureorder", orderList);
  map_put(derived, "testmode", Value(testmode));
  if (scheme.is_map()) map_put(derived, "scheme", Struct::clone(scheme));
  map_put(opts, "__derived__", derived);

  // Beside the options, not in them: optionsMap hands them to callers.
  ctx->cleancfg = derivedClean;

  // Again over the merged result: the config's own defaults can carry one.
  cleanAddSensitive(derivedClean, settings(opts));

  return opts;
}

}  // namespace util
}  // namespace sdk

// ProjectName SDK — secrets feature: secret access via a vendored
// @voxgig/sekreto provider chain, and the access-token exchange some APIs
// require on top of it. The cpp port of tm/ts/src/feature/secrets/
// SecretsFeature.ts, following the GO port's structure
// (tm/go/feature/secrets_feature.go) - same contract, C++ idiom.
//
// The credential option keeps exactly its old meaning: an explicit
// credential given in code. This feature makes it ONE SOURCE among several
// rather than the only one: when active, the credential is resolved through a
// sekreto chain in which the explicit option (when set) is the FIRST
// provider - a store named `options` - so an explicit value always wins, by
// sekreto's own first-hit rule rather than by special-case logic.
//
// MISS vs ERROR (sekreto's invariant): a provider MISS falls through - the
// op proceeds, unauthenticated if nothing else supplies a credential. A
// provider ERROR (unreachable vault, bad creds) must FAIL the op: a broken
// vault never degrades into an unauthenticated request.
//
// WHERE RESOLUTION HAPPENS, and why it is not the PreSpec hook. cpp's hooks
// are `void` virtuals (core/types.hpp Feature): a hook cannot fail an
// operation the way ts's awaited rejection can - and SdkClient::direct /
// SdkClient::graphql run no feature hooks at all (rawRequest calls
// `u->fetcher` directly). So, exactly as in go, rust and c, resolution
// happens at the TRANSPORT SEAM: `Utility::fetcher`, the one place every
// wire path crosses (entity ops through makeRequest, the raw paths through
// rawRequest, both reading the client's one Utility - features see the
// client's own Utility in init, and entities take a snapshot copy of the
// already-wrapped function). The wrapper refuses to send while the last
// resolution stands failed, which is fail-closed for the entity pipeline
// and the raw paths alike, with one implementation.
//
// WHERE THE CREDENTIAL LIVES, and why it is not the options map. As in
// every port, this feature never writes the credential option. prepareAuth places
// the credential from the client's options on every request, and this
// feature re-places it at the seam from a value it holds itself - same
// construction, same suppression rules - so `options()` stays exactly
// what the caller passed, and the raw paths and the entity path cannot
// disagree about it. go's structural rule, and in cpp it is load-bearing:
// the timeout feature runs the inner transport on a DETACHED thread
// (feature/timeout.hpp), so this wrapper genuinely is entered concurrently.
//
// THREAD SAFETY, stated because the parity table cannot check it. The
// vendored sekreto port disclaims it (Provider.hpp: the slot table is
// shared, and "this port ... does not claim to support" two threads building
// chains at once), and its read cache is a mutated std::vector. So EVERY
// touch of the chain, the credential and the exchange state happens under
// ONE mutex (`mu_`): a resolution or a token purchase runs to completion
// before another thread reads the credential, which is go's "share the one
// in-flight resolution/purchase" with the mutex doing the sharing - a thread
// that arrives during a purchase blocks, then finds a fresh token and does
// not buy again (the `current != used` check below). The inner transport is
// ALWAYS called outside the lock, so a slow request never serialises the
// others. The mutex is recursive because a token purchase may run a
// caller-supplied options.system.fetch, and a callback that re-enters this
// client (a nested direct(), say) must not deadlock on its own thread.
//
// EXCHANGE: some APIs will not take a long-lived credential at all. What
// the chain resolves is then a REFRESH token, which buys a short-lived
// ACCESS token from a token endpoint (`exchange.path`, relative to
// options.base); the access token is what every request carries, and when
// a response status in `exchange.statuses` (401) says it is spent the
// wrapper buys another and retries the same request once. Test mode buys
// nothing and answers with a deterministic fake token.
//
// THE cpp-SPECIFIC SEAMS:
//
//   * A live provider object cannot travel in the options: sdk::Value is a
//     closed union (undef|null|bool|number|string|list|map|Injector|Modify),
//     so go's `providers: [&customProvider{}]` has no cpp spelling. The
//     answer is the `custom` pseudo-kind, as in c: a providers entry that is
//     an Injector, or a map `{ kind: "custom", lookup: <Injector>, name?:
//     "..." }`, bridged by a sekreto Provider whose lookup calls the
//     Injector the way the SDK calls options.system.fetch - args is a LIST
//     holding the secret NAME - and reads a STRING (a hit), undef/null (a
//     MISS - the chain continues) or a map `{ "__err__": "..." }` (an ERROR
//     - the operation fails). Conflating the last two is the failure this
//     library exists to prevent. The Injector itself never enters sekreto:
//     the spec carries a slot ticket in `values` and a per-feature `custom`
//     Definition (sekreto::providerplugin) builds the bridge from it, which
//     is how upstream's own provider slots work.
//
//   * The cpp core ships no HTTP client (utility/fetcher.cpp). The
//     exchange therefore uses options.system.fetch when supplied - the seam
//     every live cpp request already lives under - and otherwise
//     `secrets_rawfetch`, which lives in the GENERATED feature/secrets/
//     kinds.cpp: the vendored sekreto HTTPS client when a plugin group is
//     active, a transport error that says so when none is (see Config_cpp).
//
//   * The feature is inline and the vendored port is not. This header
//     declares what the port defines; the generated feature/secrets/kinds.mk
//     (read by tm/cpp/Makefile, which names no feature) has the port
//     compiled into libsdk.a, and core/config.hpp includes this
//     header only when the model activates the feature - so a tree without
//     the feature never sees a sekreto declaration.
//
//   * cpp has no `extend` option (core/types.hpp), so the shipped suite
//     adopts the feature two ways: the generated makeFeature("secrets") on a
//     LIVE client, and direct construction through test/harness.hpp fhMake.

#ifndef SDK_FEATURE_SECRETS_HPP
#define SDK_FEATURE_SECRETS_HPP

#include <algorithm>
#include <cctype>
#include <chrono>
#include <cstdlib>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "../core/types.hpp"
#include "../utility/make_url.hpp"
#include "../utility/option.hpp"
#include "../utility/prepare_headers.hpp"
#include "base.hpp"
#include "options.hpp"

// The vendored @voxgig/sekreto port (multi-TU; compiled by the Makefile into
// libsdk.a through the generated kinds.mk). Its headers reach voxgig/plugin by explicit ../plugin/
// paths, so no include path is involved and no SDK header is shadowed.
#include "secrets/sekreto/Providers.hpp"
#include "secrets/sekreto/Sekreto.hpp"

namespace sdk {

// ---- the generated wiring (feature/secrets/kinds.cpp, Config_cpp) ---------
//
// Ordinary extern declarations, defined by the generated translation unit:
// the plugin definitions the model selected (type-erased, so core/config.hpp
// can declare the same function without naming a plugin type), and the
// token-exchange transport of last resort.

std::vector<std::shared_ptr<void>> secrets_plugins();

struct SecretsRawResponse {
  bool ok = false;
  int status = 0;
  std::string body;
  std::string err;
};

SecretsRawResponse secrets_rawfetch(
    const std::string& method, const std::string& url,
    const std::vector<std::pair<std::string, std::string>>& headers,
    const std::string& body);


// ---- the custom-provider bridge --------------------------------------------

class SecretsCustomProvider : public sekreto::Provider {
public:
  explicit SecretsCustomProvider(Value fn) : fn_(std::move(fn)) {}

  std::optional<std::string> lookup(const std::string& name) override {
    vs::Injection inj(Value::undef(), Value::undef());
    Value got = fn_.as_injector()(inj, vlist({Value(name)}), std::string(""), Value::undef());
    if (got.is_string()) return got.as_string();
    if (got.is_map()) {
      Value emsg = getp(got, "__err__");
      if (emsg.is_string()) throw sekreto::SekretoError(emsg.as_string());
    }
    // undef, null, or anything that is not a value: a MISS.
    return std::nullopt;
  }

  std::string describe() const override { return "custom"; }

private:
  Value fn_;
};


// ---- the values given in code -----------------------------------------------

class SecretsGivenProvider : public sekreto::Provider {
public:
  explicit SecretsGivenProvider(std::map<std::string, std::string> values) : values_(std::move(values)) {}

  std::optional<std::string> lookup(const std::string& name) override {
    auto it = values_.find(name);
    if (values_.end() == it) return std::nullopt;
    return it->second;
  }

  std::string describe() const override { return "options"; }

private:
  std::map<std::string, std::string> values_;
};


class SecretsFeature : public BaseFeature {
public:
  using Fetcher = std::function<Value(CtxPtr, const std::string&, const Value&)>;

  struct Exchange {
    // The client-credentials grant; else the refresh-token grant.
    bool client = false;
    std::string path = "auth/token";
    std::string url;
    std::string method = "POST";
    std::string request = "refresh_token";
    std::string response = "access_token";
    std::string scope;
    std::vector<int> statuses;
    int retries = 1;
    bool sameorigin = false;
  };

  static constexpr const char* GRANT_CLIENT = "client_credentials";

  // An env store holds these as CLIENT_ID and CLIENT_SECRET.
  static constexpr const char* CLIENT_ID = "client.id";
  static constexpr const char* CLIENT_SECRET = "client.secret";

  struct Track {
    long long resolves = 0; // chain resolutions that completed (hit or miss)
    long long buys = 0;     // token purchases (test mode included)
    long long refused = 0;  // requests the fail-closed gate refused to send
  };

  SdkClient* client = nullptr;
  Value options = Value::undef();

  SecretsFeature() : BaseFeature("secrets", "0.1.0", true) {}

  // Init is sync by feature contract: build the chain, never look anything
  // up here.
  void init(CtxPtr ctx, const Value& options_) override {
    options = options_;
    active = fopt::foptBool(options, "active", false);
    if (!active) return;

    client = ctx->client;
    // A context built without a client keeps its own options: read them there.
    initctx_ = nullptr == client ? ctx : CtxPtr();

    // What prepareAuth places: the config declares auth only where it places
    // a credential, and the client's set gives each scheme's kind and
    // placement, with auth on or off. A bought token goes to the scheme that
    // buys one, else to the set's first that sends a credential.
    Value listed = getp(util::declaredSet(ctx), "scheme");
    schemes_ = listed.is_list() ? *listed.as_list() : std::vector<Value>{};
    for (size_t i = 0; i < schemes_.size() && 0 > target_; i++) {
      if (getName() == as_str(getp(schemes_[i], "feature"))) target_ = static_cast<int>(i);
    }
    for (size_t i = 0; i < schemes_.size() && 0 > target_; i++) {
      if ("hmac" != as_str(getp(schemes_[i], "kind"))) target_ = static_cast<int>(i);
    }
    Value tscheme = 0 > target_ ? Value::undef() : schemes_[target_];
    lone_ = 1 == schemes_.size();
    declared_ = !is_nullish(util::configOption(ctx, util::OPTION("auth")));
    tokenid_ = util::slotId(tscheme);

    // WRAP FIRST. The fail-closed gate needs the seam whatever happens
    // below - a chain that fails to build must still refuse to send - so
    // the wrapper is installed before anything here can fail, and the
    // exchange (when on) additionally needs to SEE responses: a spent token
    // is only ever discovered from one, and this is the one place a
    // response can be seen and the request tried again.
    Fetcher inner = ctx->utility->fetcher;
    SecretsFeature* self = this;
    ctx->utility->fetcher = [self, inner](CtxPtr ctx2, const std::string& url,
                                          const Value& fetchdef) -> Value {
      return self->transport(ctx2, url, fetchdef, inner);
    };

    // The provider chain is asked for each credential by its option's id, or
    // for the one of a set of one scheme by the name the caller gives.
    std::string named = fopt::foptStr(options, "name", "");
    auto nameOf = [this, &named](const Value& scheme, const std::string& id) {
      return lone_ && !named.empty() && id == util::slotId(scheme) ? named : id;
    };
    secretname_ = 0 > target_ || tokenid_.empty() ? named : nameOf(tscheme, tokenid_);
    // A refresh token is asked for by its record's id, else the credential's name.
    std::string refreshid = getName() == as_str(getp(tscheme, "feature"))
      ? as_str(getp(getp(tscheme, "slot"), "refresh")) : "";
    refreshname_ = refreshid.empty() ? secretname_ : lone_ && !named.empty() ? named : refreshid;
    cache_ = fopt::foptBool(options, "cache", true);

    // Exchange config, normalised once. Null when off, so every later
    // decision is a null check. A set with no scheme to place a bought token
    // buys none.
    Value xopts = fopt::foptMap(options, "exchange");
    if (0 <= target_ && fopt::foptBool(xopts, "active", false)) {
      auto x = std::make_shared<Exchange>();
      x->client = GRANT_CLIENT == fopt::foptStr(xopts, "grant", "refresh_token");
      x->scope = as_str(getp(xopts, "scope"));
      x->path = fopt::foptStr(xopts, "path", "auth/token");
      x->url = fopt::foptStr(xopts, "url", "");
      x->method = fopt::foptStr(xopts, "method", "POST");
      x->request = fopt::foptStr(xopts, "request", "refresh_token");
      x->response = fopt::foptStr(xopts, "response", "access_token");
      x->retries = fopt::foptInt(xopts, "retries", 1);
      x->sameorigin = "same-origin" == fopt::foptStr(xopts, "redirect", "refuse");
      Value sl = fopt::foptList(xopts, "statuses");
      if (sl.is_list()) {
        for (const auto& s : *sl.as_list()) {
          if (s.is_number()) x->statuses.push_back(static_cast<int>(s.as_int()));
        }
      }
      if (x->statuses.empty()) x->statuses.push_back(401);
      exchange_ = x;
    }

    // The credentials the caller set are the first store in the chain, each
    // under the name the chain is asked for it by, so an explicit value wins
    // by sekreto's first-hit rule.
    //
    // Read as set, not through foptStr: an explicitly EMPTY credential means
    // "defer to the chain", and foptStr would answer its default for it.
    std::vector<sekreto::ProviderSpec> specs;

    std::map<std::string, std::string> given;
    auto give = [&](const std::string& name, const Value& value) {
      if (!value.is_string() || value.as_string().empty()) return;
      registerSecret(value.as_string());
      if (!name.empty()) given[name] = value.as_string();
    };
    auto value = [&ctx](const std::string& id) {
      return id.empty() ? Value::undef() : util::option(ctx, util::OPTION(id));
    };

    // A scheme that buys its token is asked for that token alone, and with
    // the exchange on, the chain holds what buys it instead.
    for (size_t i = 0; i < schemes_.size(); i++) {
      const Value& scheme = schemes_[i];
      if (exchange_ && static_cast<int>(i) == target_) continue;
      std::vector<std::string> ids;
      Value slot = getp(scheme, "slot");
      if (getName() == as_str(getp(scheme, "feature"))) {
        ids.push_back(util::slotId(scheme));
      } else if (slot.is_map()) {
        for (const auto& kv : *slot.as_map()) {
          if (kv.second.is_string()) ids.push_back(kv.second.as_string());
        }
      }
      for (const std::string& id : ids) {
        if (id.empty() || recorded(id)) continue;
        names_.push_back({id, nameOf(scheme, id)});
        give(nameOf(scheme, id), value(id));
        if (id == util::slotId(scheme)) sends_.push_back(id);
      }
    }

    // The exchange reads the records of the scheme it buys for, where the
    // set has one, else the feature's own options.
    Value slot = getName() == as_str(getp(tscheme, "feature")) ? getp(tscheme, "slot") : Value::undef();
    auto slotOf = [&slot](const char* key) { return as_str(getp(slot, key)); };
    if (exchange_ && exchange_->client) {
      std::string id = slotOf("id");
      std::string secret = slotOf("secret");
      clientnames_ = {id.empty() ? std::string(CLIENT_ID) : id,
                      secret.empty() ? std::string(CLIENT_SECRET) : secret};
      give(clientnames_.first, id.empty() ? getp(xopts, "clientid") : value(id));
      give(clientnames_.second, secret.empty() ? getp(xopts, "clientsecret") : value(secret));
      std::string scope = slotOf("scope");
      if (!scope.empty()) exchange_->scope = as_str(value(scope));
    } else if (exchange_) {
      std::string refresh = slotOf("refresh");
      give(refreshname_, refresh.empty() ? getp(xopts, "refresh") : value(refresh));
    }
    if (!given.empty()) {
      sekreto::ProviderSpec seat;
      seat.kind = "options";
      specs.push_back(seat);
    }

    Value providers = fopt::foptList(options, "providers");
    if (providers.is_list()) {
      for (const Value& p : *providers.as_list()) {
        if (p.is_injector()) {
          // A provider already built (as built as cpp can spell it): joins
          // the chain as it is.
          specs.push_back(customSpec(p, ""));
        } else if (p.is_map()) {
          Value kind = getp(p, "kind");
          if (kind.is_string() && "custom" == kind.as_string()) {
            Value lookup = getp(p, "lookup");
            if (!lookup.is_injector()) {
              fail("sekreto: not a provider or a provider spec: " + vs::jsonify(p, 0) +
                   " (a `custom` provider needs a `lookup` callable)");
              continue;
            }
            specs.push_back(customSpec(lookup, as_str(getp(p, "name"))));
          } else {
            try {
              specs.push_back(sekreto::specof(toPluginValue(p)));
            } catch (const std::exception& e) {
              fail(e.what());
            }
          }
        } else {
          // FAIL CLOSED, never drop. An entry that is neither a callable
          // nor a spec map (a bare "hashicorp" where a spec was meant, a
          // number, a null) must not leave the chain quietly shorter than
          // the options say: sekreto's own wording lands in the
          // init-failure gate, which refuses to send. A loop that skipped
          // the entry would SHORTEN the chain instead of failing it - a
          // misconfigured providers list then sends ordinary
          // unauthenticated requests, the exact fail-open the gate exists
          // to prevent. (ts/kotlin push every entry through to Sekreto's
          // constructor, whose dynamic list refuses it with this message;
          // cpp's SekretoOptions::providers is a typed vector, so the
          // feature raises the library's wording itself, as go and rust do.)
          fail("sekreto: not a provider or a provider spec: " + vs::jsonify(p, 0));
        }
      }
    }

    if (!initerr_.empty()) return;

    // The plugin DEFINITIONS the model selected for this feature, from the
    // generated feature/secrets/kinds.cpp. Upstream sekreto's contract
    // since the registry was retired: a kind not passed here is unknown to
    // this Sekreto, so the model's choice of plugin groups IS the SDK's
    // provider vocabulary. The `custom` bridge is added only when a custom
    // entry needs it.
    std::vector<sekreto::Definition> defs;
    for (const auto& erased : secrets_plugins()) {
      defs.push_back(std::static_pointer_cast<plugin::Definition>(erased));
    }
    if (!customs_.empty()) defs.push_back(customDefinition());
    // The chain takes specs alone, so the values given in code join it as a
    // kind of their own.
    if (!given.empty()) {
      defs.push_back(sekreto::providerplugin("options",
        [given](const sekreto::ProviderSpec&) -> std::shared_ptr<sekreto::Provider> {
          return std::make_shared<SecretsGivenProvider>(given);
        }));
    }

    sekreto::SekretoOptions sopts;
    sopts.providers = specs;
    sopts.plugins = defs;
    sopts.cache = cache_;
    // A vault provider's own requests meet the GET-only guard too. sekreto
    // carries the message; the error itself waits for the gate in refused_.
    sopts.refuse = [this](const std::string& method, const std::string& url) -> std::exception_ptr {
      SdkErrorPtr refused = util::getOnlyRefusal(client->rootctx, url, vmap({{"method", Value(method)}}));
      if (!refused) return nullptr;
      refused_ = refused;
      return std::make_exception_ptr(sekreto::SekretoError(refused->msg));
    };

    try {
      sek_ = std::make_shared<sekreto::Sekreto>(sopts);
    } catch (const std::exception& e) {
      // Init cannot fail the construction the way ts's throwing init does;
      // the transport gate refuses to send instead, which keeps a
      // misconfigured chain fail-closed rather than silently
      // unauthenticated.
      fail(e.what());
    }
  }

  // ---- accessors ------------------------------------------------------------

  // The LIVE chain (the cpp spelling of ts's `sekreto()` accessor - named
  // `chain` because a member called `sekreto` would shadow the namespace),
  // or null when the feature is inactive or its construction failed. Never
  // a clone: sekreto holds provider state that has to stay live to be worth
  // anything. Not thread-safe to USE concurrently with requests; see the
  // header note.
  std::shared_ptr<sekreto::Sekreto> chain() const {
    std::lock_guard<std::recursive_mutex> lk(mu_);
    return sek_;
  }

  // The resolved credential ("" when none) - the value the transport
  // wrapper injects into each request. Read here rather than from the
  // options map, which this feature never mutates.
  std::string credential() const {
    std::lock_guard<std::recursive_mutex> lk(mu_);
    return cred_;
  }

  // What the chain resolved for a record, or the token the exchange holds:
  // the signer and this feature's seam read it (util::heldOption), so the
  // options keep only what the caller set.
  Value heldCredential(const std::string& id) override {
    std::lock_guard<std::recursive_mutex> lk(mu_);
    if (id.empty() || id == tokenid_) return cred_.empty() ? Value::undef() : Value(cred_);
    auto it = held_.find(id);
    return held_.end() == it ? Value::undef() : Value(it->second);
  }

  // sekreto's own message when the chain could not be built (an unknown
  // kind, a malformed providers entry, a provider refusing its
  // configuration), or "". While it is set the transport wrapper refuses
  // to send.
  std::string initError() const {
    std::lock_guard<std::recursive_mutex> lk(mu_);
    return initerr_;
  }

  Track track() const {
    std::lock_guard<std::recursive_mutex> lk(mu_);
    return track_;
  }

  // The client's secrets feature, or null when the client has none. Walks
  // the client's feature list by name, so it finds the instance the
  // generated config installed from the options - never a second one.
  static std::shared_ptr<SecretsFeature> of(SdkClient* client) {
    if (nullptr == client) return nullptr;
    for (const auto& f : client->features) {
      if (f && "secrets" == f->getName()) {
        return std::dynamic_pointer_cast<SecretsFeature>(f);
      }
    }
    return nullptr;
  }

private:
  CtxPtr initctx_;
  // What prepareAuth places: the config declares auth only where it places a
  // credential, and the client's set gives each scheme. A bought token goes to
  // the scheme at target_, its index in the set; -1 where none sends one.
  bool declared_ = false;
  std::vector<Value> schemes_;
  int target_ = -1;
  bool lone_ = true;
  std::string tokenid_;
  // Each record's id and the name the chain is asked for it by, the ids a
  // scheme sends, which decide a hit, and what the chain resolved for each.
  std::vector<std::pair<std::string, std::string>> names_;
  std::vector<std::string> sends_;
  std::map<std::string, std::string> held_;
  std::string secretname_;
  std::string refreshname_;
  std::pair<std::string, std::string> clientnames_{CLIENT_ID, CLIENT_SECRET};
  bool cache_ = true;

  std::shared_ptr<sekreto::Sekreto> sek_;
  std::string initerr_;

  // The RESOLVED credential (the access token when exchanging), held here
  // and injected at the seam - never written into the options map. A
  // cached resolution stands (cache: true only); a FAILURE never sets it,
  // so the next request asks the chain again.
  std::string cred_;
  bool resolved_ = false;

  std::shared_ptr<Exchange> exchange_;
  std::string refresh_;
  std::string clientid_;
  std::string clientsecret_;
  // When a token that stated its life is bought again, in steady-clock
  // milliseconds; zero when it stated none.
  long long renewat_ = 0;
  // The transport's refusal of the last purchase, which the gate throws in
  // place of a resolution error.
  SdkErrorPtr refused_;

  // The custom-provider slot table: the Injector each `custom` spec's slot
  // ticket names.
  std::vector<Value> customs_;

  Track track_;
  mutable std::recursive_mutex mu_;

  // The FIRST failure stands: it names the entry the caller has to fix.
  void fail(const std::string& msg) {
    if (initerr_.empty()) initerr_ = msg;
  }

  bool recorded(const std::string& id) const {
    for (const auto& record : names_) {
      if (id == record.first) return true;
    }
    return false;
  }

  // Every value this feature resolves or buys is a secret the SDK handles,
  // and none arrives under an option key the intake registration saw.
  void registerSecret(const std::string& value) {
    CtxPtr ctx = nullptr == client ? nullptr : client->rootctx;
    if (ctx && ctx->utility && ctx->utility->cleanAdd) {
      ctx->utility->cleanAdd(ctx, Value(value));
    }
  }

  // ---- options map -> sekreto ------------------------------------------------

  // An SDK Value as the plugin value model sekreto::specof reads. `values`
  // (memory's literal map) is coerced to strings, as every port does.
  static plugin::V toPluginValue(const Value& v, bool stringleaves = false) {
    if (v.is_string()) return plugin::vstr(v.as_string());
    if (v.is_list()) {
      plugin::V l = plugin::vlist();
      for (const auto& e : *v.as_list()) plugin::push(l, toPluginValue(e, stringleaves));
      return l;
    }
    if (v.is_map()) {
      plugin::V m = plugin::vmap();
      for (const auto& kv : *v.as_map()) {
        // Containers recurse; only the LEAVES under `values` are coerced.
        plugin::set(m, kv.first,
                    toPluginValue(kv.second, stringleaves || "values" == kv.first));
      }
      return m;
    }
    if (stringleaves) return plugin::vstr(Struct::stringify(v));
    if (v.is_bool()) return plugin::vbool(v.as_bool());
    if (v.is_number()) return plugin::vnum(v.as_double());
    return plugin::vnull();
  }

  sekreto::ProviderSpec customSpec(const Value& fn, const std::string& name) {
    sekreto::ProviderSpec spec;
    spec.kind = "custom";
    spec.name = name;
    spec.values.set("slot", std::to_string(customs_.size()));
    customs_.push_back(fn);
    return spec;
  }

  sekreto::Definition customDefinition() {
    SecretsFeature* self = this;
    return sekreto::providerplugin("custom",
      [self](const sekreto::ProviderSpec& spec) -> std::shared_ptr<sekreto::Provider> {
        std::optional<std::string> slot = spec.values.get("slot");
        size_t index = slot.has_value() ? static_cast<size_t>(std::atol(slot->c_str()))
                                        : self->customs_.size();
        if (index >= self->customs_.size()) {
          throw sekreto::SekretoError("sekreto: custom provider has no lookup callable");
        }
        return std::make_shared<SecretsCustomProvider>(self->customs_[index]);
      });
  }

  // ---- credential injection ---------------------------------------------------

  // Whether the call passes this scheme's header itself.
  bool owns(const std::vector<std::string>& own, const Value& scheme) const {
    std::vector<std::string> names = util::schemeHeaders(rootctx(), {scheme}, lone_);
    return std::any_of(names.begin(), names.end(),
                       [&own](const std::string& name) { return util::holds(own, name); });
  }

  // prepareAuth runs before the chain is asked here, at the transport, so
  // each scheme of the set whose credential the chain resolved, or the
  // exchange holds, is placed again where prepareAuth places it. A signing
  // scheme is the hmac feature's, which reads the resolved key itself.
  // Nothing is placed with auth off, as prepareAuth places nothing. Answers
  // the URL to send. Called under mu_.
  std::string place(const std::vector<std::string>& own, const std::string& url, const Value& fetchdef) {
    if (authSuppressed()) return url;
    bool signing = is_true(util::featureOption(rootctx(), "hmac", "active"));
    std::vector<std::string> tokens(schemes_.size());
    std::vector<Value> lacking;
    for (size_t i = 0; i < schemes_.size(); i++) {
      const Value& scheme = schemes_[i];
      std::string kind = as_str(getp(scheme, "kind"));
      bool signs = "hmac" == kind;
      if ((signs && signing) || owns(own, scheme)) continue;
      std::string& token = tokens[i];
      if (exchange_ && static_cast<int>(i) == target_) {
        token = cred_;
      } else if ("basic" == kind) {
        Value slot = getp(scheme, "slot");
        std::string user = as_str(getp(slot, "user"));
        if (0 < held_.count(user) || 0 < held_.count(as_str(getp(slot, "pass")))) {
          token = as_str(util::heldOption(rootctx(), user));
        }
      } else if (!signs) {
        auto it = held_.find(util::slotId(scheme));
        if (held_.end() != it) token = it->second;
      }
      if (token.empty()) lacking.push_back(scheme);
    }

    if (std::any_of(tokens.begin(), tokens.end(), [](const std::string& token) { return !token.empty(); })) {
      util::dropCallerHeaders(rootctx(), getp(fetchdef, "headers"), own, lacking);
    }
    std::string sent = url;
    for (size_t i = 0; i < schemes_.size(); i++) {
      if (!tokens[i].empty()) sent = replace(sent, fetchdef, schemes_[i], tokens[i]);
    }
    return sent;
  }

  // Where prepareAuth placed the credential the API refused, the target
  // scheme's: a header, the query of the URL sent again, or the cookie.
  std::string reauth(const std::string& url, const Value& fetchdef) {
    if (0 > target_ || cred_.empty()) return url;
    return replace(url, fetchdef, schemes_[target_], cred_);
  }

  // A scheme's credential where prepareAuth places it: a set of one scheme
  // takes the client's auth.name and auth.prefix options. With auth off a
  // query parameter or cookie is removed, as prepareAuth places none. Answers
  // the URL to send.
  std::string replace(const std::string& url, const Value& fetchdef, const Value& scheme,
                      const std::string& cred) {
    Value auth = getp(scheme, "auth");
    std::string where = as_str(getp(auth, "in"));
    if ("query" != where && "cookie" != where) where = "header";
    std::string name = as_str(getp(auth, "name"));
    if (name.empty()) name = "Authorization";
    std::string given = lone_ ? as_str(util::option(rootctx(), util::OPTION("auth.name"))) : "";
    if (!given.empty()) name = given;

    std::optional<std::string> token;
    if (!authSuppressed()) token = cred;

    if ("query" == where) return requery(url, name, token);

    Value headers = getp(fetchdef, "headers");
    if (!headers.is_map()) return url;

    if ("cookie" == where) {
      recookie(headers, name, token);
      return url;
    }

    if (!token) return url;

    util::dropHeaders(headers, {name});
    std::string value = "basic" == as_str(getp(scheme, "kind")) ? pair(scheme, *token) : *token;
    Value prefix = lone_ ? util::option(rootctx(), util::OPTION("auth.prefix")) : getp(auth, "prefix");
    std::string pre = as_str(prefix);
    // An empty prefix (a raw apiKey credential) adds no leading space.
    map_put(headers, util::headerLower(name), Value(pre.empty() ? value : pre + " " + value));
    return url;
  }

  // The URL with the credential's pair in its query, as makeUrl writes one:
  // the token in place of the first pair of that name, any repeat dropped, and
  // appended when absent. No token leaves no pair of that name, and no `?`
  // before nothing.
  static std::string requery(const std::string& url, const std::string& name,
                             const std::optional<std::string>& token) {
    std::string key = Struct::escurl(Value(name));
    const auto [base, query, fragment] = util::partUrl(url);
    std::string out = base;
    std::string sep = "?";
    bool held = false;
    for (size_t from = query.size() < 2 ? std::string::npos : 0; std::string::npos != from;) {
      size_t end = query.find('&', from + 1);
      std::string pair = query.substr(from + 1, std::string::npos == end ? end : end - from - 1);
      if (key != pair.substr(0, pair.find('='))) {
        out += sep + pair;
        sep = "&";
      } else if (token && !held) {
        out += sep + key + "=" + Struct::escurl(Value(*token));
        sep = "&";
        held = true;
      }
      from = end;
    }
    if (token && !held) out += sep + key + "=" + Struct::escurl(Value(*token));
    return out + fragment;
  }

  // The cookie header with the credential's cookie holding the token, every
  // other cookie kept. No token leaves no cookie of that name, and no header
  // when no cookie is left.
  static void recookie(const Value& headers, const std::string& name,
                       const std::optional<std::string>& token) {
    std::vector<std::string> kept = util::cookieKeep(as_str(getp(headers, "cookie")), {name});
    if (token) kept.push_back(name + "=" + *token);
    if (kept.empty()) {
      map_remove(headers, "cookie");
      return;
    }
    std::string joined;
    for (size_t i = 0; i < kept.size(); i++) joined += (0 < i ? "; " : "") + kept[i];
    map_put(headers, "cookie", Value(joined));
  }

  // prepareAuth's decision: suppressed where the config declares no auth,
  // or where the caller switched auth off.
  bool authSuppressed() const {
    Value active = util::option(rootctx(), util::OPTION("auth.active"));
    return !declared_ || (active.is_bool() && !active.as_bool());
  }

  // The client's root context, which carries its option table.
  CtxPtr rootctx() const { return nullptr != client ? client->getRootCtx() : initctx_; }

  // Under Basic the token is the user half: prepareAuth's pair.
  std::string pair(const Value& scheme, const std::string& token) {
    std::string pass = as_str(util::heldOption(rootctx(), as_str(getp(getp(scheme, "slot"), "pass"))));
    std::string out = base64(token + ":" + pass);
    registerSecret(out);
    return out;
  }

  // ---- the exchange -----------------------------------------------------------

  static long long nowMs() {
    return std::chrono::duration_cast<std::chrono::milliseconds>(
      std::chrono::steady_clock::now().time_since_epoch()).count();
  }

  // Renewed a minute early, as sekreto renews its own tokens, and never
  // within a second of the purchase. No expires_in sets no expiry.
  static long long expiry(const Value& expires) {
    double seconds = 0;
    if (expires.is_number()) {
      seconds = static_cast<double>(expires.as_int());
    } else if (expires.is_string()) {
      seconds = std::strtod(expires.as_string().c_str(), nullptr);
    }
    if (!(0 < seconds)) return 0;
    return nowMs() + static_cast<long long>((seconds - 60 < 1 ? 1 : seconds - 60) * 1000);
  }

  // The form codec's serialisation, repeated: that codec ships only with a
  // model whose points send a form body, and the grant is chosen at run time.
  static std::string formPart(const std::string& in) {
    static const char* HEX = "0123456789ABCDEF";
    std::string out;
    for (unsigned char b : in) {
      if (('0' <= b && b <= '9') || ('A' <= b && b <= 'Z') || ('a' <= b && b <= 'z') ||
          '*' == b || '-' == b || '.' == b || '_' == b) {
        out += static_cast<char>(b);
      } else if (' ' == b) {
        out += '+';
      } else {
        out += '%';
        out += HEX[b >> 4];
        out += HEX[b & 15];
      }
    }
    return out;
  }

  static std::string base64(const std::string& in) {
    static const char* ALPHABET =
      "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    std::string out;
    out.reserve(((in.size() + 2) / 3) * 4);
    for (size_t i = 0; i < in.size(); i += 3) {
      unsigned int v = static_cast<unsigned char>(in[i]) << 16;
      if (i + 1 < in.size()) v |= static_cast<unsigned int>(static_cast<unsigned char>(in[i + 1])) << 8;
      if (i + 2 < in.size()) v |= static_cast<unsigned int>(static_cast<unsigned char>(in[i + 2]));
      out += ALPHABET[(v >> 18) & 0x3f];
      out += ALPHABET[(v >> 12) & 0x3f];
      out += (i + 1 < in.size()) ? ALPHABET[(v >> 6) & 0x3f] : '=';
      out += (i + 2 < in.size()) ? ALPHABET[v & 0x3f] : '=';
    }
    return out;
  }

  // A token past the life its purchase stated is replaced before it is
  // sent. A failed purchase leaves it held for the API to judge, as a failed
  // purchase on a refusal does. Called under mu_.
  void renew() {
    if (0 == renewat_ || nowMs() < renewat_) return;
    if (!buy().empty()) refused_ = nullptr;
  }

  // Buy an access token by the exchange's grant. Answers sekreto-style: a
  // message, or "" for success with the token in cred_. Called under mu_.
  std::string buy() {
    const Exchange& x = *exchange_;
    refused_ = nullptr;

    // TEST MODE BUYS NOTHING. The test feature replaces the transport so no
    // request leaves the process; an exchange here would be the one HTTP
    // call it could not stop, and it would need a live token endpoint for a
    // suite whose whole point is not needing one. A deterministic,
    // obviously-fake token instead - the same answer makeOptions gives a
    // required server variable, for the same reason.
    if (nullptr == client || "live" != client->mode) {
      cred_ = "test-" + x.response;
      registerSecret(cred_);
      track_.buys++;
      return "";
    }

    // Each named by the option the caller sets it with.
    Value tscheme = 0 > target_ ? Value::undef() : schemes_[target_];
    Value slot = getName() == as_str(getp(tscheme, "feature")) ? getp(tscheme, "slot") : Value::undef();
    auto optionAt = [&slot](const char* slotkey, const char* key) {
      std::string id = as_str(getp(slot, slotkey));
      return !id.empty() && nullptr != util::OPTION(id) ? util::optionPath(id)
                                                         : util::featurePath("secrets", key);
    };
    if (x.client) {
      const std::string* held[2] = {&clientid_, &clientsecret_};
      const std::string* names[2] = {&clientnames_.first, &clientnames_.second};
      const char* slotkeys[2] = {"id", "secret"};
      const char* given[2] = {"exchange.clientid", "exchange.clientsecret"};
      for (int i = 0; i < 2; i++) {
        if (held[i]->empty()) {
          return "secrets: no client credentials: the provider chain has no '" + *names[i] +
                 "', and " + optionAt(slotkeys[i], given[i]) + " is unset";
        }
      }
    } else if (refresh_.empty()) {
      return "secrets: no refresh token: the provider chain has no '" + refreshname_ +
             (!secretname_.empty() && secretname_ != refreshname_ ? "' or '" + secretname_ : "") +
             "', and " + optionAt("refresh", "exchange.refresh") + " is unset";
    }

    CtxPtr root = rootctx();

    // Without exchange.url the token endpoint is RELATIVE to the base, which
    // already carries whatever account or tenant segment the server URL declares.
    std::string base = as_str(util::option(root, util::OPTION("base")));
    while (!base.empty() && '/' == base.back()) base.pop_back();
    std::string path = x.path;
    while (!path.empty() && '/' == path.front()) path.erase(0, 1);
    std::string url = x.url.empty() ? base + "/" + path : x.url;

    // The body is MARSHALLED, never concatenated: a refresh token (or a
    // configured request-field name) carrying a quote, backslash or newline
    // must arrive as that literal value, not as malformed JSON.
    std::string bodytext = vs::jsonify(vmap({{x.request, Value(refresh_)}}), 0);
    std::vector<std::pair<std::string, std::string>> hdrs{{"content-type", "application/json"}};

    if (x.client) {
      // RFC 6749 section 2.3.1: each half form-encoded before the pair is joined.
      std::string basic = base64(formPart(clientid_) + ":" + formPart(clientsecret_));
      registerSecret(basic);
      bodytext = std::string("grant_type=") + GRANT_CLIENT +
                 (x.scope.empty() ? "" : "&scope=" + formPart(x.scope));
      hdrs = {{"content-type", "application/x-www-form-urlencoded"},
              {"authorization", "Basic " + basic}};
    }

    Value headers = vmap();
    for (const auto& h : hdrs) map_put(headers, h.first, Value(h.second));

    // Never followed: a redirect would carry the refresh token on.
    Value fetchdef = vmap({
      {"method", Value(x.method)},
      {"headers", headers},
      {"body", Value(bodytext)},
      {"redirect", Value(std::string("manual"))}});

    // Deliberately NOT the SDK transport. The transport is what this feature
    // wraps, and sending the token request back through it would recurse on
    // the first expiry - and would route the exchange through the test mock,
    // which knows nothing about it. options.system.fetch when the caller
    // supplied one (the seam every live cpp request already uses), else the
    // bundled transport of last resort from the generated kinds.cpp.
    Value sysFetch = util::option(root, util::OPTION("system.fetch"));
    Value res;
    auto send = [&](const std::string& at) -> std::string {
      if (sysFetch.is_injector()) {
        try {
          vs::Injection inj(Value::undef(), Value::undef());
          res = sysFetch.as_injector()(inj, vlist({Value(at), fetchdef}), std::string(""),
                                       Value::undef());
        } catch (const SdkErrorPtr& e) {
          return e->msg;
        } catch (const std::exception& e) {
          return std::string("secrets: token exchange transport failed: ") + e.what();
        }
        return "";
      }
      // Not util::fetcher, as every other target does: the cpp core has no
      // client of its own, so only the guard is applied before sekreto's.
      refused_ = util::getOnlyRefusal(client->rootctx, at, fetchdef);
      if (refused_) return refused_->msg;
      SecretsRawResponse raw = secrets_rawfetch(x.method, at, hdrs, bodytext);
      if (!raw.ok) return raw.err;
      // The vendored client reports no headers, so no Location: nothing is followed.
      res = vmap({{"status", Value(raw.status)}, {"body", Value(raw.body)}});
      return "";
    };

    std::string failed = send(url);
    if (!failed.empty()) return failed;

    // By option alone, and only while the exchange stays on its own origin.
    std::string at = url;
    for (int hops = 0; x.sameorigin && hops < REDIRECT_MAX; hops++) {
      std::string next = moved(url, at, res);
      if (next.empty()) break;
      at = next;
      failed = send(at);
      if (!failed.empty()) return failed;
    }

    int status = fopt::fresStatus(res);
    if (200 > status || 300 <= status) {
      return "secrets: token exchange failed: " + std::to_string(status) + " from " + url;
    }

    Value parsed = Value::undef();
    Value jf = mapget(res, "json");
    if (jf.is_injector()) {
      vs::Injection inj(Value::undef(), Value::undef());
      parsed = jf.as_injector()(inj, Value::undef(), std::string(""), Value::undef());
    } else {
      Value raw = getp(res, "body");
      parsed = raw.is_string() ? vs::parse_json(raw.as_string()) : raw;
    }

    Value token = getp(parsed, x.response);
    if (!token.is_string() || token.as_string().empty()) {
      return "secrets: token exchange returned no '" + x.response + "' field from " + url;
    }

    renewat_ = expiry(getp(parsed, "expires_in"));
    cred_ = token.as_string();
    registerSecret(cred_);
    track_.buys++;
    return "";
  }

  static constexpr int REDIRECT_MAX = 5;

  // "scheme://host:port" of an absolute http(s) URL, the port defaulted, and
  // where its authority ends; "" when it is not one.
  static std::string origin(const std::string& url, size_t* rest = nullptr) {
    size_t sep = url.find("://");
    if (std::string::npos == sep || 5 < sep) return "";
    std::string scheme = url.substr(0, sep);
    for (auto& c : scheme) c = (char)std::tolower((unsigned char)c);
    if ("http" != scheme && "https" != scheme) return "";
    size_t end = std::min(url.find_first_of("/?#", sep + 3), url.size());
    size_t auth = url.rfind('@', end);
    auth = (std::string::npos == auth || auth < sep + 3) ? sep + 3 : auth + 1;
    size_t close = '[' == url[auth] ? url.find(']', auth) : auth;
    if (std::string::npos == close || end < close) return "";
    size_t colon = url.find(':', close);
    if (end < colon) colon = std::string::npos;
    size_t hostend = std::string::npos == colon ? end : colon;
    if (hostend == auth) return "";
    std::string port = "https" == scheme ? "443" : "80";
    if (std::string::npos != colon && colon + 1 < end) {
      port = url.substr(colon + 1, end - colon - 1);
      if (5 < port.size() || std::string::npos != port.find_first_not_of("0123456789") ||
          65535 < std::stol(port)) {
        return "";
      }
      port = std::to_string(std::stol(port));
    }
    std::string host = url.substr(auth, hostend - auth);
    for (auto& c : host) c = (char)std::tolower((unsigned char)c);
    if (nullptr != rest) *rest = end;
    return scheme + "://" + host + ":" + port;
  }

  // Where a 307 or 308 points, when that is on the exchange's own origin. Any
  // other redirect would drop the body or leave the origin.
  static std::string moved(const std::string& url, const std::string& at, const Value& res) {
    int status = fopt::fresStatus(res);
    std::string location = as_str(getp(getp(res, "headers"), "location"));
    size_t rest = 0;
    std::string own = origin(url);
    if ((307 != status && 308 != status) || location.empty() || own.empty() ||
        origin(at, &rest).empty()) {
      return "";
    }
    std::string next;
    if (std::string::npos != location.find("://")) {
      next = location;
    } else if (0 == location.rfind("//", 0)) {
      next = at.substr(0, at.find("://") + 1) + location;
    } else if ('/' == location[0]) {
      next = at.substr(0, rest) + location;
    } else if ('?' == location[0]) {
      next = at.substr(0, at.find_first_of("?#")) + location;
    } else {
      size_t dir = at.find_last_of('/', std::min(at.find_first_of("?#", rest), at.size()) - 1);
      next = (std::string::npos == dir || dir < rest) ? at.substr(0, rest) + "/" + location
                                                     : at.substr(0, dir + 1) + location;
    }
    return own == origin(next) ? next : "";
  }

  bool spent(const Value& res) const {
    int status = fopt::fresStatus(res);
    if (0 > status) return false;
    return std::find(exchange_->statuses.begin(), exchange_->statuses.end(), status) !=
           exchange_->statuses.end();
  }

  // ---- resolution -------------------------------------------------------------

  // One resolution. A settled SUCCESS is kept only when caching is on
  // (`cache: false` means every request asks the chain again, and sekreto's
  // own cache is off with it); a FAILURE is never kept, so a transient
  // vault outage never poisons the client - the next request asks again.
  // Answers the provider's own message, or "". Called under mu_.
  std::string resolve() {
    if (cache_ && resolved_) return "";
    if (!sek_ || authSuppressed()) return "";

    // A miss after a hit, with caching off, withdraws the credential. A
    // credential each scheme sends decides the hit.
    bool hit = true;
    std::string err;
    for (const auto& record : names_) {
      std::optional<std::string> found;
      if (!lookup(record.second, found, err)) return err;
      if (found.has_value()) {
        held_[record.first] = found.value();
      } else {
        held_.erase(record.first);
        if (sends_.end() != std::find(sends_.begin(), sends_.end(), record.first)) hit = false;
      }
    }

    // The client-credentials grant asks the chain for the client's pair.
    if (exchange_ && exchange_->client) {
      std::optional<std::string> id;
      std::optional<std::string> secret;
      if (!lookup(clientnames_.first, id, err) || !lookup(clientnames_.second, secret, err)) {
        return err;
      }
      track_.resolves++;
      clientid_ = id.value_or("");
      clientsecret_ = secret.value_or("");
      return hold(hit);
    }

    if (!exchange_) {
      // A hit is the credential. An UNCACHED miss after an earlier hit is a
      // revocation: the chain now says no provider has the secret, so the
      // resolved value must not keep going out on the wire. A miss is never
      // kept, so the next request asks again. (An explicit credential OPTION
      // is never lost here - it seats FIRST in the chain as the `options`
      // provider, so the chain HITS while one is set.)
      track_.resolves++;
      auto it = tokenid_.empty() ? held_.end() : held_.find(tokenid_);
      cred_ = held_.end() == it ? "" : it->second;
      resolved_ = hit;
      return "";
    }

    // Exchanging: what the chain resolved is the REFRESH token, kept for
    // every later purchase, asked for by its record's id, else by the
    // credential's name. A miss is not fatal here - the credential the
    // caller set may already be a usable access token, and the API is what
    // gets to say whether it does.
    std::optional<std::string> found;
    if (!lookup(refreshname_, found, err)) return err;
    if (!found.has_value() && !secretname_.empty() && secretname_ != refreshname_) {
      if (!lookup(secretname_, found, err)) return err;
    }
    track_.resolves++;
    refresh_ = found.value_or("");

    return hold(hit);
  }

  // One lookup, a hit registered as a secret. A provider ERROR answers false
  // with the provider's own message and fails the op (via the transport
  // gate); only a MISS falls through.
  bool lookup(const std::string& name, std::optional<std::string>& found, std::string& err) {
    refused_ = nullptr;
    try {
      found = sek_->tryget(name);
    } catch (const std::exception& e) {
      err = e.what();
      return false;
    }
    if (found.has_value()) registerSecret(found.value());
    return true;
  }

  std::string hold(bool hit) {
    if (cred_.empty() && !tokenid_.empty()) {
      // A starting access token supplied as the OPTION (no feature ever writes it).
      Value held = util::option(rootctx(), util::OPTION(tokenid_));
      if (held.is_string()) cred_ = held.as_string();
    }
    if (!cred_.empty()) {
      // Spend it: if it is stale the API answers with an expiry status and
      // the wrapper buys another, which is the same path expiry takes anyway.
      resolved_ = hit;
      return "";
    }

    std::string berr = buy();
    if (!berr.empty()) return berr;
    resolved_ = hit;
    return "";
  }

  // ---- the transport wrapper --------------------------------------------------

  Value transport(CtxPtr ctx, const std::string& url, const Value& fetchdef,
                  const Fetcher& inner) {
    // A call that passes the client's one credential itself needs nothing
    // resolved or bought for it.
    std::vector<std::string> own = util::ownHeaders(ctx);
    bool owned = 0 <= target_ && owns(own, schemes_[target_]);
    if (lone_ && owned && initerr_.empty()) return inner(ctx, url, fetchdef);

    bool suppressed = false;
    std::string sent = url;
    {
      std::lock_guard<std::recursive_mutex> lk(mu_);

      // FAIL-CLOSED, at the ONE seam every wire path crosses. Entity ops,
      // direct, graphql and the exchange retries all come through here, so
      // resolving HERE is what gives the raw paths - which run no feature
      // hooks at all - the same credential the entity pipeline gets. A
      // construction failure (initerr_) or a provider ERROR refuses the
      // request with sekreto's own message - never an unauthenticated send.
      if (!initerr_.empty()) {
        track_.refused++;
        throw ctx->makeError("secrets_init", initerr_);
      }
      std::string rerr = resolve();
      if (!rerr.empty()) {
        track_.refused++;
        SdkErrorPtr refused = refused_;
        refused_ = nullptr;
        if (refused) throw refused;
        throw ctx->makeError("secrets_resolve", rerr);
      }

      if (exchange_) renew();

      // Inject the resolved credentials into THIS request (prepareAuth placed
      // them from the options; the chain-resolved values live in feature state
      // instead). A credential in the query rides in the URL sent.
      sent = place(own, url, fetchdef);
      suppressed = authSuppressed();
    }

    if (!exchange_) return inner(ctx, sent, fetchdef);

    // A refusal of an unauthenticated request, or of the call's own credential,
    // is not an expired token, and retrying would transmit the credential that
    // auth off withholds.
    if (suppressed || owned) return inner(ctx, sent, fetchdef);

    int max = exchange_->retries;
    int attempt = 0;
    for (;;) {
      // The credential THIS attempt goes out with, captured before it
      // leaves: it is what tells a stale refusal apart from a fresh one.
      std::string used = credential();

      Value out = inner(ctx, sent, fetchdef);

      if (attempt >= max || !spent(out)) return out;

      {
        std::lock_guard<std::recursive_mutex> lk(mu_);
        // Another request may have bought a token while this one was in
        // flight (the mutex made it wait for that purchase to finish).
        // Spend what is current before buying: a second exchange for a
        // token that is already fresh is wasted, and on a provider that
        // invalidates the previous credential on issuance it breaks this
        // request's own retry.
        if (cred_.empty() || cred_ == used) {
          std::string berr = buy();
          if (!berr.empty()) {
            // The purchase failed: answer with the API's own refusal rather
            // than this one. The caller asked for data, and the refusal is
            // the more useful of the two - the exchange error is a symptom.
            refused_ = nullptr;
            return out;
          }
        }
        sent = reauth(sent, fetchdef);
      }
      attempt++;
    }
  }
};

} // namespace sdk

#endif // SDK_FEATURE_SECRETS_HPP

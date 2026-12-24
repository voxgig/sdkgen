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
  const { target } = props
  const { model } = props.ctx$
  const authFact = fact(model.main[KIT], 'auth')

  // Every scheme a set names is placed as its entry says, so each placement
  // one of them uses needs its code. A project's auth alone is the primary's.
  const placed = fact(model.main[KIT], 'schemes').filter((s: any) => 'hmac' !== s.kind)
  const wheres = [...new Set([authFact.in, ...placed.map((s: any) => s.in)])] as string[]
  const basic = (authFact.basic && 'header' === authFact.in) ||
    placed.some((s: any) => 'basic' === s.kind && 'header' === s.in)

  Folder({ name: 'utility' }, () => {
    File({ name: 'prepare_auth.' + target.ext }, () => {
      Content(HEADER)
    })
    File({ name: 'prepare_auth.cpp' }, () => {
      Content(render({ suppressed: authFact.suppressed, wheres, basic }))
    })
  })
})


const NOTE = `// prepare_auth utility - WHERE THE CREDENTIAL GOES.
//
// GENERATED, not templated: header, query or cookie, and under what name,
// is a fact about THIS API, and tm/ can only hold one answer.
//
// Do not hand-edit: change the model's security scheme (or
// main.kit.config.auth) and regenerate.
`


const HEADER = NOTE + `
#pragma once

#include "../core/types.hpp"

namespace sdk {
namespace util {

SpecPtr prepareAuth(CtxPtr ctx);

}  // namespace util
}  // namespace sdk
`


type AuthSpec = {
  suppressed: boolean
  wheres: string[]
  basic: boolean
}


function render(spec: AuthSpec): string {
  const header = spec.wheres.includes('header')
  const query = spec.wheres.includes('query')
  const cookie = spec.wheres.includes('cookie')

  const tail = `
}  // namespace util
}  // namespace sdk
`

  // AUTH SUPPRESSED, as the auth fact says. The SDK gets a prepareAuth that is honest
  // about it rather than one that erases a header nobody set. The spec
  // guard stays, because makeSpec calls this unconditionally and the rest
  // of the pipeline relies on the SpecPtr coming back.
  if (spec.suppressed) {
    return NOTE + `
#include "prepare_auth.hpp"

#include "../core/sdk.hpp"

namespace sdk {
namespace util {

// This SDK is configured with authentication off, so there is no credential
// to place.
// The function stays in the pipeline because makeSpec calls it
// unconditionally and uses the Spec it returns.
SpecPtr prepareAuth(CtxPtr ctx) {
  SpecPtr spec = ctx->spec;
  if (!spec) throw ctx->makeError("auth_no_spec", "Expected context spec property to be defined.");

  return spec;
}
` + tail
  }

  return NOTE + `
#include "prepare_auth.hpp"

#include <algorithm>
#include <string>
#include <utility>
#include <vector>

#include "clean.hpp"
#include "option.hpp"
${header ? `#include "param.hpp"
` : ''}${cookie ? `#include "prepare_headers.hpp"
` : ''}#include "../core/sdk.hpp"

namespace sdk {
namespace util {

namespace {

// Where a scheme sends its credential, and under what name.
struct Placement {
  std::string where;
  std::string declared;
  std::string name;
  std::string prefix;
};

using Named = std::vector<std::pair<std::string, std::string>>;

std::string text(const Value& val, const std::string& key) {
  Value found = getp(val, key);
  return found.is_string() ? found.as_string() : "";
}

std::vector<Value> listOf(const Value& val, const std::string& key) {
  Value found = getp(val, key);
  return found.is_list() ? *found.as_list() : std::vector<Value>{};
}

// ASCII rules, as a field name is ASCII: std::tolower follows the C locale.
std::string lower(std::string s) {
  for (auto& c : s) c = ('A' <= c && c <= 'Z') ? static_cast<char>(c - 'A' + 'a') : c;
  return s;
}

// A set of one scheme takes the client's auth.name and auth.prefix options,
// beneath which make-options sets the scheme's own.
Placement placement(const CtxPtr& ctx, const Value& scheme, bool lone) {
  Value auth = getp(scheme, "auth");
  std::string where = text(auth, "in");
  if (where.empty()) where = "header";
  auto fold = [&where](const std::string& name) { return "header" == where ? lower(name) : name; };
  std::string declared = fold(text(auth, "name"));
  Value asked = lone ? option(ctx, OPTION("auth.name")) : Value::undef();
  Value prefix = lone ? option(ctx, OPTION("auth.prefix")) : getp(auth, "prefix");
  return {where, declared,
          asked.is_string() && !asked.as_string().empty() ? fold(asked.as_string()) : declared,
          prefix.is_string() ? prefix.as_string() : ""};
}

// The names a scheme's credential may sit under: the declared one and the
// client's own; a signature's header, which the hmac feature writes.
Named names(const CtxPtr& ctx, const Value& scheme, bool lone) {
  if ("hmac" == text(scheme, "kind")) {
    std::string name = text(getp(scheme, "hmac"), "header");
    return name.empty() ? Named{} : Named{{"header", lower(name)}};
  }
  Placement at = placement(ctx, scheme, lone);
  return {{at.where, at.declared}, {at.where, at.name}};
}
${cookie ? `
// The cookie header without the named pair, then with it again when a value
// is given; every other cookie is left in place.
void cookieSet(const Value& headers, const std::string& name, const Value& value) {
  std::vector<std::string> kept = cookieKeep(as_str(getp(headers, "cookie")), {name});
  if (!value.is_undef()) kept.push_back(name + "=" + as_str(value));
  if (kept.empty()) {
    map_remove(headers, "cookie");
    return;
  }
  std::string joined;
  for (const auto& piece : kept) joined += (joined.empty() ? "" : "; ") + piece;
  map_put(headers, "cookie", Value(joined));
}
` : ''}
// Sets the credential under a name, or with none removes it.
void place(const SpecPtr& spec, const std::string& where, const std::string& name, const Value& value) {
${query ? `  if ("query" == where) {
    if (value.is_undef()) {
      map_remove(spec->query, name);
    } else {
      map_put(spec->query, name, value);
    }
    return;
  }
` : ''}${cookie ? `  // A cookie has no header of its own: its pair sits in the cookie header.
  if ("cookie" == where) {
    cookieSet(spec->headers, name, value);
    return;
  }
` : ''}${query || cookie ? '' : `  (void)where;
`}  if (value.is_undef()) {
    map_remove(spec->headers, name);
  } else {
    map_put(spec->headers, name, value);
  }
}

// A record's option. Where ts reads the secrets feature's value first, here
// the feature asks its chain at the transport, after this step, and places
// what that resolves there: a value it held from an earlier call would
// outlive the chain withdrawing it.
Value given(const CtxPtr& ctx, const std::string& id) { return option(ctx, OPTION(id)); }

// What a scheme sends.
std::string credential(const CtxPtr& ctx, const Value& scheme) {${spec.basic ? `
  // HTTP Basic joins the user and the password, base64-encoded. The password
  // may be empty (RFC 7617): Lob, for one, documents the key as the user with
  // a blank password (\`curl -u key:\`).
  if ("basic" == text(scheme, "kind")) {
    Value slot = getp(scheme, "slot");
    Value user = given(ctx, text(slot, "user"));
    if (!user.is_string() || user.as_string().empty()) return "";
    Value pass = given(ctx, text(slot, "pass"));
    std::string b64 = cleanBase64(user.as_string() + ":" + (pass.is_string() ? pass.as_string() : ""));
    // The joined, encoded pair is a wire form neither credential's own
    // registration covers.
    ctx->utility->cleanAdd(ctx, Value(b64));
    return b64;
  }
` : ''}
  Value cred = given(ctx, slotId(scheme));
  return cred.is_string() ? cred.as_string() : "";
}
${header ? `
// The header names of a set's schemes, declared and the client's own.
std::vector<std::string> headerNames(const CtxPtr& ctx, const std::vector<Value>& schemes) {
  std::vector<std::string> out;
  for (const Value& scheme : schemes) {
    for (const auto& at : names(ctx, scheme, 1 == schemes.size())) {
      if ("header" == at.first) out.push_back(at.second);
    }
  }
  return out;
}

// A call's own header under a scheme's name is the caller's credential: each
// is registered, since a redirect to another origin drops what the registry knows.
std::vector<std::string> ownHeaders(const CtxPtr& ctx, const std::vector<Value>& schemes) {
  std::vector<std::string> named = headerNames(ctx, schemes);
  std::vector<std::string> own;
  auto keep = [&](const std::string& name, const Value& val) {
    if (!is_nullish(val) && named.end() != std::find(named.begin(), named.end(), name)) {
      own.push_back(name);
      cleanAdd(ctx, Value(Struct::stringify(val)));
    }
  };
  for (const auto& arg : callArgs(ctx, "header")) keep(lower(arg.wire), arg.val);
  Value call = ctx->ctrl ? ctx->ctrl->headers : Value::undef();
  if (call.is_map()) {
    for (const auto& kv : *call.as_map()) keep(lower(kv.first), kv.second);
  }
  return own;
}

// The header names the request carries before this step places a credential:
// a caller's header under a scheme's name in another case is not cleared, and
// goes out.
std::vector<std::string> carriedHeaders(const SpecPtr& spec) {
  std::vector<std::string> out;
  if (spec->headers.is_map()) {
    for (const auto& kv : *spec->headers.as_map()) out.push_back(lower(kv.first));
  }
  return out;
}
` : ''}
bool contains(const std::vector<std::string>& list, const std::string& item) {
  return list.end() != std::find(list.begin(), list.end(), item);
}

// Whether the set's credential went onto this request, kept on the call's
// context for the error a 401 or 403 becomes, with the feature it needed and
// lacked. A scheme this step did not place counts as sent where the caller's
// own header carries it, and with every one so carried there is no mark. None
// where the secrets or station feature places the credential, later and
// perhaps on another thread.
void credentialMark(const CtxPtr& ctx, const Value& set, const std::vector<Value>& lacking,
                    const std::vector<std::string>& carried, const std::string& feature) {
  if (secretsActive(ctx)) {
    return;
  }
  bool lone = 1 == listOf(set, "scheme").size();
  std::vector<Value> missing;
  for (const Value& scheme : lacking) {
    bool held = false;
    for (const auto& at : names(ctx, scheme, lone)) {
      held = held || ("header" == at.first && contains(carried, at.second));
    }
    if (!held) missing.push_back(scheme);
  }
  if (missing.empty()) {
    if (lacking.empty()) ctx->out.extra["credential"] = vmap({{"sent", Value(true)}});
    return;
  }
  std::vector<std::string> needs;
  for (const Value& id : listOf(set, "option")) {
    if (id.is_string()) needs.push_back(optionPath(id.as_string()));
  }
  std::vector<std::string> theirs;
  for (const Value& scheme : missing) {
    Value slot = getp(scheme, "slot");
    if (!slot.is_map()) continue;
    for (const auto& kv : *slot.as_map()) {
      if (kv.second.is_string()) theirs.push_back(optionPath(kv.second.as_string()));
    }
  }
  Value listed = vlist();
  Value unset = vlist();
  for (const auto& need : needs) {
    listed.as_list()->push_back(Value(need));
    Value value = optionAt(ctx, need);
    if (contains(theirs, need) && (!value.is_string() || value.as_string().empty())) {
      unset.as_list()->push_back(Value(need));
    }
  }
  Value active = option(ctx, OPTION("auth.active"));
  Value mark = vmap({
    {"sent", Value(false)},
    {"off", Value(active.is_bool() && !active.as_bool())},
    {"needs", listed},
    {"unset", unset},
  });
  if (!feature.empty()) map_put(mark, "feature", Value(feature));
  ctx->out.extra["credential"] = mark;
}

}  // namespace

SpecPtr prepareAuth(CtxPtr ctx) {
  SpecPtr spec = ctx->spec;
  if (!spec) throw ctx->makeError("auth_no_spec", "Expected context spec property to be defined.");

  Value set = declaredSet(ctx);
  std::vector<Value> schemes = listOf(set, "scheme");
  bool lone = 1 == schemes.size();
  Value active = option(ctx, OPTION("auth.active"));
  bool off = active.is_bool() && !active.as_bool();
  std::vector<std::string> own${header ? ' = ownHeaders(ctx, schemes)' : ''};

  // Every name the API's first set and this set send under is this step's,
  // and what it does not send there goes: a credential left under one would
  // travel beside the set's.
  std::vector<std::pair<Value, bool>> each;
  Value sets = getp(ctx->config, "sets");
  if (sets.is_list() && !sets.as_list()->empty()) {
    for (const Value& scheme : listOf((*sets.as_list())[0], "scheme")) each.push_back({scheme, false});
  }
  for (const Value& scheme : schemes) each.push_back({scheme, true});
  for (const auto& item : each) {
    for (const auto& at : names(ctx, item.first, lone && item.second)) {
      if (!("header" == at.first && contains(own, at.second))) place(spec, at.first, at.second, Value::undef());
    }
  }

  std::vector<std::string> carried${header ? ' = carriedHeaders(spec)' : ''};
  // A call's own header under the scheme's name is its credential.
  auto ownCarries = [&](const Value& scheme) {
    for (const auto& at : names(ctx, scheme, lone)) {
      if ("header" == at.first && contains(own, at.second)) return true;
    }
    return false;
  };

  // A client with auth switched off sends no credential, and is marked
  // before its set is read.
  bool marked = off;
  std::vector<Value> lacking;
  std::string feature;
  for (const Value& scheme : schemes) {
    if (off) {
      if (!ownCarries(scheme)) lacking.push_back(scheme);
      continue;
    }
    if (ownCarries(scheme)) {
      marked = true;
      continue;
    }

    // The hmac feature writes the signature on each attempt, after this step.
    if ("hmac" == text(scheme, "kind")) {
      if (!is_true(featureOption(ctx, "hmac", "active"))) {
        marked = true;
        lacking.push_back(scheme);
        if (feature.empty()) feature = "hmac";
      }
      continue;
    }

    marked = true;
    Placement at = placement(ctx, scheme, lone);
    std::string cred = credential(ctx, scheme);
    if (cred.empty()) {
      lacking.push_back(scheme);
      // A token is bought by the secrets feature where the caller holds none.
      if (feature.empty() && "secrets" == text(scheme, "feature")) feature = "secrets";
    } else {
      // A raw credential (empty prefix, e.g. an apiKey scheme) goes in as-is;
      // only a non-empty prefix (Bearer/Basic/OAuth) is space-joined.
      place(spec, at.where, at.name,
            Value("header" == at.where && !at.prefix.empty() ? at.prefix + " " + cred : cred));
    }
  }

  if (marked) {
    credentialMark(ctx, set, lacking, carried, feature);
  }
  return spec;
}
` + tail
}


export {
  PrepareAuth
}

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


import { ownNames } from './utility_cpp'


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

  const own = { replace: ownNames(model) }

  Folder({ name: 'utility' }, () => {
    File({ name: 'prepare_auth.' + target.ext }, () => {
      Content(own, HEADER)
    })
    File({ name: 'prepare_auth.cpp' }, () => {
      Content(own, render({ suppressed: authFact.suppressed, wheres, basic }))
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

#include <string>
#include <utility>
#include <vector>

#include "clean.hpp"
#include "option.hpp"
#include "prepare_headers.hpp"
#include "../core/sdk.hpp"

namespace sdk {
namespace util {

namespace {

// Where a scheme sends its credential, and under what name.
struct Placement {
  std::string where;
  std::string name;
  std::string prefix;
};

std::string text(const Value& val, const std::string& key) {
  Value found = getp(val, key);
  return found.is_string() ? found.as_string() : "";
}

std::vector<Value> listOf(const Value& val, const std::string& key) {
  Value found = getp(val, key);
  return found.is_list() ? *found.as_list() : std::vector<Value>{};
}

// A set of one scheme takes the client's auth.name and auth.prefix options,
// beneath which make-options sets the scheme's own.
Placement placement(const CtxPtr& ctx, const Value& scheme, bool lone) {
  Value auth = getp(scheme, "auth");
  std::string where = text(auth, "in");
  if (where.empty()) where = "header";
  Value asked = lone ? option(ctx, OPTION("auth.name")) : Value::undef();
  Value prefix = lone ? option(ctx, OPTION("auth.prefix")) : getp(auth, "prefix");
  std::string name = asked.is_string() && !asked.as_string().empty() ? asked.as_string() : text(auth, "name");
  return {where, "header" == where ? headerLower(name) : name, prefix.is_string() ? prefix.as_string() : ""};
}

// Sets the credential where its scheme places it.
void place(const SpecPtr& spec, const Placement& at, const std::string& value) {
${query ? `  if ("query" == at.where) {
    map_put(spec->query, at.name, Value(value));
    return;
  }
` : ''}${cookie ? `  // A cookie has no header of its own: its pair sits in the cookie header.
  if ("cookie" == at.where) {
    std::vector<std::string> cookies = sentCookies(spec->headers, {at.name});
    cookies.push_back(at.name + "=" + value);
    setCookies(spec->headers, cookies);
    return;
  }
` : ''}  dropHeaders(spec->headers, {at.name});
  map_put(spec->headers, at.name, Value(value));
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

// Whether one of these names is one the scheme sends under.
bool carries(const CtxPtr& ctx, const Value& scheme, bool lone, const std::vector<std::string>& names) {
  for (const auto& name : schemeNames(ctx, {scheme}, lone)) {
    if (holds(names, name)) return true;
  }
  return false;
}

// Whether the set's credential went onto this request, kept on the call's
// context for the error a 401 or 403 becomes, with the feature it needed and
// lacked. A scheme this step did not place counts as sent where what the
// caller set carries it, and with every one so carried there is no mark. None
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
    if (!carries(ctx, scheme, lone, carried)) missing.push_back(scheme);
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
    if (holds(theirs, need) && (!value.is_string() || value.as_string().empty())) {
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
  std::vector<std::string> own = ownNames(ctx);

  // A client with auth switched off sends no credential, and is marked
  // before its set is read.
  bool marked = off;
  bool signing = false;
  std::vector<std::pair<Placement, std::string>> sends;
  std::vector<Value> lacking;
  std::string feature;
  for (const Value& scheme : schemes) {
    // What a call passes itself under the scheme's name is its credential.
    bool owned = carries(ctx, scheme, lone, own);
    if (off) {
      if (!owned) lacking.push_back(scheme);
      continue;
    }

    // The hmac feature writes the signature on each attempt, after this step.
    bool signs = "hmac" == text(scheme, "kind");
    if (signs && is_true(featureOption(ctx, "hmac", "active"))) {
      signing = true;
      continue;
    }

    marked = true;
    if (owned) continue;
    std::string cred = signs ? "" : credential(ctx, scheme);
    if (cred.empty()) {
      lacking.push_back(scheme);
      // A token is refreshed by the secrets feature where the caller holds none.
      if (feature.empty()) feature = signs ? "hmac" : "secrets" == text(scheme, "feature") ? "secrets" : "";
      continue;
    }
    // A raw credential (empty prefix, e.g. an apiKey scheme) goes in as-is;
    // only a non-empty prefix (Bearer/Basic/OAuth) is space-joined.
    Placement at = placement(ctx, scheme, lone);
    sends.push_back({at, "header" == at.where && !at.prefix.empty() ? at.prefix + " " + cred : cred});
  }

  if (signing || !sends.empty()) {
    for (const auto& name : dropCaller(ctx, spec->headers, own, lacking)) map_remove(spec->query, name);
  }
  // What the caller set carries, read before the credentials go in.
  registerCaller(ctx, own);
  std::vector<std::string> carried = sentNames(ctx);
  for (const auto& send : sends) place(spec, send.first, send.second);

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

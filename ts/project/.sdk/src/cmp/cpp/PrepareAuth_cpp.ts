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

  const active = !authFact.suppressed
  const where = authFact.in
  const name = authFact.name
  const prefix = authFact.prefix
  // A scheme the caller may choose instead of the primary needs its branch too.
  const schemes = fact(model.main[KIT], 'schemes')
  const basic = authFact.basic || schemes.some((s: any) => 'basic' === s.kind)
  const signed = schemes.some((s: any) => 'hmac' === s.kind)

  Folder({ name: 'utility' }, () => {
    File({ name: 'prepare_auth.' + target.ext }, () => {
      Content(HEADER)
    })
    File({ name: 'prepare_auth.cpp' }, () => {
      Content(render({ active, where, name, prefix, basic, signed }))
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
  active: boolean
  where: string
  name: string
  prefix: string
  basic: boolean
  signed: boolean
}


function render(spec: AuthSpec): string {
  const bag = bagName(spec.where)

  // HTTP Basic is header-only by definition: the scheme is
  // `Authorization: Basic base64(user:pass)`. It cannot be expressed as a
  // query parameter or a cookie, so the branch is emitted only where it can
  // mean something.
  const withBasic = spec.basic && 'header' === spec.where

  const own = 'header' === spec.where && spec.active
  const cookie = 'cookie' === spec.where && spec.active

  const head = NOTE + `
#include "prepare_auth.hpp"

${own ? `#include <algorithm>
` : ''}#include <string>
${own || cookie ? `#include <vector>
` : ''}
${own ? `#include "clean.hpp"
` : ''}#include "option.hpp"
${own ? `#include "param.hpp"
` : ''}${cookie ? `#include "prepare_headers.hpp"
` : ''}#include "../core/sdk.hpp"

namespace sdk {
namespace util {
`

  const tail = `
}  // namespace util
}  // namespace sdk
`

  // AUTH SUPPRESSED, as the auth fact says. The SDK gets a prepareAuth that is honest
  // about it rather than one that erases a header nobody set. The spec
  // guard stays, because makeSpec calls this unconditionally and the rest
  // of the pipeline relies on the SpecPtr coming back.
  if (!spec.active) {
    return head + `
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

  const helpers = markHelper(own ? credLiteral(spec.where, spec.name) : null) + (own ? ownHelper() : '') +
    (cookie ? cookieHelper() : '')


  const preamble = `SpecPtr prepareAuth(CtxPtr ctx) {
  SpecPtr spec = ctx->spec;
  if (!spec) throw ctx->makeError("auth_no_spec", "Expected context spec property to be defined.");

  static const std::string CRED_NAME = ${cppstr(credLiteral(spec.where, spec.name))};

  Value ${bag} = spec->${bag};
${'header' !== spec.where ? '' : `
  // A call passing the credential header as an argument its operation
  // declares, or in its own headers, sends that value, under the declared
  // or the run-time name.
  std::string declared = as_str(option(ctx, OPTION("auth.name")));
  std::transform(declared.begin(), declared.end(), declared.begin(),
    [](char c) { return ('A' <= c && c <= 'Z') ? static_cast<char>(c - 'A' + 'a') : c; });
  if (callCredential(ctx, CRED_NAME, declared.empty() ? CRED_NAME : declared)) {
    credentialMark(ctx, true);
    return spec;
  }
`}
  // A client with auth switched off sends no credential.
  Value active = option(ctx, OPTION("auth.active"));
  if (active.is_bool() && !active.as_bool()) {
${clear(spec.where, 'CRED_NAME', 4)}    credentialMark(ctx, false);
    return spec;
  }

  Value scheme = authScheme(ctx);
${!spec.signed ? '' : `
  // A signing scheme places no credential: the hmac feature signs each attempt.
  if ("hmac" == as_str(getp(scheme, "kind"))) {
${clear(spec.where, 'CRED_NAME', 4)}    return spec;
  }
`}
  // The client's auth.name option, when set, replaces the name the API declares.
  std::string name = as_str(option(ctx, OPTION("auth.name")));
  if (name.empty()) {
    name = CRED_NAME;
  }${'header' === spec.where ? ` else {
    // ASCII rules, as a field name is ASCII: std::tolower follows the C locale.
    std::transform(name.begin(), name.end(), name.begin(),
      [](char c) { return ('A' <= c && c <= 'Z') ? static_cast<char>(c - 'A' + 'a') : c; });
  }` : `

  // A credential left under the declared name would travel beside the renamed one.
  if (name != CRED_NAME) {
${clear(spec.where, 'CRED_NAME', 4)}  }`}

  Value cred = slotOption(ctx, scheme);
  bool skip = is_nullish(cred) || (cred.is_string() && cred.as_string().empty());
`

  const basicBlock = !withBasic ? '' : `
  // HTTP Basic joins the user and the password, base64-encoded. The password
  // may be empty (RFC 7617): Lob, for one, documents the key as the user with
  // a blank password (\`curl -u key:\`).
  if ("basic" == as_str(getp(scheme, "kind"))) {
    Value secret = slotOption(ctx, scheme, "pass");

    if (!skip) {
      std::string authPrefix = as_str(option(ctx, OPTION("auth.prefix")));
      std::string b64 = cleanBase64(
        (cred.is_string() ? cred.as_string() : "") + ":" +
        (secret.is_string() ? secret.as_string() : ""));
      // The joined, encoded pair is a wire form neither credential's own
      // registration covers.
      ctx->utility->cleanAdd(ctx, Value(b64));
      unspell(headers, CRED_NAME, name);
      if (authPrefix.empty()) {
        map_put(headers, name, Value(b64));
      } else {
        map_put(headers, name, Value(authPrefix + " " + b64));
      }
    }

    credentialMark(ctx, !skip);
    return spec;
  }
`

  const privates = '' === helpers ? '' :
    '\nnamespace {\n\n' + helpers + '}  // namespace\n'

  return head + privates + '\n' + preamble + basicBlock + ('header' === spec.where ? `
  if (!skip) {
${place(spec.where)}
  }
` : `
  if (skip) {
${clear(spec.where, 'name', 4)}  } else {
${place(spec.where)}
  }
`) + `
  credentialMark(ctx, !skip);
  return spec;
}
` + tail
}


// A query or cookie scheme names no header of its own, so passes no name.
function markHelper(header: string | null): string {
  return (null == header ? '' : `// A header the caller set under the scheme's name, in any case, goes out
// where no credential is placed, and is replaced where one is.
bool ownSpelled(const CtxPtr& ctx, const Value& headers) {
  auto fold = [](std::string s) {
    for (auto& c : s) c = ('A' <= c && c <= 'Z') ? static_cast<char>(c - 'A' + 'a') : c;
    return s;
  };
  std::string declared = fold(as_str(option(ctx, OPTION("auth.name"))));
  if (!headers.is_map()) return false;
  for (const auto& kv : *headers.as_map()) {
    std::string key = fold(kv.first);
    if (key == ${cppstr(header)} || (!declared.empty() && key == declared)) return true;
  }
  return false;
}

`) + `// Whether a credential went onto this request under the scheme's name, kept on
// the call's context for the error a 401 or 403 becomes. None where the secrets
// feature places the credential, later and perhaps on another thread.
void credentialMark(CtxPtr ctx, bool sent) {
  if (secretsActive(ctx)) {
    return;
  }
` + (null == header ? '' : `  if (!sent && ctx->spec && ownSpelled(ctx, ctx->spec->headers)) {
    return;
  }
`) + `  if (sent) {
    ctx->out.extra["credential"] = vmap({{"sent", Value(true)}});
    return;
  }
  Value needs = getp(authScheme(ctx), "needs");
  if (!needs.is_list()) needs = getp(ctx->config, "needs");
  Value listed = needs.is_list() ? Value(std::make_shared<List>(*needs.as_list())) : vlist();
  auto unset = std::make_shared<List>();
  for (const auto& need : *listed.as_list()) {
    Value value = optionAt(ctx, as_str(need));
    if (!value.is_string() || value.as_string().empty()) unset->push_back(need);
  }
  Value active = option(ctx, OPTION("auth.active"));
  ctx->out.extra["credential"] = vmap({
    {"sent", Value(false)},
    {"off", Value(active.is_bool() && !active.as_bool())},
    {"needs", listed},
    {"unset", Value(unset)},
  });
}

`
}


function ownHelper(): string {
  return `// Whether the call passes a value under either lower-cased name, for a header
// argument its point declares or in its own headers, registering each such
// value: a redirect to another origin drops what the registry knows.
bool callCredential(CtxPtr ctx, const std::string& a, const std::string& b) {
  auto fold = [](std::string s) {
    for (auto& c : s) c = ('A' <= c && c <= 'Z') ? static_cast<char>(c - 'A' + 'a') : c;
    return s;
  };
  std::vector<Value> own;
  for (const auto& arg : callArgs(ctx, "header")) {
    std::string wire = fold(arg.wire);
    if (!is_nullish(arg.val) && (wire == a || wire == b)) own.push_back(arg.val);
  }
  Value call = ctx->ctrl ? ctx->ctrl->headers : Value::undef();
  if (call.is_map()) {
    for (const auto& kv : *call.as_map()) {
      std::string key = fold(kv.first);
      if (!is_nullish(kv.second) && (key == a || key == b)) own.push_back(kv.second);
    }
  }
  for (const auto& val : own) cleanAdd(ctx, Value(Struct::stringify(val)));
  return !own.empty();
}

// The credential placed replaces the caller's header under either name,
// whatever its case, so the request carries one spelling.
void unspell(const Value& headers, const std::string& cred, const std::string& name) {
  if (!headers.is_map()) return;
  std::vector<std::string> spelled;
  for (const auto& kv : *headers.as_map()) {
    std::string key = kv.first;
    for (auto& c : key) c = ('A' <= c && c <= 'Z') ? static_cast<char>(c - 'A' + 'a') : c;
    if (kv.first != name && (key == cred || key == name)) spelled.push_back(kv.first);
  }
  for (const auto& key : spelled) map_remove(headers, key);
}

`
}


function cookieHelper(): string {
  return `// The cookie header without the named pair, then with it again when a value
// is given; every other cookie is left in place.
void cookieSet(const Value& headers, const std::string& name, const Value& value) {
  std::vector<std::string> kept = cookieKeep(as_str(getp(headers, "cookie")), {name});
  if (!is_nullish(value)) kept.push_back(name + "=" + as_str(value));
  if (kept.empty()) {
    map_remove(headers, "cookie");
    return;
  }
  std::string joined;
  for (const auto& piece : kept) joined += (joined.empty() ? "" : "; ") + piece;
  map_put(headers, "cookie", Value(joined));
}

`
}


function credLiteral(where: string, name: string): string {
  return 'header' === where ? String(name).toLowerCase() : String(name)
}


function bagName(where: string): string {
  return 'query' === where ? 'query' : 'headers'
}


// A header under the scheme's name is the caller's, and goes out.
function clear(where: string, name: string, indent: number): string {
  const pad = ' '.repeat(indent)

  if ('cookie' === where) {
    return `${pad}cookieSet(headers, ${name}, Value::undef());\n`
  }

  return 'header' === where ? '' : `${pad}map_remove(${bagName(where)}, ${name});\n`
}


function place(where: string): string {
  if ('query' === where) {
    return `    map_put(query, name, Value(cred.is_string() ? cred.as_string() : ""));`
  }

  if ('cookie' === where) {
    return `    cookieSet(headers, name, Value(cred.is_string() ? cred.as_string() : ""));`
  }

  return `    std::string authPrefix = as_str(option(ctx, OPTION("auth.prefix")));
    std::string credVal = cred.is_string() ? cred.as_string() : "";
${'header' === where ? `    unspell(headers, CRED_NAME, name);
` : ''}    // A raw credential (empty prefix, e.g. an apiKey scheme) must go in
    // as-is; only a non-empty prefix (Bearer/Basic/OAuth) is space-joined.
    if (authPrefix.empty()) {
      map_put(headers, name, Value(credVal));
    } else {
      map_put(headers, name, Value(authPrefix + " " + credVal));
    }`
}


function cppstr(s: string): string {
  return '"' + String(s).replace(/\\/g, '\\\\').replace(/"/g, '\\"') + '"'
}


export {
  PrepareAuth
}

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
${cookie ? `#include <vector>
` : ''}
${own ? `#include "clean.hpp"
` : ''}#include "make_options.hpp"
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
  static const std::string NOT_FOUND = "__NOTFOUND__";

  Value ${bag} = spec->${bag};
  Value options = ctx->client->optionsMap();
${'header' !== spec.where ? '' : `
  // A call passing the credential header as an argument its operation
  // declares sends that value, under the declared or the run-time name.
  std::string declared = as_str(Struct::getpath(options, {"auth", "name"}));
  std::transform(declared.begin(), declared.end(), declared.begin(),
    [](char c) { return ('A' <= c && c <= 'Z') ? static_cast<char>(c - 'A' + 'a') : c; });
  if (callCredential(ctx, CRED_NAME, declared.empty() ? CRED_NAME : declared)) {
    credentialMark(ctx, options, true);
    return spec;
  }
`}
  // Public APIs that need no auth omit the options.auth block entirely, and
  // \`auth: null\` is the documented way to suppress a credential outright.
  if (is_nullish(getp(options, "auth"))) {
${clear(spec.where, 'CRED_NAME', 4)}
    credentialMark(ctx, options, false);
    return spec;
  }
${!spec.signed ? '' : `
  // A signing scheme places no credential: the hmac feature signs each attempt.
  if ("hmac" == as_str(Struct::getpath(options, {"__derived__", "scheme", "kind"}))) {
${clear(spec.where, 'CRED_NAME', 4)}
    return spec;
  }
`}
  // The client's auth.name option, when set, replaces the name the API declares.
  std::string name = as_str(Struct::getpath(options, {"auth", "name"}));
  if (name.empty()) {
    name = CRED_NAME;
  }${'header' === spec.where ? ` else {
    // ASCII rules, as a field name is ASCII: std::tolower follows the C locale.
    std::transform(name.begin(), name.end(), name.begin(),
      [](char c) { return ('A' <= c && c <= 'Z') ? static_cast<char>(c - 'A' + 'a') : c; });
  }` : ''}

  // A credential left under the declared name would travel beside the renamed one.
  if (name != CRED_NAME) {
${clear(spec.where, 'CRED_NAME', 4)}
  }

  Value apikey = getp(options, "apikey", Value(NOT_FOUND));

  bool skip = false;
  if (is_nullish(apikey)) {
    skip = true;
  } else if (apikey.is_string() && (apikey.as_string() == NOT_FOUND || apikey.as_string().empty())) {
    skip = true;
  }
`

  const basicBlock = !withBasic ? '' : `
  // True HTTP Basic Auth joins the two credentials, base64-encoded - a single
  // token in the header (the branch below) can never authenticate against
  // an API that actually checks \`Authorization: Basic base64(user:pass)\`.
  // The password may be empty (RFC 7617): Lob, for one, documents the key as
  // the user with a blank password (\`curl -u key:\`).
  if (is_true(Struct::getpath(options, {"auth", "basic"}))) {
    Value secret = getp(options, "secret", Value(NOT_FOUND));

    bool noSecret = false;
    if (is_nullish(secret)) {
      noSecret = true;
    } else if (secret.is_string() && (secret.as_string() == NOT_FOUND || secret.as_string().empty())) {
      noSecret = true;
    }

    if (skip) {
${clear(spec.where, 'name', 6)}
    } else {
      std::string authPrefix = as_str(Struct::getpath(options, {"auth", "prefix"}));
      std::string b64 = cleanBase64(
        (apikey.is_string() ? apikey.as_string() : "") + ":" +
        (!noSecret && secret.is_string() ? secret.as_string() : ""));
      // The joined, encoded pair is a wire form neither credential's own
      // registration covers.
      ctx->utility->cleanAdd(ctx, Value(b64));
      if (authPrefix.empty()) {
        map_put(headers, name, Value(b64));
      } else {
        map_put(headers, name, Value(authPrefix + " " + b64));
      }
    }

    credentialMark(ctx, options, !skip);
    return spec;
  }
`

  const privates = '' === helpers ? '' :
    '\nnamespace {\n\n' + helpers + '}  // namespace\n'

  return head + privates + '\n' + preamble + basicBlock + `
  if (skip) {
${clear(spec.where, 'name', 4)}
  } else {
${place(spec.where)}
  }

  credentialMark(ctx, options, !skip);
  return spec;
}
` + tail
}


// A query or cookie scheme names no header of its own, so passes no name.
function markHelper(header: string | null): string {
  return (null == header ? '' : `// A header the caller set under the scheme's name in another case is not
// cleared, and goes out.
bool ownSpelled(const Value& headers, const Value& options) {
  auto fold = [](std::string s) {
    for (auto& c : s) c = ('A' <= c && c <= 'Z') ? static_cast<char>(c - 'A' + 'a') : c;
    return s;
  };
  std::string declared = fold(as_str(Struct::getpath(options, {"auth", "name"})));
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
void credentialMark(CtxPtr ctx, const Value& options, bool sent) {
  if (secretsActive(options)) {
    return;
  }
` + (null == header ? '' : `  if (!sent && ctx->spec && ownSpelled(ctx->spec->headers, options)) {
    return;
  }
`) + `  if (sent) {
    ctx->out.extra["credential"] = vmap({{"sent", Value(true)}});
    return;
  }
  Value needs = Struct::getpath(options, {"__derived__", "scheme", "needs"});
  if (!needs.is_list()) needs = getp(ctx->config, "needs");
  Value listed = needs.is_list() ? Value(std::make_shared<List>(*needs.as_list())) : vlist();
  auto unset = std::make_shared<List>();
  for (const auto& need : *listed.as_list()) {
    Value value = getp(options, need);
    if (!value.is_string() || value.as_string().empty()) unset->push_back(need);
  }
  ctx->out.extra["credential"] = vmap({
    {"sent", Value(false)},
    {"off", Value(is_nullish(getp(options, "auth")))},
    {"needs", listed},
    {"unset", Value(unset)},
  });
}

`
}


function ownHelper(): string {
  return `// Whether the call passes a value for a header argument its point declares
// under either lower-cased name, registering each such value: a redirect to
// another origin drops what the registry knows.
bool callCredential(CtxPtr ctx, const std::string& a, const std::string& b) {
  bool own = false;
  for (const auto& arg : callArgs(ctx, "header")) {
    if (is_nullish(arg.val)) continue;
    std::string wire = arg.wire;
    for (auto& c : wire) c = ('A' <= c && c <= 'Z') ? static_cast<char>(c - 'A' + 'a') : c;
    if (wire != a && wire != b) continue;
    cleanAdd(ctx, Value(Struct::stringify(arg.val)));
    own = true;
  }
  return own;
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


function clear(where: string, name: string, indent: number): string {
  const pad = ' '.repeat(indent)

  if ('cookie' === where) {
    return `${pad}cookieSet(headers, ${name}, Value::undef());`
  }

  return `${pad}map_remove(${bagName(where)}, ${name});`
}


function place(where: string): string {
  if ('query' === where) {
    return `    map_put(query, name, Value(apikey.is_string() ? apikey.as_string() : ""));`
  }

  if ('cookie' === where) {
    return `    cookieSet(headers, name, Value(apikey.is_string() ? apikey.as_string() : ""));`
  }

  return `    std::string authPrefix = as_str(Struct::getpath(options, {"auth", "prefix"}));
    std::string apikeyVal = apikey.is_string() ? apikey.as_string() : "";
    // A raw credential (empty prefix, e.g. an apiKey scheme) must go in
    // as-is; only a non-empty prefix (Bearer/Basic/OAuth) is space-joined.
    if (authPrefix.empty()) {
      map_put(headers, name, Value(apikeyVal));
    } else {
      map_put(headers, name, Value(authPrefix + " " + apikeyVal));
    }`
}


function cppstr(s: string): string {
  return '"' + String(s).replace(/\\/g, '\\\\').replace(/"/g, '\\"') + '"'
}


export {
  PrepareAuth
}

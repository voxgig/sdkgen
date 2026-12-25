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


import { swiftTargetDir } from './utility_swift'


const PrepareAuth = cmp(async function PrepareAuth(props: any) {
  const { target } = props
  const { model } = props.ctx$
  const authFact = fact(model.main[KIT], 'auth')

  // Every scheme a set names is placed as its entry says, so each placement
  // one of them uses needs its code. A project's auth alone is the primary's.
  const placed = fact(model.main[KIT], 'schemes').filter((s: any) => 'hmac' !== s.kind)
  const wheres = [...new Set([authFact.in, ...placed.map((s: any) => s.in)])]
  const basic = (authFact.basic && 'header' === authFact.in) ||
    placed.some((s: any) => 'basic' === s.kind && 'header' === s.in)

  Folder({ name: 'Sources' }, () => {
    Folder({ name: swiftTargetDir(model) }, () => {
      Folder({ name: 'utility' }, () => {
        File({ name: 'PrepareAuth.' + target.ext }, () => {
          Content(render({
            Name: model.const.Name,
            suppressed: authFact.suppressed,
            wheres,
            basic,
          }))
        })
      })
    })
  })
})


type AuthSpec = {
  Name: string
  suppressed: boolean
  wheres: string[]
  basic: boolean
}


function render(spec: AuthSpec): string {
  const header = spec.wheres.includes('header')
  const query = spec.wheres.includes('query')
  const cookie = spec.wheres.includes('cookie')

  const head = `// ${spec.Name} SDK utility: prepareAuth - place the API credential.
//
// GENERATED, not templated: WHERE each credential goes - header, query or
// cookie, and under what name - is a fact about THIS API, and tm/ can only
// hold one answer. Extracted from utility/Prepare.swift, which keeps the
// seven prepare* functions that do not depend on the model. Bound by
// utility/Register.swift (\`u.prepareAuth = prepareAuthUtil\`) exactly as
// before: same module, same internal symbol, no import needed.
//
// See cmp/swift/PrepareAuth_swift.ts.

import Foundation
`

  if (spec.suppressed) {
    return head + `
// This SDK is configured with authentication OFF, so there is no
// credential to place. The function stays in the pipeline because Register
// binds it unconditionally and makeSpec calls it on every request.
func prepareAuthUtil(_ ctx: Context) throws -> Spec {
  guard let spec = ctx.spec else {
    throw ctx.makeError("auth_no_spec", "Expected context spec property to be defined.")
  }

  return spec
}
`
  }

  return head + (cookie ? `
private let cookieHeader = "cookie"
` : '') + `
// Where a credential goes is \`at\`: \`where\` is a keyword here.
private struct AuthPlacement {
  let at: String
  let declared: String
  let name: String
  let prefix: String
}

private struct AuthName {
  let at: String
  let name: String
}

// Where a scheme sends its credential, and under what name. A set of one
// scheme takes the client's auth.name and auth.prefix options, beneath which
// make-options sets the scheme's own.
private func placement(_ ctx: Context, _ scheme: VMap?, _ lone: Bool) -> AuthPlacement {
  let auth = gp(scheme, "auth")
  let at = gp(auth, "in").asString ?? "header"
  let fold = { (name: String) -> String in "header" == at ? name.lowercased() : name }
  let declared = fold(gp(auth, "name").asString ?? "")
  let asked: Value = lone ? option(ctx, OPTION["auth.name"]) : .noval
  let prefix: Value = lone ? option(ctx, OPTION["auth.prefix"]) : gp(auth, "prefix")
  let name = (asked.asString ?? "").isEmpty ? declared : fold(asked.asString ?? "")
  return AuthPlacement(at: at, declared: declared, name: name, prefix: prefix.asString ?? "")
}

// The names a scheme's credential may sit under: the declared one and the
// client's own; a signature's header, which the hmac feature writes.
private func authNames(_ ctx: Context, _ scheme: VMap?, _ lone: Bool) -> [AuthName] {
  if "hmac" == gp(scheme, "kind").asString {
    guard let name = gpath(scheme, "hmac", "header").asString, !name.isEmpty else { return [] }
    return [AuthName(at: "header", name: name.lowercased())]
  }
  let placed = placement(ctx, scheme, lone)
  return [AuthName(at: placed.at, name: placed.declared), AuthName(at: placed.at, name: placed.name)]
}

// Sets the credential under a name, or with none removes it.
private func authPlace(_ spec: Spec, _ at: String, _ name: String, _ value: String?) {
` + (query ? `  if "query" == at {
    if let value = value {
      spec.query.entries[name] = .string(value)
    } else {
      spec.query.entries.removeValue(forKey: name)
    }
    return
  }
` : '') + (cookie ? `  // A cookie has no header of its own: its pair sits in the cookie header.
  // NO PREFIX IN A COOKIE: it carries a bare \`name=value\` pair.
  if "cookie" == at {
    var kept = spec.headers.entries[cookieHeader]?.asString.map { cookieKeep($0, [name]) } ?? []
    if let value = value {
      kept.append(name + "=" + value)
    }
    if kept.isEmpty {
      spec.headers.entries.removeValue(forKey: cookieHeader)
    } else {
      spec.headers.entries[cookieHeader] = .string(kept.joined(separator: "; "))
    }
    return
  }
` : '') + `  if let value = value {
    spec.headers.entries[name] = .string(value)
  } else {
    spec.headers.entries.removeValue(forKey: name)
  }
}

// What a scheme sends, from the option of its record. Not the held value, as
// in ts: the secrets feature resolves at the transport, after this step, and
// places there what it holds.
private func schemeCredential(_ ctx: Context, _ scheme: VMap) -> String? {
` + (spec.basic ? `  // HTTP Basic joins the user and the password, base64-encoded. The password
  // may be empty (RFC 7617): Lob, for one, documents the key as the user with
  // a blank password (\`curl -u key:\`).
  if "basic" == gp(scheme, "kind").asString {
    guard let user = slotOption(ctx, scheme, "user").asString, !user.isEmpty else {
      return nil
    }
    let pass = slotOption(ctx, scheme, "pass").asString ?? ""
    let b64 = Data((user + ":" + pass).utf8).base64EncodedString()
    // The joined, encoded pair is a wire form neither credential's own
    // registration covers.
    ctx.utility!.cleanAdd(ctx, .string(b64))
    return b64
  }
` : '') + `  return slotOption(ctx, scheme).asString
}
` + (header ? `
// The header names of a set's schemes, declared and the client's own.
private func authHeaderNames(_ ctx: Context, _ schemes: [VMap]) -> [String] {
  schemes.flatMap { authNames(ctx, $0, 1 == schemes.count) }.filter { "header" == $0.at }.map { $0.name }
}

// A call's own header under a scheme's name is the caller's credential: each
// is registered, since a redirect to another origin drops what the registry knows.
private func ownHeaders(_ ctx: Context, _ schemes: [VMap]) -> [String] {
  let named = authHeaderNames(ctx, schemes)
  var own: [String] = []
  func keep(_ name: String, _ val: Value) {
    if !isNil(val) && named.contains(name) {
      own.append(name)
      ctx.utility!.cleanAdd(ctx, .string(stringify(val)))
    }
  }
  for arg in callArgs(ctx, "header") {
    keep(arg.wire.lowercased(), arg.val)
  }
  for (key, val) in ctx.ctrl.headers?.entries ?? [:] {
    keep(key.lowercased(), val)
  }
  return own
}

// The header names the request carries before this step places a credential:
// a caller's header under a scheme's name in another case is not cleared, and
// goes out.
private func carriedHeaders(_ ctx: Context) -> [String] {
  (ctx.spec?.headers.entries.keys ?? []).map { $0.lowercased() }
}
` : '') + `
// Whether the set's credential went onto this request, kept on the call's
// context for the error a 401 or 403 becomes, with the feature it needed and
// lacked. A scheme this step did not place counts as sent where the caller's
// own header carries it, and with every one so carried there is no mark. None
// where the secrets or station feature places the credential, later and
// perhaps on another thread.
private func credentialMark(_ ctx: Context, _ set: VMap?, _ lacking: [VMap], _ carried: [String],
                            _ feature: String?) {
  if secretsActive(ctx) {
    return
  }
  let lone = 1 == setSchemes(set).count
  let missing = lacking.filter { scheme in
    !authNames(ctx, scheme, lone).contains(where: { "header" == $0.at && carried.contains($0.name) })
  }
  if missing.isEmpty {
    if lacking.isEmpty {
      ctx.out["credential"] = VMap([("sent", .bool(true))])
    }
    return
  }
  let needs = (gp(set, "option").asList?.items ?? []).compactMap { $0.asString }.map { optionPath($0) }
  let theirs = missing.flatMap { scheme in
    (gp(scheme, "slot").asMap?.entries.values ?? []).compactMap { $0.asString }.map { optionPath($0) }
  }
  let unset = needs.filter { need in
    theirs.contains(need) && (optionAt(ctx, need).asString ?? "").isEmpty
  }
  let mark = VMap([
    ("sent", .bool(false)),
    ("off", .bool(option(ctx, OPTION["auth.active"]) == .bool(false))),
    ("needs", .list(VList(needs.map { Value.string($0) }))),
    ("unset", .list(VList(unset.map { Value.string($0) }))),
  ])
  if let feature = feature {
    mark.entries["feature"] = .string(feature)
  }
  ctx.out["credential"] = mark
}

func prepareAuthUtil(_ ctx: Context) throws -> Spec {
  guard let spec = ctx.spec else {
    throw ctx.makeError("auth_no_spec", "Expected context spec property to be defined.")
  }

  let set = declaredSet(ctx)
  let schemes = setSchemes(set)
  let lone = 1 == schemes.count
  let off = option(ctx, OPTION["auth.active"]) == .bool(false)
  let own: [String] = ${header ? 'ownHeaders(ctx, schemes)' : '[]'}

  // Every name the API's first set and this set send under is this step's,
  // and what it does not send there goes: a credential left under one would
  // travel beside the set's.
  let first = setSchemes(gp(ctx.config, "sets").asList?.items.first?.asMap)
  for scheme in first + schemes {
    let mine = lone && schemes.contains(where: { $0 === scheme })
    for at in authNames(ctx, scheme, mine) where !("header" == at.at && own.contains(at.name)) {
      authPlace(spec, at.at, at.name, nil)
    }
  }

  let carried: [String] = ${header ? 'carriedHeaders(ctx)' : '[]'}
  // A call's own header under the scheme's name is its credential.
  func ownCarries(_ scheme: VMap) -> Bool {
    authNames(ctx, scheme, lone).contains(where: { "header" == $0.at && own.contains($0.name) })
  }

  // A client with auth switched off sends no credential, and is marked
  // before its set is read.
  var marked = off
  var lacking: [VMap] = off ? schemes.filter { !ownCarries($0) } : []
  var feature: String? = nil
  for scheme in off ? [] : schemes {
    if ownCarries(scheme) {
      marked = true
      continue
    }

    // The hmac feature writes the signature on each attempt, after this step.
    if "hmac" == gp(scheme, "kind").asString {
      if featureOption(ctx, "hmac", "active") != .bool(true) {
        marked = true
        lacking.append(scheme)
        feature = feature ?? "hmac"
      }
      continue
    }

    marked = true
    let placed = placement(ctx, scheme, lone)
    guard let cred = schemeCredential(ctx, scheme), !cred.isEmpty else {
      lacking.append(scheme)
      // A token is bought by the secrets feature where the caller holds none.
      if nil == feature && "secrets" == gp(scheme, "feature").asString {
        feature = "secrets"
      }
      continue
    }
    // A raw credential (empty prefix, e.g. an apiKey scheme) goes in as-is;
    // only a non-empty prefix (Bearer/Basic/OAuth) is space-joined. A query
    // or a cookie takes no prefix.
    authPlace(spec, placed.at, placed.name,
      "header" == placed.at && !placed.prefix.isEmpty ? placed.prefix + " " + cred : cred)
  }

  if marked {
    credentialMark(ctx, set, lacking, carried, feature)
  }
  return spec
}
`
}


export {
  PrepareAuth
}

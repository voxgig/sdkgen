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

  return head + `
// Where a credential goes is \`at\`: \`where\` is a keyword here.
private struct AuthPlacement {
  let at: String
  let name: String
  let prefix: String
}

// Where a scheme sends its credential, and under what name. A set of one
// scheme takes the client's auth.name and auth.prefix options, beneath which
// make-options sets the scheme's own.
private func placement(_ ctx: Context, _ scheme: VMap?, _ lone: Bool) -> AuthPlacement {
  let auth = gp(scheme, "auth")
  let at = gp(auth, "in").asString ?? "header"
  let asked: Value = lone ? option(ctx, OPTION["auth.name"]) : .noval
  let prefix: Value = lone ? option(ctx, OPTION["auth.prefix"]) : gp(auth, "prefix")
  let name = (asked.asString ?? "").isEmpty ? gp(auth, "name").asString ?? "" : asked.asString ?? ""
  return AuthPlacement(at: at, name: "header" == at ? name.lowercased() : name, prefix: prefix.asString ?? "")
}

// Sets the credential where its scheme places it.
private func authPlace(_ spec: Spec, _ to: AuthPlacement, _ value: String) {
` + (query ? `  if "query" == to.at {
    spec.query.entries[to.name] = .string(value)
    return
  }
` : '') + (cookie ? `  // A cookie has no header of its own: its pair sits in the cookie header.
  // NO PREFIX IN A COOKIE: it carries a bare \`name=value\` pair.
  if "cookie" == to.at {
    setCookies(spec.headers, sentCookies(spec.headers, [to.name]) + [to.name + "=" + value])
    return
  }
` : '') + `  dropHeaders(spec.headers, [to.name])
  spec.headers.entries[to.name] = .string(value)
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

// Whether one of these names is one the scheme sends under.
private func carries(_ ctx: Context, _ scheme: VMap, _ lone: Bool, _ names: [String]) -> Bool {
  schemeNames(ctx, [scheme], lone).contains { names.contains($0) }
}

// Whether the set's credential went onto this request, kept on the call's
// context for the error a 401 or 403 becomes, with the feature it needed and
// lacked. A scheme this step did not place counts as sent where what the
// caller set carries it, and with every one so carried there is no mark. None
// where the secrets or station feature places the credential, later and
// perhaps on another thread.
private func credentialMark(_ ctx: Context, _ set: VMap?, _ lacking: [VMap], _ carried: [String],
                            _ feature: String?) {
  if secretsActive(ctx) {
    return
  }
  let lone = 1 == setSchemes(set).count
  let missing = lacking.filter { !carries(ctx, $0, lone, carried) }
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
  let own = ownNames(ctx)

  // A client with auth switched off sends no credential, and is marked
  // before its set is read.
  var marked = off
  var signed = false
  var sends: [(placed: AuthPlacement, value: String)] = []
  var lacking: [VMap] = []
  var feature: String? = nil
  for scheme in schemes {
    // What a call passes itself under the scheme's name is its credential.
    let owned = carries(ctx, scheme, lone, own)
    if off {
      if !owned {
        lacking.append(scheme)
      }
      continue
    }

    // The hmac feature writes the signature on each attempt, after this step.
    let signs = "hmac" == gp(scheme, "kind").asString
    if signs && featureOption(ctx, "hmac", "active") == .bool(true) {
      signed = true
      continue
    }

    marked = true
    if owned {
      continue
    }
    let placed = placement(ctx, scheme, lone)
    guard !signs, let cred = schemeCredential(ctx, scheme), !cred.isEmpty else {
      lacking.append(scheme)
      // A token is refreshed by the secrets feature where the caller holds none.
      if nil == feature && (signs || "secrets" == gp(scheme, "feature").asString) {
        feature = signs ? "hmac" : "secrets"
      }
      continue
    }
    // A raw credential (empty prefix, e.g. an apiKey scheme) goes in as-is;
    // only a non-empty prefix (Bearer/Basic/OAuth) is space-joined. A query
    // or a cookie takes no prefix.
    sends.append((placed: placed,
      value: "header" == placed.at && !placed.prefix.isEmpty ? placed.prefix + " " + cred : cred))
  }

  if signed || !sends.isEmpty {
    for name in dropCaller(ctx, spec.headers, own, lacking) {
      spec.query.entries.removeValue(forKey: name)
    }
  }
  // What the caller set carries, read before the credentials go in.
  registerCaller(ctx, own)
  let carried = sentNames(ctx)
  for (placed, value) in sends {
    authPlace(spec, placed, value)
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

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
  const wheres = [...new Set([authFact.in, ...placed.map((s: any) => s.in)])]
  const basic = (authFact.basic && 'header' === authFact.in) ||
    placed.some((s: any) => 'basic' === s.kind && 'header' === s.in)

  Folder({ name: 'utility' }, () => {
    File({ name: 'PrepareAuthUtility.' + target.ext }, () => {
      Content(render({ suppressed: authFact.suppressed, wheres, basic }))
    })
  })
})


function render(spec: { suppressed: boolean, wheres: string[], basic: boolean }): string {
  const header = spec.wheres.includes('header')
  const query = spec.wheres.includes('query')
  const cookie = spec.wheres.includes('cookie')

  if (spec.suppressed) {
    return `
/** @typedef {InstanceType<typeof import('../types').Context>} Context */
/** @typedef {InstanceType<typeof import('../types').Spec>} Spec */


// This SDK is configured with authentication off, so there is no credential
// to place. The function stays in the pipeline because makeSpec calls it
// unconditionally.
/**
 * @param {Context} ctx
 * @returns {Spec | Error}
 */
function prepareAuth(ctx) {
  const spec = ctx.spec

  if (null == spec) {
    return ctx.error('auth_no_spec', 'Expected context spec property to be defined.')
  }

  return spec
}

module.exports = {
  prepareAuth
}
`
  }

  return `
/** @typedef {InstanceType<typeof import('../types').Context>} Context */
/** @typedef {InstanceType<typeof import('../types').Spec>} Spec */

const {
  OPTION, declaredSet, featureOption, heldOption, option, optionAt, secretsActive, slotId,
} = require('./OptionUtility')
` + (header ? `const { callArgs } = require('./ParamUtility')
` : '') + (cookie ? `const { cookieKeep } = require('./PrepareHeadersUtility')

const COOKIE_header = 'cookie'
` : '') + `
/** @typedef {{ where: string, declared: string, name: string, prefix: string }} Placement */


// Where a scheme sends its credential, and under what name. A set of one
// scheme takes the client's auth.name and auth.prefix options, beneath which
// make-options sets the scheme's own.
/**
 * @param {Context} ctx
 * @param {any} scheme
 * @param {boolean} lone
 * @returns {Placement}
 */
function placement(ctx, scheme, lone) {
  /** @type {string} */
  const where = scheme?.auth?.in ?? 'header'
  const fold = (/** @type {string} */ name) => 'header' === where ? name.toLowerCase() : name
  const declared = fold(String(scheme?.auth?.name ?? ''))
  const asked = lone ? option(ctx, OPTION['auth.name']) : undefined
  const prefix = lone ? option(ctx, OPTION['auth.prefix']) : scheme?.auth?.prefix
  return {
    where, declared,
    name: 'string' === typeof asked && '' !== asked ? fold(asked) : declared,
    prefix: 'string' === typeof prefix ? prefix : '',
  }
}


// The names a scheme's credential may sit under: the declared one and the
// client's own; a signature's header, which the hmac feature writes.
/**
 * @param {Context} ctx
 * @param {any} scheme
 * @param {boolean} lone
 * @returns {{ where: string, name: string }[]}
 */
function names(ctx, scheme, lone) {
  if ('hmac' === scheme?.kind) {
    const name = scheme.hmac?.header
    return 'string' === typeof name && '' !== name ? [{ where: 'header', name: name.toLowerCase() }] : []
  }
  const at = placement(ctx, scheme, lone)
  return [{ where: at.where, name: at.declared }, { where: at.where, name: at.name }]
}


// Sets the credential under a name, or with none removes it.
/**
 * @param {Context} ctx
 * @param {string} where
 * @param {string} name
 * @param {any} value
 */
function place(ctx, where, name, value) {
  const struct = ctx.utility.struct
  const spec = /** @type {any} */ (ctx.spec)
${query ? `
  if ('query' === where) {
    if (null == value) {
      struct.delprop(spec.query, name)
    }
    else {
      struct.setprop(spec.query, name, value)
    }
    return
  }
` : ''}${cookie ? `
  // A cookie has no header of its own: its pair sits in the cookie header.
  if ('cookie' === where) {
    const existing = struct.getprop(spec.headers, COOKIE_header, '')
    /** @type {string[]} */
    const kept = 'string' === typeof existing ? cookieKeep(existing, [name]) : []
    if (null != value) {
      kept.push(name + '=' + value)
    }
    if (0 === kept.length) {
      struct.delprop(spec.headers, COOKIE_header)
    }
    else {
      struct.setprop(spec.headers, COOKIE_header, kept.join('; '))
    }
    return
  }
` : ''}
  if (null == value) {
    struct.delprop(spec.headers, name)
  }
  else {
    struct.setprop(spec.headers, name, value)
  }
}


// What a scheme sends: the secrets feature's value for its record, else the option's.
/**
 * @param {Context} ctx
 * @param {any} scheme
 * @returns {any}
 */
function credential(ctx, scheme) {${spec.basic ? `
  // HTTP Basic joins the user and the password, base64-encoded. The password
  // may be empty (RFC 7617): Lob, for one, documents the key as the user with
  // a blank password (\`curl -u key:\`).
  if ('basic' === scheme.kind) {
    const user = heldOption(ctx, scheme.slot?.user)
    if (null == user || '' === user) {
      return undefined
    }
    const pass = heldOption(ctx, scheme.slot?.pass)
    const b64 = Buffer.from(user + ':' + (null == pass ? '' : pass)).toString('base64')
    // The joined, encoded pair is a wire form neither credential's own
    // registration covers.
    ctx.utility.cleanAdd(ctx, b64)
    return b64
  }
` : ''}
  return heldOption(ctx, slotId(scheme))
}

${header ? `
// The header names of a set's schemes, declared and the client's own.
/**
 * @param {Context} ctx
 * @param {any[]} schemes
 * @returns {string[]}
 */
function headerNames(ctx, schemes) {
  return schemes.flatMap((scheme) => names(ctx, scheme, 1 === schemes.length))
    .filter((at) => 'header' === at.where).map((at) => at.name)
}


// A call's own header under a scheme's name is the caller's credential: each
// is registered, since a redirect to another origin drops what the registry knows.
/**
 * @param {Context} ctx
 * @param {any[]} schemes
 * @returns {string[]}
 */
function ownHeaders(ctx, schemes) {
  const named = headerNames(ctx, schemes)
  /** @type {string[]} */
  const own = []
  const keep = (/** @type {string} */ name, /** @type {any} */ val) => {
    if (null != val && named.includes(name)) {
      own.push(name)
      ctx.utility.cleanAdd(ctx, ctx.utility.struct.stringify(val))
    }
  }
  for (const arg of callArgs(ctx, 'header')) keep(arg.wire.toLowerCase(), arg.val)
  const call = ctx.ctrl?.headers
  for (const key of Object.keys(call ?? {})) keep(key.toLowerCase(), call[key])
  return own
}


// The header names the request carries before this step places a credential:
// a caller's header under a scheme's name in another case is not cleared, and
// goes out.
/**
 * @param {Context} ctx
 * @returns {string[]}
 */
function carriedHeaders(ctx) {
  return Object.keys(ctx.spec?.headers ?? {}).map((key) => key.toLowerCase())
}
` : ''}

// Whether the set's credential went onto this request, kept on the call's
// context for the error a 401 or 403 becomes, with the feature it needed and
// lacked. A scheme this step did not place counts as sent where the caller's
// own header carries it, and with every one so carried there is no mark. None
// where the secrets or station feature places the credential, later and
// perhaps on another thread.
/**
 * @param {Context} ctx
 * @param {any} set
 * @param {any[]} lacking
 * @param {string[]} carried
 * @param {string} [feature]
 */
function credentialMark(ctx, set, lacking, carried, feature) {
  if (null == ctx.out || secretsActive(ctx)) {
    return
  }
  const lone = 1 === (Array.isArray(set?.scheme) ? set.scheme.length : 0)
  const missing = lacking.filter((scheme) => !names(ctx, scheme, lone)
    .some((at) => 'header' === at.where && carried.includes(at.name)))
  if (0 === missing.length) {
    if (0 === lacking.length) {
      ctx.out.credential = { sent: true }
    }
    return
  }
  const path = (/** @type {string} */ id) => OPTION[id]?.path ?? id
  /** @type {string[]} */
  const needs = (Array.isArray(set?.option) ? set.option : []).map(path)
  /** @type {string[]} */
  const theirs = missing.flatMap((scheme) => Object.values(scheme?.slot ?? {}).map(path))
  ctx.out.credential = {
    sent: false, off: false === option(ctx, OPTION['auth.active']), needs,
    unset: needs.filter((need) => theirs.includes(need) &&
      ('string' !== typeof optionAt(ctx, need) || '' === optionAt(ctx, need))),
    ...(null == feature ? {} : { feature }),
  }
}


/**
 * @param {Context} ctx
 * @returns {Spec | Error}
 */
function prepareAuth(ctx) {
  const spec = ctx.spec

  if (null == spec) {
    return ctx.error('auth_no_spec', 'Expected context spec property to be defined.')
  }

  const set = declaredSet(ctx)
  /** @type {any[]} */
  const schemes = Array.isArray(set?.scheme) ? set.scheme : []
  const lone = 1 === schemes.length
  const off = false === option(ctx, OPTION['auth.active'])
  /** @type {string[]} */
  const own = ${header ? 'ownHeaders(ctx, schemes)' : '[]'}

  // Every name the API's first set and this set send under is this step's,
  // and what it does not send there goes: a credential left under one would
  // travel beside the set's.
  for (const scheme of [...(ctx.config?.sets?.[0]?.scheme ?? []), ...schemes]) {
    for (const at of names(ctx, scheme, lone && schemes.includes(scheme))) {
      if (!('header' === at.where && own.includes(at.name))) {
        place(ctx, at.where, at.name, undefined)
      }
    }
  }

  /** @type {string[]} */
  const carried = ${header ? 'carriedHeaders(ctx)' : '[]'}
  // A call's own header under the scheme's name is its credential.
  const ownCarries = (/** @type {any} */ scheme) =>
    names(ctx, scheme, lone).some((at) => 'header' === at.where && own.includes(at.name))

  // A client with auth switched off sends no credential, and is marked
  // before its set is read.
  let marked = off
  /** @type {any[]} */
  const lacking = off ? schemes.filter((scheme) => !ownCarries(scheme)) : []
  /** @type {string | undefined} */
  let feature = undefined
  for (const scheme of off ? [] : schemes) {
    if (ownCarries(scheme)) {
      marked = true
      continue
    }

    // The hmac feature writes the signature on each attempt, after this step.
    if ('hmac' === scheme.kind) {
      if (true !== featureOption(ctx, 'hmac', 'active')) {
        marked = true
        lacking.push(scheme)
        feature = feature ?? 'hmac'
      }
      continue
    }

    marked = true
    const at = placement(ctx, scheme, lone)
    const cred = credential(ctx, scheme)
    if (null == cred || '' === cred) {
      lacking.push(scheme)
      // A token is bought by the secrets feature where the caller holds none.
      feature = feature ?? ('secrets' === scheme.feature ? 'secrets' : undefined)
    }
    else {
      // A raw credential (empty prefix, e.g. an apiKey scheme) goes in as-is;
      // only a non-empty prefix (Bearer/Basic/OAuth) is space-joined.
      place(ctx, at.where, at.name, 'header' === at.where && '' !== at.prefix ? at.prefix + ' ' + cred : cred)
    }
  }

  if (marked) {
    credentialMark(ctx, set, lacking, carried, feature)
  }
  return spec
}

module.exports = {
  prepareAuth
}
`
}


export {
  PrepareAuth
}



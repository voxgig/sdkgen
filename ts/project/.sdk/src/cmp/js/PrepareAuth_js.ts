
import {
  Content,
  File,
  Folder,
  cmp,
  fact,
  targetFeatures,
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
  const resolvedName = authFact.name
  const name = 'header' === where ? resolvedName.toLowerCase() : resolvedName
  const prefix = authFact.prefix
  // A scheme the caller may choose instead of the primary needs its branch too.
  const schemes = fact(model.main[KIT], 'schemes')
  const basic = authFact.basic || schemes.some((s: any) => 'basic' === s.kind)
  const signed = schemes.some((s: any) => 'hmac' === s.kind)
  const secrets = null != targetFeatures(model, target).secrets

  Folder({ name: 'utility' }, () => {
    File({ name: 'PrepareAuthUtility.' + target.ext }, () => {
      Content(render({ active, where, name, prefix, basic, signed, secrets }))
    })
  })
})


function render(spec: {
  active: boolean, where: string, name: string, prefix: string, basic: boolean,
  signed: boolean, secrets: boolean,
}): string {

  if (!spec.active) {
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

  const preamble = `
/** @typedef {InstanceType<typeof import('../types').Context>} Context */
/** @typedef {InstanceType<typeof import('../types').Spec>} Spec */

const CRED_name = '${jsstr(spec.name)}'

const {
  OPTION, authScheme, option, optionAt, secretsActive, slotOption,
} = require('./OptionUtility')
${'header' === spec.where ? `
const { callArgs } = require('./ParamUtility')
` : ''}${'cookie' === spec.where ? `
const { cookieKeep } = require('./PrepareHeadersUtility')

const COOKIE_header = 'cookie'
` : ''}

// The client's \`auth.name\` option, when set, replaces the name the API declares.
/**
 * @param {unknown} name
 * @returns {string}
 */
function credName(name) {
  return 'string' === typeof name && '' !== name ? ${caseFold(spec.where, 'name')} : CRED_name
}


${ownSpelled(spec.where)}
// Whether a credential went onto this request under the scheme's name, kept on
// the call's context for the error a 401 or 403 becomes. None where the secrets
// feature places the credential, later and perhaps on another thread.
/**
 * @param {Context} ctx
 * @param {boolean} sent
 */
function credentialMark(ctx, sent) {
  if (null == ctx.out || secretsActive(ctx)${'header' === spec.where ? ' || (!sent && ownSpelled(ctx, ctx.spec?.headers))' : ''}) {
    return
  }
  const listed = authScheme(ctx)?.needs ?? ctx.config?.needs
  /** @type {string[]} */
  const needs = Array.isArray(listed) ? [...listed] : []
  ctx.out.credential = sent ? { sent } : {
    sent, off: false === option(ctx, OPTION['auth.active']), needs,
    unset: needs.filter((need) => 'string' !== typeof optionAt(ctx, need) || '' === optionAt(ctx, need)),
  }
}


/**
 * @param {Context} ctx
 * @returns {Spec | Error}
 */
function prepareAuth(ctx) {
  const utility = ctx.utility

  const struct = utility.struct
  const getprop = struct.getprop
  const setprop = struct.setprop
  const delprop = struct.delprop

  const client = ctx.client
  const spec = ctx.spec

  if (null == spec) {
    return ctx.error('auth_no_spec', 'Expected context spec property to be defined.')
  }

  const ${bag(spec.where)} = spec.${bag(spec.where)}
${cookieHelper(spec.where)}${ownHeader(spec.where)}
  // A client with auth switched off sends no credential.
  if (false === option(ctx, OPTION['auth.active'])) {
${clear(spec.where, 'CRED_name')}    credentialMark(ctx, false)
    return spec
  }

  const scheme = authScheme(ctx)
${signedBlock(spec.signed, spec.where)}
  const prefix = option(ctx, OPTION['auth.prefix'])
  const name = credName(option(ctx, OPTION['auth.name']))
${renamed(spec.where)}${credential(spec.secrets)}`

  // HTTP Basic is header-only by definition: the scheme is
  // `Authorization: Basic base64(user:pass)`. It cannot be expressed as a
  // query parameter or a cookie, so the branch is emitted only where it
  // can mean something.
  const basicBlock = (spec.basic && 'header' === spec.where) ? `
  // HTTP Basic joins the user and the password, base64-encoded. The password
  // may be empty (RFC 7617): Lob, for one, documents the key as the user with
  // a blank password (\`curl -u key:\`).
  if ('basic' === scheme?.kind) {
    const pass = slotOption(ctx, scheme, 'pass')
    const none = null == cred || '' === cred

    if (!none) {
      const b64 = Buffer.from(cred + ':' + (null == pass ? '' : pass)).toString('base64')
      // The joined, encoded pair is a wire form neither credential's own
      // registration covers.
      utility.cleanAdd(ctx, b64)
${unspell('name')}      setprop(headers, name, prefix ? prefix + ' ' + b64 : b64)
    }

    credentialMark(ctx, !none)
    return spec
  }
` : ''

  return preamble + basicBlock + `
  const sent = !(null == cred || '' === cred)
  if (sent) {
${place(spec.where, 'name')}
  }
${'header' === spec.where ? '' : `  else {
${clear(spec.where, 'name')}  }
`}
  credentialMark(ctx, sent)
  return spec
}

module.exports = {
  prepareAuth
}
`
}


// A signing scheme's credential is the signature the hmac feature writes on
// each attempt, so nothing is placed here.
function signedBlock(signed: boolean, where: string): string {
  return !signed ? '' : `
  if ('hmac' === scheme?.kind) {
${clear(where, 'CRED_name')}    return spec
  }
`
}


function renamed(where: string): string {
  return 'header' === where ? '' : `
  // A credential left under the declared name would travel beside the renamed one.
  if (CRED_name !== name) {
${clear(where, 'CRED_name')}  }
`
}


// The credential replaces the caller's header under either name, in any case.
function unspell(name: string): string {
  return `      for (const key of Object.keys(headers)) {
        if (${name} !== key && named.includes(key.toLowerCase())) delprop(headers, key)
      }
`
}


function credential(secrets: boolean): string {
  return secrets ? `
  // The secrets feature holds what it resolved or bought; the options hold what the caller set.
  const held = client._secrets?.credential()
  const cred = null == held || '' === held ? slotOption(ctx, scheme) : held
` : `
  const cred = slotOption(ctx, scheme)
`
}


function ownHeader(where: string): string {
  if ('header' !== where) {
    return ''
  }

  return `
  const named = [CRED_name, credName(option(ctx, OPTION['auth.name']))]
  const own = callArgs(ctx, 'header')
    .filter((arg) => null != arg.val && named.includes(arg.wire.toLowerCase()))
    .map((arg) => arg.val)
  // A call's own header of that name is the caller's credential too.
  const call = ctx.ctrl?.headers
  for (const key of Object.keys(call ?? {})) {
    if (null != call[key] && named.includes(key.toLowerCase())) own.push(call[key])
  }
  if (0 < own.length) {
    // A redirect to another origin drops what the registry knows.
    for (const val of own) utility.cleanAdd(ctx, struct.stringify(val))
    credentialMark(ctx, true)
    return spec
  }
`
}


function ownSpelled(where: string): string {
  return 'header' !== where ? '' : `
// A header the caller set under the scheme's name, in any case, goes out
// where no credential is placed, and is replaced where one is.
/**
 * @param {Context} ctx
 * @param {Record<string, any> | undefined} headers
 * @returns {boolean}
 */
function ownSpelled(ctx, headers) {
  const named = [CRED_name, credName(option(ctx, OPTION['auth.name']))]
  return Object.keys(headers ?? {}).some((key) => named.includes(key.toLowerCase()))
}
`
}


// The bag the credential lands in, per placement. Cookies ride the header
// bag because a cookie IS a header.
function bag(where: string): string {
  return 'query' === where ? 'query' : 'headers'
}


// Header names travel lower-cased; query and cookie names are case-sensitive.
function caseFold(where: string, expr: string): string {
  return 'header' === where ? expr + '.toLowerCase()' : expr
}


// A cookie has no header of its own: place() writes it into `cookie` as
// `name=value`, so clear() frees that pair, not a header of that name.
function clear(where: string, name: string): string {
  if ('query' === where) {
    return `    delprop(query, ${name})\n`
  }

  if ('cookie' === where) {
    return `    cookieSet(headers, ${name}, null)\n`
  }

  return 'header' === where ? '' : `    delprop(headers, ${name})\n`
}


// Splicing keeps the caller's other cookies and makes placement idempotent.
function cookieHelper(where: string): string {
  if ('cookie' !== where) {
    return ''
  }

  return `
  /**
   * @param {Record<string, any>} headers
   * @param {string} name
   * @param {any} value
   * @returns {void}
   */
  function cookieSet(headers, name, value) {
    const existing = getprop(headers, COOKIE_header, '')
    const kept = 'string' === typeof existing ? cookieKeep(existing, [name]) : []

    if (null != value) {
      kept.push(name + '=' + value)
    }

    if (0 === kept.length) {
      delprop(headers, COOKIE_header)
    }
    else {
      setprop(headers, COOKIE_header, kept.join('; '))
    }
  }
`
}


function place(where: string, name: string): string {
  if ('query' === where) {
    return `    setprop(query, ${name}, cred)`
  }

  if ('cookie' === where) {
    return `    cookieSet(headers, ${name}, cred)`
  }

  return `    // Empty prefix (raw apiKey credential) must not add a leading space.
${'header' === where ? unspell(name).replace(/^  /gm, '') : ''}    setprop(headers, ${name}, prefix ? prefix + ' ' + cred : cred)`
}


function jsstr(s: string): string {
  return String(s).replace(/\\/g, '\\\\').replace(/'/g, "\\'")
}


export {
  PrepareAuth
}



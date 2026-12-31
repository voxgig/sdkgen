const { Response } = require('../../../../Response')
const { Result } = require('../../../../Result')
const { setMessage } = require('../../../../utility/CleanUtility')
const { bareRequest } = require('../../../../utility/FetcherUtility')
const { abortError } = require('../../../../utility/MakeRequestUtility')
const { headerValue } = require('../../../../utility/MediaUtility')
const {
  DERIVED, OPTION, allows, featureOption, option,
} = require('../../../../utility/OptionUtility')
const { apiOrigin } = require('../../../../utility/OriginUtility')
const { nameMap } = require('../../../../utility/PlainUtility')
const { dropHeaders, ownNames } = require('../../../../utility/PrepareHeadersUtility')
const { answerDetail } = require('../../../../utility/ResultBodyUtility')
const {
  linkRefusal, registerCapability, registerLocation, registerStated,
} = require('../../../../utility/TransferUtility')


// A number this large is a time, in milliseconds or seconds: a smaller one is
// how long the link lasts.
const EPOCH_MS = 1e12
const EPOCH_S = 1e9


function headerTexts(given) {
  const out = {}
  for (const [name, value] of Object.entries(nameMap(given) || {})) {
    if (null != value) {
      out[name.toLowerCase()] = String(value)
    }
  }
  return out
}


function parsed(url) {
  try {
    return new URL(url)
  }
  catch (_e) {
    return undefined
  }
}


// When a link ends: at a time, one without an offset taken as UTC, or after
// a number of seconds from now. Undefined where the text is neither, or is a
// time that no Date holds.
function endOf(stated) {
  const text = String(stated ?? '').trim()
  const count = /^\d+(\.\d+)?$/.test(text) ? Number(text) : undefined
  if (null != count && count < EPOCH_S) {
    return { at: Date.now() + 1000 * count, lasting: true }
  }
  const local = /^(\d{4}-\d\d-\d\d)[T ](\d\d:\d\d(?::\d\d(?:\.\d+)?)?)$/.exec(text)
  const at = new Date(null != count ? (EPOCH_MS <= count ? count : 1000 * count) :
    null == local ? text : local[1] + 'T' + local[2] + 'Z').getTime()
  return Number.isNaN(at) ? undefined : { at, lasting: false }
}


function keyHeader(ctx) {
  return String(featureOption(ctx, 'idempotency', 'header') || 'Idempotency-Key')
}


// What must hold before a request goes to a link's URL. `unfit` is what the
// call itself has against the link.
function admit(ctx, link, method, unfit) {
  const { url, from } = link
  registerCapability(ctx, url)
  registerStated(ctx, link.headers)
  registerStated(ctx, link.form?.fields)

  const why = linkRefusal(ctx, from, url) ?? unfit
  if (null != why) {
    throw ctx.error('binary_link_refused', 'The file transfer does not use its link: ' + why + '.')
  }
  const allowed = option(ctx, DERIVED.allowmethod)
  // A HEAD asks for less than the GET does.
  if (!allows(allowed, method) && !('HEAD' === method && allows(allowed, 'GET'))) {
    throw ctx.error('spec_method_allow', 'Method "' + method + '" not allowed by SDK option ' +
      OPTION['allow.method'].path + ' value: "' + option(ctx, OPTION['allow.method']) + '"')
  }

  const signal = ctx.ctrl?.signal
  if (true === signal?.aborted) {
    throw signal.reason
  }
}


// Sends the request as direct() would to one of the API's origins, and bare to
// any other.
async function ask(ctx, link, given) {
  return apiOrigin(ctx, link.url.href, link.fact) ? own(ctx, link.url, given) :
    bareRequest(ctx, link.url.href, given)
}


async function own(ctx, url, given) {
  const { client, utility } = ctx
  const { transfer } = given
  const path = url.pathname + url.search.replace(/[{}]/g, encodeURIComponent)
  const made = utility.makeContext({
    opname: 'direct', ctrl: { headers: ctx.ctrl?.headers, signal: ctx.ctrl?.signal },
  }, client._rootctx)
  made.out.direct = { path, headers: given.headers }
  const sent = utility.prepareHeaders(made)
  dropHeaders(sent, [keyHeader(ctx).toLowerCase()])
  if ('read' === transfer.direction && '' === headerValue(sent, 'accept')) {
    sent.accept = transfer.media
  }
  made.spec = {
    base: url.origin, path, followed: true, method: given.method, params: {}, query: {},
    headers: sent, step: 'start',
  }
  await client._secrets?.PreSpec(made)
  const spec = utility.prepareAuth(made)
  if (spec instanceof Error) {
    throw spec
  }
  const def = utility.makeFetchDef(made)
  if (def instanceof Error) {
    throw def
  }
  dropHeaders(def.headers, Object.keys(given.headers))
  transfer.names = ownNames(made)
  return utility.fetcher(ctx, def.url,
    { ...def, ...given, headers: { ...def.headers, ...given.headers } })
}


function answered(ctx, response) {
  if (null == response) {
    throw ctx.error('request_no_response', 'response: undefined')
  }
  if (response instanceof Error) {
    throw response
  }
  return response
}


// The call's result takes an answer without its body, which is the far end's.
function noted(ctx, link, response) {
  registerLocation(ctx, link.url.href, response)
  const { status, statusText } = response
  Object.assign(ctx.result, { status, statusText })
  ctx.response = new Response({ status, statusText, headers: response.headers })
}


// The error for a far end's refusal, with its status and the start of its text.
async function failed(ctx, response, what, code = 'binary_link_failed') {
  const { status } = response
  const err = ctx.error(code, what + ' (' + await answerDetail(ctx, response) + ').')
  return Object.assign(err, { status })
}


function directAllowed(root) {
  if (!allows(option(root, DERIVED.allowop), 'direct')) {
    throw new Error('ProjectNameSDK: direct: operation not allowed by' +
      ' SDK option ' + OPTION['allow.op'].path + ' value: "' +
      option(root, OPTION['allow.op']) + '"')
  }
}


// Runs a call that is no operation, so that has no hooks, and gives its
// failure as direct() does.
async function hookless(root, ctrl, transfer, run) {
  const ctx = root.utility.makeContext({
    opname: 'direct', ctrl: { ...(ctrl || {}), transfer },
  }, root)
  ctx.result = new Result({})
  transfer.via = 'link'
  try {
    await run(ctx)
    ctx.result.ok = true
  }
  catch (thrown) {
    const err = abortError(ctx, thrown)
    const prefix = 'ProjectNameSDK: direct: '
    if (!String(err?.message).startsWith(prefix)) {
      setMessage(err, prefix + err?.message)
    }
    err.status = ctx.result.status
    ctx.ctrl.err = ctx.utility.clean(ctx, err)
    if (false !== ctx.ctrl.throw) {
      throw ctx.ctrl.err
    }
  }
}


module.exports = {
  admit,
  answered,
  ask,
  directAllowed,
  endOf,
  failed,
  headerTexts,
  hookless,
  keyHeader,
  noted,
  parsed,
}

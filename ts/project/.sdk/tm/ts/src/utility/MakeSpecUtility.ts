
import { Context, Spec } from '../types'

import { chosenMedia, declaredMedia } from './MediaUtility'
import { DERIVED, OPTION, allows, option } from './OptionUtility'
import { serverUrl } from './OriginUtility'
import { credentialNames, placed } from './PrepareHeadersUtility'


function makeSpec(ctx: Context): Spec | Error {
  // A PreSpec hook's rejection, which the pipeline raises; ctx.spec stays a spec.
  if (ctx.out.spec instanceof Error) {
    return ctx.out.spec
  }

  if (ctx.out.spec) {
    return ctx.spec = ctx.out.spec
  }

  const point = ctx.point
  const utility = ctx.utility

  const prepareMethod = utility.prepareMethod
  const prepareParams = utility.prepareParams
  const prepareQuery = utility.prepareQuery
  const prepareHeaders = utility.prepareHeaders
  const prepareBody = utility.prepareBody
  const preparePath = utility.preparePath
  const prepareAuth = utility.prepareAuth

  const base = specBase(ctx)
  if (base instanceof Error) {
    return base
  }

  ctx.spec = new Spec({
    base, // string, URL endpoint base prefix,
    prefix: option(ctx, OPTION['path.prefix']),
    parts: point.parts,
    suffix: option(ctx, OPTION['path.suffix']),
    step: 'start',
  })

  ctx.spec.method = prepareMethod(ctx)

  if (!allows(option(ctx, DERIVED.allowmethod), ctx.spec.method)) {
    return ctx.error('spec_method_allow', 'Method "' + ctx.spec.method +
      '" not allowed by SDK option ' + OPTION['allow.method'].path + ' value: "' +
      option(ctx, OPTION['allow.method']) + '"')
  }

  ctx.spec.params = prepareParams(ctx)
  ctx.spec.query = prepareQuery(ctx)
  ctx.spec.headers = prepareHeaders(ctx)

  // A call's accept names one declared response type, and wins over the client's.
  if (null != ctx.ctrl.accept) {
    const accept = chosenMedia(point, ctx.ctrl.accept)
    if (null == accept) {
      return ctx.error('spec_accept_undeclared', 'Accept "' + ctx.ctrl.accept +
        '" is not a response type operation "' + ctx.op.name + '" declares (declared: ' +
        (declaredMedia(point).join(', ') || 'none') + ').')
    }
    for (const key of Object.keys(ctx.spec.headers)) {
      if ('accept' === key.toLowerCase()) delete ctx.spec.headers[key]
    }
    ctx.spec.headers.accept = accept
  }

  if ('graphql' === (point as any).kind) {
    ctx.spec.body = utility.graphqlBody(ctx)
    ctx.spec.path = ''
    // The match arguments prepareQuery copied here travel as operation
    // variables; sent twice, they would also leak into the URL.
    ctx.spec.query = {}
    ctx.spec.headers['content-type'] = utility.GRAPHQL_CONTENT_TYPE
  }
  else {
    ctx.spec.body = prepareBody(ctx)
    ctx.spec.path = preparePath(ctx)
  }

  if (ctx.ctrl.explain) {
    ctx.ctrl.explain.spec = ctx.spec
  }

  // Whatever prepareAuth sets in the query, under whichever name, is a
  // credential, and so is what the caller sends under a scheme's name.
  const query: Record<string, any> = { ...ctx.spec.query }

  const spec = prepareAuth(ctx)

  if (!(spec instanceof Error)) {
    const names = credentialNames(ctx, ctx.config?.sets)
    spec.authquery = Object.keys(spec.query || {})
      .filter((key) => spec.query[key] !== query[key] || names.includes(placed('query', key)))
    ctx.spec = spec
  }

  return spec
}


// An operation that declares servers goes to the first, unless the caller
// gave a base; any other goes to the client's base.
function specBase(ctx: Context): string | Error {
  const server = (ctx.point as any)?.servers?.[0]
  if (null == server || false !== (option(ctx, DERIVED.server)?.base ?? true)) {
    return option(ctx, OPTION.base)
  }
  const filled = serverUrl(ctx, server)
  if (0 < filled.missing.length) {
    return ctx.error('server_var_required', 'The server variable \'' + filled.missing[0] +
      '\' is required: operation "' + ctx.op.name + '" is sent to ' + (server.template || server.url) +
      ', which has no default for it. Pass it in the SDK option ' +
      (OPTION['server.variable']?.path ?? 'server.variable') + '.')
  }
  return filled.url
}


export {
  makeSpec
}

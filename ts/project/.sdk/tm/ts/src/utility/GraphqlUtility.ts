
import { Context, Point } from '../types'

import { sentForm } from './PlainUtility'




const GRAPHQL_CONTENT_TYPE = 'application/json'


// What a server calls an error's kind, less its separators, by the SDK's code.
const GRAPHQL_KINDS: [string, string[]][] = [
  ['request_notfound', ['NOTFOUND']],
  ['request_auth', ['AUTH', 'FORBIDDEN', 'ACCESSDENIED', 'INSUFFICIENTSCOPES']],
  ['request_ratelimit', ['RATELIMIT', 'TOOMANY', 'THROTTLED']],
  ['request_invalid', ['BADUSERINPUT', 'VALIDATION', 'INVALID']],
]


// A server names the kind in `extensions.code`, in `extensions.type` or beside
// the message in `type`; the first of them that says one listed above decides.
function graphqlErrorCode(gqlerr: any): string {
  const ext = gqlerr?.extensions
  for (const kind of [ext?.code, ext?.type, gqlerr?.type]) {
    const said = 'string' === typeof kind ? kind.toUpperCase().replace(/[^A-Z0-9]/g, '') : ''
    const known = GRAPHQL_KINDS.find(([, words]) => words.some((word) => said.includes(word)))
    if (null != known) {
      return known[0]
    }
  }
  return 'request_graphql'
}


function graphqlBody(ctx: Context): any {
  const utility = ctx.utility
  const struct = utility.struct
  const getprop = struct.getprop

  const point: Point = ctx.point
  const gql = null == point ? undefined : point.graphql

  if (null == gql) {
    return undefined
  }

  const op: any = ctx.op
  const input = null == op ? 'match' : op.input

  // reqmatch/reqdata hold the caller's arguments for this operation.
  const reqsrc = getprop(ctx, 'req' + input) || {}
  const datasrc = getprop(ctx, input) || {}

  const variables: Record<string, any> = {}

  const vars: any[] = gql.vars || []
  const taken = ['$action', ...vars.map((spec) => spec.from)]
  const args = (getprop(getprop(point, 'args'), 'params') || []).map((arg: any) => arg.name)

  for (const spec of vars) {
    if ('' === spec.from || null == spec.from) {
      // The input object IS the request body, less the action selector, an
      // SDK-side point discriminator, and each name another variable takes.
      const body: Record<string, any> = {}
      for (const key of Object.keys(reqsrc)) {
        if (!taken.includes(key)) {
          body[key] = reqsrc[key]
        }
      }
      variables[spec.name] = body
    }
    else {
      const val = undefined !== getprop(reqsrc, spec.from) ?
        getprop(reqsrc, spec.from) : getprop(datasrc, spec.from)

      // Only send variables the caller actually supplied: sending an
      // explicit null would clear a field on many APIs.
      if (undefined !== val && null !== val) {
        // An argument is its text, as in a URL; an input object keeps its JSON form.
        variables[spec.name] = args.includes(spec.from) && !spec.json ? sentForm(val) : val
      }
    }
  }

  return {
    query: gql.doc,
    variables,
  }
}


function graphqlErrors(ctx: Context): boolean {
  const result: any = ctx.result
  const point: any = ctx.point

  if (null == result || null == point || 'graphql' !== point.kind) {
    return false
  }

  const body: any = result.body
  const errors = null == body ? undefined : body.errors

  if (null == errors || !Array.isArray(errors) || 0 === errors.length) {
    return false
  }

  const first = errors[0]
  const msg = (null == first ? undefined : first.message) || 'graphql error'
  const code = graphqlErrorCode(first)

  const err: any = ctx.error(code,
    'graphql: ' + msg + (1 < errors.length ?
      ' (+' + (errors.length - 1) + ' more)' : ''))

  // Keep the full error list reachable for diagnostics.
  err.graphql = errors
  result.err = err
  result.ok = false

  return true
}


export {
  graphqlBody,
  graphqlErrors,
  graphqlErrorCode,
  GRAPHQL_CONTENT_TYPE,
}

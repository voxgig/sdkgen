/** @typedef {InstanceType<typeof import('../types').Context>} Context */

// GraphQL transport. API-INDEPENDENT: every GraphQL SDK this generator
// produces uses this file unchanged. The API-specific part — which
// operations exist and what each one's document is — is model data,
// computed once by apidef and emitted into Config.
//
// Two jobs:
//
//   graphqlBody    — build { query, variables } for a point, binding the
//                    op's arguments to the document's declared variables.
//
//   graphqlErrors  — lift a GraphQL failure into an SDK error. GraphQL
//                    reports failures as a top-level `errors` array under
//                    HTTP 200, so the status-driven path in resultBasic
//                    never sees them.


const { sentForm } = require('./PlainUtility')


// Content type every GraphQL-over-HTTP request uses.
const GRAPHQL_CONTENT_TYPE = 'application/json'


// What a server calls an error's kind, less its separators, by the SDK's code.
/** @type {[string, string[]][]} */
const GRAPHQL_KINDS = [
  ['request_notfound', ['NOTFOUND']],
  ['request_auth', ['AUTH', 'FORBIDDEN', 'ACCESSDENIED', 'INSUFFICIENTSCOPES']],
  ['request_ratelimit', ['RATELIMIT', 'TOOMANY', 'THROTTLED']],
  ['request_invalid', ['BADUSERINPUT', 'VALIDATION', 'INVALID']],
]


// A server names the kind in `extensions.code`, in `extensions.type` or beside
// the message in `type`; the first of them that says one listed above decides.
/**
 * @param {any} gqlerr
 * @returns {string}
 */
function graphqlErrorCode(gqlerr) {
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


// Build the request body for a GraphQL point.
//
// Variables come from the op's own arguments: a named variable binds to the
// like-named argument (`from`), and the input-object variable (empty `from`)
// takes the rest of the request data — which is what makes a generated
// create/update call look exactly like its REST equivalent.
/**
 * @param {Context} ctx
 * @returns {any}
 */
function graphqlBody(ctx) {
  const utility = ctx.utility
  const struct = utility.struct
  const getprop = struct.getprop

  const point = ctx.point
  const gql = null == point ? undefined : point.graphql

  if (null == gql) {
    return undefined
  }

  const op = ctx.op
  const input = null == op ? 'match' : op.input

  // reqmatch/reqdata hold the caller's arguments for this operation.
  const reqsrc = getprop(ctx, 'req' + input) || {}
  const datasrc = getprop(ctx, input) || {}

  /** @type {Record<string, any>} */
  const variables = {}

  /** @type {any[]} */
  const vars = gql.vars || []
  const taken = ['$action', ...vars.map((spec) => spec.from)]
  const args = (getprop(getprop(point, 'args'), 'params') || []).map((/** @type {any} */ arg) => arg.name)

  for (const spec of vars) {
    if ('' === spec.from || null == spec.from) {
      // The input object IS the request body, less the action selector, an
      // SDK-side point discriminator, and each name another variable takes.
      /** @type {Record<string, any>} */
      const body = {}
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


// Inspect a decoded GraphQL response body and record a failure when the
// server reported one. Returns true when an error was recorded.
//
// Partial data (`data` alongside `errors`) is treated as failure: the REST
// surface has no partial-success concept, and silently returning half an
// object would be worse than failing. The raw envelope stays available on
// the result for callers that need it.
/**
 * @param {Context} ctx
 * @returns {boolean}
 */
function graphqlErrors(ctx) {
  const result = ctx.result
  const point = ctx.point

  if (null == result || null == point || 'graphql' !== point.kind) {
    return false
  }

  const body = result.body
  const errors = null == body ? undefined : body.errors

  if (null == errors || !Array.isArray(errors) || 0 === errors.length) {
    return false
  }

  const first = errors[0]
  const msg = (null == first ? undefined : first.message) || 'graphql error'
  const code = graphqlErrorCode(first)

  /** @type {any} */
  const err = ctx.error(code,
    'graphql: ' + msg + (1 < errors.length ?
      ' (+' + (errors.length - 1) + ' more)' : ''))

  // Keep the full error list reachable for diagnostics.
  err.graphql = errors
  result.err = err
  result.ok = false

  return true
}


module.exports = {
  graphqlBody,
  graphqlErrors,
  graphqlErrorCode,
  GRAPHQL_CONTENT_TYPE,
}

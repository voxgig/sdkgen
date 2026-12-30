package KOTLINPACKAGE.utility

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Result
import KOTLINPACKAGE.utility.struct.Struct

// GraphQL transport. API-INDEPENDENT: every GraphQL SDK this generator
// produces uses this file unchanged. The API-specific part — which
// operations exist and what each one's document is — is model data,
// computed once by apidef and emitted into Config.
//
// Two jobs:
//
//   graphqlBody   — build { query, variables } for a point, binding the
//                   op's arguments to the document's declared variables.
//
//   graphqlErrors — lift a GraphQL failure into an SDK error. GraphQL
//                   reports failures as a top-level `errors` array under
//                   HTTP 200, so the status-driven path in resultBasic
//                   never sees them.

// Content type every GraphQL-over-HTTP request uses.
const val GRAPHQL_CONTENT_TYPE = "application/json"

// What a server calls an error's kind, less its separators, by the SDK's code.
private val GRAPHQL_KINDS = listOf(
  "request_notfound" to listOf("NOTFOUND"),
  "request_auth" to listOf("AUTH", "FORBIDDEN", "ACCESSDENIED", "INSUFFICIENTSCOPES"),
  "request_ratelimit" to listOf("RATELIMIT", "TOOMANY", "THROTTLED"),
  "request_invalid" to listOf("BADUSERINPUT", "VALIDATION", "INVALID"),
)

// The SDK's code for a GraphQL error. A server names its kind in
// `extensions.code`, in `extensions.type` or beside the message in `type`; the
// first of them that says one listed above decides.
fun graphqlErrorCode(gqlerr: Any?): String {
  val ext = Struct.getprop(gqlerr, "extensions", null)
  val kinds = listOf(Struct.getprop(ext, "code", null), Struct.getprop(ext, "type", null),
    Struct.getprop(gqlerr, "type", null))
  return kinds.firstNotNullOfOrNull { kind ->
    val said = (kind as? String ?: "").uppercase().filter { it in 'A'..'Z' || it in '0'..'9' }
    GRAPHQL_KINDS.firstOrNull { (_, words) -> words.any { it in said } }?.first
  } ?: "request_graphql"
}

// Build the request body for a GraphQL point.
//
// Variables come from the op's own arguments: a named variable binds to the
// like-named argument (`from`), and the input-object variable (empty
// `from`) takes the rest of the request data — which is what makes a
// generated create/update call look exactly like its REST equivalent.
@Suppress("UNCHECKED_CAST")
fun graphqlBody(ctx: Context): Any? {
  val gql = Struct.getprop(ctx.point, "graphql") as? Map<String, Any?>
    ?: return null

  // reqmatch/reqdata hold the caller's arguments for THIS call; data/match
  // hold the entity's current state. Which pair depends on whether the op
  // takes match or data input. A named variable falls back to the current
  // state, so updating a loaded entity with just {title} still binds the
  // stored id the mutation requires.
  val datainput = null != ctx.op && "data" == ctx.op!!.input
  val src = (if (datainput) ctx.reqdata else ctx.reqmatch) ?: mutableMapOf()
  val statesrc = (if (datainput) ctx.data else ctx.match) ?: mutableMapOf()

  val variables = mutableMapOf<String, Any?>()

  val varlist = Struct.getprop(gql, "vars") as? List<Any?> ?: emptyList()
  val args = declaredArgs(ctx.point, "params").map { Struct.getprop(it, "name", null) }
  val taken = setOf("\$action") + varlist.map { Struct.getprop(it, "from") as? String ?: "" }

  for (entry in varlist) {
    val spec = entry as? Map<String, Any?> ?: continue

    val name = Struct.getprop(spec, "name") as? String ?: continue
    val from = Struct.getprop(spec, "from") as? String

    if (from.isNullOrEmpty()) {
      // The input object IS the request body, less the action selector, an
      // SDK-side point discriminator, and each name another variable takes.
      val body = mutableMapOf<String, Any?>()
      for ((k, v) in src) {
        if (k !in taken) {
          body[k] = v
        }
      }
      variables[name] = body
      continue
    }

    // Only send variables the caller actually supplied: sending an explicit
    // null would clear a field on many APIs.
    val value = Struct.getprop(src, from, null) ?: Struct.getprop(statesrc, from, null)
    if (null != value) {
      // An argument is its text, as in a URL; an input object keeps its JSON form.
      val text = from in args && true != Struct.getprop(spec, "json", null)
      variables[name] = if (text) sentForm(value) else value
    }
  }

  return mutableMapOf<String, Any?>(
    "query" to Struct.getprop(gql, "doc"),
    "variables" to variables,
  )
}

// Inspect a decoded GraphQL response body and record a failure when the
// server reported one. Returns true when an error was recorded.
//
// Partial data (`data` alongside `errors`) is treated as failure: the REST
// surface has no partial-success concept, and silently returning half an
// object would be worse than failing.
fun graphqlErrors(ctx: Context): Boolean {
  val result = ctx.result ?: return false
  if (null == ctx.point) return false

  if ("graphql" != Struct.getprop(ctx.point, "kind") as? String) {
    return false
  }

  val errors = Struct.getprop(result.body, "errors") as? List<Any?>
    ?: return false
  if (errors.isEmpty()) return false

  val first = errors[0]
  var msg = Struct.getprop(first, "message") as? String
  if (msg.isNullOrEmpty()) {
    msg = "graphql error"
  }
  if (1 < errors.size) {
    msg = msg + " (+" + (errors.size - 1) + " more)"
  }

  result.err = ctx.makeError(graphqlErrorCode(first), "graphql: " + msg)
  result.ok = false

  return true
}

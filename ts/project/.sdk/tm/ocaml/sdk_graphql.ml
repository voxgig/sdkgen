(* ProjectName SDK utility: graphql *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers

(* ---- graphql (transport) -------------------------------------------------
 *
 * GraphQL transport. API-INDEPENDENT: every GraphQL SDK this generator
 * produces uses this code unchanged. The API-specific part — which operations
 * exist and what each one's document is — is model data, computed once by
 * apidef and emitted into Config.
 *
 * Two jobs:
 *
 *   graphql_body_util   — build { query, variables } for a point, binding the
 *                         op's arguments to the document's declared variables.
 *
 *   graphql_errors_util — lift a GraphQL failure into an SDK error. GraphQL
 *                         reports failures as a top-level `errors` array under
 *                         HTTP 200, so the status-driven path in result_basic
 *                         never sees them. *)


(* Content type every GraphQL-over-HTTP request uses. *)
let graphql_content_type = "application/json"

(* Map a GraphQL error to the same error codes the HTTP path produces, so a
 * caller handles auth or rate limiting identically on both transports.
 * Servers put the machine-readable code in `extensions.code`; Linear-style
 * APIs use `extensions.type`. *)
let graphql_error_code (gqlerr : value) : string =
  let ext = getp gqlerr "extensions" in
  let code = get_str_d ext "code" "" in
  let code = if code = "" then get_str_d ext "type" "" else code in
  let raw = String.uppercase_ascii code in
  if substr_contains raw "AUTH" || substr_contains raw "FORBIDDEN"
     || substr_contains raw "UNAUTHENTICATED" then "request_auth"
  else if substr_contains raw "RATELIMIT" || substr_contains raw "RATE_LIMIT"
          || substr_contains raw "TOO_MANY" then "request_ratelimit"
  else if substr_contains raw "BAD_USER_INPUT" || substr_contains raw "VALIDATION"
          || substr_contains raw "INVALID" then "request_invalid"
  else "request_graphql"

(* Build the request body for a GraphQL point.
 *
 * Variables come from the op's own arguments: a named variable binds to the
 * like-named argument (`from`), and the input-object variable (empty `from`)
 * takes the rest of the request data — which is what makes a generated
 * create/update call look exactly like its REST equivalent. *)
let graphql_body_util (ctx : ctx) : value =
  match getp ctx.c_point "graphql" with
  | Map _ as gql ->
    (* reqmatch/reqdata hold the caller's arguments for THIS call; data/match
     * hold the entity's current state. Which pair depends on whether the op
     * takes match or data input. A named variable falls back to the current
     * state, so updating a loaded entity with just {title} still binds the
     * stored id the mutation requires. *)
    let datainput = ctx.c_op.op_input = "data" in
    let reqsrc = if datainput then ctx.c_reqdata else ctx.c_reqmatch in
    let datasrc = if datainput then ctx.c_data else ctx.c_match in
    let reqsrc = match reqsrc with Map _ as m -> m | _ -> empty_map () in
    let datasrc = match datasrc with Map _ as m -> m | _ -> empty_map () in
    let variables = empty_map () in
    let varlist = match getp gql "vars" with List r -> !r | _ -> [] in
    let taken = "$action" :: List.map (fun spec -> get_str_d spec "from" "") varlist in
    List.iter (fun spec ->
        match spec with
        | Map _ ->
          let name = get_str_d spec "name" "" in
          let from = get_str_d spec "from" "" in
          if name <> "" then begin
            if from = "" then begin
              (* The input object IS the request body, less the action
               * selector, an SDK-side point discriminator, and each name
               * another variable takes. *)
              let body = empty_map () in
              List.iter (fun k ->
                  if not (List.mem k taken) then setp body k (getp reqsrc k))
                (keysof reqsrc);
              setp variables name body
            end
            else
              (* Only send variables the caller actually supplied: sending an
               * explicit null would clear a field on many APIs. *)
              let v = getp reqsrc from in
              let v = if is_nullish v then getp datasrc from else v in
              if not (is_nullish v) then setp variables name v
          end
        | _ -> ())
      varlist;
    jo [("query", getp gql "doc"); ("variables", variables)]
  | _ -> Noval

(* Inspect a decoded GraphQL response body and record a failure when the
 * server reported one. Returns true when an error was recorded.
 *
 * Partial data (`data` alongside `errors`) is treated as failure: the REST
 * surface has no partial-success concept, and silently returning half an
 * object would be worse than failing. *)
let graphql_errors_util (ctx : ctx) : bool =
  match ctx.c_result with
  | None -> false
  | Some result ->
    if get_str_d ctx.c_point "kind" "" <> "graphql" then false
    else
      let errors = match getp result.rt_body "errors" with List r -> !r | _ -> [] in
      let count = List.length errors in
      if count = 0 then false
      else begin
        let first = List.hd errors in
        let msg = get_str_d first "message" "" in
        let msg = if msg = "" then "graphql error" else msg in
        let msg =
          if 1 < count then msg ^ " (+" ^ string_of_int (count - 1) ^ " more)"
          else msg in
        result.rt_err <-
          Some (ctx_make_error ctx (graphql_error_code first) ("graphql: " ^ msg));
        result.rt_ok <- false;
        true
      end

(* ProjectName SDK utility: prepare_method *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers

(* Whether a comma-separated allow option names the item: whole names, any case. *)
let allow_list_has (names : value) (item : string) : bool =
  match names with
  | Str list when item <> "" ->
    let want = String.uppercase_ascii item in
    List.exists (fun name -> String.uppercase_ascii (String.trim name) = want)
      (String.split_on_char ',' list)
  | _ -> false

(* The API definition is authoritative: a POST-only or PATCH-based API
   exposes `update` as POST or PATCH, not the PUT the op name implies.
   Only fall back to the op-name convention when the point has no method. *)
let prepare_method_util (ctx : ctx) : string =
  match getp ctx.c_point "method" with
  | Str m when m <> "" -> String.uppercase_ascii m
  | _ ->
    match ctx.c_op.op_name with
    | "create" -> "POST" | "update" -> "PUT" | "load" -> "GET"
    | "list" -> "GET" | "remove" -> "DELETE" | "patch" -> "PATCH"
    (* NO CATCH-ALL GET. The ts reference returns methodMap[key], which is
     * undefined for an op the map does not name — the request is then rejected
     * rather than silently issued. A `| _ -> "GET"` here turned every
     * unrecognised op into a GET, which is both a divergence from the corpus
     * (which expects no method for opname "bad") and the more dangerous of the
     * two behaviours: a mistyped or unsupported op quietly fetched. *)
    | _ -> ""

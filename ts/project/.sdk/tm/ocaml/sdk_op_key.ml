(* ProjectName SDK utility: op_key *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers
open Sdk_clean

(* The custom action a call names: `$action` in its own request argument,
   never in a response. *)
let op_action (ctx : ctx) : string option =
  let req = if ctx.c_op.op_input = "data" then ctx.c_reqdata else ctx.c_reqmatch in
  match getp req "$action" with
  | Str a when a <> "" -> Some a
  | _ -> None

(* The keys an operation is looked up and filed by, most specific first:
   `<entity>.<op>:<action>`, `<entity>.<op>`, `<op>`, `*`. *)
let op_keys (ctx : ctx) : string list =
  let name = if ctx.c_op.op_name <> "" then ctx.c_op.op_name else "_" in
  let entity =
    if ctx.c_op.op_entity <> "" then ctx.c_op.op_entity
    else match ctx.c_entity with
      | Some e when e.e_name <> "" -> e.e_name
      | _ -> "_" in
  let base = entity ^ "." ^ name in
  match op_action ctx with
  | Some a -> [base ^ ":" ^ a; base; name; "*"]
  | None -> [base; name; "*"]

(* The record fields that name a call's action: none for a plain call. *)
let action_fields (ctx : ctx) : (string * value) list =
  match op_action ctx with Some a -> [("action", Str a)] | None -> []

(* The key a call is filed under where a consumer reads it: the first key,
   with the caller's action cleaned as a record's `action` field, so a
   sensitive key name masks it as well as a registered value. *)
let op_file_key (ctx : ctx) : string =
  match op_action ctx, op_keys ctx with
  | Some a, _ :: base :: _ ->
    let record = jo [("action", Str a)] in
    let out = match ctx.c_utility with Some u -> u.u_clean ctx record | None -> clean_util ctx record in
    base ^ ":" ^ (match getp out "action" with Str s -> s | _ -> a)
  | _, first :: _ -> first
  | _, [] -> "_._"

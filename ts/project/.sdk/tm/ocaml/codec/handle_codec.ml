(* ProjectName SDK binary handle over an entity's slots. *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers

(* A slot the entity component derived from the model: the action whose
 * points move its bytes ("" for the entity's own), and the operations that
 * read and write them. *)
type slot_def = { sl_action : string; sl_read : string option; sl_write : string option }

let fail (code : string) (msg : string) = raise (Sdk_error_exc (mk_error code msg))

(* The caller's control, plus the transfer record the read fills. *)
let with_transfer (ctrl : value) (transfer : value) : value =
  let out = empty_map () in
  (match ctrl with Map _ -> List.iter (fun k -> setp out k (getp ctrl k)) (keysof ctrl) | _ -> ());
  setp out "transfer" transfer;
  out

let make (ent : entity_obj) (slots : (string * slot_def) list) (slot : string option)
  : binary_handle =
  let name = Option.value slot ~default:"" in
  let def = List.assoc_opt name slots in
  let inactive what () =
    fail "binary_feature_inactive"
      ("The binary slot \"" ^ name ^ "\" of entity \"" ^ ent.e_name ^ "\" cannot " ^ what ^
       " without the binary feature; in core it answers bytes() and put().") in
  let direction way =
    match def with
    | None -> fail "binary_slot_unknown"
                ("Entity \"" ^ ent.e_name ^ "\" has no binary slot \"" ^ name ^ "\".")
    | Some d ->
      (match (if way = "read" then d.sl_read else d.sl_write) with
       | Some op -> (d, op)
       | None -> fail "binary_slot_direction"
                   ("The binary slot \"" ^ name ^ "\" of entity \"" ^ ent.e_name ^
                    "\" cannot be " ^ (if way = "read" then "read" else "written") ^ ".")) in
  let select d = if d.sl_action = "" then empty_map () else jo [("$action", Str d.sl_action)] in
  let call way =
    let (d, op) = direction way in
    { bc_entity = ent; bc_slot = name; bc_op = op; bc_select = select d; bc_direction = way } in
  (* With the binary feature active every call is the feature's; without it,
   * only whole, in-memory bodies move. *)
  let feature what =
    match ent.e_client.cl_binary with
    | Some api -> api
    | None -> inactive what () in
  let opts_of = function Some (Map _ as m) -> m | _ -> empty_map () in
  {
    bh_name = name;
    bh_bytes = (fun ?opts ?(ctrl = Noval) () ->
        let c = call "read" in
        match ent.e_client.cl_binary with
        | Some api -> api.ba_bytes c (opts_of opts) ctrl
        | None ->
          (match getp (opts_of opts) "range" with Noval | Null -> () | _ -> inactive "read a range" ());
          let transfer = jo [("slot", Str name); ("direction", Str "read")] in
          (match c.bc_op with
           | "load" -> ignore (ent.e_load c.bc_select (with_transfer ctrl transfer))
           | other -> fail "binary_slot_direction" ("A binary slot cannot be read by " ^ other ^ "."));
          match getp transfer "bytes" with Str s -> s | _ -> "");
    bh_put = (fun ?opts ?(ctrl = Noval) src ->
        let c = call "write" in
        match ent.e_client.cl_binary with
        | Some api -> api.ba_put c src (opts_of opts) ctrl
        | None ->
          let transfer = jo [("slot", Str name); ("direction", Str "write")] in
          let sources = [(Sdk_binary.raw_body_key, src)] in
          let run = match c.bc_op with
            | "create" -> ent.e_create | "patch" -> ent.e_patch | _ -> ent.e_update in
          ignore (run ~sources c.bc_select (with_transfer ctrl transfer));
          ent);
    bh_stream = (fun ?opts ?(ctrl = Noval) () ->
        let api = feature "stream" in api.ba_stream (call "read") (opts_of opts) ctrl);
    bh_open = (fun ?opts ?(ctrl = Noval) () ->
        let api = feature "open" in api.ba_stream (call "read") (opts_of opts) ctrl);
    bh_pipe = (fun ?opts ?(ctrl = Noval) sink ->
        let api = feature "pipe" in api.ba_pipe (call "read") sink (opts_of opts) ctrl);
    bh_save = (fun ?opts ?(ctrl = Noval) path ->
        let api = feature "save" in api.ba_save (call "read") path (opts_of opts) ctrl);
    bh_save_into = (fun ?opts ?(ctrl = Noval) dir ->
        let api = feature "saveInto" in api.ba_save_into (call "read") dir (opts_of opts) ctrl);
    bh_info = (fun () ->
        if def = None then
          fail "binary_slot_unknown" ("Entity \"" ^ ent.e_name ^ "\" has no binary slot \"" ^ name ^ "\".");
        match ent.e_client.cl_binary with
        | Some api -> api.ba_info ent name
        | None -> None);
    bh_save_resume = (fun ?opts ?(ctrl = Noval) path token ->
        let api = feature "save" in api.ba_save_resume (call "read") path token (opts_of opts) ctrl);
    (* The resume token of this slot's last download kept partial, if any. *)
    bh_token = (fun () ->
        if def = None then
          fail "binary_slot_unknown" ("Entity \"" ^ ent.e_name ^ "\" has no binary slot \"" ^ name ^ "\".");
        match ent.e_client.cl_binary with
        | Some api -> api.ba_token ent name
        | None -> None);
  }

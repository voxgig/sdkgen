(* ProjectName SDK file content: the source a caller builds, the lift of a
 * point's binary fields out of the request data, and the items a form or
 * multipart body carries. Nothing here reads a path. *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers

let raw_body_key = "$body"

(* The one source core builds. A string is its own bytes: OCaml's string is
 * the byte carrier, so UTF-8 text is already its encoding. *)
let bytes ?name ?type_ (data : string) : binary_source =
  { bs_kind = "bytes"; bs_data = data; bs_name = name;
    bs_type = (match type_ with Some "" -> None | t -> t);
    bs_size = Some (String.length data); bs_replayable = true;
    bs_spent = (fun () -> false);
    bs_open = (fun () ->
        let given = ref false in
        fun () -> if !given then None else (given := true; Some data)) }

(* A source serialised anywhere is described, never copied, and never names
 * a path. *)
let describe (src : binary_source) : value =
  let desc = jo [("binary$", Str src.bs_kind)] in
  (match src.bs_size with Some n -> setp desc "size" (vint_of n) | None -> ());
  (match src.bs_type with Some t -> setp desc "type" (Str t) | None -> ());
  desc

let inactive (what : string) (plugin : string) : exn =
  Sdk_error_exc (mk_error "binary_feature_inactive"
                   (what ^ " needs the binary feature's " ^ plugin ^
                    " plugin, which this SDK does not have active."))

(* A client's source constructors beyond bytes belong to a plugin of the
 * binary feature, reached through the client while the feature is active. *)
let stream (client : sdk_client) ?size ?name ?type_ (reader : unit -> string option)
  : binary_source =
  let found = match client.cl_binary with
    | Some api -> List.find_map (function Stream_plugin p -> Some p | _ -> None) api.ba_plugins
    | None -> None in
  match found with
  | Some p -> p.sm_source ?size ?name ?type_ reader
  | None -> raise (inactive "binary.stream()" "stream")

let path (client : sdk_client) ?name ?type_ (file : string) : binary_source =
  let found = match client.cl_binary with
    | Some api -> List.find_map (function Fs_plugin p -> Some p | _ -> None) api.ba_plugins
    | None -> None in
  match found with
  | Some p -> p.fp_source ?name ?type_ file
  | None -> raise (inactive "binary.path()" "fs")

(* ---- body plans ---- *)

let in_memory (src : binary_source) : bool = src.bs_kind = "bytes"

let plan_size (plan : body_plan) : int option =
  List.fold_left (fun acc part -> match acc, part with
      | None, _ -> None
      | Some n, PBytes b -> Some (n + String.length b)
      | Some n, PSource s -> Option.map (( + ) n) s.bs_size) (Some 0) plan.bp_parts

let plan_replayable (plan : body_plan) : bool =
  List.for_all (function PSource s -> s.bs_replayable | PBytes _ -> true) plan.bp_parts

let plan_spent (plan : body_plan) : bool =
  List.exists (function PSource s -> s.bs_spent () | PBytes _ -> false) plan.bp_parts

let describe_plan (plan : body_plan) : value =
  let desc = jo [("binary$", Str "stream")] in
  (match plan_size plan with Some n -> setp desc "size" (vint_of n) | None -> ());
  (match plan.bp_type with Some t -> setp desc "type" (Str t) | None -> ());
  desc

let num_of (v : value) : int = match v with Num n -> int_of_float n | _ -> 0

let spent_error () : sdk_error =
  mk_error "binary_source_spent"
    "A stream source is read once, and this one has been: build a new one to send it again."

(* One attempt's body: counts each chunk into the transfer record and ticks
 * its progress. What a source raises is kept on the plan, then raised. *)
let plan_open (ctx : ctx) (plan : body_plan) : unit -> string option =
  let transfer = ctx.c_ctrl.ctrl_transfer in
  let tracked = match transfer with Map _ -> true | _ -> false in
  if tracked then begin
    setp transfer "attempt" (vint_of (num_of (getp transfer "attempt") + 1));
    setp transfer "count" (vint_of 0)
  end;
  let parts = ref plan.bp_parts in
  let reader : (unit -> string option) option ref = ref None in
  let count chunk =
    if tracked then begin
      setp transfer "count" (vint_of (num_of (getp transfer "count") + String.length chunk));
      (match getp transfer "tick" with Func _ as f -> ignore (call_vfn f Noval) | _ -> ())
    end;
    Some chunk in
  let rec next () =
    match !reader with
    | Some read ->
      (match read () with
       | Some "" -> next ()
       | Some chunk -> count chunk
       | None -> reader := None; next ())
    | None ->
      (match !parts with
       | [] -> None
       | part :: rest ->
         parts := rest;
         (match part with
          | PSource s -> reader := Some (s.bs_open ()); next ()
          | PBytes "" -> next ()
          | PBytes b -> count b)) in
  fun () ->
    try next ()
    with
    | Sdk_error_exc e | Body_error e -> plan.bp_failure <- Some e; raise (Sdk_error_exc e)
    | Failure msg ->
      let e = mk_error "binary_source_refused" msg in
      plan.bp_failure <- Some e; raise (Sdk_error_exc e)

let header_value (headers : value) (name : string) : string =
  let want = String.lowercase_ascii name in
  match List.find_opt (fun k -> String.lowercase_ascii k = want) (keysof headers) with
  | Some k ->
    (match getp headers k with
     | Str s -> s
     | Noval | Null -> ""
     | v -> js_string v)
  | None -> ""

(* The data keys whose values are file content: a multipart or form body's
 * binary fields, and the whole of a raw body. *)
let binary_names (point : value) : string list =
  let body = getp point "body" in
  match getp body "kind" with
  | Str "raw" -> [raw_body_key]
  | Str ("multipart" | "form") ->
    (match getp body "fields" with
     | List r ->
       List.filter_map (fun f ->
           match getp f "binary", getp f "name" with
           | Bool true, Str n -> Some n
           | _ -> None) !r
     | _ -> [])
  | _ -> []

let source_refused (where : string) : sdk_error =
  mk_error "binary_source_refused"
    ("A binary source was passed in \"" ^ where ^
     "\", which is not a field the operation declares binary.")

(* Closed union: a source cannot sit inside the data, so there is nothing to
 * walk for one. A source passed under a name the point does not declare
 * binary is refused instead; a data value under a binary name is content. *)
let lift_sources (ctx : ctx) : sdk_error option =
  match ctx.c_sources with
  | Some _ -> None
  | None ->
    let names = binary_names ctx.c_point in
    match List.find_opt (fun (n, _) -> not (List.mem n names)) ctx.c_given with
    | Some (n, _) -> Some (source_refused n)
    | None ->
      let reqdata = ctx.c_reqdata in
      let keys = match reqdata with Map _ -> keysof reqdata | _ -> [] in
      let present = List.filter (fun n -> List.mem n keys) names in
      let from_data = List.filter_map (fun n ->
          if List.mem_assoc n ctx.c_given then None
          else Some (n, LValue (getp reqdata n))) present in
      if present <> [] then begin
        let copy = empty_map () in
        List.iter (fun k -> if not (List.mem k present) then setp copy k (getp reqdata k)) keys;
        ctx.c_reqdata <- copy
      end;
      ctx.c_sources <- Some (List.map (fun (n, s) -> (n, LSource s)) ctx.c_given @ from_data);
      None

(* A response the model declares to be bytes is read only through the
 * entity's binary handle, never into its data. *)
let bytes_refused (ctx : ctx) : sdk_error option =
  let response = getp ctx.c_point "response" in
  match getp response "kind", getp response "binary", ctx.c_ctrl.ctrl_transfer with
  | Str "raw", Bool true, (Noval | Null) ->
    let slot = match getp (getp ctx.c_point "select") "$action" with
      | Str a -> "Some \"" ^ a ^ "\""
      | _ -> "None" in
    Some (mk_error "binary_sink_required"
            ("Operation \"" ^ ctx.c_op.op_name ^ "\" on entity \"" ^ ctx.c_op.op_entity ^
             "\" answers bytes, which never enter the entity's data: read them with " ^
             "(entity.e_binary (" ^ slot ^ ")).bh_bytes ()."))
  | _ -> None

type body_item = {
  it_name : string;
  it_field : value;
  it_value : lifted;
  it_binary : bool;
}

(* A plain value as the text of a form pair or a multipart part. *)
let item_text (v : value) : string =
  match v with
  | Str s -> s
  | Num n when is_integer_f n -> Printf.sprintf "%.0f" n
  | Num n -> num_to_string n
  | Bool b -> if b then "true" else "false"
  | _ -> json_encode v

(* The values a form or multipart body carries, in wire order: the fields the
 * model declares, in its order, then any other key of the data, in code
 * point order. An array repeats its field per item, or is one value joined
 * by the field's `join`; an absent or null value sends nothing. *)
let body_items (body : value) (data : value) (lifted : (string * lifted) list) : body_item list =
  let fields = match getp body "fields" with
    | List r -> List.filter (fun f -> match getp f "name" with Str _ -> true | _ -> false) !r
    | _ -> [] in
  let fname f = match getp f "name" with Str n -> n | _ -> "" in
  let declared = List.map fname fields in
  let keys = match data with Map _ -> keysof data | _ -> [] in
  let names =
    List.filter (fun n -> List.mem n keys || List.mem_assoc n lifted) declared
    @ List.sort compare (List.filter (fun k -> not (List.mem k declared)) keys) in
  List.concat_map (fun name ->
      let field = match List.find_opt (fun f -> fname f = name) fields with
        | Some f -> f
        | None -> jo [("name", Str name)] in
      let file = getp field "binary" = Bool true in
      let item v = { it_name = name; it_field = field; it_value = v; it_binary = file } in
      let of_value v = match v with
        | Noval | Null -> []
        | List r ->
          let present = List.filter (fun x -> not (is_nullish x)) !r in
          (match getp field "join" with
           | Str sep when not file ->
             [item (LValue (Str (String.concat sep (List.map item_text present))))]
           | _ -> List.map (fun x -> item (LValue x)) present)
        | v -> [item (LValue v)] in
      match List.filter (fun (n, _) -> n = name) lifted with
      | [] -> of_value (getp data name)
      | given ->
        List.concat_map (fun (_, l) -> match l with
            | LSource _ -> [item l]
            | LValue v -> of_value v) given)
    names

(* The bytes a transfer moved, for a record of it; never the bytes
 * themselves: its count, else a read's in-memory bytes, else the request
 * body's size. *)
let transfer_moved (ctx : ctx) : (string * string * int) option =
  match ctx.c_ctrl.ctrl_transfer with
  | Map _ as t ->
    let direction = match getp t "direction" with Str d -> d | _ -> "" in
    let bytes = match getp t "count" with
      | Num n -> int_of_float n
      | _ ->
        if direction = "read" then (match getp t "bytes" with Str b -> String.length b | _ -> 0)
        else match ctx.c_spec with
          | Some sp -> (match sp.sp_plan with
              | Some plan -> Option.value (plan_size plan) ~default:0
              | None -> (match sp.sp_body with Str b -> String.length b | _ -> 0))
          | None -> 0 in
    Some ((match getp t "slot" with Str sl -> sl | _ -> ""), direction, bytes)
  | _ -> None

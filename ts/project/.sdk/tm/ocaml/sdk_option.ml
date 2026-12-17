(* ProjectName SDK utility: option *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers

(* Each option in slot order, then what make_options derives, in the slots after. *)
let entries =
  let sorted = Array.copy Sdk_schema.option_table in
  Array.sort (fun a b -> compare a.oe_slot b.oe_slot) sorted;
  sorted

let size = Array.length entries

let derived_featureorder = { blank_option with oe_slot = size }
let derived_testmode = { blank_option with oe_slot = size + 1 }
let derived_scheme = { blank_option with oe_slot = size + 2 }
let derived_allowmethod = { blank_option with oe_slot = size + 3 }
let derived_allowop = { blank_option with oe_slot = size + 4 }

let by_id : (string, option_entry) Hashtbl.t = Hashtbl.create 256

(* Each feature's options by the key its source reads. *)
let by_feature : (string * string, option_entry) Hashtbl.t = Hashtbl.create 256

(* The active options by the path a caller sets them at. *)
let by_path : (string, option_entry) Hashtbl.t = Hashtbl.create 256

let () =
  Array.iter (fun e ->
      Hashtbl.replace by_id e.oe_id e;
      (match e.oe_feature, e.oe_key with
       | Some name, Some key -> Hashtbl.replace by_feature (name, key) e
       | _ -> ());
      if e.oe_active then Hashtbl.replace by_path e.oe_path e) entries

(* An option's entry by id. One this SDK has no record of reads as unset. *)
let entry (id : string) : option_entry =
  match Hashtbl.find_opt by_id id with
  | Some e -> e
  | None -> { blank_option with oe_id = id; oe_path = id; oe_keys = String.split_on_char '.' id }

(* Where a caller sets an option, by its id. *)
let path (id : string) : string = (entry id).oe_path

let feature_entry (name : string) (key : string) : option_entry option =
  Hashtbl.find_opt by_feature (name, key)

(* The value at a path through nested maps; a stored null stays null. *)
let rec walk (node : value) (keys : string list) : value =
  match keys, node with
  | [], _ -> node
  | key :: rest, Map _ -> walk (getprop_raw node key) rest
  | _ -> Noval

let is_set (node : value) (keys : string list) : bool =
  match walk node keys with Noval -> false | _ -> true

(* Sets a value at a path, making the maps on the way. *)
let place (node : value) (keys : string list) (v : value) : unit =
  let rec go node keys =
    match keys with
    | [] -> ()
    | [last] -> setp node last v
    | key :: rest ->
      let next = match getprop_raw node key with
        | Map _ as m -> m
        | _ -> let m = empty_map () in setp node key m; m in
      go next rest in
  match node with Map _ -> go node keys | _ -> ()

(* Removes the value at a path, where there is one. *)
let unplace (node : value) (keys : string list) : unit =
  let rec go node keys =
    match keys, node with
    | [last], Map _ -> ignore (delprop node (Str last))
    | key :: rest, Map _ -> go (getprop_raw node key) rest
    | _ -> () in
  go node keys

(* The names a comma-separated allow option lists, upper-cased. *)
let allow_set (list : value) : value =
  let set = empty_map () in
  (match list with
   | Str names ->
     List.iter (fun name ->
         let name = String.uppercase_ascii (String.trim name) in
         if name <> "" then setp set name (Bool true))
       (String.split_on_char ',' names)
   | _ -> ());
  set

let allows (set : value) (item : string) : bool =
  item <> "" && (match set with
      | Map _ -> is_set set [String.uppercase_ascii item]
      | _ -> false)

(* An option as make_options reads it from an options map. *)
let read_options (options : value) (e : option_entry) : value =
  if e.oe_slot = derived_allowmethod.oe_slot then allow_set (walk options (entry "allow.method").oe_keys)
  else if e.oe_slot = derived_allowop.oe_slot then allow_set (walk options (entry "allow.op").oe_keys)
  else if not e.oe_active then e.oe_default
  else walk options e.oe_keys

let slot (table : value array) (at : int) : value =
  if 0 <= at && at < Array.length table then table.(at) else Noval

(* A context built by hand has no table: its options map is read as
 * make_options would read it, else its client's table, else its client's options. *)
let untabled (ctx : ctx) (e : option_entry) : value =
  let client_table = match ctx.c_client with
    | Some cl -> (match cl.cl_rootctx with Some root -> root.c_optable | None -> None)
    | None -> None in
  match ctx.c_options, client_table, ctx.c_client with
  | (Noval | Null), Some table, _ -> slot table e.oe_slot
  | (Noval | Null), None, Some cl -> read_options (client_options_map cl) e
  | options, _, _ -> read_options options e

(* An option's value, from the table the client's context carries. *)
let option (ctx : ctx) (e : option_entry) : value =
  if e.oe_slot < 0 then Noval
  else match ctx.c_optable with
    | Some table -> slot table e.oe_slot
    | None -> untabled ctx e

let config_option (ctx : ctx) (e : option_entry) : value =
  walk (getp ctx.c_config "options") e.oe_keys

(* The option a caller sets at a path, as the config's `needs` names it. *)
let option_at (ctx : ctx) (at : string) : value =
  match Hashtbl.find_opt by_path at with Some e -> option ctx e | None -> Noval

(* A feature's option by the key its source reads. *)
let feature_option (ctx : ctx) (name : string) (key : string) : value =
  match feature_entry name key with
  | Some e -> option ctx e
  | None -> walk (option ctx (entry "feature")) [name; key]

let feature_path (name : string) (key : string) : string =
  match feature_entry name key with
  | Some e -> e.oe_path
  | None -> path "feature" ^ "." ^ name ^ "." ^ key

(* One predicate for the constructor's credential check and the mark a call carries. *)
let secrets_active (ctx : ctx) : bool = is_true (feature_option ctx "secrets" "active")

(* A feature's options in the shape its own model declares, wherever a project sets them. *)
let feature_options (ctx : ctx) (name : string) : value =
  let out = empty_map () in
  (match walk (option ctx (entry "feature")) [name] with
   | Map _ as given -> List.iter (fun k -> setp out k (getprop_raw given k)) (keysof given)
   | _ -> ());
  let own = List.filter (fun e -> e.oe_feature = Some name) (Array.to_list entries) in
  let prefix = (entry "feature").oe_keys @ [name] in
  let rec under prefix keys = match prefix, keys with
    | [], rest -> Some rest
    | p :: ps, k :: ks when p = k -> under ps ks
    | _ -> None in
  (* Every moved key goes before any is restored, since options may swap paths. *)
  List.iter (fun e ->
      match under prefix e.oe_keys with
      | Some (first :: _ as rest) when e.oe_key <> None && rest <> [Option.get e.oe_key] ->
        ignore (delprop out (Str first))
      | _ -> ()) own;
  List.iter (fun e ->
      match option ctx e, e.oe_key with
      | Noval, _ | _, None -> ()
      | v, Some key -> setp out key v) own;
  out

(* Each option read once at its path, or its default where it is off, then the derived values. *)
let make_option_table (opts : value) ~(featureorder : string list) ~(testmode : bool)
    ~(scheme : value) ~(allowmethod : value) ~(allowop : value) : value array =
  Array.append
    (Array.map (fun e -> if e.oe_active then walk opts e.oe_keys else clone e.oe_default) entries)
    [| lst (List.map (fun s -> Str s) featureorder); Bool testmode; scheme; allowmethod; allowop |]

(* Where a caller set a moved or retired option: the first, by id. *)
let refused_option (opts : value) : (option_entry * string * bool) option =
  let rec find i =
    if i >= size then None
    else
      let e = entries.(i) in
      match List.find_opt (fun at -> is_set opts (String.split_on_char '.' at)) e.oe_was with
      | Some at -> Some (e, at, true)
      | None when e.oe_retired <> None && is_set opts e.oe_keys -> Some (e, e.oe_path, false)
      | None -> find (i + 1) in
  find 0

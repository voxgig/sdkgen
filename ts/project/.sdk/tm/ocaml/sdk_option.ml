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
let derived_set = { blank_option with oe_slot = size + 2 }
let derived_allowmethod = { blank_option with oe_slot = size + 3 }
let derived_allowop = { blank_option with oe_slot = size + 4 }
(* A base the caller gave wins over a point's servers; its variables fill theirs. *)
let derived_server = { blank_option with oe_slot = size + 5 }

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

(* Sets a value at a path, making the maps absent on the way. A value on the
   way that is not a map is left for validation to refuse. *)
let place (node : value) (keys : string list) (v : value) : unit =
  let rec go node keys =
    match keys with
    | [] -> ()
    | [last] -> setp node last v
    | key :: rest ->
      match getprop_raw node key with
      | Map _ as m -> go m rest
      | Noval | Null -> let m = empty_map () in setp node key m; go m rest
      | _ -> () in
  match node with Map _ -> go node keys | _ -> ()

(* Removes the value at a path, where there is one. *)
let unplace (node : value) (keys : string list) : unit =
  let rec go node keys =
    match keys, node with
    | [last], Map _ -> ignore (delprop node (Str last))
    | key :: rest, Map _ -> go (getprop_raw node key) rest
    | _ -> () in
  go node keys

(* An option's default: its record's own, else the option spec's. *)
let initial (id : string) : value =
  let e = entry id in
  match e.oe_default with
  | Noval -> walk (Sdk_schema.opt_spec_value ()) e.oe_keys
  | d -> clone d

(* The names an allow option lists, trimmed and upper-cased. *)
let allow_set (list : value) : value =
  let set = empty_map () in
  (match list with
   | List r ->
     List.iter (function
         | Str name ->
           let name = String.trim name in
           if name <> "" then setp set (String.uppercase_ascii name) (Bool true)
         | _ -> ()) !r
   | _ -> ());
  set

(* A list option as a message prints it: its items joined by commas. *)
let listed (list : value) : string =
  match list with
  | List r -> String.concat "," (List.map (fun v -> match v with Str s -> s | v -> stringify v) !r)
  | _ -> ""

let allows (set : value) (item : string) : bool =
  item <> "" && (match set with
      | Map _ -> is_set set [String.uppercase_ascii item]
      | _ -> false)

(* An option as make_options reads it from an options map. *)
let rec read_options (options : value) (e : option_entry) : value =
  if e.oe_slot = derived_allowmethod.oe_slot then allow_set (walk options (entry "allow.method").oe_keys)
  else if e.oe_slot = derived_allowop.oe_slot then allow_set (walk options (entry "allow.op").oe_keys)
  else if e.oe_slot = derived_server.oe_slot then
    jo [("base", Bool true); ("variable", read_options options (entry "server.variable"))]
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
  | (Noval | Null), None, Some cl -> read_options (client_options cl) e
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
let secrets_active (ctx : ctx) : bool =
  is_true (feature_option ctx "secrets" "active")
  || is_true (feature_option ctx "station" "active")

(* The set the client chose, else the API's first; Noval where it declares none. *)
let declared_set (ctx : ctx) : value =
  match option ctx derived_set with
  | Map _ as chosen -> chosen
  | _ -> (match getp ctx.c_config "sets" with
      | List { contents = first :: _ } -> first
      | _ -> Noval)

(* The client's set of schemes, none where auth is off; declared_set either way. *)
let auth_set (ctx : ctx) : value =
  if option ctx (entry "auth.active") = Bool false then Noval
  else declared_set ctx

(* The schemes of a set, none where it has no list. *)
let schemes_of (set : value) : value list =
  match getp set "scheme" with
  | List r -> List.filter (fun s -> match s with Map _ -> true | _ -> false) !r
  | _ -> []

(* Kept for a project's own code: the first scheme of the client's set, as the
 * config's schemes list it. *)
let declared_scheme (ctx : ctx) : value =
  match schemes_of (declared_set ctx) with
  | [] -> Noval
  | first :: _ ->
    (match getp ctx.c_config "schemes" with
     | List r ->
       (match List.find_opt (fun s -> getp s "name" = getp first "name") !r with
        | Some s -> s
        | None -> first)
     | _ -> first)

let scheme (ctx : ctx) : value =
  if option ctx (entry "auth.active") = Bool false then Noval
  else declared_scheme ctx

(* The slot of each kind that holds the credential. *)
let credential_slot = [("apikey", "key"); ("bearer", "token"); ("basic", "user"); ("hmac", "id");
                       ("client", "token"); ("refresh", "token")]

(* A scheme's slots in the order the generator declares them. *)
let slot_order = ["key"; "token"; "user"; "id"; "pass"; "secret"; "refresh"; "scope"]

(* The option ids a scheme's slots bind, in slot order. *)
let slot_ids (of_scheme : value) : string list =
  let slots = getp of_scheme "slot" in
  let rank k = let rec at i = function
      | [] -> List.length slot_order
      | x :: rest -> if x = k then i else at (i + 1) rest in at 0 slot_order in
  List.filter_map (fun k -> match getp slots k with Str id when id <> "" -> Some id | _ -> None)
    (List.stable_sort (fun a b -> compare (rank a) (rank b)) (keysof slots))

(* The id of the option a scheme's slot binds; the credential's slot by default. *)
let slot_id ?name (of_scheme : value) : string option =
  let kind = match getp of_scheme "kind" with Str k -> k | _ -> "" in
  let one = match name with Some n -> Some n | None -> List.assoc_opt kind credential_slot in
  match one with
  | Some one -> (match getp (getp of_scheme "slot") one with Str id when id <> "" -> Some id | _ -> None)
  | None -> None

(* A credential's value: what the secrets feature resolved, else the option's.
 * The feature answers through the context's shared map, compiled after this. *)
let held_option (ctx : ctx) (id : string option) : value =
  match id with
  | None -> Noval
  | Some one ->
    (match call_vfn (getp ctx.c_shared "secrets") (Str one) with
     | Str s when s <> "" -> Str s
     | _ -> option ctx (entry one))

(* A feature's options in the shape its own model declares, wherever a project sets them. *)
let feature_options (ctx : ctx) (name : string) : value =
  let out = empty_map () in
  (match clone (walk (option ctx (entry "feature")) [name]) with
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
      match under prefix e.oe_keys, e.oe_key with
      | Some (first :: _ as rest), Some key when rest <> String.split_on_char '.' key ->
        ignore (delprop out (Str first))
      | _ -> ()) own;
  List.iter (fun e ->
      match option ctx e, e.oe_key with
      | Noval, _ | _, None -> ()
      | v, Some key -> place out (String.split_on_char '.' key) v) own;
  out

(* Each option read once at its path, or its default where it is off, then the derived values. *)
let make_option_table (opts : value) ~(featureorder : string list) ~(testmode : bool)
    ~(set : value) ~(allowmethod : value) ~(allowop : value) ~(server : value) : value array =
  Array.append
    (Array.map (fun e -> if e.oe_active then walk opts e.oe_keys else clone e.oe_default) entries)
    [| lst (List.map (fun s -> Str s) featureorder); Bool testmode; set; allowmethod; allowop; server |]

(* An option a caller set in a form or at a path the client no longer takes:
 * refused with rf_code, as "the <rf_at> option <rf_text>". *)
type refusal = { rf_code : string; rf_at : string; rf_text : string }

(* Under a path that holds options, a map is the former one where a key
 * begins none of their paths. *)
let begins_path (at : string) (key : string) : bool =
  let under = String.split_on_char '.' at @ [key] in
  let rec prefix a b = match a, b with
    | [], _ -> true
    | x :: xs, y :: ys when x = y -> prefix xs ys
    | _ -> false in
  Array.exists (fun e -> e.oe_active && prefix under e.oe_keys) entries

(* A value's JSON kind, by the names the option records use. *)
let kind_of (v : value) : string =
  match v with
  | Null -> "null" | List _ -> "list" | Map _ -> "map" | Str _ -> "string"
  | Num _ -> "number" | Bool _ -> "boolean" | _ -> "other"

(* Whether a value has the JSON kind an option took before. *)
let former (v : value) (earlier : option_earlier) : bool =
  match earlier.oee_from, v with
  | "null", Null | "list", List _ | "string", Str _ | "number", Num _ | "boolean", Bool _ -> true
  | "map", Map _ -> List.exists (fun k -> not (begins_path earlier.oee_at k)) (keysof v)
  | _ -> false

(* The paths of every option an earlier path became, sorted. *)
let moved_to (at : string) : string =
  let paths = List.filter_map (fun e ->
      if e.oe_active && List.mem at e.oe_was then Some e.oe_path else None)
      (Array.to_list entries) in
  String.concat " or " (List.sort compare paths)

(* The refusal for the deepest path set in a former form, at an earlier path,
 * at all where retired, or where no scheme reads it, the first in slot order
 * of paths as deep. *)
let refused_option (opts : value) : refusal option =
  let depth path = List.length (String.split_on_char '.' path) in
  let refused = ref None in
  let deeper at = match !refused with
    | None -> true
    | Some r -> depth r.rf_at < depth at in
  Array.iter (fun e ->
      (match e.oe_earlier with
       | Some er when deeper er.oee_at ->
         (match walk opts (String.split_on_char '.' er.oee_at) with
          | Noval -> ()
          | v when former v er ->
            refused := Some { rf_code = er.oee_code; rf_at = er.oee_at; rf_text = er.oee_text }
          | _ -> ())
       | _ -> ());
      if e.oe_active then
        List.iter (fun at ->
            if deeper at && is_set opts (String.split_on_char '.' at) then
              refused := Some { rf_code = "option_moved"; rf_at = at;
                                rf_text = "has moved: set " ^ moved_to at ^ " instead" })
          e.oe_was;
      (match e.oe_retired with
       | Some reason when deeper e.oe_path && is_set opts e.oe_keys ->
         refused := Some { rf_code = "option_retired"; rf_at = e.oe_path;
                           rf_text = "is retired" ^ (if reason = "" then "" else ": " ^ reason) }
       | _ -> ());
      (match e.oe_unused with
       | Some reason ->
         (* A former path an active option lists has moved instead. *)
         List.iter (fun at ->
             if deeper at && is_set opts (String.split_on_char '.' at) && moved_to at = "" then
               refused := Some { rf_code = "option_unused"; rf_at = at;
                                 rf_text = "is not used: " ^ reason })
           (e.oe_path :: e.oe_was)
       | None -> ()))
    entries;
  !refused

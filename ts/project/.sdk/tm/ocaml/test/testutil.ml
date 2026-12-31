(* Minimal test harness (no third-party deps): each test case is registered
 * and run at module-init time via `test`, recording pass/fail; a final
 * summary module prints counts and exits non-zero on any failure. *)

open Voxgig_struct
open Sdk_types

let npass = ref 0
let nfail = ref 0
let failures : string list ref = ref []

let fail_msg (e : exn) : string =
  match e with
  | Sdk_error_exc er -> er.err_msg
  | Failure m -> m
  | e -> Printexc.to_string e

let test (name : string) (f : unit -> unit) : unit =
  try f (); incr npass
  with e -> incr nfail; failures := (name ^ " :: " ^ fail_msg e) :: !failures

let check (name : string) (cond : bool) : unit =
  if not cond then failwith name

let check_int (name : string) (got : int) (expected : int) : unit =
  if got <> expected then failwith (Printf.sprintf "%s: expected %d, got %d" name expected got)

let check_str (name : string) (got : string) (expected : string) : unit =
  if got <> expected then failwith (Printf.sprintf "%s: expected %S, got %S" name expected got)

(* value equality that tolerates Func (physical) instead of raising *)
let rec veq (a : value) (b : value) : bool =
  match a, b with
  | Noval, Noval | Null, Null -> true
  | Bool x, Bool y -> x = y
  | Num x, Num y -> x = y
  | Str x, Str y -> x = y
  | List x, List y -> List.length !x = List.length !y && List.for_all2 veq !x !y
  | Map x, Map y ->
    List.length x.entries = List.length y.entries
    && List.for_all (fun (k, v) -> match omap_get y k with Some w -> veq v w | None -> false) x.entries
  | Func _, Func _ -> a == b
  | _ -> false

(* ---- options where this SDK's model sets them ---- *)

(* Each option the model moves, from where the generator sets it to where the
 * model does, or back; deepest first. *)
let moves (to_path : bool) : (string * string) list =
  let pairs = List.filter_map (fun e ->
      match e.oe_home with
      | Some home -> Some (if to_path then (home, e.oe_path) else (e.oe_path, home))
      | None -> None) (Array.to_list Sdk_option.entries) in
  let depth (from, _) = List.length (String.split_on_char '.' from) in
  List.stable_sort (fun a b -> compare (depth b) (depth a)) pairs

let renamed (path : string) (moves : (string * string) list) : string =
  let found = List.fold_left (fun found (from, to_) ->
      if (path = from || starts_with path (from ^ "."))
         && (match found with None -> true | Some (longest, _) -> String.length from > String.length longest)
      then Some (from, to_) else found) None moves in
  match found with
  | Some (from, to_) -> to_ ^ String.sub path (String.length from) (String.length path - String.length from)
  | None -> path

let home_of (path : string) : string = renamed path (moves false)

(* The options a scheme's slots bind, a key or user slot before a secret. *)
let slot_ids (scheme : value) : string list =
  let order = ["key"; "token"; "user"; "id"; "pass"; "secret"] in
  let rank slot = let rec at i = function
      | [] -> i | s :: rest -> if s = slot then i else at (i + 1) rest in at 0 order in
  match Sdk_helpers.getp scheme "slot" with
  | Map m ->
    List.filter_map (fun (slot, id) -> match id with Str id -> Some (slot, id) | _ -> None) m.entries
    |> List.stable_sort (fun (a, _) (b, _) -> compare (rank a) (rank b))
    |> List.map snd
  | _ -> []

let maps (listed : value) : value list =
  match listed with
  | List r -> List.filter (function Map _ -> true | _ -> false) !r
  | _ -> []

(* The maps a list of the config holds at a key. *)
let config_list (key : string) : value list = maps (Sdk_helpers.getp (Sdk_config.make_config ()) key)

(* The API's sets of schemes, none where it declares no auth. *)
let sets () : value list = config_list "sets"

(* The schemes of a set, in order. *)
let schemes_of (set : value) : value list = Sdk_option.schemes_of set

(* A set's options, scheme by scheme; of a scheme that refreshes its token, the token. *)
let set_ids (set : value) : string list =
  List.fold_left (fun ids scheme ->
      let each = match Sdk_helpers.getp scheme "kind" with
        | Str ("client" | "refresh") ->
          (match Sdk_helpers.getpath_s scheme "slot.token" with Str t -> [t] | _ -> [])
        | _ -> slot_ids scheme in
      ids @ List.filter (fun id -> not (List.mem id ids)) each) [] (schemes_of set)

(* Each option a slot of a scheme of the API binds, once. *)
let every_slot () : string list =
  List.fold_left (fun ids scheme ->
      let slot = Sdk_helpers.getp scheme "slot" in
      List.fold_left (fun ids key -> match Sdk_helpers.getp slot key with
          | Str id when not (List.mem id ids) -> ids @ [id]
          | _ -> ids) ids (keysof slot))
    [] (config_list "schemes" @ List.concat_map schemes_of (sets ()))

(* The option ids the first set binds, else the first scheme. *)
let bound_ids : string list =
  match sets () with
  | first :: _ -> set_ids first
  | [] -> (match config_list "schemes" with first :: _ -> slot_ids first | [] -> [])

(* Each option by its id and by each path it was set at. A former path several
 * options list names the one the first scheme binds, else the first. *)
let by_name : (string, option_entry) Hashtbl.t = Hashtbl.create 256

let names : string list =
  let order = ref [] in
  let name n e =
    if not (Hashtbl.mem by_name n) then order := n :: !order;
    Hashtbl.replace by_name n e in
  Array.iter (fun e -> name e.oe_id e) Sdk_option.entries;
  let claims e = if List.mem e.oe_id bound_ids then 0 else 1 in
  List.iter (fun e -> List.iter (fun was ->
      match Hashtbl.find_opt by_name was with
      | Some held when held.oe_active -> ()
      | _ -> name was e) e.oe_was)
    (List.stable_sort (fun a b -> compare (claims a, a.oe_slot) (claims b, b.oe_slot))
       (Array.to_list Sdk_option.entries));
  List.rev !order

(* The earlier names a message can quote: camel-cased or dotted, never a word. *)
let quoted : string list =
  List.filter (fun n ->
      n <> (Hashtbl.find by_name n).oe_id
      && String.exists (fun c -> c = '.' || ('A' <= c && c <= 'Z')) n) names
  |> List.stable_sort (fun a b -> compare (String.length b) (String.length a))

(* A feature's option by the key its source reads, where no id or former path names it. *)
let by_key : (string, string) Hashtbl.t =
  let table = Hashtbl.create 64 in
  Array.iter (fun e -> match e.oe_active, e.oe_feature, e.oe_key with
      | true, Some f, Some k ->
        let key = "feature." ^ f ^ "." ^ k in
        if not (Hashtbl.mem by_name key) then Hashtbl.replace table key e.oe_id
      | _ -> ()) Sdk_option.entries;
  table

(* Where this SDK sets an option a test names by its id or by a path it was
 * set at. A name no option has, beneath one that has, follows it. *)
let path_of (name : string) : string =
  let head = List.fold_left (fun best n ->
      if (name = n || starts_with name (n ^ "."))
         && (match best with Some b -> String.length n > String.length b | None -> true)
      then Some n else best) None names in
  match head with
  | Some h -> (Hashtbl.find by_name h).oe_path
              ^ String.sub name (String.length h) (String.length name - String.length h)
  | None -> renamed name (moves true)

(* A value at a dotted path, merged with a map already there unless it replaces it. *)
let place ?(replace = false) (node : value) (path : string) (v : value) : unit =
  let rec go node = function
    | [] -> ()
    | [last] ->
      let v = match getprop_raw node last, v with
        | (Map here), (Map given) when not replace ->
          let merged = empty_map () in
          List.iter (fun (k, x) -> Sdk_helpers.setp merged k x) here.entries;
          List.iter (fun (k, x) -> Sdk_helpers.setp merged k x) given.entries;
          merged
        | _ -> v in
      Sdk_helpers.setp node last v
    | key :: rest ->
      let next = match getprop_raw node key with
        | Map _ as m -> m
        | _ -> let m = empty_map () in Sdk_helpers.setp node key m; m in
      go next rest in
  go node (String.split_on_char '.' path)

let kind_of (v : value) : string =
  match v with
  | Null -> "null" | List _ -> "list" | Map _ -> "map" | Str _ -> "string"
  | Num _ -> "number" | Bool _ -> "boolean" | Func _ -> "function"
  | Noval -> "undefined" | Sentinel _ -> "sentinel"

let entries_of (v : value) : (string * value) list =
  match v with Map m -> m.entries | _ -> []

(* A corpus value in a former form, given to `into` in today's; true where it was one.
 * A map holding keys no option has replaced a scalar: a number sets each leaf; a string
 * sets a list of its comma-separated parts, or a number; null switches it off. *)
let former (name : string) (v : value) (into : string -> value -> unit) : bool =
  let kind = kind_of v in
  let map = kind <> "map" || List.exists (fun (key, _) ->
      let under = name ^ "." ^ key in
      not (List.exists (fun n -> n = under || starts_with n (under ^ ".")) names)) (entries_of v) in
  let at = path_of name in
  let earlier e = match e.oe_earlier with
    | Some er when (er.oee_at = name || er.oee_at = at) && er.oee_from = kind && map -> Some er
    | _ -> None in
  match List.find_opt (fun e -> Option.is_some (earlier e)) (Array.to_list Sdk_option.entries) with
  | None -> false
  | Some e ->
    let text = match v with Str t -> t | v -> stringify v in
    (if (Option.get (earlier e)).oee_code = "option_moved" then into e.oe_id v
     else if kind = "null" then into (name ^ ".active") (Bool false)
     else if e.oe_id <> name then
       Array.iter (fun o -> if o.oe_active && starts_with o.oe_id (name ^ ".") then into o.oe_id v)
         Sdk_option.entries
     else match e.oe_default with
       | List _ ->
         into e.oe_id (lst (List.filter_map (fun part ->
             match String.trim part with "" -> None | p -> Some (Str p))
             (String.split_on_char ',' text)))
       | _ ->
         into e.oe_id (match v with
             | Num _ -> v
             | _ -> (match float_of_string_opt (String.trim text) with
                 | Some n -> Num n
                 | None -> if String.trim text = "" then Num 0. else Num nan)));
    true

(* The options a corpus case writes, where this SDK sets them: by id or former path,
 * in today's form, less any it does not take, a retired one among them. A feature's
 * options in the array form of `feature` stay in its entry. *)
let translated (opts : value) : value =
  let out = empty_map () in
  let rec visit (node : value) (prefix : string) (into : string -> value -> unit) : unit =
    List.iter (fun (key, v) ->
        let name = if prefix = "" then key else prefix ^ "." ^ key in
        match v with
        | Noval -> ()
        | _ when former name v into -> ()
        | Map { entries = _ :: _ } when List.exists (fun n -> starts_with n (name ^ ".")) names ->
          visit v name into
        | _ ->
          (match Hashtbl.find_opt by_name name with
           | Some e when not e.oe_active -> ()
           | _ -> into name v)) (entries_of node) in
  let at name = path_of (match Hashtbl.find_opt by_key name with Some id -> id | None -> name) in
  let feature = match getprop_raw opts "feature" with List r -> Some !r | _ -> None in
  let top = List.filter (fun (k, _) -> Option.is_none feature || k <> "feature") (entries_of opts) in
  visit (Map { entries = top }) "" (fun name v -> place out (at name) v);
  (match feature with
   | Some items ->
     let block = path_of "feature" ^ "." in
     place ~replace:true out (path_of "feature") (lst (List.map (fun item ->
         match item, getprop_raw item "name" with
         | Map m, Str fname ->
           let entry = Sdk_helpers.jo [("name", Str fname)] in
           let own = block ^ fname ^ "." in
           visit (Map { entries = List.filter (fun (k, _) -> k <> "name") m.entries })
             ("feature." ^ fname) (fun key v ->
                 let path = at key in
                 if starts_with path own then
                   place entry (String.sub path (String.length own) (String.length path - String.length own)) v
                 else place out path v);
           entry
         | _ -> item) items))
   | None -> ());
  out

(* A message naming an option by a former name, renamed as this SDK sets it. *)
let renamed_text (text : string) : string =
  let word c = ('a' <= c && c <= 'z') || ('A' <= c && c <= 'Z') || ('0' <= c && c <= '9')
               || c = '_' || c = '$' in
  List.fold_left (fun text name ->
      let into = (Hashtbl.find by_name name).oe_path in
      let n = String.length name and len = String.length text in
      let buf = Buffer.create len in
      let rec scan i =
        if i < len then
          if i + n <= len && String.sub text i n = name
             && (i = 0 || not (word text.[i - 1] || text.[i - 1] = '.'))
             && (i + n = len || not (word text.[i + n]))
          then (Buffer.add_string buf into; scan (i + n))
          else (Buffer.add_char buf text.[i]; scan (i + 1)) in
      scan 0;
      Buffer.contents buf) text quoted

(* The value at a path, removed with every map that held only it; null is a value. *)
let take (node : value) (path : string) : value option =
  let keys = Array.of_list (String.split_on_char '.' path) in
  let n = Array.length keys in
  let chain = Array.make n node in
  let rec reach i =
    i = n - 1 || (match getprop_raw chain.(i) keys.(i) with
        | Map _ as next -> chain.(i + 1) <- next; reach (i + 1)
        | _ -> false) in
  match reach 0, chain.(n - 1) with
  | true, (Map _ as m) ->
    (match getprop_raw m keys.(n - 1) with
     | Noval -> None
     | v ->
       ignore (delprop m (Str keys.(n - 1)));
       let rec prune i =
         if i >= 1 && keysof chain.(i) = [] then begin
           ignore (delprop chain.(i - 1) (Str keys.(i - 1)));
           prune (i - 1)
         end in
       prune (n - 1);
       Some v)
  | _ -> None

let put (node : value) (path : string) (v : value) : unit =
  let rec go node = function
    | [] -> ()
    | [last] ->
      let v = match getprop_raw node last, v with
        | (Map _ as here), (Map _ as given) ->
          let merged = empty_map () in
          List.iter (fun k -> Sdk_helpers.setp merged k (getprop_raw given k)) (keysof given);
          List.iter (fun k -> Sdk_helpers.setp merged k (getprop_raw here k)) (keysof here);
          merged
        | _ -> v in
      Sdk_helpers.setp node last v
    | key :: rest ->
      let next = match getprop_raw node key with
        | Map _ as m -> m
        | _ -> let m = empty_map () in Sdk_helpers.setp node key m; m in
      go next rest in
  go node (String.split_on_char '.' path)

(* A copy of options, changed while a feature list is the map it names. *)
let changed (opts : value) (change : value -> unit) : value =
  let out = clone opts in
  let named item = match Sdk_helpers.getp item "name" with Str n -> Some n | _ -> None in
  let flist = match getprop_raw out "feature" with List r -> Some !r | _ -> None in
  (match flist with
   | Some items ->
     let fmap = empty_map () in
     List.iter (fun item -> match named item with
         | Some name ->
           let rest = clone item in
           ignore (delprop rest (Str "name"));
           Sdk_helpers.setp fmap name rest
         | None -> ()) items;
     Sdk_helpers.setp out "feature" fmap
   | None -> ());
  change out;
  (match flist with
   | Some items ->
     let fmap = match getprop_raw out "feature" with Map _ as m -> m | _ -> empty_map () in
     let held name =
       let item = Sdk_helpers.jo [("name", Str name)] in
       (match getprop_raw fmap name with
        | Map _ as given -> List.iter (fun k -> Sdk_helpers.setp item k (getprop_raw given k)) (keysof given)
        | _ -> ());
       item in
     let listed = List.filter_map named items in
     let kept = List.map (fun item -> match named item with Some n -> held n | None -> item) items in
     let rest = List.filter (fun n -> not (List.mem n listed)) (keysof fmap) in
     Sdk_helpers.setp out "feature" (lst (kept @ List.map held rest))
   | None -> ());
  out

(* Deepest first, each value leaves the maps it emptied and merges into a map
 * already at its new path. *)
let moved (opts : value) (moves : (string * string) list) : value =
  match opts with
  | Map _ when moves <> [] ->
    changed opts (fun out ->
        List.iter (fun (from, to_) -> match take out from with Some v -> put out to_ v | None -> ()) moves)
  | _ -> opts

(* Options a test writes where the generator sets them, at this SDK's model
 * paths, with nothing added: for a test whose subject is an option left out. *)
let as_given (opts : value) : value = moved opts (moves true)

(* Options this SDK hands back, where the generator sets them. *)
let at_home (opts : value) : value = moved opts (moves false)

(* Where a test sets the option of an id: the generator's path for it. *)
let id_home (id : string) : string = home_of (Sdk_option.path id)

(* The set a client of these options sends, were its auth on: the one they
 * name, else their server's, else the first whose every credential they set,
 * else the first; Noval where the API declares none. *)
let set_of (opts : value) : value =
  let scope = empty_map () in
  (match opts with
   | Map _ ->
     List.iter (fun id ->
         let at = id_home id in
         match Sdk_option.walk opts (String.split_on_char '.' at) with
         | Noval -> ()
         | v -> put scope at (clone v)) (["auth.scheme"; "server.name"; "base"] @ every_slot ())
   | _ -> ());
  let held = at_home (Sdk_helpers.client_options (Sdk_client.test_with Noval (as_given scope))) in
  let name = Sdk_helpers.getpath_s held "auth.scheme" in
  match List.find_opt (fun set -> veq (Sdk_helpers.getp set "name") name) (sets ()) with
  | Some set -> set
  | None -> Noval

(* The options the model requires, each with the value a test that leaves it out gives. *)
let asked : option_entry list =
  List.filter (fun e -> e.oe_example <> Noval) (Array.to_list Sdk_option.entries)

(* Whether a value put at these keys would replace none. *)
let rec vacant (node : value) (keys : string list) : bool =
  match node, keys with
  | Map _, key :: rest ->
    (match getprop_raw node key with
     | Noval -> true
     | held -> rest <> [] && vacant held rest)
  | _ -> false

(* The options of a client that sets none, read once. *)
let started : value option ref = ref None

let started_options () : value =
  match !started with
  | Some options -> options
  | None ->
    let options = Sdk_helpers.client_options (Sdk_client.test ()) in
    started := Some options;
    options

let turned_on (opts : value) (name : string) : bool =
  let keys = String.split_on_char '.' (path_of ("feature." ^ name ^ ".active")) in
  Sdk_helpers.is_true (match Sdk_option.walk opts keys with
      | Noval | Null -> Sdk_option.walk (started_options ()) keys
      | own -> own)

(* Options at their paths, with the example of each required one a live client
 * lacks: a feature's only where they, or the model, turn the feature on, and
 * for the scheme the set their own credential chooses. *)
let filled (opts : value) : value =
  if asked = [] then opts else
    changed (match opts with Map _ -> opts | _ -> empty_map ()) (fun out ->
        let on id = Sdk_helpers.is_true (Sdk_option.walk out (String.split_on_char '.' (path_of id))) in
        if not (on "test.active" || on "feature.test.active") then
          List.iter (fun e ->
              if vacant out e.oe_keys
              && (match e.oe_feature with Some name -> turned_on out name | None -> true) then
                let set = if e.oe_id = "auth.scheme" then set_of (at_home out) else Noval in
                put out e.oe_path (match Sdk_helpers.getp set "name" with
                    | Str name when name <> "" -> Str name
                    | _ -> clone e.oe_example)) asked)

(* Options less each retired one they only clear, which this SDK refuses in any form. *)
let cleared (opts : value) : value =
  let retired = List.filter (fun e -> Option.is_some e.oe_retired) (Array.to_list Sdk_option.entries) in
  match opts with
  | Map _ when retired <> [] ->
    changed opts (fun out ->
        List.iter (fun e -> match Sdk_option.walk out e.oe_keys with
            | Bool false | Str "" -> ignore (take out e.oe_path)
            | _ -> ()) retired)
  | _ -> opts

(* Options a test writes where the generator sets them, at this SDK's model
 * paths, with each one this SDK requires that the test leaves out. *)
let at_path (opts : value) : value = filled (cleared (as_given opts))

(* The scheme of the set a client of these options sends, where that set holds
 * one, as the config's schemes list it; Noval otherwise. *)
let scheme_of (opts : value) : value =
  match schemes_of (set_of opts) with
  | [one] ->
    (match List.find_opt (fun s -> veq (Sdk_helpers.getp s "name") (Sdk_helpers.getp one "name"))
             (config_list "schemes") with
     | Some s -> s
     | None -> one)
  | _ -> Noval

(* Whether a client of these options would sign: its set holds a scheme the
 * hmac feature signs with. *)
let signs (opts : value) : bool =
  List.exists (fun s -> Sdk_helpers.getp s "kind" = Str "hmac") (schemes_of (set_of opts))

(* A client that would sign is refused while the signer is off, so where this
 * SDK carries the signer these options switch it on, as a caller would. *)
let signed (opts : value) : value =
  let given = match opts with Map _ -> clone opts | _ -> empty_map () in
  let carried = match Sdk_helpers.getp (Sdk_config.make_config ()) "feature" with
    | Map _ as fm -> not (is_nullish (Sdk_helpers.getp fm "hmac"))
    | _ -> false in
  if not carried || not (signs given) then given else begin
    let feature = match Sdk_helpers.getp given "feature" with Map _ as f -> f | _ -> empty_map () in
    let hmac = match Sdk_helpers.getp feature "hmac" with Map _ as h -> h | _ -> empty_map () in
    Sdk_helpers.setp hmac "active" (Bool true);
    Sdk_helpers.setp feature "hmac" hmac;
    Sdk_helpers.setp given "feature" feature;
    given
  end

(* The auth option of a client that sends no credential. *)
let auth_off () : value = Sdk_helpers.jo [("active", Bool false)]

(* The kinds of scheme that place a credential, and those that send it as given. *)
let placing = ["apikey"; "bearer"; "basic"]
let raw = ["apikey"; "bearer"]

let where_of (scheme : value) : string =
  match Sdk_helpers.getpath_s scheme "auth.in" with Str w when w <> "" -> w | _ -> "header"

(* The name a scheme sends under, which the config omits where it is the default. *)
let sent_as (scheme : value) : string =
  match Sdk_helpers.getpath_s scheme "auth.name" with Str n when n <> "" -> n | _ -> "Authorization"

let sent_at (scheme : value) : string * string =
  let where = where_of scheme and name = sent_as scheme in
  (where, if "header" = where then String.lowercase_ascii name else name)

let scheme_at (where : string) (name : string) : value =
  Sdk_helpers.jo [("auth", Sdk_helpers.jo [("in", Str where); ("name", Str name)])]

(* The schemes of a set that place a credential, where a signer signs. *)
let placers (set : value) : value list =
  List.filter (fun s -> Sdk_helpers.getp s "kind" <> Str "hmac") (schemes_of set)

(* Whether a scheme of each of these lists sends its credential under one name. *)
let shares_name (ours : value list) (others : value list) : bool =
  List.exists (fun s -> List.mem (sent_at s) (List.map sent_at others)) ours

(* A header name in lower case, and with its first letter upper case. *)
let spellings (name : string) : string list =
  let lower = String.lowercase_ascii name in
  [lower; String.capitalize_ascii lower]

(* The options that set a value under a scheme's name for every call: a header
 * or a cookie, in each spelling of the header, or a parameter's default. *)
let ways (scheme : value) (v : string) : (string * value) list =
  let name = sent_as scheme in
  let spelled header text =
    List.map (fun own -> ("headers", Sdk_helpers.jo [(own, Str text)])) (spellings header) in
  match where_of scheme with
  | "query" -> [("params", Sdk_helpers.jo [(name, Str v)])]
  | "cookie" -> spelled "cookie" ("theme=dark; " ^ name ^ "=" ^ v)
  | _ -> spelled name v

let shown_way ((at, v) : string * value) : string = at ^ " " ^ stringify v

(* The headers of a request, as spelled. *)
let header_pairs (headers : value) : (string * string) list =
  List.map (fun (name, v) -> (name, match v with Str s -> s | v -> stringify v)) (entries_of headers)

(* What a request carries under a scheme's name where the scheme sends it, every
 * copy joined, so one still holding a refused credential fails. *)
let found_at (url : string) (headers : (string * string) list) (scheme : value) : string option =
  let (where, name) = sent_at scheme in
  let parted sep text = match String.index_opt text sep with
    | Some at -> (String.sub text 0 at, String.sub text (at + 1) (String.length text - at - 1))
    | None -> (text, "") in
  let held header = List.filter_map (fun (key, v) ->
      if String.lowercase_ascii key = header then Some v else None) headers in
  let found = match where with
    | "query" ->
      List.filter_map (fun pair ->
          let (key, v) = parted '=' pair in
          if Sdk_helpers.pct_decode key = name then Some (Sdk_helpers.pct_decode v) else None)
        (String.split_on_char '&' (snd (parted '?' url)))
    | "cookie" ->
      List.filter_map (fun piece ->
          let (key, v) = parted '=' (String.trim piece) in
          if key = name then Some v else None)
        (List.concat_map (String.split_on_char ';') (held "cookie"))
    | _ -> held name in
  if [] = found then None else Some (String.concat ", " found)

(* Why a test of where the credential goes skips: no scheme places one alone where
 * the client signs or sends several, or each encodes the key a raw case sends as given. *)
let unkeyed =
  "a client of these options signs or sends several credentials, and this SDK declares no scheme placing one \
   alone where its primary does"

let unraw = "this SDK declares no scheme sending a key as given where its primary places one"

let kind_of_scheme (s : value) : string = match Sdk_helpers.getp s "kind" with Str k -> k | _ -> ""

(* Whether one of these options holds a value. *)
let holds_any (opts : value) (ids : string list) : bool =
  List.exists (fun id ->
      match Sdk_option.walk opts (String.split_on_char '.' (id_home id)) with
      | Noval | Null -> false
      | _ -> true) ids

(* These options pinned to the first lone scheme of one of `kinds` placing
 * where the primary does, the values at `from` moved to its slots in order;
 * None where there is none. *)
let pin (given : value) (kinds : string list) (from : string list) : value option =
  let schemes = config_list "schemes" in
  let alone = List.filter_map (fun set -> match schemes_of set with
      | [one] -> Some (Sdk_helpers.getp one "name")
      | _ -> None) (sets ()) in
  let primary = match schemes with s :: _ -> where_of s | [] -> "header" in
  match List.find_opt (fun s ->
      List.mem (kind_of_scheme s) kinds && List.exists (veq (Sdk_helpers.getp s "name")) alone
      && where_of s = primary) schemes with
  | None -> None
  | Some scheme ->
    let values = List.map (fun id -> take given (id_home id)) from in
    put given (id_home "auth.scheme") (Sdk_helpers.getp scheme "name");
    List.iteri (fun i v -> match v, List.nth_opt (slot_ids scheme) i with
        | Some v, Some id -> put given (id_home id) v
        | _ -> ()) values;
    Some given

(* A test of where the credential goes needs a scheme of one of `kinds`, sent
 * alone. Where the options give no credential of the client's set, the first
 * scheme of one of `kinds` whose credential they do give is the one they mean.
 * Options whose client would use another scheme are pinned to the first such
 * scheme placing it where the primary does, each credential at the option of
 * the same slot; None where there is none. *)
let keyed ?(kinds = placing) (opts : value) : value option =
  let given = match opts with Map _ -> clone opts | _ -> empty_map () in
  let set = match Sdk_option.walk given (String.split_on_char '.' (id_home "auth.active")) with
    | Bool false -> Noval
    | _ -> set_of given in
  match set with
  | Map _ ->
    let chosen = scheme_of given in
    let own = match chosen with Map _ -> slot_ids chosen | _ -> set_ids set in
    let meant =
      if holds_any given own then None
      else List.find_opt (fun s -> List.mem (kind_of_scheme s) kinds && holds_any given (slot_ids s))
          (List.concat_map schemes_of (sets ())) in
    let asked = match chosen with Map _ -> List.mem (kind_of_scheme chosen) kinds | _ -> false in
    if asked && Option.is_none meant then Some given
    else pin given kinds (match meant with Some m -> slot_ids m | None -> own)
  | _ -> Some given

(* These options with `key` at the first option of the set they send and
 * `pass` at the second: a Basic password, a signing secret, or a second key. *)
let bound ?key ?pass (opts : value) : value =
  let out = match opts with Map _ -> clone opts | _ -> empty_map () in
  let ids = set_ids (set_of out) in
  let set id v = Sdk_option.place out (String.split_on_char '.' (id_home id)) (Str v) in
  (match key, ids with Some k, id :: _ -> set id k | _ -> ());
  (match pass, ids with Some p, _ :: id :: _ -> set id p | _ -> ());
  out

(* The first option the client's set binds; None where none. *)
let credential_id () : string option =
  match set_ids (set_of (empty_map ())) with id :: _ -> Some id | [] -> None

(* Whether options where the generator sets them set a credential any scheme
 * of the API binds. *)
let credentialed (opts : value) : bool =
  List.exists (fun id ->
      match Sdk_option.walk opts (String.split_on_char '.' (id_home id)) with
      | Str v -> v <> ""
      | _ -> false) (every_slot ())

(* ---- calling the SDK's own operations ---- *)

(* Why a test that calls an operation skips. *)
let uncalled = "this SDK declares no operation to call"

(* Every endpoint of these operations, entity by entity. *)
let endpoints (ops : string list) : (string * string * value) list =
  let entities = Sdk_helpers.getp (Sdk_config.make_config ()) "entity" in
  let names = match entities with Map _ -> List.sort compare (keysof entities) | _ -> [] in
  List.concat_map (fun name ->
      let declared = Sdk_helpers.getp (Sdk_helpers.getp entities name) "op" in
      List.concat_map (fun op ->
          List.map (fun point -> (name, op, point))
            (maps (Sdk_helpers.getp (Sdk_helpers.getp declared op) "points"))) ops) names

(* What this SDK can be asked: its lists and loads, or its writes where it
 * declares neither. *)
let askable () : (string * string * value) list =
  match endpoints ["list"; "load"] with
  | [] -> endpoints ["remove"; "update"; "patch"; "create"]
  | reads -> reads

(* What a call has to give an endpoint: each argument it requires, by its
 * type, any other name that chooses the endpoint but one the client sends,
 * and its action. *)
let needed_args (point : value) : value =
  let args kind = maps (Sdk_helpers.getp (Sdk_helpers.getp point "args") kind) in
  let routed = List.concat_map args ["query"; "header"; "cookie"] in
  let select = Sdk_helpers.getp point "select" in
  let out = empty_map () in
  (match Sdk_helpers.getp select "exist" with
   | List names ->
     List.iter (function
         | Str name when not (List.exists (fun arg -> Sdk_helpers.getp arg "name" = Str name) routed) ->
           Sdk_helpers.setp out name (Str "x01")
         | _ -> ()) !names
   | _ -> ());
  List.iter (fun arg ->
      match Sdk_helpers.getp arg "name", Sdk_helpers.getp arg "reqd" with
      | Str name, Bool true ->
        Sdk_helpers.setp out name (match Sdk_helpers.getp arg "type" with
            | Str ("`$INTEGER`" | "`$NUMBER`") -> Num 1.
            | Str "`$BOOLEAN`" -> Bool true
            | _ -> Str "x01")
      | _ -> ()) (args "params" @ routed);
  (match Sdk_helpers.getp select "$action" with
   | Str _ as action -> Sdk_helpers.setp out "$action" action
   | _ -> ());
  out

(* The calls of a client that can reach the API, each to be run with what its
 * endpoint needs. An operation the config declares and no accessor answers is
 * an error. *)
let calls ?(ctrl = Noval) (client : sdk_client) : (unit -> unit) list =
  List.map (fun (name, op, point) ->
      match Sdk_client.entity client name Noval with
      | None -> failwith ("no accessor of this client answers " ^ name ^ "." ^ op)
      | Some ent ->
        let args = needed_args point in
        (fun () ->
           match op with
           | "list" -> ignore (ent.e_list args ctrl)
           | "load" -> ignore (ent.e_load args ctrl)
           | "remove" -> ignore (ent.e_remove args ctrl)
           | "update" -> ignore (ent.e_update args ctrl)
           | "patch" -> ignore (ent.e_patch args ctrl)
           | _ -> ignore (ent.e_create args ctrl))) (askable ())

let check_vnum (name : string) (v : value) (n : float) : unit =
  match v with Num x when x = n -> () | _ -> failwith (name ^ ": expected Num " ^ string_of_float n ^ ", got " ^ stringify v)

let check_vstr (name : string) (v : value) (s : string) : unit =
  match v with Str x when x = s -> () | _ -> failwith (name ^ ": expected Str " ^ s ^ ", got " ^ stringify v)

let check_vbool (name : string) (v : value) (b : bool) : unit =
  match v with Bool x when x = b -> () | _ -> failwith (name ^ ": expected Bool " ^ string_of_bool b ^ ", got " ^ stringify v)

let summary () : unit =
  List.iter (fun m -> print_endline ("FAIL " ^ m)) (List.rev !failures);
  Printf.printf "\nSDK PASS %d  FAIL %d\n" !npass !nfail;
  if !nfail > 0 then exit 1

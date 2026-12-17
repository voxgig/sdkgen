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

(* Where this SDK's model sets what the generator sets at a path. *)
let path_of (path : string) : string = renamed path (moves true)

let home_of (path : string) : string = renamed path (moves false)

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

(* Deepest first, each value leaves the maps it emptied and merges into a map
 * already at its new path. A feature list is moved as the map it names. *)
let moved (opts : value) (moves : (string * string) list) : value =
  match opts with
  | Map _ when moves <> [] ->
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
    List.iter (fun (from, to_) -> match take out from with Some v -> put out to_ v | None -> ()) moves;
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
  | _ -> opts

(* Options a test writes where the generator sets them, at this SDK's model paths. *)
let at_path (opts : value) : value = moved opts (moves true)

(* Options this SDK hands back, where the generator sets them. *)
let at_home (opts : value) : value = moved opts (moves false)

(* Whether a client of these options would sign: its scheme is one the hmac
 * feature signs with. *)
let signs (opts : value) : bool =
  let scope = empty_map () in
  List.iter (fun key -> match getprop_raw opts key with
      | Noval -> ()
      | v -> Sdk_helpers.setp scope key v) ["auth"; "server"; "base"];
  let schemes = match Sdk_helpers.getp (Sdk_config.make_config ()) "schemes" with List r -> !r | _ -> [] in
  let held = at_home (Sdk_helpers.client_options_map (Sdk_client.test_with Noval (at_path scope))) in
  let name = Sdk_helpers.getpath_s held "auth.scheme" in
  match List.find_opt (fun s -> veq (Sdk_helpers.getp s "name") name) schemes with
  | Some s -> Sdk_helpers.getp s "kind" = Str "hmac"
  | None -> false

(* A test of where the credential goes needs a scheme that places one. Where a
 * client of these options would sign, they are pinned to the first declared
 * scheme placing a key where the primary does; None where there is none. *)
let unkeyed =
  "a client of these options signs, and this SDK declares no scheme placing a \
   credential where its primary does"

let keyed (opts : value) : value option =
  let given = match opts with Map _ -> clone opts | _ -> empty_map () in
  if not (signs given) then Some given else
  let config = Sdk_config.make_config () in
  let schemes = match Sdk_helpers.getp config "schemes" with List r -> !r | _ -> [] in
  let placement (auth : value) : string =
    match Sdk_helpers.getp auth "in" with Str s when s <> "" -> s | _ -> "header" in
  let signing (s : value) : bool = Sdk_helpers.getp s "kind" = Str "hmac" in
  let primary = match schemes with s :: _ -> placement (Sdk_helpers.getp s "auth") | [] -> "header" in
  match List.find_opt (fun s ->
      not (signing s) && placement (Sdk_helpers.getp s "auth") = primary) schemes with
  | None -> None
  | Some s ->
    let auth = match Sdk_helpers.getp given "auth" with Map _ as a -> a | _ -> empty_map () in
    Sdk_helpers.setp auth "scheme" (Sdk_helpers.getp s "name");
    Sdk_helpers.setp given "auth" auth;
    Some given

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

(* Where a test sets the option of an id: the generator's path for it. *)
let id_home (id : string) : string = home_of (Sdk_option.path id)

(* The scheme a client of these options sends its credential by, were its
 * auth on: the one they choose, else the API's primary; Noval where the API
 * declares none. *)
let scheme_of (opts : value) : value =
  let scope = empty_map () in
  (match opts with
   | Map _ -> List.iter (fun key -> match getprop_raw opts key with
       | Noval -> ()
       | v -> Sdk_helpers.setp scope key (clone v)) ["auth"; "server"; "base"]
   | _ -> ());
  (match Sdk_helpers.getp scope "auth" with
   | Map _ as auth -> ignore (delprop auth (Str "active"))
   | _ -> ());
  match (Sdk_client.test_with Noval (at_path scope)).cl_rootctx with
  | Some root -> Sdk_option.scheme root
  | None -> Noval

(* These options with `key` at the option the first slot of their scheme
 * binds, and `pass` at a Basic password's or a signing secret's. *)
let bound ?key ?pass (opts : value) : value =
  let out = match opts with Map _ -> clone opts | _ -> empty_map () in
  let scheme = scheme_of out in
  let set id v = Sdk_option.place out (String.split_on_char '.' (id_home id)) (Str v) in
  (match key, Sdk_option.slot_id scheme with Some k, Some id -> set id k | _ -> ());
  (match pass, Sdk_option.slot_id ~name:"pass" scheme, Sdk_option.slot_id ~name:"secret" scheme with
   | Some p, Some id, _ | Some p, None, Some id -> set id p
   | _ -> ());
  out

(* The option the primary scheme binds its credential to; None where none. *)
let credential_id () : string option = Sdk_option.slot_id (scheme_of (empty_map ()))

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

(* Whether options where the generator sets them give the API's first scheme
 * a credential. *)
let credentialed (opts : value) : bool =
  let first = match Sdk_helpers.getp (Sdk_config.make_config ()) "schemes" with
    | List { contents = s :: _ } -> s | _ -> Noval in
  List.exists (fun id ->
      match Sdk_option.walk opts (String.split_on_char '.' (id_home id)) with
      | Str v -> v <> ""
      | _ -> false) (slot_ids first)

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

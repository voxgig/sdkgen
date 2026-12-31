(* A client built with no credential, outside test mode, as this SDK's config
 * describes it: created, with its one request carrying none, unless the
 * project requires the credential, when construction is refused. *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers
open Testutil

(* A base of its own, so the client takes the first scheme, not a server's. *)
let keyless_base = "https://keyless.example.test"

let text (v : value) : string = match v with Str s -> s | _ -> ""

(* A value that begins with the word basic or bearer, in any case. *)
let prefixed (value : string) : bool =
  List.exists (fun word ->
      let n = String.length word in
      String.length value >= n
      && String.lowercase_ascii (String.sub value 0 n) = word
      && (String.length value = n
          || (match value.[n] with 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' -> false | _ -> true)))
    ["basic"; "bearer"]

(* What a request carried: its URL, and its headers as spelled. *)
type wire = string * (string * string) list

(* A transport giving each request this status, and what it was given. *)
let answering (status : float) (said : string) : value * wire list ref =
  let sent = ref [] in
  let fetch = Func (fun _ args _ _ ->
      sent := !sent @ [(text (getelem args (Num 0.)), header_pairs (getp (getelem args (Num 1.)) "headers"))];
      jo [("status", Num status); ("statusText", Str said);
          ("headers", jo [("content-type", Str "application/json")]);
          ("body", Str "{}");
          ("json", json_thunk (empty_map ()))]) in
  (fetch, sent)

let last (sent : wire list ref) : wire =
  match List.rev !sent with wire :: _ -> wire | [] -> failwith "no request was sent"

let shown (wire : wire) : string =
  String.concat "; " (fst wire :: List.map (fun (key, v) -> key ^ ": " ^ v) (snd wire))

(* The values a request carries under a header name, however it is spelled. *)
let values_of (wire : wire) (name : string) : string list =
  let lower = String.lowercase_ascii name in
  List.filter_map (fun (key, v) ->
      if String.lowercase_ascii key = lower then Some v else None) (snd wire)

(* What a request carries under a scheme, where that scheme places it. *)
let carried (wire : wire) (scheme : value) : string option = found_at (fst wire) (snd wire) scheme

(* Whether a request carries one credential under a scheme, and nowhere this value. *)
let carries_one ?(but : string option) (wire : wire) (scheme : value) : bool =
  match carried wire scheme with
  | Some v -> v <> "" && not (substr_contains v ", ")
              && not (List.exists (substr_contains (shown wire)) (Option.to_list but))
  | None -> false

(* Every active option an earlier path became, sorted and joined as the
 * refusal names them. *)
let moved_to (at : string) : string =
  Array.to_list Sdk_option.entries
  |> List.filter (fun (e : option_entry) -> e.oe_active && List.mem at e.oe_was)
  |> List.map (fun (e : option_entry) -> e.oe_path)
  |> List.sort compare
  |> String.concat " or "

(* Each key the table moves, retires or finds unused, in slot order, each path
 * once: an unused credential's own path and each former path no active option
 * lists, with the reason of the first entry to list it. Each is the path, the
 * code its refusal carries, and its words. *)
let refused_keys () : (string * string * string) list =
  let retired_words (e : option_entry) reason =
    "the " ^ e.oe_path ^ " option is retired" ^ (if reason = "" then "" else ": " ^ reason) in
  List.fold_left (fun keys (e : option_entry) ->
      let listed at = List.exists (fun (k, _, _) -> k = at) keys in
      let moved = if not e.oe_active then [] else
          List.map (fun was ->
              (was, "option_moved", "the " ^ was ^ " option has moved: set " ^ moved_to was ^ " instead"))
            e.oe_was in
      let unused = match e.oe_unused with
        | Some reason ->
          List.fold_left (fun acc at ->
              if moved_to at <> "" || listed at || List.exists (fun (k, _, _) -> k = at) acc then acc
              else acc @ [(at, "option_unused", "the " ^ at ^ " option is not used: " ^ reason)])
            [] (e.oe_path :: e.oe_was)
        | None -> [] in
      keys @ moved
      @ (match e.oe_retired with
          | Some reason -> [(e.oe_path, "option_retired", retired_words e reason)]
          | None -> [])
      @ unused)
    [] (Array.to_list Sdk_option.entries)

let query_has (url : string) (name : string) : bool =
  match String.index_opt url '?' with
  | None -> false
  | Some q ->
    String.split_on_char '&' (String.sub url (q + 1) (String.length url - q - 1))
    |> List.exists (fun pair -> List.hd (String.split_on_char '=' pair) = name)

let texts (v : value) : string list = match v with List r -> List.map text !r | _ -> []

(* Where this SDK sets the options of these ids. *)
let id_paths (v : value) : string list = List.map Sdk_option.path (texts v)

(* The first set of schemes; None where the API declares none. *)
let first_set () : value option = match sets () with first :: _ -> Some first | [] -> None

let first_scheme () : value = match config_list "schemes" with first :: _ -> first | [] -> Noval

(* What the first set is refused without, by path. *)
let first_required () : string list =
  match first_set () with
  | None ->
    (match getp (first_scheme ()) "credential" with
     | List _ as l -> texts l
     | _ -> texts (getp (Sdk_config.make_config ()) "credential"))
  | Some set -> id_paths (getp set "credential")

(* The options that set the first set, by path. *)
let first_needs () : string list =
  match first_set () with
  | None ->
    (match getp (first_scheme ()) "needs" with
     | List _ as l -> texts l
     | _ -> texts (getp (Sdk_config.make_config ()) "needs"))
  | Some set -> id_paths (getp set "option")

let first_signs () : bool =
  let members = match first_set () with
    | Some set -> schemes_of set
    | None -> (match first_scheme () with Map _ as s -> [s] | _ -> []) in
  List.exists (fun s -> text (getp s "kind") = "hmac") members

(* The active feature that resolves the credential, in these options. *)
let resolver (options : value) : string option =
  List.find_opt (fun name ->
      Sdk_option.walk options (String.split_on_char '.' (path_of ("feature." ^ name ^ ".active"))) = Bool true)
    ["secrets"; "station"]

(* Why a config that starts such a feature leaves the keyless tests nothing to prove. *)
let resolved () : string option =
  let client = Sdk_client.make (at_path (jo [("base", Str keyless_base); ("auth", auth_off ())])) in
  Option.map (fun name -> "keyless: skipped, the " ^ name ^ " feature resolves the credential")
    (resolver (client_options client))

let () =
  test "construction.an active station resolves the credential" (fun () ->
      let station on = at_path (jo [("feature", jo [("station", jo [("active", Bool on)])])]) in
      check "station: an active one resolves it" (resolver (station true) = Some "station");
      check "station: one switched off does not" (resolver (station false) = None))

let () =
  test "construction.keyless" (fun () ->
      let config = Sdk_config.make_config () in
      let options = at_home (getp config "options") in
      let placing = match first_set () with
        | None -> [getp options "auth"]
        | Some set ->
          List.filter_map (fun s ->
              if text (getp s "kind") = "hmac" then None
              else Some (match getp s "auth" with Map _ as m -> m | _ -> empty_map ()))
            (schemes_of set) in
      if first_signs () then
        print_endline "keyless: skipped, the first scheme signs, which the hmac feature does"
      else if resolved () <> None then
        Option.iter print_endline (resolved ())
      else if credentialed options then
        print_endline "keyless: skipped, this SDK's config sets a credential"
      else begin
        let (fetch, sent) = answering 200. "OK" in
        let opts () = jo [("base", Str keyless_base); ("system", jo [("fetch", fetch)])] in
        let names = first_required () in
        if names <> [] then begin
          (match Sdk_client.make (at_path (opts ())) with
           | _ -> failwith "keyless: a client built without its credential was created"
           | exception Sdk_error_exc e ->
             check_str "keyless: the refusal" e.err_code "auth_required";
             List.iter (fun name ->
                 check ("keyless: the refusal names " ^ name) (substr_contains e.err_msg name))
               (names @ ["set " ^ path_of "auth.active" ^ " to false"]));
          check_int "keyless: a refused client sends nothing" (List.length !sent) 0;
          print_endline ("keyless: refused without " ^ String.concat ", " names)
        end
        else begin
          let client = Sdk_client.make (at_path (opts ())) in
          let res = Sdk_client.direct client (jo [("path", Str "/keyless"); ("method", Str "GET")]) in
          check ("keyless: the request failed: " ^ stringify res) (getp res "ok" = Bool true);
          check_int "keyless: one request" (List.length !sent) 1;
          let (url, headers) = List.hd !sent in
          List.iter (fun auth ->
              let name = text (getp auth "name") in
              let where = match text (getp auth "in") with "" -> "header" | w -> w in
              List.iter (fun (header, value) ->
                  let lower = String.lowercase_ascii header in
                  check ("keyless: the header " ^ header ^ " was sent")
                    (not (lower = "authorization" || lower = "cookie"
                          || (where = "header" && name <> "" && lower = String.lowercase_ascii name)));
                  check ("keyless: the header " ^ header ^ " carries a credential") (not (prefixed value)))
                headers;
              if where = "query" && name <> "" then
                check ("keyless: the credential parameter was sent: " ^ url) (not (query_has url name)))
            placing;
          print_endline "keyless: sent 1 request, no credential"
        end
      end)

(* Options of these values, each at its path. *)
let options_of (entries : (string * value) list) : value =
  let out = empty_map () in
  List.iter (fun (at, v) -> place out at v) entries;
  out

(* A key for the first set, which may need no option. *)
let first_keys (v : string) : (string * value) list =
  match first_needs (), Sdk_option.slot_id (first_scheme ()) with
  | [], Some id -> [(id_home id, Str v)]
  | needs, _ -> List.map (fun name -> (home_of name, Str v)) needs

(* A client, the request it sent, and the message of a refused one. *)
type answered = { client : sdk_client; wire : wire; said : string }

(* A request the server refuses as unauthorized, for a client of these options
 * and a call with these parts of its context. Its operation declares the
 * scheme's name as an argument. *)
let refused_call ?(scheme = Noval) (call : ctxspec) (options : value) : answered =
  let (fetch, sent) = answering 401. "Unauthorized" in
  let opts = match options with Map _ -> clone options | _ -> empty_map () in
  place opts (id_home "base") (Str keyless_base);
  place opts "system" (jo [("fetch", fetch)]);
  let client = Sdk_client.make (at_path opts) in
  let u = client.cl_utility in
  let args = jo [("params", ja [])] in
  (match scheme with
   | Map _ ->
     setp args (where_of scheme)
       (ja [jo [("name", Str (sent_as scheme)); ("orig", Str (sent_as scheme));
                ("kind", Str (where_of scheme))]])
   | _ -> ());
  let point = jo [("parts", ja []); ("args", args); ("params", ja []);
                  ("alias", jo []); ("transform", jo [])] in
  let cs = { call with cs_opname = Some "list"; cs_point = Some point } in
  let ctx = u.u_make_context cs client.cl_rootctx in
  let step (_, err) = match err with Some e -> failwith e.err_msg | None -> () in
  step (u.u_make_spec ctx);
  step (u.u_make_request ctx);
  step (u.u_make_response ctx);
  match ctx.c_result with
  | Some { rt_err = Some e; rt_status; _ } ->
    check_str ("the code of " ^ e.err_msg) e.err_code "request_status";
    check_int ("the status of " ^ e.err_msg) rt_status 401;
    { client; wire = last sent; said = e.err_msg }
  | _ -> failwith "a 401 gave no error"

(* The same, for a call whose match gives that argument or not. *)
let answer401 ?(scheme = Noval) ?(given : (string * value) list = []) (options : value) : answered =
  refused_call ~scheme { (Sdk_make_context.default_ctxspec ()) with cs_reqmatch = Some (jo given) } options

(* What an unauthorized answer says where the first set lacks these options, and
 * the feature that would place a credential for one of its schemes. *)
let unset (names : string list) : string =
  let many = 1 < List.length names in
  let named = match List.rev names with
    | last :: (_ :: _ as others) -> String.concat ", " (List.rev others) ^ " and " ^ last
    | _ -> String.concat "" names in
  let lacks scheme = List.exists (fun id -> List.mem (Sdk_option.path id) names) (slot_ids scheme) in
  let schemes = match first_set () with Some set -> List.filter lacks (schemes_of set) | None -> [] in
  let feature = List.find_map (fun scheme ->
      match getp scheme "feature" with Str name -> Some name | _ -> None) schemes in
  ": the " ^ named ^ (if many then " options are" else " option is") ^ " not set"
  ^ (match feature with
      | Some name -> (if many then ", and" else " and") ^ " the " ^ name ^ " feature is not active"
      | None -> "")

(* The keyless client's request answered 401, through the steps an operation
 * takes from its point to its response: the error names the options the
 * scheme takes that the client has not set, and only those. With auth
 * switched off it says that, and with a credential it reads as it always has. *)
let () =
  test "construction.keyless 401" (fun () ->
      let config = Sdk_config.make_config () in
      let options = at_home (getp config "options") in
      let credential = first_required () in
      let needs = first_needs () in
      if first_signs () then
        print_endline "keyless: skipped, the first scheme signs, which the hmac feature does"
      else if resolved () <> None then
        Option.iter print_endline (resolved ())
      else if credentialed options then
        print_endline "keyless: skipped, this SDK's config sets a credential"
      else begin
        let answer extra = (answer401 (options_of extra)).said in
        let bare = "request: 401: Unauthorized" in
        let named = String.concat " and " needs in
        if credential = [] then begin
          check_str "keyless: the keyless client's error" (answer [])
            (if needs = [] then bare else bare ^ unset needs);
          print_endline ("keyless: 401 names " ^ (if needs = [] then "no option" else named));
          (match needs with
           | first :: (_ :: _ as others) ->
             check_str "keyless: the error names only the options not set"
               (answer (List.map (fun name -> (home_of name, Str "k1")) others)) (bare ^ unset [ first ]);
             print_endline ("keyless: 401 with " ^ String.concat " and " others ^ " set names " ^ first)
           | _ -> ())
        end;
        if needs <> [] then begin
          check_str "keyless: the error with auth off" (answer [("auth", auth_off ())])
            (bare ^ ": auth is switched off for this client");
          print_endline "keyless: 401 with auth off says so"
        end;
        let keyed = answer (first_keys "k1") in
        check_str "keyless: the error with a credential" keyed bare;
        print_endline ("keyless: 401 with a credential reads " ^ keyed);
        (* What the caller sets under the scheme's name goes out where the client
         * places no credential and gives way to the one it places, once either
         * way, and the refusal names no option. A set of several schemes has no
         * one name. *)
        let schemes = match first_set () with Some set -> schemes_of set | None -> [] in
        let scheme = match schemes with
          | one :: _ -> one
          | [] -> jo [("auth", getp options "auth")] in
        if credential <> [] then ()
        else if 1 < List.length schemes || (needs = [] && getpath_s scheme "auth.name" = Noval) then
          print_endline "keyless: 401 with the caller's own credential: none, the first set has no one name"
        else begin
          let sent = ref 0 and replaced = ref 0 and read = ref 0 in
          List.iter (fun way ->
              List.iter (fun (state, extra, gives) ->
                  let got = answer401 ~scheme (options_of (way :: extra)) in
                  let label = "keyless: " ^ shown_way way ^ " with " ^ state ^ ": " ^ shown got.wire in
                  check label (if gives then carries_one ~but:"OWN01" got.wire scheme
                               else carried got.wire scheme = Some "OWN01");
                  check_str label got.said bare;
                  incr read;
                  incr (if gives then replaced else sent))
                [("no key", [], false); ("auth off", [("auth", auth_off ())], false);
                 ("a key", first_keys "k1", true)])
            (ways scheme "OWN01");
          Printf.printf "keyless: 401 with the caller's own %s: sent %d, replaced %d, bare %d\n"
            (where_of scheme) !sent !replaced !read
        end
      end)

(* Every client of the process reads one config, built once, and the options
 * each client is made with stay its own. *)
let () =
  test "construction.shared config" (fun () ->
      let config_of (client : sdk_client) = match client.cl_rootctx with
        | Some ctx -> ctx.c_config | None -> failwith "shared config: a client has no root context" in
      let shared = Sdk_config.shared_config () in
      let first = Sdk_client.test () in
      let second = Sdk_client.test () in
      check "shared config: two clients hold one config" (config_of first == config_of second);
      check "shared config: it is the one shared_config returns" (config_of first == shared);
      let made base =
        Sdk_client.make (at_path (jo [("base", Str base); ("feature", jo [("test", jo [("active", Bool true)])])])) in
      let one = made "https://one.example.test" in
      let two = made "https://two.example.test" in
      check "shared config: clients of other options hold it too"
        (config_of one == shared && config_of two == shared);
      let base_of client = getp (at_home (client_options client)) "base" in
      check_vstr "shared config: the first client's base" (base_of one) "https://one.example.test";
      check_vstr "shared config: the second client's base" (base_of two) "https://two.example.test";
      check "shared config: making clients changes nothing in it" (veq shared (Sdk_config.make_config ())))

(* Each option the model moved, retired or finds unused: set where it was, or
 * set at all, construction is refused, naming where it is set now or why it is
 * not used. *)
let () =
  test "construction.refuses an option where it was" (fun () ->
      let off () = at_path (jo [("auth", auth_off ())]) in
      let refusal given =
        match Sdk_client.make given with
        | _ -> None
        | exception Sdk_error_exc e -> Some e in
      let refused given code words =
        match refusal given with
        | None -> failwith ("options: no " ^ code ^ " error")
        | Some e ->
          check_str ("options: the refusal " ^ e.err_msg) e.err_code code;
          List.iter (fun word ->
              check ("options: the refusal names " ^ word ^ ": " ^ e.err_msg) (substr_contains e.err_msg word))
            words in
      let entries = Array.to_list Sdk_option.entries in
      let moved = ref 0 and retired = ref 0 in
      List.iter (fun (e : option_entry) ->
          if e.oe_active then List.iter (fun was ->
              let given = off () in
              ignore (setpath given (Str was) (Str "x"));
              (match refusal given with
               | None -> failwith ("options: the " ^ was ^ " option was taken where it was")
               | Some err ->
                 check_str ("options: " ^ was ^ ": " ^ err.err_msg) err.err_code "option_moved";
                 (* The deepest path set is named: this one, not a moved map above it. *)
                 let named = List.find_opt (fun (at, now) ->
                     substr_contains err.err_msg ("the " ^ at ^ " option has moved: set " ^ now ^ " instead"))
                     (List.concat_map (fun (o : option_entry) ->
                          if o.oe_active then List.map (fun at -> (at, moved_to at)) o.oe_was else [])
                         entries) in
                 (match named with
                  | Some (at, _) -> check_str ("options: " ^ was ^ ": " ^ err.err_msg) at was
                  | None -> failwith ("options: " ^ was ^ ": " ^ err.err_msg)));
              incr moved) e.oe_was;
          match e.oe_retired with
          | Some reason ->
            let given = off () in
            ignore (setpath given (Str e.oe_path) (Str "x"));
            refused given "option_retired"
              ["the " ^ e.oe_path ^ " option is retired" ^ (if reason = "" then "" else ": " ^ reason)];
            incr retired
          | None -> ()) entries;
      let unused = List.filter (fun (_, code, _) -> code = "option_unused") (refused_keys ()) in
      List.iter (fun (at, code, said) ->
          let given = off () in
          ignore (setpath given (Str at) (Str "x"));
          refused given code [said]) unused;
      Printf.printf "options: refused %d moved, %d retired, %d unused\n" !moved !retired (List.length unused))

let active_path (name : string) : string = path_of ("feature." ^ name ^ ".active")

(* Options for a live client that turns each of these features on. *)
let turning_on ?(testmode = false) (names : string list) : value =
  let opts = as_given (jo [("base", Str "https://required.example.test"); ("auth", auth_off ())]) in
  List.iter (fun name -> place opts (active_path name) (Bool true)) names;
  if testmode then place opts (path_of "test.active") (Bool true);
  opts

let turning_off (name : string) : value =
  let opts = turning_on [] in
  place opts (active_path name) (Bool false);
  opts

(* The config as a model that turns the feature on leaves it. *)
let switched_on (name : string) : value =
  let config = Sdk_config.make_config () in
  let path = active_path name in
  let inside = path_of "feature" ^ "." ^ name ^ "." in
  let n = String.length inside in
  place config
    (if starts_with path inside
     then "feature." ^ name ^ ".options." ^ String.sub path n (String.length path - n)
     else "options." ^ path)
    (Bool true);
  config

(* The options a client makes of these, each at its path, under a config, or
 * the refusal. *)
let made_under (options : value) (config : value) : (value, sdk_error) Stdlib.result =
  let client = Sdk_client.test () in
  let ctx = client.cl_utility.u_make_context
      { (Sdk_runtime.default_ctxspec ()) with cs_opname = Some "load"; cs_options = Some options }
      client.cl_rootctx in
  ctx.c_config <- config;
  match client.cl_utility.u_make_options ctx with
  | opts -> Ok opts
  | exception Sdk_error_exc e -> Error e

(* A client outside test mode has to set a required option, and one of a
 * feature's only where it turns the feature on, however it does. *)
let () =
  test "construction.a required option" (fun () ->
      match List.filter (fun (e : option_entry) -> e.oe_required) (Array.to_list Sdk_option.entries) with
      | [] -> print_endline "required: skipped, this SDK requires no option"
      | required ->
        let config = Sdk_config.make_config in
        let names = List.fold_left (fun names (e : option_entry) -> match e.oe_feature with
            | Some name when name <> "test" && not (List.mem name names) -> names @ [name]
            | _ -> names) [] required in
        (* A test client is refused for none, and shows which start with no value. *)
        let testing names = match made_under (turning_on ~testmode:true names) (config ()) with
          | Ok opts -> opts
          | Error e -> failwith ("required: a test client was refused: " ^ e.err_msg) in
        let held = testing names in
        let starts = testing [] in
        let unset = List.filter (fun (e : option_entry) -> match Sdk_option.walk held e.oe_keys with
            | Noval | Null | Str "" -> true
            | _ -> false) required in
        let own = List.filter (fun name ->
            is_true (Sdk_option.walk starts (String.split_on_char '.' (active_path name)))) names in
        let refused = ref 0 and created = ref 0 in
        let judge options config on =
          let want = List.find_opt (fun (e : option_entry) -> match e.oe_feature with
              | Some name -> List.mem name on
              | None -> true) unset in
          match made_under options config, want with
          | Ok _, None -> incr created
          | Ok _, Some e -> failwith ("required: a client without " ^ e.oe_path ^ " was created")
          | Error err, None -> failwith ("required: a client that needs none was refused: " ^ err.err_msg)
          | Error err, Some e ->
            check_str ("required: " ^ err.err_msg) err.err_code "option_required";
            check ("required: " ^ err.err_msg)
              (String.ends_with ~suffix:(": the " ^ e.oe_path ^ " option is required") err.err_msg);
            incr refused in
        judge (turning_on []) (config ()) own;
        List.iter (fun name ->
            let others = List.filter (fun one -> one <> name) own in
            let on = name :: others in
            judge (turning_on [name]) (config ()) on;
            judge (turning_on []) (switched_on name) on;
            judge (turning_off name) (config ()) others;
            judge (turning_off name) (switched_on name) others;
            if active_path name = path_of "feature" ^ "." ^ name ^ ".active" then begin
              let listed = turning_on [] in
              place ~replace:true listed (path_of "feature")
                (ja [jo [("name", Str name); ("active", Bool true)]]);
              judge listed (config ()) on
            end) names;
        Printf.printf "required: refused %d client(s), created %d with its feature off\n" !refused !created)

(* Of several keys a caller may not set, construction names the deepest, and
 * of keys as deep, the first in slot order. *)
let () =
  test "construction.of several refused keys the deepest is named" (fun () ->
      let keys = refused_keys () in
      let depth path = List.length (String.split_on_char '.' path) in
      (* The deeper key is set, and the shallower beside it unless the deeper
       * sits beneath it. *)
      let refused (shallow, _, _) (deep, code, said) =
        let given = at_path (jo [("auth", auth_off ())]) in
        ignore (setpath given (Str deep) (Str "x"));
        if not (starts_with deep (shallow ^ ".")) then ignore (setpath given (Str shallow) (Str "x"));
        match Sdk_client.make given with
        | _ -> failwith ("options: no " ^ code ^ " error: " ^ said)
        | exception Sdk_error_exc e ->
          check_str ("options: the refusal " ^ e.err_msg) e.err_code code;
          check ("options: the refusal names " ^ said ^ ": " ^ e.err_msg) (substr_contains e.err_msg said) in
      let deeper = ref 0 and level = ref 0 in
      List.iteri (fun i ((first, _, _) as one) ->
          List.iteri (fun j ((later, _, _) as other) ->
              if j > i && first <> later then begin
                if !deeper = 0 && depth first < depth later then (refused one other; incr deeper);
                if !level = 0 && depth first = depth later then (refused other one; incr level)
              end) keys) keys;
      Printf.printf "options: of keys set together, refused the deeper of %d pair(s) and the first of %d as deep\n"
        !deeper !level)

(* What a caller can write into: the copy client_options hands out and the
 * root context's options, at any depth. None of it reaches a request or
 * client_options, and neither field takes an assignment. *)
let () =
  test "construction.a write into the options changes no request" (fun () ->
      let sent = ref [] in
      let fetch = Func (fun _ args _ _ ->
          let headers = getp (getelem args (Num 1.)) "headers" in
          sent := !sent @ [(text (getelem args (Num 0.)),
                            List.map (fun k -> (String.lowercase_ascii k, text (getp headers k))) (keysof headers))];
          jo [("status", Num 200.); ("statusText", Str "OK");
              ("headers", jo [("content-type", Str "application/json")]);
              ("json", json_thunk (empty_map ()))]) in
      let before = "http://before.example.test" and after = "http://after.example.test" in
      let root (client : sdk_client) = match client.cl_rootctx with
        | Some ctx -> ctx | None -> failwith "options: a client has no root context" in
      let holders = [
        ("the copy client_options hands out", (fun (c : sdk_client) -> client_options c));
        ("the root context's options", (fun c -> (root c).c_options)) ] in
      let writes = [
        ("a header added inside the headers map", path_of "headers" ^ ".x-written", "written");
        ("base replaced", path_of "base", after) ] in
      List.iter (fun (holder, get) ->
          List.iter (fun (write, path, value) ->
              let label = "options: " ^ holder ^ ", " ^ write in
              let client = Sdk_client.make (at_path (jo [
                  ("auth", auth_off ()); ("base", Str before);
                  ("path", jo [("prefix", Str ""); ("suffix", Str "")]);
                  ("headers", jo [("x-kept", Str "kept")]);
                  ("system", jo [("fetch", fetch)])])) in
              let held = get client in
              ignore (setpath held (Str path) (Str value));
              check_vstr (label ^ ": written in place") (getpath_s held path) value;
              sent := [];
              let res = Sdk_client.direct client (jo [("path", Str "/written"); ("method", Str "GET")]) in
              check (label ^ ": the request failed: " ^ stringify res) (getp res "ok" = Bool true);
              let (url, headers) = match !sent with
                | first :: _ -> first | [] -> failwith (label ^ ": no request was sent") in
              check_str (label ^ ": the request goes to the base built with") url (before ^ "/written");
              check (label ^ ": the header built with is sent") (List.assoc_opt "x-kept" headers = Some "kept");
              check (label ^ ": a header written in is sent") (not (List.mem_assoc "x-written" headers));
              let read = at_home (client_options client) in
              check_vstr (label ^ ": client_options reads the base built with") (getp read "base") before;
              check (label ^ ": client_options reads a header written in")
                (getp (getp read "headers") "x-written" = Noval))
            writes)
        holders;
      print_endline "options: 2 writes into the copy client_options hands out and 2 into the root context's, no request changed")

(* An invalid option is refused with the struct port's own validation message. *)
let () =
  test "construction.refuses an invalid option" (fun () ->
      match Sdk_client.make (at_path (jo [("auth", auth_off ()); ("headers", Str "none")])) with
      | _ -> failwith "options: an invalid option constructs"
      | exception Sdk_error_exc e ->
        check_str ("options: the refusal " ^ e.err_msg) e.err_code "options_invalid";
        let says = "Expected field " ^ path_of "headers" ^ " to be map, but found string" in
        check ("options: the struct port's message: " ^ e.err_msg) (starts_with e.err_msg says))

(* Each map an option with a default sits in: an empty one is filled, and a
 * value of another kind is refused, never replaced by the defaults. So is one
 * in place of the feature map that test mode switches the mock on in. *)
let () =
  test "construction.refuses a value given where an option takes a map" (fun () ->
      let typed = List.filter (fun (e : option_entry) -> e.oe_active && e.oe_default <> Noval)
          (Array.to_list Sdk_option.entries) in
      let maps = List.sort_uniq compare (List.concat_map (fun (e : option_entry) ->
          let rec above acc = function
            | [] | [_] -> []
            | key :: rest -> let here = acc @ [key] in here :: above here rest in
          above [] e.oe_keys) typed) in
      check "options: this SDK's table has no option with a default inside a map" (maps <> []);
      List.iter (fun keys ->
          let label = String.concat "." keys in
          let given = empty_map () in
          Sdk_option.place given (Sdk_option.entry "base").oe_keys (Str keyless_base);
          Sdk_option.place given keys (empty_map ());
          Sdk_option.place given (Sdk_option.entry "auth.active").oe_keys (Bool false);
          match Sdk_client.make (filled given) with
          | exception Sdk_error_exc e -> failwith ("options: an empty " ^ label ^ " is refused: " ^ e.err_msg)
          | client ->
            let opts = client_options client in
            let depth = List.length keys in
            List.iter (fun (e : option_entry) ->
                if depth < List.length e.oe_keys && List.filteri (fun i _ -> i < depth) e.oe_keys = keys then
                  check ("options: " ^ e.oe_path ^ " holds its default beneath an empty " ^ label)
                    (veq (Sdk_option.walk opts e.oe_keys) e.oe_default)) typed) maps;
      let cases = List.concat_map (fun keys ->
          List.map (fun v ->
              let given = empty_map () in
              Sdk_option.place given keys v;
              (String.concat "." keys, given)) [Num 123.; Str "x"]) maps
        @ List.map (fun path ->
            let given = empty_map () in
            Sdk_option.place given (String.split_on_char '.' path) (Num 5.);
            Sdk_option.place given (Sdk_option.entry "test.active").oe_keys (Bool true);
            (path, given)) [Sdk_option.path "feature"; path_of "feature.test"] in
      List.iter (fun (label, given) ->
          match Sdk_client.make given with
          | _ -> failwith ("options: " ^ label ^ ": a client was made")
          | exception Sdk_error_exc e ->
            check_str ("options: " ^ label ^ ": " ^ e.err_msg) e.err_code "options_invalid") cases;
      Printf.printf "construction: refused %d value(s) given where a map is expected\n" (List.length cases))

let refused_with (given : value) (code : string) (said : string) : unit =
  match Sdk_client.make given with
  | _ -> failwith ("options: no " ^ code ^ " error: " ^ said)
  | exception Sdk_error_exc e ->
    check_str ("options: the refusal " ^ e.err_msg) e.err_code code;
    check ("options: the refusal says " ^ said ^ ": " ^ e.err_msg) (substr_contains e.err_msg said)

(* The value a caller passed in an option's earlier form: a comma string for
 * a list, a numeric string for an integer, else a value of the kind it was. *)
let former_value (e : option_entry) (from : string) : value =
  match from with
  | "null" -> Null
  | "number" -> Num 20.
  | "boolean" -> Bool true
  | "list" -> lst [Str "x"]
  | "map" -> jo [("tenant", Str "x")]
  | _ -> Str (match Sdk_option.initial e.oe_id with List _ -> "a,b" | Num _ -> "4" | _ -> "x")

(* Each option passed in its earlier form is refused before validation, with
 * the code and the words its table entry carries: the first entry, in slot
 * order, whose earlier form the value is. *)
let () =
  test "construction.refuses an option in its earlier form" (fun () ->
      let entries = Array.to_list Sdk_option.entries in
      let refused = ref 0 in
      List.iter (fun (e : option_entry) ->
          match e.oe_earlier with
          | None -> ()
          | Some earlier ->
            let given = if earlier.oee_at = path_of "auth" then at_path (empty_map ())
              else at_path (jo [("auth", auth_off ())]) in
            Sdk_option.place given (String.split_on_char '.' earlier.oee_at) (former_value e earlier.oee_from);
            let first = List.find_map (fun (o : option_entry) -> match o.oe_earlier with
                | Some w when w.oee_at = earlier.oee_at && w.oee_from = earlier.oee_from -> Some w
                | _ -> None) entries in
            let first = Option.value first ~default:earlier in
            refused_with given first.oee_code ("the " ^ first.oee_at ^ " option " ^ first.oee_text);
            incr refused) entries;
      Printf.printf "options: refused %d earlier form(s)\n" !refused;
      (* The base model's lists and integers each had an earlier form. *)
      check "options: an earlier form is refused" (!refused > 0))

(* The server_var_required refusal is cleaned: a credential the base URL
 * carries is masked. *)
let () =
  test "construction.a server variable refusal masks a credential the base URL carries" (fun () ->
      let canary = "zzsecret-q7w8e9" in
      match Sdk_client.make (at_path (jo [
          ("base", Str ("https://user:" ^ canary ^ "@api.example.test/bot{zzvar}"));
          ("clean", jo [("values", lst [Str canary])])])) with
      | _ -> failwith "server variable: the client was built without its variable"
      | exception Sdk_error_exc e ->
        check_str ("server variable: " ^ e.err_msg) e.err_code "server_var_required";
        check ("server variable: names the variable: " ^ e.err_msg)
          (substr_contains e.err_msg "the server variable 'zzvar' is required");
        check ("server variable: the credential is sent out: " ^ e.err_msg)
          (not (substr_contains e.err_msg canary));
        check ("server variable: the base URL is masked: " ^ e.err_msg)
          (substr_contains e.err_msg "https://user:[redacted]@api.example.test/bot{zzvar}"))

(* A server the caller names gives the base its URL, filled from its own
 * variables beneath the caller's, and only those; a name the API does not
 * declare is refused. *)
let () =
  test "construction.a server named by the caller" (fun () ->
      let servers = match getp (Sdk_config.make_config ()) "servers" with List r -> !r | _ -> [] in
      (* A placeholder is a name of word characters in braces, as the SDK
       * reads one; any other brace is text. *)
      let filled url vars =
        let n = String.length url in
        let word c = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
                     || (c >= '0' && c <= '9') || c = '_' in
        let rec name_end j = if j < n && word url.[j] then name_end (j + 1) else j in
        let b = Buffer.create n in
        let i = ref 0 in
        while !i < n do
          let j = if url.[!i] = '{' then name_end (!i + 1) else !i in
          if j > !i + 1 && j < n && url.[j] = '}' then begin
            let name = String.sub url (!i + 1) (j - !i - 1) in
            Buffer.add_string b (match getp vars name with
                | Str v when v <> "" -> v
                | _ -> "test-" ^ name);
            i := j + 1
          end else begin
            Buffer.add_char b url.[!i];
            incr i
          end
        done;
        Buffer.contents b in
      let named = ref 0 in
      List.iter (fun sv ->
          match getp sv "name" with
          | Str name ->
            let label = "server " ^ name ^ ": " in
            let own = getp sv "variables" in
            let client = Sdk_client.make (at_path (jo [
                ("test", jo [("active", Bool true)]);
                ("server", jo [("name", Str name); ("variable", jo [("zzown", Str "Z1")])])])) in
            let resolved = at_home (client_options client) in
            let vars = getpath_s resolved "server.variable" in
            check_vstr (label ^ "the caller's variable") (getp vars "zzown") "Z1";
            let keys = match vars with Map m -> List.map fst m.entries | _ -> [] in
            List.iter (fun k ->
                if k <> "zzown" then check_vstr (label ^ "its own " ^ k) (getp vars k) (text (getp own k)))
              keys;
            let count = match own with Map m -> List.length m.entries | _ -> 0 in
            check (label ^ "only its own variables") (count + 1 = List.length keys);
            check_vstr (label ^ "the base") (getp resolved "base") (filled (text (getp sv "url")) vars);
            incr named
          | _ -> ()) servers;
      (match Sdk_client.make (at_path (jo [
           ("test", jo [("active", Bool true)]);
           ("server", jo [("name", Str "zznone")])])) with
       | _ -> failwith "server: a name the API does not declare built a client"
       | exception Sdk_error_exc e -> check_str ("server: " ^ e.err_msg) e.err_code "server_unknown");
      Printf.printf "server variable: %d named server(s) gave the base and only their own variables\n" !named)

(* test.active puts a client in test mode as Sdk_client.test does: the test
 * feature on, so the mock answers. *)
let () =
  test "construction.test.active switches test mode on" (fun () ->
      let client = Sdk_client.make (at_path (jo [("test", jo [("active", Bool true)])])) in
      check_str "test.active: the client's mode" client.cl_mode "test";
      let root = match client.cl_rootctx with
        | Some r -> r | None -> failwith "test.active: a client has no root context" in
      check "test.active: test mode is on" (Sdk_option.option root Sdk_option.derived_testmode = Bool true);
      if not (is_nullish (getp (getp (Sdk_config.make_config ()) "feature") "test")) then begin
        check "test.active: the test feature is on" (Sdk_option.feature_option root "test" "active" = Bool true);
        (* The caller's own switch keeps the mock off, and the client in test mode. *)
        let off = Sdk_client.make (at_path (jo [
            ("test", jo [("active", Bool true)]);
            ("feature", jo [("test", jo [("active", Bool false)])])])) in
        match off.cl_rootctx with
        | Some r ->
          check "test.active: test mode is on beside the caller's switch"
            (Sdk_option.option r Sdk_option.derived_testmode = Bool true);
          check "test.active: the caller's switch stands"
            (Sdk_option.feature_option r "test" "active" = Bool false)
        | None -> failwith "test.active: a client has no root context"
      end)

(* A feature that starts has the settings the model gives it, whether its
 * switch alone is given or the model starts it, and wherever this SDK sets the
 * switch. *)
let () =
  test "construction.a feature that starts has the model's settings" (fun () ->
      let config = Sdk_config.make_config in
      let entries v = match v with Map m -> m.entries | _ -> [] in
      let features = entries (getp (config ()) "feature") in
      let at path node = Sdk_option.walk node (String.split_on_char '.' path) in
      let held = ref 0 in
      List.iter (fun on ->
          let options = filled (turning_on on) in
          match made_under options (config ()) with
          | Error e -> failwith ("features: a client was refused: " ^ e.err_msg)
          | Ok made ->
            List.iter (fun (name, own) ->
                if is_true (at (active_path name) made) then
                  List.iter (fun (key, value) ->
                      let path = path_of "feature" ^ "." ^ name ^ "." ^ key in
                      match at path options with
                      | (Noval | Null) when key <> "active" ->
                        check ("features: " ^ path) (veq value (at path made));
                        incr held
                      | _ -> ()) (entries (getp own "options"))) features)
        ([] :: List.map (fun (name, _) -> [name]) features);
      Printf.printf "features: a client held %d setting(s) of the model\n" !held)

(* A list a caller passes replaces the option's default whole, and one left
 * unset holds the default. *)
let () =
  test "construction.a list option replaces its default" (fun () ->
      let client = Sdk_client.make (at_path (jo [
          ("base", Str keyless_base);
          ("auth", auth_off ());
          ("allow", jo [("method", lst [Str "GET"])]);
          ("clean", jo [("values", lst [Str "zzvalue-q1w2e3"])])])) in
      let root = match client.cl_rootctx with
        | Some r -> r | None -> failwith "lists: a client has no root context" in
      let held id = Sdk_option.option root (Sdk_option.entry id) in
      let length v = match v with List r -> List.length !r | _ -> -1 in
      check_int "lists: allow.method holds the method given" (length (held "allow.method")) 1;
      let set = Sdk_option.option root Sdk_option.derived_allowmethod in
      check "lists: GET is allowed" (Sdk_option.allows set "get");
      check "lists: POST is not" (not (Sdk_option.allows set "POST"));
      check_int "lists: clean.values holds the value given" (length (held "clean.values")) 1;
      check "lists: clean.keys holds its default" (veq (held "clean.keys") (Sdk_option.initial "clean.keys"));
      let masked = match client.cl_utility.u_clean root (Str "zzvalue-q1w2e3") with Str s -> s | v -> stringify v in
      check_str "lists: the value given is masked" masked (text (getp root.c_cleancfg "mask")))

(* With auth switched off a client is built without a credential even where
 * the project requires one, and its requests carry none. *)
let () =
  test "construction.auth.active false builds a client that sends no credential" (fun () ->
      let sent = ref [] in
      let fetch = Func (fun _ args _ _ ->
          sent := !sent @ [jsonify args];
          jo [("status", Num 200.); ("statusText", Str "OK");
              ("headers", jo [("content-type", Str "application/json")]);
              ("json", json_thunk (empty_map ()))]) in
      let client = Sdk_client.make (at_path (bound ~key:"OFFKEY-z9x8" ~pass:"OFFPASS-z9x8"
          (jo [("base", Str keyless_base); ("auth", auth_off ()); ("system", jo [("fetch", fetch)])]))) in
      let res = Sdk_client.direct client (jo [("path", Str "/off"); ("method", Str "GET")]) in
      check ("auth off: the request failed: " ^ stringify res) (getp res "ok" = Bool true);
      check_int "auth off: one request" (List.length !sent) 1;
      List.iter (fun seen ->
          check ("auth off: the key was sent: " ^ seen) (not (substr_contains seen "OFFKEY-z9x8"));
          check ("auth off: the password was sent: " ^ seen) (not (substr_contains seen "OFFPASS-z9x8")))
        !sent)

(* ---- sets of schemes ---- *)

let set_skip (why : string) : unit = print_endline ("SKIP construction sets: " ^ why)

let set_name (set : value) : string = text (getp set "name")

let set_signs (set : value) : bool = List.exists (fun s -> text (getp s "kind") = "hmac") (schemes_of set)

let has_feature (name : string) : bool =
  match getp (getp (Sdk_config.make_config ()) "feature") name with Map _ -> true | _ -> false

let set_credential (set : value) : string list = texts (getp set "credential")

(* A value at each option a set's schemes read, and the signer on where the
 * set signs and this SDK carries it. *)
let keys_of (set : value) : value =
  let keys = empty_map () in
  List.iter (fun id -> place keys (id_home id) (Str "v1")) (set_ids set);
  if set_signs set && has_feature "hmac" then place keys (home_of (path_of "feature.hmac.active")) (Bool true);
  keys

(* The options with the secrets and station features off, where this SDK carries
 * them: a model that switches one on exempts every client from the refusal. *)
let quietly (options : value) : value =
  List.iter (fun name ->
      if has_feature name then place options (home_of (path_of ("feature." ^ name ^ ".active"))) (Bool false))
    ["secrets"; "station"];
  options

(* Whether a client of a set can be built outside test mode. *)
let buildable (set : value) : bool = not (set_signs set) || has_feature "hmac" || set_credential set = []

let with_scheme (options : value) (name : string) : value =
  let out = match options with Map _ -> clone options | _ -> empty_map () in
  place out (id_home "auth.scheme") (Str name);
  out

(* A client of this SDK's own config built of these options. A base of its
 * own leaves the set to the caller and the values. *)
let set_client (options : value) : sdk_client =
  let given = match options with Map _ -> clone options | _ -> empty_map () in
  (match getpath_s given (id_home "base") with
   | Str _ -> ()
   | _ -> place given (id_home "base") (Str keyless_base));
  Sdk_client.make (at_path given)

(* The set a client of these options chose. *)
let chose (options : value) : string =
  text (getpath_s (at_home (client_options (set_client options))) (id_home "auth.scheme"))

let refused_by ?(words = []) (options : value) (code : string) : unit =
  match set_client options with
  | _ -> failwith ("sets: expected a " ^ code ^ " error")
  | exception Sdk_error_exc e ->
    check_str ("sets: " ^ e.err_msg) e.err_code code;
    List.iter (fun word -> check (word ^ ": " ^ e.err_msg) (substr_contains e.err_msg word)) words

(* Every scheme of every set, once, by name. *)
let set_schemes () : value list =
  List.fold_left (fun found s ->
      if List.exists (fun f -> text (getp f "name") = text (getp s "name")) found then found
      else found @ [s]) [] (List.concat_map schemes_of (sets ()))

let kinds_count (schemes : value list) (kind : string) : int =
  List.length (List.filter (fun s -> text (getp s "kind") = kind) schemes)

let scheme_named (schemes : value list) (name : string) : bool =
  List.exists (fun s -> text (getp s "name") = name) schemes

(* A set is named by its schemes' declared names joined by +, in any order; a
 * set of one scheme by that name, or by a kind no other scheme has. A name no
 * set sends alone, an unknown name and a shared kind are refused, listing the sets. *)
let () =
  test "construction.sets: auth.scheme names a set" (fun () ->
      let named = List.filter (fun set -> set_name set <> "" && buildable set) (sets ()) in
      match named with
      | [] -> set_skip "this SDK declares no named set"
      | _ ->
        let schemes = set_schemes () in
        let bykind = List.length (List.filter (fun set ->
            let names = List.map (fun s -> text (getp s "name")) (schemes_of set) in
            List.iter (fun name ->
                check_str ("sets: " ^ name) (chose (with_scheme (keys_of set) name)) (set_name set))
              [set_name set; String.concat "+" (List.rev names)];
            let kind = text (getp (List.hd (schemes_of set)) "kind") in
            if List.length names = 1 && kinds_count schemes kind = 1 && not (scheme_named schemes kind)
            then (check_str ("sets: " ^ kind) (chose (with_scheme (keys_of set) kind)) (set_name set); true)
            else false) named) in
        let setnames = String.concat ", " (List.map set_name (sets ())) in
        refused_by ~words:["'zznoset'"; setnames] (with_scheme (empty_map ()) "zznoset") "scheme_unknown";
        let alone = List.filter_map (fun set ->
            match schemes_of set with [one] -> Some (text (getp one "name")) | _ -> None) (sets ()) in
        let inner = List.find_opt (fun s -> not (List.mem (text (getp s "name")) alone)) schemes in
        (match inner with
         | Some s ->
           let name = text (getp s "name") in
           let holder = List.find (fun set -> scheme_named (schemes_of set) name) (sets ()) in
           refused_by ~words:["'" ^ name ^ "'"; set_name holder] (with_scheme (empty_map ()) name) "scheme_unknown"
         | None -> ());
        let shared = List.find_opt (fun k -> kinds_count schemes k > 1 && not (scheme_named schemes k))
            (List.map (fun s -> text (getp s "kind")) schemes) in
        (match shared with
         | Some k -> refused_by ~words:["'" ^ k ^ "'"] (with_scheme (empty_map ()) k) "scheme_ambiguous"
         | None -> ());
        let refused = 1 + (if Option.is_none inner then 0 else 1) + (if Option.is_none shared then 0 else 1) in
        Printf.printf "sets: named %d set(s), %d by kind, refused %d name(s)\n" (List.length named) bykind refused)

(* With none named, the server in use names the set; else the first set whose
 * every option has a value; else the first, sent with what it has. *)
let () =
  test "construction.sets: with no set named, the first whose every option has a value" (fun () ->
      let all = sets () in
      let usable = List.filter buildable all in
      if List.length all < 2 || List.length usable < 2 then set_skip "this SDK declares one set"
      else begin
        let met = List.length (List.filter (fun set ->
            let given = set_ids set in
            let expected = List.find (fun s -> List.for_all (fun id -> List.mem id given) (set_ids s)) all in
            check_str ("sets: " ^ set_name set) (chose (keys_of set)) (set_name expected);
            set_name expected = set_name set) usable) in
        let testmode = empty_map () in
        place testmode (id_home "test.active") (Bool true);
        check_str "sets: a client of no values takes the first set" (chose testmode) (set_name (List.hd all));
        let byserver = List.length (List.filter (fun server ->
            match getp server "set" with
            | Str name ->
              (match List.find_opt (fun set -> set_name set = name) all with
               | Some set when buildable set ->
                 let opts = keys_of set in
                 place opts (id_home "server.name") (getp server "name");
                 check_str ("sets: the server " ^ text (getp server "name")) (chose opts) name;
                 true
               | _ -> false)
            | _ -> false) (config_list "servers")) in
        Printf.printf "sets: chose %d of %d set(s) by their values, %d by the server\n"
          met (List.length usable) byserver
      end)

(* Where the project requires its credential, a client no set of which it can
 * send is refused, naming every set that needs one, sets by or and options by
 * and; a set the caller names is refused without its own options, by path. *)
let () =
  test "construction.sets: refuses a client that can send no set, naming each" (fun () ->
      let all = sets () in
      let required = List.filter (fun set -> set_credential set <> []) all in
      match required, all with
      | [], _ | _, [] -> set_skip "this SDK's project requires no credential of its first set"
      | _, first :: _ when set_credential first = [] ->
        set_skip "this SDK's project requires no credential of its first set"
      | _, first :: _ ->
        let words =
          if List.length required > 1 then
            "set " ^ String.concat ", or " (List.map (fun set ->
                String.concat " and " (List.map (fun id -> "`" ^ Sdk_option.path id ^ "`") (set_credential set)))
                required)
          else "set the " ^ String.concat " and " (id_paths (getp first "credential")) ^ " option" in
        refused_by ~words:[words; "set " ^ path_of "auth.active" ^ " to false"] (quietly (empty_map ()))
          "auth_required";
        let bynames = List.length (List.filter (fun set ->
            if set_name set <> "" && buildable set then begin
              let own = "set the " ^ String.concat " and " (id_paths (getp set "credential")) ^ " option" in
              refused_by ~words:[own] (with_scheme (quietly (empty_map ())) (set_name set)) "auth_required";
              ignore (chose (with_scheme (quietly (keys_of set)) (set_name set)));
              true
            end
            else false) required) in
        Printf.printf "sets: refused naming %d set(s), and %d named set(s) without their own options\n"
          (List.length required) bynames)

(* auth.name and auth.prefix place the credential of a set of one scheme; a
 * set of several places each where the API declares it, and refuses either. *)
let () =
  test "construction.sets: a set of several schemes takes no auth.name or auth.prefix" (fun () ->
      match List.filter (fun set -> List.length (schemes_of set) > 1 && buildable set) (sets ()) with
      | [] -> set_skip "every set of this SDK holds one scheme"
      | several ->
        List.iter (fun set ->
            List.iter (fun key ->
                let opts = with_scheme (keys_of set) (set_name set) in
                place opts (id_home ("auth." ^ key)) (Str "zz");
                refused_by ~words:["'" ^ set_name set ^ "'"; path_of ("auth." ^ key)] opts "set_placement")
              ["name"; "prefix"]) several;
        Printf.printf "sets: refused auth.name and auth.prefix for %d set(s) of several schemes\n"
          (List.length several))

(* One direct call of a client of these options, given parts of its own. *)
let directly ?(call : (string * value) list = []) (options : value) : answered =
  let (fetch, sent) = answering 200. "OK" in
  let opts = match options with Map _ -> clone options | _ -> empty_map () in
  place opts (id_home "base") (Str keyless_base);
  place opts "system" (jo [("fetch", fetch)]);
  let client = Sdk_client.make (at_path opts) in
  let args = jo [("path", Str "/probe"); ("method", Str "GET")] in
  List.iter (fun (key, v) -> setp args key v) call;
  let res = Sdk_client.direct client args in
  check ("sets: the request failed: " ^ stringify res) (getp res "ok" = Bool true);
  check_int "sets: one request" (List.length !sent) 1;
  { client; wire = last sent; said = "" }

(* A value that went out as a credential is one the cleaned copies mask. *)
let registered (got : answered) (v : string) : bool =
  match got.client.cl_rootctx with
  | Some root -> not (substr_contains (stringify (got.client.cl_utility.u_clean root (jo [("probe", Str v)]))) v)
  | None -> failwith "a client has no root context"

let formed (scheme : value) (value : string) : string =
  let auth = getp scheme "auth" in
  let prefix = match text (getp auth "in"), getp auth "prefix" with
    | ("" | "header"), Str p -> p
    | _ -> "" in
  if prefix = "" then value else prefix ^ " " ^ value

(* Whether each scheme of a set places a credential. *)
let places_each (set : value) : bool =
  List.for_all (fun scheme -> List.mem (kind_of_scheme scheme) placing) (schemes_of set)

(* Where among the schemes of a set those are whose credential goes out: of
 * those that send under one name in one place, the last. *)
let sending (schemes : value list) : int list =
  let rec walk i = function
    | [] -> []
    | scheme :: rest -> (if shares_name [scheme] rest then [] else [i]) @ walk (i + 1) rest in
  walk 0 schemes

(* Where those are that share a place with no other scheme of the set. *)
let unshared (schemes : value list) : int list =
  List.concat (List.mapi (fun i scheme ->
      if shares_name [scheme] (List.filteri (fun j _ -> i <> j) schemes) then [] else [i]) schemes)

(* With no feature placing it, each scheme of a set of several sends its own
 * options where the API declares it, whether the set is named or chosen by
 * its values. Of schemes that share a place the last one's credential is there. *)
let () =
  test "construction.sets: a set of several schemes places each credential where its scheme declares it" (fun () ->
      match List.filter (fun set -> List.length (schemes_of set) > 1 && places_each set) (sets ()) with
      | [] -> set_skip "this SDK declares no set of several schemes that each place a credential"
      | several ->
        let count = ref 0 in
        List.iter (fun set ->
            let own = List.mapi (fun i _ -> (Printf.sprintf "ZZSET%dA" i, Printf.sprintf "ZZSET%dB" i))
                (schemes_of set) in
            let keys = empty_map () in
            List.iter2 (fun scheme (key, pass) ->
                match slot_ids scheme with
                | first :: rest ->
                  place keys (id_home first) (Str key);
                  (match rest with
                   | second :: _ when text (getp scheme "kind") = "basic" -> place keys (id_home second) (Str pass)
                   | _ -> ())
                | [] -> ()) (schemes_of set) own;
            let ways = [with_scheme keys (set_name set)] @ (if chose keys = set_name set then [keys] else []) in
            List.iter (fun options ->
                let wire = (directly (quietly options)).wire in
                List.iter (fun i ->
                    let scheme = List.nth (schemes_of set) i in
                    let (key, pass) = List.nth own i in
                    let value = if text (getp scheme "kind") = "basic" then base64_encode (key ^ ":" ^ pass) else key in
                    let label = "sets: " ^ set_name set ^ ": " ^ text (getp scheme "name") ^ ": " ^ shown wire in
                    (match carried wire scheme with
                     | Some got -> check_str label got (formed scheme value)
                     | None -> failwith (label ^ ": carried none"));
                    incr count) (sending (schemes_of set))) ways) several;
        Printf.printf "sets: placed %d credential(s) of %d set(s) of several schemes, each where its scheme declares it\n"
          !count (List.length several))

(* auth.name moves the credential of a set of one scheme. What the caller sets
 * under either name goes out where the client places none, and is a value to
 * clean; both names give way to a credential the client places. *)
let () =
  test "construction.what a caller sets under a renamed credential" (fun () ->
      let keyed = credentialed (at_home (getp (Sdk_config.make_config ()) "options")) in
      let declared = match first_set () with
        | Some set when List.length (schemes_of set) = 1 && not keyed -> placers set
        | _ -> [] in
      match declared with
      | [] -> print_endline "renamed: skipped, the first set of this SDK places no one credential a client could rename"
      | _ when resolved () <> None -> Option.iter print_endline (resolved ())
      | own :: _ ->
        let name = "X-App-Id" in
        let where = where_of own in
        let renamed = scheme_at where name in
        let without = [(id_home "auth.active", Bool false)]
                      :: (if first_required () = [] then [[]] else []) in
        let sent = ref 0 and replaced = ref 0 in
        List.iter (fun scheme ->
            List.iter (fun way ->
                let answer more = answer401 ~scheme (options_of (way :: (id_home "auth.name", Str name) :: more)) in
                List.iter (fun more ->
                    let got = answer more in
                    let label = "renamed: " ^ shown_way way ^ ": " ^ shown got.wire in
                    check label (carried got.wire scheme = Some "RENAMED01");
                    check (label ^ ": went out unregistered") (registered got "RENAMED01");
                    incr sent) without;
                let wire = (answer (first_keys "KEYED01")).wire in
                check ("renamed: " ^ shown_way way ^ " beside the credential: " ^ shown wire)
                  (carries_one ~but:"RENAMED01" wire renamed);
                incr replaced) (ways scheme "RENAMED01")) [own; renamed];
        Printf.printf "renamed: the caller's %s went out %d time(s) and gave way %d time(s)\n"
          where !sent !replaced)

(* A client's header replaces the default of the same name, so one goes out. *)
let () =
  test "construction.a client's header replaces a default whatever its case" (fun () ->
      let defaults = getp (at_home (getp (Sdk_config.make_config ()) "options")) "headers" in
      List.iter (fun name ->
          List.iter (fun own ->
              let wire = (directly (jo [("auth", auth_off ()); ("headers", jo [(own, Str "CLIENT01")])])).wire in
              check (own ^ ": " ^ shown wire) (values_of wire name = ["CLIENT01"]))
            (spellings name))
        (keysof defaults))

(* What a call passes under a name, itself or as its operation's argument, goes
 * out in place of the client's and of the credential, and the call is not
 * changed. A query argument gives way to the credential, and is then no secret. *)
let () =
  test "construction.what a call passes replaces the client's whatever a header's case" (fun () ->
      let off = [("auth", auth_off ())] in
      let cases = match first_set () with
        | None -> []
        | Some set ->
          (match placers set with
           | [] -> []
           | one :: _ ->
             (one, off) :: (if 1 = List.length (schemes_of set) then [(one, first_keys "KEYED01")] else [])) in
      let sent = ref 0 in
      List.iteri (fun i (scheme, given) ->
          let name = sent_as scheme in
          let clients = ways scheme "CLIENT01" in
          let calls = if "query" = where_of scheme
            then [("query", jo [(name, Str "CALL01")]); ("path", Str ("/probe?" ^ name ^ "=CALL01"))]
            else List.rev (ways scheme "CALL01") in
          List.iteri (fun j call ->
              let options = options_of (List.nth clients (j mod List.length clients) :: given) in
              let passed = shown_way call in
              let got = directly ~call:[call] options in
              let label = passed ^ ": " ^ shown got.wire in
              check label (carried got.wire scheme = Some "CALL01");
              check_str (label ^ ": the call was changed") (shown_way call) passed;
              check (label ^ ": went out unregistered") (0 = i || registered got "CALL01");
              let argued = answer401 ~scheme ~given:[(name, Str "CALL01")] options in
              let yields = 2 = i && "query" = where_of scheme in
              check ("an argument: " ^ shown argued.wire)
                (carried argued.wire scheme = Some (if yields then "KEYED01" else "CALL01"));
              check "what gave way was registered" (not (yields && registered argued "CALL01"));
              (* Through a binary handle, what the entity's match holds is the call's own. *)
              let transfer = jo [("slot", Str ""); ("direction", Str "write")] in
              let filed = refused_call ~scheme
                  { (Sdk_make_context.default_ctxspec ()) with
                    cs_match = Some (jo [(name, Str "HELD01")]); cs_ctrl = Some (jo [("transfer", transfer)]) }
                  options in
              check ("a handle: " ^ shown filed.wire)
                (carried filed.wire scheme = Some (if yields then "KEYED01" else "HELD01"));
              sent := !sent + (if yields then 1 else 2)) calls)
        ((scheme_at "header" "x-probe-a", off) :: cases);
      Printf.printf "call: what a call passed went out %d time(s)\n" !sent)

(* In a set of several, what the caller sets stands in for the one scheme it names
 * and goes out beside the credentials of the others. Under the first set's
 * name it gives way to another set, and goes out where that one sends nothing. *)
let () =
  test "construction.sets: what a caller sets beside a set" (fun () ->
      let first = match first_set () with Some set -> placers set | None -> [] in
      let raw = List.filter (fun set -> set_credential set = [] && places_each set) (sets ()) in
      let several = List.filter (fun set ->
          List.length (schemes_of set) > 1 && unshared (schemes_of set) <> []) raw in
      let others = List.filter (fun set -> first <> [] && not (shares_name first (schemes_of set))) raw in
      if List.length several + List.length others = 0 then
        set_skip "no set of this SDK leaves a name for the caller to set"
      else if resolved () <> None then Option.iter print_endline (resolved ())
      else begin
        let send set scheme (at, v) keys =
          let opts = clone keys in
          place opts at v;
          answer401 ~scheme (with_scheme opts (set_name set)) in
        let beside = ref 0 and dropped = ref 0 and kept = ref 0 in
        List.iter (fun set ->
            let held = schemes_of set in
            List.iter (fun i ->
                let scheme = List.nth held i in
                let rest = List.filteri (fun j _ -> i <> j) held in
                let keys = options_of (List.map (fun id -> (id_home id, Str "SETKEY01"))
                                         (List.concat_map slot_ids rest)) in
                List.iter (fun way ->
                    let got = send set scheme way keys in
                    let label = "sets: " ^ set_name set ^ ": " ^ shown_way way ^ ": " ^ shown got.wire in
                    check label (carried got.wire scheme = Some "CALLER01");
                    List.iter (fun other -> check label (carries_one got.wire other)) rest;
                    check_str label got.said "request: 401: Unauthorized";
                    incr beside) (ways scheme "CALLER01")) (unshared held)) several;
        List.iter (fun set ->
            List.iter (fun scheme ->
                List.iter (fun way ->
                    let label = "sets: " ^ shown_way way ^ " beside " ^ set_name set ^ ": " in
                    let wire = (send set scheme way (keys_of set)).wire in
                    check (label ^ shown wire) (carried wire scheme = None);
                    incr dropped;
                    let wire = (send set scheme way (empty_map ())).wire in
                    check (label ^ "no key: " ^ shown wire) (carried wire scheme = Some "CALLER01");
                    incr kept) (ways scheme "CALLER01")) first) others;
        Printf.printf "sets: the caller's credential went out beside %d credential(s), gave way to %d \
                       other set(s), and went out for %d that sent none\n" !beside !dropped !kept
      end)

(* A set whose scheme needs a feature that is off, the signer or the secrets
 * feature that refreshes a token the caller does not hold, constructs where the
 * project does not require its credential, and an unauthorized answer names it.
 * What the caller sets under the scheme's name goes out in its place. *)
let () =
  test "construction.sets: a 401 names the feature a set needs that is off" (fun () ->
      let feature_of s = match getp s "feature" with Str f -> Some f | _ -> None in
      let needing = List.filter (fun set ->
          set_name set <> "" && List.exists (fun s -> Option.is_some (feature_of s)) (schemes_of set)) (sets ()) in
      match needing with
      | [] -> set_skip "no set of this SDK needs a feature"
      | _ ->
        let answered = ref 0 and refused = ref 0 and stood = ref 0 in
        List.iter (fun set ->
            let signs = set_signs set in
            let options = empty_map () in
            if signs then List.iter (fun id -> place options (id_home id) (Str "v1")) (set_ids set);
            List.iter (fun s -> match feature_of s with
                | Some feature when has_feature feature ->
                  place options (home_of (path_of ("feature." ^ feature ^ ".active"))) (Bool false)
                | _ -> ()) (schemes_of set);
            let given = with_scheme options (set_name set) in
            if set_credential set <> [] then begin
              refused_by given (if signs then "hmac_inactive" else "auth_required");
              incr refused
            end
            else begin
              let said = (answer401 given).said in
              List.iter (fun s -> match feature_of s with
                  | Some feature -> check said (substr_contains said ("the " ^ feature ^ " feature is not active"))
                  | None -> ()) (schemes_of set);
              incr answered;
              let lone = match schemes_of set with
                | [one] when signs -> [scheme_at "header" (text (getpath_s one "hmac.header"))]
                | [one] -> [one]
                | _ -> [] in
              List.iter (fun scheme ->
                  List.iter (fun (at, v) ->
                      let opts = clone given in
                      place opts at v;
                      let got = answer401 ~scheme opts in
                      let label = "features: " ^ set_name set ^ ": " ^ shown got.wire in
                      check_str label got.said "request: 401: Unauthorized";
                      check label (carried got.wire scheme = Some "CALLER01");
                      incr stood) (ways scheme "CALLER01")) lone
            end) needing;
        Printf.printf "features: %d set(s) constructed with a feature off and a 401 named it, %d refused, \
                       the caller's credential sent for one on %d request(s)\n" !answered !refused !stood)

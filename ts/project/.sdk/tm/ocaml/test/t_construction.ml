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

let () =
  test "construction.keyless" (fun () ->
      let config = Sdk_config.make_config () in
      let options = at_home (getp config "options") in
      let scheme = match getp config "schemes" with
        | List r when !r <> [] -> List.hd !r | _ -> Noval in
      let credential = match getp scheme "credential" with
        | List _ as l -> l | _ -> getp config "credential" in
      let auth = match getp scheme "auth" with Map _ as m -> m | _ -> getp options "auth" in
      if text (getp scheme "kind") = "hmac" then
        print_endline "keyless: skipped, the first scheme signs, which the hmac feature does"
      else if credentialed options then
        print_endline "keyless: skipped, this SDK's config sets a credential"
      else begin
        let sent = ref [] in
        let fetch = Func (fun _ args _ _ ->
            let headers = getp (getelem args (Num 1.)) "headers" in
            sent := !sent @ [(text (getelem args (Num 0.)),
                              List.map (fun k -> (String.lowercase_ascii k, text (getp headers k))) (keysof headers))];
            jo [("status", Num 200.); ("statusText", Str "OK");
                ("headers", jo [("content-type", Str "application/json")]);
                ("json", json_thunk (empty_map ()))]) in
        let opts () = jo [("base", Str keyless_base); ("system", jo [("fetch", fetch)])] in
        let names = match credential with List r -> List.map text !r | _ -> [] in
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
          let name = text (getp auth "name") in
          let where = match text (getp auth "in") with "" -> "header" | w -> w in
          List.iter (fun (header, value) ->
              check ("keyless: the header " ^ header ^ " was sent")
                (not (header = "authorization" || header = "cookie"
                      || (where = "header" && name <> "" && header = String.lowercase_ascii name)));
              check ("keyless: the header " ^ header ^ " carries a credential") (not (prefixed value)))
            headers;
          if where = "query" && name <> "" then
            check ("keyless: the credential parameter was sent: " ^ url) (not (query_has url name));
          print_endline "keyless: sent 1 request, no credential"
        end
      end)

(* The keyless client's request answered 401, through the steps an operation
 * takes from its point to its response: the error names the options the
 * scheme takes that the client has not set, and only those. With auth
 * switched off it says that, and with a credential it reads as it always has. *)
let () =
  test "construction.keyless 401" (fun () ->
      let config = Sdk_config.make_config () in
      let options = at_home (getp config "options") in
      let scheme = match getp config "schemes" with
        | List r when !r <> [] -> List.hd !r | _ -> Noval in
      let listed key = match getp scheme key with
        | List r -> List.map text !r
        | _ -> (match getp config key with List r -> List.map text !r | _ -> []) in
      let credential = listed "credential" in
      let needs = listed "needs" in
      if text (getp scheme "kind") = "hmac" then
        print_endline "keyless: skipped, the first scheme signs, which the hmac feature does"
      else if credentialed options then
        print_endline "keyless: skipped, this SDK's config sets a credential"
      else begin
        (* What the transport was given last, by lower-cased name. *)
        let given = ref [] in
        let fetch = Func (fun _ args _ _ ->
            let headers = getp (getelem args (Num 1.)) "headers" in
            given := List.map (fun k -> (String.lowercase_ascii k, text (getp headers k))) (keysof headers);
            jo [("status", Num 401.); ("statusText", Str "Unauthorized");
                ("headers", jo [("content-type", Str "application/json")]);
                ("json", json_thunk (empty_map ()))]) in
        let point = jo [("parts", ja []); ("args", jo [("params", ja [])]); ("params", ja []);
                        ("alias", jo []); ("transform", jo [])] in
        let step (_, err) = match err with Some e -> failwith e.err_msg | None -> () in
        let answer extra =
          let given = jo [("base", Str keyless_base); ("system", jo [("fetch", fetch)])] in
          List.iter (fun (at, v) -> Sdk_option.place given (String.split_on_char '.' at) v) extra;
          let client = Sdk_client.make (at_path given) in
          let u = client.cl_utility in
          let cs = { (Sdk_make_context.default_ctxspec ()) with
                     cs_opname = Some "list"; cs_point = Some point } in
          let ctx = u.u_make_context cs client.cl_rootctx in
          step (u.u_make_spec ctx);
          step (u.u_make_request ctx);
          step (u.u_make_response ctx);
          match ctx.c_result with
          | Some { rt_err = Some e; rt_status; _ } ->
            check_str "keyless: the error's code" e.err_code "request_status";
            check_int "keyless: the status" rt_status 401;
            e.err_msg
          | _ -> failwith "keyless: a 401 gave no error" in
        let bare = "request: 401: Unauthorized" in
        let named = String.concat " and " needs in
        let unset names = ": the " ^ String.concat " and " names
                          ^ (if 1 < List.length names then " options are" else " option is") ^ " not set" in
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
        let keyed = answer (if needs <> [] then List.map (fun name -> (home_of name, Str "k1")) needs
                            else match Sdk_option.slot_id scheme with
                              | Some id -> [(id_home id, Str "k1")]
                              | None -> []) in
        check_str "keyless: the error with a credential" keyed bare;
        print_endline ("keyless: 401 with a credential reads " ^ keyed);
        (* The caller's own header under the scheme's name, its first letter
         * upper case: where it went out, the refusal names no option. *)
        let auth = match getp scheme "auth" with Map _ as m -> m | _ -> getp options "auth" in
        (* The config omits the name where it is the default. *)
        let lower = match String.lowercase_ascii (text (getp auth "name")) with
          | "" when needs <> [] -> "authorization" | n -> n in
        let where = match text (getp auth "in") with "" -> "header" | w -> w in
        if credential <> [] then ()
        else if where <> "header" || lower = "" then
          print_endline "keyless: 401 with the caller's own header: none, the scheme places no header"
        else begin
          let own = String.capitalize_ascii lower in
          let prefix = bare ^ ": " in
          let sent = ref 0 and read = ref 0 and removed = ref 0 in
          List.iter (fun off ->
              let said = answer ([("headers", jo [(own, Str "OWN01")])] @ off) in
              if List.assoc_opt lower !given = Some "OWN01" then begin
                incr sent;
                check_str (own ^ " went out, yet the refusal reads: " ^ said) said bare;
                if said = bare then incr read
              end else begin
                incr removed;
                check said (needs = [] || (String.length said >= String.length prefix
                                           && String.sub said 0 (String.length prefix) = prefix))
              end)
            [[]; [("auth", auth_off ())]];
          print_endline (Printf.sprintf "keyless: 401 with the caller's own header: sent %d, bare %d%s"
                           !sent !read (if !removed > 0 then Printf.sprintf ", removed %d" !removed else ""))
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

(* Each option the model moved, retired, finds unused or requires: set where it
 * was, set at all, or left unset, construction is refused, naming where it is
 * set now or why it is not used. *)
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
      let required = List.filter (fun (e : option_entry) -> e.oe_required) entries in
      (match required with
       | first :: _ -> refused (off ()) "option_required" ["the " ^ first.oe_path ^ " option is required"]
       | [] -> ());
      Printf.printf "options: refused %d moved, %d retired, %d unused, %d required\n"
        !moved !retired (List.length unused) (List.length required))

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
          match Sdk_client.make given with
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

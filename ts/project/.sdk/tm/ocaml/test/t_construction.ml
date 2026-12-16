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

let query_has (url : string) (name : string) : bool =
  match String.index_opt url '?' with
  | None -> false
  | Some q ->
    String.split_on_char '&' (String.sub url (q + 1) (String.length url - q - 1))
    |> List.exists (fun pair -> List.hd (String.split_on_char '=' pair) = name)

let () =
  test "construction.keyless" (fun () ->
      let config = Sdk_config.make_config () in
      let options = getp config "options" in
      let scheme = match getp config "schemes" with
        | List r when !r <> [] -> List.hd !r | _ -> Noval in
      let credential = match getp scheme "credential" with
        | List _ as l -> l | _ -> getp config "credential" in
      let auth = match getp scheme "auth" with Map _ as m -> m | _ -> getp options "auth" in
      if text (getp scheme "kind") = "hmac" then
        print_endline "keyless: skipped, the first scheme signs, which the hmac feature does"
      else if text (getp options "apikey") <> "" || text (getp options "secret") <> "" then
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
          (match Sdk_client.make (opts ()) with
           | _ -> failwith "keyless: a client built without its credential was created"
           | exception Sdk_error_exc e ->
             check_str "keyless: the refusal" e.err_code "auth_required";
             List.iter (fun name ->
                 check ("keyless: the refusal names " ^ name) (substr_contains e.err_msg name))
               (names @ ["(\"auth\", Null)"]));
          check_int "keyless: a refused client sends nothing" (List.length !sent) 0;
          print_endline ("keyless: refused without " ^ String.concat ", " names)
        end
        else begin
          let client = Sdk_client.make (opts ()) in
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
      let options = getp config "options" in
      let scheme = match getp config "schemes" with
        | List r when !r <> [] -> List.hd !r | _ -> Noval in
      let listed key = match getp scheme key with
        | List r -> List.map text !r
        | _ -> (match getp config key with List r -> List.map text !r | _ -> []) in
      let credential = listed "credential" in
      let needs = listed "needs" in
      if text (getp scheme "kind") = "hmac" then
        print_endline "keyless: skipped, the first scheme signs, which the hmac feature does"
      else if text (getp options "apikey") <> "" || text (getp options "secret") <> "" then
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
          let client = Sdk_client.make
              (jo ([("base", Str keyless_base); ("system", jo [("fetch", fetch)])] @ extra)) in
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
               (answer (List.map (fun name -> (name, Str "k1")) others)) (bare ^ unset [ first ]);
             print_endline ("keyless: 401 with " ^ String.concat " and " others ^ " set names " ^ first)
           | _ -> ())
        end;
        if needs <> [] then begin
          check_str "keyless: the error with auth off" (answer [("auth", Null)])
            (bare ^ ": auth is switched off for this client");
          print_endline "keyless: 401 with auth off says so"
        end;
        let keyed = answer (List.map (fun name -> (name, Str "k1"))
                              (if needs = [] then ["apikey"] else needs)) in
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
            [[]; [("auth", Null)]];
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
        Sdk_client.make (jo [("base", Str base); ("feature", jo [("test", jo [("active", Bool true)])])]) in
      let one = made "https://one.example.test" in
      let two = made "https://two.example.test" in
      check "shared config: clients of other options hold it too"
        (config_of one == shared && config_of two == shared);
      check_vstr "shared config: the first client's base" (getp one.cl_options "base") "https://one.example.test";
      check_vstr "shared config: the second client's base" (getp two.cl_options "base") "https://two.example.test";
      check "shared config: making clients changes nothing in it" (veq shared (Sdk_config.make_config ())))

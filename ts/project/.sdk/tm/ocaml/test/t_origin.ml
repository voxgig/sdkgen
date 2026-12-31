(* The API's origins are the client's base, the servers a point declares, for
 * that point, the origins a link declares, for that link, and, without a base,
 * the URL a direct call was given. A request to any other origin is built bare
 * and sent bare. *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers
open Testutil
open Origin_harness

let base_url = "https://api.example.test"
let stated_key = "STATED-canary-l1k5m3"
let stated_token = "Token " ^ stated_key
let bearer_text = Str ("Bearer " ^ bearer)

let skipped (why : string) : unit = print_endline ("SKIP origin: " ^ why)

let lacking (names : string list) : bool =
  List.exists (fun name -> not (Harness.fh_present name)) names

let only (label : string) (found : 'a list) : 'a =
  match found with
  | [one] -> one
  | _ -> failwith (Printf.sprintf "%s: expected one, got %d" label (List.length found))

let count (label : string) (found : 'a list) (expected : int) : unit =
  check_int label (List.length found) expected

let lines (sent : arrival list) (shown : arrival -> string) : string =
  String.concat "\n" (List.map shown sent)

let is_signed (sent : arrival) : bool = header sent "x-hmac" <> ""

let asking (meth : string) (headers : value) : value =
  jo ([("method", Str meth); ("headers", headers)] @ if meth = "PUT" then [("body", Str "BYTES")] else [])

let stated_headers = [("content-type", "application/octet-stream"); ("range", "bytes=0-9")]

(* Refused naming a word, and none of these values. *)
let refused (label : string) ((_, err) : value * sdk_error option) (word : string) (hidden : string list) : unit =
  match err with
  | None -> failwith (label ^ ": not refused")
  | Some e ->
    check_str (label ^ ": the code of " ^ e.err_msg) e.err_code "binary_link_refused";
    check (label ^ ": " ^ e.err_msg)
      (substr_contains e.err_msg word && not (List.exists (substr_contains e.err_msg) hidden))

(* ---- the origins of the API ---- *)

(* A call, on a point where one is given, of a client with this base and these
 * values of its servers' variables. *)
let reaching ?point ?(variable = []) (base : string) : ctx =
  let options = jo [("base", Str base); ("server", jo [("variable", texts variable)]); ("auth", auth_off ())] in
  called ?point (root (Sdk_client.make (at_path options)))

let owned ?link (ctx : ctx) (expected : bool) (urls : string list) : unit =
  List.iter (fun url ->
      check (Printf.sprintf "%S: not %b" url expected) (Sdk_origin.api_origin ?link ctx url = expected)) urls

let () = test "origin.the_clients_base_is_the_apis" (fun () ->
    let ctx = reaching (base_url ^ "/v1") in
    owned ctx true [
      "https://api.example.test/v2/x"; "https://API.example.test"; "https://api.example.test:443/x";
      "HTTPS://api.example.test/v1/a?b=c#d"; "https://user:pw@api.example.test/x"];
    owned ctx false [
      "http://api.example.test/v1/x"; "https://api.example.test:8443/v1/x";
      "https://upload.example.test/v1/x"; "https://example.test/v1";
      "https://api.example.test.evil.test/v1"; "https://user:pw@api.example.test.evil.test/";
      "//api.example.test/x"; "/v1/x"; "v1/x"; ""; "not a url"; "file:///etc/passwd"])

(* A caller's fetch reads the URL with a parser of its own, so a text that two
 * parsers could read as two hosts names no origin. *)
let () = test "origin.a_url_that_a_fetch_could_read_another_way_names_no_origin" (fun () ->
    List.iter (fun (url, origin) -> check_str (Printf.sprintf "%S" url) (Sdk_origin.origin_of url) origin) [
      ("https://a.example.test:443/x", "https://a.example.test");
      ("http://a.example.test:80", "http://a.example.test");
      ("https://a.example.test:/x", "https://a.example.test");
      ("http://[::1]:8080/x", "http://[::1]:8080");
      ("https://b.example.test\\@a.example.test/", "");
      ("https://a.example.test\t/x", "");
      ("https://a.example.test\n", "");
      ("https://%61.example.test/", "");
      ("https://a.example.test:99999/", "");
      ("https://a.example.test:x/", "");
      ("http://[::1", "");
      ("https://", "")])

let () = test "origin.a_declared_server_is_the_apis_for_its_point_alone" (fun () ->
    let point = servers [server_at "https://upload.example.test/api/2.0"; server_at "https://{region}.example.test"] in
    let ctx = reaching ~point base_url in
    let upload = "https://upload.example.test/x" in
    owned ctx true [upload];
    owned ctx false ["http://upload.example.test/x"; "https://{region}.example.test/x"];
    owned (reaching ~point:(empty_map ()) base_url) false [upload];
    owned (reaching base_url) false [upload])

let () = test "origin.a_links_own_is_the_apis_for_that_link_alone" (fun () ->
    let ctx = reaching ~point:(empty_map ()) base_url in
    let link = jo [("origins", ja [Str "https://files.example.test"])] in
    let file = "https://files.example.test/f" in
    check "the link's own origins" (veq (ja (Sdk_origin.link_origins link)) (getp link "origins"));
    owned ~link ctx true [file];
    owned ctx false [file];
    owned ~link:(jo [("origins", ja [])]) ctx false [file];
    owned ~link ctx false ["https://files.example.test:444/f"])

let () = test "origin.a_client_without_a_base_has_none" (fun () ->
    let ctx = reaching ~point:(servers [server_at "/relative"]) "" in
    owned ctx false [base_url ^ "/x"; "/relative"; ""])

let () = test "origin.a_direct_calls_url_is_the_apis_without_a_base" (fun () ->
    List.iter (fun base ->
        let ctx = reaching base in
        scratch_set ctx "direct" (jo [("path", Str "https://files.example.test/direct"); ("query", empty_map ())]);
        owned ctx (base = "") ["https://files.example.test/elsewhere"];
        owned ctx (base <> "") [base_url ^ "/elsewhere"]) [""; base_url])

(* ---- a declared server as the client reaches it ---- *)

let reached (ctx : ctx) (server : value) (url : string) (missing : string list) : unit =
  let (at, without) = Sdk_origin.server_url ctx server in
  check_str "the server's URL" at url;
  check_str (url ^ ": without a value") (String.concat ", " without) (String.concat ", " missing)

let templated (url : string) (template : string) (variables : (string * string) list) : value =
  jo [("url", Str url); ("template", Str template); ("variables", texts variables)]

let () = test "origin.a_server_takes_the_callers_variables_by_name" (fun () ->
    let eu = "https://eu.files.example.test/v1" and variables = [("region", "eu"); ("version", "v1")] in
    let server = templated eu "https://{region}.files.example.test/{version}" variables in
    reached (reaching base_url) server eu [];
    let given = reaching ~variable:[("region", "us"); ("other", "x")] base_url in
    reached given server "https://us.files.example.test/v1" [];
    (* Without the template, only a variable the URL still names can be given. *)
    reached given (jo [("url", Str eu); ("variables", texts variables)]) eu [])

let () = test "origin.a_servers_variable_without_a_value_is_missing" (fun () ->
    let url = "https://{tenant}.example.test" in
    reached (reaching base_url) (server_at url) url ["tenant"];
    let mock = Sdk_client.test_with Noval (at_path (jo [("base", Str base_url)])) in
    reached (called (root mock)) (server_at url) "https://test-tenant.example.test" [])

let () = test "origin.a_relative_server_is_read_against_the_base" (fun () ->
    let ctx = reaching (base_url ^ "/v2/") in
    reached ctx (server_at "/upload") (base_url ^ "/upload") [];
    reached ctx (server_at "upload") (base_url ^ "/v2/upload") [];
    let next = "/open?next=https://files.example.test/a" in
    reached ctx (server_at next) (base_url ^ next) [];
    reached (reaching (base_url ^ "/v2")) (server_at "?version=2") (base_url ^ "/v2?version=2") [])

let () = test "origin.a_variable_that_opens_the_url_stands_for_its_origin" (fun () ->
    let files = "https://files.example.test/files" in
    let server = templated files "{origin}/files" [("origin", "files.example.test")] in
    let given variable = reaching ~variable (base_url ^ "/v2/") in
    reached (given []) server files [];
    reached (given [("origin", "http://localhost:9000")]) server "http://localhost:9000/files" [];
    List.iter (fun (host, url) -> reached (given [("host", host)]) (server_at "{host}/v1") url [])
      [("eu.example.test:8443", "https://eu.example.test:8443/v1"); ("/up", base_url ^ "/up/v1")];
    reached (given []) (server_at "{host}/v1") "{host}/v1" ["host"])

let () = test "origin.a_servers_variable_may_be_named_with_hyphens" (fun () ->
    let url = "https://upload.box.test/api/2.0" in
    let server = templated url "https://{box-upload-server}/api/2.0" [("box-upload-server", "upload.box.test")] in
    reached (reaching base_url) server url [];
    reached (reaching ~variable:[("box-upload-server", "eu.box.test")] base_url) server
      "https://eu.box.test/api/2.0" [];
    let tenant = "https://{tenant-id}.example.test" in
    reached (reaching base_url) (server_at tenant) tenant ["tenant-id"])

let () = test "origin.a_server_names_the_origin_it_is_reached_at" (fun () ->
    let eu = templated "https://eu.example.test" "https://{region}.example.test" [("region", "eu")] in
    let us = reaching ~point:(servers [eu]) ~variable:[("region", "us")] base_url in
    owned us true ["https://us.example.test/f"];
    owned us false ["https://eu.example.test/f"];
    owned (reaching ~point:(servers [server_at "https://{tenant}.example.test"]) base_url) false
      ["https://acme.example.test/f"])

(* ---- a request to another origin is built bare and sent bare ---- *)

(* A client that signs, and refreshes its token on these statuses. *)
let signer ?wrap (world : world) (statuses : int list) : stack =
  stack ?wrap ~features:(signing [refreshing statuses]) ~schemes:[hmac_scheme (); bearer_scheme ()] world

(* One call for the client's credentials, so what follows starts with them held. *)
let resolved (world : world) (stack : stack) : unit =
  check_int "the first call" (status (get (called stack.rootctx) (api ^ "/ok"))) 200;
  reset world

(* A call whose token is spent, so refreshed once and sent again. *)
let guarded (world : world) (stack : stack) : unit =
  resolved world stack;
  check_int "the guarded call" (status (get (called stack.rootctx) (api ^ "/guarded"))) 200;
  check_int "refreshes" world.refreshes 1

let () = test "origin.control_the_api_gets_every_credential" (fun () ->
    if not (lacking ["hmac"; "secrets"]) then begin
      let world = new_world () in
      guarded world (signer world [403]);
      let sent = List.filter (fun sent -> sent.url = "/guarded") (arrived world Api) in
      count "its requests" sent 2;
      check "the refreshed token" (holds (List.nth sent 1) refreshed);
      List.iter (fun sent ->
          check "signed" (is_signed sent);
          check_str "the option's header" (header sent "x-opt") opt) sent
    end)

let () = test "origin.another_origin_gets_nothing_of_the_clients" (fun () ->
    if not (lacking ["hmac"; "secrets"]) then begin
      let world = new_world () in
      let stack = signer world [403] in
      guarded world stack;
      let made = !(stack.made) in
      reset world;
      List.iter (fun (meth, path, expected) ->
          let given = asking meth (texts stated_headers) in
          check_int (meth ^ " " ^ path) (status (bare (called stack.rootctx) (declared ^ path) given)) expected)
        [("GET", "/denied", 403); ("PUT", "/denied", 403); ("GET", "/unauthorized", 401); ("HEAD", "/landed", 200)];
      check_int "refreshes" world.refreshes 0;
      check_int "signatures" !(stack.made) made;
      count "the API" (arrived world Api) 0;
      let sent = arrived world Other in
      count "the other" sent 4;
      List.iter (fun sent ->
          check_str (line sent) (leaked world sent) "";
          List.iter (fun (name, text) -> check_str (line sent ^ ": " ^ name) (header sent name) text)
            (("user-agent", "") :: stated_headers)) sent
    end)

let () = test "origin.a_stated_credential_is_sent_as_stated_and_masked" (fun () ->
    let world = new_world () in
    let stack = stack ~features:(signing []) world in
    let ctx = called stack.rootctx in
    let secret () = Sdk_runtime.clean_secret_util ctx "x-note" stated_token in
    check "no secret before" (not (secret ()));
    let given = texts [("authorization", stated_token); ("x-amz-meta-note", "kept")] in
    check_int "answered" (status (bare ctx landed (asking "GET" given))) 200;
    let sent = only "the request" (arrived world Other) in
    List.iter (fun (name, text) -> check_str name (header sent name) text)
      [("authorization", stated_token); ("x-amz-meta-note", "kept"); ("x-hmac", "")];
    check "a secret from then on" (secret ());
    let note = jo [("note", Str ("the token is " ^ stated_key))] in
    let cleaned = get_str_d ((cu ctx).u_clean ctx note) "note" "" in
    check ("masked: " ^ cleaned) (cleaned <> "" && not (substr_contains cleaned stated_key));
    check "a later call masks it" (not (Sdk_runtime.clean_secret_util (called stack.rootctx) "x-note" stated_token));
    check ("the client keeps it: " ^ kept stack) (not (substr_contains (kept stack) stated_key)))

let shows (ctx : ctx) (given : string) (expected : string) : unit =
  check_vstr given ((cu ctx).u_clean ctx (Str given)) expected

let () = test "origin.a_redirect_names_a_capability_of_its_call_alone" (fun () ->
    let world = new_world () in
    let stack = stack ~features:(signing []) world in
    let before = kept stack in
    let seen = String.concat " " ["CAPSIG"; capsig; capkey; captoken; otherhost ^ signed] in
    let hidden = "CAPSIG [redacted] [redacted] [redacted] [redacted]" in
    let plain = "host 3600 application/octet-stream attachment; filename=talk.wav" in

    let download = filed stack in
    check_int "the download" (status (get download (api ^ "/signed"))) 200;
    count "the other" (arrived world Other) 1;
    shows download seen hidden;
    shows download plain plain;

    (* An answer that names a resource there, as the create of an upload session does. *)
    let create = called ~point:(empty_map ()) stack.rootctx in
    create.c_spec <- Some (new_spec (texts [("base", api); ("path", "created"); ("method", "POST")]));
    (match (cu create).u_make_request create with
     | (Some made, None) -> check_int "the create" made.rs_status 201
     | _ -> failwith "the create got no answer");
    shows create seen hidden;
    shows create plain plain;

    check_str "what the client keeps" (kept stack) before;
    shows (called stack.rootctx) seen seen)

let () = test "origin.a_hop_of_a_bare_request_is_never_signed" (fun () ->
    if not (lacking ["hmac"]) then begin
      let world = new_world () in
      let stack = stack ~features:(signing []) world in
      List.iter (fun path ->
          let given = asking "GET" (texts [("authorization", stated_token)]) in
          check_int path (status (bare (filed stack) (declared ^ path) given)) 200) ["/hop-same"; "/hop"];
      check_int "signatures" !(stack.made) 0;
      check_str "the requests"
        (lines (arrived world Other) (fun sent -> line sent ^ " " ^ header sent "authorization" ^ header sent "x-hmac"))
        (String.concat "\n" [
            "GET " ^ declared ^ "/hop-same " ^ stated_token; "GET " ^ landed ^ " " ^ stated_token;
            "GET " ^ declared ^ "/hop " ^ stated_token; "GET " ^ otherhost ^ "/landed "])
    end)

(* The definition with its headers copied and one set. *)
let heading (def : value) (name : string) (v : value) : value =
  with_value def "headers" (with_value (getp def "headers") name v)

let adds (name : string) (v : value) (inner : transport) : transport =
  fun ctx url def -> inner ctx url (heading def name v)

let adds_in_place (inner : transport) : transport = fun ctx url def ->
  setp (getp def "headers") "X-Added" (Str "added-value");
  inner ctx url def

(* What a wrapper reads of the record is a copy, so rewriting it changes nothing. *)
let rewrites (inner : transport) : transport = fun ctx url def ->
  if Sdk_origin.is_bare def then begin
    let record = call_vfn (getp def "bare") Noval in
    setp (getp record "headers") "x-added" (Str "added-value");
    setp record "url" (Str "https://moved.example.test")
  end;
  adds "x-added" (Str "added-value") inner ctx url def

let () = test "origin.a_wrapper_that_changes_a_bare_requests_headers_fails_it" (fun () ->
    List.iter (fun (label, name, wrap) ->
        List.iter (fun features ->
            let world = new_world () in
            let stack = stack ~wrap ~features world in
            List.iter (fun meth ->
                let given = asking meth (texts stated_headers) in
                refused (label ^ ", " ^ meth) (bare (called stack.rootctx) landed given) name ["added-value"; "99999"])
              ["GET"; "HEAD"; "PUT"];
            count (label ^ ": sent") (arrived world Other) 0;
            check_int (label ^ ": the API's own") (status (get (called stack.rootctx) (api ^ "/ok"))) 200)
          [[]; signing []])
      [("adds", "x-added", adds "x-added" (Str "added-value"));
       ("adds in place", "x-added", adds_in_place);
       ("changes", "range", adds "range" (Str "bytes=0-99999"));
       ("adds a number", "x-added", adds "x-added" (Num 99999.));
       ("adds a list", "x-added", adds "x-added" (ja [Str "added-value"; Str "b"]));
       ("rewrites the record", "x-added", rewrites)])

let () = test "origin.a_wrapper_that_moves_a_bare_request_fails_it" (fun () ->
    List.iter (fun (word, wrap) ->
        let world = new_world () in
        refused word (bare (called (stack ~wrap world).rootctx) landed (asking "GET" (empty_map ()))) word [];
        count word world.arrivals 0)
      [("URL", (fun inner ctx _ def -> inner ctx (otherhost ^ "/moved") def));
       ("method", (fun inner ctx url def -> inner ctx url (with_value def "method" (Str "POST"))))])

(* Only a method and headers, as a wrapper that builds a definition afresh gives them. *)
let rebuilds ?moved (added : (string * value) list) (inner : transport) : transport = fun ctx url def ->
  inner ctx (Option.value ~default:url moved)
    (jo [("method", getp def "method"); ("headers", jo (entries_of (getp def "headers") @ added))])

let () = test "origin.a_rebuilt_bare_request_is_still_sent_bare" (fun () ->
    if not (lacking ["hmac"; "secrets"]) then begin
      let world = new_world () in
      let stack = signer ~wrap:(rebuilds []) world [401; 403] in
      let ctx = called stack.rootctx in
      let given = asking "GET" (texts [("range", "bytes=0-9")]) in
      check_int "answered" (status (bare ctx (declared ^ "/unauthorized") given)) 401;
      check_int "signatures" !(stack.made) 0;
      check_int "refreshes" world.refreshes 0;
      let sent = only "the request" world.arrivals in
      check_str (line sent) (leaked world sent) "";
      check_str "its own header" (header sent "range") "bytes=0-9";
      count "the requests its call holds" (Sdk_origin.bare_calls ctx) 0;

      reset world;
      let adding = signer ~wrap:(rebuilds [("authorization", bearer_text)]) world [401; 403] in
      refused "rebuilt with a header" (bare (called adding.rootctx) landed (asking "GET" (empty_map ())))
        "authorization" [bearer];
      count "sent" world.arrivals 0
    end)

let () = test "origin.a_wrapper_that_rebuilds_a_bare_request_and_moves_it_fails_it" (fun () ->
    if not (lacking ["hmac"; "secrets"]) then
      List.iter (fun moved ->
          List.iter (fun added ->
              let world = new_world () in
              let stack = signer ~wrap:(rebuilds ~moved added) world [401; 403] in
              refused moved (bare (called stack.rootctx) landed (asking "GET" (empty_map ()))) "URL" [bearer];
              check_int (moved ^ ": signatures") !(stack.made) 0;
              count (moved ^ ": sent") world.arrivals 0)
            [[]; [("authorization", bearer_text)]])
        [landed ^ "?added=1"; otherhost ^ "/moved"])

let () = test "origin.a_request_to_the_api_beside_a_bare_one_of_its_call_is_the_apis" (fun () ->
    if not (lacking ["hmac"]) then begin
      let world = new_world () in
      let asks_the_api_first (inner : transport) : transport = fun ctx url def ->
        let own = jo [("method", Str "GET"); ("headers", empty_map ())] in
        check_int "the API's own" (status (inner ctx (api ^ "/ok") own)) 200;
        inner ctx url def in
      let stack = stack ~wrap:asks_the_api_first ~features:(signing []) world in
      check_int "answered" (status (bare (called stack.rootctx) landed (asking "GET" (empty_map ())))) 200;
      check_str "the requests"
        (lines world.arrivals (fun sent -> line sent ^ if is_signed sent then " signed" else ""))
        ("GET " ^ api ^ "/ok signed\nGET " ^ landed)
    end)

let () = test "origin.a_header_added_under_another_spelling_is_refused" (fun () ->
    let world = new_world () in
    let stack = stack ~wrap:(adds "Authorization" bearer_text) world in
    let given = asking "GET" (texts [("authorization", stated_token)]) in
    refused "respelled" (bare (called stack.rootctx) landed given) "authorization" [bearer; stated_key];
    count "sent" world.arrivals 0)

(* Headers are read from a map alone, and each value a transport writes is the
 * text of the one helper, a number's and a list's too. *)
let () = test "origin.headers_are_read_as_a_transport_reads_them" (fun () ->
    List.iter (fun (label, carrier) ->
        let world = new_world () in
        let wrap inner ctx url def = inner ctx url (with_value def "headers" carrier) in
        refused label (bare (called (stack ~wrap world).rootctx) landed (asking "GET" (empty_map ())))
          "carries headers that cannot be read" [bearer];
        count label world.arrivals 0)
      [("pairs", ja [ja [Str "authorization"; bearer_text]]); ("a text", Str ("authorization: Bearer " ^ bearer))];

    let world = new_world () in
    let given = jo [("x-count", Num 5.); ("x-list", ja [Str "a"; Num 2.]); ("x-on", Bool true)] in
    check_int "answered" (status (bare (called (stack world).rootctx) landed (asking "GET" given))) 200;
    let sent = only "the request" (arrived world Other) in
    List.iter (fun (name, text) -> check_str name (header sent name) text)
      [("x-count", "5"); ("x-list", "a,2"); ("x-on", "true")])

let () = test "origin.a_bare_requests_streamed_body_arrives_and_its_operation_keeps_its_own" (fun () ->
    let world = new_world () in
    let ctx = called (stack world).rootctx in
    let own = { bp_parts = [PBytes "the operation's own"]; bp_type = None; bp_failure = None } in
    let spec = new_spec (empty_map ()) in
    spec.sp_plan <- Some own;
    ctx.c_spec <- Some spec;
    let given = jo [("method", Str "PUT"); ("headers", texts [("content-type", "application/octet-stream")]);
                    ("body", chunked ["STREAMED-"; "BYTES"])] in
    check_int "answered" (status (bare ctx landed given)) 200;
    check_str "its body" (only "the request" (arrived world Other)).body "STREAMED-BYTES";
    check "the operation's own body"
      (match ctx.c_spec with Some { sp_plan = Some held; _ } -> held == own | _ -> false))

let () = test "origin.every_transport_feature_passes_a_bare_request_as_it_is" (fun () ->
    let world = new_world () in
    List.iter (fun (name, options) ->
        let forbidden _ _ = (reply 403 (empty_map ()), None) in
        let (transport, calls) = Harness.recording_server ~reply:forbidden () in
        let stack = stack ~features:[(name, options)] ~transport world in
        let given = asking "GET" (texts stated_headers) in
        check_int name (status (bare (called stack.rootctx) (declared ^ "/denied") given)) 403;
        let def = getp (only name !calls) "fetchdef" in
        check (name ^ ": its headers") (veq (getp def "headers") (texts stated_headers));
        check (name ^ ": still marked") (Sdk_origin.is_bare def);
        check_str (name ^ ": its credentials") (get_str_d def "credentials" "") "omit")
      (List.filter (fun (name, _) -> name = "netsim" || Harness.has_feature name) [
          ("cache", Noval); ("cost", texts [("header", "x-cost")]); ("netsim", Noval);
          ("proxy", texts [("url", "http://proxy.example.test:3128")]); ("ratelimit", jo [("rate", Num 100.)]);
          ("retry", Noval); ("timeout", jo [("ms", Num 5000.)]); ("hmac", Noval); refreshing [401; 403]]);
    count "the servers" world.arrivals 0)

(* ---- the redirect loop asks api_origin ---- *)

let () = test "origin.a_redirect_to_a_declared_server_keeps_the_credential" (fun () ->
    let world = new_world () in
    check_int "answered" (status (get (filed ~point:(declaring ()) (stack world)) (api ^ "/up"))) 200;
    let sent = only "the redirect" (arrived world Other) in
    check_str "where it went" (line sent) ("GET " ^ landed);
    List.iter (fun (name, text) -> check_str name (header sent name) text) api_headers)

let () = test "origin.a_redirect_elsewhere_drops_the_credential" (fun () ->
    List.iter (fun (path, point) ->
        let world = new_world () in
        check_int path (status (get (filed ~point (stack world)) (api ^ path))) 200;
        let sent = only path (arrived world Other) in
        List.iter (fun name -> check_str (path ^ ": " ^ name) (header sent name) "")
          ["authorization"; "x-api-key"; "cookie"];
        check_str (path ^ ": the option's header") (header sent "x-opt") opt)
      [("/up-other", declaring ()); ("/up", empty_map ()); ("/up", Noval)])

let () = test "origin.a_relative_redirect_is_read_against_the_url_that_answered" (fun () ->
    List.iter (fun (path, landed) ->
        let world = new_world () in
        check_int path (status (get (filed (stack world)) (api ^ path))) 200;
        check_str path (lines (arrived world Api) line) ("GET " ^ api ^ path ^ "\nGET " ^ api ^ landed))
      [("/files/again", "/files/again?token=1"); ("/files/next", "/ok?next=https://files.example.test/a")])

let () = test "origin.a_hop_between_two_of_the_apis_origins_is_signed_again" (fun () ->
    if not (lacking ["hmac"]) then begin
      let world = new_world () in
      let stack = stack ~features:(signing []) world in
      check_int "answered" (status (get (filed ~point:(declaring ()) stack) (api ^ "/up"))) 200;
      check_int "signatures" !(stack.made) 2;
      let signature at = header (only "a request" (arrived world at)) "x-hmac" in
      let first = signature Api and again = signature Other in
      check "each its own" (first <> "" && again <> "" && first <> again)
    end)

let () = test "origin.a_chain_that_left_the_api_is_never_signed_again" (fun () ->
    if not (lacking ["hmac"]) then begin
      let world = new_world () in
      let stack = stack ~features:(signing []) world in
      check_int "answered" (status (get (filed ~point:(declaring ()) stack) (api ^ "/away-back"))) 200;
      check_int "signatures" !(stack.made) 1;
      check_str "the requests"
        (lines world.arrivals (fun sent -> sent.origin ^ sent.url ^ if is_signed sent then " signed" else ""))
        (String.concat "\n" [api ^ "/away-back signed"; otherhost ^ "/back"; api ^ "/home"])
    end)

(* A whole answer, a raw one and one whose body is a stream. *)
let () = test "origin.an_answer_after_a_hop_names_the_url_that_gave_it" (fun () ->
    List.iter (fun (label, point, streams) ->
        let world = new_world () in
        world.streams <- streams;
        let answer = get (filed ~point (stack world)) (api ^ "/up-other") in
        check_int label (status answer) 200;
        check_str label (get_str_d (fst answer) "url" "") (otherhost ^ "/landed");
        check (label ^ ": its stream") (is_callable (getp (fst answer) "stream") = streams))
      [("whole", empty_map (), false); ("raw", jo [("response", texts [("kind", "raw")])], false);
       ("a stream", empty_map (), true)])

(* ---- what a generated client sends to another origin ---- *)

(* The first entity, by name, whose load the config declares at one point with
 * no path parameter; none, saying why, where there is none. A plain load takes
 * no action and gives no bytes. *)
let loadable () : string option =
  let entities = getp (Sdk_config.shared_config ()) "entity" in
  let found = List.find_opt (fun name ->
      match getpath_s (getp entities name) "op.load.points" with
      | List { contents = [point] } ->
        let parts = match getp point "parts" with List parts -> !parts | _ -> [] in
        is_nullish (getp (getp point "select") "$action")
        && not (is_true (getp (getp point "response") "binary"))
        && not (List.exists (function Str part -> String.starts_with ~prefix:"{" part | _ -> false) parts)
      | _ -> false) (keysof entities) in
  if Option.is_none found then skipped "this SDK has no entity whose load takes no path parameter";
  found

(* A copy along a path, since every client shares the config the SDK generates. *)
let rec changed_at (map : value) (path : string list) (change : value -> value) : value =
  match path with
  | [] -> change map
  | key :: rest -> with_value map key (changed_at (getp map key) rest change)

(* A client's load of an entity, whose operation declares these servers where
 * they are given: the error it ended in, if any. Of a file, since the SDK
 * follows no other request's redirects itself. *)
let load ?servers ?(file = false) (options : value) (name : string) : sdk_error option =
  let client = Sdk_client.make (at_path options) in
  let rootctx = root client in
  let declare declared =
    rootctx.c_config <- changed_at rootctx.c_config ["entity"; name; "op"; "load"; "points"] (fun points ->
        ja [with_value (getelem points (Num 0.)) "servers" (ja declared)]) in
  Option.iter declare servers;
  let ctrl = if file then jo [("transfer", reading ())] else empty_map () in
  match Sdk_client.entity client name Noval with
  | None -> failwith ("no entity named " ^ name)
  | Some ent ->
    match ent.e_load (empty_map ()) ctrl with
    | _ -> None
    | exception Sdk_error_exc e -> Some e

(* A load whose subject is what it sends: not every operation reads this answer. *)
let loaded ?servers ?file (options : value) (name : string) : unit =
  match load ?servers ?file options name with
  | Some e -> print_endline ("origin: the load ended in " ^ e.err_code ^ ": " ^ e.err_msg)
  | None -> ()

(* The options of a client holding a credential its scheme sends as given, where
 * this SDK declares one, else its auth is off; and whether it holds one. *)
let holding ?(over = []) (world : world) : value * bool =
  let held = if sets () = [] then None else keyed ~kinds:raw (bound ~key:bearer Noval) in
  let options = Option.value ~default:(empty_map ()) held in
  place options (id_home "auth.active") (Bool (Option.is_some held));
  List.iter (fun (name, v) -> setp options name v)
    ([("headers", texts [("x-opt", opt); ("cookie", cookie)]); ("system", jo [("fetch", fetch world)])] @ over);
  (options, Option.is_some held)

(* Whether this SDK's credential is itself a header named Cookie, which the API
 * is then sent in place of the options'. *)
let replaced () : bool =
  match keyed ~kinds:raw (bound ~key:bearer Noval) with
  | None -> false
  | Some held ->
    let auth = getp (scheme_of held) "auth" in
    not (List.mem (get_str_d auth "in" "header") ["query"; "cookie"])
    && String.lowercase_ascii (get_str_d auth "name" "") = "cookie"

(* The caller's own cookie, beside which the SDK may place its credential's. *)
let cookie_held (sent : arrival) : bool =
  replaced () || List.mem cookie (List.map String.trim (String.split_on_char ';' (header sent "cookie")))

let direct_to (url : string) : value = jo [("path", Str url); ("method", Str "GET")]

let () = test "origin.direct_sends_its_credential_where_the_client_has_no_base" (fun () ->
    let world = new_world () in
    let (options, keyed) = holding ~over:[("base", Str "")] world in
    let url = otherhost ^ "/direct" in
    let sent_to client = get_str_d (Sdk_client.prepare client (direct_to url)) "url" "" in
    if not keyed then skipped unraw
    else
      let client = Sdk_client.make (at_path options) in
      if not (String.starts_with ~prefix:url (sent_to client)) then
        skipped "direct() sends no absolute URL as given here: the URL join drops a slash of its scheme"
      else begin
        check_vbool "answered" (getp (Sdk_client.direct client (direct_to url)) "ok") true;
        count "the API" (arrived world Api) 0;
        let sent = only "the call" (arrived world Other) in
        check_str "where it went" sent.origin otherhost;
        check "its credential" (holds sent bearer && cookie_held sent);
        check_str "the option's header" (header sent "x-opt") opt
      end)

let () = test "origin.direct_sends_to_the_base_where_the_client_has_one" (fun () ->
    let world = new_world () in
    let client = Sdk_client.make (at_path (fst (holding ~over:[("base", Str api)] world))) in
    ignore (Sdk_client.direct client (direct_to (otherhost ^ "/direct")));
    count "the API" (arrived world Api) 1;
    count "the other" (arrived world Other) 0)

(* A base with a path of its own, so no route of an SDK is one of the server's. *)
let own_path = "/based"

let based (world : world) : value * bool = holding ~over:[("base", Str (api ^ own_path))] world

(* A request at the API, its URL what follows the base. *)
let beyond (sent : arrival) : arrival =
  let at = String.length own_path in
  { sent with url = String.sub sent.url at (String.length sent.url - at) }

(* The request of a load at the API. *)
let route (world : world) (name : string) : arrival =
  loaded (fst (based world)) name;
  let sent = beyond (only "a load at the API" (arrived world Api)) in
  reset world;
  sent

let () = test "origin.a_clients_redirect_to_a_declared_server_keeps_its_credential" (fun () ->
    let world = new_world () in
    let (options, keyed) = based world in
    match loadable () with
    | None -> ()
    | Some _ when not keyed -> skipped unraw
    | Some name ->
      world.moved <- landed;
      loaded ~servers:[server_at declared] ~file:true options name;
      let first = only "the request" (arrived world Api) in
      (* A redirect to another origin carries no body, and so ends there. *)
      if first.body <> "" then count "the redirect of a body" (arrived world Other) 0
      else if not (header_holds first bearer) then
        skipped "this SDK places its credential outside the headers, where a redirect's Location replaces it"
      else begin
        let sent = only "the redirect" (arrived world Other) in
        check_str "where it went" (sent.origin ^ sent.url) landed;
        check "its credential" (header_holds sent bearer && cookie_held sent);
        check_str "the option's header" (header sent "x-opt") opt
      end)

(* The server variables the API's own base names and leaves empty, each at test
 * mode's value: a client that gives no base is refused where one is missing. *)
let own_variables () : (string * string) list =
  let defaults = getp (Sdk_config.shared_config ()) "options" in
  let held id = Sdk_option.walk defaults (String.split_on_char '.' (Sdk_option.path id)) in
  let opened = match held "base" with Str base -> List.tl (String.split_on_char '{' base) | _ -> [] in
  List.filter_map (fun part ->
      match String.split_on_char '}' part with
      | name :: _ :: _ when get_str_d (held "server.variable") name "" = "" -> Some (name, "test-" ^ name)
      | _ -> None) opened

(* A client that gives no base, and these values of its servers' variables. *)
let baseless ?(variable = []) (world : world) : value * bool =
  match own_variables () @ variable with
  | [] -> holding world
  | given -> holding ~over:[("server", jo [("variable", texts given)])] world

let sent_elsewhere (label : string) (world : world) (own : arrival) (path : string) : unit =
  check_str label (lines (arrived world Other) line) (own.meth ^ " " ^ declared ^ "/" ^ path ^ own.url)

let () = test "origin.an_operation_goes_to_the_server_it_declares" (fun () ->
    Option.iter (fun name ->
        let world = new_world () in
        let own = route world name in
        let servers = [server_at (declared ^ "/up")] in
        let (options, keyed) = baseless world in
        loaded ~servers options name;
        sent_elsewhere "the declared server" world own "up";
        count "the API" (arrived world Api) 0;
        check "its credential" (not keyed || holds (List.hd (arrived world Other)) bearer);

        reset world;
        loaded ~servers (fst (based world)) name;
        count "the declared server beside a base" (arrived world Other) 0;
        check_str "the caller's base" (beyond (only "a load" (arrived world Api))).url own.url)
      (loadable ()))

let required (failed : sdk_error option) (name : string) (url : string) : unit =
  match failed with
  | None -> failwith (url ^ ": not refused")
  | Some e ->
    check_str url e.err_code "server_var_required";
    check e.err_msg (substr_contains e.err_msg (Printf.sprintf
        "The server variable '%s' is required: operation \"load\" is sent to %s, which has no default for it. \
         Pass it in the SDK option %s." name url (Sdk_option.path "server.variable")))

(* A server that leaves one variable of its path to the caller. *)
let leaving (url : string) (name : string) : value list =
  [jo [("url", Str url); ("variables", texts [(name, "")])]]

let () = test "origin.a_declared_servers_variable_is_the_callers_to_give" (fun () ->
    Option.iter (fun name ->
        let world = new_world () in
        let own = route world name in
        let url = declared ^ "/{zzver}" in
        let servers = leaving url "zzver" in
        loaded ~servers (fst (baseless ~variable:[("zzver", "v9")] world)) name;
        sent_elsewhere "with its variable" world own "v9";
        reset world;
        required (load ~servers (fst (baseless world)) name) "zzver" url;
        count "without its variable" world.arrivals 0)
      (loadable ()))

(* A variable the option's own record gives a default, which a caller's map replaces. *)
let () = test "origin.the_server_variable_options_own_default_fills_a_declared_server" (fun () ->
    let entry = Sdk_option.entry "server.variable" in
    let filled = List.find_map (fun (name, v) -> match v with
        | Str text when entry.oe_active && text <> "" -> Some (name, text)
        | _ -> None) (entries_of entry.oe_default) in
    match filled with
    | None -> skipped "this SDK's server.variable option has no default of its own"
    | Some _ when own_variables () <> [] ->
      skipped "this API's own base names a server variable, so a client that sets none is refused"
    | Some (variable, default) ->
      Option.iter (fun name ->
          let world = new_world () in
          let own = route world name in
          let url = declared ^ "/{" ^ variable ^ "}" in
          let servers = leaving url variable in
          List.iter (fun (given, path) ->
              reset world;
              loaded ~servers (fst (baseless ~variable:given world)) name;
              sent_elsewhere path world own path) [([], default); ([(variable, "z2")], "z2")];
          reset world;
          required (load ~servers (fst (baseless ~variable:[("zzver", "v9")] world)) name) variable url;
          count "without its variable" world.arrivals 0)
        (loadable ()))

let () = test "origin.the_check_is_in_front_of_a_callers_fetch_and_of_the_mock" (fun () ->
    let taken = ref [] in
    let keeps = vfunc1 (fun args -> taken := args :: !taken; reply 200 (empty_map ())) in
    let options = [("base", Str api); ("auth", auth_off ()); ("system", jo [("fetch", keeps)])] in
    let caller = Sdk_client.make (at_path (jo options)) in
    let mock = Sdk_client.test_with Noval (at_path (jo [("base", Str api)])) in
    let file = declared ^ "/file" in
    let built url =
      let def = asking "GET" (texts [("range", "bytes=0-9")]) in
      ignore (Sdk_origin.mark_bare url def);
      def in
    let send client url def =
      let ctx = called (root client) in
      (cu ctx).u_fetcher ctx url def in
    List.iter (fun client ->
        refused client.cl_mode (send client file (heading (built file) "authorization" bearer_text))
          "authorization" [bearer];
        refused client.cl_mode (send client (otherhost ^ "/file") (built file)) "URL" []) [caller; mock];
    count "handed to the caller's fetch" !taken 0;

    check_int "as built" (status (send caller file (built file))) 200;
    let (url, def) = asked_for (only "the caller's fetch" !taken) in
    check_str "its URL" url file;
    check_str "its credentials" (get_str_d def "credentials" "") "omit";
    check "its headers" (veq (getp def "headers") (texts [("range", "bytes=0-9")])))

let () = test "origin.a_clients_redirect_elsewhere_drops_its_credential" (fun () ->
    Option.iter (fun name ->
        List.iter (fun (moved, servers) ->
            let world = new_world () in
            world.moved <- moved;
            loaded ?servers ~file:true (fst (based world)) name;
            (* A redirect to another origin carries no body, and so ends there. *)
            if (only "the request" (arrived world Api)).body <> "" then count moved (arrived world Other) 0
            else begin
              let sent = only moved (arrived world Other) in
              List.iter (fun (name, text) -> check_str (moved ^ ": " ^ name) (header sent name) text)
                [("authorization", ""); ("cookie", ""); ("x-opt", opt)];
              check (moved ^ ": its credential") (not (holds sent bearer))
            end)
          [(otherhost ^ "/landed", Some [server_at declared]); (landed, None)])
      (loadable ()))

let () = test "origin.a_bare_request_is_found_by_its_definition_or_by_its_call" (fun () ->
    let ctx = called (stack (new_world ())).rootctx in
    let file = declared ^ "/file" in
    let def = asking "put" (texts [("Range", " bytes=0-9 ")]) in
    let record = Sdk_origin.mark_bare file def in
    check "the record" (record = { bare_url = file; bare_method = "PUT"; bare_headers = [("range", "bytes=0-9")] });

    let plain = asking "PUT" (empty_map ()) in
    check "by its definition" (Sdk_origin.bare_of ctx file def = Some record);
    check "by neither" (Sdk_origin.bare_of ctx file plain = None);
    Hashtbl.replace ctx.c_out "bare" (OBare [record]);
    check "by its call" (Sdk_origin.bare_of ctx file plain = Some record);
    check "by its call, moved" (Sdk_origin.bare_of ctx (otherhost ^ "/other") plain = Some record);
    check "the API's own" (Sdk_origin.bare_of ctx (api ^ "/ok") plain = None))

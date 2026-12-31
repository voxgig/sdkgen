(* Direct unit tests for the operation-pipeline utilities (mirrors the py
 * test_pipeline). Drives the error/edge branches a happy-path op never
 * reaches. API-agnostic: everything is reached through the client utility. *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers
open Sdk_runtime
open Testutil

let client () = Sdk_client.test ()

(* As a JSON library's own, whose name says JSON. *)
exception Parse_json_error of string

let mk_ctx ?(ctrl = Noval) (cl : sdk_client) (opname : string) : ctx =
  let u = cl.cl_utility in
  u.u_make_context
    { (default_ctxspec ()) with cs_opname = Some opname;
      cs_ctrl = (match ctrl with Noval -> None | c -> Some c) }
    cl.cl_rootctx

(* A context built by hand reads its own options, not its client's table. *)
let own_options (ctx : ctx) (opts : value) : ctx =
  { ctx with c_options = at_path opts; c_optable = None }

let full_spec () : spec =
  new_spec (jo [("base", Str "http://h"); ("prefix", Str ""); ("suffix", Str "");
                ("path", Str "a"); ("method", Str "GET"); ("params", empty_map ());
                ("query", empty_map ()); ("headers", empty_map ()); ("step", Str "s")])

let resp ?(headers = []) status data : response =
  let lower = empty_map () in
  List.iter (fun (k, v) -> setp lower (String.lowercase_ascii k) v) headers;
  new_response (jo [("status", vint_of status);
                    ("statusText", Str (if status < 400 then "OK" else "ERR"));
                    ("headers", lower); ("json", json_thunk data); ("body", Str "body")])

let make_factory (cl : sdk_client) (made : value list ref) : entity_obj =
  let rootctx = match cl.cl_rootctx with Some c -> c | None -> assert false in
  let rec child () = {
    e_name = "x"; e_client = cl; e_utility = cl.cl_utility;
    e_entopts = empty_map (); e_data = empty_map (); e_match = empty_map ();
    e_entctx = rootctx; e_make = (fun () -> child ());
    e_data_set = (fun d -> made := !made @ [d]); e_data_get = (fun () -> empty_map ());
    e_match_set = (fun _ -> ()); e_match_get = (fun () -> empty_map ());
    (* Ops resolve to the ENTITY (see Sdk_types); this fake never runs them. *)
    e_load = (fun _ _ -> failwith "unused"); e_list = (fun _ _ -> []);
    e_create = (fun ?sources:_ _ _ -> failwith "unused");
    e_update = (fun ?sources:_ _ _ -> failwith "unused");
    e_patch = (fun ?sources:_ _ _ -> failwith "unused");
    e_remove = (fun _ _ -> failwith "unused");
    e_deleted = false; e_mark_deleted = (fun () -> ());
    e_stream = (fun _ _ _ -> Seq.empty);
    e_binary = (fun _ -> failwith "unused"); e_info = []; e_tokens = []; e_session = None; e_sstate = None;
  } in
  child ()

(* make_options resolves the feature add-order into the option table: a map
   defaults test-first (so the test mock is the base transport), an explicit
   array preserves the developer order, and a map without test is
   deterministic (names sorted). The config declares each feature named here,
   and the server the options name: make_options refuses any other. Answers the
   order of the active ones, as the constructor reads it (an option filled in
   names its feature too), and the options. *)
let resolve_order (feature : value) : string * value =
  let cl = client () in
  let options = at_path (jo [("feature", feature)]) in
  let server = jo [("name", Sdk_option.walk options (String.split_on_char '.' (path_of "server.name")));
                   ("url", Str "https://order.example.test")] in
  let ctx = { (mk_ctx cl "load") with c_options = options } in
  ctx.c_config <- jo [("options", empty_map ()); ("servers", ja [server]);
                      ("feature", jo [("cache", empty_map ()); ("metrics", empty_map ());
                                      ("retry", empty_map ()); ("test", empty_map ())])];
  let opts = cl.cl_utility.u_make_options ctx in
  let order = match Sdk_option.option ctx Sdk_option.derived_featureorder with
    | List r -> String.concat "," (List.filter_map (function
        | Str s when is_true (Sdk_option.feature_option ctx s "active") -> Some s
        | _ -> None) !r)
    | _ -> "" in
  (order, at_home opts)

let () =
  test "feature_order.map_test_first" (fun () ->
      let (order, _) = resolve_order (jo [("metrics", jo [("active", Bool true)]);
                                          ("test", jo [("active", Bool true)])]) in
      check_str "order" order "test,metrics");

  test "feature_order.array_preserves_order" (fun () ->
      let (order, o) = resolve_order (ja [jo [("name", Str "metrics"); ("active", Bool true)];
                                          jo [("name", Str "test"); ("active", Bool true)]]) in
      check_str "order" order "metrics,test";
      check_vbool "metrics active" (getpath_s o "feature.metrics.active") true;
      check_vbool "test active" (getpath_s o "feature.test.active") true);

  test "feature_order.map_no_test_deterministic" (fun () ->
      let (order, _) = resolve_order (jo [("retry", jo [("active", Bool true)]);
                                          ("cache", jo [("active", Bool true)])]) in
      check_str "order" order "cache,retry");

  test "make_point.rejects_disallowed_op" (fun () ->
      let cl = client () in
      let ctx = own_options (mk_ctx cl "nope") (jo [("allow", jo [("op", lst [Str "load"])])]) in
      match cl.cl_utility.u_make_point ctx with
      | (_, Some e) -> check_str "code" e.err_code "point_op_allow"
      | _ -> failwith "expected error");

  test "make_point.allow_names_action" (fun () ->
      let cl = client () in
      let plain = jo [("method", Str "GET"); ("parts", ja [Str "episode"; Str "{id}"]);
                      ("select", jo [("exist", ja [Str "id"])])] in
      let audio = jo [("method", Str "GET"); ("parts", ja [Str "episode"; Str "{id}"; Str "audio"]);
                      ("select", jo [("exist", ja [Str "id"]); ("$action", Str "audio")])] in
      let point allow reqmatch =
        let ctx = own_options (mk_ctx cl "load") (jo [("allow", jo [("op", lst [Str allow])])]) in
        ctx.c_op <- new_operation (jo [("name", Str "load"); ("entity", Str "episode");
                                       ("input", Str "match"); ("points", ja [plain; audio])]);
        ctx.c_reqmatch <- reqmatch;
        ctx.c_match <- empty_map ();
        match cl.cl_utility.u_make_point ctx with
        | (_, Some e) -> `Err e.err_code
        | (p, None) -> `Point p in
      let a () = jo [("$action", Str "audio"); ("id", Str "e1")] in
      let r () = jo [("id", Str "e1")] in
      let is_point name want got = match got with
        | `Point p -> check name (p == want)
        | `Err c -> failwith (name ^ ": " ^ c) in
      let is_err name got = match got with
        | `Err c -> check_str name c "point_op_allow"
        | `Point _ -> failwith (name ^ ": expected point_op_allow") in
      is_point "action named" audio (point "episode.load:audio" (a ()));
      is_err "plain refused" (point "episode.load:audio" (r ()));
      is_point "any case" audio (point "Episode.Load:AUDIO" (a ()));
      is_err "other action" (point "episode.load:video" (a ()));
      is_point "operation admits action" audio (point "episode.load" (a ()));
      is_point "op admits action" audio (point "load" (a ()));
      is_point "op admits plain" plain (point "load" (r ()));
      is_err "other op" (point "list" (r ())));

  test "make_point.a_parameter_inside_a_segment_must_be_filled" (fun () ->
      let cl = client () in
      let param n = jo [("name", Str n); ("reqd", Bool true)] in
      let inside last names =
        jo [("method", Str "GET"); ("parts", ja [Str "air"; Str last]);
            ("args", jo [("params", ja (List.map param names))]);
            ("select", jo [("exist", ja (List.map (fun n -> Str n) (names @ ["key"])))])] in
      let pair = inside "at?city={city}&country={country}" ["city"; "country"] in
      let code = inside "in?code={code}" ["code"] in
      let chosen reqmatch =
        let ctx = own_options (mk_ctx cl "list") (jo [("allow", jo [("op", lst [Str "list"])])]) in
        ctx.c_op <- new_operation (jo [("name", Str "list"); ("entity", Str "air");
                                       ("input", Str "match"); ("points", ja [pair; code])]);
        ctx.c_reqmatch <- jo reqmatch;
        ctx.c_match <- empty_map ();
        cl.cl_utility.u_make_point ctx in
      let is_point name want got = match got with
        | (_, Some e) -> failwith (name ^ ": " ^ e.err_code)
        | (p, None) -> check name (p == want) in
      is_point "a code" code (chosen [("code", Str "c1")]);
      is_point "a city and a country" pair (chosen [("city", Str "a"); ("country", Str "b")]);
      match chosen [("city", Str "a")] with
      | (_, Some e) ->
        check_str "code" e.err_code "point_no_match";
        check "missing" (substr_contains e.err_msg "(missing: country)")
      | _ -> failwith "expected point_no_match");

  test "make_point.rejects_no_endpoints" (fun () ->
      let cl = client () in
      let ctx = mk_ctx cl "load" in
      match cl.cl_utility.u_make_point ctx with
      | (_, Some e) -> check_str "code" e.err_code "point_no_points"
      | _ -> failwith "expected error");

  test "make_point.single_point" (fun () ->
      let cl = client () in
      let ctx = mk_ctx cl "load" in
      let point = jo [("method", Str "GET"); ("parts", ja [Str "a"])] in
      ctx.c_op.op_points <- ja [point];
      match cl.cl_utility.u_make_point ctx with
      | (out, None) -> check "returns point" (out == point); check "ctx.point" (ctx.c_point == point)
      | _ -> failwith "unexpected error");

  test "make_point.short_circuits_preset" (fun () ->
      let cl = client () in
      let ctx = mk_ctx cl "load" in
      let preset = jo [("method", Str "GET")] in
      Hashtbl.replace ctx.c_out "point" (OPoint preset);
      match cl.cl_utility.u_make_point ctx with
      | (out, None) -> check "preset" (out == preset)
      | _ -> failwith "unexpected error");

  test "make_point.surfaces_feature_error" (fun () ->
      let cl = client () in
      let ctx = mk_ctx cl "load" in
      let denied = ctx_make_error ctx "rbac_denied" "no permission" in
      Hashtbl.replace ctx.c_out "point" (OErr denied);
      match cl.cl_utility.u_make_point ctx with
      | (Noval, Some e) -> check "same err" (e == denied)
      | _ -> failwith "expected surfaced error");

  test "make_spec.short_circuits_preset" (fun () ->
      let cl = client () in
      let ctx = mk_ctx cl "load" in
      let preset = new_spec (jo [("method", Str "GET")]) in
      Hashtbl.replace ctx.c_out "spec" (OSpec preset);
      match cl.cl_utility.u_make_spec ctx with
      | (Some s, None) -> check "preset" (s == preset)
      | _ -> failwith "unexpected");

  test "make_spec.surfaces_feature_error" (fun () ->
      let cl = client () in
      let ctx = mk_ctx cl "load" in
      let boom = ctx_make_error ctx "boom" "boom" in
      Hashtbl.replace ctx.c_out "spec" (OErr boom);
      match cl.cl_utility.u_make_spec ctx with
      | (None, Some e) -> check "same" (e == boom)
      | _ -> failwith "expected error");

  test "make_response.guards" (fun () ->
      let cl = client () in
      let ctx = mk_ctx cl "load" in
      ctx.c_spec <- None; ctx.c_response <- Some (resp 200 Noval); ctx.c_result <- Some (new_result (empty_map ()));
      (match cl.cl_utility.u_make_response ctx with (_, Some e) -> check_str "no_spec" e.err_code "response_no_spec" | _ -> failwith "e1");
      let ctx = mk_ctx cl "load" in
      ctx.c_spec <- Some (full_spec ()); ctx.c_response <- None; ctx.c_result <- Some (new_result (empty_map ()));
      (match cl.cl_utility.u_make_response ctx with (_, Some e) -> check_str "no_resp" e.err_code "response_no_response" | _ -> failwith "e2");
      let ctx = mk_ctx cl "load" in
      ctx.c_spec <- Some (full_spec ()); ctx.c_response <- Some (resp 200 Noval); ctx.c_result <- None;
      (match cl.cl_utility.u_make_response ctx with (_, Some e) -> check_str "no_res" e.err_code "response_no_result" | _ -> failwith "e3"));

  test "make_response.4xx_sets_err_and_headers" (fun () ->
      let cl = client () in
      let ctx = mk_ctx cl "load" in
      ctx.c_spec <- Some (full_spec ()); ctx.c_response <- Some (resp ~headers:[("x-a", Str "1")] 404 Noval); ctx.c_result <- Some (new_result (empty_map ()));
      (match cl.cl_utility.u_make_response ctx with (_, None) -> () | _ -> failwith "unexpected err");
      let r = match ctx.c_result with Some r -> r | None -> assert false in
      check "err set" (r.rt_err <> None);
      check_int "status" r.rt_status 404;
      check_vstr "hdr" (getp r.rt_headers "x-a") "1";
      check "not ok" (not r.rt_ok));

  test "make_response.2xx_parses_body" (fun () ->
      let cl = client () in
      let ctx = mk_ctx cl "load" in
      ctx.c_spec <- Some (full_spec ()); ctx.c_response <- Some (resp 200 (jo [("v", Num 1.)])); ctx.c_result <- Some (new_result (empty_map ()));
      ignore (cl.cl_utility.u_make_response ctx);
      let r = match ctx.c_result with Some r -> r | None -> assert false in
      check "ok" r.rt_ok; check_vnum "body.v" (getp r.rt_body "v") 1.);

  test "make_response.records_explain" (fun () ->
      let cl = client () in
      let ctx = mk_ctx cl "load" ~ctrl:(jo [("explain", empty_map ())]) in
      ctx.c_spec <- Some (full_spec ()); ctx.c_response <- Some (resp 200 (jo [("v", Num 2.)])); ctx.c_result <- Some (new_result (empty_map ()));
      ignore (cl.cl_utility.u_make_response ctx);
      check "explain.result" (not (is_nullish (getp ctx.c_ctrl.ctrl_explain "result"))));

  test "make_result.guards" (fun () ->
      let cl = client () in
      let ctx = mk_ctx cl "load" in
      ctx.c_spec <- None; ctx.c_result <- Some (new_result (empty_map ()));
      (match cl.cl_utility.u_make_result ctx with (_, Some e) -> check_str "no_spec" e.err_code "result_no_spec" | _ -> failwith "e1");
      let ctx = mk_ctx cl "load" in
      ctx.c_spec <- Some (full_spec ()); ctx.c_result <- None;
      (match cl.cl_utility.u_make_result ctx with (_, Some e) -> check_str "no_res" e.err_code "result_no_result" | _ -> failwith "e2"));

  test "make_result.leaves_the_entities_of_a_list_to_the_operation" (fun () ->
      let cl = client () in
      let ctx = mk_ctx cl "list" in
      let made = ref [] in
      ctx.c_entity <- Some (make_factory cl made);
      ctx.c_spec <- Some (full_spec ());
      ctx.c_result <- Some (new_result (jo [("resdata", ja [jo [("a", Num 1.)]; jo [("a", Num 2.)]])]));
      (match cl.cl_utility.u_make_result ctx with (Some r, None) -> check_int "len" (size r.rt_resdata) 2 | _ -> failwith "unexpected");
      check_int "made" (List.length !made) 0);

  test "make_request.guards_spec" (fun () ->
      let cl = client () in
      let ctx = mk_ctx cl "load" in
      ctx.c_spec <- None;
      match cl.cl_utility.u_make_request ctx with (_, Some e) -> check_str "no_spec" e.err_code "request_no_spec" | _ -> failwith "expected err");

  test "make_request.transport_error_on_response" (fun () ->
      let cl = client () in
      let ctx = mk_ctx cl "load" in
      let boom = ctx_make_error ctx "boom" "boom" in
      let u = copy_utility cl.cl_utility in
      u.u_fetcher <- (fun _ _ _ -> (Noval, Some boom));
      ctx.c_utility <- Some u;
      ctx.c_spec <- Some (full_spec ());
      match u.u_make_request ctx with
      | (Some r, None) -> check "resp.err" (r.rs_err == Some boom || (match r.rs_err with Some e -> e == boom | None -> false))
      | _ -> failwith "unexpected");

  test "make_request.null_transport" (fun () ->
      let cl = client () in
      let ctx = mk_ctx cl "load" in
      let u = copy_utility cl.cl_utility in
      u.u_fetcher <- (fun _ _ _ -> (Noval, None));
      ctx.c_utility <- Some u;
      ctx.c_spec <- Some (full_spec ());
      match u.u_make_request ctx with
      | (Some r, None) -> (match r.rs_err with Some e -> check_str "code" e.err_code "request_no_response" | None -> failwith "expected resp err")
      | _ -> failwith "unexpected");

  test "make_request.lets_go_of_an_answer_beside_an_error" (fun () ->
      let cl = client () in
      let released = ref 0 in
      let beside cancels =
        released := 0;
        let flag = ref false in
        let ctx = mk_ctx cl "load" ~ctrl:(jo [("signal", vfunc0 (fun () -> Bool !flag))]) in
        let u = copy_utility cl.cl_utility in
        u.u_fetcher <- (fun c _ _ ->
            flag := cancels;
            (jo [("status", Num 500.); ("statusText", Str "ERR"); ("headers", empty_map ());
                 ("cancel", vfunc0 (fun () -> incr released; Noval))],
             Some (ctx_make_error c "boom" "boom")));
        ctx.c_utility <- Some u;
        ctx.c_spec <- Some (full_spec ());
        ignore (u.u_make_request ctx);
        !released in
      let failed = beside false in
      let cancelled = beside true in
      check_str "let go" (Printf.sprintf "beside an error %d, once cancelled %d" failed cancelled)
        "beside an error 1, once cancelled 1");

  test "make_response.lets_go_of_an_unread_answer_to_a_failed_call" (fun () ->
      let cl = client () in
      let released = ref 0 in
      let failed json =
        released := 0;
        let ctx = mk_ctx cl "load" in
        let u = copy_utility cl.cl_utility in
        u.u_fetcher <- (fun _ _ _ ->
            (jo ([("status", Num 503.); ("statusText", Str "ERR"); ("headers", empty_map ());
                  ("cancel", vfunc0 (fun () -> incr released; Noval))]
                 @ (if json then [("json", json_thunk (empty_map ())); ("body", Str "body")] else [])),
             None));
        ctx.c_utility <- Some u;
        ctx.c_spec <- Some (full_spec ());
        ignore (u.u_make_request ctx);
        ignore (u.u_make_response ctx);
        check "failed" (match ctx.c_result with Some r -> r.rt_err <> None | None -> false);
        !released in
      let unread = failed false in
      let read = failed true in
      check_str "let go" (Printf.sprintf "a failed status %d, read by its json %d" unread read)
        "a failed status 1, read by its json 0");

  test "done.explain_keeps_the_body_size_never_a_sensitive_field" (fun () ->
      let field = "CANARY-PW-j4k8m2n6p0" in
      let cl = client () in
      let ctx = mk_ctx cl "load" ~ctrl:(jo [("explain", empty_map ())]) in
      let sent = ref Noval in
      let u = copy_utility cl.cl_utility in
      u.u_fetcher <- (fun _ _ fd ->
          sent := getp fd "body";
          (jo [("status", Num 200.); ("statusText", Str "OK"); ("headers", empty_map ());
               ("json", json_thunk Noval); ("body", Str "b")], None));
      ctx.c_utility <- Some u;
      let sp = full_spec () in
      sp.sp_method <- "POST";
      sp.sp_body <- jo [("password", Str field); ("title", Str "t")];
      ctx.c_spec <- Some sp;
      ignore (u.u_make_request ctx);
      setp ctx.c_ctrl.ctrl_explain "spec" (spec_to_value sp);
      ctx.c_result <- Some (new_result (jo [("ok", Bool true)]));
      ignore (u.u_done ctx);
      let body = match !sent with Str s -> s | _ -> "" in
      check "the transport was handed the field" (substr_contains body field);
      check "the explain record keeps no field"
        (not (substr_contains (jsonify ctx.c_ctrl.ctrl_explain) field));
      let fetchdef = getp ctx.c_ctrl.ctrl_explain "fetchdef" in
      check_vnum "bodySize" (getp fetchdef "bodySize") (float_of_int (String.length body));
      check "no body in the fetch definition" (getp fetchdef "body" = Noval);
      check_vstr "method" (getp fetchdef "method") "POST");

  (* Nothing listens on port 9; this target has no transport of its own, so
   * a request the guard let through fails as fetch_no_transport. *)
  test "fetcher.getonly_guard" (fun () ->
      let cl = Sdk_client.make (at_path (jo [("base", Str "http://127.0.0.1:9"); ("auth", auth_off ())])) in
      let ctx = mk_ctx cl "create" in
      let url = "http://127.0.0.1:9/planet/p1?apikey=GUARDKEY01" in
      let def m = jo [("method", Str m); ("headers", empty_map ())] in
      let prior = Option.value (Sys.getenv_opt "VOXGIG_GETONLY_GUARD") ~default:"" in
      Unix.putenv "VOXGIG_GETONLY_GUARD" "TRUE";
      let refused = cl.cl_utility.u_fetcher ctx url (def "POST") in
      let sent = cl.cl_utility.u_fetcher ctx url (def "GET") in
      Unix.putenv "VOXGIG_GETONLY_GUARD" prior;
      (match refused with
       | (_, Some e) ->
         check_str "code" e.err_code "fetch_getonly_block";
         check "path" (substr_contains e.err_msg "[GET-ONLY GUARD] blocked POST /planet/p1");
         check "query" (not (substr_contains e.err_msg "GUARDKEY01"))
       | _ -> failwith "expected the POST to be refused");
      match sent with
      | (_, Some e) -> check_str "get" e.err_code "fetch_no_transport"
      | _ -> failwith "expected the GET to pass the guard");

  test "make_fetch_def.guards_spec" (fun () ->
      let cl = client () in
      let ctx = mk_ctx cl "load" in
      ctx.c_spec <- None;
      match cl.cl_utility.u_make_fetch_def ctx with (_, Some e) -> check_str "code" e.err_code "fetchdef_no_spec" | _ -> failwith "expected err");

  test "make_fetch_def.serialises_body" (fun () ->
      let cl = client () in
      let ctx = mk_ctx cl "load" in
      ctx.c_result <- None;
      let sp = full_spec () in sp.sp_method <- "POST"; sp.sp_body <- jo [("x", Num 1.)];
      ctx.c_spec <- Some sp;
      match cl.cl_utility.u_make_fetch_def ctx with
      | (fd, None) ->
        (match getp fd "body" with Str s -> check "has x" (String.length s > 0) | _ -> failwith "body not string");
        check "result inited" (ctx.c_result <> None)
      | _ -> failwith "unexpected");

  test "make_fetch_def.compact_body" (fun () ->
      let cl = client () in
      let ctx = mk_ctx cl "create" in
      let sp = full_spec () in
      sp.sp_method <- "POST";
      sp.sp_body <- jo [("thing", jo [("items", ja [Num 1.; Bool true; jo [("box", Str "a  b")]])])];
      ctx.c_spec <- Some sp;
      let body () = match cl.cl_utility.u_make_fetch_def ctx with
        | (fd, None) -> getp fd "body"
        | _ -> failwith "unexpected" in
      (match body () with
       | Str s -> check_str "no indentation" s "{\"thing\":{\"items\":[1,true,{\"box\":\"a  b\"}]}}"
       | _ -> failwith "body not string");
      (* A string on a point that declares no JSON body goes as given. *)
      let given = "{\n  \"box\": 1\n}" in
      sp.sp_body <- Str given;
      (match body () with Str s -> check_str "as given" s given | _ -> failwith "body not string"));

  test "make_fetch_def.number_digits" (fun () ->
      let cl = client () in
      let ctx = mk_ctx cl "create" in
      let sp = full_spec () in
      sp.sp_method <- "POST";
      sp.sp_body <- jo [("n", ja [Num 1234567.89; Num 0.1234567890123456])];
      ctx.c_spec <- Some sp;
      match cl.cl_utility.u_make_fetch_def ctx with
      | (fd, None) ->
        (match getp fd "body" with
         | Str s -> check_str "every digit" s "{\"n\":[1234567.89,0.1234567890123456]}"
         | _ -> failwith "body not string")
      | _ -> failwith "unexpected");

  (* The call's own headers, or else the client's. *)
  let own_headers (call : value) : value = match call with
    | Noval -> jo [("content-type", Str "application/json")]
    | given -> clone given in

  (* The point is what the generated config holds for an update whose
     definition declares no body. *)
  let undeclared_body ?(call = Noval) (data : value) : spec =
    let cl = client () in
    let ctx = mk_ctx cl "update" in
    let arg kind name orig = ja [jo [("name", Str name); ("orig", Str orig); ("kind", Str kind)]] in
    ctx.c_op <- new_operation (jo [("name", Str "update"); ("input", Str "data")]);
    ctx.c_point <-
      jo [("method", Str "PUT"); ("parts", ja [Str "thing"; Str "{id}"; Str "seen"]); ("params", ja [Str "id"]);
          ("args", jo [("params", arg "param" "id" "id"); ("header", arg "header" "trace" "X-Trace");
                       ("query", arg "query" "full" "full"); ("path", ja [jo [("name", Str "id")]])]);
          ("transform", jo [("req", Str "`reqdata`"); ("res", Str "`body`")]);
          ("body", jo [("kind", Str "none")])];
    ctx.c_reqdata <- data;
    ctx.c_ctrl.ctrl_headers <- call;
    let sp = full_spec () in
    sp.sp_method <- "PUT";
    sp.sp_headers <- own_headers call;
    ctx.c_spec <- Some sp;
    sp.sp_params <- cl.cl_utility.u_prepare_params ctx;
    sp.sp_body <- cl.cl_utility.u_prepare_body ctx;
    (match cl.cl_utility.u_make_fetch_def ctx with
     | (_, None) -> sp
     | _ -> failwith "unexpected") in

  test "prepare_body.undeclared_sends_the_arguments_without_one" (fun () ->
      let sp = undeclared_body (jo [("id", Str "t1"); ("trace", Str "a1"); ("full", Bool true)]) in
      check "body none" (is_noval sp.sp_body);
      check "no content type" (veq sp.sp_headers (empty_map ()));
      check "params" (veq sp.sp_params (jo [("id", Str "t1")])));

  test "prepare_body.without_one_the_content_type_a_call_passes_itself_stays" (fun () ->
      let own = jo [("Content-Type", Str "text/plain")] in
      let sp = undeclared_body ~call:own (jo [("id", Str "t1")]) in
      check "body none" (is_noval sp.sp_body);
      check "own content type" (veq sp.sp_headers own));

  test "prepare_body.undeclared_is_sent_for_a_name_beyond_the_arguments" (fun () ->
      let sp = undeclared_body (jo [("id", Str "t1"); ("trace", Str "a1"); ("note", Str "n")]) in
      check "body" (veq sp.sp_body (jo [("note", Str "n")]));
      check "content type" (veq sp.sp_headers (jo [("content-type", Str "application/json")])));

  let sent_headers ?(body = Noval) ?plan ?(call = Noval) (verb : string) : value =
    let cl = client () in
    let ctx = mk_ctx cl "load" in
    ctx.c_ctrl.ctrl_headers <- call;
    let sp = full_spec () in
    sp.sp_method <- verb;
    sp.sp_body <- body;
    sp.sp_plan <- plan;
    sp.sp_headers <- own_headers call;
    ctx.c_spec <- Some sp;
    (match cl.cl_utility.u_make_fetch_def ctx with
     | (fetchdef, None) -> getp fetchdef "headers"
     | _ -> failwith "unexpected") in

  test "make_fetch_def.a_write_or_a_delete_without_a_body_states_no_content_type" (fun () ->
      List.iter (fun verb -> check verb (veq (sent_headers verb) (empty_map ())))
        ["POST"; "PUT"; "PATCH"; "DELETE"]);

  test "make_fetch_def.a_delete_without_a_body_keeps_the_content_type_its_call_passes" (fun () ->
      let own = jo [("Content-Type", Str "text/plain")] in
      check "own" (veq (sent_headers ~call:own "DELETE") own));

  test "make_fetch_def.a_delete_with_a_body_keeps_that_of_the_client_as_a_get_or_a_head_does" (fun () ->
      let plan = { bp_parts = [PBytes "x"]; bp_type = None; bp_failure = None } in
      check "body" (veq (sent_headers ~body:(jo [("x", Num 1.)]) "DELETE") (own_headers Noval));
      check "stream" (veq (getp (sent_headers ~plan "DELETE") "content-type") (Str "application/json"));
      check "get" (veq (sent_headers "GET") (own_headers Noval));
      check "head" (veq (sent_headers "HEAD") (own_headers Noval)));

  (* With no origin in the base, a path that starts with // names a host. *)
  test "make_url.followed_link_is_sent_as_written_and_names_no_host" (fun () ->
      let cl = client () in
      List.iter (fun (base, path, url) ->
          let ctx = mk_ctx cl "load" in
          let sp = new_spec (jo [("base", Str base); ("path", Str path)]) in
          sp.sp_followed <- true;
          ctx.c_spec <- Some sp;
          ctx.c_result <- Some (new_result (empty_map ()));
          match cl.cl_utility.u_make_url ctx with
          | (got, None) -> check_str path got url
          | _ -> failwith "unexpected")
        [("http://h", "/v1//a", "http://h/v1//a");
         ("http://h", "//other.test/a", "http://h//other.test/a");
         ("", "//other.test/a", "/other.test/a")]);

  test "make_url.the_parameters_follow_the_query_a_path_holds" (fun () ->
      let cl = client () in
      List.iter (fun (path, query, want) ->
          let ctx = mk_ctx cl "load" in
          let sp = new_spec (jo [("base", Str "http://h"); ("path", Str path);
                                 ("params", jo [("id", Str "u1")]); ("query", jo query)]) in
          sp.sp_authquery <- ["api_key"];
          let rt = new_result (empty_map ()) in
          ctx.c_spec <- Some sp;
          ctx.c_result <- Some rt;
          (match cl.cl_utility.u_make_url ctx with
           | (url, None) -> check_str path url want
           | (_, Some e) -> check_str path e.err_code want);
          if not (is_noval (getp rt.rt_resmatch "api_key")) then failwith "a credential in the match")
        [("/x?page=2", [], "http://h/x?page=2");
         ("/x?page=2", [("size", Str "5")], "http://h/x?page=2&size=5");
         ("/x?page=2", [("api_key", Str "KEY01")], "http://h/x?page=2&api_key=KEY01");
         ("/x?page=2#top", [("size", Str "5")], "http://h/x?page=2&size=5#top");
         ("/x?", [("size", Str "5")], "http://h/x?size=5");
         ("/x/?next=https://a/b", [], "http://h/x/?next=https://a/b");
         ("/x/{id}?user={id}", [], "http://h/x/u1?user=u1");
         ("/x?user={name}", [], "url_param_missing");
         ("/x", [("m", jo [("a", Num 1.0); ("b", Null)]); ("q", ja [Str "a"; Null; Str "b"])],
          "http://h/x?a=1&b=&q=a&q=&q=b")]);

  test "make_url.a_list_or_a_map_in_a_path_goes_out_in_the_simple_style_and_an_empty_one_fills_nothing" (fun () ->
      let cl = client () in
      List.iter (fun (id, want) ->
          let ctx = mk_ctx cl "load" in
          ctx.c_spec <- Some (new_spec (jo [("base", Str "http://h"); ("path", Str "/x/{id}");
                                            ("params", jo [("id", id)])]));
          ctx.c_result <- Some (new_result (empty_map ()));
          match cl.cl_utility.u_make_url ctx with
          | (url, None) -> check_str want url want
          | (_, Some e) -> check_str want e.err_code want)
        [(ja [Str "a"; Str "b c"], "http://h/x/a,b%20c");
         (jo [("r", Num 1.0); ("g", Bool true); ("n", Null)], "http://h/x/g,true,r,1");
         (Str "a,b", "http://h/x/a%2Cb");
         (ja [], "url_param_missing")]);

  (* The one argument a point declares, named q. *)
  let one_point kind more =
    jo [("args", jo [(kind, ja [jo ([("name", Str "q"); ("orig", Str "q")] @ more)])])] in

  (* The path and the query of a request that sends a value in both, or a path of its own. *)
  let asked_with ?id v point =
    let cl = client () in
    let ctx = mk_ctx cl "load" in
    ctx.c_point <- point;
    ctx.c_spec <- Some (new_spec (jo [("base", Str "http://h"); ("path", Str "/x/{id}");
                                      ("params", jo [("id", Option.value id ~default:v)]); ("query", jo [("q", v)])]));
    ctx.c_result <- Some (new_result (empty_map ()));
    match cl.cl_utility.u_make_url ctx with
    | (url, None) -> url
    | (_, Some e) -> e.err_code in

  let asked_query v style explode =
    let url = asked_with ~id:(Str "1") v (one_point "query" [("style", Str style); ("explode", explode)]) in
    match String.index_opt url '?' with
    | Some at -> String.sub url (at + 1) (String.length url - at - 1)
    | None -> if url = "http://h/x/1" then "" else url in

  test "make_url.a_list_or_a_map_inside_another_goes_out_as_its_json_text" (fun () ->
      let one = {|{"t":"a\"b, c","n":null,"d":[1,2.5]}|} in
      List.iter (fun (text, texts, names) ->
          let v = Sdk_json.json_read text in
          (* The names of a map stand beside its values. *)
          let lead = List.length texts - List.length names in
          let pairs = List.map2 (fun name value -> name ^ "=" ^ escurl_s value)
              names (List.filteri (fun at _ -> lead <= at) texts) in
          check_str text (asked_with v Noval)
            ("http://h/x/" ^ String.concat "," (List.map escurl_s texts) ^ "?" ^ String.concat "&" pairs);
          let cl = client () in
          let ctx = mk_ctx cl "load" in
          ctx.c_point <- one_point "cookie" [];
          ctx.c_reqmatch <- jo [("q", v)];
          ctx.c_ctrl.ctrl_headers <- jo [("x-a", v)];
          let out = cl.cl_utility.u_prepare_headers ctx in
          check_vstr "header" (getp out "x-a") (String.concat "," texts);
          check_vstr "cookie" (getp out "cookie") (String.concat "; " pairs))
        [({|{"a":{"b":1}}|}, ["a"; {|{"b":1}|}], ["a"]);
         ({|[{"a":1},2]|}, [{|{"a":1}|}; "2"], ["q"; "q"]);
         ({|[[1,2],[3]]|}, ["[1,2]"; "[3]"], ["q"; "q"]);
         ({|{"a":[1,2]}|}, ["a"; "[1,2]"], ["a"]);
         ({|[[],{}]|}, ["[]"; "{}"], ["q"; "q"]);
         ("[" ^ one ^ "]", [one], ["q"])]);

  test "make_url.a_list_or_a_map_inside_another_goes_out_so_under_each_style_of_a_query" (fun () ->
      let one = "%7B%22b%22%3A1%7D" and two = "%5B1%2C2%5D" in
      let names = Sdk_json.json_read {|{"a":{"b":1},"c":[1,2]}|} in
      let items = Sdk_json.json_read {|[{"b":1},[1,2],3]|} in
      List.iter (fun (v, style, explode, want) -> check_str want (asked_query v style explode) want)
        [(names, "form", Null, "a=" ^ one ^ "&c=" ^ two);
         (names, "form", Bool false, "q=a," ^ one ^ ",c," ^ two);
         (items, "form", Bool false, "q=" ^ one ^ "," ^ two ^ ",3");
         (items, "spaceDelimited", Bool false, "q=" ^ one ^ "%20" ^ two ^ "%203");
         (items, "pipeDelimited", Bool false, "q=" ^ one ^ "%7C" ^ two ^ "%7C3");
         (items, "tabDelimited", Bool false, "q=" ^ one ^ "%09" ^ two ^ "%093")]);

  test "make_url.under_deep_object_a_list_of_plain_values_in_a_map_is_its_items" (fun () ->
      let sent text = asked_query (Sdk_json.json_read ({|{"a":|} ^ text ^ {|,"z":1}|})) "deepObject" Noval in
      List.iter (fun (text, want) -> check_str text (sent text) ("q%5Ba%5D=" ^ escurl_s want ^ "&q%5Bz%5D=1"))
        [("[500,1000]", "500,1000"); ({|["Brand","a, b"]|}, "Brand,a, b"); ("[1,null,true]", "1,true");
         ("null", "")];
      List.iter (fun text -> check_str text (sent text) "q%5Bz%5D=1") ["[]"; "[null]"]);

  (* The body of a create whose one field, q, is declared so, or the error's code. *)
  let bracket_body ?(files = []) kind field v =
    let cl = client () in
    cl.cl_utility.u_multipart_boundary <- Some (fun _ -> "edge");
    let ctx = mk_ctx cl "create" in
    let declared = jo (("name", Str "q") :: ("style", Str "deepObject") :: field) in
    ctx.c_op <- new_operation (jo [("name", Str "create"); ("input", Str "data")]);
    ctx.c_point <- jo [("transform", jo [("req", Str "`reqdata`")]);
                       ("body", jo [("kind", Str kind); ("fields", ja [declared])])];
    ctx.c_reqdata <- jo [("q", v)];
    ctx.c_given <- files;
    ctx.c_spec <- Some (full_spec ());
    match cl.cl_utility.u_prepare_body ctx with
    | Str body -> body
    | _ -> "none"
    | exception Body_error e -> e.err_code in

  (* The pairs of a row as a query, a form or a multipart body writes them. *)
  let bracket_text kind pairs =
    let sides pair = match String.index_opt pair '=' with
      | Some at -> (String.sub pair 0 at, String.sub pair (at + 1) (String.length pair - at - 1))
      | None -> (pair, "") in
    let rows = if pairs = "" then [] else List.map sides (String.split_on_char '&' pairs) in
    let escaped = String.concat "&" (List.map (fun (name, v) -> escurl_s name ^ "=" ^ escurl_s v) rows) in
    match kind with
    | "form" -> str_replace_all escaped "%20" "+"
    | "multipart" ->
      let part (name, v) =
        "--edge\r\nContent-Disposition: form-data; name=\"" ^ name ^ "\"\r\n\r\n" ^ v ^ "\r\n" in
      String.concat "" (List.map part rows) ^ "--edge--\r\n"
    | _ -> escaped in

  test "make_url.under_deep_object_a_list_or_a_map_goes_out_in_brackets" (fun () ->
      List.iter (fun (text, sent, asked) ->
          let v = Sdk_json.json_read text in
          List.iter (fun explode ->
              check_str text (asked_query v "deepObject" explode)
                (bracket_text "query" (Option.value asked ~default:sent))) [Noval; Bool false];
          List.iter (fun kind ->
              match bracket_body kind [] v with
              | "body_codec_missing" -> ()
              | body -> check_str (kind ^ " " ^ text) body (bracket_text kind sent)) ["form"; "multipart"])
        (* A value, the pairs of a form and of a multipart body, and a query's where they differ. *)
        [({|"x y"|}, "q=x y", None);
         ({|{"b":1,"c d":"x y"}|}, "q[b]=1&q[c d]=x y", None);
         ({|{"b":{"d":{"e":true},"c":2}}|}, "q[b][d][e]=true&q[b][c]=2", None);
         ({|["x y",2,false]|}, "q[]=x y&q[]=2&q[]=false", None);
         ({|[{"b":"p","c":2},{"b":"r"}]|}, "q[0][b]=p&q[0][c]=2&q[1][b]=r", None);
         ({|[1,{"b":2},"c"]|}, "q[0]=1&q[1][b]=2&q[2]=c", None);
         ("[[1,2],[3]]", "q[0][]=1&q[0][]=2&q[1][]=3", None);
         ({|{"b":[1,"x y"]}|}, "q[b][]=1&q[b][]=x y", Some "q[b]=1,x y");
         ({|{"b":{"c":[1,2]}}|}, "q[b][c][]=1&q[b][c][]=2", None);
         ({|{"b":[{"c":1,"d":[2,3]},4]}|}, "q[b][0][c]=1&q[b][0][d][]=2&q[b][0][d][]=3&q[b][1]=4", None);
         ({|{"b":[[1],2]}|}, "q[b][0][]=1&q[b][1]=2", None);
         ("[null,1]", "q[]=1", None);
         ({|[null,{"b":1,"c":null}]|}, "q[1][b]=1", None);
         ({|{"b":null,"c":{"d":null},"e":[null]}|}, "", Some "q[b]=");
         ("{}", "", None); ("[]", "", None);
         ({|{"b":{},"c":[],"d":[{}]}|}, "", None);
         ({|{"b":"","c":[""]}|}, "q[b]=&q[c][]=", Some "q[b]=&q[c]=");
         ({|{"b":2.50,"c":[{"d":9007199254740993}]}|}, "q[b]=2.5&q[c][0][d]=9007199254740992", None)]);

  test "prepare_body.under_deep_object_the_files_of_a_list_are_named_in_brackets" (fun () ->
      let one = ("q", Sdk_binary.bytes "hi") in
      List.iter (fun kind ->
          let name at = if kind = "form" then escurl_s at ^ "=" else "name=\"" ^ at ^ "\"" in
          let times body at =
            let part = name at in
            (String.length body - String.length (str_replace_all body part "")) / String.length part in
          let sent files list = bracket_body ~files kind [("binary", Bool true); ("list", Bool list)] Noval in
          if sent [one] false <> "body_codec_missing" then begin
            check_int kind (times (sent [one] false) "q") 1;
            check_int kind (times (sent [one; one] false) "q[]") 2;
            check_int kind (times (sent [one] true) "q[]") 1
          end) ["form"; "multipart"]);

  test "prepare_headers.a_header_goes_out_as_text_whatever_the_call_gives" (fun () ->
      let cl = client () in
      let sent call =
        let ctx = mk_ctx cl "load" in
        let tags = jo [("name", Str "tags"); ("orig", Str "X-Tags"); ("kind", Str "header")] in
        ctx.c_point <- jo [("args", jo [("header", ja [tags])])];
        ctx.c_reqmatch <- jo [("tags", ja [Str "a"; Num 1.0])];
        ctx.c_ctrl.ctrl_headers <- jo call;
        cl.cl_utility.u_prepare_headers ctx in
      List.iter (fun (given, text) -> check text (veq (getp (sent [("X-A", given)]) "X-A") (Str text)))
        [(Num 5.0, "5"); (Num 2.5, "2.5"); (Bool false, "false"); (ja [Str "a"; Num 1.0], "a,1");
         (jo [("a", Num 1.0)], "a,1")];
      let out = sent [("Cookie", ja [Str "a=1"; Str "b=2"])] in
      check "cookies" (veq (getp out "Cookie") (Str "a=1; b=2"));
      check "a declared header" (veq (getp out "x-tags") (Str "a,1")));

  test "json_read.surrogates" (fun () ->
      match Sdk_json.json_read {|"\ud83d\ude00 \ud83d \ude00 \ud83d\u0041 \u00e9\u2603"|} with
      | Str s -> check_str "a pair is one character, a lone half U+FFFD" s
                   "\u{1F600} \u{FFFD} \u{FFFD} \u{FFFD}A \u{E9}\u{2603}"
      | _ -> failwith "not a string");

  test "done.returns_resdata_on_success" (fun () ->
      let cl = client () in
      let ctx = mk_ctx cl "load" in
      ctx.c_result <- Some (new_result (jo [("ok", Bool true); ("resdata", Num 42.)]));
      check_vnum "resdata" (cl.cl_utility.u_done ctx) 42.);

  test "done.raises_when_not_ok" (fun () ->
      let cl = client () in
      let ctx = mk_ctx cl "load" in
      ctx.c_result <- Some (new_result (jo [("ok", Bool false)]));
      (try ignore (cl.cl_utility.u_done ctx); failwith "expected raise"
       with Sdk_error_exc _ -> ()));

  test "make_error.returns_resdata_when_throw_disabled" (fun () ->
      let cl = client () in
      let ctx = mk_ctx cl "load" ~ctrl:(jo [("throw_err", Bool false)]) in
      ctx.c_result <- Some (new_result (jo [("ok", Bool false); ("resdata", Str "fallback")]));
      check_vstr "fallback" (cl.cl_utility.u_make_error ctx None) "fallback");

  test "make_error.records_explain" (fun () ->
      let cl = client () in
      let ctx = mk_ctx cl "load" ~ctrl:(jo [("throw_err", Bool false); ("explain", empty_map ())]) in
      ctx.c_result <- Some (new_result (jo [("ok", Bool false)]));
      ignore (cl.cl_utility.u_make_error ctx None);
      check "explain.err" (not (is_nullish (getp ctx.c_ctrl.ctrl_explain "err"))));

  test "feature_add.appends_in_order" (fun () ->
      let cl = client () in
      let ctx = mk_ctx cl "load" in
      let start = List.map (fun f -> f.f_name) cl.cl_features in
      let named n = let f = Sdk_features.base_feature () in f.f_name <- n; f in
      cl.cl_utility.u_feature_add ctx (named "aaa");
      cl.cl_utility.u_feature_add ctx (named "zzz");
      check "order" (List.map (fun f -> f.f_name) cl.cl_features = start @ ["aaa"; "zzz"]));

  test "feature_add.ordering" (fun () ->
      let cl = client () in
      let ctx = mk_ctx cl "load" in
      cl.cl_features <- [];
      let named ?(opts = Noval) n = let f = Sdk_features.base_feature () in f.f_name <- n; f.f_options <- opts; f in
      let names () = List.map (fun f -> f.f_name) cl.cl_features in
      cl.cl_utility.u_feature_add ctx (named "a");
      cl.cl_utility.u_feature_add ctx (named "b");
      check "ab" (names () = ["a"; "b"]);
      cl.cl_utility.u_feature_add ctx (named ~opts:(jo [("__before__", Str "b")]) "z1");
      check "before" (names () = ["a"; "z1"; "b"]);
      cl.cl_utility.u_feature_add ctx (named ~opts:(jo [("__after__", Str "a")]) "z2");
      check "after" (names () = ["a"; "z2"; "z1"; "b"]);
      cl.cl_utility.u_feature_add ctx (named ~opts:(jo [("__replace__", Str "z1")]) "z3");
      check "replace" (names () = ["a"; "z2"; "z3"; "b"]);
      cl.cl_utility.u_feature_add ctx (named ~opts:(jo [("__before__", Str "missing")]) "z4");
      check "append_on_miss" (names () = ["a"; "z2"; "z3"; "b"; "z4"]));

  test "feature.transport_wrapping_order" (fun () ->
      let cl = client () in
      let ctx = match cl.cl_rootctx with Some c -> c | None -> assert false in
      let u = cl.cl_utility in
      let order = ref [] in
      u.u_fetcher <- (fun _ _ _ -> order := !order @ ["server"]; (jo [("status", Num 200.); ("statusText", Str "OK")], None));
      let wrap tag = let inner = u.u_fetcher in u.u_fetcher <- (fun c url fd -> order := !order @ [tag]; inner c url fd) in
      wrap "first"; wrap "second";
      ignore (u.u_fetcher ctx "http://h/a" (jo [("method", Str "GET"); ("headers", empty_map ())]));
      check "order" (!order = ["second"; "first"; "server"]));

  (* Where this SDK's prepare_auth puts the credential. The API's own scheme
   * decides the container and the name, so the cases read them from a probe
   * run instead of assuming the authorization header. The probe answers
   * (query, name, value, pair), where `pair` is the `<scheme>=` lead-in of a
   * cookie credential, which rides the header bag under "cookie". None is a
   * public API. *)
  let auth_opts prefix = jo [("prefix", Str prefix)] in
  let auth_bags () = new_spec (jo [("headers", empty_map ()); ("query", empty_map ())]) in
  let auth_bag (sp : spec) (query : bool) = if query then sp.sp_query else sp.sp_headers in
  let auth_run (opts : value) (sp : spec) =
    let cl = client () in
    let ctx = own_options (mk_ctx cl "load") opts in
    ctx.c_spec <- Some sp;
    ignore (cl.cl_utility.u_prepare_auth ctx) in
  let cookie_pair (v : value) =
    match v with
    | Str t ->
      (match String.index_opt t '=' with
       | Some i -> 0 < i && not (String.contains t ';')
                   && "K" = String.sub t (i + 1) (String.length t - i - 1)
       | None -> false)
    | _ -> false in
  let auth_probe (opts : value) =
    let sp = auth_bags () in
    auth_run opts sp;
    let first query =
      match auth_bag sp query with Map { entries = (k, v) :: _ } -> Some (k, v) | _ -> None in
    match first false, first true with
    | Some (k, (Str t as v)), _ when "cookie" = k && cookie_pair v ->
      Some (false, k, v, String.sub t 0 (String.length t - 1))
    | Some (k, v), _ -> Some (false, k, v, "")
    | None, Some (k, v) -> Some (true, k, v, "")
    | None, None -> None in
  (* A first set of several schemes places each where the API declares it, and
   * takes no auth.prefix. *)
  let several = match sets () with
    | first :: _ when List.length (schemes_of first) > 1 ->
      Some "the first set of this SDK sends several schemes, each placed where the API declares it"
    | _ -> None in
  (match several with Some why -> print_endline ("SKIP pipeline prepare_auth: " ^ why) | None -> ());
  let auth_test name f = if Option.is_none several then test name f in
  let cred = if Option.is_some several then None
    else auth_probe (bound ~key:"K" (jo [("auth", auth_opts "Bearer")])) in

  (* The first scheme decides what goes out: a key or a token as it is, HTTP
   * Basic the user and password joined and base64-encoded (RFC 7617). *)
  let first_scheme = match getp (Sdk_config.make_config ()) "schemes" with
    | List { contents = s :: _ } -> s | _ -> Noval in
  let basic = getp first_scheme "kind" = Str "basic" in
  let sent key = if basic then base64_encode (key ^ ":") else key in

  (* Runs prepare_auth over fresh bags, seeding the credential's slot first
   * when there is a seed, and returns what is left there. *)
  let auth_placed (opts : value) (seed : string option) : value =
    match cred with
    | None -> Noval
    | Some (query, name, _, pair) ->
      let sp = auth_bags () in
      (match seed with Some s -> setp (auth_bag sp query) name (Str (pair ^ s)) | None -> ());
      auth_run opts sp;
      getp (auth_bag sp query) name in

  (* Without this every case below could pass on the public-API path. *)
  (* Every credential the scheme takes, a Basic password included, so
   * something lands unless the API is public. *)
  auth_test "prepare_auth.probe_finds_the_credential" (fun () ->
      let any = auth_probe (bound ~key:"K" ~pass:"S" (jo [("auth", auth_opts "Bearer")])) in
      check "probe" (Option.is_none cred = Option.is_none any);
      (* A primary scheme that places a credential leaves no public-API path. *)
      if List.mem (getp first_scheme "kind") [Str "apikey"; Str "bearer"; Str "basic"] then
        check "the probe finds the primary scheme's credential" (Option.is_some cred));

  auth_test "prepare_auth.credential_placed_where_this_api_puts_it" (fun () ->
      match cred with
      | None ->
        check "public API" (is_noval (auth_placed (bound ~key:"K" (jo [("auth", auth_opts "Bearer")])) None))
      | Some (_, _, v, pair) when "" <> pair -> check "cookie pair" (cookie_pair v)
      (* A query parameter has nowhere to put a scheme name. *)
      | Some (query, _, v, _) -> check_vstr "placed" v (if query then "K" else "Bearer " ^ sent "K"));

  auth_test "prepare_auth.raw_credential" (fun () ->
      let got = auth_placed (bound ~key:"K" (jo [("auth", auth_opts "")])) None in
      match cred with
      | None -> check "public API" (is_noval got)
      | Some (_, _, _, pair) -> check_vstr "raw" got (pair ^ sent "K"));

  (* Where no credential is placed, what holds the scheme's name is the caller's and goes out. *)
  let none_placed opts =
    let left = auth_placed opts (Some "stale") in
    match cred with
    | Some (_, _, _, pair) -> check_vstr "the caller's" left (pair ^ "stale")
    | None -> check "public API" (is_noval left) in

  auth_test "prepare_auth.empty_credential_places_none" (fun () ->
      none_placed (bound ~key:"" (jo [("auth", auth_opts "Bearer")])));

  auth_test "prepare_auth.auth_off_places_no_credential" (fun () ->
      none_placed (bound ~key:"K" (jo [("auth", auth_off ())])));

  auth_test "prepare_auth.missing_credential_places_none" (fun () ->
      none_placed (jo [("auth", auth_opts "Bearer")]));

  (* A header's name has no case, the header that holds the cookies included; a
   * cookie's and a query parameter's name has one. A query argument gives way. *)
  auth_test "prepare_auth.replaces_the_callers_and_what_a_call_passes_stays" (fun () ->
      match cred with
      | None -> ()
      | Some (query, held, _, pair) ->
        let cookie = "" <> pair in
        let name = if cookie then String.sub pair 0 (String.length pair - 1) else held in
        let upper = String.uppercase_ascii name in
        let other = if upper <> name then upper else String.lowercase_ascii name in
        let bag key own =
          if query then jo [("other", Str "1"); (other, Str "2"); (name, Str own)]
          else if cookie then jo [(key, Str ("other=1; " ^ other ^ "=2; " ^ name ^ "=" ^ own))]
          else jo [("x-other", Str "1"); (key, Str own)] in
        let seeded = bag (if cookie then "Cookie" else other) "stale" in
        let wanted = bag (if cookie then "cookie" else name) (sent "K") in
        let where = if query then "query" else if cookie then "cookie" else "header" in
        let arg = jo [("name", Str "own"); ("orig", Str name)] in
        List.iter (fun passes ->
            let cl = client () in
            let ctx = own_options (mk_ctx cl "load") (bound ~key:"K" (jo [("auth", auth_opts "")])) in
            let sp = auth_bags () in
            List.iter (fun (key, v) -> setp (auth_bag sp query) key v) (entries_of seeded);
            ctx.c_spec <- Some sp;
            ctx.c_point <- jo [("args", jo [(where, ja [arg])])];
            ctx.c_reqmatch <- (if passes then jo [("own", Str "stale")] else empty_map ());
            ignore (cl.cl_utility.u_prepare_auth ctx);
            let got = auth_bag sp query in
            check ((if passes then "what the call passes stays: " else "the credential replaces the caller's: ")
                   ^ stringify got) (veq got (if passes && not query then seeded else wanted)))
          [false; true]);

  (* HTTP Basic joins the user with a password, which may be empty (RFC 7617). *)
  auth_test "prepare_auth.basic_blank_password" (fun () ->
      match cred with
      | Some (false, _, _, "") when basic ->
        let auth = jo [("prefix", Str "Basic")] in
        let placed ?pass key seed = auth_placed (bound ~key ?pass (jo [("auth", auth)])) seed in
        check_vstr "user and password" (placed ~pass:"S" "K" None) ("Basic " ^ base64_encode "K:S");
        check_vstr "user alone" (placed "K" None) ("Basic " ^ base64_encode "K:");
        check_vstr "blank password" (placed ~pass:"" "K" None) ("Basic " ^ base64_encode "K:");
        check_vstr "no user" (placed ~pass:"S" "" (Some "stale")) "stale"
      | _ -> check "a Basic SDK's probe finds its credential in the header" (not basic));

  (* Each scheme a set sends alone, placing a credential, reads it from the
   * options its slots bind: a key or a token as it is, a Basic user and
   * password encoded as a pair. Auth off sends none. *)
  test "prepare_auth.each_scheme_sends_what_its_slots_bind" (fun () ->
      let where auth = match getp auth "in" with Str s when s <> "" -> s | _ -> "header" in
      let placed opts =
        let cl = Sdk_client.test_with Noval (at_path opts) in
        let ctx = mk_ctx cl "load" in
        let sp = auth_bags () in
        ctx.c_spec <- Some sp;
        ignore (cl.cl_utility.u_prepare_auth ctx);
        let first bag = match bag with Map { entries = (_, v) :: _ } -> Some v | _ -> None in
        match first sp.sp_headers with Some v -> Some v | None -> first sp.sp_query in
      let checked = ref 0 in
      List.iter (fun set ->
          match schemes_of set with
          | [scheme] when List.mem (getp scheme "kind") [Str "apikey"; Str "bearer"; Str "basic"] ->
            let kind = match getp scheme "kind" with Str k -> k | _ -> "" in
            let label = "the " ^ kind ^ " scheme " ^ (match getp scheme "name" with Str n -> n | _ -> "") in
            let auth = getp scheme "auth" in
            let opts = bound ~key:"BOUND01" ~pass:"PASS01" (jo [("auth", jo [("scheme", getp set "name")])]) in
            let raw = if kind = "basic" then base64_encode "BOUND01:PASS01" else "BOUND01" in
            let text key = match getp auth key with Str s -> s | _ -> "" in
            let want = match where auth with
              | "query" -> raw
              | "cookie" -> text "name" ^ "=" ^ raw
              | _ -> if "" = text "prefix" then raw else text "prefix" ^ " " ^ raw in
            (match placed opts with
             | Some v -> check_vstr label v want
             | None -> failwith (label ^ " placed nothing"));
            let off = clone opts in
            place off (id_home "auth.active") (Bool false);
            check (label ^ " placed a credential with auth off") (Option.is_none (placed off));
            Printf.printf "credential: %s through %s, none with auth off\n" kind
              (String.concat ", " (slot_ids scheme));
            incr checked
          | _ -> ()) (sets ());
      Printf.printf "prepare_auth: %d scheme(s) send what their slots bind\n" !checked);

  test "result_headers.no_headers_empty_map" (fun () ->
      let cl = client () in
      let ctx = mk_ctx cl "load" in
      ctx.c_response <- Some (new_response (jo [("status", Num 200.)]));
      ctx.c_result <- Some (new_result (empty_map ()));
      cl.cl_utility.u_result_headers ctx;
      check "empty" (size (match ctx.c_result with Some r -> r.rt_headers | None -> Noval) = 0));

  test "result_body.skips_null_body" (fun () ->
      let cl = client () in
      let ctx = mk_ctx cl "load" in
      ctx.c_response <- Some (new_response (jo [("status", Num 200.); ("body", Null);
                                                ("json", json_thunk (jo [("a", Num 1.)]))]));
      ctx.c_result <- Some (new_result (empty_map ()));
      cl.cl_utility.u_result_body ctx;
      check "body none" (is_noval (match ctx.c_result with Some r -> r.rt_body | None -> Noval)));
  test "result_body.reads_a_file_points_json_error_past_a_byte_order_mark" (fun () ->
      let cl = client () in
      let ctx = mk_ctx cl "load" in
      ctx.c_point <- jo [("response", jo [("kind", Str "raw"); ("binary", Bool true)])];
      ctx.c_response <- Some (new_response (jo [("status", Num 422.);
                                                ("body", Str "\xEF\xBB\xBF{\"id\":\"e1\"}")]));
      ctx.c_result <- Some (new_result (jo [("status", Num 422.)]));
      cl.cl_utility.u_result_body ctx;
      check "the record of the error"
        (getp (match ctx.c_result with Some r -> r.rt_body | None -> Noval) "id" = Str "e1"));

  (* A transport may answer with its json alone, as the README's does. What an
   * operation and a raw request make of an answer, twice each, and the calls of
   * its json, without the cache and with it. *)
  let read = (true, "mock01", "") and none = (true, "", "") in
  let refused code = (false, "", code) in
  let unreadable = refused "response_json_invalid" and unread = refused "response_body_read"
  and failed = refused "request_status" in
  let parsing = Some (Parse_json_error "no json") and cut = Some End_of_file in
  let answers = [
    ("one that names no body", [], None, read, read, 4, 2);
    ("a null body", [("body", Null)], None, none, none, 0, 0);
    ("a 204", [("status", Num 204.)], None, none, none, 0, 0);
    ("no length", [("headers", jo [("Content-Length", Str "0")])], None, none, none, 0, 0);
    ("a json that raises", [], parsing, unreadable, unreadable, 4, 4);
    ("a body that is cut off", [], cut, unread, unread, 4, 4);
    ("an HTTP failure", [("status", Num 500.)], parsing, failed, failed, 4, 4);
    ("an HTTP failure that is cut off", [("status", Num 500.)], cut, failed, failed, 4, 4);
    ("an HTTP failure that names a body", [("status", Num 500.); ("body", Str "x")], parsing, failed, failed, 4, 4);
  ] in
  let read_answers (through : bool) =
    (* A project may start retry or the cache for every client. *)
    let feature = jo [("retry", jo [("active", Bool false)]);
                      ("cache", jo [("active", Bool through); ("ttl", Num 10000.)])] in
    List.iter (fun (name, more, raised, operation, direct, calls, cached) ->
        let count = ref 0 in
        let json = vfunc0 (fun () ->
            incr count;
            match raised with Some e -> raise e | None -> jo [("id", Str "mock01")]) in
        let fetch = vfunc0 (fun () ->
            jo ([("status", Num 200.); ("statusText", Str "OK"); ("headers", empty_map ()); ("json", json)] @ more)) in
        let cl = Sdk_client.make (at_path (jo [("base", Str "http://h"); ("auth", auth_off ()); ("feature", feature);
          ("system", jo [("fetch", fetch)])])) in
        let same label (ok, id, code) (wok, wid, wcode) =
          if (ok, id, code) <> (wok, wid, wcode) then
            failwith (Printf.sprintf "%s: %s gave %b %S %S" name label ok id code) in
        for _ = 1 to 2 do
          let ctx = mk_ctx cl "load" in
          ctx.c_spec <- Some (full_spec ());
          ignore (cl.cl_utility.u_make_request ctx);
          ignore (cl.cl_utility.u_make_response ctx);
          (match ctx.c_result with
           | Some result ->
             let code = match result.rt_err with Some e -> e.err_code | None -> "" in
             same "an operation" (result.rt_ok, vstring (getp result.rt_body "id"), code) operation
           | None -> failwith "no result");
          let res = Sdk_client.direct cl (jo [("path", Str "b")]) in
          same "direct" (is_true (getp res "ok"), vstring (getp (getp res "data") "id"),
                         vstring (getp (getp res "err") "code")) direct;
          let status = match List.assoc_opt "status" more with Some s -> to_int s | None -> 200 in
          check_int (name ^ ": the status direct gives") (to_int (getp res "status")) status
        done;
        check_int (name ^ ": calls of json") !count (if through then cached else calls)) answers in

  test "answer.read_by_its_json_unless_it_says_it_has_no_body" (fun () ->
      read_answers false);

  test "answer.reads_the_same_through_the_cache" (fun () ->
      if Harness.fh_present "cache" then
        read_answers true);

  test "test_mode.mock_offers_no_text" (fun () ->
      List.iter (fun cl ->
          let res = Sdk_client.direct cl (jo [("path", Str "/ping")]) in
          check "no text" (is_noval (getp res "text")))
        [Sdk_client.test ();
         (* A project may start retry for every client, whose next attempt would succeed. *)
         Sdk_client.test_with
           (jo [("net", jo [("fail", jo [("times", Num 1.); ("status", Num 503.)])])])
           (at_path (jo [("feature", jo [("retry", jo [("active", Bool false)])])]))]);

  test "direct.lets_go_of_a_body_it_does_not_read" (fun () ->
      let cl = client () in
      let released = ref 0 in
      let answer ?(json = true) status =
        jo ([("status", vint_of status); ("statusText", Str "OK"); ("headers", empty_map ());
             ("cancel", vfunc0 (fun () -> incr released; Noval))]
            @ (if json then [("json", json_thunk (jo [("ok", Bool true)]))] else [])) in
      let let_go reply =
        released := 0;
        cl.cl_utility.u_fetcher <- (fun c _ _ -> reply c);
        ignore (Sdk_client.direct cl (jo [("path", Str "/ping")]));
        !released in
      let beside = let_go (fun c -> (answer 500, Some (ctx_make_error c "boom" "boom"))) in
      let no_content = let_go (fun _ -> (answer 204, None)) in
      let no_json = let_go (fun _ -> (answer ~json:false 200, None)) in
      let null_body = let_go (fun _ -> let a = answer 200 in setp a "body" Null; (a, None)) in
      let read = let_go (fun _ -> (answer 200, None)) in
      check_str "let go"
        (Printf.sprintf "beside an error %d, 204 %d, no json %d, a null body %d, read %d"
           beside no_content no_json null_body read)
        "beside an error 1, 204 1, no json 1, a null body 1, read 0")

(* ---- a transform that is one path ---- *)

let path_record () : value =
  jo [("id", Str "item0"); ("list", lst [Num 1.; jo [("deep", Num 2.5)]]); ("none", Null)]

let path_change (data : value) : unit =
  (match getp data "list" with List { contents = [_; held] } -> setp held "deep" (Str "changed") | _ -> ());
  setp data "id" (Str "changed")

let check_same (label : string) (got : value) (want : value) : unit =
  check (label ^ ": got " ^ stringify got) (veq got want)

(* Gives each operation an endpoint of the test's own. Its hooks are the
 * test's alone, so no feature of the project takes a part. *)
let path_client ?(clean = true) ?(write = ref false) (seen : ctx option ref) (sent : value list ref) : sdk_client =
  let fetch = vfunc1 (function
      | List { contents = [_; fetchdef] } ->
        sent := !sent @ [getp fetchdef "body"];
        jo [("status", Num 200.); ("statusText", Str "OK"); ("headers", empty_map ());
            ("json", json_thunk (jo [("items", path_record ())]))]
      | _ -> Noval) in
  let cl = Sdk_client.make (at_path (jo [
      ("base", Str "http://path.test"); ("auth", auth_off ()); ("clean", jo [("active", Bool clean)]);
      ("feature", jo [("retry", auth_off ()); ("cache", auth_off ())]);
      ("system", jo [("fetch", fetch)])])) in
  let driver = Sdk_features.base_feature () in
  driver.f_hook <- (fun name ctx ->
      match name with
      | "PrePoint" ->
        let point = jo [
            ("method", Str (if ctx.c_op.op_name = "load" then "GET" else "POST")); ("parts", ja [Str "a"]);
            ("params", lst []); ("args", empty_map ());
            ("transform", jo [("req", Str "`reqdata`"); ("res", Str "`body.items`")])] in
        Hashtbl.replace ctx.c_out "point" (OPoint point);
        seen := Some ctx
      | "PreRequest" when !write ->
        (match ctx.c_spec with Some s -> path_change s.sp_body | None -> ())
      | _ -> ());
  cl.cl_features <- [driver];
  cl

(* The operation on the first entity that has it, if one does. *)
let path_run ?(ctrl = Noval) (cl : sdk_client) (opname : string) (arg : value) : entity_obj option =
  let entities = getp (Sdk_config.make_config ()) "entity" in
  let has ename =
    match getp (getp (getp (getp entities ename) "op") opname) "points" with
    | List { contents = _ :: _ } -> true
    | _ -> false in
  match List.find_opt has (List.sort compare (keysof entities)) with
  | None -> None
  | Some ename ->
    Option.map (fun ent ->
        match opname with
        | "create" -> ent.e_create arg ctrl
        | "update" -> ent.e_update arg ctrl
        | "patch" -> ent.e_patch arg ctrl
        | "remove" -> ent.e_remove arg ctrl
        | _ -> ent.e_load arg ctrl)
      (Sdk_client.entity cl ename Noval)

let () =
  test "one_path.an_entity_holds_the_record_itself_and_hands_out_copies" (fun () ->
      List.iter (fun opname ->
          let seen = ref None in
          match path_run (path_client seen (ref [])) opname (empty_map ()) with
          | None -> ()
          | Some ent ->
            path_change (ent.e_data_get ());
            check_same (opname ^ ", what data() gave changed") (ent.e_data_get ()) (path_record ());
            (match !seen with
             | Some { c_result = Some result; _ } -> path_change (getp result.rt_body "items")
             | _ -> failwith (opname ^ ": no result"));
            check_same (opname ^ ", the record of the answer changed") (getp (ent.e_data_get ()) "id") (Str "changed"))
        ["load"; "create"; "update"; "patch"; "remove"]);

  (* What a path that leads nowhere gives, and a stored null, is what transform gives. *)
  test "one_path.one_that_leads_nowhere_gives_nothing_and_a_map_is_shaped" (fun () ->
      List.iter (fun (form, want) ->
          let cl = client () in
          let ctx = mk_ctx cl "load" in
          ctx.c_spec <- Some (full_spec ());
          ctx.c_point <- jo [("transform", jo [("res", form)])];
          let result = new_result (jo [("ok", Bool true); ("body", jo [("items", path_record ())])]) in
          ctx.c_result <- Some result;
          ignore (cl.cl_utility.u_make_result ctx);
          check_same (stringify form) result.rt_resdata want;
          match form, result.rt_resdata, getp result.rt_body "items" with
          | Str _, Map got, Map held -> check "the record was copied" (got == held)
          | _ -> ())
        [(Str "`body.items`", path_record ()); (Str "`body.items.list.0`", Num 1.);
         (Str "`body.nope`", Noval); (Str "`body.items.none`", Noval);
         (jo [("name", Str "`body.items.id`")], jo [("name", Str "item0")])]);

  test "one_path.a_body_is_a_copy_which_a_hook_may_write_into" (fun () ->
      List.iter (fun opname ->
          let sent = ref [] and write = ref false and data = path_record () in
          let cl = path_client ~write (ref None) sent in
          match path_run cl opname data with
          | None -> ()
          | Some _ ->
            write := true;
            ignore (path_run cl opname data);
            check_same (opname ^ ", the data of the caller") data (path_record ());
            check_same (opname ^ ", the bodies") (lst !sent) (lst [
                Str "{\"id\":\"item0\",\"list\":[1,{\"deep\":2.5}],\"none\":null}";
                Str "{\"id\":\"changed\",\"list\":[1,{\"deep\":\"changed\"}],\"none\":null}"]))
        ["create"; "update"; "patch"]);

  test "one_path.an_explain_record_holds_data_of_its_own_with_clean_off_too" (fun () ->
      List.iter (fun clean ->
          let explain = empty_map () in
          let cl = path_client ~clean (ref None) (ref []) in
          match path_run ~ctrl:(jo [("explain", explain)]) cl "load" (empty_map ()) with
          | None -> ()
          | Some ent ->
            let shown = getp explain "result" in
            List.iter (fun data ->
                check_same "the explain record" data (path_record ());
                path_change data)
              [getp (getp shown "body") "items"; getp shown "resdata"];
            check_same "the explain record changed" (ent.e_data_get ()) (path_record ()))
        [true; false])

(* ---- event stream ---- *)

let event_type = "text/event-stream"
let event_text = "event: ping\ndata: {\"id\": \"e1\"}\n\ndata: [DONE]\n\n"

(* What a supplied fetch makes of this answer. *)
let event_answer ?(status = 200) ?(media = event_type) ?(json = Noval) (text : string) : value =
  jo [("status", vint_of status); ("statusText", Str (if status < 400 then "OK" else "ERR"));
      ("headers", jo [("content-type", Str media)]); ("json", json_thunk json); ("body", Str text);
      ("unreadable", Bool (is_noval json && text <> ""))]

(* The same body as a stream: how many chunks were read, and whether it was
 * let go. *)
let event_chunks (chunks : string list) : value * int ref * int ref =
  let left = ref chunks and read = ref 0 and released = ref 0 in
  let next () = match !left with
    | [] -> Noval
    | chunk :: rest -> left := rest; incr read; Str chunk in
  (jo [("status", Num 200.); ("statusText", Str "OK");
       ("headers", jo [("content-type", Str event_type)]); ("stream", vfunc0 next);
       ("cancel", vfunc0 (fun () -> incr released; Noval))],
   read, released)

let event_client (opts : value) (answer : value) : sdk_client =
  let given = match opts with Map _ -> clone opts | _ -> empty_map () in
  place given (id_home "base") (Str "http://events.test");
  place given "auth" (auth_off ());
  place given "system" (jo [("fetch", vfunc0 (fun () -> answer))]);
  Sdk_client.make (at_path given)

(* One operation through the pipeline's own steps, whose request is answered
 * so. *)
let event_call ?(opts = Noval) ?(ctrl = Noval) (opname : string) (answer : value) : ctx * result =
  let cl = event_client opts answer in
  let ctx = mk_ctx ~ctrl cl opname in
  ctx.c_op <- new_operation (jo [("name", Str opname)]);
  ctx.c_point <- jo [("response", jo [("kind", Str "json"); ("media", Str "application/json")]);
                     ("transform", jo [("res", Str "`body.item`")])];
  ctx.c_spec <- Some (full_spec ());
  let u = cl.cl_utility in
  ignore (u.u_make_request ctx);
  ignore (u.u_make_response ctx);
  match u.u_make_result ctx with
  | (Some result, None) -> (ctx, result)
  | _ -> failwith (opname ^ ": no result")

let event_record (text : string) : value = jo [("$body", Str text)]

let event_code (result : result) : string =
  match result.rt_err with Some e -> e.err_code | None -> "none"

let event_bound () : value = jo [("limit", jo [("buffer", Num 64.)])]

let check_event (label : string) (got : value) (want : value) : unit =
  check (label ^ ": got " ^ stringify got) (veq got want)

let () =
  test "event_stream.its_text_is_the_record_which_no_response_transform_reads" (fun () ->
      List.iter (fun opname ->
          let (_, result) = event_call opname (event_answer event_text) in
          check (opname ^ " ok") result.rt_ok;
          check_event (opname ^ " text") result.rt_text (Str event_text);
          check_event (opname ^ " record") result.rt_resdata (event_record event_text))
        ["load"; "create"; "update"; "patch"; "remove"]);

  test "event_stream.its_type_counts_in_any_case_and_with_parameters" (fun () ->
      List.iter (fun media ->
          let (_, result) = event_call "create" (event_answer ~media event_text) in
          check_event media result.rt_resdata (event_record event_text))
        [event_type ^ "; charset=utf-8"; "TEXT/Event-Stream"; event_type ^ ";x=y"]);

  test "event_stream.an_empty_one_is_an_empty_text_and_a_204_has_none" (fun () ->
      let (_, empty) = event_call "load" (event_answer "") in
      check "empty ok" empty.rt_ok;
      check_event "empty" empty.rt_resdata (event_record "");
      let (_, none) = event_call "load" (event_answer ~status:204 "") in
      check "204 ok" none.rt_ok;
      check "204 has no record" (is_nullish none.rt_resdata));

  (* A server may send plain JSON under this type, which has always given its
   * record. *)
  test "event_stream.a_body_that_is_one_json_value_is_its_record_not_a_text" (fun () ->
      let record = jo [("id", Str "e1")] in
      let (_, result) =
        event_call "load" (event_answer ~json:(jo [("item", record)]) "{\"item\": {\"id\": \"e1\"}}") in
      check_event "record" result.rt_resdata record);

  test "event_stream.a_stream_a_transport_hands_over_is_read_once_and_let_go_past_the_bound" (fun () ->
      let (two, _, released) = event_chunks ["data: one\n\n"; "data: two\n\n"] in
      let (_, result) = event_call "load" two in
      check_event "its chunks" result.rt_resdata (event_record "data: one\n\ndata: two\n\n");
      check_int "read to its end" !released 0;
      let (one, _, _) = event_chunks ["{\"item\": {\"id\":"; " \"e1\"}}"] in
      let (_, result) = event_call "load" one in
      check_event "one JSON value" result.rt_resdata (jo [("id", Str "e1")]);
      let (word, _, _) = event_chunks ["true: one\n\n"] in
      let (_, result) = event_call "load" word in
      check_event "a word JSON has" result.rt_resdata (event_record "true: one\n\n");
      let chunk = String.make 40 'x' in
      let (long, read, released) = event_chunks [chunk; chunk; chunk] in
      let (_, result) = event_call ~opts:(event_bound ()) "load" long in
      check_str "past the bound" (event_code result) "response_too_large";
      check_int "read no further" !read 2;
      check_int "let go" !released 1);

  test "event_stream.one_whose_read_fails_is_a_failed_read_or_a_cancelled_call" (fun () ->
      List.iter (fun (cancel, code) ->
          let cancelled = ref false in
          let answer =
            jo [("status", Num 200.); ("headers", jo [("content-type", Str event_type)]);
                ("stream", vfunc0 (fun () -> cancelled := cancel; raise End_of_file))] in
          let ctrl = jo [("signal", vfunc0 (fun () -> Bool !cancelled))] in
          let (_, result) = event_call ~ctrl "load" answer in
          check (code ^ " failed") (not result.rt_ok);
          check_str code (event_code result) code)
        [(false, "response_body_read"); (true, "request_aborted")]);

  test "event_stream.a_json_that_fails_leaves_the_text_only_where_it_failed_at_the_text" (fun () ->
      List.iter (fun (raised, code) ->
          let answer =
            jo [("status", Num 200.); ("headers", jo [("content-type", Str event_type)]);
                ("json", vfunc0 (fun () -> raise raised)); ("body", Str event_text)] in
          let (_, result) = event_call "load" answer in
          check_str code (event_code result) code;
          check_event code result.rt_resdata (if code = "none" then event_record event_text else Noval))
        [(Parse_json_error "no json", "none"); (End_of_file, "response_body_read");
         (Sdk_error_exc (mk_error "boom" "boom"), "boom")]);

  test "event_stream.a_list_another_type_and_a_failed_status_keep_their_errors" (fun () ->
      List.iter (fun (opname, status, media, code) ->
          let (_, result) = event_call opname (event_answer ~status ~media event_text) in
          check (media ^ " failed") (not result.rt_ok);
          check_str media (event_code result) code;
          let said = match result.rt_err with Some e -> e.err_msg | None -> "" in
          check said (substr_contains said "body: event: ping"))
        [("list", 200, event_type, "response_content_type");
         ("load", 200, "text/html", "response_content_type");
         ("load", 200, "text/plain", "response_content_type");
         ("load", 401, event_type, "request_status")]);

  test "event_stream.it_is_held_to_limit_buffer" (fun () ->
      let text = String.make 64 'x' in
      let (_, kept) = event_call ~opts:(event_bound ()) "load" (event_answer text) in
      check_event "at the bound" kept.rt_resdata (event_record text);
      let (_, refused) = event_call ~opts:(event_bound ()) "load" (event_answer (text ^ "x")) in
      check_str "past it" (event_code refused) "response_too_large");

  test "event_stream.a_cleaned_copy_masks_a_secret_in_it_and_calls_it_no_file" (fun () ->
      let secret = "PIPELINE-STREAM-a1b2c3d4e5f6" in
      let opts = jo [("clean", jo [("values", lst [Str secret]); ("mask", Str "[redacted]")])] in
      let (ctx, result) = event_call ~opts "load" (event_answer ("data: " ^ secret ^ "\n\n")) in
      check_event "the copy" ((cu ctx).u_clean ctx result.rt_body) (event_record "data: [redacted]\n\n"));

  test "raw_request.takes_a_query_as_text_and_refuses_an_argument_without_names" (fun () ->
      let client = event_client Noval (event_answer "") in
      (* The query of the URL a raw request asks, or the code that refuses it. *)
      let asked args =
        match Sdk_client.prepare client args with
        | def ->
          let url = vstring (getp def "url") in
          let at = Option.value ~default:0 (String.index_opt url '?') in
          String.sub url at (String.length url - at)
        | exception Sdk_error_exc err -> err.err_code in
      let with_arg name v = asked (jo [("path", Str "x?z=0#end"); (name, v)]) in
      List.iter (fun (text, query) -> check_str text (with_arg "query" (Str text)) query)
        [("q=1", "?z=0&q=1#end"); ("?q=1", "?z=0&q=1#end"); ("", "?z=0#end")];
      List.iter (fun name ->
          check_str name (with_arg name Null) "?z=0#end";
          check_str name (with_arg name (lst [Str "a"])) "request_args_invalid";
          check_str name (with_arg name (Num 5.)) "request_args_invalid")
        ["headers"; "query"; "params"];
      check_str "a text in place of the arguments" (asked (Str "x")) "request_args_invalid";
      let res = Sdk_client.direct client (jo [("path", Str "x"); ("headers", Str "X-A: 1")]) in
      check_str "direct" (vstring (getp (getp res "err") "code")) "request_args_invalid");

  (* A double holds 2**53 and the number after it as one. *)
  test "raw_request.a_number_goes_out_as_javascript_writes_it" (fun () ->
      let client = event_client Noval (event_answer "") in
      List.iter (fun (n, text) ->
          let sent = escurl_s text in
          let def = Sdk_client.prepare client
              (jo [("path", Str "x/{id}"); ("params", jo [("id", Num n)]);
                   ("query", jo [("q", lst [Num n; Num 1.])]); ("headers", jo [("X-A", Num n)])]) in
          let url = vstring (getp def "url") in
          check url (String.ends_with ~suffix:("/x/" ^ sent ^ "?q=" ^ sent ^ "&q=1") url);
          check_event "header" (getp (getp def "headers") "X-A") (Str text);
          let ctx = mk_ctx client "load" in
          let sid = jo [("name", Str "sid"); ("orig", Str "sid"); ("kind", Str "cookie")] in
          ctx.c_point <- jo [("args", jo [("cookie", lst [sid])])];
          ctx.c_reqmatch <- jo [("sid", Num n)];
          check_event "cookie" (getp (client.cl_utility.u_prepare_headers ctx) "cookie") (Str ("sid=" ^ sent));
          check_str "form" (Sdk_binary.item_text (Num n)) text)
        [(12345678.9, "12345678.9"); (0.0005, "0.0005"); (0.00005, "0.00005"); (0.000001, "0.000001");
         (0.0000005, "5e-7"); (-0.0000000015, "-1.5e-9"); (1767225600.123456, "1767225600.123456");
         (0.1 +. 0.2, "0.30000000000000004"); (2.0, "2"); (-0.0, "0"); (1e20, "100000000000000000000");
         (123456789012345683968.0, "123456789012345680000"); (1e21, "1e+21"); (1.5e300, "1.5e+300");
         (9007199254740992.0, "9007199254740992"); (2.98023223876953125e-8, "2.9802322387695312e-8")]);

  test "clean.a_number_that_is_a_credential_is_a_secret_in_each_of_its_texts" (fun () ->
      let ctx = mk_ctx (client ()) "load" in
      ctx.c_cleancfg <- make_clean_config (jo [("keys", lst [Str "apikey"])]);
      Sdk_clean.clean_add_sensitive ctx (jo [("apikey", Num 0.00005)]);
      List.iter (fun text ->
          check_event text ((cu ctx).u_clean ctx (Str ("q=" ^ text))) (Str "q=[redacted]"))
        [stringify (Num 0.00005); "0.00005"]);

  test "event_stream.direct_answers_its_text_as_the_data" (fun () ->
      let answered answer =
        Sdk_client.direct (event_client Noval answer)
          (jo [("method", Str "POST"); ("path", Str "/thing"); ("body", jo [("stream", Bool true)])]) in
      List.iter (fun text ->
          let res = answered (event_answer ~media:(event_type ^ "; charset=utf-8") text) in
          check_event "ok" (getp res "ok") (Bool true);
          check_event "data" (getp res "data") (Str text);
          check_event "text" (getp res "text") (Str text);
          check "no error" (is_noval (getp res "err")))
        [event_text; ""];
      let record = jo [("id", Str "e1")] in
      check_event "one JSON value"
        (getp (answered (event_answer ~json:record "{\"id\": \"e1\"}")) "data") record;
      List.iter (fun (status, media, said) ->
          let res = answered (event_answer ~status ~media event_text) in
          check_event media (getp res "ok") (Bool false);
          check_event media (getp (getp res "err") "status") (vint_of status);
          check said (substr_contains (stringify (getp res "err")) said))
        [(200, "text/html", "expected JSON, got text/html"); (401, event_type, "request: 401: ERR")]);

  test "graphql.a_failed_request_gives_the_code_of_the_kind_its_server_names" (fun () ->
      List.iter (fun (first, code, said) ->
          let json = jo [("errors", lst [first])] in
          let client = event_client Noval (event_answer ~media:"application/json" ~json "{}") in
          let res = Sdk_client.graphql client "query { a }" Noval Noval in
          check_event code (getp res "ok") (Bool false);
          check_event code (getp res "err")
            (jo [("code", Str code); ("message", Str ("ProjectNameSDK: graphql: " ^ said)); ("status", vint_of 200)]))
        [(jo [("type", Str "NOT_FOUND"); ("message", Str "No such thing")], "request_notfound", "No such thing");
         (jo [("extensions", jo [("code", Str "THROTTLED")]); ("message", Str "Too fast")],
          "request_ratelimit", "Too fast");
         (jo [("message", Str "No kind")], "request_graphql", "No kind")])

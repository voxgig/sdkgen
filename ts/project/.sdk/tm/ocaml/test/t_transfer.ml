(* What the other features learn about files: the test feature's byte store
 * at the mock transport, retry of a stream body, byte counts in metrics and
 * audit, and validate of a lifted binary field. Each block runs only where
 * its feature was generated. *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers
open Testutil

let has_feature_named name = (Sdk_config.make_feature name).f_name = name

(* ---- the byte store, at the mock transport ---- *)

let seed_content = "0123456789"

let store_client () =
  Sdk_client.test_with
    (jo [("entity", jo [("doc", jo [("d1", jo [("id", Str "d1"); ("title", Str "t")])])]);
         ("binary", jo [("doc", jo [("d1", jo [("file", jo [("data", Str seed_content);
                                                             ("type", Str "text/plain")])])])])])
    Noval

let params = jo [("params", ja [jo [("name", Str "id")]])]

let read_point = jo [("parts", ja [Str "doc"; Str "{id}"; Str "file"]); ("args", params);
                     ("select", jo [("$action", Str "file")]);
                     ("response", jo [("kind", Str "raw"); ("media", Str "text/plain"); ("binary", Bool true)])]

let write_point = jo [("parts", ja [Str "doc"; Str "{id}"; Str "file"]); ("args", params);
                      ("select", jo [("$action", Str "file")]);
                      ("body", jo [("kind", Str "raw"); ("media", Str "text/plain"); ("binary", Bool true)])]

let parts_point = jo [("parts", ja [Str "doc"]);
                      ("body", jo [("kind", Str "multipart");
                                   ("fields", ja [jo [("name", Str "file"); ("binary", Bool true)];
                                                  jo [("name", Str "title")]])])]

(* One request straight to the mock, as the pipeline would send it. *)
let at_mock ?(explain = Noval) (cl : sdk_client) opname point id headers body =
  let u = cl.cl_utility in
  let ids = match id with Some i -> jo [("id", Str i)] | None -> empty_map () in
  let ctx = u.u_make_context
      { (Sdk_runtime.default_ctxspec ()) with
        cs_opname = Some opname; cs_reqmatch = Some ids; cs_reqdata = Some (clone ids);
        cs_ctrl = Some (jo [("explain", explain)]) }
      cl.cl_rootctx in
  ctx.c_op <- { ctx.c_op with op_entity = "doc"; op_name = opname };
  ctx.c_point <- point;
  let fd = jo [("method", Str (if opname = "load" then "GET" else "PUT")); ("headers", jo headers)] in
  (match body with Noval -> () | b -> setp fd "body" b);
  match u.u_fetcher ctx "http://mock.test/doc" fd with
  | (res, None) -> res
  | (_, Some e) -> failwith ("mock: " ^ e.err_msg)

let status res = match getp res "status" with Num n -> int_of_float n | _ -> -1
let hdr res k = match getp (getp res "headers") k with Str s -> s | _ -> ""
let body res =
  match getp res "stream" with
  | Func _ as f ->
    let b = Buffer.create 64 in
    let rec go () = match call_vfn f Noval with Str c -> Buffer.add_string b c; go () | _ -> () in
    go (); Buffer.contents b
  | _ -> ""

let get ?(headers = []) cl = at_mock cl "load" read_point (Some "d1") headers Noval

let vstr r k = match getp r k with Str s -> s | _ -> ""

let contains hay needle =
  let n = String.length needle in
  let rec go i = i + n <= String.length hay && (String.sub hay i n = needle || go (i + 1)) in
  go 0

let () =
  if has_feature_named "test" then begin
    let sha = base64_encode (Sdk_sha2.digest "sha-256" seed_content) in
    test "store.get_whole" (fun () ->
        let r = get (store_client ()) in
        check_int "status" (status r) 200;
        check_str "body" (body r) seed_content;
        check_str "length" (hdr r "content-length") "10";
        check_str "ranges" (hdr r "accept-ranges") "bytes";
        check_int "etag" (String.length (hdr r "etag")) 34;
        check_str "digest" (hdr r "repr-digest") ("sha-256=:" ^ sha ^ ":"));
    List.iter (fun (range, st, want, cr) ->
        test ("store.range " ^ range) (fun () ->
            let r = get ~headers:[("range", Str range)] (store_client ()) in
            check_int "status" (status r) st;
            if want <> "" then check_str "body" (body r) want;
            if cr <> "" then check_str "content-range" (hdr r "content-range") cr))
      [("bytes=2-4", 206, "234", "bytes 2-4/10"); ("bytes=7-", 206, "789", "bytes 7-9/10");
       ("bytes=-3", 206, "789", "bytes 7-9/10"); ("bytes=8-20", 206, "89", "bytes 8-9/10");
       ("bytes=-20", 206, seed_content, "bytes 0-9/10"); ("bytes=10-", 416, "", "bytes */10");
       ("bytes=-0", 416, "", "bytes */10"); ("bytes=4-2", 200, seed_content, "");
       ("bytes=0-1,4-5", 200, seed_content, "")];
    test "store.conditions" (fun () ->
        let cl = store_client () in
        let etag = hdr (get cl) "etag" in
        let st h = status (get ~headers:h cl) in
        check_int "inm etag" (st [("if-none-match", Str etag)]) 304;
        check_int "inm weak list" (st [("if-none-match", Str ("\"other\", W/" ^ etag))]) 304;
        check_int "inm other" (st [("if-none-match", Str "\"other\"")]) 200;
        check_int "im other" (st [("if-match", Str "\"other\"")]) 412;
        check_int "im etag" (st [("if-match", Str etag)]) 200;
        check_int "im weak" (st [("if-match", Str ("W/" ^ etag))]) 412;
        check_int "if-range other" (st [("range", Str "bytes=0-0"); ("if-range", Str "\"other\"")]) 200;
        check_int "if-range etag" (st [("range", Str "bytes=0-0"); ("if-range", Str etag)]) 206);
    test "store.writes" (fun () ->
        let cl = store_client () in
        let etag = hdr (get cl) "etag" in
        let put h b = status (at_mock cl "update" write_point (Some "d1") h b) in
        check_int "im other" (put [("if-match", Str "\"other\"")] (Str "x")) 412;
        check_int "inm *" (put [("if-none-match", Str "*")] (Str "x")) 412;
        check_int "bad digest" (put [("repr-digest", Str "sha-256=:AAAA:")] (Str "x")) 400;
        check_int "png" (put [("content-type", Str "image/png"); ("if-match", Str etag)] (Str "\000\255\001")) 200;
        let r = get cl in
        check_str "bytes" (body r) "\000\255\001";
        check_str "type" (hdr r "content-type") "image/png";
        check "new etag" (hdr r "etag" <> etag);
        let q = ref ["a"; "bc"] in
        let reader = Func (fun _ _ _ _ -> match !q with [] -> Noval | c :: t -> q := t; Str c) in
        check_int "stream" (put [("repr-digest", Str ("sha-256=:" ^ base64_encode (Sdk_sha2.digest "sha-256" "abc") ^ ":"))] reader) 200;
        check_str "abc" (body (get cl)) "abc");
    test "store.missing" (fun () ->
        let cl = Sdk_client.test_with (jo [("entity", jo [("doc", jo [("d2", jo [("id", Str "d2")])])])]) Noval in
        check_int "never written" (status (at_mock cl "load" read_point (Some "d2") [] Noval)) 404;
        check_int "if-match *" (status (at_mock cl "load" read_point (Some "d2") [("if-match", Str "*")] Noval)) 404;
        check_int "no record" (status (at_mock cl "update" write_point (Some "zz") [] (Str "x"))) 404;
        let pulled = ref 0 in
        let reader = Func (fun _ _ _ _ -> incr pulled; Noval) in
        check_int "no record, a reader" (status (at_mock cl "update" write_point (Some "zz") [] reader)) 404;
        check_int "body pulled for no record" !pulled 0);
    test "store.multipart_and_unseeded_create" (fun () ->
        let cl = Sdk_client.test () in
        let mp = "--B\r\nContent-Disposition: form-data; name=\"file\"\r\nContent-Type: image/png\r\n\r\n\000PART\r\n" ^
                 "--B\r\nContent-Disposition: form-data; name=\"title\"\r\n\r\nT\r\n--B--\r\n" in
        let created = at_mock cl "create" parts_point None [("content-type", Str "multipart/form-data; boundary=B")] (Str mp) in
        check_int "create" (status created) 200;
        let id = match getp (call_json (getp created "json")) "id" with Str s -> s | _ -> "" in
        let r = at_mock cl "load" (jo [("parts", ja [Str "doc"; Str "{id}"; Str "file"]); ("args", params);
                                       ("select", jo [("$action", Str "file")]);
                                       ("response", jo [("kind", Str "raw"); ("binary", Bool true)])])
            (Some id) [] Noval in
        check_str "part" (body r) "\000PART";
        check_str "type" (hdr r "content-type") "image/png";
        let plain = jo [("parts", ja [Str "doc"; Str "{id}"]); ("args", params)] in
        check_int "unseeded load" (status (at_mock cl "load" plain (Some id) [] Noval)) 200);
    test "store.described_never_copied" (fun () ->
        let cl = store_client () in
        let explain = empty_map () in
        ignore (at_mock ~explain cl "load" read_point (Some "d1") [] Noval);
        let slot = getp (getp explain "test") "slot" in
        check "explain keys" (List.sort compare (keysof slot) = ["etag"; "size"; "type"]);
        let view = Sdk_features.test_slots cl in
        check "slots keys" (List.sort compare (keysof (getp (getp (getp view "doc") "d1") "file")) = ["etag"; "size"; "type"]);
        let text = jsonify view ^ jsonify explain in
        check "no content" (not (contains text seed_content)))
  end;

  (* ---- retry of a stream body ---- *)
  if has_feature_named "retry" then begin
    let scripted statuses =
      let calls = ref [] in
      let q = ref statuses in
      let fetch = Func (fun _ args _ _ ->
          let fd = getelem args (Num 1.) in
          calls := !calls @ [Sdk_features.body_bytes (getp fd "body")];
          let st = match !q with s :: t -> q := t; s | [] -> 200 in
          jo [("status", vint_of st); ("statusText", Str "X"); ("headers", empty_map ());
              ("json", json_thunk Noval)]) in
      (calls, fetch) in
    let client ?(also = []) fetch =
      Sdk_client.make (at_path (jo [("base", Str "http://retry.test"); ("auth", auth_off ()); ("system", jo [("fetch", fetch)]);
                                    ("feature", jo ([("retry", jo [("active", Bool true); ("count", Num 3.);
                                                                   ("delay", jo [("min", Num 0.)]); ("jitter", Bool false)])] @ also))])) in
    let stream () = let q = ref ["ab"; "c"] in Func (fun _ _ _ _ -> match !q with [] -> Noval | c :: t -> q := t; Str c) in
    let send cl meth ?(headers = []) ?reopen body =
      let ctx = cl.cl_utility.u_make_context (Sdk_runtime.default_ctxspec ()) cl.cl_rootctx in
      let fd = jo [("method", Str meth); ("headers", jo headers); ("body", body)] in
      (match reopen with Some r -> setp fd "reopen" r | None -> ());
      cl.cl_utility.u_fetcher ctx "http://retry.test/x" fd in
    let st (res, _) = match getp res "status" with Num n -> int_of_float n | _ -> -1 in
    test "retry.stream_reopened" (fun () ->
        let (calls, fetch) = scripted [503; 503; 200] in
        let reopened = ref 0 in
        let r = send (client fetch) "PUT" ~reopen:(Func (fun _ _ _ _ -> incr reopened; stream ())) (stream ()) in
        check_int "status" (st r) 200;
        check_int "reopen" !reopened 2;
        check "bodies" (!calls = ["abc"; "abc"; "abc"]));
    test "retry.stream_without_reopen_is_spent" (fun () ->
        let (calls, fetch) = scripted [503] in
        match send (client fetch) "PUT" (stream ()) with
        | (_, Some e) ->
          check_str "code" e.err_code "binary_source_spent";
          check "status" (contains e.err_msg "status 503");
          check "message" (contains e.err_msg "cannot be sent again");
          check_int "calls" (List.length !calls) 1
        | _ -> failwith "expected binary_source_spent");
    test "retry.post_stream_not_repeated" (fun () ->
        let (calls, fetch) = scripted [503] in
        let r = send (client fetch) "POST" ~reopen:(Func (fun _ _ _ _ -> stream ())) (stream ()) in
        check_int "status" (st r) 503; check_int "calls" (List.length !calls) 1);
    test "retry.post_stream_with_key" (fun () ->
        let (calls, fetch) = scripted [503; 200] in
        let r = send (client fetch) "POST" ~headers:[("Idempotency-Key", Str "k1")]
            ~reopen:(Func (fun _ _ _ _ -> stream ())) (stream ()) in
        check_int "status" (st r) 200; check_int "calls" (List.length !calls) 2);
    if has_feature_named "idempotency" then
      test "retry.post_stream_keyed_under_an_empty_header_option" (fun () ->
          let (calls, fetch) = scripted [503; 200] in
          let cl = client ~also:[("idempotency", jo [("header", Str "")])] fetch in
          let r = send cl "POST" ~headers:[("Idempotency-Key", Str "k1")]
              ~reopen:(Func (fun _ _ _ _ -> stream ())) (stream ()) in
          check_int "status" (st r) 200; check_int "calls" (List.length !calls) 2);
    test "retry.post_bytes_unchanged" (fun () ->
        let (calls, fetch) = scripted [503; 503; 200] in
        let r = send (client fetch) "POST" (Str "bytes") in
        check_int "status" (st r) 200; check_int "calls" (List.length !calls) 3);
    test "retry.download_failing_in_body_not_repeated" (fun () ->
        let calls = ref 0 in
        let fetch = Func (fun _ _ _ _ ->
            incr calls;
            let first = ref true in
            jo [("status", vint_of 200); ("headers", empty_map ()); ("json", json_thunk Noval);
                ("stream", Func (fun _ _ _ _ -> if !first then (first := false; Str "half") else failwith "the body broke"))]) in
        let cl = client fetch in
        let c = cl.cl_utility.u_make_context (Sdk_runtime.default_ctxspec ()) cl.cl_rootctx in
        let (res, _) = cl.cl_utility.u_fetcher c "http://retry.test/x"
            (jo [("method", Str "GET"); ("headers", empty_map ()); ("transfer", jo [("direction", Str "read")])]) in
        check_int "status" (match getp res "status" with Num n -> int_of_float n | _ -> -1) 200;
        check_int "calls" !calls 1;
        check "read fails" (match ignore (Sdk_features.body_bytes (getp res "stream")) with
            | () -> false | exception Failure _ -> true))
  end;

  (* ---- bytes moved, in metrics and audit ---- *)
  if has_feature_named "metrics" && has_feature_named "audit" then
    test "metrics_audit.bytes_moved" (fun () ->
        let cl = Sdk_client.test_with Noval
            (at_path (jo [("feature", jo [("metrics", jo [("active", Bool true)]); ("audit", jo [("active", Bool true)])])])) in
        let u = cl.cl_utility in
        let run opname transfer body =
          let ctx = u.u_make_context
              { (Sdk_runtime.default_ctxspec ()) with cs_opname = Some opname;
                                                     cs_ctrl = Some (match transfer with
                                                         | Some t -> jo [("transfer", t)] | None -> empty_map ()) }
              cl.cl_rootctx in
          ctx.c_op <- { ctx.c_op with op_entity = "episode"; op_name = opname };
          (match transfer with Some _ -> ctx.c_reqmatch <- jo [("$action", Str "audio")] | None -> ());
          let sp = Sdk_runtime.new_spec (empty_map ()) in
          sp.sp_body <- body; ctx.c_spec <- Some sp;
          ctx.c_result <- Some (Sdk_runtime.new_result (jo [("ok", Bool true); ("status", Num 200.)]));
          u.u_feature_hook ctx "PrePoint";
          u.u_feature_hook ctx "PreDone" in
        run "load" (Some (jo [("slot", Str "audio"); ("direction", Str "read"); ("count", Num 5.)])) Noval;
        run "load" (Some (jo [("slot", Str "audio"); ("direction", Str "read"); ("bytes", Str "abc")])) Noval;
        run "update" (Some (jo [("slot", Str "audio"); ("direction", Str "write")])) (Str "abcd");
        run "list" None Noval;
        let m = track_get cl "metrics" in
        check "total" (veq (getp (getp m "total") "bytes") (jo [("read", Num 8.); ("written", Num 4.)]));
        let ops = getp m "ops" in
        let opbytes k = getp (getp ops k) "bytes" in
        check "load" (List.exists (fun k -> veq (opbytes k) (jo [("read", Num 8.); ("written", Num 0.)])) (keysof ops));
        check "list keeps its shape" (List.exists (fun k -> contains k "list" && is_nullish (opbytes k)) (keysof ops));
        let records = match getp (track_get cl "audit") "records" with List r -> !r | _ -> [] in
        let row r = (vstr r "op", vstr r "slot", getp r "bytes") in
        let rows = List.map row records in
        check "audit" (List.map (fun (o, s, b) -> (o, s, (match b with Num n -> int_of_float n | _ -> -1))) rows
                       = [("load", "audio", 5); ("load", "audio", 3); ("update", "audio", 4); ("list", "", -1)]);
        check "nothing holds the bytes" (not (contains (jsonify m ^ jsonify (track_get cl "audit")) "abcd")))
  ;

  (* ---- validate of a lifted binary field ---- *)
  if has_feature_named "validate" then begin
    let spec = jo [(String.make 1 (Char.chr 96) ^ "$OPEN" ^ String.make 1 (Char.chr 96), Bool true);
                   ("title", Str "`$STRING`"); ("audio", Str "`$STRING`")] in
    let check_lifted lifted =
      let cl = Sdk_client.test () in
      let ctx = cl.cl_utility.u_make_context (Sdk_runtime.default_ctxspec ()) cl.cl_rootctx in
      ctx.c_sources <- Some lifted;
      let payload = jo [("title", Str "t")] in
      let (sp, errs) = Sdk_features.lifted_content ctx spec payload in
      let errs2 = empty_list () in
      (try ignore (validate ~inj:(IDef { (default_injdef ()) with d_errs = errs2 }) payload sp) with _ -> ());
      (errs @ (match errs2 with List r -> List.map stringify !r | _ -> []), payload) in
    let src = Sdk_binary.bytes "RIFF" in
    test "validate.source_passes" (fun () ->
        let (errs, payload) = check_lifted [("audio", LSource src)] in
        check ("errs: " ^ String.concat ";" errs) (errs = []);
        check "described" (not (contains (jsonify payload) "RIFF")));
    test "validate.list_passes" (fun () ->
        let (errs, _) = check_lifted [("audio", LSource src); ("audio", LValue (Str "bytes")); ("audio", LValue (Str "text"))] in
        check ("errs: " ^ String.concat ";" errs) (errs = []));
    test "validate.number_refused" (fun () ->
        let (errs, _) = check_lifted [("audio", LValue (Num 7.))] in
        check "content" (List.exists (fun e -> contains e "audio to be file content") errs));
    test "validate.required_still_required" (fun () ->
        let (errs, _) = check_lifted [] in
        check "required" (List.exists (fun e -> contains e "audio") errs));
    test "validate.action_held_to_its_own_route" (fun () ->
        let specs = Sdk_schema.entity_spec_value () in
        setp specs "validate_action" (jo [
            ("op", jo [("create", jo [("`$OPEN`", Bool true); ("title", Str "`$STRING`")])]);
            ("action", jo [("create", jo [("publish", jo [("title", Str "`$ANY`"); ("shelf", Str "`$STRING`")])])])]);
        let cl = Sdk_client.test () in
        let f = Sdk_config.make_feature "validate" in
        f.f_init (Option.get cl.cl_rootctx) (jo [("active", Bool true)]);
        List.iter (fun (action, given, lacks) ->
            let ctx = cl.cl_utility.u_make_context
                { (Sdk_runtime.default_ctxspec ()) with cs_opname = Some "create"; cs_reqdata = Some (jo [(given, Str "a")]) }
                cl.cl_rootctx in
            ctx.c_op <- { ctx.c_op with op_entity = "validate_action"; op_name = "create" };
            ctx.c_point <- (if action = "" then empty_map () else jo [("select", jo [("$action", Str action)])]);
            f.f_hook "PreSpec" ctx;
            let said = match Hashtbl.find_opt ctx.c_out "spec" with Some (OErr e) -> e.err_msg | _ -> "" in
            check (action ^ " given " ^ given ^ ": " ^ said)
              (if lacks = "" then said = "" else contains said ("field " ^ lacks)))
          [("publish", "shelf", ""); ("publish", "title", "shelf"); ("", "shelf", "title"); ("copy", "title", "")];
        ignore (delprop specs (Str "validate_action")));
    test "validate.source_outside_binary_refused_by_lift" (fun () ->
        let cl = Sdk_client.test () in
        let ctx = cl.cl_utility.u_make_context (Sdk_runtime.default_ctxspec ()) cl.cl_rootctx in
        ctx.c_point <- parts_point;
        ctx.c_given <- [("title", src)];
        check "refused" (match Sdk_binary.lift_sources ctx with
            | Some e -> e.err_code = "binary_source_refused" | None -> false))
  end

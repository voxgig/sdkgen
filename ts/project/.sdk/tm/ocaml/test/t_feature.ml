(* Behavioural + coverage tests for the enterprise features (mirrors the py
 * test_feature). Each block runs only when its feature is present, driving
 * the real generated feature class through the offline harness pipeline. *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers
open Harness
open Testutil

let vs_str v = match v with Str s -> s | _ -> ""
let track h name = track_get h.h_client name
let result_status (r : op_result) = match r.or_result with Some x -> x.rt_status | None -> -1
let err_code (r : op_result) = match r.or_error with Some e -> e.err_code | None -> "<none>"
let fd0 calls = getp (List.nth (List.rev calls) 0) "fetchdef"  (* not used; kept simple below *)
let _ = fd0

(* What a feature that lists its records on the client keeps of them: the
   records made, those kept, and its options. The default keeps a thousand. *)
let max_cases = [(3, 2, [("max", Num 2.)]); (3, 0, [("max", Num 0.)]); (1001, 1000, [])]

(* What the oldest record the feature still has says under a key. *)
let oldest records key = getp (getelem records (Num 0.)) key

let shown (data : value) : string = jsonify ~flags:(jo [("indent", Num 0.)]) data

(* Changes an answer where a later one would show it: at its top and below it. *)
let change (data : value) : unit =
  setp (getelem (getp data "list") (Num 1.)) "deep" (Str "changed");
  setp data "id" (Str "changed")

let quoted (size : int) : string = "\"" ^ String.make (size - 2) 'x' ^ "\""

let () =
  test "at_least_test_feature_present" (fun () -> check "test present" (has_feature "test"));

  (* ---------------- netsim ---------------- *)
  if fh_present "netsim" then begin
    test "netsim.keeps_the_last_max_records" (fun () ->
        List.iter (fun (records, kept, options) ->
            let h = make_client [("netsim", jo ([("errorTimes", Num 1.); ("failTimes", Num 2.)] @ options))] in
            for _ = 1 to records do ignore (op h ~op:"load" ()) done;
            let applied = getp (track h "netsim") "applied" in
            check_vnum "calls" (getp (track h "netsim") "calls") (float_of_int records);
            check_int "records" (size applied) kept;
            check "the oldest record" (veq (oldest applied "failStatus") (if kept > 0 then Num 503. else Noval)))
          max_cases);
    test "netsim.fixed_latency_then_delegate" (fun () ->
        let c = make_clock () in
        let h = make_client [("netsim", jo [("latency", Num 250.); ("sleep", clock_sleep_fn c)])] in
        let r = op h ~op:"load" ~ctrl:(jo [("explain", empty_map ())]) () in
        check "ok" r.or_ok; check "clock" (clock_now c = 250.);
        check_vnum "calls" (getp (track h "netsim") "calls") 1.);
    test "netsim.ranged_latency" (fun () ->
        let c = make_clock () in
        let h = make_client [("netsim", jo [("latency", jo [("min", Num 100.); ("max", Num 300.)]); ("seed", Num 7.); ("sleep", clock_sleep_fn c)])] in
        ignore (op h ~op:"load" ()); check "range" (clock_now c >= 100. && clock_now c < 300.));
    test "netsim.equal_min_max" (fun () ->
        let c = make_clock () in
        let h = make_client [("netsim", jo [("latency", jo [("min", Num 50.); ("max", Num 50.)]); ("sleep", clock_sleep_fn c)])] in
        ignore (op h ~op:"load" ()); check "exact" (clock_now c = 50.));
    test "netsim.fail_times_retryable" (fun () ->
        let h = make_client [("netsim", jo [("failTimes", Num 2.); ("failStatus", Num 503.)])] in
        check_int "s1" (result_status (op h ~op:"load" ())) 503;
        check_int "s2" (result_status (op h ~op:"load" ())) 503;
        check "s3ok" (op h ~op:"load" ()).or_ok);
    test "netsim.fail_every" (fun () ->
        let h = make_client [("netsim", jo [("failEvery", Num 2.)])] in
        check "1ok" (op h ~op:"load" ()).or_ok;
        check "2fail" (not (op h ~op:"load" ()).or_ok);
        check "3ok" (op h ~op:"load" ()).or_ok);
    test "netsim.fail_rate_seed" (fun () ->
        let h = make_client [("netsim", jo [("failRate", Num 1.); ("seed", Num 5.)])] in
        check "fail" (not (op h ~op:"load" ()).or_ok));
    test "netsim.error_times" (fun () ->
        let h = make_client [("netsim", jo [("errorTimes", Num 1.)])] in
        check_str "code" (err_code (op h ~op:"load" ())) "netsim_conn");
    test "netsim.offline" (fun () ->
        let h = make_client [("netsim", jo [("offline", Bool true)])] in
        check_str "code" (err_code (op h ~op:"load" ())) "netsim_offline");
    test "netsim.rate_limit_times" (fun () ->
        let h = make_client [("netsim", jo [("rateLimitTimes", Num 1.); ("retryAfter", Num 3.)])] in
        let r = op h ~op:"load" () in
        check_int "429" (result_status r) 429;
        check_vstr "retry-after" (getp (match r.or_result with Some x -> x.rt_headers | None -> Noval) "retry-after") "3");
    test "netsim.inactive_no_wrap" (fun () ->
        let h = make_client [("netsim", jo [("active", Bool false)])] in
        check "ok" (op h ~op:"load" ()).or_ok;
        check "no track" (is_nullish (track h "netsim")));
    test "netsim.no_latency" (fun () ->
        let h = make_client [("netsim", empty_map ())] in check "ok" (op h ~op:"load" ()).or_ok);
    test "netsim.latency_waits_without_sleep" (fun () ->
        List.iter (fun (label, ctrl) ->
            let sent = ref 0. in
            let server _ _ _ = sent := Unix.gettimeofday (); (make_response 200 (jo [("ok", Bool true)]), None) in
            let h = make_client ~server [("netsim", jo [("latency", Num 30.)])] in
            let start = Unix.gettimeofday () in
            check "ok" (op h ~op:"load" ~ctrl ()).or_ok;
            let waited = (!sent -. start) *. 1000. in
            check (Printf.sprintf "sent %.1fms after the call %s, with 30ms of latency" waited label) (waited >= 30.))
          [("without a signal", Noval); ("with a signal", jo [("signal", vfunc0 (fun () -> Bool false))])]);

    (* Faults inside a body, around a server that answers `abcdefghij` in
       chunks of five, a 404 with a body, or a 200 with none. *)
    let body_server : server = fun _ url _ ->
      let ends p = let n = String.length p in String.length url >= n && String.sub url (String.length url - n) n = p in
      let chunks = ref ["abcde"; "fghij"] in
      let stream = Func (fun _ _ _ _ -> match !chunks with c :: t -> chunks := t; Str c | [] -> Noval) in
      if ends "/missing" then
        (jo [("status", vint_of 404); ("statusText", Str "Not Found"); ("headers", empty_map ());
             ("stream", stream)], None)
      else if ends "/empty" then
        (jo [("status", vint_of 200); ("statusText", Str "OK"); ("headers", empty_map ())], None)
      else (jo [("status", vint_of 200); ("statusText", Str "OK"); ("headers", empty_map ());
                ("stream", stream)], None) in
    let fetch ?(transfer = true) h path =
      let u = h.h_utility in
      let ctx = u.u_make_context (Sdk_runtime.default_ctxspec ()) (Some h.h_rootctx) in
      let fd = jo [("method", Str "GET"); ("headers", empty_map ())] in
      if transfer then setp fd "transfer" (jo [("slot", Str ""); ("direction", Str "read")]);
      match u.u_fetcher ctx ("http://api.test" ^ path) fd with
      | (res, None) -> res
      | (_, Some e) -> raise (Sdk_error_exc e) in
    (* What a reader of the answer gets, and the code it fails with. *)
    let read res =
      let b = Buffer.create 16 in
      let rec go () = match getp res "stream" with
        | Func _ as f -> (match call_vfn f Noval with Str c -> Buffer.add_string b c; go () | _ -> None)
        | _ -> None in
      match go () with
      | _ -> (Buffer.contents b, "")
      | exception Sdk_error_exc e -> (Buffer.contents b, e.err_code) in
    let faulty body = make_client ~server:body_server [("netsim", jo [("body", body)])] in
    test "netsim.body_cut" (fun () ->
        let h = faulty (jo [("cut", jo [("after", Num 4.); ("times", Num 1.)])]) in
        let res = fetch h "/f" in
        check_vnum "status" (getp res "status") 200.;
        let (got, code) = read res in
        check_str "cut" got "abcd"; check_str "code" code "netsim_cut";
        let (got, code) = read (fetch h "/f") in
        check_str "whole" got "abcdefghij"; check_str "no code" code "");
    test "netsim.body_corrupt" (fun () ->
        let h = faulty (jo [("corrupt", jo [("at", Num 6.); ("times", Num 2.)])]) in
        let flipped = "abcdef" ^ String.make 1 (Char.chr (Char.code 'g' lxor 0xff)) ^ "hij" in
        check_str "first" (fst (read (fetch h "/f"))) flipped;
        check_str "second" (fst (read (fetch h "/f"))) flipped;
        check_str "third" (fst (read (fetch h "/f"))) "abcdefghij");
    test "netsim.body_stall" (fun () ->
        let slept = ref [] in
        let h = make_client ~server:body_server
            [("netsim", jo [("sleep", Func (fun _ v _ _ -> (match v with Num n -> slept := !slept @ [n] | _ -> ()); Noval));
                            ("body", jo [("stall", jo [("after", Num 3.); ("ms", Num 250.)])])])] in
        check_str "whole" (fst (read (fetch h "/f"))) "abcdefghij";
        check "slept" (!slept = [250.]));
    test "netsim.body_stall_waits_without_sleep" (fun () ->
        let h = faulty (jo [("stall", jo [("after", Num 3.); ("ms", Num 20.)])]) in
        let start = Unix.gettimeofday () in
        check_str "whole" (fst (read (fetch h "/f"))) "abcdefghij";
        let waited = (Unix.gettimeofday () -. start) *. 1000. in
        check (Printf.sprintf "read in %.1fms, with a 20ms stall" waited) (waited >= 20.));
    test "netsim.body_untouched" (fun () ->
        let h = faulty (jo [("cut", jo [("after", Num 1.)])]) in
        let res = fetch h "/missing" in
        check_vnum "404" (getp res "status") 404.;
        check_str "404 body" (fst (read res)) "abcdefghij";
        check "no body" (is_nullish (getp (fetch h "/empty") "stream"));
        check_str "times unspent" (snd (read (fetch h "/f"))) "netsim_cut");
    test "netsim.H38_body_fault_touches_only_a_transfer" (fun () ->
        let faults = Sdk_binary.body_faults (jo [("cut", jo [("after", Num 2.); ("times", Num (-1.))])]) (fun _ -> ()) in
        let answer () = jo [("status", vint_of 200); ("headers", empty_map ()); ("body", Str "\001\002\003\004")] in
        let plain = answer () in
        check "no transfer" (faults (jo [("method", Str "POST"); ("headers", empty_map ())]) plain == plain);
        let moved = faults (jo [("transfer", jo [("slot", Str ""); ("direction", Str "read")])]) (answer ()) in
        let (got, code) = read moved in
        check_str "cut" got "\001\002"; check_str "code" code "netsim_cut";
        let again = answer () in
        check "times -1 counts as 1"
          (faults (jo [("transfer", jo [("slot", Str ""); ("direction", Str "read")])]) again == again))
  end;
  test "test.net_latency_waits_without_sleep" (fun () ->
      let cl = Sdk_client.test_with (jo [("net", jo [("latency", jo [("min", Num 30.); ("max", Num 30.)])])]) Noval in
      let start = Unix.gettimeofday () in
      let res = Sdk_client.direct cl (jo [("path", Str "/ping")]) in
      let waited = (Unix.gettimeofday () -. start) *. 1000. in
      check "answered" (not (is_nullish (getp res "status")));
      check (Printf.sprintf "answered in %.1fms, with 30ms of latency" waited) (waited >= 30.));

  (* ---------------- retry ---------------- *)
  if fh_present "retry" then begin
    test "retry.keeps_the_last_max_records" (fun () ->
        List.iter (fun (records, kept, options) ->
            let c = make_clock () in
            let (srv, _) = recording_server
                ~reply:(fun n _ -> (make_response (if n <= records then 503 else 200) (empty_map ()), None)) () in
            let h = make_client ~server:srv [
              ("retry", jo ([("retries", vint_of records); ("minDelay", Num 1.); ("factor", Num 1.);
                             ("jitter", Bool false); ("sleep", clock_sleep_fn c)] @ options)) ] in
            check "ok" (op h ~op:"load" ()).or_ok;
            let retries = getp (track h "retry") "retries" in
            check_vnum "attempts" (getp (track h "retry") "attempts") (float_of_int records);
            check_int "records" (size retries) kept;
            check "the oldest record" (veq (oldest retries "attempt") (if kept > 0 then Num 2. else Noval)))
          max_cases);
    test "retry.the_record_masks_a_secret_its_error_quotes" (fun () ->
        let secret = "sk-retry-secret-0123456789" in
        let quoting url = "no answer from " ^ url ^ "?key=" ^ secret in
        List.iter (fun (what, server) ->
            let cleancfg = Sdk_runtime.make_clean_config (empty_map ()) in
            let h = make_client ~server ~cleancfg [("retry", jo [("retries", Num 1.); ("minDelay", Num 0.)])] in
            h.h_utility.u_clean_add h.h_rootctx secret;
            ignore (op h ~op:"load" ());
            let kept = vs_str (oldest (getp (track h "retry") "retries") "error") in
            check (what ^ " reads " ^ kept)
              (substr_contains kept "?key=[redacted]" && not (substr_contains kept secret)))
          [("a returned error", (fun ctx url _ -> (Noval, Some (ctx_make_error ctx "boom" (quoting url)))));
           ("a raised one", (fun _ url _ -> failwith (quoting url)))]);
    test "retry.transient_then_succeeds" (fun () ->
        let c = make_clock () in
        let h = make_client [
          ("netsim", jo [("failTimes", Num 2.); ("failStatus", Num 503.)]);
          ("retry", jo [("retries", Num 3.); ("minDelay", Num 10.); ("jitter", Bool false); ("sleep", clock_sleep_fn c)]) ] in
        check "ok" (op h ~op:"load" ()).or_ok;
        check_vnum "attempts" (getp (track h "retry") "attempts") 2.);
    test "retry.gives_up" (fun () ->
        let c = make_clock () in
        let h = make_client [
          ("netsim", jo [("failTimes", Num 9.); ("failStatus", Num 500.)]);
          ("retry", jo [("retries", Num 2.); ("minDelay", Num 1.); ("jitter", Bool false); ("sleep", clock_sleep_fn c)]) ] in
        check_int "500" (result_status (op h ~op:"load" ())) 500);
    test "retry.no_retry_non_retryable" (fun () ->
        let (srv, calls) = recording_server ~reply:(fun _ _ -> (make_response 404 Noval, None)) () in
        let h = make_client ~server:srv [("retry", jo [("retries", Num 3.); ("minDelay", Num 0.)])] in
        ignore (op h ~op:"load" ()); check_int "calls" (List.length !calls) 1);
    test "retry.raised_then_reraises" (fun () ->
        let c = make_clock () in
        let state = ref 0 in
        let server _ _ _ = incr state; failwith "boom" in
        let h = make_client ~server [("retry", jo [("retries", Num 2.); ("minDelay", Num 1.); ("jitter", Bool false); ("sleep", clock_sleep_fn c)])] in
        let r = op h ~op:"load" () in check "ok false" (not r.or_ok); check_int "n" !state 3);
    test "retry.transport_error_result" (fun () ->
        let state = ref 0 in
        let server ctx _ _ = incr state; if !state < 2 then (Noval, Some (ctx_make_error ctx "conn" "connection lost")) else (make_response 200 (jo [("ok", Bool true)]), None) in
        let h = make_client ~server [("retry", jo [("retries", Num 3.); ("minDelay", Num 0.)])] in
        check "ok" (op h ~op:"load" ()).or_ok; check_int "n" !state 2);
    test "retry.a_refusal_of_the_sdks_own_is_not_repeated_a_failure_is" (fun () ->
        let once = "1 sent, 0 records, 0 ms" and thrice = "3 sent, 2 records, 3 ms" in
        List.iter (fun raised ->
            List.iter (fun (code, want) ->
                let c = make_clock () in
                let sent = ref 0 in
                let server ctx _ _ =
                  incr sent;
                  let failed = ctx_make_error ctx code "no answer" in
                  if raised then raise (Sdk_error_exc failed) else (Noval, Some failed) in
                let h = make_client ~server [("retry", jo [("retries", Num 2.); ("minDelay", Num 1.); ("jitter", Bool false); ("sleep", clock_sleep_fn c)])] in
                check "failed" (not (op h ~op:"load" ()).or_ok);
                let records = size (getp (track h "retry") "retries") in
                check_str code (Printf.sprintf "%d sent, %d records, %.0f ms" !sent records (clock_now c)) want)
              [("fetch_getonly_block", once); ("fetch_invalid", once); ("hmac_secret", once); ("request_aborted", once);
               ("timeout", thrice); ("netsim_conn", thrice); ("", thrice)])
          [true; false]);
    test "retry.a_client_with_no_transport_is_refused_once" (fun () ->
        let c = make_clock () in
        let cl = Sdk_client.make (at_path (jo [
            ("base", Str "http://127.0.0.1:9"); ("auth", auth_off ());
            ("feature", jo [("retry", jo [("active", Bool true); ("sleep", clock_sleep_fn c)])])])) in
        let def = jo [("method", Str "GET"); ("headers", empty_map ())] in
        match cl.cl_utility.u_fetcher (Option.get cl.cl_rootctx) "http://127.0.0.1:9/w" def with
        | (_, Some e) ->
          check_str "refused" (Printf.sprintf "%s after %.0f ms" e.err_code (clock_now c)) "fetch_no_transport after 0 ms"
        | _ -> failwith "expected a refusal");
    test "retry.honours_retry_after" (fun () ->
        let c = make_clock () in
        let h = make_client [
          ("netsim", jo [("rateLimitTimes", Num 1.); ("retryAfter", Num 2.)]);
          ("retry", jo [("retries", Num 2.); ("minDelay", Num 10.); ("maxDelay", Num 60000.); ("jitter", Bool false); ("sleep", clock_sleep_fn c)]) ] in
        check "ok" (op h ~op:"load" ()).or_ok; check "wait" (clock_now c = 2000.));
    test "retry.honours_a_retry_after_date" (fun () ->
        let c = make_clock () in
        let at = Unix.gmtime (Float.round (Unix.gettimeofday ()) +. 3.) in
        let date = Printf.sprintf "%s, %02d %s %04d %02d:%02d:%02d GMT"
            (List.nth ["Sun"; "Mon"; "Tue"; "Wed"; "Thu"; "Fri"; "Sat"] at.Unix.tm_wday) at.Unix.tm_mday
            (List.nth ["Jan"; "Feb"; "Mar"; "Apr"; "May"; "Jun"; "Jul"; "Aug"; "Sep"; "Oct"; "Nov"; "Dec"] at.Unix.tm_mon)
            (at.Unix.tm_year + 1900) at.Unix.tm_hour at.Unix.tm_min at.Unix.tm_sec in
        let state = ref 0 in
        let server _ _ _ =
          incr state;
          if !state = 1 then (make_response ~headers:[("Retry-After", Str date)] 503 Noval, None)
          else (make_response 200 (jo [("ok", Bool true)]), None) in
        let h = make_client ~server [("retry", jo [("retries", Num 1.); ("minDelay", Num 10.); ("maxDelay", Num 60000.);
                                                   ("jitter", Bool false); ("sleep", clock_sleep_fn c)])] in
        check "ok" (op h ~op:"load" ()).or_ok;
        check (Printf.sprintf "waited %.0fms for %s" (clock_now c) date) (clock_now c > 1000. && clock_now c <= 3500.));
    test "retry.waits_its_backoff_without_sleep" (fun () ->
        let sent = ref [] in
        let server _ _ _ =
          sent := !sent @ [Unix.gettimeofday ()];
          if List.length !sent < 3 then (make_response 503 Noval, None)
          else (make_response 200 (jo [("ok", Bool true)]), None) in
        let h = make_client ~server [("retry", jo [("retries", Num 2.); ("minDelay", Num 20.); ("jitter", Bool false)])] in
        check "ok" (op h ~op:"load" ()).or_ok;
        match !sent with
        | [a; b; c] ->
          let gap x y = (y -. x) *. 1000. in
          check (Printf.sprintf "attempts %.1fms and %.1fms apart, after backoffs of 20ms and 40ms" (gap a b) (gap b c))
            (gap a b >= 20. && gap b c >= 40.)
        | l -> failwith (Printf.sprintf "%d attempts" (List.length l)));
    test "retry.non_numeric_status_not_retryable" (fun () ->
        let (srv, calls) = recording_server ~reply:(fun _ _ -> (jo [("status", Str "weird"); ("json", json_thunk (empty_map ())); ("headers", empty_map ())], None)) () in
        let h = make_client ~server:srv [("retry", jo [("retries", Num 3.); ("minDelay", Num 0.)])] in
        ignore (op h ~op:"load" ()); check_int "calls" (List.length !calls) 1);
    test "retry.inactive_no_wrap" (fun () ->
        let (srv, calls) = recording_server ~reply:(fun _ _ -> (make_response 503 Noval, None)) () in
        let h = make_client ~server:srv [("retry", jo [("active", Bool false)])] in
        ignore (op h ~op:"load" ()); check_int "calls" (List.length !calls) 1);
    test "retry.lets_go_of_an_answer_it_does_not_hand_on" (fun () ->
        let answers = ref [] in
        let answered status =
          let released = ref 0 in
          answers := !answers @ [released];
          let r = make_response status Noval in
          setp r "cancel" (vfunc0 (fun () -> incr released; Noval));
          r in
        let let_go () = String.concat " " (List.map (fun r -> string_of_int !r) !answers) in
        let run ?(ctrl = Noval) ?(sleep = clock_sleep_fn (make_clock ())) ?(method_ = "GET") ?(body = Noval) reply =
          answers := [];
          let n = ref 0 in
          let server ctx _ _ = incr n; reply ctx !n in
          let h = make_client ~server [("retry", jo [("retries", Num 3.); ("minDelay", Num 10.);
                                                     ("jitter", Bool false); ("sleep", sleep)])] in
          ignore (op h ~op:"load" ~method_ ~body ~ctrl ());
          let_go () in
        let retried = run (fun _ n -> (answered (if n < 3 then 503 else 200), None)) in
        let spent = run ~method_:"PUT" ~body:(vfunc0 (fun () -> Noval)) (fun _ _ -> (answered 503, None)) in
        let flag = ref false in
        let aborted = run ~ctrl:(jo [("signal", vfunc0 (fun () -> Bool !flag))])
            ~sleep:(vfunc1 (fun _ -> flag := true; Noval)) (fun _ _ -> (answered 503, None)) in
        let beside = run (fun ctx n ->
            if n = 1 then (answered 500, Some (ctx_make_error ctx "conn" "connection lost"))
            else (answered 200, None)) in
        check_str "let go"
          (Printf.sprintf "retried %s, spent %s, aborted %s, beside an error %s" retried spent aborted beside)
          "retried 1 1 0, spent 1, aborted 1, beside an error 1 0")
  end;

  (* ---------------- cancel ---------------- *)
  (* A signal set during a wait ends the call as request_aborted, and no
     further attempt is made. An injected sleep is where these callers
     cancel; the cases without one cancel during the SDK's own wait. *)
  let cancelling () =
    let flag = ref false in
    (flag, jo [("signal", vfunc0 (fun () -> Bool !flag))]) in
  let sets flag = vfunc1 (fun _ -> flag := true; Noval) in
  if has_feature "retry" then
    test "cancel.retry_backoff" (fun () ->
        let (flag, ctrl) = cancelling () in
        let (srv, calls) = recording_server ~reply:(fun _ _ -> (make_response 503 Noval, None)) () in
        let h = make_client ~server:srv [("retry", jo [("retries", Num 3.); ("minDelay", Num 20000.);
                                                       ("jitter", Bool false); ("sleep", sets flag)])] in
        check_str "code" (err_code (op h ~op:"load" ~ctrl ())) "request_aborted";
        check_int "calls" (List.length !calls) 1);
  if has_feature "netsim" then
    test "cancel.netsim_latency" (fun () ->
        let (flag, ctrl) = cancelling () in
        let h = make_client [("netsim", jo [("latency", Num 20000.); ("sleep", sets flag)])] in
        check_str "code" (err_code (op h ~op:"load" ~ctrl ())) "request_aborted");
  if has_feature "ratelimit" then
    test "cancel.ratelimit_wait" (fun () ->
        let (flag, ctrl) = cancelling () in
        let h = make_client [("ratelimit", jo [("rate", Num 0.05); ("burst", Num 1.); ("sleep", sets flag)])] in
        check "first" (op h ~op:"load" ()).or_ok;
        check_str "code" (err_code (op h ~op:"load" ~ctrl ())) "request_aborted");
  (* Cancelled 40ms after its second read. The first is the pipeline's check
     before the transport, so the cancel falls in the wait that follows. *)
  let cancels_soon () =
    let reads = ref 0 and at = ref infinity in
    jo [("signal", vfunc0 (fun () ->
        let now = Unix.gettimeofday () in
        incr reads;
        if !reads = 2 then at := now +. 0.04;
        Bool (now >= !at)))] in
  let ends_early h =
    let start = Unix.gettimeofday () in
    let code = err_code (op h ~op:"load" ~ctrl:(cancels_soon ()) ()) in
    let took = (Unix.gettimeofday () -. start) *. 1000. in
    check_str "code" code "request_aborted";
    check (Printf.sprintf "ended %.0fms into a wait of 20000ms" took) (took < 5000.) in
  if has_feature "retry" then
    test "cancel.retry_backoff_without_sleep" (fun () ->
        let (srv, calls) = recording_server ~reply:(fun _ _ -> (make_response 503 Noval, None)) () in
        ends_early (make_client ~server:srv [("retry", jo [("retries", Num 3.); ("minDelay", Num 20000.);
                                                           ("maxDelay", Num 20000.); ("jitter", Bool false)])]);
        check_int "calls" (List.length !calls) 1);
  if has_feature "netsim" then
    test "cancel.netsim_latency_without_sleep" (fun () ->
        ends_early (make_client [("netsim", jo [("latency", Num 20000.)])]));
  if has_feature "ratelimit" then
    test "cancel.ratelimit_wait_without_sleep" (fun () ->
        let h = make_client [("ratelimit", jo [("rate", Num 0.05); ("burst", Num 1.)])] in
        check "first" (op h ~op:"load" ()).or_ok;
        ends_early h);

  (* ---------------- timeout ---------------- *)
  if fh_present "timeout" then begin
    test "timeout.slow_times_out" (fun () ->
        let c = make_clock () in
        let h = make_client [
          ("netsim", jo [("latency", Num 80.); ("sleep", clock_sleep_fn c)]);
          ("timeout", jo [("ms", Num 10.); ("now", clock_now_fn c)]) ] in
        let r = op h ~op:"load" () in
        check_str "code" (err_code r) "timeout";
        check_vnum "count" (getp (track h "timeout") "count") 1.);
    (* No clock is supplied, and a call blocked in the transport spends no
       processor time. *)
    test "timeout.blocked_call_times_out_without_now" (fun () ->
        let server _ _ _ = Unix.sleepf 0.3; (make_response 200 (jo [("ok", Bool true)]), None) in
        let h = make_client ~server [("timeout", jo [("ms", Num 50.)])] in
        check_str "code" (err_code (op h ~op:"load" ())) "timeout");
    test "timeout.fast_passes" (fun () ->
        let h = make_client [("timeout", jo [("ms", Num 1000.)])] in check "ok" (op h ~op:"load" ()).or_ok);
    test "timeout.ms_zero_disables" (fun () ->
        let h = make_client [("timeout", jo [("ms", Num 0.)])] in check "ok" (op h ~op:"load" ()).or_ok);
    test "timeout.annotates_fetchdef" (fun () ->
        let (srv, calls) = recording_server () in
        let h = make_client ~server:srv [("timeout", jo [("ms", Num 5000.)])] in
        ignore (op h ~op:"load" ());
        check_vnum "timeout" (getp (getp (List.nth !calls 0) "fetchdef") "timeout") 5.);
    test "timeout.inactive_no_wrap" (fun () ->
        let (srv, calls) = recording_server () in
        let h = make_client ~server:srv [("timeout", jo [("active", Bool false)])] in
        ignore (op h ~op:"load" ());
        check "no timeout" (is_nullish (getp (getp (List.nth !calls 0) "fetchdef") "timeout")));
    test "timeout.lets_go_of_an_answer_it_gives_up_on" (fun () ->
        let let_go beside =
          let c = make_clock () in
          let released = ref 0 in
          let server ctx _ _ =
            clock_advance c 50.;
            let r = make_response 200 (jo [("ok", Bool true)]) in
            setp r "cancel" (vfunc0 (fun () -> incr released; Noval));
            (r, if beside then Some (ctx_make_error ctx "conn" "connection lost") else None) in
          let h = make_client ~server [("timeout", jo [("ms", Num 10.); ("now", clock_now_fn c)])] in
          check_str "code" (err_code (op h ~op:"load" ())) "timeout";
          !released in
        let late = let_go false in
        let beside = let_go true in
        check_str "let go" (Printf.sprintf "late %d, beside an error %d" late beside) "late 1, beside an error 1")
  end;

  (* ---------------- ratelimit ---------------- *)
  if fh_present "ratelimit" then begin
    test "ratelimit.throttles" (fun () ->
        let c = make_clock () in
        let h = make_client [("ratelimit", jo [("rate", Num 1.); ("burst", Num 2.); ("now", clock_now_fn c); ("sleep", clock_sleep_fn c)])] in
        ignore (op h ~op:"load" ()); ignore (op h ~op:"load" ()); ignore (op h ~op:"load" ());
        check_vnum "throttled" (getp (track h "ratelimit") "throttled") 1.;
        check "clock>0" (clock_now c > 0.));
    test "ratelimit.refills" (fun () ->
        let c = make_clock () in
        let h = make_client [("ratelimit", jo [("rate", Num 2.); ("now", clock_now_fn c); ("sleep", clock_sleep_fn c)])] in
        ignore (op h ~op:"load" ()); ignore (op h ~op:"load" ()); clock_advance c 1000.; ignore (op h ~op:"load" ());
        let t = track h "ratelimit" in
        check "no throttle" (match getp t "throttled" with Num n -> n = 0. | _ -> true));
    (* One token each 25ms: call n, counted from 0, is sent at least n tokens
       after the first call starts. *)
    test "ratelimit.spaces_calls_without_sleep" (fun () ->
        let sent = ref [] in
        let server _ _ _ = sent := !sent @ [Unix.gettimeofday ()]; (make_response 200 (jo [("ok", Bool true)]), None) in
        let h = make_client ~server [("ratelimit", jo [("rate", Num 40.); ("burst", Num 1.)])] in
        let start = Unix.gettimeofday () in
        for _ = 1 to 3 do check "ok" (op h ~op:"load" ()).or_ok done;
        let after = List.map (fun t -> (t -. start) *. 1000.) !sent in
        check (Printf.sprintf "sent at %s" (String.concat ", " (List.map (Printf.sprintf "%.1fms") after)))
          (List.length after = 3 && List.for_all2 (fun k ms -> ms >= 25. *. k) [0.; 1.; 2.] after));
    test "ratelimit.inactive_no_wrap" (fun () ->
        let h = make_client [("ratelimit", jo [("active", Bool false)])] in
        check "ok" (op h ~op:"load" ()).or_ok; check "no track" (is_nullish (track h "ratelimit")))
  end;

  (* ---------------- cache ---------------- *)
  if fh_present "cache" then begin
    test "cache.serves_repeated_read" (fun () ->
        let (srv, calls) = recording_server () in
        let h = make_client ~server:srv [("cache", jo [("ttl", Num 10000.)])] in
        let a = op h ~op:"load" ~path:"/w/1" () in
        let b = op h ~op:"load" ~path:"/w/1" () in
        check_int "calls" (List.length !calls) 1;
        check "data eq" (veq a.or_data b.or_data);
        check_vnum "hit" (getp (track h "cache") "hit") 1.);
    test "cache.no_cache_non_get" (fun () ->
        let (srv, calls) = recording_server () in
        let h = make_client ~server:srv [("cache", empty_map ())] in
        ignore (op h ~op:"create" ~path:"/w" ()); ignore (op h ~op:"create" ~path:"/w" ());
        check_int "calls" (List.length !calls) 2);
    test "cache.no_cache_non_2xx" (fun () ->
        let (srv, calls) = recording_server ~reply:(fun _ _ -> (make_response 500 Noval, None)) () in
        let h = make_client ~server:srv [("cache", empty_map ())] in
        ignore (op h ~op:"load" ~path:"/w" ()); ignore (op h ~op:"load" ~path:"/w" ());
        check_int "calls" (List.length !calls) 2;
        check_vnum "bypass" (getp (track h "cache") "bypass") 2.);
    test "cache.non_json_body_passes_by_unread" (fun () ->
        let sent = ref [] in
        let (srv, calls) = recording_server ~reply:(fun _ _ ->
            let res = make_response ~headers:[("content-type", Str "audio/wav")] 200 Noval in
            sent := !sent @ [res];
            (res, None)) () in
        let h = make_client ~server:srv [("cache", empty_map ())] in
        let a = op h ~op:"load" ~path:"/w/1/audio" () in
        let b = op h ~op:"load" ~path:"/w/1/audio" () in
        check_int "the body was stored" (List.length !calls) 2;
        check "the cache handed on a copy it had read"
          (match !sent with s :: _ -> a.or_response == s | [] -> false);
        check "the second read was handed on as returned"
          (match !sent with _ :: s :: _ -> b.or_response == s | _ -> false);
        check_vnum "bypass" (getp (track h "cache") "bypass") 2.);
    test "cache.lets_go_of_the_answer_a_replay_stands_in_for_its_body_unread" (fun () ->
        let let_go shape =
          let released = ref 0 in
          let server _ _ _ =
            let headers = if "another type than JSON" = shape then jo [("content-type", Str "audio/wav")]
              else empty_map () in
            let null_body = "a null body" = shape in
            let r = if null_body || "read by its json" = shape then make_response 200 (jo [("id", Str "w1")])
              else jo [("status", Num 200.); ("statusText", Str "OK"); ("headers", headers)] in
            if null_body then setp r "body" Null;
            if "another type than JSON" = shape then setp r "headers" headers;
            setp r "cancel" (vfunc0 (fun () -> incr released; Noval));
            (r, None) in
          let h = make_client ~server [("cache", empty_map ())] in
          ignore (op h ~op:"load" ~path:"/w/1" ());
          !released in
        let unread = let_go "no reader" in
        let null_body = let_go "a null body" in
        let read = let_go "read by its json" in
        let other = let_go "another type than JSON" in
        check_str "let go"
          (Printf.sprintf "no reader %d, a null body %d, read by its json %d, another type than JSON %d"
             unread null_body read other)
          "no reader 1, a null body 1, read by its json 0, another type than JSON 0");
    test "cache.refetches_after_ttl" (fun () ->
        let c = make_clock () in
        let (srv, calls) = recording_server () in
        let h = make_client ~server:srv [("cache", jo [("ttl", Num 1000.); ("now", clock_now_fn c)])] in
        ignore (op h ~op:"load" ~path:"/w" ()); clock_advance c 1500.; ignore (op h ~op:"load" ~path:"/w" ());
        check_int "calls" (List.length !calls) 2);
    test "cache.evicts_oldest" (fun () ->
        let (srv, calls) = recording_server () in
        let h = make_client ~server:srv [("cache", jo [("ttl", Num 10000.); ("max", Num 1.)])] in
        ignore (op h ~op:"load" ~path:"/a" ()); ignore (op h ~op:"load" ~path:"/b" ()); ignore (op h ~op:"load" ~path:"/a" ());
        check_int "calls" (List.length !calls) 3);
    test "cache.each_answer_has_a_body_of_its_own" (fun () ->
        let text = {|{"id":"w1","list":[1,{"deep":true}],"whole":3,"part":1.5,"none":null,"empty":[],"bare":{}}|} in
        let (srv, calls) = recording_server ~reply:(fun _ _ -> (make_texted text, None)) () in
        let (h, store) = cached srv [("ttl", Num 10000.)] in
        let miss = op h ~op:"load" ~path:"/w/1" () in
        let hit = op h ~op:"load" ~path:"/w/1" () in
        List.iter (fun answer ->
            check_str "the values of the text" (shown answer.or_data) text;
            change answer.or_data;
            check_str "a change to one answer reached a later one"
              (shown (op h ~op:"load" ~path:"/w/1" ()).or_data) text)
          [miss; hit];
        check_int "calls" (List.length !calls) 1;
        check_str "the hit's text" (vs_str (getp hit.or_response "body")) text;
        (* An entry counts the values it holds beside its text. *)
        check_int "the text alone" store.Sdk_features.ca_size (String.length text));
    test "cache.a_byte_order_mark_stays_in_the_text_alone" (fun () ->
        let text = "\xEF\xBB\xBF{\"id\":\"w1\"}" in
        let reply _ _ =
          let res = make_texted {|{"id":"w1"}|} in
          setp res "body" (Str text);
          (res, None) in
        let (srv, calls) = recording_server ~reply () in
        let (h, store) = cached srv [("ttl", Num 10000.)] in
        List.iter (fun which ->
            let answer = op h ~op:"load" ~path:"/w/1" () in
            check_str ("the values of " ^ which) (shown answer.or_data) {|{"id":"w1"}|};
            check_str ("the text of " ^ which) (vs_str (getp answer.or_response "body")) text)
          ["the miss"; "a hit"];
        check_int "calls" (List.length !calls) 1;
        check_int "the marked text alone" store.Sdk_features.ca_size (String.length text));
    test "cache.values_come_back_as_the_transport_gave_them" (fun () ->
        List.iter (fun text ->
            let seed = jo [("id", Str "w1"); ("moons", Num 3.); ("list", ja [Num 1.; jo [("deep", Bool true)]])] in
            let want = shown seed in
            let (srv, calls) = recording_server ~reply:(fun _ _ ->
                let res = make_response 200 seed in
                setp res "body" (Str text);
                (res, None)) () in
            let h = make_client ~server:srv [("cache", jo [("ttl", Num 10000.)])] in
            for _ = 1 to 2 do
              let seen = (op h ~op:"load" ~path:"/w/1" ()).or_data in
              check_str "the values given" (shown seen) want;
              change seen;
              check_str "a change reached the transport's own value" (shown seed) want
            done;
            setp seed "id" (Str "theirs");
            check_str "a later change of the seed was seen" (shown (op h ~op:"load" ~path:"/w/1" ()).or_data) want;
            check_int "calls" (List.length !calls) 1)
          ["not-used"; {|{"id":"w1","moons":"3","list":[1,{"deep":true}]}|}]);
    test "cache.keeps_what_a_wrapper_beneath_it_changed" (fun () ->
        List.iter (fun (how, wrap) ->
            let (srv, calls) = recording_server ~reply:(fun _ _ ->
                let res = make_texted {|{"id":"w1","name":"theirs"}|} in
                wrap res;
                (res, None)) () in
            let h = make_client ~server:srv [("cache", jo [("ttl", Num 10000.)])] in
            for _ = 1 to 2 do
              check_str how (shown (op h ~op:"load" ~path:"/w/1" ()).or_data) {|{"id":"w1","name":"ours"}|}
            done;
            check_int how (List.length !calls) 1)
          [("in place", (fun res -> setp (call_json (getp res "json")) "name" (Str "ours")));
           ("its own json", (fun res -> setp res "json" (json_thunk (jo [("id", Str "w1"); ("name", Str "ours")]))))]);
    test "cache.hands_on_unread_what_it_will_not_store" (fun () ->
        List.iter (fun (what, res, reads) ->
            let want = call_json (getp res "json") in
            let seen = ref 0 in
            setp res "json" (vfunc0 (fun () -> incr seen; want));
            let (h, store) = cached (fun _ _ _ -> (res, None)) [("ttl", Num 10000.); ("size", jo [("max", Num 100.)])] in
            let (out, err) = h.h_utility.u_fetcher h.h_rootctx "http://api.test/w/1" (jo [("method", Str "GET")]) in
            check what (err = None);
            check_int what !seen reads;
            check what (veq (call_json (getp out "json")) want);
            check_vnum what (getp (track h "cache") "bypass") 1.;
            check_int what store.Sdk_features.ca_size 0)
          [("a text over the bound", make_texted (quoted 101), 0);
           ("no lifetime", make_texted ~headers:[("cache-control", Str "no-store")] {|"x"|}, 0);
           (* How long values are shows only once they are read. *)
           ("values over the bound", make_response 200 (Str (String.make 99 'x')), 1)]);
    test "cache.asks_each_time_for_an_answer_that_hands_out_a_link" (fun () ->
        let link n = Printf.sprintf "https://files.example.test/e1?sig=%d" n in
        let (srv, calls) = recording_server
            ~reply:(fun n _ -> (make_texted (shown (jo [("url", Str (link n))])), None)) () in
        let (h, store) = cached srv [] in
        let load point = get_str_d (op h ~path:"/episode/e1/audio-link" ~point ()).or_data "url" "" in
        let linked = jo [("links", ja [jo [("url", Str "url"); ("slot", Str "audio"); ("dir", Str "read")]])] in
        check_str "the first link" (load linked) (link 1);
        check_str "a stored link was handed out" (load linked) (link 2);
        check_vnum "passed by" (getp (track h "cache") "bypass") 2.;
        check_int "total" store.ca_size 0;
        (* Another point's answer is stored as before. *)
        let stored = load (empty_map ()) in
        check_str "another point's answer" (load (empty_map ())) stored;
        check_int "requests" (List.length !calls) 3);
    test "cache.a_max_of_zero_or_below_stores_nothing" (fun () ->
        List.iter (fun bound ->
            let (srv, _) = recording_server ~reply:(fun n _ -> (make_texted (Printf.sprintf "\"%d\"" n), None)) () in
            let (h, store) = cached srv [("max", Num bound)] in
            check_vstr "the first read" (op h ~op:"load" ()).or_data "1";
            check_vstr "the second read" (op h ~op:"load" ()).or_data "2";
            List.iter (fun (key, want) -> check_vnum key (getp (track h "cache") key) want)
              [("hit", 0.); ("miss", 0.); ("bypass", 2.)];
            check_int "total" store.Sdk_features.ca_size 0) [0.; -1.]);
    test "cache.bounds_the_text_of_the_store" (fun () ->
        let sizes = [("/a", 40); ("/b", 40); ("/c", 40); ("/large", 90); ("/over", 101)] in
        let (srv, calls) = recording_server ~reply:(fun _ fd ->
            let url = vs_str (getp fd "url") and base = String.length "http://api.test" in
            (make_texted (quoted (List.assoc (String.sub url base (String.length url - base)) sizes)), None)) () in
        let (h, store) = cached srv [("ttl", Num 10000.); ("size", jo [("max", Num 100.)])] in
        List.iter (fun (path, wanted, total) ->
            let res = op h ~op:"load" ~path () in
            check_int path (String.length (vs_str res.or_data)) (List.assoc path sizes - 2);
            check_int (path ^ " calls") (List.length !calls) wanted;
            check_int (path ^ " total") store.Sdk_features.ca_size total)
          [("/a", 1, 40); ("/b", 2, 80);
           (* The oldest goes, and the two newest stay. *)
           ("/c", 3, 80); ("/b", 3, 80); ("/c", 3, 80);
           (* Longer than the bound by itself: handed on whole, and nothing goes. *)
           ("/over", 4, 80); ("/b", 4, 80);
           ("/large", 5, 90); ("/large", 5, 90); ("/b", 6, 40)];
        check_vnum "bypass" (getp (track h "cache") "bypass") 1.);
    test "cache.an_entry_gives_its_text_back" (fun () ->
        let c = make_clock () in
        let (srv, _) = recording_server ~reply:(fun n _ ->
            ((if n = 9 then make_response 500 Noval else make_texted (Printf.sprintf "\"%d\"" n)), None)) () in
        let (h, store) = cached srv [("ttl", Num 10000.); ("max", Num 2.); ("now", clock_now_fn c)] in
        List.iter (fun (opname, path, wait, total) ->
            clock_advance c wait;
            ignore (op h ~op:opname ~path ());
            check_int (opname ^ " " ^ path) store.Sdk_features.ca_size total)
          [("load", "/a", 0., 3);
           ("load", "/a", 20000., 3); (* replaces the expired one *)
           ("load", "/b", 0., 6);
           ("load", "/c", 0., 6); (* evicts /a *)
           ("update", "/b", 0., 3);
           ("update", "/c", 0., 0);
           ("load", "/d", 0., 3);
           ("load", "/e", 20000., 6);
           ("load", "/d", 0., 3)]); (* expired, and the read then failed *)
    test "cache.replayed_body_rereadable" (fun () ->
        let (srv, _) = recording_server ~reply:(fun _ _ -> (make_response 200 (jo [("v", Num 1.)]), None)) () in
        let h = make_client ~server:srv [("cache", jo [("ttl", Num 10000.)])] in
        let res = op h ~op:"load" ~path:"/w" () in
        let jf = getp res.or_response "json" in
        check "read1" (veq (call_json jf) (jo [("v", Num 1.)]));
        check "read2" (veq (call_json jf) (jo [("v", Num 1.)])));
    test "cache.inactive_no_wrap" (fun () ->
        let (srv, calls) = recording_server () in
        let h = make_client ~server:srv [("cache", jo [("active", Bool false)])] in
        ignore (op h ~op:"load" ~path:"/x" ()); ignore (op h ~op:"load" ~path:"/x" ());
        check_int "calls" (List.length !calls) 2);
    test "cache.keys_on_request_headers" (fun () ->
        let (srv, calls) = recording_server () in
        let h = make_client ~server:srv [("cache", jo [("ttl", Num 10000.)])] in
        ignore (op h ~op:"load" ~path:"/w/1" ~headers:[("x-tenant", Str "tenant-a")] ());
        ignore (op h ~op:"load" ~path:"/w/1" ~headers:[("X-Tenant", Str "tenant-b")] ());
        check_int "tenant calls" (List.length !calls) 2;
        ignore (op h ~op:"load" ~path:"/w/1" ~headers:[("x-tenant", Str "tenant-b")] ());
        check_int "same headers calls" (List.length !calls) 2);
    (* Each writer, under names of its own as well, and a header of the caller's. *)
    List.iter (fun (writer, names, own) ->
        if has_feature writer then
          test ("cache.header_written_anew " ^ writer ^ " beside " ^ own) (fun () ->
              let (srv, calls) = recording_server () in
              let h = make_client ~server:srv
                  [("cache", jo [("ttl", Num 10000.)]); (writer, jo [("headers", jo names)])] in
              List.iter (fun (mine, want) ->
                  let headers = if mine = "" then [] else [(own, Str mine)] in
                  ignore (op h ~op:"load" ~path:"/w/1" ~headers ());
                  check_int "calls" (List.length !calls) want)
                [("", 1); ("", 1); ("a", 2); ("b", 3); ("b", 3)]))
      [("clienttrack", [], "X-Client-Id");
       ("clienttrack", [("request", Str "X-Call")], "X-Request-Id");
       ("telemetry", [], "X-Mine");
       ("telemetry", [("trace", Str "X-A"); ("span", Str "X-B"); ("parent", Str "X-C")], "traceparent")];
    if has_feature "idempotency" then
      test "cache.idempotent_writes_stay_apart" (fun () ->
          let (srv, calls) = recording_server () in
          let h = make_client ~server:srv
              [("cache", jo [("methods", ja [Str "GET"; Str "POST"])]); ("idempotency", empty_map ())] in
          ignore (op h ~op:"create" ~path:"/w" ()); ignore (op h ~op:"create" ~path:"/w" ());
          check_int "calls" (List.length !calls) 2);
    test "cache.write_drops_collection" (fun () ->
        let (srv, calls) = recording_server () in
        let h = make_client ~server:srv [("cache", jo [("ttl", Num 10000.)])] in
        let paths = ["/w/1"; "/w"; "/w/1/part"; "/other/1"; "/w/2"] in
        List.iter (fun p -> ignore (op h ~op:"load" ~path:p ())) paths;
        ignore (op h ~op:"update" ~method_:"PUT" ~path:"/w/1" ());
        List.iter (fun p -> ignore (op h ~op:"load" ~path:p ())) paths;
        check_int "calls" (List.length !calls) 9;
        check_vnum "hit" (getp (track h "cache") "hit") 2.);
    test "cache.control_prevents_storing" (fun () ->
        List.iter (fun control ->
            let (srv, calls) = recording_server
                ~reply:(fun _ _ -> (make_response ~headers:[("Cache-Control", Str control)] 200 (jo [("ok", Bool true)]), None)) () in
            let h = make_client ~server:srv [("cache", jo [("ttl", Num 10000.)])] in
            ignore (op h ~op:"load" ~path:"/w" ()); ignore (op h ~op:"load" ~path:"/w" ());
            check_int control (List.length !calls) 2)
          ["no-store"; "private"; "No-Cache"; "max-age=60, private"]);
    test "cache.max_age_caps_ttl" (fun () ->
        let c = make_clock () in
        let (srv, calls) = recording_server
            ~reply:(fun _ _ -> (make_response ~headers:[("cache-control", Str "max-age=1")] 200 (jo [("ok", Bool true)]), None)) () in
        let h = make_client ~server:srv [("cache", jo [("ttl", Num 10000.); ("now", clock_now_fn c)])] in
        ignore (op h ~op:"load" ~path:"/w" ()); clock_advance c 500.; ignore (op h ~op:"load" ~path:"/w" ());
        check_int "inside max-age" (List.length !calls) 1;
        clock_advance c 600.; ignore (op h ~op:"load" ~path:"/w" ());
        check_int "after max-age" (List.length !calls) 2)
  end;

  (* ---------------- idempotency ---------------- *)
  if fh_present "idempotency" then begin
    let hdr calls = getp (getp (List.nth !calls 0) "fetchdef") "headers" in
    test "idempotency.adds_key_mutating" (fun () ->
        let (srv, calls) = recording_server () in
        let h = make_client ~server:srv [("idempotency", empty_map ())] in
        ignore (op h ~op:"create" ~path:"/w" ());
        check "key" (not (is_nullish (getp (hdr calls) "Idempotency-Key"))));
    test "idempotency.by_http_method" (fun () ->
        let (srv, calls) = recording_server () in
        let h = make_client ~server:srv [("idempotency", empty_map ())] in
        ignore (op h ~op:"act" ~method_:"PUT" ~path:"/w" ());
        check "key" (not (is_nullish (getp (hdr calls) "Idempotency-Key"))));
    test "idempotency.leaves_reads" (fun () ->
        let (srv, calls) = recording_server () in
        let h = make_client ~server:srv [("idempotency", empty_map ())] in
        ignore (op h ~op:"load" ~path:"/w/1" ());
        check "no key" (is_nullish (getp (hdr calls) "Idempotency-Key")));
    test "idempotency.preserves_caller_key" (fun () ->
        let (srv, calls) = recording_server () in
        let h = make_client ~server:srv [("idempotency", jo [("header", Str "X-Idem")])] in
        ignore (op h ~op:"create" ~path:"/w" ~headers:[("X-Idem", Str "caller-1")] ());
        check_vstr "caller" (getp (hdr calls) "X-Idem") "caller-1");
    test "idempotency.injectable_keygen" (fun () ->
        let (srv, calls) = recording_server () in
        let h = make_client ~server:srv [("idempotency", jo [("keygen", vfunc0 (fun () -> Str "fixed-key"))])] in
        ignore (op h ~op:"create" ~path:"/w" ());
        check_vstr "key" (getp (hdr calls) "Idempotency-Key") "fixed-key";
        check_vnum "issued" (getp (track h "idempotency") "issued") 1.);
    if has_feature "clienttrack" then
      test "idempotency.keys_and_client_ids_follow_no_seed" (fun () ->
          let sent () =
            Random.init 42;
            let (srv, calls) = recording_server () in
            let h = make_client ~server:srv
                [("idempotency", empty_map ()); ("clienttrack", empty_map ())] in
            ignore (op h ~op:"create" ~path:"/w" ());
            List.map (fun name -> vstring (getp (hdr calls) name))
              ["Idempotency-Key"; "X-Client-Id"; "X-Request-Id"] in
          let first = sent () in
          let seen = first @ sent () in
          check_int (String.concat " " seen) (List.length (List.sort_uniq compare seen)) 6;
          check_int "digits" (String.length (List.hd first)) 24;
          check_int "a letter and 18 digits" (String.length (List.nth first 1)) 20);
    test "idempotency.inactive_noop" (fun () ->
        let (srv, calls) = recording_server () in
        let h = make_client ~server:srv [("idempotency", jo [("active", Bool false)])] in
        ignore (op h ~op:"create" ~path:"/w" ());
        check "no key" (is_nullish (getp (hdr calls) "Idempotency-Key")));
    test "idempotency.empty_header_is_the_default" (fun () ->
        let (srv, calls) = recording_server () in
        let h = make_client ~server:srv [("idempotency", jo [("header", Str "")])] in
        ignore (op h ~op:"create" ~path:"/w" ());
        check "key" (not (is_nullish (getp (hdr calls) "Idempotency-Key")));
        check "no unnamed header" (is_nullish (getp (hdr calls) "")))
  end;

  (* ---------------- rbac ---------------- *)
  if fh_present "rbac" then begin
    test "rbac.denies_before_call" (fun () ->
        let (srv, calls) = recording_server () in
        let h = make_client ~server:srv [("rbac", jo [("rules", jo [("widget.remove", Str "admin")]); ("permissions", empty_list ())])] in
        let r = op h ~op:"remove" ~path:"/w/1" () in
        check_str "code" (err_code r) "rbac_denied";
        check_int "calls" (List.length !calls) 0;
        check_vnum "denied" (getp (track h "rbac") "denied") 1.);
    test "rbac.allows_held_permission" (fun () ->
        let h = make_client [("rbac", jo [("rules", jo [("widget.remove", Str "admin")]); ("permissions", ja [Str "admin"])])] in
        check "ok" (op h ~op:"remove" ~path:"/w/1" ()).or_ok;
        check_vnum "allowed" (getp (track h "rbac") "allowed") 1.);
    test "rbac.rule_by_op_wildcard" (fun () ->
        let h = make_client [("rbac", jo [("rules", jo [("load", Str "read")]); ("permissions", ja [Str "*"])])] in
        check "ok" (op h ~op:"load" ()).or_ok);
    test "rbac.no_rule_default_and_deny" (fun () ->
        let allow = make_client [("rbac", jo [("permissions", empty_list ())])] in
        check "allow" (op allow ~op:"load" ()).or_ok;
        let deny = make_client [("rbac", jo [("deny", Bool true); ("permissions", empty_list ())])] in
        check_str "deny code" (err_code (op deny ~op:"load" ())) "rbac_denied");
    test "rbac.inactive_noop" (fun () ->
        let h = make_client [("rbac", jo [("active", Bool false); ("deny", Bool true); ("permissions", empty_list ())])] in
        check "ok" (op h ~op:"load" ()).or_ok)
  end;

  (* ---------------- action keys ---------------- *)
  (* A custom action is `$action` in the request argument, and its keys name
     it: `<entity>.<op>:<action>`, most specific first. *)
  let audio () = jo [("$action", Str "audio"); ("id", Str "e1")] in
  let record () = jo [("id", Str "e1")] in
  let episode h req = op h ~entity:"episode" ~op:"load" ~reqmatch:req () in
  let has_key v k = match v with Map m -> omap_has m k | _ -> false in
  let err_msg (r : op_result) = match r.or_error with Some e -> e.err_msg | None -> "" in
  let contains s sub =
    let n = String.length sub in
    let rec at i = i + n <= String.length s && (String.sub s i n = sub || at (i + 1)) in
    at 0 in
  if has_feature "rbac" then begin
    test "action-keys.rbac_record_granted_action_refused" (fun () ->
        let srv, calls = recording_server () in
        let h = make_client ~server:srv [("rbac", jo [
            ("rules", jo [("episode.load", Str "read"); ("episode.load:audio", Str "audio")]);
            ("permissions", ja [Str "read"])])] in
        check "record ok" (episode h (record ())).or_ok;
        let r = episode h (audio ()) in
        check_str "code" (err_code r) "rbac_denied";
        check "message" (contains (err_msg r) "operation \"load:audio\"");
        check_int "calls" (List.length !calls) 1;
        check_vstr "last action" (getp (getp (track h "rbac") "last") "action") "audio");
    test "action-keys.rbac_action_granted_record_refused" (fun () ->
        let h = make_client [("rbac", jo [
            ("rules", jo [("episode.load", Str "read"); ("episode.load:audio", Str "audio")]);
            ("permissions", ja [Str "audio"])])] in
        check_str "record" (err_code (episode h (record ()))) "rbac_denied";
        check "action ok" (episode h (audio ())).or_ok);
    test "action-keys.rbac_action_falls_back_to_operation" (fun () ->
        let h = make_client [("rbac", jo [
            ("rules", jo [("episode.load", Str "read")]); ("permissions", empty_list ())])] in
        check_str "fallback" (err_code (episode h (audio ()))) "rbac_denied")
  end;
  if has_feature "metrics" then
    test "action-keys.metrics_action_counted_apart" (fun () ->
        let h = make_client [("metrics", empty_map ())] in
        ignore (episode h (record ())); ignore (episode h (audio ())); ignore (episode h (audio ()));
        let m = track h "metrics" in
        check_vnum "total" (getpath_s m "total.count") 3.;
        check_vnum "plain" (getp (getp (getp m "ops") "episode.load") "count") 1.;
        check_vnum "action" (getp (getp (getp m "ops") "episode.load:audio") "count") 2.);
  if has_feature "audit" then
    test "action-keys.audit_record_names_action" (fun () ->
        let h = make_client [("audit", empty_map ())] in
        ignore (episode h (record ())); ignore (episode h (audio ()));
        match getp (track h "audit") "records" with
        | List r ->
          let r0 = List.nth !r 0 and r1 = List.nth !r 1 in
          check "plain has no action" (not (has_key r0 "action"));
          check_vstr "plain op" (getp r0 "op") "load";
          check_vstr "action" (getp r1 "action") "audio";
          check_vstr "action op" (getp r1 "op") "load"
        | _ -> failwith "no records");
  if has_feature "cost" then
    test "action-keys.cost_action_priced_apart" (fun () ->
        let sunk = ref [] in
        let sink = vfunc1 (fun v -> sunk := !sunk @ [v]; Noval) in
        let h = make_client [("cost", jo [
            ("rates", jo [("episode.load", Num 1.); ("episode.load:audio", Num 5.)]);
            ("sink", sink)])] in
        ignore (episode h (record ())); ignore (episode h (audio ()));
        let c = track h "cost" in
        let ops = getp c "ops" in
        check_vnum "total" (getpath_s c "total.amount") 6.;
        check_vnum "plain calls" (getp (getp ops "episode.load") "calls") 1.;
        check_vnum "plain amount" (getp (getp ops "episode.load") "amount") 1.;
        check_vnum "action calls" (getp (getp ops "episode.load:audio") "calls") 1.;
        check_vnum "action amount" (getp (getp ops "episode.load:audio") "amount") 5.;
        check "plain sink" (not (has_key (List.nth !sunk 0) "action"));
        check_vstr "action sink" (getp (List.nth !sunk 1) "action") "audio";
        check_vstr "last" (getp (getp c "last") "action") "audio");

  (* An action holding a registered secret is cleaned wherever a consumer
     reads it; a rule still matches the raw action. *)
  let secret = "ACTSECRET77" in
  let secret_action () = jo [("$action", Str secret); ("id", Str "e1")] in
  let secret_options ?(keys = Noval) active =
    let cl = Sdk_client.test () in
    let cleanopts = jo [("active", Bool active); ("values", lst [Str secret])] in
    (match keys with List _ -> setp cleanopts "keys" keys | _ -> ());
    let ctx = cl.cl_utility.u_make_context
        { (Sdk_runtime.default_ctxspec ()) with cs_opname = Some "load";
          cs_options = Some (at_path (jo [("clean", cleanopts)])) } cl.cl_rootctx in
    ctx.c_config <- jo [("options", empty_map ())];
    let opts = cl.cl_utility.u_make_options ctx in
    (opts, ctx.c_cleancfg) in
  let secret_client active features =
    let (options, cleancfg) = secret_options active in
    make_client ~options ~cleancfg features in
  let key_names v = match v with Map m -> List.map fst m.entries | _ -> [] in
  let holds_secret ops = List.exists (fun k -> contains k secret) (key_names ops) in
  if has_feature "rbac" then
    test "action-keys.rbac_secret_action_cleaned" (fun () ->
        let (options, cleancfg) = secret_options true in
        let h = make_client ~options ~cleancfg [("rbac", jo [
            ("rules", jo [("episode.load:" ^ secret, Str "audio")]);
            ("permissions", ja [Str "audio"])])] in
        check "raw rule decides" (episode h (secret_action ())).or_ok;
        let last = getp (track h "rbac") "last" in
        check_vstr "masked" (getp last "action") (vs_str (getp cleancfg "mask"));
        check_vstr "required" (getp last "required") "audio";
        let plain = secret_client false [("rbac", jo [
            ("rules", jo [("episode.load:audio", Str "audio")]); ("permissions", ja [Str "audio"])])] in
        check "plain ok" (episode plain (audio ())).or_ok;
        check_vstr "plain action" (getp (getp (track plain "rbac") "last") "action") "audio");
  if has_feature "metrics" then
    test "action-keys.metrics_secret_action_cleaned" (fun () ->
        let h = secret_client true [("metrics", empty_map ())] in
        ignore (episode h (secret_action ())); ignore (episode h (audio ()));
        let ops = getp (track h "metrics") "ops" in
        check "no secret key" (not (holds_secret ops));
        check_vnum "plain name" (getp (getp ops "episode.load:audio") "count") 1.;
        let off = secret_client false [("metrics", empty_map ())] in
        ignore (episode off (secret_action ()));
        check "clean off" (holds_secret (getp (track off "metrics") "ops")));
  if has_feature "cost" then
    test "action-keys.cost_secret_action_cleaned" (fun () ->
        let h = secret_client true [("cost", jo [
            ("rates", jo [("episode.load:" ^ secret, Num 7.); ("episode.load:audio", Num 5.)])])] in
        ignore (episode h (secret_action ())); ignore (episode h (audio ()));
        let c = track h "cost" in
        check "no secret key" (not (holds_secret (getp c "ops")));
        check_vnum "raw rate decides" (getpath_s c "total.amount") 12.;
        check_vnum "plain name" (getp (getp (getp c "ops") "episode.load:audio") "amount") 5.);
  if has_feature "rbac" && has_feature "metrics" && has_feature "cost" then
    test "action-keys.sensitive_action_key_masked" (fun () ->
        let (options, cleancfg) = secret_options ~keys:(lst [Str "action"]) true in
        let mask = vs_str (getp cleancfg "mask") in
        let h = make_client ~options ~cleancfg [
            ("rbac", jo [("rules", jo [("episode.load:audio", Str "audio")]); ("permissions", ja [Str "audio"])]);
            ("metrics", empty_map ());
            ("cost", jo [("rates", jo [("episode.load:audio", Num 5.)])])] in
        check "raw rule decides" (episode h (audio ())).or_ok;
        check_vstr "rbac masked" (getp (getp (track h "rbac") "last") "action") mask;
        check "metrics name" (key_names (getp (track h "metrics") "ops") = ["episode.load:" ^ mask]);
        check "cost name" (key_names (getp (track h "cost") "ops") = ["episode.load:" ^ mask]));

  (* ---------------- metrics ---------------- *)
  if fh_present "metrics" then begin
    test "metrics.counts_ok_err_per_op" (fun () ->
        let h = make_client [("netsim", jo [("failTimes", Num 1.); ("failStatus", Num 500.)]); ("metrics", empty_map ())] in
        ignore (op h ~op:"load" ()); ignore (op h ~op:"load" ()); ignore (op h ~op:"list" ());
        let m = track h "metrics" in
        check_vnum "count" (getpath_s m "total.count") 3.;
        check_vnum "ok" (getpath_s m "total.ok") 2.;
        check_vnum "err" (getpath_s m "total.err") 1.;
        check_vnum "load count" (getp (getp (getp m "ops") "widget.load") "count") 2.);
    test "metrics.injected_clock_duration" (fun () ->
        let c = make_clock () in
        let server _ _ _ = clock_advance c 25.; (make_response 200 (jo [("ok", Bool true)]), None) in
        let h = make_client ~server [("metrics", jo [("now", clock_now_fn c)])] in
        ignore (op h ~op:"load" ());
        check_vnum "totalMs" (getpath_s (track h "metrics") "total.totalMs") 25.;
        check_vnum "maxMs" (getpath_s (track h "metrics") "total.maxMs") 25.);
    test "metrics.inactive" (fun () ->
        let h = make_client [("metrics", jo [("active", Bool false)])] in
        ignore (op h ~op:"load" ());
        check_vnum "count" (getpath_s (track h "metrics") "total.count") 0.)
  end;

  (* ---------------- sensitive names ---------------- *)
  (* clean masks a value by the name of its field, and an operation or an
     actor is no field: a name holding a sensitive word reaches the sink in
     full. *)
  if fh_present "metrics" then
    test "sensitive-names.metrics_sink_gets_each_such_operation" (fun () ->
        let seen = ref [] in
        let sink = vfunc1 (fun v -> seen := !seen @ [v]; Noval) in
        let h = make_client [("metrics", jo [("sink", sink)])] in
        ignore (op h ~op:"list" ~entity:"api_key_scope" ());
        ignore (op h ~op:"load" ~entity:"token" ());
        check_int "sink calls" (List.length !seen) 2;
        let last = List.nth !seen 1 in
        let ops = getp last "ops" in
        check_vnum "api_key_scope.list" (getp (getp ops "api_key_scope.list") "count") 1.;
        check_vnum "token.load" (getp (getp ops "token.load") "count") 1.;
        check_vnum "total" (getp (getp last "total") "count") 2.);
  if fh_present "cost" then
    test "sensitive-names.cost_sink_gets_each_such_actor_and_operation" (fun () ->
        let sunk = ref [] in
        let sink = vfunc1 (fun v -> sunk := !sunk @ [v]; Noval) in
        let h = make_client [("cost", jo [("unit", Num 1.); ("sink", sink)])] in
        ignore (op h ~op:"list" ~entity:"api_key_scope" ~ctrl:(jo [("actor", Str "token-bot")]) ());
        check_int "sunk" (List.length !sunk) 1;
        check_vstr "entity" (getp (List.nth !sunk 0) "entity") "api_key_scope";
        check_vstr "actor" (getp (List.nth !sunk 0) "actor") "token-bot";
        let c = track h "cost" in
        let o = getp (getp c "ops") "api_key_scope.list" in
        check_vnum "op calls" (getp o "calls") 1.;
        check_vnum "op amount" (getp o "amount") 1.;
        let a = getp (getp c "actors") "token-bot" in
        check_vnum "actor calls" (getp a "calls") 1.;
        check_vnum "actor amount" (getp a "amount") 1.);

  (* ---------------- telemetry ---------------- *)
  if fh_present "telemetry" then begin
    test "telemetry.keeps_the_last_max_spans" (fun () ->
        List.iter (fun (records, kept, options) ->
            let exported = ref 0 in
            let h = make_client [("telemetry", jo (("exporter", vfunc1 (fun _ -> incr exported; Noval)) :: options))] in
            for n = 1 to records do ignore (op h ~op:"load" ~entity:("w" ^ string_of_int n) ()) done;
            let spans = getp (track h "telemetry") "spans" in
            check_int "exported" !exported records;
            check_int "spans" (size spans) kept;
            check_vnum "active" (getp (track h "telemetry") "active") 0.;
            check "the oldest span" (veq (oldest spans "name") (if kept > 0 then Str "w2.load" else Noval)))
          max_cases);
    test "telemetry.opens_spans_propagates" (fun () ->
        let (srv, calls) = recording_server () in
        let exported = ref [] in
        let h = make_client ~server:srv [("telemetry", jo [("exporter", vfunc1 (fun s -> exported := !exported @ [s]; Noval))])] in
        let r = op h ~op:"load" () in
        check "ok" r.or_ok;
        check_int "spans" (size (getp (track h "telemetry") "spans")) 1;
        check_int "exported" (List.length !exported) 1;
        let span0 = getelem (getp (track h "telemetry") "spans") (Num 0.) in
        let sent = getp (getp (List.nth !calls 0) "fetchdef") "headers" in
        check "trace hdr" (veq (getp sent "X-Trace-Id") (getp span0 "traceId"));
        let tp = vs_str (getp sent "traceparent") in
        check "traceparent" (String.length tp > 6 && String.sub tp 0 3 = "00-" && String.sub tp (String.length tp - 3) 3 = "-01"));
    test "telemetry.failed_span" (fun () ->
        let h = make_client [("netsim", jo [("failTimes", Num 1.); ("failStatus", Num 500.)]); ("telemetry", empty_map ())] in
        ignore (op h ~op:"load" ());
        let span0 = getelem (getp (track h "telemetry") "spans") (Num 0.) in
        check "ok false" (getp span0 "ok" = Bool false));
    test "telemetry.closes_once" (fun () ->
        let h = make_client [("netsim", jo [("failTimes", Num 1.); ("failStatus", Num 500.)]); ("telemetry", empty_map ())] in
        ignore (op h ~op:"load" ());
        check_int "spans" (size (getp (track h "telemetry") "spans")) 1;
        check_vnum "active" (getp (track h "telemetry") "active") 0.);
    test "telemetry.injected_idgen_clock" (fun () ->
        let h = make_client [("telemetry", jo [("idgen", vfunc1 (fun v -> Str (vs_str v ^ "-X"))); ("now", vfunc0 (fun () -> Num 5.))])] in
        ignore (op h ~op:"load" ());
        let span0 = getelem (getp (track h "telemetry") "spans") (Num 0.) in
        check_vstr "traceId" (getp span0 "traceId") "trace-X";
        check_vnum "duration" (getp span0 "durationMs") 0.);
    test "telemetry.default_id" (fun () ->
        let h = make_client [("telemetry", empty_map ())] in
        ignore (op h ~op:"load" ());
        let tid = vs_str (getp (getelem (getp (track h "telemetry") "spans") (Num 0.)) "traceId") in
        let hex = String.for_all (fun c -> (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) in
        check "w3c trace id" (String.length tid = 32 && hex tid && String.exists (fun c -> c <> '0') tid));
    test "telemetry.inactive" (fun () ->
        let h = make_client [("telemetry", jo [("active", Bool false)])] in
        ignore (op h ~op:"load" ());
        check_int "spans" (size (getp (track h "telemetry") "spans")) 0)
  end;

  (* ---------------- debug ---------------- *)
  if fh_present "debug" then begin
    test "debug.a_max_of_zero_or_below_keeps_nothing" (fun () ->
        List.iter (fun bound ->
            let seen = ref 0 in
            let h = make_client [("debug", jo [("max", Num bound); ("onEntry", vfunc1 (fun _ -> incr seen; Noval))])] in
            ignore (op h ~op:"load" ());
            ignore (op h ~op:"list" ());
            check_int "entries" (size (getp (track h "debug") "entries")) 0;
            check_int "seen" !seen 2) [0.; -1.]);
    test "debug.redacted_trace_max_onentry" (fun () ->
        let seen = ref [] in
        let h = make_client [("debug", jo [("max", Num 1.); ("onEntry", vfunc1 (fun e -> seen := !seen @ [e]; Noval))])] in
        ignore (op h ~op:"load" ~headers:[("authorization", Str "Bearer secret")] ());
        ignore (op h ~op:"list" ());
        check_int "entries" (size (getp (track h "debug") "entries")) 1;
        check_int "seen" (List.length !seen) 2;
        check_vstr "redacted" (getp (getp (List.nth !seen 0) "headers") "authorization") "[redacted]");
    test "debug.captures_failures" (fun () ->
        let h = make_client [("netsim", jo [("failTimes", Num 1.); ("failStatus", Num 500.)]); ("debug", empty_map ())] in
        ignore (op h ~op:"load" ());
        let e0 = getelem (getp (track h "debug") "entries") (Num 0.) in
        check "ok false" (getp e0 "ok" = Bool false);
        check_vnum "status" (getp e0 "status") 500.);
    test "debug.injected_clock_custom_redact" (fun () ->
        let h = make_client [("debug", jo [("now", vfunc0 (fun () -> Num 7.)); ("redact", ja [Str "x-secret"])])] in
        ignore (op h ~op:"load" ~headers:[("x-secret", Str "hide"); ("x-ok", Str "show")] ());
        let e0 = getelem (getp (track h "debug") "entries") (Num 0.) in
        check_vstr "secret" (getp (getp e0 "headers") "x-secret") "[redacted]";
        check_vstr "ok hdr" (getp (getp e0 "headers") "x-ok") "show";
        check_vnum "duration" (getp e0 "durationMs") 0.);
    test "debug.inactive" (fun () ->
        let h = make_client [("debug", jo [("active", Bool false)])] in
        ignore (op h ~op:"load" ());
        check_int "entries" (size (getp (track h "debug") "entries")) 0);
    test "debug.trace_context_spec_fetchdef" (fun () ->
        let off = make_client [("debug", empty_map ())] in
        ignore (op off ~op:"load" ());
        let e0 = getelem (getp (track off "debug") "entries") (Num 0.) in
        check "trace off by default" (getp e0 "trace" = Noval);
        let h = make_client [("debug", jo [("trace", Bool true)])] in
        ignore (op h ~op:"create" ~reqdata:(jo [("name", Str "w1")]) ~query:(jo [("q", Str "x")])
                  ~body:(jo [("name", Str "w1")])
                  ~headers:[("authorization", Str "Bearer secret"); ("x-plain", Str "kept")] ());
        let trace = getp (getelem (getp (track h "debug") "entries") (Num 0.)) "trace" in
        let context = getp trace "context" and spec = getp trace "spec"
        and fetchdef = getp trace "fetchdef" in
        check_vstr "context op" (getp context "op") "create";
        check "reqdata names" (getp context "reqdata" = ja [Str "name"]);
        check_vstr "spec method" (getp spec "method") "POST";
        check_vstr "spec query" (getp (getp spec "query") "q") "x";
        check_vstr "spec body" (getp (getp spec "body") "name") "w1";
        check_vstr "spec auth" (getp (getp spec "headers") "authorization") "[redacted]";
        check_vstr "fetchdef method" (getp fetchdef "method") "POST";
        let url = match getp fetchdef "url" with Str s -> s | _ -> "" in
        let rec has i = i + 3 <= String.length url && (String.sub url i 3 = "q=x" || has (i + 1)) in
        check "fetchdef url" (has 0);
        check_vstr "fetchdef headers" (getp (getp fetchdef "headers") "x-plain") "kept");
    test "debug.trace_body_size_never_a_sensitive_field" (fun () ->
        let field = "CANARY-PW-j4k8m2n6p0" in
        let seen = ref [] in
        let (srv, calls) = recording_server () in
        let h = make_client ~server:srv
            [("debug", jo [("trace", Bool true); ("onEntry", vfunc1 (fun e -> seen := !seen @ [e]; Noval))])] in
        let data = jo [("name", Str "w1"); ("password", Str field)] in
        ignore (op h ~op:"create" ~reqdata:data ~body:data ());
        let sent = vs_str (getp (getp (List.nth !calls 0) "fetchdef") "body") in
        let contains s sub =
          let n = String.length sub in
          let rec at i = i + n <= String.length s && (String.sub s i n = sub || at (i + 1)) in
          at 0 in
        check "the transport was handed the field" (contains sent field);
        let entries = getp (track h "debug") "entries" in
        List.iter (fun out ->
            let text = jsonify out in
            check "the trace was rendered" (contains text "fetchdef");
            check "a field under a sensitive name never leaves" (not (contains text field)))
          (entries :: !seen);
        let fetchdef = getp (getp (getelem entries (Num 0.)) "trace") "fetchdef" in
        check_vnum "bodySize" (getp fetchdef "bodySize") (float_of_int (String.length sent));
        check "no body in the fetch definition" (getp fetchdef "body" = Noval))
  end;

  (* ---------------- audit ---------------- *)
  if fh_present "audit" then begin
    test "audit.a_max_of_zero_or_below_keeps_nothing" (fun () ->
        List.iter (fun bound ->
            let sunk = ref 0 in
            let h = make_client [("audit", jo [("max", Num bound); ("sink", vfunc1 (fun _ -> incr sunk; Noval))])] in
            ignore (op h ~op:"load" ());
            ignore (op h ~op:"list" ());
            check_int "records" (size (getp (track h "audit") "records")) 0;
            check_int "sunk" !sunk 2) [0.; -1.]);
    test "audit.one_record_per_op" (fun () ->
        let sink = ref [] in
        let h = make_client [("netsim", jo [("failTimes", Num 1.); ("failStatus", Num 500.)]); ("audit", jo [("actor", Str "svc"); ("sink", vfunc1 (fun r -> sink := !sink @ [r]; Noval)); ("max", Num 5.)])] in
        ignore (op h ~op:"remove" ~path:"/w/1" ());
        ignore (op h ~op:"load" ~ctrl:(jo [("actor", Str "per-call")]) ());
        let recs = getp (track h "audit") "records" in
        check_int "records" (size recs) 2;
        check_vstr "0 outcome" (getp (getelem recs (Num 0.)) "outcome") "error";
        check_vstr "0 actor" (getp (getelem recs (Num 0.)) "actor") "svc";
        check_vstr "1 actor" (getp (getelem recs (Num 1.)) "actor") "per-call";
        check_vstr "1 outcome" (getp (getelem recs (Num 1.)) "outcome") "ok";
        check_int "sink" (List.length !sink) 2);
    test "audit.default_actor_clock" (fun () ->
        let h = make_client [("audit", jo [("now", vfunc0 (fun () -> Num 42.))])] in
        ignore (op h ~op:"load" ());
        let r0 = getelem (getp (track h "audit") "records") (Num 0.) in
        check_vstr "actor" (getp r0 "actor") "anonymous";
        check_vnum "ts" (getp r0 "ts") 42.;
        check_vstr "entity" (getp r0 "entity") "widget";
        check_vstr "op" (getp r0 "op") "load";
        check_vnum "seq" (getp r0 "seq") 1.;
        check "corr" (not (is_nullish (getp r0 "correlationId"))));
    test "audit.max_bounds" (fun () ->
        let h = make_client [("audit", jo [("max", Num 2.)])] in
        ignore (op h ~op:"load" ()); ignore (op h ~op:"load" ()); ignore (op h ~op:"load" ());
        check_int "records" (size (getp (track h "audit") "records")) 2);
    test "audit.inactive" (fun () ->
        let h = make_client [("audit", jo [("active", Bool false)])] in
        ignore (op h ~op:"load" ());
        check_int "records" (size (getp (track h "audit") "records")) 0)
  end;

  (* ---------------- one call, one id ---------------- *)
  if has_feature "telemetry" && has_feature "debug" && has_feature "audit" then begin
    test "telemetry_debug_audit.one_context_id" (fun () ->
        let h = make_client [("telemetry", empty_map ()); ("debug", empty_map ()); ("audit", empty_map ())] in
        ignore (op h ~op:"load" ());
        ignore (op h ~op:"list" ());
        let ids recs = ja (List.init (size recs) (fun i -> getp (getelem recs (Num (float_of_int i))) "correlationId")) in
        let calls = ids (getp (track h "audit") "records") in
        check_int "records" (size calls) 2;
        check ("string ids " ^ stringify calls)
          (List.for_all (function Str s -> s <> "" | _ -> false) (match calls with List r -> !r | _ -> []));
        check "one id per call" (not (veq (getelem calls (Num 0.)) (getelem calls (Num 1.))));
        check "span ids" (veq (ids (getp (track h "telemetry") "spans")) calls);
        check "debug entry ids" (veq (ids (getp (track h "debug") "entries")) calls))
  end;

  (* ---------------- clienttrack ---------------- *)
  if fh_present "clienttrack" then begin
    test "clienttrack.stable_id_ua" (fun () ->
        let (srv, calls) = recording_server () in
        let h = make_client ~server:srv [("clienttrack", jo [("clientName", Str "Acme"); ("clientVersion", Str "2.0.0")])] in
        ignore (op h ~op:"load" ()); ignore (op h ~op:"load" ());
        let h0 = getp (getp (List.nth !calls 0) "fetchdef") "headers" in
        let h1 = getp (getp (List.nth !calls 1) "fetchdef") "headers" in
        check_vstr "ua" (getp h0 "User-Agent") "Acme/2.0.0";
        check "same client id" (veq (getp h0 "X-Client-Id") (getp h1 "X-Client-Id"));
        check "diff request id" (not (veq (getp h0 "X-Request-Id") (getp h1 "X-Request-Id")));
        check_vnum "requests" (getp (track h "clienttrack") "requests") 2.);
    test "clienttrack.no_clobber_ua" (fun () ->
        let (srv, calls) = recording_server () in
        let h = make_client ~server:srv [("clienttrack", empty_map ())] in
        ignore (op h ~op:"load" ~headers:[("User-Agent", Str "mine")] ());
        check_vstr "ua" (getp (getp (getp (List.nth !calls 0) "fetchdef") "headers") "User-Agent") "mine");
    test "clienttrack.injected_idgen_session" (fun () ->
        let (srv, calls) = recording_server () in
        let h = make_client ~server:srv [("clienttrack", jo [("sessionId", Str "S1"); ("idgen", vfunc1 (fun v -> Str (vs_str v ^ "-1")))])] in
        ignore (op h ~op:"load" ());
        let hd = getp (getp (List.nth !calls 0) "fetchdef") "headers" in
        check_vstr "cid" (getp hd "X-Client-Id") "S1";
        check_vstr "rid" (getp hd "X-Request-Id") "request-1");
    test "clienttrack.inactive" (fun () ->
        let (srv, calls) = recording_server () in
        let h = make_client ~server:srv [("clienttrack", jo [("active", Bool false)])] in
        ignore (op h ~op:"load" ());
        check "no cid" (is_nullish (getp (getp (getp (List.nth !calls 0) "fetchdef") "headers") "X-Client-Id")))
  end;

  (* ---------------- paging ---------------- *)
  if fh_present "paging" then begin
    let has s sub =
      let hl = String.length s and nl = String.length sub in
      let rec go i = if i + nl > hl then false else if String.sub s i nl = sub then true else go (i + 1) in nl = 0 || go 0 in
    (* What the config says of a list's paging, the answer the list gets, the
     * requests it sends and the record it leaves. One with `answers` gets them
     * in turn, and its record is that of the last one. *)
    let paging_cases = Sdk_json.json_read {|
[
  {"name": "a cursor at another path", "page": {"cursor": "body.meta.after"},
    "res": {"cursor": "c1", "meta": {"after": "c2"}},
    "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": "c2", "hasMore": true}},
  {"name": "no cursor at its path", "page": {"cursor": "body.meta.after"},
    "res": {"cursor": "c1", "meta": {"after": ""}},
    "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a cursor in the body", "fields": ["about", "cursor", "limit"],
    "options": {"limit": 5}, "body": {"about": "x"}, "res": {"next_cursor": "c2"},
    "urls": ["/w", "/w"], "paging": {"cursor": "c2", "hasMore": true},
    "bodies": [{"about": "x", "limit": 5}, {"about": "x", "cursor": "c2", "limit": 5}]},
  {"name": "a page number in the body", "fields": ["page"], "res": {"next_page": 2},
    "urls": ["/w", "/w"], "paging": {"nextPage": 2, "hasMore": true},
    "bodies": [{"page": 1}, {"page": 2}]},
  {"name": "a more flag that wins over a cursor",
    "page": {"cursor": "body.page.end", "more": "body.page.more"},
    "res": {"has_more": true, "page": {"end": "c9", "more": false}},
    "urls": ["/w"], "paging": {"cursor": "c9", "hasMore": false}},
  {"name": "a total", "page": {"total": "body.meta.count"},
    "res": {"meta": {"count": 240}},
    "urls": ["/w"], "paging": {"totalCount": 240, "hasMore": false}},
  {"name": "a total the header states", "page": {"total": "body.meta.count"},
    "headers": {"x-total-count": "5"}, "res": {"meta": {"count": 240}},
    "urls": ["/w"], "paging": {"totalCount": 5, "hasMore": false}},
  {"name": "a relative next link at another path", "page": {"next": "body.links.next"},
    "options": {"next": "url"}, "res": {"links": {"next": "?after=2"}},
    "urls": ["/w", "/w?after=2"], "paging": {"next": "/w?after=2", "hasMore": true}},
  {"name": "a route that takes a cursor", "query": ["cursor"],
    "res": {}, "urls": ["/w"], "paging": {"hasMore": false}},
  {"name": "a route that takes a cursor and a page number", "query": ["cursor", "page"],
    "res": {}, "urls": ["/w?page=1"], "paging": {"hasMore": false}},
  {"name": "a blank cursor",
    "answers": [{"res": {"next_cursor": "c2"}}, {"res": {"next_cursor": " "}}],
    "urls": ["/w", "/w?cursor=c2"],
    "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
  {"name": "a blank header",
    "answers": [{"res": {}, "headers": {"x-next-page": "2"}},
      {"res": {}, "headers": {"x-next-page": "", "x-total-count": ""}}],
    "urls": ["/w", "/w?page=2"],
    "paging": {"nextPage": null, "totalCount": null, "hasMore": false}},
  {"name": "a cursor of 0", "query": ["cursor"],
    "answers": [{"res": {"next_cursor": 7}}, {"res": {"next_cursor": 0}}],
    "urls": ["/w", "/w?cursor=7"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a next page of 0",
    "answers": [{"res": {}, "headers": {"x-next-page": "2"}},
      {"res": {}, "headers": {"x-next-page": "0"}}],
    "urls": ["/w", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
  {"name": "a next page of false",
    "answers": [{"res": {"next_page": 2}}, {"res": {"next_page": false}}],
    "urls": ["/w", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
  {"name": "more pages by their number", "query": ["page"],
    "answers": [{"res": {"has_more": true}}, {"res": {"has_more": true}},
      {"res": {"has_more": false}}],
    "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "more pages by their number in the body", "fields": ["page"],
    "answers": [{"res": {"has_more": true}}, {"res": {"has_more": false}}],
    "urls": ["/w", "/w"], "paging": {"nextPage": null, "hasMore": false},
    "bodies": [{"page": 1}, {"page": 2}]},
  {"name": "more pages and nothing to ask with",
    "answers": [{"res": {"has_more": true}}],
    "urls": ["/w"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": true}},
  {"name": "a link to the page just asked for", "query": ["page"], "options": {"limit": 5},
    "answers": [{"res": {"next": "/w?page=1"}}],
    "urls": ["/w?limit=5&page=1"],
    "paging": {"next": "/w?page=1", "hasMore": false, "unreachable": true}},
  {"name": "the page number just asked for", "query": ["page"],
    "answers": [{"res": {"next_page": 2}}, {"res": {"next_page": 2}}],
    "urls": ["/w?page=1", "/w?page=2"],
    "paging": {"nextPage": 2, "hasMore": false, "unreachable": true}},
  {"name": "a cursor that comes back",
    "answers": [{"res": {"next_cursor": "c2"}}, {"res": {"next_cursor": "c2"}}],
    "urls": ["/w", "/w?cursor=c2"],
    "paging": {"cursor": "c2", "hasMore": false, "unreachable": true}},
  {"name": "a scroll until a page is empty", "query": ["cursor"],
    "page": {"cursor": "headers.x-cursor"},
    "answers": [{"res": [1], "headers": {"x-cursor": "s1"}},
      {"res": [2], "headers": {"x-cursor": "s1"}},
      {"res": [], "headers": {"x-cursor": "s1"}}],
    "urls": ["/w", "/w?cursor=s1", "/w?cursor=s1"],
    "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
  {"name": "an empty page with a new cursor", "query": ["cursor"],
    "page": {"cursor": "headers.x-cursor"},
    "answers": [{"res": [], "headers": {"x-cursor": "c2"}}, {"res": [1], "headers": {}}],
    "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a link beside the cursor just asked for", "query": ["cursor"],
    "answers": [{"res": {"next_cursor": "c2"}},
      {"res": {"cursor": "c2", "next": "/w?cursor=c3"}}, {"res": {"cursor": "c3"}}],
    "urls": ["/w", "/w?cursor=c2", "/w?cursor=c3"],
    "paging": {"cursor": null, "hasMore": false}},
  {"name": "a page number beside a cursor the route does not declare", "query": ["page"],
    "answers": [{"res": {"next_cursor": "c2", "next_page": 2}}, {"res": {}}],
    "urls": ["/w?page=1", "/w?page=2"], "paging": {"hasMore": false}},
  {"name": "a cursor beside an empty next cursor",
    "answers": [{"res": {"cursor": "c1", "next_cursor": null}}],
    "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a link to another origin",
    "answers": [{"res": {"next": "https://other.test/w?page=2"}}],
    "urls": ["/w"],
    "paging": {"next": null, "foreign": "https://other.test/w?page=2",
      "hasMore": false, "unreachable": true}},
  {"name": "a URL for the next page",
    "answers": [{"res": {"next_page": "http://api.test/w?page=2"}}, {"res": {"next_page": null}}],
    "urls": ["/w", "/w?page=2"], "paging": {"next": null, "nextPage": null, "hasMore": false}},
  {"name": "a path for the next page",
    "answers": [{"res": {"nextPage": "/w?after=2"}}, {"res": {"nextPage": ""}}],
    "urls": ["/w", "/w?after=2"], "paging": {"next": null, "nextPage": null, "hasMore": false}},
  {"name": "a page number where a next is a link", "options": {"next": "url"},
    "answers": [{"res": {"next_page": "2"}}, {"res": {}}],
    "urls": ["/w", "/w?page=2"], "paging": {"next": null, "hasMore": false}},
  {"name": "a next that is a page number", "query": ["page"],
    "answers": [{"res": {"next": 2}}, {"res": {"next": "3"}}, {"res": {"next": null}}],
    "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
    "paging": {"cursor": null, "nextPage": null, "hasMore": false}},
  {"name": "a page number at another path", "page": {"next": "body.meta.next"}, "query": ["page"],
    "answers": [{"res": {"meta": {"next": 2}}}, {"res": {"meta": {"next": null}}}],
    "urls": ["/w?page=1", "/w?page=2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a number on a route that takes a cursor", "query": ["cursor", "page"],
    "answers": [{"res": {"next": 2}}, {"res": {"next": null}}],
    "urls": ["/w?page=1", "/w?cursor=2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a number the option reads as a cursor", "options": {"next": "cursor"}, "query": ["page"],
    "answers": [{"res": {"next": 2}}, {"res": {"next": null}}],
    "urls": ["/w?page=1", "/w?cursor=2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a link inside a next",
    "answers": [{"res": {"next": {"href": "?after=2"}}}, {"res": {"next": {"url": "/w?after=3"}}},
      {"res": {"next": {"page": 4}}}],
    "urls": ["/w", "/w?after=2", "/w?after=3"],
    "paging": {"next": null, "cursor": null, "hasMore": false}},
  {"name": "a link inside an object at another path", "page": {"next": "body._links.next"},
    "answers": [{"res": {"_links": {"next": {"href": "?page=2"}}}}, {"res": {"_links": {}}}],
    "urls": ["/w", "/w?page=2"], "paging": {"next": null, "cursor": null, "hasMore": false}},
  {"name": "a next that is a flag", "query": ["page"],
    "answers": [{"res": {"next": true}}, {"res": {"next": false}}],
    "urls": ["/w?page=1", "/w?page=2"], "paging": {"cursor": null, "nextPage": null, "hasMore": false}},
  {"name": "a flag where the cursor belongs", "page": {"cursor": "body.meta.after"},
    "answers": [{"res": {"meta": {"after": true}}}],
    "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "an object where a cursor goes in the query", "query": ["cursor"],
    "answers": [{"res": {"next_cursor": {"id": 5}}}],
    "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "an object where a cursor goes in the body", "fields": ["about", "cursor"],
    "body": {"about": "x"},
    "answers": [{"res": {"next_cursor": {"id": 5}}}, {"res": {"next_cursor": [6]}},
      {"res": {"next_cursor": {}}}],
    "urls": ["/w", "/w", "/w"], "paging": {"cursor": null, "hasMore": false},
    "bodies": [{"about": "x"}, {"about": "x", "cursor": {"id": 5}}, {"about": "x", "cursor": [6]}]},
  {"name": "a page count", "query": ["page"],
    "answers": [{"res": {"totalPages": 3}}, {"res": {"totalPages": 3}}, {"res": {"totalPages": 3}}],
    "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count at another path", "page": {"pages": "body.meta.of"}, "fields": ["page"],
    "answers": [{"res": {"total_pages": 1, "meta": {"of": "3"}}}, {"res": {"total_pages": 9, "meta": {}}}],
    "urls": ["/w", "/w"], "paging": {"nextPage": null, "hasMore": false},
    "bodies": [{"page": 1}, {"page": 2}]},
  {"name": "a page size and a total", "page": {"total": "body.total"}, "query": ["page"],
    "options": {"startPage": 5}, "answers": [{"res": {"pages": [3], "limit": 2, "total": 4}},
      {"res": {"pages": [3], "limit": 2, "total": 4}}],
    "urls": ["/w?page=5", "/w?page=6"], "paging": {"totalCount": 4, "nextPage": null, "hasMore": false}},
  {"name": "a page size at another path", "page": {"size": "body.meta.size"}, "query": ["page"],
    "answers": [{"res": {"meta": {"size": 2}}, "headers": {"x-total-count": "3"}},
      {"res": {"meta": {"size": 2}}, "headers": {"x-total-count": "3"}}],
    "urls": ["/w?page=1", "/w?page=2"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
  {"name": "a page size that only the request states", "options": {"limit": 2}, "query": ["page"],
    "answers": [{"res": {"size": 2}, "headers": {"x-total-count": "3"}}],
    "urls": ["/w?limit=2&page=1"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
  {"name": "a page size of 0", "query": ["page"],
    "answers": [{"res": {"pageSize": 0}, "headers": {"x-total-count": "3"}}],
    "urls": ["/w?page=1"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
  {"name": "an empty page before the last", "page": {"pages": "headers.x-pages"}, "query": ["page"],
    "answers": [{"res": [1], "headers": {"x-pages": "3"}}, {"res": [], "headers": {"x-pages": "3"}}],
    "urls": ["/w?page=1", "/w?page=2"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a next link whose URL holds a comma", "query": ["page"],
    "answers": [{"res": {"id": 3}, "headers": {"link": "</w,x?page=2>; rel=next"}}, {"res": {"id": 3}}],
    "urls": ["/w?page=1", "/w,x?page=2"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a next page given as an object", "query": ["page"],
    "answers": [{"res": {"next_page": {"offset": "b", "path": "/w?offset=b", "uri": "http://api.test/w?offset=b"}}},
      {"res": {"nextPage": {"href": "/w?offset=c"}}}, {"res": {"next_page": null}}],
    "urls": ["/w?page=1", "/w?offset=b", "/w?offset=c"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a next object that holds a uri, and one without a link", "query": ["page"],
    "answers": [{"res": {"next": {"uri": "/w?after=2"}}}, {"res": {"next_page": {"offset": "c"}}}],
    "urls": ["/w?page=1", "/w?after=2"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count beside a link that is not next", "query": ["page"],
    "answers": [{"res": {"last_page": 3}, "headers": {"link": "</w?page=1>; rel=prev"}}],
    "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count beside an empty header", "query": ["page"],
    "answers": [{"res": {"pageCount": 3}, "headers": {"x-next-page": ""}}],
    "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count beside a next of null", "query": ["page"],
    "answers": [{"res": {"totalPages": 3, "next": null}}],
    "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count beside a flag the model names", "page": {"more": "body.meta.more"},
    "query": ["page"], "answers": [{"res": {"totalPages": 3}}],
    "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count on a route that takes no page",
    "answers": [{"res": {"totalPages": 3}}],
    "urls": ["/w"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count from page 0", "page": {"pages": "headers.x-pages"}, "query": ["page"],
    "options": {"startPage": 0}, "answers": [{"res": [1, 2], "headers": {"x-pages": "3"}},
      {"res": [3, 4], "headers": {"x-pages": "3"}}, {"res": [5], "headers": {"x-pages": "3"}}],
    "urls": ["/w?page=0", "/w?page=1", "/w?page=2"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "the next page by its header from page 0", "query": ["page"], "options": {"startPage": 0},
    "answers": [{"res": [1, 2], "headers": {"x-next-page": "1"}},
      {"res": [3, 4], "headers": {"x-next-page": "2"}}, {"res": [5], "headers": {"x-next-page": ""}}],
    "urls": ["/w?page=0", "/w?page=1", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
  {"name": "a cursor under the name the model records", "query": ["marker"],
    "page": {"cursor": "body.next_marker", "param": {"cursor": "marker"}},
    "answers": [{"res": {"next_marker": "m2"}}, {"res": {"next_marker": ""}}],
    "urls": ["/w", "/w?marker=m2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a page number and a size under the names the model records", "options": {"limit": 2},
    "query": ["pageNumber", "perPage"], "page": {"param": {"page": "pageNumber", "limit": "perPage"}, "start": 0},
    "answers": [{"res": {"totalPages": 2}}, {"res": {"totalPages": 2}}],
    "urls": ["/w?pageNumber=0&perPage=2", "/w?pageNumber=1&perPage=2"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a name an option sets over the one the model records", "query": ["after", "marker"],
    "options": {"cursorParam": "after"}, "page": {"cursor": "body.next_marker", "param": {"cursor": "marker"}},
    "answers": [{"res": {"next_marker": "m2"}}, {"res": {"next_marker": null}}],
    "urls": ["/w", "/w?after=m2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a first page an option sets over the one the model records", "query": ["page"],
    "options": {"startPage": 1}, "page": {"start": 0}, "answers": [{"res": {"totalPages": 1}}],
    "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a place whose name holds a dot", "page": {"next": "body.@odata.nextLink"},
    "answers": [{"res": {"@odata.nextLink": "http://api.test/w?skip=2"}}, {"res": {}}],
    "urls": ["/w", "/w?skip=2"], "paging": {"next": null, "hasMore": false}},
  {"name": "a place inside another whose name holds a dot", "page": {"cursor": "body.meta.next.id"},
    "query": ["cursor"], "answers": [{"res": {"meta": {"next.id": "c2"}}}, {"res": {"meta": {}}}],
    "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a first page an option sets on a route that declares no page", "options": {"startPage": 1},
    "answers": [{"res": {"next_page": 2}}, {"res": {}}],
    "urls": ["/w?page=1", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
  {"name": "a first page an option sets on a route that takes a cursor", "options": {"startPage": 1},
    "query": ["cursor"], "answers": [{"res": {}}], "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "GraphQL cursors", "vars": ["after"], "body": {"query": "q"},
    "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": "c2", "hasNextPage": true}}}}},
      {"res": {"data": {"w": {"pageInfo": {"endCursor": "c3", "hasNextPage": false}}}}}],
    "urls": ["/w", "/w"], "paging": {"cursor": "c3", "hasMore": false, "unreachable": null},
    "bodies": [{"query": "q", "variables": {}}, {"query": "q", "variables": {"after": "c2"}}]},
  {"name": "a null GraphQL cursor", "vars": ["after"], "body": {"query": "q"},
    "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": null}}}}}],
    "urls": ["/w"], "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
  {"name": "a GraphQL cursor without its variable", "vars": [], "body": {"query": "q"},
    "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": "c2", "hasNextPage": true}}}}}],
    "urls": ["/w"], "paging": {"cursor": "c2", "hasMore": false, "unreachable": true}}
]
|} in
    let items v = match v with List l -> !l | _ -> [] in
    let graphql_point names =
      let vars = List.map (fun n -> jo [("name", n)]) names in
      let page = jo [("connpath", Str "data.w"); ("cursor", Str "pageInfo.endCursor");
                     ("more", Str "pageInfo.hasNextPage")] in
      jo [("kind", Str "graphql"); ("method", Str "POST");
          ("graphql", jo [("vars", ja vars); ("page", page)])] in
    (* A point as the generated config writes it. *)
    let http_point c =
      let transform = jo [("res", Str "`body.items`")] in
      (match getp c "page" with
       | Map _ as page ->
         let quoted part = (part, match getp page part with
             | Str path -> Str ("`" ^ path ^ "`")
             | held -> held) in
         setp transform "page" (jo (List.map quoted (keysof page)))
       | _ -> ());
      let query = List.map (fun n -> jo [("name", n); ("orig", n); ("kind", Str "query")])
          (items (getp c "query")) in
      let point = jo [("kind", Str "http"); ("method", Str "GET");
                      ("args", jo [("query", ja query)]); ("transform", transform)] in
      (match getp c "fields" with
       | List _ as fields -> setp point "method" (Str "POST"); setp point "fields" fields
       | _ -> ());
      point in
    let paging_point c = match getp c "vars" with
      | List names -> graphql_point !names
      | _ -> http_point c in
    let numbered = http_point (jo [("query", ja [Str "page"])]) in
    List.iter (fun c ->
        test ("paging.follows_what_the_config_says: " ^ vs_str (getp c "name")) (fun () ->
            let answers = match getp c "answers" with List l -> !l | _ -> [c] in
            let pages = List.length answers in
            let (srv, calls) = recording_server ~reply:(fun n _ ->
                let answer = List.nth answers (min n pages - 1) in
                let said = getp answer "headers" in
                let headers = List.map (fun k -> (k, getp said k)) (keysof said) in
                (make_response ~headers 200 (getp answer "res"), None)) () in
            let h = make_client ~server:srv [("paging", getp c "options")] in
            let paging = empty_map () in
            List.iteri (fun n path ->
                let point = paging_point c in
                ignore (op h ~op:"list" ~method_:(get_str_d point "method" "GET") ~path:"/w" ~point
                          ~body:(clone (getp c "body")) ~ctrl:(jo [("paging", paging)]) ());
                let call = List.nth !calls n in
                check_vstr "url" (getp call "url") ("http://api.test" ^ vs_str path);
                (match List.nth_opt (items (getp c "bodies")) n with
                 | Some body ->
                   check "body" (veq (Sdk_json.json_read (vs_str (getp (getp call "fetchdef") "body"))) body)
                 | None -> ());
                if n + 1 < pages then check "another page" (getp paging "hasMore" = Bool true);
                if n + 1 = pages then
                  let left = getp c "paging" in
                  List.iter (fun k -> check k (veq (getp paging k) (getp left k))) (keysof left))
              (items (getp c "urls")))) (items paging_cases);
    test "paging.stamps_and_reads" (fun () ->
        let (srv, calls) = recording_server ~reply:(fun _ _ ->
            (make_response ~headers:[("x-next-page", Str "2"); ("x-total-count", Str "5"); ("link", Str "</w?page=2>; rel=\"next\"")] 200 (jo [("items", ja [Num 1.; Num 2.])]), None)) () in
        let h = make_client ~server:srv [("paging", jo [("limit", Num 2.)])] in
        let r = op h ~op:"list" ~path:"/w" ~point:numbered () in
        let url = vs_str (getp (List.nth !calls 0) "url") in
        check "page=1" (has url "page=1"); check "limit=2" (has url "limit=2");
        let pg = match r.or_result with Some x -> x.rt_paging | None -> Noval in
        check_vnum "nextPage" (getp pg "nextPage") 2.;
        check_vnum "totalCount" (getp pg "totalCount") 5.;
        check_vstr "next" (getp pg "next") "/w?page=2";
        check "hasMore" (getp pg "hasMore" = Bool true));
    test "paging.body_cursor" (fun () ->
        let (srv, calls) = recording_server ~reply:(fun _ _ -> (make_response 200 (jo [("nextCursor", Str "abc"); ("hasMore", Bool true)]), None)) () in
        let h = make_client ~server:srv [("paging", empty_map ())] in
        let r = op h ~op:"list" ~path:"/w" ~ctrl:(jo [("paging", jo [("cursor", Str "xyz")])]) () in
        check "cursor=xyz" (has (vs_str (getp (List.nth !calls 0) "url")) "cursor=xyz");
        let pg = match r.or_result with Some x -> x.rt_paging | None -> Noval in
        check_vstr "cursor" (getp pg "cursor") "abc";
        check "hasMore" (getp pg "hasMore" = Bool true));
    (* The documented hasMore loop, one request per page, of an operation that
     * takes a page number and declares the servers given. *)
    let walk ?(options = empty_map ()) ?servers reply =
      let (srv, calls) = recording_server ~reply:(fun n _ -> (reply n, None)) () in
      let h = make_client ~server:srv [("paging", options)] in
      let paging = empty_map () in
      let ctrl = jo [("paging", paging)] in
      let point = http_point (jo [("query", ja [Str "page"])]) in
      Option.iter (setp point "servers") servers;
      let ask () = ignore (op h ~op:"list" ~path:"/w" ~point ~ctrl ()) in
      ask ();
      while getp paging "hasMore" = Bool true && List.length !calls < 4 do ask () done;
      (List.map (fun c -> vs_str (getp c "url")) !calls, paging) in
    let nth_or l n d = if n >= 1 && n <= List.length l then List.nth l (n - 1) else d in
    test "paging.body_next_is_the_cursor" (fun () ->
        let (urls, pg) = walk (fun n -> make_response 200 (jo [("next", nth_or [Str "c3"; Str "c6"] n Null)])) in
        check "requests" (urls = ["http://api.test/w?page=1"; "http://api.test/w?cursor=c3";
                                  "http://api.test/w?cursor=c6"]);
        check "hasMore" (getp pg "hasMore" = Bool false));
    test "paging.body_next_url_is_the_next_request" (fun () ->
        let (urls, pg) = walk (fun n -> make_response 200 (jo [("next", nth_or
            [Str "http://api.test/v2/w?cursor=c%2F3&limit=3"; Str "/v2/w?cursor=c6"] n Null)])) in
        check "requests" (urls = ["http://api.test/w?page=1"; "http://api.test/v2/w?cursor=c%2F3&limit=3";
                                  "http://api.test/v2/w?cursor=c6"]);
        check "hasMore" (getp pg "hasMore" = Bool false));
    test "paging.link_next_url_is_the_next_request" (fun () ->
        let links = ["<http://api.test/w?after=b3>; rel=\"next\""; "</w?after=b6>; rel=\"next\""] in
        let (urls, pg) = walk (fun n ->
            let headers = if n <= List.length links then [("link", Str (List.nth links (n - 1)))] else [] in
            make_response ~headers 200 (ja [])) in
        check "requests" (urls = ["http://api.test/w?page=1"; "http://api.test/w?after=b3";
                                  "http://api.test/w?after=b6"]);
        check "hasMore" (getp pg "hasMore" = Bool false));
    test "paging.next_link_after_a_previous_one" (fun () ->
        let links = ["</w?page=2>; rel=\"next\""; "</w?page=1>; rel=\"prev\", </w?page=3>; rel=\"next\""] in
        let (urls, pg) = walk (fun n ->
            let headers = if n <= List.length links then [("link", Str (List.nth links (n - 1)))] else [] in
            make_response ~headers 200 (ja [])) in
        check "requests" (urls = ["http://api.test/w?page=1"; "http://api.test/w?page=2";
                                  "http://api.test/w?page=3"]);
        check "hasMore" (getp pg "hasMore" = Bool false));
    test "paging.query_only_link_keeps_the_path" (fun () ->
        let links = ["</v1/items?page=2>; rel=\"next\""; "<?page=3>; rel=\"next\""] in
        let (urls, _) = walk (fun n ->
            let headers = if n <= List.length links then [("link", Str (List.nth links (n - 1)))] else [] in
            make_response ~headers 200 (ja [])) in
        check "requests" (urls = ["http://api.test/w?page=1"; "http://api.test/v1/items?page=2";
                                  "http://api.test/v1/items?page=3"]));
    test "paging.path_relative_link_resolves_against_the_request" (fun () ->
        let links = ["</v1/items?page=2>; rel=\"next\""; "<more?page=3>; rel=\"next\""] in
        let (urls, _) = walk (fun n ->
            let headers = if n <= List.length links then [("link", Str (List.nth links (n - 1)))] else [] in
            make_response ~headers 200 (ja [])) in
        check "requests" (urls = ["http://api.test/w?page=1"; "http://api.test/v1/items?page=2";
                                  "http://api.test/v1/more?page=3"]));
    test "paging.foreign_link_ends_the_walk" (fun () ->
        let (urls, pg) = walk (fun _ ->
            make_response ~headers:[("link", Str "<https://elsewhere.test/w?after=b3>; rel=\"next\"")] 200 (ja [])) in
        check "requests" (urls = ["http://api.test/w?page=1"]);
        check "hasMore" (getp pg "hasMore" = Bool false);
        check_vstr "foreign" (getp pg "foreign") "https://elsewhere.test/w?after=b3");
    (* A walk whose pages link to each of these in turn, then to nothing. *)
    let link_walk ?server links =
      let servers = Option.map (fun url -> ja [jo [("url", Str url)]]) server in
      walk ?servers (fun n ->
          let headers = match List.nth_opt links (n - 1) with
            | Some link -> [("link", Str ("<" ^ link ^ ">; rel=\"next\""))]
            | None -> [] in
          make_response ~headers 200 (ja [])) in
    test "paging.a_link_to_a_server_the_operation_declares_is_followed_there" (fun () ->
        let link = "https://files.api.test/v1/w?after=b3" in
        let (urls, pg) = link_walk ~server:"https://files.api.test/v1" [link] in
        check "requests" (urls = ["http://api.test/w?page=1"; link]);
        check "hasMore" (getp pg "hasMore" = Bool false);
        check "foreign" (is_nullish (getp pg "foreign"));
        let (urls, pg) = link_walk [link] in
        check "requests of an operation that declares none" (urls = ["http://api.test/w?page=1"]);
        check "hasMore of an operation that declares none" (getp pg "hasMore" = Bool false);
        check_vstr "foreign to an operation that declares none" (getp pg "foreign") link);
    test "paging.one_path_on_two_of_the_servers_is_two_requests" (fun () ->
        let again = "https://files.api.test/w?page=1" in
        let (urls, pg) = link_walk ~server:"https://files.api.test" [again; again; again] in
        check "requests" (urls = ["http://api.test/w?page=1"; again]);
        check "hasMore" (getp pg "hasMore" = Bool false);
        check "unreachable" (getp pg "unreachable" = Bool true));
    test "paging.a_path_in_a_link_from_a_declared_server_it_followed_stays_on_that_server" (fun () ->
        let link = "https://files.api.test/v1/w?after=b3" in
        let (urls, pg) = link_walk ~server:"https://files.api.test/v1" [link; "/v1/w?after=c4"] in
        check "requests" (urls = ["http://api.test/w?page=1"; link; "https://files.api.test/v1/w?after=c4"]);
        check "hasMore" (getp pg "hasMore" = Bool false));
    test "paging.cursor_mode_sends_a_slash_cursor" (fun () ->
        let (urls, pg) = walk ~options:(jo [("next", Str "cursor")])
            (fun n -> make_response 200 (jo [("next", nth_or [Str "/c3"] n Null)])) in
        check "requests" (urls = ["http://api.test/w?page=1"; "http://api.test/w?cursor=%2Fc3"]);
        check "hasMore" (getp pg "hasMore" = Bool false));
    test "paging.non_list_not_paged" (fun () ->
        let (srv, calls) = recording_server () in
        let h = make_client ~server:srv [("paging", empty_map ())] in
        ignore (op h ~op:"load" ~path:"/w/1" ~point:numbered ());
        check "no page" (not (has (vs_str (getp (List.nth !calls 0) "url")) "page=")));
    test "paging.inactive" (fun () ->
        let (srv, calls) = recording_server () in
        let h = make_client ~server:srv [("paging", jo [("active", Bool false)])] in
        ignore (op h ~op:"list" ~path:"/w" ~point:numbered ());
        check "no page" (not (has (vs_str (getp (List.nth !calls 0) "url")) "page=")))
  end;

  (* ---------------- streaming ---------------- *)
  if fh_present "streaming" then begin
    test "streaming.streams_items" (fun () ->
        let c = make_clock () in
        let (srv, _) = recording_server ~reply:(fun _ _ -> (make_response 200 (ja [Str "a"; Str "b"; Str "c"]), None)) () in
        let h = make_client ~server:srv [("streaming", jo [("chunkDelay", Num 5.); ("sleep", clock_sleep_fn c)])] in
        let r = op h ~op:"list" ~path:"/w" () in
        let result = match r.or_result with Some x -> x | None -> assert false in
        check "streaming" result.rt_streaming;
        let seen = match result.rt_stream with Some f -> f () | None -> [] in
        check "items" (List.length seen = 3 && veq (List.nth seen 0) (Str "a") && veq (List.nth seen 2) (Str "c"));
        check "clock" (clock_now c = 15.));
    test "streaming.chunk_delay_waits_without_sleep" (fun () ->
        let (srv, _) = recording_server ~reply:(fun _ _ -> (make_response 200 (ja [Str "a"; Str "b"; Str "c"]), None)) () in
        let h = make_client ~server:srv [("streaming", jo [("chunkDelay", Num 10.)])] in
        let r = op h ~op:"list" ~path:"/w" () in
        let start = Unix.gettimeofday () in
        let seen = match r.or_result with Some { rt_stream = Some f; _ } -> f () | _ -> [] in
        let waited = (Unix.gettimeofday () -. start) *. 1000. in
        check_int "items" (List.length seen) 3;
        check (Printf.sprintf "streamed in %.1fms, with 10ms before each item" waited) (waited >= 30.));
    test "streaming.batches_chunk_size" (fun () ->
        let (srv, _) = recording_server ~reply:(fun _ _ -> (make_response 200 (ja [Num 1.; Num 2.; Num 3.; Num 4.; Num 5.]), None)) () in
        let h = make_client ~server:srv [("streaming", jo [("chunkSize", Num 2.)])] in
        let r = op h ~op:"list" ~path:"/w" () in
        let result = match r.or_result with Some x -> x | None -> assert false in
        let batches = match result.rt_stream with Some f -> f () | None -> [] in
        check "3 batches" (List.length batches = 3);
        check "b0" (veq (List.nth batches 0) (ja [Num 1.; Num 2.]));
        check "b2" (veq (List.nth batches 2) (ja [Num 5.])));
    test "streaming.failed_result_not_streamed" (fun () ->
        let (srv, _) = recording_server ~reply:(fun _ _ -> (make_response 503 (ja []), None)) () in
        let h = make_client ~server:srv [("streaming", empty_map ())] in
        let r = op h ~op:"list" ~path:"/w" () in
        check "no stream" (match r.or_result with
            | Some x -> not x.rt_streaming && x.rt_stream = None
            | None -> true));
    test "streaming.empty_list_streams_nothing" (fun () ->
        let (srv, _) = recording_server ~reply:(fun _ _ -> (make_response 200 (ja []), None)) () in
        let h = make_client ~server:srv [("streaming", empty_map ())] in
        let r = op h ~op:"list" ~path:"/w" () in
        check "empty" (match r.or_result with
            | Some { rt_stream = Some f; _ } -> f () = []
            | _ -> false));
    test "streaming.non_list_not_streamed" (fun () ->
        let h = make_client [("streaming", empty_map ())] in
        let r = op h ~op:"load" () in
        check "not streaming" (match r.or_result with Some x -> not x.rt_streaming | None -> true));
    test "streaming.inactive" (fun () ->
        let (srv, _) = recording_server ~reply:(fun _ _ -> (make_response 200 (ja [Str "a"]), None)) () in
        let h = make_client ~server:srv [("streaming", jo [("active", Bool false)])] in
        let r = op h ~op:"list" ~path:"/w" () in
        check "not streaming" (match r.or_result with Some x -> not x.rt_streaming | None -> true))
  end;

  (* ---------------- proxy ---------------- *)
  if fh_present "proxy" then begin
    let fd calls = getp (List.nth !calls 0) "fetchdef" in
    test "proxy.routes_and_agent" (fun () ->
        let (srv, calls) = recording_server () in
        let agent_url = ref "" in
        let agent = vfunc1 (fun args -> agent_url := (match getelem args (Num 0.) with Str s -> s | _ -> ""); jo [("a", Num 1.)]) in
        let h = make_client ~server:srv [("proxy", jo [("url", Str "http://proxy:8080"); ("agent", agent)])] in
        ignore (op h ~op:"load" ());
        check_vstr "proxy" (getp (fd calls) "proxy") "http://proxy:8080";
        check_vstr "proxies.https" (getp (getp (fd calls) "proxies") "https") "http://proxy:8080";
        check_vnum "dispatcher.a" (getp (getp (fd calls) "dispatcher") "a") 1.;
        check_str "agent_url" !agent_url "http://proxy:8080";
        check_vnum "routed" (getp (track h "proxy") "routed") 1.);
    test "proxy.bypasses_no_proxy" (fun () ->
        let (srv, calls) = recording_server () in
        let h = make_client ~server:srv ~base:"http://api.test" [("proxy", jo [("url", Str "http://proxy:8080"); ("noProxy", ja [Str "api.test"])])] in
        ignore (op h ~op:"load" ());
        check "no proxy" (is_nullish (getp (fd calls) "proxy")));
    test "proxy.from_env_fills_an_empty_option" (fun () ->
        let vars = [("HTTPS_PROXY", "http://env-proxy:8080"); ("NO_PROXY", "api.test")] in
        let prev = List.map (fun (k, _) -> (k, Option.value (Sys.getenv_opt k) ~default:"")) vars in
        List.iter (fun (k, v) -> Unix.putenv k v) vars;
        Fun.protect ~finally:(fun () -> List.iter (fun (k, v) -> Unix.putenv k v) prev) (fun () ->
            let route no_proxy =
              let (srv, calls) = recording_server () in
              let h = make_client ~server:srv ~base:"http://api.test"
                  [("proxy", jo [("fromEnv", Bool true); ("url", Str ""); ("noProxy", ja no_proxy)])] in
              ignore (op h ~op:"load" ());
              getp (fd calls) "proxy" in
            check "NO_PROXY" (is_nullish (route []));
            check_vstr "HTTPS_PROXY" (route [Str "other.test"]) "http://env-proxy:8080"));
    test "proxy.an_empty_url_is_no_url" (fun () ->
        let (srv, calls) = recording_server () in
        let h = make_client ~server:srv [("proxy", jo [("url", Str ""); ("noProxy", ja [])])] in
        ignore (op h ~op:"load" ());
        check "no proxy" (is_nullish (getp (fd calls) "proxy")));
    test "proxy.no_url_noop" (fun () ->
        let (srv, calls) = recording_server () in
        let h = make_client ~server:srv [("proxy", empty_map ())] in
        ignore (op h ~op:"load" ());
        check "no proxy" (is_nullish (getp (fd calls) "proxy")));
    test "proxy.inactive_no_wrap" (fun () ->
        let (srv, calls) = recording_server () in
        let h = make_client ~server:srv [("proxy", jo [("active", Bool false); ("url", Str "http://proxy:8080")])] in
        ignore (op h ~op:"load" ());
        check "no proxy" (is_nullish (getp (fd calls) "proxy")))
  end;

  (* ---------------- composition ---------------- *)
  if fh_present "cache" && fh_present "netsim" then
    test "composition.cache_plus_netsim" (fun () ->
        let h = make_client [("netsim", jo [("failEvery", Num 2.)]); ("cache", jo [("ttl", Num 10000.)])] in
        check "1ok" (op h ~op:"load" ~path:"/w" ()).or_ok;
        check "2ok" (op h ~op:"load" ~path:"/w" ()).or_ok;
        check_vnum "netsim calls" (getp (track h "netsim") "calls") 1.);

  (* ---------------- the origins of the API ---------------- *)
  if fh_present "cost" && fh_present "ratelimit" && fh_present "cache" then
    test "origin.cost_ratelimit_and_cache_leave_a_bare_request_out_of_what_they_count" (fun () ->
        (* Prices itself, and notes each request as bare or the API's. *)
        let sent = ref [] in
        let server _ _ fd =
          sent := !sent @ [if Sdk_origin.is_bare fd then "bare" else "api"];
          (make_response ~headers:[("x-cost", Str "5")] 200 (empty_map ()), None) in
        let c = make_clock () in
        let h = make_client ~server [
            ("cost", jo [("header", Str "x-cost")]);
            ("ratelimit", jo [("rate", Num 1.); ("burst", Num 3.); ("now", clock_now_fn c); ("sleep", clock_sleep_fn c)]);
            ("cache", jo [("ttl", Num 10000.)])] in
        for _ = 1 to 2 do
          let ctx = Sdk_runtime.make_context_impl
              { (Sdk_runtime.default_ctxspec ()) with cs_opname = Some "load" } (Some h.h_rootctx) in
          let (res, _) = Sdk_runtime.bare_request ctx "https://files.test/file" (jo [("method", Str "GET")]) in
          check_int "the bare request" (to_int (getp res "status")) 200
        done;
        let cost = track h "cost" and counted name key = getp (track h name) key in
        check_vnum "attempts on another origin" (getpath_s cost "total.attempts") 0.;
        check "a price of another origin's" (is_nullish (getp cost "last"));
        check "the cache" (is_nullish (track h "cache"));

        let load n = ignore (op h ~path:("/w/" ^ string_of_int n) ()) in
        load 1;
        check_vstr "its price" (getpath_s cost "last.source") "header";
        load 1;
        check "the requests" (!sent = ["bare"; "bare"; "api"]);
        check_vnum "attempts" (getpath_s cost "total.attempts") 1.;
        check_vnum "a miss" (counted "cache" "miss") 1.;
        check_vnum "a hit" (counted "cache" "hit") 1.;

        (* The bucket holds three, so what is left of it shows what was taken. *)
        load 2;
        load 3;
        check "the bucket" (is_nullish (track h "ratelimit"));
        load 4;
        check_vnum "throttled" (counted "ratelimit" "throttled") 1.);

  if fh_present "cost" then begin
    (* Prices itself, and names the URL that gave it where the case has one. *)
    let priced ?url () : server = fun _ _ _ ->
      let res = make_response ~headers:[("x-cost", Str "5")] 200 (empty_map ()) in
      Option.iter (fun url -> setp res "url" (Str url)) url;
      (res, None) in
    let pricing = ("cost", jo [("header", Str "x-cost"); ("unit", Num 1.)]) in
    let declaring = jo [("servers", ja [jo [("url", Str "https://files.test/v1")]])] in
    (* The source of the price of a load on this point. *)
    let priced_by ?point h =
      check "the load" (op h ~path:"/planet/p01" ?point ()).or_ok;
      vs_str (getpath_s (track h "cost") "last.source") in
    test "origin.cost_reads_a_price_only_from_an_answer_on_the_apis_origins" (fun () ->
        List.iter (fun (url, point, source) ->
            check_str url (priced_by ?point (make_client ~server:(priced ~url ()) [pricing])) source)
          [("https://files.test/landed", Some declaring, "header");
           ("https://elsewhere.test/landed", Some declaring, "unit");
           ("https://files.test/landed", None, "unit")]);
    test "origin.cost_reads_a_price_from_an_answer_that_names_no_origin" (fun () ->
        (* A transport given a relative URL, which its answer does not name either. *)
        List.iter (fun base ->
            let h = make_client ~server:(priced ()) ~base [pricing] in
            check_str ("a base of " ^ base) (priced_by { h with h_base = "" }) "header") [""; "http://api.test"]);
    if fh_present "cache" then
      test "origin.cost_behind_the_cache_reads_no_price_from_another_origins_answer" (fun () ->
          let server = priced ~url:"https://elsewhere.test/landed" () in
          let h = make_client ~server [("cache", jo [("ttl", Num 10000.)]); pricing] in
          List.iter (fun round -> check_str round (priced_by ~point:declaring h) "unit") ["stored"; "replayed"];
          check_vnum "a miss" (getp (track h "cache") "miss") 1.;
          check_vnum "a hit" (getp (track h "cache") "hit") 1.)
  end

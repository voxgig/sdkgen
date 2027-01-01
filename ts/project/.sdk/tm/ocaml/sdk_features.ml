(* ProjectName SDK features + API-agnostic client helpers.
 *
 * The 18 pipeline features (base/test/log + the 15 enterprise features) and
 * the transport they wrap, plus make_client_base / direct / prepare / test.
 * Each feature is built by a constructor that closes over `ref`s for its
 * mutable state and returns a `feature` record whose init/hook closures
 * observe and mutate the shared pipeline state. Transport-wrapping features
 * re-bind the mutable `u_fetcher` field so later inits sit outermost. *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers
open Sdk_runtime

(* ------------------------------------------------------------------ *)
(* option readers                                                      *)
(* ------------------------------------------------------------------ *)

let opt_num opts key ~default = match getp opts key with Num n -> n | _ -> default
let opt_int opts key ~default = match getp opts key with Num n -> int_of_float n | _ -> default
let opt_str opts key ~default = match getp opts key with Str s -> s | _ -> default
let opt_active opts = getp opts "active" = Bool true

let opt_str_list opts key ~default =
  match getp opts key with
  | List r -> List.filter_map (function Str s -> Some s | _ -> None) !r
  | _ -> default

(* Names headers a feature wrote anew for this call: the cache leaves them out
   of its key. *)
let percall (ctx : ctx) : string list =
  match scratch_get ctx "percall" with
  | Some (List r) -> List.filter_map (function Str s -> Some s | _ -> None) !r
  | _ -> []

let add_percall (ctx : ctx) (names : string list) : unit =
  scratch_set ctx "percall" (ja (List.map (fun s -> Str s) (percall ctx @ names)))

let now_of opts =
  match getp opts "now" with
  | Func _ as f -> (match call_vfn f Noval with Num n -> n | _ -> 0.0)
  | _ -> default_now_ms ()

let sleep_of opts (ms : float) =
  if ms > 0.0 then
    (match getp opts "sleep" with
     | Func _ as f -> ignore (call_vfn f (Num ms))
     | _ -> Unix.sleepf (ms /. 1000.))

let wait_slice_ms = 10.

(* Sleeps as sleep_of does; true once fetchdef's signal is cancelled. A
   caller's sleep cannot be interrupted, so the signal is read either side of
   it; the default sleep reads it between slices. *)
let wait_of opts fetchdef (ms : float) =
  let signal = getp fetchdef "signal" in
  (* A clock set back during a slice counts as no time passed. *)
  let rec sliced left last =
    if left > 0. && not (signal_cancelled signal) then begin
      Unix.sleepf (Float.min left wait_slice_ms /. 1000.);
      let now = default_now_ms () in
      sliced (left -. Float.max 0. (now -. last)) now
    end in
  signal_cancelled signal
  || ((if is_callable signal && not (is_callable (getp opts "sleep"))
       then sliced ms (default_now_ms ())
       else sleep_of opts ms);
      signal_cancelled signal)

(* Each feature changes its bucket holding a lock of its own, and holds none
 * across a request. *)
let track_bucket (client : sdk_client) (name : string) (mk : unit -> value) : value =
  match track_get client name with
  | Map _ as m -> m
  | _ ->
    locked track_lock (fun () ->
        match track_get client name with
        | Map _ as m -> m
        | _ -> let m = mk () in setp client.cl_track name m; m)

let bump_num (m : value) (key : string) (by : float) =
  setp m key (Num ((match getp m key with Num n -> n | _ -> 0.) +. by))

(* Appends to a list of records, which keeps the last `max` of them. *)
let push_record (records : value) (options : value) (record : value) =
  let mx = max 0 (opt_int options "max" ~default:1000) in
  match records with
  | List r ->
    r := !r @ [record];
    while List.length !r > mx do (match !r with _ :: tl -> r := tl | [] -> ()) done
  | _ -> ()

let string_upper = String.uppercase_ascii
let string_lower = String.lowercase_ascii

let header_ci (headers : value) (name : string) : value =
  let lname = string_lower name in
  let rec go = function
    | [] -> Noval
    | k :: rest -> if string_lower k = lname then getp headers k else go rest
  in
  go (keysof headers)

let ends_with s suf =
  let ls = String.length s and lf = String.length suf in
  ls >= lf && String.sub s (ls - lf) lf = suf

let strip_lead_dot s =
  if String.length s > 0 && s.[0] = '.' then String.sub s 1 (String.length s - 1) else s

let url_host (url : string) : string =
  let n = String.length url in
  let rec find i = if i + 3 > n then None else if String.sub url i 3 = "://" then Some (i + 3) else find (i + 1) in
  match find 0 with
  | Some start ->
    let rec endp j = if j >= n then j else (match url.[j] with '/' | ':' -> j | _ -> endp (j + 1)) in
    let e = endp start in String.sub url start (e - start)
  | None -> url

let vstr_of : value -> string = vstring

let rec take_n n l =
  if n <= 0 then ([], l)
  else match l with [] -> ([], []) | x :: xs -> let (a, b) = take_n (n - 1) xs in (x :: a, b)

(* ------------------------------------------------------------------ *)
(* base / log                                                          *)
(* ------------------------------------------------------------------ *)

let base_feature () : feature =
  { f_name = "base"; f_version = "0.0.1"; f_active = true; f_options = Noval;
    f_init = (fun _ _ -> ()); f_hook = (fun _ _ -> ()) }

let log_hooks = ["PostConstruct"; "PostConstructEntity"; "SetData"; "GetData"; "SetMatch";
                 "GetMatch"; "PrePoint"; "PreSpec"; "PreRequest"; "PreResponse"; "PreResult"]

(* An unknown name is read as info. *)
let log_level = function
  | "trace" -> 10 | "debug" -> 20 | "warn" -> 40 | "error" -> 50
  | "fatal" -> 60 | "silent" -> 70 | _ -> 30

let log_feature () : feature =
  let options = ref (empty_map ()) in
  let floor = ref 0 in
  let f = { f_name = "log"; f_version = "0.0.1"; f_active = true; f_options = Noval;
            f_init = (fun _ _ -> ()); f_hook = (fun _ _ -> ()) } in
  (* A log line leaves the pipeline, so it carries the cleaned record: the
     spec after auth holds the credential, and a logger serialises whatever
     it is handed. `logger` is a Func of the record; otherwise stderr. *)
  let loghook hook ctx =
    let record = (cu ctx).u_clean ctx (jo [
        ("hook", Str hook); ("op", Str ctx.c_op.op_name);
        ("spec", (match ctx.c_spec with Some s -> spec_to_value s | None -> Noval));
        ("ctx", ctx_to_value ctx)]) in
    match getp !options "logger" with
    | Func _ as fn -> ignore (call_vfn fn record)
    | _ ->
      (* One write, or the lines of calls on other threads mix. *)
      prerr_string ("[INFO] hook=" ^ hook ^ " op=" ^ ctx.c_op.op_name ^ " "
                    ^ jsonify ~flags:(jo [("indent", Num 0.)]) record ^ "\n");
      flush stderr in
  f.f_init <- (fun _ctx opts ->
      options := (match to_map opts with Map _ -> opts | _ -> empty_map ());
      (* The level is the built-in logger's: a supplied one takes every record. *)
      floor := (match getp !options "logger" with
          | Func _ -> 0 | _ -> log_level (vstr_of (getp !options "level")));
      f.f_active <- opt_active opts);
  f.f_hook <- (fun name ctx ->
      if f.f_active && !floor <= log_level "info" && List.mem name log_hooks then loghook name ctx);
  f

(* ------------------------------------------------------------------ *)
(* retry                                                               *)
(* ------------------------------------------------------------------ *)

(* RFC 9110 Retry-After: delay-seconds or an IMF-fixdate, else None. *)
let retry_after_ms value (now : float) =
  let is_ws c = c = ' ' || c = '\t' in
  let n = String.length value in
  let i = ref 0 and j = ref n in
  while !i < n && is_ws value.[!i] do incr i done;
  while !j > !i && is_ws value.[!j - 1] do decr j done;
  let s = String.sub value !i (!j - !i) in
  let len = String.length s in
  let num a b =
    let r = ref 0. in
    (try for k = a to b - 1 do
         match s.[k] with
         | '0' .. '9' as c -> r := !r *. 10. +. float_of_int (Char.code c - 48)
         | _ -> raise Exit
       done; !r
     with Exit -> -1.) in
  let find hay x =
    let rec go k = if k + 3 > String.length hay then -1
      else if String.sub hay k 3 = x then k else go (k + 1) in go 0 in
  if len > 0 && num 0 len >= 0. then Some (num 0 len *. 1000.)
  else if len <> 29 || String.sub s 3 2 <> ", " || s.[7] <> ' ' || s.[11] <> ' '
          || s.[16] <> ' ' || s.[19] <> ':' || s.[22] <> ':' || String.sub s 25 4 <> " GMT"
          || not (List.mem (String.sub s 0 3) ["Mon"; "Tue"; "Wed"; "Thu"; "Fri"; "Sat"; "Sun"])
  then None
  else
    let mi = find "JanFebMarAprMayJunJulAugSepOctNovDec" (String.sub s 8 3) in
    let day = num 5 7 and year = num 12 16 and hour = num 17 19
    and minute = num 20 22 and sec = num 23 25 in
    if mi < 0 || mi mod 3 <> 0 || day < 1. || day > 31. || year < 0. || hour < 0. || hour > 23.
       || minute < 0. || minute > 59. || sec < 0. || sec > 60. then None
    else begin
      let m = mi / 3 + 1 in
      let y = int_of_float year - (if m <= 2 then 1 else 0) in
      let era = (if y >= 0 then y else y - 399) / 400 in
      let yoe = y - era * 400 in
      let doy = (153 * ((m + 9) mod 12) + 2) / 5 + int_of_float day - 1 in
      let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy in
      let days = float_of_int (era * 146097 + doe - 719468) in
      let at = (((days *. 24. +. hour) *. 60. +. minute) *. 60. +. sec) *. 1000. in
      Some (Float.max 0. (at -. now))
    end

let retry_feature () : feature =
  let options = ref (empty_map ()) in
  let f = { f_name = "retry"; f_version = "0.0.1"; f_active = true; f_options = Noval;
            f_init = (fun _ _ -> ()); f_hook = (fun _ _ -> ()) } in
  let lock = Atomic.make false in
  let retry_after res_v =
    match res_v with
    | Map _ ->
      (match getp res_v "headers" with
       | Map _ as h -> (match header_ci h "retry-after" with
           | Noval | Null -> None
           | v -> retry_after_ms (vstr_of v) (default_now_ms ()))
       | _ -> None)
    | _ -> None
  in
  let statuses () = match getp !options "statuses" with
    | List r -> List.filter_map (function Num n -> Some (int_of_float n) | _ -> None) !r
    | _ -> [408; 425; 429; 500; 502; 503; 504] in
  (* The SDK's own refusals: another attempt would be refused the same way. *)
  let refused = [
    "binary_redirect_refused"; "binary_source_refused"; "binary_source_spent";
    "fetch_getonly_block"; "fetch_invalid"; "fetch_mode_block"; "fetch_no_transport";
    "fetch_test_block"; "hmac_body"; "hmac_credential"; "hmac_digest"; "hmac_secret";
    "request_aborted"] in
  let retryable res_v err raised =
    match raised, err with
    | Some (Sdk_error_exc e | Body_error e), _ | None, Some e -> not (List.mem e.err_code refused)
    | Some _, _ -> true
    | None, None when is_noval res_v -> true
    | None, None ->
      (match getp res_v "status" with
       | Num n -> List.mem (int_of_float n) (statuses ())
       | _ -> false) in
  let backoff res_v attempt =
    let min_delay = opt_num !options "minDelay" ~default:50. in
    let max_delay = opt_num !options "maxDelay" ~default:2000. in
    let factor = opt_num !options "factor" ~default:2. in
    match retry_after res_v with
    | Some ra -> Float.min max_delay ra
    | None ->
      let base = min_delay *. (factor ** float_of_int attempt) in
      let jitter = if getp !options "jitter" = Bool false then 0.
        else Random.State.float (random_state ()) 1. *. min_delay in
      Float.min max_delay (base +. jitter) in
  let track ctx attempt res err raised wait =
    let cl = cc ctx in
    let bucket = track_bucket cl "retry" (fun () -> jo [("attempts", Num 0.); ("retries", empty_list ())]) in
    let error = match raised, err with
      | Some e, _ -> [("error", Str (Printexc.to_string e))]
      | None, Some e -> [("error", Str e.err_msg)]
      | None, None -> [] in
    let status = match getp res "status" with Num _ as s -> [("status", s)] | _ -> [] in
    let entry = (cu ctx).u_clean ctx
        (jo ([("attempt", vint_of attempt)] @ status @ error @ [("wait", Num wait)])) in
    locked lock (fun () ->
        bump_num bucket "attempts" 1.;
        push_record (getp bucket "retries") !options entry) in
  (* A method whose request may be sent again with the same effect, or one
     the idempotency feature keyed. *)
  let idempotent ctx fetchdef =
    let meth = String.uppercase_ascii (opt_str fetchdef "method" ~default:"GET") in
    List.mem meth ["GET"; "HEAD"; "OPTIONS"; "PUT"; "DELETE"; "TRACE"]
    || (let name = String.lowercase_ascii
            (match Sdk_option.feature_option ctx "idempotency" "header" with
             | Str s when s <> "" -> s
             | _ -> "idempotency-key") in
        List.exists (fun k -> String.lowercase_ascii k = name) (keysof (getp fetchdef "headers"))) in
  let spent res err raised =
    let failed = match raised, err with
      | Some e, _ -> Printexc.to_string e
      | None, Some e -> e.err_msg
      | None, None -> "status " ^ (match getp res "status" with Num n -> string_of_int (int_of_float n) | _ -> "?") in
    mk_error "binary_source_spent"
      ("The request failed (" ^ failed ^ ") and is not retried: its body is a stream, which cannot be sent again.") in
  let with_retry ctx url fetchdef inner =
    let retries = opt_int !options "retries" ~default:2 in
    let attempt = ref 0 in
    let result = ref (Noval, None) in
    let running = ref true in
    (* A stream body (a reader) is sent again only from its reopen, and only
       where the method may be repeated; nothing buffers it to make it so. *)
    let streamed = match getp fetchdef "body" with Func _ -> true | _ -> false in
    let fd = ref fetchdef in
    while !running do
      let res = ref Noval and err = ref None and raised = ref None in
      (try let (r, e) = inner ctx url !fd in res := r; err := e
       with e -> raised := Some e);
      if signal_cancelled (getp fetchdef "signal") || not (retryable !res !err !raised)
         || !attempt >= retries then begin
        (match !raised with Some e -> raise e | None -> ());
        result := (!res, !err); running := false
      end
      else if streamed && not (idempotent ctx fetchdef) then begin
        (match !raised with Some e -> raise e | None -> ());
        result := (!res, !err); running := false
      end
      else if streamed && not (is_callable (getp fetchdef "reopen")) then begin
        Sdk_binary.cancel_answer !res;
        result := (Noval, Some (spent !res !err !raised)); running := false
      end
      else begin
        let wait = backoff !res !attempt in
        track ctx (!attempt + 1) !res !err !raised wait;
        Sdk_binary.cancel_answer !res;
        if wait_of !options fetchdef wait then begin
          result := (Noval, Some (ctx_make_error ctx "request_aborted" "request aborted"));
          running := false
        end else begin
          incr attempt;
          if streamed then begin
            let next = empty_map () in
            List.iter (fun k -> setp next k (getp fetchdef k)) (keysof fetchdef);
            setp next "body" (call_vfn (getp fetchdef "reopen") Noval);
            fd := next
          end
        end
      end
    done;
    !result in
  f.f_init <- (fun ctx opts ->
      options := (match to_map opts with Map _ -> opts | _ -> empty_map ());
      f.f_active <- opt_active opts;
      if f.f_active then begin
        let u = cu ctx in
        let inner = u.u_fetcher in
        u.u_fetcher <- (fun fctx url fd -> with_retry fctx url fd inner)
      end);
  f

(* ------------------------------------------------------------------ *)
(* timeout                                                             *)
(* ------------------------------------------------------------------ *)

let timeout_feature () : feature =
  let options = ref (empty_map ()) in
  let f = { f_name = "timeout"; f_version = "0.0.1"; f_active = true; f_options = Noval;
            f_init = (fun _ _ -> ()); f_hook = (fun _ _ -> ()) } in
  let lock = Atomic.make false in
  let track ctx ms =
    let cl = cc ctx in
    let bucket = track_bucket cl "timeout" (fun () -> jo [("count", Num 0.); ("ms", Num ms)]) in
    locked lock (fun () -> bump_num bucket "count" 1.) in
  let with_timeout ctx url fetchdef inner =
    let ms = opt_num !options "ms" ~default:30000. in
    (* A file transfer is bounded by its connect and idle limits instead,
       which the core fetcher applies, once. *)
    if ms <= 0. || (match getp fetchdef "transfer" with Map _ -> true | _ -> false) then inner ctx url fetchdef
    else begin
      let fd = match clone fetchdef with Map _ as m -> m | _ -> empty_map () in
      setp fd "timeout" (Num (ms /. 1000.));
      let start = now_of !options in
      let (res, err) = inner ctx url fd in
      let elapsed = now_of !options -. start in
      if elapsed > ms then begin
        Sdk_binary.cancel_answer res;
        track ctx ms;
        (Noval, Some (ctx_make_error ctx "timeout" ("Request exceeded timeout of " ^ string_of_int (int_of_float ms) ^ "ms")))
      end else (res, err)
    end in
  f.f_init <- (fun ctx opts ->
      options := (match to_map opts with Map _ -> opts | _ -> empty_map ());
      f.f_active <- opt_active opts;
      if f.f_active then begin
        let u = cu ctx in
        let inner = u.u_fetcher in
        u.u_fetcher <- (fun fctx url fd -> with_timeout fctx url fd inner)
      end);
  f

(* ------------------------------------------------------------------ *)
(* ratelimit                                                           *)
(* ------------------------------------------------------------------ *)

let ratelimit_feature () : feature =
  let options = ref (empty_map ()) in
  let tokens = ref 0. and last = ref 0. in
  let f = { f_name = "ratelimit"; f_version = "0.0.1"; f_active = true; f_options = Noval;
            f_init = (fun _ _ -> ()); f_hook = (fun _ _ -> ()) } in
  let lock = Atomic.make false in
  let rate () = match getp !options "rate" with Num n when n <> 0. -> n | _ -> 5. in
  let burst () = match getp !options "burst" with Num n -> n | _ -> rate () in
  let track ctx wait_ms =
    let cl = cc ctx in
    let bucket = track_bucket cl "ratelimit" (fun () -> jo [("throttled", Num 0.); ("waitMs", Num 0.)]) in
    locked lock (fun () -> bump_num bucket "throttled" 1.; bump_num bucket "waitMs" wait_ms) in
  let acquire ctx fetchdef =
    let r = rate () and b = burst () in
    (* Refill, then reserve this call's token before any wait: a negative
       count is the calls already queued, so overlapping calls pace in turn. *)
    let left = locked lock (fun () ->
        let now = now_of !options in
        let elapsed = now -. !last in
        last := now;
        tokens := Float.min b (!tokens +. (elapsed /. 1000.) *. r) -. 1.;
        !tokens) in
    if left < 0. then begin
      let wait_ms = Float.of_int (int_of_float (ceil ((-. left /. r) *. 1000.))) in
      track ctx wait_ms;
      wait_of !options fetchdef wait_ms
    end else false in
  f.f_init <- (fun ctx opts ->
      options := (match to_map opts with Map _ -> opts | _ -> empty_map ());
      f.f_active <- opt_active opts;
      if f.f_active then begin
        tokens := burst ();
        last := now_of !options;
        let u = cu ctx in
        let inner = u.u_fetcher in
        u.u_fetcher <- (fun fctx url fd ->
            (* A request to another origin is not the API's to pace. *)
            if Sdk_origin.bare_of fctx url fd = None && acquire fctx fd then
              (Noval, Some (ctx_make_error fctx "request_aborted" "request aborted"))
            else inner fctx url fd)
      end);
  f

(* ------------------------------------------------------------------ *)
(* cache                                                               *)
(* ------------------------------------------------------------------ *)

(* No HMAC in the stdlib: HMAC-MD5 over Digest separates header sets within
   one client's store without holding a header value. It is not a
   cryptographic commitment. *)
let cache_hmac (key : string) (msg : string) : string =
  let key = if String.length key > 64 then Digest.string key else key in
  let key = key ^ String.make (64 - String.length key) '\000' in
  let pad c = String.map (fun ch -> Char.chr (Char.code ch lxor c)) key in
  Digest.to_hex (Digest.string (pad 0x5c ^ Digest.string (pad 0x36 ^ msg)))

let cache_secret () : string =
  let from_os =
    try
      let ic = open_in_bin "/dev/urandom" in
      Fun.protect ~finally:(fun () -> close_in_noerr ic) (fun () -> Some (really_input_string ic 32))
    with _ -> None in
  match from_os with
  | Some s -> s
  | None ->
    let st = Random.State.make_self_init () in
    String.init 32 (fun _ -> Char.chr (Random.State.int st 256))

let cache_header_text (name : string) (v : value) : string option =
  if given v then Some (Sdk_prepare_headers.header_text name v) else None

(* A header that a feature writes anew for each call is no part of the request. *)
let cache_digest (secret : string) (ctx : ctx) (headers : value) : string =
  let anew = percall ctx in
  let pairs = match headers with
    | Map _ ->
      List.filter_map (fun k ->
          if List.mem k anew then None
          else Option.map (fun t -> (string_lower k, t)) (cache_header_text k (getp headers k))) (keysof headers)
    | _ -> [] in
  let text = String.concat "" (List.map (fun (k, v) -> k ^ ":" ^ v ^ "\n") (List.sort compare pairs)) in
  cache_hmac secret text

(* The configured ttl capped by the response's Cache-Control; zero when the
   response may not be stored. *)
let cache_lifetime (headers : value) (ttl : float) : float =
  let control = match headers with
    | Map _ ->
      List.fold_left (fun acc k ->
          if string_lower k = "cache-control" then
            (match cache_header_text k (getp headers k) with Some t -> string_lower t | None -> acc)
          else acc) "" (keysof headers)
    | _ -> "" in
  let directives = List.map String.trim (String.split_on_char ',' control) in
  if List.exists (fun d -> List.mem d ["no-store"; "private"; "no-cache"]) directives then 0.
  else
    List.fold_left (fun life d ->
        let n = String.length d in
        if n > 7 && String.sub d 0 7 = "max-age" then begin
          let rest = String.trim (String.sub d 7 (n - 7)) in
          if String.length rest > 0 && rest.[0] = '=' then begin
            let v = String.trim (String.sub rest 1 (String.length rest - 1)) in
            let lv = String.length v in
            let v = if lv >= 2 && v.[0] = '"' && v.[lv - 1] = '"' then String.sub v 1 (lv - 2) else v in
            let rec digits i = i >= String.length v || (v.[i] >= '0' && v.[i] <= '9' && digits (i + 1)) in
            if v <> "" && digits 0 then
              (match float_of_string_opt v with Some secs -> Float.min life (secs *. 1000.) | None -> life)
            else life
          end else life
        end else life) ttl directives

let cache_scope (url : string) : string =
  let n = String.length url in
  let rec cut i = if i >= n then n else (match url.[i] with '?' | '#' -> i | _ -> cut (i + 1)) in
  let rec trim e = if e > 0 && url.[e - 1] = '/' then trim (e - 1) else e in
  String.sub url 0 (trim (cut 0))

let cache_parent (scope : string) : string =
  let n = String.length scope in
  let rec find_scheme i = if i + 3 > n then None else if String.sub scope i 3 = "://" then Some i else find_scheme (i + 1) in
  let root = match find_scheme 0 with
    | None -> Some 0
    | Some at -> String.index_from_opt scope (at + 3) '/' in
  match root with
  | None -> scope
  | Some root ->
    let cut = match String.rindex_opt scope '/' with Some c -> c | None -> 0 in
    String.sub scope 0 (max cut root)

let cache_under (scope : string) (prefix : string) : bool =
  let lp = String.length prefix in
  scope = prefix || (String.length scope > lp && String.sub scope 0 lp = prefix && scope.[lp] = '/')

(* What an entry keeps of an answer: its text, and a copy of the values where
   reading the text does not give them. *)
type cache_snapshot = {
  cn_url : value;
  cn_status : value;
  cn_status_text : value;
  cn_headers : value;
  cn_text : string option;
  cn_empty : bool;
  cn_values : value option;
}

type cache_entry = { ce_expiry : float; ce_scope : string; ce_size : int; ce_snapshot : cache_snapshot }

(* The entries, oldest first, and the total of their sizes. *)
type cache_store = { mutable ca_entries : (string * cache_entry) list; mutable ca_size : int }

(* A body of one answer's own. A blank text has no values. *)
let cache_body (snap : cache_snapshot) : value =
  match snap.cn_values, snap.cn_text with
  | Some values, _ -> clone values
  | None, Some text when String.trim text <> "" ->
    (try Sdk_json.json_read (Sdk_media.json_text text) with _ -> Noval)
  | None, _ -> Noval

(* Whether two bodies are the same in kind, in value and in order. What the
   reader never makes is not the same. *)
let rec cache_same (a : value) (b : value) : bool =
  match a, b with
  | Noval, Noval | Null, Null -> true
  | Bool x, Bool y -> x = y
  | Num x, Num y -> Int64.equal (Int64.bits_of_float x) (Int64.bits_of_float y)
  | Str x, Str y -> String.equal x y
  | List x, List y -> List.compare_lengths !x !y = 0 && List.for_all2 cache_same !x !y
  | Map x, Map y ->
    List.compare_lengths x.entries y.entries = 0
    && List.for_all2 (fun (k, v) (l, w) -> String.equal k l && cache_same v w) x.entries y.entries
  | _ -> false

let cache_size (snap : cache_snapshot) : int =
  Option.fold ~none:0 ~some:String.length snap.cn_text
  + Option.fold ~none:0 ~some:(fun v -> String.length (jsonify ~flags:(jo [("indent", Num 0.)]) v)) snap.cn_values

let cache_feature ?(store = { ca_entries = []; ca_size = 0 }) () : feature =
  let options = ref (empty_map ()) in
  let secret = ref "" in
  let f = { f_name = "cache"; f_version = "0.0.1"; f_active = true; f_options = Noval;
            f_init = (fun _ _ -> ()); f_hook = (fun _ _ -> ()) } in
  let lock = Atomic.make false in
  let track ctx kind =
    let cl = cc ctx in
    let bucket = track_bucket cl "cache" (fun () -> jo [("hit", Num 0.); ("miss", Num 0.); ("bypass", Num 0.)]) in
    locked lock (fun () -> bump_num bucket kind 1.) in
  (* Any text is over the bound where the store may hold no entry. *)
  let over size = opt_int !options "max" ~default:256 < 1
    || opt_num (getp !options "size") "max" ~default:33554432. < float_of_int size in
  let json res =
    match header_ci (getp res "headers") "content-type" with
    | Str t -> "" = t || is_json_media t
    | _ -> true in
  (* A body the transport could not read as JSON passes through, for the operation to report.
     A body that declares another type than JSON, or is too long, passes by unread. *)
  let storable res = match res with
    | Map _ when getp res "unreadable" = Bool true -> false
    | Map _ ->
      (match getp res "status" with Num n -> n >= 200. && n < 300. | _ -> false)
      && json res
      && (match getp res "body" with Str t -> not (over (String.length t)) | _ -> true)
    | _ -> false in
  let snapshot res =
    let full = has_body res in
    (match getp res "json" with Func _ when full -> () | _ -> Sdk_binary.cancel_answer res);
    let headers = empty_map () in
    (match getp res "headers" with
     | Map _ as h -> List.iter (fun k -> setp headers (string_lower k) (getp h k)) (keysof h)
     | _ -> ());
    { cn_url = getp res "url"; cn_status = getp res "status";
      cn_status_text = getp res "statusText"; cn_headers = headers;
      cn_text = (match getp res "body" with Str t -> Some t | _ -> None);
      cn_empty = not full; cn_values = None } in
  (* What the answer's json gave, or what it raised. *)
  let read res = match getp res "json" with
    | Func _ as fn when has_body res -> (try Ok (call_json fn) with e -> Error e)
    | _ -> Ok Noval in
  (* The snapshot with its body, and the body of this answer. It keeps the text
     where reading it gives what the answer's json gave, else a copy of those
     values. *)
  let hold snap given =
    let data = cache_body snap in
    if cache_same data given then (snap, data)
    else begin
      let snap = { snap with cn_values = Some (clone given) } in
      (snap, cache_body snap)
    end in
  (* The text the transport read, or chunks when it read none: a replay offers
   * no text the original did not. *)
  let replay snap data =
    let body = if snap.cn_empty then Null
      else match snap.cn_text with Some t -> Str t | None -> ja [Str "not-used"] in
    let named = match snap.cn_url with Str "" | Noval | Null -> [] | url -> [("url", url)] in
    jo (named @ [("status", snap.cn_status); ("statusText", snap.cn_status_text); ("body", body);
                 ("json", json_thunk data); ("headers", clone snap.cn_headers)]) in
  (* put and drop run under the lock. The oldest entries go first. *)
  let drop key =
    match List.assoc_opt key store.ca_entries with
    | Some entry ->
      store.ca_entries <- List.remove_assoc key store.ca_entries;
      store.ca_size <- store.ca_size - entry.ce_size
    | None -> () in
  let put key entry =
    drop key;
    let mx = opt_int !options "max" ~default:256 in
    let rec make_room () = match store.ca_entries with
      | (oldest, _) :: _ when List.length store.ca_entries >= mx || over (store.ca_size + entry.ce_size) ->
        drop oldest; make_room ()
      | _ -> () in
    make_room ();
    store.ca_entries <- store.ca_entries @ [(key, entry)];
    store.ca_size <- store.ca_size + entry.ce_size in
  let invalidate url =
    let path = cache_scope url in
    let collection = cache_parent path in
    locked lock (fun () ->
        List.iter (fun (key, entry) ->
            if cache_under entry.ce_scope path || entry.ce_scope = collection then drop key) store.ca_entries) in
  let through ctx url fetchdef inner =
    let meth = match getp fetchdef "method" with Str s -> string_upper s | _ -> "GET" in
    let methods = List.map string_upper (opt_str_list !options "methods" ~default:["GET"]) in
    if not (List.mem meth methods) then begin
      if meth = "GET" || meth = "HEAD" then inner ctx url fetchdef
      else Fun.protect ~finally:(fun () -> invalidate url) (fun () -> inner ctx url fetchdef)
    end
    (* A link to a file is good for a while, and may be good once: a stored one
       would answer the call that asks for a fresh one. *)
    else if given (getp ctx.c_point "links") then begin
      track ctx "bypass";
      inner ctx url fetchdef
    end
    else begin
      let key = meth ^ " " ^ url ^ " " ^ cache_digest !secret ctx (getp fetchdef "headers") in
      let now = now_of !options in
      let hit = locked lock (fun () ->
          match List.assoc_opt key store.ca_entries with
          | Some entry when entry.ce_expiry > now -> Some entry.ce_snapshot
          | Some _ -> drop key; None
          | None -> None) in
      match hit with
      | Some snap -> track ctx "hit"; (replay snap (cache_body snap), None)
      | None ->
        let (res, err) = inner ctx url fetchdef in
        let ttl = if err = None && storable res
          then cache_lifetime (getp res "headers") (opt_num !options "ttl" ~default:5000.) else 0. in
        match (if ttl <= 0. then None else Some (read res)) with
        | None -> track ctx "bypass"; (res, err)
        (* Not stored: the operation meets the failure. *)
        | Some (Error failed) ->
          track ctx "bypass";
          let fields = List.map (fun k -> (k, getprop_raw res k)) (keysof res) in
          (jo (fields @ [("json", vfunc0 (fun () -> raise failed))]), None)
        | Some (Ok given) ->
          let (snap, data) = hold (snapshot res) given in
          let entry = { ce_expiry = now +. ttl; ce_scope = cache_scope url; ce_size = cache_size snap; ce_snapshot = snap } in
          if over entry.ce_size then track ctx "bypass"
          else begin
            locked lock (fun () -> put key entry);
            track ctx "miss"
          end;
          (replay snap data, None)
    end in
  f.f_init <- (fun ctx opts ->
      options := (match to_map opts with Map _ -> opts | _ -> empty_map ());
      f.f_active <- opt_active opts;
      if f.f_active then begin
        store.ca_entries <- [];
        store.ca_size <- 0;
        secret := cache_secret ();
        let u = cu ctx in
        let inner = u.u_fetcher in
        u.u_fetcher <- (fun fctx url fd ->
            (* A request to another origin is not the API's to keep. *)
            if Sdk_origin.bare_of fctx url fd <> None then inner fctx url fd
            else through fctx url fd inner)
      end);
  f

(* ------------------------------------------------------------------ *)
(* idempotency                                                         *)
(* ------------------------------------------------------------------ *)

let idempotency_feature () : feature =
  let options = ref (empty_map ()) in
  let f = { f_name = "idempotency"; f_version = "0.0.1"; f_active = true; f_options = Noval;
            f_init = (fun _ _ -> ()); f_hook = (fun _ _ -> ()) } in
  let lock = Atomic.make false in
  let genkey () = match getp !options "keygen" with Func _ as fn -> vstr_of (call_vfn fn Noval) | _ -> random_hex 12 in
  let mutating ctx =
    let methods = List.map string_upper (opt_str_list !options "methods" ~default:["POST"; "PUT"; "PATCH"; "DELETE"]) in
    let meth = match ctx.c_spec with Some s -> string_upper s.sp_method | None -> "" in
    if meth <> "" && List.mem meth methods then true
    else List.mem ctx.c_op.op_name (opt_str_list !options "ops" ~default:["create"; "update"; "remove"]) in
  f.f_init <- (fun _ctx opts ->
      options := (match to_map opts with Map _ -> opts | _ -> empty_map ());
      f.f_active <- opt_active opts);
  f.f_hook <- (fun name ctx ->
      if name = "PreRequest" && f.f_active then
        match ctx.c_spec with
        | None -> ()
        | Some spec ->
          if mutating ctx then begin
            let header = match opt_str !options "header" ~default:"" with
              | "" -> "Idempotency-Key"
              | named -> named in
            if is_noval (header_ci spec.sp_headers header) then begin
              let key = genkey () in
              setp spec.sp_headers header (Str key);
              let cl = cc ctx in
              let bucket = track_bucket cl "idempotency" (fun () -> jo [("issued", Num 0.); ("last", Noval)]) in
              locked lock (fun () ->
                  bump_num bucket "issued" 1.;
                  setp bucket "last" (Str key))
            end
          end);
  f

(* ------------------------------------------------------------------ *)
(* rbac (PrePoint short-circuit)                                       *)
(* ------------------------------------------------------------------ *)

let rbac_feature () : feature =
  let options = ref (empty_map ()) in
  let perms = ref [] in
  let f = { f_name = "rbac"; f_version = "0.0.1"; f_active = true; f_options = Noval;
            f_init = (fun _ _ -> ()); f_hook = (fun _ _ -> ()) } in
  let lock = Atomic.make false in
  let track ctx required allowed =
    let cl = cc ctx in
    let bucket = track_bucket cl "rbac" (fun () -> jo [("allowed", Num 0.); ("denied", Num 0.); ("last", Noval)]) in
    let last = (cu ctx).u_clean ctx
        (jo ([("required", Str required); ("allowed", Bool allowed);
              ("op", Str ctx.c_op.op_name)] @ action_fields ctx)) in
    locked lock (fun () ->
        bump_num bucket (if allowed then "allowed" else "denied") 1.;
        setp bucket "last" last) in
  let required ctx =
    let rules = match getp !options "rules" with Map _ as m -> m | _ -> empty_map () in
    let rule_for k = match getp rules k with Noval | Null -> None | v -> Some (vstr_of v) in
    List.find_map rule_for (op_keys ctx) in
  let reject ctx req =
    track ctx req false;
    let opname = if ctx.c_op.op_name <> "" && ctx.c_op.op_name <> "_" then ctx.c_op.op_name else "?" in
    let opname = match op_action ctx with Some a -> opname ^ ":" ^ a | None -> opname in
    let err = ctx_make_error ctx "rbac_denied"
        ("Permission \"" ^ req ^ "\" required for operation \"" ^ opname ^ "\"") in
    Hashtbl.replace ctx.c_out "point" (OErr err) in
  f.f_init <- (fun _ctx opts ->
      options := (match to_map opts with Map _ -> opts | _ -> empty_map ());
      f.f_active <- opt_active opts;
      perms := opt_str_list !options "permissions" ~default:[]);
  f.f_hook <- (fun name ctx ->
      if name = "PrePoint" && f.f_active then
        match required ctx with
        | None -> if getp !options "deny" = Bool true then reject ctx "<default-deny>"
        | Some req ->
          if List.mem "*" !perms || List.mem req !perms then track ctx req true
          else reject ctx req);
  f

(* ------------------------------------------------------------------ *)
(* validate (PreSpec / PreDone payload checks)                         *)
(* ------------------------------------------------------------------ *)
(* Payload validation against the model's own field types. The ocaml port
 * of tm/ts/src/feature/validate/ValidateFeature.ts.
 *
 * The specs are NOT written here and not written in the model either: every
 * entity field already carries a canonical type sentinel (`$STRING`,
 * `$INTEGER`, a union for an OpenAPI multi-type). The generator maps them
 * once (helpers/canonSpec) into the vocabulary validate speaks and emits
 * Sdk_schema.entity_spec_value, so a field whose type changes in the API
 * spec changes what this feature enforces with no edit anywhere.
 *
 * WHAT IS CHECKED
 *   outbound (PreSpec)  the payload the caller asked to send, against
 *                       spec.op[opname] - the operation's request shape.
 *   inbound  (PreDone)  each record the operation returned, against
 *                       spec.data - the entity's own field types.
 *
 * WHAT IS NOT. The model carries no array element types, no nested object
 * schemas, no enums, formats or bounds, so this checks the shape the model
 * knows and nothing more.
 *
 * Short-circuit mechanism: the failure error goes into ctx.c_out "spec" as
 * an OErr, which make_spec_util already returns as the operation's error
 * rather than using as a spec - the same seam rbac uses one stage earlier
 * through "point". *)

(* Built rather than written, so the backticks cannot be lost in an edit. *)
let validate_open = String.make 1 (Char.chr 96) ^ "$OPEN" ^ String.make 1 (Char.chr 96)

(* The spec tree with every `$OPEN` marker removed, so an undeclared key is an
 * error rather than a pass. Rebuilt rather than mutated: the schema module
 * memoises one value every client in the process reads. *)
let rec validate_close (node : value) : value =
  match node with
  | List r -> lst (List.map validate_close !r)
  | Map m ->
    let out = empty_map () in
    List.iter (fun (k, v) ->
        if k <> validate_open then ignore (setp out k (validate_close v))) m.entries;
    out
  | v -> v

(* A binary field's value was lifted out of the data before this hook: it is
 * checked as file content and described in the payload, never typed as
 * text. In this closed union content is a source passed beside the data, a
 * string, a reader, or a list of them; a list of numbers is not content. *)
let rec describe_content (l : lifted) : value option =
  match l with
  | LSource s -> Some (Sdk_binary.describe s)
  | LValue (Str t) -> Some (jo [("binary$", Str "bytes"); ("size", vint_of (String.length t))])
  | LValue (Func _) -> Some (jo [("binary$", Str "stream")])
  | LValue (List r) ->
    let items = List.map (fun v -> describe_content (LValue v)) (List.filter (fun v -> not (is_nullish v)) !r) in
    if List.mem None items then None else Some (ja (List.filter_map (fun x -> x) items))
  | LValue _ -> None

let type_word (l : lifted) : string =
  match l with
  | LValue (List _) -> "a list holding other values"
  | LValue (Num _) -> "number"
  | LValue (Bool _) -> "boolean"
  | LValue (Map _) -> "object"
  | LValue Null -> "null"
  | _ -> "undefined"

let lifted_content (ctx : ctx) (opspec : value) (payload : value) : value * string list =
  let lifted = List.filter (fun (n, _) -> n <> Sdk_binary.raw_body_key)
      (Option.value ctx.c_sources ~default:[]) in
  if lifted = [] then (opspec, [])
  else begin
    let spec = empty_map () in
    (match opspec with Map _ -> List.iter (fun k -> setp spec k (getp opspec k)) (keysof opspec) | _ -> ());
    let any = String.make 1 (Char.chr 96) ^ "$ANY" ^ String.make 1 (Char.chr 96) in
    let names = List.sort_uniq compare (List.map fst lifted) in
    let errs = List.filter_map (fun name ->
        let values = List.filter_map (fun (n, l) -> if n = name then Some l else None) lifted in
        let descs = List.map describe_content values in
        setp spec name (Str any);
        if List.mem None descs then
          Some ("Expected field " ^ name ^ " to be file content (a binary source, bytes or a string), but found " ^
                type_word (List.hd (List.filter (fun l -> describe_content l = None) values)) ^ ".")
        else begin
          setp payload name (match descs with [Some d] -> d | ds -> ja (List.filter_map (fun x -> x) ds));
          None
        end) names in
    (spec, errs)
  end

let validate_feature () : feature =
  let options = ref (empty_map ()) in
  let spec = ref (empty_map ()) in
  let request = ref true in
  let response = ref false in
  let mode = ref "throw" in
  let f = { f_name = "validate"; f_version = "0.0.1"; f_active = true; f_options = Noval;
            f_init = (fun _ _ -> ()); f_hook = (fun _ _ -> ()) } in

  let entname ctx =
    match ctx.c_entity with
    | Some e when e.e_name <> "" && e.e_name <> "_" -> e.e_name
    | _ -> ctx.c_op.op_entity in

  let entity_spec ctx = getp !spec (entname ctx) in

  (* An operation's spec, and for a call that selects an action what that
   * action's own route takes laid over it. *)
  let op_spec ctx opname =
    let espec = entity_spec ctx in
    let plain = getp (getp espec "op") opname in
    let own = match get_str (getp ctx.c_point "select") "$action" with
      | Some action -> getp (getp (getp espec "action") opname) action
      | None -> Noval in
    match plain, own with
    | Map _, Map _ ->
      let laid = empty_map () in
      List.iter (fun part -> List.iter (fun name -> setp laid name (getp part name)) (keysof part)) [plain; own];
      laid
    | _ -> plain in

  (* A call through a handle takes its arguments from the entity's match, which
   * may hold one under the name it is sent by. One the spec does not name is
   * the slot's own: it is left out, for strict to find no unknown key. *)
  let handle_payload ctx opspec out =
    List.iter (fun kind ->
        List.iter (fun arg ->
            let v = handle_arg ctx ctx.c_point kind arg in
            if given v then begin
              ignore (delprop out (getp arg "orig"));
              ignore (delprop out (getp arg "name"));
              let name = get_str_d arg "name" "" in
              if given (getp opspec name) then setp out name v
            end)
          (declared_args ctx.c_point kind))
      ["query"; "header"; "cookie"];
    List.iter (fun arg ->
        let name = get_str_d arg "name" "" in
        let v = param_value ctx ctx.c_point name in
        if given v then setp out name v)
      (declared_args ctx.c_point "params") in

  (* The payload an operation is about to send.
   *
   * TWO SLOTS, AND THE OP PICKS. A body op (create/update/patch) carries the
   * caller's argument in c_reqdata over the entity's c_data; a match op
   * (load/list/remove) carries it in c_reqmatch over c_match. So reading
   * c_reqdata for every op would check a load against the entity's STALE
   * stored match and reject it for the id the caller had just supplied. *)
  let payload ctx opname opspec =
    let body = opname = "create" || opname = "update" || opname = "patch" in
    let base = if body then ctx.c_data else ctx.c_match in
    let req = if body then ctx.c_reqdata else ctx.c_reqmatch in
    let out = empty_map () in
    List.iter (fun src ->
        match src with
        | Map m -> List.iter (fun (k, v) -> ignore (setp out k v)) m.entries
        | _ -> ()) [base; req];
    if through_handle ctx then handle_payload ctx opspec out;
    (* `$action` SELECTS A CUSTOM ENDPOINT; it is not a field of the record,
     * and under `strict` every custom-action call would be rejected for the
     * one key that made it reachable. *)
    ignore (delprop out (Str "$action"));
    (* Nor is `$body`, the raw request body. *)
    ignore (delprop out (Str "$body"));
    if body then canonical_request ctx.c_point out else out in

  (* One validate call. Errors are COLLECTED, never raised: validate raises on
   * the first failure unless given an errs list, and a caller fixing a
   * payload wants every problem with it, not the first one.
   *
   * NO `onInvalid` IN THIS PORT, and deliberately: the model types it a
   * `$FUNCTION`, but `value`'s Func constructor holds an INJECTOR
   * (inj -> value -> string -> value -> value), which is not a callback a
   * report can be handed to. Every failure still reaches the caller through
   * the operation's error; a port that grows a callback slot on the feature
   * record can add it here. *)
  let check ctx data sp =
    ignore ctx;
    let errs = empty_list () in
    let idef = { (default_injdef ()) with d_errs = errs } in
    (try ignore (validate ~inj:(IDef idef) data sp) with
     | Struct_error m ->
       (* A spec this port cannot run at all (rather than a payload that fails
        * it) must not take the operation down with it: report it like any
        * other failure and let `mode` decide. *)
       if size errs = 0 then ignore (setprop errs (Num 0.) (Str m))
     | _ -> if size errs = 0 then ignore (setprop errs (Num 0.) (Str "validate failed")));
    (match errs with
     | List r -> List.map (fun e -> match e with Str s -> s | v -> stringify v) !r
     | _ -> []) in

  f.f_init <- (fun _ctx opts ->
      options := (match to_map opts with Map _ -> opts | _ -> empty_map ());
      f.f_active <- opt_active opts;
      (* DEFAULTS ARE APPLIED HERE, not by the option spec. The model's
       * config.options documents them and types them; it does not inject
       * them, because each feature entry in the spec is optional and struct
       * fills in nothing through an optional union. *)
      request := getp !options "request" <> Bool false;
      response := getp !options "response" = Bool true;
      (* FAIL CLOSED. Only the exact string "report" selects report mode, so a
       * typo still rejects rather than silently turning enforcement off. *)
      mode := (if opt_str !options "mode" ~default:"throw" = "report" then "report" else "throw");
      (* `strict` is applied ONCE, here, rather than per call. *)
      let entityspec = Sdk_schema.entity_spec_value () in
      spec := (if getp !options "strict" = Bool true then validate_close entityspec
               else entityspec));

  f.f_hook <- (fun name ctx ->
      if name = "PreSpec" && f.f_active && !request then begin
        let opname = ctx.c_op.op_name in
        let opspec = op_spec ctx opname in
        if not (is_nullish opspec) then begin
          let data = payload ctx opname opspec in
          let (opspec, contenterrs) = lifted_content ctx opspec data in
          let errs = contenterrs @ check ctx data opspec in
          if errs <> [] && !mode <> "report" then
            let err = ctx_make_error ctx "validate_failed"
                ("Invalid " ^ opname ^ " request for entity \"" ^ entname ctx ^ "\": "
                 ^ String.concat "; " errs) in
            Hashtbl.replace ctx.c_out "spec" (OErr err)
        end
      end
      else if name = "PreDone" && f.f_active && !response then begin
        let dataspec = getp (entity_spec ctx) "data" in
        match ctx.c_result with
        | Some result when not (is_nullish dataspec) && not (is_nullish result.rt_resdata) ->
          (* A list op returns many records and a load returns one; both are
           * checked against the same record spec, because they are the same
           * entity.
           *
           * NO UNWRAP STEP, unlike the ts and go ports: make_result_util
           * already stores a list entry as the record itself rather than as
           * the entity object. *)
          let records = (match result.rt_resdata with
              | List r -> !r
              | v -> [v]) in
          let errs = List.concat_map (fun record ->
              (* A NON-OBJECT IS A FAILURE, not something to skip: a load that
               * answered 42 where the entity's spec wants a record must not
               * pass this feature silently. *)
              if is_nullish record then [] else check ctx record dataspec)
              records in
          if errs <> [] && !mode <> "report" then begin
            let err = ctx_make_error ctx "validate_failed"
                ("Invalid response for entity \"" ^ entname ctx ^ "\": "
                 ^ String.concat "; " errs) in
            (* BOTH, and rt_ok is the load-bearing half: done returns
             * rt_resdata whenever rt_ok is true and never looks at rt_err.
             * AND THE DATA GOES: the load/update paths put rt_resdata into
             * the entity's own state BEFORE done raises. *)
            result.rt_ok <- false;
            result.rt_err <- Some err;
            result.rt_resdata <- Noval
          end
        | _ -> ()
      end);
  f

(* ------------------------------------------------------------------ *)
(* metrics                                                             *)
(* ------------------------------------------------------------------ *)

let metrics_feature () : feature =
  let options = ref (empty_map ()) in
  let f = { f_name = "metrics"; f_version = "0.0.1"; f_active = true; f_options = Noval;
            f_init = (fun _ _ -> ()); f_hook = (fun _ _ -> ()) } in
  let lock = Atomic.make false in
  let metrics ctx = track_bucket (cc ctx) "metrics"
      (fun () -> jo [("total", jo [("count", Num 0.); ("ok", Num 0.); ("err", Num 0.); ("totalMs", Num 0.); ("maxMs", Num 0.)]);
                     ("ops", empty_map ())]) in
  let bump b ok dur =
    bump_num b "count" 1.;
    bump_num b (if ok then "ok" else "err") 1.;
    bump_num b "totalMs" dur;
    if dur > (match getp b "maxMs" with Num n -> n | _ -> 0.) then setp b "maxMs" (Num dur) in
  (* Each bucket is cleaned on its own, so a sensitive word in an operation
     name cannot mask the counters filed under it. *)
  let counters ctx m =
    let clean = (cu ctx).u_clean ctx in
    let ops = getp m "ops" in
    let out = empty_map () in
    List.iter (fun k -> setp out k (clean (getp ops k))) (keysof ops);
    jo [("total", clean (getp m "total")); ("ops", out)] in
  let record ctx ok =
    match scratch_get ctx "metrics_start" with
    | Some (Num start) ->
      scratch_del ctx "metrics_start";
      let dur = Float.max 0. (now_of !options -. start) in
      let m = metrics ctx in
      let key = op_file_key ctx in
      let moved = Sdk_binary.transfer_moved ctx in
      let sink = getp !options "sink" in
      (* The sink is called without the lock, with the counters as they were. *)
      let held = locked lock (fun () ->
          let ops = getp m "ops" in
          let opb = match getp ops key with Map _ as b -> b
            | _ -> let b = jo [("count", Num 0.); ("ok", Num 0.); ("err", Num 0.); ("totalMs", Num 0.); ("maxMs", Num 0.)] in setp ops key b; b in
          bump (getp m "total") ok dur; bump opb ok dur;
          (* Bytes a file transfer moved, beside the counts; never the bytes. *)
          (match moved with
           | Some (_, way, Some n) ->
             List.iter (fun b ->
                 let bytes = match getp b "bytes" with
                   | Map _ as x -> x
                   | _ -> let x = jo [("read", Num 0.); ("written", Num 0.)] in setp b "bytes" x; x in
                 bump_num bytes (if way = "read" then "read" else "written") (float_of_int n))
               [getp m "total"; opb]
           | Some (_, _, None) | None -> ());
          match sink with Func _ -> clone m | _ -> Noval) in
      (match sink with
       | Func _ as fn -> (try ignore (call_vfn fn (counters ctx held)) with _ -> ())
       | _ -> ())
    | _ -> () in
  f.f_init <- (fun ctx opts ->
      options := (match to_map opts with Map _ -> opts | _ -> empty_map ());
      f.f_active <- opt_active opts;
      ignore (metrics ctx));
  f.f_hook <- (fun name ctx ->
      if f.f_active then match name with
        | "PrePoint" -> scratch_set ctx "metrics_start" (Num (now_of !options))
        | "PreDone" ->
          let ok = (match ctx.c_result with Some r -> r.rt_ok && r.rt_err = None | None -> false) in
          record ctx ok
        | "PreUnexpected" -> record ctx false
        | _ -> ());
  f

(* ------------------------------------------------------------------ *)
(* telemetry                                                           *)
(* ------------------------------------------------------------------ *)

(* W3C trace context: lowercase hex from the platform's random source, never all
   zeros. Where /dev/urandom cannot be read, a state the system seeds stands in. *)
let telemetry_random_hex nbytes =
  let read () =
    try
      let ic = open_in_bin "/dev/urandom" in
      let s = (try really_input_string ic nbytes with e -> close_in ic; raise e) in
      close_in ic; s
    with _ ->
      let st = random_state () in
      String.init nbytes (fun _ -> Char.chr (Random.State.int st 256)) in
  let rec go () =
    let s = read () in
    let zero = ref true in
    String.iter (fun c -> if c <> '\000' then zero := false) s;
    if !zero then go ()
    else begin
      let b = Buffer.create (2 * nbytes) in
      String.iter (fun c -> Buffer.add_string b (Printf.sprintf "%02x" (Char.code c))) s;
      Buffer.contents b
    end in
  go ()

let telemetry_feature () : feature =
  let options = ref (empty_map ()) in
  let f = { f_name = "telemetry"; f_version = "0.0.1"; f_active = true; f_options = Noval;
            f_init = (fun _ _ -> ()); f_hook = (fun _ _ -> ()) } in
  let lock = Atomic.make false in
  let telemetry ctx = track_bucket (cc ctx) "telemetry"
      (fun () -> jo [("spans", empty_list ()); ("active", Num 0.)]) in
  let gen_id kind =
    match getp !options "idgen" with
    | Func _ as fn -> vstr_of (call_vfn fn (Str kind))
    | _ -> telemetry_random_hex (if kind = "trace" then 16 else 8) in
  let close ctx ok =
    match scratch_get ctx "telemetry_span" with
    | Some (Map _ as span) ->
      scratch_del ctx "telemetry_span";
      let end_ = now_of !options in
      setp span "end" (Num end_);
      setp span "durationMs" (Num (Float.max 0. (end_ -. (match getp span "start" with Num n -> n | _ -> 0.))));
      setp span "ok" (Bool ok);
      let out = (cu ctx).u_clean ctx span in
      let t = telemetry ctx in
      locked lock (fun () ->
          bump_num t "active" (-1.);
          push_record (getp t "spans") !options out);
      (match getp !options "exporter" with Func _ as fn -> (try ignore (call_vfn fn out) with _ -> ()) | _ -> ())
    | _ -> () in
  f.f_init <- (fun ctx opts ->
      options := (match to_map opts with Map _ -> opts | _ -> empty_map ());
      f.f_active <- opt_active opts;
      ignore (telemetry ctx));
  f.f_hook <- (fun name ctx ->
      if f.f_active then match name with
        | "PrePoint" ->
          let entity = if ctx.c_op.op_entity <> "" then ctx.c_op.op_entity else "_" in
          let opname = if ctx.c_op.op_name <> "" then ctx.c_op.op_name else "_" in
          let span = jo [("traceId", Str (gen_id "trace")); ("spanId", Str (gen_id "span"));
                         ("correlationId", Str ctx.c_id);
                         ("name", Str (entity ^ "." ^ opname)); ("start", Num (now_of !options));
                         ("end", Noval); ("durationMs", Noval); ("ok", Noval)] in
          scratch_set ctx "telemetry_span" span;
          let t = telemetry ctx in
          locked lock (fun () -> bump_num t "active" 1.)
        | "PreRequest" ->
          (match scratch_get ctx "telemetry_span", ctx.c_spec with
           | Some (Map _ as span), Some spec ->
             let hopt = match getp !options "headers" with Map _ as h -> h | _ -> empty_map () in
             let hget k d = match getp hopt k with Str s -> s | _ -> d in
             let trace = hget "trace" "X-Trace-Id" and own = hget "span" "X-Span-Id" in
             let parent = hget "parent" "traceparent" in
             setp spec.sp_headers trace (getp span "traceId");
             setp spec.sp_headers own (getp span "spanId");
             setp spec.sp_headers parent
               (Str ("00-" ^ vstr_of (getp span "traceId") ^ "-" ^ vstr_of (getp span "spanId") ^ "-01"));
             add_percall ctx [trace; own; parent]
           | _ -> ())
        | "PreDone" ->
          let ok = (match ctx.c_result with Some r -> r.rt_ok && r.rt_err = None | None -> false) in
          close ctx ok
        | "PreUnexpected" -> close ctx false
        | _ -> ());
  f

(* ------------------------------------------------------------------ *)
(* debug                                                               *)
(* ------------------------------------------------------------------ *)

let debug_feature () : feature =
  let options = ref (empty_map ()) in
  let f = { f_name = "debug"; f_version = "0.0.1"; f_active = true; f_options = Noval;
            f_init = (fun _ _ -> ()); f_hook = (fun _ _ -> ()) } in
  let lock = Atomic.make false in
  let debug ctx = track_bucket (cc ctx) "debug" (fun () -> jo [("entries", empty_list ())]) in
  (* The core clean rules apply (clean.keys, every registered value); the
     feature's own `redact` list ADDS header names on top of them. *)
  let redact ctx headers =
    match headers with
    | Map _ ->
      let patterns = List.map string_lower (opt_str_list !options "redact" ~default:[]) in
      let out = empty_map () in
      List.iter (fun k -> if List.mem (string_lower k) patterns then setp out k (Str "[redacted]") else setp out k (getp headers k)) (keysof headers);
      (cu ctx).u_clean ctx out
    | _ -> empty_map () in
  let tracing () = getp !options "trace" = Bool true in
  (* Names, never values: bounded whatever the call carries. *)
  let key_names v =
    match v with
    | Map _ -> lst (List.map (fun k -> Str k) (List.sort compare (keysof v)))
    | _ -> lst [] in
  let copy_map v =
    let out = empty_map () in
    (match v with Map _ -> List.iter (fun k -> setp out k (getp v k)) (keysof v) | _ -> ());
    out in
  let open_entry ctx =
    match scratch_get ctx "debug_entry" with
    | Some (Map _ as entry) -> entry
    | _ ->
      let opname = (if ctx.c_op.op_entity <> "" then ctx.c_op.op_entity else "_") ^ "." ^ (if ctx.c_op.op_name <> "" then ctx.c_op.op_name else "_") in
      let entry = jo [
        ("op", Str opname);
        ("correlationId", Str ctx.c_id);
        ("method", Noval); ("url", Noval); ("headers", Noval);
        ("start", Num (now_of !options)); ("status", Noval); ("ok", Noval);
        ("durationMs", Noval); ("error", Noval) ] in
      if tracing () then setp entry "trace" (empty_map ());
      scratch_set ctx "debug_entry" entry;
      entry in
  let finish ctx ok =
    match scratch_get ctx "debug_entry" with
    | Some (Map _ as entry) ->
      scratch_del ctx "debug_entry";
      let result_ok = match ctx.c_result with Some r -> r.rt_ok | None -> true in
      setp entry "ok" (Bool (ok && result_ok));
      setp entry "durationMs" (Num (Float.max 0. (now_of !options -. (match getp entry "start" with Num n -> n | _ -> 0.))));
      (if getp entry "status" = Noval then match ctx.c_result with Some r -> setp entry "status" (vint_of r.rt_status) | None -> ());
      (* The whole entry leaves through the buffer and the callback: the url
         and the error message can carry a query credential the header mask
         never saw. *)
      let entry = (cu ctx).u_clean ctx entry in
      let buf = getp (debug ctx) "entries" in
      let mx = max 0 (opt_int !options "max" ~default:100) in
      locked lock (fun () ->
          match buf with
          | List r ->
            r := !r @ [entry];
            while List.length !r > mx do (match !r with _ :: tl -> r := tl | [] -> ()) done
          | _ -> ());
      (match getp !options "onEntry" with Func _ as fn -> (try ignore (call_vfn fn entry) with _ -> ()) | _ -> ())
    | _ -> () in
  f.f_init <- (fun ctx opts ->
      options := (match to_map opts with Map _ -> opts | _ -> empty_map ());
      f.f_active <- opt_active opts;
      ignore (debug ctx));
  f.f_hook <- (fun name ctx ->
      if f.f_active then match name with
        (* A trace opens the entry with the call, so a call that stops before
           its request is recorded too. *)
        | "PrePoint" ->
          if tracing () then
            (match getp (open_entry ctx) "trace" with
             | Map _ as trace ->
               setp trace "context" (jo [
                 ("op", Str ctx.c_op.op_name); ("entity", Str ctx.c_op.op_entity);
                 ("match", key_names ctx.c_match); ("data", key_names ctx.c_data);
                 ("reqmatch", key_names ctx.c_reqmatch); ("reqdata", key_names ctx.c_reqdata) ])
             | _ -> ())
        | "PreRequest" ->
          let entry = open_entry ctx in
          (match ctx.c_spec with
           | Some s ->
             setp entry "method" (Str s.sp_method);
             setp entry "url" (Str (if s.sp_url <> "" then s.sp_url else s.sp_path));
             let headers = redact ctx s.sp_headers in
             setp entry "headers" headers;
             (* Copied now: a later hook adds to the live spec. *)
             (match getp entry "trace" with
              | Map _ as trace ->
                let snap = jo [
                  ("method", Str s.sp_method); ("path", Str s.sp_path);
                  ("params", copy_map s.sp_params); ("query", copy_map s.sp_query);
                  ("headers", headers) ] in
                if s.sp_url <> "" then setp snap "url" (Str s.sp_url);
                (match s.sp_body with Noval -> () | b -> setp snap "body" b);
                setp trace "spec" snap
              | _ -> ())
           | None -> setp entry "headers" (redact ctx Noval))
        | "PreResponse" ->
          (match scratch_get ctx "debug_entry" with
           | Some (Map _ as entry) ->
             (match ctx.c_response with Some r -> setp entry "status" (vint_of r.rs_status) | None -> ());
             (match getp entry "url" with (Noval | Str "") -> (match ctx.c_spec with Some s when s.sp_url <> "" -> setp entry "url" (Str s.sp_url) | _ -> ()) | _ -> ());
             (* The body is serialised here, where clean cannot mask a field by its
                name, so only its size is kept; trace.spec.body holds the payload. *)
             (match getp entry "trace", scratch_get ctx "fetchdef" with
              | (Map _ as trace), Some (Map _ as fetchdef) ->
                let sent = jo [
                  ("url", getp fetchdef "url"); ("method", getp fetchdef "method");
                  ("headers", redact ctx (getp fetchdef "headers")) ] in
                (match getp fetchdef "body" with
                 | Str b -> setp sent "bodySize" (vint_of (String.length b))
                 | _ -> ());
                setp trace "fetchdef" sent
              | _ -> ())
           | _ -> ())
        | "PreDone" -> finish ctx true
        | "PreUnexpected" ->
          (match scratch_get ctx "debug_entry" with
           | Some (Map _ as entry) ->
             (match ctx.c_ctrl.ctrl_err with Some e -> setp entry "error" (Str e.err_msg) | None -> ())
           | _ -> ());
          finish ctx false
        | _ -> ());
  f

(* ------------------------------------------------------------------ *)
(* audit                                                               *)
(* ------------------------------------------------------------------ *)

let audit_feature () : feature =
  let options = ref (empty_map ()) in
  let seq = ref 0 in
  let f = { f_name = "audit"; f_version = "0.0.1"; f_active = true; f_options = Noval;
            f_init = (fun _ _ -> ()); f_hook = (fun _ _ -> ()) } in
  let lock = Atomic.make false in
  let audit ctx = track_bucket (cc ctx) "audit" (fun () -> jo [("records", empty_list ())]) in
  let emit ctx outcome =
    match scratch_get ctx "audit_seen" with
    | Some (Bool true) -> ()
    | _ ->
      scratch_set ctx "audit_seen" (Bool true);
      let actor = match ctx.c_ctrl.ctrl_actor with
        | Noval | Null -> (match getp !options "actor" with Noval | Null -> Str "anonymous" | a -> a)
        | a -> a in
      let fields = [
        ("ts", Num (now_of !options)); ("actor", actor);
        ("entity", Str (if ctx.c_op.op_entity <> "" then ctx.c_op.op_entity else "_"));
        ("op", Str (if ctx.c_op.op_name <> "" then ctx.c_op.op_name else "_"));
        ("outcome", Str outcome);
        ("status", (match ctx.c_result with Some r -> vint_of r.rt_status | None -> Noval));
        ("correlationId", Str ctx.c_id) ] @ action_fields ctx
        @ (match Sdk_binary.transfer_moved ctx with
            | Some (slot, _, Some n) -> [("slot", Str slot); ("bytes", vint_of n)]
            | Some (slot, _, None) -> [("slot", Str slot); ("streamed", Bool true)]
            | None -> []) in
      let records = getp (audit ctx) "records" in
      let mx = max 0 (opt_int !options "max" ~default:1000) in
      (* The sequence number is taken with the append, so the records keep
         its order. *)
      let record = locked lock (fun () ->
          incr seq;
          let record = (cu ctx).u_clean ctx (jo (("seq", vint_of !seq) :: fields)) in
          (match records with
           | List r ->
             r := !r @ [record];
             while List.length !r > mx do (match !r with _ :: tl -> r := tl | [] -> ()) done
           | _ -> ());
          record) in
      (match getp !options "sink" with Func _ as fn -> (try ignore (call_vfn fn record) with _ -> ()) | _ -> ()) in
  f.f_init <- (fun ctx opts ->
      options := (match to_map opts with Map _ -> opts | _ -> empty_map ());
      f.f_active <- opt_active opts;
      seq := 0;
      ignore (audit ctx));
  f.f_hook <- (fun name ctx ->
      if f.f_active then match name with
        | "PreDone" ->
          let ok = (match ctx.c_result with Some r -> r.rt_ok && r.rt_err = None | None -> false) in
          emit ctx (if ok then "ok" else "error")
        | "PreUnexpected" -> emit ctx "error"
        | _ -> ());
  f

(* ------------------------------------------------------------------ *)
(* cost                                                                *)
(* ------------------------------------------------------------------ *)
(* Prices every transport ATTEMPT and commits the spend once per
   OPERATION. Mirrors tm/ts/src/feature/cost/CostFeature.ts; the corpus
   cases are .sdk/test/feature/cost.aontu.

   ORDER MATTERS. Cost must sit INSIDE the cache, or a response served from
   cache is charged for money that was never spent. Activate in array form
   with cost first: [{ name: 'cost' }, { name: 'cache' }]. *)

let cost_feature () : feature =
  let options = ref (empty_map ()) in
  (* Per-context accumulation: attempts are priced as they happen and the
     total is committed once, at PreDone. *)
  let pending : (string, value) Hashtbl.t = Hashtbl.create 8 in
  let seq = ref 0 in
  let f = { f_name = "cost"; f_version = "0.0.1"; f_active = true; f_options = Noval;
            f_init = (fun _ _ -> ()); f_hook = (fun _ _ -> ()) } in
  (* The pending table and the record; a call's own pending entry is its alone. *)
  let lock = Atomic.make false in

  let per_unit () = opt_num !options "perUnit" ~default:0. in
  let limit () = opt_num !options "budget" ~default:0. in

  let record ctx =
    let cl = cc ctx in
    track_bucket cl "cost" (fun () ->
        jo [("currency", Str (opt_str !options "currency" ~default:"USD"));
            ("total", jo [("calls", Num 0.); ("attempts", Num 0.); ("amount", Num 0.);
                          ("reported", Num 0.); ("estimated", Num 0.)]);
            ("ops", empty_map ()); ("actors", empty_map ());
            ("budget", jo [("limit", Num (limit ())); ("spent", Num 0.);
                           ("remaining", Num (limit ())); ("exceeded", Bool false)]);
            ("last", Noval)]) in

  let new_pending () =
    jo [("attempts", Num 0.); ("amount", Num 0.); ("reported", Num 0.);
        ("estimated", Num 0.); ("source", Str "none"); ("piped", Bool false)] in

  let pending_for ctx =
    locked lock (fun () ->
        match Hashtbl.find_opt pending ctx.c_id with
        | Some p -> p
        | None -> let p = new_pending () in Hashtbl.replace pending ctx.c_id p; p) in

  (* A header figure is server-stated, so it beats the table and the unit. *)
  let price_header res =
    let name = opt_str !options "header" ~default:"" in
    if name = "" then None
    else match header_ci (getp res "headers") name with
      | Noval | Null -> None
      | v -> (match float_of_string_opt (vstr_of v) with
          | Some n -> Some (n *. per_unit (), "header")
          | None -> None) in

  (* Keyed as rbac's rules are. *)
  let price_rate ctx =
    let rates = match getp !options "rates" with Map _ as m -> m | _ -> empty_map () in
    let pick k = match getp rates k with Num n -> Some (n, "table") | _ -> None in
    List.find_map pick (op_keys ctx) in

  (* Price one attempt: a header figure the API reported, else the rate table,
     else the flat unit. A redirect can leave the answer with another origin;
     one with no origin, which a transport given relative URLs reports, is the
     API's. *)
  let price ctx res url =
    let answered = match getp res "url" with Str at when at <> "" -> at | _ -> url in
    let foreign = Sdk_origin.origin_of answered <> "" && not (Sdk_origin.api_origin ctx answered) in
    match if foreign then None else price_header res with
    | Some p -> p
    | None ->
      match price_rate ctx with
      | Some p -> p
      | None ->
        let unit = opt_num !options "unit" ~default:0. in
        if unit <> 0. then (unit, "unit") else (0., "none") in

  (* A usage figure from the parsed result body, priced by perUnit. Read at
     commit, not at the transport seam, because the body is one-shot. *)
  let price_body ctx =
    let path = opt_str !options "path" ~default:"" in
    if path = "" then None
    else match ctx.c_result with
      | None -> None
      | Some rt ->
        (match rt.rt_body with
         | Map _ ->
           (match getpath_s rt.rt_body path with
            | Num n -> Some (n *. per_unit ())
            | Str s -> (match float_of_string_opt s with
                | Some n -> Some (n *. per_unit ()) | None -> None)
            | _ -> None)
         | _ -> None) in

  let spend rec_ amount reported estimated =
    let total = getp rec_ "total" in
    bump_num total "amount" amount;
    bump_num total "reported" reported;
    bump_num total "estimated" estimated;
    let budget = getp rec_ "budget" in
    let lim = match getp budget "limit" with Num n -> n | _ -> 0. in
    let spent = match getp total "amount" with Num n -> n | _ -> 0. in
    setp budget "spent" (Num spent);
    setp budget "remaining" (Num (if lim > 0. then max 0. (lim -. spent) else 0.));
    if lim > 0. && spent >= lim then setp budget "exceeded" (Bool true) in

  let bump bucket key amount =
    let b = match getp bucket key with
      | Map _ as m -> m
      | _ -> let m = jo [("calls", Num 0.); ("amount", Num 0.)] in setp bucket key m; m in
    bump_num b "calls" 1.;
    bump_num b "amount" amount in

  (* `key` files the spend; `action` is named on the record when there is one. *)
  let commit ctx p key entity opname action =
    let rec_ = record ctx in
    let amount = ref (match getp p "amount" with Num n -> n | _ -> 0.) in
    let reported = ref (match getp p "reported" with Num n -> n | _ -> 0.) in
    let estimated = ref (match getp p "estimated" with Num n -> n | _ -> 0.) in
    let source = ref (vstr_of (getp p "source")) in

    (* A body figure prices the whole call, so it REPLACES the per-attempt
       estimate rather than adding to it - and, being server-stated, the
       whole amount counts as reported. *)
    (match price_body ctx with
     | Some b -> amount := b; reported := b; estimated := 0.; source := "body"
     | None -> ());

    let actor = match ctx.c_ctrl.ctrl_actor with
      | Str a when a <> "" -> a
      | _ -> opt_str !options "actor" ~default:"anonymous" in

    (* The spend, its sequence number and the last record change together. *)
    let last = locked lock (fun () ->
        spend rec_ !amount !reported !estimated;
        bump_num (getp rec_ "total") "calls" 1.;
        bump (getp rec_ "ops") key !amount;
        bump (getp rec_ "actors") actor !amount;
        incr seq;
        let last = (cu ctx).u_clean ctx
            (jo ([("seq", Num (float_of_int !seq)); ("entity", Str entity); ("op", Str opname);
                  ("actor", Str actor); ("amount", Num !amount);
                  ("currency", getp rec_ "currency"); ("source", Str !source);
                  ("attempts", getp p "attempts")] @ action)) in
        setp rec_ "last" last;
        last) in
    (match getp !options "sink" with Func _ as fn -> (try ignore (call_vfn fn last) with _ -> ()) | _ -> ()) in

  let finish ctx done_ =
    if f.f_active then
      match locked lock (fun () ->
          let p = Hashtbl.find_opt pending ctx.c_id in
          Hashtbl.remove pending ctx.c_id;
          p) with
      | None -> ()
      | Some p ->
        let attempts = match getp p "attempts" with Num n -> n | _ -> 0. in
        (* A FAILED operation that made no attempt never reached the network:
           the budget gate (or rbac, or an unresolvable endpoint) refused it.
           Committing would count a call that never happened.

           A SUCCEEDED operation that made no attempt is the opposite case: it
           was served from the cache. That is a real call, and the fact that it
           cost nothing is the whole point of ordering cost inside the cache. *)
        if done_ || attempts > 0. then begin
          let entity = if ctx.c_op.op_entity <> "" then ctx.c_op.op_entity else "_" in
          let opname = if ctx.c_op.op_name <> "" then ctx.c_op.op_name else "_" in
          commit ctx p (op_file_key ctx) entity opname (action_fields ctx)
        end in

  let charge ctx url fetchdef inner =
    (* A rejecting transport still costs an attempt: without this a run of
       connection-level failures under `retry` would be charged nothing, and
       an onBudget: 'deny' ceiling could never stop it. *)
    let (res, err) = inner ctx url fetchdef in
    let (amount, source) = price ctx res url in
    let p = pending_for ctx in
    bump_num p "attempts" 1.;
    bump_num p "amount" amount;
    bump_num p (if source = "header" || source = "body" then "reported" else "estimated") amount;
    setp p "source" (Str source);
    let rec_ = record ctx in
    locked lock (fun () -> bump_num (getp rec_ "total") "attempts" 1.);

    (* direct() and graphql() dispatch no pipeline hooks at all - no PrePoint
       to gate on and no PreDone to commit - so their spend is committed here
       or never. `piped` is set by PrePoint, so its absence is the signal. *)
    if getp p "piped" <> Bool true then begin
      locked lock (fun () -> Hashtbl.remove pending ctx.c_id);
      commit ctx p "_.direct" "_" "direct" []
    end;
    (res, err) in

  f.f_init <- (fun ctx opts ->
      options := (match to_map opts with Map _ -> opts | _ -> empty_map ());
      f.f_active <- opt_active opts;
      if f.f_active then begin
        Hashtbl.reset pending;
        seq := 0;
        ignore (record ctx);
        let u = cu ctx in
        let inner = u.u_fetcher in
        u.u_fetcher <- (fun fctx url fd ->
            (* A request to another origin is not the API's to charge. *)
            if Sdk_origin.bare_of fctx url fd <> None then inner fctx url fd
            else charge fctx url fd inner)
      end);

  f.f_hook <- (fun name ctx ->
      if f.f_active then
        match name with
        | "PrePoint" ->
          (* Mark the context as piped, so charge knows a PreDone is coming. *)
          let p = pending_for ctx in
          setp p "piped" (Bool true);
          let lim = limit () in
          if lim > 0. then begin
            let rec_ = record ctx in
            let spent = locked lock (fun () ->
                let spent = match getp (getp rec_ "total") "amount" with Num n -> n | _ -> 0. in
                if spent >= lim then setp (getp rec_ "budget") "exceeded" (Bool true);
                spent) in
            if spent >= lim then begin
              if opt_str !options "onBudget" ~default:"warn" = "deny" then begin
                let err = ctx_make_error ctx "cost_budget"
                    ("Cost budget of " ^ js_string (Num lim) ^ " " ^ vstr_of (getp rec_ "currency")
                     ^ " is spent (" ^ js_string (Num spent) ^ " used)") in
                Hashtbl.replace ctx.c_out "point" (OErr err)
              end
            end
          end
        | "PreDone" -> finish ctx true
        (* A failed operation never reaches PreDone - make_error dispatches
           PreUnexpected - so its attempts would be priced and discarded, and
           repeated failures could slip past an onBudget "deny" ceiling.
           `false` keeps a call that made NO attempt from being counted. *)
        | "PreUnexpected" -> finish ctx false
        | _ -> ());
  f

(* ------------------------------------------------------------------ *)
(* clienttrack                                                         *)
(* ------------------------------------------------------------------ *)

let clienttrack_feature () : feature =
  let options = ref (empty_map ()) in
  let session = ref "" and requests = ref 0 in
  let f = { f_name = "clienttrack"; f_version = "0.0.1"; f_active = true; f_options = Noval;
            f_init = (fun _ _ -> ()); f_hook = (fun _ _ -> ()) } in
  let lock = Atomic.make false in
  let name () = (opt_str !options "clientName" ~default:"ProjectName-SDK") ^ "/" ^ (opt_str !options "clientVersion" ~default:"0.0.1") in
  let gen_id kind =
    match getp !options "idgen" with
    | Func _ as fn -> vstr_of (call_vfn fn (Str kind))
    | _ -> String.sub kind 0 1 ^ "-" ^ random_hex 9 in
  let set_nc headers hname value =
    if is_noval (header_ci headers hname) then setp headers hname (Str value) in
  f.f_init <- (fun _ctx opts ->
      options := (match to_map opts with Map _ -> opts | _ -> empty_map ());
      f.f_active <- opt_active opts;
      requests := 0);
  f.f_hook <- (fun hname ctx ->
      if f.f_active then match hname with
        | "PostConstruct" ->
          let sid = locked lock (fun () ->
              session := (match getp !options "sessionId" with Str s -> s | _ -> gen_id "session");
              !session) in
          let cl = cc ctx in
          track_set cl "clienttrack" (jo [("session", Str sid); ("requests", Num 0.); ("clientName", Str (name ()))])
        | "PreRequest" ->
          (match ctx.c_spec with
           | None -> ()
           | Some spec ->
             let cl = cc ctx in
             (* Requests at once share the session the first of them sets, and
                the record names the request counted last. *)
             let (sid, request_id) = locked lock (fun () ->
                 if !session = "" then session := (match getp !options "sessionId" with Str s -> s | _ -> gen_id "session");
                 incr requests;
                 let request_id = gen_id "request" in
                 let bucket = track_bucket cl "clienttrack" (fun () -> jo [("session", Str !session); ("requests", Num 0.); ("clientName", Str (name ()))]) in
                 setp bucket "requests" (vint_of !requests);
                 setp bucket "lastRequestId" (Str request_id);
                 (!session, request_id)) in
             let hopt = match getp !options "headers" with Map _ as h -> h | _ -> empty_map () in
             let hget k d = match getp hopt k with Str s -> s | _ -> d in
             set_nc spec.sp_headers (hget "agent" "User-Agent") (name ());
             set_nc spec.sp_headers (hget "client" "X-Client-Id") sid;
             let request = hget "request" "X-Request-Id" in
             setp spec.sp_headers request (Str request_id);
             add_percall ctx [request])
        | _ -> ());
  f

(* ------------------------------------------------------------------ *)
(* paging                                                              *)
(* ------------------------------------------------------------------ *)

(* Relay pagination: the cursor is the `after` variable (or whatever the model
 * named it), and the page size is `first`. *)
let graphql_pre_request (options : value) (spec : spec) (point : value)
    (paging : value) : unit =
  match spec.sp_body with
  | Map _ as body ->
    let variables = match getp body "variables" with
      | Map _ as m -> m
      | _ -> let m = empty_map () in setp body "variables" m; m in

    let after_var = opt_str options "afterVar" ~default:"after" in
    let first_var = opt_str options "firstVar" ~default:"first" in

    (* Only bind variables the operation actually declares, or the server
     * rejects the document. *)
    let declared = match getpath_s point "graphql.vars" with
      | List r -> List.filter_map (fun v -> match getp v "name" with
          | Str n -> Some n | _ -> None) !r
      | _ -> [] in

    (match getp paging "cursor" with
     | Noval | Null -> ()
     | c -> if List.mem after_var declared then setp variables after_var c);

    (match getp options "limit" with
     | Noval | Null -> ()
     | lim ->
       if List.mem first_var declared && is_nullish (getp variables first_var)
       then setp variables first_var lim)
  | _ -> ()

(* The length of a URL's scheme and authority, or zero when it has none. *)
let paging_origin_len (s : string) : int =
  let n = String.length s in
  let is_alpha c = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') in
  let is_scheme c = is_alpha c || (c >= '0' && c <= '9') || c = '+' || c = '.' || c = '-' in
  if n = 0 || not (is_alpha s.[0]) then 0
  else begin
    let i = ref 1 in
    while !i < n && is_scheme s.[!i] do incr i done;
    if !i + 3 <= n && String.sub s !i 3 = "://" then begin
      let j = ref (!i + 3) in
      while !j < n && s.[!j] <> '/' && s.[!j] <> '?' && s.[!j] <> '#' do incr j done;
      !j
    end else 0
  end

(* Under the `next` option's default, a URL or an absolute path is a link and
 * anything else a cursor; `cursor` and `url` pin the reading. *)
let paging_is_link (v : value) (mode : string) : bool = match v with
  | Str s ->
    mode = "url" ||
    (mode <> "cursor" && (paging_origin_len s > 0 || (String.length s > 0 && s.[0] = '/')))
  | _ -> false

let paging_foreign (ctx : ctx) (link : string) : bool =
  paging_origin_len link > 0 && not (Sdk_origin.api_origin ctx link)

(* The operation's own origin, on a request that followed a link. *)
let paging_home (ctx : ctx) : string =
  match scratch_get ctx "paging" with Some (Str origin) -> origin | _ -> ""

let paging_unescape (s : string) : string =
  pct_decode (String.map (fun c -> if c = '+' then ' ' else c) s)

let paging_has_scheme (s : string) : bool =
  let n = String.length s in
  let is_alpha c = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') in
  let is_scheme c = is_alpha c || (c >= '0' && c <= '9') || c = '+' || c = '.' || c = '-' in
  if n = 0 || not (is_alpha s.[0]) then false
  else begin
    let i = ref 1 in
    while !i < n && is_scheme s.[!i] do incr i done;
    !i < n && s.[!i] = ':'
  end

let paging_cut (s : string) (c : char) : string * string option =
  match String.index_opt s c with
  | Some k -> (String.sub s 0 k, Some (String.sub s (k + 1) (String.length s - k - 1)))
  | None -> (s, None)

(* RFC 3986 section 5.2.4. *)
let paging_remove_dots (path : string) : string =
  let abs = String.length path > 0 && path.[0] = '/' in
  let segs = String.split_on_char '/' path in
  let segs = if abs then List.tl segs else segs in
  let n = List.length segs in
  let step (i, acc) seg =
    let acc =
      if seg = "." || seg = ".." then begin
        let acc = if seg = ".." then (match acc with _ :: tl -> tl | [] -> []) else acc in
        if i = n - 1 then "" :: acc else acc
      end else seg :: acc in
    (i + 1, acc) in
  let out = List.rev (snd (List.fold_left step (0, []) segs)) in
  (if abs then "/" else "") ^ String.concat "/" out

(* RFC 3986 reference resolution against the URL of the request that returned
 * the link, by hand: the standard library has no resolver. A link on the
 * operation's own origin, which a followed request passes as own, comes back
 * as its path and query, any other whole; an absolute link is left as it is. *)
let paging_resolve (link : string) (url : string) (own : string) : string =
  if url = "" || paging_has_scheme link then link
  else begin
    let link = fst (paging_cut link '#') in
    let on = paging_origin_len url in
    let site = String.sub url 0 on in
    let (site, link) =
      if not (String.starts_with ~prefix:"//" link) then (site, link)
      else begin
        let scheme = if on = 0 then "http" else fst (paging_cut site ':') in
        let (route, query) = paging_cut link '?' in
        let stop = Option.value ~default:(String.length route) (String.index_from_opt route 2 '/') in
        let path = String.sub route stop (String.length route - stop) in
        (scheme ^ ":" ^ String.sub route 0 stop,
         (if path = "" then "/" else path) ^ (match query with Some q -> "?" ^ q | None -> ""))
      end in
    let from = fst (paging_cut (String.sub url on (String.length url - on)) '#') in
    let (bpath, bquery) = paging_cut from '?' in
    let (rpath, rquery) = paging_cut link '?' in
    let (path, query) =
      if rpath = "" then (bpath, (match rquery with Some _ -> rquery | None -> bquery))
      else if rpath.[0] = '/' then (paging_remove_dots rpath, rquery)
      else begin
        let dir = match String.rindex_opt bpath '/' with
          | Some k -> String.sub bpath 0 (k + 1)
          | None -> "" in
        (paging_remove_dots (dir ^ rpath), rquery)
      end in
    let path = if String.length path > 0 && path.[0] = '/' then path else "/" ^ path in
    let home = if on = 0 || own = "" then Sdk_origin.origin_of url else own in
    (if home = Sdk_origin.origin_of site then "" else site) ^ path
    ^ (match query with Some q -> "?" ^ q | None -> "")
  end

(* A URL's path as it is written, and the pairs of its query decoded. *)
let paging_split (url : string) : string * (string * string) list =
  let skip = paging_origin_len url in
  let link = fst (paging_cut (String.sub url skip (String.length url - skip)) '#') in
  let (path, query) = paging_cut link '?' in
  let decoded pair =
    let (key, v) = paging_cut pair '=' in
    (paging_unescape key, paging_unescape (Option.value v ~default:"")) in
  let pairs = String.split_on_char '&' (Option.value query ~default:"") in
  (path, List.map decoded (List.filter (fun pair -> pair <> "") pairs))

(* The request goes to the link's path and query, on its base's origin unless
 * the link names another of the API's. A name that the link repeats holds a
 * list. *)
let paging_follow (spec : spec) (next : string) : unit =
  let (path, pairs) = paging_split next in
  let query = empty_map () in
  List.iter (fun (k, v) ->
      match getp query k with
      | List named -> named := !named @ [Str v]
      | Noval | Null -> setp query k (Str v)
      | held -> setp query k (ja [held; Str v])) pairs;
  List.iter (fun k -> setp query k (getp spec.sp_query k)) spec.sp_authquery;
  let other = Sdk_origin.origin_of next in
  spec.sp_base <- (if other = "" || other = Sdk_origin.origin_of spec.sp_base
                   then String.sub spec.sp_base 0 (paging_origin_len spec.sp_base) else other);
  spec.sp_prefix <- "";
  spec.sp_path <- path;
  spec.sp_suffix <- "";
  spec.sp_followed <- true;
  spec.sp_query <- query

(* Where the model says a list on this point puts the parts of a page. *)
let paging_form (point : value) : value = getpath_s point "transform.page"

(* What the answer holds at a path the model writes between backticks. The last
 * name can hold dots, as `@odata.nextLink` does. *)
let paging_at (answer : value) (path : value) : value =
  let rec read held rest = match getp held rest, paging_cut rest '.' with
    | (Noval | Null), (name, Some beneath) -> read (getp held name) beneath
    | v, _ -> v in
  match path with
  | Str p when p <> "" -> read answer (String.concat "" (String.split_on_char '`' p))
  | _ -> Noval

(* What the next page can be asked for with, best first. *)
let paging_parts = ["cursor"; "next"; "nextPage"]

(* The places of a next page in a body. A body with one of them, even an empty
 * one, says there whether a page follows, and its counts are not read. *)
let paging_places = ["next"; "cursor"; "nextCursor"; "next_cursor"; "nextPage"; "next_page";
                     "hasMore"; "has_more"]

let paging_pages = ["totalPages"; "total_pages"; "pageCount"; "page_count"; "lastPage"; "last_page";
                    "numPages"; "num_pages"; "pages"]

let paging_sizes = ["pageSize"; "page_size"; "perPage"; "per_page"; "itemsPerPage"; "items_per_page";
                    "limit"]

(* A link, a page number or a count is text or a number. A last page often
 * holds blank text where the others hold a cursor. *)
let paging_mark (v : value) : value = match v with
  | Num _ -> v
  | Str s when String.trim s <> "" -> v
  | _ -> Noval

(* What stands for a next page. A scan that is over holds 0 there. *)
let paging_next (v : value) : value = match paging_mark v with
  | Num 0. | Str "0" -> Noval
  | mark -> mark

let paging_num (v : value) : value =
  match float_of_string_opt (String.trim (vstr_of v)) with
  | Some n when Float.is_finite n -> Num n
  | _ -> Noval

(* A whole number, or text of digits alone. *)
let paging_whole (v : value) : float option =
  let text = vstr_of (paging_mark v) in
  if Sdk_binary.digits text && String.length text <= 18 then Some (float_of_string text) else None

let paging_has (v : value) (name : string) : bool = match v with
  | Map m -> omap_has m name
  | _ -> false

let paging_graphql (point : value) : bool = getp point "kind" = Str "graphql"

let paging_in_body (point : value) (name : string) : bool =
  match getp point "fields" with
  | List r -> List.exists (fun field -> field = Str name) !r
  | _ -> false

let paging_declares (point : value) (name : string) : bool =
  let among path = match getpath_s point path with
    | List r ->
      List.exists (fun arg -> getp arg "name" = Str name || getp arg "orig" = Str name) !r
    | _ -> false in
  paging_in_body point name || among "args.query" || among "graphql.vars"

(* What a route calls a part: an option's name for it, else the model's. *)
let paging_param (options : value) (point : value) (part : string) : string =
  if part = "cursor" && paging_graphql point then opt_str options "afterVar" ~default:"after"
  else
    let kind = if part = "nextPage" then "page" else part in
    let named = opt_str (getp (paging_form point) "param") kind ~default:kind in
    opt_str options (kind ^ "Param") ~default:named

let paging_start (options : value) (point : value) : float =
  opt_num options "startPage" ~default:(opt_num (paging_form point) "start" ~default:1.)

(* The number that asks for the first page, where the route declares one or an
 * option does. Else none, as a server may refuse what it does not declare. *)
let paging_first (options : value) (point : value) : value =
  let declares part = paging_declares point (paging_param options point part) in
  let cursor = given (getp (paging_form point) "cursor") || declares "cursor" in
  let set = given (getp options "pageParam") || given (getp options "startPage") in
  if declares "nextPage" || (set && not cursor) then Num (paging_start options point) else Noval

(* The link a value holds. HAL writes one as an object. *)
let paging_link_of (v : value) (mode : string) : value = match v with
  | Map _ ->
    let text key = match getp v key with Str _ as s -> paging_mark s | _ -> Noval in
    (match text "href" with
     | Noval -> (match text "url" with Noval -> text "uri" | url -> url)
     | href -> href)
  | _ ->
    let next = paging_next v in
    if paging_is_link next mode then next else Noval

(* Text or a number, and an object or a list too where the body carries it. *)
let paging_cursor (options : value) (point : value) (v : value) : value =
  if isnode v && not (isempty v) && paging_in_body point (paging_param options point "cursor")
  then v
  else paging_next v

(* Whether a number in `next` is that of a page: the route takes one, and no
 * cursor. *)
let paging_by_number (options : value) (point : value) : bool =
  let declares part = paging_declares point (paging_param options point part) in
  opt_str options "next" ~default:"auto" <> "cursor" && declares "nextPage" && not (declares "cursor")

(* The parts a route can be asked with, best first. A link holds its own
 * request, and a server may ignore a name that its route does not declare. *)
let paging_order (options : value) (point : value) : string list =
  let known part = part = "next" || paging_declares point (paging_param options point part) in
  if paging_graphql point then List.filter known ["cursor"]
  else
    let (declared, loose) = List.partition known paging_parts in
    declared @ loose

(* A URL's origin, else at_home, its path, and the pairs of its query in order,
 * without the credential and with the page size a followed link is given. *)
let paging_own (options : value) (spec : spec) (point : value) (at_home : string) (url : string)
  : string * string * (string * string) list =
  let (path, pairs) = paging_split url in
  let limit = getp options "limit" in
  let limit_param = paging_param options point "limit" in
  let pairs =
    if given limit && not (List.mem_assoc limit_param pairs) then (limit_param, vstr_of limit) :: pairs
    else pairs in
  let rec bare s =
    if s <> "" && s.[0] = '/' then bare (String.sub s 1 (String.length s - 1)) else s in
  let origin = match Sdk_origin.origin_of url with "" -> at_home | named -> named in
  (origin, bare path,
   List.sort compare (List.filter (fun (k, _) -> not (List.mem k spec.sp_authquery)) pairs))

(* Whether following a link would send the request just answered once more. *)
let paging_repeats (options : value) (ctx : ctx) (link : string) : bool = match ctx.c_spec with
  | Some spec when spec.sp_url <> "" ->
    let at_home = match paging_home ctx with "" -> Sdk_origin.origin_of spec.sp_url | home -> home in
    paging_own options spec ctx.c_point at_home spec.sp_url = paging_own options spec ctx.c_point at_home link
  | _ -> false

let paging_asked (options : value) (ctx : ctx) (part : string) : value = match ctx.c_spec with
  | None -> Noval
  | Some spec ->
    let name = paging_param options ctx.c_point part in
    if paging_graphql ctx.c_point then getp (getp spec.sp_body "variables") name
    else if ismap spec.sp_body && paging_in_body ctx.c_point name then getp spec.sp_body name
    else getp spec.sp_query name

(* A cursor's text, whatever the order of the names in one that is a map. *)
let paging_text (v : value) : string = if isnode v then stringify v else wire_text v

(* Whether a part holds what the request just answered was asked for with. *)
let paging_same (options : value) (ctx : ctx) (part : string) (v : value) : bool = match part, v with
  | "next", Str link -> paging_repeats options ctx link
  | _ ->
    let was = paging_asked options ctx part in
    given was && given v && paging_text was = paging_text v

(* The walk goes on with the first part that asks for something new, else with
 * the cursor of a scroll. A part that comes before it leaves the record. *)
let paging_advance (options : value) (ctx : ctx) (paging : value) : unit =
  let order = paging_order options ctx.c_point in
  let held = List.filter (fun part -> given (getp paging part)) order in
  let fresh part = not (paging_same options ctx part (getp paging part)) in
  let scrolls part =
    part = "cursor" && paging_declares ctx.c_point (paging_param options ctx.c_point part) in
  let chosen = match List.find_opt fresh held with
    | None -> List.find_opt scrolls held
    | part -> part in
  setp paging "hasMore" (Bool (chosen <> None));
  match chosen with
  | None -> setp paging "unreachable" (Bool true)
  | Some part ->
    let rec leave = function
      | before :: rest when before <> part -> setp paging before Noval; leave rest
      | _ -> () in
    leave order

(* The page after the one asked for, on a route that takes a page number. *)
let paging_page_after (options : value) (ctx : ctx) : float option =
  if paging_graphql ctx.c_point
  || not (paging_declares ctx.c_point (paging_param options ctx.c_point "nextPage")) then None
  else match paging_num (paging_asked options ctx "nextPage") with
    | Num n -> Some (n +. 1.)
    | _ -> None

(* Where a name travels: in the body where the route's body declares it, else
 * in the query. *)
let paging_place (spec : spec) (point : value) (name : string) : value =
  let declared = paging_in_body point name in
  if declared && is_nullish spec.sp_body then spec.sp_body <- empty_map ();
  match declared, spec.sp_body, spec.sp_query with
  | true, (Map _ as body), _ -> body
  | _, _, (Map _ as query) -> query
  | _ -> let query = empty_map () in spec.sp_query <- query; query

let paging_fill (spec : spec) (point : value) (name : string) (v : value) : unit =
  let into = paging_place spec point name in
  if given v && is_nullish (getp into name) then setp into name v

(* Whether the counts in an answer leave a page after this one: the number of
 * pages, else a page's size and the total. *)
let paging_counts (options : value) (ctx : ctx) (answer : value) (total : value) : bool =
  let parts = paging_form ctx.c_point in
  let headers = getp answer "headers" and body = getp answer "body" in
  let tally part names = match getp parts part with
    | Noval | Null -> List.find_map (fun name -> paging_whole (getp body name)) names
    | path -> paging_whole (paging_at answer path) in
  let stated =
    List.exists (fun part -> given (getp parts part)) ["cursor"; "next"; "more"]
    || List.exists (fun name -> given (header_ci headers name)) ["link"; "x-next-page"]
    || List.exists (paging_has body) paging_places in
  match paging_page_after options ctx with
  | Some after when not stated ->
    let asked = after -. paging_start options ctx.c_point in
    (match tally "pages" paging_pages, tally "size" paging_sizes, total with
     | Some pages, _, _ -> asked < pages
     | None, Some size, Num total -> 0. < size && asked *. size < total
     | _ -> false)
  | _ -> false

(* The link a `Link` header gives as the next one. *)
let rec paging_next_link (header : string) : value =
  match String.index_opt header '<' with
  | None -> Noval
  | Some i ->
    (match String.index_from_opt header i '>' with
     | None -> Noval
     | Some j ->
       let rest = String.sub header (j + 1) (String.length header - j - 1) in
       let rel = String.concat "" (String.split_on_char ' ' (string_lower rest)) in
       let names word =
         let n = String.length word in String.length rel >= n && String.sub rel 0 n = word in
       if names ";rel=\"next" || names ";rel=next" then
         paging_mark (Str (String.sub header (i + 1) (j - i - 1)))
       else paging_next_link rest)

let paging_read (options : value) (ctx : ctx) (result : result) (no_records : bool) : unit =
  let point = ctx.c_point in
  let headers = match result.rt_headers with Map _ as m -> m | _ -> empty_map () in
  let body = result.rt_body in
  let mode = opt_str options "next" ~default:"auto" in
  (* The parts of a page the model finds in the answer. Each is read at its
   * path alone, and the others under their usual names in the body. *)
  let parts = paging_form point in
  let answer = jo [("headers", headers); ("body", body)] in
  let named part = given (getp parts part) in
  let found part = paging_at answer (getp parts part) in
  let total = match paging_num (header_ci headers "x-total-count") with
    | Noval -> paging_num (found "total")
    | n -> n in
  let paging = jo [
      ("page", paging_num (header_ci headers "x-page"));
      ("totalCount", total);
      ("nextPage", paging_next (paging_num (header_ci headers "x-next-page")));
      ("next", paging_next_link (vstr_of (header_ci headers "link")));
      ("cursor", Noval); ("hasMore", Bool false) ] in
  let lacks part = is_nullish (getp paging part) in
  (* Whether another page follows, where the answer states it. *)
  let explicit_more = ref None in
  let flag v = match v with Bool b -> explicit_more := Some b | _ -> () in
  (* Relay connections carry the cursor in pageInfo, at the path the model
   * recorded for this op. *)
  let gqlpage = getpath_s point "graphql.page" in
  (match gqlpage, body with
   | Map _, Map _ ->
     (* `connpath` locates the connection object inside the response envelope
      * (data.<field>); the cursor/more paths are relative to it. *)
     let conn = match paging_at body (getp gqlpage "connpath") with
       | Noval | Null -> body
       | sub -> sub in
     setp paging "cursor" (paging_mark (paging_at conn (getp gqlpage "cursor")));
     flag (paging_at conn (getp gqlpage "more"))
   | _ -> ());
  (* A `next` is a link, the number of a page, a cursor, or whether one
   * follows. *)
  let held = if named "next" then found "next" else getp body "next" in
  let next = paging_cursor options point held in
  (match paging_link_of held mode, paging_whole next with
   | (Str _ as href), _ -> if named "next" || lacks "next" then setp paging "next" href
   | _, Some page when paging_by_number options point ->
     if lacks "nextPage" then setp paging "nextPage" (Num page)
   | _ -> if given next then setp paging "cursor" next);
  if named "cursor" then setp paging "cursor" (paging_cursor options point (found "cursor"));
  flag (if named "more" then found "more" else held);
  (* Body-level signals; camelCase forms win over snake_case ones. Beside a next
   * cursor, even an empty one, `cursor` names the page at hand. *)
  let first read names =
    Option.value (List.find_opt given (List.map (fun name -> read (getp body name)) names)) ~default:Noval in
  let beside = paging_has body "nextCursor" || paging_has body "next_cursor" in
  let cursor = first (paging_cursor options point)
      (if beside then ["nextCursor"; "next_cursor"] else ["cursor"]) in
  if given cursor && not (named "cursor") then setp paging "cursor" cursor;
  let number = first paging_next ["nextPage"; "next_page"] in
  (match paging_whole number, first (fun v -> paging_link_of v mode) ["nextPage"; "next_page"] with
   | None, (Str _ as along) -> if not (named "next") && lacks "next" then setp paging "next" along
   | _ -> if lacks "nextPage" then setp paging "nextPage" number);
  if not (named "more") then List.iter (fun name -> flag (getp body name)) ["has_more"; "hasMore"];
  (* A link to an origin that is not the API's is recorded, never followed,
   * and ends the walk. *)
  (match ctx.c_spec, getp paging "next" with
   | Some spec, Str l -> setp paging "next" (Str (paging_resolve l spec.sp_url (paging_home ctx)))
   | _ -> ());
  (match getp paging "next" with
   | Str l when paging_foreign ctx l ->
     setp paging "foreign" (Str l); setp paging "next" Noval
   | _ -> ());
  (* An unchanged cursor is no next one where no record came with it, or where
   * the link that was followed held it. *)
  let followed = match ctx.c_spec with Some spec -> spec.sp_followed | None -> false in
  if (no_records || followed) && paging_same options ctx "cursor" (getp paging "cursor") then
    setp paging "cursor" Noval;
  (* What the server states wins over what a cursor implies: a last page
   * normally carries both an end cursor and `hasNextPage: false`. *)
  let offered = not (List.for_all lacks ("foreign" :: paging_parts)) in
  let more = match !explicit_more with
    | Some said -> said
    | None -> offered || (not no_records && paging_counts options ctx answer total) in
  if more then begin
    (match paging_page_after options ctx with
     | Some page when not offered -> setp paging "nextPage" (Num page)
     | _ -> ());
    paging_advance options ctx paging
  end;
  result.rt_paging <- paging;
  (match ctx.c_ctrl.ctrl_paging, paging with
   (* The caller holds this map: refill it in place. *)
   | Map held, Map record -> held.entries <- record.entries
   | _ -> ctx.c_ctrl.ctrl_paging <- paging);
  track_set (cc ctx) "paging" (jo [("last", paging)])

let paging_feature () : feature =
  let options = ref (empty_map ()) in
  let f = { f_name = "paging"; f_version = "0.0.1"; f_active = true; f_options = Noval;
            f_init = (fun _ _ -> ()); f_hook = (fun _ _ -> ()) } in
  let is_list ctx = List.mem ctx.c_op.op_name (opt_str_list !options "ops" ~default:["list"]) in
  f.f_init <- (fun _ctx opts ->
      options := (match to_map opts with Map _ -> opts | _ -> empty_map ());
      f.f_active <- opt_active opts);
  f.f_hook <- (fun name ctx ->
      if f.f_active && is_list ctx then match name with
        | "PreRequest" ->
          (match ctx.c_spec with
           | None -> ()
           | Some spec ->
             let paging = match ctx.c_ctrl.ctrl_paging with Map _ as m -> m | _ -> empty_map () in
             (* GraphQL paginates through operation VARIABLES, not the query
              * string. This hook runs after make_spec, so spec.sp_body already
              * holds the { query, variables } envelope, and before
              * make_fetch_def serialises it. *)
             if paging_graphql ctx.c_point then
               graphql_pre_request !options spec ctx.c_point paging
             else begin
               let asks part = match part, getp paging part with
                 | "next", Str link -> not (paging_foreign ctx link)
                 | "next", _ -> false
                 | _, v -> given v in
               (match List.find_opt asks (paging_order !options ctx.c_point) with
                | Some "cursor" ->
                  let name = paging_param !options ctx.c_point "cursor" in
                  setp (paging_place spec ctx.c_point name) name (getp paging "cursor")
                | Some "next" ->
                  scratch_set ctx "paging" (Str (Sdk_origin.origin_of spec.sp_base));
                  paging_follow spec (vstr_of (getp paging "next"))
                | _ ->
                  (* A record written back by PreResult holds the page just
                   * fetched as `page` and the one to fetch as `nextPage`, so
                   * nextPage wins. *)
                  let page_param = paging_param !options ctx.c_point "nextPage" in
                  let page = match getp paging "nextPage" with
                    | Noval | Null -> getp paging "page"
                    | np -> np in
                  let page = if given page then page else paging_first !options ctx.c_point in
                  paging_fill spec ctx.c_point page_param page);
               let limit_param = paging_param !options ctx.c_point "limit" in
               paging_fill spec ctx.c_point limit_param (getp !options "limit")
             end)
        | "PreResult" ->
          Option.iter (fun result -> paging_read !options ctx result false) ctx.c_result
        (* Only now are the records of a page unwrapped. One without any ends a
         * scroll. *)
        | "PreDone" ->
          (match ctx.c_result with
           | Some ({ rt_resdata = List records; _ } as result)
             when given result.rt_paging && !records = [] -> paging_read !options ctx result true
           | _ -> ())
        | _ -> ());
  f

(* ------------------------------------------------------------------ *)
(* streaming                                                           *)
(* ------------------------------------------------------------------ *)

let streaming_feature () : feature =
  let options = ref (empty_map ()) in
  let f = { f_name = "streaming"; f_version = "0.0.1"; f_active = true; f_options = Noval;
            f_init = (fun _ _ -> ()); f_hook = (fun _ _ -> ()) } in
  let lock = Atomic.make false in
  let streamable ctx = List.mem ctx.c_op.op_name (opt_str_list !options "ops" ~default:["list"]) in
  let iterate (result : result) : value list =
    let chunk_delay = opt_num !options "chunkDelay" ~default:0. in
    let chunk_size = opt_int !options "chunkSize" ~default:0 in
    let items = match result.rt_resdata with List r -> !r | _ -> [] in
    if chunk_size > 0 then begin
      let rec go acc l = match l with
        | [] -> List.rev acc
        | _ -> let (h, t) = take_n chunk_size l in
          (if chunk_delay > 0. then sleep_of !options chunk_delay);
          go (lst h :: acc) t in
      go [] items
    end else
      List.map (fun item -> (if chunk_delay > 0. then sleep_of !options chunk_delay); item) items in
  f.f_init <- (fun _ctx opts ->
      options := (match to_map opts with Map _ -> opts | _ -> empty_map ());
      f.f_active <- opt_active opts);
  f.f_hook <- (fun name ctx ->
      if name = "PreResult" && f.f_active && streamable ctx then
        (* A failed result keeps no stream, so the entity's stream raises its error. *)
        match ctx.c_result with
        | None -> ()
        | Some { rt_err = Some _; _ } -> ()
        | Some result ->
          result.rt_streaming <- true;
          result.rt_stream <- Some (fun () -> iterate result);
          let bucket = track_bucket (cc ctx) "streaming" (fun () -> jo [("opened", Num 0.)]) in
          locked lock (fun () -> bump_num bucket "opened" 1.));
  f

(* ------------------------------------------------------------------ *)
(* proxy                                                               *)
(* ------------------------------------------------------------------ *)

(* The userinfo of a URL, as its colon-separated parts (empty when none). *)
let url_userinfo (url : string) : string list =
  match String.index_opt url '@' with
  | None -> []
  | Some at ->
    let n = String.length url in
    let rec scheme_end i = if i + 3 > n then 0 else if String.sub url i 3 = "://" then i + 3 else scheme_end (i + 1) in
    let start = scheme_end 0 in
    if at <= start then []
    else
      let ui = String.sub url start (at - start) in
      if String.contains ui '/' then []
      else List.filter (fun s -> s <> "") (String.split_on_char ':' ui)

let proxy_feature () : feature =
  let options = ref (empty_map ()) in
  let purl = ref Noval and noproxy = ref [] in
  let clean_url = ref Noval in
  let f = { f_name = "proxy"; f_version = "0.0.1"; f_active = true; f_options = Noval;
            f_init = (fun _ _ -> ()); f_hook = (fun _ _ -> ()) } in
  let lock = Atomic.make false in
  let env k = match Sys.getenv_opt k with Some v when v <> "" -> Some v | _ -> None in
  let bypass url =
    if !noproxy = [] then false
    else begin
      let host = url_host url in
      List.exists (fun np -> np = "*" || host = np || ends_with host ("." ^ strip_lead_dot np)) !noproxy
    end in
  let track ctx =
    let cl = cc ctx in
    let bucket = track_bucket cl "proxy" (fun () -> jo [("routed", Num 0.); ("url", !clean_url)]) in
    locked lock (fun () -> bump_num bucket "routed" 1.) in
  let route ctx url fetchdef =
    if is_nullish !purl || bypass url then fetchdef
    else begin
      let out = match clone fetchdef with Map _ as m -> m | _ -> empty_map () in
      setp out "proxy" !purl;
      setp out "proxies" (jo [("http", !purl); ("https", !purl)]);
      (match getp !options "agent" with
       | Func _ as fn -> let made = call_vfn fn (ja [!purl; Str url]) in setp out "dispatcher" made; setp out "agent" made
       | _ -> ());
      track ctx;
      out
    end in
  f.f_init <- (fun ctx opts ->
      options := (match to_map opts with Map _ -> opts | _ -> empty_map ());
      f.f_active <- opt_active opts;
      if f.f_active then begin
        purl := (match getp !options "url" with Str "" -> Noval | v -> v);
        let np = getp !options "noProxy" in
        let np_list = ref (match np with
            | List r -> List.filter_map (function Str s -> Some s | _ -> None) !r
            | Str s -> List.filter (fun x -> x <> "") (List.map String.trim (String.split_on_char ',' s))
            | _ -> []) in
        (if getp !options "fromEnv" = Bool true then begin
           (if is_nullish !purl then
              match env "HTTPS_PROXY", env "https_proxy", env "HTTP_PROXY", env "http_proxy" with
              | Some v, _, _, _ | _, Some v, _, _ | _, _, Some v, _ | _, _, _, Some v -> purl := Str v
              | _ -> ());
           (if !np_list = [] then match env "NO_PROXY", env "no_proxy" with
              | Some v, _ | _, Some v -> np_list := List.filter (fun x -> x <> "") (List.map String.trim (String.split_on_char ',' v))
              | _ -> ())
         end);
        noproxy := !np_list;
        let u = cu ctx in
        (* A proxy URL may carry credentials as userinfo, from the option or
           the environment, and neither is under a sensitive key name. *)
        (match !purl with
         | Str s ->
           List.iter (fun part -> u.u_clean_add ctx part; u.u_clean_add ctx (pct_decode part)) (url_userinfo s);
           clean_url := u.u_clean ctx (Str s)
         | v -> clean_url := v);
        let inner = u.u_fetcher in
        u.u_fetcher <- (fun fctx url fd -> inner fctx url (route fctx url fd))
      end);
  f

(* ------------------------------------------------------------------ *)
(* netsim (feature)                                                    *)
(* ------------------------------------------------------------------ *)

let netsim_feature () : feature =
  let options = ref (empty_map ()) in
  let calls = ref 0 and seed = ref 1 in
  let faults = ref (fun _ res -> res) in
  let f = { f_name = "netsim"; f_version = "0.0.1"; f_active = true; f_options = Noval;
            f_init = (fun _ _ -> ()); f_hook = (fun _ _ -> ()) } in
  let lock = Atomic.make false in
  let rand () =
    locked lock (fun () ->
        seed := (!seed * 1103515245 + 12345) land 0x7fffffff;
        float_of_int !seed /. float_of_int 0x7fffffff) in
  let pick_latency () =
    match getp !options "latency" with
    | Noval | Null -> 0.
    | Num n -> if n < 0. then 0. else n
    | Map _ as lat ->
      let mn = match getp lat "min" with Num n -> int_of_float n | _ -> 0 in
      let mx = match getp lat "max" with Num n -> int_of_float n | _ -> mn in
      if mx <= mn then float_of_int mn
      else float_of_int (mn + int_of_float (rand () *. float_of_int (mx - mn)))
    | _ -> 0. in
  let track ctx applied =
    let cl = cc ctx in
    let bucket = track_bucket cl "netsim" (fun () -> jo [("calls", Num 0.); ("applied", empty_list ())]) in
    (* A call's explain record gets the bucket as this call left it. An append
       replaces the list, so the record can share it. *)
    locked lock (fun () ->
        bump_num bucket "calls" 1.;
        let records = getp bucket "applied" in
        push_record records !options applied;
        let seen = match records with List r -> List (ref !r) | v -> v in
        match ctx.c_ctrl.ctrl_explain with
        | Map _ as ex -> setp ex "netsim" (jo [("calls", getp bucket "calls"); ("applied", seen)])
        | _ -> ()) in
  let respond ctx status data extra =
    ignore ctx;
    let out = jo [("status", vint_of status); ("statusText", Str "OK"); ("json", json_thunk data); ("body", ja [Str "not-used"])] in
    (match extra with Map _ -> List.iter (fun k -> setp out k (getp extra k)) (keysof extra) | _ -> ());
    let headers = match getp out "headers" with Map _ as h -> h | _ -> empty_map () in
    let lower = empty_map () in
    List.iter (fun k -> setp lower (string_lower k) (getp headers k)) (keysof headers);
    setp out "headers" lower;
    (out, None) in
  let simulate ctx url fetchdef inner =
    let opts = !options in
    let call = locked lock (fun () -> incr calls; !calls) in
    let applied = empty_map () in
    let aborted () = (Noval, Some (ctx_make_error ctx "request_aborted" "request aborted")) in
    if getp opts "offline" = Bool true then begin
      let cancelled = wait_of opts fetchdef (pick_latency ()) in setp applied "offline" (Bool true); track ctx applied;
      if cancelled then aborted () else
      (Noval, Some (ctx_make_error ctx "netsim_offline" ("Simulated network offline (URL was: \"" ^ url ^ "\")")))
    end
    else if call <= opt_int opts "errorTimes" ~default:0 then begin
      let cancelled = wait_of opts fetchdef (pick_latency ()) in setp applied "error" (Bool true); track ctx applied;
      if cancelled then aborted () else
      (Noval, Some (ctx_make_error ctx "netsim_conn" ("Simulated connection error (call " ^ string_of_int call ^ ")")))
    end
    else if call <= opt_int opts "rateLimitTimes" ~default:0 then begin
      let cancelled = wait_of opts fetchdef (pick_latency ()) in setp applied "rateLimited" (Bool true); track ctx applied;
      if cancelled then aborted () else
      let retry_after = match getp opts "retryAfter" with Noval | Null -> 0 | Num n -> int_of_float n | _ -> 0 in
      respond ctx 429 Noval (jo [("statusText", Str "Too Many Requests"); ("headers", jo [("retry-after", Str (string_of_int retry_after))])])
    end
    else begin
      let fail_status = match getp opts "failStatus" with Num n -> int_of_float n | _ -> 503 in
      let fail_every = opt_int opts "failEvery" ~default:0 in
      let fail_rate = opt_num opts "failRate" ~default:0. in
      let fail_by_count = call <= opt_int opts "failTimes" ~default:0 in
      let fail_by_every = fail_every > 0 && call mod fail_every = 0 in
      let fail_by_rate = fail_rate > 0. && rand () < fail_rate in
      if fail_by_count || fail_by_every || fail_by_rate then begin
        let cancelled = wait_of opts fetchdef (pick_latency ()) in setp applied "failStatus" (vint_of fail_status); track ctx applied;
        if cancelled then aborted () else
        respond ctx fail_status Noval (jo [("statusText", Str "Simulated Failure")])
      end else begin
        let latency = pick_latency () in
        setp applied "latency" (Num latency); track ctx applied;
        if wait_of opts fetchdef latency then aborted ()
        else match inner ctx url fetchdef with
          | (Map _ as res, None) -> (!faults fetchdef res, None)
          | other -> other
      end
    end in
  f.f_init <- (fun ctx opts ->
      options := (match to_map opts with Map _ -> opts | _ -> empty_map ());
      f.f_active <- opt_active opts;
      seed := (match getp !options "seed" with Num n when int_of_float n <> 0 -> int_of_float n | _ -> 1);
      let sopts = !options in
      faults := Sdk_binary.body_faults (getp sopts "body") (sleep_of sopts);
      if f.f_active then begin
        let u = cu ctx in
        let inner = u.u_fetcher in
        u.u_fetcher <- (fun fctx url fd -> simulate fctx url fd inner)
      end);
  f

(* ------------------------------------------------------------------ *)
(* test feature (in-memory mock transport + optional net simulation)   *)
(* ------------------------------------------------------------------ *)

(* ---- the test feature's byte store ---- *)

(* A slot's bytes live outside the value union, in a native string, beside
 * the record store and never in it. *)
type stored_slot = {
  sd_data : string;
  sd_type : string;
  (* Seeded with no type: answered as the type the point declares. *)
  sd_untyped : bool;
  mutable sd_etag : string option;
  mutable sd_digest : string option;
}

let slot_chunk = 65536

(* What a point moves: bytes out of a slot, bytes into one, or a multipart
 * body whose binary fields each fill a slot. A raw body of bytes is a
 * slot's only when named, or beside the entity's own unnamed read; else it
 * is the operation's body, and the operation answers as for any record. *)
let slot_kind (config : value) (entname : string) (point : value) (opname : string) : string option =
  let writes = opname = "create" || opname = "update" || opname = "patch" in
  let res = getp point "response" and body = getp point "body" in
  let raw side = getp side "kind" = Str "raw" && getp side "binary" = Bool true in
  let unnamed p = match getp (getp p "select") "$action" with Str _ -> false | _ -> true in
  let unnamed_read () =
    match getpath_s config ("entity." ^ entname ^ ".op.load.points") with
    | List r -> List.exists (fun p -> raw (getp p "response") && unnamed p) !r
    | _ -> false in
  if opname = "load" && raw res then Some "read"
  else if writes && raw body && (not (unnamed point) || unnamed_read ()) then Some "write"
  else if writes && getp body "kind" = Str "multipart"
          && (match getp body "fields" with
              | List r -> List.exists (fun f -> getp f "binary" = Bool true) !r | _ -> false)
  then Some "parts"
  else None

let path_params (point : value) : string list =
  match getp point "parts" with
  | List r -> List.filter_map (function
      | Str p when String.length p > 2 && p.[0] = '{' && p.[String.length p - 1] = '}'
                   && not (String.contains (String.sub p 1 (String.length p - 2)) '/') ->
        Some (String.sub p 1 (String.length p - 2))
      | _ -> None) !r
  | _ -> []

let seed_bytes (v : value) : string =
  match v with
  | Str s -> s
  | List r -> String.concat "" (List.map (function
      | Num n -> String.make 1 (Char.chr (int_of_float n land 255)) | _ -> "") !r)
  | _ -> ""

(* Raised by a mock answer that needs the request body it was not given. *)
exception Body_needed

let body_given (data : string option) : string =
  match data with Some d -> d | None -> raise Body_needed

(* The whole request body, as the server reads it: a string, or a reader
 * pulled to its end. *)
let body_bytes (body : value) : string =
  match body with
  | Str s -> s
  | Func _ ->
    let b = Buffer.create 1024 in
    let rec go () = match call_vfn body Noval with Str c -> Buffer.add_string b c; go () | _ -> () in
    go (); Buffer.contents b
  | Noval | Null -> ""
  | v -> js_string v

let find_from (hay : string) (needle : string) (from : int) : int option =
  let n = String.length needle in
  let rec go i =
    if i + n > String.length hay then None
    else if String.sub hay i n = needle then Some i else go (i + 1) in
  if from < 0 then None else go from

let header_line (head : string) (name : string) : string option =
  List.find_map (fun line ->
      match String.index_opt line ':' with
      | Some i when String.lowercase_ascii (String.trim (String.sub line 0 i)) = name ->
        Some (String.trim (String.sub line (i + 1) (String.length line - i - 1)))
      | _ -> None) (String.split_on_char '\n' (String.concat "" (String.split_on_char '\r' head)))

(* The parts of a multipart body: name, declared content type, bytes. *)
let multipart_parts (data : string) (ctype : string) : (string * string option * string) list option =
  let bnd = match find_from (String.lowercase_ascii ctype) "boundary=" 0 with
    | Some i ->
      let v = String.sub ctype (i + 9) (String.length ctype - i - 9) in
      let v = String.trim (List.hd (String.split_on_char ';' v)) in
      let n = String.length v in
      Some (if n >= 2 && v.[0] = '"' && v.[n - 1] = '"' then String.sub v 1 (n - 2) else v)
    | None -> None in
  match bnd with
  | None -> None
  | Some b ->
    let delim = "--" ^ b in
    let rec parts at acc =
      match at with
      | None -> None
      | Some at ->
        let start = at + String.length delim in
        if start + 2 <= String.length data && String.sub data start 2 = "--" then Some (List.rev acc)
        else
          match find_from data ("\r\n" ^ delim) start with
          | None -> None
          | Some next ->
            let part = String.sub data (start + 2) (next - start - 2) in
            match find_from part "\r\n\r\n" 0 with
            | None -> None
            | Some split ->
              let head = String.sub part 0 split in
              let name = match header_line head "content-disposition" with
                | Some d ->
                  (match find_from d "name=\"" 0 with
                   | Some i -> (match String.index_from_opt d (i + 6) '"' with
                       | Some j -> Some (String.sub d (i + 6) (j - i - 6)) | None -> None)
                   | None -> None)
                | None -> None in
              let acc = match name with
                | Some n -> (n, header_line head "content-type",
                             String.sub part (split + 4) (String.length part - split - 4)) :: acc
                | None -> acc in
              parts (Some (next + 2)) acc in
    parts (find_from data delim 0) []

let etag_list (h : string) : string list =
  List.filter (( <> ) "") (List.map String.trim (String.split_on_char ',' h))

let weak_eq a b =
  let strip t = if String.length t > 2 && String.sub t 0 2 = "W/" then String.sub t 2 (String.length t - 2) else t in
  strip a = strip b

(* The 412 or 304 a request's conditions call for (RFC 9110 13.2.2). *)
let precondition (stored : stored_slot option) (headers : value) (read : bool) : int option =
  let hv k = String.trim (vstr_of (header_ci headers k)) in
  let etag = match stored with Some s -> Option.value s.sd_etag ~default:"" | None -> "" in
  let if_match = hv "if-match" in
  if if_match <> "" && (stored = None || (if_match <> "*" && not (List.mem etag (etag_list if_match))))
  then Some 412
  else begin
    let if_none = hv "if-none-match" in
    if if_none <> "" && stored <> None
       && (if_none = "*" || List.exists (fun t -> weak_eq t etag) (etag_list if_none))
    then Some (if read then 304 else 412)
    else None
  end

(* One range of `bytes=a-b`, `bytes=a-` or `bytes=-n`; anything else is
 * ignored, as a server may: the whole answers. `Error ()` is unsatisfiable. *)
let range_of (header : string) (size : int) : (int * int, unit) Stdlib.result option =
  let h = String.trim header in
  let lower = String.lowercase_ascii h in
  if String.length lower < 6 || String.sub lower 0 5 <> "bytes" then None
  else
    let rest = String.trim (String.sub h 5 (String.length h - 5)) in
    if String.length rest = 0 || rest.[0] <> '=' then None
    else
      let spec = String.trim (String.sub rest 1 (String.length rest - 1)) in
      let digits s = s <> "" && String.for_all (fun c -> c >= '0' && c <= '9') s in
      match String.split_on_char '-' spec with
      | [a; b] ->
        let a = String.trim a and b = String.trim b in
        if a = "" && b = "" then None
        else if a = "" then
          (if not (digits b) then None
           else let last = int_of_string b in
             if last = 0 || size = 0 then Some (Error ())
             else Some (Ok (max 0 (size - last), size - 1)))
        else if not (digits a) || (b <> "" && not (digits b)) then None
        else
          let start = int_of_string a in
          let stop = if b = "" then size - 1 else int_of_string b in
          if size <= start then Some (Error ())
          else if stop < start then None
          else Some (Ok (start, min stop (size - 1)))
      | _ -> None

let describe_slot (s : stored_slot) : value =
  jo [("size", vint_of (String.length s.sd_data)); ("type", Str s.sd_type);
      ("etag", match s.sd_etag with Some e -> Str e | None -> Noval)]

let tagged (s : stored_slot) : stored_slot =
  if s.sd_etag = None then begin
    let sum = Sdk_sha2.digest "sha-256" s.sd_data in
    if s.sd_digest = None then s.sd_digest <- Some ("sha-256=:" ^ base64_encode sum ^ ":");
    s.sd_etag <- Some ("\"" ^ String.concat "" (List.init 16 (fun i -> Printf.sprintf "%02x" (Char.code sum.[i]))) ^ "\"")
  end;
  s

(* An upload's Repr-Digest in SHA-256 or SHA-512, where it sends one, must
 * match what arrived. *)
let digest_holds (header : string) (data : string) : bool =
  let items = List.map String.trim (String.split_on_char ',' header) in
  let found = List.find_map (fun item ->
      match String.index_opt item '=' with
      | Some i ->
        let alg = String.lowercase_ascii (String.trim (String.sub item 0 i)) in
        let v = String.trim (String.sub item (i + 1) (String.length item - i - 1)) in
        let n = String.length v in
        if (alg = "sha-256" || alg = "sha-512") && n >= 2 && v.[0] = ':' && v.[n - 1] = ':'
        then Some (alg, String.sub v 1 (n - 2)) else None
      | None -> None) items in
  match found with
  | Some (alg, v) -> v = base64_encode (Sdk_sha2.digest alg data)
  | None -> true

let chunked (data : string) : value =
  let at = ref 0 in
  Func (fun _ _ _ _ ->
      if !at >= String.length data then Noval
      else begin
        let n = min slot_chunk (String.length data - !at) in
        let c = String.sub data !at n in
        at := !at + n; Str c
      end)

(* An answer of bytes, as a transport that streams gives one. *)
let bytes_answer (status : int) (text : string) (headers : (string * value) list) (data : string option) : value =
  let out = jo [("status", vint_of status); ("statusText", Str text); ("headers", jo headers);
                ("json", json_thunk Noval)] in
  (match data with Some d -> setp out "stream" (chunked d) | None -> ());
  out

(* The store a test client holds, for a suite to read or seed: described,
 * never its bytes. *)
let test_slots (client : sdk_client) : value =
  match track_get client "testslots" with Func _ as f -> call_vfn f Noval | _ -> empty_map ()

let test_seed_slots (client : sdk_client) (seeds : value) : unit =
  match track_get client "testseed" with Func _ as f -> ignore (call_vfn f seeds) | _ -> ()

let test_feature () : feature =
  let f = { f_name = "test"; f_version = "0.0.1"; f_active = true; f_options = Noval;
            f_init = (fun _ _ -> ()); f_hook = (fun _ _ -> ()) } in
  (* Requests at once read and write the records, the slots and the call
     count one at a time. *)
  let lock = Atomic.make false in
  (* The key a list's response transform
     ["`$EACH`", "body", {"`$MERGE`": "`.<key>`"}] reads each item's record
     under. *)
  let item_envelope_key restf =
    match restf with
    | List r ->
      (match !r with
       | [Str "`$EACH`"; Str "body"; merge] ->
         (match getp merge "`$MERGE`" with
          | Str m ->
            let n = String.length m in
            if n >= 4 && String.sub m 0 2 = "`." && m.[n - 1] = '`' then
              let key = String.sub m 2 (n - 3) in
              if String.contains key '.' || String.contains key '`' || String.contains key '$'
              then None else Some key
            else None
          | _ -> None)
       | _ -> None)
    | _ -> None in
  (* THE MOCK HAS TO AGREE WITH THE MODEL. A point carrying
     `transform.res: `body.item`` describes an API that answers {"item": {...}}
     and the response transform unwraps that key on the way back. Returning the
     bare payload means the transform unwraps a property that is not there and
     the caller gets nothing. Mirrors the go/ts/lua/php mocks. *)
  let envelope ctx data =
    let restf = getp (getp ctx.c_point "transform") "res" in
    if is_nullish data then data
    else
      match item_envelope_key restf, restf, data with
      | Some key, _, List items -> ja (List.map (fun item -> jo [(key, item)]) !items)
      | _, Str spec, _ ->
        let n = String.length spec in
        (* Rebuild whatever nesting the transform unwraps. Multi-segment on
           purpose: GraphQL ops unwrap `body.data.<field>`. *)
        if n > 7 && String.sub spec 0 6 = "`body." && spec.[n - 1] = '`' then
          let inner = String.sub spec 6 (n - 7) in
          if String.length inner = 0 then data
          else
            List.fold_left (fun out seg -> jo [(seg, out)]) data
              (List.rev (String.split_on_char '.' inner))
        else data
      | _ -> data in
  (* Chunks, not text: the mock offers no text. *)
  let respond ctx status data extra =
    let out = jo [("status", vint_of status); ("statusText", Str "OK"); ("json", json_thunk (envelope ctx data));
                  ("body", ja [Str "not-used"])] in
    (match extra with Some (Map _ as e) -> List.iter (fun k -> setp out k (getp e k)) (keysof e) | _ -> ());
    (out, None) in
  let point_terminal p =
    match getp p "parts" with
    | List r -> (match List.rev !r with Str s :: _ -> String.length s > 0 && s.[0] = '{' | _ -> false)
    | _ -> false in
  let point_depth p = match getp p "parts" with List r -> List.length !r | _ -> 0 in
  let action_of point = getp (getp point "select") "$action" in
  (* The entity's own endpoint: one that no action names, then a terminal
     `{param}`, which marks a record route, then the shallower path (the same
     rule as make_point). *)
  let pick_point points =
    match points with
    | List r ->
      let plain = List.filter (fun p -> is_nullish (action_of p)) !r in
      (match (if plain = [] then !r else plain) with
       | [] -> Noval
       | first :: rest ->
         List.fold_left (fun point cand ->
             if point_terminal cand <> point_terminal point then (if point_terminal cand then cand else point)
             else if point_depth cand < point_depth point then cand
             else point) first rest)
    | _ -> Noval in
  let reqd_names point kind =
    match getp (getp point "args") kind with
    | List r -> List.filter_map (fun arg -> match getp arg "reqd", getp arg "name" with
        | Bool true, Str name -> Some name
        | _ -> None) !r
    | _ -> [] in
  (* The record the mock keeps: the request data without `$body`, which only
     the wire carries, and `$action`. *)
  let kept_record ctx =
    let out = clone ctx.c_reqdata in
    (match out with
     | Map _ -> List.iter (fun name -> ignore (delprop out (Str name))) ["$body"; "$action"]
     | _ -> ());
    out in
  let rec clear_lists held given =
    List.iter (fun key ->
        match getp held key, getp given key with
        | List _, List _ -> setp held key (empty_list ())
        | (Map _ as old), (Map _ as v) -> clear_lists old v
        | _ -> ()) (keysof given) in
  (* Merges what a call gives into a stored record. A list takes the stored one's
     place, where struct's merge joins the two item by item. *)
  let take_over held given =
    clear_lists held given;
    merge (ja [held; given]) in
  (* The entity's declared identity field (`entity.id.field`), where it names
     one other than the `id` every record already carries. *)
  let declared_id_field config entname =
    match getpath_s config ("entity." ^ entname ^ ".id.field") with
    | Str f when f <> "" && f <> "id" -> Some f
    | _ -> None in
  (* The parameter the entity's own route ends in, else the one query parameter
     it requires. A route that ends in a literal gives its last parameter, where
     no operation has a better answer. *)
  let route_id_field config entname =
    let rec last = function [] -> None | [x] -> Some x | _ :: rest -> last rest in
    let rec find fallback = function
      | [] -> Option.value fallback ~default:"id"
      | opname :: rest ->
        let best = pick_point (getpath_s config ("entity." ^ entname ^ ".op." ^ opname ^ ".points")) in
        let own = last (path_params best) in
        (match own, reqd_names best "query" with
         | Some name, _ when point_terminal best -> name
         | _, [name] -> name
         | _ -> find (if fallback = None then own else fallback) rest) in
    find None ["load"; "remove"; "update"; "patch"] in
  (* The keys besides `id` a record is found by: declared field, then route
     parameter. *)
  let own_id_fields config entname =
    let declared = Option.to_list (declared_id_field config entname) in
    let route = route_id_field config entname in
    declared @ (if route = "id" || List.mem route declared then [] else [route]) in
  (* An id is compared as text: the call or the record may hold it as a
     number. *)
  let id_forms v =
    let text = vstr_of v in
    if Sdk_binary.digits text then [jo [("`$LIKE`", Str ("^" ^ text ^ "$"))]]
    else match v with Num _ -> [v; Str text] | _ -> [v] in
  let build_args ctx (op : operation) args =
    let opname = op.op_name in
    let entname = match ctx.c_entity with Some e -> e.e_name | None -> "_" in
    let points = getpath_s ctx.c_config ("entity." ^ entname ^ ".op." ^ opname ^ ".points") in
    let point = pick_point points in
    (* Path AND query: a path-only read misses a query-addressed record
       (e.g. GET /result?trace_id=), which has no path param at all. *)
    let compared = "id" :: (reqd_names point "params" @ reqd_names point "query") in
    let qand = ref [] in
    let idfrom = getpath_s ctx.c_config ("entity." ^ entname ^ ".id.from") in
    let held src key = match src with
      | Map _ -> (match getp src key with Noval | Null | Str "__UNDEFINED__" -> false | _ -> true)
      | _ -> false in
    let given = match args with Map _ -> keysof args | _ -> [] in
    (* With no id in the call, the entity's held id (or composite parts) stands in. *)
    let names =
      if held args "id" then given
      else begin
        let parts = match getpath_s ctx.c_config ("entity." ^ entname ^ ".id.parts") with
          | List r -> List.filter_map (function Str s -> Some s | _ -> None) !r
          | _ -> if opname = "list" then [] else ["id"] in
        List.fold_left (fun acc p ->
            if not (List.mem p acc) && (held ctx.c_match p || held ctx.c_data p) then acc @ [p] else acc)
          given parts
      end in
    List.iter (fun key ->
        if List.mem key compared then begin
          let v = param_value ctx ctx.c_point key in
          let ka = (match op.op_alias with Map _ -> (match getp op.op_alias key with Str s -> Some s | _ -> None) | _ -> None) in
          let kf = match idfrom with Map _ -> getp idfrom key | _ -> Noval in
          let qor = List.concat_map (fun form ->
              jo [(key, form)]
              :: (match ka with Some k -> [jo [(k, form)]] | None -> [])
              (* An alternative, never a replacement: a seed keeping the parameter
                 flat is still found. *)
              @ (match kf with
                  | Str kf when kf <> key ->
                    [List.fold_right (fun seg acc -> jo [(seg, acc)]) (String.split_on_char '.' kf) form]
                  | _ -> [])) (id_forms v) in
          qand := !qand @ [jo [("`$OR`", ja qor)]]
        end) names;
    let q = jo [("`$AND`", ja !qand)] in
    (match ctx.c_ctrl.ctrl_explain with Map _ -> setp ctx.c_ctrl.ctrl_explain "test" (jo [("query", q)]) | _ -> ());
    q in
  (* The stored records a call means. The route it took may ask for more than
     the one build_args reads, or take it from the entity. Most seeds name no
     parent, so that rules out only a record that holds another value. *)
  let matching ctx (op : operation) entmap args =
    let point = ctx.c_point in
    match select entmap (build_args ctx op args) with
    | List found when given point && is_nullish (action_of point) ->
      let idfrom = getpath_s ctx.c_config ("entity." ^ op.op_entity ^ ".id.from") in
      let want kind arg = match getp arg "reqd", getp arg "name" with
        | Bool true, Str name when name <> "id" ->
          let v = if kind = "query" then getp args name else param_value ctx point name in
          if given v then Some (name, vstr_of v) else None
        | _ -> None in
      let wants = List.concat_map (fun kind -> match getp (getp point "args") kind with
          | List r -> List.filter_map (want kind) !r
          | _ -> []) ["params"; "query"] in
      let agrees ent (name, text) =
        let at = match getp idfrom name with Str path -> getpath_s ent path | _ -> Noval in
        let held = List.filter (fun v -> given v && not (isnode v)) [getp ent name; at] in
        held = [] || List.exists (fun v -> vstr_of v = text) held in
      lst (List.filter (fun ent -> List.for_all (agrees ent) wants) !found)
    | found -> found in
  let store : (string * string * string, stored_slot) Hashtbl.t = Hashtbl.create 8 in
  (* `binary: { <entity>: { <id>: { <slot>: content | { data, type, digest } } } }`;
   * the entity's unnamed slot is seeded as `$body`. A seeded digest is
   * answered as given. *)
  let seed_slots seeds =
    let seed_slot key st = locked lock (fun () -> Hashtbl.replace store key st) in
    List.iter (fun ename ->
        let ids = getp seeds ename in
        List.iter (fun id ->
            let slots = getp ids id in
            List.iter (fun slot ->
                let seed = getp slots slot in
                let plain = match seed with Map _ -> true | _ -> false in
                seed_slot (ename, id, if slot = "$body" then "" else slot)
                  { sd_data = seed_bytes (if plain then getp seed "data" else seed);
                    sd_type = (match getp seed "type" with Str t when plain -> t | _ -> "application/octet-stream");
                    sd_untyped = (match getp seed "type" with Str _ when plain -> false | _ -> true);
                    sd_etag = None;
                    sd_digest = (match getp seed "digest" with Str d when plain -> Some d | _ -> None) })
              (keysof slots)) (keysof ids)) (keysof seeds) in
  let describe_store () =
    let out = empty_map () in
    locked lock (fun () ->
        Hashtbl.iter (fun (e, id, slot) st ->
            let em = match getp out e with Map _ as m -> m | _ -> let m = empty_map () in setp out e m; m in
            let im = match getp em id with Map _ as m -> m | _ -> let m = empty_map () in setp em id m; m in
            (* An empty key does not survive a value map: the unnamed slot is
               described under `$body`, as it is seeded. *)
            setp im (if slot = "" then "$body" else slot) (describe_slot (tagged st))) store);
    out in
  let explain_slot ctx st =
    match ctx.c_ctrl.ctrl_explain with
    | Map _ as ex ->
      let t = match getp ex "test" with Map _ as m -> m | _ -> let m = empty_map () in setp ex "test" m; m in
      setp t "slot" (describe_slot st)
    | _ -> () in
  (* The record a slot point names by its path parameters. A point with none
     names the entity's one record: the first by key, where more are held. *)
  let slot_record fctx op entmap =
    match path_params fctx.c_point with
    | [] -> (match keysof entmap with first :: _ -> getp entmap first | [] -> Noval)
    | names ->
      let args = jo (List.map (fun n -> (n, param_value fctx fctx.c_point n)) names) in
      let ent = getelem (matching fctx op entmap args) (Num 0.0) in
      (match ent with Map _ -> ignore (delprop ent (Str "$KEY")) | _ -> ());
      ent in
  let slot_answer fctx op entmap fetchdef way data =
    let ent = slot_record fctx op entmap in
    if is_nullish ent then respond fctx 404 Noval (Some (jo [("statusText", Str "Not found")]))
    else begin
      let slot = match action_of fctx.c_point with Str a -> a | _ -> "" in
      let key = (op.op_entity, vstr_of (getp ent "id"), slot) in
      let headers = getp fetchdef "headers" in
      let stored = Option.map tagged (Hashtbl.find_opt store key) in
      if way = "write" then begin
        let data = body_given data in
        if precondition stored headers false <> None then
          respond fctx 412 Noval (Some (jo [("statusText", Str "Precondition Failed")]))
        else if not (digest_holds (vstr_of (header_ci headers "repr-digest")) data) then
          respond fctx 400 Noval (Some (jo [("statusText", Str "Digest Mismatch")]))
        else begin
          let st = tagged { sd_data = data; sd_etag = None; sd_digest = None; sd_untyped = false;
                            sd_type = (match String.trim (vstr_of (header_ci headers "content-type")) with
                                | "" -> "application/octet-stream" | t -> t) } in
          Hashtbl.replace store key st;
          explain_slot fctx st;
          respond fctx 200 (clone ent)
            (Some (jo [("headers", jo [("etag", Str (Option.get st.sd_etag))])]))
        end
      end
      else match stored with
        | None -> respond fctx 404 Noval (Some (jo [("statusText", Str "Not found")]))
        | Some st ->
          explain_slot fctx st;
          let st = match getp (getp fctx.c_point "response") "media" with
            | Str m when st.sd_untyped -> { st with sd_type = m }
            | _ -> st in
          let size = String.length st.sd_data in
          let etag = Option.get st.sd_etag in
          let tags = [("etag", Str etag); ("accept-ranges", Str "bytes");
                      ("repr-digest", Str (Option.value st.sd_digest ~default:""))] in
          match precondition stored headers true with
          | Some 412 -> (bytes_answer 412 "Precondition Failed" [] None, None)
          | Some _ -> (bytes_answer 304 "Not Modified" [("etag", Str etag)] None, None)
          | None ->
            let if_range = String.trim (vstr_of (header_ci headers "if-range")) in
            let range = if if_range = "" || if_range = etag
              then range_of (vstr_of (header_ci headers "range")) size else None in
            match range with
            | Some (Error ()) ->
              (bytes_answer 416 "Range Not Satisfiable" [("content-range", Str ("bytes */" ^ string_of_int size))] None, None)
            | Some (Ok (a, b)) ->
              (bytes_answer 206 "Partial Content"
                 (tags @ [("content-type", Str st.sd_type);
                          ("content-length", Str (string_of_int (b - a + 1)));
                          ("content-range", Str (Printf.sprintf "bytes %d-%d/%d" a b size))])
                 (Some (String.sub st.sd_data a (b - a + 1))), None)
            | None ->
              (bytes_answer 200 "OK"
                 (tags @ [("content-type", Str st.sd_type); ("content-length", Str (string_of_int size))])
                 (Some st.sd_data), None)
    end in
  (* A multipart write fills a slot per binary field, named for the field. *)
  let parts_answer fctx entity id fetchdef data answer =
    let data = body_given data in
    let binary = match getp (getp fctx.c_point "body") "fields" with
      | List r -> List.filter_map (fun f -> if getp f "binary" = Bool true then Some (vstr_of (getp f "name")) else None) !r
      | _ -> [] in
    match multipart_parts data (vstr_of (header_ci (getp fetchdef "headers") "content-type")) with
    | None -> (jo [("status", vint_of 400); ("statusText", Str "Bad Request"); ("json", json_thunk Noval);
                   ("headers", empty_map ())], None)
    | Some parts ->
      List.iter (fun (name, ctype, data) ->
          if List.mem name binary then
            Hashtbl.replace store (entity, vstr_of id, name)
              (tagged { sd_data = data; sd_type = Option.value ctype ~default:"application/octet-stream"; sd_untyped = false;
                        sd_etag = None; sd_digest = None })) parts;
      answer () in
  let make_mock entity =
    let answer fctx fetchdef data =
      let op = fctx.c_op in
      (* A record created for an entity nothing seeded is kept for the next call. *)
      let entmap = match getp entity op.op_entity with
        | Map _ as m -> m
        | _ -> let m = empty_map () in setp entity op.op_entity m; m in
      let slotkind = slot_kind fctx.c_config op.op_entity fctx.c_point op.op_name in
      match slotkind with
      | Some ("read" | "write" as way) -> slot_answer fctx op entmap fetchdef way data
      | _ ->
      let parts out_ent answer = match slotkind with
        | Some "parts" -> parts_answer fctx op.op_entity (getp out_ent "id") fetchdef data answer
        | _ -> answer () in
      (match op.op_name with
       | "load" ->
         let ent = getelem (matching fctx op entmap fctx.c_reqmatch) (Num 0.0) in
         if is_nullish ent then respond fctx 404 Noval (Some (jo [("statusText", Str "Not found")]))
         else (ignore (delprop ent (Str "$KEY")); respond fctx 200 (clone ent) None)
       | "list" ->
         let found = matching fctx op entmap fctx.c_reqmatch in
         if is_nullish found then respond fctx 404 Noval (Some (jo [("statusText", Str "Not found")]))
         else begin
           (match found with List r -> List.iter (fun item -> ignore (delprop item (Str "$KEY"))) !r | _ -> ());
           respond fctx 200 (clone found) None
         end
       | "update" | "patch" ->
         let rest = (match fctx.c_reqdata with Map _ -> kept_record fctx | _ -> empty_map ()) in
         let ent = getelem (matching fctx op entmap rest) (Num 0.0) in
         (* update miss: 404, never another record *)
         if is_nullish ent then respond fctx 404 Noval (Some (jo [("statusText", Str "Not found")]))
         else begin
           if slotkind = Some "parts" then ignore (body_given data);
           (match ent, fctx.c_reqdata with
            | Map _, Map _ -> ignore (take_over ent rest)
            | _ -> ());
           ignore (delprop ent (Str "$KEY"));
           parts ent (fun () -> respond fctx 200 (clone ent) None)
         end
       | "remove" ->
         let ent = getelem (matching fctx op entmap fctx.c_reqmatch) (Num 0.0) in
         (* An action has an endpoint of its own, which leaves the record. *)
         (match ent with
          | Map _ when is_nullish (action_of fctx.c_point) -> ignore (delprop entmap (getp ent "id"))
          | _ -> ());
         respond fctx 200 Noval None
       | "create" ->
         ignore (build_args fctx op fctx.c_reqdata);
         if slotkind = Some "parts" then ignore (body_given data);
         let eid = let v = param_value fctx fctx.c_point "id" in if is_nullish v then Str (random_id16 ()) else v in
         let made = kept_record fctx in
         let ent = match (if is_nullish (action_of fctx.c_point) then Noval else getp entmap (vstr_of eid)) with
           | Map _ as held -> take_over held made
           | _ -> made in
         (match ent with
          | Map _ ->
            setp ent "id" eid;
            List.iter (fun f -> if is_nullish (getp ent f) then setp ent f eid)
              (own_id_fields fctx.c_config op.op_entity);
            setp entmap (vstr_of eid) ent;
            ignore (delprop ent (Str "$KEY"));
            parts ent (fun () -> respond fctx 200 (clone ent) None)
          | _ -> respond fctx 200 ent None)
       | _ -> respond fctx 404 Noval (Some (jo [("statusText", Str "Unknown operation")]))) in
    (* A body is read only for a record that is there, and outside the lock,
     * as a caller's reader can block; the answer then looks the record up again. *)
    fun fctx _url fetchdef ->
      try locked lock (fun () -> answer fctx fetchdef None)
      with Body_needed ->
        let data = body_bytes (getp fetchdef "body") in
        locked lock (fun () -> answer fctx fetchdef (Some data)) in
  let make_netsim net inner =
    let netcalls = ref 0 in
    let pick_latency () =
      match getp net "latency" with
      | Noval | Null -> 0.
      | Num n -> if n < 0. then 0. else n
      | Map _ as lat ->
        let mn = match getp lat "min" with Num n -> int_of_float n | _ -> 0 in
        let mx = match getp lat "max" with Num n -> int_of_float n | _ -> mn in
        if mx <= mn then float_of_int mn else float_of_int (mn + ((mx - mn) asr 1))
      | _ -> 0. in
    let faults = Sdk_binary.body_faults (getp net "body") (sleep_of net) in
    fun fctx url fetchdef ->
      let call = locked lock (fun () -> incr netcalls; !netcalls) in
      let aborted () = (Noval, Some (ctx_make_error fctx "request_aborted" "request aborted")) in
      let sleep ms = wait_of net fetchdef ms in
      if getp net "offline" = Bool true then
        (if sleep (pick_latency ()) then aborted () else (Noval, Some (ctx_make_error fctx "netsim_offline" ("Simulated network offline (URL was: \"" ^ url ^ "\")"))))
      else if call <= (match getp net "errorTimes" with Num n -> int_of_float n | _ -> 0) then
        (if sleep (pick_latency ()) then aborted () else (Noval, Some (ctx_make_error fctx "netsim_conn" ("Simulated connection error (call " ^ string_of_int call ^ ")"))))
      else if call <= (match getp net "failTimes" with Num n -> int_of_float n | _ -> 0) then begin
        if sleep (pick_latency ()) then aborted () else
        let status = match getp net "failStatus" with Num n -> int_of_float n | _ -> 503 in
        (jo [("status", vint_of status); ("statusText", Str "Simulated Failure"); ("body", ja [Str "not-used"]); ("json", json_thunk Noval); ("headers", empty_map ())], None)
      end
      else if sleep (pick_latency ()) then aborted ()
      else match inner fctx url fetchdef with
        | (Map _ as res, None) -> (faults fetchdef res, None)
        | other -> other in
  f.f_init <- (fun ctx opts ->
      let entity = match getp opts "entity" with Map _ as m -> m | _ -> empty_map () in
      (cc ctx).cl_mode <- "test";
      ignore (walk ~before:(fun key v _parent path ->
          (if size path = 2 && ismap v && not (is_nullish key) then begin
             ignore (setprop v (Str "id") key);
             match getelem path (Num 0.0) with
             | Str entname ->
               let declared = declared_id_field ctx.c_config entname in
               (* A seed that says what its route's parameter holds keeps it. *)
               List.iter (fun f ->
                   if declared = Some f || is_nullish (getp v f) then ignore (setprop v (Str f) key))
                 (own_id_fields ctx.c_config entname)
             | _ -> ()
           end);
          v) entity);
      let mock = make_mock entity in
      seed_slots (getp opts "binary");
      track_set (cc ctx) "testslots" (Func (fun _ _ _ _ -> describe_store ()));
      track_set (cc ctx) "testseed" (Func (fun _ seeds _ _ -> seed_slots seeds; Noval));
      let u = cu ctx in
      (match getp opts "net" with
       | Map _ as net -> u.u_fetcher <- make_netsim net mock
       | _ -> u.u_fetcher <- mock));
  f

(* ------------------------------------------------------------------ *)
(* client construction + direct + prepare + test                       *)
(* ------------------------------------------------------------------ *)

let make_client_base ~(config : value) ~(make_feature : string -> feature) (options : value) : sdk_client =
  let utility = new_utility () in
  register utility;
  let client = { cl_mode = "live"; cl_features = []; cl_held = empty_map ();
                 cl_utility = utility; cl_rootctx = None; cl_track = empty_map (); cl_binary = None;
                 cl_signer = None } in
  let rootopts = if is_noval options then empty_map () else options in
  let given = utility.u_make_context
      { (default_ctxspec ()) with cs_client = Some client; cs_utility = Some utility;
                                  cs_config = Some config; cs_options = Some rootopts;
                                  cs_shared = Some (empty_map ()) } None in
  client.cl_rootctx <- Some given;
  let opts = utility.u_make_options given in
  (* Filled in place: the root context holds the client before its options are validated. *)
  (match opts with Map o -> List.iter (fun (k, v) -> setp client.cl_held k v) o.entries | _ -> ());
  (* A copy: the pipeline reads the table, so a write inside it changes no request. *)
  let rootctx = { given with c_options = clone opts } in
  client.cl_rootctx <- Some rootctx;
  if is_true (Sdk_option.feature_option rootctx "test" "active") then client.cl_mode <- "test";
  (* Add features in the resolved order (make_options records an explicit
     array order, else defaults to test-first). Ordering matters: the `test`
     feature installs the base mock transport and the features whose model
     declares `transport: 'wrap'` wrap whatever is current, so `test` must be
     added before them to sit at the base of the wrapper chain. *)
  let feature_order =
    match Sdk_option.option rootctx Sdk_option.derived_featureorder with List r -> !r | _ -> [] in
  List.iter (fun fname_v ->
      match fname_v with
      | Str fname when is_true (Sdk_option.feature_option rootctx fname "active") ->
        utility.u_feature_add rootctx (make_feature fname)
      | _ -> ())
    feature_order;
  (* Base features init first, then the check of a bare request wraps their
     transport, then signers, wherever they sit in the order, then the rest. *)
  let role ftr =
    match getpath_s config ("feature." ^ ftr.f_name ^ ".transport") with Str r -> r | _ -> "" in
  let signers, rest = List.partition (fun ftr -> role ftr = "sign") client.cl_features in
  let at = snd (List.fold_left (fun (i, at) ftr ->
      (i + 1, if role ftr = "base" then i + 1 else at)) (0, 0) rest) in
  let before = List.filteri (fun i _ -> i < at) rest in
  let after = List.filteri (fun i _ -> i >= at) rest in
  List.iter (utility.u_feature_init rootctx) before;
  utility.u_fetcher <- Sdk_origin.bare_guard utility.u_fetcher;
  List.iter (utility.u_feature_init rootctx) (signers @ after);
  utility.u_feature_hook rootctx "PostConstruct";
  client

let prepare (client : sdk_client) (fetchargs : value) : value =
  let u = client.cl_utility in
  let fetchargs = direct_args fetchargs in
  let ctrl = direct_ctrl fetchargs in
  let ctx = u.u_make_context { (default_ctxspec ()) with cs_opname = Some "prepare"; cs_ctrl = Some ctrl } client.cl_rootctx in
  scratch_set ctx "direct" fetchargs;
  let text id = match Sdk_option.option ctx (Sdk_option.entry id) with Str s -> s | _ -> "" in
  let path = match getp fetchargs "path" with Str s -> s | _ -> "" in
  let method_ = String.uppercase_ascii
      (match getp fetchargs "method" with Str s when s <> "" -> s | _ -> "GET") in
  if not (Sdk_option.allows (Sdk_option.option ctx Sdk_option.derived_allowmethod) method_) then
    raise (Sdk_error_exc (ctx_make_error ctx "spec_method_allow"
      ("Method \"" ^ method_ ^ "\" not allowed by SDK option " ^ Sdk_option.path "allow.method"
       ^ " value: \"" ^ Sdk_option.listed (Sdk_option.option ctx (Sdk_option.entry "allow.method")) ^ "\"")));
  let params = direct_params ctx path (to_map (getp fetchargs "params")) in
  let query = match clone (getp fetchargs "query") with Map _ as m -> m | _ -> empty_map () in
  let headers = u.u_prepare_headers ctx in
  let base = text "base" in
  let prefix = text "path.prefix" in
  let suffix = text "path.suffix" in
  let sp = new_spec (jo [("base", Str base); ("prefix", Str prefix); ("suffix", Str suffix);
                         ("path", Str path); ("method", Str method_); ("params", params);
                         ("query", query); ("headers", headers); ("body", getp fetchargs "body");
                         ("step", Str "start")]) in
  ctx.c_spec <- Some sp;
  (* A raw request has no point to declare its response type, so it asks for
   * the JSON it reads: an API that negotiates on Accept otherwise answers in
   * its own default format. A caller's own accept wins. *)
  (match sp.sp_headers with
   | Map _ as hm ->
     if not (List.exists (fun k -> String.lowercase_ascii k = "accept") (keysof hm)) then
       setp hm "accept" (Str "application/json")
   | _ -> ());
  (match u.u_prepare_auth ctx with (_, Some err) -> raise (Sdk_error_exc err) | _ -> ());
  (match u.u_make_fetch_def ctx with (_, Some err) -> raise (Sdk_error_exc err) | (fd, None) -> fd)

(* Is this raw-access op permitted by the SDK's allow.op option? *)
let op_allowed (client : sdk_client) (op : string) : bool =
  match client.cl_rootctx with
  | Some root -> Sdk_option.allows (Sdk_option.option root Sdk_option.derived_allowop) op
  | None -> false

let op_denied (client : sdk_client) (op : string) : value =
  let allow = match client.cl_rootctx with
    | Some root -> Sdk_option.listed (Sdk_option.option root (Sdk_option.entry "allow.op"))
    | None -> "" in
  jo [("ok", Bool false);
      ("err", Str ("ProjectNameSDK: " ^ op ^ ": operation not allowed by" ^
                   " SDK option " ^ Sdk_option.path "allow.op" ^ " value: \"" ^ allow ^ "\""))]

(* A raw request's error as a value, with the answer's status. *)
let raw_error (ctx : ctx) (e : sdk_error) (status : value) : value =
  let err = err_to_value e in
  setp err "status" status;
  (cu ctx).u_clean ctx err

(* Ungated request path shared by direct and graphql, each of which checks its
 * own allow.op token first. Separate, rather than a flag on fetchargs: a
 * caller-supplied marker would let anyone opt straight back out of the gate
 * by passing it. *)
let raw_request (client : sdk_client) (fetchargs : value) : value =
  let u = client.cl_utility in
  let prepared () =
    let args = direct_args fetchargs in
    (args, prepare client args) in
  match (try `Ok (prepared ()) with Sdk_error_exc e -> `Err e) with
  | `Err e -> jo [("ok", Bool false); ("err", err_to_value e)]
  | `Ok (fetchargs, fetchdef) ->
    let ctrl = direct_ctrl fetchargs in
    let ctx = u.u_make_context { (default_ctxspec ()) with cs_opname = Some "direct"; cs_ctrl = Some ctrl } client.cl_rootctx in
    scratch_set ctx "direct" fetchargs;
    let url = match getp fetchdef "url" with Str s -> s | _ -> "" in
    let (fetched, fetch_err) = u.u_fetcher ctx url fetchdef in
    (match fetch_err with
     | Some fe ->
       Sdk_binary.cancel_answer fetched;
       jo [("ok", Bool false); ("err", u.u_clean ctx (err_to_value fe))]
     | None ->
       if is_noval fetched || fetched = Null then
         jo [("ok", Bool false); ("err", err_to_value (ctx_make_error ctx "direct_no_response" "response: undefined"))]
       else (match fetched with
         | Map _ ->
           let status = to_int (getp fetched "status") in
           let headers = match getp fetched "headers" with Map _ as m -> m | _ -> empty_map () in
           let content_length = match getp headers "content-length" with Str s -> s | Num n -> num_to_string n | _ -> "" in
           let no_body = status = 204 || status = 304 || content_length = "0" in
           let events = is_event_stream status headers in
           let (json_data, raised) =
             match if no_body || not (has_body fetched) then Noval else getp fetched "json" with
             | Func _ as jf -> (match call_json jf with v -> (v, None) | exception raised -> (Noval, Some raised))
             | _ -> Sdk_binary.cancel_answer fetched; (Noval, None) in
           let body = getp fetched "body" in
           let is_text = match body with Str _ -> true | _ -> false in
           let body_err =
             if not no_body && not (events && is_text)
                && (Option.is_some raised || getp fetched "unreadable" = Bool true) then begin
               let failed = if status >= 200 && status < 300 then None
                 else Some (ctx_make_error ctx "request_status"
                              ("request: " ^ string_of_int status ^ ": " ^ vstring (getp fetched "statusText"))) in
               let sent = getp fetchdef "headers" in
               Some (match raised with
                   | None -> unreadable_body ctx status headers body sent failed
                   | Some raised -> body_error ctx status headers sent failed raised)
             end else None in
           (* Bytes are not text: decoding them would invent characters. *)
           let text =
             if is_binary_response Noval (vstring (header_ci headers "content-type")) then []
             else if no_body then [("text", Str "")]
             else match body with Str _ as t -> [("text", t)] | _ -> [] in
           let data = match json_data, text with
             | (Noval | Null), [(_, t)] when events -> t
             | _ -> json_data in
           (match body_err with
            | Some e ->
              jo ([("ok", Bool false); ("status", vint_of status); ("headers", headers);
                   ("data", json_data)] @ text @ [("err", raw_error ctx e (vint_of status))])
            | None ->
              jo ([("ok", Bool (status >= 200 && status < 300)); ("status", vint_of status);
                   ("headers", headers); ("data", data)] @ text))
         | _ -> jo [("ok", Bool false); ("err", err_to_value (ctx_make_error ctx "direct_invalid" "invalid response type"))]))

(* Raw endpoint access is operator-controllable, like every entity op.
 * Blocking it means denying BOTH the 'direct' and 'graphql' tokens, since
 * either one reaches the same endpoint. *)
let direct (client : sdk_client) (fetchargs : value) : value =
  if not (op_allowed client "direct") then op_denied client "direct"
  else raw_request client fetchargs

(* Raw GraphQL access: the pressure valve that makes the generated surface's
 * deliberate omissions (per-call selection sets, typed filter builders,
 * batching, subscriptions) livable — the whole schema stays reachable.
 *
 * Thin wrapper over the same prepare/fetch path direct uses, with the one
 * thing raw direct cannot do for GraphQL: a GraphQL failure rides HTTP 200 as
 * a top-level `errors` array, so status alone would report a failed query as
 * ok.
 *
 * NOTE: like direct, this bypasses the feature pipeline: no feature hook runs
 * on this path. *)
let graphql (client : sdk_client) (query : string) (variables : value)
    (ctrl : value) : value =
  if not (op_allowed client "graphql") then op_denied client "graphql"
  else begin
    let vars = match variables with Map _ as m -> m | _ -> empty_map () in
    let ctl = match ctrl with Map _ as m -> m | _ -> empty_map () in
    let res = raw_request client (jo [
      ("method", Str "POST");
      ("headers", jo [("content-type", Str "application/json")]);
      ("body", jo [("query", Str query); ("variables", vars)]);
      ("ctrl", ctl)]) in

    (* Errors are read BEFORE any status check: a GraphQL parse or validation
     * failure comes back as HTTP 400 carrying the standard { errors: [...] }
     * body, and the raw path represents a non-2xx as ok:false with no err —
     * so returning early on status would discard the server's own
     * diagnostics, which are the only useful part of that response. *)
    let errors = match getpath_s res "data.errors" with
      | List r -> !r | _ -> [] in

    (match errors, client.cl_rootctx with
     | first :: _, Some root ->
       let msg = get_str_d first "message" "" in
       let msg = if msg = "" then "graphql error" else msg in
       let failed = ctx_make_error root (Sdk_graphql.graphql_error_code first)
           ("ProjectNameSDK: graphql: " ^ msg) in
       setp res "ok" (Bool false);
       setp res "err" (raw_error root failed (getp res "status"));
       setp res "graphql" (lst errors)
     | _ -> ());

    res
  end

let sdk_test ~(config : value) ~(make_feature : string -> feature) (testopts : value) (sdkopts : value) : sdk_client =
  let sdkopts = match clone (if is_noval sdkopts then empty_map () else sdkopts) with Map _ as m -> m | _ -> empty_map () in
  let testopts = match clone (if is_noval testopts then empty_map () else testopts) with Map _ as m -> m | _ -> empty_map () in
  setp testopts "active" (Bool true);
  (* Each test option at its own path, wherever the model places it. *)
  ignore (setpath sdkopts (Str (Sdk_option.path "feature" ^ ".test")) (empty_map ()));
  List.iter (fun key ->
      ignore (setpath sdkopts (Str (Sdk_option.feature_path "test" key)) (getprop_raw testopts key)))
    (keysof testopts);
  let sdk = make_client_base ~config ~make_feature sdkopts in
  sdk.cl_mode <- "test";
  sdk

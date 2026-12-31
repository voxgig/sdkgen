(* ProjectName SDK value helpers — thin wrappers over the vendored voxgig
 * struct `value` type used throughout the pipeline. *)

open Voxgig_struct
open Sdk_types

(* ----- map/list construction & access ----- *)

let getp (v : value) (key : string) : value = getprop v (Str key)

let setp (v : value) (key : string) (nv : value) : unit =
  ignore (setprop v (Str key) nv)

let jo (pairs : (string * value) list) : value =
  let m = empty_map () in
  List.iter (fun (k, v) -> ignore (setprop m (Str k) v)) pairs;
  m

let ja (items : value list) : value = lst items

let to_map (v : value) : value = match v with Map _ -> v | _ -> Noval

let to_int (v : value) : int = match v with Num n -> int_of_float n | _ -> -1

let get_str (m : value) (key : string) : string option =
  match getp m key with Str s -> Some s | _ -> None

let get_str_d (m : value) (key : string) (d : string) : string =
  match getp m key with Str s -> s | _ -> d

let get_bool (m : value) (key : string) : bool option =
  match getp m key with Bool b -> Some b | _ -> None

let get_num (m : value) (key : string) : float option =
  match getp m key with Num n -> Some n | _ -> None

let is_true (v : value) : bool = match v with Bool true -> true | _ -> false

let given (v : value) : bool = match v with Noval | Null -> false | _ -> true

let vbool b = Bool b
let vnum (n : float) = Num n
let vint_of (i : int) = Num (float_of_int i)

(* ----- dotted-path struct access ----- *)

let getpath_s (store : value) (dotpath : string) : value =
  getpath store (Str dotpath)

(* ----- callables (struct Func) -----
 * All SDK callables (json thunks, injected clocks / key & id generators,
 * exporters/sinks, custom transports, custom utilities) ignore the injector,
 * ref and store arguments and read their argument from `val`. A dummy inj is
 * safe because these closures never touch it (same pattern the struct corpus
 * runner uses). *)
let call_vfn (fn : value) (arg : value) : value =
  match fn with Func f -> f (Obj.magic 0 : inj) arg "" Noval | _ -> Noval

let signal_cancelled (signal : value) : bool =
  match signal with Func _ -> (match call_vfn signal Noval with Bool b -> b | _ -> false) | _ -> false

let vfunc0 (f : unit -> value) : value = Func (fun _ _ _ _ -> f ())
let vfunc1 (f : value -> value) : value = Func (fun _ v _ _ -> f v)
let json_thunk (data : value) : value = Func (fun _ _ _ _ -> data)
let call_json (j : value) : value = call_vfn j Noval
let is_callable (v : value) : bool = match v with Func _ -> true | _ -> false

(* ----- base64 (no opam dependency) -----
 * Shared by the generated prepare_auth (the Basic wire form) and the clean
 * registry (the encoded forms a registered value travels in). *)

let b64_alphabet =
  "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

let base64_encode (text : string) : string =
  let n = String.length text in
  let buf = Buffer.create (((n + 2) / 3) * 4) in
  let i = ref 0 in
  while !i < n do
    let rest = n - !i in
    let a = Char.code text.[!i] in
    let b = if 1 < rest then Char.code text.[!i + 1] else 0 in
    let c = if 2 < rest then Char.code text.[!i + 2] else 0 in
    let word = (a lsl 16) lor (b lsl 8) lor c in
    Buffer.add_char buf b64_alphabet.[(word lsr 18) land 0x3f];
    Buffer.add_char buf b64_alphabet.[(word lsr 12) land 0x3f];
    (* One trailing source byte yields two characters and "==", two yield
     * three and "=". *)
    Buffer.add_char buf (if 1 < rest then b64_alphabet.[(word lsr 6) land 0x3f] else '=');
    Buffer.add_char buf (if 2 < rest then b64_alphabet.[word land 0x3f] else '=');
    i := !i + 3
  done;
  Buffer.contents buf

(* ----- errors ----- *)

let mk_error (code : string) (msg : string) : sdk_error =
  { err_code = code; err_msg = msg; err_result = Noval; err_spec = Noval; err_resume = None }

let ctx_make_error (_ctx : ctx) (code : string) (msg : string) : sdk_error =
  mk_error code msg

let err_msg_of (e : sdk_error) : string = e.err_msg

(* ----- ctx utility / client unwrap ----- *)

let cu (ctx : ctx) : utility =
  match ctx.c_utility with Some u -> u | None -> failwith "context utility not set"

let cc (ctx : ctx) : sdk_client =
  match ctx.c_client with Some c -> c | None -> failwith "context client not set"

(* ----- client options -----
 * A copy of the options as construction validated them, keyed by path: a
 * write into it changes no request. Here, beside the other client
 * accessors, since Sdk_option and the generated sdk_prepare_auth.ml compile
 * before Sdk_runtime. *)
let client_options (client : sdk_client) : value =
  match clone client.cl_held with Map _ as m -> m | _ -> empty_map ()

(* ----- per-op feature scratch ----- *)

let scratch_get (ctx : ctx) (key : string) : value option =
  Hashtbl.find_opt ctx.c_scratch key

let scratch_set (ctx : ctx) (key : string) (v : value) : unit =
  Hashtbl.replace ctx.c_scratch key v

let scratch_del (ctx : ctx) (key : string) : unit =
  Hashtbl.remove ctx.c_scratch key

(* ----- client feature-tracking sink (py client._retry / _cache / ...) ----- *)

(* Runs fn holding lock, which is not reentrant. Requests on several threads
 * or domains at once take turns this way: the stdlib this SDK links has no
 * mutex without the threads library. A waiter sleeps between tries, from
 * 50us doubling to 1ms, so a holder on its domain can run. *)
let locked (lock : bool Atomic.t) (fn : unit -> 'a) : 'a =
  let rec take pause =
    if Atomic.get lock || not (Atomic.compare_and_set lock false true) then begin
      Unix.sleepf pause;
      take (Float.min (2. *. pause) 0.001)
    end in
  take 0.00005;
  Fun.protect ~finally:(fun () -> Atomic.set lock false) fn

(* A write to a client's map of records replaces its entries whole. *)
let track_lock = Atomic.make false

let track_get (client : sdk_client) (name : string) : value =
  getp client.cl_track name

let track_set (client : sdk_client) (name : string) (v : value) : unit =
  locked track_lock (fun () -> setp client.cl_track name v)

(* ----- default clock ----- *)

(* The wall clock: Sys.time counts processor time, which a call blocked on
 * the network does not spend. *)
let default_now_ms () : float = Unix.gettimeofday () *. 1000.0

(* ----- number coercion for option reads ----- *)

let num_opt (v : value) : float option =
  match v with Num n -> Some n | _ -> None

let int_opt (v : value) : int option =
  match v with Num n -> Some (int_of_float n) | _ -> None

(* A URL's or a path's route, its query with the ?, and its fragment with the #. *)
let part_url (url : string) : string * string * string =
  let ulen = String.length url in
  let hash = Option.value ~default:ulen (String.index_opt url '#') in
  let mark = match String.index_opt url '?' with Some at when at < hash -> at | _ -> hash in
  (String.sub url 0 mark, String.sub url mark (hash - mark), String.sub url hash (ulen - hash))

(* The length of the scheme a URL opens with, its colon included. *)
let scheme_len (url : string) : int =
  let rec from i =
    if i = String.length url then 0
    else match url.[i] with
      | 'a'..'z' | 'A'..'Z' -> from (i + 1)
      | '0'..'9' | '+' | '.' | '-' when i > 0 -> from (i + 1)
      | ':' when i > 0 -> i + 1
      | _ -> 0 in
  from 0

type url_parts = { u_scheme : string; u_host : string; u_hostname : string; u_rest : string }

let parse_url (u : string) : url_parts option =
  match String.index_opt u ':' with
  | Some i when scheme_len u = i + 1 && i + 2 < String.length u && String.sub u (i + 1) 2 = "//" ->
    let scheme = String.lowercase_ascii (String.sub u 0 i) in
    let after = String.sub u (i + 3) (String.length u - i - 3) in
    let stop = List.fold_left (fun acc c -> match String.index_opt after c with
        | Some j -> min acc j | None -> acc) (String.length after) ['/'; '?'; '#'] in
    let host = String.lowercase_ascii (String.sub after 0 stop) in
    let hostname =
      if String.length host > 0 && host.[0] = '[' then
        (match String.index_opt host ']' with Some j -> String.sub host 0 (j + 1) | None -> host)
      else (match String.index_opt host ':' with Some j -> String.sub host 0 j | None -> host) in
    if host = "" then None
    else Some { u_scheme = scheme; u_host = host; u_hostname = hostname;
                u_rest = String.sub after stop (String.length after - stop) }
  | _ -> None

(* A URL's scheme and authority as written. *)
let site_of (p : url_parts) : string = p.u_scheme ^ "://" ^ p.u_host

(* A Location against the URL it answered. *)
let resolve_url (base : url_parts) (loc : string) : string =
  if scheme_len loc > 0 then loc
  else if String.length loc >= 2 && String.sub loc 0 2 = "//" then base.u_scheme ^ ":" ^ loc
  else if String.length loc >= 1 && loc.[0] = '/' then site_of base ^ loc
  else
    let (path, _, _) = part_url base.u_rest in
    (* A query alone keeps the whole path, as RFC 3986 resolves it. *)
    let kept = if String.starts_with ~prefix:"?" loc then String.length path
      else match String.rindex_opt path '/' with Some i -> i + 1 | None -> 0 in
    site_of base ^ (if kept = 0 then "/" else String.sub path 0 kept) ^ loc

(* The shortest decimal that reads back as a positive double: its digits as a
 * whole number, and the power of ten that scales them. Where the nearest of p
 * digits misses a power of two, the decimal above it can still read back. *)
let shortest (n : float) : int * int =
  let reads digits scale = n = float_of_string (Printf.sprintf "%de%d" digits scale) in
  let rec trimmed digits scale = if digits mod 10 = 0 then trimmed (digits / 10) (scale + 1) else (digits, scale) in
  let rec find p =
    let text = Printf.sprintf "%.*e" (p - 1) n in
    let at = String.index text 'e' in
    let digits = int_of_string (String.concat "" (String.split_on_char '.' (String.sub text 0 at))) in
    let scale = int_of_string (String.sub text (at + 1) (String.length text - at - 1)) - p + 1 in
    if p = 17 || reads digits scale then trimmed digits scale
    else if reads (digits + 1) scale then trimmed (digits + 1) scale
    else find (p + 1) in
  find 1

(* A number as JavaScript writes it: an exponent only below 0.000001 and from
 * 1e21 on. *)
let number_text (n : float) : string =
  if n = 0. || not (Float.is_finite n) then num_to_string n
  else begin
    let (digits, scale) = shortest (Float.abs n) in
    let text = string_of_int digits in
    let size = String.length text in
    let point = size + scale in
    let split at = if at = size then text else String.sub text 0 at ^ "." ^ String.sub text at (size - at) in
    (if n < 0. then "-" else "") ^
    (if point <= -6 || 21 < point then Printf.sprintf "%se%+d" (split 1) (point - 1)
     else if point <= 0 then "0." ^ String.make (- point) '0' ^ text
     else if size <= point then text ^ String.make scale '0'
     else split point)
  end

(* The text a value goes out as in a URL, a header or a cookie: its own, or the
 * JSON text of a list or a map, but for one that holds itself. *)
let wire_text (v : value) : string = match v with
  | Num n -> number_text n
  | List _ | Map _ when not (has_cycle v) -> json_encode v
  | _ -> stringify v

(* What the simple style of a path or a header sends: a list's items, or a map's
 * names and values in turn, without a null one. *)
let simple_items (v : value) : string list =
  let sent name item = if given item then name @ [wire_text item] else [] in
  match v with
  | List items -> List.concat_map (sent []) !items
  | Map _ -> List.concat_map (fun (name, item) -> sent [name] item) (items_pairs v)
  | _ -> sent [] v

let pct_decode (s : string) : string =
  let n = String.length s in
  let b = Buffer.create n in
  let hex c = match c with
    | '0'..'9' -> Some (Char.code c - 48)
    | 'a'..'f' -> Some (Char.code c - 87)
    | 'A'..'F' -> Some (Char.code c - 55)
    | _ -> None in
  let i = ref 0 in
  while !i < n do
    (match s.[!i] with
     | '%' when !i + 2 < n ->
       (match hex s.[!i + 1], hex s.[!i + 2] with
        | Some h, Some l -> Buffer.add_char b (Char.chr (h * 16 + l)); i := !i + 2
        | _ -> Buffer.add_char b '%')
     | c -> Buffer.add_char b c);
    incr i
  done;
  Buffer.contents b

(* The caller's cookie pieces with the named cookies removed: a cookie is one
 * ;-delimited piece, whatever its value holds. *)
let cookie_keep (header : string) (names : string list) : string list =
  List.filter_map (fun piece ->
      let cookie = String.trim piece in
      let name = String.trim (List.hd (String.split_on_char '=' cookie)) in
      if cookie = "" || List.mem name names then None else Some cookie)
    (String.split_on_char ';' header)

(* ----- strings ----- *)

(* Where a text holds another, at a place or past it; -1 where it does not. *)
let str_index (text : string) (part : string) (from : int) : int =
  let size = String.length part in
  let last = String.length text - size in
  let rec same at i =
    i = size || (String.unsafe_get text (at + i) = String.unsafe_get part i && same at (i + 1)) in
  let rec find at = if last < at then -1 else if same at 0 then at else find (at + 1) in
  find from

let substr_contains (hay : string) (needle : string) : bool = 0 <= str_index hay needle 0

let str_replace_all (s : string) (find : string) (repl : string) : string =
  if find = "" then s
  else begin
    let buf = Buffer.create (String.length s) in
    let rec go from =
      match str_index s find from with
      | -1 -> Buffer.add_substring buf s from (String.length s - from)
      | at ->
        Buffer.add_substring buf s from (at - from);
        Buffer.add_string buf repl;
        go (at + String.length find) in
    go 0;
    Buffer.contents buf
  end

let escurl_s (s : string) : string = match escurl (Str s) with Str x -> x | _ -> s
let escre_s (s : string) : string = match escre (Str s) with Str x -> x | _ -> s

let random_hex4 () = Printf.sprintf "%04x" (Random.int 0x10000)
let random_id16 () =
  random_hex4 () ^ random_hex4 () ^ random_hex4 () ^ random_hex4 ()

(* A state the system seeds at each call. The default generator starts every
   program with the same values, and repeats in one that seeds it. *)
let random_state () : Random.State.t = Random.State.make_self_init ()

let random_hex (bytes : int) : string =
  let st = random_state () in
  String.concat "" (List.init bytes (fun _ -> Printf.sprintf "%02x" (Random.State.int st 256)))

(* val-as-string coercion (JS String(v)) *)
let vstring (v : value) : string =
  match v with Str s -> s | Noval | Null -> "" | Num n -> number_text n | _ -> js_string v

(* ----- pipeline objects ----- *)

let new_control () : control =
  { ctrl_throw = None; ctrl_err = None; ctrl_explain = Noval;
    ctrl_actor = Noval; ctrl_paging = Noval; ctrl_transfer = Noval;
    ctrl_signal = Noval; ctrl_accept = None; ctrl_headers = Noval }

let new_operation (opmap : value) : operation =
  let gstr k d = match getp opmap k with Str s when s <> "" -> s | _ -> d in
  let points =
    match getp opmap "points" with
    | List r -> lst (List.filter (fun t -> match t with Map _ -> true | _ -> false) !r)
    | _ -> empty_list ()
  in
  { op_entity = gstr "entity" "_"; op_name = gstr "name" "_";
    op_input = gstr "input" "_"; op_points = points;
    op_alias = to_map (getp opmap "alias") }

let new_spec (m : value) : spec =
  let gs k d = match getp m k with Str s -> s | _ -> d in
  let gv k d = match getp m k with Noval -> d | v -> v in
  { sp_parts = gv "parts" (empty_list ());
    sp_headers = gv "headers" (empty_map ());
    sp_alias = gv "alias" (empty_map ());
    sp_base = gs "base" ""; sp_prefix = gs "prefix" ""; sp_suffix = gs "suffix" "";
    sp_params = gv "params" (empty_map ());
    sp_query = gv "query" (empty_map ());
    sp_step = gs "step" ""; sp_method = gs "method" "GET";
    sp_body = getp m "body";
    sp_url = gs "url" ""; sp_path = gs "path" "";
    sp_authquery = []; sp_followed = false; sp_plan = None }

(* Whether an answer has a body to read. A null one is no content; one left out
 * is read by the answer's json, unless its status or its length says none. *)
let has_body (res : value) : bool =
  match getprop_raw res "body" with
  | Null -> false
  | Noval ->
    let headers = getp res "headers" in
    not (List.mem (to_int (getp res "status")) [204; 304]
         || List.exists (fun k -> String.lowercase_ascii k = "content-length" && vstring (getp headers k) = "0")
           (keysof headers))
  | _ -> true

let new_response (m : value) : response =
  let status = to_int (getp m "status") in
  let json_only = is_noval (getp m "body") && has_body m in
  { rs_status = status;
    rs_status_text = (match getp m "statusText" with Str s -> s | _ -> "");
    rs_headers = getp m "headers";
    rs_json = (match getp m "json" with
        (* An HTTP failure stays the error where its json raises. *)
        | Func _ as f when status >= 400 ->
          vfunc0 (fun () -> try call_json f with _ -> Noval)
        | Func _ as f -> f
        | _ -> Noval);
    rs_body = getp m "body";
    rs_json_only = json_only;
    rs_err = None;
    rs_unreadable = (getp m "unreadable" = Bool true);
    rs_stream = (match getp m "stream", getp m "body" with
        | (Func _ as f), _ | _, (Func _ as f) -> f
        | _ -> Noval);
    rs_cancel = (match getp m "cancel" with
        | Func _ as f ->
          let done_ = ref false in
          Func (fun _ _ _ _ -> if !done_ then Noval else (done_ := true; call_vfn f Noval))
        | _ -> Noval) }

let new_result (m : value) : result =
  { rt_ok = (getp m "ok" = Bool true);
    rt_status = (match getp m "status" with Num n -> int_of_float n | _ -> -1);
    rt_status_text = (match getp m "statusText" with Str s -> s | _ -> "");
    rt_headers = (match getp m "headers" with Map _ as h -> h | _ -> empty_map ());
    rt_body = getp m "body";
    rt_text = (match getp m "text" with Str _ as t -> t | _ -> Noval);
    rt_err = None;
    rt_resdata = getp m "resdata";
    rt_resmatch = (match getp m "resmatch" with Map _ as h -> h | _ -> Noval);
    rt_paging = Noval; rt_streaming = false; rt_stream = None }

(* A body plan is the binary utility's, but the spec describes it: ocaml
 * links in order, and Sdk_binary comes after this module. *)
let plan_size (plan : body_plan) : int option =
  List.fold_left (fun acc part -> match acc, part with
      | None, _ -> None
      | Some n, PBytes b -> Some (n + String.length b)
      | Some n, PSource s -> Option.map (( + ) n) s.bs_size) (Some 0) plan.bp_parts

let describe_plan (plan : body_plan) : value =
  let desc = jo [("binary$", Str "stream")] in
  (match plan_size plan with Some n -> setp desc "size" (vint_of n) | None -> ());
  (match plan.bp_type with Some t -> setp desc "type" (Str t) | None -> ());
  desc

let spec_to_value (sp : spec) : value =
  let out = jo [
    ("base", Str sp.sp_base); ("prefix", Str sp.sp_prefix); ("suffix", Str sp.sp_suffix);
    ("path", Str sp.sp_path); ("method", Str sp.sp_method);
    ("params", sp.sp_params); ("query", sp.sp_query); ("headers", sp.sp_headers);
    ("step", Str sp.sp_step); ("alias", sp.sp_alias) ] in
  if not (is_noval sp.sp_body) then setp out "body" sp.sp_body;
  (match sp.sp_plan with Some plan -> setp out "body" (describe_plan plan) | None -> ());
  if sp.sp_url <> "" then setp out "url" (Str sp.sp_url);
  out

let result_to_value (rt : result) : value =
  let out = jo [
    ("ok", Bool rt.rt_ok); ("status", vint_of rt.rt_status);
    ("statusText", Str rt.rt_status_text); ("headers", rt.rt_headers) ] in
  if not (is_noval rt.rt_body) then setp out "body" rt.rt_body;
  (match rt.rt_text with Str _ -> setp out "text" rt.rt_text | _ -> ());
  (match rt.rt_err with Some e -> setp out "err" (jo [("message", Str e.err_msg)]) | None -> ());
  if not (is_noval rt.rt_resdata) then setp out "resdata" rt.rt_resdata;
  if not (is_noval rt.rt_resmatch) then setp out "resmatch" rt.rt_resmatch;
  if not (is_noval rt.rt_paging) then setp out "paging" rt.rt_paging;
  out

let err_to_value (e : sdk_error) : value =
  jo [("code", Str e.err_code); ("message", Str e.err_msg)]

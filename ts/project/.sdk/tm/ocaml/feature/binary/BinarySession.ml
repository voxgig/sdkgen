(* ProjectName SDK binary feature, upload sessions: send() is a loop over the
 * session entity's own operations, reading the offset and appending from it
 * in chunks, each one run of the pipeline; the dialect's plugin says what
 * goes on the wire. It names no plugin module and opens no file. *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers

let chunk_default = 8388608
let attempts_default = 5
let progress_interval = 100.

(* The least a server may hold an append to while more than that is left. *)
let append_floor = 1024

let plugin_name (dialect : string) : string =
  match dialect with "tus" -> "session-tus" | "ietf" -> "session-rufh" | _ -> "session"

(* A session run's dialect headers out, and its answer's headers back. *)
type wire = {
  w_dialect : string;
  w_phase : string;
  w_headers : (string * string) list;
  mutable w_answer : (string * string) list;
}

(* What the driver needs of the feature, as plain functions. `ev_run` is one
 * run of an entity operation by name, its body sources passed beside the
 * data, the wire on its transfer record, under the call's control. *)
type env = {
  ev_options : unit -> value;
  ev_plugin : string -> session_plugin option;
  ev_denied : unit -> exn;
  ev_run : entity_obj -> string -> (string * binary_source) list -> wire -> int option -> value -> unit;
}

let error code msg = Sdk_error_exc (mk_error code msg)

let with_status code msg status =
  let e = mk_error code msg in
  e.err_result <- jo [("status", vint_of status)];
  Sdk_error_exc e

let gone status =
  with_status "binary_session_expired"
    ("The upload session is gone (HTTP " ^ string_of_int status ^
     "): it expired or was abandoned; open a new one.") status

let conflict why = with_status "binary_session_conflict" ("The session " ^ why ^ ".") 409

let unfit () = conflict "answered an offset or a length that does not fit a safe integer"

let spent () =
  error "binary_source_spent"
    ("A stream source is read once: an append that failed after its bytes left cannot be " ^
     "sent again. Send a source that can be read again (bytes or a file) to resume.")

let status_of (e : sdk_error) : int =
  match getp e.err_result "status" with Num n -> int_of_float n | _ -> -1

let whole_of (v : value) : int option =
  match v with
  | Num n when Float.is_integer n && 0. <= n && n < float_of_int max_int -> Some (int_of_float n)
  | _ -> None

let cancelled (ctrl : value) : bool =
  match getp ctrl "signal" with Func _ as f -> call_json f = Bool true | _ -> false

let header_list (headers : value) : (string * string) list =
  match headers with
  | Map _ ->
    List.map (fun k -> (String.lowercase_ascii k, match getp headers k with
        | Str s -> s | Noval | Null -> "" | v -> js_string v)) (keysof headers)
  | _ -> []

let state (ent : entity_obj) : session_state =
  match ent.e_sstate with
  | Some s -> s
  | None ->
    let s = { ss_location = None; ss_origin = None; ss_size = None; ss_offset = None;
              ss_sha256 = None; ss_resumed = false; ss_refused = None } in
    ent.e_sstate <- Some s;
    s

let def_of (ent : entity_obj) : session_def =
  match ent.e_session with
  | Some d -> d
  | None -> raise (error "binary_feature_inactive" ("Entity \"" ^ ent.e_name ^ "\" is not an upload session."))

(* The URL is on an origin the entity's operations go to: the client's base, or
 * a server that one of them declares. *)
let own_origin (ent : entity_obj) (url : string) : bool =
  let ctx = ent.e_entctx in
  let each key held = match getp held key with List r -> !r | _ -> [] in
  let ops = List.map snd (items_pairs (getp (getp (getp ctx.c_config "entity") ent.e_name) "op")) in
  let servers = List.concat_map (each "servers") (List.concat_map (each "points") ops) in
  let origins = List.map (fun server -> Str (fst (Sdk_origin.server_url ctx server))) servers in
  Sdk_origin.api_origin ~link:(jo [("origins", lst origins)]) ctx url

(* The API's own origin, or a host the hosts option names. *)
let reachable (ent : entity_obj) (own : bool) (url : url_parts) : bool =
  own
  || (let hosts = Sdk_runtime.transfer_hosts ent.e_entctx in
      List.mem url.u_hostname hosts || List.mem url.u_host hosts)

(* ---- the source, read from an offset ---- *)

(* A running SHA-256 of a source's bytes from its start: `base` holds the
 * bytes the server has acknowledged, `run` those read in order beyond them. *)
type prefix = {
  mutable p_base : Sdk_sha2.sha256_state;
  mutable p_run : Sdk_sha2.sha256_state;
  mutable p_at : int;
  mutable p_run_at : int;
}

(* A stream is read once, by every slice in turn: `c_pending` holds what a
 * slice read past its end, for the next. *)
type cursor = {
  c_source : binary_source;
  mutable c_reader : (unit -> string option) option;
  mutable c_pending : string;
  mutable c_at : int;
  mutable c_failed : bool;
  mutable c_prefix : prefix option;
}

let open_at (c : cursor) = if c.c_source.bs_replayable then c.c_source.bs_open_at else None

let new_prefix () =
  let h = Sdk_sha2.sha256_start () in
  { p_base = h; p_run = Sdk_sha2.sha256_copy h; p_at = 0; p_run_at = 0 }

let feed (p : prefix) (at : int) (chunk : string) : unit =
  let n = String.length chunk in
  if at <= p.p_run_at && p.p_run_at < at + n then begin
    Sdk_sha2.sha256_update p.p_run (String.sub chunk (p.p_run_at - at) (at + n - p.p_run_at));
    p.p_run_at <- at + n
  end

(* The digest moves to a stated offset; false when the bytes up to it cannot
 * be read again. The hash state is copied, never finished in place. *)
let settle (p : prefix) (c : cursor) (offset : int) : bool =
  let reached =
    offset = p.p_run_at
    || (match open_at c with
        | None -> false
        | Some reopen ->
          let from = if offset < p.p_at then 0 else p.p_at in
          p.p_run <- (if 0 = from then Sdk_sha2.sha256_start () else Sdk_sha2.sha256_copy p.p_base);
          p.p_run_at <- from;
          let (next, close) = reopen from in
          Fun.protect ~finally:close (fun () ->
              let rec go () =
                if p.p_run_at < offset then
                  match next () with
                  | None -> ()
                  | Some chunk ->
                    let part = String.sub chunk 0 (min (String.length chunk) (offset - p.p_run_at)) in
                    Sdk_sha2.sha256_update p.p_run part;
                    p.p_run_at <- p.p_run_at + String.length part;
                    go () in
              go ());
          offset = p.p_run_at) in
  if reached then begin
    p.p_base <- Sdk_sha2.sha256_copy p.p_run;
    p.p_at <- offset
  end;
  reached

let digest (p : prefix) : string = base64_encode (Sdk_sha2.sha256_value p.p_base)

let ended left =
  error "binary_source_refused"
    ("The source ended " ^ string_of_int left ^ " bytes before the size the session was given.")

(* One append's bytes, `length` from `start`, and the close of what it
 * opened. A read of nothing opens nothing. *)
let read (c : cursor) (start : int) (length : int) : (unit -> string option) * (unit -> unit) =
  let left = ref length in
  let record chunk =
    (match c.c_prefix with Some p -> feed p (start + length - !left) chunk | None -> ());
    left := !left - String.length chunk;
    Some chunk in
  match open_at c with
  | Some reopen ->
    let opened = ref None in
    let close () = match !opened with Some (_, cl) -> opened := None; cl () | None -> () in
    let rec next () =
      if !left <= 0 then (close (); None)
      else begin
        let (pull, _) = match !opened with
          | Some o -> o
          | None -> let o = reopen start in opened := Some o; o in
        match pull () with
        | None -> close (); raise (ended !left)
        | Some "" -> next ()
        | Some chunk ->
          record (if String.length chunk > !left then String.sub chunk 0 !left else chunk)
      end in
    (next, close)
  | None ->
    let checked = ref false in
    let rec next () =
      if !left <= 0 then None
      else begin
        if not !checked then begin
          checked := true;
          if c.c_reader = None then begin
            let pull = c.c_source.bs_open () in
            c.c_reader <- Some pull;
            (* A stream cannot seek: the bytes before the offset are read and dropped. *)
            let skip = ref start in
            while 0 < !skip do
              match pull () with
              | None -> raise (ended (length + !skip))
              | Some chunk when String.length chunk <= !skip -> skip := !skip - String.length chunk
              | Some chunk ->
                c.c_pending <- String.sub chunk !skip (String.length chunk - !skip);
                skip := 0
            done;
            c.c_at <- start
          end;
          if c.c_failed || start <> c.c_at then raise (spent ())
        end;
        let got =
          if c.c_pending <> "" then (let p = c.c_pending in c.c_pending <- ""; Some p)
          else match c.c_reader with Some pull -> pull () | None -> None in
        match got with
        | None -> raise (ended !left)
        | Some "" -> next ()
        | Some chunk ->
          let chunk =
            if String.length chunk > !left then begin
              c.c_pending <- String.sub chunk !left (String.length chunk - !left);
              String.sub chunk 0 !left
            end else chunk in
          c.c_at <- c.c_at + String.length chunk;
          record chunk
      end in
    (next, (fun () -> ()))

(* One append's share of a source. Its release closes only what the slice
 * opened, so a request that ends never lets the caller's stream go between
 * appends. *)
let slice (c : cursor) (start : int) (length : int) : binary_source =
  let current = ref (fun () -> ()) in
  { bs_kind = "slice"; bs_data = ""; bs_name = None; bs_type = c.c_source.bs_type;
    bs_size = Some length; bs_replayable = open_at c <> None;
    bs_spent = (fun () -> false);
    bs_open = (fun () ->
        !current ();
        let (next, close) = read c start length in
        current := close;
        next);
    bs_open_at = None;
    bs_release = (fun () -> !current ()) }

(* No append reads a source that declares no bytes: what it gives is seen here. *)
let check_empty (c : cursor) : unit =
  if c.c_source.bs_size = Some 0 then
    try ignore (c.c_source.bs_open () ())
    with raised -> raise (Sdk_error_exc (Sdk_binary.source_refusal raised))

(* The caller's source is let go: its reader dropped, its own release run. *)
let release (c : cursor) : unit =
  c.c_reader <- None;
  c.c_failed <- true;
  (try c.c_source.bs_release () with _ -> ())

(* ---- the runs ---- *)

type offset_read = {
  r_offset : int;
  r_size : int option;
  r_limit : int option;
  r_complete : bool option;
}

let complete_of (dialect : session_plugin) answer =
  match dialect.sp_complete_of with Some f -> f answer | None -> None

(* The last append's answer completes the upload unless it says
 * Upload-Complete: ?0; one that states the whole size without the field
 * counts as complete. *)
let last_confirms (signals : bool) (confirms : bool option) : bool =
  not signals || confirms <> Some false

let wire (dialect : session_plugin) phase headers =
  { w_dialect = dialect.sp_dialect; w_phase = phase; w_headers = headers; w_answer = [] }

let read_offset (env : env) (ent : entity_obj) (def : session_def) (dialect : session_plugin) ctrl
  : offset_read =
  let w = wire dialect "offset" (dialect.sp_offset_headers ()) in
  (try env.ev_run ent def.sd_offset [] w None ctrl
   with Sdk_error_exc e when (let s = status_of e in s = 404 || s = 410) -> raise (gone (status_of e)));
  let answer = w.w_answer in
  let record = ent.e_data_get () in
  let told = dialect.sp_offset_of answer and stated = dialect.sp_size_of answer in
  if told = Unfit_int || stated = Unfit_int then raise (unfit ());
  { r_offset = (match told with
        | Stated n -> n
        | _ -> Option.value (whole_of (getp record "offset")) ~default:0);
    r_size = (match stated with Stated n -> Some n | _ -> whole_of (getp record "size"));
    r_limit = (match dialect.sp_limit_of with Some f -> f answer | None -> None);
    r_complete = complete_of dialect answer }

let append (env : env) (ent : entity_obj) (def : session_def) (w : wire) (c : cursor)
    (offset : int) (length : int) ctrl : unit =
  env.ev_run ent def.sd_append [(Sdk_binary.raw_body_key, slice c offset length)] w (Some length) ctrl

(* A source that can be read from its start must begin with the bytes the
 * session already holds, as far as a digest of them was kept. *)
let verify (st : session_state) (c : cursor) (offset : int) : unit =
  let p = new_prefix () in
  c.c_prefix <- Some p;
  (match st.ss_sha256, st.ss_offset with
   | Some held, Some at when open_at c <> None ->
     if not (settle p c at) || held <> digest p then
       raise (error "binary_resume_invalid"
                ("The source is not the file the session holds: its first " ^ string_of_int at ^
                 " bytes differ."))
   | _ -> ());
  st.ss_offset <- Some offset;
  st.ss_sha256 <- (if settle p c offset then Some (digest p) else (c.c_prefix <- None; None))

let loop (env : env) (ent : entity_obj) (def : session_def) (dialect : session_plugin)
    (st : session_state) (c : cursor) (opts : value) (ctrl : value) : unit =
  (match st.ss_refused with
   | Some status ->
     raise (conflict ("ended with HTTP " ^ string_of_int status ^
                      " and takes no more bytes: open a new one"))
   | None -> ());
  let options = getp (env.ev_options ()) "session" in
  let attempts = Sdk_binary.numeric_option ~min:1 (getp options "attempts") attempts_default in
  let chunk = ref (Sdk_binary.numeric_option ~min:1 (getp opts "chunk")
                     (Sdk_binary.numeric_option ~min:1 (getp options "chunk") chunk_default)) in
  let signals = dialect.sp_complete_of <> None in

  let attempt = ref 1 in
  let last = ref neg_infinity in
  (* A report to the caller never changes the send it reports on. *)
  let report offset size final =
    match getp ctrl "progress" with
    | Func _ as progress ->
      let now = default_now_ms () in
      if final || now -. !last >= progress_interval then begin
        last := now;
        try
          ignore (call_vfn progress
                    (jo [("slot", Str ""); ("direction", Str "write"); ("count", vint_of offset);
                         ("total", vint_of size); ("attempt", vint_of !attempt);
                         ("restarted", Bool (1 < !attempt))]))
        with _ -> ()
      end
    | _ -> () in

  let first = read_offset env ent def dialect ctrl in
  let known = List.filter_map Fun.id
      [whole_of (getp opts "size"); c.c_source.bs_size; st.ss_size; first.r_size] in
  let size = match known with
    | n :: _ -> n
    | [] ->
      raise (error "binary_source_refused"
               "send() needs the size of what it sends: give a source that knows it, or the size option.") in
  if List.exists (( <> ) size) known then
    raise (if st.ss_resumed then
             error "binary_resume_invalid" "The source is not the file the session holds: their sizes differ."
           else
             error "binary_source_refused"
               "The source's size, the size option and the session's size do not agree.");
  if size < first.r_offset then raise (conflict "answered an offset past the size of the upload");
  (match first.r_limit with
   | Some limit ->
     if limit < append_floor && limit < size - first.r_offset then
       raise (conflict ("limits an append to " ^ string_of_int limit ^
                        " bytes, below the least this SDK sends (" ^ string_of_int append_floor ^ ")"));
     chunk := min !chunk limit
   | None -> ());
  st.ss_size <- Some size;

  verify st c first.r_offset;
  check_empty c;

  let offset = ref first.r_offset in
  let acked = ref !offset in
  let sent = ref !offset in
  let failures = ref 0 in
  let rewinds = ref 0 in
  let complete = ref false in

  (* The server's word completes an upload at its last byte, and refuses one before it. *)
  let judge said =
    if said = Some true && !offset < size then
      raise (conflict "marked the upload complete before its last byte");
    complete := !offset = size && (not signals || said = Some true) in
  (* An offset the server states: within what was sent and the size; one
   * behind what it acknowledged is a rewind, which no later success forgives. *)
  let stated told =
    if size < told || max !sent !acked < told then
      raise (conflict "answered an offset past the bytes sent or the size of the upload");
    if told < !acked then begin
      incr rewinds;
      if attempts <= !rewinds then
        raise (conflict ("moved its offset back behind bytes it had acknowledged, more often " ^
                         "than the attempts option allows"))
    end;
    acked := max !acked told;
    told in
  let settled at =
    offset := at;
    st.ss_offset <- Some at;
    st.ss_sha256 <- (match c.c_prefix with
        | Some p when settle p c at -> Some (digest p)
        | _ -> c.c_prefix <- None; None) in
  let reread () =
    let r = read_offset env ent def dialect ctrl in
    settled (stated r.r_offset);
    judge r.r_complete in
  let unconfirmed () = conflict "did not confirm the upload complete" in
  judge first.r_complete;

  let step () =
    let length = min !chunk (size - !offset) in
    let until = !offset + length in
    let final = until = size in
    sent := max !sent until;
    let w = wire dialect "append" (dialect.sp_append_headers !offset length final) in
    match append env ent def w c !offset length ctrl with
    | exception Sdk_error_exc e ->
      if e.err_code = "request_aborted" || cancelled ctrl then raise (Sdk_error_exc e);
      let status = status_of e in
      (* The upload is whole, and what it was for refused it: no append changes that. *)
      if 400 <= status && complete_of dialect w.w_answer = Some true then begin
        st.ss_refused <- Some status;
        raise (Sdk_error_exc e)
      end;
      if status = 404 || status = 410 then raise (gone status);
      if open_at c = None then begin
        c.c_failed <- true;
        raise (if e.err_code = "binary_source_spent" then Sdk_error_exc e else spent ())
      end;
      incr failures;
      incr attempt;
      if attempts <= !failures then raise (Sdk_error_exc e);
      reread ()
    | () ->
      let confirms = complete_of dialect w.w_answer in
      let moved = match dialect.sp_offset_of w.w_answer with
        | Unfit_int -> raise (unfit ())
        | Stated n -> Some n
        (* An answer that says only whether the upload is complete took the whole append. *)
        | Not_stated when not final && confirms <> None -> Some until
        | Not_stated ->
          if not (signals && final) then
            raise (conflict "answered an append without the offset it reached");
          if confirms = Some true then Some size
          else begin
            reread ();
            if not !complete then raise (unconfirmed ());
            None
          end in
      match moved with
      | None -> ()
      | Some m ->
        let was = !offset in
        settled (stated m);
        if confirms = Some true then judge confirms;
        if final && !offset = size then begin
          if last_confirms signals confirms then complete := true
          else begin
            reread ();
            if not !complete then raise (unconfirmed ())
          end;
          report !offset size false
        end
        else if !offset <= was then begin
          incr failures;
          incr attempt;
          if attempts <= !failures then
            raise (conflict "took no bytes of an append, more often than the attempts option allows")
        end
        else begin
          failures := 0;
          report !offset size false
        end in
  while not !complete do step () done;
  report !offset size true

(* ---- the entity surface ---- *)

let send (env : env) (ent : entity_obj) (src : binary_source) (opts : value) (ctrl : value) : entity_obj =
  let c = { c_source = src; c_reader = None; c_pending = ""; c_at = 0; c_failed = false; c_prefix = None } in
  Fun.protect ~finally:(fun () -> release c) (fun () ->
      let def = def_of ent in
      let dialect = match env.ev_plugin def.sd_dialect with
        | Some p -> p
        | None ->
          raise (error "binary_feature_inactive"
                   ("send() needs the binary feature's " ^ plugin_name def.sd_dialect ^
                    " plugin, which this SDK does not have active.")) in
      if getp (env.ev_options ()) "write" = Bool false then raise (env.ev_denied ());
      let st = state ent in
      (match st.ss_location with
       | None -> ()
       | Some l ->
         let at = Sdk_origin.origin_of l in
         (match parse_url l with
          | Some u when reachable ent (at <> "" && st.ss_origin = Some at) u -> ()
          | _ ->
            raise (error "binary_redirect_refused"
                     ("The upload session is on another origin, which no append reaches unless the " ^
                      "binary feature's hosts option names it."))));
      loop env ent def dialect st c opts ctrl;
      ent)

let capability (ctx : ctx) (url : string option) (mtch : value) : unit =
  let add = (cu ctx).u_clean_add ctx in
  (match url, Option.bind url parse_url with
   | Some u, Some p -> List.iter add (Sdk_runtime.capability_forms ctx u p)
   | _ -> ());
  List.iter (fun k -> match getp mtch k with Str s -> add s | _ -> ()) (keysof mtch)

let token (ent : entity_obj) : session_token =
  let def = def_of ent in
  let st = state ent in
  let record = ent.e_data_get () in
  let mtch = empty_map () in
  (match getp record "id" with Noval | Null -> () | id -> setp mtch "id" id);
  (* session_token_of_value takes no list and no map in a token's match. *)
  List.iter (fun (k, v) -> match v with List _ | Map _ -> () | v -> setp mtch k v)
    (items_pairs (ent.e_match_get ()));
  let t = { sk_entity = ent.e_name; sk_dialect = def.sd_dialect; sk_match = Sdk_binary.match_pairs mtch;
            sk_offset = Option.value st.ss_offset ~default:0;
            sk_size = (match st.ss_size with Some n -> Some n | None -> whole_of (getp record "size"));
            sk_url = st.ss_location;
            sk_sha256 = (match st.ss_offset with Some _ -> st.ss_sha256 | None -> None);
            sk_refused = st.ss_refused } in
  capability ent.e_entctx t.sk_url mtch;
  t

let sha256_form (s : string) : bool =
  let b64 c = (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c = '+' || c = '/' in
  String.length s = 44 && s.[43] = '=' && String.for_all b64 (String.sub s 0 43)

let resume (ent : entity_obj) (t : session_token) : entity_obj =
  let def = def_of ent in
  let invalid why = error "binary_resume_invalid" ("The resume token " ^ why ^ ".") in
  if t.sk_entity <> ent.e_name || t.sk_dialect <> def.sd_dialect then
    raise (invalid "is for another entity or dialect");
  if t.sk_offset < 0 || (match t.sk_size with Some n -> n < 0 | None -> false) then
    raise (invalid "holds no whole offset and size");
  (match t.sk_size with
   | Some n when n < t.sk_offset -> raise (invalid "holds an offset past its size")
   | _ -> ());
  (match t.sk_sha256 with
   | Some d when not (sha256_form d) -> raise (invalid "holds a digest that is not a SHA-256 value")
   | _ -> ());
  if t.sk_refused <> None then raise (invalid "is of an upload that was refused: open a new one");
  (match t.sk_url with
   | None -> ()
   | Some u ->
     match parse_url u with
     | Some p when p.u_scheme = "http" || p.u_scheme = "https" ->
       if String.contains p.u_host '@' then
         raise (invalid "holds a session URL with credentials in it");
       if not (reachable ent (own_origin ent u) p) then
         raise (invalid "holds a session URL on an origin this client does not reach")
     | _ -> raise (invalid "holds a session URL that is not http or https"));
  let mtch = jo (List.map (fun (k, v) -> (k, Str v)) t.sk_match) in
  capability ent.e_entctx t.sk_url mtch;
  let next = ent.e_make () in
  next.e_match_set (clone mtch);
  next.e_data_set (clone mtch);
  let st = state next in
  st.ss_offset <- Some t.sk_offset;
  st.ss_size <- t.sk_size;
  st.ss_sha256 <- t.sk_sha256;
  st.ss_location <- t.sk_url;
  st.ss_origin <- Option.map Sdk_origin.origin_of t.sk_url;
  st.ss_resumed <- true;
  next

(* A create of a session entity says where the session is. *)
let created (ctx : ctx) : unit =
  match ctx.c_entity, ctx.c_result, ctx.c_spec with
  | Some ent, Some result, Some spec
    when ctx.c_op.op_name = "create" && ent.e_session <> None && result.rt_ok ->
    (match parse_url spec.sp_url with
     | Some from ->
       let st = state ent in
       st.ss_origin <- Some (Sdk_origin.origin_of spec.sp_url);
       (match Sdk_binary.header_value result.rt_headers "location" with
        | "" -> ()
        | loc ->
          let url = resolve_url from loc in
          match parse_url url with
          | Some at ->
            st.ss_location <- Some url;
            (* The session keeps this URL, so its mask outlives the call that met it. *)
            if Sdk_runtime.cross_origin from at then capability ctx (Some url) (empty_map ())
          | None -> ())
     | None -> ())
  | _ -> ()

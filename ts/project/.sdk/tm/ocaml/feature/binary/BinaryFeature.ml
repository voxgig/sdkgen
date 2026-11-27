(* ProjectName SDK binary feature: an entity's bytes moved through its binary
 * handle, as one run of the entity's own operation each. Ranges,
 * conditional requests, verified downloads into memory or a plugin's sink,
 * uploads from any source, progress and cancellation. The plugins arrive as
 * Sdk_config lists them; this module names none of their modules. *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers

let digests = ["sha-512"; "sha-256"]

(* Sys.time is the clock the standard library has without unix; it paces
 * progress calls, nothing else. *)
let progress_interval = 0.1

let refuse (code : string) (msg : string) = raise (Sdk_error_exc (mk_error code msg))

let header (headers : value) (name : string) : string = Sdk_binary.header_value headers name

(* ---- names, digests, types, ranges ---- *)

let utf8_cut (s : string) (max : int) : string =
  if String.length s <= max then s
  else begin
    let n = ref max in
    while !n > 0 && Char.code s.[!n] land 0xC0 = 0x80 do decr n done;
    String.sub s 0 !n
  end

(* The name a server gives a file, made safe to join to a directory: its base
 * name, without control or reserved characters, never `.` or `..`. *)
let safe_name (name : string option) : string option =
  match name with
  | None -> None
  | Some n ->
    let cut = match String.rindex_opt n '/', String.rindex_opt n '\\' with
      | Some a, Some b -> max a b + 1
      | Some a, None | None, Some a -> a + 1
      | None, None -> 0 in
    let base = String.sub n cut (String.length n - cut) in
    let b = Buffer.create (String.length base) in
    String.iter (fun c ->
        if Char.code c >= 0x20 && Char.code c <> 0x7f && not (String.contains ":*?\"<>|" c)
        then Buffer.add_char b c) base;
    let kept = Buffer.contents b in
    let stop = ref (String.length kept) in
    while !stop > 0 && (kept.[!stop - 1] = '.' || kept.[!stop - 1] = ' ') do decr stop done;
    let kept = String.sub kept 0 !stop in
    if String.trim (String.concat "" (String.split_on_char '.' kept)) = "" then None
    else begin
      let stem = String.lowercase_ascii (List.hd (String.split_on_char '.' kept)) in
      let reserved = List.mem stem ["con"; "prn"; "aux"; "nul"]
                     || (String.length stem = 4 && (String.sub stem 0 3 = "com" || String.sub stem 0 3 = "lpt")
                         && stem.[3] >= '0' && stem.[3] <= '9') in
      Some (utf8_cut (if reserved then "_" ^ kept else kept) 255)
    end

let percent_decode (s : string) : string option =
  let b = Buffer.create (String.length s) in
  let n = String.length s in
  let rec go i =
    if i >= n then Some (Buffer.contents b)
    else if s.[i] = '%' then
      (if i + 2 < n then
         match int_of_string_opt ("0x" ^ String.sub s (i + 1) 2) with
         | Some c -> Buffer.add_char b (Char.chr c); go (i + 3)
         | None -> None
       else None)
    else (Buffer.add_char b s.[i]; go (i + 1)) in
  go 0

let find_ci (hay : string) (needle : string) : int option =
  let h = String.lowercase_ascii hay and n = String.length needle in
  let rec go i =
    if i + n > String.length h then None
    else if String.sub h i n = needle then Some i else go (i + 1) in
  go 0

(* RFC 6266: an extended `filename*` wins over a plain `filename`. *)
let disposition_name (header : string) : string option =
  let after at = String.sub header at (String.length header - at) in
  let upto_semi s = match String.index_opt s ';' with Some i -> String.sub s 0 i | None -> s in
  let ext = match find_ci header "filename*" with
    | Some i ->
      let rest = after (i + 9) in
      (match String.index_opt rest '=' with
       | Some e ->
         let v = String.trim (upto_semi (String.sub rest (e + 1) (String.length rest - e - 1))) in
         (match String.index_opt v '\'' with
          | Some q1 ->
            (match String.index_from_opt v (q1 + 1) '\'' with
             | Some q2 -> Option.bind (percent_decode (String.sub v (q2 + 1) (String.length v - q2 - 1)))
                            (fun d -> safe_name (Some d))
             | None -> None)
          | None -> None)
       | None -> None)
    | None -> None in
  match ext with
  | Some _ -> ext
  | None ->
    let rec plain from =
      match find_ci (after from) "filename" with
      | None -> None
      | Some i ->
        let at = from + i + 8 in
        let rest = String.trim (after at) in
        if String.length rest > 0 && rest.[0] = '*' then plain (at + 1)
        else if String.length rest > 0 && rest.[0] = '=' then begin
          let v = String.trim (String.sub rest 1 (String.length rest - 1)) in
          if String.length v > 0 && v.[0] = '"' then begin
            let b = Buffer.create 32 in
            let rec q i =
              if i >= String.length v || v.[i] = '"' then ()
              else if v.[i] = '\\' && i + 1 < String.length v then (Buffer.add_char b v.[i + 1]; q (i + 2))
              else (Buffer.add_char b v.[i]; q (i + 1)) in
            q 1;
            safe_name (Some (Buffer.contents b))
          end
          else safe_name (Some (String.trim (upto_semi v)))
        end
        else plain at in
    plain 0

(* Digest fields: the strongest SHA-2 digest offered, if any. *)
let offered_digest (field : string) : (string * string) option =
  let found = List.filter_map (fun item ->
      let item = String.trim item in
      match String.index_opt item '=' with
      | Some i ->
        let name = String.lowercase_ascii (String.trim (String.sub item 0 i)) in
        let v = String.trim (String.sub item (i + 1) (String.length item - i - 1)) in
        let n = String.length v in
        if n >= 2 && v.[0] = ':' && v.[n - 1] = ':' then Some (name, String.sub v 1 (n - 2)) else None
      | None -> None) (String.split_on_char ',' field) in
  List.find_map (fun alg -> Option.map (fun v -> (alg, v)) (List.assoc_opt alg found)) digests

let essence (t : string) : string =
  String.lowercase_ascii (String.trim (List.hd (String.split_on_char ';' t)))

(* A declared type, or a `type/*` or `*/*` pattern, that the answered one is. *)
let declared_type (point : value) (answered : string) : bool =
  let res = getp point "response" in
  let alts = match getp res "alternatives" with
    | List r -> List.map (fun a -> get_str_d a "media" "") !r
    | _ -> [] in
  let declared = List.filter (( <> ) "") (List.map essence (get_str_d res "media" "" :: alts)) in
  answered <> "" && List.exists (fun m ->
      m = answered || m = "*/*"
      || (String.length m > 2 && String.sub m (String.length m - 2) 2 = "/*"
          && String.length answered >= String.length m - 1
          && String.sub answered 0 (String.length m - 1) = String.sub m 0 (String.length m - 1)))
    declared

let int_of (v : value) : int option =
  match v with Num n when Float.is_integer n -> Some (int_of_float n) | _ -> None

let range_header (range : value) : string =
  match int_of (getp range "last") with
  | Some last -> "bytes=-" ^ string_of_int last
  | None ->
    let start = Option.value (int_of (getp range "start")) ~default:0 in
    let length = Option.value (int_of (getp range "length")) ~default:1 in
    "bytes=" ^ string_of_int start ^ "-" ^ string_of_int (start + length - 1)

let valid_range (range : value) : bool =
  let whole k min = match int_of (getp range k) with Some n -> n >= min | None -> false in
  let absent k = is_nullish (getp range k) in
  match range with
  | Map _ -> (whole "last" 1 && absent "start" && absent "length")
             || (whole "start" 0 && whole "length" 1 && absent "last")
  | _ -> false

(* "bytes a-b/t", t possibly `*`. *)
let content_range (h : string) : (int * int * int option) option =
  let h = String.trim h in
  if String.length h < 6 || String.lowercase_ascii (String.sub h 0 5) <> "bytes" then None
  else
    let rest = String.trim (String.sub h 5 (String.length h - 5)) in
    match String.split_on_char '/' rest with
    | [span; total] ->
      (match String.split_on_char '-' span with
       | [a; b] ->
         (match int_of_string_opt a, int_of_string_opt b with
          | Some a, Some b ->
            if total = "*" then Some (a, b, None)
            else Option.map (fun t -> (a, b, Some t)) (int_of_string_opt total)
          | _ -> None)
       | _ -> None)
    | _ -> None

let digits (s : string) : bool = s <> "" && String.for_all (fun c -> c >= '0' && c <= '9') s

(* ---- the transfer ---- *)

type mode = Memory | Sink | Defer

(* The feature's own view of a transfer, beside the transfer map the
 * pipeline carries in the control. *)
type xfer = {
  x_map : value;
  x_call : binary_call;
  x_mode : mode;
  x_sink : (ctx -> xfer -> sink_ops) option;
  x_ctrl : value;
  mutable x_info : transfer_info option;
  mutable x_chunks : (unit -> string option) option;
}

let new_info (status : int) : transfer_info =
  { ti_status = status; ti_name = None; ti_size = None; ti_type = None; ti_etag = None;
    ti_digest = None; ti_range = None }

let copy_info (i : transfer_info) : transfer_info = { i with ti_status = i.ti_status }

let num (v : value) : int = match v with Num n -> int_of_float n | _ -> 0

let opt_str (opts : value) (key : string) : string option =
  match getp opts key with Str s -> Some s | _ -> None

let cancelled (ctrl : value) : bool =
  match getp ctrl "signal" with Func _ as f -> call_json f = Bool true | _ -> false

let make ?(plugins : binary_plugin list = []) () : feature =
  let f = { f_name = "binary"; f_version = "0.1.0"; f_active = true; f_options = Noval;
            f_init = (fun _ _ -> ()); f_hook = (fun _ _ -> ()) } in
  let options = ref (empty_map ()) in
  let stream_p = List.find_map (function Stream_plugin p -> Some p | _ -> None) plugins in
  let fs_p = List.find_map (function Fs_plugin p -> Some p | _ -> None) plugins in
  let digest_p = List.find_map (function Digest_plugin p -> Some p | _ -> None) plugins in

  (* Transfers in flight and the last info per entity and slot, guarded as
   * the clean registry is: a client may run requests on several threads, and
   * the stdlib this SDK links has no mutex without the threads library. *)
  let lock = Atomic.make false in
  let guarded fn =
    while not (Atomic.compare_and_set lock false true) do () done;
    Fun.protect ~finally:(fun () -> Atomic.set lock false) fn in
  let flight : xfer list ref = ref [] in
  let infos : (entity_obj * (string * transfer_info) list) list ref = ref [] in

  let flag key dflt = match getp !options key with Bool b -> b | _ -> dflt in

  let denied way =
    mk_error "binary_denied"
      ("This SDK's binary feature is set not to " ^
       (if way = "read" then "download" else "upload") ^ " bytes (option " ^ way ^ ": false).") in

  let allowed (call : binary_call) =
    if not (flag call.bc_direction true) then raise (Sdk_error_exc (denied call.bc_direction)) in

  let need plugin name what =
    match plugin with
    | Some p -> p
    | None -> refuse "binary_feature_inactive"
                (what ^ " needs the binary feature's " ^ name ^
                 " plugin, which this SDK does not have active.") in

  let record (x : xfer) =
    match x.x_info with
    | None -> ()
    | Some info ->
      let ent = x.x_call.bc_entity in
      guarded (fun () ->
          let slots = Option.value (List.assq_opt ent !infos) ~default:[] in
          let slots = (x.x_call.bc_slot, info) :: List.remove_assoc x.x_call.bc_slot slots in
          infos := (ent, slots) :: List.filter (fun (e, _) -> e != ent) !infos) in

  let tick_of (tmap : value) (ctrl : value) =
    let last = ref neg_infinity in
    fun final ->
      match getp ctrl "progress" with
      | Func _ as progress ->
        let now = Sys.time () in
        if final || now -. !last >= progress_interval then begin
          last := now;
          let attempt = num (getp tmap "attempt") in
          ignore (call_vfn progress
                    (jo [("slot", getp tmap "slot"); ("direction", getp tmap "direction");
                         ("count", vint_of (num (getp tmap "count")));
                         ("total", getp tmap "total");
                         ("attempt", vint_of attempt); ("restarted", Bool (attempt > 1))]))
        end
      | _ -> () in

  let transfer (call : binary_call) (opts : value) (ctrl : value) mode sink : xfer =
    let tmap = jo [("slot", Str call.bc_slot); ("direction", Str call.bc_direction);
                   ("count", vint_of 0); ("attempt", vint_of 0)] in
    List.iter (fun key -> match getp opts key with Str s -> setp tmap key (Str s) | _ -> ())
      ["ifMatch"; "ifNoneMatch"];
    let tick = tick_of tmap ctrl in
    setp tmap "tick" (Func (fun _ v _ _ -> tick (v = Bool true); Noval));
    { x_map = tmap; x_call = call; x_mode = mode; x_sink = sink; x_ctrl = ctrl;
      x_info = None; x_chunks = None } in

  let with_transfer (ctrl : value) (tmap : value) : value =
    let out = empty_map () in
    (match ctrl with Map _ -> List.iter (fun k -> setp out k (getp ctrl k)) (keysof ctrl) | _ -> ());
    setp out "transfer" tmap;
    out in

  let run (x : xfer) (fn : unit -> unit) =
    guarded (fun () -> flight := x :: !flight);
    Fun.protect ~finally:(fun () -> guarded (fun () -> flight := List.filter (( != ) x) !flight)) fn in

  let finish (x : xfer) =
    (match getp x.x_map "tick" with Func _ as t -> ignore (call_vfn t (Bool true)) | _ -> ());
    record x in

  (* ---- the checks a download answer must pass, in order ---- *)

  let expect ctx (response : response) (x : xfer) =
    let headers = response.rs_headers in
    let status = response.rs_status in
    let info = new_info status in
    setp x.x_map "status" (vint_of status);
    x.x_info <- Some info;

    let encoding = essence (header headers "content-encoding") in
    let encoded = encoding <> "" && encoding <> "identity" in
    if encoded && flag "identity" true then
      refuse "binary_type_unexpected"
        ("The server answered a file compressed (content-encoding " ^ encoding ^
         "), which a file transfer never decodes.");

    let ctype = essence (header headers "content-type") in
    if not (declared_type ctx.c_point ctype) then
      refuse "binary_type_unexpected"
        ("The server answered " ^ (if ctype = "" then "no media type" else ctype) ^
         " where the operation declares " ^ essence (get_str_d (getp ctx.c_point "response") "media" "") ^ ".");
    info.ti_type <- Some ctype;

    (match header headers "etag" with "" -> () | e -> info.ti_etag <- Some e);
    info.ti_name <- disposition_name (header headers "content-disposition");

    let clen = String.trim (header headers "content-length") in
    let declared = if digits clen && not encoded then int_of_string_opt clen else None in
    let range = getp x.x_map "range" in
    let length =
      if status = 206 then begin
        let asked = match content_range (header headers "content-range"), range with
          | Some (a, b, total), (Map _ as r) ->
            (match int_of (getp r "last") with
             | Some last ->
               (match total with
                | None -> b - a + 1 <= last
                | Some t -> b = t - 1 && b - a + 1 = min last t)
             | None ->
               let start = Option.value (int_of (getp r "start")) ~default:(-1) in
               let len = Option.value (int_of (getp r "length")) ~default:0 in
               a = start && a <= b && (b = start + len - 1
                                       || (match total with Some t -> b = t - 1 && b < start + len - 1 | None -> false)))
          | _ -> false in
        if not asked then
          refuse "binary_truncated"
            (match range with
             | Map _ -> "The server answered a range other than the one asked for (" ^
                        String.sub (range_header range) 6 (String.length (range_header range) - 6) ^ ")."
             | _ -> "The server answered part of a file where the whole was asked for.");
        match content_range (header headers "content-range") with
        | Some (a, b, total) ->
          info.ti_range <- Some (a, b, total);
          (match total with Some t -> info.ti_size <- Some t | None -> ());
          Some (b - a + 1)
        | None -> None
      end
      else begin
        (match range with
         | Map _ when getp x.x_map "acceptWhole" <> Bool true ->
           refuse "binary_range_ignored"
             "The server answered the whole file where a range was asked for; pass acceptWhole: true to take it."
         | _ -> ());
        info.ti_size <- declared;
        declared
      end in
    (match length with Some n -> setp x.x_map "total" (vint_of n) | None -> ());

    let memory = x.x_mode = Memory in
    let max_buffer = match getp ctx.c_options "maxBuffer" with
      | Num n -> int_of_float n
      | _ -> (match getp (Sdk_schema.opt_spec_value ()) "maxBuffer" with Num n -> int_of_float n | _ -> 16777216) in
    (match length with
     | Some n when memory && n > max_buffer ->
       refuse "binary_too_large"
         ("response: body of " ^ string_of_int n ^ " bytes exceeds maxBuffer (" ^
          string_of_int max_buffer ^ " bytes)")
     | _ -> ());

    let repr = if status = 206 then "" else header headers "repr-digest" in
    let digest = match offered_digest (header headers "content-digest") with
      | Some d -> Some d
      | None -> if repr = "" then None else offered_digest repr in
    let require = flag "requireDigest" false in
    (match digest with
     | None when require ->
       refuse "binary_digest_required"
         "The server offered no SHA-256 or SHA-512 digest, and this SDK requires one (option requireDigest)."
     | Some _ when require && Option.is_none digest_p ->
       refuse "binary_feature_inactive"
         "A digest cannot be verified without the binary feature's digest plugin, which this SDK does not have active."
     | Some (alg, _) -> info.ti_digest <- Some (alg, false)
     | None -> ());

    let max_bytes = match getp !options "maxBytes" with Num n -> int_of_float n | _ -> 1073741824 in
    let cap = if memory then Some (max_buffer, "maxBuffer")
      else if length = None then Some (max_bytes, "maxBytes") else None in
    (length, cap, (match digest_p with Some p -> Option.map (fun d -> (p, d)) digest | None -> None)) in

  let body_chunks (response : response) : unit -> string option =
    let pull f () = match call_vfn f Noval with Str s -> Some s | Noval | Null -> None | v -> Some (Sdk_binary.item_text v) in
    match response.rs_stream with
    | Func _ as f -> pull f
    | _ ->
      let queue = ref (match response.rs_body with
          | Noval | Null -> []
          | List r -> List.map (function Str s -> s | v -> Sdk_binary.item_text v) !r
          | Str s -> [s]
          | v -> [Sdk_binary.item_text v]) in
      fun () -> match !queue with [] -> None | c :: rest -> queue := rest; Some c in

  let cancel_body (response : response) =
    match response.rs_cancel with Func _ as f -> (try ignore (call_vfn f Noval) with _ -> ()) | _ -> () in

  (* The body's chunks, counted and hashed as they pass; the last read fails
   * when the count or the digest is not what the answer declared. *)
  let verified ctx (response : response) (x : xfer) (length, cap, digest) : unit -> string option =
    let hasher = Option.map (fun ((p : digest_plugin), (alg, _)) -> p.dg_hasher alg) digest in
    setp x.x_map "attempt" (vint_of (num (getp x.x_map "attempt") + 1));
    setp x.x_map "count" (vint_of 0);
    let next = body_chunks response in
    let ended = ref false in
    let rec read () =
      if !ended then None
      else begin
        if cancelled x.x_ctrl then begin
          cancel_body response;
          refuse "request_aborted" "The file transfer was cancelled."
        end;
        match next () with
        | Some "" -> read ()
        | Some chunk ->
          let count = num (getp x.x_map "count") + String.length chunk in
          setp x.x_map "count" (vint_of count);
          (match length with
           | Some n when n < count ->
             refuse "binary_truncated" ("The server sent more than the " ^ string_of_int n ^ " bytes it declared.")
           | _ -> ());
          (match cap with
           | Some (c, what) when c < count ->
             refuse "binary_too_large"
               ("response: body is longer than " ^ what ^ " (" ^ string_of_int c ^ " bytes)")
           | _ -> ());
          (match hasher with Some h -> h.hs_update chunk | None -> ());
          (match getp x.x_map "tick" with Func _ as t -> ignore (call_vfn t Noval) | _ -> ());
          Some chunk
        | None ->
          ended := true;
          let count = num (getp x.x_map "count") in
          (match length with
           | Some n when count <> n ->
             refuse "binary_truncated"
               ("The server sent " ^ string_of_int count ^ " of the " ^ string_of_int n ^ " bytes it declared.")
           | _ -> ());
          (match hasher, digest, x.x_info with
           | Some h, Some (_, (alg, value)), Some info ->
             if h.hs_digest () <> value then
               refuse "binary_digest_mismatch" ("The file does not match its " ^ alg ^ " digest.");
             info.ti_digest <- Some (alg, true)
           | _ -> ());
          None
      end in
    read in

  let receive ctx (x : xfer) =
    match ctx.c_response with
    | None -> ()
    | Some response ->
      let checks = (try expect ctx response x with e -> cancel_body response; raise e) in
      let chunks = verified ctx response x checks in
      match x.x_mode, x.x_sink with
      | Defer, _ | _, None -> x.x_chunks <- Some chunks
      | _, Some sink ->
        let out = (try sink ctx x with e -> cancel_body response; raise e) in
        (try
           let rec copy () = match chunks () with Some c -> out.so_write c; copy () | None -> () in
           copy ();
           out.so_commit ()
         with e -> (try out.so_abort () with _ -> ()); cancel_body response; raise e) in

  (* A plain operation that moves bytes is held to the switches too; a
   * transfer of this feature's also gets its headers. *)
  let pre_request ctx =
    let point = ctx.c_point in
    let tmap = ctx.c_ctrl.ctrl_transfer in
    let res = getp point "response" and body = getp point "body" in
    let way =
      if getp res "kind" = Str "raw" && getp res "binary" = Bool true
         && (match tmap with Map _ -> true | _ -> false) then Some "read"
      else if (getp body "kind" = Str "raw" && getp body "binary" = Bool true)
           || (match ctx.c_sources with Some (_ :: _) -> true | _ -> false) then Some "write"
      else None in
    match way with
    | Some w when not (flag w true) -> Hashtbl.replace ctx.c_out "request" (OErr (denied w))
    | _ ->
      match List.find_opt (fun x -> x.x_map == tmap) (guarded (fun () -> !flight)), ctx.c_spec with
      | Some x, Some sp ->
        let headers = sp.sp_headers in
        let set name v =
          List.iter (fun k -> if String.lowercase_ascii k = name then ignore (delprop headers (Str k)))
            (keysof headers);
          setp headers name (Str v) in
        if x.x_call.bc_direction = "read" then begin
          (match getp tmap "range" with Map _ as r -> set "range" (range_header r) | _ -> ());
          if flag "identity" true then set "accept-encoding" "identity"
        end
        else (match getp tmap "reprDigest" with Str d -> set "repr-digest" d | _ -> ());
        (match getp tmap "ifMatch" with Str v -> set "if-match" v | _ -> ());
        (match getp tmap "ifNoneMatch" with Str v -> set "if-none-match" v | _ -> ());
        if x.x_call.bc_direction = "read" then
          setp tmap "receive" (Func (fun _ _ _ _ ->
              (try receive ctx x with Sdk_error_exc e -> raise (Body_error e));
              Noval))
      | _ -> () in

  (* What an upload's answer says of the stored version. *)
  let pre_done ctx =
    let tmap = ctx.c_ctrl.ctrl_transfer in
    match List.find_opt (fun x -> x.x_map == tmap) (guarded (fun () -> !flight)), ctx.c_result with
    | Some x, Some result when x.x_call.bc_direction = "write" ->
      let info = new_info result.rt_status in
      info.ti_size <- Some (num (getp tmap "count"));
      (match header result.rt_headers "etag" with "" -> () | e -> info.ti_etag <- Some e);
      setp tmap "status" (vint_of result.rt_status);
      x.x_info <- Some info
    | _ -> () in

  let read (call : binary_call) (opts : value) (ctrl : value) mode sink : xfer =
    allowed call;
    (match getp opts "range" with
     | Noval | Null -> ()
     | r when not (valid_range r) ->
       refuse "binary_range_invalid"
         "A range is { start, length } or { last }, in whole bytes, with length and last at least 1."
     | _ -> ());
    let x = transfer call opts ctrl mode sink in
    (match getp opts "range" with Map _ as r -> setp x.x_map "range" (clone r) | _ -> ());
    setp x.x_map "acceptWhole" (Bool (getp opts "acceptWhole" = Bool true));
    run x (fun () ->
        ignore (call.bc_entity.e_load call.bc_select (with_transfer ctrl x.x_map)));
    if mode <> Defer then finish x;
    x in

  let upload_digest (src : binary_source) (algorithm : string) : string =
    let p = need digest_p "digest" "put() with a digest" in
    if not (List.mem algorithm digests) then
      refuse "binary_source_refused" "A digest is sha-256 or sha-512.";
    if not src.bs_replayable then
      refuse "binary_source_refused"
        "A digest is sent only for a source that can be read twice: bytes or a file.";
    let h = p.dg_hasher algorithm in
    let next = src.bs_open () in
    let rec feed () = match next () with Some c -> h.hs_update c; feed () | None -> () in
    feed ();
    algorithm ^ "=:" ^ h.hs_digest () ^ ":" in

  let api = {
    ba_bytes = (fun call opts ctrl ->
        let sink _ (x : xfer) =
          let b = Buffer.create 4096 in
          { so_write = Buffer.add_string b;
            so_commit = (fun () -> setp x.x_map "bytes" (Str (Buffer.contents b)));
            so_abort = (fun () -> Buffer.clear b) } in
        let x = read call opts ctrl Memory (Some sink) in
        match getp x.x_map "bytes" with Str s -> s | _ -> "");

    ba_stream = (fun call opts ctrl ->
        ignore (need stream_p "stream" "stream()");
        let x = read call opts ctrl Defer None in
        record x;
        let taken = ref false in
        let chunks = Option.value x.x_chunks ~default:(fun () -> None) in
        { br_read = (fun () ->
              if !taken then None
              else match chunks () with
                | Some c -> Some c
                | None ->
                  taken := true;
                  (match getp x.x_map "tick" with Func _ as t -> ignore (call_vfn t (Bool true)) | _ -> ());
                  None);
          br_info = (fun () -> Option.map copy_info x.x_info);
          br_cancel = (fun () -> taken := true) });

    ba_pipe = (fun call target opts ctrl ->
        let p = need stream_p "stream" "pipe()" in
        let out = p.sm_sink target in
        ignore (read call opts ctrl Sink (Some (fun _ _ -> out)));
        call.bc_entity);

    ba_save = (fun call path opts ctrl ->
        let p = need fs_p "fs" "save()" in
        allowed call;
        let overwrite = getp opts "overwrite" = Bool true in
        let file = p.fp_target path overwrite in
        ignore (read call opts ctrl Sink (Some (fun _ _ -> p.fp_sink file overwrite)));
        call.bc_entity);

    ba_save_into = (fun call dir opts ctrl ->
        let p = need fs_p "fs" "saveInto()" in
        allowed call;
        let overwrite = getp opts "overwrite" = Bool true in
        let into = p.fp_directory dir in
        ignore (read call opts ctrl Sink (Some (fun _ (x : xfer) ->
            let given = match x.x_info with Some i -> i.ti_name | None -> None in
            let name = match given with Some n -> Some n | None -> safe_name (opt_str opts "name") in
            match name with
            | None ->
              refuse "binary_path_refused"
                "The server gave no usable file name, and saveInto() was given none in its name option."
            | Some n ->
              let file = p.fp_target (p.fp_inside into n) overwrite in
              p.fp_sink file overwrite)));
        call.bc_entity);

    ba_put = (fun call src opts ctrl ->
        allowed call;
        let x = transfer call opts ctrl Sink None in
        (match src.bs_size with Some n -> setp x.x_map "total" (vint_of n) | None -> ());
        (match opt_str opts "digest" with
         | Some alg -> setp x.x_map "reprDigest" (Str (upload_digest src alg))
         | None -> ());
        let ent = call.bc_entity in
        let op = match call.bc_op with
          | "create" -> ent.e_create | "patch" -> ent.e_patch | _ -> ent.e_update in
        run x (fun () ->
            ignore (op ~sources:[(Sdk_binary.raw_body_key, src)] call.bc_select (with_transfer ctrl x.x_map)));
        if num (getp x.x_map "attempt") = 0 then begin
          setp x.x_map "attempt" (vint_of 1);
          setp x.x_map "count" (vint_of (Option.value src.bs_size ~default:0))
        end;
        finish x;
        ent);

    ba_info = (fun ent slot ->
        guarded (fun () ->
            Option.bind (List.assq_opt ent !infos) (fun slots ->
                Option.map copy_info (List.assoc_opt slot slots))));

    ba_plugins = plugins;
  } in

  f.f_init <- (fun ctx opts ->
      options := (match to_map opts with Map _ as m -> m | _ -> empty_map ());
      f.f_active <- getp !options "active" = Bool true;
      if f.f_active then (cc ctx).cl_binary <- Some api);

  f.f_hook <- (fun name ctx ->
      if f.f_active then
        match name with
        | "PreRequest" -> pre_request ctx
        | "PreDone" -> pre_done ctx
        | _ -> ());
  f

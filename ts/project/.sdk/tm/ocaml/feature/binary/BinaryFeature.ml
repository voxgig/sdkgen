(* ProjectName SDK binary feature: an entity's bytes moved through its binary
 * handle, as one run of the entity's own operation each. Ranges,
 * conditional requests, verified downloads into memory or a plugin's sink,
 * uploads from any source, progress and cancellation. The plugins arrive as
 * Sdk_config lists them; this module names none of their modules. *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers

let digests = ["sha-512"; "sha-256"]

let progress_interval = 100.

let refuse (code : string) (msg : string) = raise (Sdk_error_exc (mk_error code msg))

let header (headers : value) (name : string) : string = Sdk_binary.header_value headers name

(* ---- names, digests, ranges ---- *)

(* Code points, strictly (None on invalid UTF-8) or with invalid bytes dropped. *)
let utf8_decode ?(strict = false) (s : string) : int list option =
  let n = String.length s in
  let byte i = Char.code s.[i] in
  let cont i = i < n && byte i land 0xc0 = 0x80 in
  let rec go i acc =
    if i >= n then Some (List.rev acc)
    else
      let b = byte i in
      let seq len lo =
        if List.for_all cont (List.init (len - 1) (fun k -> i + 1 + k)) then begin
          let cp = ref (b land (0xff lsr (len + 1))) in
          for k = 1 to len - 1 do cp := (!cp lsl 6) lor (byte (i + k) land 0x3f) done;
          if !cp < lo || !cp > 0x10ffff || (!cp >= 0xd800 && !cp <= 0xdfff) then None else Some !cp
        end else None in
      let step len lo = match seq len lo with
        | Some cp -> go (i + len) (cp :: acc)
        | None -> if strict then None else go (i + 1) acc in
      if b < 0x80 then go (i + 1) (b :: acc)
      else if b land 0xe0 = 0xc0 then step 2 0x80
      else if b land 0xf0 = 0xe0 then step 3 0x800
      else if b land 0xf8 = 0xf0 then step 4 0x10000
      else if strict then None else go (i + 1) acc in
  go 0 []

let utf8_encode (cps : int list) : string =
  let b = Buffer.create 16 in
  List.iter (fun cp -> Buffer.add_utf_8_uchar b (Uchar.of_int cp)) cps;
  Buffer.contents b

(* Unicode's format characters (category Cf). *)
let format_char (cp : int) : bool =
  List.exists (fun (lo, hi) -> lo <= cp && cp <= hi)
    [(0xad, 0xad); (0x600, 0x605); (0x61c, 0x61c); (0x6dd, 0x6dd); (0x70f, 0x70f);
     (0x890, 0x891); (0x8e2, 0x8e2); (0x180e, 0x180e); (0x200b, 0x200f); (0x202a, 0x202e);
     (0x2060, 0x2064); (0x2066, 0x206f); (0xfeff, 0xfeff); (0xfff9, 0xfffb); (0x110bd, 0x110bd);
     (0x110cd, 0x110cd); (0x13430, 0x1343f); (0x1bca0, 0x1bca3); (0x1d173, 0x1d17a);
     (0xe0001, 0xe0001); (0xe0020, 0xe007f)]

let space_char (cp : int) : bool =
  (cp >= 0x9 && cp <= 0xd) || cp = 0x20 || cp = 0xa0 || cp = 0x1680 || (cp >= 0x2000 && cp <= 0x200a)
  || cp = 0x2028 || cp = 0x2029 || cp = 0x202f || cp = 0x205f || cp = 0x3000 || cp = 0xfeff

(* Controls, line and paragraph separators, format characters, and the
 * characters a file system reserves. *)
let unsafe_char (cp : int) : bool =
  cp <= 0x1f || (cp >= 0x7f && cp <= 0x9f) || cp = 0x2028 || cp = 0x2029 || format_char cp
  || (cp < 0x80 && String.contains ":*?\"<>|" (Char.chr cp))

(* The name a server gives a file, made safe to join to a directory: its base
 * name, without control or reserved characters, never a dotfile, `.` or `..`. *)
let safe_name (name : string option) : string option =
  match name with
  | None -> None
  | Some n ->
    let cut = match String.rindex_opt n '/', String.rindex_opt n '\\' with
      | Some a, Some b -> max a b + 1
      | Some a, None | None, Some a -> a + 1
      | None, None -> 0 in
    let base = String.sub n cut (String.length n - cut) in
    let cps = List.filter (fun c -> not (unsafe_char c))
        (Option.value (utf8_decode base) ~default:[]) in
    let rec lead = function 46 :: rest -> lead rest | l -> l in
    let rec ending = function (46 | 32) :: rest -> ending rest | l -> l in
    let cps = List.rev (ending (List.rev (lead cps))) in
    if List.for_all (fun c -> c = 46 || space_char c) cps then None
    else begin
      let kept = utf8_encode cps in
      let stem = String.lowercase_ascii (List.hd (String.split_on_char '.' kept)) in
      let reserved = List.mem stem ["con"; "prn"; "aux"; "nul"]
                     || (String.length stem = 4 && (String.sub stem 0 3 = "com" || String.sub stem 0 3 = "lpt")
                         && stem.[3] >= '0' && stem.[3] <= '9') in
      Some (Sdk_binary.cut_utf8 (if reserved then "_" ^ kept else kept) 255)
    end

(* Each `%` with two hex digits; anything else is not an encoding. *)
let percent_decode (s : string) : string option =
  let b = Buffer.create (String.length s) in
  let n = String.length s in
  let hex c = match c with
    | '0' .. '9' -> Some (Char.code c - 48)
    | 'a' .. 'f' -> Some (Char.code c - 87)
    | 'A' .. 'F' -> Some (Char.code c - 55)
    | _ -> None in
  let rec go i =
    if i >= n then Some (Buffer.contents b)
    else if s.[i] = '%' then
      (if i + 2 < n then
         match hex s.[i + 1], hex s.[i + 2] with
         | Some h, Some l -> Buffer.add_char b (Char.chr (h * 16 + l)); go (i + 3)
         | _ -> None
       else None)
    else (Buffer.add_char b s.[i]; go (i + 1)) in
  go 0

(* The parameters after a Content-Disposition type, by lowercased name: each
 * value a token or a quoted string, so a quoted value never holds a
 * parameter. The first of a repeated name counts. *)
let disposition_params (h : string) : (string * string) list =
  let n = String.length h in
  let index_from at c = if at >= n then None else String.index_from_opt h at c in
  let params = ref [] in
  let rec loop at =
    match at with
    | None -> ()
    | Some at ->
      match index_from (at + 1) '=' with
      | None -> ()
      | Some eq ->
        (match index_from (at + 1) ';' with
         | Some semi when semi < eq -> loop (Some semi)
         | _ ->
           let name = String.lowercase_ascii (String.trim (String.sub h (at + 1) (eq - at - 1))) in
           let i = ref (eq + 1) in
           while !i < n && (h.[!i] = ' ' || h.[!i] = '\t') do incr i done;
           let value, next =
             if !i < n && h.[!i] = '"' then begin
               let b = Buffer.create 32 in
               incr i;
               while !i < n && h.[!i] <> '"' do
                 if h.[!i] = '\\' && !i + 1 < n then incr i;
                 Buffer.add_char b h.[!i];
                 incr i
               done;
               (Buffer.contents b, index_from !i ';')
             end else begin
               let next = index_from !i ';' in
               let stop = match next with Some j -> j | None -> n in
               (String.trim (String.sub h !i (stop - !i)), next)
             end in
           if not (List.mem_assoc name !params) then params := !params @ [(name, value)];
           loop next) in
  loop (String.index_opt h ';');
  !params

(* RFC 6266: an extended `filename*` wins over a plain `filename`. *)
let disposition_name (h : string) : string option =
  let params = disposition_params h in
  let ext = match List.assoc_opt "filename*" params with
    | Some v when String.length v >= 6 && String.lowercase_ascii (String.sub v 0 6) = "utf-8'" ->
      (match String.index_from_opt v 6 '\'' with
       | Some q ->
         (match percent_decode (String.sub v (q + 1) (String.length v - q - 1)) with
          | Some d when utf8_decode ~strict:true d <> None -> Some d
          | _ -> None)
       | None -> None)
    | _ -> None in
  match ext with
  | Some d -> safe_name (Some d)
  | None -> safe_name (List.assoc_opt "filename" params)

let base64_value (v : string) : bool =
  let n = String.length v in
  n >= 6 && v.[0] = ':' && v.[n - 1] = ':' &&
  (let inner = String.sub v 1 (n - 2) in
   let m = String.length inner in
   let b64 c = (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c = '+' || c = '/' in
   m mod 4 = 0 &&
   (let pad = if inner.[m - 1] = '=' then (if inner.[m - 2] = '=' then 2 else 1) else 0 in
    String.for_all b64 (String.sub inner 0 (m - pad))))

(* Digest fields: the strongest SHA-2 digest offered, if any. A value that
 * is not `:<base64>:` fails closed; the last of a repeated key counts. *)
let offered_digest (field : string) : offered option =
  let found = List.fold_left (fun acc item ->
      match String.index_opt item '=' with
      | Some i ->
        let name = String.lowercase_ascii (String.trim (String.sub item 0 i)) in
        let v = String.trim (String.sub item (i + 1) (String.length item - i - 1)) in
        if name <> "" && String.for_all (fun c -> (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c = '-') name
        then (name, v) :: List.remove_assoc name acc else acc
      | None -> acc) [] (String.split_on_char ',' field) in
  let offered = List.filter (fun alg -> List.mem_assoc alg found) digests in
  match List.find_opt (fun alg -> not (base64_value (List.assoc alg found))) offered with
  | Some bad -> Some (Invalid bad)
  | None ->
    (match offered with
     | alg :: _ -> let v = List.assoc alg found in Some (Offered (alg, String.sub v 1 (String.length v - 2)))
     | [] -> None)

let int_of (v : value) : int option =
  match v with
  | Num n when Float.is_integer n && Float.abs n <= float_of_int Sdk_binary.max_safe -> Some (int_of_float n)
  | _ -> None

let range_header (range : value) : string =
  match int_of (getp range "last") with
  | Some last -> "bytes=-" ^ string_of_int last
  | None ->
    let start = Option.value (int_of (getp range "start")) ~default:0 in
    let length = Option.value (int_of (getp range "length")) ~default:1 in
    "bytes=" ^ string_of_int start ^ "-" ^ string_of_int (start + length - 1)

let valid_range (range : value) : bool =
  let whole k min = match Sdk_binary.range_int range k with Some n -> n >= min | None -> false in
  let absent k = is_nullish (getp range k) in
  match range with
  | Map _ -> (whole "last" 1 && absent "start" && absent "length")
             || (whole "start" 0 && whole "length" 1 && absent "last"
                 && (match Sdk_binary.range_int range "start", Sdk_binary.range_int range "length" with
                     | Some st, Some len -> st <= Sdk_binary.max_safe - len + 1
                     | _ -> false))
  | _ -> false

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
  mutable x_release : unit -> unit;
  (* The token a save continues from, checked already. *)
  x_resume : resume_token option;
  (* An upload session's run: its dialect's headers, and its answer. *)
  x_session : BinarySession.wire option;
}

let new_info (status : int) : transfer_info =
  { ti_status = status; ti_name = None; ti_size = None; ti_type = None; ti_etag = None;
    ti_digest = None; ti_digest_reason = None; ti_range = None }

let copy_info (i : transfer_info) : transfer_info = { i with ti_status = i.ti_status }

let num (v : value) : int = match v with Num n -> int_of_float n | _ -> 0

let opt_str (opts : value) (key : string) : string option =
  match getp opts key with Str s -> Some s | _ -> None

let cancelled (ctrl : value) : bool =
  match getp ctrl "signal" with Func _ as f -> call_json f = Bool true | _ -> false

let max_buffer_default = 16777216
let max_bytes_default = 1073741824

(* An upload whose body went from memory counts its bytes as sent once the
 * answer arrives, before anything records the count. *)
let sent (tmap : value) =
  if num (getp tmap "attempt") = 0 then begin
    setp tmap "attempt" (vint_of 1);
    setp tmap "count" (match getp tmap "total" with Num _ as t -> t | _ -> vint_of 0)
  end

let cancel_body (response : response) = Sdk_binary.cancel_response response

(* A stream() completes its operation before it is read, so a failure while
 * it is read takes the operation's prefix here, as any other call's does. *)
let reported (op : string) (e : sdk_error) : sdk_error =
  let prefix = "ProjectNameSDK: " ^ op ^ ": " in
  if String.length e.err_msg >= String.length prefix
  && String.sub e.err_msg 0 (String.length prefix) = prefix then e
  else { e with err_msg = prefix ^ e.err_msg }

let make ?(plugins : binary_plugin list = []) () : feature =
  let f = { f_name = "binary"; f_version = "0.1.0"; f_active = true; f_options = Noval;
            f_init = (fun _ _ -> ()); f_hook = (fun _ _ -> ()) } in
  let options = ref (empty_map ()) in
  let stream_p = List.find_map (function Stream_plugin p -> Some p | _ -> None) plugins in
  let fs_p = List.find_map (function Fs_plugin p -> Some p | _ -> None) plugins in
  let digest_p = List.find_map (function Digest_plugin p -> Some p | _ -> None) plugins in
  let resume_p = List.find_map (function Resume_plugin p -> Some p | _ -> None) plugins in

  (* Transfers in flight and the last info per entity and slot, guarded as
   * the clean registry is: a client may run requests on several threads, and
   * the stdlib this SDK links has no mutex without the threads library. *)
  let lock = Atomic.make false in
  let guarded fn =
    while not (Atomic.compare_and_set lock false true) do () done;
    Fun.protect ~finally:(fun () -> Atomic.set lock false) fn in
  (* A transfer record is known by identity while its operation runs, and
   * dropped from this list when the operation returns. *)
  let flight : xfer list ref = ref [] in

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
          ent.e_info <- (x.x_call.bc_slot, info) :: List.remove_assoc x.x_call.bc_slot ent.e_info) in

  (* The token of a slot's last kept partial, dropped only by the call
   * whose partial it names. *)
  let keep_token (ent : entity_obj) slot (token : resume_token) =
    guarded (fun () -> ent.e_tokens <- (slot, token) :: List.remove_assoc slot ent.e_tokens) in
  let drop_token (ent : entity_obj) slot part =
    guarded (fun () ->
        match List.assoc_opt slot ent.e_tokens with
        | Some t when t.tk_part = part -> ent.e_tokens <- List.remove_assoc slot ent.e_tokens
        | _ -> ()) in

  (* A report to the caller never changes the transfer it reports on. *)
  let tick_of (tmap : value) (ctrl : value) =
    let last = ref neg_infinity in
    fun final ->
      match getp ctrl "progress" with
      | Func _ as progress ->
        let now = default_now_ms () in
        if final || now -. !last >= progress_interval then begin
          last := now;
          let attempt = num (getp tmap "attempt") in
          let restarted = match getp tmap "restarted" with Bool b -> b | _ -> attempt > 1 in
          try
            ignore (call_vfn progress
                      (jo [("slot", getp tmap "slot"); ("direction", getp tmap "direction");
                           ("count", vint_of (num (getp tmap "count")));
                           ("total", getp tmap "total");
                           ("attempt", vint_of attempt); ("restarted", Bool restarted)]))
          with _ -> ()
        end
      | _ -> () in

  let tick (x : xfer) final =
    match getp x.x_map "tick" with Func _ as t -> ignore (call_vfn t (Bool final)) | _ -> () in

  let transfer ?resume ?session (call : binary_call) (opts : value) (ctrl : value) mode sink : xfer =
    let tmap = jo [("slot", Str call.bc_slot); ("direction", Str call.bc_direction);
                   ("count", vint_of 0); ("attempt", vint_of 0)] in
    List.iter (fun key -> match getp opts key with Str s -> setp tmap key (Str s) | _ -> ())
      ["ifMatch"; "ifNoneMatch"];
    if getp opts "keepPartial" = Bool true then setp tmap "keepPartial" (Bool true);
    (match resume with
     | Some t -> setp tmap "ifRange" (Str t.tk_etag); setp tmap "resumeFrom" (Bool true)
     | None -> ());
    let report = tick_of tmap ctrl in
    setp tmap "tick" (Func (fun _ v _ _ -> report (v = Bool true); Noval));
    { x_map = tmap; x_call = call; x_mode = mode; x_sink = sink; x_ctrl = ctrl;
      x_info = None; x_chunks = None; x_release = (fun () -> ()); x_resume = resume;
      x_session = session } in

  let with_transfer (ctrl : value) (tmap : value) : value =
    let out = empty_map () in
    (match ctrl with Map _ -> List.iter (fun k -> setp out k (getp ctrl k)) (keysof ctrl) | _ -> ());
    setp out "transfer" tmap;
    out in

  let run (x : xfer) (fn : unit -> unit) =
    guarded (fun () -> flight := x :: !flight);
    Fun.protect ~finally:(fun () -> guarded (fun () -> flight := List.filter (( != ) x) !flight)) fn in

  (* The record first, so the last report sees info(). *)
  let finish (x : xfer) =
    record x;
    tick x true in

  (* ---- the checks a download answer must pass, in order ---- *)

  let expect ctx (response : response) (x : xfer) =
    let headers = response.rs_headers in
    let status = response.rs_status in
    let info = new_info status in
    setp x.x_map "status" (vint_of status);
    x.x_info <- Some info;

    (* Only a 200, or a 206 to a range, carries the file; any other answer is
       its status's error, before a sink exists. *)
    if status <> 200 && status <> 206 then
      refuse "request_status" ("request: " ^ string_of_int status ^ ": " ^ response.rs_status_text);

    let ctype = Sdk_binary.answered_file ctx.c_point headers (flag "identity" true) in
    let encoded = Sdk_binary.content_coding headers <> "" in
    info.ti_type <- Some ctype;

    (match header headers "etag" with "" -> () | e -> info.ti_etag <- Some e);
    info.ti_name <- disposition_name (header headers "content-disposition");

    let declared =
      if encoded then None
      else match Sdk_binary.header_integer headers "content-length" with
        | Sdk_binary.Unfit ->
          refuse "binary_too_large" "response: body declares a length that does not fit a safe integer"
        | Sdk_binary.Declared n -> Some n
        | Sdk_binary.Undeclared -> None in
    let range = getp x.x_map "range" in
    let length =
      if status = 206 then begin
        let answered = Sdk_binary.content_range (header headers "content-range") in
        if not (Sdk_binary.range_answered range answered) then
          if getp x.x_map "resumeFrom" = Bool true then
            refuse "binary_resume_invalid"
              "The resume token does not fit this download: the server answered a range other than the rest of the file."
          else
          refuse "binary_truncated"
            (match range with
             | Map _ -> "The server answered a range other than the one asked for (" ^
                        String.sub (range_header range) 6 (String.length (range_header range) - 6) ^ ")."
             | _ -> "The server answered part of a file where the whole was asked for.");
        match answered with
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
    let limit = Sdk_option.entry "limit.buffer" in
    let max_buffer = Sdk_binary.numeric_option (Sdk_option.option ctx limit)
        (Sdk_binary.numeric_option (Sdk_option.walk (Sdk_schema.opt_spec_value ()) limit.oe_keys)
           max_buffer_default) in
    (match length with
     | Some n when memory && n > max_buffer ->
       refuse "binary_too_large"
         ("response: body of " ^ string_of_int n ^ " bytes exceeds " ^ limit.oe_path ^ " (" ^
          string_of_int max_buffer ^ " bytes)")
     | _ -> ());

    let repr = if status = 206 then "" else header headers "repr-digest" in
    let named = match offered_digest (header headers "content-digest") with
      | Some d -> Some d
      | None -> offered_digest repr in
    (* Both digest fields cover the coded bytes, and a coded answer is read
       decoded: neither can be compared. *)
    let digest = if encoded then None else named in
    (match digest with
     | Some (Invalid alg) ->
       refuse "binary_digest_mismatch" ("The server's " ^ alg ^ " digest is not a base64 value.")
     | _ -> ());
    let require = flag "requireDigest" false in
    (* A resume's partial answer: the plugin asks for a digest of the whole file. *)
    let resuming = status = 206 && getp x.x_map "resumeFrom" = Bool true in
    (match digest with
     | None when require && not resuming ->
       let named = Sdk_option.feature_path "binary" "requireDigest" in
       refuse "binary_digest_required"
         (if encoded then "The server answered a coded file, whose digest cannot be verified, and this SDK requires one (option " ^ named ^ ")."
          else "The server offered no SHA-256 or SHA-512 digest, and this SDK requires one (option " ^ named ^ ").")
     | _ -> ());
    (match encoded, named with
     | true, Some (Offered (alg, _)) -> info.ti_digest <- Some (alg, false); info.ti_digest_reason <- Some "coded"
     | _ -> ());
    (match digest with
     | Some (Offered _) when require && Option.is_none digest_p ->
       refuse "binary_feature_inactive"
         "A digest cannot be verified without the binary feature's digest plugin, which this SDK does not have active."
     | Some (Offered (alg, _)) -> info.ti_digest <- Some (alg, false)
     | _ -> ());

    let max_bytes = Sdk_binary.numeric_option (getp !options "maxBytes") max_bytes_default in
    let cap = if memory then Some (max_buffer, limit.oe_path)
      else if length = None then Some (max_bytes, Sdk_option.feature_path "binary" "maxBytes") else None in
    let checked = match digest_p, digest with
      | Some p, Some (Offered (alg, v)) -> Some (p, (alg, v))
      | _ -> None in
    (length, cap, checked, encoded) in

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

  (* The body's chunks, counted and hashed as they pass; the last read fails
   * when the count or the digest is not what the answer declared. A read
   * blocked inside a supplied system.fetch cannot be interrupted from here:
   * the signal is seen before each read and after each chunk, and a read
   * the fetch never returns is the fetch's own to time out. *)
  let verified (response : response) (x : xfer) (length, cap, digest, _) : unit -> string option =
    let hasher = Option.map (fun ((p : digest_plugin), (alg, _)) -> p.dg_hasher alg) digest in
    setp x.x_map "attempt" (vint_of (num (getp x.x_map "attempt") + 1));
    setp x.x_map "count" (vint_of 0);
    let next = body_chunks response in
    let ended = ref false in
    let rec pull () =
      if cancelled x.x_ctrl then refuse "request_aborted" "The file transfer was cancelled.";
      let got = (try next ()
                 with e -> raise (Sdk_error_exc (Sdk_binary.body_failure e (num (getp x.x_map "count")) length))) in
      if cancelled x.x_ctrl then refuse "request_aborted" "The file transfer was cancelled.";
      match got with
      | Some "" -> pull ()
      | Some chunk ->
        let count = num (getp x.x_map "count") + String.length chunk in
        setp x.x_map "count" (vint_of count);
        (match Sdk_binary.length_failure count length false with
         | Some e -> raise (Sdk_error_exc e)
         | None -> ());
        (match cap with
         | Some (c, what) when c < count ->
           refuse "binary_too_large"
             ("response: body is longer than " ^ what ^ " (" ^ string_of_int c ^ " bytes)")
         | _ -> ());
        (match hasher with Some h -> h.hs_update chunk | None -> ());
        tick x false;
        Some chunk
      | None ->
        ended := true;
        (match Sdk_binary.length_failure (num (getp x.x_map "count")) length true with
         | Some e -> raise (Sdk_error_exc e)
         | None -> ());
        (match hasher, digest, x.x_info with
         | Some h, Some (_, (alg, value)), Some info ->
           if h.hs_digest () <> value then
             refuse "binary_digest_mismatch" ("The file does not match its " ^ alg ^ " digest.");
           info.ti_digest <- Some (alg, true)
         | _ -> ());
        None in
    fun () ->
      if !ended then None
      else
        try pull ()
        with e -> ended := true; cancel_body response; raise e in

  let resume_expect (length, cap, checked, encoded) : resume_expect =
    { re_length = length; re_cap = cap; re_coded = encoded;
      re_digest = Option.map (fun (_, d) -> d) checked } in

  (* What the resume plugin's loop needs of this module. *)
  let resume_env ctx (x : xfer) : resume_env =
    let ent = x.x_call.bc_entity and slot = x.x_call.bc_slot in
    { rv_entity = ent.e_name; rv_match = Sdk_binary.match_pairs (ent.e_match_get ()); rv_slot = slot;
      rv_options = !options;
      rv_hasher = Option.map (fun (p : digest_plugin) -> p.dg_hasher) digest_p;
      rv_body_chunks = body_chunks;
      rv_offered = offered_digest;
      rv_whole = (fun response ->
          let asked = getp x.x_map "range" in
          ignore (delprop x.x_map (Str "range"));
          Fun.protect ~finally:(fun () -> match asked with Map _ -> setp x.x_map "range" asked | _ -> ())
            (fun () -> resume_expect (expect ctx response x)));
      rv_keep = keep_token ent slot;
      rv_drop = drop_token ent slot;
      rv_digest = (fun alg verified ->
          match x.x_info with Some info -> info.ti_digest <- Some (alg, verified) | None -> ());
      rv_cancelled = (fun () -> cancelled x.x_ctrl) } in

  let receive ctx (x : xfer) =
    match ctx.c_response with
    | None -> ()
    | Some response ->
      let checks = (try expect ctx response x with e -> cancel_body response; raise e) in
      match x.x_mode, x.x_sink with
      | Defer, _ | _, None ->
        x.x_chunks <- Some (verified response x checks);
        x.x_release <- (fun () -> cancel_body response)
      | _, Some sink ->
        let out = (try sink ctx x with e -> cancel_body response; raise e) in
        (* A sink that can be kept is resumed through, where the plugin is. *)
        match resume_p, out.so_partial with
        | Some rp, Some partial ->
          rp.rp_receive (resume_env ctx x) ctx response x.x_map x.x_resume (resume_expect checks) out partial
        | _ ->
          let chunks = verified response x checks in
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
        (match x.x_session with
         | Some w -> List.iter (fun (k, v) -> set k v) w.BinarySession.w_headers
         | None -> ());
        if x.x_call.bc_direction = "read" then begin
          (match getp tmap "range" with Map _ as r -> set "range" (range_header r) | _ -> ());
          (match getp tmap "ifRange" with Str v -> set "if-range" v | _ -> ());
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
    BinarySession.created ctx;
    let tmap = ctx.c_ctrl.ctrl_transfer in
    let found = List.find_opt (fun x -> x.x_map == tmap) (guarded (fun () -> !flight)) in
    (match found, ctx.c_result with
     | Some { x_session = Some w; _ }, Some result ->
       w.BinarySession.w_answer <- BinarySession.header_list result.rt_headers
     | _ -> ());
    match found, ctx.c_result with
    | Some x, Some result when x.x_call.bc_direction = "write" ->
      sent tmap;
      let info = new_info result.rt_status in
      info.ti_size <- Some (num (getp tmap "count"));
      (match header result.rt_headers "etag" with "" -> () | e -> info.ti_etag <- Some e);
      setp tmap "status" (vint_of result.rt_status);
      x.x_info <- Some info
    | _ -> () in

  let read ?(streamed = false) ?resume (call : binary_call) (opts : value) (ctrl : value) mode sink : xfer =
    allowed call;
    (match getp opts "range" with
     | Noval | Null -> ()
     | r when not (valid_range r) ->
       refuse "binary_range_invalid"
         "A range is { start, length } or { last }, in whole bytes, with length and last at least 1."
     | _ -> ());
    let x = transfer ?resume call opts ctrl mode sink in
    (match getp opts "range" with Map _ as r -> setp x.x_map "range" (clone r) | _ -> ());
    setp x.x_map "acceptWhole" (Bool (getp opts "acceptWhole" = Bool true));
    if streamed then setp x.x_map "streamed" (Bool true);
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

  (* A save, and a save asked to continue a kept partial: its token checked
   * against this call, its partial reopened and checked before the request,
   * which asks from the offset only if the file is unchanged. *)
  let save (call : binary_call) path opts ctrl (token : resume_token option) =
    let p = need fs_p "fs" "save()" in
    allowed call;
    let resume = Option.map (fun t ->
        let rp = need resume_p "resume" "save() with a resume token" in
        let ent = call.bc_entity in
        let held = Sdk_binary.match_pairs (ent.e_match_get ()) in
        (* The token an error carries is a cleaned copy, its match too. *)
        let cleaned = Sdk_clean.clean_token ent.e_entctx { t with tk_match = held } in
        rp.rp_check t ~entity:ent.e_name ~matches:[held; cleaned.tk_match] ~slot:call.bc_slot) token in
    let overwrite = getp opts "overwrite" = Bool true in
    let file = p.fp_target path overwrite in
    let kept = Option.map (fun t -> p.fp_resume_part file t) resume in
    let opts = match resume with
      | None -> opts
      | Some t ->
        let o = clone opts in
        ignore (delprop o (Str "resume"));
        setp o "range" (jo [("start", vint_of t.tk_offset); ("length", vint_of (t.tk_size - t.tk_offset))]);
        setp o "acceptWhole" (Bool true);
        o in
    Fun.protect ~finally:(fun () -> Option.iter (fun k -> k.kp_close ()) kept) (fun () ->
        ignore (read ?resume call opts ctrl Sink (Some (fun _ _ ->
            match kept with
            | Some k -> k.kp_sink overwrite
            | None -> p.fp_sink file overwrite))));
    call.bc_entity in

  (* One run of a session entity's operation, as a transfer of this feature's
     whose report is the session's own. *)
  let session_run (ent : entity_obj) opname sources (w : BinarySession.wire) total (ctrl : value) =
    let ctrl = match ctrl with
      | Map _ -> let c = clone ctrl in ignore (delprop c (Str "progress")); c
      | _ -> empty_map () in
    let call = { bc_entity = ent; bc_slot = ""; bc_op = opname; bc_select = empty_map ();
                 bc_direction = "write" } in
    let x = transfer ~session:w call (empty_map ()) ctrl Sink None in
    (match total with Some n -> setp x.x_map "total" (vint_of n) | None -> ());
    let given = with_transfer ctrl x.x_map in
    run x (fun () ->
        ignore (match opname with
            | "load" -> ent.e_load (empty_map ()) given
            | "create" -> ent.e_create ~sources (empty_map ()) given
            | "patch" -> ent.e_patch ~sources (empty_map ()) given
            | "remove" -> ent.e_remove (empty_map ()) given
            | _ -> ent.e_update ~sources (empty_map ()) given)) in

  let session_env = {
    BinarySession.ev_options = (fun () -> !options);
    ev_plugin = (fun dialect ->
        List.find_map (function Session_plugin p when p.sp_dialect = dialect -> Some p | _ -> None) plugins);
    ev_denied = (fun () -> Sdk_error_exc (denied "write"));
    ev_run = session_run;
  } in

  let api = {
    ba_bytes = (fun call opts ctrl ->
        let sink _ (x : xfer) =
          let b = Buffer.create 4096 in
          { so_write = Buffer.add_string b;
            so_commit = (fun () -> setp x.x_map "bytes" (Str (Buffer.contents b)));
            so_abort = (fun () -> Buffer.clear b); so_partial = None } in
        let x = read call opts ctrl Memory (Some sink) in
        match getp x.x_map "bytes" with Str s -> s | _ -> "");

    ba_stream = (fun call opts ctrl ->
        ignore (need stream_p "stream" "stream()");
        let x = read ~streamed:true call opts ctrl Defer None in
        record x;
        let taken = ref false in
        let chunks = Option.value x.x_chunks ~default:(fun () -> None) in
        { br_read = (fun () ->
              if !taken then None
              else match (try chunks () with Sdk_error_exc e -> taken := true; raise (Sdk_error_exc (reported "load" e))) with
                | Some c -> Some c
                | None ->
                  taken := true;
                  tick x true;
                  None);
          br_info = (fun () -> Option.map copy_info x.x_info);
          (* Lets the response go whether or not a chunk was read. *)
          br_cancel = (fun () -> taken := true; x.x_release ()) });

    ba_pipe = (fun call target opts ctrl ->
        let p = need stream_p "stream" "pipe()" in
        let out = p.sm_sink target in
        ignore (read call opts ctrl Sink (Some (fun _ _ -> out)));
        call.bc_entity);

    ba_save = (fun call path opts ctrl ->
        ignore (need fs_p "fs" "save()");
        match getp opts "resume" with
        | Noval | Null -> save call path opts ctrl None
        | given ->
          ignore (need resume_p "resume" "save() with a resume token");
          save call path opts ctrl (Some (Sdk_binary.token_of_value given)));

    ba_save_resume = (fun call path token opts ctrl -> save call path opts ctrl (Some token));

    ba_token = (fun ent slot -> guarded (fun () -> List.assoc_opt slot ent.e_tokens));

    ba_save_into = (fun call dir opts ctrl ->
        let p = need fs_p "fs" "saveInto()" in
        allowed call;
        if not (is_nullish (getp opts "resume")) then
          refuse "binary_resume_invalid"
            "saveInto() takes no resume token: resume with save() and the path the partial belongs to.";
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
              (* overwrite is the caller's say over the caller's own name only. *)
              let own = overwrite && given = None in
              let file = (try p.fp_target (p.fp_inside into n) own
                          with Sdk_error_exc e when given <> None && e.err_code = "binary_exists" ->
                            refuse "binary_exists"
                              ("The server named the file \"" ^ n ^ "\", and a file of that name exists: " ^
                               "a name the server gives never replaces a file.")) in
              p.fp_sink file own)));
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
        sent x.x_map;
        finish x;
        ent);

    ba_info = (fun ent slot ->
        guarded (fun () -> Option.map copy_info (List.assoc_opt slot ent.e_info)));

    ba_send = (fun ent src opts ctrl -> BinarySession.send session_env ent src opts ctrl);
    ba_session_token = BinarySession.token;
    ba_resume = BinarySession.resume;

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

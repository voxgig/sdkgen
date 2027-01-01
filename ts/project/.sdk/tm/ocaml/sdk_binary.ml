(* ProjectName SDK file content: the source a caller builds, the lift of a
 * point's binary fields out of the request data, and the items a form or
 * multipart body carries. Nothing here reads a path. *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers

let raw_body_key = "$body"

(* The one source core builds. A string is its own bytes: OCaml's string is
 * the byte carrier, so UTF-8 text is already its encoding. *)
let bytes ?name ?type_ (data : string) : binary_source =
  { bs_kind = "bytes"; bs_data = data; bs_name = name;
    bs_type = (match type_ with Some "" -> None | t -> t);
    bs_size = Some (String.length data); bs_replayable = true;
    bs_spent = (fun () -> false);
    bs_open = (fun () ->
        let given = ref false in
        fun () -> if !given then None else (given := true; Some data));
    bs_open_at = Some (fun offset ->
        let given = ref (offset >= String.length data) in
        ((fun () ->
            if !given then None
            else (given := true; Some (String.sub data offset (String.length data - offset)))),
         (fun () -> ())));
    bs_release = (fun () -> ()) }

(* A source serialised anywhere is described, never copied, and never names
 * a path. *)
let describe (src : binary_source) : value =
  let desc = jo [("binary$", Str src.bs_kind)] in
  (match src.bs_size with Some n -> setp desc "size" (vint_of n) | None -> ());
  (match src.bs_type with Some t -> setp desc "type" (Str t) | None -> ());
  desc

let inactive (what : string) (plugin : string) : exn =
  Sdk_error_exc (mk_error "binary_feature_inactive"
                   (what ^ " needs the binary feature's " ^ plugin ^
                    " plugin, which this SDK does not have active."))

(* A client's source constructors beyond bytes belong to a plugin of the
 * binary feature, reached through the client while the feature is active. *)
let stream (client : sdk_client) ?size ?name ?type_ ?close (reader : unit -> string option)
  : binary_source =
  let found = match client.cl_binary with
    | Some api -> List.find_map (function Stream_plugin p -> Some p | _ -> None) api.ba_plugins
    | None -> None in
  match found with
  | Some p -> p.sm_source ?size ?name ?type_ ?close reader
  | None -> raise (inactive "binary.stream()" "stream")

let path (client : sdk_client) ?name ?type_ (file : string) : binary_source =
  let found = match client.cl_binary with
    | Some api -> List.find_map (function Fs_plugin p -> Some p | _ -> None) api.ba_plugins
    | None -> None in
  match found with
  | Some p -> p.fp_source ?name ?type_ file
  | None -> raise (inactive "binary.path()" "fs")

(* ---- body plans ---- *)

let in_memory (src : binary_source) : bool = src.bs_kind = "bytes"

let plan_replayable (plan : body_plan) : bool =
  List.for_all (function PSource s -> s.bs_replayable | PBytes _ -> true) plan.bp_parts

let plan_spent (plan : body_plan) : bool =
  List.exists (function PSource s -> s.bs_spent () | PBytes _ -> false) plan.bp_parts

let plan_release (plan : body_plan) : unit =
  List.iter (function PSource s -> (try s.bs_release () with _ -> ()) | PBytes _ -> ()) plan.bp_parts

let num_of (v : value) : int = match v with Num n -> int_of_float n | _ -> 0

let spent_error () : sdk_error =
  mk_error "binary_source_spent"
    "A stream source is read once, and this one has been: build a new one to send it again."

(* What a source raised, as the SDK's error: a caller's own is named, never
 * quoted. *)
let source_refusal (raised : exn) : sdk_error =
  match raised with
  | Sdk_error_exc e | Body_error e -> e
  | other ->
    mk_error "binary_source_refused"
      ("The stream source failed while it was sent (" ^ Printexc.exn_slot_name other ^ ").")

(* One attempt's body: counts each chunk into the transfer record and ticks
 * its progress. What a source raises is kept on the plan, then raised. *)
let plan_open (ctx : ctx) (plan : body_plan) : unit -> string option =
  let transfer = ctx.c_ctrl.ctrl_transfer in
  let tracked = match transfer with Map _ -> true | _ -> false in
  if tracked then begin
    setp transfer "attempt" (vint_of (num_of (getp transfer "attempt") + 1));
    setp transfer "count" (vint_of 0)
  end;
  let parts = ref plan.bp_parts in
  let reader : (unit -> string option) option ref = ref None in
  let count chunk =
    if tracked then begin
      setp transfer "count" (vint_of (num_of (getp transfer "count") + String.length chunk));
      (match getp transfer "tick" with Func _ as f -> ignore (call_vfn f Noval) | _ -> ())
    end;
    Some chunk in
  let rec next () =
    match !reader with
    | Some read ->
      (match read () with
       | Some "" -> next ()
       | Some chunk -> count chunk
       | None -> reader := None; next ())
    | None ->
      (match !parts with
       | [] -> None
       | part :: rest ->
         parts := rest;
         (match part with
          | PSource s -> reader := Some (s.bs_open ()); next ()
          | PBytes "" -> next ()
          | PBytes b -> count b)) in
  fun () ->
    try next ()
    with raised ->
      let e = source_refusal raised in
      plan.bp_failure <- Some e; raise (Sdk_error_exc e)

let header_value (headers : value) (name : string) : string =
  let want = String.lowercase_ascii name in
  match List.find_opt (fun k -> String.lowercase_ascii k = want) (keysof headers) with
  | Some k ->
    (match getp headers k with
     | Str s -> s
     | Noval | Null -> ""
     | v -> js_string v)
  | None -> ""

(* ---- the rules every read of a file is held to, one function each ---- *)

let max_safe = 9007199254740991

let digits (s : string) : bool = s <> "" && String.for_all (fun c -> '0' <= c && c <= '9') s

(* Digits only, within a safe integer; compared before it is read, so no
 * value can wrap. *)
let digits_int (s : string) : int option =
  if not (digits s) then None
  else begin
    let n = String.length s in
    let i = ref 0 in
    while !i < n - 1 && s.[!i] = '0' do incr i done;
    if n - !i > 16 then None
    else
      let v = int_of_string (String.sub s !i (n - !i)) in
      if v <= max_safe then Some v else None
  end

type header_int = Undeclared | Unfit | Declared of int

let header_integer (headers : value) (name : string) : header_int =
  let text = String.trim (header_value headers name) in
  if not (digits text) then Undeclared
  else match digits_int text with Some n -> Declared n | None -> Unfit

(* A whole number within a safe integer and at least `min`; anything else
 * takes the default, never "no limit". *)
let numeric_option ?(min = 0) (v : value) (fallback : int) : int =
  match v with
  | Num n when Float.is_integer n && float_of_int min <= n && n <= float_of_int max_safe -> int_of_float n
  | _ -> fallback

(* `bytes <first>-<last>/<total or *>`, first <= last < total. *)
let content_range (h : string) : (int * int * int option) option =
  let h = String.trim h in
  let n = String.length h in
  if n < 6 || String.sub h 0 6 <> "bytes " then None
  else
    let rest = String.sub h 6 (n - 6) in
    match String.split_on_char '/' rest with
    | [span; total] ->
      (match String.split_on_char '-' span with
       | [a; b] ->
         (match digits_int a, digits_int b with
          | Some a, Some b when a <= b ->
            if total = "*" then Some (a, b, None)
            else (match digits_int total with
                | Some t when b < t -> Some (a, b, Some t)
                | _ -> None)
          | _ -> None)
       | _ -> None)
    | _ -> None

let range_int (range : value) (key : string) : int option =
  match getp range key with
  | Num n when Float.is_integer n && 0. <= n && n <= float_of_int max_safe -> Some (int_of_float n)
  | _ -> None

(* A 206's range is the one asked for: `{ start, length }` to its end or the
 * file's end; `{ last }` the file's last bytes, all of them. *)
let range_answered (asked : value) (answered : (int * int * int option) option) : bool =
  match asked, answered with
  | Map _, Some (first, last, total) ->
    (match range_int asked "last" with
     | Some n ->
       (match total with
        | Some t -> last = t - 1 && first = max 0 (t - n)
        | None -> false)
     | None ->
       (match range_int asked "start", range_int asked "length" with
        | Some start, Some length ->
          let stop = start + length - 1 in
          first = start && last = (match total with None -> stop | Some t -> min stop (t - 1))
        | _ -> false))
  | _ -> false

let essence (t : string) : string =
  String.lowercase_ascii (String.trim (List.hd (String.split_on_char ';' t)))

(* The codings an answer lists, "" where it lists none but identity. *)
let content_coding (headers : value) : string =
  String.concat ", " (List.filter (fun c -> c <> "" && c <> "identity")
                        (List.map (fun c -> String.lowercase_ascii (String.trim c))
                           (String.split_on_char ',' (header_value headers "content-encoding"))))

(* A declared type, or a `type/*` or `*/*` pattern, that the answered one is. *)
let declared_type (point : value) (answered : string) : bool =
  let res = getp point "response" in
  let alts = match getp res "alternatives" with
    | List r -> List.map (fun a -> match getp a "media" with Str m -> m | _ -> "") !r
    | _ -> [] in
  let media = match getp res "media" with Str m -> m | _ -> "" in
  let declared = List.filter (( <> ) "") (List.map essence (media :: alts)) in
  answered <> "" && List.exists (fun m ->
      m = answered || m = "*/*"
      || (String.length m > 2 && String.sub m (String.length m - 2) 2 = "/*"
          && String.length answered >= String.length m - 1
          && String.sub answered 0 (String.length m - 1) = String.sub m 0 (String.length m - 1)))
    declared

let refused (code : string) (msg : string) = Sdk_error_exc (mk_error code msg)

(* What a file answer must be before a byte of it is taken: uncoded where
 * `identity` holds, of a type the operation declares. Its essence. *)
let answered_file (point : value) (headers : value) (identity : bool) : string =
  let coding = content_coding headers in
  if coding <> "" && identity then
    raise (refused "binary_type_unexpected"
             ("The server answered a file compressed (content-encoding " ^ coding ^
              "), which a file transfer never decodes."));
  let t = essence (header_value headers "content-type") in
  if not (declared_type point t) then
    raise (refused "binary_type_unexpected"
             ("The server answered " ^ (if t = "" then "no media type" else t) ^
              " where the operation declares " ^
              essence (match getp (getp point "response") "media" with Str m -> m | _ -> "") ^ "."));
  t

(* A body's count against its declared length: past it as it arrives, short
 * of it at the end. *)
let length_failure (count : int) (length : int option) (ended : bool) : sdk_error option =
  match length with
  | Some n when n < count ->
    Some (mk_error "binary_truncated" ("The server sent more than the " ^ string_of_int n ^ " bytes it declared."))
  | Some n when ended && count <> n ->
    Some (mk_error "binary_truncated"
            ("The server sent " ^ string_of_int count ^ " of the " ^ string_of_int n ^ " bytes it declared."))
  | _ -> None

(* A failure while a body was read, as the SDK's own: one it already coded
 * stands; anything else is a truncated transfer, its text never shown. *)
let body_failure (e : exn) (count : int) (total : int option) : sdk_error =
  match e with
  | Sdk_error_exc err | Body_error err
    when (String.length err.err_code > 7 && String.sub err.err_code 0 7 = "binary_")
         || err.err_code = "timeout" || err.err_code = "request_aborted" -> err
  | _ ->
    mk_error "binary_truncated"
      ("The transfer stopped after " ^ string_of_int count ^
       (match total with Some t -> " of " ^ string_of_int t | None -> "") ^ " bytes.")

(* Cut at a character boundary, never inside a UTF-8 sequence. *)
let cut_utf8 (text : string) (max : int) : string =
  let n = ref (min max (String.length text)) in
  while !n > 0 && !n < String.length text && Char.code text.[!n] land 0xc0 = 0x80 do decr n done;
  String.sub text 0 !n

(* A body not read is let go, once. *)
let cancel_response (response : response) : unit =
  match response.rs_cancel with Func _ as f -> (try ignore (call_vfn f Noval) with _ -> ()) | _ -> ()

(* The same for a transport's answer the SDK does not hand on. *)
let cancel_answer (answer : value) : unit =
  match getp answer "cancel" with Func _ as f -> (try ignore (call_vfn f Noval) with _ -> ()) | _ -> ()

(* The calls the fs plugin's sink writes and cuts its partial through, each
 * handed the platform's own: that call where None, replaced only by this
 * SDK's suite. *)
let file_write : ((string -> int -> int -> int) -> string -> int -> int -> int) option ref = ref None
let file_truncate : ((int -> unit) -> int -> unit) option ref = ref None

(* The data keys whose values are file content: a multipart or form body's
 * binary fields, and the whole of a raw body. *)
let binary_names (point : value) : string list =
  let body = getp point "body" in
  match getp body "kind" with
  | Str "raw" -> [raw_body_key]
  | Str ("multipart" | "form") ->
    (match getp body "fields" with
     | List r ->
       List.filter_map (fun f ->
           match getp f "binary", getp f "name" with
           | Bool true, Str n -> Some n
           | _ -> None) !r
     | _ -> [])
  | _ -> []

let source_refused (where : string) : sdk_error =
  mk_error "binary_source_refused"
    ("A binary source was passed in \"" ^ where ^
     "\", which is not a field the operation declares binary.")

(* Closed union: a source cannot sit inside the data, so there is nothing to
 * walk for one. A source passed under a name the point does not declare
 * binary is refused instead; a data value under a binary name is content. *)
let lift_sources (ctx : ctx) : sdk_error option =
  match ctx.c_sources with
  | Some _ -> None
  | None ->
    let names = binary_names ctx.c_point in
    match List.find_opt (fun (n, _) -> not (List.mem n names)) ctx.c_given with
    | Some (n, _) -> Some (source_refused n)
    | None ->
      let reqdata = ctx.c_reqdata in
      let keys = match reqdata with Map _ -> keysof reqdata | _ -> [] in
      let present = List.filter (fun n -> List.mem n keys) names in
      let from_data = List.filter_map (fun n ->
          if List.mem_assoc n ctx.c_given then None
          else Some (n, LValue (getp reqdata n))) present in
      if present <> [] then begin
        let copy = empty_map () in
        List.iter (fun k -> if not (List.mem k present) then setp copy k (getp reqdata k)) keys;
        ctx.c_reqdata <- copy
      end;
      ctx.c_sources <- Some (List.map (fun (n, s) -> (n, LSource s)) ctx.c_given @ from_data);
      None

(* A response the model declares to be bytes is read only through the
 * entity's binary handle, never into its data. *)
let bytes_refused (ctx : ctx) : sdk_error option =
  let response = getp ctx.c_point "response" in
  match getp response "kind", getp response "binary", ctx.c_ctrl.ctrl_transfer with
  | Str "raw", Bool true, (Noval | Null) ->
    let slot = match getp (getp ctx.c_point "select") "$action" with
      | Str a -> "Some \"" ^ a ^ "\""
      | _ -> "None" in
    Some (mk_error "binary_sink_required"
            ("Operation \"" ^ ctx.c_op.op_name ^ "\" on entity \"" ^ ctx.c_op.op_entity ^
             "\" answers bytes, which never enter the entity's data: read them with " ^
             "(entity.e_binary (" ^ slot ^ ")).bh_bytes ()."))
  | _ -> None

type body_item = {
  it_name : string;
  it_field : value;
  it_value : lifted;
  it_binary : bool;
}

(* A plain value as the text of a form pair or a multipart part. *)
let item_text (v : value) : string =
  match v with
  | Str s -> s
  | Num n -> number_text n
  | Bool b -> if b then "true" else "false"
  | _ -> json_encode v

(* Whether a value is a list that holds no list or map. *)
let is_flat (v : value) : bool = match v with
  | List items -> not (List.exists isnode !items)
  | _ -> false

(* A value as the pairs that brackets send: a map's under each name, a list's
 * under [] where every item is plain, else under its position. A null sends
 * nothing, nor does a function, and a value that holds itself stays one. *)
let rec deep_pairs (name : string) (v : value) : (string * value) list =
  let under at item = deep_pairs (name ^ "[" ^ at ^ "]") item in
  match v with
  | Noval | Null | Func _ -> []
  | _ when not (isnode v) || has_cycle v -> [(name, v)]
  | List items when is_flat v -> List.concat_map (under "") !items
  | List items -> List.concat (List.mapi (fun at item -> under (string_of_int at) item) !items)
  | Map m -> List.concat_map (fun (at, item) -> under at item) m.entries
  | _ -> []

let default_max_buffer = 16777216

let max_buffer (ctx : ctx) : int =
  let limit = Sdk_option.entry "limit.buffer" in
  numeric_option (Sdk_option.option ctx limit)
    (numeric_option (Sdk_option.walk (Sdk_schema.opt_spec_value ()) limit.oe_keys) default_max_buffer)

let body_too_large (code : string) (max : int) (declared : int option) : exn =
  Body_error (mk_error code
                ("response: body " ^
                 (match declared with
                  | Some n -> "of " ^ string_of_int n ^ " bytes exceeds"
                  | None -> "is longer than") ^
                 " " ^ Sdk_option.path "limit.buffer" ^ " (" ^ string_of_int max ^ " bytes)"))

(* What system.fetch returned as the body: a string, a list of chunks, or a
 * reader called for each next chunk until it answers none. Refused past the
 * bound by its declared length before a chunk is taken, else by the count.
 * A file is held to its declared length as well, and a failed read of it is
 * the SDK's. *)
let read_bounded ?(file = false) (response : response) (max : int) (code : string) : string =
  let stated = header_integer response.rs_headers "content-length" in
  (match stated with
   | Unfit -> cancel_response response; raise (body_too_large code max None)
   | Declared n when max < n -> cancel_response response; raise (body_too_large code max (Some n))
   | _ -> ());
  let length = match stated with Declared n -> Some n | _ -> None in
  let out = Buffer.create 256 in
  let refusal = ref None in
  let fail e = refusal := Some e; raise e in
  let take chunk =
    let bytes = match chunk with Str s -> s | v -> item_text v in
    if max < Buffer.length out + String.length bytes then fail (body_too_large code max None);
    Buffer.add_string out bytes;
    if file then
      match length_failure (Buffer.length out) length false with
      | Some e -> fail (Body_error e)
      | None -> () in
  (try
     match (match response.rs_stream with Func _ as f -> f | _ -> response.rs_body) with
     | Noval | Null -> ()
     | List r -> List.iter take !r
     | Func _ as reader ->
       let rec loop () =
         match call_vfn reader Noval with
         | Noval | Null -> ()
         | chunk -> take chunk; loop () in
       loop ()
     | v -> take v
   with e ->
     cancel_response response;
     match !refusal with
     | Some r when r == e -> raise e
     | _ when file -> raise (Body_error (body_failure e (Buffer.length out) length))
     | _ -> raise e);
  if file then
    (match length_failure (Buffer.length out) length true with
     | Some e -> raise (Body_error e)
     | None -> ());
  Buffer.contents out

(* A body that stopped before its end, named by the failure's kind alone: its
 * message can carry a value. *)
let read_error (ctx : ctx) (status : int) (headers : value) (raised : exn) : sdk_error =
  match raised with
  | Sdk_error_exc e | Body_error e -> e
  | _ when signal_cancelled ctx.c_ctrl.ctrl_signal -> ctx_make_error ctx "request_aborted" "request aborted"
  | _ ->
    let ctype = header_value headers "content-type" in
    ctx_make_error ctx "response_body_read"
      ("response: body could not be read (" ^ Printexc.exn_slot_name raised ^ ") (HTTP " ^
       string_of_int status ^ ", content-type " ^ (if ctype = "" then "none" else ctype) ^ ")")

(* The whole body as text, within the bound. *)
let read_text (ctx : ctx) (response : response) : value =
  try Str (read_bounded response (max_buffer ctx) "response_too_large")
  with raised -> raise (Body_error (read_error ctx response.rs_status response.rs_headers raised))

let text_record (text : value) : value = jo [(raw_body_key, text)]

(* The values a form or multipart body carries, in wire order: the fields the
 * model declares, in its order, then any other key of the data, in code
 * point order. An array repeats its field per item, or is one value joined
 * by the field's `join`; an absent or null value sends nothing. *)
let body_items (body : value) (data : value) (lifted : (string * lifted) list) : body_item list =
  let fields = match getp body "fields" with
    | List r -> List.filter (fun f -> match getp f "name" with Str _ -> true | _ -> false) !r
    | _ -> [] in
  let fname f = match getp f "name" with Str n -> n | _ -> "" in
  let declared = List.map fname fields in
  let keys = match data with Map _ -> keysof data | _ -> [] in
  let names =
    List.filter (fun n -> List.mem n keys || List.mem_assoc n lifted) declared
    @ List.sort compare (List.filter (fun k -> not (List.mem k declared)) keys) in
  List.concat_map (fun name ->
      let field = match List.find_opt (fun f -> fname f = name) fields with
        | Some f -> f
        | None -> jo [("name", Str name)] in
      let file = getp field "binary" = Bool true in
      let deep = getp field "style" = Str "deepObject" in
      let item ?(at = name) v = { it_name = at; it_field = field; it_value = v; it_binary = file } in
      let of_value v = match v with
        | _ when deep -> List.map (fun (at, x) -> item ~at (LValue x)) (deep_pairs name v)
        | Noval | Null -> []
        | List r ->
          let present = List.filter (fun x -> not (is_nullish x)) !r in
          (match getp field "join" with
           | Str sep when not file ->
             [item (LValue (Str (String.concat sep (List.map item_text present))))]
           | _ -> List.map (fun x -> item (LValue x)) present)
        | v -> [item (LValue v)] in
      match List.filter (fun (n, _) -> n = name) lifted with
      | [] -> of_value (getp data name)
      | given ->
        let many = 1 < List.length given || getp field "list" = Bool true in
        let at = if deep && many then name ^ "[]" else name in
        List.concat_map (fun (_, l) -> match l with
            | LSource _ -> [item ~at l]
            | LValue v -> of_value v) given)
    names

(* The bytes a transfer moved, for a record of it; never the bytes
 * themselves: its count, else a read's in-memory bytes, else the request
 * body's size. A stream handed to the caller is read after the record: it
 * has no count. *)
let transfer_moved (ctx : ctx) : (string * string * int option) option =
  match ctx.c_ctrl.ctrl_transfer with
  | Map _ as t ->
    let direction = match getp t "direction" with Str d -> d | _ -> "" in
    let slot = match getp t "slot" with Str sl -> sl | _ -> "" in
    if getp t "streamed" = Bool true then Some (slot, direction, None)
    else
      let bytes = match getp t "count" with
        | Num n -> int_of_float n
        | _ ->
          if direction = "read" then (match getp t "bytes" with Str b -> String.length b | _ -> 0)
          else match ctx.c_spec with
            | Some sp -> (match sp.sp_plan with
                | Some plan -> Option.value (plan_size plan) ~default:0
                | None -> (match sp.sp_body with Str b -> String.length b | _ -> 0))
            | None -> 0 in
      Some (slot, direction, Some bytes)
  | _ -> None

(* ---- the resume token's plain-data forms ---- *)

(* An entity's match as the token holds it: text values, by key. *)
let match_pairs (m : value) : (string * string) list =
  match m with
  | Map _ ->
    List.sort compare (List.filter_map (fun k ->
        match getp m k with
        | Noval | Null -> None
        | Str s -> Some (k, s)
        | v -> Some (k, item_text v)) (keysof m))
  | _ -> []

let token_value (t : resume_token) : value =
  jo [("binary$", Str "resume"); ("entity", Str t.tk_entity);
      ("match", jo (List.map (fun (k, v) -> (k, Str v)) t.tk_match));
      ("slot", Str t.tk_slot); ("part", Str t.tk_part);
      ("offset", vint_of t.tk_offset); ("size", vint_of t.tk_size);
      ("etag", Str t.tk_etag); ("sha256", Str t.tk_sha256)]

let token_json (t : resume_token) : string =
  jsonify ~flags:(jo [("indent", Num 0.)]) (token_value t)

let token_invalid (why : string) =
  refused "binary_resume_invalid" ("The resume token does not fit this download: " ^ why ^ ".")

(* A token read back from its plain-data form; anything else is no token. A
 * count beyond this platform's integer does not fit. *)
let token_of_value (v : value) : resume_token =
  if getp v "binary$" <> Str "resume" then raise (token_invalid "it is not a resume token");
  let text k = match getp v k with Str s -> s | _ -> "" in
  let whole k = match getp v k with
    | Num n when Float.is_integer n && 0. <= n && n < float_of_int max_int -> int_of_float n
    | _ -> raise (token_invalid "its offset is not within its size") in
  { tk_entity = text "entity"; tk_match = match_pairs (getp v "match"); tk_slot = text "slot";
    tk_part = text "part"; tk_offset = whole "offset"; tk_size = whole "size";
    tk_etag = text "etag"; tk_sha256 = text "sha256" }

let token_of_json (text : string) : resume_token =
  match Sdk_json.json_read text with
  | v -> token_of_value v
  | exception Sdk_error_exc e when e.err_code = "binary_resume_invalid" -> raise (Sdk_error_exc e)
  | exception _ -> raise (token_invalid "it is not a resume token")

(* ---- an upload session: its token's plain-data forms, and the entity's
 * send(), token() and resume(), reached through the client's feature ---- *)

let session_token_value (t : session_token) : value =
  jo ([("binary$", Str "session"); ("entity", Str t.sk_entity); ("dialect", Str t.sk_dialect);
       ("match", jo (List.map (fun (k, v) -> (k, Str v)) t.sk_match));
       ("offset", vint_of t.sk_offset)]
      @ (match t.sk_size with Some n -> [("size", vint_of n)] | None -> [])
      @ (match t.sk_url with Some u -> [("url", Str u)] | None -> [])
      @ (match t.sk_sha256 with Some d -> [("sha256", Str d)] | None -> [])
      @ (match t.sk_refused with Some s -> [("refused", vint_of s)] | None -> []))

let session_token_json (t : session_token) : string =
  jsonify ~flags:(jo [("indent", Num 0.)]) (session_token_value t)

let session_invalid (why : string) = refused "binary_resume_invalid" ("The resume token " ^ why ^ ".")

(* A token read back from its plain-data form; anything else is no token. A
 * count beyond this platform's integer does not fit. *)
let session_token_of_value (v : value) : session_token =
  if getp v "binary$" <> Str "session" then raise (session_invalid "is not an upload session's");
  let text k = match getp v k with Str s -> s | _ -> "" in
  let whole = function
    | Num n when Float.is_integer n && 0. <= n && n < float_of_int max_int -> int_of_float n
    | _ -> raise (session_invalid "holds no whole offset and size") in
  let optional k f = match getp v k with Noval | Null -> None | x -> Some (f x) in
  let m = getp v "match" in
  (match m with
   | Map _ when List.for_all (fun k -> match getp m k with Map _ | List _ -> false | _ -> true) (keysof m) -> ()
   | _ -> raise (session_invalid "names no record"));
  { sk_entity = text "entity"; sk_dialect = text "dialect"; sk_match = match_pairs m;
    sk_offset = whole (getp v "offset"); sk_size = optional "size" whole;
    sk_url = optional "url" (function
        | Str s -> s | _ -> raise (session_invalid "holds a session URL that is not http or https"));
    sk_sha256 = optional "sha256" (function
        | Str s -> s | _ -> raise (session_invalid "holds a digest that is not a SHA-256 value"));
    sk_refused = optional "refused" (function
        | Num n when Float.is_integer n -> int_of_float n
        | _ -> raise (session_invalid "is of an upload that was refused: open a new one")) }

let session_token_of_json (text : string) : session_token =
  match Sdk_json.json_read text with
  | v -> session_token_of_value v
  | exception Sdk_error_exc e when e.err_code = "binary_resume_invalid" -> raise (Sdk_error_exc e)
  | exception _ -> raise (session_invalid "is not an upload session's")

let session_api (ent : entity_obj) : binary_api =
  match ent.e_client.cl_binary with
  | Some api -> api
  | None ->
    raise (refused "binary_feature_inactive"
             ("Entity \"" ^ ent.e_name ^ "\" is an upload session: send(), token() and resume() " ^
              "need the binary feature."))

let session_send ?(opts = Noval) ?(ctrl = Noval) (ent : entity_obj) (src : binary_source) : entity_obj =
  (session_api ent).ba_send ent src opts ctrl

let session_token_of (ent : entity_obj) : session_token = (session_api ent).ba_session_token ent

let session_resume (ent : entity_obj) (t : session_token) : entity_obj = (session_api ent).ba_resume ent t

(* ---- faults inside a body, for netsim and the test feature's net ---- *)

(* `{ cut: { after, times }, stall: { after, ms, times }, corrupt: { at,
 * times } }`: applied to a 2xx answer with a body whose request carries a
 * transfer, each kind spending one of its `times` per answer it applies to.
 * Chunks are split at the marks, so a fault falls on its byte. *)
let body_faults (spec : value) (sleep : float -> unit) : value -> value -> value =
  let left = List.map (fun kind ->
      (kind, Atomic.make (match getp spec kind with
           | Map _ as f -> numeric_option (getp f "times") 1
           | _ -> 0))) ["cut"; "stall"; "corrupt"] in
  let rec take n = let k = Atomic.get n in k > 0 && (Atomic.compare_and_set n k (k - 1) || take n) in
  fun fetchdef res ->
    let status = match getp res "status" with Num n -> int_of_float n | _ -> 0 in
    let raw = match getp res "stream", getp res "body" with
      | (Func _ as f), _ | _, (Func _ as f) -> f
      | _, (Str _ as b) -> b
      | _ -> Noval in
    let governed = (match spec with Map _ -> true | _ -> false)
                   && (match getp fetchdef "transfer" with Map _ -> true | _ -> false) in
    if not governed || raw = Noval || status < 200 || 300 <= status then res
    else
      let apply = List.filter_map (fun (kind, n) -> if take n then Some (kind, getp spec kind) else None) left in
      if apply = [] then res
      else begin
        let mark kind key = Option.map (fun f -> numeric_option (getp f key) 0) (List.assoc_opt kind apply) in
        let cut = mark "cut" "after" and stall = mark "stall" "after" and corrupt = mark "corrupt" "at" in
        let ms = match List.assoc_opt "stall" apply with
          | Some f -> float_of_int (numeric_option (getp f "ms") 0) | None -> 0. in
        let next = match raw with
          | Func _ -> (fun () -> match call_vfn raw Noval with
              | Str s -> Some s | Noval | Null -> None | v -> Some (item_text v))
          | Str s -> let given = ref (Some s) in (fun () -> let c = !given in given := None; c)
          | _ -> (fun () -> None) in
        let cut_error n = refused "netsim_cut" ("Simulated connection cut after " ^ string_of_int n ^ " bytes") in
        let at = ref 0 and pending = ref "" and ended = ref false and stalled = ref false in
        let rec pull () =
          if !pending = "" then
            match (if !ended then None else next ()) with
            | None ->
              ended := true;
              (match cut with Some c when c <= !at -> raise (cut_error c) | _ -> Noval)
            | Some c -> pending := c; pull ()
          else begin
            let chunk = !pending in
            let len = String.length chunk in
            let split = List.fold_left (fun acc m -> match m with
                | Some m when !at < m && m < !at + len -> min acc (m - !at)
                | _ -> acc) len [cut; stall] in
            let piece = Bytes.of_string (String.sub chunk 0 split) in
            pending := String.sub chunk split (len - split);
            (match corrupt with
             | Some c when !at <= c && c < !at + split ->
               Bytes.set piece (c - !at) (Char.chr (Char.code (Bytes.get piece (c - !at)) lxor 0xff))
             | _ -> ());
            (match cut with Some c when c <= !at -> raise (cut_error c) | _ -> ());
            (match stall with
             | Some s when not !stalled && s <= !at -> stalled := true; sleep ms
             | _ -> ());
            at := !at + split;
            Str (Bytes.to_string piece)
          end in
        let out = empty_map () in
        List.iter (fun k -> if k <> "body" then setp out k (getp res k)) (keysof res);
        setp out "stream" (Func (fun _ _ _ _ -> pull ()));
        out
      end

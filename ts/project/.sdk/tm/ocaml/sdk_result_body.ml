(* ProjectName SDK utility: result_body *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers
open Sdk_media
open Sdk_clean

let preview_length = 160

(* Whitespace runs as one space, trimmed. *)
let flatten_space (s : string) : string =
  let b = Buffer.create (String.length s) in
  let space = ref false in
  String.iter (fun c ->
      match c with
      | ' ' | '\t' | '\n' | '\r' | '\011' | '\012' -> space := Buffer.length b > 0
      | _ ->
        if !space then (Buffer.add_char b ' '; space := false);
        Buffer.add_char b c) s;
  Buffer.contents b

(* Cleaned whole: a secret the bound would split could leave its prefix. *)
let body_preview (ctx : ctx) (text : value) : string =
  let flat = vstring (clean_util ctx (Str (flatten_space (vstring text)))) in
  let n = String.length flat in
  let rec cut i points =
    if i >= n then flat
    else if Char.code flat.[i] land 0xC0 = 0x80 then cut (i + 1) points
    else if points = preview_length then String.sub flat 0 i ^ "..."
    else cut (i + 1) (points + 1) in
  cut 0 0

let has_json (s : string) : bool =
  let lower = String.lowercase_ascii s in
  let rec from i = i + 4 <= String.length lower && (String.sub lower i 4 = "json" || from (i + 1)) in
  from 0

(* A body that is not JSON. An HTTP failure keeps its own error, with the
 * response described; otherwise the code tells a wrong content type from
 * malformed JSON. *)
let unreadable_body (ctx : ctx) (status : int) (headers : value) (text : value) (sent : value)
    (failed : sdk_error option) : sdk_error =
  let ctype = vstring (header_ci headers "content-type") in
  let agent = vstring (clean_util ctx (Str (vstring (header_ci sent "user-agent")))) in
  (* Only text is quoted: bytes are a file's, by the model or by their type. *)
  let quoted = (match text with Noval | Null -> false | _ -> true)
               && not (is_binary_response ctx.c_point ctype) in
  let detail = "HTTP " ^ string_of_int status ^ ", content-type " ^
               (if ctype = "" then "none" else ctype) ^ ", user-agent " ^
               (if agent = "" then "transport default" else agent) ^
               (if quoted then ", body: " ^ body_preview ctx text else "") in
  match failed with
  | Some e -> e.err_msg <- e.err_msg ^ " (" ^ detail ^ ")"; e
  | None ->
    if ctype = "" || has_json ctype then
      ctx_make_error ctx "response_json_invalid" ("response: body is not valid JSON (" ^ detail ^ ")")
    else
      ctx_make_error ctx "response_content_type"
        ("response: expected JSON, got " ^ ctype ^ " (" ^ detail ^ ")")

(* A body that stopped before its end, named by the failure's kind alone: its
 * message can carry a value. *)
let read_error (ctx : ctx) (status : int) (headers : value) (raised : exn) : sdk_error =
  match raised with
  | Sdk_error_exc e | Body_error e -> e
  | _ ->
    let ctype = vstring (header_ci headers "content-type") in
    ctx_make_error ctx "response_body_read"
      ("response: body could not be read (" ^ Printexc.exn_slot_name raised ^ ") (HTTP " ^
       string_of_int status ^ ", content-type " ^ (if ctype = "" then "none" else ctype) ^ ")")

(* What a transport's json raised, as a call reports it. The exception of each
 * JSON library is of a module named for JSON. *)
let body_error (ctx : ctx) (status : int) (headers : value) (sent : value)
    (failed : sdk_error option) (raised : exn) : sdk_error =
  if has_json (Printexc.exn_slot_name raised) then unreadable_body ctx status headers Noval sent failed
  else match failed with
    | Some e -> e
    | None -> read_error ctx status headers raised

(* What an error answer to a file point is read to; the rest is let go. *)
let error_body_max = 65536

let error_body_text (response : response) : string =
  let b = Buffer.create 1024 in
  let add v = match v with
    | Str s -> Buffer.add_string b (String.sub s 0 (min (String.length s) (error_body_max - Buffer.length b)))
    | _ -> () in
  (try
     match response.rs_stream with
     | Func _ as reader ->
       let rec loop () =
         if Buffer.length b < error_body_max then
           match call_vfn reader Noval with
           | Str _ as v -> add v; loop ()
           | _ -> () in
       loop ()
     | _ -> add response.rs_body
   with _ -> ());
  Sdk_binary.cancel_response response;
  Buffer.contents b

(* An event stream where the model gives JSON. A list keeps its error: a
 * stream is no list of records. *)
let is_event_answer (ctx : ctx) (status : int) (headers : value) : bool =
  ctx.c_op.op_name <> "list"
  && getp (getp ctx.c_point "response") "kind" <> Str "raw"
  && is_event_stream status headers

(* An event stream's text as the record. JSON sent under this type is read as
 * JSON. A stream is read once, so its text comes first. *)
let read_events (ctx : ctx) (response : response) (result : result) : unit =
  let streamed = is_callable response.rs_stream in
  match (if streamed then Noval else try call_json response.rs_json with _ -> Noval) with
  | Noval | Null ->
    (match Sdk_binary.read_text ctx response with
     | exception raised ->
       result.rt_err <- Some (read_error ctx result.rt_status result.rt_headers raised)
     | text ->
       result.rt_text <- text;
       (* The reader takes a word for the literal it starts like: only a map or
        * a list is JSON here. *)
       result.rt_body <- (match (if streamed then Sdk_json.json_read (json_text (vstring text)) else Noval) with
           | (Map _ | List _) as v -> v
           | _ -> Sdk_binary.text_record text
           | exception _ -> Sdk_binary.text_record text))
  | json ->
    result.rt_body <- json;
    (match response.rs_body with Str _ -> result.rt_text <- response.rs_body | _ -> ())

(* Whether the record is an event stream's text, which no response transform
 * reads. *)
let is_event_record (ctx : ctx) (result : result) : bool =
  match ctx.c_response, getp result.rt_body Sdk_binary.raw_body_key with
  | Some response, Str _ -> is_event_answer ctx result.rt_status response.rs_headers
  | _ -> false

let result_body_util (ctx : ctx) : unit =
  match ctx.c_response, ctx.c_result with
  | Some response, Some result
    when getp (getp ctx.c_point "response") "kind" = Str "raw"
      && result.rt_err = None && response.rs_err = None && result.rt_status < 400
      && Option.is_some (cu ctx).u_codec.cd_raw ->
    (match (cu ctx).u_codec.cd_raw with Some read -> read ctx | None -> ())
  | Some response, Some result
    when getp (getp ctx.c_point "response") "binary" = Bool true && result.rt_status >= 400 ->
    let text = error_body_text response in
    if String.trim text <> "" then
      (match Sdk_json.json_read (json_text text) with
       | v -> result.rt_body <- v
       | exception _ -> ());
    result.rt_text <- Str text
  | Some response, Some result
    when result.rt_err = None
      && (is_callable response.rs_stream || not (is_nullish response.rs_body))
      && is_event_answer ctx result.rt_status response.rs_headers ->
    read_events ctx response result
  | Some response, Some result ->
    let sent = match ctx.c_spec with Some sp -> sp.sp_headers | None -> Noval in
    let read =
      if is_callable response.rs_json && (response.rs_json_only || not (is_noval response.rs_body)) then
        match call_json response.rs_json with
        | body -> result.rt_body <- body; true
        | exception raised ->
          result.rt_err <- Some (body_error ctx result.rt_status result.rt_headers sent result.rt_err raised);
          false
      else begin
        if result.rt_err <> None then Sdk_binary.cancel_response response;
        true
      end in
    (match response.rs_body with Str _ -> result.rt_text <- response.rs_body | _ -> ());
    if response.rs_unreadable && read then
      result.rt_err <- Some (unreadable_body ctx result.rt_status result.rt_headers
                               response.rs_body sent result.rt_err)
  | _ -> ()

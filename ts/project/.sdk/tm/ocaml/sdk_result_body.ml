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
    let lower = String.lowercase_ascii ctype in
    let rec has_json i =
      i + 4 <= String.length lower && (String.sub lower i 4 = "json" || has_json (i + 1)) in
    if ctype = "" || has_json 0 then
      ctx_make_error ctx "response_json_invalid" ("response: body is not valid JSON (" ^ detail ^ ")")
    else
      ctx_make_error ctx "response_content_type"
        ("response: expected JSON, got " ^ ctype ^ " (" ^ detail ^ ")")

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
      (match Sdk_json.json_read text with
       | v -> result.rt_body <- v
       | exception _ -> ());
    result.rt_text <- Str text
  | Some response, Some result ->
    if is_callable response.rs_json && not (is_noval response.rs_body) then
      result.rt_body <- call_json response.rs_json
    else if result.rt_err <> None then
      Sdk_binary.cancel_response response;
    (match response.rs_body with Str _ -> result.rt_text <- response.rs_body | _ -> ());
    if response.rs_unreadable then begin
      let sent = match ctx.c_spec with Some sp -> sp.sp_headers | None -> Noval in
      result.rt_err <- Some (unreadable_body ctx result.rt_status result.rt_headers
                               response.rs_body sent result.rt_err)
    end
  | _ -> ()

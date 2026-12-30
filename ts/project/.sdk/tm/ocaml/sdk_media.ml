(* ProjectName SDK utility: media *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers

(* ---- media ----
 * The media types a point declares: `response` (the model's `rs`) for the
 * Accept header, and `body` (the model's `rb`) for the request body. *)

(* header lookup (case-insensitive) over a struct map *)
let header_ci (headers : value) (name : string) : value =
  let lname = String.lowercase_ascii name in
  let ks = keysof headers in
  let rec go = function
    | [] -> Noval
    | k :: rest -> if String.lowercase_ascii k = lname then getp headers k else go rest
  in
  go ks

(* The data key holding a raw request body. Like `$action`, it can never be a
 * declared argument name. *)
let raw_body_key = "$body"

(* A type whose body is text: none declared, text/*, or a structured text
 * format. A body of any other type is bytes, which no message quotes. *)
let is_text_media (media : string) : bool =
  let base = match String.index_opt media ';' with
    | Some i -> String.sub media 0 i
    | None -> media in
  let m = String.lowercase_ascii (String.trim base) in
  m = "" || (String.length m >= 5 && String.sub m 0 5 = "text/")
  || List.exists (substr_contains m)
    ["json"; "xml"; "html"; "javascript"; "ecmascript"; "yaml"; "urlencoded"; "graphql"]

(* A response whose body is bytes: by the model, or by the type it declares. *)
let is_binary_response (point : value) (ctype : string) : bool =
  getp (getp point "response") "binary" = Bool true || not (is_text_media ctype)

(* A body's text as the JSON reader takes it, without a byte-order mark at its
 * start. *)
let json_text (text : string) : string =
  if String.length text >= 3 && String.sub text 0 3 = "\xEF\xBB\xBF"
  then String.sub text 3 (String.length text - 3) else text

(* A server's event stream: text, and no record. A 204 or a 304 has no body. *)
let is_event_stream (status : int) (headers : value) : bool =
  status < 400 && status <> 204 && status <> 304
  && Sdk_binary.essence (vstring (header_ci headers "content-type")) = "text/event-stream"

let is_json_media (media : string) : bool =
  let base = match String.index_opt media ';' with
    | Some i -> String.sub media 0 i
    | None -> media in
  let m = String.lowercase_ascii (String.trim base) in
  let n = String.length m in
  m = "application/json" || m = "text/json"
  || (n >= 5 && String.sub m (n - 5) 5 = "+json")

(* Every response type a point declares, in model order. *)
let declared_media (point : value) : string list =
  let res = getp point "response" in
  let alts = match getp res "alternatives" with
    | List r -> List.map (fun alt -> getp alt "media") !r
    | _ -> [] in
  List.filter_map (function Str m when m <> "" -> Some m | _ -> None) (getp res "media" :: alts)

(* The declared type a call names with ctrl.accept, in its declared spelling. *)
let chosen_media (point : value) (accept : string) : string option =
  let want = String.lowercase_ascii (String.trim accept) in
  List.find_opt (fun m -> String.lowercase_ascii m = want) (declared_media point)

(* The declared JSON type alone, else every declared type in the model's
 * order; nothing when no success response declares a body. *)
let accept_of (point : value) : string option =
  let res = getp point "response" in
  match getp res "media" with
  | Str media when media <> "" ->
    (match getp res "kind" with
     | Str "json" -> Some media
     | _ ->
       let others = match getp res "alternatives" with
         | List r ->
           List.filter_map (fun alt -> match getp alt "media" with
               | Str m when m <> "" -> Some m
               | _ -> None) !r
         | _ -> [] in
       Some (String.concat ", " (media :: others)))
  | _ -> None

let is_raw_request (point : value) : bool =
  match getp (getp point "body") "kind" with Str "raw" -> true | _ -> false

let is_json_request (point : value) : bool =
  match getp (getp point "body") "kind" with Str "json" -> true | _ -> false

let has_media_header (headers : value) (name : string) : bool =
  List.exists (fun k -> String.lowercase_ascii k = name) (keysof headers)

(* A caller's accept wins. A declared request type replaces each JSON
 * content-type, the SDK default, and leaves any other the caller set. *)
let media_headers (point : value) (headers : value) : unit =
  (match accept_of point with
   | Some accept when not (has_media_header headers "accept") ->
     setp headers "accept" (Str accept)
   | _ -> ());
  let body = getp point "body" in
  match getp body "kind", getp body "media" with
  | Str ("raw" | "json"), Str media when media <> "" ->
    List.iter (fun k ->
        match getp headers k with
        | Str v when String.lowercase_ascii k = "content-type" && is_json_media v ->
          ignore (delprop headers (Str k))
        | _ -> ())
      (keysof headers);
    if not (has_media_header headers "content-type") then
      setp headers "content-type" (Str media)
  | _ -> ()

let raw_body (reqdata : value) : value = getp reqdata raw_body_key

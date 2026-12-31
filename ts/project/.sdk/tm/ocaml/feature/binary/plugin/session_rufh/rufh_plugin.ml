(* ProjectName SDK binary feature, session-rufh plugin: "Resumable Uploads
 * for HTTP", pinned to draft-ietf-httpbis-resumable-upload-16 (interop
 * version 11). Appends carry Upload-Offset and Upload-Complete, the last one
 * true, and a server's Upload-Limit max-append-size bounds each. *)

open Sdk_types

let revision = "draft-ietf-httpbis-resumable-upload-16"

let interop_version = "11"

let append_type = "application/partial-upload"

let header (headers : (string * string) list) (name : string) : string =
  Option.value (List.assoc_opt name headers) ~default:""

(* A value without the parameters a structured field may carry. *)
let bare_item (text : string) : string =
  String.trim (match String.index_opt text ';' with Some i -> String.sub text 0 i | None -> text)

(* Digits only; a value past this platform's integer does not fit. *)
let integer (headers : (string * string) list) (name : string) : stated_int =
  let bare = Voxgig_struct.Str (bare_item (header headers name)) in
  match Sdk_binary.header_integer (Sdk_helpers.jo [(name, bare)]) name with
  | Sdk_binary.Undeclared -> Not_stated
  | Sdk_binary.Unfit -> Unfit_int
  | Sdk_binary.Declared n -> Stated n

(* Upload-Complete is a structured boolean; anything else says nothing. *)
let complete_of (headers : (string * string) list) : bool option =
  match bare_item (header headers "upload-complete") with
  | "?1" -> Some true
  | "?0" -> Some false
  | _ -> None

(* Upload-Limit is a structured dictionary; only max-append-size bounds an
 * append, and zero is no limit. *)
let limit_of (headers : (string * string) list) : int option =
  List.find_map (fun item ->
      match String.index_opt item '=' with
      | Some i when String.trim (String.sub item 0 i) = "max-append-size" ->
        (match Sdk_binary.digits_int (bare_item (String.sub item (i + 1) (String.length item - i - 1))) with
         | Some n when 0 < n -> Some n
         | _ -> None)
      | _ -> None) (String.split_on_char ',' (header headers "upload-limit"))

let plugin () : binary_plugin =
  Session_plugin {
    sp_name = "session-rufh";
    sp_dialect = "ietf";
    sp_revision = revision;
    sp_offset_headers = (fun () -> [("upload-draft-interop-version", interop_version)]);
    sp_append_headers = (fun offset _length last ->
        [("upload-draft-interop-version", interop_version); ("upload-offset", string_of_int offset);
         ("upload-complete", if last then "?1" else "?0"); ("content-type", append_type)]);
    sp_offset_of = (fun h -> integer h "upload-offset");
    sp_size_of = (fun h -> integer h "upload-length");
    sp_limit_of = Some limit_of;
    sp_complete_of = Some complete_of;
  }

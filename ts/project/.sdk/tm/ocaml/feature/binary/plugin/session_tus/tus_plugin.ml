(* ProjectName SDK binary feature, session-tus plugin: tus 1.0.0, the core
 * protocol. The client sends Tus-Resumable on every request, appends with
 * Upload-Offset, and reads the offset back from the answer. No extension is
 * asked for. *)

open Sdk_types

let tus_version = "1.0.0"

let append_type = "application/offset+octet-stream"

(* Digits only; a value past this platform's integer does not fit. *)
let integer (headers : (string * string) list) (name : string) : stated_int =
  match Sdk_binary.header_integer (Sdk_helpers.jo (List.map (fun (k, v) -> (k, Voxgig_struct.Str v)) headers)) name with
  | Sdk_binary.Undeclared -> Not_stated
  | Sdk_binary.Unfit -> Unfit_int
  | Sdk_binary.Declared n -> Stated n

let plugin () : binary_plugin =
  Session_plugin {
    sp_name = "session-tus";
    sp_dialect = "tus";
    sp_revision = "tus 1.0.0";
    sp_offset_headers = (fun () -> [("tus-resumable", tus_version)]);
    sp_append_headers = (fun offset _length _last ->
        [("tus-resumable", tus_version); ("upload-offset", string_of_int offset);
         ("content-type", append_type)]);
    sp_offset_of = (fun h -> integer h "upload-offset");
    sp_size_of = (fun h -> integer h "upload-length");
    sp_limit_of = None;
    sp_complete_of = None;
  }

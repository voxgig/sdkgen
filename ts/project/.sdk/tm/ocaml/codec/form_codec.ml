(* ProjectName SDK form codec: application/x-www-form-urlencoded. *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers

let form_media = "application/x-www-form-urlencoded"

(* Alphanumerics and `*-._` as they are, a space as `+`, every other byte
 * as %HH. *)
let escape (bytes : string) : string =
  let b = Buffer.create (String.length bytes) in
  String.iter (fun c ->
      match c with
      | '0'..'9' | 'A'..'Z' | 'a'..'z' | '*' | '-' | '.' | '_' -> Buffer.add_char b c
      | ' ' -> Buffer.add_char b '+'
      | c -> Buffer.add_string b (Printf.sprintf "%%%02X" (Char.code c))) bytes;
  Buffer.contents b

(* A stream or a file is refused here: a form body is built whole. *)
let value_bytes (name : string) (l : lifted) : (string, sdk_error) Stdlib.result =
  match l with
  | LSource s when Sdk_binary.in_memory s -> Ok s.bs_data
  | LSource _ ->
    Error (mk_error "binary_source_refused"
             ("The form field \"" ^ name ^
              "\" holds a Blob or a stream, which a form body cannot carry: pass its bytes."))
  | LValue v -> Ok (Sdk_binary.item_text v)

let encode (ctx : ctx) (data : value) (lifted : (string * lifted) list)
  : (string * encoded_body, sdk_error) Stdlib.result =
  let body = getp ctx.c_point "body" in
  let rec pairs acc = function
    | [] -> Ok (List.rev acc)
    | (it : Sdk_binary.body_item) :: rest ->
      (match value_bytes it.it_name it.it_value with
       | Error e -> Error e
       | Ok v -> pairs ((escape it.it_name ^ "=" ^ escape v) :: acc) rest) in
  let media = match getp body "media" with Str m when m <> "" -> m | _ -> form_media in
  match pairs [] (Sdk_binary.body_items body data lifted) with
  | Error e -> Error e
  | Ok items -> Ok (media, EBytes (String.concat "&" items))

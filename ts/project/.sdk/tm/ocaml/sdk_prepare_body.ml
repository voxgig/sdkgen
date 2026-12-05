(* ProjectName SDK utility: prepare_body *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers
open Sdk_media

(* A list, load or remove routed to a method with a body sends the match
 * fields that body declares, never a path parameter, and never a header,
 * cookie or query argument the body does not also declare as a field. *)
let match_body (ctx : ctx) (fields : value list) : value =
  let point = ctx.c_point in
  let arg_names kind keep =
    match getp (getp point "args") kind with
    | List r ->
      List.filter_map (fun ad ->
          match getp ad "name" with Str n when keep ad -> Some n | _ -> None) !r
    | _ -> []
  in
  let unkept ad = match getp ad "field" with Bool true -> false | _ -> true in
  let routed =
    (match getp point "params" with
     | List r -> List.filter_map (function Str s -> Some s | _ -> None) !r
     | _ -> [])
    @ arg_names "params" (fun _ -> true)
    @ List.concat_map (fun kind -> arg_names kind unkept) ["header"; "cookie"; "query"]
  in
  let body = empty_map () in
  List.iter (function
      | Str name when name <> "$action" && not (List.mem name routed) ->
        (match getp ctx.c_reqmatch name with
         | Noval | Null -> ()
         | v -> setp body name v)
      | _ -> ()) fields;
  body

(* The encoded body, with its content type replacing any the headers carry:
 * a multipart boundary is the encoder's alone to choose. *)
let encode_body (ctx : ctx) (kind : string) (data : value) : value =
  let u = cu ctx in
  let encoder = if kind = "form" then u.u_codec.cd_form else u.u_codec.cd_multipart in
  match encoder with
  | None ->
    raise (Body_error (mk_error "body_codec_missing"
                         ("This SDK was generated without a " ^ kind ^ " encoder.")))
  | Some encode ->
    let lifted = Option.value ctx.c_sources ~default:[] in
    match encode ctx data lifted with
    | Error err -> raise (Body_error err)
    | Ok (ctype, body) ->
      (match ctx.c_spec with
       | Some sp ->
         List.iter (fun k ->
             if String.lowercase_ascii k = "content-type" then ignore (delprop sp.sp_headers (Str k)))
           (keysof sp.sp_headers);
         setp sp.sp_headers "content-type" (Str ctype)
       | None -> ());
      Str body

(* A refusal raises Body_error, which make_spec turns into the operation's
 * error. *)
let prepare_body_util (ctx : ctx) : value =
  if ctx.c_op.op_input <> "data" then
    (match getp ctx.c_point "fields" with
     | List { contents = _ :: _ as fields } -> match_body ctx fields
     | _ -> Noval)
  else begin
    (match Sdk_binary.lift_sources ctx with Some err -> raise (Body_error err) | None -> ());
    let lifted = Option.value ctx.c_sources ~default:[] in
    if is_raw_request ctx.c_point then
      (match List.assoc_opt raw_body_key lifted with
       | Some (LSource s) -> Str s.bs_data
       | Some (LValue v) -> v
       | None -> Noval)
    else begin
      let body = (cu ctx).u_transform_request ctx in
      match getp (getp ctx.c_point "body") "kind" with
      | Str ("form" | "multipart" as kind) -> encode_body ctx kind body
      | _ -> body
    end
  end

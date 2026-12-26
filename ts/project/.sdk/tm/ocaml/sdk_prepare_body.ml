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

(* A body that streams from its sources travels on the spec, as sp_body is a
 * value and holds no reader. *)
let set_plan (ctx : ctx) (plan : body_plan) : value =
  (match ctx.c_spec with Some sp -> sp.sp_plan <- Some plan | None -> ());
  Noval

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
      (match body with
       | EBytes b -> Str b
       | EPlan plan -> set_plan ctx plan)

(* A caller's bare reader given as the raw body, not a stream source: read
 * into memory before the first attempt, within maxBuffer, so that a retry
 * sends the same bytes. Past the bound the read stops before any request. *)
let read_within (ctx : ctx) (reader : value) : value =
  let limit = Sdk_option.entry "limit.buffer" in
  let max = match Sdk_option.option ctx limit with
    | Num n -> int_of_float n
    | _ -> (match Sdk_option.walk (Sdk_schema.opt_spec_value ()) limit.oe_keys with
        | Num n -> int_of_float n | _ -> 16777216) in
  let b = Buffer.create 1024 in
  let rec go () =
    match call_vfn reader Noval with
    | Str c ->
      Buffer.add_string b c;
      if Buffer.length b > max then
        raise (Body_error (mk_error "binary_too_large"
                             ("A stream given as the body is read into memory before it is sent, and this one is longer than " ^ limit.oe_path ^ " (" ^
                              string_of_int max ^ " bytes): send it as Sdk_binary.stream client reader, which the binary feature streams.")));
      go ()
    | _ -> () in
  go ();
  Str (Buffer.contents b)

(* The definition declares no body, so one goes out only where the call gives
 * more than the operation's arguments. Without one, no content type is left to
 * declare it. *)
let undeclared_body (ctx : ctx) (body : value) : value =
  if not (isempty body) then body
  else begin
    (match ctx.c_spec with
     | Some sp when not (List.mem (Sdk_prepare_headers.placed "header" "content-type")
                           (Sdk_prepare_headers.own_names ctx)) ->
       Sdk_prepare_headers.drop_headers sp.sp_headers ["content-type"]
     | _ -> ());
    Noval
  end

(* A refusal raises Body_error, which make_spec turns into the operation's
 * error. *)
let prepare_body_util (ctx : ctx) : value =
  let kind = getp (getp ctx.c_point "body") "kind" in
  let body =
    if ctx.c_op.op_input <> "data" then
      (match getp ctx.c_point "fields" with
       | List { contents = _ :: _ as fields } -> match_body ctx fields
       | _ -> Noval)
    else begin
      (match Sdk_binary.lift_sources ctx with Some err -> raise (Body_error err) | None -> ());
      let lifted = Option.value ctx.c_sources ~default:[] in
      if is_raw_request ctx.c_point then
        (match List.assoc_opt raw_body_key lifted with
         | Some (LSource s) when Sdk_binary.in_memory s -> Str s.bs_data
         | Some (LSource s) -> set_plan ctx { bp_parts = [PSource s]; bp_type = s.bs_type; bp_failure = None }
         | Some (LValue (Func _ as reader)) -> read_within ctx reader
         | Some (LValue v) -> v
         | None -> Noval)
      else begin
        let data = (cu ctx).u_transform_request ctx in
        match kind with
        | Str ("form" | "multipart" as kind) -> encode_body ctx kind data
        | _ -> data
      end
    end in
  match kind with
  | Str "none" -> undeclared_body ctx body
  | _ -> body

(* ProjectName SDK utility: prepare_headers *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers
open Sdk_media
open Sdk_param

(* The form style of a cookie parameter: a list repeats the name, a map sends
 * its own keys, and every value is percent-encoded. *)
let cookie_pair (wire : string) (v : value) : string =
  let esc x = escurl_s (wire_text x) in
  let pairs = match v with
    | List items -> List.map (fun item -> wire ^ "=" ^ esc item) !items
    | Map _ -> List.map (fun k -> escurl_s k ^ "=" ^ esc (getp v k)) (keysof v)
    | _ -> [wire ^ "=" ^ esc v] in
  String.concat "; " pairs

(* Removes the headers of these lower-case names, whatever their own case. *)
let drop_headers (headers : value) (names : string list) : unit =
  List.iter (fun key ->
      if List.mem (String.lowercase_ascii key) names then ignore (delprop headers (Str key)))
    (keysof headers)

(* The control of a direct call, with the headers it passes beside it over the control's own. *)
let direct_ctrl (fetchargs : value) : value =
  let put into from = List.iter (fun key -> setp into key (getp from key)) (keysof from) in
  let copied given =
    let out = empty_map () in
    (match given with Map _ -> put out given | _ -> ());
    out in
  let ctrl = copied (getp fetchargs "ctrl") in
  (match getp fetchargs "headers" with
   | Map _ as own ->
     let headers = copied (getp ctrl "headers") in
     drop_headers headers (List.map String.lowercase_ascii (keysof own));
     put headers own;
     setp ctrl "headers" headers
   | _ -> ());
  ctrl

(* The cookies these headers send, however the header is spelled, less the named ones. *)
let sent_cookies (headers : value) (names : string list) : string list =
  List.concat_map (fun (key, v) ->
      match v with
      | Str cookies when "cookie" = String.lowercase_ascii key -> cookie_keep cookies names
      | _ -> [])
    (items_pairs headers)

let set_cookies (headers : value) (cookies : string list) : unit =
  drop_headers headers ["cookie"];
  if [] <> cookies then setp headers "cookie" (Str (String.concat "; " cookies))

(* A name after the place it is sent in. A header's has no case; a cookie's and
 * a query parameter's have one. *)
let placed (where : string) (name : string) : string =
  where ^ ":" ^ (if "header" = where then String.lowercase_ascii name else name)

let parted (pair : string) : string * string =
  match String.index_opt pair '=' with
  | Some at ->
    (String.trim (String.sub pair 0 at),
     String.trim (String.sub pair (at + 1) (String.length pair - at - 1)))
  | None -> (String.trim pair, "")

(* The names, decoded, and the values of the query a path holds. *)
let path_query (path : string) : (string * string) list =
  let (_, query, _) = part_url path in
  let pairs = if "" = query then []
    else String.split_on_char '&' (String.sub query 1 (String.length query - 1)) in
  List.map (fun pair -> let (name, v) = parted pair in (pct_decode name, v))
    (List.filter (fun pair -> "" <> pair) pairs)

let names_in (headers : value) (query : value) (path : string) : string list =
  let held where from =
    List.filter_map (fun (key, v) -> if given v then Some (placed where key) else None)
      (items_pairs from) in
  held "header" headers @ held "query" query
  @ List.map (fun cookie -> placed "cookie" (fst (parted cookie))) (sent_cookies headers [])
  @ List.map (fun (name, _) -> placed "query" name) (path_query path)

(* A header's value as the text that goes out. *)
let header_text (name : string) (v : value) : string =
  String.concat (if "cookie" = String.lowercase_ascii name then "; " else ",") (simple_items v)

(* A call's own headers, each value as the text that goes out. A null stays,
 * since it drops the client's header of its name. *)
let call_headers (ctx : ctx) : value =
  jo (List.map (fun (name, v) -> (name, if given v then Str (header_text name v) else v))
        (items_pairs ctx.c_ctrl.ctrl_headers))

(* An argument that the entity's match holds gives way to the call's own headers. *)
let carried_args (ctx : ctx) (kind : string) : (string * value) list =
  let headers = call_headers ctx in
  let own = List.map (placed "header") (keysof headers)
            @ List.map (fun cookie -> placed "cookie" (fst (parted cookie))) (sent_cookies headers []) in
  List.filter_map (fun (_, wire, v, held) ->
      if given v && not (held && List.mem (placed kind wire) own) then Some (wire, v) else None)
    (call_args ctx kind)

(* The names a call passes itself: in its headers, in the header and cookie
 * arguments its operation declares, and in the query of a direct call or of
 * the path. A query argument gives way to the client's credential: the types
 * name it, so a call may pass a placeholder there. *)
let own_names (ctx : ctx) : string list =
  let declared where =
    List.concat_map (fun (wire, v) ->
        if "cookie" = where then
          List.map (fun cookie -> placed where (fst (parted cookie))) (cookie_keep (cookie_pair wire v) [])
        else [placed where wire])
      (carried_args ctx where) in
  let direct = Option.value ~default:Noval (scratch_get ctx "direct") in
  let path = match getp direct "path", getp ctx.c_point "orig" with
    | Str path, _ | _, Str path -> path
    | _ -> "" in
  declared "header" @ declared "cookie" @ names_in (call_headers ctx) (getp direct "query") path

(* The names what the request carries is sent under. *)
let sent_names (ctx : ctx) : string list =
  match ctx.c_spec with
  | Some spec -> names_in spec.sp_headers spec.sp_query spec.sp_path
  | None -> []

let config_sets (ctx : ctx) : value list =
  match getp ctx.c_config "sets" with List r -> !r | _ -> []

let scheme_names (ctx : ctx) (schemes : value list) (lone : bool) : string list =
  let asked = if lone then Sdk_option.option ctx (Sdk_option.entry "auth.name") else Noval in
  List.concat_map (fun scheme ->
      let auth = getp scheme "auth" in
      let (where, names) =
        if getp scheme "kind" = Str "hmac" then ("header", [getp (getp scheme "hmac") "header"])
        else ((match getp auth "in" with Str where when where <> "" -> where | _ -> "header"),
              [getp auth "name"; asked]) in
      List.filter_map (function
          | Str name when name <> "" -> Some (placed where name)
          | _ -> None) names)
    schemes

(* The names these sets and the client's own send a credential under. *)
let credential_names (ctx : ctx) (sets : value list) : string list =
  let schemes = Sdk_option.schemes_of (Sdk_option.declared_set ctx) in
  scheme_names ctx schemes (1 = List.length schemes)
  @ List.concat_map (fun set -> scheme_names ctx (Sdk_option.schemes_of set) false) sets

(* Whether one of these names is one the scheme sends under. *)
let carries (ctx : ctx) (scheme : value) (lone : bool) (names : string list) : bool =
  List.exists (fun name -> List.mem name names) (scheme_names ctx [scheme] lone)

(* Beside a credential of the client's, what the caller set under a scheme's
 * name stays only where the call passes it or its scheme lacks a credential.
 * Takes the rest out of the headers, and returns the query parameters that go. *)
let drop_caller (ctx : ctx) (headers : value) (own : string list)
    (lacking : value list) : string list =
  let lone = 1 = List.length (Sdk_option.schemes_of (Sdk_option.declared_set ctx)) in
  let kept = own @ scheme_names ctx lacking lone in
  let first = List.filteri (fun i _ -> 0 = i) (config_sets ctx) in
  let gone = List.filter (fun name -> not (List.mem name kept)) (credential_names ctx first) in
  let gone_from where =
    let lead = String.length where + 1 in
    List.filter_map (fun name ->
        if String.starts_with ~prefix:(where ^ ":") name
        then Some (String.sub name lead (String.length name - lead)) else None) gone in
  drop_headers headers (gone_from "header");
  let cookies = sent_cookies headers (gone_from "cookie") in
  if List.length cookies < List.length (sent_cookies headers []) then set_cookies headers cookies;
  gone_from "query"

let register_named (ctx : ctx) (names : string list) (where : string) (name : string) (values : value list) : unit =
  if List.mem (placed where name) names then
    List.iter (fun v -> if given v then (cu ctx).u_clean_add ctx (wire_text v)) values

(* Registers what the query of a URL or a path carries under a scheme's name. *)
let register_query (ctx : ctx) (url : string) (params : value) : unit =
  let names = credential_names ctx (config_sets ctx) in
  List.iter (fun (name, text) ->
      let values =
        if String.starts_with ~prefix:"{" text && String.ends_with ~suffix:"}" text
        then [getp params (String.sub text 1 (String.length text - 2))]
        else [Str text; Str (pct_decode text)] in
      register_named ctx names "query" name values)
    (path_query url)

(* A value the caller sends under a scheme's name is a credential: a redirect to
 * another origin and a cleaned copy drop only what the registry knows. A
 * parameter the call does not pass itself may yet give way to what the secrets
 * feature resolves, so that feature registers those it leaves. *)
let register_caller (ctx : ctx) (own : string list) : unit =
  let register names spec =
    List.iter (fun (name, v) -> register_named ctx names "header" name [v]) (items_pairs spec.sp_headers);
    List.iter (fun cookie ->
        let (name, text) = parted cookie in
        register_named ctx names "cookie" name [Str text; Str (pct_decode text)])
      (sent_cookies spec.sp_headers []);
    let resolves = Sdk_option.feature_option ctx "secrets" "active" = Bool true in
    List.iter (fun (name, v) ->
        if not resolves || List.mem (placed "query" name) own then register_named ctx names "query" name [v])
      (items_pairs spec.sp_query);
    register_query ctx spec.sp_path spec.sp_params in
  Option.iter (register (credential_names ctx (config_sets ctx))) ctx.c_spec

let prepare_headers_util (ctx : ctx) : value =
  let out = match clone (Sdk_option.option ctx (Sdk_option.entry "headers")) with
    | Map _ as m -> m
    | _ -> empty_map () in
  (* A call's own headers replace the client's of the same name, whatever its case. *)
  let call = call_headers ctx in
  Sdk_clean.clean_add_sensitive ctx (jo [("headers", call)]);
  List.iter (fun (name, v) ->
      drop_headers out [String.lowercase_ascii name];
      if given v then setp out name v)
    (items_pairs call);
  media_headers ctx.c_point out;
  (* A header argument replaces a default of the same name, whatever its case. *)
  List.iter (fun (wire, v) ->
      let key = String.lowercase_ascii wire in
      drop_headers out [key];
      setp out key (Str (header_text wire v)))
    (carried_args ctx "header");
  (* A cookie argument travels in the cookie header, form serialized and
   * percent-encoded, replacing a same-named cookie the caller's headers send. *)
  let args = carried_args ctx "cookie" in
  let names = List.concat_map (fun (wire, v) ->
      match v with Map _ -> List.map escurl_s (keysof v) | _ -> [wire]) args in
  let spelled = List.filter (fun key -> "cookie" = String.lowercase_ascii key) (keysof out) in
  (* One cookie header goes out, however often the caller spells its name. *)
  if [] <> names || 1 < List.length spelled then begin
    let pairs = List.map (fun (wire, v) -> cookie_pair wire v) args in
    set_cookies out (sent_cookies out names @ List.filter (fun pair -> "" <> pair) pairs)
  end;
  out

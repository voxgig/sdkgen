(* ProjectName SDK utility: prepare_headers *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers
open Sdk_media
open Sdk_param

(* The form style of a cookie parameter: a list repeats the name, a map sends
 * its own keys, and every value is percent-encoded. *)
let cookie_pair (wire : string) (v : value) : string =
  let esc x = escurl_s (stringify x) in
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

(* The lower-case names of the headers a call passes itself. *)
let own_headers (ctx : ctx) : string list =
  let given = function Noval | Null -> false | _ -> true in
  let args = List.filter (fun (_, _, v) -> given v) (call_args ctx "header") in
  let call = ctx.c_ctrl.ctrl_headers in
  List.map String.lowercase_ascii
    (List.map (fun (_, wire, _) -> wire) args
     @ List.filter (fun key -> given (getprop_raw call key)) (keysof call))

let config_sets (ctx : ctx) : value list =
  match getp ctx.c_config "sets" with List r -> !r | _ -> []

(* The schemes of the API's first set. *)
let first_schemes (ctx : ctx) : value list =
  match config_sets ctx with first :: _ -> Sdk_option.schemes_of first | [] -> []

(* The lower-case names of the headers the schemes send a credential in. *)
let scheme_headers (ctx : ctx) (schemes : value list) (lone : bool) : string list =
  let asked = if lone then Sdk_option.option ctx (Sdk_option.entry "auth.name") else Noval in
  List.concat_map (fun scheme ->
      let auth = getp scheme "auth" in
      let names =
        if getp scheme "kind" = Str "hmac" then [getp (getp scheme "hmac") "header"]
        else match getp auth "in" with
          | Str where when where <> "" && where <> "header" -> []
          | _ -> [getp auth "name"; asked] in
      List.filter_map (function
          | Str name when name <> "" -> Some (String.lowercase_ascii name)
          | _ -> None) names)
    schemes

(* Whether one of these header names is one the scheme sends its credential in. *)
let carries (ctx : ctx) (scheme : value) (lone : bool) (held : string list) : bool =
  List.exists (fun name -> List.mem name held) (scheme_headers ctx [scheme] lone)

(* Beside a credential of the client's, a caller's header under a scheme's name
 * stays only where the call passes it or its scheme lacks a credential. *)
let drop_caller_headers (ctx : ctx) (headers : value) (own : string list)
    (lacking : value list) : unit =
  let schemes = Sdk_option.schemes_of (Sdk_option.declared_set ctx) in
  let lone = 1 = List.length schemes in
  let kept = own @ scheme_headers ctx lacking lone in
  let names = scheme_headers ctx (first_schemes ctx) false @ scheme_headers ctx schemes lone in
  drop_headers headers (List.filter (fun name -> not (List.mem name kept)) names)

(* A redirect to another origin drops only the headers the registry knows. *)
let register_headers (ctx : ctx) : unit =
  let headers = match ctx.c_spec with Some spec -> spec.sp_headers | None -> Noval in
  let schemes = Sdk_option.schemes_of (Sdk_option.declared_set ctx) in
  let names = scheme_headers ctx schemes (1 = List.length schemes)
    @ List.concat_map (fun set -> scheme_headers ctx (Sdk_option.schemes_of set) false)
        (config_sets ctx) in
  List.iter (fun key ->
      match getprop_raw headers key with
      | Noval | Null -> ()
      | v -> if List.mem (String.lowercase_ascii key) names then
          (cu ctx).u_clean_add ctx (stringify v))
    (keysof headers)

let prepare_headers_util (ctx : ctx) : value =
  let out = match clone (Sdk_option.option ctx (Sdk_option.entry "headers")) with
    | Map _ as m -> m
    | _ -> empty_map () in
  (* A call's own headers replace the client's of the same name, whatever its case. *)
  (match ctx.c_ctrl.ctrl_headers with
   | Map _ as call ->
     Sdk_clean.clean_add_sensitive ctx (jo [("headers", call)]);
     List.iter (fun name ->
         drop_headers out [String.lowercase_ascii name];
         match getprop_raw call name with
         | Noval | Null -> ()
         | v -> setp out name v)
       (keysof call)
   | _ -> ());
  media_headers ctx.c_point out;
  (* A header argument replaces a default of the same name, whatever its
   * case. *)
  List.iter (fun (_, wire, v) ->
      match v with
      | Noval | Null -> ()
      | v ->
        let key = String.lowercase_ascii wire in
        drop_headers out [key];
        setp out key (Str (stringify v)))
    (call_args ctx "header");
  (* A cookie argument travels in the cookie header, form serialized and
   * percent-encoded, replacing a cookie of the same name among those the
   * caller's headers already send. *)
  let sent = List.filter (fun (_, _, v) -> match v with Noval | Null -> false | _ -> true)
      (call_args ctx "cookie") in
  if sent <> [] then begin
    let names = List.concat (List.map (fun (_, wire, v) ->
        match v with Map _ -> List.map escurl_s (keysof v) | _ -> [wire]) sent) in
    let given = List.filter (fun k -> String.lowercase_ascii k = "cookie") (keysof out) in
    let kept = List.concat (List.map (fun k ->
        match getp out k with
        | Str s -> cookie_keep s names
        | _ -> []) given) in
    List.iter (fun k -> ignore (delprop out (Str k))) given;
    let pairs = List.filter_map (fun (_, wire, v) ->
        match cookie_pair wire v with "" -> None | pair -> Some pair) sent in
    if kept @ pairs <> [] then setp out "cookie" (Str (String.concat "; " (kept @ pairs)))
  end;
  out

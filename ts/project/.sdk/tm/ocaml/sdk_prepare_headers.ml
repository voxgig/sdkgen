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

let prepare_headers_util (ctx : ctx) : value =
  let options = client_options_map (cc ctx) in
  let out =
    match getp options "headers" with
    | Noval -> empty_map ()
    | h -> (match clone h with Map _ as m -> m | _ -> empty_map ())
  in
  media_headers ctx.c_point out;
  (* A header argument replaces a default of the same name, whatever its
   * case. *)
  List.iter (fun (_, wire, v) ->
      match v with
      | Noval | Null -> ()
      | v ->
        let key = String.lowercase_ascii wire in
        List.iter (fun k ->
            if String.lowercase_ascii k = key then ignore (delprop out (Str k)))
          (keysof out);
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

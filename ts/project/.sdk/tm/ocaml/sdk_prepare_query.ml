(* ProjectName SDK utility: prepare_query *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers
open Sdk_param

let prepare_query_util (ctx : ctx) : value =
  let reqmatch = match ctx.c_reqmatch with Map _ as m -> m | _ -> empty_map () in
  let params =
    match getp ctx.c_point "params" with List r -> !r | _ -> []
  in
  (* A path parameter travels in the path. The generated config lists them as
   * args.params, which prepare_params reads; params is the older list. *)
  let arg_names =
    match getp (getp ctx.c_point "args") "params" with
    | List r -> List.map (fun pd -> getp pd "name") !r
    | _ -> []
  in
  (* A header or cookie parameter travels in the headers, which
   * prepare_headers fills, and a field the point's body declares travels in
   * the body, which prepare_body fills, unless a query parameter shares its
   * name: then both are sent. *)
  let declared =
    match getp (getp ctx.c_point "args") "query" with
    | List r -> List.map (fun qd -> getp qd "name") !r
    | _ -> []
  in
  let header_names =
    match getp (getp ctx.c_point "args") "header" with
    | List r -> List.map (fun hd -> getp hd "name") !r
    | _ -> []
  in
  let cookie_names =
    match getp (getp ctx.c_point "args") "cookie" with
    | List r -> List.map (fun cd -> getp cd "name") !r
    | _ -> []
  in
  let fields = match getp ctx.c_point "fields" with List r -> !r | _ -> [] in
  let elsewhere =
    List.filter (fun n -> not (List.mem n declared)) (header_names @ cookie_names @ fields) in
  let params = params @ arg_names @ elsewhere in
  let contains_param s = List.exists (fun v -> match v with Str x -> x = s | _ -> false) params in
  (* A query parameter travels under the name the definition gives it, its
   * orig, which the model may have renamed for the caller. *)
  let wire =
    match getp (getp ctx.c_point "args") "query" with
    | List r ->
      List.filter_map (fun qd ->
          match getp qd "name", getp qd "orig" with
          | Str n, Str o when o <> "" -> Some (n, o)
          | _ -> None) !r
    | _ -> []
  in
  let wire_name k = match List.assoc_opt k wire with Some o -> o | None -> k in
  let out = empty_map () in
  List.iter (fun k ->
      let v = getp reqmatch k in
      if not (is_noval v) && k <> "$action" && not (contains_param k) then
        setp out (wire_name k) v)
    (keysof reqmatch);
  (* A create or update passes its query arguments in its data, and the
   * client's params option gives one the call does not. *)
  List.iter (fun (name, orig, given, _held) ->
      if not (contains_param name) then begin
        let v = match given, getp out orig with
          | (Noval | Null), (Noval | Null) -> param_default ctx name orig
          | _ -> given in
        match v with Noval | Null -> () | v -> setp out orig v
      end)
    (call_args ctx "query");
  out

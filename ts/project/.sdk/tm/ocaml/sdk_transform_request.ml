(* ProjectName SDK utility: transform_request *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers
open Sdk_param

(* The path of a transform that is one plain path: it reads a value and shapes
   none, so its reader takes the value as it stands. *)
let form_path (form : value) : string option =
  match form with
  | Str s when String.length s > 2 && s.[0] = '`' && s.[String.length s - 1] = '`' ->
    let path = String.sub s 1 (String.length s - 2) in
    if List.mem "" (String.split_on_char '.' path) || String.contains path '`' || String.contains path '$'
    then None else Some path
  | _ -> None

(* The field a `reqdata.<name>` reference reads, where the name is an
   identifier. *)
let field_ref (v : value) : string option =
  match v with
  | Str s ->
    let prefix = "`reqdata." in
    let pl = String.length prefix and sl = String.length s in
    if sl < pl + 2 || String.sub s 0 pl <> prefix || s.[sl - 1] <> '`' then None
    else begin
      let name = String.sub s pl (sl - pl - 1) in
      let digit c = c >= '0' && c <= '9' in
      let ident c = c = '_' || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || digit c in
      let rec all i = i >= String.length name || (ident name.[i] && all (i + 1)) in
      if digit name.[0] || not (all 0) then None else Some name
    end
  | _ -> None

(* The (original, canonical) name pairs of a request transform that maps each
   top-level body field to one request data field; None for any other shape. *)
let body_fields (reqform : value) : (string * string) list option =
  match reqform with
  | Map _ ->
    let keys = keysof reqform in
    let pairs = List.filter_map (fun k ->
        match field_ref (getp reqform k) with Some c -> Some (k, c) | None -> None) keys in
    if keys <> [] && List.length pairs = List.length keys then Some pairs else None
  | _ -> None

let nullish (v : value) : bool = match v with Noval | Null -> true | _ -> false

(* The request data with each field given only under its original name copied
   to its canonical name, which the transform reads. *)
let canonical_data (data : value) (fields : (string * string) list option) : value =
  match fields, data with
  | Some fs, Map _ ->
    let given = List.filter (fun (o, c) ->
        o <> c && nullish (getp data c) && not (nullish (getp data o))) fs in
    if given = [] then data
    else begin
      let out = empty_map () in
      List.iter (fun k -> setp out k (getp data k)) (keysof data);
      List.iter (fun (o, c) -> setp out c (getp data o)) given;
      out
    end
  | _ -> data

(* Every name, in either spelling, of a point's arguments and its id alias. *)
let arg_alias_names (point : value) : string list =
  let args = List.concat_map (fun kind ->
      match getp (getp point "args") kind with
      | List r ->
        List.concat_map (fun ad ->
            List.filter_map (fun key ->
                match getp ad key with Str n -> Some n | _ -> None) ["name"; "orig"]) !r
      | _ -> [])
      ["params"; "header"; "cookie"; "query"] in
  let alias = getp point "alias" in
  let aliases = match alias with
    | Map _ -> List.concat_map (fun k ->
        match getp alias k with Str v -> [k; v] | _ -> [k]) (keysof alias)
    | _ -> [] in
  args @ aliases

(* The request data read the way the transform reads it, as a copy holding
   each field of a flat transform under its canonical name only. *)
let canonical_request (point : value) (data : value) : value =
  let fields = match to_map (getp point "transform") with
    | Map _ as tr -> body_fields (getp tr "req")
    | _ -> None in
  match fields, data with
  | Some fs, Map _ ->
    let src = canonical_data data fields in
    let out = empty_map () in
    List.iter (fun k -> setp out k (getp src k)) (keysof src);
    List.iter (fun (o, _) ->
        if not (List.exists (fun (_, c) -> c = o) fs) then ignore (delprop out (Str o))) fs;
    out
  | _ -> data

(* A field the point neither sends nor routes keeps the name the caller gave. *)
let pass_through (point : value) (data : value) (body : value)
    (fields : (string * string) list option) : value =
  match fields, data, body, getp (getp point "body") "kind" with
  | _, _, _, Str ("form" | "multipart") -> body
  | Some fs, Map _, Map _, _ ->
    let known = arg_alias_names point @ List.concat_map (fun (o, c) -> [o; c]) fs in
    List.iter (fun k ->
        let directive = String.length k > 0 && k.[0] = '$' in
        if not directive && not (List.mem k known) && (match getp body k with Noval -> true | _ -> false)
        then setp body k (getp data k))
      (keysof data);
    body
  | _ -> body

let omit_keys (reqdata : value) (names : string list) : value =
  match reqdata with
  | Map _ when List.exists (fun n -> List.mem n (keysof reqdata)) names ->
    let body = empty_map () in
    List.iter (fun k -> if not (List.mem k names) then setp body k (getp reqdata k))
      (keysof reqdata);
    body
  | _ -> reqdata

(* `$action` selects the point (see make_point_util); it is never an API
   field, so the body is a copy without it. The caller's map is left
   untouched. *)
let strip_action (reqdata : value) : value = omit_keys reqdata ["$action"]

let field_arg (ctx : ctx) (name : string) : bool =
  List.exists (fun kind ->
      match getp (getp ctx.c_point "args") kind with
      | List r ->
        List.exists (fun ad ->
            match getp ad "name", getp ad "field" with
            | Str n, Bool true -> n = name
            | _ -> false) !r
      | _ -> false)
    ["header"; "cookie"; "query"]

(* A header, cookie or query argument travels where prepare_headers_util or
   prepare_query_util sends it, and a `path` one in the URL, so the body is
   built from the request data without it, unless the point marks it as a field
   the body keeps. *)
let routed_arg_names (ctx : ctx) : string list =
  List.filter (fun name -> not (field_arg ctx name))
    (List.map (fun (name, _, _, _) -> name)
       (List.concat_map (call_args ctx) ["header"; "cookie"; "query"; "path"]))

let transform_request_util (ctx : ctx) : value =
  (match ctx.c_spec with Some s -> s.sp_step <- "reqform" | None -> ());
  let data = omit_keys ctx.c_reqdata (routed_arg_names ctx) in
  strip_action
    (match to_map (getp ctx.c_point "transform") with
     | Map _ as tr ->
       (match getp tr "req" with
        | Noval -> data
        | reqform ->
          (match form_path reqform with
           (* A copy, since a step or a hook may write into the body. *)
           | Some path -> clone (getpath (jo [("reqdata", data)]) (Str path))
           | None ->
             let fields = body_fields reqform in
             pass_through ctx.c_point data
               (transform (jo [("reqdata", canonical_data data fields)]) reqform) fields))
     | _ -> data)

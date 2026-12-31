(* ProjectName SDK utility: param *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers

(* Whether a binary handle makes this call. *)
let through_handle (ctx : ctx) : bool =
  match ctx.c_ctrl.ctrl_transfer with Map _ -> true | _ -> false

(* The arguments a point declares in one location. *)
let declared_args (point : value) (kind : string) : value list =
  match getp (getp point "args") kind with List r -> !r | _ -> []

(* What the entity's match holds for an argument of a call through a handle,
 * by its name or the name it is sent by, unless that is another argument's
 * name. *)
let held_arg (ctx : ctx) (point : value) (arg : value) : value =
  if not (through_handle ctx) then Noval
  else
    let held field = match getp arg field with Str name -> getp ctx.c_match name | _ -> Noval in
    let names_another = List.exists (fun kind ->
        List.exists (fun ad -> getp ad "name" = getp arg "orig") (declared_args point kind))
        ["params"; "query"; "header"; "cookie"] in
    match held "name" with
    | Noval when not names_another -> held "orig"
    | v -> v

(* The arguments a point declares in one location, query or header, each as
 * (name, wire, value, held): the name it travels under, the value this call
 * passes in its match or else its data, and whether the entity's stored match
 * gave it. That match gives one only to a call through a binary handle, which
 * takes none of its own; no stored data gives one. *)
let call_args (ctx : ctx) (kind : string) : (string * string * value * bool) list =
  List.filter_map (fun ad ->
      match getp ad "name" with
      | Str name when name <> "" ->
        let wire = match getp ad "orig" with Str o when o <> "" -> o | _ -> name in
        let own = match getp ctx.c_reqmatch name with
          | Noval | Null -> getp ctx.c_reqdata name
          | v -> v
        in
        if given own then Some (name, wire, own, false)
        else
          let v = held_arg ctx ctx.c_point ad in
          Some (name, wire, v, given v)
      | _ -> None)
    (declared_args ctx.c_point kind)

(* The name a point gives a parameter in the call, if it renames it. *)
let param_alias (point : value) (key : string) : string =
  match to_map (getp point "alias") with
  | Map _ as alias -> (match getp alias key with Str s -> s | _ -> "")
  | _ -> ""

(* The client's params option for a parameter, under the model's name for it,
   else the API's. *)
let param_default (ctx : ctx) (name : string) (orig : string) : value =
  let params = Sdk_option.option ctx (Sdk_option.entry "params") in
  match getp params name with
  | Noval when orig <> "" -> getp params orig
  | v -> v

(* What the entity's match holds for an argument of a call through a handle
 * or, for a query argument, what the client's params option gives. *)
let handle_arg (ctx : ctx) (point : value) (kind : string) (arg : value) : value =
  match held_arg ctx point arg with
  | Noval when kind = "query" && through_handle ctx ->
    param_default ctx (get_str_d arg "name" "") (get_str_d arg "orig" "")
  | v -> v

(* The value the call or its entity gives a point's parameter, under its name
   or the point's alias for it, else the client's default for a declared one. *)
let param_value (ctx : ctx) (point : value) (key : string) : value =
  let akey = param_alias point key in
  let v = ref (getp ctx.c_reqmatch key) in
  if is_noval !v then v := getp ctx.c_match key;
  if is_noval !v && akey <> "" then v := getp ctx.c_reqmatch akey;
  if is_noval !v then v := getp ctx.c_reqdata key;
  if is_noval !v then v := getp ctx.c_data key;
  if is_noval !v && akey <> "" then begin
    v := getp ctx.c_reqdata akey;
    if is_noval !v then v := getp ctx.c_data akey
  end;
  if is_noval !v then begin
    match getp (getp point "args") "params" with
    | List r ->
      (match List.find_opt (fun pd -> match getp pd "name" with Str n -> n = key | _ -> false) !r with
       | Some pd -> v := param_default ctx key (match getp pd "orig" with Str o -> o | _ -> "")
       | None -> ())
    | _ -> ()
  end;
  !v

let param_def_of_value (pd : value) : param_def =
  { pd_name = get_str_d pd "name" "";
    pd_orig = get_str_d pd "orig" "";
    pd_type = get_str_d pd "type" "";
    pd_kind = get_str_d pd "kind" "";
    pd_reqd = (match get_bool pd "reqd" with Some b -> b | None -> false);
    pd_example = (match getp pd "example" with Noval -> None | v -> Some v) }

let param_util (ctx : ctx) (paramdef : param_def) : value =
  let key = paramdef.pd_name in
  let akey = param_alias ctx.c_point key in
  if akey <> "" && is_noval (getp ctx.c_reqmatch key) && is_noval (getp ctx.c_match key) then
    (match ctx.c_spec with Some sp -> setp sp.sp_alias akey (Str key) | None -> ());
  param_value ctx ctx.c_point key

(* The {name} placeholders in a text, in order. *)
let placeholders (s : string) : string list =
  let n = String.length s in
  let rec close j = if j < n && not (String.contains "{}/" s.[j]) then close (j + 1) else j in
  let rec scan i acc =
    if i >= n then List.rev acc
    else if s.[i] <> '{' then scan (i + 1) acc
    else
      let j = close (i + 1) in
      if j < n && s.[j] = '}' && j > i + 1 then scan (j + 1) (String.sub s i (j - i + 1) :: acc)
      else scan (i + 1) acc
  in
  scan 0 []

(* Their names, without the braces. *)
let path_names (s : string) : string list =
  List.map (fun found -> String.sub found 1 (String.length found - 2)) (placeholders s)

(* A model-names table beside the config it came from. *)
let model_names_memo : (omap * (string * string list) list) option ref = ref None

(* The model's names for each name the API gives a path parameter, sorted,
   from every point the config declares. Derived once per config. *)
let model_names (config : value) : (string * string list) list =
  match config, !model_names_memo with
  | Map m, Some (known, names) when known == m -> names
  | _ ->
    let values v = match v with Map m -> List.map snd m.entries | _ -> [] in
    let items v = match v with List r -> !r | _ -> [] in
    let found = Hashtbl.create 16 in
    List.iter (fun entity ->
        List.iter (fun op ->
            List.iter (fun point ->
                List.iter (fun pd ->
                    match getp pd "name", getp pd "orig" with
                    | Str name, Str orig when name <> "" && orig <> "" ->
                      Hashtbl.replace found orig
                        (name :: Option.value (Hashtbl.find_opt found orig) ~default:[])
                    | _ -> ())
                  (items (getp (getp point "args") "params")))
              (items (getp op "points")))
          (values (getp entity "op")))
      (values (getp config "entity"));
    let names =
      Hashtbl.fold (fun orig named acc -> (orig, List.sort_uniq compare named) :: acc) found [] in
    (match config with Map m -> model_names_memo := Some (m, names) | _ -> ());
    names

(* The client's params option for a placeholder of a direct call's path, which
   has no point to name its parameter: under the first model name the API's
   name stands for, in sorted order, that the option holds, else the API's. *)
let direct_default (ctx : ctx) (name : string) : value =
  let models = Option.value (List.assoc_opt name (model_names ctx.c_config)) ~default:[] in
  let held model =
    match param_default ctx model "" with Noval | Null -> None | v -> Some v in
  match List.find_map held models with
  | Some v -> v
  | None -> param_default ctx name ""

let with_query (path : string) (given : string) : string =
  let lead = given <> "" && (given.[0] = '?' || given.[0] = '&') in
  let text = if lead then String.sub given 1 (String.length given - 1) else given in
  if text = "" then path
  else
    let (route, query, fragment) = part_url path in
    let sep = if query = "" then "?"
      else match query.[String.length query - 1] with '?' | '&' -> "" | _ -> "&" in
    route ^ query ^ sep ^ text ^ fragment

(* A raw request's arguments as the pipeline reads them: its path takes a query
 * given as text. One that holds no names is refused. *)
let direct_args (fetchargs : value) : value =
  let refused why = raise (Sdk_error_exc (mk_error "request_args_invalid" ("raw request: " ^ why))) in
  let args = empty_map () in
  (match fetchargs with
   | Noval | Null -> ()
   | Map _ -> List.iter (fun key -> setp args key (getp fetchargs key)) (keysof fetchargs)
   | v -> refused ("takes a map of arguments, got " ^ Sdk_option.kind_of v));
  (match getp args "query" with
   | Str text ->
     let path = match getp args "path" with Str s -> s | _ -> "" in
     setp args "path" (Str (with_query path text));
     setp args "query" Null
   | _ -> ());
  List.iter (fun name ->
      match getp args name with
      | Noval | Null | Map _ -> ()
      | v -> refused ("\"" ^ name ^ "\" takes names with their values, got " ^ Sdk_option.kind_of v))
    ["headers"; "query"; "params"];
  args

(* A direct call's path parameters: the call's own, and the client's params
   option for each other placeholder its path names. It follows placeholders,
   which it reads, rather than param_default. *)
let direct_params (ctx : ctx) (path : string) (params : value) : value =
  let out = empty_map () in
  (match params with
   | Map _ -> List.iter (fun k -> setp out k (getp params k)) (keysof params)
   | _ -> ());
  List.iter (fun name ->
      match getp out name with
      | Noval | Null ->
        (match direct_default ctx name with
         | Noval | Null -> ()
         | v -> setp out name v)
      | _ -> ())
    (path_names path);
  out

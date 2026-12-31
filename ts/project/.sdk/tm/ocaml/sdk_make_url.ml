(* ProjectName SDK utility: make_url *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers
open Sdk_param

let query_delimiter = function
  | "spaceDelimited" -> "%20"
  | "pipeDelimited" -> "%7C"
  | "tabDelimited" -> "%09"
  | _ -> ","

(* What the simple style sends of a value, each item escaped, or None where it
 * sends none. *)
let esc_items (delimiter : string) (v : value) : string option =
  match simple_items v with
  | [] -> None
  | items -> Some (String.concat delimiter (List.map escurl_s items))

(* What a name of a deepObject's map holds: a list of plain values is one text,
 * with commas, and a null an empty one. *)
let deep_held (v : value) : value =
  if is_nullish v then Str ""
  else if not (Sdk_binary.is_flat v) then v
  else match simple_items v with
    | [] -> Noval
    | texts -> Str (String.concat "," texts)

(* A query value as its parameter's style and explode send it, where OpenAPI's
 * default is form and exploded. An empty list or map sends nothing. *)
let query_pairs (point : value) (key : string) (v : value) : string list =
  let esc x = escurl_s (if isnode x then wire_text x else vstring x) in
  let entries = match v with
    | List r -> Some (List.map (fun item -> (None, item)) !r)
    | Map _ -> Some (List.map (fun k -> (Some k, getp v k)) (keysof v))
    | _ -> None in
  match entries with
  | None -> [escurl_s key ^ "=" ^ esc v]
  | Some entries ->
    let args = match getp (getp point "args") "query" with List r -> !r | _ -> [] in
    let declared field =
      List.find_opt (fun qd -> match getp qd field with Str s -> s = key | _ -> false) args in
    let arg = match declared "orig" with
      | Some a -> a
      | None -> (match declared "name" with Some a -> a | None -> Noval) in
    let style = match getp arg "style" with Str s -> s | _ -> "form" in
    let explode = match getp arg "explode" with Bool b -> b | _ -> style = "form" in
    let name k = match k with Some k -> k | None -> key in
    if style = "deepObject" then
      List.concat_map (fun (at, x) ->
          List.map (fun (at, x) -> escurl_s at ^ "=" ^ esc x) (Sdk_binary.deep_pairs at x))
        (match v with
         | Map _ -> List.map (fun (k, x) -> (key ^ "[" ^ name k ^ "]", deep_held x)) entries
         | _ -> [(key, v)])
    else if explode then
      List.map (fun (k, x) -> escurl_s (name k) ^ "=" ^ esc x) entries
    else
      match List.concat_map (fun (k, x) ->
          match k with Some k -> [escurl_s k; esc x] | None -> [esc x]) entries with
      | [] -> []
      | parts -> [escurl_s key ^ "=" ^ String.concat (query_delimiter style) parts]

let make_url_util (ctx : ctx) : (string * sdk_error option) =
  match ctx.c_spec, ctx.c_result with
  | None, _ -> ("", Some (ctx_make_error ctx "url_no_spec" "Expected context spec property to be defined."))
  | _, None -> ("", Some (ctx_make_error ctx "url_no_result" "Expected context result property to be defined."))
  | Some spec, Some result ->
    (* join merges the // in a path's own query or a followed link; with no origin before it, a leading // names a host. *)
    let (route, own, fragment) = part_url spec.sp_path in
    let tail = ref (own ^ fragment) in
    let rec unlead count path =
      if 0 < count && path <> "" && path.[0] = '/'
      then unlead (count - 1) (String.sub path 1 (String.length path - 1)) else path in
    let url = ref (
      if spec.sp_followed then
        spec.sp_base ^ "/" ^ unlead (if spec.sp_base = "" then String.length route else 1) route
      else
        join ~sep:(Str "/") ~url:true (ja [Str spec.sp_base; Str spec.sp_prefix; Str route; Str spec.sp_suffix])) in
    (* A route ending in a slash keeps it, as defined or as passed to direct(), for
     * Django, and a host with no path takes /, or luasocket reads a query as the host.
     * A followed link keeps its own ending, whatever the route's. *)
    let ends_slash s = String.length s > 0 && '/' = s.[String.length s - 1] in
    let orig_slash = not spec.sp_followed &&
      (match getp ctx.c_point "orig" with
       | Str o -> let (o, _, _) = part_url o in ends_slash o
       | _ -> false) in
    if (orig_slash || ends_slash route) && spec.sp_suffix = "" && not (ends_slash !url)
    then url := !url ^ "/";
    let ulen = String.length !url in
    let rec scheme_end i =
      if i + 3 > ulen then -1 else if String.sub !url i 3 = "://" then i else scheme_end (i + 1) in
    let authority = scheme_end 0 in
    if 0 < authority && not (String.exists (fun c -> c = '/' || c = '?' || c = '#')
                               (String.sub !url (authority + 3) (ulen - authority - 3)))
    then url := !url ^ "/";
    let handled = through_handle ctx in
    let resmatch = empty_map () in
    if handled then List.iter (fun (key, v) -> setp resmatch key v) (items_pairs ctx.c_match);
    let sent = List.filter_map (fun (key, v) ->
        Option.map (fun text -> (key, text)) (esc_items "," v)) (items_pairs spec.sp_params) in
    (* A whole . or .. in the route is a dot segment, which moves the request to another one. *)
    let dotted = List.find_opt (fun (key, text) ->
        List.mem text ["."; ".."] && substr_contains !url ("{" ^ key ^ "}")) sent in
    List.iter (fun (key, text) ->
        url := str_replace_all !url ("{" ^ key ^ "}") text;
        tail := str_replace_all !tail ("{" ^ key ^ "}") text;
        setp resmatch key (getp spec.sp_params key)) sent;
    (* A placeholder left in the route would send the request to the wrong
     * route. The base's own placeholders are server variables, resolved with
     * the options. *)
    let rec root s = if ends_slash s then root (String.sub s 0 (String.length s - 1)) else s in
    let base = root spec.sp_base in
    let blen = String.length base in
    let filled =
      if String.length !url >= blen && String.sub !url 0 blen = base
      then String.sub !url blen (String.length !url - blen) else !url in
    match dotted with
    | Some (key, text) ->
      ("", Some (ctx_make_error ctx "url_param_invalid"
         ("URL path parameter " ^ key ^ " cannot be \"" ^ text ^ "\".")))
    | None ->
    match placeholders (filled ^ !tail) with
    | _ :: _ as unfilled ->
      ("", Some (ctx_make_error ctx "url_param_missing"
         ("URL path has no value for " ^ String.concat ", " unfilled ^ ".")))
    | [] ->
      let (_, own, fragment) = part_url !tail in
      url := !url ^ own;
      let qsep = ref (
        if own = "" then "?"
        else if List.mem own.[String.length own - 1] ['?'; '&'] then "" else "&") in
      List.iter (fun key ->
          let v = getp spec.sp_query key in
          if not (is_noval v) then begin
            List.iter (fun pair ->
                url := !url ^ !qsep ^ pair;
                qsep := "&")
              (* A name that a followed link repeats goes out as the link has it. *)
              (query_pairs (if spec.sp_followed then Noval else ctx.c_point) key v);
            (* Sent with the request, never recorded as the entity's match. *)
            if not handled && not (List.mem key spec.sp_authquery) then setp resmatch key v
          end) (keysof spec.sp_query);
      result.rt_resmatch <- resmatch;
      (!url ^ fragment, None)

(* ProjectName SDK utility: origin *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers

(* The length of the scheme a URL opens with, its colon included. *)
let scheme_len (url : string) : int =
  let rec from i =
    if i = String.length url then 0
    else match url.[i] with
      | 'a'..'z' | 'A'..'Z' -> from (i + 1)
      | '0'..'9' | '+' | '.' | '-' when i > 0 -> from (i + 1)
      | ':' when i > 0 -> i + 1
      | _ -> 0 in
  from 0

let past (text : string) (at : int) : string = String.sub text at (String.length text - at)

(* The host that opens an authority, a name or an address in brackets, and
 * what follows it. *)
let origin_host (text : string) : (string * string) option =
  let cut read at = if read && at > 0 then Some (String.sub text 0 at, past text at) else None in
  match String.index_opt text ']' with
  | Some close when text.[0] = '[' ->
    let address = String.sub text 1 (close - 1) in
    cut (String.contains address ':' && String.for_all (function
        | '0'..'9' | 'a'..'f' | 'A'..'F' | ':' | '.' -> true
        | _ -> false) address) (close + 1)
  | _ ->
    let stop = Option.value ~default:(String.length text) (String.index_opt text ':') in
    cut (String.for_all (function
        | 'a'..'z' | 'A'..'Z' | '0'..'9' | '.' | '_' | '~' | '-' | '\x80'..'\xff' -> true
        | _ -> false) (String.sub text 0 stop)) stop

(* A port as written after its host; the scheme's own where it is left out. *)
let origin_port (text : string) (usual : int) : int option =
  if text = "" || text = ":" then Some usual
  else
    let digits = past text 1 in
    if text.[0] <> ':' || String.exists (fun c -> c < '0' || '9' < c) digits then None
    else Option.bind (int_of_string_opt digits) (fun port -> if port <= 65535 then Some port else None)

(* An http or https URL's origin: empty for any other text, and for a host or
 * port that a caller's transport could read another way. *)
let origin_of (url : string) : string =
  let named = scheme_len url in
  let scheme = String.lowercase_ascii (String.sub url 0 named) in
  let rest = past url named in
  match scheme with
  | "http:" | "https:" when String.starts_with ~prefix:"//" rest ->
    let (route, _, _) = part_url (past rest 2) in
    let authority = List.hd (String.split_on_char '/' route) in
    let server = match String.index_opt authority '@' with
      | Some at -> past authority (at + 1)
      | None -> authority in
    let usual = if scheme = "http:" then 80 else 443 in
    (match origin_host server with
     | Some (host, port) when not (String.exists (fun c -> c <= ' ' || c = '\\' || c = '\x7f') authority) ->
       (match origin_port port usual with
        | Some at ->
          scheme ^ "//" ^ String.lowercase_ascii host ^ (if at = usual then "" else ":" ^ string_of_int at)
        | None -> "")
     | _ -> "")
  | _ -> ""

(* The origins a link declares for itself; the model's bn.link.origins. *)
let link_origins (link : value) : value list =
  match getp link "origins" with List r -> !r | _ -> []

(* Where the variable that opens at a place ends: `{name}`, with no brace in
 * it. The place itself where none does. *)
let variable_end (text : string) (at : int) : int =
  let rec close i =
    if i = String.length text then at
    else match text.[i] with
      | '}' when i > at + 1 -> i + 1
      | '{' | '}' -> at
      | _ -> close (i + 1) in
  if at < String.length text && text.[at] = '{' then close (at + 1) else at

let client_base (ctx : ctx) : string =
  match Sdk_option.option ctx (Sdk_option.entry "base") with Str base -> base | _ -> ""

(* A server as the API declares it, with its variables still in it. *)
let declared_url (server : value) : string =
  match get_str_d server "template" "" with "" -> get_str_d server "url" "" | template -> template

(* A point's server as the client reaches it: each variable at the caller's
 * value by its name, else its default, else, in test mode, a stand-in. Beside
 * it, the names of those with no value. *)
let server_url (ctx : ctx) (server : value) : string * string list =
  let own = getp (Sdk_option.option ctx Sdk_option.derived_server) "variable" in
  let testmode = is_true (Sdk_option.option ctx Sdk_option.derived_testmode) in
  let declared = declared_url server in
  let value name =
    match get_str_d own name "", get_str_d (getp server "variables") name "" with
    | "", "" -> if testmode then Some ("test-" ^ name) else None
    | "", text | text, _ -> Some text in
  let out = Buffer.create (String.length declared) in
  let rec fill at missing =
    if at = String.length declared then List.rev missing
    else match variable_end declared at with
      | stop when stop = at -> Buffer.add_char out declared.[at]; fill (at + 1) missing
      | stop ->
        let name = String.sub declared (at + 1) (stop - at - 2) in
        (match value name with
         | Some text -> Buffer.add_string out text; fill stop missing
         | None -> Buffer.add_string out (String.sub declared at (stop - at)); fill stop (name :: missing)) in
  match fill 0 [], Buffer.contents out with
  | [], url ->
    (* A variable that opens the URL stands for its origin, as apidef reads it. *)
    let opened = variable_end declared 0 in
    let stands = opened > 0 && (opened = String.length declared || String.contains "/?#" declared.[opened]) in
    let placed = String.starts_with ~prefix:"/" url
                 || String.starts_with ~prefix:"//" (past url (scheme_len url)) in
    let url = if stands && not placed then "https://" ^ url else url in
    (match if url = "" || scheme_len url > 0 then None else parse_url (client_base ctx) with
     | Some base -> (resolve_url base url, [])
     | None -> (url, []))
  | missing, url -> (url, missing)

(* Whether a declared URL is on an origin; one with a variable left names none. *)
let names_origin (declared : string) (origin : string) : bool =
  not (String.exists (fun c -> c = '{' || c = '}') declared) && origin = origin_of declared

(* The API's origins: the client's base, a server the point declares, an
 * origin the link declares, and, without a base, a direct() call's URL. A
 * server with a variable left names none. *)
let api_origin ?(link = Noval) (ctx : ctx) (url : string) : bool =
  let origin = origin_of url in
  let first = match client_base ctx, scratch_get ctx "direct" with
    | "", Some given -> get_str_d given "path" ""
    | base, _ -> base in
  let reached server = match server_url ctx server with
    | (at, []) -> names_origin at origin
    | _ -> false in
  let servers = match getp ctx.c_point "servers" with List r -> !r | _ -> [] in
  origin <> ""
  && (names_origin first origin
      || List.exists reached servers
      || List.exists (function Str one -> names_origin one origin | _ -> false) (link_origins link))

(* As the transport reads headers: a map alone, a null one left unsent, any
 * other as the text that goes out, and each spelling of a name as its own line. *)
let header_record (headers : value) : (string * string) list option =
  let add sent (name, v) =
    if not (given v) then sent
    else
      let name = String.lowercase_ascii name in
      let text = String.trim (Sdk_prepare_headers.header_text name v) in
      match List.assoc_opt name sent with
      | Some before -> (name, before ^ ", " ^ text) :: List.remove_assoc name sent
      | None -> (name, text) :: sent in
  match headers with
  | Map _ | Noval | Null -> Some (List.fold_left add [] (items_pairs headers))
  | _ -> None

let recorded_headers (built : bare_record) : value =
  jo (List.map (fun (name, text) -> (name, Str text)) built.bare_headers)

(* A definition carries the record behind a function, the one value of the
 * closed union that a wrapper cannot write into. *)
let carry_record (fetchdef : value) (built : bare_record) : unit =
  setp fetchdef "bare" (vfunc0 (fun () ->
      jo [("url", Str built.bare_url); ("method", Str built.bare_method);
          ("headers", recorded_headers built)]))

let method_of (fetchdef : value) : string =
  match get_str_d fetchdef "method" "" with "" -> "GET" | meth -> String.uppercase_ascii meth

let record_of (url : string) (fetchdef : value) : bare_record =
  { bare_url = url; bare_method = method_of fetchdef;
    bare_headers = Option.value ~default:[] (header_record (getp fetchdef "headers")) }

(* A bare request's `bare` key holds its URL, method and headers as built, and
 * bare_request records the same on its call, so a wrapper that rebuilds the
 * definition does not lose it. No wrapper signs it or adds to it, and it is
 * refused unless all three still read as built. *)
let mark_bare (url : string) (fetchdef : value) : bare_record =
  let built = record_of url fetchdef in
  carry_record fetchdef built;
  built

let is_bare (fetchdef : value) : bool = is_callable (getp fetchdef "bare")

let bare_calls (ctx : ctx) : bare_record list =
  match Hashtbl.find_opt ctx.c_out "bare" with Some (OBare calls) -> calls | _ -> []

(* The record of a bare request: its definition's, else its call's for the URL.
 * While a call has one on its way, a request to neither its URL nor one of the
 * API's origins is that request with its URL changed. *)
let bare_of (ctx : ctx) (url : string) (fetchdef : value) : bare_record option =
  if is_bare fetchdef then
    let built = call_vfn (getp fetchdef "bare") Noval in
    Some (record_of (get_str_d built "url" "") built)
  else
    let calls = bare_calls ctx in
    match List.find_opt (fun built -> url = built.bare_url) calls, List.rev calls with
    | None, newest :: _ when not (api_origin ctx url) -> Some newest
    | found, _ -> found

let bare_refusal (ctx : ctx) (url : string) (fetchdef : value) (built : bare_record) : sdk_error option =
  let refuse why = Some (ctx_make_error ctx "binary_link_refused" ("a request to another origin " ^ why)) in
  match header_record (getp fetchdef "headers") with
  | _ when url <> built.bare_url -> refuse "had its URL changed after it was built"
  | _ when method_of fetchdef <> built.bare_method -> refuse "had its method changed after it was built"
  | None -> refuse "carries headers that cannot be read"
  | Some now ->
    let unlike these those = List.filter (fun (name, text) -> List.assoc_opt name those <> Some text) these in
    let differ = unlike built.bare_headers now @ unlike now built.bare_headers in
    (match List.sort_uniq compare (List.map fst differ) with
     | [] -> None
     | names -> refuse ("had its headers changed after it was built: " ^ String.concat ", " names))

(* A bare request as sent, with its own headers and none of a caller's
 * transport's credentials, else refused; any other request as it is. *)
let bare_checked (ctx : ctx) (url : string) (fetchdef : value) : (value, sdk_error) Stdlib.result =
  match bare_of ctx url fetchdef with
  | None -> Ok fetchdef
  | Some built ->
    match bare_refusal ctx url fetchdef built with
    | Some refused -> Error refused
    | None ->
      let sent = empty_map () in
      List.iter (fun key -> setp sent key (getp fetchdef key)) (keysof fetchdef);
      setp sent "headers" (recorded_headers built);
      setp sent "credentials" (Str "omit");
      carry_record sent built;
      Ok sent

(* The check in front of the transport the client installed: its own, or the
 * test feature's mock. *)
let bare_guard (inner : ctx -> string -> value -> value * sdk_error option)
  : ctx -> string -> value -> value * sdk_error option =
  fun ctx url fetchdef ->
  match bare_checked ctx url fetchdef with
  | Ok sent -> inner ctx url sent
  | Error refused -> (Noval, Some refused)

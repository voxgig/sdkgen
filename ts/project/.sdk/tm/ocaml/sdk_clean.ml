(* ProjectName SDK utility: clean *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers
open Sdk_media

(* ----- clean -----
 * Everything that leaves the pipeline passes through clean; inside it data
 * stays raw, so a hook can still read the header it must add to. See
 * docs/explanation/secret-redaction.md. *)

let clean_maxdepth = 32
(* How deep JSON is followed inside JSON strings. Each level is written back
 * with its escapes escaped, so one more level can double the text. *)
let clean_maxnest = 8
let clean_circular = "[circular]"
let clean_drop = Sentinel "clean_drop"

(* The search of a text for held links stays linear while no link holds more
 * URLs than this. *)
let most_urls = 8

(* The links that a call holds, in every form each travels in: the URLs sorted,
 * each with the place of the longest other that it begins with, and the ones
 * that name no host, which are told by standing alone. *)
type clean_links = { li_urls : string array; li_inner : int array; li_alone : (string, unit) Hashtbl.t }

(* The registry as one clean reads it. *)
type clean_config = {
  cg_keys : string list;
  (* Longest first. *)
  cg_values : string list;
  cg_mask : string;
  cg_hint : int;
  cg_min : int;
  cg_links : clean_links option;
}

(* What stands in a text from one place to another, and what to write there. *)
type clean_span = { sn_from : int; sn_to : int; sn_clear : string }

let normkey (k : string) : string =
  let b = Buffer.create (String.length k) in
  String.iter (fun c -> match c with
      | '-' | '_' -> ()
      | c -> Buffer.add_char b (Char.lowercase_ascii c)) k;
  Buffer.contents b

(* The strings a list option holds. *)
let splitvalues (v : value) : string list =
  match v with
  | List r -> List.filter_map (function Str s -> Some s | _ -> None) !r
  | _ -> []

let splitkeys (v : value) : string list =
  List.filter (fun x -> x <> "") (List.map normkey (splitvalues v))

let count_opt (v : value) (dflt : int) : int =
  match v with Num n when n >= 0. -> int_of_float (Float.floor n) | _ -> dflt

(* The clean registry: a struct map held on the context as c_cleancfg, whose
 * `values` list stays MUTABLE after make_options - features register what
 * they resolve later. *)
let make_clean_config (cleanopts : value) : value =
  let keys = match getp cleanopts "keys" with
    | List _ as given -> given
    | _ -> Sdk_option.initial "clean.keys" in
  jo [("active", Bool (getp cleanopts "active" <> Bool false));
      ("keys", ja (List.map (fun s -> Str s) (splitkeys keys)));
      ("values", empty_list ());
      ("mask", (match getp cleanopts "mask" with Str s -> Str s | _ -> Str "[redacted]"));
      ("hint", vint_of (count_opt (getp cleanopts "hint") 0));
      ("min", vint_of (max 1 (count_opt (getp cleanopts "min") 4)))]

(* A context without a registry (make_error accepts a bare one) still masks
 * by the schema defaults, read where the option records put them. *)
let clean_config (ctx : ctx) : value =
  match ctx.c_cleancfg with
  | Map _ as m -> m
  | _ ->
    make_clean_config (jo (List.map (fun key -> (key, Sdk_option.initial ("clean." ^ key)))
        ["active"; "keys"; "mask"; "hint"; "min"]))

let str_values (v : value) : string list =
  match v with List r -> List.filter_map (function Str s -> Some s | _ -> None) !r | _ -> []

let clean_off (ctx : ctx) : bool = getp (clean_config ctx) "active" = Bool false

let registry (ctx : ctx) : clean_config =
  let cfg = clean_config ctx in
  { cg_keys = str_values (getp cfg "keys"); cg_values = str_values (getp cfg "values");
    cg_mask = get_str_d cfg "mask" "[redacted]"; cg_hint = max 0 (to_int (getp cfg "hint"));
    cg_min = max 1 (to_int (getp cfg "min")); cg_links = None }

(* Where the first of a character stands in a text, from a place on; -1 where
 * none does. *)
let char_index (text : string) (c : char) (from : int) : int =
  Option.value ~default:(-1) (String.index_from_opt text from c)

let rec past_space (text : string) (at : int) : int =
  if at < String.length text && String.unsafe_get text at <= ' ' then past_space text (at + 1) else at

(* Past the JSON string that begins at a place. *)
let string_end (text : string) (at : int) : int =
  let size = String.length text in
  let rec go i =
    if size <= i then size
    else match String.unsafe_get text i with
      | '\\' -> go (i + 2)
      | '"' -> i + 1
      | _ -> go (i + 1) in
  go (at + 1)

(* Past the JSON value that begins at a place, a list or a map whole. *)
let value_end (text : string) (at : int) : int =
  let size = String.length text in
  let rec go i depth =
    if size <= i then size
    else match String.unsafe_get text i with
      | '"' ->
        let next = string_end text i in
        if depth = 0 then next else go next depth
      | '{' | '[' -> go (i + 1) (depth + 1)
      | '}' | ']' when depth = 0 -> i
      | '}' | ']' -> if depth = 1 then i + 1 else go (i + 1) (depth - 1)
      | '\000' .. ' ' | ',' when depth = 0 -> i
      | _ -> go (i + 1) depth in
  go at 0

(* Where the value of a JSON field begins, for a name that ends at a place; -1
 * where no value follows it. *)
let field_value (text : string) (at : int) : int =
  let colon = past_space text at in
  if colon < String.length text && text.[colon] = ':' then past_space text (colon + 1) else -1

(* The code that an escape's u and its digits at a place stand for; -1 where
 * they are none. *)
let escaped_code (text : string) (at : int) : int =
  let rec go i code =
    if at + 5 <= i then code
    else match text.[i] with
      | '0' .. '9' as c -> go (i + 1) (code * 16 + Char.code c - 48)
      | 'a' .. 'f' as c -> go (i + 1) (code * 16 + Char.code c - 87)
      | 'A' .. 'F' as c -> go (i + 1) (code * 16 + Char.code c - 55)
      | _ -> -1 in
  if at + 5 <= String.length text && text.[at] = 'u' then go (at + 1) 0 else -1

(* What stands between the quotes of a JSON string, as it says it; None where
 * it is no JSON. Half of a surrogate pair stays, as the bytes UTF-8 would give
 * it, so that quote can write it back. *)
let unescape (body : string) : string option =
  if not (String.contains body '\\') then Some body
  else begin
    let size = String.length body in
    let out = Buffer.create size in
    let byte n = Buffer.add_char out (Char.unsafe_chr n) in
    let add code =
      if code < 0x80 then byte code
      else if code < 0x800 then (byte (0xC0 lor (code lsr 6)); byte (0x80 lor (code land 0x3F)))
      else begin
        if code < 0x10000 then byte (0xE0 lor (code lsr 12))
        else (byte (0xF0 lor (code lsr 18)); byte (0x80 lor ((code lsr 12) land 0x3F)));
        byte (0x80 lor ((code lsr 6) land 0x3F));
        byte (0x80 lor (code land 0x3F))
      end in
    let rec go at =
      if size <= at then Some (Buffer.contents out)
      else match body.[at] with
        | '\000' .. '\031' | '"' -> None
        | '\\' when at + 1 < size ->
          let said c = Buffer.add_char out c; go (at + 2) in
          (match body.[at + 1] with
           | '"' | '\\' | '/' as c -> said c
           | 'b' -> said '\b'
           | 'f' -> said '\012'
           | 'n' -> said '\n'
           | 'r' -> said '\r'
           | 't' -> said '\t'
           | _ ->
             let high = escaped_code body (at + 1) in
             let low = if high land 0xFC00 = 0xD800 && at + 6 < size && body.[at + 6] = '\\'
               then escaped_code body (at + 7) else -1 in
             if high < 0 then None
             else if 0 <= low && low land 0xFC00 = 0xDC00 then begin
               add (0x10000 + ((high land 0x3FF) lsl 10) + (low land 0x3FF));
               go (at + 12)
             end
             else (add high; go (at + 6)))
        | '\\' -> None
        | c -> Buffer.add_char out c; go (at + 1) in
    go 0
  end

let ends_quoted (token : string) : bool =
  1 < String.length token && token.[String.length token - 1] = '"'

(* What a JSON string says; None where the text is no whole one. *)
let unquote (token : string) : string option =
  if ends_quoted token && token.[0] = '"' then unescape (String.sub token 1 (String.length token - 2))
  else None

(* What stands between a string's quotes, the last of which a cut text lacks. *)
let between (token : string) : string =
  String.sub token 1 (String.length token - if ends_quoted token then 2 else 1)

(* A text without the escape that its end cuts short. *)
let uncut (text : string) : string =
  match String.rindex_opt text '\\' with
  | None -> text
  | Some at ->
    let digits = function '0' .. '9' | 'a' .. 'f' | 'A' .. 'F' -> true | _ -> false in
    let left = String.sub text (at + 1) (String.length text - at - 1) in
    let short = left = "" || (String.length left < 5 && Char.lowercase_ascii left.[0] = 'u'
                              && String.for_all digits (String.sub left 1 (String.length left - 1))) in
    if short then String.sub text 0 at else text

(* As unquote, for a string that may run past the end of its text. *)
let unquote_cut (token : string) : string option =
  let past_quote text = String.sub text 1 (String.length text - 1) in
  match unquote token with
  | Some _ as said -> said
  | None ->
    match unescape (past_quote token) with
    | Some _ as said -> said
    | None -> unescape (past_quote (uncut token))

(* A JSON string as JSON.stringify writes it. *)
let quote (text : string) : string =
  let size = String.length text in
  let out = Buffer.create (size + 2) in
  let half at = at + 2 < size && 0xA0 <= Char.code text.[at + 1] in
  (* What stands from one place to the next is written as it is. *)
  let rec go from at =
    let write escape past =
      Buffer.add_substring out text from (at - from);
      Buffer.add_string out escape;
      go past past in
    if size <= at then Buffer.add_substring out text from (size - from)
    else match String.unsafe_get text at with
      | '"' -> write "\\\"" (at + 1)
      | '\\' -> write "\\\\" (at + 1)
      | '\b' -> write "\\b" (at + 1)
      | '\012' -> write "\\f" (at + 1)
      | '\n' -> write "\\n" (at + 1)
      | '\r' -> write "\\r" (at + 1)
      | '\t' -> write "\\t" (at + 1)
      | '\000' .. '\031' as c -> write (Printf.sprintf "\\u%04x" (Char.code c)) (at + 1)
      | '\xED' when half at ->
        let bits i = Char.code text.[at + i] land 0x3F in
        write (Printf.sprintf "\\u%04x" (0xD000 lor (bits 1 lsl 6) lor bits 2)) (at + 3)
      | _ -> go from (at + 1) in
  Buffer.add_char out '"';
  go 0 0;
  Buffer.add_char out '"';
  Buffer.contents out

(* What a text states, as JSON does, for each field of these names, however it
 * spells them. *)
let field_texts (text : string) (names : string list) : string list =
  let rec go found at =
    if at < 0 then found
    else begin
      let next = string_end text at in
      let from = field_value text next in
      let named () = match unquote (String.sub text at (next - at)) with
        | Some name -> List.mem name names
        | None -> false in
      let said = if 0 <= from && from < String.length text && text.[from] = '"' && named ()
        then unquote_cut (String.sub text from (string_end text from - from)) else None in
      go (Option.fold ~none:found ~some:(fun link -> link :: found) said)
        (char_index text '"' (max (at + 1) (next - 1)))
    end in
  go [] (char_index text '"' 0)

(* The encoded forms a value travels in. *)
let clean_forms (value : string) : string list =
  let out = ref [] in
  let add s = if s <> "" && not (List.mem s !out) then out := !out @ [s] in
  add value;
  add (base64_encode value);
  add (escurl_s value);
  add (between (quote value));
  !out

(* Longest first, so a value is never masked by a substring of itself. *)
let longest_first (values : string list) : string list =
  List.stable_sort (fun a b -> Int.compare (String.length b) (String.length a)) values

(* The values held with one more; the same list where it adds none. *)
let clean_register (values : string list) (minlen : int) (value : string) : string list =
  if String.length value < minlen then values
  else match List.filter (fun form -> String.length form >= minlen && not (List.mem form values))
               (clean_forms value) with
    | [] -> values
    | added -> longest_first (values @ added)

(* A registration reads the registry list and writes a new one, so requests
 * on other domains registering at once take turns, or one would be dropped.
 * Cleaning reads the list whole and needs no turn. *)
let clean_registering = Atomic.make false

let clean_add_util (ctx : ctx) (value : string) : unit =
  let cfg = clean_config ctx in
  match getp cfg "values" with
  | List r ->
    locked clean_registering (fun () ->
        let held = str_values (List r) in
        let values = clean_register held (to_int (getp cfg "min")) value in
        if values != held then r := List.map (fun s -> Str s) values)
  | _ -> ()

let call_values (ctx : ctx) : string list =
  match Hashtbl.find_opt ctx.c_out "clean" with Some (OClean values) -> values | _ -> []

(* For a value that is a secret of this call alone, which ends with it: a
 * client that kept each would hold and search more with every download. *)
let clean_add_call_util (ctx : ctx) (value : string) : unit =
  let minlen = to_int (getp (clean_config ctx) "min") in
  Hashtbl.replace ctx.c_out "clean" (OClean (clean_register (call_values ctx) minlen value))

(* Whether a text holds, at a place, a word given in lower case. *)
let says (text : string) (at : int) (word : string) : bool =
  let rec same i = i = String.length word
                   || (Char.lowercase_ascii text.[at + i] = word.[i] && same (i + 1)) in
  at + String.length word <= String.length text && same 0

(* Whether a URL begins at a place in a text, its scheme in any case: as it
 * stands, percent-encoded or in base64. *)
let starts_url (text : string) (at : int) : bool =
  let one i any = String.contains any (Char.lowercase_ascii text.[at + i]) in
  if says text at "http" then
    let rest = if says text (at + 4) "s" then at + 5 else at + 4 in
    says text rest "://" || says text rest "%3a%2f%2f"
  else
    at + 9 <= String.length text && one 0 "as" && one 1 "hf" && one 2 "r" && one 3 "0u" && one 4 "cu"
    && List.exists (says text (at + 5)) ["dovl"; "hm6ly"; "fm6ly"]

(* Where the next URL begins in a text; -1 where none does. *)
let rec url_start (text : string) (from : int) : int =
  if String.length text <= from then -1
  else match String.unsafe_get text from with
    | 'h' | 'H' | 'a' | 'A' | 's' | 'S' when starts_url text from -> from
    | _ -> url_start text (from + 1)

(* Whether a text holds a form of a link where a URL begins in it. *)
let found_by_url (form : string) : bool =
  let rec few at left = at < 0 || (0 < left && few (url_start form (at + 1)) (left - 1)) in
  starts_url form 0 && few 0 most_urls

(* In order, what one URL begins with stands before it, so the nearest before
 * it that it begins with is the longest. *)
let sort_links (urls : string list) : string array * int array =
  let urls = Array.of_list (List.sort String.compare urls) in
  let inner = Array.make (Array.length urls) (-1) in
  Array.iteri (fun i url ->
      let rec longest at =
        if at < 0 || String.starts_with ~prefix:urls.(at) url then at else longest inner.(at) in
      inner.(i) <- longest (i - 1)) urls;
  (urls, inner)

(* The longest URL held that a text begins with at a place. Each one that it
 * does begins the last of them sorted before what stands there as well. *)
let link_at (links : clean_links) (text : string) (at : int) : string option =
  let size = String.length text - at in
  let same url =
    let rec go i = if i < size && i < String.length url && url.[i] = text.[at + i] then go (i + 1) else i in
    go 0 in
  let rec last low high =
    if high <= low then low - 1
    else begin
      let mid = (low + high) / 2 in
      let url = links.li_urls.(mid) in
      let i = same url in
      if i < String.length url && (size <= i || text.[at + i] < url.[i]) then last low mid
      else last (mid + 1) high
    end in
  let rec longest i held =
    if i < 0 then None
    else if String.length links.li_urls.(i) <= held then Some links.li_urls.(i)
    else longest links.li_inner.(i) held in
  match last 0 (Array.length links.li_urls) with
  | -1 -> None
  | i -> longest i (same links.li_urls.(i))

(* Every map that some values hold, however deep. A record may hold one that it
 * stands in: a node is compared with the nearest above it, and with a mark
 * among the rest that moves down as the depth doubles. *)
let iter_maps (visit : value -> unit) (values : value list) : unit =
  let rec near node above left = match above with
    | up :: rest when 0 < left -> up == node || near node rest (left - 1)
    | _ -> false in
  let rec go = function
    | [] -> ()
    | (node, above, depth, mark) :: todo ->
      let inside = match node with
        | _ when node == mark || near node above clean_maxdepth -> []
        | Map m -> visit node; List.map snd m.entries
        | List r -> !r
        | _ -> [] in
      let above = node :: above and mark = if depth land (depth - 1) = 0 then node else mark in
      go (List.fold_left (fun todo sub -> match sub with
          | Map _ | List _ -> (sub, above, depth + 1, mark) :: todo
          | _ -> todo) todo inside) in
  go (List.map (fun node -> (node, [], 0, Noval)) values)

(* The model says where a link may stand: its name need not tell a capability.
 * None is registered, for a list holds many, and an entity keeps its own. *)
let call_links (ctx : ctx) (minlen : int) : clean_links option =
  let found = Hashtbl.create 64 in
  let add = function
    | Str link when minlen <= String.length link && String.exists (fun c -> c = '/' || c = '?') link ->
      Hashtbl.replace found link ()
    | _ -> () in
  let headers = match ctx.c_response with Some r -> r.rs_headers | None -> Noval in
  let field path =
    if String.starts_with ~prefix:"header:" path then begin
      add (header_ci headers (String.sub path 7 (String.length path - 7)));
      None
    end
    else Some (String.split_on_char '.' path) in
  let rec held node path = match node, path with
    | _, [] -> node
    | Map m, name :: rest -> held (Option.value ~default:Noval (List.assoc_opt name m.entries)) rest
    | _ -> Noval in
  (match ctx.c_entity with
   | None -> ()
   | Some ent ->
     let fields = List.filter_map field
         (str_values (getp (getp (getp ctx.c_config "entity") ent.e_name) "links")) in
     let part of_result = Option.fold ~none:Noval ~some:of_result ctx.c_result in
     let body = part (fun r -> r.rt_body) in
     if fields <> [] then begin
       iter_maps (fun node -> List.iter (fun path -> add (held node path)) fields)
         [ent.e_data; ctx.c_reqdata; body; part (fun r -> r.rt_resdata)];
       (* An answer already read has its text on the response before a result is made. *)
       let ctype = vstring (header_ci headers "content-type") in
       let read = match ctx.c_response with
         | Some r when not (is_binary_response ctx.c_point ctype) -> r.rs_body
         | _ -> Noval in
       (* An event stream, or an answer that did not parse, has its fields there alone. *)
       match (match part (fun r -> r.rt_text) with Noval -> read | text -> text) with
       | Str text when not (given body) || given (getp body raw_body_key) ->
         let names = List.map (fun path -> List.nth path (List.length path - 1)) fields in
         List.iter (fun link -> add (Str link)) (field_texts text names)
       | _ -> ()
     end);
  if Hashtbl.length found = 0 then None
  else begin
    let urls = Hashtbl.create 64 and alone = Hashtbl.create 8 in
    Hashtbl.iter (fun link () ->
        List.iter (fun form -> Hashtbl.replace (if found_by_url form then urls else alone) form ())
          (clean_forms link)) found;
    let (sorted, inner) = sort_links (List.of_seq (Hashtbl.to_seq_keys urls)) in
    Some { li_urls = sorted; li_inner = inner; li_alone = alone }
  end

(* The client's registry, and what this call alone masks beside it. *)
let call_config (ctx : ctx) : clean_config =
  let cfg = registry ctx in
  let values = match call_values ctx with
    | [] -> cfg.cg_values
    | own -> longest_first (cfg.cg_values @ own) in
  { cfg with cg_values = values; cg_links = call_links ctx cfg.cg_min }

(* Not a byte of a character's middle. *)
let begins (c : char) : bool = Char.code c land 0xC0 <> 0x80

let characters (text : string) : int =
  String.fold_left (fun count c -> if begins c then count + 1 else count) 0 text

let mask_value (cfg : clean_config) (value : string) : string =
  let rec tail at left =
    if left = 0 then at else tail (at - 1) (if begins value.[at - 1] then left - 1 else left) in
  if cfg.cg_hint = 0 || characters value <= 2 * cfg.cg_hint then cfg.cg_mask
  else begin
    let size = String.length value in
    let at = tail size cfg.cg_hint in
    cfg.cg_mask ^ String.sub value at (size - at)
  end

let sensitive_key (cfg : clean_config) (key : string option) : bool =
  match key with
  | None -> false
  | Some k ->
    (match int_of_string_opt k with
     | Some _ -> false
     | None -> List.exists (substr_contains (normkey k)) cfg.cg_keys)

(* The secrets of a text are masked at once: a mask could hide a name or a link
 * from the next search. A registered value that holds a field, as a key file
 * does, is masked whole. *)
let mask_spans (cfg : clean_config) (text : string) (spans : clean_span list) : string =
  let whole spans value =
    let clear = mask_value cfg value and size = String.length value in
    let rec go spans from = match str_index text value from with
      | -1 -> spans
      | at -> go ({ sn_from = at; sn_to = at + size; sn_clear = clear } :: spans) (at + size) in
    go spans 0 in
  let earlier a b = match Int.compare a.sn_from b.sn_from with 0 -> Int.compare b.sn_to a.sn_to | by -> by in
  if spans = [] then text
  else begin
    let out = Buffer.create (String.length text) in
    let last = List.fold_left (fun last span ->
        if last.sn_to <= span.sn_from then begin
          Buffer.add_string out last.sn_clear;
          Buffer.add_substring out text last.sn_to (span.sn_from - last.sn_to);
          span
        end
        else if last.sn_to < span.sn_to then { last with sn_to = span.sn_to; sn_clear = cfg.cg_mask }
        else last)
        { sn_from = 0; sn_to = 0; sn_clear = "" }
        (List.stable_sort earlier (List.rev (List.fold_left whole (List.rev spans) cfg.cg_values))) in
    Buffer.add_string out last.sn_clear;
    Buffer.add_substring out text last.sn_to (String.length text - last.sn_to);
    Buffer.contents out
  end

let link_spans (cfg : clean_config) (links : clean_links) (text : string) : clean_span list =
  let rec go spans at =
    if at < 0 then List.rev spans
    else
      let found = Option.fold ~none:spans ~some:(fun link ->
          { sn_from = at; sn_to = at + String.length link; sn_clear = mask_value cfg link } :: spans)
          (link_at links text at) in
      go found (url_start text (at + 1)) in
  if links.li_urls = [||] then [] else go [] (url_start text 0)

(* Whether an escape in a JSON string can hide what it says from a search of
 * the text. *)
let escaped (token : string) : bool =
  let rec go at =
    0 <= at && at + 1 < String.length token
    && (match token.[at + 1] with
        | '"' | '/' | 'u' | '\\' -> true
        | _ -> go (char_index token '\\' (at + 1))) in
  go (char_index token '\\' 0)

let rec clean_string ?(nest = 0) (cfg : clean_config) (text : string) : string =
  match cfg.cg_links with
  | Some links when Hashtbl.mem links.li_alone text -> mask_value cfg text
  | links ->
    let linked = Option.fold ~none:[] ~some:(fun links -> link_spans cfg links text) links in
    List.fold_left (fun out v ->
        if substr_contains out v then str_replace_all out v (mask_value cfg v) else out)
      (mask_spans cfg text (field_spans cfg text nest @ linked)) cfg.cg_values

(* JSON inside a text: what stands under a sensitive name, and each string that
 * holds JSON or a link in turn. A text need not begin where a string does, so
 * each quote may open one: every second quote belongs to the same reading,
 * which masks a value within another once. *)
and field_spans (cfg : clean_config) (text : string) (nest : int) : clean_span list =
  let spans = ref [] in
  let add from upto clear = spans := { sn_from = from; sn_to = upto; sn_clear = clear } :: !spans in
  let named = Hashtbl.create 8 in
  let secret token = match Hashtbl.find_opt named token with
    | Some known -> known
    | None ->
      let known = sensitive_key cfg (unquote token) in
      Hashtbl.add named token known;
      known in
  let masked = [| 0; 0 |] in
  let rec go at reading =
    if 0 <= at then begin
      let next = string_end text at in
      let token = String.sub text at (next - at) in
      let from = field_value text next in
      if masked.(reading) <= from && secret token then begin
        let upto = value_end text from in
        let value = String.sub text from (upto - from) in
        masked.(reading) <- upto;
        if value <> "" && value <> "null" then
          add from upto (quote (Option.fold ~none:cfg.cg_mask ~some:(mask_value cfg) (unquote value)))
      end;
      (match if escaped token then unquote_cut token else None with
       | Some said ->
         let clear = if nest < clean_maxnest then clean_string ~nest:(nest + 1) cfg said else cfg.cg_mask in
         if clear <> said then add at next (quote clear)
       | None -> ());
      (match cfg.cg_links with
       | Some links ->
         let link = between token in
         if Hashtbl.mem links.li_alone link then
           add (at + 1) (at + 1 + String.length link) (mask_value cfg link)
       | None -> ());
      go (char_index text '"' (max (at + 1) (next - 1))) (1 - reading)
    end in
  go (char_index text '"' 0) 0;
  List.rev !spans

let clean_key (ctx : ctx) (name : string) : bool = sensitive_key (registry ctx) (Some name)

(* Whether a named value is a secret: by its name, or since clean would mask
 * what it holds. Answered with clean off too: a redirect asks, not a diagnostic. *)
let clean_secret_util (ctx : ctx) (name : string) (text : string) : bool =
  clean_key ctx name || text <> clean_string (call_config ctx) text

(* Every scalar under a sensitive name, at any depth and of any shape: a
 * credential mistyped as a map or a number is still a credential, and the
 * validation error that rejects it quotes it. *)
let clean_add_sensitive ?(under = false) (ctx : ctx) (v : value) : unit =
  let cfg = registry ctx in
  let rec walk v under depth seen =
    if depth < clean_maxdepth then begin
      match v with
      | Str s -> if under then clean_add_util ctx s
      | Num n -> if under then List.iter (clean_add_util ctx) [stringify v; number_text n]
      | Map m when not (List.memq v seen) ->
        List.iter (fun (k, x) ->
            walk x (under || sensitive_key cfg (Some k)) (depth + 1) (v :: seen)) m.entries
      | List r when not (List.memq v seen) ->
        List.iter (fun x -> walk x under (depth + 1) (v :: seen)) !r
      | _ -> ()
    end in
  walk v under 0 []

(* A registered value used as a property name is masked like any other
 * string; names that mask alike take a counter, so none is lost. *)
let clean_name (cfg : clean_config) (out : value) (key : string) : string =
  let name = clean_string cfg key in
  let taken = keysof out in
  if name = key || not (List.mem name taken) then name
  else
    let rec next i =
      let n = name ^ "#" ^ string_of_int i in
      if List.mem n taken then next (i + 1) else n in
    next 1

(* A live body of this call that is bytes, and its type. A response read as
 * text does not say how many bytes it was, so it is not sized. *)
type binary_body = { bin_live : string list; bin_type : string option; bin_sized : bool }

(* The request body of a point the model marks binary, and a response body
 * that is bytes. A Str shorter than the registry accepts is not told from
 * ordinary text. *)
let binary_bodies (ctx : ctx) (cfg : clean_config) : binary_body list =
  let live = List.filter_map (function Str s when cfg.cg_min <= String.length s -> Some s | _ -> None) in
  let body = getp ctx.c_point "body" in
  let spec_body = match ctx.c_spec with Some sp -> sp.sp_body | None -> Noval in
  let sent = match getp body "kind", getp body "binary" with
    | Str "raw", Bool true ->
      let lifted = match ctx.c_sources with
        | Some l -> (match List.assoc_opt raw_body_key l with
            | Some (LSource s) -> Str s.bs_data
            | Some (LValue v) -> v
            | None -> Noval)
        | None -> Noval in
      [{ bin_live = live [spec_body; lifted; getp ctx.c_reqdata raw_body_key];
         bin_type = (match getp body "media" with Str m -> Some m | _ -> None); bin_sized = true }]
    | _ -> [] in
  (* The body is a string here, so an encoded multipart body, and a form body
   * that carries a file, are told by the point's kind. *)
  let files = match getp body "fields" with
    | List r -> List.exists (fun f -> getp f "binary" = Bool true) !r
    | _ -> false in
  let encoded = match getp body "kind" with
    | Str "multipart" -> true
    | Str "form" -> files
    | _ -> false in
  let sent = if not encoded then sent else
      let spec_headers = match ctx.c_spec with Some sp -> sp.sp_headers | None -> Noval in
      sent @ [{ bin_live = live [spec_body];
                bin_type = (match vstring (header_ci spec_headers "content-type") with
                    | "" -> None | t -> Some t);
                bin_sized = true }] in
  let answered = match ctx.c_response with
    | Some r ->
      let ctype = vstring (header_ci r.rs_headers "content-type") in
      if is_binary_response ctx.c_point ctype then
        let text = match ctx.c_result with Some rt -> rt.rt_text | None -> Noval in
        [{ bin_live = live [r.rs_body; text]; bin_type = (if ctype = "" then None else Some ctype);
           bin_sized = false }]
      else []
    | None -> [] in
  List.filter (fun b -> b.bin_live <> []) (sent @ answered)

(* Bytes are described, never copied (ADR-006): the kind, and the size and
 * media type where they are known. A Str is the only carrier here, and it
 * is bytes only as a live body. *)
let describe_binary (bins : binary_body list) (s : string) : value option =
  match List.find_opt (fun b -> List.mem s b.bin_live) bins with
  | Some b ->
    let desc = jo [("binary$", Str "bytes")] in
    if b.bin_sized then setp desc "size" (vint_of (String.length s));
    (match b.bin_type with Some m -> setp desc "type" (Str m) | None -> ());
    Some desc
  | None -> None

(* A masked plain-data COPY: functions dropped, cycles cut, and nothing
 * shared with the live value, whose spec must stay raw. *)
let rec clean_snapshot (cfg : clean_config) (bin : binary_body list) (v : value) (key : string option)
    (depth : int) (seen : value list) : value =
  match v with
  | Noval | Null -> v
  | Str s ->
    if sensitive_key cfg key then Str (mask_value cfg s)
    else (match describe_binary bin s with Some desc -> desc | None -> Str (clean_string cfg s))
  | Func _ | Sentinel _ -> clean_drop
  | Bool _ | Num _ -> if sensitive_key cfg key then Str cfg.cg_mask else v
  | Map _ | List _ ->
    if depth >= clean_maxdepth || List.memq v seen then Str clean_circular
    else if sensitive_key cfg key then Str cfg.cg_mask
    else begin
      let seen = v :: seen in
      match v with
      | Map m ->
        let out = empty_map () in
        List.iter (fun (k, x) ->
            match clean_snapshot cfg bin x (Some k) (depth + 1) seen with
            | Sentinel "clean_drop" -> ()
            | c -> setp out (clean_name cfg out k) c) m.entries;
        out
      | List r ->
        lst (List.map (fun x ->
            match clean_snapshot cfg bin x None (depth + 1) seen with
            | Sentinel "clean_drop" -> Null
            | c -> c) !r)
      | _ -> v
    end

let clean_util (ctx : ctx) (v : value) : value =
  if clean_off ctx then v
  else
    let cfg = call_config ctx in
    match v with
    | Str s -> Str (clean_string cfg s)
    | _ ->
      (match clean_snapshot cfg (binary_bodies ctx cfg) v None 0 [] with
       | Sentinel "clean_drop" -> Noval
       | c -> c)

(* A token carried onto an error, cleaned like the rest. *)
let clean_token (ctx : ctx) (t : resume_token) : resume_token =
  if clean_off ctx then t
  else
    let c = clean_string (call_config ctx) in
    { t with tk_entity = c t.tk_entity; tk_slot = c t.tk_slot; tk_part = c t.tk_part;
             tk_etag = c t.tk_etag; tk_match = List.map (fun (k, v) -> (k, c v)) t.tk_match }

(* An exception is immutable and of any shape, so one that never passed
 * through make_error (a hook's, a fetcher's) leaves as a cleaned copy: a
 * standard string-carrying one keeps its constructor, and any other whose
 * printed form quotes a registered value leaves as a Failure of that form,
 * cleaned. *)
let clean_exn (ctx : ctx) (e : exn) : exn =
  if clean_off ctx then e
  else
    let cfg = call_config ctx in
    match e with
    | Sdk_error_exc er ->
      Sdk_error_exc { err_code = clean_string cfg er.err_code; err_msg = clean_string cfg er.err_msg;
                      err_result = clean_util ctx er.err_result; err_spec = clean_util ctx er.err_spec;
                      err_resume = Option.map (clean_token ctx) er.err_resume }
    | Failure msg -> Failure (clean_string cfg msg)
    | Invalid_argument msg -> Invalid_argument (clean_string cfg msg)
    | Struct_error msg -> Struct_error (clean_string cfg msg)
    | _ ->
      let text = Printexc.to_string e in
      let cleaned = clean_string cfg text in
      if cleaned = text then e else Failure cleaned

(* The body is serialised here, where clean cannot mask a field by its name,
 * so only its size is kept; explain.spec.body holds the payload. A record
 * cleaned before has no body left, and keeps the size it was given. *)
let sent_fetchdef (cleaned : value) (live : value) : value =
  let fetchdef = jo [] in
  List.iter (fun key ->
      match getp cleaned key with
      | Noval -> ()
      | v -> setp fetchdef key v)
    ["url"; "method"; "headers"];
  (match getp live "body", getp live "bodySize" with
   | Str b, _ -> setp fetchdef "bodySize" (vint_of (String.length b))
   | _, Noval -> ()
   | _, size -> setp fetchdef "bodySize" size);
  fetchdef

(* The explain map is the CALLER's, so it is cleaned in place: what they hold
 * after the call is the cleaned record. An omap is a mutable record, so its
 * entries are replaced under the value the caller still references. Its
 * result is a snapshot (result_to_value), never the live result, so err is
 * pruned from it in place. *)
let clean_explain (ctx : ctx) : unit =
  match ctx.c_ctrl.ctrl_explain with
  | Map m as ex ->
    let off = (match (cu ctx).u_clean ctx ex with
     | Map cm as cleaned when cm != m ->
       (match getp ex "fetchdef", getp cleaned "fetchdef" with
        | (Map _ as live), (Map _ as copied) -> setp cleaned "fetchdef" (sent_fetchdef copied live)
        | _ -> ());
       m.entries <- cm.entries;
       false
     | _ -> true) in
    (match getp ex "result" with
     | Map _ as r ->
       ignore (delprop r (Str "err"));
       (* With clean off it holds the live result's data, as the entity does. *)
       if off then
         List.iter (fun key -> match getp r key with Noval -> () | held -> setp r key (clone held))
           ["body"; "resdata"]
     | _ -> ())
  | _ -> ()

(* The serialised context leaves the pipeline (a logger, an error dump), so
 * it is the cleaned record; the live fields stay raw for the pipeline's use.
 * An OCaml record has no default print, so this is the SDK's own
 * serialisation of a context. *)
let ctx_to_value (ctx : ctx) : value =
  let record = jo [
      ("id", Str ctx.c_id);
      ("op", jo [("entity", Str ctx.c_op.op_entity); ("name", Str ctx.c_op.op_name);
                 ("input", Str ctx.c_op.op_input); ("points", ctx.c_op.op_points);
                 ("alias", ctx.c_op.op_alias)]);
      ("spec", (match ctx.c_spec with Some s -> spec_to_value s | None -> Noval));
      ("entity", (match ctx.c_entity with Some e -> Str e.e_name | None -> Noval));
      ("result", (match ctx.c_result with Some r -> result_to_value r | None -> Noval));
      ("response", (match ctx.c_response with
           | Some r -> jo [("status", vint_of r.rs_status); ("statusText", Str r.rs_status_text);
                           ("headers", r.rs_headers); ("body", r.rs_body)]
           | None -> Noval));
      ("meta", ctx.c_meta) ] in
  match ctx.c_utility with Some u -> u.u_clean ctx record | None -> clean_util ctx record

(* The client's own serialisation: its name and mode, never its options. *)
let client_to_value (client : sdk_client) : value =
  jo [("name", Str "ProjectName"); ("mode", Str client.cl_mode)]

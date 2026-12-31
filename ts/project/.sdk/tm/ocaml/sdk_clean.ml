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
let clean_circular = "[circular]"
let clean_drop = Sentinel "clean_drop"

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

(* The encoded forms a value travels in. *)
let clean_forms (value : string) : string list =
  let out = ref [] in
  let add s = if s <> "" && not (List.mem s !out) then out := !out @ [s] in
  add value;
  add (base64_encode value);
  add (escurl_s value);
  (let j = json_encode (Str value) in
   if String.length j >= 2 then add (String.sub j 1 (String.length j - 2)));
  !out

(* A registration reads the registry list and writes a new one, so requests
 * on other domains registering at once take turns, or one would be dropped.
 * Cleaning reads the list whole and needs no turn. *)
let clean_registering = Atomic.make false

let clean_add_util (ctx : ctx) (value : string) : unit =
  let cfg = clean_config ctx in
  let minlen = match getp cfg "min" with Num n -> int_of_float n | _ -> 4 in
  match getp cfg "values" with
  | List r when String.length value >= minlen ->
    locked clean_registering (fun () ->
        let have = str_values (List r) in
        let add = List.filter (fun f -> String.length f >= minlen && not (List.mem f have))
            (clean_forms value) in
        (* Longest first, so a value is never masked by a substring of itself. *)
        if add <> [] then
          r := List.map (fun s -> Str s)
              (List.stable_sort (fun a b -> compare (String.length b) (String.length a)) (have @ add)))
  | _ -> ()

let mask_value (cfg : value) (value : string) : string =
  let hint = match getp cfg "hint" with Num n -> int_of_float n | _ -> 0 in
  let mask = match getp cfg "mask" with Str s -> s | _ -> "[redacted]" in
  if hint > 0 && String.length value > 2 * hint
  then mask ^ String.sub value (String.length value - hint) hint
  else mask

let clean_string (cfg : value) (text : string) : string =
  List.fold_left (fun out v ->
      if substr_contains out v then str_replace_all out v (mask_value cfg v) else out)
    text (str_values (getp cfg "values"))

let sensitive_key (cfg : value) (key : string option) : bool =
  match key with
  | None -> false
  | Some k ->
    (match int_of_string_opt k with
     | Some _ -> false
     | None ->
       let nk = normkey k in
       List.exists (fun sk -> substr_contains nk sk) (str_values (getp cfg "keys")))

(* Whether a named value is a secret: by its name, or by a registered value it
 * holds. Answered with clean off too: a redirect asks, not a diagnostic. *)
let clean_secret_util (ctx : ctx) (name : string) (text : string) : bool =
  let cfg = clean_config ctx in
  sensitive_key cfg (Some name) || List.exists (substr_contains text) (str_values (getp cfg "values"))

(* Every scalar under a sensitive name, at any depth and of any shape: a
 * credential mistyped as a map or a number is still a credential, and the
 * validation error that rejects it quotes it. *)
let clean_add_sensitive ?(under = false) (ctx : ctx) (v : value) : unit =
  let cfg = clean_config ctx in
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
let clean_name (cfg : value) (out : value) (key : string) : string =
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
let binary_bodies (ctx : ctx) (cfg : value) : binary_body list =
  let minlen = match getp cfg "min" with Num n -> int_of_float n | _ -> 4 in
  let live = List.filter_map (function Str s when minlen <= String.length s -> Some s | _ -> None) in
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
let rec clean_snapshot (cfg : value) (bin : binary_body list) (v : value) (key : string option)
    (depth : int) (seen : value list) : value =
  match v with
  | Noval | Null -> v
  | Str s ->
    if sensitive_key cfg key then Str (mask_value cfg s)
    else (match describe_binary bin s with Some desc -> desc | None -> Str (clean_string cfg s))
  | Func _ | Sentinel _ -> clean_drop
  | Bool _ | Num _ -> if sensitive_key cfg key then getp cfg "mask" else v
  | Map _ | List _ ->
    if depth >= clean_maxdepth || List.memq v seen then Str clean_circular
    else if sensitive_key cfg key then getp cfg "mask"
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
  let cfg = clean_config ctx in
  if getp cfg "active" = Bool false then v
  else match v with
    | Str s -> Str (clean_string cfg s)
    | _ ->
      (match clean_snapshot cfg (binary_bodies ctx cfg) v None 0 [] with
       | Sentinel "clean_drop" -> Noval
       | c -> c)

(* A token carried onto an error, cleaned like the rest. *)
let clean_token (ctx : ctx) (t : resume_token) : resume_token =
  let cfg = clean_config ctx in
  if getp cfg "active" = Bool false then t
  else
    let c = clean_string cfg in
    { t with tk_entity = c t.tk_entity; tk_slot = c t.tk_slot; tk_part = c t.tk_part;
             tk_etag = c t.tk_etag; tk_match = List.map (fun (k, v) -> (k, c v)) t.tk_match }

(* An exception is immutable and of any shape, so one that never passed
 * through make_error (a hook's, a fetcher's) leaves as a cleaned copy: a
 * standard string-carrying one keeps its constructor, and any other whose
 * printed form quotes a registered value leaves as a Failure of that form,
 * cleaned. *)
let clean_exn (ctx : ctx) (e : exn) : exn =
  let cfg = clean_config ctx in
  if getp cfg "active" = Bool false then e
  else match e with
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

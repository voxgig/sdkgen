(* The hmac feature: each attempt that reaches the base transport is signed
 * afresh, with a new nonce and timestamp, so a retry is never a replay; a
 * response that never reaches the transport is never signed. *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers
open Sdk_runtime
open Sdk_features

let text v key = match getp v key with Str s -> s | _ -> ""

let option ctx id = Sdk_option.option ctx (Sdk_option.entry id)

(* The scheme of the client's set that signs; none where the client
 * authenticates some other way. *)
let signing_scheme (ctx : ctx) : value =
  match List.find_opt (fun s -> getp s "kind" = Str "hmac")
          (Sdk_option.schemes_of (Sdk_option.auth_set ctx)) with
  | Some s -> s
  | None -> Noval

(* The signing scheme's format; none where the client authenticates some other way. *)
let signing_format (ctx : ctx) : value =
  match getp (signing_scheme ctx) "hmac" with Map _ as format -> format | _ -> Noval

let parts (format : value) (key : string) : string list =
  match getp format key with
  | List r -> List.map (function Str s -> s | _ -> "") !r
  | _ -> []

let fill (parts : string list) (values : (string * string) list) : string =
  String.concat "" (List.mapi (fun i part ->
      if 0 = i mod 2 then part
      else match List.assoc_opt part values with Some v -> v | None -> "") parts)

let random_bytes (n : int) : string =
  try
    let ic = open_in_bin "/dev/urandom" in
    let out = really_input_string ic n in
    close_in ic;
    out
  with _ ->
    Random.self_init ();
    String.init n (fun _ -> Char.chr (Random.int 256))

let encode (bytes : string) (output : string) : string =
  if output = "hex" then Hmac_crypto.hex bytes
  else
    let b64 = base64_encode bytes in
    if output <> "base64url" then b64
    else
      let url = String.map (function '+' -> '-' | '/' -> '_' | c -> c) b64 in
      let n = ref (String.length url) in
      while !n > 0 && url.[!n - 1] = '=' do decr n done;
      String.sub url 0 !n

let unhex (s : string) : string option =
  let n = String.length s in
  if n = 0 || n mod 2 <> 0 then None
  else
    try Some (String.init (n / 2) (fun i -> Char.chr (int_of_string ("0x" ^ String.sub s (2 * i) 2))))
    with _ -> None

(* As lenient as atob: padding may be left off, never misplaced. *)
let unbase64 (text : string) : string option =
  let n = ref (String.length text) in
  while !n > 0 && text.[!n - 1] = '=' do decr n done;
  let raw = String.sub text 0 !n in
  if String.length raw mod 4 = 1 || String.length text - !n > 2 then None
  else
    try
      let buf = Buffer.create (String.length raw) in
      let acc = ref 0 and bits = ref 0 in
      String.iter (fun c ->
          acc := (!acc lsl 6) lor String.index b64_alphabet c;
          bits := !bits + 6;
          if !bits >= 8 then begin
            bits := !bits - 8;
            Buffer.add_char buf (Char.chr ((!acc lsr !bits) land 0xff))
          end) raw;
      Some (Buffer.contents buf)
    with Not_found -> None

let key_bytes (secret : string) (decode : string) : string option =
  match decode with
  | "hex" -> unhex secret
  | "base64" -> unbase64 secret
  | _ -> Some secret

(* The instant as JavaScript's toISOString writes it, in UTC. *)
let iso (ms : float) : string =
  let ms = Int64.of_float ms in
  let fdiv a b = Int64.(let q = div a b in if rem a b <> 0L && (compare a 0L < 0) <> (compare b 0L < 0) then sub q 1L else q) in
  let days = fdiv ms 86_400_000L in
  let rem = Int64.(to_int (sub ms (mul days 86_400_000L))) in
  let z = Int64.to_int days + 719_468 in
  let era = (if z >= 0 then z else z - 146_096) / 146_097 in
  let doe = z - era * 146_097 in
  let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365 in
  let doy = doe - (365 * yoe + yoe / 4 - yoe / 100) in
  let mp = (5 * doy + 2) / 153 in
  let day = doy - (153 * mp + 2) / 5 + 1 in
  let month = if mp < 10 then mp + 3 else mp - 9 in
  let year = yoe + era * 400 + (if month <= 2 then 1 else 0) in
  Printf.sprintf "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ" year month day
    (rem / 3_600_000) (rem / 60_000 mod 60) (rem / 1000 mod 60) (rem mod 1000)

let stamp (ms : float) (time : string) : string =
  match time with
  | "unixms" -> Printf.sprintf "%.0f" (Float.trunc ms)
  | "iso" -> iso ms
  | _ -> Printf.sprintf "%.0f" (floor (ms /. 1000.))

let find (text : string) (sub : string) : int option =
  let n = String.length text and m = String.length sub in
  let rec at i = if i + m > n then None else if String.sub text i m = sub then Some i else at (i + 1) in
  at 0

(* The request's host, path and query, the query with its `?`; a bare path has no host. *)
let split_url (url : string) : string * string * string =
  let url = match String.index_opt url '#' with Some i -> String.sub url 0 i | None -> url in
  let host, rest =
    match find url "://" with
    | Some at ->
      let after = String.sub url (at + 3) (String.length url - at - 3) in
      let stop = ref (String.length after) in
      String.iteri (fun i c -> if (c = '/' || c = '?') && i < !stop then stop := i) after;
      String.sub after 0 !stop, String.sub after !stop (String.length after - !stop)
    | None -> "", url in
  let path, query =
    match String.index_opt rest '?' with
    | Some q -> String.sub rest 0 q, String.sub rest q (String.length rest - q)
    | None -> rest, "" in
  (host, (if path = "" then "/" else path), (if query = "?" then "" else query))

(* The bytes the transport sends, or the kind of a body it would have to buffer:
   a function body is one the transport reads as it sends. *)
let body_bytes (ctx : ctx) (fetchdef : value) : (string, string) Stdlib.result =
  let ctype = String.lowercase_ascii (Sdk_binary.header_value (getp fetchdef "headers") "content-type") in
  if getpath_s ctx.c_point "body.kind" = Str "multipart"
  || (String.length ctype >= 10 && String.sub ctype 0 10 = "multipart/") then Error "multipart"
  else match getp fetchdef "body" with
    | Func _ -> Error "stream"
    | Noval | Null -> Ok ""
    | Str s -> Ok s
    | v -> Ok (jsonify ~flags:(jo [("indent", Num 0.)]) v)

(* A copy, so the signature never lands in the spec a later attempt starts from. *)
let with_header (fetchdef : value) (name : string) (value : string) : value =
  let out = empty_map () in
  List.iter (fun k -> setp out k (getp fetchdef k)) (keysof fetchdef);
  let headers = empty_map () in
  let given = getp fetchdef "headers" in
  List.iter (fun k -> if String.lowercase_ascii k <> name then setp headers k (getp given k))
    (keysof given);
  setp headers name (Str value);
  setp out "headers" headers;
  out

(* HMAC-SHA256: the one digest the vendored crypto carries. *)
let hmac (key : string) (data : string) : string = Hmac_crypto.hmac key data

let make () : feature =
  let f = { f_name = "hmac"; f_version = "0.0.1"; f_active = true; f_options = Noval;
            f_init = (fun _ _ -> ()); f_hook = (fun _ _ -> ()) } in
  let record ctx = track_bucket (cc ctx) "hmac" (fun () -> jo [("signed", Num 0.); ("refused", Num 0.)]) in
  let lock = Atomic.make false in
  let count ctx key = let bucket = record ctx in locked lock (fun () -> bump_num bucket key 1.) in
  let refuse ctx code why =
    count ctx "refused";
    let why = match clean_util ctx (Str why) with Str s -> s | _ -> why in
    Error (ctx_make_error ctx code why) in
  let sign format ctx url fetchdef =
    if Sdk_origin.bare_of ctx url fetchdef <> None then Ok fetchdef else
    let testmode = Sdk_option.option ctx Sdk_option.derived_testmode = Bool true in
    let bound = signing_scheme ctx in
    (* The option a slot of the scheme binds; the slot's name where none does. *)
    let slot_path slot = Sdk_option.path (Option.value (Sdk_option.slot_id ~name:slot bound) ~default:slot) in
    (* Each read as the secrets feature resolved it, where it is on. *)
    let slot_text slot = match Sdk_option.held_option ctx (Sdk_option.slot_id ~name:slot bound) with
      | Str s -> s
      | _ -> "" in
    let id = slot_text "id" in
    let secret = slot_text "secret" in
    let id_at = slot_path "id" and secret_at = slot_path "secret" in
    if id = "" || secret = "" then
      (if testmode then Ok fetchdef
       else refuse ctx "hmac_credential"
           ("the hmac scheme signs with the " ^ id_at ^ " and " ^ secret_at ^ " options, and "
            ^ (if id = "" then id_at else secret_at) ^ " is not set"))
    else
      match uncarried_digest bound with
      | Some digest ->
        let sdkname = match getpath_s ctx.c_config "main.name" with Str s when s <> "" -> s | _ -> "SDK" in
        refuse ctx "hmac_digest" (digest_refusal sdkname (text bound "name") digest)
      | None ->
        let decode = text format "decode" in
        match key_bytes secret decode with
        | None -> refuse ctx "hmac_secret" ("the " ^ secret_at ^ " option is not " ^ decode)
        | Some key ->
          let sign_parts = parts format "sign" and value_parts = parts format "value" in
          let hashed = List.mem "bodyhash" sign_parts || List.mem "bodyhash" value_parts in
          match (if hashed then body_bytes ctx fetchdef else Ok "") with
          | Error kind ->
            refuse ctx "hmac_body" ("the hmac scheme hashes the body it signs, and a " ^ kind
                                    ^ " body cannot be hashed without buffering it")
          | Ok body ->
            let seam id = if testmode then option ctx id else Noval in
            let host, path, search = split_url url in
            let nonce = match seam "system.nonce" with
              | Str s -> s
              | _ ->
                let bytes = match getpath_s format "nonce.bytes" with
                  | Num n when n >= 1. -> int_of_float n | _ -> 16 in
                encode (random_bytes bytes) (text (getp format "nonce") "output") in
            let ms = match seam "system.now" with Num n -> n *. 1000. | _ -> Unix.gettimeofday () *. 1000. in
            let values = [
              ("method", String.uppercase_ascii (match getp fetchdef "method" with Str m -> m | _ -> "GET"));
              ("path", if text format "path" = "path+query" then path ^ search else path);
              ("query", if search = "" then "" else String.sub search 1 (String.length search - 1));
              ("host", host);
              (* No transport here adds a type of its own, so the header given is the type sent. *)
              ("contenttype", Sdk_binary.header_value (getp fetchdef "headers") "content-type");
              ("nonce", nonce);
              ("timestamp", stamp ms (text format "time"));
              ("bodyhash", if hashed then encode (Hmac_crypto.sha256 body) (text (getp format "body") "output") else "");
              ("id", id);
            ] in
            let signature = encode (hmac key (fill sign_parts values)) (text format "output") in
            count ctx "signed";
            Ok (with_header fetchdef (text format "header")
                  (fill value_parts (values @ [("signature", signature)]))) in
  f.f_init <- (fun ctx opts ->
      f.f_active <- opt_active opts;
      if f.f_active then begin
        ignore (record ctx);
        match signing_format ctx with
        | Map _ as format ->
          (* The signature's header is masked by its name, as a credential header is. *)
          let header = text format "header" in
          (if not (sensitive_key ctx.c_cleancfg (Some header)) then
             match getp ctx.c_cleancfg "keys" with
             | List r -> r := !r @ [Str (normkey header)]
             | _ -> ());
          let u = cu ctx in
          (cc ctx).cl_signer <- Some (sign format);
          let inner = u.u_fetcher in
          u.u_fetcher <- (fun fctx url fd ->
              match sign format fctx url fd with
              | Ok signed -> inner fctx url signed
              | Error err -> (Noval, Some err))
        | _ -> ()
      end);
  f

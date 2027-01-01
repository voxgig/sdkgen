(* ProjectName SDK utility: transfer *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers
open Sdk_media

(* Whether two URLs are on different origins, or one of them on none. *)
let cross_origin (a : url_parts) (b : url_parts) : bool =
  let at = Sdk_origin.origin_of (site_of a) in
  at = "" || at <> Sdk_origin.origin_of (site_of b)

(* The shortest text in a URL's query that is taken for a secret by its length. *)
let secret_length = 16

let media_type = ["application/"; "audio/"; "font/"; "image/"; "message/"; "model/"; "multipart/"; "text/"; "video/"]

(* By its name, or as text too long for a word. A signed URL states plain values
 * too, such as `host` and `3600`, which a mask would hide wherever they occur. *)
let secret_value (ctx : ctx) (name : string) (value : string) : bool =
  Sdk_clean.clean_key ctx name
  || (secret_length <= Sdk_clean.characters value
      && not (String.exists (String.contains " \t\n\011\012\r") value)
      && not (List.exists (fun prefix -> String.starts_with ~prefix value) media_type))

(* What a capability URL holds that is a secret: the whole of it, its query, and
 * each value there that may be one. *)
let capability_forms (ctx : ctx) (url : string) (p : url_parts) : string list =
  let (route, mark, _) = part_url p.u_rest in
  let host = List.hd (List.rev (String.split_on_char '@' p.u_host)) in
  let query = if mark = "" then "" else String.sub mark 1 (String.length mark - 1) in
  (* As a form gives it: a plus sign is a space. *)
  let decoded text = pct_decode (String.map (fun c -> if c = '+' then ' ' else c) text) in
  let secret pair = match String.index_opt pair '=' with
    | None -> None
    | Some at ->
      let value = decoded (String.sub pair (at + 1) (String.length pair - at - 1)) in
      if secret_value ctx (decoded (String.sub pair 0 at)) value then Some value else None in
  url :: (host ^ route ^ if query = "" then "" else mark)
  :: (if query = "" then [] else query :: List.filter_map secret (String.split_on_char '&' query))

(* A capability URL on another origin is a secret of this call from the moment
 * it is seen. *)
let register_capability (ctx : ctx) (url : string) (p : url_parts) : unit =
  List.iter ((cu ctx).u_clean_add_call ctx) (capability_forms ctx url p)

(* A Location an answer gives on another origin than the request's names a
 * resource there, such as an upload session: a capability from the moment
 * the answer arrives, before any hook sees it. *)
let register_location (ctx : ctx) (requested : string) (fetched : value) : unit =
  match header_ci (getp fetched "headers") "location", parse_url requested with
  | Str loc, Some from when loc <> "" ->
    let target = resolve_url from loc in
    (match parse_url target with
     | Some t when cross_origin t from -> register_capability ctx target t
     | _ -> ())
  | _ -> ()

(* The error of a request that failed and cannot go again: what it failed with,
 * an error's text or else the answer. *)
let body_spent (res : value) (failure : string option) (again : string) : sdk_error =
  let failed = match failure, getp res "status" with
    | Some text, _ -> text
    | None, Num n -> "status " ^ string_of_int (int_of_float n)
    | None, _ -> "no response" in
  mk_error "binary_source_spent"
    ("The request failed (" ^ failed ^ ") and is not " ^ again
     ^ ": its body is a stream, which cannot be sent again.")

(* The definition for another attempt: a body that streams is a fresh copy, none
 * where its sources can be read only once. *)
let resend (fetchdef : value) : value option =
  match getp fetchdef "body", getp fetchdef "reopen" with
  | Func _, (Func _ as reopen) ->
    let def = empty_map () in
    List.iter (fun k -> setp def k (getp fetchdef k)) (keysof fetchdef);
    setp def "body" (call_vfn reopen Noval);
    Some def
  | Func _, _ -> None
  | _ -> Some fetchdef

(* A request that states no bytes is whole with its headers, so what its body
 * gives is read before they go. *)
let check_empty (fetchdef : value) : sdk_error option =
  match getp fetchdef "body", getp (getp fetchdef "headers") "content-length" with
  | (Func _ as body), Str "0" ->
    (match call_vfn body Noval with
     | exception Sdk_error_exc e -> Some e
     | _ -> None)
  | _ -> None

let binary_options (ctx : ctx) : value = Sdk_option.feature_options ctx "binary"

(* A file transfer is bounded by a connect and an idle limit, never by a
 * deadline on the whole exchange. The SDK ships no transport and cannot
 * interrupt a supplied system.fetch, so the limits are checked where it
 * sees time pass: connect when the fetch first pulls the request body or
 * returns, idle at each pull of the request body and each chunk of the
 * response stream. The clock is the binary feature's now option when given
 * (a suite's), else the wall clock of Sdk_helpers. *)
let timed_transfer (ctx : ctx) (fetchdef : value) (send : value -> value * sdk_error option)
  : value * sdk_error option =
  let bopts = binary_options ctx in
  let limit key dflt = float_of_int (Sdk_binary.numeric_option (getp bopts key) dflt) in
  let connect = limit "connect" 10000 and idle = limit "idle" 30000 in
  if connect <= 0. && idle <= 0. then send fetchdef
  else begin
    let now () = match getp bopts "now" with
      | Func _ as f -> (match call_vfn f Noval with Num n -> n | _ -> default_now_ms ())
      | _ -> default_now_ms () in
    let start = now () in
    let last = ref start and moved = ref false and expired = ref None in
    let expire kind ms =
      let e = mk_error "timeout"
          ("File transfer " ^ (if kind = "connect" then "did not start within its connect timeout"
                               else "moved no byte within its idle timeout") ^
           " of " ^ string_of_int (int_of_float ms) ^ "ms") in
      expired := Some e;
      raise (Sdk_error_exc e) in
    (* Each byte moved resets idle; once a limit has expired nothing is read again. *)
    let tick () =
      (match !expired with Some e -> raise (Sdk_error_exc e) | None -> ());
      let t = now () in
      if not !moved then begin
        moved := true;
        if connect > 0. && t -. start > connect then expire "connect" connect
      end
      else if idle > 0. && t -. !last > idle then expire "idle" idle;
      last := t in
    let wrap reader = Func (fun _ v _ _ ->
        (match !expired with Some e -> raise (Sdk_error_exc e) | None -> ());
        let r = call_vfn reader v in
        (match r with Str _ -> tick () | _ -> ());
        r) in
    let fd = empty_map () in
    List.iter (fun k -> setp fd k (getp fetchdef k)) (keysof fetchdef);
    (match getp fetchdef "body" with Func _ as b -> setp fd "body" (wrap b) | _ -> ());
    (match getp fetchdef "reopen" with
     | Func _ as r -> setp fd "reopen" (Func (fun _ v _ _ -> wrap (call_vfn r v)))
     | _ -> ());
    match send fd with
    | exception Sdk_error_exc e when e.err_code = "timeout" -> (Noval, Some e)
    | (res, err) ->
      match res with
      | Map _ ->
        (match tick () with
         | exception Sdk_error_exc e -> Sdk_binary.cancel_answer res; (Noval, Some e)
         | () ->
           (* The answer's body is let go once, whoever asks for it first. *)
           let given = getp res "cancel" and released = ref false in
           let cancel () = match given with
             | Func _ as c when not !released ->
               released := true;
               (try ignore (call_vfn c Noval) with _ -> ())
             | _ -> () in
           (match given with Func _ -> setp res "cancel" (Func (fun _ _ _ _ -> cancel (); Noval)) | _ -> ());
           (* Idle is the network's: timed from the start of each read to its
              return, never while the reader holds a chunk. *)
           let read_tick began =
             (match !expired with Some e -> raise (Sdk_error_exc e) | None -> ());
             if idle > 0. && now () -. began > idle then expire "idle" idle in
           List.iter (fun key ->
               match getp res key with
               | Func _ as st ->
                 setp res key (Func (fun _ v _ _ ->
                     (match !expired with Some e -> cancel (); raise (Sdk_error_exc e) | None -> ());
                     let began = now () in
                     let r = call_vfn st v in
                     (try read_tick began with e -> cancel (); raise e);
                     r))
               | _ -> ()) ["stream"; "body"];
           (res, err))
      | _ -> (res, err)
  end

let loopback_hosts = ["127.0.0.1"; "[::1]"; "localhost"]

let transfer_hosts (ctx : ctx) : string list =
  match getp (binary_options ctx) "hosts" with
  | List r -> List.filter_map (function
      | Str h when String.trim h <> "" -> Some (String.lowercase_ascii (String.trim h))
      | _ -> None) !r
  | _ -> []

(* Why a file transfer may not take a hop, or None. *)
let hop_refusal (ctx : ctx) (upload : bool) (from : url_parts) (target : url_parts) : string option =
  if target.u_scheme <> "http" && target.u_scheme <> "https" then Some "it leaves http and https"
  else if from.u_scheme = "https" && target.u_scheme = "http" then Some "it leaves https for http"
  else if not (cross_origin from target) then None
  else begin
    let hosts = transfer_hosts ctx in
    let listed = List.mem target.u_hostname hosts || List.mem target.u_host hosts in
    if upload && not listed then Some "an upload never follows a redirect to another origin"
    else if hosts <> [] && not listed then
      Some "its host is not one the binary feature's hosts option names"
    else if target.u_scheme = "http" && not listed
            && not (List.mem from.u_hostname loopback_hosts && List.mem target.u_hostname loopback_hosts)
    then Some "another origin is reached only over https"
    else None
  end

let redirect_refused (status : int) (why : string) : sdk_error =
  mk_error "binary_redirect_refused"
    ("The file transfer was answered by a redirect (" ^ string_of_int status ^
     ") that it does not follow: " ^ why ^ ".")

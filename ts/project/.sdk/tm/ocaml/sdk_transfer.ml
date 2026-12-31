(* ProjectName SDK utility: transfer *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers
open Sdk_media

type url_parts = { u_scheme : string; u_host : string; u_hostname : string; u_rest : string }

let parse_url (u : string) : url_parts option =
  match String.index_opt u ':' with
  | Some i when i > 0 && i + 2 < String.length u && String.sub u (i + 1) 2 = "//" ->
    let scheme = String.lowercase_ascii (String.sub u 0 i) in
    let after = String.sub u (i + 3) (String.length u - i - 3) in
    let stop = List.fold_left (fun acc c -> match String.index_opt after c with
        | Some j -> min acc j | None -> acc) (String.length after) ['/'; '?'; '#'] in
    let host = String.lowercase_ascii (String.sub after 0 stop) in
    let hostname =
      if String.length host > 0 && host.[0] = '[' then
        (match String.index_opt host ']' with Some j -> String.sub host 0 (j + 1) | None -> host)
      else (match String.index_opt host ':' with Some j -> String.sub host 0 j | None -> host) in
    if host = "" then None
    else Some { u_scheme = scheme; u_host = host; u_hostname = hostname;
                u_rest = String.sub after stop (String.length after - stop) }
  | _ -> None

let origin_of (p : url_parts) : string = p.u_scheme ^ "://" ^ p.u_host

(* A Location against the URL it answered. *)
let resolve_url (base : url_parts) (loc : string) : string =
  if parse_url loc <> None then loc
  else if String.length loc >= 2 && String.sub loc 0 2 = "//" then base.u_scheme ^ ":" ^ loc
  else if String.length loc >= 1 && loc.[0] = '/' then origin_of base ^ loc
  else
    let path = List.hd (String.split_on_char '?' base.u_rest) in
    let dir = match String.rindex_opt path '/' with Some i -> String.sub path 0 (i + 1) | None -> "/" in
    origin_of base ^ dir ^ loc

(* A capability URL on another origin is a secret from the moment it is seen:
 * the whole of it, host with path and query, the query, and each value. *)
let register_capability (ctx : ctx) (url : string) (p : url_parts) : unit =
  let add v = if v <> "" then (cu ctx).u_clean_add ctx v in
  add url;
  add (p.u_host ^ p.u_rest);
  match String.index_opt p.u_rest '?' with
  | Some i ->
    let q = String.sub p.u_rest (i + 1) (String.length p.u_rest - i - 1) in
    let q = List.hd (String.split_on_char '#' q) in
    add q;
    List.iter (fun pair ->
        match String.index_opt pair '=' with
        | Some j -> add (String.sub pair (j + 1) (String.length pair - j - 1))
        | None -> ()) (String.split_on_char '&' q)
  | None -> ()

(* A Location an answer gives on another origin than the request's names a
 * resource there, such as an upload session: a capability from the moment
 * the answer arrives, before any hook sees it. *)
let register_location (ctx : ctx) (requested : string) (fetched : value) : unit =
  match header_ci (getp fetched "headers") "location", parse_url requested with
  | Str loc, Some from when loc <> "" ->
    let target =
      if parse_url loc <> None then loc
      else if String.length loc >= 2 && String.sub loc 0 2 = "//" then from.u_scheme ^ ":" ^ loc
      else if loc.[0] = '/' then origin_of from ^ loc
      else loc in
    (match parse_url target with
     | Some t when origin_of t <> origin_of from -> register_capability ctx target t
     | _ -> ())
  | _ -> ()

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
  else if origin_of from = origin_of target then None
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

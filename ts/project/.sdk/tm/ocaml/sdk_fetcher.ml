(* ProjectName SDK utility: fetcher *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers
open Sdk_media
open Sdk_clean
open Sdk_origin
open Sdk_transfer

(* A GET-only live run refuses any other method before it is sent. The error
 * names the path alone: the query can carry a credential. *)
let getonly_refusal (ctx : ctx) (fullurl : string) (fetchdef : value) : sdk_error option =
  let meth = match get_str fetchdef "method" with
    | Some m when m <> "" -> String.uppercase_ascii m
    | _ -> "GET" in
  if Sys.getenv_opt "VOXGIG_GETONLY_GUARD" <> Some "TRUE" || meth = "GET" then None
  else begin
    let index_from s i pred =
      let rec go j = if j >= String.length s || pred s.[j] then j else go (j + 1) in go i in
    let n = String.length fullurl in
    let rec scheme i = if i + 3 > n then None
      else if String.sub fullurl i 3 = "://" then Some (i + 3) else scheme (i + 1) in
    let start = match scheme 0 with
      | Some a -> index_from fullurl a (fun c -> c = '/' || c = '?' || c = '#')
      | None -> 0 in
    let stop = index_from fullurl start (fun c -> c = '?' || c = '#') in
    let path = if stop = start then "/" else String.sub fullurl start (stop - start) in
    Some (ctx_make_error ctx "fetch_getonly_block"
      ("[GET-ONLY GUARD] blocked " ^ meth ^ " " ^ path))
  end

(* ---- redirects of a file transfer ----
 * The SDK ships no transport: a supplied system.fetch is asked not to
 * follow, and every hop it answers is decided here by the transfer's rule:
 * credentials stay on their origin, an upload follows no redirect
 * elsewhere, `hosts` relaxes both, and hops are capped. An answer showing
 * the fetch followed one itself is refused. *)

let redirect_status = [301; 302; 303; 307; 308]
let file_redirect = [301; 302; 307; 308]
let redirect_max = 5
let credential_headers = ["authorization"; "cookie"; "proxy-authorization"]

(* What another origin is not sent: a secret, by its name or by its value. *)
let credential_header (ctx : ctx) (name : string) (v : value) : bool =
  List.mem (String.lowercase_ascii name) credential_headers
  || clean_secret_util ctx name (Sdk_prepare_headers.header_text name v)

let carries_file (ctx : ctx) : bool =
  match ctx.c_sources with Some (_ :: _) -> true | _ -> false

(* A transfer, or a request whose body was built from a binary source. *)
let governed (ctx : ctx) (fetchdef : value) : bool =
  (match getp fetchdef "transfer" with Map _ -> true | _ -> false) || carries_file ctx

(* An answer after a hop names the URL that gave it, where the fetch did not. *)
let answered (res : value) (url : string) : value =
  if get_str_d res "url" "" <> "" then res
  else jo (List.map (fun key -> (key, getprop_raw res key)) (keysof res) @ [("url", Str url)])

let follow_redirects (ctx : ctx)
    (send : string -> value -> value * sdk_error option) (fullurl : string) (fetchdef : value)
  : value * sdk_error option =
  let copy m = let o = empty_map () in List.iter (fun k -> setp o k (getp m k)) (keysof m); o in
  let transfer = getp fetchdef "transfer" in
  let tracked = match transfer with Map _ -> true | _ -> false in
  let rec hop url def hops left =
    match send url def with
    | (Map _ as res, None) ->
      let status = match getp res "status" with Num n -> int_of_float n | _ -> 0 in
      let here = parse_url url in
      let followed_itself = getp res "redirected" = Bool true
                            || (match getp res "url", here with
                                | Str final, Some h when final <> "" ->
                                  (match parse_url final with
                                   | Some f -> cross_origin f h | None -> true)
                                | _ -> false) in
      let unfollowed why = Sdk_binary.cancel_answer res; (Noval, Some (redirect_refused status why)) in
      let taken () = ((if hops = 0 then res else answered res url), None) in
      if followed_itself then unfollowed "the transport followed a redirect itself"
      else begin
        (* A request that carries a file never resolves on a redirect it leaves. *)
        let filed = not tracked && carries_file ctx && List.mem status file_redirect in
        let location = vstring (header_ci (getp res "headers") "location") in
        if location = "" || not (List.mem status redirect_status) || redirect_max <= hops then
          (if not filed then taken ()
           else unfollowed (if location = "" then "it names no location" else "it is past the redirect limit"))
        else match here with
          | None -> if filed then unfollowed "its location is not a URL" else taken ()
          | Some h ->
            let next = resolve_url h location in
            match parse_url next with
            | None -> if filed then unfollowed "its location is not a URL" else taken ()
            | Some target ->
              let meth = String.uppercase_ascii (get_str_d def "method" "GET") in
              let toget = if status = 303 then meth <> "HEAD" && meth <> "GET"
                else meth = "POST" && status <> 307 && status <> 308 in
              let cross = cross_origin h target in
              (* A credential crosses origins only between two of the API's own. *)
              let leaves = cross && not (api_origin ctx url && api_origin ctx next) in
              let body = if toget then Noval else getp def "body" in
              if toget && status <> 303 && carries_file ctx then
                unfollowed "it would send the request again without its file"
              else begin
                let upload = getp transfer "direction" = Str "write" || not (is_nullish body) in
                let why =
                  if cross then register_capability ctx next target;
                  match hop_refusal ctx upload h target with
                  | Some w -> Some w
                  | None ->
                    (match body with
                     | Func _ when (match getp def "reopen" with Func _ -> false | _ -> true) ->
                       Some "its body, a stream, cannot be sent again"
                     | _ -> None) in
                match why with
                | Some w -> unfollowed w
                | None ->
                  let body = match body with
                    | Func _ -> (match getp def "reopen" with Func _ as r -> call_vfn r Noval | _ -> Noval)
                    | b -> b in
                  let headers = empty_map () in
                  let given = getp def "headers" in
                  List.iter (fun k ->
                      let v = getp given k in
                      let dropped = (toget && String.length k >= 8
                                     && String.lowercase_ascii (String.sub k 0 8) = "content-")
                                    || (leaves && credential_header ctx k v) in
                      if not dropped then setp headers k v) (keysof given);
                  let nextdef = copy def in
                  setp nextdef "method" (Str (if toget then "GET" else meth));
                  setp nextdef "headers" headers;
                  (match body with
                   | Noval | Null -> ignore (delprop nextdef (Str "body"))
                   | b -> setp nextdef "body" b);
                  Sdk_binary.cancel_answer res;
                  (* A signature covers one request, so a hop is signed afresh
                     while the chain stays on the API's origins; once it has
                     left them, no hop is signed, and a bare request never is. *)
                  let left = left || leaves in
                  match (cc ctx).cl_signer with
                  | Some signer when not (left || is_bare nextdef) ->
                    (match signer ctx next nextdef with
                     | Ok signed -> hop next signed (hops + 1) left
                     | Error err -> (Noval, Some err))
                  | _ -> hop next nextdef (hops + 1) left
              end
      end
    | other -> other in
  let def0 = copy fetchdef in
  setp def0 "redirect" (Str "manual");
  hop fullurl def0 0 false

(* The whole value, and the token after a scheme word. *)
let add_stated (ctx : ctx) (value : string) : unit =
  let blank c = String.contains " \t\r\n" c in
  let text = String.trim value in
  let rec word i =
    if i < String.length text && (match text.[i] with
        | 'a'..'z' | 'A'..'Z' -> true
        | '0'..'9' | '_' | '.' | '+' | '-' -> i > 0
        | _ -> false) then word (i + 1) else i in
  let at = word 0 in
  let token = String.trim (past text at) in
  (cu ctx).u_clean_add_call ctx value;
  if at > 0 && token <> "" && blank text.[at] && not (String.exists blank token) then
    (cu ctx).u_clean_add_call ctx token

(* The one way to send a request to another origin: bare, with the headers
 * given and nothing of the client's. A credential among them is the link's
 * own, sent as stated and masked for its call. A body that streams is a
 * function, as make_fetch_def gives one, beside a `reopen` where it has one. *)
let bare_request (ctx : ctx) (url : string) (given : value) : value * sdk_error option =
  let headers = empty_map () in
  List.iter (fun (name, v) ->
      let text = if is_nullish v then "null" else Sdk_prepare_headers.header_text name v in
      if credential_header ctx name (Str text) then add_stated ctx text;
      setp headers (String.lowercase_ascii name) (Str text)) (items_pairs (getp given "headers"));
  let fetchdef = jo [("method", Str (method_of given)); ("headers", headers); ("credentials", Str "omit")] in
  List.iter (fun key -> match getp given key with
      | Noval | Null -> ()
      | v -> setp fetchdef key v) ["body"; "reopen"; "signal"; "transfer"];
  let built = mark_bare url fetchdef in
  let hold calls = Hashtbl.replace ctx.c_out "bare" (OBare calls) in
  hold (bare_calls ctx @ [built]);
  Fun.protect ~finally:(fun () -> hold (List.filter (fun call -> call != built) (bare_calls ctx)))
    (fun () -> (cu ctx).u_fetcher ctx url fetchdef)

let fetcher_util (ctx : ctx) (fullurl : string) (given : value) : (value * sdk_error option) =
  match bare_checked ctx fullurl given with
  | Error refused -> (Noval, Some refused)
  | Ok fetchdef ->
  let client = cc ctx in
  if client.cl_mode <> "live" then
    (Noval, Some (ctx_make_error ctx "fetch_mode_block"
      ("Request blocked by mode: \"" ^ client.cl_mode ^ "\" (URL was: \"" ^ fullurl ^ "\")")))
  else begin
    if Sdk_option.feature_option ctx "test" "active" = Bool true then
      (Noval, Some (ctx_make_error ctx "fetch_test_block"
        ("Request blocked as test feature is active (URL was: \"" ^ fullurl ^ "\")")))
    else
      let sys_fetch = Sdk_option.option ctx (Sdk_option.entry "system.fetch") in
      match sys_fetch with
      | Func _ ->
        let send_to url fd =
          (* Every attempt and every hop: a file can have grown since the last one. *)
          match check_empty fd with
          | Some refused -> (Noval, Some refused)
          | None ->
          let out = call_vfn sys_fetch (ja [Str url; fd]) in
          (match get_str out "__err__" with
           | Some msg -> (Noval, Some (ctx_make_error ctx "fetch_system" msg))
           | None -> (out, None)) in
        let follows = governed ctx fetchdef
                      && (match getp fetchdef "redirect" with Str "follow" | Noval | Null -> true | _ -> false) in
        let send fd = if follows then follow_redirects ctx send_to fullurl fd else send_to fullurl fd in
        (match getp fetchdef "transfer" with
         | Map _ -> timed_transfer ctx fetchdef send
         | _ -> send fetchdef)
      | Noval | Null ->
        (* No live HTTP transport is bundled (dependency-free build); tests
         * run against the test-feature mock or a system.fetch injection. So
         * nothing here can honour the tls option: the options carry it, and
         * a supplied fetch reads it there. *)
        (match getonly_refusal ctx fullurl fetchdef with
         | Some refused -> (Noval, Some refused)
         | None ->
           (Noval, Some (ctx_make_error ctx "fetch_no_transport"
             ("No live HTTP transport in this build; provide options." ^
              Sdk_option.path "system.fetch" ^ "."))))
      | _ -> (Noval, Some (ctx_make_error ctx "fetch_invalid"
                             (Sdk_option.path "system.fetch" ^ " is not a valid function")))
  end

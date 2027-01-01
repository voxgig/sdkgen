(* ProjectName SDK: the secrets feature.
 *
 * Secret access via a vendored @voxgig/sekreto provider chain, and the
 * access-token exchange some APIs require on top of it. The ocaml port of
 * tm/go/feature/secrets_feature.go - same contract, OCaml idiom - and the
 * first ocaml feature carried as a CONTAINER beside the single-module
 * sdk_features.ml: this file, the vendored trees under feature/secrets/
 * (sekreto/, plugin/, plugins/) and the shipped suite under
 * test/feature/secrets/ are what `target add` trims for a project that never
 * selected `secrets`, and what the generated feature/secrets/feature.mk
 * compiles, in dependency order, when it did.
 *
 * Each credential option of the client's set keeps its old meaning: an
 * explicit credential given in code. This feature makes it ONE SOURCE among
 * several rather than the only one: when active, each is resolved through a
 * sekreto chain, asked by its option's id, in which the explicit options
 * (when set) are the FIRST provider - a store named `options` - so
 * an explicit value always wins, by sekreto's own first-hit rule rather than
 * by special-case logic.
 *
 * WHERE RESOLUTION HAPPENS. The utility record holds the transport as the
 * mutable closure field `u_fetcher`, and every wire path crosses it: entity
 * ops through make_request, and the raw `direct`/`graphql` paths through
 * raw_request, which run NO feature hooks at all. So, as in go, this feature
 * wraps that field and resolves there - the one seam every request must
 * pass - rather than in the PreSpec hook ts uses. Each credential was already
 * placed by prepare_auth from its option; the wrapper places it again
 * from the chain-resolved value, with the same construction and the same
 * suppression rule, on the live fetchdef (whose `headers` map IS the spec's)
 * or in the query of the URL it sends.
 * The options are never written: prepare_auth reads the option table, so
 * writing the resolved value into an options map would be both a race in a
 * threaded host and invisible to the reader.
 *
 * MISS vs ERROR (sekreto's invariant): a provider MISS falls through - the
 * op proceeds, unauthenticated if nothing else supplies a credential. A
 * provider ERROR (unreachable vault, bad creds) must FAIL the op: a broken
 * vault never degrades into an unauthenticated request. f_init cannot fail
 * client construction the way ts's throwing init does, so the wrapper
 * refuses to send while construction stands failed (`initerr`) or while the
 * last resolution failed. FAIL-CLOSED at the seam, and the wrapper is
 * installed BEFORE the chain is built, so a construction that fails still
 * finds the gate in place.
 *
 * EXCHANGE: some APIs will not take a long-lived credential at all. What
 * the chain resolves is then a REFRESH token, which refreshes a short-lived
 * ACCESS token from a token endpoint (`exchange.path`, relative to
 * options.base); the access token is what every request carries, and when
 * a response status in `exchange.statuses` (401) says it is spent the
 * wrapper refreshes it and retries the same request once. Test mode refreshes
 * nothing and answers with a deterministic fake token.
 *
 * THE EXCHANGE TRANSPORT. This SDK's core bundles no HTTP client
 * (sdk_fetcher.ml fetch_no_transport). The token refresh therefore rides
 * `options.system.fetch` - the RAW platform seam below every wrapper, so no
 * recursion and no routing through the test mock - or, when the generated
 * config activated a plugin group that needs a transport, the vendored
 * sekreto HTTP client handed in as `~transport` (Config_ocaml wires
 * `Http.request` there; OpenSSL is linked on the same condition). With
 * neither, the exchange fails with a NAMED error rather than sending an
 * unauthenticated request. DELIBERATE DIVERGENCE from go/py/ts, whose
 * platforms carry an HTTP client of their own.
 *
 * THE CHAIN'S ENTRIES. An entry of `providers` is a Map (a sekreto
 * ProviderSpec, handed to `Provider.specof`), or a Func - a live provider
 * as a callable: it is asked the secret NAME and answers a Str (a hit), a
 * Null/Noval (a miss) or raises (an error). The ocaml sekreto spec has no
 * slot for a ready-made provider, so a Func becomes a synthesized
 * `providerplugin` definition (kind `custom<n>`, store `custom`) passed in
 * `~plugins` - the same seat the other ports' live-provider entries take.
 * ANYTHING ELSE - a bare kind name, a number, a null hole - is refused at
 * the gate with sekreto's own wording, never dropped: a dropped entry
 * SHORTENS the chain instead of failing it, which is the fail-open this
 * feature exists to prevent. *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers
open Sdk_features

(* The normalised exchange configuration; None when off. `xclient` is the
 * client-credentials grant, else the refresh-token grant. *)
type xchg = {
  xclient : bool;
  xpath : string;
  xurl : string;
  xmethod : string;
  xrequest : string;
  xresponse : string;
  xscope : string;
  xstatuses : int list;
  xretries : int;
  xsameorigin : bool;
}

(* The transport's refusal of a token request, or of one a provider sends,
 * which the gate answers in place of a resolution error. *)
exception Blocked of sdk_error

let grant_client = "client_credentials"

(* An env store holds these as CLIENT_ID and CLIENT_SECRET. *)
let client_id = "client.id"
let client_secret = "client.secret"

(* The kind of the store holding what the caller set, under each record's own
 * name: a `memory` store keys it as an environment variable, where records can
 * meet. *)
let given_kind = "sdkgiven"

(* Renewed a minute early, as sekreto renews its own tokens, and never within
 * a second of the refresh. No expires_in sets no expiry (zero). *)
let expiry (expires : value) : float =
  let seconds = match expires with
    | Num n -> n
    | Str s -> (try float_of_string (String.trim s) with _ -> 0.)
    | _ -> 0. in
  if seconds > 0. then Unix.gettimeofday () +. Float.max (seconds -. 60.) 1. else 0.

(* The form codec's serialisation, repeated: that codec ships only with a
 * model whose points send a form body, and the grant is chosen at run time. *)
let form_part (text : string) : string =
  let out = Buffer.create (String.length text) in
  String.iter (fun c ->
      match c with
      | '0' .. '9' | 'A' .. 'Z' | 'a' .. 'z' | '*' | '-' | '.' | '_' -> Buffer.add_char out c
      | ' ' -> Buffer.add_char out '+'
      | c -> Buffer.add_string out (Printf.sprintf "%%%02X" (Char.code c)))
    text;
  Buffer.contents out

(* The message an exception carries, whichever library raised it: sekreto's
 * own for a Sekreto_error (the wording the shipped suite pins), the plugin
 * host's diagnostic for a Plugin_error that crossed the boundary unwrapped,
 * and the printer for anything else. *)
let exn_message (e : exn) : string =
  match e with
  | Secret.Sekreto_error m -> m
  | Types.Plugin_error r -> r.Types.message
  | Sdk_error_exc er | Blocked er -> er.err_msg
  | Failure m -> m
  | e -> Printexc.to_string e

(* The refresh token an answer gives in place of the one sent, by the name that
 * one had, else `refresh_token`. An exchange can also send a key or a password,
 * which it is asked with again whatever the answer holds. *)
let reissued (x : xchg) (body : value) : string option =
  let name = String.lowercase_ascii x.xrequest in
  let rec holds i = i + 7 <= String.length name && ("refresh" = String.sub name i 7 || holds (i + 1)) in
  if not (holds 0) then None
  else List.find_map (fun name ->
      match getp body name with
      | Str v when "" <> v && name <> x.xresponse -> Some v
      | _ -> None) [ x.xrequest; "refresh_token" ]

(* A struct value as a voxgig/plugin value: the spec map a `providers` entry
 * carries, handed to Provider.specof. Closures cannot cross (a plugin value
 * holds data only), so a Func inside a spec reads as null. *)
let rec to_plugin_value (v : value) : Value.t =
  match v with
  | Str s -> Value.vstr s
  | Num n -> Value.vnum n
  | Bool b -> Value.vbool b
  | List r -> Value.oflist (List.map to_plugin_value !r)
  | Map _ ->
    let out = Value.vmap () in
    List.iter (fun k -> Value.set out k (to_plugin_value (getp v k))) (keysof v);
    out
  | _ -> Value.vnull

(* A live provider from a Func entry: asked the secret name, answers a Str
 * (hit), Null/Noval (miss), a {__err__} map or an exception (error). *)
let func_provider (fn : value) : Secret.provider =
  {
    Secret.lookup =
      (fun name ->
        match call_vfn fn (Str name) with
        | Str s -> Some s
        | Noval | Null -> None
        | Map _ as m when None <> get_str m "__err__" ->
          Secret.fail (match get_str m "__err__" with Some e -> e | None -> "")
        | other -> Secret.fail ("sekreto: custom provider answered a non-string: " ^ stringify other));
    describe = (fun () -> "custom");
  }

let trim_slashes_right (s : string) : string =
  let n = ref (String.length s) in
  while !n > 0 && s.[!n - 1] = '/' do decr n done;
  String.sub s 0 !n

let trim_slashes_left (s : string) : string =
  let n = String.length s and i = ref 0 in
  while !i < n && s.[!i] = '/' do incr i done;
  String.sub s !i (n - !i)

let redirect_max = 5

(* An absolute http or https url as its scheme, its authority and the rest. *)
let url_parts (url : string) : (string * string * string) option =
  let scheme, start =
    if String.starts_with ~prefix:"https://" (String.lowercase_ascii url) then ("https", 8)
    else if String.starts_with ~prefix:"http://" (String.lowercase_ascii url) then ("http", 7)
    else ("", 0) in
  if 0 = start then None
  else begin
    let n = String.length url in
    let rec stop i = if i >= n || String.contains "/?#" url.[i] then i else stop (i + 1) in
    let e = stop start in
    let auth = String.sub url start (e - start) in
    if "" = auth || String.contains auth '@' then None
    else Some (scheme, auth, String.sub url e (n - e))
  end

(* Scheme, host and port, with the scheme's default port. *)
let url_origin (url : string) : string option =
  match url_parts url with
  | None -> None
  | Some (scheme, auth, _) ->
    let auth = String.lowercase_ascii auth in
    let ported = match String.rindex_opt auth ':' with
      | Some i -> not (String.contains_from auth i ']')
      | None -> false in
    Some (scheme ^ "://" ^ auth ^ (if ported then "" else if "https" = scheme then ":443" else ":80"))

let resolve_url (at : string) (location : string) : string option =
  if None <> url_parts location then Some location
  else match url_parts at with
    | None -> None
    | Some (scheme, auth, rest) ->
      if String.starts_with ~prefix:"//" location then Some (scheme ^ ":" ^ location)
      else if String.starts_with ~prefix:"/" location then Some (scheme ^ "://" ^ auth ^ location)
      else if String.starts_with ~prefix:"?" location then
        let cut = match String.index_from_opt rest 0 '?', String.index_from_opt rest 0 '#' with
          | Some i, Some j -> min i j | Some i, None | None, Some i -> i
          | None, None -> String.length rest in
        Some (scheme ^ "://" ^ auth ^ String.sub rest 0 cut ^ location)
      else
        let path = match String.index_opt rest '?' with Some i -> String.sub rest 0 i | None -> rest in
        let dir = match String.rindex_opt path '/' with
          | Some i -> String.sub path 0 (i + 1) | None -> "/" in
        Some (scheme ^ "://" ^ auth ^ dir ^ location)

(* Where a redirect keeping method and body (307 or 308) points, on the
 * exchange's own origin. Any other would drop the body or leave the origin.
 * The bundled transport answers no headers: only a supplied fetch is followed. *)
let moved (url : string) (at : string) (res : value) : string option =
  match to_int (getp res "status"), getp (getp res "headers") "location" with
  | (307 | 308), Str location when "" <> location ->
    (match resolve_url at location with
     | Some next when None <> url_origin next && url_origin next = url_origin url -> Some next
     | _ -> None)
  | _ -> None

(* The URL with the credential's pair in its query, as make_url writes one,
 * holding the token in place of the one the API refused, or no pair. *)
let requery (url : string) (name : string) (token : string option) : string =
  let key = escurl_s name in
  let (base, query, fragment) = part_url url in
  let pairs = if String.length query < 2 then []
    else String.split_on_char '&' (String.sub query 1 (String.length query - 1)) in
  let pair = Option.to_list (Option.map (fun t -> key ^ "=" ^ escurl_s t) token) in
  let (kept, seen) = List.fold_left (fun (kept, seen) p ->
      if key <> List.hd (String.split_on_char '=' p) then (kept @ [p], seen)
      else if seen then (kept, seen)
      else (kept @ pair, true)) ([], false) pairs in
  let kept = if seen then kept else kept @ pair in
  base ^ (if [] = kept then "" else "?" ^ String.concat "&" kept) ^ fragment

(* Build the feature. `plugins` are the plugin DEFINITIONS the model
 * selected for this feature, emitted by Config_ocaml from the catalogue's
 * active `plugin.def.ocaml` entries (`Sdk_config.feature_plugins "secrets"`).
 * Upstream sekreto's contract since the registry was retired: a kind not
 * passed here is unknown to this Sekreto, so the model's choice of plugin
 * groups IS the SDK's provider vocabulary. `transport` is the bundled
 * exchange transport of last resort, present only when a plugin group
 * needing one is active (see the header). *)
let make ?(plugins : Defs.definition list = [])
    ?(transport : (string -> value -> value) option) () : feature =
  let f = { f_name = "secrets"; f_version = "0.1.0"; f_active = true; f_options = Noval;
            f_init = (fun _ _ -> ()); f_hook = (fun _ _ -> ()) } in

  let client : sdk_client option ref = ref None in
  (* The name the chain is asked for the credential by, and for a refresh token. *)
  let secretname = ref "" in
  let refreshname = ref "" in
  let cache = ref true in
  let exchange : xchg option ref = ref None in
  let sek : Sekreto.t option ref = ref None in
  (* The FIRST refusal, kept for the gate. *)
  let initerr : string option ref = ref None in
  (* The RESOLVED credential (or the refreshed access token), held in feature
   * state and injected into each request at the seam - never written into
   * the shared options map. *)
  let cred = ref "" in
  (* What the chain last gave as the refresh token, and the one sent next, which
   * an answer can change; the client grant's pair; and when a token that stated
   * its life is refreshed again, zero when it stated none. *)
  let stored = ref "" in
  let refresh = ref "" in
  let clientid = ref "" in
  let clientsecret = ref "" in
  let clientnames = ref (client_id, client_secret) in
  let renewat = ref 0. in
  (* What prepare_auth was generated from: the config declares auth only
   * where it places a credential, and the client's set gives each scheme's
   * kind and placement. A refreshed token goes to the scheme that refreshes its token,
   * else to the set's first that sends a credential. *)
  let declared = ref false in
  let set = ref Noval in
  let target = ref Noval in
  let lone = ref true in
  let tokenid : string option ref = ref None in
  let credname = ref "Authorization" in
  (* Each record the chain is asked for: its option's id and the name it is
   * asked by; and what it last resolved, by id. *)
  let records : (string * string) list ref = ref [] in
  let held : (string * string) list ref = ref [] in
  (* The refresh in flight, whose result its waiters take; the refreshes
   * ended, and the last one's result. *)
  let refreshing : (string, exn) Stdlib.result option Atomic.t option ref = ref None in
  let refreshed = ref 0 and last : (string, exn) Stdlib.result ref = ref (Error Not_found) in
  (* Held for each count, for each write of this state and to read parts of it
   * together, and for nothing else: never across a refresh or a lookup. *)
  let lock = Atomic.make false in

  (* The token held, and the refreshes that had ended when it was read. *)
  let taken () : string * int = locked lock (fun () -> (!cred, !refreshed)) in

  (* A vault provider's own requests meet the GET-only guard too, and sekreto
   * raises its refusal as it is. *)
  let guard (meth : string) (url : string) : exn option =
    match !client with
    | Some { cl_rootctx = Some rctx; _ } ->
      Option.map (fun e -> Blocked e)
        (Sdk_runtime.getonly_refusal rctx url (jo [ ("method", Str meth) ]))
    | _ -> None in
  let refuse (msg : string) =
    (match !initerr with None -> initerr := Some msg | Some _ -> ()) in

  (* Every value the chain resolves and every token refreshed can leave through
   * the SDK's diagnostics, so each is registered with the clean utility the
   * moment this feature sees it. *)
  let register (v : string) : unit =
    match !client with
    | Some { cl_rootctx = Some ctx; _ } -> (try (cu ctx).u_clean_add ctx v with _ -> ())
    | _ -> () in

  let register_query (url : string) : unit =
    match !client with
    | Some { cl_rootctx = Some rctx; _ } -> Sdk_runtime.register_query rctx url Noval
    | _ -> () in

  let live (id : string) : value =
    match !client with
    | Some { cl_rootctx = Some rctx; _ } -> Sdk_option.option rctx (Sdk_option.entry id)
    | _ -> Noval in

  (* prepare_auth's decision: auth the config declares, not switched off. *)
  let authon () : bool = !declared && live "auth.active" <> Bool false in

  (* What the chain resolved for a record, or the token held for the
   * target's credential; empty when none. *)
  let credential ?(token = !cred) (id : string option) : string =
    match id with
    | Some one when Some one <> !tokenid ->
      (match List.assoc_opt one !held with Some v -> v | None -> "")
    | _ -> token in

  (* The slots of the scheme the exchange refreshes for, where the set has one. *)
  let refresher_slot () : value =
    if getp !target "feature" = Str "secrets" then getp !target "slot" else Noval in

  (* Under Basic the token is the user half: prepare_auth's pair, with the
   * password as the chain resolved it, else as the caller set it. *)
  let pair (scheme : value) (token : string) : string =
    let secret = match Sdk_option.slot_id ~name:"pass" scheme with
      | None -> ""
      | Some passid ->
        (match credential (Some passid) with
         | "" -> (match live passid with Str s -> s | _ -> "")
         | resolved -> resolved) in
    let joined = base64_encode (token ^ ":" ^ secret) in
    register joined;
    joined in

  let bucket () : value =
    match !client with
    | Some c -> track_bucket c "secrets" (fun () ->
        jo [("resolves", Num 0.); ("refusals", Num 0.); ("refreshes", Num 0.); ("retries", Num 0.)])
    | None -> empty_map () in

  let count key = let b = bucket () in locked lock (fun () -> bump_num b key 1.) in

  (* Rewrite a scheme's credential on THIS request from the resolved
   * credential, where prepare_auth places it and the way it builds it: the
   * prefix + the token in a header, or the token as it is in the cookie or the
   * query of the URL returned. The caller's auth.name and auth.prefix apply to
   * a set of one scheme alone. *)
  let reauth (scheme : value) (url : string) (fetchdef : value) (token : string) : string =
    let auth = getp scheme "auth" in
    let declared_name = match getp auth "name" with Str s when s <> "" -> s | _ -> !credname in
    let name = match !lone, live "auth.name" with
      | true, Str s when s <> "" -> s
      | _ -> declared_name in
    match getp auth "in", getp fetchdef "headers" with
    | Str "query", _ -> requery url name (Some token)
    | Str "cookie", (Map _ as headers) ->
      let cookies = Sdk_runtime.sent_cookies headers [name] in
      Sdk_runtime.set_cookies headers (cookies @ [name ^ "=" ^ token]);
      url
    | _, (Map _ as headers) ->
      (* The header prepare_auth writes, lower-cased. *)
      let name = String.lowercase_ascii name in
      let value = if getp scheme "kind" = Str "basic" then pair scheme token else token in
      let prefix = match (if !lone then live "auth.prefix" else getp auth "prefix") with
        | Str s -> s
        | _ -> "" in
      Sdk_runtime.drop_headers headers [name];
      setp headers name (Str (if prefix <> "" then prefix ^ " " ^ value else value));
      url
    | _ -> url in

  (* Whether a call passes a scheme's credential itself. *)
  let owns (scheme : value) (own : string list) : bool =
    match !client, scheme with
    | Some { cl_rootctx = Some rctx; _ }, Map _ -> Sdk_runtime.carries rctx scheme !lone own
    | _ -> false in

  (* Each resolved credential of the set, where prepare_auth placed the
   * options', over what the caller set under a scheme's name and beside what
   * the call passes. A MISS leaves what prepare_auth built. `token` is the one
   * the request takes for the target. *)
  let place (own : string list) (url : string) (fetchdef : value) (token : string) : string =
    match !client with
    | Some { cl_rootctx = Some rctx; _ } when authon () ->
      let signing = Sdk_option.feature_option rctx "hmac" "active" = Bool true in
      let (tokens, lacking) = List.fold_left (fun (tokens, lacking) scheme ->
          let signs = getp scheme "kind" = Str "hmac" in
          if (signs && signing) || owns scheme own then (tokens, lacking)
          else match if signs then "" else credential ~token (Sdk_option.slot_id scheme) with
            | "" -> (tokens, lacking @ [scheme])
            | token -> (tokens @ [(scheme, token)], lacking))
          ([], []) (Sdk_option.schemes_of !set) in
      let gone = if [] = tokens then []
        else Sdk_runtime.drop_caller rctx (getp fetchdef "headers") own lacking in
      let url = List.fold_left (fun url name -> requery url name None) url gone in
      List.fold_left (fun url (scheme, token) -> reauth scheme url fetchdef token) url tokens
    | _ -> url in

  let spent (x : xchg) (res : value) : bool =
    match res with
    | Map _ -> (match getp res "status" with
        | Num n -> List.mem (int_of_float n) x.xstatuses
        | _ -> false)
    | _ -> false in

  (* One refresh, through the raw seam (options.system.fetch) or the
   * bundled transport. The body is JSON-MARSHALLED, never concatenated: a
   * refresh token carrying a quote, backslash or newline must arrive as
   * that literal value. Deliberately NOT the SDK transport: that is what
   * this feature wraps, and sending the token request back through it
   * would recurse on the first expiry - and route the exchange through
   * the test mock, which knows nothing about it. Its result is the token, when
   * it is renewed, the refresh token sent and the one the answer gives. *)
  let refreshonce (x : xchg) : (string * float * string * string option, exn) Stdlib.result =
    let failed msg = Error (Failure msg) in
    let (sent, id, secret) = locked lock (fun () -> (!refresh, !clientid, !clientsecret)) in
    (* Each named by the option the caller sets it with. *)
    let slot = refresher_slot () in
    let path key own = match getp slot key with
      | Str id when Hashtbl.mem Sdk_option.by_id id -> Sdk_option.path id
      | _ -> Sdk_option.feature_path "secrets" own in
    let missing =
      if x.xclient then
        List.find_map (fun (held, name, at) ->
            if "" = held then
              Some ("secrets: no client credentials: the provider chain has no '" ^ name
                    ^ "', and " ^ at ^ " is unset")
            else None)
          [ (id, fst !clientnames, path "id" "exchange.clientid");
            (secret, snd !clientnames, path "secret" "exchange.clientsecret") ]
      else if "" = sent then
        Some ("secrets: no refresh token: the provider chain has no '" ^ !refreshname
              ^ (if "" <> !secretname && !secretname <> !refreshname then "' or '" ^ !secretname else "")
              ^ "', and " ^ path "refresh" "exchange.refresh" ^ " is unset")
      else None in
    match missing with
    | Some m -> failed m
    | None -> begin
      let base = trim_slashes_right (match live "base" with Str s -> s | _ -> "") in
      let url = if "" <> x.xurl then x.xurl else base ^ "/" ^ trim_slashes_left x.xpath in
      let (headers, body) =
        if x.xclient then begin
          (* RFC 6749 section 2.3.1: each half form-encoded before the pair is joined. *)
          let basic = base64_encode (form_part id ^ ":" ^ form_part secret) in
          register basic;
          (jo [("content-type", Str "application/x-www-form-urlencoded");
               ("authorization", Str ("Basic " ^ basic))],
           "grant_type=" ^ grant_client
           ^ (if "" = x.xscope then "" else "&scope=" ^ form_part x.xscope))
        end
        else (jo [("content-type", Str "application/json")],
              jsonify ~flags:(jo [("indent", Num 0.)]) (jo [(x.xrequest, Str sent)])) in
      let fetchdef = jo [
        ("method", Str x.xmethod);
        ("headers", headers);
        ("body", Str body);
        (* Never followed by the client: a redirect would carry the refresh token on. *)
        ("redirect", Str "manual");
        (* Its own bound, in seconds: the timeout feature's wrapper is above it. *)
        ("timeout", Num 30.)] in
      let sysfetch = live "system.fetch" in
      let fetch =
        match sysfetch with
        | Func _ as sf -> Some (fun url fd -> call_vfn sf (ja [Str url; fd]))
        | _ -> transport in
      (* Not fetcher_util, as every other target does: the core bundles no
       * client, so only its GET-only guard precedes the vendored one. *)
      let blocked = match sysfetch, !client with
        | Func _, _ -> None
        | _, Some { cl_rootctx = Some rctx; _ } -> Sdk_runtime.getonly_refusal rctx url fetchdef
        | _ -> None in
      match blocked, fetch with
      | Some e, _ -> Error (Blocked e)
      | None, None ->
        failed ("secrets: the token exchange has no HTTP transport: this SDK's core bundles "
               ^ "none and no secrets plugin group needing one is active, so the vendored "
               ^ "HTTP client is not compiled; supply options." ^ Sdk_option.path "system.fetch"
               ^ " or activate a plugin group")
      | None, Some fetch ->
        (* By option alone, and only while the exchange stays on its own origin. *)
        let rec ask at hops =
          let res = fetch at fetchdef in
          match if x.xsameorigin && hops < redirect_max then moved url at res else None with
          | Some next -> Sdk_binary.cancel_answer res; ask next (hops + 1)
          | None -> res in
        (match ask url 0 with
         | exception e -> Error e
         | res ->
           (match get_str res "__err__" with
            | Some m -> failed m
            | None ->
              let status = to_int (getp res "status") in
              if status < 200 || status >= 300 then begin
                Sdk_binary.cancel_answer res;
                failed ("secrets: token exchange failed: " ^ string_of_int status ^ " from " ^ url)
              end
              else begin
                let read = match getp res "json" with Func _ -> true | _ -> false in
                let body = match getp res "json" with
                  | Func _ as jf -> (try call_json jf with _ -> Noval)
                  | _ -> getp res "body" in
                let body = match body with
                  | Str s -> (try Sdk_json.json_read (Sdk_media.json_text s) with _ -> Noval)
                  | b -> b in
                if not read then Sdk_binary.cancel_answer res;
                match getp body x.xresponse with
                | Str t when "" <> t ->
                  (* The endpoint may refuse the token sent from now on, or revoke both. *)
                  let next = if x.xclient then None else reissued x body in
                  register t;
                  Option.iter register next;
                  Ok (t, expiry (getp body "expires_in"), sent, next)
                | _ -> failed ("secrets: token exchange returned no '" ^ x.xresponse
                               ^ "' field from " ^ url)
              end))
    end in

  (* Refresh an access token by the exchange's grant. TEST MODE REFRESHES NOTHING:
   * the test feature replaces the transport so no request leaves the
   * process; an exchange here would be the one call it could not stop. A
   * deterministic, obviously-fake token instead - the same answer
   * make_options gives a required server variable, for the same reason. *)
  let refresh_now (x : xchg) (seen : int) : (string, exn) Stdlib.result =
    let mode = match !client with Some c -> c.cl_mode | None -> "live" in
    if "live" <> mode then begin
      count "refreshes";
      let t = "test-" ^ x.xresponse in
      register t;
      locked lock (fun () -> cred := t);
      Ok t
    end
    else begin
      (* A request that needs a refresh while one runs waits for it, sleeping
       * as `locked` does, and takes its token or its error; so does one that
       * found it needed a refresh (`seen` had ended then) before one ended. *)
      let (landed, mine) = locked lock (fun () ->
          match !refreshing with
          | Some landed -> (landed, false)
          | None when !refreshed > seen -> (Atomic.make (Some !last), false)
          | None -> let landed = Atomic.make None in refreshing := Some landed; (landed, true)) in
      if mine then begin
        let got = try count "refreshes"; refreshonce x with e -> Error e in
        (* Its end, written at once. A new refresh token is the one sent next,
         * unless the chain gave another since. *)
        let result = locked lock (fun () ->
            let result = Result.map (fun (token, at, sent, next) ->
                (match next with Some next when sent = !refresh -> refresh := next | _ -> ());
                cred := token;
                renewat := at;
                token) got in
            last := result;
            incr refreshed;
            refreshing := None;
            result) in
        Atomic.set landed (Some result);
        result
      end
      else
        let rec wait pause =
          match Atomic.get landed with
          | Some result -> result
          | None -> Unix.sleepf pause; wait (Float.min (2. *. pause) 0.001) in
        wait 0.00005
    end in

  (* One resolution. sekreto caches a hit itself when `cache` is on, so
   * asking it per request is the cost of a list walk; with `cache: false`
   * the chain is asked once per REQUEST, which is that option's meaning. A
   * provider ERROR is the caller's to refuse with; only a MISS falls
   * through. *)
  let hold (x : xchg) : (unit, exn) Stdlib.result =
    if "" <> !cred then Ok ()
    else
      let (given, seen) = locked lock (fun () ->
          if "" = !cred then
            cred := (match !tokenid with
                | Some id -> (match live id with Str s -> s | _ -> "")
                | None -> "");
          (!cred, !refreshed)) in
      if "" <> given then Ok ()
      else Result.map ignore (refresh_now x seen) in

  (* Each record asked of the chain by its name, kept by its id. *)
  let ask (s : Sekreto.t) : (unit, exn) Stdlib.result =
    match List.fold_left (fun found (id, name) ->
        match found with
        | Error _ -> found
        | Ok found ->
          (match Sekreto.tryget s name with
           | exception e -> Error e
           | Some v -> register v; Ok (found @ [ (id, v) ])
           | None -> Ok found)) (Ok []) !records with
    | Error e -> Error e
    | Ok found -> locked lock (fun () -> held := found); Ok () in

  let resolve () : (unit, exn) Stdlib.result =
    match !sek with
    | None -> Ok ()
    | Some _ when not (authon ()) -> Ok ()
    | Some s ->
      count "resolves";
      (match ask s, !exchange with
       | Error e, _ -> Error e
       | Ok (), Some x when x.xclient ->
         (* The client-credentials grant asks the chain for the client's pair. *)
         (match (Sekreto.tryget s (fst !clientnames), Sekreto.tryget s (snd !clientnames)) with
          | exception e -> Error e
          | (id, secret) ->
            let id = Option.value id ~default:"" and secret = Option.value secret ~default:"" in
            List.iter (fun v -> if "" <> v then register v) [ id; secret ];
            locked lock (fun () -> clientid := id; clientsecret := secret);
            hold x)
       | Ok (), None ->
         (* An UNCACHED miss after an earlier hit is a revocation: the
          * chain now says no provider has the secret, so the resolved
          * value must not keep going out on the wire. (An explicit
          * credential OPTION is never lost here - it seats FIRST in the
          * chain, so the chain HITS while one is set and the miss branch
          * is unreachable.) *)
         locked lock (fun () ->
             cred := (match !tokenid with
                 | Some id -> (match List.assoc_opt id !held with Some v -> v | None -> "")
                 | None -> ""));
         Ok ()
       | Ok (), Some x ->
         (* Exchanging: what the chain resolved is the REFRESH token, asked
          * for by its record's id, else by the credential's name. A miss is
          * not fatal here - an explicit credential may already hold a
          * usable access token, and the API gets to say whether it does: if
          * it is stale the API answers with an expiry status and the
          * wrapper refreshes it, the same path expiry takes. A chain that
          * answers as before leaves the token an exchange gave in place of
          * it. *)
         let again found =
           if None = found && "" <> !secretname && !secretname <> !refreshname
           then Sekreto.tryget s !secretname else found in
         (match again (Sekreto.tryget s !refreshname) with
          | exception e -> Error e
          | found ->
            Option.iter register found;
            let found = Option.value found ~default:"" in
            locked lock (fun () -> if found <> !stored then begin stored := found; refresh := found end);
            hold x)) in

  (* A token past the life its refresh stated is replaced before it is
   * sent. A failed refresh leaves it held for the API to judge, as a failed
   * refresh on a refusal does. *)
  let renew () : unit =
    let expired () = !renewat > 0. && Unix.gettimeofday () >= !renewat in
    match !exchange with
    | Some x when expired () ->
      (match locked lock (fun () -> if expired () then Some !refreshed else None) with
       | Some seen -> ignore (refresh_now x seen)
       | None -> ())
    | _ -> () in

  (* Refresh the token and try the request again when the API says the current
   * one is spent. The retry places the credential again, IN PLACE on the
   * fetchdef or in the URL it is sent to, because the request carries the
   * token that just failed. `used` is the token the attempt goes out with,
   * which tells a stale refusal apart from a fresh one, and `seen` the
   * refreshes that had ended when it was taken. *)
  let withrefresh (x : xchg) fctx url fetchdef inner used seen : (value * sdk_error option) =
    (* A refusal of an unauthenticated request is not an expired token, and
     * retrying would transmit the credential that auth off withholds. *)
    if not (authon ()) then inner fctx url fetchdef
    else
      let rec attempt (n : int) (url : string) (fetchdef : value) (used : string) (seen : int) =
        let (res, err) = inner fctx url fetchdef in
        if None <> err || n >= x.xretries || not (spent x res) then (res, err)
        else begin
          (* Another request may have refreshed a token while this one was in
           * flight (a threaded host): use what is current before refreshing. *)
          let (current, _) = taken () in
          match if "" <> current && current <> used then Ok current else refresh_now x seen with
          (* The refresh failed: answer with the API's own refusal rather
           * than this one - the refusal is the more useful of the two. *)
          | Error _ -> (res, err)
          | Ok _ ->
            Sdk_binary.cancel_answer res;
            (match Sdk_transfer.resend fetchdef with
             | None ->
               (Noval, Some (Sdk_transfer.body_spent res None "repeated with the new token"))
             | Some fetchdef ->
               let (token, seen) = taken () in
               let url = reauth !target url fetchdef token in
               count "retries";
               attempt (n + 1) url fetchdef token seen)
        end in
      attempt 0 url fetchdef used seen in

  (* The transport wrapper: fail-closed, at the ONE seam every wire path
   * crosses. Entity ops, direct, graphql and the exchange retries all come
   * through here, so resolving HERE is what gives the raw paths - which run
   * no feature hooks - the same credential the entity pipeline gets. *)
  let transport fctx url fetchdef inner : (value * sdk_error option) =
    if Sdk_origin.bare_of fctx url fetchdef <> None then inner fctx url fetchdef else
    match !initerr with
    | Some msg ->
      count "refusals";
      (Noval, Some (ctx_make_error fctx "secrets_init" msg))
    | None ->
      let own = Sdk_runtime.own_names fctx in
      let owned = owns !target own in
      (* A call that passes the client's one credential itself needs nothing
       * resolved or refreshed for it. *)
      if !lone && owned then (register_query url; inner fctx url fetchdef)
      else match resolve () with
        | Error e ->
          count "refusals";
          (Noval, Some (match e with
             | Blocked refused -> refused
             | e -> ctx_make_error fctx "secrets_provider" (exn_message e)))
        | Ok () ->
          renew ();
          let (token, seen) = taken () in
          let url = place own url fetchdef token in
          register_query url;
          (match !exchange with
           (* A refusal of the call's own credential is not one of an expired token. *)
           | Some x when not owned -> withrefresh x fctx url fetchdef inner token seen
           | _ -> inner fctx url fetchdef) in

  (* Init is sync by feature contract: build the chain, never look anything
   * up here. Construction contacts nothing - a provider opens nothing until
   * its first lookup. *)
  f.f_init <- (fun ctx opts ->
      let opts = match to_map opts with Map _ as m -> m | _ -> empty_map () in
      f.f_active <- opt_active opts;
      if f.f_active then begin
        let c = cc ctx in
        client := Some c;
        (* The hmac feature reads what this feature holds, by record,
         * without naming it. *)
        setp ctx.c_shared "secrets"
          (vfunc1 (fun id -> Str (credential (match id with Str one -> Some one | _ -> None))));
        let declared_auth = Sdk_option.config_option ctx (Sdk_option.entry "auth") in
        declared := (match declared_auth with Map _ -> true | _ -> false);
        (* The client's set, with auth on or off. *)
        set := Sdk_option.declared_set ctx;
        let schemes = Sdk_option.schemes_of !set in
        target := (match List.find_opt (fun s -> getp s "feature" = Str "secrets") schemes with
            | Some s -> s
            | None ->
              (match List.find_opt (fun s -> getp s "kind" <> Str "hmac") schemes with
               | Some s -> s
               | None -> Noval));
        lone := 1 = List.length schemes;
        tokenid := Sdk_option.slot_id !target;
        credname := (match getp (getp !target "auth") "name" with
            | Str s when s <> "" -> s
            | _ -> "Authorization");
        (* The chain is asked for each credential by its option's id, or for
         * the one of a set of one scheme by the name the caller gives. *)
        let named = match opt_str opts "name" ~default:"" with "" -> None | n -> Some n in
        let name_of scheme id =
          match named with
          | Some n when !lone && Some id = Sdk_option.slot_id scheme -> n
          | _ -> id in
        secretname := (match !target, !tokenid with
            | Map _, Some id -> name_of !target id
            | _ -> Option.value named ~default:"");
        (* A refresh token is asked for by its record's id, else the credential's name. *)
        refreshname := (match refresher_slot () with
            | Map _ as slot ->
              (match getp slot "refresh", named with
               | Str _, Some n when !lone -> n
               | Str id, _ -> id
               | _ -> !secretname)
            | _ -> !secretname);
        cache := (getp opts "cache" <> Bool false);

        (* Exchange config, normalised once. None when off, so every later
         * decision is an option match. A set with no scheme to place a
         * refreshed token refreshes none. *)
        let xopts = match to_map (getp opts "exchange") with Map _ as m -> m | _ -> empty_map () in
        exchange :=
          (if (match !target with Map _ -> true | _ -> false) && opt_active xopts then begin
             let statuses = match getp xopts "statuses" with
               | List r -> List.filter_map (function Num n -> Some (int_of_float n) | _ -> None) !r
               | _ -> [] in
             let xclient = getp xopts "grant" = Str grant_client in
             Some {
               xclient;
               xpath = opt_str xopts "path" ~default:"auth/token";
               xurl = opt_str xopts "url" ~default:"";
               xmethod = opt_str xopts "method" ~default:"POST";
               xrequest = opt_str xopts "request" ~default:"refresh_token";
               xresponse = opt_str xopts "response" ~default:"access_token";
               (* The client grant reads the scope of the scheme it refreshes for, where it has one. *)
               xscope = (match getp (refresher_slot ()) "scope" with
                   | Str id when xclient ->
                     (match Sdk_option.option ctx (Sdk_option.entry id) with Str s -> s | _ -> "")
                   | _ -> (match getp xopts "scope" with Str s -> s | _ -> ""));
               xstatuses = (if [] = statuses then [401] else statuses);
               xretries = opt_int xopts "retries" ~default:1;
              xsameorigin = getp xopts "redirect" = Str "same-origin";
             }
           end else None);

        (* WRAP FIRST, before anything below can fail. The gate lives in
         * the wrapper, so a chain that cannot be built must still find it
         * installed - otherwise a construction failure would leave the
         * ORIGINAL transport in place and every request would go out
         * unauthenticated, the one outcome this feature exists to prevent.
         * Wrapping whatever transport is current at init also means the
         * exchange (when on) SEES responses, which is the only place expiry
         * is ever discovered. *)
        let u = cu ctx in
        let inner = u.u_fetcher in
        u.u_fetcher <- (fun fctx url fd -> transport fctx url fd inner);

        (* What the caller set, when set, is the first store in the chain. A
         * scheme that refreshes its token is asked for that token alone, and with
         * the exchange on, the chain holds what refreshes it instead: the
         * client's own id and secret, or a refresh token. The token option
         * then means an access token the caller already holds, spent first. *)
        let text v = match v with Str s -> s | _ -> "" in
        let value id = text (Sdk_option.option ctx (Sdk_option.entry id)) in
        records := List.fold_left (fun found scheme ->
            if Option.is_some !exchange && scheme == !target then found
            else
              let ids = if getp scheme "feature" = Str "secrets"
                then Option.to_list (Sdk_option.slot_id scheme)
                else Sdk_option.slot_ids scheme in
              List.fold_left (fun found id ->
                  if List.mem_assoc id found then found else found @ [ (id, name_of scheme id) ])
                found ids) [] schemes;
        (* The exchange reads the records of the scheme it refreshes for, where
         * the set has one, else the feature's own options. *)
        let slot = refresher_slot () in
        let own key fallback xkey = match getp slot key with
          | Str id -> (id, value id)
          | _ -> (fallback, text (getp xopts xkey)) in
        let refreshed = match !exchange with
          | None -> []
          | Some x when x.xclient ->
            let (idname, idvalue) = own "id" client_id "clientid" in
            let (secretkey, secretvalue) = own "secret" client_secret "clientsecret" in
            clientnames := (idname, secretkey);
            [ (idname, idvalue); (secretkey, secretvalue) ]
          | Some _ -> [ (!refreshname, snd (own "refresh" "" "refresh")) ] in
        let seated = List.map (fun (id, name) -> (name, value id)) !records @ refreshed in

        let specs : Provider.spec list ref = ref [] in
        let synthesized : Defs.definition list ref = ref [] in

        let given = List.fold_left (fun given (name, explicit) ->
            if "" = explicit then given
            else begin
              register explicit;
              if "" = name then given
              else match Secret.checkname name with
                (* A later value under the same name replaces the earlier. *)
                | _ -> List.remove_assoc name given @ [ (name, explicit) ]
                (* An invalid secret `name` is a misconfiguration, and sekreto's
                 * own message says which. Refused at the gate rather than skipped. *)
                | exception e -> refuse (exn_message e); given
            end) [] seated in
        if [] <> given then begin
          let store = { Secret.lookup = (fun name -> List.assoc_opt name given);
                        describe = (fun () -> "options") } in
          synthesized := [ Provider.providerplugin given_kind (fun _ -> store) ];
          specs := [ { Provider.nospec with Provider.kind = given_kind; name = "options" } ]
        end;

        (* The chain, entry by entry - see the header for the three shapes.
         * A list hole (Null) is refused like any other non-provider, so it
         * cannot end the chain early. *)
        (match getp opts "providers" with
         | Noval -> ()
         | List r ->
           List.iteri (fun i entry ->
               match entry with
               | Map _ -> specs := !specs @ [ Provider.specof (to_plugin_value entry) ]
               | Func _ ->
                 let kind = "custom" ^ string_of_int (i + 1) in
                 synthesized := !synthesized @ [ Provider.providerplugin kind (fun _ -> func_provider entry) ];
                 specs := !specs @ [ { Provider.nospec with Provider.kind = kind; name = "custom" } ]
               | other ->
                 refuse ("sekreto: not a provider or a provider spec: " ^ stringify other))
             !r
         | other -> refuse ("sekreto: not a provider or a provider spec: " ^ stringify other));

        (* A refusal here (unknown kind, a plugin kind not passed in, a spec
         * the kind rejects) is kept for the gate. *)
        (match Sekreto.sekreto ~cache:!cache ~plugins:(plugins @ !synthesized) ~refuse:guard !specs with
         | s -> sek := Some s
         | exception e -> refuse (exn_message e))
      end);
  f

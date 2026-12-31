(* The API, another server beside it, and a client whose features and transport
 * a test chooses. This target ships no transport, so both servers answer as the
 * client's system.fetch, which follows no redirect itself. 127.0.0.1 and
 * localhost differ as hosts, so as origins. *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers
open Testutil

let apikey = "APIKEY-canary-k4f8w2"
let bearer = "BEARER-canary-b7d2x5"
let refresh = "REFRESH-canary-r3n6y8"
let refreshed = "REFRESHED-canary-t9q1z4"
let opt = "OPTION-canary-o5h3j7"
let session = "COOKIE-canary-c2m8l6"
let hsecret = "HMAC-secret-s6v4p9"
let cookie = "origin-probe=" ^ session
let capsig = "CAPSIG-p9o8i7u6y5"
let capkey = "CAPKEY-q1w2e3/20261230/eu-west-1/s3/request"
let captoken = "captok-7"

(* As a store signs a download, plain values beside the secret ones. *)
let signed =
  "/file?X-Amz-Algorithm=HMAC-SHA256"
  ^ "&X-Amz-Credential=CAPKEY-q1w2e3%2F20261230%2Feu-west-1%2Fs3%2Frequest&X-Amz-Expires=3600"
  ^ "&X-Amz-SignedHeaders=host&X-Amz-Security-Token=captok-7&X-Amz-Signature=CAPSIG-p9o8i7u6y5"
  ^ "&response-content-type=application%2Foctet-stream"
  ^ "&response-content-disposition=attachment%3B%20filename%3Dtalk.wav"

let credential_names = ["authorization"; "cookie"; "x-api-key"; "x-hmac"]

let api = "http://127.0.0.1:41000"

(* The other server, at the address an operation may declare, and under a name
 * that nothing declares. *)
let declared = "http://127.0.0.1:42000"
let otherhost = "http://localhost:42000"
let landed = declared ^ "/landed"

(* The options that hold the signing key here: every SDK has them, and nothing
 * these cases send reads them. *)
let key_id = "path.prefix"
let key_secret = "path.suffix"

(* PayConex's format, signing into a header of its own. *)
let hmac_scheme () : value =
  Sdk_json.json_read (Printf.sprintf {|{"name":"hmac","kind":"hmac",
    "slot":{"id":"%s","secret":"%s"},"credential":["%s","%s"],
    "hmac":{"header":"x-hmac",
    "value":["Hmac id=\"","id","\", nonce=\"","nonce","\", timestamp=\"","timestamp",
    "\", response=\"","signature","\""],
    "sign":["","method"," ","path","\n","nonce","\n","timestamp","\n\n","bodyhash",""],
    "digest":"sha256","decode":"utf8","output":"hex",
    "body":{"digest":"sha256","output":"hex"},"nonce":{"bytes":32,"output":"hex"},
    "time":"unix","path":"path"}}|} key_id key_secret key_id key_secret)

(* The scheme a refreshed token goes to, beside the one that signs. *)
let bearer_scheme () : value =
  Sdk_json.json_read {|{"name":"bearer","kind":"bearer","slot":{"token":"token"},"credential":["token"],
    "auth":{"in":"header","name":"Authorization","prefix":"Bearer"}}|}

(* A copy of a map with one value of its own: the generated config is shared. *)
let with_value (map : value) (name : string) (v : value) : value =
  let out = empty_map () in
  List.iter (fun (key, held) -> setp out key held) (entries_of map);
  setp out name v;
  out

type at = Api | Other

(* One request as a server received it, its header names in lower case. *)
type arrival = {
  at : at;
  origin : string;
  meth : string;
  url : string;
  headers : (string * string) list;
  body : string;
}

let header (sent : arrival) (name : string) : string =
  Option.value ~default:"" (List.assoc_opt name sent.headers)

let header_holds (sent : arrival) (text : string) : bool =
  List.exists (fun (_, v) -> substr_contains v text) sent.headers

let holds (sent : arrival) (text : string) : bool =
  substr_contains sent.url text || header_holds sent text

(* Its method and its whole URL. *)
let line (sent : arrival) : string = sent.meth ^ " " ^ sent.origin ^ sent.url

type world = {
  mutable arrivals : arrival list;
  mutable signatures : string list;
  mutable refreshes : int;
  mutable spent : bool;
  (* Where the API redirects a request for any other path of its own. *)
  mutable moved : string;
  (* Whether an answer's body is a stream, as a file's is. *)
  mutable streams : bool;
}

let new_world () : world =
  { arrivals = []; signatures = []; refreshes = 0; spent = false; moved = ""; streams = false }

let reset (world : world) : unit =
  world.arrivals <- [];
  world.refreshes <- 0

let arrived (world : world) (at : at) : arrival list =
  List.filter (fun sent -> sent.at = at) world.arrivals

(* Every canary a request to another origin must not carry, wherever it hides. *)
let leaked (world : world) (sent : arrival) : string =
  let held canary = holds sent canary || substr_contains sent.body canary in
  String.concat ", "
    (List.filter held ([apikey; bearer; refresh; refreshed; opt; session; hsecret] @ world.signatures)
     @ List.filter (fun name -> List.mem_assoc name sent.headers) credential_names)

(* A body read a chunk at a time, no value its end. *)
let chunked (parts : string list) : value =
  let left = ref parts in
  vfunc0 (fun () -> match !left with
      | [] -> Noval
      | part :: rest -> left := rest; Str part)

let rec body_text (body : value) : string =
  match body with
  | Str text -> text
  | Func _ -> (match call_vfn body Noval with Str chunk -> chunk ^ body_text body | _ -> "")
  | _ -> ""

let received (url : string) (def : value) : arrival =
  let (route, query, _) = part_url url in
  let path = Option.value ~default:(String.length route)
      (String.index_from_opt route (String.length "http://") '/') in
  let origin = String.sub route 0 path in
  let rest = String.sub route path (String.length route - path) in
  let add sent (name, v) =
    if is_nullish v then sent
    else
      let name = String.lowercase_ascii name and text = Sdk_prepare_headers.header_text name v in
      match List.assoc_opt name sent with
      | Some before -> (name, before ^ ", " ^ text) :: List.remove_assoc name sent
      | None -> (name, text) :: sent in
  { at = (if origin = api then Api else Other); origin; meth = get_str_d def "method" "GET";
    url = (if rest = "" then "/" else rest) ^ query;
    headers = List.fold_left add [] (entries_of (getp def "headers"));
    body = body_text (getp def "body") }

let typed = ("content-type", Str "application/json")

let reply (status : int) (data : value) : value = Harness.make_response ~headers:[typed] status data

let ok_reply () : value = reply 200 (jo [("ok", Bool true)])

(* An answer that prices itself, from no origin. *)
let priced (data : value) : value =
  Harness.make_response ~headers:[typed; ("x-cost", Str "5")] 200 data

let moved_to (status : int) (url : string) : value =
  Harness.make_response ~headers:[("location", Str url)] status Noval

let api_reply (world : world) (sent : arrival) (path : string) : value =
  match path with
  | "/token" ->
    world.refreshes <- world.refreshes + 1;
    reply 200 (jo [("access_token", Str refreshed)])
  | "/guarded" ->
    (* The token a client holds before its first call there is spent. *)
    let taken = world.spent && holds sent refreshed in
    world.spent <- true;
    if taken then ok_reply () else reply 403 (empty_map ())
  | "/up" -> moved_to 307 landed
  | "/up-other" -> moved_to 307 (otherhost ^ "/landed")
  | "/away-back" -> moved_to 307 (otherhost ^ "/back")
  | "/signed" -> moved_to 302 (otherhost ^ signed)
  | "/created" ->
    Harness.make_response ~headers:[typed; ("location", Str (otherhost ^ signed))] 201 (jo [("id", Str "c1")])
  | "/files/again" -> if String.contains sent.url '?' then ok_reply () else moved_to 307 "?token=1"
  | "/files/next" -> moved_to 307 "/ok?next=https://files.example.test/a"
  | "/home" | "/ok" -> ok_reply ()
  | _ -> if world.moved = "" then ok_reply () else moved_to 307 world.moved

let other_reply (path : string) : value =
  match path with
  | "/denied" -> reply 403 (empty_map ())
  | "/unauthorized" -> reply 401 (empty_map ())
  | "/hop" -> moved_to 302 (otherhost ^ "/landed")
  | "/hop-same" -> moved_to 302 "/landed"
  | "/back" -> moved_to 307 (api ^ "/home")
  | _ -> priced (jo [("id", Str "landed"); ("title", Str "Landed")])

let answer (world : world) (url : string) (def : value) : value =
  let sent = received url def in
  world.arrivals <- world.arrivals @ [sent];
  let (path, _, _) = part_url sent.url in
  let out = match sent.at with
    | Other -> other_reply path
    | Api ->
      (match header sent "x-hmac" with
       | "" -> ()
       | signature -> world.signatures <- signature :: world.signatures);
      api_reply world sent path in
  if world.streams then setp out "stream" (chunked ["BYTES"]);
  out

(* What a fetch is handed: its URL and its definition. *)
let asked_for (args : value) : string * value =
  let at n = getelem args (vint_of n) in
  ((match at 0 with Str url -> url | _ -> ""), at 1)

let fetch (world : world) : value =
  vfunc1 (fun args -> let (url, def) = asked_for args in answer world url def)

type transport = ctx -> string -> value -> value * sdk_error option

let status ((res, _) : value * sdk_error option) : int = to_int (getp res "status")

type stack = { client : sdk_client; rootctx : ctx; made : int ref }

let signature (def : value) : value = Sdk_media.header_ci (getp def "headers") "x-hmac"

(* A client as the generated constructor leaves it: the options, the clean
 * registry, the check of a bare request in front of the transport, and the
 * features' wrappers over it, in the order given. Its schemes are the case's,
 * which this SDK need not declare. *)
let stack ?(features = []) ?(transport : transport = Sdk_runtime.fetcher_util)
    ?(wrap : transport -> transport = Fun.id) ?(options = []) ?(schemes = [hmac_scheme ()])
    (world : world) : stack =
  let given = jo ([("base", Str api); ("headers", jo [("x-opt", Str opt); ("cookie", Str cookie)]);
                   ("auth", auth_off ()); ("system", jo [("fetch", fetch world)])] @ options) in
  let client = Sdk_client.make (at_path given) in
  let cleancfg = match client.cl_rootctx with Some root -> root.c_cleancfg | None -> Noval in
  client.cl_features <- [];
  client.cl_signer <- None;
  let held = at_path given in
  List.iter (fun (id, v) -> place held (Sdk_option.path id) v)
    [("auth.active", Bool true); (key_id, Str apikey); (key_secret, Str hsecret)];
  let own = Sdk_config.shared_config () in
  let defaults = match getp own "options" with Map _ as options -> clone options | _ -> empty_map () in
  place ~replace:true defaults (Sdk_option.path "auth") (jo [("active", Bool true)]);
  let set = jo [("name", Str "origin"); ("scheme", ja schemes)] in
  let made = ref 0 in
  let u = client.cl_utility in
  let checked = Sdk_origin.bare_guard transport in
  u.u_fetcher <- (fun ctx url def ->
      if not (is_nullish (signature def)) then incr made;
      checked ctx url def);
  let rootctx = u.u_make_context
      { (Sdk_runtime.default_ctxspec ()) with
        cs_client = Some client; cs_utility = Some u; cs_options = Some held; cs_shared = Some (empty_map ());
        cs_config = Some (with_value (with_value own "options" defaults) "sets" (ja [set])) } None in
  rootctx.c_cleancfg <- cleancfg;
  client.cl_rootctx <- Some rootctx;
  List.iter (u.u_clean_add rootctx) [apikey; hsecret; cookie];
  List.iter (fun (name, options) ->
      let ftr = Option.get (Harness.feature_named name) in
      ftr.f_init rootctx (with_value options "active" (Bool true));
      client.cl_features <- client.cl_features @ [ftr]) features;
  client.cl_signer <- Option.map (fun signer ctx url def ->
      let out = signer ctx url def in
      (match out with Ok sent when not (veq (signature sent) (signature def)) -> incr made | _ -> ());
      out) client.cl_signer;
  u.u_fetcher <- wrap u.u_fetcher;
  { client; rootctx; made }

(* What the client masks in every call. *)
let kept (stack : stack) : string =
  String.concat " " (Sdk_runtime.str_values (getp stack.rootctx.c_cleancfg "values"))

(* A call of a client, on a point where one is given. *)
let called ?(point = Noval) ?ctrl (rootctx : ctx) : ctx =
  (cu rootctx).u_make_context
    { (Sdk_runtime.default_ctxspec ()) with cs_point = Some point; cs_ctrl = ctrl } (Some rootctx)

let root (client : sdk_client) : ctx =
  match client.cl_rootctx with Some rootctx -> rootctx | None -> failwith "a client without a root context"

let reading () : value = jo [("slot", Str "body"); ("direction", Str "read")]

(* The call of a file's transfer, whose redirects alone the SDK follows itself:
 * any other request's are the supplied fetch's own. *)
let filed ?point (stack : stack) : ctx =
  called ?point ~ctrl:(jo [("transfer", reading ())]) stack.rootctx

(* A request's definition on its call, as make_fetch_def gives a file's. *)
let on_call (ctx : ctx) (def : value) : value =
  match ctx.c_ctrl.ctrl_transfer with
  | Map _ as transfer -> with_value def "transfer" transfer
  | _ -> def

(* What the pipeline gives an API request before the transport. *)
let api_headers = [("authorization", "Bearer " ^ bearer); ("x-api-key", apikey); ("x-opt", opt); ("cookie", cookie)]

let texts (pairs : (string * string) list) : value = jo (List.map (fun (name, text) -> (name, Str text)) pairs)

(* An API request, as the pipeline hands one to the transport. *)
let get (ctx : ctx) (url : string) : value * sdk_error option =
  (cu ctx).u_fetcher ctx url (on_call ctx (jo [("method", Str "GET"); ("headers", texts api_headers)]))

let bare (ctx : ctx) (url : string) (given : value) : value * sdk_error option =
  Sdk_runtime.bare_request ctx url (on_call ctx given)

(* The signer, where this SDK holds one, and what is given beside it. *)
let signing (more : (string * value) list) : (string * value) list =
  if Harness.has_feature "hmac" then ("hmac", Noval) :: more else more

(* The secrets feature, whose chain reads the signing key off the options,
 * exchanging its refresh token on these statuses. *)
let refreshing (statuses : int list) : string * value =
  ("secrets", jo [("exchange", jo [("active", Bool true); ("url", Str (api ^ "/token"));
                                   ("statuses", ja (List.map vint_of statuses)); ("refresh", Str refresh)])])

let servers (declared : value list) : value = jo [("servers", ja declared)]

let server_at (url : string) : value = jo [("url", Str url)]

(* A point that declares a server on an origin of its own. *)
let declaring () : value = servers [server_at (declared ^ "/api/2.0")]

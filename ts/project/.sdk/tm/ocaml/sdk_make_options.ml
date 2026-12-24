(* ProjectName SDK utility: make_options *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers
open Sdk_clean

let clean_keys = ["active"; "keys"; "values"; "mask"; "hint"; "min"]

(* The auth options a scheme sets, by the key after `auth.` in each option's id. *)
let scheme_auth_keys = ["prefix"; "name"]

(* A credential is one by its record, wherever the model moves it. *)
let secret_entries =
  List.filter (fun e -> e.oe_active && e.oe_secret) (Array.to_list Sdk_option.entries)

(* An option's value at its path in a map, by its id. *)
let read (map : value) (id : string) : value = Sdk_option.walk map (Sdk_option.entry id).oe_keys

let place_at (map : value) (id : string) (v : value) : unit =
  Sdk_option.place map (Sdk_option.entry id).oe_keys v

(* A value as a caller passes it at a path: ("a", jo [("b", value)]). *)
let passed (at : string) (v : string) : string =
  match List.rev (String.split_on_char '.' at) with
  | last :: up ->
    List.fold_left (fun inner key -> "(\"" ^ key ^ "\", jo [" ^ inner ^ "])")
      ("(\"" ^ last ^ "\", " ^ v ^ ")") up
  | [] -> v

let plain_settings (settings : value) (name : string) : value =
  match settings with
  | Map _ ->
    let out = empty_map () in
    List.iter (fun k ->
        if k <> "entity" && not (name = "rbac" && k = "rules") then
          setp out k (getp settings k)) (keysof settings);
    out
  | v -> v

(* A copy without the value at a path, sharing what it leaves. *)
let rec without (map : value) (keys : string list) : value =
  match keys, map with
  | key :: rest, Map _ when Sdk_option.is_set map [key] ->
    let out = empty_map () in
    List.iter (fun k -> setp out k (getprop_raw map k)) (keysof map);
    (match rest with
     | [] -> ignore (delprop out (Str key))
     | _ -> setp out key (without (getprop_raw map key) rest));
    out
  | _ -> map

(* The options to scan for secrets. The feature map is keyed by feature
 * names, not field names, so it is scanned as a list: `secrets` must not
 * make every setting of that feature a secret. Entity blocks hold entity
 * settings and seeded records, never a credential, so none is scanned, and
 * nor are rbac's rules, keyed by entity and operation names, or the clean
 * settings, wherever the model places them. *)
let settings (opts : value) : value =
  let skip = ["clean"] :: List.map (fun key -> (Sdk_option.entry ("clean." ^ key)).oe_keys) clean_keys in
  let opts = List.fold_left without opts skip in
  let out = empty_map () in
  List.iter (fun k ->
      if k <> "entity" then
        match k, getp opts k with
        | "feature", (Map _ as fm) ->
          setp out k (ja (List.map (fun f -> plain_settings (getp fm f) f) (keysof fm)))
        | "test", v -> setp out k (plain_settings v "")
        | _, v -> setp out k v) (keysof opts);
  out

let add_secrets (cleanctx : ctx) (opts : value) : unit =
  List.iter (fun e -> clean_add_sensitive ~under:true cleanctx (Sdk_option.walk opts e.oe_keys))
    secret_entries

(* The clean settings, each read at its option's path: the caller's over the
   config's over the option's own, each of its default's kind. *)
let clean_settings (cfgopts : value) (opts : value) : value =
  let out = empty_map () in
  List.iter (fun key ->
      let id = "clean." ^ key in
      let kind = Sdk_option.kind_of (Sdk_option.initial id) in
      let v = List.fold_left (fun v src -> match read src id with
          | Noval -> v
          | given -> if Sdk_option.kind_of given = kind then given else v)
          (Sdk_option.initial id) [cfgopts; opts] in
      setp out key (clone v)) clean_keys;
  out

(* Each feature's defaults the client starts from: those of a feature the
   caller names, and of one its model switches on. *)
let feature_layer (cfgfeature : value) (given : value) : value =
  let out = empty_map () in
  (match cfgfeature with
   | Map _ ->
     List.iter (fun name ->
         let dflt = getp (getp cfgfeature name) "options" in
         match dflt, getp given name with
         | Map _, Map _ -> setp out name dflt
         | Map _, (Noval | Null) when is_true (getp dflt "active") -> setp out name dflt
         | _ -> ()) (keysof cfgfeature)
   | _ -> ());
  out

(* The top values on base, which it changes: maps merge at every depth, and
   anything else, a list among them, replaces what is beneath it. *)
let rec overlay (base : value) (top : value) : value =
  match base, top with
  | Map _, Map _ ->
    List.iter (fun k -> setp base k (overlay (getprop_raw base k) (getprop_raw top k))) (keysof top);
    base
  | _ -> clone top

(* The digests the signer carries: the vendored crypto has SHA-256 alone. *)
let sign_digests = ["sha256"]

(* The first digest a signing scheme needs that this SDK cannot compute. *)
let uncarried_digest (scheme : value) : string option =
  List.find_map (fun d -> match d with
      | Str name when not (List.mem name sign_digests) -> Some name
      | _ -> None)
    [getpath_s scheme "hmac.digest"; getpath_s scheme "hmac.body.digest"]

let digest_refusal (sdkname : string) (scheme : string) (digest : string) : string =
  sdkname ^ ": the auth scheme '" ^ scheme ^ "' signs with " ^ digest
  ^ ", which this SDK's language does not carry yet: choose another scheme with "
  ^ Sdk_option.path "auth.scheme"

let text_of (v : value) (key : string) : string =
  match getp v key with Str s -> s | _ -> ""

let maps_of (v : value) : value list =
  match v with
  | List r -> List.filter (fun m -> match m with Map _ -> true | _ -> false) !r
  | _ -> []

(* The caller's scheme, else the named server's, else the default server's
   where the caller gave no base, else the primary. *)
let auth_scheme (config : value) (given : value) (sdkname : string)
    (refuse : string -> string -> value) : value =
  match maps_of (getp config "schemes") with
  | [] -> Noval
  | _ when read given "auth.active" = Bool false -> Noval
  | (primary :: _) as schemes ->
    let servers = maps_of (getp config "servers") in
    let server =
      match read given "server.name" with
      | Str named -> List.find_opt (fun s -> text_of s "name" = named) servers
      | _ ->
        (match read given "base", servers with
         | Str b, _ when b <> "" -> None
         | _, first :: _ -> Some first
         | _, [] -> None) in
    let name =
      match read given "auth.scheme", server with
      | Str n, _ when n <> "" -> n
      | _, Some s -> text_of s "scheme"
      | _ -> "" in
    if name = "" then primary else begin
      (* A declared name, else a kind exactly one scheme has. *)
      let kinded = List.filter (fun s -> text_of s "kind" = name) schemes in
      let found =
        match List.find_opt (fun s -> text_of s "name" = name) schemes, kinded with
        | Some s, _ -> s
        | None, [one] -> one
        | None, _ ->
          let names =
            String.concat ", " (List.filter (fun n -> n <> "")
              (List.map (fun s -> text_of s "name") (if [] <> kinded then kinded else schemes))) in
          if [] <> kinded then
            refuse "scheme_ambiguous"
              (sdkname ^ ": the API declares " ^ string_of_int (List.length kinded) ^ " '"
               ^ name ^ "' schemes: name one of " ^ names)
          else
            refuse "scheme_unknown"
              (sdkname ^ ": no auth scheme is named '" ^ name ^ "': the API declares "
               ^ (if names = "" then "none" else names)) in
      (* prepareAuth places a credential where the primary scheme does, and nowhere else. *)
      let where auth = match auth with Str i when i <> "" -> i | _ -> "header" in
      let own = where (getp (getp found "auth") "in") in
      let first = where (getp (getp primary "auth") "in") in
      if text_of found "kind" <> "hmac" && own <> first then
        refuse "scheme_placement"
          (sdkname ^ ": the auth scheme '" ^ name ^ "' sends its credential in the " ^ own
           ^ ", and this client places one in the " ^ first)
      else found
    end

(* The secrets and station features supply the credential at the transport,
 * after the construction check and the auth step. *)
let secrets_active (ctx : ctx) (options : value) : bool =
  Sdk_option.secrets_active { ctx with c_optable = None; c_client = None; c_options = options }

(* [`$NOF`, {min: 1}, ..., `$NIL`]: an absent value passes it and stays absent. *)
let optional_entry (spec : value) : bool =
  let count = getelem spec (Num 1.0) in
  islist spec
  && (match getelem spec (Num 0.0) with Str "`$NOF`" -> true | _ -> false)
  && (match getelem spec (Num (-1.0)) with Str "`$NIL`" -> true | _ -> false)
  && ismap count && 1 = List.length (keysof count)
  && (match getp count "min" with Num least -> 1.0 = least | _ -> false)

(* An absent value gives no keys. A map spec left with no named key validates
   as open, unless its `$CHILD` names every given key anyway. *)
let unused_optional (spec : value) (given : value) : string list =
  let given = match given with Noval | Null -> empty_map () | v -> v in
  if not (ismap spec && ismap given) then []
  else
    let names = keysof given in
    let keys = List.filter (fun key -> not (String.contains key '$')) (keysof spec) in
    let drop = List.filter (fun key ->
        not (List.mem key names) && optional_entry (getp spec key)) keys in
    let named = List.exists (fun key -> not (List.mem key drop)) keys in
    if named || haskey spec (Str "`$CHILD`") then drop else []

(* The spec less the optional entries the options leave out, one per set:
   validating their alternatives is the bulk of a client's construction. *)
let given_optspecs : (string list * string list, value) Hashtbl.t = Hashtbl.create 8

let given_optspec (optspec : value) (opts : value) : value =
  let top = unused_optional optspec opts in
  let named = unused_optional (getp optspec "feature") (getp opts "feature") in
  if [] = top && [] = named then optspec
  else
    match Hashtbl.find_opt given_optspecs (top, named) with
    | Some spec -> spec
    | None ->
      let spec = clone optspec in
      List.iter (fun name -> ignore (delprop spec (Str name))) top;
      List.iter (fun name -> ignore (delprop (getp spec "feature") (Str name))) named;
      Hashtbl.replace given_optspecs (top, named) spec;
      spec

let make_options_util (ctx : ctx) : value =
  let options = match ctx.c_options with Map _ as m -> m | _ -> empty_map () in
  let opts = match clone options with Map _ as m -> m | _ -> empty_map () in
  let authkeys = (Sdk_option.entry "auth").oe_keys in
  let config = match ctx.c_config with Map _ as m -> m | _ -> empty_map () in
  let cfgopts = match to_map (getp config "options") with Map _ as m -> m | _ -> empty_map () in
  let sdkname =
    match getpath_s config "main.name" with Str s when s <> "" -> s | _ -> "SDK" in
  (* THE OPTION SPEC IS GENERATED, NOT WRITTEN HERE: Sdk_schema builds it from
     the model and memoises it, and validate never writes into it. *)
  let optspec = Sdk_schema.opt_spec_value () in
  (* The registry exists BEFORE validation, so rejecting a mistyped
     credential is clean too. An absent setting is left out, so it keeps
     the default beneath it. *)
  let cleancfg = make_clean_config (clean_settings cfgopts opts) in
  let cleanctx = { ctx with c_cleancfg = cleancfg } in
  clean_add_sensitive cleanctx (settings opts);
  List.iter (fun src -> List.iter (clean_add_util cleanctx) (splitvalues (read src "clean.values")))
    [cfgopts; opts];
  let refuse code msg =
    let msg = match clean_util cleanctx (Str msg) with Str s -> s | _ -> msg in
    raise (Sdk_error_exc (ctx_make_error ctx code msg)) in
  (* Feature add-order. options.feature may be given as an ordered LIST of
     {name; active; ...opts} entries (list position = add order) or a
     {name => {opts}} map. Normalize a list to a map (so merge/validate/init
     are unchanged) and remember the explicit order. *)
  let fkeys = (Sdk_option.entry "feature").oe_keys in
  let explicit_order =
    match Sdk_option.walk opts fkeys with
    | List r ->
      let fmap = empty_map () in
      let order = List.filter_map (fun item ->
          match item, getp item "name" with
          | Map _, Str nm ->
            let fopts = clone item in
            ignore (delprop fopts (Str "name"));
            setp fmap nm fopts;
            Some nm
          | _ -> None) !r in
      Sdk_option.place opts fkeys fmap;
      order
    | _ -> [] in
  add_secrets cleanctx opts;
  (* Refused before validation: an option in its former form, set where it
     was, retired, or a credential no scheme reads. *)
  (match Sdk_option.refused_option opts with
   | Some r ->
     ignore (refuse r.Sdk_option.rf_code (sdkname ^ ": the " ^ r.Sdk_option.rf_at ^ " option "
                                          ^ r.Sdk_option.rf_text))
   | None -> ());
  (* Either switch puts the client in test mode; the mock transport is on
     unless the caller switched the feature off itself. *)
  let testkeys = String.split_on_char '.' (Sdk_option.feature_path "test" "active") in
  if is_true (read opts "test.active") && not (is_nullish (getp (getp config "feature") "test"))
     && (match Sdk_option.walk opts testkeys with Noval -> true | _ -> false) then
    Sdk_option.place opts testkeys (Bool true);
  (* The chosen scheme's auth options sit beneath the caller's, as the primary's do. *)
  let scheme = auth_scheme config options sdkname refuse in
  let cfgopts =
    match getp scheme "auth" with
    | Map _ as auth ->
      let out = clone cfgopts in
      Sdk_option.place out authkeys (empty_map ());
      List.iter (fun key ->
          let keys = (Sdk_option.entry ("auth." ^ key)).oe_keys in
          match getprop_raw auth key with
          | Noval -> Sdk_option.unplace out keys
          | v -> Sdk_option.place out keys (clone v)) scheme_auth_keys;
      out
    | _ -> cfgopts in
  (* No function the pipeline calls can be passed in options, so the utility
     map is kept in `custom`, where a test or project reads it. *)
  (match read opts "utility", ctx.c_utility with
   | (Map _ as custom_utils), Some u ->
     List.iter (fun k -> setp u.u_custom k (getp custom_utils k)) (keysof custom_utils)
   | _ -> ());
  (* Validation strips a function, so the caller's fetch is put back after it. *)
  let sys_fetch = read opts "system.fetch" in
  (* The config's options and each feature's defaults sit beneath the
     caller's: maps merge key by key, and anything else replaces, so a list
     is never merged by index. *)
  let layers = empty_map () in
  Sdk_option.place layers fkeys (feature_layer (getp config "feature") (Sdk_option.walk opts fkeys));
  let merged = overlay (overlay (clone cfgopts) layers) opts in
  Array.iter (fun e ->
      match e.oe_default with
      | Noval -> ()
      | d -> if e.oe_active && not (Sdk_option.is_set merged e.oe_keys) then
          Sdk_option.place merged e.oe_keys (clone d)) Sdk_option.entries;
  add_secrets cleanctx merged;
  let validated =
    try validate merged (given_optspec optspec merged)
    with Struct_error msg -> refuse "options_invalid" msg in
  let opts = match validated with Map _ as m -> m | _ -> empty_map () in
  (* There is no platform fetch to place as a default. *)
  if not (is_noval sys_fetch) then place_at opts "system.fetch" sys_fetch;
  let auth_off = read opts "auth.active" = Bool false in
  let testmode = is_true (read opts "test.active") || is_true (read opts "feature.test.active") in
  (if not testmode then
     match List.find_opt (fun e ->
         e.oe_required && (match Sdk_option.walk opts e.oe_keys with
             | Noval | Null | Str "" -> true
             | _ -> false)) (Array.to_list Sdk_option.entries) with
     | Some unset -> ignore (refuse "option_required" (sdkname ^ ": the " ^ unset.oe_path
                                                      ^ " option is required"))
     | None -> ());
  (* A server named by the caller gives the base URL, unless the caller gave
     one, and its own variables' defaults beneath the caller's. *)
  let server =
    match read options "server.name" with
    | Str wanted ->
      let name_of sv = match getp sv "name" with Str n -> n | _ -> "" in
      let declared =
        match getp config "servers" with
        | List r ->
          List.filter (fun sv -> match sv, getp sv "name" with
              | Map _, Str _ -> true
              | _ -> false) !r
        | _ -> [] in
      (match List.find_opt (fun sv -> name_of sv = wanted) declared with
       | None ->
         refuse "server_unknown"
           (sdkname ^ ": no server is named '" ^ wanted ^ "': the API declares "
            ^ (match declared with
                | [] -> "none"
                | _ -> String.concat ", " (List.map name_of declared)))
       | Some named ->
         (match read options "base" with
          | Str b when b <> "" -> ()
          | _ -> place_at opts "base" (getp named "url"));
         let defaults = match getp named "variables" with Map _ as m -> m | _ -> empty_map () in
         let vars = match read options "server.variable" with
           | Map _ as given -> overlay (clone defaults) given
           | _ -> clone defaults in
         place_at opts "server.variable" vars;
         vars)
    | _ -> (match read opts "server.variable" with Map _ as m -> m | _ -> empty_map ()) in
  (* Resolve a templated base URL (e.g. https://{tenant_id}.hanko.io).
     Every placeholder must resolve to a non-empty value: from the server
     variables. A placeholder that resolves to "" is a construction ERROR in
     live mode - the URL cannot work - but in test mode substitutes the
     deterministic value "test-<name>" so offline tests need no configuration.
     The SDK constructor has no error return, so a missing required variable
     RAISES: construction-time misconfiguration.

     Scanned by hand: a placeholder is `{` followed by [A-Za-z0-9_]+ and `}`;
     anything else is literal text, so a stray brace is left alone. *)
  (match read opts "base" with
   | Str base when String.contains base '{' ->
     let namechar c =
       (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
       || (c >= '0' && c <= '9') || c = '_' in
     let buf = Buffer.create (String.length base) in
     let n = String.length base in
     let i = ref 0 in
     while !i < n do
       if base.[!i] <> '{' then begin
         Buffer.add_char buf base.[!i];
         incr i
       end else begin
         let j = ref (!i + 1) in
         while !j < n && namechar base.[!j] do incr j done;
         if !j >= n || base.[!j] <> '}' || !j = !i + 1 then begin
           Buffer.add_char buf base.[!i];
           incr i
         end else begin
           let name = String.sub base (!i + 1) (!j - !i - 1) in
           let value = match getp server name with Str s -> s | _ -> "" in
           if value <> "" then Buffer.add_string buf value
           else if testmode then Buffer.add_string buf ("test-" ^ name)
           else
             refuse "server_var_required"
               (sdkname ^ ": the server variable '" ^ name ^ "' is required: the API "
                ^ "base URL is '" ^ base ^ "' — pass jo ["
                ^ passed (Sdk_option.path "server.variable") ("jo [(\"" ^ name ^ "\", Str \"...\")]")
                ^ "] in the SDK options");
           i := !j + 1
         end
       end
     done;
     place_at opts "base" (Str (Buffer.contents buf))
   | _ -> ());
  (* An active feature is one this SDK generates. The options are pure data,
     so no extend instance can carry another. *)
  let generated =
    match getp config "feature" with
    | Map _ as m -> List.sort compare (keysof m)
    | _ -> [] in
  let fmap = match Sdk_option.walk opts fkeys with Map _ as m -> m | _ -> empty_map () in
  (match List.find_opt (fun fname ->
       is_true (getp (getp fmap fname) "active") && not (List.mem fname generated))
       (keysof fmap) with
   | Some fname ->
     refuse "feature_unknown"
       (sdkname ^ ": no feature is named '" ^ fname ^ "': the SDK generates "
        ^ (match generated with [] -> "none" | _ -> String.concat ", " generated))
   | None -> ());
  (* Refused without the credential the scheme needs, unless auth is off, the
     client is in test mode, or the secrets or station feature supplies it later. *)
  let credential =
    match getp scheme "credential" with List _ as l -> l | _ -> getp config "credential" in
  let missing =
    match credential with
    | List r ->
      List.filter_map (fun c -> match c with
          | Str at ->
            (match Sdk_option.walk opts (String.split_on_char '.' at) with
             | Str v when v <> "" -> None
             | _ -> Some at)
          | _ -> None) !r
    | _ -> [] in
  (if missing <> [] && not auth_off && not testmode && not (secrets_active ctx opts) then
     refuse "auth_required"
       (sdkname ^ ": the API requires a credential: set the "
        ^ String.concat " and " missing ^ " option"
        ^ (if List.length missing > 1 then "s" else "")
        ^ ", or, for a client that calls only endpoints needing no credential, "
        ^ "set " ^ Sdk_option.path "auth.active" ^ " to false"));
  (* A signing scheme is refused outside test mode without the feature that
     signs, and where it needs a digest the signer does not carry. *)
  (match scheme with
   | Map _ ->
     let name = text_of scheme "name" in
     place_at opts "auth.scheme" (Str name);
     if text_of scheme "kind" = "hmac" && not testmode then begin
       if not (is_true (read opts "feature.hmac.active")) then
         refuse "hmac_inactive"
           (sdkname ^ ": the auth scheme '" ^ name ^ "' signs every request, and the hmac "
            ^ "feature that signs "
            ^ (if List.mem "hmac" generated
               then "is not active: set " ^ Sdk_option.feature_path "hmac" "active" ^ ", or"
               else "is not in this SDK:")
            ^ " choose another scheme with " ^ Sdk_option.path "auth.scheme");
       match uncarried_digest scheme with
       | Some digest -> refuse "hmac_digest" (digest_refusal sdkname name digest)
       | None -> ()
     end
   | _ -> ());
  (* Names an explicit list order leaves out follow it test-first, then
     sorted, so the outcome is deterministic and `test` is the base transport
     of a map. A feature this SDK generates is placed too where its switch
     sits outside the map. *)
  let feature_order =
    let listed = keysof fmap in
    let names = List.sort compare (List.filter (fun n -> not (List.mem n explicit_order))
        (listed @ List.filter (fun n ->
             not (List.mem n listed) && is_true (read opts ("feature." ^ n ^ ".active")))
             generated)) in
    let names =
      if List.mem "test" names then "test" :: List.filter (fun n -> n <> "test") names
      else names in
    let names =
      if List.mem "station" names then
        let rest = List.filter (fun n -> n <> "station") names in
        match rest with
        | "test" :: after -> "test" :: "station" :: after
        | _ -> "station" :: rest
      else names in
    explicit_order @ names in
  (* Beside the options, not in them: client_options hands them to callers. *)
  ctx.c_cleancfg <- cleancfg;
  (* Again over the merged result: the config's own defaults can carry one. *)
  clean_add_sensitive cleanctx (settings opts);
  (* Last, once the options are final: each is read here, once, by its path. *)
  ctx.c_optable <- Some (Sdk_option.make_option_table opts
                           ~featureorder:feature_order ~testmode
                           ~scheme:(match scheme with Map _ -> clone scheme | _ -> Noval)
                           ~allowmethod:(Sdk_option.allow_set (read opts "allow.method"))
                           ~allowop:(Sdk_option.allow_set (read opts "allow.op")));
  opts

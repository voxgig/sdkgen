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

(* Whether a feature starts: its switch may sit outside the feature map. *)
let starts (name : string) (dflt : value) (opts : value) (cfgopts : value) : bool =
  let keys = String.split_on_char '.' (Sdk_option.feature_path name "active") in
  match Sdk_option.walk opts keys with
  | Noval | Null ->
    (match Sdk_option.walk cfgopts keys with
     | Noval | Null -> is_true (getp dflt "active")
     | on -> is_true on)
  | on -> is_true on

(* Each feature's defaults the client starts from: those of a feature the
   caller names, and of one that starts without being named. *)
let feature_layer (cfgfeature : value) (opts : value) (cfgopts : value) (given : value) : value =
  let out = empty_map () in
  (match cfgfeature with
   | Map _ ->
     List.iter (fun name ->
         let dflt = getp (getp cfgfeature name) "options" in
         match dflt, getp given name with
         | Map _, Map _ -> setp out name dflt
         | Map _, (Noval | Null) when starts name dflt opts cfgopts -> setp out name dflt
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

(* The strings of a list a map holds at a key. *)
let ids_of (of_ : value) (key : string) : string list =
  match getp of_ key with
  | List r -> List.filter_map (fun v -> match v with Str s -> Some s | _ -> None) !r
  | _ -> []

(* Whether the caller's options, else the config's, give a record a value. *)
let valued (opts : value) (cfgopts : value) (id : string option) : bool =
  match id with
  | None -> false
  | Some one ->
    let v = match read opts one with Noval | Null -> read cfgopts one | v -> v in
    (match v with Str s -> s <> "" | _ -> false)

(* The caller's own variables, else the option's own default; never the base URL's. *)
let own_variables (options : value) : value =
  let e = Sdk_option.entry "server.variable" in
  match Sdk_option.walk options e.oe_keys with
  | Noval -> if e.oe_active then e.oe_default else Noval
  | own -> own

(* A scheme has what it sends with: every slot's credential, or for a kind
   that refreshes its token, the token or what refreshes it. *)
let scheme_met (scheme : value) (value : string option -> bool) : bool =
  let slot = getp scheme "slot" in
  let id key = match getp slot key with Str s -> Some s | _ -> None in
  match text_of scheme "kind" with
  | "client" -> value (id "token") || (value (id "id") && value (id "secret"))
  | "refresh" -> value (id "token") || value (id "refresh")
  | _ -> List.for_all (fun key -> value (id key)) (keysof slot)

(* A set by its name, its schemes' names joined by + in any order, else the
   set a declared scheme, or a kind only one scheme has, is sent alone in. *)
let named_set (sets : value list) (name : string) (sdkname : string)
    (refuse : string -> string -> value) : value =
  let key n = String.concat "+" (List.sort compare (String.split_on_char '+' n)) in
  match List.find_opt (fun set -> key name = key (text_of set "name")) sets with
  | Some found -> found
  | None ->
    let schemes = List.concat_map Sdk_option.schemes_of sets in
    let kinded = List.fold_left (fun acc s ->
        let n = text_of s "name" in
        if text_of s "kind" = name && not (List.mem n acc) then acc @ [n] else acc) [] schemes in
    let holding names = List.filter_map (fun set ->
        if List.exists (fun s -> List.mem (text_of s "name") names) (Sdk_option.schemes_of set)
        then Some (text_of set "name") else None) sets in
    let scheme =
      if List.exists (fun s -> text_of s "name" = name) schemes then Some name
      else match kinded with [one] -> Some one | _ -> None in
    match scheme with
    | Some sn ->
      (match List.find_opt (fun set -> match Sdk_option.schemes_of set with
           | [only] -> text_of only "name" = sn
           | _ -> false) sets with
       | Some alone -> alone
       | None ->
         let sending = holding [sn] in
         refuse "scheme_unknown"
           (sdkname ^ ": no set sends the auth scheme '" ^ sn ^ "' alone: name "
            ^ (if 1 = List.length sending then "the set " else "one of the sets ")
            ^ String.concat ", " (List.map (fun n -> "'" ^ n ^ "'") sending)))
    | None when 1 < List.length kinded ->
      refuse "scheme_ambiguous"
        (sdkname ^ ": the API declares " ^ string_of_int (List.length kinded) ^ " '" ^ name
         ^ "' schemes: name one of " ^ String.concat ", " (holding kinded))
    | None ->
      let names = List.filter (fun n -> n <> "") (List.map (fun set -> text_of set "name") sets) in
      refuse "scheme_unknown"
        (sdkname ^ ": no auth scheme is named '" ^ name ^ "': the API declares "
         ^ (if [] = names then "none" else String.concat ", " names))

(* The set the caller names, else the server in use's, else the first whose
   every credential has a value, else the first, with how it was chosen. *)
let auth_set (config : value) (given : value) (opts : value) (cfgopts : value)
    (sdkname : string) (refuse : string -> string -> value) : (value * string) option =
  match maps_of (getp config "sets") with
  | [] -> None
  | _ when read given "auth.active" = Bool false -> None
  | (first :: _) as sets ->
    let servers = maps_of (getp config "servers") in
    let server =
      match read given "server.name" with
      | Str named -> List.find_opt (fun s -> text_of s "name" = named) servers
      | _ ->
        (match read given "base", servers with
         | Str b, _ when b <> "" -> None
         | _, one :: _ -> Some one
         | _, [] -> None) in
    let name =
      match read given "auth.scheme", server with
      | Str n, _ when n <> "" -> n
      | _, Some s -> (match getp s "set" with Str n -> n | _ -> text_of s "scheme")
      | _ -> "" in
    if name <> "" then Some (named_set sets name sdkname refuse, "name")
    else
      match List.find_opt (fun set ->
          List.for_all (fun s -> scheme_met s (valued opts cfgopts)) (Sdk_option.schemes_of set)) sets with
      | Some met -> Some (met, "met")
      | None -> Some (first, "first")

(* The config's options with the primary's auth options replaced by a scheme's. *)
let scheme_auth (cfgopts : value) (auth : value) : value =
  let out = clone cfgopts in
  Sdk_option.place out (Sdk_option.entry "auth").oe_keys (empty_map ());
  List.iter (fun key ->
      let keys = (Sdk_option.entry ("auth." ^ key)).oe_keys in
      match getprop_raw auth key with
      | Noval -> Sdk_option.unplace out keys
      | v -> Sdk_option.place out keys (clone v)) scheme_auth_keys;
  out

(* The chosen set's exchange in the feature's options, where the model's hold
   the primary's. A key bound to an option of its own goes to that option. *)
let set_exchange (cfgfeature : value) (cfgopts : value) (set : value) : value * value =
  let scheme = List.find_opt (fun s -> match getp s "exchange" with
      | Map _ -> true
      | _ -> false) (Sdk_option.schemes_of set) in
  let secrets = getp cfgfeature "secrets" in
  match scheme, getp secrets "options" with
  | Some scheme, (Map _ as fopts) ->
    let x = getp scheme "exchange" in
    let block = Sdk_option.feature_path "secrets" "exchange" in
    let own = empty_map () in
    let placed = clone cfgopts in
    List.iter (fun key ->
        let at = match key, getp (getp scheme "slot") "scope" with
          | "scope", Str bound -> Sdk_option.path bound
          | _ -> Sdk_option.feature_path "secrets" ("exchange." ^ key) in
        if at = block ^ "." ^ key then setp own key (clone (getprop_raw x key))
        else Sdk_option.place placed (String.split_on_char '.' at) (clone (getprop_raw x key)))
      (keysof x);
    let options = empty_map () in
    List.iter (fun k -> setp options k (getprop_raw fopts k)) (keysof fopts);
    let was = match getp fopts "exchange" with Map _ as m -> clone m | _ -> empty_map () in
    setp options "exchange" (overlay was own);
    let declared = empty_map () in
    List.iter (fun k -> setp declared k (getprop_raw secrets k)) (keysof secrets);
    setp declared "options" options;
    let feature = empty_map () in
    List.iter (fun k -> setp feature k (getprop_raw cfgfeature k)) (keysof cfgfeature);
    setp feature "secrets" declared;
    (feature, placed)
  | _ -> (cfgfeature, cfgopts)

(* The secrets and station features supply the credential at the transport,
 * after the construction check and the auth step. *)
let secrets_active (ctx : ctx) (options : value) : bool =
  Sdk_option.secrets_active { ctx with c_optable = None; c_client = None; c_options = options }

(* Whether the constructor turns a feature on, asked before there is a table. *)
let feature_active (ctx : ctx) (options : value) (name : string) : bool =
  is_true (Sdk_option.feature_option
             { ctx with c_optable = None; c_client = None; c_options = options } name "active")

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
  (* The chosen set's auth options and exchange sit beneath the caller's, as
     the primary's do. A set of several schemes places each where the API
     declares it. *)
  let chosen = auth_set config options opts cfgopts sdkname refuse in
  let set = match chosen with Some (set, _) -> set | None -> Noval in
  let (cfgfeature, cfgopts) =
    match set with
    | Map _ ->
      let lone = match Sdk_option.schemes_of set with [only] -> Some only | _ -> None in
      let setname = text_of set "name" in
      if None = lone then begin
        List.iter (fun key ->
            match read options ("auth." ^ key) with
            | Noval | Null | Str "" -> ()
            | _ ->
              ignore (refuse "set_placement"
                        (sdkname ^ ": the auth set '" ^ setname ^ "' places each of its schemes where "
                         ^ "the API declares it, so it takes no " ^ Sdk_option.path ("auth." ^ key)
                         ^ " option"))) scheme_auth_keys;
        match Sdk_option.walk opts (String.split_on_char '.' (Sdk_option.feature_path "secrets" "name")) with
        | Str n when n <> "" && not (is_nullish (getp (getp config "feature") "secrets")) ->
          ignore (refuse "secrets_name"
                    (sdkname ^ ": the auth set '" ^ setname ^ "' asks the secrets feature for each of "
                     ^ "its credentials by its option's id, so it takes no "
                     ^ Sdk_option.feature_path "secrets" "name" ^ " option"))
        | _ -> ()
      end;
      let cfgopts = match lone with
        | None -> scheme_auth cfgopts (empty_map ())
        | Some one -> (match getp one "auth" with Map _ as auth -> scheme_auth cfgopts auth | _ -> cfgopts) in
      set_exchange (getp config "feature") cfgopts set
    | _ -> (getp config "feature", cfgopts) in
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
  Sdk_option.place layers fkeys (feature_layer cfgfeature opts cfgopts (Sdk_option.walk opts fkeys));
  let beneath = overlay (clone cfgopts) layers in
  (* A header of the caller's replaces the default of its name in any case. *)
  Sdk_prepare_headers.drop_headers (read beneath "headers")
    (List.map String.lowercase_ascii (keysof (read opts "headers")));
  let merged = overlay beneath opts in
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
  (* A feature's option is required only where that feature is active. *)
  (if not testmode then
     match List.find_opt (fun e ->
         e.oe_required && (match Sdk_option.walk opts e.oe_keys with
             | Noval | Null | Str "" -> true
             | _ -> false)
         && (match e.oe_feature with Some name -> feature_active ctx opts name | None -> true))
         (Array.to_list Sdk_option.entries) with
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
  (* Where the project requires its credential, a client is refused without
     the chosen set's, unless auth is off, the client is in test mode, or the
     secrets or station feature supplies it later. With none chosen, every set
     is named. *)
  let required = List.filter (fun each -> [] <> ids_of each "credential") (maps_of (getp config "sets")) in
  let credential = match set with
    | Map _ -> List.map Sdk_option.path (ids_of set "credential")
    | _ -> ids_of config "credential" in
  let missing = List.filter (fun at ->
      match Sdk_option.walk opts (String.split_on_char '.' at) with
      | Str v -> v = ""
      | _ -> true) credential in
  (if missing <> [] && not auth_off && not testmode && not (secrets_active ctx opts) then
     let first = match chosen with Some (_, "first") -> true | _ -> false in
     refuse "auth_required"
       (sdkname ^ ": the API requires a credential: "
        ^ (if first && 1 < List.length required then
             "set " ^ String.concat ", or " (List.map (fun each ->
                 String.concat " and " (List.map (fun id -> "`" ^ Sdk_option.path id ^ "`")
                                          (ids_of each "credential"))) required)
           else
             "set the " ^ String.concat " and " missing ^ " option"
             ^ (if List.length missing > 1 then "s" else ""))
        ^ ", or, for a client that calls only endpoints needing no credential, "
        ^ "set " ^ Sdk_option.path "auth.active" ^ " to false"));
  (* A signing scheme is refused outside test mode without the feature that
     signs, where the project requires its credential, and wherever it needs a
     digest the signer does not carry. *)
  (match set with
   | Map _ when not auth_off ->
     place_at opts "auth.scheme" (getp set "name");
     (match List.find_opt (fun s -> text_of s "kind" = "hmac") (Sdk_option.schemes_of set) with
      | Some signs when not testmode ->
        let name = text_of signs "name" in
        if [] <> ids_of set "credential" && not (is_true (read opts "feature.hmac.active")) then
          ignore (refuse "hmac_inactive"
                    (sdkname ^ ": the auth scheme '" ^ name ^ "' signs every request, and the hmac "
                     ^ "feature that signs "
                     ^ (if List.mem "hmac" generated
                        then "is not active: set " ^ Sdk_option.feature_path "hmac" "active" ^ ", or"
                        else "is not in this SDK:")
                     ^ " choose another scheme with " ^ Sdk_option.path "auth.scheme"));
        (match uncarried_digest signs with
         | Some digest -> ignore (refuse "hmac_digest" (digest_refusal sdkname name digest))
         | None -> ())
      | _ -> ())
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
                           ~set:(match set with Map _ when not auth_off -> clone set | _ -> Noval)
                           ~allowmethod:(Sdk_option.allow_set (read opts "allow.method"))
                           ~allowop:(Sdk_option.allow_set (read opts "allow.op"))
                           ~server:(jo [("base", Bool (valued options Noval (Some "base")));
                                        ("variable", clone (own_variables options))]));
  opts

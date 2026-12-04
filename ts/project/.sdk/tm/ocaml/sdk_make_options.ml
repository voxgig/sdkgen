(* ProjectName SDK utility: make_options *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers
open Sdk_clean

let plain_settings (settings : value) (name : string) : value =
  match settings with
  | Map _ ->
    let out = empty_map () in
    List.iter (fun k ->
        if k <> "entity" && not (name = "rbac" && k = "rules") then
          setp out k (getp settings k)) (keysof settings);
    out
  | v -> v

(* The options to scan for secrets. The feature map is keyed by feature
 * names, not field names, so it is scanned as a list: `secrets` must not
 * make every setting of that feature a secret. Entity blocks hold entity
 * settings and seeded records, never a credential, so none is scanned, and
 * nor are rbac's rules, keyed by entity and operation names. *)
let secret_scan (opts : value) (names : string list) : value =
  let out = empty_map () in
  List.iter (fun k ->
      if k <> "entity" && not (List.mem k names) then
        match k, getp opts k with
        | "feature", (Map _ as fm) ->
          setp out k (ja (List.map (fun f -> plain_settings (getp fm f) f) (keysof fm)))
        | "test", v -> setp out k (plain_settings v "")
        | _, v -> setp out k v) (keysof opts);
  out

(* The model's options for a feature sit beneath the caller's, key by key: a
   key the caller sets replaces the default whole, so a list is never merged. *)
let feature_defaults (opts : value) (cfgfeature : value) : unit =
  let given = getp opts "feature" in
  let absent v = match v with Noval | Null -> true | _ -> false in
  match cfgfeature with
  | Map _ when absent given || (match given with Map _ -> true | _ -> false) ->
    let out = empty_map () in
    (match given with Map _ -> List.iter (fun k -> setp out k (getp given k)) (keysof given) | _ -> ());
    List.iter (fun name ->
        let dflt = getp (getp cfgfeature name) "options" in
        let fopts = getp out name in
        let wanted = match dflt, fopts with
          | Map _, Map _ -> true
          | Map _, v when absent v -> (match getp dflt "active" with Bool b -> b | _ -> false)
          | _ -> false in
        if wanted then begin
          let merged = clone dflt in
          (match fopts with Map _ -> List.iter (fun k -> setp merged k (getp fopts k)) (keysof fopts) | _ -> ());
          setp out name merged
        end) (keysof cfgfeature);
    setp opts "feature" out
  | _ -> ()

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
  ^ ", which this SDK's language does not carry yet: choose another scheme with auth.scheme"

let text_of (v : value) (key : string) : string =
  match getp v key with Str s -> s | _ -> ""

let maps_of (v : value) : value list =
  match v with
  | List r -> List.filter (fun m -> match m with Map _ -> true | _ -> false) !r
  | _ -> []

(* The caller's scheme, else the named server's, else the default server's
   where the caller gave no base, else the primary. *)
let auth_scheme (config : value) (given : value) (suppressed : bool) (sdkname : string)
    (refuse : string -> string -> value) : value =
  match maps_of (getp config "schemes") with
  | [] -> Noval
  | _ when suppressed -> Noval
  | (primary :: _) as schemes ->
    let servers = maps_of (getp config "servers") in
    let server =
      match getp given "server" with
      | Str named -> List.find_opt (fun s -> text_of s "name" = named) servers
      | _ ->
        (match getp given "base", servers with
         | Str b, _ when b <> "" -> None
         | _, first :: _ -> Some first
         | _, [] -> None) in
    let name =
      match getpath_s given "auth.scheme", server with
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
      let place auth = match getp auth "in" with Str i when i <> "" -> i | _ -> "header" in
      let own = place (getp found "auth") in
      let first = place (getpath_s config "options.auth") in
      if text_of found "kind" <> "hmac" && own <> first then
        refuse "scheme_placement"
          (sdkname ^ ": the auth scheme '" ^ name ^ "' sends its credential in the " ^ own
           ^ ", and this client places one in the " ^ first)
      else found
    end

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
  let options = match ctx.c_options with Noval -> empty_map () | v -> v in
  (match getp options "utility" with
   | Map _ as custom_utils ->
     (match ctx.c_utility with
      | Some u -> List.iter (fun k -> setp u.u_custom k (getp custom_utils k)) (keysof custom_utils)
      | None -> ())
   | _ -> ());
  (* `auth: null` is the documented way to suppress auth outright. validate()
     treats a STORED null as "no value" (getprop returns the alt), so the
     optspec `auth` default would fire and turn the suppression into "use the
     default auth" - transmitting a credential the caller withheld. getprop_raw
     is the only reader that tells a stored Null from an absent key. Withhold
     the key across merge/validate, then restore the null below. *)
  let auth_suppressed =
    (match getprop_raw options "auth" with Null -> true | _ -> false) in
  let opts = match clone options with Map _ as m -> m | _ -> empty_map () in
  let () = if auth_suppressed then ignore (delprop opts (Str "auth")) in
  (* Feature add-order. options.feature may be given as an ordered LIST of
     {name; active; ...opts} entries (list position = add order) or a
     {name => {opts}} map. Normalize a list to a map (so merge/validate/init
     are unchanged) and remember the explicit order; a map defaults to
     test-first so the `test` mock transport is the base of the wrapper chain. *)
  let explicit_order =
    match getp opts "feature" with
    | List r ->
      let fmap = empty_map () in
      let order = List.filter_map (fun entry ->
          match entry with
          | Map _ ->
            (match getp entry "name" with
             | Str nm ->
               let fopts = clone entry in
               ignore (delprop fopts (Str "name"));
               setp fmap nm fopts;
               Some nm
             | _ -> None)
          | _ -> None) !r in
      setp opts "feature" fmap;
      Some order
    | _ -> None in
  let config = match ctx.c_config with Map _ as m -> m | _ -> empty_map () in
  let cfgopts = match to_map (getp config "options") with Map _ as m -> m | _ -> empty_map () in
  feature_defaults opts (getp config "feature");
  (* THE OPTION SPEC IS GENERATED, NOT WRITTEN HERE.

     Built from the model: main.kit.optspec for the standard options, plus one
     entry per feature this target carries, from that feature's own
     config.options / config.optspec. This file used to carry its own
     opt_spec_value - one of twenty hand-maintained copies of a schema nothing
     cross-checked - so add an option to the model instead and every ported
     target validates it.

     Parsed once and memoised by Sdk_schema: validate reads the spec and
     writes into the options, never into the spec. *)
  let optspec = Sdk_schema.opt_spec_value () in
  (* The secret registry exists BEFORE validation, fed from the raw input, so
     the constructor's own rejection of a mistyped credential is clean too. A
     shallow merge over the schema defaults: the clean block is flat. *)
  let cleanraw = empty_map () in
  List.iter (fun src -> match src with
      | Map _ -> List.iter (fun k -> setp cleanraw k (getp src k)) (keysof src)
      | _ -> ()) [getp optspec "clean"; getp cfgopts "clean"; getp opts "clean"];
  let cleancfg = make_clean_config cleanraw in
  let cleanctx = { ctx with c_cleancfg = cleancfg } in
  clean_add_sensitive cleanctx (secret_scan opts ["clean"]);
  List.iter (fun src -> List.iter (clean_add_util cleanctx) (splitvalues (getpath_s src "clean.values")))
    [cfgopts; opts];
  let sdkname =
    match getpath_s config "main.name" with Str s when s <> "" -> s | _ -> "SDK" in
  let refuse code msg =
    let msg = match clean_util cleanctx (Str msg) with Str s -> s | _ -> msg in
    raise (Sdk_error_exc (ctx_make_error ctx code msg)) in
  (* The chosen scheme's auth options sit beneath the caller's, as the primary's do. *)
  let scheme = auth_scheme config options auth_suppressed sdkname refuse in
  let cfgopts =
    match getp scheme "auth" with
    | Map _ as auth -> let c = clone cfgopts in setp c "auth" (clone auth); c
    | _ -> cfgopts in
  let sys_fetch = getpath_s opts "system.fetch" in
  (* Clone the config side: merge writes into the nested maps it takes. *)
  let merged = merge (ja [empty_map (); clone cfgopts; opts]) in
  let validated =
    try validate merged (given_optspec optspec merged)
    with Struct_error msg ->
      raise (Struct_error (match clean_util cleanctx (Str msg) with Str s -> s | _ -> msg)) in
  let opts = match validated with Map _ as m -> m | _ -> empty_map () in
  (* Restore the suppression the optspec default would otherwise erase. *)
  let () = if auth_suppressed then setp opts "auth" Null in
  let is_true v = match v with Bool b -> b | _ -> false in
  let testmode =
    is_true (getpath_s opts "test.active")
    || is_true (getpath_s opts "feature.test.active") in
  (* A server named by the caller gives the base URL, unless the caller gave
     one, and its own variables' defaults. *)
  let server =
    match getp options "server" with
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
         (match getp options "base" with
          | Str b when b <> "" -> ()
          | _ -> setp opts "base" (getp named "url"));
         (match getp named "variables" with Map _ as m -> m | _ -> empty_map ()))
    | _ -> (match getp opts "server" with Map _ as m -> m | _ -> empty_map ()) in
  (* Resolve a templated base URL (e.g. https://{tenant_id}.hanko.io).
     Every placeholder must resolve to a non-empty value: from the server
     variables. A placeholder that resolves to "" is a construction ERROR in
     live mode - the URL cannot work - but in test mode substitutes the
     deterministic value "test-<name>" so offline tests need no configuration.
     The SDK constructor has no error return, so a missing required variable
     RAISES: construction-time misconfiguration.

     Scanned by hand: a placeholder is `{` followed by [A-Za-z0-9_]+ and `}`;
     anything else is literal text, so a stray brace is left alone. *)
  (match getp opts "base" with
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
             raise (Sdk_error_exc (ctx_make_error ctx "server_var_required"
               (sdkname ^ ": the server variable '" ^ name ^ "' is required: the API "
                ^ "base URL is '" ^ base ^ "' - pass ~server:[(\"" ^ name
                ^ "\", \"...\")] in the SDK options")));
           i := !j + 1
         end
       end
     done;
     setp opts "base" (Str (Buffer.contents buf))
   | _ -> ());
  (* An active feature is one this SDK generates. The options are pure data,
     so no extend instance can carry another. *)
  let generated =
    match getp config "feature" with
    | Map _ as m -> List.sort compare (keysof m)
    | _ -> [] in
  (match getp opts "feature" with
   | Map _ as fmap ->
     (match List.find_opt (fun fname ->
          is_true (getp (getp fmap fname) "active") && not (List.mem fname generated))
          (List.sort compare (keysof fmap)) with
      | Some fname ->
        refuse "feature_unknown"
          (sdkname ^ ": no feature is named '" ^ fname ^ "': the SDK generates "
           ^ (match generated with [] -> "none" | _ -> String.concat ", " generated))
      | None -> ())
   | _ -> ());
  (* Refused without the credential the scheme needs, unless auth is off, the
     client is in test mode, or the secrets feature supplies it later. *)
  let credential =
    match getp scheme "credential" with List _ as l -> l | _ -> getp config "credential" in
  let missing =
    match credential with
    | List r ->
      List.filter_map (fun c -> match c with
          | Str name ->
            (match getp opts name with Str v when v <> "" -> None | _ -> Some name)
          | _ -> None) !r
    | _ -> [] in
  (if missing <> [] && not auth_suppressed && not testmode
      && not (is_true (getpath_s opts "feature.secrets.active")) then
     refuse "auth_required"
       (sdkname ^ ": the API requires a credential: set the "
        ^ String.concat " and " missing ^ " option"
        ^ (if List.length missing > 1 then "s" else "")
        ^ ", or, for a client that calls only endpoints needing no credential, "
        ^ "pass (\"auth\", Null)"));
  (* A signing scheme is refused outside test mode without the feature that
     signs, and where it needs a digest the signer does not carry. *)
  (match scheme with
   | Map _ ->
     let name = text_of scheme "name" in
     (match getp opts "auth" with Map _ as a -> setp a "scheme" (Str name) | _ -> ());
     if text_of scheme "kind" = "hmac" && not testmode then begin
       if not (is_true (getpath_s opts "feature.hmac.active")) then
         refuse "hmac_inactive"
           (sdkname ^ ": the auth scheme '" ^ name ^ "' signs every request, and the hmac "
            ^ "feature that signs "
            ^ (match getpath_s config "feature.hmac" with
                | Map _ -> "is not active: set feature.hmac.active, or"
                | _ -> "is not in this SDK:")
            ^ " choose another scheme with auth.scheme");
       match uncarried_digest scheme with
       | Some digest -> refuse "hmac_digest" (digest_refusal sdkname name digest)
       | None -> ()
     end
   | _ -> ());
  (if not (is_noval sys_fetch) then
     match getp opts "system" with
     | Map _ as sys -> setp sys "fetch" sys_fetch
     | _ -> setp opts "system" (jo [("fetch", sys_fetch)]));
  (* Resolve the feature add-order: an explicit list order (above) wins, and
     the names it leaves out follow it test-first, then sorted, so the outcome
     is deterministic and `test` is the base transport of a map. *)
  let feature_order =
    let given = match explicit_order with Some ord -> ord | None -> [] in
    let fmap = match getp opts "feature" with Map _ as m -> m | _ -> empty_map () in
    let names = List.filter (fun n -> not (List.mem n given)) (keysof fmap) in
    given @ (if List.mem "test" names
             then "test" :: List.filter (fun n -> n <> "test") names
             else names) in
  let derived = jo [("featureorder", ja (List.map (fun s -> Str s) feature_order));
                    ("testmode", Bool testmode)] in
  (match scheme with Map _ -> setp derived "scheme" (clone scheme) | _ -> ());
  setp opts "__derived__" derived;
  (* Beside the options, not in them: options_map hands them to callers. *)
  ctx.c_cleancfg <- cleancfg;
  (* Again over the merged result: the config's own defaults can carry one. *)
  clean_add_sensitive cleanctx (secret_scan opts ["clean"; "__derived__"]);
  opts

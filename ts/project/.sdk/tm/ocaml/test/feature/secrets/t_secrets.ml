(* Behavioural tests for the secrets feature (vendored @voxgig/sekreto).
 *
 * The contract under test: the credential OPTION, the one the client's
 * scheme binds, keeps its meaning and always wins, because the feature seats
 * it FIRST in the provider chain (a store named `options`) -
 * explicit-beats-lookup falls out of sekreto's first-hit rule rather than
 * from special-case logic. With the feature inactive nothing changes at all.
 * With it active and the option unset, the chain supplies the credential
 * instead.
 *
 * THE SHAPE OF EVERY FAIL-CLOSED CASE HERE, and why. A test that passes
 * whether or not the thing it names is present is worthless, so:
 *   - the client is LIVE (Sdk_client.make), so `options.system.fetch` really
 *     is the transport and the feature's wrapper sits above it - never the
 *     test-mode mock, which replaces the fetcher and hides the seam;
 *   - every assertion reads what the RECORDER received, never the options
 *     map, which this feature never writes: the credential where the
 *     scheme places it, whether the feature placed it or, where it is
 *     inactive or missed, the generated prepare_auth;
 *   - a refusal must carry the PROVIDER'S OWN message (sekreto's wording),
 *     not any error;
 *   - beside every refusal is a CONTROL leg: the same construction with a
 *     working provider reaches the same recorder exactly once - so a zero
 *     on the refused leg means REFUSED, not UNWIRED.
 * Delete the gate in feature/secrets_feature.ml and these go RED.
 *
 * This file lives in the test/feature/ container on purpose: `target add`
 * trims it, along with the feature source and the vendored trees, for a
 * project whose model does not select `secrets`; feature/secrets/feature.mk lists it, so
 * it is linked into run_sdk_test whenever the feature is. It prints
 * `feature.secrets: ran N check(s)` from EXECUTIONS, which the generator's
 * own lane requires - a suite trimmed to nothing cannot pass by exiting
 * zero. *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers
open Testutil

(* Read from the config, never from a probe: an SDK whose config declares no
 * auth places no credential, and these tests assert on the one it places. *)
let places_credential =
  match getp (at_home (getp (Sdk_config.make_config ()) "options")) "auth" with Map _ -> true | _ -> false

let () =
  if not places_credential then
    print_endline "SKIP secrets: this SDK's config declares no auth, so it places no credential"

(* Where the API's scheme signs, each client is pinned to one placing a key. *)
let keyless = match keyed (empty_map ()) with None -> true | Some _ -> false

let () = if places_credential && keyless then print_endline ("SKIP secrets: " ^ unkeyed)

let keyed_or (opts : value) : value = match keyed opts with Some o -> o | None -> opts

(* The scheme these clients send by, and the option its credential slot binds:
 * the name the provider chain is asked for. *)
let cred_scheme : value Lazy.t = lazy (scheme_of (keyed_or (empty_map ())))

let cred_id () : string =
  match Sdk_option.slot_id (Lazy.force cred_scheme) with Some id -> id | None -> ""

(* Where an env or memory store holds a secret: `key.id` as `KEY_ID`. *)
let env_key (name : string) : string =
  String.uppercase_ascii (String.map (fun c -> if '.' = c then '_' else c) name)

(* Top-level options with the credential at the option the scheme binds, and
 * a Basic password where the scheme takes one. *)
let with_cred ?key ?pass (sdkopts : (string * value) list) : (string * value) list =
  match bound ?key ?pass (keyed_or (jo sdkopts)) with
  | Map m -> m.entries
  | _ -> sdkopts

(* Executed-case count, for the line the lane reads. *)
let ran = ref 0
let test (name : string) (f : unit -> unit) : unit =
  if places_credential then begin
    if not keyless then begin
      incr ran;
      Testutil.test ("secrets." ^ name) f
    end
  end

(* A test that calls an operation. The harness has no skip of its own, so
 * where this SDK declares none it prints why. *)
let calling (name : string) (f : unit -> unit) : unit =
  match askable () with
  | [] when places_credential && not keyless -> Printf.printf "SKIP secrets.%s: %s\n" name uncalled
  | _ -> test name f

let envprefix = "PROJECTENV_TEST_SECRETS_"

(* The DEFAULT client's options, where the generator sets them. *)
let default_options () : value =
  at_home (client_options (Sdk_client.test_with Noval (at_path (keyed_or (empty_map ())))))

(* Where the credential travels, as the scheme these clients send by places
 * it, and under the DEFAULT client's auth.name, a header's lower-cased. *)
let credin : string =
  match getpath_s (Lazy.force cred_scheme) "auth.in" with
  | Str s when s <> "" -> s
  | _ -> "header"

let credname : string =
  match getpath_s (default_options ()) "auth.name" with
  | Str s when s <> "" -> if "header" = credin then String.lowercase_ascii s else s
  | _ -> "authorization"

let owned : value = scheme_at credin credname

let found (url : string) (headers : value) (scheme : value) : value =
  match found_at url (header_pairs headers) scheme with Some v -> Str v | None -> Noval

(* The credential a request carries where the scheme places it, or Noval. *)
let placed (url : string) (headers : value) : value = found url headers owned

(* ---------------------------------------------------------------------- *)
(* the recorder: a system.fetch that remembers what reached it            *)
(* ---------------------------------------------------------------------- *)

let ok200 (data : value) : value =
  jo [("status", Num 200.); ("statusText", Str "OK"); ("headers", empty_map ());
      ("body", Str "not-used"); ("json", json_thunk data)]

let status_res (status : int) (data : value) : value =
  jo [("status", vint_of status); ("statusText", Str (if status < 400 then "OK" else "ERR"));
      ("headers", empty_map ()); ("body", Str "not-used"); ("json", json_thunk data)]

type recorder = {
  calls : value list ref;
  (* (call number, url, fetchdef) -> the transport-shaped response *)
  mutable reply : (int -> string -> value -> value) option;
  (* How the token endpoint's URL ends. *)
  mutable tokenpath : string;
}

let is_token ?(path = "/auth/token") (url : string) : bool =
  let lu = String.length url and ls = String.length path in
  lu >= ls && String.sub url (lu - ls) ls = path

let recorder () : recorder * value =
  let r = { calls = ref []; reply = None; tokenpath = "/auth/token" } in
  let fetch = Func (fun _ args _ _ ->
      let (url, fd) = match args with
        | List l -> (match !l with
            | Str u :: fd :: _ -> (u, fd)
            | Str u :: [] -> (u, Noval)
            | _ -> ("", Noval))
        | _ -> ("", Noval) in
      r.calls := !(r.calls) @ [jo [("url", Str url); ("fetchdef", fd);
                                   ("auth", placed url (getp fd "headers"));
                                   ("headers", clone (getp fd "headers"))]];
      match r.reply with
      | Some f -> f (List.length !(r.calls)) url fd
      | None -> ok200 (jo [("id", Str "r01")])) in
  (r, fetch)

(* The API calls (not the token endpoint) the recorder saw, in order. *)
let api_calls (r : recorder) : value list =
  List.filter (fun c -> not (is_token ~path:r.tokenpath (match getp c "url" with Str u -> u | _ -> "")))
    !(r.calls)

let token_calls (r : recorder) : value list =
  List.filter (fun c -> is_token ~path:r.tokenpath (match getp c "url" with Str u -> u | _ -> "")) !(r.calls)

let split_at (sep : char) (s : string) : string * string =
  match String.index_opt s sep with
  | Some i -> (String.sub s 0 i, String.sub s (i + 1) (String.length s - i - 1))
  | None -> (s, "")

(* The path of a URL, without its query. *)
let url_path (url : string) : string =
  let rest = match String.index_opt url ':' with
    | Some i when i + 2 < String.length url && String.sub url (i + 1) 2 = "//" ->
      let after = String.sub url (i + 3) (String.length url - i - 3) in
      (match String.index_opt after '/' with
       | Some j -> String.sub after j (String.length after - j)
       | None -> "/")
    | _ -> url in
  fst (split_at '?' rest)

let exchange_path (exchange : value) : string =
  match getp exchange "url" with Str url -> url_path url | _ -> "/auth/token"

(* The exchange the set these options meet declares, from the first of its
 * schemes that declares one; Noval where none does. *)
let declared_exchange (sdkopts : (string * value) list) : value =
  let meets = jo (("base", Str "http://secrets.test/api") :: List.map (fun (k, v) -> (k, clone v)) sdkopts) in
  match List.find_opt (fun s -> match getp s "exchange" with Map _ -> true | _ -> false)
          (schemes_of (set_of meets)) with
  | Some s -> getp s "exchange"
  | None -> Noval

(* A value as a form body writes it, by the rules URLSearchParams follows. *)
let form (text : string) : string =
  let out = Buffer.create (String.length text) in
  String.iter (fun c ->
      match c with
      | '0' .. '9' | 'A' .. 'Z' | 'a' .. 'z' | '*' | '-' | '.' | '_' -> Buffer.add_char out c
      | ' ' -> Buffer.add_char out '+'
      | c -> Buffer.add_string out (Printf.sprintf "%%%02X" (Char.code c)))
    text;
  Buffer.contents out

(* The credential the i-th API call carried, read as it left, or Noval. *)
let auth_of (r : recorder) (i : int) : value =
  match List.nth_opt (api_calls r) i with
  | Some c -> getp c "auth"
  | None -> Noval

(* The value prepare_auth writes for a token, in the form the DEFAULT
 * client's scheme gives: under Basic the token is the user half of the
 * encoded pair, and a prefix is space-joined. The query and the cookie take
 * the key as it is. *)
let credential ?(secret = "") (token : string) : string =
  let opts = default_options () in
  let value =
    if "header" = credin && getp (Lazy.force cred_scheme) "kind" = Str "basic"
    then base64_encode (token ^ ":" ^ secret) else token in
  match getpath_s opts "auth.prefix" with
  | Str p when p <> "" && "header" = credin -> p ^ " " ^ value
  | _ -> value

let credential_is ?(secret = "") (header : value) (token : string) : bool =
  match header with
  | Str s -> s = credential ~secret token
  | _ -> false

let absent (header : value) : bool = is_nullish header

(* ---------------------------------------------------------------------- *)
(* clients and paths                                                      *)
(* ---------------------------------------------------------------------- *)

(* A LIVE client with the secrets feature active and the recorder as its
 * transport. `sdkopts` are extra top-level options (a credential, auth...). *)
let live ?(sdkopts : (string * value) list = []) ?(base = "http://secrets.test/api")
    (fetch : value) (fopts : (string * value) list) : sdk_client =
  Sdk_client.make (at_path (keyed_or (jo ([
      ("base", Str base);
      ("system", jo [("fetch", fetch)]);
      ("feature", jo [("secrets", jo (("active", Bool true) :: fopts))]);
    ] @ sdkopts))))

(* The feature switched off, whatever the project's model says. *)
let off () : string * value =
  ("feature", jo [("secrets", jo [("active", Bool false)])])

(* The same construction with the feature declared INACTIVE. *)
let inactive ?(sdkopts : (string * value) list = []) (fetch : value) : sdk_client =
  Sdk_client.make (at_path (keyed_or (jo ([
      ("base", Str "http://secrets.test/api");
      ("system", jo [("fetch", fetch)]);
      off ();
    ] @ sdkopts))))

let direct ?(path = "/thing") (client : sdk_client) : value =
  Sdk_client.direct client (jo [("path", Str path); ("method", Str "GET")])

let graphql (client : sdk_client) : value =
  Sdk_client.graphql client "{ thing { id } }" Noval Noval

let res_ok (res : value) : bool = getp res "ok" = Bool true

let res_err (res : value) : string =
  match getp res "err" with
  | Str s -> s
  | Map _ as m -> (match getp m "message" with Str s -> s | _ -> stringify m)
  | _ -> ""

let contains (hay : string) (needle : string) : bool =
  let lh = String.length hay and ln = String.length needle in
  let rec go i = i + ln <= lh && (String.sub hay i ln = needle || go (i + 1)) in
  ln = 0 || go 0

(* THE ENTITY PIPELINE, through the operations this SDK declares. This file
 * is a template and knows no project's entity names, so the calls are read
 * from the generated config. They are run until one reaches the recorder or
 * the chain refuses one; a call may fail BEFORE the transport, which is why
 * several may need driving. *)
let drive_entity (client : sdk_client) (r : recorder) : (unit, string) Stdlib.result =
  let before = List.length (api_calls r) in
  let rec go last = function
    | [] -> failwith ("no entity operation reached the transport - nothing to assert on: " ^ last)
    | call :: rest ->
      (match call () with
       | () -> if before < List.length (api_calls r) then Ok () else go last rest
       | exception Sdk_error_exc e ->
         (* A route the call cannot fill fails before the chain is consulted:
          * keep going. Anything else is the answer. *)
         if List.mem e.err_code
              ["unsupported_op"; "url_param_missing"; "point_no_match"; "point_action_required"]
         then go e.err_msg rest
         else Error e.err_msg
       | exception e -> Error (Printexc.to_string e))
  in
  go "" (Testutil.calls client)

(* Custom (Func) providers: asked a record's name, answer a string, a miss
 * (Null) or raise. They answer the credential's own record and miss every
 * other; `asked` counts the lookups of that record. *)
let custom (answer : int -> value) : value * int ref =
  let asked = ref 0 in
  let fn = vfunc1 (fun name ->
      if name = Str (cred_id ()) then (incr asked; answer !asked) else Null) in
  (fn, asked)

let working (v : string) : value = fst (custom (fun _ -> Str v))

let broken (message : string) : value =
  vfunc1 (fun _ -> Secret.fail message)

let memory ?(name = "options2") (values : (string * value) list) : value =
  jo [("kind", Str "memory"); ("name", Str name); ("values", jo values)]

(* ---------------------------------------------------------------------- *)
(* inactive                                                               *)
(* ---------------------------------------------------------------------- *)

let () =
  test "inactive.the_credential_option_behaves_as_before" (fun () ->
      let (r, fetch) = recorder () in
      let client = inactive ~sdkopts:(with_cred ~key:"OPTKEY01" ~pass:"PASS01" []) fetch in
      check "ok" (res_ok (direct client));
      check_int "one call" (List.length (api_calls r)) 1;
      (* THE FEATURE IS INACTIVE HERE, so what reaches the wire is exactly
         what the generated prepare_auth placed - in the bag this API's
         scheme names, which for an apiKey-in-query SDK is the query string
         and not a header. *)
      check "carries OPTKEY01" (credential_is ~secret:"PASS01" (auth_of r 0) "OPTKEY01"));

  (* prepare returns the fetchdef the transport would receive, in test mode,
   * which a project requiring its credential exempts. *)
  test "inactive.no_credential_option_no_credential" (fun () ->
      let fd = Sdk_client.prepare (Sdk_client.test_with Noval (at_path (keyed_or (jo [off ()]))))
          (jo [("path", Str "/")]) in
      check "no header"
        (absent (placed (match getp fd "url" with Str u -> u | _ -> "") (getp fd "headers"))));

  (* ---------------------------------------------------------------------- *)
  (* the chain                                                              *)
  (* ---------------------------------------------------------------------- *)

  Unix.putenv (envprefix ^ env_key (cred_id ())) "ENVKEY01";

  test "chain.the_credential_option_still_wins" (fun () ->
      let (r, fetch) = recorder () in
      let client = live ~sdkopts:(with_cred ~key:"OPTKEY01" []) fetch
          [("providers", ja [jo [("kind", Str "env"); ("prefix", Str envprefix)]])] in
      check "ok" (res_ok (direct client));
      check "carries OPTKEY01, not ENVKEY01" (credential_is (auth_of r 0) "OPTKEY01"));

  test "chain.an_omitted_credential_option_defers_to_the_chain" (fun () ->
      let (r, fetch) = recorder () in
      let client = live fetch
          [("providers", ja [jo [("kind", Str "env"); ("prefix", Str envprefix)]])] in
      check "ok" (res_ok (direct client));
      check "carries ENVKEY01" (credential_is (auth_of r 0) "ENVKEY01"));

  test "chain.an_explicitly_empty_credential_option_defers_to_the_chain" (fun () ->
      let (r, fetch) = recorder () in
      let client = live ~sdkopts:(with_cred ~key:"" []) fetch
          [("providers", ja [jo [("kind", Str "env"); ("prefix", Str envprefix)]])] in
      check "ok" (res_ok (direct client));
      check "carries ENVKEY01" (credential_is (auth_of r 0) "ENVKEY01"));

  test "chain.custom_provider_accepted_verbatim" (fun () ->
      let (r, fetch) = recorder () in
      let names = ref [] in
      let fn = vfunc1 (fun name ->
          names := !names @ [name];
          if name = Str (cred_id ()) then Str "CUSTOM01" else Null) in
      let client = live fetch [("providers", ja [fn])] in
      check "ok" (res_ok (direct client));
      check "carries CUSTOM01" (credential_is (auth_of r 0) "CUSTOM01");
      check "asked for each record of the scheme by its id"
        (!names = List.map (fun id -> Str id) (Sdk_option.slot_ids (Lazy.force cred_scheme))));

  test "chain.custom_provider_asked_for_the_configured_name" (fun () ->
      let (r, fetch) = recorder () in
      let names = ref [] in
      let fn = vfunc1 (fun name ->
          names := !names @ [name];
          if name = Str "api.token" then Str "CUSTOM02" else Null) in
      let client = live fetch [("providers", ja [fn]); ("name", Str "api.token")] in
      check "ok" (res_ok (direct client));
      check "carries CUSTOM02" (credential_is (auth_of r 0) "CUSTOM02");
      (* The name renames the credential's record alone; any other is asked by its id. *)
      check "asked api.token"
        (!names = Str "api.token" :: List.filter_map (fun id ->
             if id = cred_id () then None else Some (Str id))
             (Sdk_option.slot_ids (Lazy.force cred_scheme))));

  test "chain.miss_everywhere_leaves_the_header_off" (fun () ->
      let (r, fetch) = recorder () in
      let (fn, asked) = custom (fun _ -> Null) in
      let client = live fetch [("providers", ja [fn])] in
      check "ok" (res_ok (direct client));
      check_int "one call" (List.length (api_calls r)) 1;
      (* NOTHING resolved, so the feature wrote nothing and the placed bag -
         whichever this API's scheme names - is what must be empty. *)
      check "no header" (absent (auth_of r 0));
      check_int "the chain was asked" !asked 1);

  test "chain.miss_falls_through_to_the_next_provider" (fun () ->
      let (r, fetch) = recorder () in
      let (fn, _) = custom (fun _ -> Null) in
      let client = live fetch [("providers", ja [fn; memory [(env_key (cred_id ()), Str "MEM01")]])] in
      check "ok" (res_ok (direct client));
      check "carries MEM01" (credential_is (auth_of r 0) "MEM01"));

  (* ---------------------------------------------------------------------- *)
  (* fail closed: a provider ERROR never degrades into an unauthenticated  *)
  (* request, on every wire path                                           *)
  (* ---------------------------------------------------------------------- *)

  test "error.direct_is_refused_with_the_providers_message" (fun () ->
      let (r, fetch) = recorder () in
      let client = live fetch [("providers", ja [broken "vault unreachable"])] in
      let res = direct client in
      check "refused" (not (res_ok res));
      check ("carries the provider's own message: " ^ res_err res)
        (contains (res_err res) "vault unreachable");
      check_int "nothing reached the wire" (List.length (api_calls r)) 0;
      (* CONTROL *)
      let (r2, fetch2) = recorder () in
      let ok = live fetch2 [("providers", ja [working "CUSTOM01"])] in
      check "control: the working chain succeeds" (res_ok (direct ok));
      check_int "control: reached the wire once" (List.length (api_calls r2)) 1;
      check "control: with the credential" (credential_is (auth_of r2 0) "CUSTOM01"));

  test "error.graphql_is_refused_with_the_providers_message" (fun () ->
      let (r, fetch) = recorder () in
      let client = live fetch [("providers", ja [broken "vault unreachable"])] in
      let res = graphql client in
      check "refused" (not (res_ok res));
      check ("carries the provider's own message: " ^ res_err res)
        (contains (res_err res) "vault unreachable");
      check_int "graphql sent nothing" (List.length (api_calls r)) 0;
      let (r2, fetch2) = recorder () in
      let ok = live fetch2 [("providers", ja [working "CUSTOM01"])] in
      check "control: graphql with a working chain succeeds" (res_ok (graphql ok));
      check_int "control: graphql reached the wire once" (List.length (api_calls r2)) 1;
      check "control: graphql carried the credential" (credential_is (auth_of r2 0) "CUSTOM01"));

  calling "error.entity_op_is_refused_with_the_providers_message" (fun () ->
      let (r, fetch) = recorder () in
      let client = live fetch [("providers", ja [broken "vault unreachable"])] in
      (match drive_entity client r with
       | Ok () -> failwith "entity: the op succeeded through a broken chain"
       | Error msg ->
         check ("entity: carries the provider's own message: " ^ msg)
           (contains msg "vault unreachable"));
      check_int "entity: nothing reached the transport" (List.length (api_calls r)) 0;
      let (r2, fetch2) = recorder () in
      let ok = live fetch2 [("providers", ja [working "CUSTOM01"])] in
      (match drive_entity ok r2 with
       | Ok () -> ()
       | Error msg -> failwith ("control: the entity op failed: " ^ msg));
      check_int "control: the entity op reached the transport once" (List.length (api_calls r2)) 1;
      check "control: the entity op carried the credential" (credential_is (auth_of r2 0) "CUSTOM01"));

  test "error.fails_even_though_a_later_provider_has_the_secret" (fun () ->
      let (r, fetch) = recorder () in
      let client = live fetch
          [("providers", ja [broken "vault unreachable"; memory [(env_key (cred_id ()), Str "MEM01")]])] in
      let res = direct client in
      check "refused" (not (res_ok res));
      check "the provider's message" (contains (res_err res) "vault unreachable");
      check_int "nothing reached the wire" (List.length (api_calls r)) 0);

  test "error.a_broken_store_does_not_poison_the_client" (fun () ->
      let (r, fetch) = recorder () in
      let (fn, _) = custom (fun n -> if n = 1 then Secret.fail "vault unreachable" else Str "LATE01") in
      let client = live fetch [("providers", ja [fn])] in
      check "first op refused" (not (res_ok (direct client)));
      check_int "nothing sent" (List.length (api_calls r)) 0;
      check "second op succeeds" (res_ok (direct client));
      check_int "one call" (List.length (api_calls r)) 1;
      check "carries LATE01" (credential_is (auth_of r 0) "LATE01"));

  test "error.a_builtin_that_cannot_read_is_an_error_not_a_miss" (fun () ->
      (* dotenv pointed at a DIRECTORY: sekreto's own wording, from the
       * vendored built-in, and nothing on the wire. *)
      let (r, fetch) = recorder () in
      let dir = Filename.get_temp_dir_name () in
      let client = live fetch
          [("providers", ja [jo [("kind", Str "dotenv"); ("file", Str dir)];
                            memory [(env_key (cred_id ()), Str "MEM01")]])] in
      let res = direct client in
      check "refused" (not (res_ok res));
      check ("sekreto's message: " ^ res_err res)
        (contains (res_err res) "sekreto: dotenv provider cannot read");
      check_int "nothing reached the wire" (List.length (api_calls r)) 0);

  (* ---------------------------------------------------------------------- *)
  (* the init-failure gate: a chain that cannot be built refuses every     *)
  (* request; a malformed entry is refused, never dropped                  *)
  (* ---------------------------------------------------------------------- *)

  test "gate.a_bare_kind_name_is_refused_not_dropped" (fun () ->
      let (r, fetch) = recorder () in
      let client = live fetch
          [("providers", ja [Str "hashicorp"; memory [(env_key (cred_id ()), Str "MEM01")]])] in
      let res = direct client in
      check "refused" (not (res_ok res));
      check ("sekreto's wording: " ^ res_err res)
        (contains (res_err res) "sekreto: not a provider or a provider spec"
         && contains (res_err res) "hashicorp");
      check_int "nothing reached the wire" (List.length (api_calls r)) 0);

  test "gate.a_number_is_refused_not_dropped" (fun () ->
      let (r, fetch) = recorder () in
      let client = live fetch [("providers", ja [Num 42.; memory [(env_key (cred_id ()), Str "MEM01")]])] in
      let res = direct client in
      check "refused" (not (res_ok res));
      check "sekreto's wording" (contains (res_err res) "not a provider or a provider spec");
      check_int "nothing reached the wire" (List.length (api_calls r)) 0);

  test "gate.a_null_hole_does_not_shorten_the_chain" (fun () ->
      let (r, fetch) = recorder () in
      let client = live fetch [("providers", ja [Null; memory [(env_key (cred_id ()), Str "MEM01")]])] in
      let res = direct client in
      check "refused" (not (res_ok res));
      check "sekreto's wording" (contains (res_err res) "not a provider or a provider spec");
      check_int "nothing reached the wire" (List.length (api_calls r)) 0);

  test "gate.an_unknown_kind_is_refused_with_sekretos_message" (fun () ->
      let (r, fetch) = recorder () in
      let client = live fetch [("providers", ja [jo [("kind", Str "nosuchkind")]])] in
      let res = direct client in
      check "refused" (not (res_ok res));
      check ("sekreto's message: " ^ res_err res)
        (contains (res_err res) "sekreto: unknown provider kind: nosuchkind");
      check_int "nothing reached the wire" (List.length (api_calls r)) 0);

  test "gate.an_invalid_secret_name_is_refused_not_skipped" (fun () ->
      let (r, fetch) = recorder () in
      let client = live ~sdkopts:(with_cred ~key:"OPTKEY01" []) fetch
          [("providers", ja [working "CUSTOM01"]); ("name", Str "not a name!")] in
      let res = direct client in
      check "refused" (not (res_ok res));
      check ("sekreto's message: " ^ res_err res) (contains (res_err res) "sekreto:");
      check_int "nothing reached the wire" (List.length (api_calls r)) 0);

  test "gate.plugin_kinds_are_the_models_choice" (fun () ->
      (* The vocabulary really is the model's: the definitions Config_ocaml
       * selected, read back through the generated accessor. A plugin kind
       * either resolves through its vendored module (here: refused by the
       * store's own unreachable-address error, since nothing listens) or,
       * when its group is off, is refused as "not passed in" - sekreto's
       * own message in both cases, and nothing on the wire in either. *)
      let defs = Sdk_config.feature_plugins "secrets" in
      Printf.printf "secrets: %d plugin definition(s) selected by the model\n" (List.length defs);
      let (r, fetch) = recorder () in
      let client = live fetch
          [("providers", ja [jo [("kind", Str "hashicorp"); ("addr", Str "http://127.0.0.1:1");
                                 ("token", Str "t")]])] in
      let res = direct client in
      check "refused" (not (res_ok res));
      let msg = res_err res in
      Printf.printf "secrets: hashicorp kind -> %s\n" msg;
      check ("sekreto's message: " ^ msg)
        (contains msg "is a sekreto plugin, not built in" || contains msg "sekreto: cannot reach");
      check_int "nothing reached the wire" (List.length (api_calls r)) 0);

  (* ---------------------------------------------------------------------- *)
  (* auth suppression                                                       *)
  (* ---------------------------------------------------------------------- *)

  test "auth.off_suppresses_the_credential_chain_or_no_chain" (fun () ->
      let (r, fetch) = recorder () in
      let client = live ~sdkopts:[("auth", auth_off ())] fetch
          [("providers", ja [jo [("kind", Str "env"); ("prefix", Str envprefix)]])] in
      check "ok" (res_ok (direct client));
      check_int "one call" (List.length (api_calls r)) 1;
      check "nothing placed, though the chain resolved" (absent (auth_of r 0));
      (* auth.active survives option validation as the caller set it. *)
      check "auth.active survives as false"
        (getpath_s (at_home (client_options client)) "auth.active" = Bool false));

  test "chain.a_resolved_key_is_placed_as_prepare_auth_places_it" (fun () ->
      let (r, fetch) = recorder () in
      let client = live ~sdkopts:(with_cred ~pass:"PASS01" []) fetch
          [("providers", ja [working "CHAINKEY05"])] in
      check "ok" (res_ok (direct client));
      check "carries CHAINKEY05, the secret kept"
        (credential_is ~secret:"PASS01" (auth_of r 0) "CHAINKEY05"));

  test "auth.off_suppresses_an_explicit_credential_too" (fun () ->
      let (r, fetch) = recorder () in
      let client = live ~sdkopts:(with_cred ~key:"OPTKEY01" [("auth", auth_off ())]) fetch
          [("providers", ja [working "CUSTOM01"])] in
      check "ok" (res_ok (direct client));
      check "nothing placed" (absent (auth_of r 0)));

  calling "auth.off_suppresses_on_the_entity_path" (fun () ->
      let (r, fetch) = recorder () in
      let client = live ~sdkopts:[("auth", auth_off ())] fetch [("providers", ja [working "CUSTOM01"])] in
      (match drive_entity client r with
       | Ok () -> ()
       | Error msg -> failwith ("entity op failed: " ^ msg));
      check_int "reached the transport once" (List.length (api_calls r)) 1;
      check "nothing placed" (absent (auth_of r 0)));

  calling "entity.carries_the_chain_resolved_credential" (fun () ->
      let (r, fetch) = recorder () in
      let client = live fetch [("providers", ja [jo [("kind", Str "env"); ("prefix", Str envprefix)]])] in
      (match drive_entity client r with
       | Ok () -> ()
       | Error msg -> failwith ("entity op failed: " ^ msg));
      check_int "reached the transport once" (List.length (api_calls r)) 1;
      check "carries ENVKEY01" (credential_is (auth_of r 0) "ENVKEY01"));

  (* ---------------------------------------------------------------------- *)
  (* cache                                                                  *)
  (* ---------------------------------------------------------------------- *)

  test "cache.caches_the_resolved_credential_by_default" (fun () ->
      let (r, fetch) = recorder () in
      let (fn, asked) = custom (fun _ -> Str "C01") in
      let client = live fetch [("providers", ja [fn])] in
      check "ok 1" (res_ok (direct client));
      check "ok 2" (res_ok (direct ~path:"/next" client));
      check_int "two calls" (List.length (api_calls r)) 2;
      check_int "asked once" !asked 1;
      check "both carry C01" (credential_is (auth_of r 0) "C01" && credential_is (auth_of r 1) "C01"));

  test "cache.false_asks_the_chain_once_per_request" (fun () ->
      let (r, fetch) = recorder () in
      let (fn, asked) = custom (fun _ -> Str "C01") in
      let client = live fetch [("providers", ja [fn]); ("cache", Bool false)] in
      check "ok 1" (res_ok (direct client));
      check "ok 2" (res_ok (direct ~path:"/next" client));
      check_int "two calls" (List.length (api_calls r)) 2;
      check_int "asked twice" !asked 2);

  test "cache.an_uncached_miss_after_a_hit_retracts_the_credential" (fun () ->
      let (r, fetch) = recorder () in
      let (fn, _) = custom (fun n -> if n = 1 then Str "C01" else Null) in
      let client = live fetch [("providers", ja [fn]); ("cache", Bool false)] in
      check "ok 1" (res_ok (direct client));
      check "first carries C01" (credential_is (auth_of r 0) "C01");
      check "ok 2" (res_ok (direct client));
      check "second carries nothing: the revoked value must not keep going out"
        (absent (auth_of r 1)));

  (* ---------------------------------------------------------------------- *)
  (* the access-token exchange                                              *)
  (* ---------------------------------------------------------------------- *)

  let xchg (extra : (string * value) list) : (string * value) =
    ("exchange", jo (("active", Bool true) :: extra)) in
  let refresh_chain (v : string) : (string * value) =
    ("providers", ja [memory ~name:"refresh" [("REFRESH_TOKEN", Str v)]]) in

  (* A token endpoint answering ACCESS<k> to the k-th refresh; the API
   * answers `api` (status by the token it was handed). *)
  let token_server (r : recorder) (api : string -> int) : unit =
    r.reply <- Some (fun _n url fd ->
        if is_token url then
          ok200 (jo [("access_token", Str ("ACCESS" ^ string_of_int (List.length (token_calls r))))])
        else
          let token = match placed url (getp fd "headers") with Str s -> s | _ -> "" in
          status_res (api token) (jo [("id", Str "r01")])) in

  let body_of (call : value) : value =
    match getp (getp call "fetchdef") "body" with
    | Str s -> (try Sdk_json.json_read s with _ -> Noval)
    | b -> b in

  test "exchange.refreshes_an_access_token_with_the_resolved_refresh_token" (fun () ->
      let (r, fetch) = recorder () in
      token_server r (fun _ -> 200);
      let client = live fetch [refresh_chain "R1"; ("name", Str "refresh_token"); xchg []] in
      check "ok" (res_ok (direct client));
      check_int "one refresh" (List.length (token_calls r)) 1;
      check_int "one API call" (List.length (api_calls r)) 1;
      check "the API call carries the refreshed token" (credential_is (auth_of r 0) "ACCESS1");
      let tc = List.hd (token_calls r) in
      check "POSTed to base + exchange.path"
        ((match getp tc "url" with Str u -> u | _ -> "") = "http://secrets.test/api/auth/token");
      check "the body is JSON-marshalled with the refresh token"
        (getp (body_of tc) "refresh_token" = Str "R1");
      check "the body has no indentation"
        (getp (getp tc "fetchdef") "body" = Str "{\"refresh_token\":\"R1\"}");
      check "the exchange follows no redirect"
        (getp (getp tc "fetchdef") "redirect" = Str "manual");
      check "the exchange states its own limit, in seconds"
        (getp (getp tc "fetchdef") "timeout" = Num 30.));

  test "exchange.an_answer_of_its_text_alone_is_read_past_a_byte_order_mark" (fun () ->
      let (r, fetch) = recorder () in
      r.reply <- Some (fun _n url _fd ->
          if is_token url then
            jo [("status", Num 200.); ("body", Str "\xEF\xBB\xBF{\"access_token\":\"ACCESS1\"}")]
          else ok200 (jo [("id", Str "r01")]));
      let client = live fetch [refresh_chain "R1"; ("name", Str "refresh_token"); xchg []] in
      check "ok" (res_ok (direct client));
      check "the API call carries the token" (credential_is (auth_of r 0) "ACCESS1"));

  test "exchange.body_is_marshalled_not_concatenated" (fun () ->
      let (r, fetch) = recorder () in
      token_server r (fun _ -> 200);
      let quoted = "R\"1\\x" in
      let client = live fetch [refresh_chain quoted; ("name", Str "refresh_token"); xchg []] in
      check "ok" (res_ok (direct client));
      check "a refresh token carrying a quote and a backslash survives"
        (getp (body_of (List.hd (token_calls r))) "refresh_token" = Str quoted));

  test "exchange.a_spent_token_is_refreshed_and_retried_once" (fun () ->
      let (r, fetch) = recorder () in
      token_server r (fun token -> if credential_is (Str token) "ACCESS1" then 401 else 200);
      let client = live fetch [refresh_chain "R1"; ("name", Str "refresh_token"); xchg []] in
      check "ok" (res_ok (direct client));
      check_int "two refreshes" (List.length (token_calls r)) 2;
      check_int "two API calls: the refusal and the retry" (List.length (api_calls r)) 2;
      check "the retry carries the fresh token" (credential_is (auth_of r 1) "ACCESS2"));

  (* A body that is read once goes out again only from a fresh copy; the calls
   * after it carry the renewed token either way. *)
  test "exchange.a_refused_stream_goes_out_again_from_a_fresh_copy_or_not_at_all" (fun () ->
      let stream () =
        let given = ref false in
        Func (fun _ _ _ _ -> if !given then Noval else (given := true; Str "FILE")) in
      let rec drain body = match call_vfn body Noval with Str piece when piece <> "" -> piece ^ drain body | _ -> "" in
      (* A PUT with the keys given, refused once. *)
      let sent given =
        let (r, fetch) = recorder () in
        token_server r (fun token -> if credential_is (Str token) "ACCESS1" then 401 else 200);
        let answer = Option.get r.reply and bodies = ref [] in
        r.reply <- Some (fun n url def ->
            if not (is_token url) then
              bodies := !bodies @ [match getp def "body" with Func _ as body -> drain body | _ -> "none"];
            answer n url def);
        let client = live fetch [refresh_chain "R1"; ("name", Str "refresh_token"); xchg []] in
        let ctx = client.cl_utility.u_make_context
            { (Sdk_runtime.default_ctxspec ()) with cs_opname = Some "direct" } client.cl_rootctx in
        let made = Sdk_client.prepare client (jo [("path", Str "/thing")]) in
        let url = match getp made "url" with Str u -> u | _ -> "" in
        let fetchdef = jo ([("url", Str url); ("headers", getp made "headers"); ("method", Str "PUT")] @ given) in
        let (res, err) = client.cl_utility.u_fetcher ctx url fetchdef in
        let (status, failed) = match err, getp res "status" with
          | Some e, _ -> (e.err_code, e.err_msg)
          | None, Num n -> (string_of_int (int_of_float n), "")
          | None, _ -> ("none", "") in
        (client, r, Printf.sprintf "%s %s %d" status (String.concat "," !bodies) (List.length (token_calls r)), failed) in

      let (_, r, came, _) = sent [("body", stream ()); ("reopen", Func (fun _ _ _ _ -> stream ()))] in
      check ("with a fresh copy: " ^ came) (came = "200 FILE,FILE 2");
      check "the second request carries the new token" (credential_is (auth_of r 1) "ACCESS2");

      let (client, r, came, failed) = sent [("body", stream ())] in
      check ("without one: " ^ came) (came = "binary_source_spent FILE 2");
      check ("its cause: " ^ failed) (contains failed "(status 401)");
      ignore (direct client);
      check_int "the next call refreshes no token" (List.length (token_calls r)) 2;
      check "the next call carries the new token" (credential_is (auth_of r 1) "ACCESS2");

      let (_, _, came, _) = sent [] in
      check ("without a body: " ^ came) (came = "200 none,none 2"));

  test "exchange.a_token_refreshed_on_a_refusal_is_placed_as_prepare_auth_places_it" (fun () ->
      let (r, fetch) = recorder () in
      (* Read as each request left: the retry rewrites the fetchdef it shares. *)
      let sent = ref [] in
      token_server r (fun token ->
          sent := !sent @ [Str token];
          if credential_is ~secret:"PASS01" (Str token) "ACCESS1" then 401 else 200);
      let client = live ~sdkopts:(with_cred ~pass:"PASS01" []) fetch
          [refresh_chain "R1"; ("name", Str "refresh_token"); xchg []] in
      check "ok" (res_ok (direct client));
      check_int "two API calls: the refusal and the retry" (List.length (api_calls r)) 2;
      let nth i = match List.nth_opt !sent i with Some v -> v | None -> Noval in
      check "the first carries ACCESS1, the secret kept"
        (credential_is ~secret:"PASS01" (nth 0) "ACCESS1");
      check "the retry carries ACCESS2, the secret kept"
        (credential_is ~secret:"PASS01" (nth 1) "ACCESS2"));

  (* Whichever scheme the client chose, Basic or not, the re-placed token is
   * what prepare_auth places with it as the credential. *)
  test "exchange.a_token_refreshed_on_a_refusal_is_re_placed_as_prepare_auth_places_it" (fun () ->
      let name_of s = match getpath_s s "auth.name" with Str n -> n | _ -> "" in
      let schemes = match getp (Sdk_config.make_config ()) "schemes" with List r -> !r | _ -> [] in
      let alike = List.filter (fun s ->
          getp s "kind" <> Str "hmac" && where_of s = credin
          && name_of s = name_of (Lazy.force cred_scheme)) schemes in
      List.iter (fun scheme ->
          let name = getp scheme "name" in
          let what = stringify name in
          (* A lone scheme can have no name to choose it by. *)
          let auth () = if name = Str "" then jo [] else jo [("scheme", name)] in
          let (r, fetch) = recorder () in
          let sent = ref [] in
          token_server r (fun token ->
              sent := !sent @ [Str token];
              if 1 = List.length !sent then 401 else 200);
          let client = live ~sdkopts:(with_cred ~pass:"PASS01" [("auth", auth ())]) fetch
              [refresh_chain "R1"; ("name", Str "refresh_token"); xchg []] in
          ignore (direct client);
          let held = with_cred ~key:"ACCESS2" ~pass:"PASS01" [("auth", auth ())] in
          let fd = Sdk_client.prepare (Sdk_client.test_with Noval (at_path (jo held)))
              (jo [("path", Str "/")]) in
          let expected = placed (match getp fd "url" with Str u -> u | _ -> "") (getp fd "headers") in
          check ("scheme " ^ what ^ ": the re-placed token differs from prepare_auth's")
            (veq (match List.nth_opt !sent 1 with Some v -> v | None -> Noval) expected))
        alike;
      Printf.printf "secrets: re-placed %d refreshed token(s) in the %s as prepareAuth places one\n"
        (List.length alike) credin);

  (* The refresh grant renews a token past its expires_in before it is sent,
   * as the client grant does, and keeps one still in its life. *)
  test "exchange.a_token_past_its_expires_in_is_renewed_before_it_is_sent" (fun () ->
      let expiring (r : recorder) (expires : float) : unit =
        r.reply <- Some (fun _n url _fd ->
            if is_token url then
              ok200 (jo [("access_token", Str ("ACCESS" ^ string_of_int (List.length (token_calls r))));
                         ("expires_in", Num expires)])
            else status_res 200 (jo [("id", Str "r01")])) in
      let (r, fetch) = recorder () in
      expiring r 3600.;
      let client = live fetch [refresh_chain "R1"; ("name", Str "refresh_token"); xchg []] in
      ignore (direct client);
      ignore (direct ~path:"/next" client);
      check_int "a token still in its life is not refreshed" (List.length (token_calls r)) 1;
      let (r, fetch) = recorder () in
      expiring r 1.;
      let client = live fetch [refresh_chain "R1"; ("name", Str "refresh_token"); xchg []] in
      ignore (direct client);
      let before = List.length (token_calls r) in
      Unix.sleepf 1.1;
      ignore (direct client);
      let renewed = List.length (token_calls r) - before in
      check "an expired token went out instead of a new one" (renewed > 0);
      List.iter (fun tc ->
          check "the renewal sends the refresh token"
            (getp (body_of tc) "refresh_token" = Str "R1")) (token_calls r);
      check_int "the renewal waited for no refusal" (List.length (api_calls r)) 2;
      check "the renewed token is sent"
        (credential_is (auth_of r 1) ("ACCESS" ^ string_of_int (List.length (token_calls r))));
      Printf.printf "secrets: refresh grant renewed %d token(s) on expiry\n" renewed);

  test "exchange.a_new_refresh_token_is_the_one_sent_next_until_the_store_changes_its_own" (fun () ->
      let first = "REFRESH01" in
      let held = ref 0 and uncached = ref 0 and changed = ref 0 and kept = ref 0 in
      let access r = ("access_token", Str ("ACCESS0" ^ string_of_int (List.length (token_calls r)))) in
      (* The API refuses each request once. *)
      let api r = status_res (if 1 = List.length (api_calls r) mod 2 then 401 else 200)
          (jo [("id", Str "r01")]) in
      let sent r request tokens =
        let bodies = ja (List.map body_of (token_calls r)) in
        check (request ^ " sent " ^ stringify bodies)
          (veq bodies (ja (List.map (fun token -> jo [(request, Str token)]) tokens))) in

      List.iter (fun cache ->
          let store = ref first and takes = ref first in
          let (r, fetch) = recorder () in
          (* An endpoint that takes each refresh token once, and answers with the next. *)
          r.reply <- Some (fun _n url fd ->
              if not (is_token url) then api r
              else if getp (body_of (jo [("fetchdef", fd)])) "refresh_token" <> Str !takes
              then status_res 400 (empty_map ())
              else begin
                takes := "ROTATED0" ^ string_of_int (List.length (token_calls r));
                ok200 (jo [access r; ("refresh_token", Str !takes)])
              end);
          let provider = vfunc1 (fun name -> if name = Str "refresh_token" then Str !store else Null) in
          let client = live fetch [("providers", ja [provider]); ("name", Str "refresh_token");
                                   ("cache", Bool cache); xchg []] in
          List.iter (fun path ->
              check (path ^ " was refused") (res_ok (direct ~path client));
              incr (if cache then held else uncached)) ["/one"; "/two"];
          sent r "refresh_token" [first; "ROTATED01"; "ROTATED02"];

          let rootctx = match client.cl_rootctx with Some c -> c | None -> failwith "no root context" in
          let said = stringify ((cu rootctx).u_clean rootctx (Str "sent ROTATED01, then ROTATED02")) in
          check ("the diagnostics leaked a refresh token: " ^ said) (not (contains said "ROTATED0"));

          if not cache then begin
            store := "REFRESH02";
            takes := !store;
            check "a changed store: the request was refused" (res_ok (direct ~path:"/three" client));
            sent r "refresh_token" [first; "ROTATED01"; "ROTATED02"; "REFRESH02"];
            incr changed
          end) [true; false];

      (* What each kind of request sends next, by what the answer holds. *)
      List.iter (fun (request, answer, next) ->
          let (r, fetch) = recorder () in
          r.reply <- Some (fun _n url _fd ->
              if is_token url then ok200 (jo (access r :: List.map (fun (k, v) -> (k, Str v)) answer))
              else api r);
          ignore (direct (live fetch [refresh_chain first; ("name", Str "refresh_token");
                                      xchg [("request", Str request)]]));
          sent r request [first; next];
          if next = first then incr kept)
        [ ("refresh", [("refresh", "NEXT01")], "NEXT01");
          ("refreshToken", [("refreshToken", "NEXT01"); ("refresh_token", "OTHER01")], "NEXT01");
          ("refreshToken", [("refresh_token", "NEXT01")], "NEXT01");
          ("refresh_token", [("refresh_token", "")], first);
          ("api_key", [("api_key", "OTHER01"); ("refresh_token", "OTHER01")], first) ];
      Printf.printf "secrets: rotated refresh tokens: sent next %d of 2, with cache off %d of 2, \
                     a changed store's %d of 1, another kind's kept %d of 2\n" !held !uncached !changed !kept);

  (* exchange.url is the token endpoint and path is not read, and a client
   * cannot be built with a url that is not absolute http(s). *)
  test "exchange.the_url_is_the_token_endpoint_and_one_not_absolute_http_is_refused" (fun () ->
      let url = "https://auth.example.com/auth/token" in
      let (r, fetch) = recorder () in
      token_server r (fun _ -> 200);
      let client = live fetch [refresh_chain "R1"; ("name", Str "refresh_token");
                               xchg [("url", Str url); ("path", Str "not/here")]] in
      check "ok" (res_ok (direct client));
      check "the refresh went to exchange.url"
        (List.map (fun c -> getp c "url") (token_calls r) = [Str url]);
      check_int "one API call" (List.length (api_calls r)) 1;
      let base = "http://secrets.test/api/" in
      check "the API stays on the base"
        (match getp (List.hd (api_calls r)) "url" with
         | Str u -> String.length u >= String.length base
                    && String.sub u 0 (String.length base) = base
         | _ -> false);
      check "the token refreshed there is sent" (credential_is (auth_of r 0) "ACCESS1");
      let bad = ["auth/token"; "/auth/token"; "ftp://auth.example.com/token"; "https://";
                 "auth.example.com/token"; "http://?x"] in
      let (_, spare) = recorder () in
      List.iter (fun b ->
          let message =
            match live spare [refresh_chain "R1"; ("name", Str "refresh_token");
                              xchg [("url", Str b)]] with
            | _ -> ""
            | exception Sdk_error_exc e -> e.err_code ^ ": " ^ e.err_msg in
          check ("exchange.url " ^ b ^ " was not refused at construction: " ^ message)
            (starts_with message "options_invalid: " && contains message "feature.secrets"
             && contains message ("url:" ^ b))) bad;
      Printf.printf "secrets: exchange.url refreshed %d token(s) at its endpoint, and construction refused %d url(s)\n"
        (List.length (token_calls r)) (List.length bad));

  test "exchange.a_second_refusal_surfaces_rather_than_spinning" (fun () ->
      let (r, fetch) = recorder () in
      token_server r (fun _ -> 401);
      let client = live fetch [refresh_chain "R1"; ("name", Str "refresh_token"); xchg []] in
      let res = direct client in
      check "the refusal surfaces" (not (res_ok res));
      check_vnum "with the API's status" (getp res "status") 401.;
      check_int "exactly two API calls" (List.length (api_calls r)) 2;
      check_int "exactly two refreshes" (List.length (token_calls r)) 2);

  test "exchange.retries_zero_never_refreshes" (fun () ->
      let (r, fetch) = recorder () in
      token_server r (fun _ -> 401);
      let client = live fetch [refresh_chain "R1"; ("name", Str "refresh_token"); xchg [("retries", Num 0.)]] in
      check "refused" (not (res_ok (direct client)));
      check_int "one API call" (List.length (api_calls r)) 1;
      check_int "one refresh" (List.length (token_calls r)) 1);

  test "exchange.refresh_option_seats_first_as_the_explicit_credential" (fun () ->
      let (r, fetch) = recorder () in
      token_server r (fun _ -> 200);
      (* Pinned, since a scheme holding `refresh` is exchanged where its definition says. *)
      let client = live ~sdkopts:[("refresh", Str "R1")] fetch
          [refresh_chain "R2"; ("name", Str "refresh_token");
           xchg [("url", Str "http://secrets.test/api/auth/token")]] in
      check "ok" (res_ok (direct client));
      check "the explicit refresh token was spent, not the chain's"
        (getp (body_of (List.hd (token_calls r))) "refresh_token" = Str "R1"));

  test "exchange.a_held_credential_is_spent_before_anything_is_refreshed" (fun () ->
      let (r, fetch) = recorder () in
      token_server r (fun _ -> 200);
      let client = live ~sdkopts:(with_cred ~key:"HELD01" []) fetch
          [refresh_chain "R1"; ("name", Str "refresh_token"); xchg []] in
      check "ok" (res_ok (direct client));
      check_int "nothing refreshed" (List.length (token_calls r)) 0;
      check "the held access token went out" (credential_is (auth_of r 0) "HELD01"));

  test "exchange.no_refresh_token_anywhere_is_a_refusal_with_the_features_message" (fun () ->
      let (r, fetch) = recorder () in
      token_server r (fun _ -> 200);
      let client = live fetch [("providers", ja []); ("name", Str "refresh_token"); xchg []] in
      let res = direct client in
      check "refused" (not (res_ok res));
      check ("the feature's message: " ^ res_err res) (contains (res_err res) "secrets: no refresh token");
      check_int "nothing reached the wire" (List.length (api_calls r)) 0;
      check_int "nothing refreshed" (List.length (token_calls r)) 0);

  test "exchange.without_a_transport_is_a_named_refusal" (fun () ->
      (* This SDK's core bundles no HTTP client. With no options.system.fetch
       * the refresh either has the vendored sekreto client (a plugin
       * group needing one is active: it dials the loopback port nothing
       * listens on and says so) or nothing at all (and says so). Never a
       * silent unauthenticated send. *)
      let client = Sdk_client.make (at_path (keyed_or (jo [
          ("base", Str "http://127.0.0.1:1");
          ("feature", jo [("secrets", jo [("active", Bool true); refresh_chain "R1";
                                          ("name", Str "refresh_token"); xchg []])])]))) in
      let res = direct client in
      check "refused" (not (res_ok res));
      let msg = res_err res in
      Printf.printf "secrets: exchange without system.fetch -> %s\n" msg;
      check ("a named refusal: " ^ msg)
        (contains msg "secrets: the token exchange has no HTTP transport"
         || contains msg "sekreto: cannot reach"));

  (* Real listeners and the bundled transport: a stub follows nothing. The
   * listeners are a forked child, which reports each request on a pipe. *)
  test "exchange.a_redirect_answering_the_exchange_is_a_failure_and_nothing_follows_it" (fun () ->
      let index_of (hay : string) (needle : string) : int option =
        let lh = String.length hay and ln = String.length needle in
        let rec go i = if i + ln > lh then None
          else if String.sub hay i ln = needle then Some i else go (i + 1) in
        go 0 in
      let read_request (c : Unix.file_descr) : string * string * string =
        let buf = Buffer.create 512 and chunk = Bytes.create 4096 in
        let more () =
          let n = Unix.read c chunk 0 4096 in
          Buffer.add_subbytes buf chunk 0 n;
          n > 0 in
        let rec head () = match index_of (Buffer.contents buf) "\r\n\r\n" with
          | Some i -> i
          | None -> if more () then head () else Buffer.length buf in
        let i = head () in
        let lines = List.map String.trim
            (String.split_on_char '\n' (String.sub (Buffer.contents buf) 0 i)) in
        let (meth, path) = match String.split_on_char ' ' (List.hd lines) with
          | m :: p :: _ -> (m, p) | _ -> ("", "") in
        let length = List.fold_left (fun acc l -> match String.index_opt l ':' with
            | Some k when String.lowercase_ascii (String.sub l 0 k) = "content-length" ->
              int_of_string (String.trim (String.sub l (k + 1) (String.length l - k - 1)))
            | _ -> acc) 0 lines in
        let rec rest () = if Buffer.length buf - (i + 4) < length && more () then rest () in
        rest ();
        let all = Buffer.contents buf in
        let start = min (i + 4) (String.length all) in
        (meth, path, String.sub all start (min length (String.length all - start))) in
      let bind () =
        let s = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in
        Unix.setsockopt s Unix.SO_REUSEADDR true;
        Unix.bind s (Unix.ADDR_INET (Unix.inet_addr_loopback, 0));
        Unix.listen s 8;
        (s, match Unix.getsockname s with Unix.ADDR_INET (_, p) -> p | _ -> 0) in
      let serve origin other wr status location =
        let rec loop () =
          match Unix.select [origin; other] [] [] 20. with
          | ([], _, _) -> ()
          | (s :: _, _, _) ->
            let (c, _) = Unix.accept s in
            let where = if s = origin then "origin" else "other" in
            let (meth, path, body) = read_request c in
            if path = "/stop" then Unix.close c
            else begin
              let line = String.concat "\t" [where; meth; path; body] ^ "\n" in
              ignore (Unix.write_substring wr line 0 (String.length line));
              let (code, moved, answer) =
                if where = "origin" && path = "/api/auth/token" then
                  (status, "Location: " ^ location ^ "\r\n", "")
                else if where = "origin" then (200, "", "{\"access_token\":\"MOVED01\"}")
                else (200, "", "{\"access_token\":\"ELSEWHERE01\"}") in
              let resp = Printf.sprintf
                  "HTTP/1.1 %d X\r\n%sContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s"
                  code moved (String.length answer) answer in
              ignore (Unix.write_substring c resp 0 (String.length resp));
              Unix.close c;
              loop ()
            end in
        loop () in
      let run_case (status, location) =
        let (origin, oport) = bind () in
        let (other, xport) = bind () in
        let location = if "" = location
          then "http://127.0.0.1:" ^ string_of_int xport ^ "/api/auth/token" else location in
        let (rd, wr) = Unix.pipe () in
        match Unix.fork () with
        | 0 ->
          Unix.close rd;
          (try serve origin other wr status location with _ -> ());
          Unix._exit 0
        | pid ->
          Unix.close wr;
          Unix.close origin;
          Unix.close other;
          let base = "http://127.0.0.1:" ^ string_of_int oport ^ "/api" in
          let client = Sdk_client.make (at_path (keyed_or (jo [
              ("base", Str base);
              ("refresh", Str "REFRESH01");
              (* Pinned, since a scheme holding `refresh` is exchanged where its definition says. *)
              ("feature", jo [("secrets", jo [("active", Bool true); ("name", Str "refresh_token");
                                              xchg [("url", Str (base ^ "/auth/token"))]])])]))) in
          let message = res_err (direct client) in
          let stop = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in
          (try
             Unix.connect stop (Unix.ADDR_INET (Unix.inet_addr_loopback, oport));
             ignore (Unix.write_substring stop "GET /stop HTTP/1.0\r\n\r\n" 0 22)
           with _ -> ());
          let seen = Buffer.create 256 and chunk = Bytes.create 4096 in
          let rec drain () =
            let n = Unix.read rd chunk 0 4096 in
            if n > 0 then (Buffer.add_subbytes seen chunk 0 n; drain ()) in
          drain ();
          Unix.close rd;
          Unix.close stop;
          ignore (Unix.waitpid [] pid);
          let followed = List.filter (fun line ->
              match String.split_on_char '\t' line with
              | where :: _ :: path :: _ -> where = "other" || path <> "/api/auth/token"
              | _ -> false) (String.split_on_char '\n' (Buffer.contents seen)) in
          let want = "token exchange failed: " ^ string_of_int status ^ " from " ^ base ^ "/auth/token" in
          (string_of_int status ^ " to " ^ location, contains message want, message, followed) in
      (* Built without an HTTP client, the exchange rides system.fetch alone. *)
      let stub_case (status, location) =
        let (r, fetch) = recorder () in
        let location = if "" = location then "http://elsewhere.test/api/auth/token" else location in
        r.reply <- Some (fun _ _ _ ->
            jo [("status", vint_of status); ("statusText", Str "X");
                ("headers", jo [("location", Str location)]); ("body", Str "");
                ("json", json_thunk Noval)]);
        let base = "http://secrets.test/api" in
        (* Pinned, since a scheme holding `refresh` is exchanged where its definition says. *)
        let client = live ~sdkopts:[("refresh", Str "REFRESH01")] ~base fetch
            [("name", Str "refresh_token"); xchg [("url", Str (base ^ "/auth/token"))]] in
        let message = res_err (direct client) in
        let want = "token exchange failed: " ^ string_of_int status ^ " from " ^ base ^ "/auth/token" in
        let calls = !(r.calls) in
        let first_ok = match calls with
          | c :: _ -> getp c "url" = Str (base ^ "/auth/token")
                      && getp (getp c "fetchdef") "redirect" = Str "manual"
          | [] -> false in
        let followed = match calls with
          | _ :: more -> List.map (fun c -> stringify (getp c "url")) more
          | [] -> [] in
        (string_of_int status ^ " to " ^ location, first_ok && contains message want, message, followed) in
      let cases = [(307, ""); (308, ""); (302, ""); (307, "/api/moved/token")] in
      let results = List.map run_case cases in
      let results =
        if List.exists (fun (_, _, m, _) -> contains m "has no HTTP transport") results then begin
          print_endline "secrets: no HTTP client compiled; the redirect cases ride system.fetch";
          List.map stub_case cases
        end else results in
      let refused = List.length (List.filter (fun (_, r, _, _) -> r) results) in
      let followed = List.fold_left (fun n (_, _, _, f) -> n + List.length f) 0 results in
      Printf.printf "secrets: exchange refused %d redirect(s), %d followed\n" refused followed;
      List.iter (fun (label, r, message, f) ->
          check (label ^ ": followed by " ^ String.concat "; " f) ([] = f);
          check (label ^ ": not a failed exchange: " ^ message) r) results;
      check_int "redirects refused" refused 4);

  (* On system.fetch alone: the vendored HTTP client answers no headers, so
   * no Location reaches the feature through it. *)
  test "exchange.with_the_option_a_redirect_on_its_own_origin_is_followed_and_no_other" (fun () ->
      let base = "http://secrets.test/api" in
      let exchange = base ^ "/auth/token" and moved = base ^ "/moved/token" in
      let away = "http://elsewhere.test/api/auth/token" in
      let url_of c = match getp c "url" with Str u -> u | _ -> "" in
      let on_origin u = String.starts_with ~prefix:"http://secrets.test/" u in
      (* The API call, compared without the query a credential may ride in. *)
      let api u = String.ends_with ~suffix:"/thing" (List.hd (String.split_on_char '?' u)) in
      (* Each case: the status, the Location, and the url the exchange is asked
       * again at; a Location of a query alone keeps the path that answered. *)
      let cases = [(307, "/api/moved/token", Some moved); (308, moved, Some moved);
                   (307, "?step=2", Some (exchange ^ "?step=2")); (307, away, None);
                   (302, "/api/moved/token", None); (307, "/api/auth/token", None)] in
      let results = List.map (fun (status, location, next) ->
          let (r, fetch) = recorder () in
          r.reply <- Some (fun _ url _ ->
              if url = exchange then
                jo [("status", vint_of status); ("statusText", Str "X");
                    ("headers", jo [("location", Str location)]); ("body", Str "");
                    ("json", json_thunk Noval)]
              else if api url then ok200 (jo [("id", Str "r01")])
              else if on_origin url then ok200 (jo [("access_token", Str "MOVED01")])
              else ok200 (jo [("access_token", Str "ELSEWHERE01")]));
          (* Pinned, since a scheme holding `refresh` is exchanged where its definition says. *)
          let client = live ~sdkopts:[("refresh", Str "REFRESH01")] ~base fetch
              [("name", Str "refresh_token");
               xchg [("redirect", Str "same-origin"); ("url", Str (base ^ "/auth/token"))]] in
          let res = direct client in
          let message = res_err res in
          let asked = List.filter (fun c -> not (api (url_of c))) !(r.calls) in
          let manual = List.for_all (fun c ->
              getp (getp c "fetchdef") "redirect" = Str "manual") asked in
          let same = match asked with
            | first :: rest -> List.for_all (fun c ->
                getp (getp c "fetchdef") "method" = getp (getp first "fetchdef") "method"
                && getp (getp c "fetchdef") "body" = getp (getp first "fetchdef") "body") rest
            | [] -> false in
          let urls = List.map url_of asked in
          let want = "token exchange failed: " ^ string_of_int status ^ " from " ^ exchange in
          let verdict =
            if None <> next && res_ok res && manual && same
               && Some urls = Option.map (fun n -> [exchange; n]) next then `Followed
            else if None = next && manual && contains message want
                    && List.for_all (fun u -> u = exchange) urls then `Refused
            else `Wrong (string_of_int status ^ " to " ^ location ^ ": " ^ message
                         ^ " " ^ String.concat "; " urls) in
          (verdict, location, List.length urls,
           List.length (List.filter (fun c -> not (on_origin (url_of c))) !(r.calls))))
          cases in
      let count v = List.length (List.filter (fun (w, _, _, _) -> w = v) results) in
      let elsewhere = List.fold_left (fun n (_, _, _, e) -> n + e) 0 results in
      let looped = List.fold_left (fun n (_, l, a, _) ->
          if l = "/api/auth/token" then a else n) 0 results in
      Printf.printf "secrets: exchange opt-in followed %d redirect(s) on its own origin, refused %d, %d elsewhere\n"
        (count `Followed) (count `Refused) elsewhere;
      check_int "the exchange reached another origin" elsewhere 0;
      List.iter (function (`Wrong m, _, _, _) -> check m false | _ -> ()) results;
      check_int "followed" (count `Followed) 3;
      check_int "refused" (count `Refused) 3;
      (* A redirect to itself stops at the hop limit. *)
      check_int "the loop's exchange count" looped 6);

  (* An answer read for its token or handed on is kept; each other one is let
   * go once. *)
  test "exchange.an_answer_the_feature_does_not_hand_on_is_let_go_once" (fun () ->
      let base = "http://secrets.test/api" in
      let run extra (reply : string -> int -> int * string) =
        let (r, fetch) = recorder () in
        let seen = ref [] and asked = Hashtbl.create 4 in
        r.reply <- Some (fun _ url _ ->
            let path = String.sub url (String.length base) (String.length url - String.length base) in
            let path = match String.index_opt path '?' with Some i -> String.sub path 0 i | None -> path in
            let n = 1 + Option.value (Hashtbl.find_opt asked path) ~default:0 in
            Hashtbl.replace asked path n;
            let (status, location) = reply path n in
            let released = ref 0 in
            seen := !seen @ [(string_of_int status ^ " " ^ path, released)];
            jo [("status", vint_of status); ("statusText", Str "X");
                ("headers", if "" = location then empty_map () else jo [("location", Str location)]);
                ("json", json_thunk (jo [("access_token", Str ("ACCESS" ^ string_of_int n)); ("id", Str "r01")]));
                ("cancel", vfunc0 (fun () -> incr released; Noval))]);
        (* The project may give every client a prefix, which the paths below leave out. *)
        let sdkopts = [("path", jo [("prefix", Str "")])] in
        ignore (direct (live ~sdkopts ~base fetch [refresh_chain "R1"; ("name", Str "refresh_token"); xchg extra]));
        String.concat ", " (List.map (fun (label, n) -> label ^ ": " ^ string_of_int !n) !seen) in
      let retried = run [] (fun path n -> ((if "/thing" = path && 1 = n then 401 else 200), "")) in
      let refused = run [] (fun path n -> ((if "/thing" = path then 401 else if 1 = n then 200 else 500), "")) in
      let moved = run [("redirect", Str "same-origin")] (fun path _ ->
          if "/auth/token" = path then (307, "/api/moved/token") else (200, "")) in
      check_str "let go"
        (String.concat "\n" ["retried: " ^ retried; "refused: " ^ refused; "moved: " ^ moved])
        (String.concat "\n" [
            "retried: 200 /auth/token: 0, 401 /thing: 1, 200 /auth/token: 0, 200 /thing: 0";
            "refused: 200 /auth/token: 0, 401 /thing: 0, 500 /auth/token: 1";
            "moved: 307 /auth/token: 1, 200 /moved/token: 0, 200 /thing: 0"]));

  test "exchange.an_answer_json_does_not_read_is_let_go_once" (fun () ->
      let run shape =
        let (r, fetch) = recorder () in
        let released = ref 0 in
        r.reply <- Some (fun _ url _ ->
            if not (is_token url) then ok200 (jo [("ok", Bool true)])
            else
              let token = jo [("access_token", Str "ACCESS01")] in
              jo ([("status", Num 200.); ("statusText", Str "OK"); ("headers", empty_map ());
                   ("cancel", vfunc0 (fun () -> incr released; Noval))]
                  @ (match shape with
                     | "data" -> [("body", token)]
                     | "read by its json" -> [("body", Str "not-used"); ("json", json_thunk token)]
                     | _ -> [("stream", vfunc0 (fun () -> Str ""))])));
        let ok = res_ok (direct (live fetch [refresh_chain "R1"; ("name", Str "refresh_token"); xchg []])) in
        (ok, !released) in
      let (reader_ok, reader) = run "a reader" in
      let (data_ok, data) = run "data" in
      let (json_ok, json) = run "read by its json" in
      check "the token is taken from data or json, not a reader" (not reader_ok && data_ok && json_ok);
      check_str "let go" (Printf.sprintf "a reader %d, data %d, read by its json %d" reader data json)
        "a reader 1, data 1, read by its json 0");

  calling "exchange.test_mode_refreshes_nothing" (fun () ->
      (* A non-live client: the credential becomes the deterministic
       * `test-<response>` and no refresh is attempted. Observed through
       * ctrl.explain, which records the live fetchdef whose headers map
       * the wrapper rewrites in place. The explain record is cleaned, so
       * clean is off for the header to read raw. *)
      let client = Sdk_client.test_with Noval (at_path (keyed_or (jo [
          ("clean", jo [("active", Bool false)]);
          ("feature", jo [("secrets", jo [("active", Bool true); refresh_chain "R1";
                                          ("name", Str "refresh_token"); xchg []])])]))) in
      let explain = empty_map () in
      let seen () = match getpath_s explain "fetchdef.headers" with Map _ -> true | _ -> false in
      List.iter (fun call -> if not (seen ()) then (try call () with _ -> ()))
        (Testutil.calls ~ctrl:(jo [("explain", explain)]) client);
      check "an entity op recorded its fetchdef" (seen ());
      (* The record keeps a copy of the URL, not the one the wrapper sends,
       * so a credential in the query is read from the feature itself. *)
      let carried =
        if "query" = credin then
          (match client.cl_rootctx with
           | Some ctx -> call_vfn (getp ctx.c_shared "secrets") Noval
           | None -> Noval)
        else placed (match getpath_s explain "fetchdef.url" with Str u -> u | _ -> "")
            (getpath_s explain "fetchdef.headers") in
      check ("carries the deterministic test token: " ^ stringify carried)
        (credential_is carried "test-access_token");
      check_vnum "one (fake) refresh, tracked" (getp (track_get client "secrets") "refreshes") 1.);

  (* The client-credentials grant: a form body, the client's own Basic
   * credentials, and the token renewed on a refusal or once its life is
   * spent. *)
  test "exchange.client_credentials_grant" (fun () ->
      let clientid = "CLIENT01" in
      (* Each half is form-encoded before the pair is joined: the colon, the
       * slash and the space must not reach the Basic value as they are. *)
      let clientsecret = "S3CR:ET/01 x" in
      let pair = "CLIENT01:S3CR%3AET%2F01+x" in
      let grant = "grant_type=client_credentials" in
      let refreshed = ref 0 and refusal = ref 0 and expiry = ref 0 and getonly = ref 0 in
      (* A store of its own, so the options the caller set do not carry the pair. *)
      let store = vfunc1 (fun name -> match name with
          | Str "client.id" -> Str clientid
          | Str "client.secret" -> Str clientsecret
          | _ -> Null) in
      let grant_opts () =
        [("providers", ja [store]); xchg [("grant", Str "client_credentials")]] in
      (* The token endpoint answers ACCESS0<k> to the k-th refresh, stating
       * `expires` when set and answering 500 from refresh `fail`; the API
       * answers `api` of its call number. *)
      let serve ?(expires = 0.) ?(fail = 0) (r : recorder) (api : int -> int) : unit =
        r.reply <- Some (fun _ url _ ->
            if is_token ~path:r.tokenpath url then begin
              let k = List.length (token_calls r) in
              if fail > 0 && k >= fail then status_res 500 (empty_map ())
              else ok200 (jo ([("access_token", Str ("ACCESS0" ^ string_of_int k))]
                              @ (if expires > 0. then [("expires_in", Num expires)] else [])))
            end
            else status_res (api (List.length (api_calls r))) (jo [("id", Str "r01")])) in
      (* Every refresh was the grant: this form body, and the client's own
       * Basic credentials. *)
      let granted (r : recorder) (body : string) (basic : string) (what : string) : unit =
        List.iter (fun c ->
            let fd = getp c "fetchdef" in
            let h = getp fd "headers" in
            check (what ^ ": form-encoded")
              (getp h "content-type" = Str "application/x-www-form-urlencoded");
            check (what ^ ": the client's Basic credentials")
              (getp h "authorization" = Str ("Basic " ^ base64_encode basic));
            check (what ^ ": the form body") (getp fd "body" = Str body);
            check (what ^ ": no redirect followed") (getp fd "redirect" = Str "manual");
            check (what ^ ": its own limit, in seconds") (getp fd "timeout" = Num 30.))
          (token_calls r);
        refreshed := !refreshed + List.length (token_calls r) in

      let (r, fetch) = recorder () in
      serve r (fun _ -> 200);
      check "grant: ok"
        (res_ok (direct (live ~sdkopts:[("client", jo [("scope", Str "payments:read accounts")])]
                           fetch (grant_opts ()))));
      check_int "grant: one refresh" (List.length (token_calls r)) 1;
      granted r (grant ^ "&scope=payments%3Aread+accounts") pair "grant: with a scope";
      check_int "grant: one API call" (List.length (api_calls r)) 1;
      check "grant: the request carries the token" (credential_is (auth_of r 0) "ACCESS01");

      let (r, fetch) = recorder () in
      serve ~expires:3600. r (fun _ -> 200);
      let client = live fetch (grant_opts ()) in
      ignore (direct client);
      ignore (direct ~path:"/next" client);
      check_int "grant: a token still in its life is not refreshed" (List.length (token_calls r)) 1;
      granted r grant pair "grant: without a scope";
      check "grant: the token serves the next request" (credential_is (auth_of r 1) "ACCESS01");

      let explicit = [("client", jo [("id", Str "EXPLICITID01"); ("secret", Str "EXPLICITSECRET01")])] in
      (* The pair can meet a set whose scheme declares its own exchange: the refresh goes there. *)
      let exchange = declared_exchange explicit in
      let (r, fetch) = recorder () in
      r.tokenpath <- exchange_path exchange;
      serve r (fun _ -> 200);
      check "grant: explicit client credentials: ok"
        (res_ok (direct (live ~sdkopts:explicit fetch (grant_opts ()))));
      check_int "grant: explicit client credentials: one refresh" (List.length (token_calls r)) 1;
      (match getp exchange "url", token_calls r with
       | Str url, c :: _ -> check "grant: explicit client credentials: the declared exchange" (getp c "url" = Str url)
       | _ -> ());
      let scope = match getp exchange "scope" with Str sc -> "&scope=" ^ form sc | _ -> "" in
      granted r (grant ^ scope) "EXPLICITID01:EXPLICITSECRET01" "grant: explicit client credentials win";

      let (r, fetch) = recorder () in
      serve r (fun n -> if 1 = n then 401 else 200);
      check "grant 401: the retried request succeeds" (res_ok (direct (live fetch (grant_opts ()))));
      check_int "grant 401: a second refresh" (List.length (token_calls r)) 2;
      granted r grant pair "grant 401: the refreshes";
      check_int "grant 401: the request was retried" (List.length (api_calls r)) 2;
      check "grant 401: the retry carries the new token" (credential_is (auth_of r 1) "ACCESS02");
      incr refusal;

      let (r, fetch) = recorder () in
      serve ~expires:1. r (fun _ -> 200);
      let client = live fetch (grant_opts ()) in
      ignore (direct client);
      let before = List.length (token_calls r) in
      Unix.sleepf 1.1;
      ignore (direct client);
      let after = List.length (token_calls r) in
      check "grant expiry: an expired token went out instead of a new one" (after > before);
      granted r grant pair "grant expiry: the refreshes";
      check_int "grant expiry: the renewal waited for no refusal" (List.length (api_calls r)) 2;
      check "grant expiry: the renewed token is sent"
        (credential_is (auth_of r 1) ("ACCESS0" ^ string_of_int after));
      incr expiry;

      let (r, fetch) = recorder () in
      serve r (fun _ -> 200);
      let res = direct (live fetch [("providers", ja []);
                                    xchg [("grant", Str "client_credentials")]]) in
      check "grant: no client credentials fails the request" (not (res_ok res));
      check ("grant: with the feature's message: " ^ res_err res)
        (contains (res_err res) ("no client credentials: the provider chain has no 'client.id', and "
                                 ^ Sdk_option.path "client.id" ^ " is unset"));
      check_int "grant: nothing went out" (List.length !(r.calls)) 0;

      (* No system.fetch: a supplied one is the caller's, and is not guarded.
       * Nothing listens on port 9, so a refresh the guard let through
       * fails there. *)
      let prior = Option.value (Sys.getenv_opt "VOXGIG_GETONLY_GUARD") ~default:"" in
      Unix.putenv "VOXGIG_GETONLY_GUARD" "TRUE";
      let res = direct (Sdk_client.make (at_path (keyed_or (jo [
          ("base", Str "http://127.0.0.1:9/api");
          ("feature", jo [("secrets", jo (("active", Bool true) :: grant_opts ()))])])))) in
      Unix.putenv "VOXGIG_GETONLY_GUARD" prior;
      check ("grant: a GET-only run refuses the refresh before anything is sent: " ^ res_err res)
        (not (res_ok res)
         && contains (res_err res) "[GET-ONLY GUARD] blocked POST /api/auth/token");
      incr getonly;

      (* Refreshed, refused, and the second refresh fails: the refusal is the
       * answer. Then the first refresh fails. *)
      let (r, fetch) = recorder () in
      serve ~fail:2 r (fun _ -> 401);
      let client = live fetch (grant_opts ()) in
      let failed = direct client in
      check_int "grant: refreshed, then the second refresh failed" (List.length (token_calls r)) 2;
      check "grant: the refusal is the answer" (not (res_ok failed));
      let (rb, brokenfetch) = recorder () in
      serve ~fail:1 rb (fun _ -> 200);
      let broken = direct (live brokenfetch (grant_opts ())) in
      check "grant: a failed first refresh is the error"
        (not (res_ok broken) && contains (res_err broken) "token exchange failed: 500");

      let basic = base64_encode pair in
      let rootctx = match client.cl_rootctx with Some c -> c | None -> failwith "no root context" in
      let cleaned = (cu rootctx).u_clean rootctx
          (Str ("id " ^ clientid ^ ", secret " ^ clientsecret ^ ", basic " ^ basic)) in
      let surfaces = [ stringify (client_options client); stringify failed; stringify broken;
                       res_err broken; stringify cleaned ] in
      let leaks = List.length (List.filter (fun s ->
          List.exists (contains s) [clientid; clientsecret; basic]) surfaces) in
      check_int "grant: no client credential is carried out" leaks 0;

      Printf.printf "secrets: client credentials grant refreshed %d token(s), renewed %d on a \
                     refusal and %d on expiry, refused %d under GET-only, %d leak(s)\n"
        !refreshed !refusal !expiry !getonly leaks);

  ()

(* An API that refuses every request, and a token endpoint selling ACCESS01 and on. *)
let refusing () : recorder * value =
  let (r, fetch) = recorder () in
  r.reply <- Some (fun _ url _ ->
      if is_token url then
        ok200 (jo [("access_token", Str ("ACCESS0" ^ string_of_int (List.length (token_calls r))))])
      else status_res 401 (jo [("id", Str "r01")]));
  (r, fetch)

(* The headers a call carried as it left: a retry re-places on the same map. *)
let headers_of (call : value) : value =
  match getp call "headers" with Map _ as h -> h | _ -> empty_map ()

(* What it carried under a scheme, where that scheme places it. *)
let carried (call : value) (scheme : value) : value =
  found (match getp call "url" with Str u -> u | _ -> "") (headers_of call) scheme

let shown_call (call : value) : string =
  stringify (getp call "url") ^ " " ^ stringify (headers_of call)

(* ---------------------------------------------------------------------- *)
(* beside a credential the caller set                                     *)
(* ---------------------------------------------------------------------- *)

let states = ["option"; "empty"; "key"; "token"]

(* A client: the key as its option with the feature off, or the feature on with
 * a chain that resolves nothing, the key, or a refresh token that gets one. *)
let client_in (fetch : value) (state : string) (sdkopts : (string * value) list) : sdk_client =
  match state with
  | "option" -> inactive ~sdkopts:(with_cred ~key:"HELDKEY01" ~pass:"PASS01" sdkopts) fetch
  | "key" ->
    live ~sdkopts fetch [("providers", ja [memory [(env_key (cred_id ()), Str "HELDKEY01")]])]
  | "token" ->
    live ~sdkopts fetch
      [("providers", ja [memory ~name:"refresh" [("REFRESH_TOKEN", Str "R1")]]);
       ("name", Str "refresh_token"); ("exchange", jo [("active", Bool true)])]
  | _ -> live ~sdkopts fetch [("providers", ja [])]

(* A value that went out as a credential is one the cleaned copies mask. *)
let registered (client : sdk_client) (v : string) : bool =
  match client.cl_rootctx with
  | Some root -> not (substr_contains (stringify (client.cl_utility.u_clean root (jo [("probe", Str v)]))) v)
  | None -> failwith "a client has no root context"

(* An operation that declares the scheme's name as an argument, which its match
 * gives or not, through the steps it takes to its response. *)
let operate ?(given : (string * value) list = []) (client : sdk_client) (scheme : value) : unit =
  let u = client.cl_utility in
  let where = where_of scheme and name = Str (sent_as scheme) in
  let point = jo [("parts", ja [Str "thing"]);
                  ("args", jo [("params", ja []);
                               (where, ja [jo [("name", name); ("orig", name); ("kind", Str where)]])]);
                  ("params", ja []); ("alias", jo []); ("transform", jo [])] in
  let ctx = u.u_make_context
      { (Sdk_make_context.default_ctxspec ()) with
        cs_opname = Some "load"; cs_point = Some point; cs_reqmatch = Some (jo given) } client.cl_rootctx in
  let step (_, err) = match err with Some e -> failwith e.err_msg | None -> () in
  step (u.u_make_spec ctx);
  step (u.u_make_request ctx)

let () =
  test "caller.what_a_call_passes_itself_goes_out_as_passed_and_its_refusal_refreshes_nothing" (fun () ->
      let own = ref 0 and kept = ref 0 in
      List.iter (fun state ->
          List.iter (fun ((at, v) as way) ->
              let (r, fetch) = refusing () in
              let client = client_in fetch state [] in
              List.iter (fun (key, part) ->
                  let args = jo [("path", Str "/thing"); ("method", Str "GET")] in
                  setp args key part;
                  ignore (Sdk_client.direct client args))
                (if "query" = credin
                 then [("query", jo [(credname, Str "OWN01")]); ("path", Str ("/thing?" ^ credname ^ "=OWN01"))]
                 else [("ctrl", jo [(at, v)]); (at, v)]);
              (* A query argument is not the call's own. *)
              let argued = "query" <> credin in
              if argued then operate ~given:[(credname, Str "OWN01")] client owned;

              check_int (state ^ ": no token refreshed") (List.length (token_calls r)) 0;
              check_int (state ^ ": no refusal retried") (List.length (api_calls r)) (if argued then 3 else 2);
              List.iter (fun call ->
                  incr own;
                  check (state ^ ": " ^ shown_way way ^ ": " ^ shown_call call)
                    (veq (carried call owned) (Str "OWN01"));
                  incr kept) (api_calls r)) (ways owned "OWN01")) states;
      Printf.printf "secrets: the call's own %s kept on %d of %d request(s)\n" credin !kept !own);

  test "caller.what_the_client_sets_gives_way_to_a_credential_the_client_holds_and_to_nothing_else" (fun () ->
      let sent = ref 0 and replaced = ref 0 in
      (* A query argument does as the client's own parameter. *)
      let argued = if "query" = credin then [([], [(credname, Str "OWN01")])] else [] in
      let cases = List.map (fun way -> ([way], [])) (ways owned "OWN01") @ argued in
      List.iter (fun on ->
          List.iter (fun state ->
              List.iter (fun (set, given) ->
                  let (r, fetch) = refusing () in
                  let client = client_in fetch state (set @ (if on then [] else [("auth", auth_off ())])) in
                  operate ~given client owned;

                  let which = Printf.sprintf "auth %s, %s: %s" (if on then "on" else "off") state
                      (String.concat ", " (List.map shown_way set)) in
                  let refreshed = on && "token" = state in
                  let held = on && "empty" <> state in
                  check_int (which ^ ": tokens") (List.length (token_calls r)) (if refreshed then 2 else 0);
                  check_int (which ^ ": requests") (List.length (api_calls r)) (if refreshed then 2 else 1);
                  List.iteri (fun i call ->
                      let secret = if "option" = state then "PASS01" else "" in
                      let key = if refreshed then "ACCESS0" ^ string_of_int (1 + i) else "HELDKEY01" in
                      check (which ^ ": " ^ shown_call call)
                        (if held then credential_is ~secret (carried call owned) key
                         else veq (carried call owned) (Str "OWN01"));
                      incr (if held then replaced else sent)) (api_calls r);
                  check (which ^ ": registered") ([] = given || held <> registered client "OWN01"))
                cases) states) [true; false];
      Printf.printf "secrets: the client's %s sent on %d request(s), replaced on %d\n" credin !sent !replaced)

(* With the feature active the auth step leaves no mark, since the
 * credential is placed later, at the transport: a refusal reads as the server
 * sent it. *)
let () =
  calling "active.a_refusal_reads_bare" (fun () ->
      let bare (msg : string) : bool =
        let at = "request: 401: " in
        let la = String.length at and lm = String.length msg in
        let rec find i = if i + la > lm then None
          else if String.sub msg i la = at then Some (i + la) else find (i + 1) in
        match find 0 with
        | Some j -> not (String.contains (String.sub msg j (lm - j)) ':')
        | None -> false in
      let refused (fopts : (string * value) list) : recorder * bool =
        let (r, fetch) = refusing () in
        let msg = match drive_entity (live fetch fopts) r with Error m -> m | Ok () -> "" in
        if not (bare msg) then print_endline ("expected a bare message, got: " ^ msg);
        check "the refusal reads as the server sent it" (bare msg);
        (r, bare msg) in
      let seen = Array.make 3 0 in

      let (r, ok) = refused [("providers", ja [memory [(env_key (cred_id ()), Str "BAREKEY01")]])] in
      check "resolved: the chain's key was sent" (credential_is (auth_of r 0) "BAREKEY01");
      if ok then seen.(0) <- seen.(0) + 1;

      let (r, ok) = refused [("providers", ja [memory ~name:"refresh" [("REFRESH_TOKEN", Str "BAREREFRESH01")]]);
                             ("name", Str "refresh_token"); ("exchange", jo [("active", Bool true)])] in
      check_int "refreshed: the first refresh and one on the refusal" (List.length (token_calls r)) 2;
      check_int "refreshed: retried once" (List.length (api_calls r)) 2;
      check "refreshed: the retry's token" (credential_is (auth_of r 1) "ACCESS02");
      if ok then seen.(1) <- seen.(1) + 1;

      let (r, ok) = refused [("providers", ja [memory [("OTHER", Str "x")]])] in
      check "none: nothing resolved, yet a credential went out" (absent (auth_of r 0));
      if ok then seen.(2) <- seen.(2) + 1;

      Printf.printf "secrets: 401 bare with a resolved credential: %d, after a refresh: %d, with none: %d\n"
        seen.(0) seen.(1) seen.(2))

(* Off by the config where it declares no auth, else by `auth.active: false`:
 * either way the feature places no credential, refreshes no token and retries
 * nothing. An unnamed exchange names its secret as with auth on, by the
 * scheme's credential option, or not at all where the API declares no
 * scheme. *)
let () =
  Testutil.test "secrets.auth_off.places_no_credential_and_refreshes_no_token" (fun () ->
      let off = if places_credential then [("auth", auth_off ())] else [] in
      let secrets = ["OFFKEY01"; "OFFKEY02"; "OFFREFRESH01"; "ACCESS01"] in
      (* The credential prepare_auth places, or a header or the URL holding a secret. *)
      let carries (c : value) : bool =
        let held = (match getp c "url" with Str u -> [u] | _ -> [])
                   @ (match getp (getp c "fetchdef") "headers" with
                       | Map _ as h -> List.filter_map (fun k -> match getp h k with
                           | Str v -> Some v
                           | _ -> None) (keysof h)
                       | _ -> []) in
        not (absent (getp c "auth"))
        || List.exists (fun v -> List.exists (contains v) secrets) held in
      let sent = ref [] and refreshed = ref 0 and unnamed = ref 0 in
      let refresh = ("providers", ja [memory ~name:"refresh" [("REFRESH_TOKEN", Str "OFFREFRESH01")]]) in
      List.iter (fun (what, sdkopts, fopts, status) ->
          let (r, fetch) = recorder () in
          r.reply <- Some (fun _ url _ ->
              if is_token url then ok200 (jo [("access_token", Str "ACCESS01")])
              else status_res status (jo [("id", Str "r01")]));
          let client = live ~sdkopts:(sdkopts @ off) fetch fopts in
          ignore (direct client);
          check_int (what ^ ": one request, not retried") (List.length (api_calls r)) 1;
          check_int (what ^ ": no token refreshed") (List.length (token_calls r)) 0;
          check (what ^ ": no credential sent") (not (List.exists carries (api_calls r)));
          sent := !sent @ api_calls r;
          refreshed := !refreshed + List.length (token_calls r);
          if String.starts_with ~prefix:"an unnamed" what then incr unnamed)
        [ ("a key the chain resolves", [], [("providers", ja [working "OFFKEY01"])], 200);
          ("an explicit credential", with_cred ~key:"OFFKEY02" [], [], 200);
          ("a refusal", [], [refresh; ("name", Str "refresh_token");
                             ("exchange", jo [("active", Bool true)])], 401);
          ("an unnamed refresh exchange", [("refresh", Str "OFFREFRESH01")],
           [("exchange", jo [("active", Bool true)])], 401);
          ("an unnamed client credentials exchange",
           [("client", jo [("id", Str "OFFKEY01"); ("secret", Str "OFFKEY02")])],
           [("exchange", jo [("active", Bool true); ("grant", Str "client_credentials")])], 401) ];
      Printf.printf "secrets: auth off by %s: %d request(s), %d credential(s), %d token(s)\n"
        (if places_credential then "option" else "config")
        (List.length !sent) (List.length (List.filter carries !sent)) !refreshed;
      Printf.printf "secrets: auth off with an unnamed exchange: %d client(s) built\n" !unnamed)

(* ---------------------------------------------------------------------- *)
(* sets of schemes                                                        *)
(* ---------------------------------------------------------------------- *)

(* What the set tests asked of the chain, printed once every case has run:
 * records, sets of several schemes, Basic sets, signing sets, client sets,
 * refresh tokens by their own id and by the credential's name, values given
 * in code, scopes sent, sets asked again, and the caller's credential beside
 * a set, given way to another and gone out alone. *)
let set_seen = Array.make 13 0
let saw (at : int) (n : int) : unit = set_seen.(at) <- set_seen.(at) + n

(* A set test whose set this SDK lacks says so by name, and passes. *)
let set_skip (why : string) : unit = print_endline ("SKIP secrets: " ^ why)

let alone (set : value) (kind : string) : bool =
  match schemes_of set with [one] -> getp one "kind" = Str kind | _ -> false

let exchanging (set : value) (kind : string) : bool =
  alone set kind && (match getp (List.hd (schemes_of set)) "exchange" with Map _ -> true | _ -> false)

let raw_kinds = [Str "apikey"; Str "bearer"]
let refreshing_kinds = [Str "client"; Str "refresh"]

let several_keys (set : value) : bool =
  let members = schemes_of set in
  List.length members > 1 && List.for_all (fun m -> List.mem (getp m "kind") raw_kinds) members

(* Whether each record of a set has an environment name of its own. *)
let apart (set : value) : bool =
  let keys = List.map env_key (set_ids set) in
  List.length (List.sort_uniq compare keys) = List.length keys

let index_in (ids : string list) (id : string) : int =
  let rec at i = function [] -> -1 | x :: rest -> if x = id then i else at (i + 1) rest in
  at 0 ids

(* A field of a form body, decoded. *)
let form_field (body : string) (key : string) : string option =
  let decode s = pct_decode (String.map (fun c -> if '+' = c then ' ' else c) s) in
  List.find_map (fun pair ->
      let (k, v) = split_at '=' pair in
      if decode k = key then Some (decode v) else None)
    (String.split_on_char '&' body)

let text_at (v : value) (path : string) : string = match getpath_s v path with Str s -> s | _ -> ""

let formed (scheme : value) (v : string) : value =
  let prefix = text_at scheme "auth.prefix" in
  Str (if "header" = where_of scheme && prefix <> "" then prefix ^ " " ^ v else v)

(* Options naming the set, with each value at its option. *)
let named_set (set : value) (entries : (string * string) list) : value =
  let opts = jo [("auth", jo [("scheme", getp set "name")])] in
  List.iter (fun (id, v) -> place opts (id_home id) (Str v)) entries;
  opts

let secrets_on (fopts : (string * value) list) : value =
  jo [("secrets", jo (("active", Bool true) :: fopts))]

(* A live client of these options as written, sending through the fetch given. *)
let set_client (fetch : value) (base : string) (opts : value) : sdk_client =
  setp opts "base" (Str base);
  setp opts "system" (jo [("fetch", fetch)]);
  Sdk_client.make (at_path opts)

(* A recorder whose API answers these statuses in turn and whose token
 * endpoint, at this path, sells ACCESS01 under the response field. *)
let grant_recorder (api : int list) (path : string) (field : string) : recorder * value * (value -> bool) =
  let (r, fetch) = recorder () in
  let refreshes c = String.ends_with ~suffix:path (url_path (match getp c "url" with Str u -> u | _ -> "")) in
  r.reply <- Some (fun _ url _ ->
      if String.ends_with ~suffix:path (url_path url) then ok200 (jo [(field, Str "ACCESS01")])
      else
        let n = List.length (List.filter (fun c -> not (refreshes c)) !(r.calls)) in
        status_res (List.nth api (min n (List.length api) - 1)) (jo [("id", Str "r01")]));
  (r, fetch, refreshes)

let exchange_field (exchange : value) : string =
  match getp exchange "response" with Str f when f <> "" -> f | _ -> "access_token"

(* The signature a client of the set sends, signing in test mode with the
 * seams fixed, with the headers of each request kept in sent. *)
let signed_by (sent : value list ref) (set : value) (header : string) (opts : value) : value =
  let before = List.length !sent in
  let fetch = Func (fun _ args _ _ ->
      let fd = match args with List l -> (match !l with _ :: fd :: _ -> fd | _ -> Noval) | _ -> Noval in
      sent := !sent @ [clone (getp fd "headers")];
      jo [("status", Num 200.); ("statusText", Str "OK");
          ("headers", jo [("content-type", Str "application/json")]);
          ("body", Str "{}"); ("json", json_thunk (empty_map ()))]) in
  let feature = match getp opts "feature" with Map _ as m -> m | _ -> empty_map () in
  setp feature "hmac" (jo [("active", Bool true)]);
  (match getpath_s (Sdk_config.make_config ()) "feature.test" with
   | Map _ -> setp feature "test" (jo [("active", Bool false)])
   | _ -> ());
  setp opts "feature" feature;
  setp opts "test" (jo [("active", Bool true)]);
  setp opts "base" (Str "http://sign.test");
  setp opts "path" (jo [("prefix", Str ""); ("suffix", Str "")]);
  place opts (id_home "auth.scheme") (getp set "name");
  setp opts "system" (jo [("fetch", fetch); ("now", Num 1664932648.); ("nonce", Str "n0")]);
  let client = Sdk_client.make (at_path opts) in
  ignore (Sdk_client.direct client (jo [("method", Str "GET"); ("path", Str "/thing")]));
  match List.nth_opt !sent before with
  | Some (Map _ as headers) -> Sdk_features.header_ci headers header
  | _ -> Noval

let () =
  (* Records that meet as environment names share a variable there. *)
  test "sets.each_record_of_a_set_of_several_schemes_is_asked_by_its_own_id" (fun () ->
      match List.find_opt (fun set -> several_keys set && apart set) (sets ()) with
      | None -> set_skip "no set of this SDK sends several schemes that each place a key"
      | Some set ->
        let ids = set_ids set in
        let value_of id =
          let rec at i = function [] -> -1 | x :: rest -> if x = id then i else at (i + 1) rest in
          "CHAINED0" ^ string_of_int (at 0 ids) in
        let (r, fetch) = recorder () in
        let opts = named_set set [] in
        setp opts "feature" (secrets_on [("providers", ja [memory (List.map (fun id ->
            (env_key id, Str (value_of id))) ids)])]);
        let res = direct (set_client fetch "http://secrets.test/api" opts) in
        check ("ok: " ^ res_err res) (res_ok res);
        (match api_calls r with
         | call :: _ ->
           List.iter (fun scheme ->
               let want = formed scheme (value_of (List.hd (slot_ids scheme))) in
               check ("each record: " ^ stringify (carried call scheme) ^ " for " ^ stringify (getp scheme "name"))
                 (veq (carried call scheme) want)) (schemes_of set)
         | [] -> failwith "each record: no request was sent");
        saw 0 (List.length ids);
        saw 1 1);

  test "sets.feature_secrets_name_is_refused_where_the_set_asks_for_several_records" (fun () ->
      match List.find_opt (fun set -> List.length (schemes_of set) > 1) (sets ()) with
      | None -> set_skip "every set of this SDK holds one scheme"
      | Some set ->
        let opts = named_set set [] in
        setp opts "feature" (secrets_on [("providers", ja []); ("name", Str "zzname")]);
        (match Sdk_client.test_with Noval (at_path opts) with
         | _ -> failwith "secrets_name: a name for several records built a client"
         | exception Sdk_error_exc e ->
           check_str ("secrets_name: " ^ e.err_msg) e.err_code "secrets_name";
           check ("secrets_name names the set: " ^ e.err_msg)
             (contains e.err_msg ("'" ^ text_at set "name" ^ "'"))));

  test "sets.a_basic_set_asks_the_chain_for_its_user_and_its_password_by_their_ids" (fun () ->
      match List.find_opt (fun set -> alone set "basic") (sets ()) with
      | None -> set_skip "no set of this SDK sends HTTP Basic alone"
      | Some set ->
        let scheme = List.hd (schemes_of set) in
        (match slot_ids scheme with
         | user :: pass :: _ ->
           let (r, fetch) = recorder () in
           let opts = named_set set [] in
           setp opts "feature" (secrets_on [("providers", ja [memory [
               (env_key user, Str "CHAINUSER01"); (env_key pass, Str "CHAINPASS01")]])]);
           let res = direct (set_client fetch "http://secrets.test/api" opts) in
           check ("ok: " ^ res_err res) (res_ok res);
           (match api_calls r with
            | call :: _ ->
              check ("basic: " ^ stringify (carried call scheme))
                (veq (carried call scheme) (formed scheme (base64_encode "CHAINUSER01:CHAINPASS01")))
            | [] -> failwith "basic: no request was sent");
           saw 0 2;
           saw 2 1
         | _ -> failwith "basic: the scheme binds no user and password"));

  test "sets.the_signer_asks_the_chain_for_its_key_by_each_records_id" (fun () ->
      let set = List.find_opt (fun set -> alone set "hmac") (sets ()) in
      match set, getpath_s (Sdk_config.make_config ()) "feature.hmac" with
      | Some set, Map _ ->
        let scheme = List.hd (schemes_of set) in
        (match slot_ids scheme with
         | id :: secret :: _ ->
           let header = String.lowercase_ascii
               (match text_at scheme "hmac.header" with "" -> "authorization" | h -> h) in
           let sent = ref [] in
           let signed = signed_by sent set header in
           let given = signed (named_set set [(id, "SIGNID01"); (secret, "SIGNSECRET01")]) in
           let withchain = named_set set [] in
           setp withchain "feature" (secrets_on [("providers", ja [memory [
               (env_key id, Str "SIGNID01"); (env_key secret, Str "SIGNSECRET01")]])]);
           let chained = signed withchain in
           (* With the exchange on, the set has no scheme to place a refreshed
            * token: it refreshes none, and its request goes out signed as before. *)
           let exchanging = named_set set [(id, "SIGNID01"); (secret, "SIGNSECRET01")] in
           setp exchanging "refresh" (Str "REFRESH01");
           setp exchanging "feature" (secrets_on [("exchange", jo [("active", Bool true)])]);
           let exchanged = signed exchanging in
           check "the signer signed with its key given" (match given with Str g -> g <> "" | _ -> false);
           check ("the signer signed alike from the chain: " ^ stringify chained) (veq chained given);
           check ("with the exchange on, the signing set did not sign as without it: " ^ stringify exchanged)
             (veq exchanged given);
           let beside = List.concat_map (fun headers ->
               List.filter (fun name ->
                   let lower = String.lowercase_ascii name in
                   let held = match getp headers name with Str v -> v | _ -> "" in
                   lower <> header
                   && ("authorization" = lower
                       || List.exists (contains held) ["SIGNID01"; "SIGNSECRET01"; "ACCESS"]))
                 (keysof headers)) !sent in
           check_int "the signer: one request of each client" (List.length !sent) 3;
           check ("a header beside the signature carried a credential: " ^ String.concat ", " beside)
             ([] = beside);
           Printf.printf "secrets: signed %d request(s) in %s, %d credential header(s) beside it\n"
             (List.length !sent) header (List.length beside);
           saw 0 2;
           saw 3 1
         | _ -> failwith "signer: the scheme binds no id and secret")
      | _ -> set_skip "no set of this SDK signs alone with the hmac feature generated");

  test "sets.a_client_scheme_spends_the_callers_token_first_then_refreshes_with_its_declared_exchange" (fun () ->
      match List.find_opt (fun set -> exchanging set "client") (sets ()) with
      | None -> set_skip "no set of this SDK sends a client credentials scheme with a declared exchange"
      | Some set ->
        let scheme = List.hd (schemes_of set) in
        let exchange = getp scheme "exchange" in
        let (r, fetch, refreshes) = grant_recorder [401; 200] (exchange_path exchange) (exchange_field exchange) in
        let opts = named_set set [(text_at scheme "slot.token", "CALLER01"); (text_at scheme "slot.id", "CLIENT01");
                                  (text_at scheme "slot.secret", "SECRET01")] in
        setp opts "feature" (secrets_on [("providers", ja []); ("exchange", jo [("active", Bool true)])]);
        let res = direct (set_client fetch "http://grant.test/api" opts) in
        check ("ok: " ^ res_err res) (res_ok res);
        let api = List.filter (fun c -> not (refreshes c)) !(r.calls) in
        let refreshed = List.filter refreshes !(r.calls) in
        check_int "client: the refused request and its retry" (List.length api) 2;
        check_int "client: one refresh, on the refusal" (List.length refreshed) 1;
        (match api, refreshed with
         | [first; second], [sent] ->
           check "client: the caller's token went first" (veq (carried first scheme) (formed scheme "CALLER01"));
           check "client: the refreshed token went on the retry" (veq (carried second scheme) (formed scheme "ACCESS01"));
           (match getp exchange "url" with
            | Str url -> check ("client: refreshed at " ^ url) (getp sent "url" = Str url)
            | _ -> ());
           check "client: the grant" (match getp (getp sent "fetchdef") "body" with
               | Str b -> String.starts_with ~prefix:"grant_type=client_credentials" b | _ -> false);
           check "client: the client's own Basic credentials"
             (Sdk_features.header_ci (headers_of sent) "authorization"
              = Str ("Basic " ^ base64_encode "CLIENT01:SECRET01"))
         | _ -> ());
        saw 4 1);

  test "sets.a_refresh_scheme_asks_the_chain_for_its_refresh_token_by_that_records_id" (fun () ->
      match List.find_opt (fun set ->
          exchanging set "refresh" && text_at (List.hd (schemes_of set)) "slot.refresh" <> "") (sets ()) with
      | None -> set_skip "no set of this SDK sends a refresh scheme with a declared exchange"
      | Some set ->
        let scheme = List.hd (schemes_of set) in
        let exchange = getp scheme "exchange" in
        let tok = text_at scheme "slot.token" and refresh = text_at scheme "slot.refresh" in
        let field = match getp exchange "request" with Str f when f <> "" -> f | _ -> "refresh_token" in
        let refreshed held =
          let (r, fetch, refreshes) = grant_recorder [401; 200] (exchange_path exchange) (exchange_field exchange) in
          let opts = named_set set [(tok, "CALLER01")] in
          setp opts "feature" (secrets_on [("providers", ja [memory held]); ("exchange", jo [("active", Bool true)])]);
          let res = direct (set_client fetch "http://grant.test/api" opts) in
          check ("ok: " ^ res_err res) (res_ok res);
          let api = List.filter (fun c -> not (refreshes c)) !(r.calls) in
          check_int "refresh: the refused request and its retry" (List.length api) 2;
          (match api with
           | [first; second] ->
             check "refresh: the caller's token went first" (veq (carried first scheme) (formed scheme "CALLER01"));
             check "refresh: the refreshed token went on the retry" (veq (carried second scheme) (formed scheme "ACCESS01"))
           | _ -> ());
          match List.filter refreshes !(r.calls) with
          | [sent] -> (match getp (getp sent "fetchdef") "body" with
              | Str b -> (try getp (Sdk_json.json_read b) field with _ -> Noval)
              | _ -> Noval)
          | other -> failwith ("refresh: expected one refresh, on the refusal, saw " ^ string_of_int (List.length other)) in
        check "refresh: asked by its own id"
          (refreshed [(env_key refresh, Str "CHAINREFRESH01"); (env_key tok, Str "WRONGREFRESH01")] = Str "CHAINREFRESH01");
        saw 5 1;
        (* Where the chain holds it under the credential's name alone, as 5.1.0
         * asked for it, the exchange still finds it. *)
        check "refresh: else by the credential's name" (refreshed [(env_key tok, Str "OLDREFRESH01")] = Str "OLDREFRESH01");
        saw 6 1);

  (* The feature places what it resolved at the transport, so the wire is read. *)
  test "sets.each_value_given_in_code_reaches_its_own_scheme_where_two_records_meet_as_environment_names" (fun () ->
      match List.find_opt (fun set -> several_keys set && not (apart set)) (sets ()) with
      | None -> set_skip "no set of this SDK sends two keys whose records meet as environment names"
      | Some set ->
        let ids = set_ids set in
        let value_of id = "GIVEN0" ^ string_of_int (index_in ids id) in
        let (r, fetch) = recorder () in
        let opts = named_set set (List.map (fun id -> (id, value_of id)) ids) in
        setp opts "feature" (secrets_on [("providers", ja [])]);
        let res = direct (set_client fetch "http://secrets.test/api" opts) in
        check ("ok: " ^ res_err res) (res_ok res);
        (match api_calls r with
         | call :: _ ->
           List.iter (fun scheme ->
               let want = formed scheme (value_of (List.hd (slot_ids scheme))) in
               check ("each value: " ^ stringify (carried call scheme) ^ " for " ^ stringify (getp scheme "name"))
                 (veq (carried call scheme) want)) (schemes_of set)
         | [] -> failwith "each value: no request was sent");
        saw 7 (List.length ids));

  test "sets.each_client_scheme_asks_for_its_token_with_the_scope_its_own_exchange_declares" (fun () ->
      match List.filter (fun set ->
          alone set "client" && text_at (List.hd (schemes_of set)) "exchange.scope" <> "") (sets ()) with
      | [] -> set_skip "no set of this SDK sends a client scheme whose exchange declares a scope"
      | found ->
        List.iter (fun set ->
            let scheme = List.hd (schemes_of set) in
            let exchange = getp scheme "exchange" in
            let (r, fetch, refreshes) = grant_recorder [200] (exchange_path exchange) (exchange_field exchange) in
            let opts = named_set set [(text_at scheme "slot.id", "CLIENT01"); (text_at scheme "slot.secret", "SECRET01")] in
            setp opts "feature" (secrets_on [("providers", ja []); ("exchange", jo [("active", Bool true)])]);
            let res = direct (set_client fetch "http://grant.test/api" opts) in
            check ("ok: " ^ res_err res) (res_ok res);
            (match List.filter refreshes !(r.calls) with
             | [sent] ->
               let body = match getp (getp sent "fetchdef") "body" with Str b -> b | _ -> "" in
               check_str ("scope: " ^ text_at set "name" ^ ": " ^ body)
                 (Option.value (form_field body "scope") ~default:"") (text_at exchange "scope")
             | other -> failwith ("scope: expected one refresh, saw " ^ string_of_int (List.length other)));
            saw 8 1) found);

  test "sets.a_set_the_chain_resolves_in_part_is_asked_again_on_the_next_request" (fun () ->
      match List.filter (fun set ->
          let members = schemes_of set in
          List.length members = 2
          && List.exists (fun m -> List.mem (getp m "kind") refreshing_kinds
                                   && (match getp m "exchange" with Map _ -> true | _ -> false)) members
          && List.exists (fun m -> List.mem (getp m "kind") raw_kinds) members) (sets ()) with
      | [] -> set_skip "no set of this SDK sends a key beside a scheme that refreshes its token"
      | found ->
        List.iter (fun set ->
            let members = schemes_of set in
            let refresher = List.find (fun m -> List.mem (getp m "kind") refreshing_kinds) members in
            let key = List.find (fun m -> List.mem (getp m "kind") raw_kinds) members in
            let exchange = getp refresher "exchange" in
            let name = text_at set "name" in
            let given = if getp refresher "kind" = Str "client"
              then [(text_at refresher "slot.id", "CLIENT01"); (text_at refresher "slot.secret", "SECRET01")]
              else [(text_at refresher "slot.refresh", "REFRESH01")] in
            (* OCaml cannot unset an environment variable, so the chain's value
             * changes between the requests in a provider of the case's own. *)
            let late = ref Null in
            let keyid = List.hd (slot_ids key) in
            let provider = vfunc1 (fun asked -> if asked = Str keyid then !late else Null) in
            let (r, fetch, refreshes) = grant_recorder [200] (exchange_path exchange) (exchange_field exchange) in
            let opts = named_set set given in
            setp opts "feature" (secrets_on [("providers", ja [provider]); ("exchange", jo [("active", Bool true)])]);
            let client = set_client fetch "http://grant.test/api" opts in
            let first = Sdk_client.direct client (jo [("path", Str "/one"); ("method", Str "GET")]) in
            late := Str "LATEKEY01";
            let second = Sdk_client.direct client (jo [("path", Str "/two"); ("method", Str "GET")]) in
            check (name ^ ": ok: " ^ res_err first) (res_ok first);
            check (name ^ ": ok: " ^ res_err second) (res_ok second);
            (match List.filter (fun c -> not (refreshes c)) !(r.calls) with
             | [one; two] ->
               check (name ^ ": the first request carried no key: " ^ stringify (carried one key))
                 (is_nullish (carried one key));
               check (name ^ ": the second request: " ^ stringify (carried two key))
                 (veq (carried two key) (formed key "LATEKEY01"));
               check (name ^ ": the refreshed token: " ^ stringify (carried two refresher))
                 (veq (carried two refresher) (formed refresher "ACCESS01"))
             | other -> failwith (name ^ ": expected two requests, saw " ^ string_of_int (List.length other)));
            saw 9 1) found);

  (* As the auth step has it for the options' own credentials: what the caller
   * sets stands in for the scheme it names, and under the first set's name
   * gives way to another set the chain resolves. *)
  test "sets.what_the_caller_sets_goes_out_beside_a_set_the_chain_resolves_in_part_and_not_beside_another" (fun () ->
      let first = match sets () with set :: _ -> placers set | [] -> [] in
      let raw = List.filter (fun set ->
          apart set && List.for_all (fun m -> List.mem (getp m "kind") raw_kinds) (schemes_of set)) (sets ()) in
      let several = List.filter (fun set -> List.length (schemes_of set) > 1) raw in
      let others = List.filter (fun set -> [] <> first && not (shares_name first (schemes_of set))) raw in
      if [] = several && [] = others then
        set_skip "no set of this SDK leaves a name for the caller to set"
      else begin
        (* The one request of a client of a set, with what the caller set and a
         * chain that holds these options. *)
        let called set scheme (at, v) ids =
          let (r, fetch) = recorder () in
          let opts = named_set set [] in
          place opts at v;
          setp opts "feature" (secrets_on [("providers", ja [memory (List.map (fun id ->
              (env_key id, Str "CHAINED01")) ids)])]);
          operate (set_client fetch "http://secrets.test/api" opts) scheme;
          match api_calls r with
          | [call] -> call
          | calls -> failwith ("sets: expected one request, saw " ^ string_of_int (List.length calls)) in
        List.iter (fun set ->
            let held = schemes_of set in
            List.iteri (fun i scheme ->
                let rest = List.filteri (fun j _ -> i <> j) held in
                List.iter (fun way ->
                    let call = called set scheme way (List.concat_map slot_ids rest) in
                    let label = shown_way way ^ ": " ^ shown_call call in
                    check label (veq (carried call scheme) (Str "CALLER01"));
                    List.iter (fun other ->
                        check label (veq (carried call other) (formed other "CHAINED01"))) rest;
                    saw 10 1) (ways scheme "CALLER01")) held) several;
        List.iter (fun set ->
            List.iter (fun scheme ->
                List.iter (fun way ->
                    let call = called set scheme way (set_ids set) in
                    check (shown_way way ^ " beside the set: " ^ shown_call call) (is_noval (carried call scheme));
                    saw 11 1;
                    let call = called set scheme way [] in
                    check (shown_way way ^ ": " ^ shown_call call) (veq (carried call scheme) (Str "CALLER01"));
                    saw 12 1) (ways scheme "CALLER01")) first) others
      end)

let () =
  if places_credential && not keyless then begin
    Printf.printf "secrets: sets asked the chain for %d record(s) of %d set(s) of several schemes, %d Basic set(s) and %d signing set(s), and spent the caller's token first in %d client set(s)\n"
      set_seen.(0) set_seen.(1) set_seen.(2) set_seen.(3) set_seen.(4);
    Printf.printf "secrets: refresh sets asked the chain for the refresh token by its own id in %d set(s), and by the credential's name where that held none in %d\n"
      set_seen.(5) set_seen.(6);
    Printf.printf "secrets: %d value(s) given in code reached their own scheme, %d token request(s) carried their scheme's scope, and %d set(s) resolved in part were asked again\n"
      set_seen.(7) set_seen.(8) set_seen.(9);
    Printf.printf "secrets: the caller's credential went out beside %d set(s) resolved in part, gave way to %d other set(s), and went out for %d that resolved none\n"
      set_seen.(10) set_seen.(11) set_seen.(12)
  end

(* Printed from EXECUTIONS, for the generator's lane. *)
let () = Printf.printf "feature.secrets: ran %d check(s)\n" !ran

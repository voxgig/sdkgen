(* Behavioural tests for the secrets feature (vendored @voxgig/sekreto).
 *
 * The contract under test: the `apikey` OPTION keeps its exact old meaning
 * and always wins, because the feature seats it FIRST in the provider chain
 * (a `memory` store named `options`) - explicit-beats-lookup falls out of
 * sekreto's first-hit rule rather than from special-case logic. With the
 * feature inactive nothing changes at all. With it active and the option
 * unset, the chain supplies the credential instead.
 *
 * THE SHAPE OF EVERY FAIL-CLOSED CASE HERE, and why. A test that passes
 * whether or not the thing it names is present is worthless, so:
 *   - the client is LIVE (Sdk_client.make), so `options.system.fetch` really
 *     is the transport and the feature's wrapper sits above it - never the
 *     test-mode mock, which replaces the fetcher and hides the seam;
 *   - every assertion reads what the RECORDER received, never the options
 *     map, which this feature never writes. The FEATURE writes the
 *     credential header (see the header-only note on placed_cred_of
 *     below), so its cases read that; the three cases where the feature is
 *     inactive or missed read whatever the generated prepare_auth placed;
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
  match getp (getp (Sdk_config.make_config ()) "options") "auth" with Map _ -> true | _ -> false

let () =
  if not places_credential then
    print_endline "SKIP secrets: this SDK's config declares no auth, so it places no credential"

(* Where the API's scheme signs, each client is pinned to one placing a key. *)
let keyless = match keyed (empty_map ()) with None -> true | Some _ -> false

let () = if places_credential && keyless then print_endline ("SKIP secrets: " ^ unkeyed)

let keyed_or (opts : value) : value = match keyed opts with Some o -> o | None -> opts

(* Executed-case count, for the line the lane reads. *)
let ran = ref 0
let test (name : string) (f : unit -> unit) : unit =
  if places_credential then begin
    if not keyless then begin
      incr ran;
      Testutil.test ("secrets." ^ name) f
    end
  end

let envprefix = "PROJECTENV_TEST_SECRETS_"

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
}

let is_token (url : string) : bool =
  let suffix = "/auth/token" in
  let lu = String.length url and ls = String.length suffix in
  lu >= ls && String.sub url (lu - ls) ls = suffix

let recorder () : recorder * value =
  let r = { calls = ref []; reply = None } in
  let fetch = Func (fun _ args _ _ ->
      let (url, fd) = match args with
        | List l -> (match !l with
            | Str u :: fd :: _ -> (u, fd)
            | Str u :: [] -> (u, Noval)
            | _ -> ("", Noval))
        | _ -> ("", Noval) in
      r.calls := !(r.calls) @ [jo [("url", Str url); ("fetchdef", fd)]];
      match r.reply with
      | Some f -> f (List.length !(r.calls)) url fd
      | None -> ok200 (jo [("id", Str "r01")])) in
  (r, fetch)

(* The API calls (not the token endpoint) the recorder saw, in order. *)
let api_calls (r : recorder) : value list =
  List.filter (fun c -> not (is_token (match getp c "url" with Str u -> u | _ -> ""))) !(r.calls)

let token_calls (r : recorder) : value list =
  List.filter (fun c -> is_token (match getp c "url" with Str u -> u | _ -> "")) !(r.calls)

(* WHERE prepare_auth PUT THE CREDENTIAL, asked of the generated module
 * rather than assumed to be a header.
 *
 * prepare_auth is GENERATED (Sdk_prepare_auth) from the API's own security
 * scheme, so it is not always a header: an apiKey-in-query API - joplin's
 * `?token=` - carries the credential in the URL, and a cookie scheme in the
 * shared `cookie` header. Reading `authorization` outright made
 * `inactive.apikey_option_behaves_as_before` a HEADER assertion, so it
 * failed on a query-placement SDK that was carrying its credential
 * perfectly well.
 *
 * KNOWN GAP, DELIBERATELY NOT PAPERED OVER HERE: the FEATURE'S own rewrite
 * (secrets_feature.ml) always writes a HEADER - the one auth.name names -
 * whatever the scheme's placement says, so on a query or cookie scheme a
 * chain-resolved secret does NOT follow the placement. Every target's
 * secrets feature does the same. The cases below that exercise the feature
 * therefore keep reading the credential header - which is what the code
 * actually does - and only the three cases where the feature is inactive or
 * missed read the placed bag. Making the feature placement-aware is a
 * separate change, across every target at once. *)

(* Percent-decoding, because make_url escapes a query value on the way in.
 * `+` is NOT treated as a space: that is form encoding, and a literal `+`
 * in a token must survive. *)
let pct_decode (s : string) : string =
  let hex c =
    if c >= '0' && c <= '9' then Char.code c - 48
    else if c >= 'a' && c <= 'f' then Char.code c - 87
    else if c >= 'A' && c <= 'F' then Char.code c - 55
    else (-1) in
  let n = String.length s in
  let buf = Buffer.create n in
  let i = ref 0 in
  while !i < n do
    if s.[!i] = '%' && !i + 2 < n && hex s.[!i + 1] >= 0 && hex s.[!i + 2] >= 0 then begin
      Buffer.add_char buf (Char.chr ((hex s.[!i + 1] * 16) + hex s.[!i + 2]));
      i := !i + 3
    end
    else (Buffer.add_char buf s.[!i]; incr i)
  done;
  Buffer.contents buf

(* The first `name=` value in a `sep`-separated list, trimmed and optionally
 * percent-decoded. Noval when the list has no such entry. *)
let pair_value ?(decode = false) (raw : string) (sep : char) (name : string) : value =
  let want = name ^ "=" in
  let wl = String.length want in
  let trim s =
    let n = String.length s in
    let b = ref 0 and e = ref n in
    while !b < !e && s.[!b] = ' ' do incr b done;
    while !e > !b && s.[!e - 1] = ' ' do decr e done;
    String.sub s !b (!e - !b) in
  let rec go = function
    | [] -> Noval
    | part :: rest ->
      let part = trim part in
      if String.length part >= wl && String.sub part 0 wl = want then
        let v = String.sub part wl (String.length part - wl) in
        Str (if decode then pct_decode v else v)
      else go rest in
  go (String.split_on_char sep raw)

(* The credential one recorded fetchdef carried, read from the bag this
 * SDK's generated prepare_auth places it in. *)
let placed_cred_of (fd : value) : value =
  let headers = getp fd "headers" in
  if Sdk_prepare_auth.cred_where = "query" then
    let url = match getp fd "url" with Str u -> u | _ -> "" in
    (match String.index_opt url '?' with
     | None -> Noval
     | Some at ->
       pair_value ~decode:true
         (String.sub url (at + 1) (String.length url - at - 1)) '&'
         Sdk_prepare_auth.cred_name)
  else if Sdk_prepare_auth.cred_where = "cookie" then
    (match headers with
     | Map _ ->
       (match Sdk_features.header_ci headers "cookie" with
        | Str raw -> pair_value raw ';' Sdk_prepare_auth.cred_name
        | _ -> Noval)
     | _ -> Noval)
  else
    (match headers with
     | Map _ -> Sdk_features.header_ci headers Sdk_prepare_auth.cred_name
     | _ -> Noval)

(* The header the credential travels in: the DEFAULT client's auth.name,
 * lower-cased as prepare_auth sends it. Read from a default client because
 * a test's `auth: null` leaves no name to read. *)
let credheader : string =
  match getpath_s (Sdk_client.test_with Noval (keyed_or (empty_map ()))).cl_options "auth.name" with
  | Str s when s <> "" -> String.lowercase_ascii s
  | _ -> "authorization"

(* The CREDENTIAL HEADER the i-th API call carried, or Noval - what the
 * feature's own rewrite writes (see the note above). *)
let auth_of (r : recorder) (i : int) : value =
  match List.nth_opt (api_calls r) i with
  | Some c -> (match getp (getp c "fetchdef") "headers" with
      | Map _ as h -> Sdk_features.header_ci h credheader
      | _ -> Noval)
  | None -> Noval

(* The same call read through the SCHEME'S placement, for the cases where no
 * chain resolved anything and prepare_auth's own placement is what reached
 * the wire. *)
let placed_of (r : recorder) (i : int) : value =
  match List.nth_opt (api_calls r) i with
  | Some c -> placed_cred_of (getp c "fetchdef")
  | None -> Noval

(* The header value prepare_auth writes for a token, in the form the DEFAULT
 * client's auth gives: under Basic the token is the key half of the encoded
 * pair, and a prefix is space-joined. *)
let credential ?(secret = "") (token : string) : string =
  let opts = (Sdk_client.test_with Noval (keyed_or (empty_map ()))).cl_options in
  let value = match getpath_s opts "auth.basic" with
    | Bool true -> base64_encode (token ^ ":" ^ secret)
    | _ -> token in
  match getpath_s opts "auth.prefix" with
  | Str p when p <> "" -> p ^ " " ^ value
  | _ -> value

let credential_is ?(secret = "") (header : value) (token : string) : bool =
  match header with
  | Str s -> s = credential ~secret token
  | _ -> false

(* What prepare_auth placed: the header form, or the bare value in a query
 * parameter or a cookie. *)
let placed_is ?(secret = "") (placed : value) (token : string) : bool =
  if Sdk_prepare_auth.cred_where = "header" then credential_is ~secret placed token
  else placed = Str token

let absent (header : value) : bool = is_nullish header

(* SUPPRESSION IS ABOUT EVERY BAG, not just the header. `auth: null` must
 * leave nothing anywhere, so a suppression case asserts the credential
 * header AND the bag this API's scheme places its credential in - otherwise
 * a query-placement SDK could leak `?token=...` and still read green,
 * because the header it never uses was empty. *)
let nothing_placed (r : recorder) (i : int) : bool =
  absent (auth_of r i) && absent (placed_of r i)

(* ---------------------------------------------------------------------- *)
(* clients and paths                                                      *)
(* ---------------------------------------------------------------------- *)

(* A LIVE client with the secrets feature active and the recorder as its
 * transport. `sdkopts` are extra top-level options (apikey, auth, name...). *)
let live ?(sdkopts : (string * value) list = []) ?(base = "http://secrets.test/api")
    (fetch : value) (fopts : (string * value) list) : sdk_client =
  Sdk_client.make (keyed_or (jo ([
      ("base", Str base);
      ("system", jo [("fetch", fetch)]);
      ("feature", jo [("secrets", jo (("active", Bool true) :: fopts))]);
    ] @ sdkopts)))

(* The same construction with the feature declared INACTIVE. *)
let inactive ?(sdkopts : (string * value) list = []) (fetch : value) : sdk_client =
  Sdk_client.make (keyed_or (jo ([
      ("base", Str "http://secrets.test/api");
      ("system", jo [("fetch", fetch)]);
      ("feature", jo [("secrets", jo [("active", Bool false)])]);
    ] @ sdkopts)))

let direct (client : sdk_client) : value =
  Sdk_client.direct client (jo [("path", Str "/thing"); ("method", Str "GET")])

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

(* THE ENTITY PIPELINE, through the entities this SDK generated. This file
 * is a template and knows no project's entity names, so they are read from
 * the generated config and reached through Sdk_client.entity (the by-name
 * accessor). Real ops are driven until one reaches the recorder or the
 * chain refuses one; an op the API does not define fails BEFORE the
 * transport, which is why several may need driving. *)
let entity_names () : string list =
  match getp (Sdk_config.make_config ()) "entity" with
  | Map _ as m -> keysof m
  | _ -> []

(* Drive ops until one request reached the recorder. *)
let drive_entity (client : sdk_client) (r : recorder) : (unit, string) Stdlib.result =
  let before = List.length (api_calls r) in
  let out = ref (Error "") in
  (* A refused op raises before the recorder sees anything; a working one
   * reaches it. Either way the first op that consulted the chain settles
   * it, so ops are driven until the recorder grew or an op reported. *)
  let rec go names =
    match names with
    | [] -> ()
    | name :: rest ->
      (match Sdk_client.entity client name Noval with
       | None -> go rest
       | Some ent ->
         let rec ops = function
           | [] -> go rest
           | opname :: more ->
             (match (match opname with
                  | "list" -> ignore (ent.e_list (empty_map ()) Noval)
                  | _ -> ignore (ent.e_load (jo [("id", Str "id01")]) Noval)) with
              | () ->
                out := Ok ();
                if before < List.length (api_calls r) then () else ops more
              | exception Sdk_error_exc e ->
                (* An op the entity does not define, or a route the call
                 * cannot fill, fails before the chain is consulted: keep
                 * going. Anything else is the answer. *)
                if List.mem e.err_code
                     ["unsupported_op"; "url_param_missing"; "point_no_match"; "point_action_required"]
                then ops more
                else (out := Error e.err_msg)
              | exception e -> out := Error (Printexc.to_string e))
         in
         ops ["list"; "load"])
  in
  go (entity_names ());
  !out

(* Custom (Func) providers: asked the secret name, answer a string, a miss
 * (Null) or raise. `asked` counts lookups. *)
let custom (answer : int -> value) : value * int ref =
  let asked = ref 0 in
  let fn = vfunc1 (fun _name -> incr asked; answer !asked) in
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
  test "inactive.apikey_option_behaves_as_before" (fun () ->
      let (r, fetch) = recorder () in
      let client = inactive ~sdkopts:[("apikey", Str "OPTKEY01"); ("secret", Str "PASS01")] fetch in
      check "ok" (res_ok (direct client));
      check_int "one call" (List.length (api_calls r)) 1;
      (* THE FEATURE IS INACTIVE HERE, so what reaches the wire is exactly
         what the generated prepare_auth placed - in the bag this API's
         scheme names, which for an apiKey-in-query SDK is the query string
         and not a header. *)
      check "carries OPTKEY01" (placed_is ~secret:"PASS01" (placed_of r 0) "OPTKEY01"));

  test "inactive.no_apikey_no_header" (fun () ->
      let (r, fetch) = recorder () in
      let client = inactive ~sdkopts:[("auth", Null)] fetch in
      check "ok" (res_ok (direct client));
      check "no header" (absent (placed_of r 0)));

  (* ---------------------------------------------------------------------- *)
  (* the chain                                                              *)
  (* ---------------------------------------------------------------------- *)

  Unix.putenv (envprefix ^ "APIKEY") "ENVKEY01";

  test "chain.apikey_option_still_wins" (fun () ->
      let (r, fetch) = recorder () in
      let client = live ~sdkopts:[("apikey", Str "OPTKEY01")] fetch
          [("providers", ja [jo [("kind", Str "env"); ("prefix", Str envprefix)]])] in
      check "ok" (res_ok (direct client));
      check "carries OPTKEY01, not ENVKEY01" (credential_is (auth_of r 0) "OPTKEY01"));

  test "chain.omitted_apikey_defers_to_the_chain" (fun () ->
      let (r, fetch) = recorder () in
      let client = live fetch
          [("providers", ja [jo [("kind", Str "env"); ("prefix", Str envprefix)]])] in
      check "ok" (res_ok (direct client));
      check "carries ENVKEY01" (credential_is (auth_of r 0) "ENVKEY01"));

  test "chain.explicitly_empty_apikey_defers_to_the_chain" (fun () ->
      let (r, fetch) = recorder () in
      let client = live ~sdkopts:[("apikey", Str "")] fetch
          [("providers", ja [jo [("kind", Str "env"); ("prefix", Str envprefix)]])] in
      check "ok" (res_ok (direct client));
      check "carries ENVKEY01" (credential_is (auth_of r 0) "ENVKEY01"));

  test "chain.custom_provider_accepted_verbatim" (fun () ->
      let (r, fetch) = recorder () in
      let names = ref [] in
      let fn = vfunc1 (fun name -> names := !names @ [name]; Str "CUSTOM01") in
      let client = live fetch [("providers", ja [fn])] in
      check "ok" (res_ok (direct client));
      check "carries CUSTOM01" (credential_is (auth_of r 0) "CUSTOM01");
      check "asked for the configured secret name" (!names = [Str "apikey"]));

  test "chain.custom_provider_asked_for_the_configured_name" (fun () ->
      let (r, fetch) = recorder () in
      let names = ref [] in
      let fn = vfunc1 (fun name -> names := !names @ [name]; Str "CUSTOM02") in
      let client = live fetch [("providers", ja [fn]); ("name", Str "api.token")] in
      check "ok" (res_ok (direct client));
      check "carries CUSTOM02" (credential_is (auth_of r 0) "CUSTOM02");
      check "asked api.token" (!names = [Str "api.token"]));

  test "chain.miss_everywhere_leaves_the_header_off" (fun () ->
      let (r, fetch) = recorder () in
      let (fn, asked) = custom (fun _ -> Null) in
      let client = live fetch [("providers", ja [fn])] in
      check "ok" (res_ok (direct client));
      check_int "one call" (List.length (api_calls r)) 1;
      (* NOTHING resolved, so the feature wrote nothing and the placed bag -
         whichever this API's scheme names - is what must be empty. *)
      check "no header" (absent (placed_of r 0));
      check_int "the chain was asked" !asked 1);

  test "chain.miss_falls_through_to_the_next_provider" (fun () ->
      let (r, fetch) = recorder () in
      let (fn, _) = custom (fun _ -> Null) in
      let client = live fetch [("providers", ja [fn; memory [("APIKEY", Str "MEM01")]])] in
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

  test "error.entity_op_is_refused_with_the_providers_message" (fun () ->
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
          [("providers", ja [broken "vault unreachable"; memory [("APIKEY", Str "MEM01")]])] in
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
                            memory [("APIKEY", Str "MEM01")]])] in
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
          [("providers", ja [Str "hashicorp"; memory [("APIKEY", Str "MEM01")]])] in
      let res = direct client in
      check "refused" (not (res_ok res));
      check ("sekreto's wording: " ^ res_err res)
        (contains (res_err res) "sekreto: not a provider or a provider spec"
         && contains (res_err res) "hashicorp");
      check_int "nothing reached the wire" (List.length (api_calls r)) 0);

  test "gate.a_number_is_refused_not_dropped" (fun () ->
      let (r, fetch) = recorder () in
      let client = live fetch [("providers", ja [Num 42.; memory [("APIKEY", Str "MEM01")]])] in
      let res = direct client in
      check "refused" (not (res_ok res));
      check "sekreto's wording" (contains (res_err res) "not a provider or a provider spec");
      check_int "nothing reached the wire" (List.length (api_calls r)) 0);

  test "gate.a_null_hole_does_not_shorten_the_chain" (fun () ->
      let (r, fetch) = recorder () in
      let client = live fetch [("providers", ja [Null; memory [("APIKEY", Str "MEM01")]])] in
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
      let client = live ~sdkopts:[("apikey", Str "OPTKEY01")] fetch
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

  test "auth.null_suppresses_the_credential_chain_or_no_chain" (fun () ->
      let (r, fetch) = recorder () in
      let client = live ~sdkopts:[("auth", Null)] fetch
          [("providers", ja [jo [("kind", Str "env"); ("prefix", Str envprefix)]])] in
      check "ok" (res_ok (direct client));
      check_int "one call" (List.length (api_calls r)) 1;
      check "nothing placed, though the chain resolved" (nothing_placed r 0);
      (* The suppression survives option validation as a present null. *)
      check "options.auth survives as a present null"
        (getprop_raw client.cl_options "auth" = Null));

  test "chain.a_resolved_key_is_placed_as_prepare_auth_places_it" (fun () ->
      let (r, fetch) = recorder () in
      let client = live ~sdkopts:[("secret", Str "PASS01")] fetch
          [("providers", ja [working "CHAINKEY05"])] in
      check "ok" (res_ok (direct client));
      check "carries CHAINKEY05, the secret kept"
        (credential_is ~secret:"PASS01" (auth_of r 0) "CHAINKEY05"));

  test "auth.null_suppresses_an_explicit_apikey_too" (fun () ->
      let (r, fetch) = recorder () in
      let client = live ~sdkopts:[("auth", Null); ("apikey", Str "OPTKEY01")] fetch
          [("providers", ja [working "CUSTOM01"])] in
      check "ok" (res_ok (direct client));
      check "nothing placed" (nothing_placed r 0));

  test "auth.null_suppresses_on_the_entity_path" (fun () ->
      let (r, fetch) = recorder () in
      let client = live ~sdkopts:[("auth", Null)] fetch [("providers", ja [working "CUSTOM01"])] in
      (match drive_entity client r with
       | Ok () -> ()
       | Error msg -> failwith ("entity op failed: " ^ msg));
      check_int "reached the transport once" (List.length (api_calls r)) 1;
      check "nothing placed" (nothing_placed r 0));

  test "entity.carries_the_chain_resolved_credential" (fun () ->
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
      check "ok 2" (res_ok (direct client));
      check_int "two calls" (List.length (api_calls r)) 2;
      check_int "asked once" !asked 1;
      check "both carry C01" (credential_is (auth_of r 0) "C01" && credential_is (auth_of r 1) "C01"));

  test "cache.false_asks_the_chain_once_per_request" (fun () ->
      let (r, fetch) = recorder () in
      let (fn, asked) = custom (fun _ -> Str "C01") in
      let client = live fetch [("providers", ja [fn]); ("cache", Bool false)] in
      check "ok 1" (res_ok (direct client));
      check "ok 2" (res_ok (direct client));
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

  (* A token endpoint answering ACCESS<k> to the k-th purchase; the API
   * answers `api` (status by the token it was handed). *)
  let token_server (r : recorder) (api : string -> int) : unit =
    r.reply <- Some (fun _n url fd ->
        if is_token url then
          ok200 (jo [("access_token", Str ("ACCESS" ^ string_of_int (List.length (token_calls r))))])
        else
          let token = match getp fd "headers" with
            | Map _ as h -> (match Sdk_features.header_ci h credheader with Str s -> s | _ -> "")
            | _ -> "" in
          status_res (api token) (jo [("id", Str "r01")])) in

  let body_of (call : value) : value =
    match getp (getp call "fetchdef") "body" with
    | Str s -> (try Sdk_json.json_read s with _ -> Noval)
    | b -> b in

  test "exchange.buys_an_access_token_with_the_resolved_refresh_token" (fun () ->
      let (r, fetch) = recorder () in
      token_server r (fun _ -> 200);
      let client = live fetch [refresh_chain "R1"; ("name", Str "refresh_token"); xchg []] in
      check "ok" (res_ok (direct client));
      check_int "one purchase" (List.length (token_calls r)) 1;
      check_int "one API call" (List.length (api_calls r)) 1;
      check "the API call carries the bought token" (credential_is (auth_of r 0) "ACCESS1");
      let tc = List.hd (token_calls r) in
      check "POSTed to base + exchange.path"
        ((match getp tc "url" with Str u -> u | _ -> "") = "http://secrets.test/api/auth/token");
      check "the body is JSON-marshalled with the refresh token"
        (getp (body_of tc) "refresh_token" = Str "R1");
      check "the body has no indentation"
        (getp (getp tc "fetchdef") "body" = Str "{\"refresh_token\":\"R1\"}");
      check "the exchange follows no redirect"
        (getp (getp tc "fetchdef") "redirect" = Str "manual"));

  test "exchange.body_is_marshalled_not_concatenated" (fun () ->
      let (r, fetch) = recorder () in
      token_server r (fun _ -> 200);
      let quoted = "R\"1\\x" in
      let client = live fetch [refresh_chain quoted; ("name", Str "refresh_token"); xchg []] in
      check "ok" (res_ok (direct client));
      check "a refresh token carrying a quote and a backslash survives"
        (getp (body_of (List.hd (token_calls r))) "refresh_token" = Str quoted));

  test "exchange.a_spent_token_is_repurchased_and_retried_once" (fun () ->
      let (r, fetch) = recorder () in
      token_server r (fun token -> if credential_is (Str token) "ACCESS1" then 401 else 200);
      let client = live fetch [refresh_chain "R1"; ("name", Str "refresh_token"); xchg []] in
      check "ok" (res_ok (direct client));
      check_int "two purchases" (List.length (token_calls r)) 2;
      check_int "two API calls: the refusal and the retry" (List.length (api_calls r)) 2;
      check "the retry carries the fresh token" (credential_is (auth_of r 1) "ACCESS2"));

  test "exchange.a_token_bought_on_a_refusal_is_placed_as_prepare_auth_places_it" (fun () ->
      let (r, fetch) = recorder () in
      (* Read as each request left: the retry rewrites the fetchdef it shares. *)
      let sent = ref [] in
      token_server r (fun token ->
          sent := !sent @ [Str token];
          if credential_is ~secret:"PASS01" (Str token) "ACCESS1" then 401 else 200);
      let client = live ~sdkopts:[("secret", Str "PASS01")] fetch
          [refresh_chain "R1"; ("name", Str "refresh_token"); xchg []] in
      check "ok" (res_ok (direct client));
      check_int "two API calls: the refusal and the retry" (List.length (api_calls r)) 2;
      let nth i = match List.nth_opt !sent i with Some v -> v | None -> Noval in
      check "the first carries ACCESS1, the secret kept"
        (credential_is ~secret:"PASS01" (nth 0) "ACCESS1");
      check "the retry carries ACCESS2, the secret kept"
        (credential_is ~secret:"PASS01" (nth 1) "ACCESS2"));

  (* Whichever scheme the client chose, and whatever it says of Basic, the
   * re-placed token is what prepare_auth places with it as the credential. *)
  test "exchange.a_token_bought_on_a_refusal_is_re_placed_as_prepare_auth_places_it" (fun () ->
      List.iter (fun (what, auth) ->
          let (r, fetch) = recorder () in
          let sent = ref [] in
          token_server r (fun token ->
              sent := !sent @ [Str token];
              if 1 = List.length !sent then 401 else 200);
          let sdkopts () = [("secret", Str "PASS01"); ("auth", auth ())] in
          let client = live ~sdkopts:(sdkopts ()) fetch
              [refresh_chain "R1"; ("name", Str "refresh_token"); xchg []] in
          ignore (direct client);
          let fd = Sdk_client.prepare
              (Sdk_client.test_with Noval (keyed_or (jo (("apikey", Str "ACCESS2") :: sdkopts ()))))
              (jo [("path", Str "/")]) in
          let placed = match getp fd "headers" with
            | Map _ as h -> Sdk_features.header_ci h credheader
            | _ -> Noval in
          check ("auth " ^ what ^ ": the re-placed token differs from prepare_auth's")
            (veq (match List.nth_opt !sent 1 with Some v -> v | None -> Noval) placed))
        [("{}", (fun () -> empty_map ())); ("{basic: true}", (fun () -> jo [("basic", Bool true)]))]);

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
      ignore (direct client);
      check_int "a token still in its life is not rebought" (List.length (token_calls r)) 1;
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
          check "the renewal is bought with the refresh token"
            (getp (body_of tc) "refresh_token" = Str "R1")) (token_calls r);
      check_int "the renewal waited for no refusal" (List.length (api_calls r)) 2;
      check "the renewed token is sent"
        (credential_is (auth_of r 1) ("ACCESS" ^ string_of_int (List.length (token_calls r))));
      Printf.printf "secrets: refresh grant renewed %d token(s) on expiry\n" renewed);

  (* exchange.url is the token endpoint and path is not read, and a client
   * cannot be built with a url that is not absolute http(s). *)
  test "exchange.the_url_is_the_token_endpoint_and_one_not_absolute_http_is_refused" (fun () ->
      let url = "https://auth.example.com/auth/token" in
      let (r, fetch) = recorder () in
      token_server r (fun _ -> 200);
      let client = live fetch [refresh_chain "R1"; ("name", Str "refresh_token");
                               xchg [("url", Str url); ("path", Str "not/here")]] in
      check "ok" (res_ok (direct client));
      check "the purchase went to exchange.url"
        (List.map (fun c -> getp c "url") (token_calls r) = [Str url]);
      check_int "one API call" (List.length (api_calls r)) 1;
      let base = "http://secrets.test/api/" in
      check "the API stays on the base"
        (match getp (List.hd (api_calls r)) "url" with
         | Str u -> String.length u >= String.length base
                    && String.sub u 0 (String.length base) = base
         | _ -> false);
      check "the token bought there is sent" (credential_is (auth_of r 0) "ACCESS1");
      let bad = ["auth/token"; "/auth/token"; "ftp://auth.example.com/token"; "https://";
                 "auth.example.com/token"; "http://?x"] in
      let (_, spare) = recorder () in
      List.iter (fun b ->
          let message =
            match live spare [refresh_chain "R1"; ("name", Str "refresh_token");
                              xchg [("url", Str b)]] with
            | _ -> ""
            | exception Struct_error m -> m in
          check ("exchange.url " ^ b ^ " was not refused at construction: " ^ message)
            (contains message "feature.secrets" && contains message ("url:" ^ b))) bad;
      Printf.printf "secrets: exchange.url bought %d token(s) at its endpoint, and construction refused %d url(s)\n"
        (List.length (token_calls r)) (List.length bad));

  test "exchange.a_second_refusal_surfaces_rather_than_spinning" (fun () ->
      let (r, fetch) = recorder () in
      token_server r (fun _ -> 401);
      let client = live fetch [refresh_chain "R1"; ("name", Str "refresh_token"); xchg []] in
      let res = direct client in
      check "the refusal surfaces" (not (res_ok res));
      check_vnum "with the API's status" (getp res "status") 401.;
      check_int "exactly two API calls" (List.length (api_calls r)) 2;
      check_int "exactly two purchases" (List.length (token_calls r)) 2);

  test "exchange.retries_zero_never_repurchases" (fun () ->
      let (r, fetch) = recorder () in
      token_server r (fun _ -> 401);
      let client = live fetch [refresh_chain "R1"; ("name", Str "refresh_token"); xchg [("retries", Num 0.)]] in
      check "refused" (not (res_ok (direct client)));
      check_int "one API call" (List.length (api_calls r)) 1;
      check_int "one purchase" (List.length (token_calls r)) 1);

  test "exchange.refresh_option_seats_first_as_the_explicit_credential" (fun () ->
      let (r, fetch) = recorder () in
      token_server r (fun _ -> 200);
      let client = live fetch [refresh_chain "R2"; ("name", Str "refresh_token"); xchg [("refresh", Str "R1")]] in
      check "ok" (res_ok (direct client));
      check "the explicit refresh token was spent, not the chain's"
        (getp (body_of (List.hd (token_calls r))) "refresh_token" = Str "R1"));

  test "exchange.a_held_apikey_is_spent_before_anything_is_bought" (fun () ->
      let (r, fetch) = recorder () in
      token_server r (fun _ -> 200);
      let client = live ~sdkopts:[("apikey", Str "HELD01")] fetch
          [refresh_chain "R1"; ("name", Str "refresh_token"); xchg []] in
      check "ok" (res_ok (direct client));
      check_int "nothing bought" (List.length (token_calls r)) 0;
      check "the held access token went out" (credential_is (auth_of r 0) "HELD01"));

  test "exchange.no_refresh_token_anywhere_is_a_refusal_with_the_features_message" (fun () ->
      let (r, fetch) = recorder () in
      token_server r (fun _ -> 200);
      let client = live fetch [("providers", ja []); ("name", Str "refresh_token"); xchg []] in
      let res = direct client in
      check "refused" (not (res_ok res));
      check ("the feature's message: " ^ res_err res) (contains (res_err res) "secrets: no refresh token");
      check_int "nothing reached the wire" (List.length (api_calls r)) 0;
      check_int "nothing bought" (List.length (token_calls r)) 0);

  test "exchange.without_a_transport_is_a_named_refusal" (fun () ->
      (* This SDK's core bundles no HTTP client. With no options.system.fetch
       * the purchase either has the vendored sekreto client (a plugin
       * group needing one is active: it dials the loopback port nothing
       * listens on and says so) or nothing at all (and says so). Never a
       * silent unauthenticated send. *)
      let client = Sdk_client.make (keyed_or (jo [
          ("base", Str "http://127.0.0.1:1");
          ("feature", jo [("secrets", jo [("active", Bool true); refresh_chain "R1";
                                          ("name", Str "refresh_token"); xchg []])])])) in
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
          let client = Sdk_client.make (keyed_or (jo [
              ("base", Str base);
              ("feature", jo [("secrets", jo [("active", Bool true); ("name", Str "refresh_token");
                                              xchg [("refresh", Str "REFRESH01")]])])])) in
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
        let client = live ~base fetch [("name", Str "refresh_token"); xchg [("refresh", Str "REFRESH01")]] in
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
              else if url = base ^ "/thing" then ok200 (jo [("id", Str "r01")])
              else if on_origin url then ok200 (jo [("access_token", Str "MOVED01")])
              else ok200 (jo [("access_token", Str "ELSEWHERE01")]));
          let client = live ~base fetch [("name", Str "refresh_token");
                                         xchg [("refresh", Str "REFRESH01");
                                               ("redirect", Str "same-origin")]] in
          let res = direct client in
          let message = res_err res in
          let asked = List.filter (fun c -> url_of c <> base ^ "/thing") !(r.calls) in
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
        ignore (direct (live ~base fetch [refresh_chain "R1"; ("name", Str "refresh_token"); xchg extra]));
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

  test "exchange.test_mode_buys_nothing" (fun () ->
      (* A non-live client: the credential becomes the deterministic
       * `test-<response>` and no purchase is attempted. Observed through
       * ctrl.explain, which records the live fetchdef whose headers map
       * the wrapper rewrites in place. The explain record is cleaned, so
       * clean is off for the header to read raw. *)
      let client = Sdk_client.test_with Noval (keyed_or (jo [
          ("clean", jo [("active", Bool false)]);
          ("feature", jo [("secrets", jo [("active", Bool true); refresh_chain "R1";
                                          ("name", Str "refresh_token"); xchg []])])])) in
      let explain = empty_map () in
      let seen = ref false in
      List.iter (fun name ->
          if not !seen then
            match Sdk_client.entity client name Noval with
            | None -> ()
            | Some ent ->
              (try ignore (ent.e_list (empty_map ()) (jo [("explain", explain)])) with _ -> ());
              (match getpath_s explain "fetchdef.headers" with
               | Map _ -> seen := true
               | _ -> (try ignore (ent.e_load (jo [("id", Str "id01")]) (jo [("explain", explain)])) with _ -> ());
                 (match getpath_s explain "fetchdef.headers" with Map _ -> seen := true | _ -> ())))
        (entity_names ());
      check "an entity op recorded its fetchdef" !seen;
      let header = match getpath_s explain "fetchdef.headers" with
        | Map _ as h -> Sdk_features.header_ci h credheader
        | _ -> Noval in
      check ("carries the deterministic test token: " ^ stringify header)
        (credential_is header "test-access_token");
      check_vnum "one (fake) purchase, tracked" (getp (track_get client "secrets") "buys") 1.);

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
      let bought = ref 0 and refusal = ref 0 and expiry = ref 0 and getonly = ref 0 in
      (* A store of its own, so the options the caller set do not carry the pair. *)
      let store = vfunc1 (fun name -> match name with
          | Str "client.id" -> Str clientid
          | Str "client.secret" -> Str clientsecret
          | _ -> Null) in
      let grant_opts extra =
        [("providers", ja [store]); xchg (("grant", Str "client_credentials") :: extra)] in
      (* The token endpoint answers ACCESS0<k> to the k-th purchase, stating
       * `expires` when set and answering 500 from purchase `fail`; the API
       * answers `api` of its call number. *)
      let serve ?(expires = 0.) ?(fail = 0) (r : recorder) (api : int -> int) : unit =
        r.reply <- Some (fun _ url _ ->
            if is_token url then begin
              let k = List.length (token_calls r) in
              if fail > 0 && k >= fail then status_res 500 (empty_map ())
              else ok200 (jo ([("access_token", Str ("ACCESS0" ^ string_of_int k))]
                              @ (if expires > 0. then [("expires_in", Num expires)] else [])))
            end
            else status_res (api (List.length (api_calls r))) (jo [("id", Str "r01")])) in
      (* Every purchase was the grant: this form body, and the client's own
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
            check (what ^ ": no redirect followed") (getp fd "redirect" = Str "manual"))
          (token_calls r);
        bought := !bought + List.length (token_calls r) in

      let (r, fetch) = recorder () in
      serve r (fun _ -> 200);
      check "grant: ok"
        (res_ok (direct (live fetch (grant_opts [("scope", Str "payments:read accounts")]))));
      check_int "grant: one purchase" (List.length (token_calls r)) 1;
      granted r (grant ^ "&scope=payments%3Aread+accounts") pair "grant: with a scope";
      check_int "grant: one API call" (List.length (api_calls r)) 1;
      check "grant: the request carries the token" (credential_is (auth_of r 0) "ACCESS01");

      let (r, fetch) = recorder () in
      serve ~expires:3600. r (fun _ -> 200);
      let client = live fetch (grant_opts []) in
      ignore (direct client);
      ignore (direct client);
      check_int "grant: a token still in its life is not rebought" (List.length (token_calls r)) 1;
      granted r grant pair "grant: without a scope";
      check "grant: the token serves the next request" (credential_is (auth_of r 1) "ACCESS01");

      let (r, fetch) = recorder () in
      serve r (fun _ -> 200);
      ignore (direct (live fetch (grant_opts [("clientid", Str "EXPLICITID01");
                                              ("clientsecret", Str "EXPLICITSECRET01")])));
      granted r grant "EXPLICITID01:EXPLICITSECRET01" "grant: explicit client credentials win";

      let (r, fetch) = recorder () in
      serve r (fun n -> if 1 = n then 401 else 200);
      check "grant 401: the retried request succeeds" (res_ok (direct (live fetch (grant_opts []))));
      check_int "grant 401: a second purchase" (List.length (token_calls r)) 2;
      granted r grant pair "grant 401: the purchases";
      check_int "grant 401: the request was retried" (List.length (api_calls r)) 2;
      check "grant 401: the retry carries the new token" (credential_is (auth_of r 1) "ACCESS02");
      incr refusal;

      let (r, fetch) = recorder () in
      serve ~expires:1. r (fun _ -> 200);
      let client = live fetch (grant_opts []) in
      ignore (direct client);
      let before = List.length (token_calls r) in
      Unix.sleepf 1.1;
      ignore (direct client);
      let after = List.length (token_calls r) in
      check "grant expiry: an expired token went out instead of a new one" (after > before);
      granted r grant pair "grant expiry: the purchases";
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
        (contains (res_err res) "no client credentials: the provider chain has no 'client.id'");
      check_int "grant: nothing went out" (List.length !(r.calls)) 0;

      (* No system.fetch: a supplied one is the caller's, and is not guarded.
       * Nothing listens on port 9, so a purchase the guard let through
       * fails there. *)
      let prior = Option.value (Sys.getenv_opt "VOXGIG_GETONLY_GUARD") ~default:"" in
      Unix.putenv "VOXGIG_GETONLY_GUARD" "TRUE";
      let res = direct (Sdk_client.make (keyed_or (jo [
          ("base", Str "http://127.0.0.1:9/api");
          ("feature", jo [("secrets", jo (("active", Bool true) :: grant_opts []))])]))) in
      Unix.putenv "VOXGIG_GETONLY_GUARD" prior;
      check ("grant: a GET-only run refuses the purchase before anything is sent: " ^ res_err res)
        (not (res_ok res)
         && contains (res_err res) "[GET-ONLY GUARD] blocked POST /api/auth/token");
      incr getonly;

      (* Bought, refused, and the second purchase fails: the refusal is the
       * answer. Then the first purchase fails. *)
      let (r, fetch) = recorder () in
      serve ~fail:2 r (fun _ -> 401);
      let client = live fetch (grant_opts []) in
      let failed = direct client in
      check_int "grant: bought, then the second purchase failed" (List.length (token_calls r)) 2;
      check "grant: the refusal is the answer" (not (res_ok failed));
      let (rb, brokenfetch) = recorder () in
      serve ~fail:1 rb (fun _ -> 200);
      let broken = direct (live brokenfetch (grant_opts [])) in
      check "grant: a failed first purchase is the error"
        (not (res_ok broken) && contains (res_err broken) "token exchange failed: 500");

      let basic = base64_encode pair in
      let rootctx = match client.cl_rootctx with Some c -> c | None -> failwith "no root context" in
      let cleaned = (cu rootctx).u_clean rootctx
          (Str ("id " ^ clientid ^ ", secret " ^ clientsecret ^ ", basic " ^ basic)) in
      let surfaces = [ stringify client.cl_options; stringify failed; stringify broken;
                       res_err broken; stringify cleaned ] in
      let leaks = List.length (List.filter (fun s ->
          List.exists (contains s) [clientid; clientsecret; basic]) surfaces) in
      check_int "grant: no client credential is carried out" leaks 0;

      Printf.printf "secrets: client credentials grant bought %d token(s), renewed %d on a \
                     refusal and %d on expiry, refused %d under GET-only, %d leak(s)\n"
        !bought !refusal !expiry !getonly leaks);

  ()

(* With the feature active the auth step leaves no mark, since the
 * credential is placed later, at the transport: a refusal reads as the server
 * sent it. *)
let () =
  test "active.a_refusal_reads_bare" (fun () ->
      let bare (msg : string) : bool =
        let at = "request: 401: " in
        let la = String.length at and lm = String.length msg in
        let rec find i = if i + la > lm then None
          else if String.sub msg i la = at then Some (i + la) else find (i + 1) in
        match find 0 with
        | Some j -> not (String.contains (String.sub msg j (lm - j)) ':')
        | None -> false in
      let refused (fopts : (string * value) list) : recorder * bool =
        let (r, fetch) = recorder () in
        r.reply <- Some (fun _ url _ ->
            if is_token url then
              ok200 (jo [("access_token", Str ("ACCESS0" ^ string_of_int (List.length (token_calls r))))])
            else status_res 401 (jo [("id", Str "r01")]));
        let msg = match drive_entity (live fetch fopts) r with Error m -> m | Ok () -> "" in
        if not (bare msg) then print_endline ("expected a bare message, got: " ^ msg);
        check "the refusal reads as the server sent it" (bare msg);
        (r, bare msg) in
      let seen = Array.make 3 0 in

      let (r, ok) = refused [("providers", ja [memory [("APIKEY", Str "BAREKEY01")]])] in
      check "resolved: the chain's key was sent" (credential_is (auth_of r 0) "BAREKEY01");
      if ok then seen.(0) <- seen.(0) + 1;

      let (r, ok) = refused [("providers", ja [memory ~name:"refresh" [("REFRESH_TOKEN", Str "BAREREFRESH01")]]);
                             ("name", Str "refresh_token"); ("exchange", jo [("active", Bool true)])] in
      check_int "purchased: the first purchase and one on the refusal" (List.length (token_calls r)) 2;
      check_int "purchased: retried once" (List.length (api_calls r)) 2;
      check "purchased: the retry's token" (credential_is (auth_of r 1) "ACCESS02");
      if ok then seen.(1) <- seen.(1) + 1;

      let (r, ok) = refused [("providers", ja [memory [("OTHER", Str "x")]])] in
      check "none: nothing resolved, yet a credential went out" (absent (auth_of r 0));
      if ok then seen.(2) <- seen.(2) + 1;

      Printf.printf "secrets: 401 bare with a resolved credential: %d, after a purchase: %d, with none: %d\n"
        seen.(0) seen.(1) seen.(2))

(* Off by the config where it declares no auth, else by `auth: null`: either
 * way the feature places no credential, buys no token and retries nothing. *)
let () =
  Testutil.test "secrets.auth_off.places_no_credential_and_buys_no_token" (fun () ->
      let off = if places_credential then [("auth", Null)] else [] in
      let secrets = ["OFFKEY01"; "OFFKEY02"; "OFFREFRESH01"; "ACCESS01"] in
      let carries (c : value) : bool =
        match getp (getp c "fetchdef") "headers" with
        | Map _ as h ->
          not (absent (Sdk_features.header_ci h credheader))
          || List.exists (fun k -> match getp h k with
              | Str v -> List.exists (contains v) secrets
              | _ -> false) (keysof h)
        | _ -> false in
      let sent = ref [] and bought = ref 0 in
      let refresh = ("providers", ja [memory ~name:"refresh" [("REFRESH_TOKEN", Str "OFFREFRESH01")]]) in
      List.iter (fun (what, sdkopts, fopts, status) ->
          let (r, fetch) = recorder () in
          r.reply <- Some (fun _ url _ ->
              if is_token url then ok200 (jo [("access_token", Str "ACCESS01")])
              else status_res status (jo [("id", Str "r01")]));
          let client = live ~sdkopts:(sdkopts @ off) fetch fopts in
          ignore (direct client);
          check_int (what ^ ": one request, not retried") (List.length (api_calls r)) 1;
          check_int (what ^ ": no token bought") (List.length (token_calls r)) 0;
          check (what ^ ": no credential sent") (not (List.exists carries (api_calls r)));
          sent := !sent @ api_calls r;
          bought := !bought + List.length (token_calls r))
        [ ("a key the chain resolves", [], [("providers", ja [working "OFFKEY01"])], 200);
          ("an explicit apikey", [("apikey", Str "OFFKEY02")], [], 200);
          ("a refusal", [], [refresh; ("name", Str "refresh_token");
                             ("exchange", jo [("active", Bool true)])], 401) ];
      Printf.printf "secrets: auth off by %s: %d request(s), %d credential(s), %d token(s)\n"
        (if places_credential then "option" else "config")
        (List.length !sent) (List.length (List.filter carries !sent)) !bought)

(* Printed from EXECUTIONS, for the generator's lane. *)
let () = Printf.printf "feature.secrets: ran %d check(s)\n" !ran

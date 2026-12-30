(* Requests in flight at once on one client. Each resolves its operation
 * through the cache the client's root context shares with every request,
 * registers and cleans secrets through the one registry the client holds, and
 * updates the one record each of the client's features keeps.
 *
 * Threads take turns on one domain and switch when the runtime's tick lands,
 * so each test runs long enough to be switched inside a resolution, a
 * registration or a feature's update of its record. *)

open Voxgig_struct
open Sdk_types
open Testutil

let rounds = 3
let feature_rounds = 20
(* A feature with a count runs more rounds, for the tick to land inside its updates. *)
let counted_rounds = 200
let width = 8
let ops = 4000
let seeded = 600
let added = 100
let masked = "a [redacted] b [redacted] c"

(* Runs body on width threads released together, and returns what they raised. *)
let at_once (body : int -> unit) : string list =
  let lock = Mutex.create () in
  let ready = Condition.create () in
  let waiting = ref 0 in
  let raised = ref [] in
  let run n =
    Mutex.lock lock;
    incr waiting;
    if !waiting = width then Condition.broadcast ready
    else while !waiting < width do Condition.wait ready lock done;
    Mutex.unlock lock;
    try body n
    with e ->
      Mutex.lock lock;
      raised := fail_msg e :: !raised;
      Mutex.unlock lock
  in
  List.iter Thread.join (List.init width (Thread.create run));
  !raised

let root_of (cl : sdk_client) : ctx =
  match cl.cl_rootctx with Some c -> c | None -> failwith "no root context"

let resolve (cl : sdk_client) (k : int) : operation =
  let ctx = cl.cl_utility.u_make_context
      { (Sdk_runtime.default_ctxspec ()) with cs_opname = Some ("op" ^ string_of_int k) }
      cl.cl_rootctx in
  ctx.c_op

let () = test "concurrent resolutions share one cached operation" (fun () ->
    for round = 1 to rounds do
      let cl = Sdk_client.test () in
      let got = Array.init width (fun _ -> Array.make ops None) in
      let raised = at_once (fun n ->
          for k = 0 to ops - 1 do got.(n).(k) <- Some (resolve cl k) done) in
      check (Printf.sprintf "round %d raised: %s" round (String.concat "; " raised)) (raised = []);
      for k = 0 to ops - 1 do
        let cached = resolve cl k in
        for n = 0 to width - 1 do
          check (Printf.sprintf "round %d: op%d resolved to more than one Operation" round k)
            (match got.(n).(k) with Some op -> op == cached | None -> false)
        done
      done
    done)

let clean_str (cl : sdk_client) (text : string) : string =
  match cl.cl_utility.u_clean (root_of cl) (Str text) with Str s -> s | v -> stringify v

(* A project may start these for every client: a cache would answer some of
 * these requests, and a rate limit would hold them. The features a client
 * names itself come after, and win. *)
let bare (features : (string * value) list) : string * value =
  let off = Sdk_helpers.jo [("active", Bool false)] in
  ("feature", Sdk_helpers.jo (("cache", off) :: ("ratelimit", off) :: features))

(* A live client whose transport answers at once. *)
let live_client () : sdk_client =
  let fetch = Func (fun _ _ _ _ ->
      Sdk_helpers.jo [
        ("status", Num 200.); ("statusText", Str "OK"); ("headers", Sdk_helpers.jo []);
        ("json", Sdk_helpers.json_thunk (Sdk_helpers.jo [("ok", Bool true)]))]) in
  Sdk_client.make (Testutil.at_path (Sdk_helpers.jo [
      ("auth", Testutil.auth_off ());
      ("base", Str "http://concurrency.test/api");
      ("allow", Sdk_helpers.jo [("op", lst [Str "direct"])]);
      bare [];
      ("system", Sdk_helpers.jo [("fetch", fetch)])]))

(* Registers thread n's secrets, then counts the thread out of registering. *)
let register_secrets (cl : sdk_client) (round : int) (n : int) (registering : int Atomic.t) : unit =
  Fun.protect ~finally:(fun () -> Atomic.decr registering) (fun () ->
      for k = 1 to added do
        cl.cl_utility.u_clean_add (root_of cl) (Printf.sprintf "ADDED-SECRET-%d-%d-%d" round n k)
      done)

let every_secret_masked (cl : sdk_client) (round : int) : unit =
  for n = 0 to width / 2 - 1 do
    for k = 1 to added do
      let secret = Printf.sprintf "ADDED-SECRET-%d-%d-%d" round n k in
      check_str (Printf.sprintf "round %d: %s was registered but not masked" round secret)
        (clean_str cl secret) "[redacted]"
    done
  done

(* Secrets registered on some threads while others clean: every clean masks
 * what was registered before it, the longer secret whole, and no
 * registration is lost. *)
let () = test "concurrent registration keeps every secret masked" (fun () ->
    for round = 1 to rounds do
      let cl = Sdk_client.test () in
      let add v = cl.cl_utility.u_clean_add (root_of cl) v in
      for k = 1 to seeded do add (Printf.sprintf "SEEDED-SECRET-%d-%d" round k) done;
      let inner = Printf.sprintf "INNER-SECRET-%d" round in
      add inner;
      add ("OUTER-" ^ inner ^ "-TAIL");
      let text = "a " ^ inner ^ " b OUTER-" ^ inner ^ "-TAIL c" in
      check_str (Printf.sprintf "round %d" round) (clean_str cl text) masked;
      let registering = Atomic.make (width / 2) in
      let raised = at_once (fun n ->
          if n < width / 2 then register_secrets cl round n registering
          else
            while 0 < Atomic.get registering do
              let got = clean_str cl text in
              if got <> masked then failwith ("cleaned to: " ^ got);
              Thread.yield ()
            done) in
      check (Printf.sprintf "round %d raised: %s" round (String.concat "; " raised)) (raised = []);
      every_secret_masked cl round
    done)

(* Requests on one client while secrets register on it: each request copies
 * the client's options, the registry among them. *)
let () = test "concurrent requests survive registration" (fun () ->
    for round = 1 to rounds do
      let cl = live_client () in
      for k = 1 to seeded do
        cl.cl_utility.u_clean_add (root_of cl) (Printf.sprintf "SEEDED-SECRET-%d-%d" round k)
      done;
      let registering = Atomic.make (width / 2) in
      let raised = at_once (fun n ->
          if n < width / 2 then register_secrets cl round n registering
          else
            while 0 < Atomic.get registering do
              let res = Sdk_client.direct cl
                  (Sdk_helpers.jo [("path", Str (Printf.sprintf "p%d" n))]) in
              if Sdk_helpers.getp res "ok" <> Bool true then
                failwith ("a request failed: " ^ stringify res);
              Thread.yield ()
            done) in
      check (Printf.sprintf "round %d raised: %s" round (String.concat "; " raised)) (raised = []);
      every_secret_masked cl round
    done)

(* What a feature's requests need beside active: its options, the transport's
 * answer ("fail" with a 503, "slow" after the deadline), the figure in the
 * client's records that counts each request once, and the option a record
 * is sunk to. *)
type feature_run = {
  fr_options : (string * value) list;
  fr_answer : string;
  fr_count : string;
  fr_sink : string;
}

let feature_run (name : string) : feature_run =
  let run = { fr_options = []; fr_answer = ""; fr_count = ""; fr_sink = "" } in
  match name with
  | "audit" ->
    { run with fr_options = [("max", Num (float_of_int (counted_rounds * width)))];
               fr_count = "audit.records"; fr_sink = "sink" }
  | "clienttrack" -> { run with fr_count = "clienttrack.requests" }
  | "cost" -> { run with fr_count = "cost.total.calls"; fr_sink = "sink" }
  | "idempotency" ->
    { run with fr_options = [("methods", Sdk_helpers.ja [Str "GET"; Str "POST"])]; fr_count = "idempotency.issued" }
  | "log" -> { run with fr_options = [("logger", Func (fun _ _ _ _ -> Noval))] }
  | "metrics" -> { run with fr_count = "metrics.total.count" }
  | "netsim" -> { run with fr_count = "netsim.calls" }
  | "proxy" ->
    { run with fr_options = [("url", Str "http://proxy.concurrency.test:3128")]; fr_count = "proxy.routed" }
  | "ratelimit" -> { run with fr_options = [("rate", Num 1000000.)] }
  | "rbac" ->
    { run with fr_options = [("rules", Sdk_helpers.jo [("*", Str "read")]);
                             ("permissions", Sdk_helpers.ja [Str "read"])];
               fr_count = "rbac.allowed" }
  | "retry" ->
    { run with fr_options = [("count", Num 1.); ("delay", Sdk_helpers.jo [("min", Num 0.); ("max", Num 0.)])];
               fr_answer = "fail"; fr_count = "retry.attempts" }
  | "streaming" -> { run with fr_count = "streaming.opened" }
  | "telemetry" ->
    { run with fr_options = [("max", Num (float_of_int (counted_rounds * width)))];
               fr_count = "telemetry.spans" }
  | "timeout" -> { run with fr_options = [("ms", Num 1.)]; fr_answer = "slow"; fr_count = "timeout.count" }
  | _ -> run

(* A list of one record, or as answer says. *)
let feature_fetch (answer : string) : value =
  Func (fun _ _ _ _ ->
      if answer = "slow" then Thread.delay 0.01;
      let (status, text) = if answer = "fail" then (503., "Service Unavailable") else (200., "OK") in
      Sdk_helpers.jo [
        ("status", Num status); ("statusText", Str text);
        ("headers", Sdk_helpers.jo [("content-type", Str "application/json")]);
        ("json", Sdk_helpers.json_thunk (Sdk_helpers.ja [Sdk_helpers.jo [("id", Str "c1")]]))])

(* A live client with the named feature active under options, or with none. *)
let feature_client (feature : (string * value) option) (answer : string) : sdk_client =
  Sdk_client.make (Testutil.at_path (Sdk_helpers.jo ([
      ("auth", Testutil.auth_off ());
      ("base", Str "http://concurrency.test/api");
      ("system", Sdk_helpers.jo [("fetch", feature_fetch answer)]);
      bare (Option.to_list feature)])))

let entity_names () : string list =
  keysof (Sdk_helpers.getp (Sdk_config.shared_config ()) "entity")

(* Raises what failed. *)
let list_on (cl : sdk_client) (entname : string) : entity_obj list =
  match Sdk_client.entity cl entname Noval with
  | Some ent -> ent.e_list Noval Noval
  | None -> failwith ("no entity " ^ entname)

(* The first of the SDK's entities whose list succeeds on probe, if any. *)
let first_lister_on (probe : sdk_client) : string option =
  List.find_opt (fun name -> try ignore (list_on probe name); true with _ -> false) (entity_names ())

(* The first of the SDK's entities whose list succeeds, if any. *)
let first_lister () : string option = first_lister_on (feature_client None "")

(* The figure at path in the client's records: a count, or the length of a list. *)
let recorded (cl : sdk_client) (path : string) : int =
  match Sdk_helpers.getpath_s cl.cl_track path with
  | Num n -> int_of_float n
  | List r -> List.length !r
  | _ -> -1

(* Rounds of lists at once on one client with the feature active; false where
 * the client refuses the feature's options. *)
let feature_requests (name : string) (run : feature_run) : bool =
  let sunk = ref [] and sunk_lock = Mutex.create () in
  let options = Sdk_helpers.jo (("active", Bool true) :: run.fr_options) in
  if run.fr_sink <> "" then
    Sdk_helpers.setp options run.fr_sink (Func (fun _ record _ _ ->
        Mutex.lock sunk_lock;
        sunk := Sdk_helpers.getp record "seq" :: !sunk;
        Mutex.unlock sunk_lock;
        Noval));
  match feature_client (Some (name, options)) run.fr_answer with
  | exception e ->
    print_endline ("features: the client refuses " ^ name ^ ": " ^ fail_msg e);
    false
  | cl ->
    (* A feature can refuse a request by its shape, as validate refuses a list
     * missing a required parameter: list an entity it accepts. The limit of a
     * slow run is left out, as a busy machine passes it. *)
    let probed = if run.fr_answer = "slow" then [] else run.fr_options in
    let probe = feature_client (Some (name, Sdk_helpers.jo (("active", Bool true) :: probed))) "" in
    match first_lister_on probe with
    | None ->
      print_endline ("features: no entity lists with " ^ name ^ " active");
      false
    | Some entname ->
      let rounds = if run.fr_count = "" then feature_rounds else counted_rounds in
      let total = rounds * width in
      let raised = List.concat (List.init rounds (fun _ ->
          at_once (fun _ -> ignore (list_on cl entname)))) in
      (if run.fr_answer = "" then
         check (Printf.sprintf "%d of %d requests failed: %s" (List.length raised) total
                  (match raised with m :: _ -> m | [] -> "")) (raised = [])
       else
         check (Printf.sprintf "%d of %d requests succeeded against a %s transport"
                  (total - List.length raised) total run.fr_answer) (List.length raised = total));
      (if run.fr_count <> "" then
         let got = recorded cl run.fr_count in
         check (Printf.sprintf "%s is %d after %d requests" run.fr_count got total) (got = total));
      (if run.fr_sink <> "" then
         let distinct = List.length (List.sort_uniq compare !sunk) in
         check (Printf.sprintf "%d records carry %d distinct sequence numbers" (List.length !sunk) distinct)
           (distinct = total));
      true

(* Requests at once on one client with each of the SDK's features active: what
 * a feature keeps for the client is shared by every request, and counts each
 * request once. *)
let () = test "concurrent requests count once in each feature's record" (fun () ->
    match first_lister () with
    | None -> print_endline "features: skipped, no entity of this SDK lists"
    | Some _ ->
      let names = List.filter (fun name -> name <> "test")
          (keysof (Sdk_helpers.getp (Sdk_config.shared_config ()) "feature")) in
      let ran = ref 0 and failed = ref [] in
      List.iter (fun name ->
          match feature_requests name (feature_run name) with
          | true -> incr ran
          | false -> ()
          | exception Failure m -> failed := (name ^ ": " ^ m) :: !failed) names;
      Printf.printf "features: ran %d of %d\n%!" !ran (List.length names);
      check (String.concat "; " (List.rev !failed)) (!failed = []))

let made = 25

(* The first of the SDK's entities a test client creates and then lists, if any. *)
let first_creator () : string option =
  List.find_opt (fun name ->
      try
        let probe = Sdk_client.test () in
        match Sdk_client.entity probe name Noval with
        | Some ent ->
          ignore (ent.e_create (Sdk_helpers.jo [("id", Str "probe")]) Noval);
          List.length (ent.e_list Noval Noval) = 1
        | None -> false
      with _ -> false) (entity_names ())

(* Records created at once on one test-mode client: its mock keeps every one. *)
let () = test "concurrent requests on one test-mode client keep every record" (fun () ->
    match first_creator () with
    | None -> print_endline "test mode: no entity a test client creates and lists"
    | Some name ->
      let cl = Sdk_client.test () in
      let raised = at_once (fun n ->
          match Sdk_client.entity cl name Noval with
          | Some ent ->
            for i = 1 to made do
              ignore (ent.e_create (Sdk_helpers.jo [("id", Str (Printf.sprintf "c%d-%d" n i))]) Noval)
            done
          | None -> ()) in
      check ("raised: " ^ String.concat "; " raised) (raised = []);
      let kept = List.length (list_on cl name) in
      Printf.printf "test mode: kept %d of %d records\n%!" kept (width * made);
      check_int "records kept" kept (width * made))

let generates (name : string) : bool =
  match Sdk_helpers.getpath_s (Sdk_config.shared_config ()) ("feature." ^ name) with
  | Map _ -> true
  | _ -> false

(* A cache that keeps nothing passes each request by. *)
let () = test "requests pass a cache that keeps nothing" (fun () ->
    match first_lister () with
    | _ when not (generates "cache") -> print_endline "cache: skipped, this SDK lacks the cache feature"
    | None -> print_endline "cache: skipped, no entity of this SDK lists"
    | Some entname ->
      let cl = feature_client (Some ("cache", Sdk_helpers.jo [("active", Bool true); ("max", Num 0.)])) "" in
      let answered = List.length (List.filter (fun _ ->
          try ignore (list_on cl entname); true with _ -> false) [1; 2]) in
      Printf.printf "cache: max 0 answered %d of 2 requests\n%!" answered;
      check_int "requests answered" answered 2)

let signing_clients = 20
let signing_each = 10

(* Has the runtime switch threads every half millisecond, where its tick
 * switches every 50, so an update no lock guards is cut in two within a run. *)
let preempting (body : unit -> 'a) : 'a =
  match Sys.signal Sys.sigalrm (Sys.Signal_handle (fun _ -> Thread.yield ())) with
  | exception Invalid_argument _ -> body ()
  | previous ->
    let every slice = Unix.setitimer Unix.ITIMER_REAL { Unix.it_interval = slice; it_value = slice } in
    Fun.protect (fun () -> ignore (every 0.0005); body ())
      ~finally:(fun () -> ignore (every 0.); Sys.set_signal Sys.sigalrm previous)

(* The name of the SDK's hmac scheme, if it declares one. *)
let hmac_scheme () : string option =
  match Sdk_helpers.getp (Sdk_config.shared_config ()) "schemes" with
  | List r ->
    List.find_map (fun s -> match Sdk_helpers.getp s "kind", Sdk_helpers.getp s "name" with
        | Str "hmac", Str name -> Some name
        | _ -> None) !r
  | _ -> None

let answer (status : float) (body : value) : value =
  Sdk_helpers.jo [
    ("status", Num status); ("statusText", Str (if status = 200. then "OK" else "Refused"));
    ("headers", Sdk_helpers.jo [("content-type", Str "application/json")]);
    ("json", Sdk_helpers.json_thunk body)]

(* Answers a token request with a new access token, after the moment a token
 * endpoint takes, and an API request with a list of one record. While failing
 * is set, a token request takes longer and is answered 503. *)
let signing_fetch ?(failing = Atomic.make false) (refreshed : int Atomic.t) : value =
  Func (fun _ args _ _ ->
      let url = match args with List l -> (match !l with Str u :: _ -> u | _ -> "") | _ -> "" in
      if not (String.ends_with ~suffix:"/auth/token" url) then
        answer 200. (Sdk_helpers.ja [Sdk_helpers.jo [("id", Str "c1")]])
      else if Atomic.get failing then begin
        Atomic.incr refreshed;
        Thread.delay 0.3;
        answer 503. Noval
      end
      else begin
        Thread.delay 0.001;
        answer 200. (Sdk_helpers.jo [("access_token", Str ("ACCESS" ^ string_of_int (Atomic.fetch_and_add refreshed 1)))])
      end)

(* The name of the first set without a signing scheme, which the secrets
 * feature can refresh a token for, if the SDK declares one. *)
let refreshing_set () : string option =
  match Sdk_helpers.getp (Sdk_config.shared_config ()) "sets" with
  | List r ->
    List.find_map (fun set ->
        match Sdk_helpers.getp set "scheme", Sdk_helpers.getp set "name" with
        | List schemes, Str name
          when !schemes <> [] && not (List.exists (fun s -> Sdk_helpers.getp s "kind" = Str "hmac") !schemes) ->
          Some name
        | _ -> None) !r
  | _ -> None

(* A live client that signs each request with the key and the secret its
 * secrets feature resolves from its options. Its exchange is on, and its set
 * has no scheme to place a refreshed token, so it refreshes none. *)
let signing_client (scheme : string) (fetch : value) : sdk_client =
  let exchange = Sdk_helpers.jo [("active", Bool true)] in
  let given = Sdk_helpers.jo [
      ("refresh", Str "CONCURRENCY-REFRESH");
      ("auth", Sdk_helpers.jo [("scheme", Str scheme)]);
      ("base", Str "http://concurrency.test/api");
      ("system", Sdk_helpers.jo [("fetch", fetch)]);
      bare [
          ("hmac", Sdk_helpers.jo [("active", Bool true)]);
          ("secrets", Sdk_helpers.jo [("active", Bool true); ("exchange", exchange)])]] in
  Sdk_client.make (Testutil.at_path
                     (Testutil.bound ~key:"concurrency-signing-id" ~pass:"concurrency-signing-key" given))

(* A live client whose secrets feature refreshes the credential its set sends, with
 * the refresh token it is given. The set of a lone scheme can have no name. *)
let refreshing_client ?fetch (set : string) : sdk_client =
  let exchange = Sdk_helpers.jo [("active", Bool true)] in
  let named = if set = "" then [] else [("auth", Sdk_helpers.jo [("scheme", Str set)])] in
  let system = Option.map (fun fetch -> ("system", Sdk_helpers.jo [("fetch", fetch)])) fetch in
  Sdk_client.make (Testutil.at_path (Sdk_helpers.jo (named @ Option.to_list system @ [
      ("refresh", Str "CONCURRENCY-REFRESH");
      ("base", Str "http://concurrency.test/api");
      bare [("secrets", Sdk_helpers.jo [("active", Bool true); ("exchange", exchange)])]])))

(* Rounds of first requests at once, each round on two new clients: the
 * requests of one are each resolved and signed once and refresh nothing, and those
 * of the other refresh one token between them. A refreshed token goes to a scheme
 * that sends a credential and never to one that signs, so no one client does
 * both. *)
let () = test "concurrent first requests refresh one token and are each signed once" (fun () ->
    match first_lister (), hmac_scheme (), refreshing_set () with
    | _ when not (generates "hmac" && generates "secrets") ->
      print_endline "signing: skipped, this SDK lacks the hmac or the secrets feature"
    | _, None, _ -> print_endline "signing: skipped, this SDK declares no hmac scheme"
    | _, _, None -> print_endline "signing: skipped, this SDK declares no set a refreshed token goes to"
    | None, _, _ -> print_endline "signing: skipped, no entity of this SDK lists"
    | Some entname, Some scheme, Some set ->
      let refreshed = Atomic.make 0 and unrefreshed = Atomic.make 0 in
      let total = signing_clients * width * signing_each in
      let signed = ref 0 and resolved = ref 0 and refresher_resolved = ref 0 and refreshes = ref 0 in
      let signer_refreshes = ref 0 in
      let raised = ref [] in
      let add sum cl path = sum := !sum + max 0 (recorded cl path) in
      let lists cl = at_once (fun _ -> for _ = 1 to signing_each do ignore (list_on cl entname) done) in
      preempting (fun () ->
          for _ = 1 to signing_clients do
            let signer = signing_client scheme (signing_fetch unrefreshed) in
            let refresher = refreshing_client ~fetch:(signing_fetch refreshed) set in
            let signing = lists signer in
            let refreshing = lists refresher in
            raised := !raised @ signing @ refreshing;
            add signed signer "hmac.signed";
            add resolved signer "secrets.resolves";
            add signer_refreshes signer "secrets.refreshes";
            add refresher_resolved refresher "secrets.resolves";
            add refreshes refresher "secrets.refreshes"
          done);
      Printf.printf "signing: %d signing clients signed %d and resolved %d of %d requests and refreshed %d token(s); %d refreshing clients refreshed %d token(s)\n%!"
        signing_clients !signed !resolved total (Atomic.get unrefreshed) signing_clients (Atomic.get refreshed);
      check (Printf.sprintf "%d requests failed: %s" (List.length !raised)
               (match !raised with m :: _ -> m | [] -> "")) (!raised = []);
      check_int "hmac.signed" !signed total;
      check_int "secrets.resolves" !resolved total;
      check_int "secrets.refreshes of the signing clients" !signer_refreshes 0;
      check_int "tokens the signing clients refreshed" (Atomic.get unrefreshed) 0;
      check_int "secrets.resolves of the refreshing clients" !refresher_resolved total;
      check_int "secrets.refreshes" !refreshes signing_clients;
      check_int "tokens refreshed" (Atomic.get refreshed) signing_clients)

let contains (text : string) (part : string) : bool =
  let n = String.length part in
  let rec at i = i + n <= String.length text && (String.sub text i n = part || at (i + 1)) in
  at 0

(* The set and the entity a test of refreshes lists with, or None, saying why. *)
let refreshing_lister (name : string) : (string * string) option =
  let declared = Testutil.at_home (Sdk_helpers.getp (Sdk_config.shared_config ()) "options") in
  let skipped why = Printf.printf "%s: skipped, %s\n%!" name why; None in
  match refreshing_set (), first_lister () with
  | _ when not (generates "secrets") -> skipped "this SDK lacks the secrets feature"
  | _ when is_nullish (Sdk_helpers.getp declared "auth") -> skipped "this SDK's config declares no auth"
  | None, _ -> skipped "this SDK declares no set a refreshed token goes to"
  | _, None -> skipped "no entity of this SDK lists"
  | Some set, Some entname -> Some (set, entname)

let guarded_each = 100

(* How many requests at once on one client with no transport of its own fail
 * with the error of the GET-only guard, which refuses each token request. *)
let guarded_requests (set : string) (entname : string) : int =
  let carried = Atomic.make 0 in
  let prior = Option.value ~default:"" (Sys.getenv_opt "VOXGIG_GETONLY_GUARD") in
  Fun.protect ~finally:(fun () -> Unix.putenv "VOXGIG_GETONLY_GUARD" prior) (fun () ->
      Unix.putenv "VOXGIG_GETONLY_GUARD" "TRUE";
      let cl = refreshing_client set in
      ignore (preempting (fun () -> at_once (fun _ ->
          for _ = 1 to guarded_each do
            match list_on cl entname with
            | _ -> ()
            | exception Sdk_error_exc e when e.err_code = "fetch_getonly_block" -> Atomic.incr carried
            | exception _ -> ()
          done))));
  Atomic.get carried

(* First requests at once on one client while its token endpoint fails: they
 * make one refresh between them and each fails with its error, and the first
 * request after it refreshes again. *)
let () = test "concurrent first requests share one failed refresh" (fun () ->
    match refreshing_lister "refresh" with
    | None -> ()
    | Some (set, entname) ->
      let made = Atomic.make 0 and failing = Atomic.make true in
      let cl = refreshing_client ~fetch:(signing_fetch ~failing made) set in
      let raised = at_once (fun _ -> ignore (list_on cl entname)) in
      let shared = List.length (List.filter (fun m -> contains m "token exchange failed: 503") raised) in
      let first = Atomic.get made in
      Atomic.set failing false;
      let next = match list_on cl entname with _ -> "" | exception e -> fail_msg e in
      Printf.printf "refresh: %d of %d first requests shared %d failed refresh(s)\n%!" shared width first;
      check_int "refreshes by the first requests" first 1;
      check_int "first requests failed with the refresh's error" shared width;
      check ("the request after the failure failed: " ^ next) (next = "");
      check_int "refreshes" (Atomic.get made) 2;
      let guarded = guarded_requests set entname in
      Printf.printf "refresh: %d of %d requests carried the GET-only guard's error\n%!"
        guarded (guarded_each * width);
      check_int "requests that carried the guard's error" guarded (guarded_each * width))

let token_takes = 0.02
let stagger = 0.005

type spent = {
  cl : sdk_client;
  refreshed : int Atomic.t;
  refused : int Atomic.t;
  failing : bool Atomic.t;
}

(* Whether a request carries FIRST-ACCESS where a credential goes: its URL or a
 * header, where a Basic pair starts with the token's own encoding. *)
let carries_first (url : string) (fetchdef : value) : bool =
  let headers = Testutil.header_pairs (Sdk_helpers.getp fetchdef "headers") in
  List.exists (fun text ->
      contains text "FIRST-ACCESS" || contains text (Sdk_helpers.base64_encode "FIRST-ACCESS"))
    (url :: List.map snd headers)

(* A client that holds FIRST-ACCESS, good for `life` seconds and refused by the
 * API from now on, with what its endpoint and its API count. Under `gap` the
 * refusals wait for every request to arrive, then come that many seconds
 * apart. *)
let spent_client ?gap ?(life = 3600.) ((set, entname) : string * string) : spent =
  let refreshed = Atomic.make 0 and refused = Atomic.make 0 in
  let failing = Atomic.make false and spent = Atomic.make false in
  let refresh () =
    let n = Atomic.fetch_and_add refreshed 1 in
    Thread.delay token_takes;
    if Atomic.get failing then answer 503. Noval
    else answer 200. (Sdk_helpers.jo
                        (if Atomic.get spent then [("access_token", Str ("NEXT-ACCESS-" ^ string_of_int n))]
                         else [("access_token", Str "FIRST-ACCESS"); ("expires_in", Num life)])) in
  let refuse () =
    let n = Atomic.fetch_and_add refused 1 in
    Option.iter (fun gap ->
        while Atomic.get refused < width do Thread.delay 0.001 done;
        Thread.delay (float_of_int n *. gap)) gap;
    answer 401. Noval in
  let fetch = Func (fun _ args _ _ ->
      let (url, fetchdef) = match args with
        | List { contents = Str url :: fetchdef :: _ } -> (url, fetchdef)
        | _ -> ("", Noval) in
      if String.ends_with ~suffix:"/auth/token" url then refresh ()
      else if Atomic.get spent && carries_first url fetchdef then refuse ()
      else answer 200. (Sdk_helpers.ja [Sdk_helpers.jo [("id", Str "c1")]])) in
  let cl = refreshing_client ~fetch set in
  ignore (list_on cl entname);
  Atomic.set refreshed 0;
  Atomic.set spent true;
  { cl; refreshed; refused; failing }

let one_by_one (cl : sdk_client) (entname : string) : string list =
  at_once (fun n ->
      Thread.delay (float_of_int n *. stagger);
      ignore (list_on cl entname))

(* Requests at once whose token the API refuses, each refusal later than the one
 * before: they make one refresh between them. Where it fails, each is answered
 * with the API's refusal, and the next request refreshes again. *)
let () = test "concurrent refused requests share one refresh" (fun () ->
    match refreshing_lister "refusal" with
    | None -> ()
    | Some ((_, entname) as lister) ->
      let { cl; refreshed; refused; _ } = spent_client ~gap:stagger lister in
      let raised = at_once (fun _ -> ignore (list_on cl entname)) in
      Printf.printf "refusal: %d of %d refused requests shared %d refresh(s)\n%!"
        (width - List.length raised) (Atomic.get refused) (Atomic.get refreshed);
      check ("raised: " ^ String.concat "; " raised) (raised = []);
      check_int "requests refused" (Atomic.get refused) width;
      check_int "refreshes" (Atomic.get refreshed) 1;

      let { cl; refreshed; failing; _ } = spent_client ~gap:stagger lister in
      Atomic.set failing true;
      let raised = at_once (fun _ -> ignore (list_on cl entname)) in
      let answered = List.length (List.filter (fun m -> contains m "401") raised) in
      Printf.printf "refusal: %d of %d refused requests shared %d failed refresh(s)\n%!"
        answered width (Atomic.get refreshed);
      check_int "requests answered with the API's refusal" answered width;
      check_int "failed refreshes" (Atomic.get refreshed) 1;
      Atomic.set failing false;
      ignore (list_on cl entname);
      check_int "refreshes" (Atomic.get refreshed) 2)

(* Requests begun one after another while a token is refreshed, each with the
 * token held when it began: one refused for its token takes the one refreshed
 * since, rather than refreshing again. *)
let () = test "concurrent requests made while a token is refreshed share that refresh" (fun () ->
    match refreshing_lister "placement" with
    | None -> ()
    | Some ((_, entname) as lister) ->
      let { cl; refreshed; _ } = spent_client lister in
      let raised = one_by_one cl entname in
      Printf.printf "placement: %d of %d requests made while a token was refreshed shared %d refresh(s)\n%!"
        (width - List.length raised) width (Atomic.get refreshed);
      check ("raised: " ^ String.concat "; " raised) (raised = []);
      check_int "refreshes" (Atomic.get refreshed) 1)

(* Requests begun one after another once the token is past its life: they make
 * one renewal between them, and none sends the spent token. *)
let () = test "concurrent requests past their token's life share one renewal" (fun () ->
    match refreshing_lister "renewal" with
    | None -> ()
    | Some ((_, entname) as lister) ->
      let { cl; refreshed; refused; _ } = spent_client ~life:1. lister in
      Thread.delay 1.1;
      let raised = one_by_one cl entname in
      Printf.printf "renewal: %d of %d requests past their token's life shared %d refresh(s)\n%!"
        (width - List.length raised) width (Atomic.get refreshed);
      check ("raised: " ^ String.concat "; " raised) (raised = []);
      check_int "refreshes" (Atomic.get refreshed) 1;
      check_int "requests that sent the spent token" (Atomic.get refused) 0)

let () =
  List.iter (fun m -> print_endline ("FAIL " ^ m)) (List.rev !failures);
  Printf.printf "concurrency_test: %d passed, %d failed\n" !npass !nfail;
  if !nfail > 0 then exit 1

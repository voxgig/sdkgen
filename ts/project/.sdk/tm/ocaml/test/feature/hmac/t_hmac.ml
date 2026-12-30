(* Behavioural tests for the hmac feature - the ocaml port of
 * tm/ts/test/feature/hmac/Hmac.test.ts. The client is in test mode unless a
 * case says otherwise, and its system.fetch records what it is sent.
 *
 * This file lives in the test/feature/ container on purpose: `target add`
 * trims it, with the feature source, for a project whose model does not
 * select `hmac`. *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers
open Testutil

(* The vendor's published example request, and the same request as a POST. *)
let apikey = "api_0c169931aa624727a6d7202ab1e9d320"
let secret = "6bf6b48e1794489598bbef89aab69948"
let nonce = "42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67"
let now = 1664932648.0
let base = "https://api.payconex.net"
let path = "/api/v4/accounts/220614966801/webhooks/wbh_5249941f13564471b3be9f96a6d532c1"
let get_header = "Hmac id=\"" ^ apikey ^ "\", nonce=\"" ^ nonce ^ "\", timestamp=\"1664932648\", "
                 ^ "response=\"9c478d98a80468e42c7acdcd070b7a531042725b28752e631d25118099f9460a\""
let posted_body = "{\"url\":\"https://example.test/hook\",\"events\":[\"payment.created\"]}"
let posted_header = "Hmac id=\"" ^ apikey ^ "\", nonce=\"" ^ nonce ^ "\", timestamp=\"1664932648\", "
                    ^ "response=\"71defdfbb5d3835c147534dd8f8d35cf17980f63d51984e73254b7641d227882\""

(* The vendor's format as the generator compiles it. *)
let vendor_format =
  "{\"header\":\"authorization\","
  ^ "\"value\":[\"Hmac id=\\\"\",\"id\",\"\\\", nonce=\\\"\",\"nonce\",\"\\\", timestamp=\\\"\","
  ^ "\"timestamp\",\"\\\", response=\\\"\",\"signature\",\"\\\"\"],"
  ^ "\"sign\":[\"\",\"method\",\" \",\"path\",\"\\n\",\"nonce\",\"\\n\",\"timestamp\",\"\\n\\n\","
  ^ "\"bodyhash\",\"\"],"
  ^ "\"digest\":\"sha256\",\"decode\":\"utf8\",\"output\":\"hex\","
  ^ "\"body\":{\"digest\":\"sha256\",\"output\":\"hex\"},"
  ^ "\"nonce\":{\"bytes\":32,\"output\":\"hex\"},\"time\":\"unix\",\"path\":\"path\"}"

let config = Sdk_config.make_config ()

let scheme =
  match getp config "schemes" with
  | List r -> (match List.find_opt (fun s -> getp s "kind" = Str "hmac") !r with Some s -> s | None -> Noval)
  | _ -> Noval

let header = match getpath_s scheme "hmac.header" with Str h -> h | _ -> ""

(* Whether the project requires the credential of the set the scheme is sent alone in. *)
let required =
  match getp config "sets" with
  | List r ->
    List.exists (fun set ->
        (match Sdk_option.schemes_of set with
         | [one] -> veq (getp one "name") (getp scheme "name")
         | _ -> false)
        && (match getp set "credential" with List c -> !c <> [] | _ -> false)) !r
  | _ -> false

let contains (hay : string) (needle : string) : bool =
  let lh = String.length hay and ln = String.length needle in
  let rec at i = i + ln <= lh && (String.sub hay i ln = needle || at (i + 1)) in
  ln = 0 || at 0

(* Executed-case count, for the line the lane reads. *)
let ran = ref 0

(* The harness has no skip of its own, so a skip is a printed reason. *)
let case (name : string) (skip : string option) (f : unit -> unit) : unit =
  incr ran;
  match skip with
  | Some why -> Printf.printf "SKIP hmac: %s\n" why
  | None -> Testutil.test ("hmac." ^ name) f

let no_scheme = if scheme = Noval then Some "this SDK's API declares no hmac scheme" else None

let no_vendor =
  match no_scheme with
  | Some _ -> no_scheme
  | None ->
    if veq (Sdk_json.json_read vendor_format) (getp scheme "hmac") then None
    else Some "this SDK's hmac scheme does not sign as the vendor example does"

let without (name : string) : string option =
  match getpath_s config ("feature." ^ name) with
  | Map _ -> None
  | _ -> Some ("this SDK was generated without the " ^ name ^ " feature")

let either a b = match a with Some _ -> a | None -> b

(* Test mode answers from the mock unless the test feature is switched off,
   as these clients' own transport must answer. *)
let unmocked (feature : value) : value =
  match getpath_s config "feature.test", feature with
  | Map _, List r -> List (ref (List.map clone !r @ [jo [("name", Str "test"); ("active", Bool false)]]))
  | Map _, Map _ when getp feature "test" = Noval ->
    let out = clone feature in
    setp out "test" (jo [("active", Bool false)]);
    out
  | _ -> feature

(* ---- the recording transport ---- *)

type wire = { sent : value list ref; mutable statuses : int list }

let wire_fetch (w : wire) : value =
  Func (fun _ args _ _ ->
      let fd = match args with List l -> (match !l with _ :: fd :: _ -> fd | _ -> Noval) | _ -> Noval in
      w.sent := !(w.sent) @ [clone fd];
      let n = List.length !(w.sent) in
      let status = List.nth w.statuses (min n (List.length w.statuses) - 1) in
      jo [("status", Num (float_of_int status));
          ("statusText", Str (if status < 400 then "OK" else "ERR"));
          ("headers", jo [("content-type", Str "application/json")]);
          ("body", Str "not-used");
          ("json", json_thunk (jo [("id", Str "i1")]))])

let sent_header (w : wire) (i : int) (name : string) : value =
  match List.nth_opt !(w.sent) i with
  | Some fd -> getp (getp fd "headers") name
  | None -> Noval

type over = {
  feature : value;
  statuses : int list;
  seam : (string * value) list;
  live : bool;
  key : string;
  secret_ : string;
}

let over () = {
  feature = jo [("hmac", jo [("active", Bool true)])];
  statuses = [200];
  seam = [("now", Num now); ("nonce", Str nonce)];
  live = false;
  key = apikey;
  secret_ = secret;
}

(* A client of the hmac scheme whose transport records what it is sent and
   answers with the statuses given. *)
let client (o : over) : sdk_client * wire =
  let w = { sent = ref []; statuses = o.statuses } in
  let c = Sdk_client.make (at_path (bound ~key:o.key ~pass:o.secret_ (jo [
      ("test", jo [("active", Bool (not o.live))]);
      ("base", Str base);
      ("path", jo [("prefix", Str ""); ("suffix", Str "")]);
      ("allow", jo [("op", lst [Str "direct"; Str "graphql"])]);
      ("auth", jo [("scheme", getp scheme "name")]);
      ("system", jo (o.seam @ [("fetch", wire_fetch w)]));
      ("feature", unmocked o.feature)]))) in
  (c, w)

let direct ?body ?headers (c : sdk_client) (meth : string) : value =
  let args = jo [("method", Str meth); ("path", Str path)] in
  (match body with Some b -> setp args "body" (Str b) | None -> ());
  (match headers with Some h -> setp args "headers" h | None -> ());
  Sdk_client.direct c args

let res_ok (res : value) : bool = getp res "ok" = Bool true

let res_err (res : value) : string =
  match getp res "err" with
  | Str s -> s
  | Map _ as m -> (match getp m "message" with Str s -> s | _ -> stringify m)
  | _ -> ""

let record (c : sdk_client) (key : string) : int =
  match getpath_s c.cl_track ("hmac." ^ key) with Num n -> int_of_float n | _ -> -1

let retry () = jo [("active", Bool true); ("delay", jo [("min", Num 1.); ("max", Num 1.)]);
                   ("jitter", Bool false)]

let named name opts = setp opts "name" (Str name); opts

(* The client signing with the format given in place of its API's. *)
let signing_as (c : sdk_client) (format : value) : unit =
  match c.cl_rootctx with
  | Some root ->
    (match List.find_opt (fun s -> getp s "kind" = Str "hmac")
             (Sdk_option.schemes_of (Sdk_option.option root Sdk_option.derived_set)) with
     | Some signs ->
       let held = getp signs "hmac" in
       List.iter (fun k -> setp held k (getp format k)) (keysof format)
     | None -> ())
  | None -> ()

let field_of (value : string) (name : string) : string =
  let key = name ^ "=\"" in
  let lv = String.length value and lk = String.length key in
  let rec find i = if i + lk > lv then None else if String.sub value i lk = key then Some (i + lk)
    else find (i + 1) in
  match find 0 with
  | None -> ""
  | Some at -> (match String.index_from_opt value at '"' with
      | Some e -> String.sub value at (e - at) | None -> "")

let hex_mac key data = Hmac_crypto.hex (Hmac_feature.hmac key data)

(* Whether the vendor's format, keyed by the secret given, signs a request of
   that body as the value says. *)
let verify ?(body = "") (meth : string) (p : string) (value : string) (key : string) : bool =
  let signing = meth ^ " " ^ p ^ "\n" ^ field_of value "nonce" ^ "\n" ^ field_of value "timestamp"
                ^ "\n\n" ^ Hmac_crypto.sha256hex body in
  field_of value "nonce" <> "" && field_of value "response" = hex_mac key signing

let () =
  case "a GET is signed as the vendor signs it" no_vendor (fun () ->
      let c, w = client (over ()) in
      check "get: the request completes" (res_ok (direct c "GET"));
      check_vstr "get: the vendor's signature" (sent_header w 0 "authorization") get_header;
      check_int "get: signed once" (record c "signed") 1;
      check_int "get: refused none" (record c "refused") 0);

  case "a POST hashes the body it sends" no_vendor (fun () ->
      let c, w = client (over ()) in
      check "post: the request completes" (res_ok (direct ~body:posted_body c "POST"));
      check_vstr "post: the body as sent" (getp (List.hd !(w.sent)) "body") posted_body;
      check_vstr "post: the body's signature" (sent_header w 0 "authorization") posted_header;
      List.iter (fun (body, text) ->
          let c, w = client (over ()) in
          check ("post: " ^ text ^ " completes")
            (res_ok (Sdk_client.direct c (jo [("method", Str "POST"); ("path", Str path); ("body", body)])));
          check_vstr ("post: " ^ text ^ " as sent") (getp (List.hd !(w.sent)) "body") text;
          check ("post: the signature of " ^ text)
            (match sent_header w 0 "authorization" with
             | Str s -> verify ~body:text "POST" path s secret
             | _ -> false))
        [(Num 42., "42"); (Num 2.5, "2.5"); (Bool true, "true"); (Bool false, "false")]);

  case "an untyped body is signed with the type it is sent with" no_scheme (fun () ->
      let c, w = client (over ()) in
      let format = Sdk_json.json_read vendor_format in
      setp format "sign" (ja (List.map (fun p -> Str p)
                                [""; "method"; " "; "path"; "\n"; "contenttype"; "\n"; "nonce"; "\n";
                                 "timestamp"; ""]));
      signing_as c format;
      (* The request reaches the signer untyped, whatever this SDK's default headers say. *)
      (match c.cl_rootctx with
       | Some root ->
         let u = cu root in
         let signing = u.u_fetcher in
         u.u_fetcher <- (fun ctx url fd ->
             let untyped = jo (List.map (fun k -> (k, getp fd k)) (keysof fd)) in
             let given = getp fd "headers" in
             setp untyped "headers"
               (jo (List.filter_map (fun k ->
                    if String.lowercase_ascii k = "content-type" then None else Some (k, getp given k))
                    (keysof given)));
             signing ctx url untyped)
       | None -> ());
      check "type: the request completes" (res_ok (direct ~body:posted_body c "POST"));
      (* No transport here adds a type of its own, so none is signed or sent. *)
      check "type: sent untyped" (sent_header w 0 "content-type" = Noval);
      let signed = "POST " ^ path ^ "\n\n" ^ nonce ^ "\n" ^ Printf.sprintf "%.0f" now in
      let sent = match sent_header w 0 "authorization" with Str s -> s | _ -> "" in
      check_str "type: the type sent is the type signed" (field_of sent "response")
        (hex_mac secret signed));

  case "a hex key signs as the bytes it spells" no_scheme (fun () ->
      let headers = List.map (fun (key, decode) ->
          let c, w = client { (over ()) with secret_ = key } in
          let format = Sdk_json.json_read vendor_format in
          setp format "decode" (Str decode);
          signing_as c format;
          check ("hex: the request completes, " ^ decode) (res_ok (direct c "GET"));
          check_int ("hex: signed once, " ^ decode) (record c "signed") 1;
          check_int ("hex: refused none, " ^ decode) (record c "refused") 0;
          let sent = match sent_header w 0 "authorization" with Str s -> s | _ -> "" in
          check "hex: verifies keyed by Jefe" (verify "GET" path sent "Jefe");
          sent) [("Jefe", "utf8"); ("4a656665", "hex")] in
      check_str "hex: the same signature" (List.nth headers 1) (List.nth headers 0));

  (* SHA-512 is not carried: the client refuses a scheme that needs it instead. *)
  case "rfc 4231 case 2" None (fun () ->
      check_str "rfc 4231: case 2"
        (Hmac_crypto.hex (Hmac_feature.hmac "Jefe" "what do ya want for nothing?"))
        "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843");

  case "a digest the signer does not carry is refused" None (fun () ->
      let body = jo [("digest", Str "sha512")] in
      let s = jo [("name", Str "hmac");
                  ("hmac", jo [("digest", Str "sha256"); ("body", body)])] in
      check "digest: sha512 is not carried" (Sdk_runtime.uncarried_digest s = Some "sha512");
      check "digest: the refusal names it"
        (contains (Sdk_runtime.digest_refusal "SDK" "hmac" "sha512") "'hmac' signs with sha512");
      setp body "digest" (Str "sha256");
      check "digest: sha256 is carried" (Sdk_runtime.uncarried_digest s = None));

  case "each attempt a retry makes is signed afresh" (either no_scheme (without "retry")) (fun () ->
      let on () = jo [("active", Bool true)] in
      List.iter (fun feature ->
          let c, w = client { (over ()) with feature; statuses = [503; 200];
                                             seam = [("now", Num now)] } in
          check "retry: the request completes" (res_ok (direct c "GET"));
          check_int "retry: two attempts" (List.length !(w.sent)) 2;
          check "retry: one signature per attempt"
            (not (veq (sent_header w 0 header) (sent_header w 1 header)));
          check_int "retry: signed twice" (record c "signed") 2)
        [ja [named "hmac" (on ()); named "retry" (retry ())];
         ja [named "retry" (retry ()); named "hmac" (on ())];
         jo [("hmac", on ()); ("retry", retry ())]]);

  (* This SDK ships no transport for a listener to answer, so the supplied
     fetch answers for both origins, home and away, and a read transfer is
     the request whose redirects the SDK follows itself. *)
  case "a redirect chain that has left its first origin is never signed again" no_scheme (fun () ->
      let home = "http://127.0.0.1:8401" and away = "http://127.0.0.1:8402" in
      let seen = ref [] in
      let moved location =
        jo [("status", Num 307.); ("statusText", Str "Temporary Redirect");
            ("headers", jo [("location", Str location)]); ("body", Str "")] in
      let fetch = Func (fun _ args _ _ ->
          let url, fd = match args with
            | List l -> (match !l with Str u :: fd :: _ -> (u, fd) | _ -> ("", Noval))
            | _ -> ("", Noval) in
          seen := !seen @ [(url, clone (getp fd "headers"))];
          if url = home ^ "/first" then moved (away ^ "/second")
          else if url = away ^ "/second" then moved "/third"
          else if url = away ^ "/third" then moved (home ^ "/fourth")
          else jo [("status", Num 200.); ("statusText", Str "OK");
                   ("headers", jo [("content-type", Str "application/json")]);
                   ("body", Str "{\"id\":\"i1\"}");
                   ("json", json_thunk (jo [("id", Str "i1")]))]) in
      let c = Sdk_client.make (at_path (bound ~key:apikey ~pass:secret (jo [
          ("test", jo [("active", Bool false)]);
          ("base", Str home);
          ("path", jo [("prefix", Str ""); ("suffix", Str "")]);
          ("allow", jo [("op", lst [Str "direct"; Str "graphql"])]);
          ("auth", jo [("scheme", getp scheme "name")]);
          ("system", jo [("fetch", fetch)]);
          ("feature", jo [("hmac", jo [("active", Bool true)])])]))) in
      signing_as c (Sdk_json.json_read vendor_format);
      let res = Sdk_client.direct c (jo [("method", Str "GET"); ("path", Str "/first");
                                         ("ctrl", jo [("transfer", jo [("direction", Str "read")])])]) in
      check ("chain: the request completes " ^ res_err res) (res_ok res);
      let asked = [home ^ "/first"; away ^ "/second"; away ^ "/third"; home ^ "/fourth"] in
      check_int "chain: four requests" (List.length !seen) (List.length asked);
      List.iteri (fun i (url, headers) ->
          check_str "chain: each request in order" url (List.nth asked i);
          let sent = Sdk_media.header_ci headers "authorization" in
          if i = 0 then
            check "chain: the first request verifies"
              (match sent with Str s -> verify "GET" "/first" s secret | _ -> false)
          else check ("chain: " ^ url ^ " carries no signature") (sent = Noval)) !seen;
      check_int "chain: signed once" (record c "signed") 1;
      check_int "chain: refused none" (record c "refused") 0);

  case "a cached response is never signed" (either no_scheme (without "cache")) (fun () ->
      let c, w = client { (over ()) with
                          feature = jo [("cache", jo [("active", Bool true); ("ttl", Num 10000.)]);
                                        ("hmac", jo [("active", Bool true)])] } in
      ignore (direct c "GET");
      ignore (direct c "GET");
      check_int "cache: one request sent" (List.length !(w.sent)) 1;
      check_int "cache: signed once" (record c "signed") 1);

  (* A multipart body, and a function body the transport reads as it sends,
     cannot be hashed without buffering. *)
  case "a multipart body is refused" no_scheme (fun () ->
      let h = getp scheme "hmac" in
      if not (contains (stringify (getp h "sign") ^ stringify (getp h "value")) "bodyhash") then
        print_endline "SKIP hmac: this SDK's hmac scheme does not hash the body"
      else begin
        let c, w = client (over ()) in
        let res = direct ~body:"--x--"
            ~headers:(jo [("content-type", Str "multipart/form-data; boundary=x")]) c "POST" in
        check "multipart: refused" (not (res_ok res));
        check ("multipart: " ^ res_err res) (contains (res_err res) "a multipart body");
        check_int "multipart: nothing sent" (List.length !(w.sent)) 0;
        check_int "multipart: signed none" (record c "signed") 0;
        check_int "multipart: refused once" (record c "refused") 1;
        let reads = ref 0 in
        let sc, sw = client (over ()) in
        let sres = Sdk_client.direct sc (jo [("method", Str "PUT"); ("path", Str path);
                                             ("body", Func (fun _ _ _ _ -> incr reads; Noval))]) in
        check "stream: refused" (not (res_ok sres));
        check ("stream: " ^ res_err sres) (contains (res_err sres) "a stream body");
        check_int "stream: nothing sent" (List.length !(sw.sent)) 0;
        check_int "stream: the body was not read" !reads 0;
        check_int "stream: signed none" (record sc "signed") 0;
        check_int "stream: refused once" (record sc "refused") 1
      end);

  case "the seams are read in test mode only" no_scheme (fun () ->
      let c1, w1 = client (over ()) in
      let c2, w2 = client (over ()) in
      ignore (direct c1 "GET");
      ignore (direct c2 "GET");
      check "seam: the same signature twice in test mode"
        (veq (sent_header w1 0 header) (sent_header w2 0 header));
      let c3, w3 = client { (over ()) with live = true } in
      ignore (direct c3 "GET");
      let live = sent_header w3 0 header in
      check "seam: live signs afresh"
        (match live with Str _ -> not (veq live (sent_header w1 0 header)) | _ -> false);
      check "seam: live ignores the nonce option"
        (match live with Str s -> not (contains s nonce) | _ -> false));

  case "a test client without a credential sends unsigned" no_scheme (fun () ->
      let c, w = client { (over ()) with key = ""; secret_ = "" } in
      check "unsigned: the request completes" (res_ok (direct c "GET"));
      check "unsigned: no signature" (sent_header w 0 header = Noval);
      check_int "unsigned: signed none" (record c "signed") 0;
      check_int "unsigned: refused none" (record c "refused") 0);

  (* Switched off by name: an empty map keeps a model default that turns it on.
   * Where the project requires the credential the client is refused; else it
   * sends the request unsigned, and the refusal names the feature. *)
  case "a live client without the feature is refused only where its credential is required" no_scheme
    (fun () ->
      let off = jo [("hmac", jo [("active", Bool false)])] in
      if required then begin
        let msg =
          try ignore (client { (over ()) with live = true; feature = off }); ""
          with Sdk_error_exc e -> e.err_msg in
        check "inactive: refused at construction" (msg <> "");
        check ("inactive: " ^ msg) (contains msg "signs every request")
      end
      else begin
        let c, w = client { (over ()) with live = true; feature = off; statuses = [401] } in
        let u = c.cl_utility in
        let point = jo [("parts", ja []); ("args", jo [("params", ja [])]); ("params", ja []);
                        ("alias", jo []); ("transform", jo [])] in
        let cs = { (Sdk_make_context.default_ctxspec ()) with
                   cs_opname = Some "list"; cs_point = Some point } in
        let ctx = u.u_make_context cs c.cl_rootctx in
        let step (_, err) = match err with Some e -> failwith e.err_msg | None -> () in
        step (u.u_make_spec ctx);
        step (u.u_make_request ctx);
        step (u.u_make_response ctx);
        check_int "inactive: one request" (List.length !(w.sent)) 1;
        check "inactive: unsigned" (sent_header w 0 header = Noval);
        let ending = ": the hmac feature is not active" in
        (match ctx.c_result with
         | Some { rt_err = Some e; rt_status; _ } ->
           check_int "inactive: the status" rt_status 401;
           let n = String.length e.err_msg and k = String.length ending in
           check ("inactive: " ^ e.err_msg) (n >= k && String.sub e.err_msg (n - k) k = ending)
         | _ -> failwith "inactive: a 401 gave no error");
        print_endline "hmac: a client without the feature constructed and its 401 named the feature"
      end);

  case "nothing secret reaches a diagnostic" no_scheme (fun () ->
      let canary = ["CANARY-ID-r4t7y1u3i9"; "CANARY-SECRET-o2p5a8s1d4"] in
      let c, w = client { (over ()) with key = List.nth canary 0; secret_ = List.nth canary 1;
                                         statuses = [200; 401; 200; 401] } in
      let results = List.map (fun body ->
          match body with
          | Some b -> direct ~body:b c "POST"
          | None -> direct c "GET") [None; Some posted_body; None; Some posted_body] in
      check_int "sweep: every call sent" (List.length !(w.sent)) 4;
      let swept = String.concat "\n" (List.map stringify results) in
      List.iter (fun v ->
          check ("sweep: " ^ v) (not (contains swept v));
          check ("sweep: encoded " ^ v) (not (contains swept (base64_encode v)))) canary;
      List.iteri (fun i _ ->
          match sent_header w i header with
          | Str sig_ -> check "sweep: a signature was emitted" (not (contains swept sig_))
          | _ -> check "sweep: every call signed" false) !(w.sent))

(* The generator's lane reads this line: a suite that RAN fewer cases than it
   declares was trimmed, not passed. *)
let () = Printf.printf "hmac: ran %d case(s)\n" !ran

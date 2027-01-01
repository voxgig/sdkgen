(* ProjectName SDK binary suite: every binary slot, found in the client's own
 * config, moved through the binary feature. The listener is a system.fetch
 * in memory, since this SDK ships no transport: it honours ranges and
 * validators, serves digests and a file name, answers with a reader, and
 * misbehaves when a case asks it to. *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers

let size = 70000
let etag = "\"v1\""

exception Check of string

let check what ok = if not ok then raise (Check what)

let check_eq what got want =
  if got <> want then raise (Check (what ^ ": got " ^ String.escaped got ^ ", want " ^ String.escaped want))

(* Clients of options written where the generator sets them, at this SDK's model paths. *)
let make_client (opts : value) : sdk_client = Sdk_client.make (Testutil.at_path opts)

let test_client (testopts : value) (opts : value) : sdk_client =
  Sdk_client.test_with testopts (Testutil.at_path opts)

let plugins = Sdk_config.binary_plugins ()

let has name =
  List.exists (function
      | Stream_plugin _ -> name = "stream"
      | Fs_plugin _ -> name = "fs"
      | Digest_plugin _ -> name = "digest"
      | Resume_plugin _ -> name = "resume"
      | Session_plugin p -> name = p.sp_name) plugins

let hasher = List.find_map (function Digest_plugin d -> Some d.dg_hasher | _ -> None) plugins

(* Without the digest plugin no case verifies, so any field value serves. *)
let field alg body =
  alg ^ "=:" ^ (match hasher with
      | Some h -> let x = h alg in x.hs_update body; x.hs_digest ()
      | None -> base64_encode ("unverified " ^ alg)) ^ ":"

(* ---- the listener ---- *)

type arrival = { a_method : string; a_url : string; a_headers : (string * string) list; a_body : string }

let arrivals : arrival list ref = ref []
let fault = ref ""
let served_name = ref "take.bin"
let points : (string * value) list ref = ref []

let file url = String.init size (fun i -> Char.chr ((i * 7 + String.length url) land 255))

let pull (v : value) : string =
  match v with
  | Str s -> s
  | Func _ ->
    let b = Buffer.create 1024 in
    let rec go () = match call_vfn v Noval with Str s -> Buffer.add_string b s; go () | _ -> () in
    go (); Buffer.contents b
  | _ -> ""

(* Chunks the SDK took from a response reader. *)
let reads = ref 0

let reader chunks = let q = ref chunks in
  Func (fun _ _ _ _ -> match !q with [] -> Noval | c :: rest -> incr reads; q := rest; Str c)

let json_answer status headers text =
  jo [("status", vint_of status); ("statusText", Str (if status < 400 then "OK" else "Precondition Failed"));
      ("headers", jo (("content-type", Str "application/json") :: headers)); ("body", Str text);
      ("json", Func (fun _ _ _ _ -> Sdk_json.json_read text))]

let percent s = String.concat "" (List.map (fun c ->
    let n = Char.code c in
    if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || String.contains "-_.~" c
    then String.make 1 c else Printf.sprintf "%%%02X" n) (List.init (String.length s) (String.get s)))

let quote s = String.concat "" (List.map (fun c ->
    if c = '"' || c = '\\' then "\\" ^ String.make 1 c else String.make 1 c)
    (List.init (String.length s) (String.get s)))

let printable s = String.for_all (fun c -> Char.code c >= 0x20 && Char.code c < 0x7f) s

let fetch = Func (fun _ args _ _ ->
    let url = match getelem args (Num 0.) with Str s -> s | _ -> "" in
    let def = getelem args (Num 1.) in
    let path = match String.index_opt url '?' with Some i -> String.sub url 0 i | None -> url in
    let path = match String.index_from_opt path 8 '/' with
      | Some i -> String.sub path i (String.length path - i) | None -> "/" in
    let headers = getp def "headers" in
    let hs = List.map (fun k -> (String.lowercase_ascii k, match getp headers k with Str v -> v | v -> js_string v))
        (keysof headers) in
    let meth = get_str_d def "method" "GET" in
    arrivals := !arrivals @ [{ a_method = meth; a_url = path; a_headers = hs; a_body = pull (getp def "body") }];
    let hv k = Option.value (List.assoc_opt k hs) ~default:"" in
    if meth <> "GET" then
      (if (hv "if-match" <> "" && hv "if-match" <> etag) || hv "if-none-match" = "*" then
         json_answer 412 [] "{\"error\":\"precondition\"}"
       else json_answer 200 [("etag", Str "\"v2\"")] "{\"id\":\"p1\"}")
    else begin
      let body = file path in
      let media = match List.assoc_opt path !points with
        | Some p -> get_str_d (getp p "response") "media" "application/octet-stream"
        | None -> "application/octet-stream" in
      let name = !served_name in
      let h = ref [
          ("content-type", Str (if !fault = "wrongtype" then "text/html" else media));
          ("etag", Str etag); ("accept-ranges", Str "bytes");
          ("content-disposition", Str (if printable name then
                                         "attachment; filename=\"" ^ quote name ^ "\""
                                       else "attachment; filename*=UTF-8''" ^ percent name)) ] in
      if !fault <> "nodigest" && !fault <> "sha512" then
        h := !h @ [("repr-digest", Str (field "sha-256" (if !fault = "corrupt" then "x" else body)))];
      if !fault = "sha512" then h := !h @ [("content-digest", Str (field "sha-512" body))];
      let answer status extra content =
        jo [("status", vint_of status); ("statusText", Str "OK"); ("headers", jo (!h @ extra)); content] in
      let range = hv "range" in
      if String.length range > 6 && String.sub range 0 6 = "bytes=" && !fault <> "norange" then begin
        let spec = String.sub range 6 (String.length range - 6) in
        let (start, stop) = match String.split_on_char '-' spec with
          | [""; n] -> (size - int_of_string n, size - 1)
          | [a; b] -> (int_of_string a, min (int_of_string b) (size - 1))
          | _ -> (0, size - 1) in
        let (start, stop) = if !fault = "badrange" then (start + 1, stop + 1) else (start, stop) in
        let part = String.sub body start (min size (stop + 1) - start) in
        let n = String.length part in
        (* A short answer is short however often it is asked again. *)
        answer 206 [("content-range", Str (Printf.sprintf "bytes %d-%d/%d" start stop size));
                    ("content-length", Str (string_of_int n))]
          (if !fault = "short" then ("stream", reader [String.sub part 0 (n - 1)]) else ("body", Str part))
      end
      else match !fault with
        | "gzip" ->
          answer 200 [("content-encoding", Str "gzip"); ("content-length", Str "20")]
            ("body", Str (String.make 20 '\031'))
        | "chunked" ->
          answer 200 [] ("stream", reader [String.sub body 0 1000; String.sub body 1000 (size - 1000)])
        | "short" ->
          answer 200 [("content-length", Str (string_of_int size))] ("stream", reader [String.sub body 0 (size - 1)])
        | "stall" ->
          let first = ref true in
          answer 200 [("content-length", Str (string_of_int size))]
            ("stream", Func (fun _ _ _ _ ->
                 if !first then (first := false; Str (String.sub body 0 1000))
                 else failwith "stalled: the transfer was not cancelled"))
        | _ ->
          answer 200 [("content-length", Str (string_of_int size))]
            ("stream", reader [String.sub body 0 30000; String.sub body 30000 (size - 30000)])
    end)

(* ---- the slots ---- *)

type slot = { s_entity : string; s_slot : string; s_op : string; s_point : value; s_url : string }

let named (list : value) : string list =
  match list with
  | List r -> List.filter_map (function Str n -> Some n | p -> (match getp p "name" with Str n -> Some n | _ -> None)) !r
  | _ -> []

(* A value for each path parameter a point names and each field its selector
   requires; every call on a point is given these. *)
let params (point : value) : (string * value) list =
  List.fold_left (fun acc n -> if List.mem_assoc n acc then acc else acc @ [(n, Str "p1")]) []
    (named (getp (getp point "args") "params") @ named (getp (getp point "select") "exist"))

let url_of (point : value) : string =
  match getp point "parts" with
  | List r -> "/" ^ String.concat "/" (List.map (function
      | Str p when String.length p > 0 && p.[0] = '{' -> "p1" | Str p -> p | _ -> "") !r)
  | _ -> "/"

let action (point : value) = match getp (getp point "select") "$action" with Str a -> a | _ -> ""

let select (point : value) = match action point with "" -> [] | a -> [("$action", Str a)]

(* The entities the generator marked as upload sessions: a session's append
   is its driver's, not a slot. *)
let session_entities () : string list =
  let probe = make_client (jo [("base", Str "http://probe.test"); ("auth", Testutil.auth_off ())]) in
  List.filter (fun ename ->
      match Sdk_client.entity probe ename Noval with
      | Some ent -> ent.e_session <> None
      | None -> false)
    (List.sort compare (keysof (getp (Sdk_config.make_config ()) "entity")))

(* An entity's slots, as the generator derives them: a load point answering
   raw bytes is a read; a create, update or patch point taking raw bytes is a
   write, the first of update, patch and create, and an unnamed one only
   beside an unnamed read. Every block reads slots here. *)
let slots () =
  let sessions = session_entities () in
  let entities = getp (Sdk_config.make_config ()) "entity" in
  let read = ref [] and write = ref [] and multipart = ref [] in
  let raw side = getp side "kind" = Str "raw" && getp side "binary" = Bool true in
  let op_points ops op = match getp (getp ops op) "points" with List r -> !r | _ -> [] in
  List.iter (fun ename ->
      let ops = getp (getp entities ename) "op" in
      let reads = List.filter_map (fun p -> if raw (getp p "response") then Some (action p) else None)
          (op_points ops "load") in
      let writer name = List.find_opt (fun op ->
          List.exists (fun p -> raw (getp p "body") && action p = name) (op_points ops op)) ["update"; "patch"; "create"] in
      List.iter (fun op ->
          let pts = op_points ops op in
          List.iter (fun point ->
              let s = { s_entity = ename; s_slot = action point; s_op = op; s_point = point; s_url = url_of point } in
              let res = getp point "response" and body = getp point "body" in
              if op = "load" && raw res then
                read := !read @ [s];
              if raw body && writer s.s_slot = Some op && (s.s_slot <> "" || List.mem "" reads)
                 && not (List.exists (fun w -> w.s_entity = ename && w.s_slot = s.s_slot) !write) then
                write := !write @ [s];
              if List.mem op ["create"; "update"; "patch"] && getp body "kind" = Str "multipart"
                 && (match getp body "fields" with
                     | List r -> List.exists (fun f -> getp f "binary" = Bool true) !r | _ -> false) then
                multipart := !multipart @ [s]) pts)
        (List.sort compare (keysof ops)))
    (List.filter (fun e -> not (List.mem e sessions)) (List.sort compare (keysof entities)));
  points := List.map (fun s -> (s.s_url, s.s_point)) (!read @ !write);
  (!read, !write, !multipart)

(* The listener finds a file by its route, to which a project may add a prefix. *)
let client ?(opts = []) ?(sdk = []) () : sdk_client =
  make_client (jo ([("base", Str "http://listener.test"); ("auth", Testutil.auth_off ()); ("system", jo [("fetch", fetch)]);
                        ("path", jo [("prefix", Str ""); ("suffix", Str "")]);
                        ("feature", jo [("binary", jo (("active", Bool true) :: opts))])] @ sdk))

let arg_kinds = ["query"; "header"; "cookie"]

(* Headers that state a transfer's length, range or condition. *)
let transfer_headers = ["accept-encoding"; "content-length"; "if-match"; "if-none-match"; "if-range"; "range"]

(* Headers that the client, a transfer, or a feature that is on, sends by itself. *)
let set_headers =
  List.map String.lowercase_ascii (keysof (getp (getp (Sdk_config.make_config ()) "options") "headers"))
  @ transfer_headers @ [
    "accept"; "content-digest"; "content-type"; "cookie"; "idempotency-key"; "repr-digest"; "traceparent";
    "user-agent"; "x-client-id"; "x-request-id"; "x-span-id"; "x-trace-id"]

let args_of (point : value) (kind : string) : value list =
  match getp (getp point "args") kind with List r -> !r | _ -> []

let every_arg (point : value) : value list = List.concat_map (args_of point) ("params" :: arg_kinds)

let name_of (arg : value) : string = get_str_d arg "name" ""

let wire_of (arg : value) : string = match getp arg "orig" with Str o when o <> "" -> o | _ -> name_of arg

let points_of (entity : string) (op : string) : value list =
  match getp (getp (getp (getp (getp (Sdk_config.make_config ()) "entity") entity) "op") op) "points" with
  | List r -> !r
  | _ -> []

let exist_of (point : value) = named (getp (getp point "select") "exist")

(* Whether a call reaches a slot's endpoint without a transfer header, for which the
   suite has no value: else it is left out, by name. A call reaches its operation's
   only endpoint, and the only one without an action, whatever it lacks. *)
let reached (s : slot) : bool =
  let rivals = List.filter (fun p -> s.s_slot <> "" || action p = "") (points_of s.s_entity s.s_op) in
  let needed = List.filter (fun arg ->
      List.mem (name_of arg) (exist_of s.s_point) && List.mem (String.lowercase_ascii (wire_of arg)) transfer_headers)
      (args_of s.s_point "header") in
  match needed with
  | arg :: _ when 1 < List.length rivals ->
    print_endline ("binary: " ^ s.s_entity ^ "." ^ s.s_op ^ (if s.s_slot = "" then "" else ":" ^ s.s_slot)
                   ^ " left out, its endpoint requires " ^ wire_of arg);
    false
  | _ -> true

(* What a slot's entity holds: what the endpoint requires, less each transfer header, and
   less any other header sent by itself where the endpoint is its operation's only one. *)
let held_by (s : slot) : (string * value) list =
  let sent = if List.length (points_of s.s_entity s.s_op) = 1 then set_headers else transfer_headers in
  let set = List.filter (fun arg -> List.mem (String.lowercase_ascii (wire_of arg)) sent) (args_of s.s_point "header") in
  List.filter (fun (name, _) -> not (List.mem name (List.map name_of set))) (params s.s_point)

let handle (cl : sdk_client) (s : slot) : entity_obj * binary_handle =
  match Sdk_client.entity cl s.s_entity Noval with
  | Some ent ->
    ent.e_data_set (jo (held_by s));
    ent.e_match_set (jo (held_by s));
    (ent, ent.e_binary (if s.s_slot = "" then None else Some s.s_slot))
  | None -> raise (Check ("no entity " ^ s.s_entity))

let refused (f : unit -> 'a) : sdk_error =
  match f () with
  | _ -> raise (Check "expected a refusal")
  | exception Sdk_error_exc e -> e

let code f = (refused f).err_code

let contains hay needle =
  let n = String.length needle in
  let rec go i = i + n <= String.length hay && (String.sub hay i n = needle || go (i + 1)) in
  go 0

let first_arrival () = match !arrivals with a :: _ -> a | [] -> raise (Check "nothing arrived")

let header_of a k = Option.value (List.assoc_opt k a.a_headers) ~default:""

(* ---- files ---- *)

let made : string list ref = ref []

let tmpdir () =
  let st = Random.State.make_self_init () in
  let rec make tries =
    let dir = Filename.concat (Filename.get_temp_dir_name ())
        (Printf.sprintf "binary-test-%06x%06x"
           (Random.State.bits st land 0xffffff) (Random.State.bits st land 0xffffff)) in
    match Unix.mkdir dir 0o700 with
    | () -> dir
    | exception Unix.Unix_error (Unix.EEXIST, _, _) when tries > 1 -> make (tries - 1)
  in
  let dir = make 100 in
  made := dir :: !made;
  dir

let rec remove path =
  match Unix.lstat path with
  | st when st.Unix.st_kind = Unix.S_DIR ->
    (try Array.iter (fun f -> remove (Filename.concat path f)) (Sys.readdir path) with _ -> ());
    (try Unix.rmdir path with _ -> ())
  | _ -> (try Unix.unlink path with _ -> ())
  | exception _ -> ()

(* Every directory a case made goes, however the run ends. *)
let cleanup () = List.iter remove !made; made := []

let () = at_exit cleanup

let listing dir = List.sort compare (Array.to_list (Sys.readdir dir))

let write_file path content =
  let oc = open_out_bin path in output_string oc content; close_out oc

let read_file path =
  let ic = open_in_bin path in
  let s = really_input_string ic (in_channel_length ic) in close_in ic; s

let info_of h = match h.bh_info () with Some i -> i | None -> raise (Check "no info")

(* ---- the cases ---- *)

let read_cases (s : slot) =
  let label = s.s_entity ^ "." ^ s.s_op ^ (if s.s_slot = "" then "" else ":" ^ s.s_slot) in
  let body = file s.s_url in
  let out = ref [] in
  let add name run = out := !out @ [(label ^ ": " ^ name, run)] in
  let range r = jo [("range", jo r)] in

  add "bytes() reads the whole file, verified" (fun () ->
      let (_, h) = handle (client ()) s in
      check_eq "bytes" (h.bh_bytes ()) body;
      let i = info_of h in
      check "size" (i.ti_size = Some size);
      check "etag" (i.ti_etag = Some etag);
      check "name" (i.ti_name = Some "take.bin");
      check "verified" (i.ti_digest = Some ("sha-256", has "digest"));
      check_eq "accept-encoding" (header_of (first_arrival ()) "accept-encoding") "identity");

  add "bytes() reads a range { start, length }" (fun () ->
      let (_, h) = handle (client ()) s in
      check_eq "bytes" (h.bh_bytes ~opts:(range [("start", Num 10.); ("length", Num 5.)]) ()) (String.sub body 10 5);
      check_eq "range" (header_of (first_arrival ()) "range") "bytes=10-14";
      check "info range" ((info_of h).ti_range = Some (10, 14, Some size)));

  add "bytes() reads a range { last }" (fun () ->
      let (_, h) = handle (client ()) s in
      check_eq "bytes" (h.bh_bytes ~opts:(range [("last", Num 4.)]) ()) (String.sub body (size - 4) 4));

  add "a range the server ignores is refused, unless taken whole" (fun () ->
      fault := "norange";
      let (_, h) = handle (client ()) s in
      check_eq "code" (code (fun () -> h.bh_bytes ~opts:(range [("start", Num 0.); ("length", Num 4.)]) ()))
        "binary_range_ignored";
      let whole = h.bh_bytes ~opts:(jo [("range", jo [("start", Num 0.); ("length", Num 4.)]);
                                        ("acceptWhole", Bool true)]) () in
      check "whole" (String.length whole = size));

  add "a 206 for another range is refused" (fun () ->
      fault := "badrange";
      let (_, h) = handle (client ()) s in
      check_eq "code" (code (fun () -> h.bh_bytes ~opts:(range [("start", Num 0.); ("length", Num 4.)]) ()))
        "binary_truncated");

  add "an invalid range is refused before any request" (fun () ->
      let (_, h) = handle (client ()) s in
      check_eq "code" (code (fun () -> h.bh_bytes ~opts:(range [("start", Num (-1.)); ("length", Num 4.)]) ()))
        "binary_range_invalid";
      check "nothing arrived" (!arrivals = []));

  add "an undeclared media type is refused" (fun () ->
      fault := "wrongtype";
      let (_, h) = handle (client ()) s in
      check_eq "code" (code (fun () -> h.bh_bytes ())) "binary_type_unexpected");

  add "a compressed answer is refused" (fun () ->
      fault := "gzip";
      let (_, h) = handle (client ()) s in
      check_eq "code" (code (fun () -> h.bh_bytes ())) "binary_type_unexpected");

  add "fewer bytes than declared is a failed transfer" (fun () ->
      fault := "short";
      let (_, h) = handle (client ()) s in
      check_eq "code" (code (fun () -> h.bh_bytes ())) "binary_truncated");

  add "past limit.buffer is refused in memory, before a byte is read" (fun () ->
      let (_, h) = handle (client ~sdk:[("limit", jo [("buffer", Num 100.)])] ()) s in
      check_eq "code" (code (fun () -> h.bh_bytes ())) "binary_too_large";
      check "no chunk read" (!reads = 0));

  add "past limit.buffer with no declared length is refused as it arrives" (fun () ->
      fault := "chunked";
      let (_, h) = handle (client ~sdk:[("limit", jo [("buffer", Num 100.)])] ()) s in
      check_eq "code" (code (fun () -> h.bh_bytes ())) "binary_too_large");

  add "a digest that does not match fails closed" (fun () ->
      fault := "corrupt";
      let (_, h) = handle (client ()) s in
      if has "digest" then check_eq "code" (code (fun () -> h.bh_bytes ())) "binary_digest_mismatch"
      else begin
        ignore (h.bh_bytes ());
        check "unverified" ((info_of h).ti_digest = Some ("sha-256", false))
      end);

  add "a SHA-512 Content-Digest is verified" (fun () ->
      fault := "sha512";
      let (_, h) = handle (client ()) s in
      ignore (h.bh_bytes ());
      check "digest" ((info_of h).ti_digest = Some ("sha-512", has "digest")));

  add "digest.required refuses a file with no digest" (fun () ->
      fault := "nodigest";
      let (_, h) = handle (client ~opts:[("digest", jo [("required", Bool true)])] ()) s in
      check_eq "code" (code (fun () -> h.bh_bytes ())) "binary_digest_required");

  add "read: false refuses before any request" (fun () ->
      let (_, h) = handle (client ~opts:[("read", Bool false)] ()) s in
      check_eq "code" (code (fun () -> h.bh_bytes ())) "binary_denied";
      if has "fs" then begin
        let dir = tmpdir () in
        let kept = Filename.concat dir "kept.bin" in
        write_file kept "mine";
        check_eq "save" (code (fun () -> h.bh_save kept)) "binary_denied"
      end;
      check "nothing arrived" (!arrivals = []));

  add "progress reports the count, and once at the end" (fun () ->
      let seen = ref [] in
      let (_, h) = handle (client ()) s in
      ignore (h.bh_bytes ~ctrl:(jo [("progress", Func (fun _ p _ _ -> seen := p :: !seen; Noval))]) ());
      match !seen with
      | last :: _ ->
        check_eq "progress" (jsonify ~flags:(jo [("indent", Num 0.)]) last)
          (jsonify ~flags:(jo [("indent", Num 0.)])
             (jo [("slot", Str s.s_slot); ("direction", Str "read"); ("count", vint_of size);
                  ("total", vint_of size); ("attempt", vint_of 1); ("restarted", Bool false)]))
      | [] -> raise (Check "no progress call"));

  if has "stream" then begin
    add "stream() yields the file a chunk at a time" (fun () ->
        let (_, h) = handle (client ()) s in
        let r = h.bh_stream () in
        let b = Buffer.create size in
        let rec go () = match r.br_read () with Some c -> Buffer.add_string b c; go () | None -> () in
        go ();
        check_eq "stream" (Buffer.contents b) body;
        check "info size" (match r.br_info () with Some i -> i.ti_size = Some size | None -> false));

    add "stream() fails on its last read when bytes are missing" (fun () ->
        fault := "short";
        let (_, h) = handle (client ()) s in
        let r = h.bh_stream () in
        let rec go () = match r.br_read () with Some _ -> go () | None -> () in
        check_eq "code" (code go) "binary_truncated");

    add "pipe() writes into a callback and a channel" (fun () ->
        let (ent, h) = handle (client ()) s in
        let b = Buffer.create size in
        check "entity" (h.bh_pipe (Sink_fn (Buffer.add_string b)) == ent);
        check_eq "callback" (Buffer.contents b) body;
        let dir = tmpdir () in
        let path = Filename.concat dir "piped.bin" in
        let oc = open_out_bin path in
        ignore (h.bh_pipe (Sink_channel oc));
        close_out oc;
        check_eq "channel" (read_file path) body)
  end
  else
    add "stream() and pipe() name the stream plugin" (fun () ->
        let (_, h) = handle (client ()) s in
        List.iter (fun e ->
            check_eq "code" e.err_code "binary_feature_inactive";
            check ("message: " ^ e.err_msg) (contains e.err_msg "stream plugin"))
          [refused (fun () -> h.bh_stream ()); refused (fun () -> h.bh_pipe (Sink_fn ignore))]);

  if has "fs" then begin
    add "save() writes the file whole, owner-only, and never over one" (fun () ->
        let dir = tmpdir () in
        let path = Filename.concat dir "out.bin" in
        let (ent, h) = handle (client ()) s in
        check "entity" (h.bh_save path == ent);
        check_eq "file" (read_file path) body;
        if Sys.os_type <> "Win32" then check "mode" ((Unix.stat path).Unix.st_perm land 0o777 = 0o600);
        write_file path "mine";
        arrivals := [];
        check_eq "again" (code (fun () -> h.bh_save path)) "binary_exists";
        check_eq "kept" (read_file path) "mine";
        check "refused before any request" (!arrivals = []);
        ignore (h.bh_save ~opts:(jo [("overwrite", Bool true)]) path);
        check_eq "replaced" (read_file path) body;
        check "no part" (List.for_all (fun f -> not (Filename.check_suffix f ".part")) (listing dir)));

    List.iter (fun (kind, long_name) ->
        let case_name = "save() to a 255-byte " ^ kind ^ " name completes and leaves no partial file" in
        add case_name (fun () ->
            let dir = tmpdir () in
            let path = Filename.concat dir long_name in
            match (write_file path ""; Sys.remove path) with
            | exception Sys_error _ ->
              print_endline ("skip " ^ label ^ ": " ^ case_name ^ ": the file system holds no such name")
            | () ->
              let (ent, h) = handle (client ()) s in
              check "entity" (h.bh_save path == ent);
              check_eq "file" (read_file path) body;
              check "no part" (List.for_all (fun f -> not (Filename.check_suffix f ".part")) (listing dir))))
      [("ASCII", String.make 255 'n');
       ("multi-byte", String.concat "" (List.init 85 (fun _ -> "\xe2\x82\xac")))];

    add "save() never writes through a link" (fun () ->
        let dir = tmpdir () in
        let aim = Filename.concat dir "aim.txt" in
        write_file aim "kept";
        let link = Filename.concat dir "link.bin" in
        match Unix.symlink aim link with
        | exception Unix.Unix_error _ -> ()
        | () ->
          let (_, h) = handle (client ()) s in
          check_eq "code" (code (fun () -> h.bh_save ~opts:(jo [("overwrite", Bool true)]) link))
            "binary_path_refused";
          check_eq "target" (read_file aim) "kept";
          check "refused before any request" (!arrivals = []));

    add "a failed save leaves no partial file" (fun () ->
        fault := "short";
        let dir = tmpdir () in
        let (_, h) = handle (client ()) s in
        check_eq "code" (code (fun () -> h.bh_save (Filename.concat dir "x.bin"))) "binary_truncated";
        check "empty" (listing dir = []));

    add "an undeclared length past size.max fails, and leaves no partial file" (fun () ->
        fault := "chunked";
        let dir = tmpdir () in
        let (_, h) = handle (client ~opts:[("size", jo [("max", Num 100.)])] ()) s in
        check_eq "code" (code (fun () -> h.bh_save (Filename.concat dir "x.bin"))) "binary_too_large";
        check "empty" (listing dir = []));

    add "a cancelled save leaves no partial file" (fun () ->
        fault := "stall";
        let dir = tmpdir () in
        let stop = ref false in
        let ctrl = jo [("signal", Func (fun _ _ _ _ -> Bool !stop));
                       ("progress", Func (fun _ _ _ _ -> stop := true; Noval))] in
        let (_, h) = handle (client ()) s in
        check_eq "code" (code (fun () -> h.bh_save ~ctrl (Filename.concat dir "x.bin"))) "request_aborted";
        check "empty" (listing dir = []));

    List.iter (fun (given, expected) ->
        add ("saveInto() makes the name " ^ String.escaped given ^ " safe") (fun () ->
            served_name := given;
            let dir = tmpdir () in
            let (_, h) = handle (client ()) s in
            match expected with
            | None ->
              check_eq "code" (code (fun () -> h.bh_save_into dir)) "binary_path_refused";
              ignore (h.bh_save_into ~opts:(jo [("name", Str "mine.bin")]) dir);
              check "listing" (listing dir = ["mine.bin"])
            | Some name ->
              ignore (h.bh_save_into dir);
              check ("listing " ^ String.concat "," (listing dir)) (listing dir = [name]);
              check_eq "file" (read_file (Filename.concat dir name)) body))
      [("../../etc/passwd", Some "passwd"); ("/abs/x.wav", Some "x.wav"); ("C:\\dir\\y.wav", Some "y.wav");
       ("CON.wav", Some "_CON.wav"); ("a\001b\r\n.wav", Some "ab.wav"); ("..", None)]
  end
  else
    add "save() and saveInto() name the fs plugin" (fun () ->
        let (_, h) = handle (client ()) s in
        List.iter (fun e ->
            check_eq "code" e.err_code "binary_feature_inactive";
            check ("message: " ^ e.err_msg) (contains e.err_msg "fs plugin"))
          [refused (fun () -> h.bh_save "x"); refused (fun () -> h.bh_save_into ".")]);
  !out

let write_cases (s : slot) =
  let label = s.s_entity ^ "." ^ s.s_op ^ (if s.s_slot = "" then "" else ":" ^ s.s_slot) in
  let content = "RIFF\000\255" ^ label ^ "\r\n--" in
  let out = ref [] in
  let add name run = out := !out @ [(label ^ ": " ^ name, run)] in
  let status e = match getp e.err_result "status" with Num n -> int_of_float n | _ -> -1 in

  add "put() sends bytes and resolves to the entity" (fun () ->
      let (ent, h) = handle (client ()) s in
      check "entity" (h.bh_put (Sdk_binary.bytes content) == ent);
      check_eq "body" (first_arrival ()).a_body content;
      check "etag" ((info_of h).ti_etag = Some "\"v2\"");
      Gc.full_major ();
      check "info after a collection" ((info_of h).ti_etag = Some "\"v2\""));

  add "a finished transfer keeps nothing of its entity alive" (fun () ->
      let cl = client () in
      let finalised = ref false in
      let run () =
        let (ent, h) = handle cl s in
        ignore (h.bh_put (Sdk_binary.bytes content));
        Gc.finalise (fun _ -> finalised := true) ent in
      run ();
      Gc.full_major (); Gc.full_major ();
      check "the entity was collected" !finalised);

  add "a string is content, never a path" (fun () ->
      let (_, h) = handle (client ()) s in
      ignore (h.bh_put (Sdk_binary.bytes "/etc/passwd"));
      check_eq "body" (first_arrival ()).a_body "/etc/passwd");

  add "put() is conditional" (fun () ->
      let (_, h) = handle (client ()) s in
      check "412" (status (refused (fun () -> h.bh_put ~opts:(jo [("ifMatch", Str "\"other\"")]) (Sdk_binary.bytes content))) = 412);
      ignore (h.bh_put ~opts:(jo [("ifMatch", Str etag)]) (Sdk_binary.bytes content));
      check_eq "if-match" (header_of (List.nth !arrivals 1) "if-match") etag;
      check "412 none" (status (refused (fun () -> h.bh_put ~opts:(jo [("ifNoneMatch", Str "*")]) (Sdk_binary.bytes content))) = 412));

  add "write: false refuses before any request, by handle and by operation" (fun () ->
      let (ent, h) = handle (client ~opts:[("write", Bool false)] ()) s in
      check_eq "handle" (code (fun () -> h.bh_put (Sdk_binary.bytes content))) "binary_denied";
      let data = jo (params s.s_point @ select s.s_point) in
      let sources = [(Sdk_binary.raw_body_key, Sdk_binary.bytes content)] in
      let run () = match s.s_op with
        | "create" -> ent.e_create ~sources data Noval
        | "patch" -> ent.e_patch ~sources data Noval
        | _ -> ent.e_update ~sources data Noval in
      check_eq "operation" (code run) "binary_denied";
      check "nothing arrived" (!arrivals = []));

  if has "digest" then
    add "put() sends a digest of the content" (fun () ->
        let (_, h) = handle (client ()) s in
        ignore (h.bh_put ~opts:(jo [("digest", Str "sha-256")]) (Sdk_binary.bytes content));
        check_eq "repr-digest" (header_of (first_arrival ()) "repr-digest") (field "sha-256" content));

  if has "fs" then begin
    add "put() streams a file named in code" (fun () ->
        let path = Filename.concat (tmpdir ()) "up.bin" in
        write_file path content;
        let cl = client () in
        let (_, h) = handle cl s in
        let seen = ref [] in
        ignore (h.bh_put ~ctrl:(jo [("progress", Func (fun _ p _ _ -> seen := p :: !seen; Noval))])
                  (Sdk_binary.path cl path));
        check_eq "body" (first_arrival ()).a_body content;
        check_eq "content-length" (header_of (first_arrival ()) "content-length") (string_of_int (String.length content));
        match !seen with
        | last :: _ -> check "count" (getp last "count" = vint_of (String.length content))
        | [] -> raise (Check "no progress call"));

    add "a failed upload of a file carries neither its bytes nor its path" (fun () ->
        let path = Filename.concat (tmpdir ()) "secret-name.bin" in
        write_file path content;
        let cl = client () in
        let (_, h) = handle cl s in
        let e = refused (fun () -> h.bh_put ~opts:(jo [("ifMatch", Str "\"other\"")]) (Sdk_binary.path cl path)) in
        let text = Printexc.to_string (Sdk_error_exc e) ^ e.err_msg in
        check ("bytes: " ^ text) (not (contains text label));
        check ("name: " ^ text) (not (contains text "secret-name")))
  end
  else
    add "binary.path() names the fs plugin" (fun () ->
        let e = refused (fun () -> Sdk_binary.path (client ()) "x") in
        check_eq "code" e.err_code "binary_feature_inactive";
        check ("message: " ^ e.err_msg) (contains e.err_msg "fs plugin"));

  if has "stream" then
    add "put() streams a source once, and refuses it spent" (fun () ->
        let cl = client () in
        let (_, h) = handle cl s in
        let q = ref [String.sub content 0 3; String.sub content 3 (String.length content - 3)] in
        let src = Sdk_binary.stream cl (fun () -> match !q with [] -> None | c :: r -> q := r; Some c) in
        ignore (h.bh_put src);
        check_eq "body" (first_arrival ()).a_body content;
        check_eq "spent" (code (fun () -> h.bh_put src)) "binary_source_spent")
  else
    add "binary.stream() names the stream plugin" (fun () ->
        let e = refused (fun () -> Sdk_binary.stream (client ()) (fun () -> None)) in
        check_eq "code" e.err_code "binary_feature_inactive";
        check ("message: " ^ e.err_msg) (contains e.err_msg "stream plugin"));
  !out

let multipart_cases (s : slot) =
  let label = s.s_entity ^ "." ^ s.s_op ^ (match action s.s_point with "" -> "" | a -> ":" ^ a) in
  let fieldname = match getp (getp s.s_point "body") "fields" with
    | List r -> (match List.find_opt (fun f -> getp f "binary" = Bool true) !r with
        | Some f -> get_str_d f "name" "" | None -> "")
    | _ -> "" in
  let content = "part\000\255" ^ label in
  [(label ^ ": a multipart body carries its file part", fun () ->
       let cl = client () in
       let src =
         if has "fs" then begin
           let path = Filename.concat (tmpdir ()) "part.bin" in
           write_file path content;
           Sdk_binary.path cl ~type_:"application/octet-stream" path
         end
         else if has "stream" then
           let q = ref [content] in
           Sdk_binary.stream cl ~name:"part.bin" (fun () -> match !q with [] -> None | c :: r -> q := r; Some c)
         else Sdk_binary.bytes ~name:"part.bin" content in
       let ent = match Sdk_client.entity cl s.s_entity Noval with Some e -> e | None -> raise (Check "entity") in
       let data = jo (params s.s_point @ select s.s_point) in
       let sources = [(fieldname, src)] in
       ignore (match s.s_op with
           | "create" -> ent.e_create ~sources data Noval
           | "patch" -> ent.e_patch ~sources data Noval
           | _ -> ent.e_update ~sources data Noval);
       let body = (first_arrival ()).a_body in
       check "filename" (contains body "filename=\"part.bin\"");
       check "content" (contains body content))]

(* The digest plugin's hashes against the published FIPS 180 vectors. *)
let vector_cases () =
  match hasher with
  | None -> []
  | Some h ->
    List.map (fun (alg, input, want) ->
        ("digest: " ^ alg ^ " of " ^ string_of_int (String.length input) ^ " byte(s)", fun () ->
            let x = h alg in
            x.hs_update input;
            check_eq "digest" (x.hs_digest ()) want))
      [("sha-256", "", "47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU=");
       ("sha-256", "abc", "ungWv48Bz+pBQUDeXa4iI7ADYaOWF3qctBD/YfIAFa0=");
       ("sha-256", "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq",
        "JI1qYdIGOLjlwCaTDD5gOaM85Flk/yFn9uzt1BnbBsE=");
       ("sha-512", "", "z4PhNX7vuL3xVChQ1m2AB9Yg5AULVxXcg/SpIdNs6c5H0NE8XYXysP+DGNKHfuwvY7kxvUdBeoGlODJ6+SfaPg==");
       ("sha-512", "abc", "3a81oZNherrMQXNJriBBMRLm+k6JqX6iCp7u5ktV05ohkpkqJ0/BqDa6PCOj/uu9RU1EI2Q86A4qmslPpUyknw==");
       ("sha-512",
        "abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu",
        "jpWbddrjE9qM9PcoFPwUP493ecbrn3+hcpmurbaIkBhQHSieSQD35DMbmd7EtUM6x9Mp7rbdJlReluVbh0vpCQ==")]


(* ---- the joins, through a recording system.fetch ---- *)

let recorded : value list ref = ref []

let recording fetch_body =
  Func (fun _ args _ _ ->
      let def = getelem args (Num 1.) in
      recorded := !recorded @ [def];
      let got = fetch_body def in
      arrivals := !arrivals @ [{ a_method = get_str_d def "method" "PUT"; a_url = ""; a_headers = []; a_body = got }];
      json_answer 200 [("etag", Str "\"v2\"")] "{\"id\":\"p1\"}")

let join_client ?(sdk = []) fetch =
  make_client (jo ([("base", Str "http://listener.test"); ("auth", Testutil.auth_off ()); ("system", jo [("fetch", fetch)]);
                        ("feature", jo [("binary", jo [("active", Bool true); ("connect", Num 5000.); ("idle", Num 5000.)])])] @ sdk))

let stated () = match !recorded with
  | d :: _ -> getp (getp d "headers") "content-length"
  | [] -> raise (Check "nothing sent")

let join_cases (s : slot) =
  let label = s.s_entity ^ "." ^ s.s_op ^ (if s.s_slot = "" then "" else ":" ^ s.s_slot) in
  let out = ref [] in
  let add name run = out := !out @ [(label ^ ": " ^ name, run)] in
  let chunks n size = let q = ref (List.init n (fun i -> String.make size (Char.chr (65 + i mod 26)))) in
    (fun () -> match !q with [] -> None | c :: t -> q := t; Some c) in
  if has "stream" then begin
    add "the transport sees a write transfer and no reopen for a stream" (fun () ->
        recorded := [];
        let cl = join_client (recording (fun d -> pull (getp d "body"))) in
        let (_, h) = handle cl s in
        ignore (h.bh_put (Sdk_binary.stream cl (chunks 2 3)));
        match !recorded with
        | d :: _ ->
          let t = getp d "transfer" in
          check "direction" (getp t "direction" = Str "write");
          check "slot" (getp t "slot" = Str s.s_slot);
          check "no reopen" (is_nullish (getp d "reopen"))
        | [] -> raise (Check "nothing sent"));
    add "a stream that holds no bytes arrives with a length of zero" (fun () ->
        recorded := [];
        let cl = join_client (recording (fun d -> pull (getp d "body"))) in
        let (_, h) = handle cl s in
        ignore (h.bh_put (Sdk_binary.stream cl ~size:0 (fun () -> None)));
        check "its length" (stated () = Str "0"));
    add "a source's own failure wins over the transport's" (fun () ->
        let cl = join_client (recording (fun d -> pull (getp d "body"))) in
        let (_, h) = handle cl s in
        let first = ref true in
        let src = Sdk_binary.stream cl (fun () ->
            if !first then (first := false; Some (String.make 65536 'x'))
            else failwith "the source broke mid-send") in
        let e = refused (fun () -> h.bh_put src) in
        check_eq "code" e.err_code "binary_source_refused";
        check ("message: " ^ e.err_msg) (contains e.err_msg "The stream source failed while it was sent (");
        check ("its own text: " ^ e.err_msg) (not (contains e.err_msg "the source broke mid-send")));
    add "a stream source moves past limit.buffer" (fun () ->
        arrivals := [];
        let cl = join_client ~sdk:[("limit", jo [("buffer", Num 1024.)])] (recording (fun d -> pull (getp d "body"))) in
        let (_, h) = handle cl s in
        ignore (h.bh_put (Sdk_binary.stream cl (chunks 64 512)));
        check "arrived" (String.length (first_arrival ()).a_body = 32768))
  end;
  if has "fs" then begin
    add "a file that holds no bytes arrives with a length of zero" (fun () ->
        recorded := [];
        let path = Filename.concat (tmpdir ()) "empty.bin" in
        write_file path "";
        let cl = join_client (recording (fun d -> pull (getp d "body"))) in
        let (_, h) = handle cl s in
        ignore (h.bh_put (Sdk_binary.path cl path));
        check "its length" (stated () = Str "0"));
    add "the transport sees a reopen for a file, which reads the file" (fun () ->
        recorded := [];
        let path = Filename.concat (tmpdir ()) "join.bin" in
        write_file path "join-content";
        let cl = join_client (recording (fun d -> pull (getp d "body"))) in
        let (_, h) = handle cl s in
        ignore (h.bh_put (Sdk_binary.path cl path));
        match !recorded with
        | d :: _ ->
          (match getp d "reopen" with
           | Func _ as r -> check_eq "reopen" (pull (call_vfn r Noval)) "join-content"
           | _ -> raise (Check "no reopen"))
        | [] -> raise (Check "nothing sent"))
  end;
  !out

(* ---- connect and idle limits, around a supplied fetch, on a virtual clock ---- *)

let clock = ref 0.

let limit_fetch = Func (fun _ args _ _ ->
    let url = match getelem args (Num 0.) with Str u -> u | _ -> "" in
    let def = getelem args (Num 1.) in
    let ends p = let n = String.length p in String.length url >= n && String.sub url (String.length url - n) n = p in
    let answer chunk_fn = jo [("status", vint_of 200); ("statusText", Str "OK");
                              ("headers", jo [("content-type", Str "application/octet-stream")]);
                              ("json", json_thunk Noval); ("stream", Func (fun _ _ _ _ -> chunk_fn ()))] in
    if ends "/silent" then (clock := !clock +. 100.; answer (fun () -> Noval))
    else if ends "/stall-headers" then answer (fun () -> clock := !clock +. 100.; Str "late")
    else if ends "/stall-body" then begin
      let n = ref 0 in
      answer (fun () -> incr n; if !n = 1 then Str "abc" else (clock := !clock +. 100.; Str "late"))
    end
    else if ends "/stall-upload" then begin
      (match getp def "body" with
       | Func _ as b -> ignore (call_vfn b Noval); clock := !clock +. 200.; ignore (call_vfn b Noval)
       | _ -> ());
      answer (fun () -> Noval)
    end
    else if ends "/trickle" then begin
      let n = ref 0 in
      answer (fun () -> if !n >= 8 then Noval else (incr n; clock := !clock +. 25.; Str "x"))
    end
    else answer (fun () -> Noval))

let limit_client ?(timeout = []) opts =
  clock := 0.;
  let now = Func (fun _ _ _ _ -> Num !clock) in
  (* With retry and cache off: another attempt would find an upload's stream
   * spent, and a cache reads a body that declares no type. *)
  make_client (jo [("base", Str "http://limits.test"); ("auth", Testutil.auth_off ()); ("system", jo [("fetch", limit_fetch)]);
                       ("feature", jo ([("binary", jo (("now", now) :: opts)); ("retry", jo [("active", Bool false)]);
                                        ("cache", jo [("active", Bool false)])]
                                       @ (if timeout = [] then [] else [("timeout", jo (("now", now) :: timeout))])))])

let exchange ?(transfer = true) ?(body = Noval) cl path =
  let u = cl.cl_utility in
  let ctx = u.u_make_context (Sdk_runtime.default_ctxspec ()) cl.cl_rootctx in
  let fd = jo [("method", Str (if is_nullish body then "GET" else "PUT")); ("headers", empty_map ())] in
  if transfer then setp fd "transfer" (jo [("direction", Str (if is_nullish body then "read" else "write"))]);
  (match body with Noval -> () | b -> setp fd "body" b);
  match u.u_fetcher ctx ("http://limits.test" ^ path) fd with
  | (_, Some e) -> Error e
  | (res, None) ->
    (match pull (match getp res "stream" with Func _ as f -> f | _ -> Noval) with
     | text -> Ok text
     | exception Sdk_error_exc e -> Error e)

let timed_out kind ms = function
  | Error e -> e.err_code = "timeout" && contains e.err_msg (kind ^ " timeout of " ^ string_of_int ms ^ "ms")
  | Ok _ -> false

let limit_cases () =
  [("limits: no answer within connect", fun () ->
       check "connect" (timed_out "connect" 60 (exchange (limit_client [("connect", Num 60.)]) "/silent")));
   ("limits: headers, then no byte within idle", fun () ->
       check "idle" (timed_out "idle" 60 (exchange (limit_client [("idle", Num 60.)]) "/stall-headers")));
   ("limits: some body, then no byte within idle", fun () ->
       check "idle" (timed_out "idle" 60 (exchange (limit_client [("idle", Num 60.)]) "/stall-body")));
   ("limits: an upload the server stops reading", fun () ->
       let endless = Func (fun _ _ _ _ -> Str "xxxx") in
       check "idle" (timed_out "idle" 100 (exchange ~body:endless (limit_client [("idle", Num 100.)]) "/stall-upload")));
   ("limits: a trickle within idle arrives whole", fun () ->
       check "trickle" (exchange (limit_client [("idle", Num 80.)]) "/trickle" = Ok "xxxxxxxx"));
   ("limits: a record request is not timed by them", fun () ->
       check "record" (exchange ~transfer:false (limit_client [("connect", Num 1.); ("idle", Num 1.)]) "/trickle"
                       = Ok "xxxxxxxx"));
   ("limits: the timeout feature times a transfer by them, a record by its deadline", fun () ->
       if (Sdk_config.make_feature "timeout").f_name <> "timeout" then ()
       else begin
         let opts = [("idle", Num 80.)] and t = [("active", Bool true); ("ms", Num 50.)] in
         check "trickle" (exchange (limit_client ~timeout:t opts) "/trickle" = Ok "xxxxxxxx");
         check "stall" (timed_out "idle" 80 (exchange (limit_client ~timeout:t opts) "/stall-body"));
         match exchange ~transfer:false (limit_client ~timeout:t opts) "/silent" with
         | Error e -> check ("own timeout: " ^ e.err_msg) (e.err_code = "timeout" && contains e.err_msg "exceeded timeout")
         | Ok _ -> raise (Check "the record request was not timed")
       end)]

(* ---- the store meets the feature, offline ---- *)

let seed_of (slot : string) = String.init 1000 (fun i -> Char.chr ((i * 13 + String.length slot) land 255))

let store_client (reads : slot list) =
  let records = jo (List.map (fun s -> (s.s_entity, jo [("p1", jo (params s.s_point))])) reads) in
  let seeds = empty_map () in
  List.iter (fun s ->
      let em = match getp seeds s.s_entity with Map _ as m -> m | _ -> let m = empty_map () in setp seeds s.s_entity m; m in
      let im = match getp em "p1" with Map _ as m -> m | _ -> let m = empty_map () in setp em "p1" m; m in
      setp im (if s.s_slot = "" then "$body" else s.s_slot)
        (jo [("data", ja (List.init 1000 (fun i -> vint_of (Char.code (seed_of s.s_slot).[i]))));
             ("type", Str (get_str_d (getp s.s_point "response") "media" "application/octet-stream"))]))
    reads;
  test_client (jo [("entity", records); ("binary", seeds)])
    (jo [("feature", jo [("binary", jo [("active", Bool true)])])])

(* What a call answers on a thread of its own, within 20 seconds. A source's
 * request goes there as a pipe's writer makes it. *)
let apart (call : unit -> 'a) : 'a =
  let made = Atomic.make None in
  ignore (Thread.create (fun () -> Atomic.set made (Some (try Ok (call ()) with e -> Error e))) ());
  let until = Unix.gettimeofday () +. 20. in
  let rec wait () = match Atomic.get made with
    | Some (Ok answer) -> answer
    | Some (Error e) -> raise e
    | None ->
      check "the call did not return" (Unix.gettimeofday () < until);
      Thread.delay 0.005;
      wait () in
  wait ()

(* A reader over chunks that are each made as they are asked for. *)
let made_of (chunks : (unit -> string) list) : unit -> string option =
  let left = ref chunks in
  fun () -> match !left with [] -> None | c :: rest -> left := rest; Some (c ())

let store_part_case (s : slot) =
  let field = match getp (getp s.s_point "body") "fields" with
    | List r -> (match List.find_opt (fun f -> getp f "binary" = Bool true) !r with
        | Some f -> get_str_d f "name" "" | None -> "")
    | _ -> "" in
  ("store " ^ s.s_entity ^ "." ^ s.s_op ^ ": a file part whose source writes with the same client is stored whole",
   fun () ->
     let cl = test_client (jo [("entity", jo [(s.s_entity, jo [("p1", jo (params s.s_point))])])])
         (jo [("feature", jo [("binary", jo [("active", Bool true)])])]) in
     let write chunks =
       let ent = match Sdk_client.entity cl s.s_entity Noval with Some e -> e | None -> raise (Check "entity") in
       let data = jo (params s.s_point @ select s.s_point) in
       let sources = [(field, Sdk_binary.stream cl ~name:"part.bin" (made_of chunks))] in
       match s.s_op with
       | "create" -> ent.e_create ~sources data Noval
       | "patch" -> ent.e_patch ~sources data Noval
       | _ -> ent.e_update ~sources data Noval in
     let ent = apart (fun () -> write [(fun () -> "whole ");
                                       (fun () -> ignore (apart (fun () -> write [(fun () -> "other")])); "part")]) in
     let id = vstring (getp (ent.e_data_get ()) "id") in
     let store = Sdk_features.test_slots cl in
     check ("the part's size: " ^ jsonify store)
       (getp (getp (getp (getp store s.s_entity) id) field) "size" = Num 10.))

let store_cases (reads : slot list) (writes : slot list) =
  let out = ref [] in
  let add name run = out := !out @ [(name, run)] in
  List.iter (fun s ->
      let label = "store " ^ s.s_entity ^ "." ^ s.s_op ^ (if s.s_slot = "" then "" else ":" ^ s.s_slot) in
      let seed = seed_of s.s_slot in
      let at () = handle (store_client reads) s in
      add (label ^ ": bytes() reads the seed") (fun () ->
          let (_, h) = at () in
          check_eq "bytes" (h.bh_bytes ()) seed;
          let i = info_of h in
          check "size" (i.ti_size = Some 1000);
          check "etag" (match i.ti_etag with Some e -> String.length e = 34 | None -> false);
          check "verified" (i.ti_digest = Some ("sha-256", has "digest")));
      add (label ^ ": ranges") (fun () ->
          let (_, h) = at () in
          check_eq "start" (h.bh_bytes ~opts:(jo [("range", jo [("start", Num 10.); ("length", Num 5.)])]) ()) (String.sub seed 10 5);
          check "info range" ((info_of h).ti_range = Some (10, 14, Some 1000));
          check_eq "last" (h.bh_bytes ~opts:(jo [("range", jo [("last", Num 4.)])]) ()) (String.sub seed 996 4));
      add (label ^ ": ifMatch") (fun () ->
          let (_, h) = at () in
          ignore (h.bh_bytes ());
          let etag = match (info_of h).ti_etag with Some e -> e | None -> "" in
          check_eq "match" (h.bh_bytes ~opts:(jo [("ifMatch", Str etag)]) ()) seed;
          let e = refused (fun () -> h.bh_bytes ~opts:(jo [("ifMatch", Str "\"other\"")]) ()) in
          check "412" (getp e.err_result "status" = Num 412.));
      add (label ^ ": a seeded digest that does not match") (fun () ->
          let cl = store_client reads in
          Sdk_features.test_seed_slots cl
            (jo [(s.s_entity, jo [("p1", jo [((if s.s_slot = "" then "$body" else s.s_slot),
                                              jo [("data", ja (List.init 1000 (fun i -> vint_of (Char.code seed.[i]))));
                                                  ("type", Str (get_str_d (getp s.s_point "response") "media" ""));
                                                  ("digest", Str ("sha-256=:" ^ base64_encode (Sdk_sha2.digest "sha-256" "not the content") ^ ":"))])])])]);
          let (_, h) = handle cl s in
          if has "digest" then check_eq "code" (code (fun () -> h.bh_bytes ())) "binary_digest_mismatch"
          else (ignore (h.bh_bytes ()); check "unverified" ((info_of h).ti_digest = Some ("sha-256", false))));
      if has "stream" then
        add (label ^ ": stream() and pipe()") (fun () ->
            let (_, h) = at () in
            let r = h.bh_stream () in
            let b = Buffer.create 1000 in
            let rec go () = match r.br_read () with Some c -> Buffer.add_string b c; go () | None -> () in
            go ();
            check_eq "stream" (Buffer.contents b) seed;
            let p = Buffer.create 1000 in
            ignore (h.bh_pipe (Sink_fn (Buffer.add_string p)));
            check_eq "pipe" (Buffer.contents p) seed);
      if has "fs" then
        add (label ^ ": save()") (fun () ->
            let (ent, h) = at () in
            let path = Filename.concat (tmpdir ()) "seed.bin" in
            check "entity" (h.bh_save path == ent);
            check_eq "file" (read_file path) seed))
    reads;
  List.iter (fun w ->
      match List.find_opt (fun r -> r.s_entity = w.s_entity && r.s_slot = w.s_slot) reads with
      | None -> ()
      | Some r ->
        let label = "store " ^ w.s_entity ^ "." ^ w.s_op ^ (if w.s_slot = "" then "" else ":" ^ w.s_slot) in
        add (label ^ ": conditional puts, then read back") (fun () ->
            let cl = store_client reads in
            let (_, h) = handle cl w in
            let (_, rh) = handle cl r in
            let status e = getp e.err_result "status" in
            check "412 other" (status (refused (fun () -> h.bh_put ~opts:(jo [("ifMatch", Str "\"other\"")]) (Sdk_binary.bytes "new"))) = Num 412.);
            check "412 none" (status (refused (fun () -> h.bh_put ~opts:(jo [("ifNoneMatch", Str "*")]) (Sdk_binary.bytes "new"))) = Num 412.);
            ignore (rh.bh_bytes ());
            let etag = (info_of rh).ti_etag in
            ignore (h.bh_put ~opts:(jo [("ifMatch", Str (Option.get etag))]) (Sdk_binary.bytes "new content"));
            check "new etag" ((info_of h).ti_etag <> etag);
            check_eq "read back" (rh.bh_bytes ()) "new content");
        if has "digest" then
          add (label ^ ": a put with a digest is accepted by the store") (fun () ->
              let cl = store_client reads in
              let (_, h) = handle cl w and (_, rh) = handle cl r in
              ignore (h.bh_put ~opts:(jo [("digest", Str "sha-256")]) (Sdk_binary.bytes "digested"));
              check_eq "read back" (rh.bh_bytes ()) "digested");
        if has "stream" then
          add (label ^ ": a stream put is read back whole") (fun () ->
              let cl = store_client reads in
              let (_, h) = handle cl w and (_, rh) = handle cl r in
              let q = ref ["two "; "chunks"] in
              ignore (h.bh_put (Sdk_binary.stream cl (fun () -> match !q with [] -> None | c :: t -> q := t; Some c)));
              check_eq "read back" (rh.bh_bytes ()) "two chunks");
        if has "stream" then
          add (label ^ ": a put of a source that reads from the same client is read back whole") (fun () ->
              let cl = store_client reads in
              let (_, h) = handle cl w and (_, rh) = handle cl r in
              let copied = made_of [(fun () -> apart (fun () -> rh.bh_bytes ())); (fun () -> " more")] in
              ignore (apart (fun () -> h.bh_put (Sdk_binary.stream cl copied)));
              check_eq "read back" (rh.bh_bytes ()) (seed_of r.s_slot ^ " more")))
    writes;
  !out

(* ---- the hardening and transport blocks, on a scripted system.fetch ---- *)

let cancels = ref 0
let pulled = ref 0
let calls = ref 0
let defs : (string * value) list ref = ref []
let script : (int -> string -> value -> value) ref = ref (fun _ _ _ -> Noval)

(* An answer whose body is read a chunk at a time; it fails with `broken`
 * once its chunks run out, and counts each cancel. *)
let reply ?(status = 200) ?(text = "OK") ?(headers = []) ?(extra = []) ?broken
    (media : string) (chunks : string list) : value =
  let q = ref chunks in
  jo ([("status", vint_of status); ("statusText", Str text);
       ("headers", jo ((if media = "" then [] else [("content-type", Str media)])
                       @ List.map (fun (k, v) -> (k, Str v)) headers));
       ("stream", Func (fun _ _ _ _ -> match !q with
            | c :: rest -> q := rest; incr pulled; Str c
            | [] -> (match broken with Some m -> failwith m | None -> Noval)));
       ("cancel", Func (fun _ _ _ _ -> incr cancels; Noval));
       ("json", Func (fun _ _ _ _ -> Sdk_json.json_read "{\"id\":\"p1\"}"))] @ extra)

let record_reply () = reply "application/json" ["{\"id\":\"p1\"}"]

let headers_of (def : value) : (string * string) list =
  let h = getp def "headers" in
  List.map (fun k -> (String.lowercase_ascii k, match getp h k with Str v -> v | v -> js_string v)) (keysof h)

let scripted = Func (fun _ args _ _ ->
    let url = match getelem args (Num 0.) with Str u -> u | _ -> "" in
    let def = getelem args (Num 1.) in
    incr calls;
    defs := !defs @ [(url, def)];
    !script !calls url def)

let sclient ?(opts = []) ?(sdk = []) () : sdk_client =
  make_client (jo ([("base", Str "http://api.test"); ("auth", Testutil.auth_off ()); ("system", jo [("fetch", scripted)]);
                        ("feature", jo [("binary", jo (("active", Bool true) :: opts))])] @ sdk))

let media_of (s : slot) = get_str_d (getp s.s_point "response") "media" "application/octet-stream"

let err_status e = match getp e.err_result "status" with Num n -> int_of_float n | _ -> -1

let shown e = e.err_msg ^ jsonify e.err_result ^ jsonify e.err_spec

let sink_to (b : Buffer.t) = Sink_fn (Buffer.add_string b)

let raising = jo [("progress", Func (fun _ _ _ _ -> failwith "CALLER-CALLBACK"))]

let fifo dir name =
  let path = Filename.concat dir name in
  match Unix.mkfifo path 0o600 with
  | () -> Some path
  | exception _ -> None

let utf8_valid = String.is_valid_utf_8

let open_fds () =
  if Sys.file_exists "/proc/self/fd" then Some (Array.length (Sys.readdir "/proc/self/fd")) else None

let saved_into (s : slot) (disposition : string) : string list * sdk_error option =
  let dir = tmpdir () in
  script := (fun _ _ _ -> reply ~headers:[("content-disposition", disposition)] (media_of s) ["abc"]);
  let (_, h) = handle (sclient ()) s in
  match h.bh_save_into dir with
  | _ -> (listing dir, None)
  | exception Sdk_error_exc e -> (listing dir, Some e)

let hardening_cases (r : slot option) (w : slot option) (m : slot option) =
  let out = ref [] in
  let add name run = out := !out @ [(name, run)] in
  (match r with
   | None -> ()
   | Some r ->
     let media = media_of r in
     let body = String.init 5000 (fun i -> Char.chr (i land 255)) in
     add "H1: a 204, a 300 and a redirect past the hop limit are their status errors" (fun () ->
         List.iter (fun (status, loc) ->
             calls := 0;
             script := (fun _ _ _ -> reply ~status ~headers:(match loc with Some l -> [("location", l)] | None -> [])
                           media []);
             let (_, h) = handle (sclient ()) r in
             let e = refused (fun () -> h.bh_bytes ()) in
             check_eq "code" e.err_code "request_status";
             check ("status " ^ string_of_int status) (err_status e = status))
           [(204, None); (300, None); (302, Some "/again")];
         check ("hops: " ^ string_of_int !calls) (!calls = 6));

     if has "fs" then
       add "H1: a 304 to a conditional save leaves the file and creates nothing" (fun () ->
           let dir = tmpdir () in
           let path = Filename.concat dir "kept.bin" in
           write_file path "mine";
           script := (fun _ _ _ -> reply ~status:304 ~text:"Not Modified" ~headers:[("etag", etag)] media []);
           let (_, h) = handle (sclient ()) r in
           let e = refused (fun () -> h.bh_save ~opts:(jo [("overwrite", Bool true); ("ifNoneMatch", Str etag)]) path) in
           check_eq "code" e.err_code "request_status";
           check "304" (err_status e = 304);
           check_eq "kept" (read_file path) "mine";
           check "nothing created" (listing dir = ["kept.bin"]);
           check "released" (!cancels >= 1));

     add "H2: a Content-Range other than the range asked, or unparsable, is refused" (fun () ->
         let ask ?(last = 0) start = jo [("range", if last > 0 then jo [("last", vint_of last)]
                                          else jo [("start", vint_of start); ("length", Num 10.)])] in
         let answer cr = script := (fun _ _ _ -> reply ~status:206 ~headers:[("content-range", cr)] media [String.make 10 'x']) in
         List.iter (fun (opts, cr) ->
             answer cr;
             let (_, h) = handle (sclient ()) r in
             let e = refused (fun () -> h.bh_bytes ~opts ()) in
             check_eq ("code for " ^ cr) e.err_code "binary_truncated";
             check ("refused as the range for " ^ cr ^ ": " ^ e.err_msg)
               (contains e.err_msg "The server answered a range other than the one asked for ("))
           [(ask ~last:10 0, "bytes 0-9/*"); (ask 0, "bytes 0-9/5"); (ask 0, "bytes 0-9/9"); (ask 5, "bytes 5-2/*"); (ask 5, "bytes 5-2/3");
            (ask 0, "bytes 0x0-9/10"); (ask 0, "bytes +0-9/10"); (ask 0, "bytes 0-9/99999999999999999999");
            (ask 0, "bytes 0-9"); (ask 0, "Bytes 0-9/10"); (ask 0, "bytes  0-9/10"); (ask 0, "bytes 0-1_0/20")];
         answer "bytes 0-9/10";
         let (_, h) = handle (sclient ()) r in
         check_eq "read" (h.bh_bytes ~opts:(ask 0) ()) (String.make 10 'x'));

     add "H3: a Content-Length not all digits is undeclared; one that does not fit is too large" (fun () ->
         List.iter (fun len ->
             script := (fun _ _ _ -> reply ~headers:[("content-length", len)] media [String.make 100 'y']);
             let (_, h) = handle (sclient ()) r in
             check_eq ("whole for " ^ len) (h.bh_bytes ()) (String.make 100 'y')) ["0x10"; "+16"; "1e1"; "1_6"];
         script := (fun _ _ _ -> reply ~headers:[("content-length", "99999999999999999999")] media [String.make 100 'y']);
         let (_, h) = handle (sclient ()) r in
         let e = refused (fun () -> h.bh_bytes ()) in
         check_eq "code" e.err_code "binary_too_large";
         check ("message: " ^ e.err_msg) (contains e.err_msg "does not fit a safe integer"));

     add "H4: a body that ends before its declared length is binary_truncated, its cause unseen" (fun () ->
         script := (fun _ _ _ -> reply ~headers:[("content-length", "5000")] ~broken:"SOCKET-SECRET reset" media
                       [String.sub body 0 1000]);
         let (_, h) = handle (sclient ()) r in
         let e = refused (fun () -> h.bh_bytes ()) in
         check_eq "code" e.err_code "binary_truncated";
         check ("message: " ^ e.err_msg) (contains e.err_msg "The transfer stopped after 1000 of 5000 bytes.");
         check "the cause unseen" (not (contains (shown e) "SOCKET-SECRET"));
         check "released" (!cancels >= 1));

     add "H5: a numeric option out of range takes its default; a range past 2^53 is invalid" (fun () ->
         List.iter (fun v ->
             script := (fun _ _ _ -> reply media [body]);
             let (_, h) = handle (sclient ~opts:[("size", jo [("max", v)])] ()) r in
             check_eq "bytes" (h.bh_bytes ()) body;
             if has "stream" then begin
               let b = Buffer.create 5000 in
               ignore (h.bh_pipe (sink_to b));
               check_eq "pipe" (Buffer.contents b) body
             end)
           [Num (-1.); Num Float.infinity; Num 1.5; Num 9007199254740992.];
         calls := 0;
         let (_, h) = handle (sclient ()) r in
         List.iter (fun range ->
             check_eq "range" (code (fun () -> h.bh_bytes ~opts:(jo [("range", jo range)]) ())) "binary_range_invalid")
           [[("start", Num 9007199254740991.); ("length", Num 2.)]; [("last", Num 1e300)];
            [("start", Num 0.); ("length", Num 1e300)]; [("start", Num 1.5); ("length", Num 2.)]];
         check "no request" (!calls = 0));

     add "H6: a digest that does not parse fails closed; of two, the last counts" (fun () ->
         let wrong = field "sha-256" "not the body" and right = field "sha-256" body in
         let answer repr = script := (fun _ _ _ -> reply ~headers:[("repr-digest", repr)] media [body]) in
         answer "sha-256=:not base64!:";
         let (_, h) = handle (sclient ()) r in
         let e = refused (fun () -> h.bh_bytes ()) in
         check_eq "code" e.err_code "binary_digest_mismatch";
         check ("message: " ^ e.err_msg) (contains e.err_msg "The server's sha-256 digest is not a base64 value.");
         answer ("sha-512=:abc:, " ^ right);
         check_eq "a bad sha-512" (code (fun () -> h.bh_bytes ())) "binary_digest_mismatch";
         if has "digest" then begin
           answer (wrong ^ ", " ^ right);
           check_eq "the last counts" (h.bh_bytes ()) body;
           answer (right ^ ", " ^ wrong);
           check_eq "the last counts, wrong" (code (fun () -> h.bh_bytes ())) "binary_digest_mismatch"
         end);

     add "H7: an error answer to a file point is read to 64 KiB, the rest cancelled" (fun () ->
         script := (fun _ _ _ -> reply ~status:500 ~text:"Server Error" "application/json"
                       (List.init 40 (fun _ -> String.make 8192 ' ')));
         (* A project may start retry for every client: one body serves one attempt. *)
         let once = [("feature", jo [("binary", jo [("active", Bool true)]); ("retry", jo [("active", Bool false)])])] in
         let (_, h) = handle (sclient ~sdk:once ()) r in
         let e = refused (fun () -> h.bh_bytes ()) in
         check "500" (err_status e = 500);
         check ("pulled " ^ string_of_int !pulled) (!pulled = 8);
         check "the rest cancelled" (!cancels = 1));

     add "H13: the explain record never holds the transfer record" (fun () ->
         let canary = "CANARY-BYTES-q9w8e7" in
         let content = canary ^ String.make 100 'z' in
         script := (fun _ _ _ -> reply media [content]);
         let cl = sclient () in
         let (_, h) = handle cl r in
         let look what explain =
           check (what ^ ": canary") (not (contains (jsonify explain) canary));
           check (what ^ ": transfer") (is_nullish (getp (getp explain "fetchdef") "transfer"));
           check (what ^ ": fetchdef") (not (is_nullish (getp explain "fetchdef"))) in
         let explain = empty_map () in
         check_eq "bytes" (h.bh_bytes ~ctrl:(jo [("explain", explain)]) ()) content;
         look "bytes" explain;
         if has "stream" then begin
           let explain = empty_map () in
           let rd = h.bh_stream ~ctrl:(jo [("explain", explain)]) () in
           let rec go () = match rd.br_read () with Some _ -> go () | None -> () in
           go ();
           look "stream" explain
         end;
         if has "fs" then begin
           let explain = empty_map () in
           ignore (h.bh_save ~ctrl:(jo [("explain", explain)]) (Filename.concat (tmpdir ()) "x.bin"));
           look "save" explain
         end);

     add "H16: a refused or abandoned download releases its body" (fun () ->
         let released what answer run =
           cancels := 0;
           script := (fun _ _ _ -> answer ());
           (try run () with Sdk_error_exc _ -> ());
           check (what ^ " released") (!cancels = 1) in
         (* A project may start retry for every client: one body serves one attempt. *)
         let once = [("feature", jo [("binary", jo [("active", Bool true)]); ("retry", jo [("active", Bool false)])])] in
         let (_, h) = handle (sclient ~sdk:once ()) r in
         released "304" (fun () -> reply ~status:304 media ["x"]) (fun () -> ignore (h.bh_bytes ()));
         released "a wrong type" (fun () -> reply "text/html" ["x"]) (fun () -> ignore (h.bh_bytes ()));
         released "a 500" (fun () -> reply ~status:500 media ["x"]) (fun () -> ignore (h.bh_bytes ()));
         released "a body that breaks" (fun () -> reply ~broken:"reset" media ["x"]) (fun () -> ignore (h.bh_bytes ()));
         released "a range ignored" (fun () -> reply ~headers:[("content-length", "100")] media ["x"])
           (fun () -> ignore (h.bh_bytes ~opts:(jo [("range", jo [("start", Num 0.); ("length", Num 10.)])]) ()));
         if has "stream" then
           released "stream() cancelled" (fun () -> reply media ["a"; "b"; "c"])
             (fun () -> let rd = h.bh_stream () in ignore (rd.br_read ()); rd.br_cancel ()));

     add "H47: an answer that arrives at or after the transfer timer's lapse is let go" (fun () ->
         let clock = ref 0. in
         (* A project may start retry for every client: one body serves one attempt. *)
         let once = [("feature", jo [("retry", jo [("active", Bool false)]);
             ("binary", jo [("active", Bool true); ("connect", Num 100.); ("now", Func (fun _ _ _ _ -> Num !clock))])])] in
         let cl = sclient ~sdk:once () in
         let (_, h) = handle cl r in
         cancels := 0;
         script := (fun _ _ _ -> clock := !clock +. 500.; reply media ["x"]);
         check_eq "at the lapse" (code (fun () -> h.bh_bytes ())) "timeout";
         let at = !cancels in
         let after = match w with
           | Some w when has "stream" ->
             cancels := 0;
             script := (fun _ _ def ->
                 clock := !clock +. 500.;
                 (match getp def "body" with Func _ as b -> (try ignore (call_vfn b Noval) with _ -> ()) | _ -> ());
                 reply media ["x"]);
             let (_, wh) = handle cl w in
             check_eq "after the lapse" (code (fun () -> wh.bh_put (Sdk_binary.stream cl (fun () -> Some "abc"))))
               "timeout";
             !cancels
           | _ -> 1 in
         check (Printf.sprintf "the answers were let go at the lapse %d, after the lapse %d time(s)" at after)
           (at = 1 && after = 1));

     add "H17: the feature knows its records weakly" (fun () ->
         script := (fun _ _ _ -> reply media [body]);
         let cl = sclient () in
         let finalised = ref false in
         let run () =
           let (ent, h) = handle cl r in
           ignore (h.bh_bytes ());
           Gc.finalise (fun _ -> finalised := true) ent in
         run ();
         defs := [];
         Gc.full_major (); Gc.full_major ();
         check "the entity was collected" !finalised);

     if has "stream" then begin
       add "H19: a slow reader holds the download back" (fun () ->
           script := (fun _ _ _ -> reply media (List.init 10 (fun _ -> String.make 1000 'd')));
           let (_, h) = handle (sclient ()) r in
           let rd = h.bh_stream () in
           ignore (rd.br_read ());
           check ("pulled " ^ string_of_int !pulled) (!pulled = 1);
           rd.br_cancel ());

       add "H42: a stream() that was never read is let go by cancel()" (fun () ->
           List.iter (fun times ->
               cancels := 0;
               script := (fun _ _ _ -> reply media ["a"; "b"]);
               let (_, h) = handle (sclient ()) r in
               let rd = h.bh_stream () in
               for _ = 1 to times do rd.br_cancel () done;
               check "cancelled" (!cancels = 1);
               check "unread" (!pulled = 0);
               check "nothing after" (rd.br_read () = None)) [1; 2]);

       add "A6: a stream() that fails while it is read is the SDK's error, with its prefix" (fun () ->
           script := (fun _ _ _ -> reply ~headers:[("content-length", "5000")] media ["abc"]);
           let (_, h) = handle (sclient ()) r in
           let rd = h.bh_stream () in
           let rec go () = match rd.br_read () with Some _ -> go () | None -> () in
           let e = refused go in
           let prefix = "ProjectNameSDK: load: " in
           check_eq "code" e.err_code "binary_truncated";
           check ("prefix: " ^ e.err_msg) (String.length e.err_msg > String.length prefix
                                           && String.sub e.err_msg 0 (String.length prefix) = prefix);
           check ("once: " ^ e.err_msg) (not (contains (String.sub e.err_msg 1 (String.length e.err_msg - 1)) prefix)));

       add "A6: a stream() is recorded as handed over, with no byte count" (fun () ->
           if (Sdk_config.make_feature "metrics").f_name <> "metrics"
           || (Sdk_config.make_feature "audit").f_name <> "audit" then
             print_endline "skip A6 record: this SDK has no metrics and audit features"
           else begin
             let metrics = ref Noval and audit = ref Noval in
             let keep cell = Func (fun _ v _ _ -> cell := clone v; Noval) in
             script := (fun _ _ _ -> reply media [body]);
             let cl = make_client (jo [("base", Str "http://api.test"); ("auth", Testutil.auth_off ()); ("system", jo [("fetch", scripted)]);
                                           ("feature", jo [("binary", jo [("active", Bool true)]);
                                                           ("metrics", jo [("active", Bool true); ("sink", keep metrics)]);
                                                           ("audit", jo [("active", Bool true); ("sink", keep audit)])])]) in
             let (_, h) = handle cl r in
             let rd = h.bh_stream () in
             let rec go () = match rd.br_read () with Some _ -> go () | None -> () in
             go ();
             check "no byte total" (is_nullish (getp (getp !metrics "total") "bytes"));
             check "streamed" (getp !audit "streamed" = Bool true);
             check "no bytes" (is_nullish (getp !audit "bytes"));
             ignore (h.bh_bytes ());
             check "read counted" (getp (getp (getp !metrics "total") "bytes") "read" = vint_of 5000);
             check "bytes" (getp !audit "bytes" = vint_of 5000);
             check "not streamed" (is_nullish (getp !audit "streamed"))
           end)
     end;

     add "A11: a slot name is never a key of a plain table" (fun () ->
         let (ent, _) = handle (sclient ()) r in
         List.iter (fun name ->
             check_eq name (code (fun () -> (ent.e_binary (Some name)).bh_info ())) "binary_slot_unknown")
           ["toString"; "__proto__"; "constructor"]);

     add "H20: a supplied fetch is asked not to follow, and its own redirect is refused" (fun () ->
         script := (fun _ _ _ -> reply ~extra:[("redirected", Bool true)] media [body]);
         let (_, h) = handle (sclient ()) r in
         let e = refused (fun () -> h.bh_bytes ()) in
         check_eq "code" e.err_code "binary_redirect_refused";
         check ("message: " ^ e.err_msg) (contains e.err_msg "the transport followed a redirect itself");
         (match !defs with (_, d) :: _ -> check "manual" (getp d "redirect" = Str "manual") | [] -> raise (Check "no request"));
         script := (fun _ _ _ -> reply ~extra:[("url", Str "http://elsewhere.test/x")] media [body]);
         check_eq "final url" (code (fun () -> h.bh_bytes ())) "binary_redirect_refused";
         check "released" (!cancels = 2));

     add "H22: a progress callback that throws never changes a read" (fun () ->
         script := (fun _ _ _ -> reply media [body]);
         let (_, h) = handle (sclient ()) r in
         check_eq "bytes" (h.bh_bytes ~ctrl:raising ()) body;
         check "info" ((info_of h).ti_status = 200));

     add "H29: a coded answer is never digest-verified; identity listed twice is identity" (fun () ->
         let coded = "GZIPPED-BYTES" in
         let gz = [("content-encoding", "gzip"); ("repr-digest", field "sha-256" coded); ("content-digest", field "sha-256" coded)] in
         script := (fun _ _ _ -> reply ~headers:gz media [body]);
         let (_, h) = handle (sclient ~opts:[("identity", Bool false)] ()) r in
         check_eq "resolves" (h.bh_bytes ()) body;
         let i = info_of h in
         check "unverified" (i.ti_digest = Some ("sha-256", false));
         check "coded" (i.ti_digest_reason = Some "coded");
         let (_, h) = handle (sclient ~opts:[("identity", Bool false); ("digest", jo [("required", Bool true)])] ()) r in
         check_eq "required" (code (fun () -> h.bh_bytes ())) "binary_digest_required";
         List.iter (fun enc ->
             script := (fun _ _ _ -> reply ~headers:[("content-encoding", enc); ("repr-digest", field "sha-256" body)] media [body]);
             let (_, h) = handle (sclient ()) r in
             check_eq ("identity " ^ enc) (h.bh_bytes ()) body;
             check "verified" ((info_of h).ti_digest = Some ("sha-256", has "digest"));
             check "no reason" ((info_of h).ti_digest_reason = None)) ["identity, identity"; " IDENTITY ,identity"]);

     if has "fs" then begin
       add "H8 H9: a missing directory and a long name are refused before any request, naming no path" (fun () ->
           let dir = tmpdir () in
           write_file (Filename.concat dir "file.txt") "x";
           let (_, h) = handle (sclient ()) r in
           List.iter (fun (path, msg) ->
               calls := 0;
               let e = refused (fun () -> h.bh_save path) in
               check_eq "code" e.err_code "binary_path_refused";
               check ("message: " ^ e.err_msg) (contains e.err_msg msg);
               check ("no path: " ^ e.err_msg) (not (contains (shown e) dir) && not (contains (shown e) "SECRETDIR"));
               check "no request" (!calls = 0))
             [(Filename.concat dir "no-such-SECRETDIR/x.bin", "The destination's directory cannot be used (ENOENT).");
              (Filename.concat dir "file.txt/x.bin", "The destination's directory is not a directory.");
              (Filename.concat dir (String.make 300 'n'), "(ENAMETOOLONG).")]);

       add "H8: a path source removed after it was made fails naming no path" (fun () ->
           match w with
           | None -> print_endline "skip H8 source: this SDK has no write slot"
           | Some w ->
             let dir = tmpdir () in
             let path = Filename.concat dir "secret-source.bin" in
             write_file path "content";
             script := (fun _ _ def -> ignore (pull (getp def "body")); record_reply ());
             let cl = sclient () in
             let src = Sdk_binary.path cl path in
             Sys.remove path;
             let (_, h) = handle cl w in
             let e = refused (fun () -> h.bh_put src) in
             check_eq "code" e.err_code "binary_source_refused";
             check ("message: " ^ e.err_msg) (contains e.err_msg "cannot be opened (ENOENT).");
             check ("no path: " ^ shown e) (not (contains (shown e) "secret-source") && not (contains (shown e) dir)));

       add "H9: a special file is never a destination, nor a source" (fun () ->
           if Sys.os_type = "Win32" then print_endline "skip H9: no FIFO on this platform"
           else begin
             let dir = tmpdir () in
             match fifo dir "pipe" with
             | None -> print_endline "skip H9: the file system makes no FIFO"
             | Some path ->
               calls := 0;
               let (_, h) = handle (sclient ()) r in
               check_eq "destination" (code (fun () -> h.bh_save ~opts:(jo [("overwrite", Bool true)]) path)) "binary_path_refused";
               check_eq "source" (code (fun () -> Sdk_binary.path (sclient ()) path)) "binary_source_refused";
               check "no request" (!calls = 0)
           end);

       add "H10: a server name of 250 bytes saves whole; of 300, cut at a character" (fun () ->
           let long = String.make 246 'a' ^ ".bin" in
           (match saved_into r ("attachment; filename=\"" ^ long ^ "\"") with
            | ([name], None) -> check_eq "whole" name long
            | (l, e) -> raise (Check ("250: " ^ String.concat "," l ^ (match e with Some e -> e.err_msg | None -> ""))));
           let wide = String.concat "" (List.init 150 (fun _ -> "%C3%A9")) in
           match saved_into r ("attachment; filename*=UTF-8''" ^ wide) with
           | ([name], None) ->
             check ("cut " ^ string_of_int (String.length name)) (String.length name = 254);
             check "at a character" (utf8_valid name)
           | (l, e) -> raise (Check ("300: " ^ String.concat "," l ^ (match e with Some e -> e.err_msg | None -> ""))));

       List.iter (fun (label, disposition, expected) ->
           add (label ^ ": " ^ String.escaped disposition) (fun () ->
               match saved_into r disposition, expected with
               | (l, None), Some name -> check ("saved as " ^ String.concat "," l) (l = [name])
               | ([], Some e), None -> check_eq "no name" e.err_code "binary_path_refused"
               | (l, e), _ -> raise (Check ("got " ^ String.concat "," l ^ (match e with Some e -> " " ^ e.err_msg | None -> "")))))
         [("H11", "attachment; filename=\".bashrc\"", Some "bashrc");
          ("H11", "attachment; filename*=UTF-8''invoice%E2%80%AEtxt.exe", Some "invoicetxt.exe");
          ("H11", "attachment; filename*=UTF-8''a%C2%85b%E2%80%A8c.wav", Some "abc.wav");
          ("H11", "attachment; filename=\"plain.wav\"; filename*=UTF-8''bad%ZZ.wav", Some "plain.wav");
          ("H11", "attachment; filename=\"plain.wav\"; filename*=UTF-8''bad%C3.wav", Some "plain.wav");
          ("H11", "attachment; filename*=UTF-8''%E3%80%80", None);
          ("A11", "attachment; filename*=UTF-8''invoice%D8%9Ctxt.exe", Some "invoicetxt.exe");
          ("A11", "attachment; filename*=UTF-8''pay%E2%80%8Bpal.exe", Some "paypal.exe");
          ("A11", "attachment; filename*=UTF-8''%EF%BB%BFreport.pdf", Some "report.pdf");
          ("A11", "attachment; filename*=UTF-8''%E2%80%8B", None);
          ("A11", "attachment; filename=\"safe.txt; filename*=UTF-8''evil.exe\"", Some "safe.txt; filename=UTF-8''evil.exe");
          ("A11", "attachment; xfilename=\"chosen.exe\"", None);
          ("A11", "attachment; filename=\"a.wav\"; xfilename*=UTF-8''b.wav", Some "a.wav")];

       add "H12: a progress callback that throws is ignored; a body that breaks leaves no partial" (fun () ->
           let dir = tmpdir () in
           script := (fun _ _ _ -> reply ~headers:[("content-length", "5000")] ~broken:"reset" media ["abc"]);
           let (_, h) = handle (sclient ()) r in
           check_eq "code" (code (fun () -> h.bh_save ~ctrl:raising (Filename.concat dir "x.bin"))) "binary_truncated";
           check "empty" (listing dir = []));

       add "H22: a progress callback that throws never changes a save" (fun () ->
           let dir = tmpdir () in
           script := (fun _ _ _ -> reply media [body]);
           let (ent, h) = handle (sclient ()) r in
           check "entity" (h.bh_save ~ctrl:raising (Filename.concat dir "x.bin") == ent);
           check_eq "file" (read_file (Filename.concat dir "x.bin")) body;
           check "one request" (!calls = 1));

       add "H14: a cancel from another thread interrupts a stalled save, and leaves nothing" (fun () ->
           let dir = tmpdir () in
           let stop = ref false and stalled = ref false in
           script := (fun _ _ _ ->
               let n = ref 0 in
               jo [("status", vint_of 200); ("statusText", Str "OK");
                   ("headers", jo [("content-type", Str media); ("content-length", Str "5000")]);
                   ("stream", Func (fun _ _ _ _ ->
                        incr n;
                        if !n > 1 then begin
                          (* The read the platform would block in, returning on its own. *)
                          stalled := true;
                          let t0 = Unix.gettimeofday () in
                          while not !stop && Unix.gettimeofday () -. t0 < 3. do Thread.delay 0.01 done
                        end;
                        Str (String.make 100 'c')));
                   ("cancel", Func (fun _ _ _ _ -> incr cancels; Noval))]);
           let canceller = Thread.create (fun () ->
               while not !stalled do Thread.delay 0.005 done;
               Thread.delay 0.05;
               stop := true) () in
           let (_, h) = handle (sclient ()) r in
           let t0 = Unix.gettimeofday () in
           let e = refused (fun () -> h.bh_save ~ctrl:(jo [("signal", Func (fun _ _ _ _ -> Bool !stop))])
                               (Filename.concat dir "x.bin")) in
           Thread.join canceller;
           check_eq "code" e.err_code "request_aborted";
           check "promptly" (Unix.gettimeofday () -. t0 < 2.5);
           check "released" (!cancels = 1);
           check "empty" (listing dir = []));

       add "H27: a name the server gives never replaces a file, whatever overwrite says" (fun () ->
           let dir = tmpdir () in
           write_file (Filename.concat dir "take.bin") "mine";
           script := (fun _ _ _ -> reply ~headers:[("content-disposition", "attachment; filename=\"take.bin\"")] media [body]);
           let (_, h) = handle (sclient ()) r in
           let e = refused (fun () -> h.bh_save_into ~opts:(jo [("overwrite", Bool true)]) dir) in
           check_eq "code" e.err_code "binary_exists";
           check ("message: " ^ e.err_msg) (contains e.err_msg "a name the server gives never replaces a file");
           check_eq "kept" (read_file (Filename.concat dir "take.bin")) "mine";
           check "nothing else" (listing dir = ["take.bin"]);
           script := (fun _ _ _ -> reply media [body]);
           ignore (h.bh_save_into ~opts:(jo [("overwrite", Bool true); ("name", Str "take.bin")]) dir);
           check_eq "the caller's own name" (read_file (Filename.concat dir "take.bin")) body)
     end);

  (match w with
   | None -> ()
   | Some w ->
     let content = String.init 3000 (fun i -> Char.chr ((i * 3) land 255)) in
     let reads_body = (fun _ _ def -> ignore (pull (getp def "body")); record_reply ()) in

     if has "stream" then begin
       add "H19: a slow transport holds the upload back" (fun () ->
           let given = ref 0 and most = ref 0 in
           script := (fun _ _ def ->
               (match getp def "body" with
                | Func _ as b ->
                  let rec go k = match call_vfn b Noval with
                    | Str _ -> most := max !most (!given - k); go (k + 1)
                    | _ -> () in
                  go 1
                | _ -> ());
               record_reply ());
           let cl = sclient () in
           let q = ref (List.init 10 (fun _ -> String.make 300 'u')) in
           let src = Sdk_binary.stream cl (fun () -> match !q with [] -> None | c :: t -> incr given; q := t; Some c) in
           let (_, h) = handle cl w in
           ignore (h.bh_put src);
           check ("ahead by " ^ string_of_int !most) (!most = 0);
           check "all given" (!given = 10));

       add "a stream source declaring more bytes than it yields, or fewer, is refused" (fun () ->
           script := reads_body;
           let cl = sclient () in
           let (_, h) = handle cl w in
           let src size = let q = ref ["abc"; "de"] in
             Sdk_binary.stream cl ~size (fun () -> match !q with [] -> None | c :: t -> q := t; Some c) in
           let e = refused (fun () -> h.bh_put (src 10)) in
           check_eq "code" e.err_code "binary_source_refused";
           check ("fewer: " ^ e.err_msg) (contains e.err_msg "A stream source gave 5 of the 10 bytes it declared.");
           let e = refused (fun () -> h.bh_put (src 3)) in
           check ("more: " ^ e.err_msg) (contains e.err_msg "A stream source gave more than the 3 bytes it declared."));

       add "a stream that declares no bytes and gives some sends nothing" (fun () ->
           script := reads_body;
           calls := 0;
           let cl = sclient () in
           let (_, h) = handle cl w in
           let e = refused (fun () -> h.bh_put (Sdk_binary.stream cl ~size:0 (fun () -> Some "abc"))) in
           check_eq "code" e.err_code "binary_source_refused";
           check "no request" (!calls = 0));

       add "a stream longer than it declares gives no request the whole of that length" (fun () ->
           let went = ref 0 in
           script := (fun _ _ def ->
               (match getp def "body" with
                | Func _ as b ->
                  let rec go () = match call_vfn b Noval with
                    | Str s -> went := !went + String.length s; go ()
                    | _ -> () in
                  go ()
                | _ -> ());
               record_reply ());
           let cl = sclient () in
           let (_, h) = handle cl w in
           let q = ref ["abc"; "de"] in
           let src = Sdk_binary.stream cl ~size:3 (fun () ->
               match !q with [] -> None | c :: t -> q := t; Some c) in
           let e = refused (fun () -> h.bh_put src) in
           check_eq "code" e.err_code "binary_source_refused";
           check (string_of_int !went ^ " of the 3 bytes went") (!went < 3));

       add "H15: an upload answered early releases its stream source" (fun () ->
           script := (fun _ _ def ->
               (match getp def "body" with Func _ as b -> ignore (call_vfn b Noval) | _ -> ());
               json_answer 412 [] "{\"error\":\"precondition\"}");
           let cl = sclient () in
           let closed = ref 0 in
           let q = ref (List.init 5 (fun _ -> "chunk")) in
           let src = Sdk_binary.stream cl ~close:(fun () -> incr closed)
               (fun () -> match !q with [] -> None | c :: t -> q := t; Some c) in
           let (_, h) = handle cl w in
           ignore (refused (fun () -> h.bh_put src));
           check "closed once" (!closed = 1))
     end;

     if has "fs" then
       add "H15: an upload answered early closes its path source" (fun () ->
           match open_fds () with
           | None -> print_endline "skip H15 path: this platform lists no open files"
           | Some _ ->
             let path = Filename.concat (tmpdir ()) "up.bin" in
             write_file path (String.make 200000 'p');
             script := (fun _ _ def ->
                 (match getp def "body" with Func _ as b -> ignore (call_vfn b Noval) | _ -> ());
                 json_answer 412 [] "{\"error\":\"precondition\"}");
             let cl = sclient () in
             let (_, h) = handle cl w in
             let before = open_fds () in
             for _ = 1 to 5 do ignore (refused (fun () -> h.bh_put (Sdk_binary.path cl path))) done;
             check "no file left open" (open_fds () = before));

     if has "fs" then begin
       add "an empty file that has grown when it is sent again is refused" (fun () ->
           let path = Filename.concat (tmpdir ()) "late.bin" in
           write_file path "";
           script := (fun _ _ _ ->
               write_file path "late";
               reply ~status:307 ~headers:[("location", "/moved")] "" []);
           calls := 0;
           let cl = sclient () in
           let (_, h) = handle cl w in
           let e = refused (fun () -> h.bh_put (Sdk_binary.path cl path)) in
           check_eq "code" e.err_code "binary_source_refused";
           check "one request" (!calls = 1));

       add "H37: a path source replaced by a FIFO or another file is refused, without blocking" (fun () ->
           let dir = tmpdir () in
           let path = Filename.concat dir "src.bin" in
           write_file path content;
           let cl = sclient () in
           script := reads_body;
           let (_, h) = handle cl w in
           let src = Sdk_binary.path cl path in
           let other = Filename.concat dir "other.bin" in
           write_file other (String.make (String.length content) 'o');
           Unix.rename other path;
           let e = refused (fun () -> h.bh_put src) in
           check ("another file: " ^ e.err_msg) (contains e.err_msg "is no longer the file it named");
           if Sys.os_type <> "Win32" then begin
             let src = Sdk_binary.path cl path in
             Sys.remove path;
             match fifo dir "src.bin" with
             | None -> print_endline "skip H37 FIFO: the file system makes no FIFO"
             | Some _ ->
               let e = refused (fun () -> h.bh_put src) in
               check ("a FIFO: " ^ e.err_msg) (contains e.err_msg "is no longer the file it named")
           end)
     end;

     add "H22 B10: a progress callback that throws never changes a put; info() has the bytes sent" (fun () ->
         script := reads_body;
         let (ent, h) = handle (sclient ()) w in
         check "entity" (h.bh_put ~ctrl:raising (Sdk_binary.bytes content) == ent);
         check "size" ((info_of h).ti_size = Some (String.length content)));

     add "B10: a put the store answers counts the bytes sent" (fun () ->
         let cl = test_client (jo [("entity", jo [(w.s_entity, jo [("p1", jo (params w.s_point))])])])
             (jo [("feature", jo [("binary", jo [("active", Bool true)])])]) in
         let (_, h) = handle cl w in
         ignore (h.bh_put (Sdk_binary.bytes content));
         check "size" ((info_of h).ti_size = Some (String.length content))));

  (match m with
   | None -> ()
   | Some m ->
     add "H21: a multipart create answered 302 is refused; a 303 is followed" (fun () ->
         let cl = sclient () in
         let ent = match Sdk_client.entity cl m.s_entity Noval with Some e -> e | None -> raise (Check "entity") in
         let fieldname = match getp (getp m.s_point "body") "fields" with
           | List l -> (match List.find_opt (fun f -> getp f "binary" = Bool true) !l with
               | Some f -> get_str_d f "name" "" | None -> "")
           | _ -> "" in
         let send () =
           let data = jo (params m.s_point @ select m.s_point) in
           let sources = [(fieldname, Sdk_binary.bytes ~name:"part.bin" "PART-CONTENT")] in
           match m.s_op with
           | "create" -> ent.e_create ~sources data Noval
           | "patch" -> ent.e_patch ~sources data Noval
           | _ -> ent.e_update ~sources data Noval in
         script := (fun n _ def -> ignore (pull (getp def "body"));
                     if n = 1 then reply ~status:302 ~headers:[("location", "/moved")] "" [] else record_reply ());
         (match send () with
          | _ ->
            let (_, first) = List.hd !defs in
            check "not a POST" (get_str_d first "method" "" <> "POST")
          | exception Sdk_error_exc e ->
            check_eq "code" e.err_code "binary_redirect_refused";
            check ("message: " ^ e.err_msg) (contains e.err_msg "it would send the request again without its file");
            check "one request" (!calls = 1));
         calls := 0; defs := [];
         script := (fun n _ def -> ignore (pull (getp def "body"));
                     if n = 1 then reply ~status:303 ~headers:[("location", "/moved")] "" [] else record_reply ());
         ignore (send ());
         check "followed" (!calls = 2);
         check "as a GET" (get_str_d (snd (List.nth !defs 1)) "method" "" = "GET")));
  !out

let transport_cases (r : slot option) (w : slot option) (m : slot option) =
  let out = ref [] in
  let add name run = out := !out @ [(name, run)] in
  (match r with
   | None -> ()
   | Some r ->
     let media = media_of r in
     let cut () = reply ~headers:[("content-length", "1048576"); ("etag", "\"cut\""); ("accept-ranges", "bytes")]
         ~broken:"connection reset by the peer" media (List.init 10 (fun _ -> String.make 20000 'k')) in
     if has "stream" then
       add "H23: a body closed early under a slow reader fails the call, not the process" (fun () ->
           script := (fun _ _ _ -> cut ());
           let (_, h) = handle (sclient ()) r in
           let got = ref 0 in
           let e = refused (fun () -> h.bh_pipe (Sink_fn (fun c -> got := !got + String.length c; Unix.sleepf 0.015))) in
           check_eq "code" e.err_code "binary_truncated";
           check "fewer than declared" (!got < 1048576));
     if has "fs" then
       add "H23: a body closed early fails a save and leaves nothing behind" (fun () ->
           let dir = tmpdir () in
           script := (fun _ _ _ -> cut ());
           let (_, h) = handle (sclient ~opts:[("attempts", Num 1.)] ()) r in
           check_eq "code" (code (fun () -> h.bh_save (Filename.concat dir "x.bin"))) "binary_truncated";
           check "empty" (listing dir = []));

     add "H28: a suffix range is answered whole, or refused" (fun () ->
         let ask = jo [("range", jo [("last", Num 100.)])] in
         let answer cr n = script := (fun _ _ _ -> reply ~status:206 ~headers:[("content-range", cr)] media [String.make n 's']) in
         let (_, h) = handle (sclient ()) r in
         answer "bytes 998-999/1000" 2;
         check_eq "a part of the suffix" (code (fun () -> h.bh_bytes ~opts:ask ())) "binary_truncated";
         answer "bytes 0-69/70" 70;
         check "a shorter file whole" (String.length (h.bh_bytes ~opts:ask ()) = 70);
         answer "bytes 900-999/1000" 100;
         check "the suffix" (String.length (h.bh_bytes ~opts:ask ()) = 100));

     (* Each reader waits once, half as long again as the limit, on the
        feature's own clock; a network that waits as long lapses. *)
     add "H30: the idle limit times the network, not a reader that waits" (fun () ->
         let clock = ref 0. and wait = 1500. in
         let cl = make_client (jo [("base", Str "http://api.test"); ("auth", Testutil.auth_off ()); ("system", jo [("fetch", scripted)]);
                                       ("feature", jo [("binary", jo [("active", Bool true); ("idle", Num 1000.);
                                                                      ("now", Func (fun _ _ _ _ -> Num !clock))])])]) in
         let chunks () = List.init 4 (fun _ -> String.make 50000 'i') in
         script := (fun _ _ _ -> reply media (chunks ()));
         let (_, h) = handle cl r in
         if has "stream" then begin
           let rd = h.bh_stream () in
           let n = ref 0 in
           let rec go () = match rd.br_read () with
             | Some c -> if !n = 0 then clock := !clock +. wait; n := !n + String.length c; go ()
             | None -> () in
           go ();
           check "stream" (!n = 200000);
           let n = ref 0 in
           ignore (h.bh_pipe (Sink_fn (fun c -> if !n = 0 then clock := !clock +. wait; n := !n + String.length c)));
           check "pipe" (!n = 200000);
           let rd = h.bh_stream () in
           clock := !clock +. wait;
           let n = ref 0 in
           let rec go () = match rd.br_read () with Some c -> n := !n + String.length c; go () | None -> () in
           go ();
           check "unread, then read" (!n = 200000)
         end;
         if has "fs" then begin
           let dir = tmpdir () in
           ignore (h.bh_save (Filename.concat dir "x.bin"));
           check "save" (String.length (read_file (Filename.concat dir "x.bin")) = 200000)
         end;
         script := (fun _ _ _ ->
             let q = ref (chunks ()) in
             jo [("status", vint_of 200); ("statusText", Str "OK"); ("headers", jo [("content-type", Str media)]);
                 ("stream", Func (fun _ _ _ _ -> match !q with
                      | c :: t -> q := t; if List.length t = 2 then clock := !clock +. wait; Str c
                      | [] -> Noval))]);
         let e = refused (fun () -> h.bh_bytes ()) in
         check_eq "a network that waits" e.err_code "timeout");

     add "A11: a redirect's body is released, followed or refused" (fun () ->
         script := (fun n _ _ -> if n = 1 then reply ~status:302 ~headers:[("location", "/moved")] media ["moved"]
                     else reply media ["here"]);
         let (_, h) = handle (sclient ()) r in
         check_eq "followed" (h.bh_bytes ()) "here";
         check "released" (!cancels = 1);
         calls := 0; cancels := 0;
         script := (fun _ _ _ -> reply ~status:302 ~headers:[("location", "ftp://elsewhere.test/x")] media ["moved"]);
         check_eq "refused" (code (fun () -> h.bh_bytes ())) "binary_redirect_refused";
         check "released when refused" (!cancels = 1)));

  let filed label send =
    add label (fun () ->
        List.iter (fun status ->
            calls := 0; defs := [];
            let bodies = ref [] in
            script := (fun n _ def ->
                bodies := !bodies @ [pull (getp def "body")];
                if n = 1 then reply ~status ~headers:[("location", "/moved")] "" [] else record_reply ());
            ignore (send ());
            check ("followed " ^ string_of_int status) (!calls = 2);
            check "the whole body again" (List.length !bodies = 2 && List.nth !bodies 0 = List.nth !bodies 1
                                          && contains (List.nth !bodies 1) "FILE-CONTENT"))
          [307; 308];
        List.iter (fun (headers, why) ->
            calls := 0;
            script := (fun _ _ def -> ignore (pull (getp def "body")); reply ~status:307 ~headers "" []);
            let e = refused send in
            check_eq "code" e.err_code "binary_redirect_refused";
            check ("why: " ^ e.err_msg) (contains e.err_msg why);
            check "one request" (!calls = 1))
          [([("location", "https://elsewhere.test/moved")], "an upload never follows a redirect to another origin");
           ([], "it names no location")]) in
  let source cl =
    if has "fs" then begin
      let path = Filename.concat (tmpdir ()) "file.bin" in
      write_file path "FILE-CONTENT";
      Sdk_binary.path cl path
    end else Sdk_binary.bytes "FILE-CONTENT" in
  let op_of (s : slot) ent ~sources data = match s.s_op with
    | "create" -> ent.e_create ~sources data Noval
    | "patch" -> ent.e_patch ~sources data Noval
    | _ -> ent.e_update ~sources data Noval in
  (match m with
   | Some m ->
     filed "H34: a multipart create answered 307 or 308 follows by the upload rule, or fails" (fun () ->
         let cl = sclient () in
         let ent = match Sdk_client.entity cl m.s_entity Noval with Some e -> e | None -> raise (Check "entity") in
         let fieldname = match getp (getp m.s_point "body") "fields" with
           | List l -> (match List.find_opt (fun f -> getp f "binary" = Bool true) !l with
               | Some f -> get_str_d f "name" "" | None -> "")
           | _ -> "" in
         op_of m ent ~sources:[(fieldname, source cl)] (jo (params m.s_point @ select m.s_point)))
   | None -> ());
  (match w with
   | Some w ->
     filed "H34: a plain operation sending a file as $body follows a 307 or 308 by the upload rule, or fails" (fun () ->
         let cl = sclient () in
         let ent = match Sdk_client.entity cl w.s_entity Noval with Some e -> e | None -> raise (Check "entity") in
         op_of w ent ~sources:[(Sdk_binary.raw_body_key, source cl)] (jo (params w.s_point @ select w.s_point)))
   | None -> ());
  !out

(* ---- the arguments an endpoint takes outside its path ---- *)

(* Each call through a slot's handle takes the query, header and cookie
 * arguments of its endpoint from the entity's match. The transport is
 * scripted: it keeps what each request carried of them. *)
type slot_arg = { g_kind : string; g_name : string; g_wire : string; g_value : value; g_needed : bool }

let same_arg (a : slot_arg) (b : slot_arg) =
  a.g_kind = b.g_kind && a.g_name = b.g_name && a.g_wire = b.g_wire

(* A value of its own for the nth argument, where its type is a plain one. *)
let plain_value (arg : value) (n : int) : value option =
  let is word = contains (get_str_d arg "type" "") ("$" ^ word) in
  if is "STRING" || is "ANY" then Some (Str ("a" ^ string_of_int n))
  else if is "INTEGER" || is "NUMBER" then Some (vint_of (10 + n))
  else if is "BOOLEAN" then Some (Bool true)
  else None

(* The arguments an endpoint takes outside its path that hold one plain value,
   each by a name no other one has. *)
let slot_args (point : value) : slot_arg list =
  let names = List.map name_of (every_arg point) in
  List.fold_left (fun acc (kind, arg) ->
      let name = name_of arg and wire = wire_of arg in
      let set = kind = "header" && List.mem (String.lowercase_ascii wire) set_headers in
      match plain_value arg (List.length acc) with
      | Some v when not set && List.length (List.filter ((=) name) names) = 1 ->
        acc @ [{ g_kind = kind; g_name = name; g_wire = wire; g_value = v;
                 g_needed = List.mem name (exist_of point) }]
      | _ -> acc)
    [] (List.concat_map (fun kind -> List.map (fun arg -> (kind, arg)) (args_of point kind)) arg_kinds)

(* These arguments, those of the kinds each with another value. *)
let changed ?(kinds = arg_kinds) (args : slot_arg list) : slot_arg list =
  List.map (fun a ->
      match a.g_value with
      | Num n when List.mem a.g_kind kinds -> { a with g_value = Num (n +. 100.) }
      | Str s when List.mem a.g_kind kinds -> { a with g_value = Str (s ^ "x") }
      | _ -> a) args

let by_name (args : slot_arg list) = List.map (fun a -> (a.g_name, a.g_value)) args

let cased kind name = if kind = "header" then String.lowercase_ascii name else name

(* What a request carries under any name of these arguments, and what it is to. *)
let carried (args : slot_arg list) ((url, def) : string * value) : string list =
  let plain s = Option.value (BinaryFeature.percent_decode s) ~default:s in
  let after s i = String.sub s (i + 1) (String.length s - i - 1) in
  let pairs kind sep text = List.filter_map (fun pair ->
      let pair = String.trim pair in
      Option.map (fun i -> (kind, plain (String.sub pair 0 i), plain (after pair i))) (String.index_opt pair '='))
      (String.split_on_char sep text) in
  let headers = headers_of def in
  let query = match String.index_opt url '?' with Some i -> after url i | None -> "" in
  let cookies = Option.value (List.assoc_opt "cookie" headers) ~default:"" in
  List.map (fun (name, v) -> ("header", name, v)) headers @ pairs "query" '&' query @ pairs "cookie" ';' cookies
  |> List.filter (fun (kind, name, _) ->
      not (kind = "header" && List.mem (cased kind name) set_headers) && List.exists (fun a -> List.mem (cased kind name) [cased kind a.g_name; cased kind a.g_wire]) args)
  |> List.map (fun (kind, name, v) -> kind ^ " " ^ cased kind name ^ "=" ^ v)
  |> List.sort compare

let expected (args : slot_arg list) : string list =
  List.sort compare (List.map (fun a -> a.g_kind ^ " " ^ cased a.g_kind a.g_wire ^ "=" ^ vstring a.g_value) args)

let check_carried (args : slot_arg list) (requests : (string * value) list) (want : string list list) =
  let text found = String.concat " " (List.map (fun one -> "[" ^ String.concat ", " one ^ "]") found) in
  check_eq "what the requests carried" (text (List.map (carried args) requests)) (text want)

let args_file = "FILE-" ^ String.make 995 'z'

(* A slot's handle on an entity that holds this match alone. A read is cut
 * short once at `cut`, or answered by a `record`. *)
let argued ?(opts = []) ?(params = []) ?(feature = []) ?cut ?(record = false) (s : slot) (mtch : value)
  : entity_obj * binary_handle =
  let cut = ref cut in
  defs := [];
  script := (fun _ _ def ->
      if record || s.s_op <> "load" then (ignore (pull (getp def "body")); record_reply ())
      else begin
        let range = Option.value (List.assoc_opt "range" (headers_of def)) ~default:"" in
        let asked = try Some (Scanf.sscanf range "bytes=%d-%d" (fun a b -> (a, b))) with _ -> None in
        let all = String.length args_file in
        let (first, last) = Option.value asked ~default:(0, all - 1) in
        let part = String.sub args_file first (last - first + 1) in
        let headers = [("etag", etag); ("content-length", string_of_int (String.length part))]
                      @ (if asked = None then []
                         else [("content-range", Printf.sprintf "bytes %d-%d/%d" first last all)]) in
        let status = if asked = None then 200 else 206 in
        match !cut with
        | Some n ->
          cut := None;
          reply ~status ~headers ~broken:"connection reset by the peer" (media_of s) [String.sub part 0 n]
        | None -> reply ~status ~headers (media_of s) [part]
      end);
  let cl = make_client (jo [("base", Str "http://api.test"); ("auth", Testutil.auth_off ()); ("params", jo params);
                            ("system", jo [("fetch", scripted)]);
                            ("feature", jo (("binary", jo (("active", Bool true) :: opts)) :: feature))]) in
  match Sdk_client.entity cl s.s_entity Noval with
  | Some ent ->
    ent.e_match_set mtch;
    (ent, ent.e_binary (if s.s_slot = "" then None else Some s.s_slot))
  | None -> raise (Check ("no entity " ^ s.s_entity))

(* None where another endpoint of the operation serves the slot too. *)
let argument_cases (s : slot) : (string * (unit -> unit)) list =
  let args = slot_args s.s_point in
  let points = points_of s.s_entity s.s_op in
  let out = ref [] in
  let label = s.s_entity ^ "." ^ s.s_op ^ ":" ^ (if s.s_slot = "" then "(unnamed)" else s.s_slot) ^ ": " in
  let add name run = out := !out @ [(label ^ name, run)] in
  let reads = s.s_op = "load" in
  let needed = List.filter (fun a -> a.g_needed) args in
  (* The client's params are strings and numbers. *)
  let query = List.filter (fun a -> a.g_kind = "query" && (match a.g_value with Bool _ -> false | _ -> true)) args in
  let declared = every_arg s.s_point in
  let held (given : slot_arg list) : value = jo (held_by s @ by_name given) in
  let without (gone : slot_arg list) : value =
    jo (List.filter (fun (name, _) -> not (List.exists (fun a -> a.g_name = name) gone)) (held_by s @ by_name args)) in
  let send ?ctrl (h : binary_handle) : unit =
    if reads then check_eq "the file" (h.bh_bytes ?ctrl ()) args_file
    else ignore (h.bh_put ?ctrl (Sdk_binary.bytes args_file)) in

  add "each argument the match holds is sent once, by its own name" (fun () ->
      let (_, h) = argued s (held args) in
      send h;
      if reads then begin
        ignore (h.bh_bytes ~opts:(jo [("range", jo [("start", Num 0.); ("length", Num 5.)])]) ());
        if has "stream" then begin
          let r = h.bh_stream () in
          let rec go () = match r.br_read () with Some _ -> go () | None -> () in
          go ()
        end
      end;
      let calls = if not reads then 1 else if has "stream" then 3 else 2 in
      check_carried args !defs (List.init calls (fun _ -> expected args)));

  add "an argument the match leaves out is not sent" (fun () ->
      let (_, h) = argued s (held needed) in
      send h;
      check_carried args !defs [expected needed]);

  let renamed = List.filter (fun a -> not (List.mem a.g_wire (List.map name_of declared))) args in
  if renamed <> [] then
    add "the match may hold an argument by the name it is sent under" (fun () ->
        let mtch = without renamed in
        List.iter (fun a -> setp mtch a.g_wire a.g_value) renamed;
        let (_, h) = argued s mtch in
        send h;
        check_carried args !defs [expected args]);

  add "a call leaves the match as it was, and the next one sends what it then holds" (fun () ->
      let others = changed args in
      let (ent, h) = argued s (held args) in
      send h;
      send h;
      check ("the match became " ^ jsonify (ent.e_match_get ()))
        (Sdk_binary.match_pairs (ent.e_match_get ()) = Sdk_binary.match_pairs (held args));
      ent.e_match_set (held others);
      send h;
      check_carried args !defs [expected args; expected args; expected others]);

  (match List.find_opt (fun a -> a.g_kind = "header") args with
   | None -> ()
   | Some header ->
     add "a header the call passes itself is sent instead" (fun () ->
         let (_, h) = argued s (held args) in
         send ~ctrl:(jo [("headers", jo [(header.g_wire, Str "own")])]) h;
         check_carried args !defs
           [expected (List.map (fun a -> if same_arg a header then { a with g_value = Str "own" } else a) args)]));

  if query <> [] then
    add "the match comes before the client's params, which give what it lacks" (fun () ->
        let (ent, h) = argued ~params:(by_name (changed query)) s (held args) in
        send h;
        ent.e_match_set (without query);
        send h;
        check_carried args !defs [expected args; expected (changed ~kinds:["query"] args)]);

  (* An operation's only endpoint is taken whatever the match lacks. *)
  (match List.rev needed with
   | lacked :: _ when s.s_slot <> "" && 1 < List.length points ->
     add "a required argument the match lacks stops the call before a request" (fun () ->
         let (_, h) = argued s (without [lacked]) in
         check_eq lacked.g_name (code (fun () -> send h)) "point_no_match";
         check_carried args !defs [])
   | _ -> ());

  (match List.find_opt (fun p -> action p = "" && getp (getp p "response") "binary" <> Bool true)
           (points_of s.s_entity "load") with
   | None -> ()
   | Some load ->
     let shared = List.filter (fun a -> not (List.mem a.g_name (exist_of load))
                                        && List.mem a.g_name (named (ja (args_of load a.g_kind)))) args in
     if shared <> [] then
       add "the entity's own load takes them from its call alone" (fun () ->
           let (ent, _) = argued ~record:true s (held args) in
           ignore (ent.e_load (jo (params load)) Noval);
           ignore (ent.e_load (jo (params load @ by_name shared)) Noval);
           check_carried shared !defs [[]; expected shared]));

  (* What every call gives, each a value of its type where that is a plain one. *)
  let given = List.filter (fun arg -> List.mem_assoc (name_of arg) (held_by s)) declared in
  if List.for_all (fun arg -> plain_value arg 0 <> None) given && getp (getp (Sdk_config.make_config ()) "feature") "validate" <> Noval then
    add "validate passes what the match holds, strict or not" (fun () ->
        List.iter (fun strict ->
            let plain = List.filter_map (fun arg -> Option.map (fun v -> (name_of arg, v)) (plain_value arg 0)) given in
            let mtch = jo (held_by s @ plain @ by_name args) in
            let on = jo [("active", Bool true); ("strict", Bool strict)] in
            let (_, h) = argued ~feature:[("validate", on)] s mtch in
            send h;
            check_carried args !defs [expected args]) [false; true]);

  if reads && has "fs" && has "resume" then
    add "a save that is resumed sends them on each request, from a kept token too" (fun () ->
        let file = Filename.concat (tmpdir ()) "args.bin" in
        let (_, h) = argued ~cut:400 s (held args) in
        ignore (h.bh_save file);
        check_eq "the resumed file" (read_file file) args_file;
        check_carried args !defs [expected args; expected args];
        Sys.remove file;
        let (_, h) = argued ~opts:[("attempts", Num 1.)] ~cut:400 s (held args) in
        let e = refused (fun () -> h.bh_save ~opts:(jo [("keepPartial", Bool true)]) file) in
        let token = match e.err_resume with
          | Some t -> t
          | None -> raise (Check ("no token on the error: " ^ e.err_msg)) in
        let (_, h) = argued s (held args) in
        ignore (h.bh_save_resume file token);
        check_eq "the file from its token" (read_file file) args_file;
        check_carried args !defs [expected args]);

  if args = [] || List.length (List.filter (fun p -> action p = s.s_slot) points) <> 1 then [] else !out

(* ---- resume: a broken save() asked again, and its token ---- *)

(* The listener is a scripted system.fetch, since this SDK ships no
 * transport: each request is one call, which records what it was asked
 * (range, if-range) and answers what a listener would, its body a reader
 * that fails after a case's cut. It answers one call at a time and reads the
 * plan as the call arrives, so no late answer can take another case's cut. *)
(* unsized: a 200 declares no length; short_range: a 206's range and body
 * end that many bytes early; star_short: once, a 206 of total * whose body
 * is that many bytes short. *)
type plan = { mutable cuts : int list; mutable version : int; mutable weak : bool;
              mutable norange : bool; mutable lie : bool; mutable retag_after : int option;
              mutable unsized : bool; mutable short_range : int; mutable star_short : int option;
              mutable nodigest : bool }

let plan = { cuts = []; version = 1; weak = false; norange = false; lie = false; retag_after = None;
             unsized = false; short_range = 0; star_short = None; nodigest = false }
let gets : (string * string) list list ref = ref []
let resume_media = ref "application/octet-stream"

let version v = String.init size (fun i -> Char.chr ((i * 7 + v * 31) land 255))
let tag v = (if plan.weak then "W/" else "") ^ "\"r" ^ string_of_int v ^ "\""
let sha_field alg body = alg ^ "=:" ^ base64_encode (Sdk_sha2.digest alg body) ^ ":"

let pieces (s : string) : string list =
  let n = String.length s in
  List.init ((n + 16383) / 16384) (fun i -> String.sub s (i * 16384) (min 16384 (n - i * 16384)))

let resume_fetch = Func (fun _ args _ _ ->
    let def = getelem args (Num 1.) in
    let headers = getp def "headers" in
    let hs = List.map (fun k -> (String.lowercase_ascii k, match getp headers k with Str v -> v | v -> js_string v))
        (keysof headers) in
    gets := !gets @ [hs];
    (match plan.retag_after with Some n when n < List.length !gets -> plan.version <- 2 | _ -> ());
    let cut = match plan.cuts with c :: rest -> plan.cuts <- rest; Some c | [] -> None in
    let body = version plan.version in
    let hv k = Option.value (List.assoc_opt k hs) ~default:"" in
    let range = hv "range" in
    let asked =
      if String.length range > 6 && String.sub range 0 6 = "bytes=" then
        match String.split_on_char '-' (String.sub range 6 (String.length range - 6)) with
        | [a; b] when a <> "" -> Some (int_of_string a, if b = "" then size - 1 else int_of_string b)
        | _ -> None
      else None in
    let honour = asked <> None && not plan.norange && (hv "if-range" = "" || hv "if-range" = tag plan.version) in
    let (status, part, extra, star) = match asked with
      | Some (a, b) when honour || plan.lie ->
        let b = b - plan.short_range in
        let part = String.sub body a (b - a + 1) in
        (match plan.star_short with
         | Some n ->
           plan.star_short <- None;
           (206, String.sub part 0 (String.length part - n),
            [("content-range", Printf.sprintf "bytes %d-%d/*" a b)], true)
         | None -> (206, part, [("content-range", Printf.sprintf "bytes %d-%d/%d" a b size)], false))
      | _ -> (200, body, [], false) in
    let length = if star || (plan.unsized && status = 200) then []
      else [("content-length", string_of_int (String.length part))] in
    let digest = if plan.nodigest then [] else [("repr-digest", sha_field "sha-256" body)] in
    let h = [("content-type", !resume_media); ("etag", tag plan.version); ("accept-ranges", "bytes")]
            @ digest @ length @ extra in
    match cut with
    | Some c -> reply ~status ~headers:h ~broken:"connection reset by the peer" ""
                  (pieces (String.sub part 0 (min c (String.length part))))
    | None -> reply ~status ~headers:h "" (pieces part))

let rclient ?(opts = []) () : sdk_client =
  make_client (jo [("base", Str "http://listener.test"); ("auth", Testutil.auth_off ()); ("system", jo [("fetch", resume_fetch)]);
                       ("feature", jo [("binary", jo (("active", Bool true) :: opts))])])

let partials dir =
  List.filter (fun f -> String.length f > 5 && String.sub f (String.length f - 5) 5 = ".part") (listing dir)

let progress_into (seen : value list ref) =
  jo [("progress", Func (fun _ v _ _ -> seen := !seen @ [v]; Noval))]

let last_progress (seen : value list ref) =
  match List.rev !seen with p :: _ -> p | [] -> raise (Check "no progress was reported")

let get_header n k = match List.nth_opt !gets n with
  | Some hs -> Option.value (List.assoc_opt k hs) ~default:""
  | None -> raise (Check ("no request " ^ string_of_int n))

let token_of h = match h.bh_token () with Some t -> t | None -> raise (Check "no token was kept")

let resume_cases (r : slot) =
  resume_media := media_of r;
  let out = ref [] in
  let add name run = out := !out @ [(name, run)] in
  let save_in dir = Filename.concat dir "r.bin" in
  if has "fs" && has "resume" then begin
    add "a cut body is asked again from where it stopped, If-Range on its validator" (fun () ->
        plan.cuts <- [1000];
        let (_, h) = handle (rclient ()) r in
        let file = save_in (tmpdir ()) in
        let seen = ref [] in
        ignore (h.bh_save ~ctrl:(progress_into seen) file);
        check "v1" (read_file file = version 1);
        check_eq "requests" (string_of_int (List.length !gets)) "2";
        check_eq "range" (get_header 1 "range") ("bytes=1000-" ^ string_of_int (size - 1));
        check_eq "if-range" (get_header 1 "if-range") "\"r1\"";
        let last = last_progress seen in
        check "count" (getp last "count" = Num (float_of_int size));
        check "attempt" (getp last "attempt" = Num 2.);
        check "restarted" (getp last "restarted" = Bool false);
        check "no partial" (partials (Filename.dirname file) = []));

    add "three cuts at different offsets still make one whole file" (fun () ->
        plan.cuts <- [500; 20000; 9000];
        let (_, h) = handle (rclient ()) r in
        let file = save_in (tmpdir ()) in
        ignore (h.bh_save file);
        check "v1" (read_file file = version 1);
        check_eq "requests" (string_of_int (List.length !gets)) "4";
        check "ranges" (List.map (fun n -> get_header n "range") [1; 2; 3]
                        = ["bytes=500-69999"; "bytes=20500-69999"; "bytes=29500-69999"]));

    add "a server that ignores the range restarts the file from zero, and says so" (fun () ->
        plan.cuts <- [4000];
        plan.norange <- true;
        let (_, h) = handle (rclient ()) r in
        let file = save_in (tmpdir ()) in
        let seen = ref [] in
        ignore (h.bh_save ~ctrl:(progress_into seen) file);
        check "v1, not doubled" (read_file file = version 1);
        check "restarted" (getp (last_progress seen) "restarted" = Bool true));

    add "a file that changes between attempts is never joined: it restarts whole" (fun () ->
        plan.cuts <- [30000];
        plan.retag_after <- Some 1;
        let (_, h) = handle (rclient ()) r in
        let file = save_in (tmpdir ()) in
        ignore (h.bh_save file);
        check "v2" (read_file file = version 2);
        check_eq "if-range" (get_header 1 "if-range") "\"r1\"");

    add "with restart: false a changed file fails binary_changed, and leaves nothing" (fun () ->
        plan.cuts <- [30000];
        plan.retag_after <- Some 1;
        let (_, h) = handle (rclient ~opts:[("restart", Bool false)] ()) r in
        let dir = tmpdir () in
        check_eq "code" (code (fun () -> h.bh_save (save_in dir))) "binary_changed";
        check "empty" (listing dir = []));

    add "a server that answers a resume with another version is refused" (fun () ->
        plan.cuts <- [30000];
        plan.retag_after <- Some 1;
        plan.lie <- true;
        let (_, h) = handle (rclient ()) r in
        let dir = tmpdir () in
        check_eq "code" (code (fun () -> h.bh_save (save_in dir))) "binary_truncated";
        check "empty" (listing dir = []));

    add "a cut body of no declared length takes its length from the resume" (fun () ->
        plan.cuts <- [1000];
        plan.unsized <- true;
        let (_, h) = handle (rclient ()) r in
        let file = save_in (tmpdir ()) in
        let seen = ref [] in
        ignore (h.bh_save ~ctrl:(progress_into seen) file);
        check "v1" (read_file file = version 1);
        check_eq "range" (get_header 1 "range") "bytes=1000-";
        check "total" (getp (last_progress seen) "total" = Num (float_of_int size)));

    add "a resume of no declared length that stops short of the file is refused" (fun () ->
        plan.cuts <- [1000];
        plan.unsized <- true;
        plan.short_range <- 100;
        plan.nodigest <- true;
        let (_, h) = handle (rclient ()) r in
        let dir = tmpdir () in
        check_eq "code" (code (fun () -> h.bh_save (save_in dir))) "binary_truncated";
        check "empty" (listing dir = []));

    add "a resume of unknown total is held to its own range, and asked again" (fun () ->
        plan.cuts <- [1000];
        plan.unsized <- true;
        plan.star_short <- Some 2000;
        plan.nodigest <- true;
        let (_, h) = handle (rclient ()) r in
        let file = save_in (tmpdir ()) in
        ignore (h.bh_save file);
        check "v1" (read_file file = version 1);
        check_eq "requests" (string_of_int (List.length !gets)) "3";
        check "ranges" (List.map (fun n -> get_header n "range") [1; 2]
                        = ["bytes=1000-"; Printf.sprintf "bytes=%d-%d" (size - 2000) (size - 1)]));

    add "a weak validator means no resume: one request, and the failure is final" (fun () ->
        plan.cuts <- [1000];
        plan.weak <- true;
        let (_, h) = handle (rclient ()) r in
        let dir = tmpdir () in
        ignore (refused (fun () -> h.bh_save ~opts:(jo [("keepPartial", Bool true)]) (save_in dir)));
        check_eq "requests" (string_of_int (List.length !gets)) "1";
        check "empty" (listing dir = []);
        check "no token" (h.bh_token () = None));

    add "the attempts option bounds the loop" (fun () ->
        plan.cuts <- [100; 100; 100; 100];
        let (_, h) = handle (rclient ~opts:[("attempts", Num 3.)] ()) r in
        let dir = tmpdir () in
        ignore (refused (fun () -> h.bh_save (save_in dir)));
        check_eq "requests" (string_of_int (List.length !gets)) "3";
        check "empty" (listing dir = []));

    if has "digest" then
      add "the digest is verified over the whole resumed file" (fun () ->
          plan.cuts <- [33333];
          let (_, h) = handle (rclient ()) r in
          ignore (h.bh_save (save_in (tmpdir ())));
          let i = info_of h in
          check "verified" (i.ti_digest = Some ("sha-256", true) && i.ti_digest_reason = None));

    add "a kept partial resumes in another client from its token" (fun () ->
        plan.cuts <- [5000];
        let dir = tmpdir () in
        let file = save_in dir in
        let (_, first) = handle (rclient ~opts:[("attempts", Num 1.)] ()) r in
        ignore (refused (fun () -> first.bh_save ~opts:(jo [("keepPartial", Bool true)]) file));
        let token = token_of first in
        check "offset" (token.tk_offset = 5000);
        check "size" (token.tk_size = size);
        check_eq "etag" token.tk_etag "\"r1\"";
        check "the token names no path" (not (contains (Sdk_binary.token_json token) dir));
        check "one partial" (List.length (partials dir) = 1);
        let (_, other) = handle (rclient ()) r in
        List.iter (fun (name, bad) ->
            check_eq name (code (fun () -> other.bh_save_resume file bad)) "binary_resume_invalid")
          [("another slot", { token with tk_slot = "other" }); ("another offset", { token with tk_offset = 4000 });
           ("a weak etag", { token with tk_etag = "W/\"r1\"" }); ("a path", { token with tk_part = "../x.part" })];
        check_eq "no request" (string_of_int (List.length !gets)) "1";
        ignore (other.bh_save_resume file token);
        check "v1" (read_file file = version 1);
        check_eq "range" (get_header 1 "range") "bytes=5000-69999";
        check_eq "if-range" (get_header 1 "if-range") "\"r1\"";
        check "no partial" (partials dir = []));

    add "a token read back from its JSON form resumes as the record does" (fun () ->
        plan.cuts <- [5000];
        let dir = tmpdir () in
        let file = save_in dir in
        let (_, first) = handle (rclient ~opts:[("attempts", Num 1.)] ()) r in
        ignore (refused (fun () -> first.bh_save ~opts:(jo [("keepPartial", Bool true)]) file));
        let text = Sdk_binary.token_json (token_of first) in
        check "the same record" (Sdk_binary.token_of_json text = token_of first);
        check_eq "not a token" (code (fun () -> Sdk_binary.token_of_json "{\"binary$\":\"other\"}")) "binary_resume_invalid";
        check_eq "does not fit" (code (fun () -> Sdk_binary.token_of_json
                                         "{\"binary$\":\"resume\",\"offset\":1e300,\"size\":1e301}")) "binary_resume_invalid";
        let (_, other) = handle (rclient ()) r in
        ignore (other.bh_save ~opts:(jo [("resume", Sdk_json.json_read text)]) file);
        check "v1" (read_file file = version 1);
        check "no partial" (partials dir = []));

    if has "stream" then
      add "stream() is not resumed: a cut stream fails once" (fun () ->
          plan.cuts <- [1000];
          let (_, h) = handle (rclient ()) r in
          let rd = h.bh_stream () in
          ignore (refused (fun () -> let rec go () = match rd.br_read () with Some _ -> go () | None -> () in go ()));
          check_eq "requests" (string_of_int (List.length !gets)) "1")
  end
  else if has "fs" then
    add "without the resume plugin a cut save fails once, and a token is refused" (fun () ->
        plan.cuts <- [1000];
        let (_, h) = handle (rclient ()) r in
        let dir = tmpdir () in
        ignore (refused (fun () -> h.bh_save ~opts:(jo [("keepPartial", Bool true)]) (save_in dir)));
        check_eq "requests" (string_of_int (List.length !gets)) "1";
        check "empty" (listing dir = []);
        let e = refused (fun () -> h.bh_save ~opts:(jo [("resume", jo [("binary$", Str "resume")])]) (save_in dir)) in
        check_eq "code" e.err_code "binary_feature_inactive";
        check ("names the plugin: " ^ e.err_msg) (contains e.err_msg "resume plugin"));

  (* The same loop against the store and its simulated faults: no listener. *)
  if has "fs" && has "resume" then begin
    let seed = version 3 in
    let offline ?(opts = []) net =
      let key = if r.s_slot = "" then "$body" else r.s_slot in
      test_client
        (jo [("entity", jo [(r.s_entity, jo [("p1", jo (params r.s_point))])]);
             (* Text, not an array of bytes: the options merge walks an array
                element by element. *)
             ("binary", jo [(r.s_entity, jo [("p1", jo [(key, jo [("data", Str seed);
                                                                   ("type", Str (media_of r))])])])]);
             ("net", net)])
        (jo [("feature", jo [("binary", jo (("active", Bool true) :: opts))])]) in
    add "offline: a cut in the store's answer is resumed to the whole file" (fun () ->
        let (_, h) = handle (offline (jo [("body", jo [("cut", jo [("after", Num 12345.); ("times", Num 2.)])])])) r in
        let file = save_in (tmpdir ()) in
        ignore (h.bh_save file);
        check "the seed" (read_file file = seed);
        if has "digest" then check "verified" ((info_of h).ti_digest = Some ("sha-256", true)));
    if has "digest" then
      add "offline: a corrupt byte fails the digest, and nothing is kept" (fun () ->
          let (_, h) = handle (offline (jo [("body", jo [("corrupt", jo [("at", Num 777.)])])])) r in
          let dir = tmpdir () in
          check_eq "code" (code (fun () -> h.bh_save ~opts:(jo [("keepPartial", Bool true)]) (save_in dir)))
            "binary_digest_mismatch";
          check "empty" (listing dir = []));
    add "offline: a stall shorter than the idle limit is waited through" (fun () ->
        let slept = ref [] in
        let sleep = Func (fun _ v _ _ -> (match v with Num n -> slept := !slept @ [n] | _ -> ()); Noval) in
        let (_, h) = handle (offline (jo [("sleep", sleep);
                                          ("body", jo [("stall", jo [("after", Num 100.); ("ms", Num 5.)])])])) r in
        let file = save_in (tmpdir ()) in
        ignore (h.bh_save file);
        check "the seed" (read_file file = seed);
        check "slept" (!slept = [5.]))
  end;
  List.map (fun (name, run) -> (name, fun () ->
      plan.cuts <- []; plan.version <- 1; plan.weak <- false; plan.norange <- false; plan.lie <- false;
      plan.retag_after <- None; plan.unsized <- false; plan.short_range <- 0; plan.star_short <- None;
      plan.nodigest <- false; gets := [];
      run ())) !out

(* ---- resume, hardened: a token takes only its continuation, and each
   continuation is checked as a first answer is ---- *)

let rsize = 20000
let full = String.init rsize (fun i -> Char.chr ((i * 11 + 17) land 255))

let resume_hardening_cases (r : slot) =
  let out = ref [] in
  let add name run = out := !out @ [(name, run)] in
  let media = media_of r in
  let typed extra = ("content-type", media) :: extra in
  let scripted_by f = calls := 0; defs := []; script := f in
  let cut ?(headers = []) at =
    reply ~headers:(typed ([("etag", "\"k1\""); ("content-length", string_of_int rsize)] @ headers))
      ~broken:"connection reset by the peer" "" (pieces (String.sub full 0 at)) in
  (* A 206 for the rest of the file from `first`, each header overridable,
     or left out when given as None. *)
  let rest ?(over = []) ?body first =
    let base = typed [("etag", "\"k1\""); ("content-range", Printf.sprintf "bytes %d-%d/%d" first (rsize - 1) rsize);
                      ("content-length", string_of_int (rsize - first))] in
    let headers = List.fold_left (fun acc (k, v) ->
        let acc = List.remove_assoc k acc in
        match v with Some v -> acc @ [(k, v)] | None -> acc) base over in
    reply ~status:206 ~headers "" (pieces (match body with Some b -> b | None ->
        String.sub full first (rsize - first))) in
  let whole headers = reply ~headers:(typed headers) "" (pieces full) in
  let has_range def = not (is_nullish (getp (getp def "headers") "range")) in
  (* A save broken at 5000 bytes that kept its partial. *)
  let kept () =
    let dir = tmpdir () in
    let file = Filename.concat dir "k.bin" in
    scripted_by (fun _ _ _ -> cut 5000);
    let (_, h) = handle (sclient ~opts:[("attempts", Num 1.)] ()) r in
    let err = refused (fun () -> h.bh_save ~opts:(jo [("keepPartial", Bool true)]) file) in
    let token = token_of h in
    let part = Filename.concat dir token.tk_part in
    (dir, file, err, token, part) in
  let resume_with ?(opts = []) ?ctrl file token =
    let (_, h) = handle (sclient ~opts ()) r in
    (h, fun () -> h.bh_save_resume ?ctrl file token) in
  if has "fs" && has "resume" then begin
    add "H24: a token resume takes a 206 only as its continuation; the partial is left as it was" (fun () ->
        let (dir, file, err, token, part) = kept () in
        check_eq "kept" err.err_code "binary_truncated";
        let before = read_file part in
        List.iter (fun (name, answer) ->
            scripted_by (fun _ _ _ -> answer ());
            let (_, go) = resume_with file token in
            check_eq name (code go) "binary_resume_invalid";
            check (name ^ ": the partial") (read_file part = before);
            check (name ^ ": no destination") (not (Sys.file_exists file)))
          [("no etag", fun () -> rest ~over:[("etag", None)] 5000);
           ("a weak etag", fun () -> rest ~over:[("etag", Some "W/\"k1\"")] 5000);
           ("another etag", fun () -> rest ~over:[("etag", Some "\"k2\"")] 5000);
           ("another first byte", fun () -> rest 4000);
           ("another total", fun () -> rest ~over:[("content-range", Some "bytes 5000-19999/30000")] 5000);
           ("no total", fun () -> rest ~over:[("content-range", Some "bytes 5000-19999/*")] 5000)];
        scripted_by (fun _ _ _ -> whole [("etag", "\"k2\""); ("content-length", string_of_int rsize)]);
        let (_, go) = resume_with ~opts:[("restart", Bool false)] file token in
        check_eq "restart: false" (code go) "binary_changed";
        check "the partial, again" (read_file part = before);
        scripted_by (fun _ _ _ -> rest 5000);
        let (_, go) = resume_with file { token with tk_match = token.tk_match @ [("other", "p2")] } in
        check_eq "another record" (code go) "binary_resume_invalid";
        check "no request" (!calls = 0);
        scripted_by (fun _ _ _ -> rest ~over:[("content-digest", Some (sha_field "sha-256" (String.sub full 5000 (rsize - 5000))))] 5000);
        let (h, go) = resume_with file token in
        ignore (go ());
        check "saved" (read_file file = full);
        check "a digest of the part verified the file"
          (match (info_of h).ti_digest with Some (_, true) -> false | _ -> true);
        check "no partial" (partials dir = []));

    add "H24: a continuation that sends more than it declared, or starts elsewhere, is final" (fun () ->
        let (_, file, _, token, _) = kept () in
        scripted_by (fun _ _ _ -> rest ~body:(String.sub full 5000 (rsize - 5000) ^ String.make 100 '\000') 5000);
        let (_, go) = resume_with file token in
        check_eq "more" (code go) "binary_truncated";
        check "one request" (!calls = 1);
        check "no destination" (not (Sys.file_exists file));
        let dir = tmpdir () in
        scripted_by (fun n _ _ -> if n = 1 then cut 5000 else rest 6000);
        let (_, h) = handle (sclient ()) r in
        check_eq "elsewhere" (code (fun () -> h.bh_save (Filename.concat dir "g.bin"))) "binary_truncated";
        check "two requests" (!calls = 2);
        check "empty" (listing dir = []));

    add "H40: a continuation is checked as the first answer is: its media type and its coding" (fun () ->
        List.iter (fun (name, over) ->
            let dir = tmpdir () in
            let file = Filename.concat dir "g.bin" in
            scripted_by (fun n _ _ -> if n = 1 then cut 5000 else rest ~over 5000);
            let (_, h) = handle (sclient ()) r in
            let e = refused (fun () -> h.bh_save ~opts:(jo [("keepPartial", Bool true)]) file) in
            check_eq name e.err_code "binary_type_unexpected";
            check (name ^ ": two requests") (!calls = 2);
            check (name ^ ": no destination") (not (Sys.file_exists file));
            (match e.err_resume with
             | Some t -> check (name ^ ": the continuation was written")
                           (read_file (Filename.concat dir t.tk_part) = String.sub full 0 5000)
             | None -> raise (Check (name ^ ": no token on the error")));
            let bare = tmpdir () in
            scripted_by (fun n _ _ -> if n = 1 then cut 5000 else rest ~over 5000);
            let (_, h) = handle (sclient ()) r in
            check_eq name (code (fun () -> h.bh_save (Filename.concat bare "g.bin"))) "binary_type_unexpected";
            check (name ^ ": empty") (listing bare = []);
            let (_, file, _, token, part) = kept () in
            let before = read_file part in
            scripted_by (fun _ _ _ -> rest ~over 5000);
            let (_, go) = resume_with file token in
            check_eq name (code go) "binary_type_unexpected";
            check (name ^ ": the partial") (read_file part = before);
            check (name ^ ": no destination, again") (not (Sys.file_exists file)))
          [("another media type", [("content-type", Some "text/html")]);
           ("a coded answer", [("content-encoding", Some "gzip")])]);

    if has "digest" then
      add "H41: a digest on a resumed download is verified, or it does not count" (fun () ->
          let tail = String.sub full 5000 (rsize - 5000) in
          let wrong = sha_field "sha-256" "another file" in
          let resumed ?(opts = []) over =
            let (_, file, _, token, part) = kept () in
            let before = read_file part in
            scripted_by (fun _ _ _ -> rest ~over 5000);
            let (h, go) = resume_with ~opts file token in
            let err = match go () with _ -> None | exception Sdk_error_exc e -> Some e.err_code in
            (file, part, before, h, err) in
          let (file, _, _, _, err) = resumed [("content-digest", Some wrong)] in
          check "a wrong digest of the part passed" (err = Some "binary_digest_mismatch");
          check "no destination" (not (Sys.file_exists file));
          let (file, part, before, _, err) =
            resumed ~opts:[("digest", jo [("required", Bool true)])] [("content-digest", Some (sha_field "sha-256" tail))] in
          check "a digest of the part stood for the file" (err = Some "binary_digest_required");
          check "no destination, required" (not (Sys.file_exists file));
          check "the partial, required" (read_file part = before);
          let (_, _, _, h, err) = resumed [("content-digest", Some (sha_field "sha-256" tail))] in
          check "the part's digest" (err = None);
          check "a digest of the part verified the file"
            (match (info_of h).ti_digest with Some (_, true) -> false | _ -> true);
          List.iter (fun alg ->
              let (file, _, _, h, err) = resumed ~opts:[("digest", jo [("required", Bool true)])] [("repr-digest", Some (sha_field alg full))] in
              check (alg ^ " saved") (err = None);
              check (alg ^ " whole") (read_file file = full);
              let i = info_of h in
              check (alg ^ " verified") (i.ti_digest = Some (alg, true) && i.ti_digest_reason = None))
            ["sha-256"; "sha-512"];
          let (file, _, _, _, err) = resumed [("repr-digest", Some wrong)] in
          check "a wrong digest of the file" (err = Some "binary_digest_mismatch");
          check "no destination, wrong" (not (Sys.file_exists file));
          let dir = tmpdir () in
          scripted_by (fun n _ _ -> if n = 1 then cut 5000 else rest ~over:[("content-digest", Some wrong)] 5000);
          let (_, h) = handle (sclient ()) r in
          check_eq "a continuation's wrong digest passed" (code (fun () -> h.bh_save (Filename.concat dir "g.bin")))
            "binary_digest_mismatch";
          check "empty" (listing dir = []);
          scripted_by (fun n _ _ -> if n = 1 then cut ~headers:[("repr-digest", sha_field "sha-256" full)] 5000
                        else rest ~over:[("content-digest", Some (sha_field "sha-256" tail))] 5000);
          let (_, h) = handle (sclient ()) r in
          ignore (h.bh_save (Filename.concat dir "g.bin"));
          check "whole" (read_file (Filename.concat dir "g.bin") = full);
          check "verified" ((info_of h).ti_digest = Some ("sha-256", true)));

    add "H25: a kept partial that is a link, has another name, or other content is refused" (fun () ->
        let (dir, file, _, token, part) = kept () in
        check "the token binds its content" (String.length token.tk_sha256 = 44);
        let before = read_file part in
        let victim = Filename.concat (tmpdir ()) "victim.bin" in
        let resume ?(file = file) ?(token = token) () =
          scripted_by (fun _ _ _ -> rest 5000);
          let (_, go) = resume_with file token in
          let c = code go in
          check "no request" (!calls = 0);
          c in
        write_file victim before;
        Unix.rename part (part ^ ".away");
        (match Unix.symlink victim part with
         | () ->
           check_eq "a link" (resume ()) "binary_resume_invalid";
           check "the victim" (read_file victim = before);
           Unix.unlink part
         | exception _ -> print_endline "skip H25 link: the file system makes no symbolic link");
        Unix.rename (part ^ ".away") part;
        (match Unix.link part (victim ^ ".hard") with
         | () ->
           check_eq "a second link" (resume ()) "binary_resume_invalid";
           Unix.unlink (victim ^ ".hard")
         | exception _ -> print_endline "skip H25 hard link: the file system makes no hard link");
        let other = Bytes.of_string before in
        Bytes.set other 100 (Char.chr (Char.code (Bytes.get other 100) lxor 0xff));
        write_file part (Bytes.to_string other);
        check_eq "other content" (resume ()) "binary_resume_invalid";
        check "unchanged" (read_file part = Bytes.to_string other);
        write_file part before;
        check_eq "another destination" (resume ~file:(Filename.concat dir "z.bin") ()) "binary_resume_invalid";
        check_eq "a destination it prefixes" (resume ~file:(Filename.concat dir "k") ()) "binary_resume_invalid";
        check_eq "no hash" (resume ~token:{ token with tk_sha256 = "" } ()) "binary_resume_invalid";
        check "the partial" (read_file part = before);
        check "no destination" (not (Sys.file_exists file)));

    add "H25: a partial swapped for a link while it is written is never moved into place" (fun () ->
        let (_, file, _, token, part) = kept () in
        let victim = Filename.concat (tmpdir ()) "victim.bin" in
        write_file victim "VICTIM";
        let probe = victim ^ ".probe" in
        match Unix.symlink victim probe with
        | exception _ -> print_endline "skip H25 swap: the file system makes no symbolic link"
        | () ->
          Unix.unlink probe;
          let swapped = ref false in
          let ctrl = jo [("progress", Func (fun _ _ _ _ ->
              if not !swapped then begin
                swapped := true;
                Unix.rename part (part ^ ".away");
                Unix.symlink victim part
              end;
              Noval))] in
          scripted_by (fun _ _ _ -> rest 5000);
          let (_, go) = resume_with ~ctrl file token in
          let e = refused go in
          check "swapped" !swapped;
          check_eq "code" e.err_code "binary_resume_invalid";
          check "the victim" (read_file victim = "VICTIM");
          check "no destination" (not (Sys.file_exists file)));

    add "H26: a failed save's token is on its error, and a later save of the slot keeps it" (fun () ->
        let dir = tmpdir () in
        scripted_by (fun n _ def -> if n = 1 then cut 7000 else if has_range def then rest 7000
                      else whole [("etag", "\"k1\"")]);
        let (_, h) = handle (sclient ~opts:[("attempts", Num 1.)] ()) r in
        let e = refused (fun () -> h.bh_save ~opts:(jo [("keepPartial", Bool true)]) (Filename.concat dir "a.bin")) in
        let token = match e.err_resume with Some t -> t | None -> raise (Check "no token on the error") in
        check "offset" (token.tk_offset = 7000);
        check "the error names no path" (not (contains (shown e ^ Sdk_binary.token_json token) dir));
        let raw = match h.bh_token () with Some t -> t | None -> raise (Check "no token kept") in
        (* The error masks a credential that the token's match holds. *)
        check "token()" ({ token with tk_match = raw.tk_match } = raw);
        ignore (h.bh_save (Filename.concat dir "b.bin"));
        check "kept by another save" (h.bh_token () = Some raw);
        ignore (h.bh_save_resume (Filename.concat dir "a.bin") token);
        check "whole" (read_file (Filename.concat dir "a.bin") = full);
        check "cleared" (h.bh_token () = None);
        check "listing" (listing dir = ["a.bin"; "b.bin"]));

    add "a link that a token's match holds is masked on the error, and the token still resumes" (fun () ->
        let file = Filename.concat (tmpdir ()) "a.bin" in
        scripted_by (fun n _ _ -> if n = 1 then cut 7000 else rest 7000);
        let cl = sclient ~opts:[("attempts", Num 1.)] () in
        let root = match cl.cl_rootctx with Some root -> root | None -> raise (Check "a client without a context") in
        let placed map key v = jo (items_pairs map @ [(key, v)]) in
        let entities = getp root.c_config "entity" in
        root.c_config <- placed root.c_config "entity"
            (placed entities r.s_entity (placed (getp entities r.s_entity) "links" (ja [Str "at"])));
        let (ent, h) = handle cl r in
        let matched = placed (ent.e_match_get ()) "at" (Str "https://files.test/a?sig=1") in
        ent.e_data_set matched;
        ent.e_match_set matched;
        let e = refused (fun () -> h.bh_save ~opts:(jo [("keepPartial", Bool true)]) file) in
        let token = match e.err_resume with Some t -> t | None -> raise (Check "no token on the error") in
        check_eq "the link in the token's match"
          (Option.value (List.assoc_opt "at" token.tk_match) ~default:"") "[redacted]";
        ignore (h.bh_save_resume file token);
        check "whole" (read_file file = full));

    (* The fs plugin's file calls faulted for one save through its seam, the
       platform's put back however it ends. *)
    let faulted ?write ?truncate f =
      Sdk_binary.file_write := write;
      Sdk_binary.file_truncate := truncate;
      Fun.protect ~finally:(fun () -> Sdk_binary.file_write := None; Sdk_binary.file_truncate := None) f in
    (* A disk that fills: the first write passes, the second writes half of
       what it is given, and every one after fails. *)
    let filling () =
      let writes = ref 0 in
      fun platform s at len ->
        incr writes;
        if 2 < !writes then raise (Unix.Unix_error (Unix.ENOSPC, "write", ""));
        platform s at (if 2 = !writes then len / 2 else len) in
    let stuck asked = fun _ _ -> incr asked; raise (Unix.Unix_error (Unix.EIO, "ftruncate", "")) in
    (* The whole file, with a strong validator, a quarter at a time. *)
    let quarters () =
      reply ~headers:(typed [("etag", "\"k1\""); ("content-length", string_of_int rsize)]) ""
        (List.init 4 (fun i -> String.sub full (i * (rsize / 4)) (rsize / 4))) in
    let keep = jo [("keepPartial", Bool true)] in

    add "H44: a write that fails partway through a chunk keeps the partial its token resumes" (fun () ->
        let dir = tmpdir () in
        let file = Filename.concat dir "w.bin" in
        scripted_by (fun _ _ _ -> quarters ());
        let (_, h) = handle (sclient ()) r in
        let e = faulted ~write:(filling ()) (fun () -> refused (fun () -> h.bh_save ~opts:keep file)) in
        check_eq "code" e.err_code "binary_path_refused";
        check "requests" (!calls = 1);
        let token = match e.err_resume with
          | Some t when 0 < t.tk_offset -> t
          | _ -> raise (Check "the error carries no token") in
        let held = match Unix.stat (Filename.concat dir token.tk_part) with
          | st -> st.Unix.st_size
          | exception _ -> raise (Check "the token's partial is gone") in
        check (Printf.sprintf "the partial holds %d bytes, its token %d" held token.tk_offset)
          (held = token.tk_offset);
        scripted_by (fun _ _ _ -> rest token.tk_offset);
        let (_, go) = resume_with file token in
        ignore (go ());
        check "the file is not the source" (read_file file = full);
        check "a partial is left beside the destination" (partials dir = []));

    add "H44: a partial that cannot be rolled back is not kept" (fun () ->
        let dir = tmpdir () in
        let file = Filename.concat dir "w.bin" in
        scripted_by (fun _ _ _ -> quarters ());
        let (_, h) = handle (sclient ()) r in
        let asked = ref 0 in
        let e = faulted ~write:(filling ()) ~truncate:(stuck asked) (fun () ->
            refused (fun () -> h.bh_save ~opts:keep file)) in
        check_eq "code" e.err_code "binary_path_refused";
        (match e.err_resume with
         | Some t -> raise (Check ("the error carries a token from " ^ string_of_int t.tk_offset))
         | None -> ());
        check "the client holds a token for the slot" (h.bh_token () = None);
        check "a partial is left beside the destination" (partials dir = []);
        check "the destination was written" (not (Sys.file_exists file));
        check "the partial was never cut back" (0 < !asked));

    add "H44: a restart whose truncation fails lets its answer go" (fun () ->
        let dir = tmpdir () in
        let released = ref 0 in
        scripted_by (fun n _ _ ->
            if n = 1 then cut 5000
            else begin
              let res = whole [("etag", "\"k2\""); ("content-length", string_of_int rsize)] in
              setp res "cancel" (Func (fun _ _ _ _ -> incr released; Noval));
              res
            end);
        let (_, h) = handle (sclient ()) r in
        let e = faulted ~truncate:(stuck (ref 0)) (fun () ->
            refused (fun () -> h.bh_save ~opts:keep (Filename.concat dir "g.bin"))) in
        check_eq "code" e.err_code "binary_path_refused";
        check "requests" (!calls = 2);
        check (Printf.sprintf "the restart's answer was let go %d time(s)" !released) (1 = !released);
        check "a partial is left beside the destination" (partials dir = []);
        check "the client holds a token for the slot" (h.bh_token () = None));

    (* No clock is supplied, and a read blocked in the transport spends no
       processor time. *)
    add "H47: a stall that spends no processor time trips the idle limit" (fun () ->
        let dir = tmpdir () in
        scripted_by (fun _ _ _ ->
            let res = quarters () in
            let inner = getp res "stream" and pulls = ref 0 in
            setp res "stream" (Func (fun _ v _ _ ->
                incr pulls;
                if 2 = !pulls then Unix.sleepf 0.6;
                call_vfn inner v));
            res);
        let (_, h) = handle (sclient ~opts:[("idle", Num 200.); ("attempts", Num 1.)] ()) r in
        let e = refused (fun () -> h.bh_save (Filename.concat dir "s.bin")) in
        check_eq "code" e.err_code "timeout";
        check ("the idle limit's error: " ^ e.err_msg) (contains e.err_msg "idle timeout of 200ms"));

    (* Every answer the loop leaves behind is let go once: a cut one before
       the rest is asked for, a refused continuation as it fails, an aborted
       one where the signal stopped it. *)
    add "every answer the loop leaves is let go once, a broken one before the rest is asked for" (fun () ->
        let head = 5000 in
        let dir = tmpdir () in
        let problems = ref [] in
        let problem good what = if not good then problems := !problems @ [what] in
        (* Each answer a script gave, counting its releases, and the releases
           of the one before each request after the first. *)
        let given = ref [] and seen = ref [] in
        let take res =
          let n = ref 0 in
          given := !given @ [n];
          setp res "cancel" (Func (fun _ _ _ _ -> incr n; Noval));
          res in
        let at_ask () = seen := !seen @ [!(List.nth !given (List.length !given - 1))] in
        let listed l = String.concat ", " (List.map string_of_int l) in
        let released () = listed (List.map (!) !given) in
        let each n = List.length !given = n && List.for_all (fun c -> !c = 1) !given in
        let by f = given := []; seen := []; scripted_by f in
        let first ?(chunks = [String.sub full 0 head; String.sub full head (rsize - head)]) () =
          reply ~headers:(typed [("etag", "\"k1\""); ("content-length", string_of_int rsize)]) "" chunks in
        (* A body that fails where it would end. *)
        let breaking res =
          let inner = getp res "stream" in
          setp res "stream" (Func (fun _ v _ _ ->
              match call_vfn inner v with Noval -> failwith "connection reset by the peer" | c -> c));
          res in

        by (fun n _ _ ->
            if n = 1 then take (cut head)
            else begin
              at_ask ();
              if n = 2 then take (breaking (rest ~body:(String.sub full head head) head))
              else take (rest (2 * head))
            end);
        let (_, h) = handle (sclient ()) r in
        ignore (h.bh_save (Filename.concat dir "r0.bin"));
        check "the file is not the whole" (read_file (Filename.concat dir "r0.bin") = full);
        problem (!seen = [1; 1]) ("cut: released before each ask [" ^ listed !seen ^ "]");
        problem (each 3) ("cut: released " ^ released ());

        by (fun n _ _ -> take (if n = 1 then cut head else rest (head + 1)));
        let (_, h) = handle (sclient ()) r in
        check_eq "refused" (code (fun () -> h.bh_save (Filename.concat dir "r1.bin"))) "binary_truncated";
        problem (each 2) ("refused: released " ^ released ());

        let stop = ref false in
        let ctrl = jo [("signal", Func (fun _ _ _ _ -> Bool !stop));
                       ("progress", Func (fun _ _ _ _ -> stop := true; Noval))] in
        by (fun _ _ _ -> take (first ()));
        let (_, h) = handle (sclient ()) r in
        check_eq "aborted" (code (fun () -> h.bh_save ~ctrl (Filename.concat dir "r2.bin"))) "request_aborted";
        problem (each 1) ("aborted: released " ^ released ());

        (* The transfer's clock is the suite's: the second read takes 800 ms. *)
        let clock = ref 0. in
        by (fun n _ _ ->
            if n = 1 then begin
              let res = take (first ()) in
              let inner = getp res "stream" and pulls = ref 0 in
              setp res "stream" (Func (fun _ v _ _ ->
                  incr pulls;
                  if !pulls = 2 then clock := !clock +. 800.;
                  call_vfn inner v));
              res
            end
            else (at_ask (); take (rest head)));
        let now = Func (fun _ _ _ _ -> Num !clock) in
        let (_, h) = handle (sclient ~opts:[("idle", Num 200.); ("now", now)] ()) r in
        ignore (h.bh_save (Filename.concat dir "r3.bin"));
        check "the stalled file is not the whole" (read_file (Filename.concat dir "r3.bin") = full);
        problem (!seen = [1] && each 2) ("stall: at ask [" ^ listed !seen ^ "], released " ^ released ());

        by (fun n _ _ ->
            if n = 1 then take (first ~chunks:[String.sub full 0 head] ())
            else (at_ask (); take (rest head)));
        let (_, h) = handle (sclient ()) r in
        ignore (h.bh_save (Filename.concat dir "r4.bin"));
        check "the short file is not the whole" (read_file (Filename.concat dir "r4.bin") = full);
        problem (!seen = [1] && each 2) ("short: at ask [" ^ listed !seen ^ "], released " ^ released ());
        check (String.concat "; " !problems) (!problems = []))
  end;
  !out

(* A body closed early, asked again from where it stopped: around a scripted
   fetch, a connection closed early is a body read that fails. *)
let resume_transport_cases (r : slot) =
  let media = media_of r in
  let whole = String.init 200000 (fun i -> Char.chr ((i * 5 + 3) land 255)) in
  let cut = 60000 in
  if not (has "fs" && has "resume") then []
  else
    [("H23: a body closed early is asked again from where it stopped, and completes", fun () ->
         let asked = ref [] in
         script := (fun n _ def ->
             let range = match getp (getp def "headers") "range" with Str s -> s | _ -> "" in
             asked := !asked @ [range];
             let common = [("etag", "\"w1\""); ("accept-ranges", "bytes")] in
             if n = 1 then
               reply ~headers:(common @ [("content-length", "200000")]) ~broken:"connection reset by the peer"
                 media (pieces (String.sub whole 0 cut))
             else begin
               let first = int_of_string (List.hd (String.split_on_char '-' (String.sub range 6 (String.length range - 6)))) in
               reply ~status:206 ~headers:(common @ [("content-length", string_of_int (200000 - first));
                                                      ("content-range", Printf.sprintf "bytes %d-199999/200000" first)])
                 media (pieces (String.sub whole first (200000 - first)))
             end);
         let file = Filename.concat (tmpdir ()) "resumed.bin" in
         let (_, h) = handle (sclient ()) r in
         ignore (h.bh_save file);
         check "two requests" (List.length !asked = 2);
         check_eq "the first" (List.hd !asked) "";
         let from = int_of_string (List.hd (String.split_on_char '-' (String.sub (List.nth !asked 1) 6 (String.length (List.nth !asked 1) - 6)))) in
         check "from where it stopped" (0 < from && from <= cut);
         check "whole" (Sdk_sha2.digest "sha-256" (read_file file) = Sdk_sha2.digest "sha-256" whole))]

(* H38, through the test feature's net: this SDK's netsim is not a model
   feature, so the store's simulated network stands for it. A plain load that
   answers JSON carries no transfer. *)
let fault_transport_cases (r : slot) =
  let entities = getp (Sdk_config.make_config ()) "entity" in
  let answers_json p =
    is_nullish (getp (getp p "select") "$action") && getp (getp p "response") "kind" <> Str "raw" in
  let record = List.find_map (fun en ->
      match getp (getp (getp (getp entities en) "op") "load") "points" with
      | List { contents = p :: _ } when answers_json p -> Some (en, p)
      | _ -> None) (List.sort compare (keysof entities)) in
  [("H38: a simulated body fault touches a transfer and nothing else", fun () ->
       let key = if r.s_slot = "" then "$body" else r.s_slot in
       let seed = seed_of r.s_slot in
       let records = jo (match record with
           | Some (en, p) when en = r.s_entity -> [(en, jo [("p1", jo (params r.s_point @ params p))])]
           | Some (en, p) -> [(r.s_entity, jo [("p1", jo (params r.s_point))]); (en, jo [("p1", jo (params p))])]
           | None -> [(r.s_entity, jo [("p1", jo (params r.s_point))])]) in
       let cl = test_client
           (jo [("entity", records);
                ("binary", jo [(r.s_entity, jo [("p1", jo [(key, jo [("data", Str seed); ("type", Str (media_of r))])])])]);
                ("net", jo [("body", jo [("cut", jo [("after", Num 10.)]); ("corrupt", jo [("at", Num 2.)])])])])
           (jo [("feature", jo [("binary", jo [("active", Bool true)])])]) in
       (match record with
        | Some (en, p) ->
          (match Sdk_client.entity cl en Noval with
           | Some ent ->
             ignore (ent.e_load (jo (params p)) Noval);
             check "the record, whole" (not (is_nullish (ent.e_data_get ())))
           | None -> raise (Check ("no entity " ^ en)))
        | None -> print_endline "skip H38 record: this SDK has no entity whose load answers JSON");
       let (_, h) = handle cl r in
       check_eq "cut" (code (fun () -> h.bh_bytes ())) "binary_truncated";
       check_eq "whole" (h.bh_bytes ()) seed)]

(* ---- upload sessions: every session entity, driven by send() ----
   The listener is a system.fetch in memory that serves both dialects by
   path (tus 1.0.0, and the IETF draft "Resumable Uploads for HTTP",
   revision 16) and misbehaves per case: drops the connection mid-append,
   moves the offset on, expires the session, or puts it on another origin.
   A scripted fetch answers one call at a time and reads a case's fault as
   the call arrives, so there is no window between cases. A connection
   dropped mid-append is a fetch that takes part of the body and fails. *)

type sref = { r_entity : string; r_path : string; r_dialect : string }

type kept = { k_id : string; k_size : int; mutable k_bytes : string; k_dialect : string; k_location : string }

let session_size = 5000

let session_content seed = String.init session_size (fun i -> Char.chr ((i * 13 + seed) land 255))

let session_refs () : sref list =
  let config = getp (Sdk_config.make_config ()) "entity" in
  let probe = make_client (jo [("base", Str "http://probe.test"); ("auth", Testutil.auth_off ())]) in
  List.filter_map (fun ename ->
      match Sdk_client.entity probe ename Noval with
      | Some { e_session = Some d; _ } ->
        (match getp (getp (getp (getp config ename) "op") "create") "points" with
         | List { contents = p :: _ } -> Some { r_entity = ename; r_path = url_of p; r_dialect = d.sd_dialect }
         | _ -> None)
      | _ -> None)
    (List.sort compare (keysof config))

(* The arguments outside their path that both endpoints send() calls declare. *)
let session_args (r : sref) : slot_arg list =
  let append = List.find_opt (fun p -> let body = getp p "body" in
                               getp body "kind" = Str "raw" && getp body "binary" = Bool true)
      (List.concat_map (points_of r.r_entity) ["update"; "patch"; "create"]) in
  match points_of r.r_entity "load", append with
  | read :: _, Some append ->
    List.filter (fun a -> List.exists (same_arg a) (slot_args append)) (slot_args read)
  | _ -> []

let held_arguments = "send() takes the arguments its entity's match holds"

let plugin_of (r : sref) = if r.r_dialect = "tus" then "session-tus" else "session-rufh"

let s_base = "http://api.test"
let s_other = "http://elsewhere.test"
let s_signed = "q8Zt4LmW2xYb"
let s_kept : (string, kept) Hashtbl.t = Hashtbl.create 16
let s_fault = ref ""
let s_patches : ((string * string) list * int) list ref = ref []
let s_reads = ref 0
let s_refs : sref list ref = ref []

(* A request's body as the transport reads it: all of it, or until `upto`
   bytes have arrived. *)
let body_of ?(upto = max_int) (body : value) : string =
  match body with
  | Str s -> s
  | Func _ ->
    let b = Buffer.create 4096 in
    let rec go () =
      if Buffer.length b < upto then
        match call_vfn body Noval with Str s -> Buffer.add_string b s; go () | _ -> () in
    go (); Buffer.contents b
  | _ -> ""

let path_only (url : string) : string =
  let url = match String.index_opt url '?' with Some i -> String.sub url 0 i | None -> url in
  match String.index_from_opt url (min (String.length url) 8) '/' with
  | Some i -> String.sub url i (String.length url - i)
  | None -> "/"

let say ?(dialect = "") (status : int) (headers : (string * string) list) (body : string option) : value =
  let own = if dialect = "tus" then [("tus-resumable", "1.0.0")] else [] in
  jo ([("status", vint_of status); ("statusText", Str (if status < 400 then "OK" else "Error"));
       ("headers", jo (List.map (fun (k, v) -> (k, Str v)) (("content-type", "application/json") :: own @ headers)))]
      @ (match body with
          | Some text -> [("body", Str text); ("json", Func (fun _ _ _ _ -> Sdk_json.json_read text))]
          | None -> []))

let record_text id size offset =
  Printf.sprintf "{\"id\":\"%s\",\"size\":%d,\"offset\":%d}" id size offset

let last_segment (path : string) =
  match String.rindex_opt path '/' with Some i -> String.sub path (i + 1) (String.length path - i - 1) | None -> path

let listener = Func (fun _ args _ _ ->
    let url = match getelem args (Num 0.) with Str s -> s | _ -> "" in
    let def = getelem args (Num 1.) in
    let path = path_only url in
    let dialect = match List.find_opt (fun r -> String.length path >= String.length r.r_path
                                                 && String.sub path 0 (String.length r.r_path) = r.r_path) !s_refs with
      | Some r -> r.r_dialect | None -> "" in
    let meth = String.uppercase_ascii (get_str_d def "method" "GET") in
    let hs = headers_of def in
    let hv k = Option.value (List.assoc_opt k hs) ~default:"" in
    let fault = !s_fault in
    let say = say ~dialect in
    if meth = "PATCH" && fault = "drop" then begin
      s_fault := "";
      let got = body_of ~upto:1000 (getp def "body") in
      (match Hashtbl.find_opt s_kept (last_segment path) with
       | Some k -> k.k_bytes <- k.k_bytes ^ String.sub got 0 (min 600 (String.length got))
       | None -> ());
      jo [("__err__", Str "the connection was dropped mid-append")]
    end else begin
      let body = body_of (getp def "body") in
      if meth = "POST" then begin
        let size = match getp (Sdk_json.json_read (if body = "" then "{}" else body)) "size" with
          | Num n -> int_of_float n | _ -> 0 in
        let id = "s" ^ string_of_int (Hashtbl.length s_kept) in
        let own = path ^ "/" ^ id in
        let location = if fault = "elsewhere" then s_other ^ own ^ "?signature=" ^ s_signed else own in
        Hashtbl.replace s_kept id { k_id = id; k_size = size; k_bytes = ""; k_dialect = dialect; k_location = location };
        say 201 [("location", location)] (Some (record_text id size 0))
      end else
        let id = last_segment path in
        match Hashtbl.find_opt s_kept id with
        | None -> say 404 [] (Some "{\"error\":\"gone\"}")
        | Some _ when fault = "expire" || (fault = "lapse" && meth = "PATCH") -> say 404 [] (Some "{\"error\":\"gone\"}")
        | Some k when meth = "GET" ->
          incr s_reads;
          say 200 ((if k.k_dialect = "ietf" then [("upload-offset", string_of_int (String.length k.k_bytes))] else [])
                   @ (if fault = "limit" then [("upload-limit", "max-append-size=1024")] else []))
            (Some (record_text id k.k_size (String.length k.k_bytes)))
        | Some _ when meth = "DELETE" -> Hashtbl.remove s_kept id; say 204 [] None
        | Some k ->
          s_patches := !s_patches @ [(hs, String.length body)];
          let ctype = hv "content-type" in
          let offset = match int_of_string_opt (hv "upload-offset") with Some n -> n | None -> -1 in
          if k.k_dialect = "tus" && (hv "tus-resumable" <> "1.0.0" || ctype <> "application/offset+octet-stream") then
            say 412 [] None
          else if k.k_dialect = "ietf" && (hv "upload-draft-interop-version" <> "11" || ctype <> "application/partial-upload") then
            say 400 [] None
          else begin
            if fault = "advance" then begin
              s_fault := "";
              k.k_bytes <- k.k_bytes ^ String.sub body 0 (min 100 (String.length body))
            end;
            if offset <> String.length k.k_bytes then
              say 409 ((("upload-offset", string_of_int (String.length k.k_bytes)))
                       :: (if k.k_dialect = "ietf" then [("upload-complete", "?0")] else [])) None
            else begin
              k.k_bytes <- k.k_bytes ^ body;
              let complete = String.length k.k_bytes = k.k_size in
              if k.k_dialect = "ietf" && complete <> (hv "upload-complete" = "?1") then say 400 [] None
              else
                say 204 ((("upload-offset", string_of_int (String.length k.k_bytes)))
                         :: (if k.k_dialect = "ietf" then [("upload-complete", if complete then "?1" else "?0")] else []))
                  None
            end
          end
    end)

let session_client ?(opts = []) ?(sdk = []) (fetch : value) : sdk_client =
  make_client (jo ([("base", Str s_base); ("auth", Testutil.auth_off ()); ("system", jo [("fetch", fetch)]);
                        ("feature", jo [("binary", jo (("active", Bool true) :: opts))])] @ sdk))

let chunked n = [("session", jo [("chunk", vint_of n)])]

(* The server a session entity's operations declare, for a client without a base. *)
let s_files = "http://files.test"

(* A client on a config of its own, whose every operation of this entity
   declares the server: the generated config is one for every client. *)
let unbased (r : sref) : sdk_client =
  let cl = session_client ~opts:[("session", jo [("chunk", Num 2000.); ("attempts", Num 1.)])]
      ~sdk:[("base", Str "")] listener in
  let root = match cl.cl_rootctx with Some root -> root | None -> raise (Check "a client without a context") in
  let entities = getp root.c_config "entity" in
  let own = clone (getp entities r.r_entity) in
  List.iter (fun (_, op) ->
      match getp op "points" with
      | List points -> List.iter (fun point -> setp point "servers" (ja [jo [("url", Str s_files)]])) !points
      | _ -> ())
    (items_pairs (getp own "op"));
  let placed map key v = jo (items_pairs map @ [(key, v)]) in
  root.c_config <- placed root.c_config "entity" (placed entities r.r_entity own);
  cl

let entity_of (cl : sdk_client) (r : sref) : entity_obj =
  match Sdk_client.entity cl r.r_entity Noval with
  | Some e -> e
  | None -> raise (Check ("no entity " ^ r.r_entity))

let opened ?(size = session_size) (cl : sdk_client) (r : sref) : entity_obj =
  let ent = entity_of cl r in
  ignore (ent.e_create (jo [("size", vint_of size)]) Noval);
  ent

let id_of (ent : entity_obj) = match getp (ent.e_data_get ()) "id" with Str s -> s | _ -> ""

let stored (ent : entity_obj) : string =
  match Hashtbl.find_opt s_kept (id_of ent) with Some k -> k.k_bytes | None -> ""

let send ?opts ?ctrl ent src = Sdk_binary.session_send ?opts ?ctrl ent src

let bytes_of s = Sdk_binary.bytes s

let sha256_of (s : string) = base64_encode (Sdk_sha2.digest "sha-256" s)

let conflicted why (f : unit -> 'a) : sdk_error =
  let e = refused f in
  check_eq (why ^ ": " ^ e.err_msg) e.err_code "binary_session_conflict";
  check (why ^ ": status") (err_status e = 409);
  e

let masked (cl : sdk_client) (text : string) : bool =
  match cl.cl_rootctx with
  | Some root -> not (contains (jsonify (cl.cl_utility.u_clean root (jo [("v", Str text)]))) text)
  | None -> false

(* A client of a session masks its URL in every form that says where it is. *)
let masks_session (cl : sdk_client) (url : string) : unit =
  let scheme = String.length "http://" in
  let shown form = match cl.cl_rootctx with
    | Some root -> cl.cl_utility.u_clean root (Str form)
    | None -> Noval in
  List.iter (fun form -> check ("a client shows " ^ form) (shown form = Str "[redacted]"))
    [url; String.sub url scheme (String.length url - scheme); "signature=" ^ s_signed; s_signed]

(* A session server that keeps one upload and answers as its dialect does,
   unless the case's script answers first. *)
type sserver = {
  mutable v_size : int; mutable v_bytes : string; mutable v_patches : int; mutable v_reads : int;
  mutable v_puts : string list; mutable v_complete : bool; mutable v_fetch : value;
  mutable v_asked : string;
}

type said = { st : int; hs : (string * string) list; bd : string option }

let scripted_session ?read ?append ?location (r : sref) : sserver =
  let s = { v_size = 0; v_bytes = ""; v_patches = 0; v_reads = 0; v_puts = []; v_complete = false;
            v_fetch = Noval; v_asked = "" } in
  let ietf_done d = if r.r_dialect = "ietf" then [("upload-complete", if d then "?1" else "?0")] else [] in
  let out (x : said) = say ~dialect:r.r_dialect x.st x.hs x.bd in
  s.v_fetch <- Func (fun _ args _ _ ->
      let url = match getelem args (Num 0.) with Str u -> u | _ -> "" in
      let def = getelem args (Num 1.) in
      let meth = String.uppercase_ascii (get_str_d def "method" "GET") in
      let hs = headers_of def in
      let hv k = Option.value (List.assoc_opt k hs) ~default:"" in
      let body = body_of (getp def "body") in
      if meth = "POST" then begin
        s.v_size <- (match getp (Sdk_json.json_read (if body = "" then "{}" else body)) "size" with
            | Num n -> int_of_float n | _ -> 0);
        s.v_complete <- r.r_dialect = "tus" && 0 = s.v_size;
        s.v_asked <- url;
        out { st = 201; hs = [("location", Option.value location ~default:(path_only url ^ "/s1"))];
              bd = Some (record_text "s1" s.v_size 0) }
      end
      else if meth = "GET" then begin
        s.v_reads <- s.v_reads + 1;
        out (match (match read with Some f -> f s | None -> None) with
            | Some x -> x
            | None -> { st = 200; hs = ("upload-offset", string_of_int (String.length s.v_bytes)) :: ietf_done s.v_complete;
                        bd = Some (record_text "s1" s.v_size (String.length s.v_bytes)) })
      end
      else begin
        s.v_patches <- s.v_patches + 1;
        s.v_puts <- s.v_puts @ [hv "upload-complete"];
        let offset = Option.value (int_of_string_opt (hv "upload-offset")) ~default:(-1) in
        let last = hv "upload-complete" = "?1" in
        match (match append with Some f -> f s offset body last | None -> None) with
        | Some x -> out x
        | None ->
          if offset <> String.length s.v_bytes then
            out { st = 409; hs = [("upload-offset", string_of_int (String.length s.v_bytes))]; bd = None }
          else begin
            s.v_bytes <- s.v_bytes ^ body;
            s.v_complete <- String.length s.v_bytes = s.v_size && (r.r_dialect = "tus" || last);
            out { st = 204; hs = ("upload-offset", string_of_int (String.length s.v_bytes)) :: ietf_done s.v_complete;
                  bd = None }
          end
      end);
  s

let scripted_open ?(opts = []) ?(size = session_size) (r : sref) (s : sserver) : sdk_client * entity_obj =
  let cl = session_client ~opts s.v_fetch in
  (cl, opened ~size cl r)

(* A caller's stream of 500-byte chunks that counts its closes. *)
let caller_stream (cl : sdk_client) ?size (total : int) : binary_source * int ref =
  let closed = ref 0 and given = ref 0 in
  let src = Sdk_binary.stream cl ?size ~close:(fun () -> incr closed) (fun () ->
      if total <= !given then None
      else (let c = String.make 500 (Char.chr (!given land 255)) in given := !given + 500; Some c)) in
  (src, closed)

let stream_of (cl : sdk_client) (content : string) (piece : int) : binary_source =
  let at = ref 0 in
  Sdk_binary.stream cl ~size:(String.length content) (fun () ->
      if String.length content <= !at then None
      else (let n = min piece (String.length content - !at) in
            let c = String.sub content !at n in at := !at + n; Some c))

let session_cases (refs : sref list) (write : slot option) : (string * (unit -> unit)) list =
  let first = match refs with r :: _ -> Some r | [] -> None in
  let cases : (string * (sref -> unit)) list ref = ref [] in
  let add name run = cases := !cases @ [(name, run)] in

  add "send() moves the whole source in chunks, with the dialect's own headers" (fun r ->
      let cl = session_client ~opts:(chunked 1000) listener in
      let ent = opened cl r in
      let seen = ref [] in
      let ctrl = jo [("progress", Func (fun _ v _ _ -> seen := v :: !seen; Noval))] in
      check "resolves to the entity" (send ~ctrl ent (bytes_of (session_content 1)) == ent);
      check "stored" (stored ent = session_content 1);
      check_eq "appends" (string_of_int (List.length !s_patches)) "5";
      let hd l k = Option.value (List.assoc_opt k (fst l)) ~default:"" in
      let last = List.nth !s_patches 4 in
      if r.r_dialect = "tus" then check_eq "tus" (hd last "tus-resumable") "1.0.0"
      else begin
        check_eq "last" (hd last "upload-complete") "?1";
        check_eq "first" (hd (List.hd !s_patches) "upload-complete") "?0"
      end;
      match !seen with
      | v :: _ -> check "last progress" (getp v "count" = vint_of session_size)
      | [] -> raise (Check "no progress"));

  add held_arguments (fun r ->
      let args = session_args r in
      let s = scripted_session r in
      let sent = ref [] in
      let fetch = Func (fun inj given ref_ store ->
          let url = match getelem given (Num 0.) with Str u -> u | _ -> "" in
          let def = getelem given (Num 1.) in
          if String.uppercase_ascii (get_str_d def "method" "GET") <> "POST" then sent := !sent @ [(url, def)];
          match s.v_fetch with Func f -> f inj given ref_ store | _ -> Noval) in
      let ent = opened (session_client ~opts:(chunked 2000) fetch) r in
      ent.e_match_set (jo (items_pairs (ent.e_match_get ()) @ by_name args));
      ignore (send ent (bytes_of (session_content 16)));
      check "stored" (s.v_bytes = session_content 16);
      check (Printf.sprintf "%d append(s), %d read(s)" s.v_patches s.v_reads) (0 < s.v_patches && 0 < s.v_reads);
      check_carried args !sent (List.init (s.v_patches + s.v_reads) (fun _ -> expected args)));

  add "a dropped append resumes from the offset the server holds" (fun r ->
      if has "fs" then begin
        let file = Filename.concat (tmpdir ()) "up.bin" in
        write_file file (session_content 2);
        let cl = session_client ~opts:(chunked 2000) listener in
        let ent = opened cl r in
        s_fault := "drop";
        ignore (send ent (Sdk_binary.path cl file));
        check "stored" (stored ent = session_content 2)
      end);

  add "a stream source that failed after bytes left is spent, never buffered" (fun r ->
      if has "stream" then begin
        let cl = session_client ~opts:(chunked 2000) listener in
        let ent = opened cl r in
        s_fault := "drop";
        check_eq "code" (code (fun () -> send ent (stream_of cl (session_content 3) 500))) "binary_source_spent";
        check_eq "one offset read" (string_of_int !s_reads) "1"
      end);

  add "a 409 moves the append to the offset read after it" (fun r ->
      let cl = session_client ~opts:(chunked 1000) listener in
      let ent = opened cl r in
      s_fault := "advance";
      ignore (send ent (bytes_of (session_content 4)));
      check "stored" (stored ent = session_content 4);
      check_eq "offset reads" (string_of_int !s_reads) "2");

  add "an expired session is final, with its status" (fun r ->
      List.iter (fun lapse ->
          let cl = session_client listener in
          let ent = opened cl r in
          s_fault := lapse;
          let e = refused (fun () -> send ent (bytes_of (session_content 5))) in
          s_fault := "";
          check_eq lapse e.err_code "binary_session_expired";
          check (lapse ^ ": status") (err_status e = 404)) ["expire"; "lapse"]);

  add "a token resumes the session in another client" (fun r ->
      let cl = session_client ~opts:[("session", jo [("chunk", Num 2000.); ("attempts", Num 1.)])] listener in
      let ent = opened cl r in
      s_fault := "drop";
      ignore (refused (fun () -> send ent (bytes_of (session_content 6))));
      let json = Sdk_binary.session_token_json (Sdk_binary.session_token_of ent) in
      let token = Sdk_binary.session_token_of_json json in
      check "binary$" (contains json "\"binary$\":\"session\"");
      check_eq "entity" token.sk_entity r.r_entity;
      let again = Sdk_binary.session_resume (entity_of (session_client ~opts:(chunked 2000) listener) r) token in
      ignore (send again (bytes_of (session_content 6)));
      let id = Option.value (List.assoc_opt "id" token.sk_match) ~default:"" in
      check "stored" ((Hashtbl.find s_kept id).k_bytes = session_content 6));

  add "a token on the server its operations declare resumes there" (fun r ->
      let ent = opened (unbased r) r in
      s_fault := "drop";
      ignore (refused (fun () -> send ent (bytes_of (session_content 27))));
      let token = Sdk_binary.session_token_of ent in
      (match token.sk_url with
       | Some url -> check ("the token's URL: " ^ url) (String.starts_with ~prefix:(s_files ^ "/") url)
       | None -> raise (Check "the token has no URL"));
      let again = entity_of (unbased r) r in
      ignore (send (Sdk_binary.session_resume again token) (bytes_of (session_content 27)));
      check "stored" (stored ent = session_content 27);
      check_eq "a token on another origin"
        (code (fun () -> Sdk_binary.session_resume again { token with sk_url = Some (s_other ^ "/x") }))
        "binary_resume_invalid");

  add "a token for another entity, or none, is refused" (fun r ->
      let ent = entity_of (session_client listener) r in
      let record = { sk_entity = r.r_entity; sk_dialect = r.r_dialect; sk_match = []; sk_offset = 0;
                     sk_size = None; sk_url = None; sk_sha256 = None; sk_refused = None } in
      List.iter (fun (what, f) -> check_eq what (code f) "binary_resume_invalid")
        [("null", (fun () -> Sdk_binary.session_resume ent (Sdk_binary.session_token_of_value Null)));
         ("another entity", (fun () -> Sdk_binary.session_resume ent { record with sk_entity = "other" }));
         ("a non-scalar match", (fun () -> Sdk_binary.session_resume ent (Sdk_binary.session_token_of_json
              ("{\"binary$\":\"session\",\"entity\":\"" ^ r.r_entity ^ "\",\"dialect\":\"" ^ r.r_dialect ^
               "\",\"match\":{\"id\":{}},\"offset\":0}"))));
         ("offset -1", (fun () -> Sdk_binary.session_resume ent { record with sk_offset = -1 }))]);

  add "a session on another origin is refused, and its URL is a secret" (fun r ->
      let cl = session_client listener in
      s_fault := "elsewhere";
      let ent = opened cl r in
      s_fault := "";
      let told = (Hashtbl.find s_kept (id_of ent)).k_location in
      check "the Location masked as it arrived" (masked cl told);
      masks_session cl told;
      check_eq "code" (code (fun () -> send ent (bytes_of (session_content 7)))) "binary_redirect_refused";
      match (Sdk_binary.session_token_of ent).sk_url with
      | Some url ->
        check ("on the other origin: " ^ url) (String.length url > String.length s_other
                                                && String.sub url 0 (String.length s_other) = s_other);
        check "the token's URL masked" (masked cl url);
        check_eq "the token's URL" url told;
        let later = session_client ~opts:[("hosts", ja [Str "elsewhere.test"])] listener in
        ignore (Sdk_binary.session_resume (entity_of later r) (Sdk_binary.session_token_of ent));
        masks_session later told
      | None -> raise (Check "the token has no URL"));

  add "write: false refuses before any request" (fun r ->
      let ent = opened (session_client ~opts:[("write", Bool false)] listener) r in
      s_patches := [];
      check_eq "code" (code (fun () -> send ent (bytes_of (session_content 8)))) "binary_denied";
      check "no append" (!s_patches = []));

  add "a server's max-append-size bounds each append" (fun r ->
      if r.r_dialect = "ietf" then begin
        let cl = session_client ~opts:(chunked 4000) listener in
        let ent = opened cl r in
        s_fault := "limit";
        ignore (send ent (bytes_of (session_content 9)));
        check "every append within the limit" (List.for_all (fun (_, n) -> n <= 1024) !s_patches);
        check "stored" (stored ent = session_content 9)
      end);

  add "send() names the dialect's plugin when the SDK lacks it" (fun r ->
      if not (has (plugin_of r)) then begin
        let ent = opened (session_client listener) r in
        let e = refused (fun () -> send ent (bytes_of (session_content 10))) in
        check_eq "code" e.err_code "binary_feature_inactive";
        check ("names the plugin: " ^ e.err_msg) (contains e.err_msg (plugin_of r ^ " plugin"))
      end);

  (* What a session server, a token or the caller's own code may not do to a
     send(): each case scripts the server on system.fetch. *)
  let ietf_done r d = if r.r_dialect = "ietf" then [("upload-complete", if d then "?1" else "?0")] else [] in
  let offset_hs s = [("upload-offset", string_of_int (String.length s.v_bytes))] in

  add "H32: an append answered with an offset past what it sent is refused for good" (fun r ->
      let s = scripted_session r ~append:(fun s _ body _ ->
          s.v_bytes <- s.v_bytes ^ body;
          Some { st = 204; hs = [("upload-offset", string_of_int session_size)]; bd = None }) in
      let (_, ent) = scripted_open ~opts:(chunked 1000) r s in
      ignore (conflicted "offset past the bytes sent" (fun () -> send ent (bytes_of (session_content 11))));
      check "one append" (s.v_patches = 1);
      check "the server holds 1000" (String.length s.v_bytes = 1000));

  add "H32: an offset read past the size is refused before any append" (fun r ->
      let s = scripted_session r ~read:(fun s ->
          Some { st = 200; hs = [("upload-offset", "999999")]; bd = Some (record_text "s1" s.v_size 999999) }) in
      let (_, ent) = scripted_open ~opts:(chunked 1000) r s in
      ignore (conflicted "read past the size" (fun () -> send ent (bytes_of (session_content 12))));
      check "no append" (s.v_patches = 0));

  add "H32: an offset that does not fit a safe integer is refused, read or answered" (fun r ->
      let huge = "99999999999999999999" in
      let read = scripted_session r ~read:(fun s ->
          Some { st = 200; hs = [("upload-offset", huge)];
                 bd = Some (Printf.sprintf "{\"id\":\"s1\",\"size\":%d}" s.v_size) }) in
      let (_, first) = scripted_open r read in
      ignore (conflicted "read" (fun () -> send first (bytes_of (session_content 13))));
      check "no append" (read.v_patches = 0);
      let answered = scripted_session r ~append:(fun _ _ _ _ ->
          Some { st = 204; hs = [("upload-offset", huge)]; bd = None }) in
      let (_, second) = scripted_open ~opts:(chunked 1000) r answered in
      let e = conflicted "answered" (fun () -> send second (bytes_of (session_content 13))) in
      check e.err_msg (contains e.err_msg "safe integer");
      check "one append" (answered.v_patches = 1));

  add "H32: a 409 is judged by the offset read after it, never by its own header" (fun r ->
      let s = scripted_session r ~append:(fun _ _ _ _ ->
          Some { st = 409; hs = [("upload-offset", string_of_int session_size)]; bd = None }) in
      let (_, ent) = scripted_open ~opts:[("session", jo [("chunk", Num 1000.); ("attempts", Num 3.)])] r s in
      ignore (refused (fun () -> send ent (bytes_of (session_content 14))));
      check "nothing stored" (s.v_bytes = "");
      check_eq "appends" (string_of_int s.v_patches) "3";
      check_eq "reads" (string_of_int s.v_reads) "3");

  add "H32: an append answered without the offset it reached is refused" (fun r ->
      let s = scripted_session r ~append:(fun s _ body _ ->
          s.v_bytes <- s.v_bytes ^ body; Some { st = 204; hs = []; bd = None }) in
      let (_, ent) = scripted_open ~opts:(chunked 1000) r s in
      let e = conflicted "no offset" (fun () -> send ent (bytes_of (session_content 15))) in
      check e.err_msg (contains e.err_msg "without the offset");
      check "one append" (s.v_patches = 1));

  add "H32: an offset short of what was sent is continued from" (fun r ->
      let s = scripted_session r ~append:(fun s offset body last ->
          if offset <> String.length s.v_bytes then None
          else begin
            let n = String.length body in
            s.v_bytes <- s.v_bytes ^ (if n <= 100 then body else String.sub body 0 (n - 100));
            s.v_complete <- String.length s.v_bytes = s.v_size && (r.r_dialect = "tus" || last);
            Some { st = 204; hs = offset_hs s @ ietf_done r s.v_complete; bd = None }
          end) in
      let (_, ent) = scripted_open ~opts:(chunked 1000) r s in
      ignore (send ent (bytes_of (session_content 16)));
      check "stored" (s.v_bytes = session_content 16));

  add "H32: an append the server takes no bytes of is a failure" (fun r ->
      let s = scripted_session r ~append:(fun s _ _ _ ->
          if 20 < s.v_patches then Some { st = 410; hs = []; bd = Some "{}" }
          else Some { st = 204; hs = offset_hs s @ ietf_done r false; bd = None }) in
      let (_, ent) = scripted_open ~opts:[("session", jo [("chunk", Num 1000.); ("attempts", Num 3.)])] r s in
      ignore (conflicted "no advance" (fun () -> send ent (bytes_of (session_content 17))));
      check_eq "appends" (string_of_int s.v_patches) "3");

  add "H32: an empty source completes the session the dialect's way" (fun r ->
      List.iter (fun streamed ->
          let s = scripted_session r in
          let (cl, ent) = scripted_open ~size:0 r s in
          let src = if streamed then Sdk_binary.stream cl ~size:0 (fun () -> None) else bytes_of "" in
          check "resolves to the entity" (send ent src == ent);
          check "appends" (s.v_puts = (if r.r_dialect = "ietf" then ["?1"] else []));
          check "the server holds the upload complete" s.v_complete)
        (if has "stream" then [false; true] else [false]));

  add "a stream that declares no bytes and gives some is refused by send()" (fun r ->
      if has "stream" then begin
        let s = scripted_session r in
        let (cl, ent) = scripted_open ~size:0 r s in
        let e = refused (fun () -> send ent (Sdk_binary.stream cl ~size:0 (fun () -> Some "abc"))) in
        check_eq "code" e.err_code "binary_source_refused";
        check "no append" (s.v_patches = 0)
      end);

  add "H32: the IETF upload ends only when the server says it is complete" (fun r ->
      if r.r_dialect = "ietf" then begin
        let unconfirmed = scripted_session r ~append:(fun s offset body last ->
            if offset <> String.length s.v_bytes then None
            else begin
              s.v_bytes <- s.v_bytes ^ body;
              Some { st = 204; hs = offset_hs s @ (if last then [("upload-complete", "?0")] else []); bd = None }
            end) in
        let (_, first) = scripted_open ~opts:(chunked 1000) r unconfirmed in
        ignore (conflicted "unconfirmed" (fun () -> send first (bytes_of (session_content 18))));
        check_eq "reads" (string_of_int unconfirmed.v_reads) "2";
        let confirmed = scripted_session r ~append:(fun s offset body last ->
            if offset <> String.length s.v_bytes then None
            else begin
              s.v_bytes <- s.v_bytes ^ body;
              s.v_complete <- last;
              Some (if last then { st = 200; hs = [("upload-complete", "?1")]; bd = Some "{\"id\":\"s1\"}" }
                    else { st = 204; hs = offset_hs s; bd = None })
            end) in
        let (_, second) = scripted_open ~opts:(chunked 1000) r confirmed in
        check "resolves to the entity" (send second (bytes_of (session_content 18)) == second);
        check "stored" (confirmed.v_bytes = session_content 18)
      end);

  add "H32: an IETF append answered with Upload-Complete alone took all it was sent" (fun r ->
      if r.r_dialect = "ietf" then begin
        let s = scripted_session r ~append:(fun s offset body last ->
            if offset <> String.length s.v_bytes then None
            else begin
              s.v_bytes <- s.v_bytes ^ body;
              s.v_complete <- last;
              Some { st = 204; hs = ietf_done r last; bd = None }
            end) in
        let (_, ent) = scripted_open ~opts:(chunked 1000) r s in
        check "resolves to the entity" (send ent (bytes_of (session_content 18)) == ent);
        check "stored" (s.v_bytes = session_content 18);
        check_eq "appends" (string_of_int s.v_patches) "5";
        check_eq "reads" (string_of_int s.v_reads) "1"
      end);

  add "H32: an IETF upload whose target refuses it is over" (fun r ->
      if r.r_dialect = "ietf" then
        List.iter (fun (status, at) ->
            let s = scripted_session r ~append:(fun s _ body _ ->
                if s.v_patches <> at then None
                else begin
                  s.v_bytes <- s.v_bytes ^ body;
                  s.v_complete <- true;
                  Some { st = status; hs = ietf_done r true; bd = Some "{\"message\":\"refused\"}" }
                end) in
            let (cl, ent) = scripted_open ~opts:(chunked 1000) r s in
            let e = refused (fun () -> send ent (bytes_of (session_content 18))) in
            check_eq e.err_msg (string_of_int (err_status e)) (string_of_int status);
            let again = conflicted "sent again" (fun () -> send ent (bytes_of (session_content 18))) in
            check again.err_msg (contains again.err_msg ("ended with HTTP " ^ string_of_int status));
            check_eq "appends" (string_of_int s.v_patches) (string_of_int at);
            check_eq "reads" (string_of_int s.v_reads) "1";
            let json = Sdk_binary.session_token_json (Sdk_binary.session_token_of ent) in
            check json (contains json ("\"refused\":" ^ string_of_int status));
            check_eq "a refused upload's token"
              (code (fun () -> Sdk_binary.session_resume (entity_of cl r) (Sdk_binary.session_token_of_json json)))
              "binary_resume_invalid")
          [(403, 1); (422, 5)]);

  add "H32: an IETF upload that is complete before its last byte is refused" (fun r ->
      if r.r_dialect = "ietf" then
        List.iter (fun (what, s, patches) ->
            let (_, ent) = scripted_open ~opts:(chunked 1000) r s in
            let e = conflicted what (fun () -> send ent (bytes_of (session_content 18))) in
            check e.err_msg (contains e.err_msg "before its last byte");
            check_eq (what ^ ": appends") (string_of_int s.v_patches) (string_of_int patches);
            check_eq (what ^ ": reads") (string_of_int s.v_reads) "1")
          [("an append's answer with an offset", scripted_session r ~append:(fun _ _ _ _ ->
               Some { st = 204; hs = ("upload-offset", "1000") :: ietf_done r true; bd = None }), 1);
           ("an append's answer without one", scripted_session r ~append:(fun _ _ _ _ ->
               Some { st = 204; hs = ietf_done r true; bd = None }), 1);
           ("an offset read", scripted_session r ~read:(fun s ->
               Some { st = 200; hs = ("upload-offset", "1000") :: ietf_done r true;
                      bd = Some (record_text "s1" s.v_size 1000) }), 0)]);

  add "H32: a parameter on a header of the IETF dialect changes nothing" (fun r ->
      if r.r_dialect = "ietf" then begin
        let told s = [("upload-offset", string_of_int (String.length s.v_bytes) ^ ";a=1");
                      ("upload-length", string_of_int s.v_size ^ ";a");
                      ("upload-complete", (if s.v_complete then "?1" else "?0") ^ ";a=\"b;c\"");
                      ("upload-limit", "max-size=9000;a, max-append-size=2000;a=\"b\"")] in
        let s = scripted_session r
            ~read:(fun s -> Some { st = 200; hs = told s; bd = Some "{\"id\":\"s1\"}" })
            ~append:(fun s offset body last ->
                if offset <> String.length s.v_bytes then None
                else begin
                  s.v_bytes <- s.v_bytes ^ body;
                  s.v_complete <- last;
                  Some { st = 204; hs = told s; bd = None }
                end) in
        let (_, ent) = scripted_open r s in
        check "resolves to the entity" (send ent (bytes_of (session_content 18)) == ent);
        check "stored" (s.v_bytes = session_content 18);
        check_eq "appends" (string_of_int s.v_patches) "3";
        check_eq "reads" (string_of_int s.v_reads) "1"
      end);

  add "H33: a server that rewinds after every success fails within attempts" (fun r ->
      let s = scripted_session r ~append:(fun s offset body _ ->
          if 50 < s.v_patches then None
          else if 0 <> offset then begin
            s.v_bytes <- "";
            Some { st = 409; hs = [("upload-offset", "0")]; bd = None }
          end else begin
            s.v_bytes <- body;
            Some { st = 204; hs = offset_hs s @ ietf_done r false; bd = None }
          end) in
      let (_, ent) = scripted_open ~opts:[("session", jo [("chunk", Num 1000.); ("attempts", Num 3.)])] r s in
      ignore (conflicted "rewinds" (fun () -> send ent (bytes_of (session_content 19))));
      check ("appends sent: " ^ string_of_int s.v_patches) (s.v_patches <= 6));

  add "H22: a progress callback that throws changes nothing in send()" (fun r ->
      let sources = [("bytes", fun (_ : sdk_client) -> bytes_of (session_content 20))]
                    @ (if has "stream" then [("stream", fun cl -> stream_of cl (session_content 20) 500)] else []) in
      List.iter (fun (kind, make) ->
          let s = scripted_session r in
          let (cl, ent) = scripted_open ~opts:(chunked 1000) r s in
          let calls = ref 0 in
          let ctrl = jo [("progress", Func (fun _ _ _ _ -> incr calls; failwith "caller bug"))] in
          check kind (send ~ctrl ent (make cl) == ent);
          check (kind ^ ": stored") (s.v_bytes = session_content 20);
          check_eq (kind ^ ": reads") (string_of_int s.v_reads) "1";
          check (kind ^ ": called") (0 < !calls)) sources);

  add "H22: a progress callback that throws does not cut a put()'s body" (fun r ->
      match write with
      | Some w when Some r = first ->
        let content = String.make 70000 '\007' in
        let file = Filename.concat (tmpdir ()) "up.bin" in
        write_file file content;
        let sources = (if has "stream" then [("stream", fun cl -> stream_of cl content 7000)] else [])
                      @ (if has "fs" then [("path", fun cl -> Sdk_binary.path cl file)] else []) in
        List.iter (fun (kind, make) ->
            let arrived = ref [] in
            let cl = session_client (Func (fun _ args _ _ ->
                arrived := !arrived @ [String.length (body_of (getp (getelem args (Num 1.)) "body"))];
                say 200 [] (Some "{}"))) in
            let (ent, h) = handle cl w in
            check kind (h.bh_put ~ctrl:raising (make cl) == ent);
            check (kind ^ ": one whole body") (!arrived = [70000])) sources
      | _ -> ());

  add "H35: send() lets the caller's stream go, whatever the end" (fun r ->
      if has "stream" then begin
        List.iter (fun status ->
            let s = scripted_session r ~append:(fun _ _ _ _ -> Some { st = status; hs = []; bd = Some "{}" }) in
            let (cl, ent) = scripted_open ~opts:(chunked 1000) r s in
            let (src, closed) = caller_stream cl ~size:session_size session_size in
            ignore (refused (fun () -> send ent src));
            check (string_of_int status ^ ": the caller's stream was kept") (!closed = 1)) [410; 413];
        let unread = scripted_session r ~read:(fun _ -> Some { st = 410; hs = []; bd = Some "{}" }) in
        let (cl, ent) = scripted_open r unread in
        let (src, closed) = caller_stream cl ~size:session_size session_size in
        check_eq "code" (code (fun () -> send ent src)) "binary_session_expired";
        check "the unread stream was kept" (!closed = 1);
        let s = scripted_session r in
        let (cl, ent) = scripted_open ~opts:(chunked 1000) ~size:3000 r s in
        let (src, closed) = caller_stream cl session_size in
        check "resolves to the entity" (send ~opts:(jo [("size", Num 3000.)]) ent src == ent);
        check "3000 stored" (String.length s.v_bytes = 3000);
        check "the longer stream was kept after the send" (!closed = 1)
      end);

  (* A session the server dropped after its first append, and its token. *)
  let dropped r content =
    let s = scripted_session r ~append:(fun s _ _ _ ->
        if 2 = s.v_patches then Some { st = 500; hs = []; bd = Some "{}" } else None) in
    let (_, ent) = scripted_open ~opts:[("session", jo [("chunk", Num 1000.); ("attempts", Num 1.)])] r s in
    ignore (refused (fun () -> send ent (bytes_of content)));
    (s, Sdk_binary.session_token_of_json (Sdk_binary.session_token_json (Sdk_binary.session_token_of ent))) in

  add "H36: a resumed session refuses a source of another size" (fun r ->
      let (s, token) = dropped r (session_content 21) in
      check_eq "offset" (string_of_int token.sk_offset) "1000";
      let again = entity_of (session_client s.v_fetch) r in
      let patches = s.v_patches in
      check_eq "bigger" (code (fun () -> send (Sdk_binary.session_resume again token)
                                  (bytes_of (session_content 21 ^ session_content 21)))) "binary_resume_invalid";
      check_eq "size option" (code (fun () -> send ~opts:(jo [("size", Num 6000.)])
                                       (Sdk_binary.session_resume again token) (bytes_of (session_content 21))))
        "binary_resume_invalid";
      check "no append" (s.v_patches = patches);
      let fresh = scripted_session r in
      let (_, ent) = scripted_open r fresh in
      check_eq "fresh" (code (fun () -> send ~opts:(jo [("size", Num 6000.)]) ent (bytes_of (session_content 21))))
        "binary_source_refused";
      let told = scripted_session r ~read:(fun s ->
          Some { st = 200; hs = [("upload-offset", "0"); ("upload-length", "6000")];
                 bd = Some (record_text "s1" s.v_size 0) }) in
      let (_, opened_) = scripted_open r told in
      check_eq "told" (code (fun () -> send opened_ (bytes_of (session_content 21)))) "binary_source_refused";
      check "no append" (fresh.v_patches + told.v_patches = 0));

  add "H36: a resumed session refuses a source of other content, and takes its own" (fun r ->
      let (s, token) = dropped r (session_content 22) in
      check "sha256" (token.sk_sha256 = Some (sha256_of (String.sub (session_content 22) 0 1000)));
      let again = entity_of (session_client ~opts:(chunked 1000) s.v_fetch) r in
      let patches = s.v_patches in
      check_eq "other content" (code (fun () -> send (Sdk_binary.session_resume again token)
                                         (bytes_of (session_content 23)))) "binary_resume_invalid";
      check "no append" (s.v_patches = patches);
      let resumed = Sdk_binary.session_resume again token in
      check "resolves to the entity" (send resumed (bytes_of (session_content 22)) == resumed);
      check "stored" (s.v_bytes = session_content 22);
      check "the next token" ((Sdk_binary.session_token_of resumed).sk_sha256 = Some (sha256_of (session_content 22))));

  add "H39: a token naming credentials, another scheme or an unlisted origin is refused" (fun r ->
      let token = { sk_entity = r.r_entity; sk_dialect = r.r_dialect; sk_match = [("id", "s1")];
                    sk_offset = 0; sk_size = Some 10; sk_url = None; sk_sha256 = None; sk_refused = None } in
      let ent = entity_of (session_client ~opts:[("hosts", ja [Str "cdn.test"])] listener) r in
      List.iter (fun (what, t) ->
          let e = refused (fun () -> Sdk_binary.session_resume ent t) in
          check_eq what e.err_code "binary_resume_invalid";
          (* This SDK's URL parser keeps userinfo in the host, which the origin
             check would refuse as well: the message tells the two apart. *)
          if what = "userinfo" then check e.err_msg (contains e.err_msg "credentials"))
        [("userinfo", { token with sk_url = Some "http://user:pw@api.test/upload/s1" });
         ("ftp", { token with sk_url = Some "ftp://api.test/upload/s1" });
         ("ftp listed", { token with sk_url = Some "ftp://cdn.test/upload/s1" });
         ("javascript", { token with sk_url = Some "javascript:alert(1)" });
         ("unlisted", { token with sk_url = Some "http://elsewhere.test/upload/s1" });
         ("offset past size", { token with sk_offset = 11 });
         ("digest", { token with sk_sha256 = Some "not a digest" })];
      List.iter (fun url ->
          let next = Sdk_binary.session_resume ent { token with sk_url = Some url } in
          check url ((Sdk_binary.session_token_of next).sk_url = Some url))
        ["http://api.test/upload/s1"; "https://cdn.test/upload/s1"]);

  add "H39: a session whose Location is a query alone keeps the path of its create" (fun r ->
      let s = scripted_session r ~location:"?upload_id=s1" in
      let (_, ent) = scripted_open r s in
      let url = Option.value (Sdk_binary.session_token_of ent).sk_url ~default:"" in
      check_eq "the token's URL" url (List.hd (String.split_on_char '?' s.v_asked) ^ "?upload_id=s1"));

  add "H39: resume() makes the token's URL and record a secret of the client" (fun r ->
      let cl = session_client listener in
      let url = "http://api.test/upload/s1?sig=CAPSIG-r5t6y7u8i9" in
      let id = "CAPID-o9i8u7y6t5" in
      ignore (Sdk_binary.session_resume (entity_of cl r)
                { sk_entity = r.r_entity; sk_dialect = r.r_dialect; sk_match = [("id", id)];
                  sk_offset = 0; sk_size = None; sk_url = Some url; sk_sha256 = None; sk_refused = None });
      let seen = match cl.cl_rootctx with
        | Some root -> jsonify (cl.cl_utility.u_clean root (jo [("url", Str url); ("id", Str id)]))
        | None -> url in
      check seen (not (contains seen "CAPSIG") && not (contains seen id)));

  add "H39: an append limit below the floor is refused; a limit of zero is none" (fun r ->
      if r.r_dialect = "ietf" then
        List.iter (fun (limit, patches) ->
            let s = scripted_session r ~read:(fun s ->
                Some { st = 200; hs = offset_hs s @ [("upload-limit", "max-append-size=" ^ limit)] @ ietf_done r s.v_complete;
                       bd = Some (record_text "s1" s.v_size (String.length s.v_bytes)) }) in
            let (_, ent) = scripted_open ~opts:(chunked 1000) r s in
            if limit = "500" then begin
              let e = conflicted "limit" (fun () -> send ent (bytes_of (session_content 24))) in
              check e.err_msg (contains e.err_msg "500")
            end
            else ignore (send ent (bytes_of (session_content 24)));
            check_eq ("max-append-size=" ^ limit) (string_of_int s.v_patches) (string_of_int patches))
          [("500", 0); ("0", 5)]);

  add "a chunk option of 0 takes the default chunk" (fun r ->
      let s = scripted_session r in
      let (_, ent) = scripted_open ~opts:(chunked 0) r s in
      ignore (send ent (bytes_of (session_content 25)));
      check_eq "appends" (string_of_int s.v_patches) "1";
      check "stored" (s.v_bytes = session_content 25));

  add "a source in a field the operation does not declare binary is refused, unsent" (fun r ->
      let s = scripted_session r in
      let ent = entity_of (session_client s.v_fetch) r in
      check_eq "code" (code (fun () -> ent.e_create ~sources:[("note", bytes_of "x")] (jo [("size", Num 5.)]) Noval))
        "binary_source_refused";
      check "nothing created" (s.v_size = 0));

  add "a source that changes, says more than it has, or is spent is refused" (fun r ->
      match write with
      | Some w when Some r = first ->
        let calls = ref [] in
        let cl = session_client (Func (fun _ args _ _ ->
            calls := !calls @ [String.length (body_of (getp (getelem args (Num 1.)) "body"))];
            say 200 [] (Some "{}"))) in
        if has "stream" then begin
          let more = Sdk_binary.stream cl ~size:3000 (let given = ref false in
                                                     fun () -> if !given then None else (given := true; Some (String.make 4000 'm'))) in
          let e = refused (fun () -> (snd (handle cl w)).bh_put more) in
          check_eq "code" e.err_code "binary_source_refused";
          check e.err_msg (contains e.err_msg "more than the 3000 bytes");
          calls := [];
          let once = stream_of cl (String.make 100 'o') 100 in
          ignore ((snd (handle cl w)).bh_put once);
          check_eq "spent" (code (fun () -> (snd (handle cl w)).bh_put once)) "binary_source_spent";
          check "one body" (!calls = [100])
        end;
        if has "fs" then begin
          let file = Filename.concat (tmpdir ()) "grows.bin" in
          write_file file (String.make 3000 '\001');
          let named = Sdk_binary.path cl file in
          let oc = open_out_gen [Open_append; Open_binary] 0o600 file in
          output_string oc (String.make 10 '\002'); close_out oc;
          let e = refused (fun () -> (snd (handle cl w)).bh_put named) in
          check_eq "code" e.err_code "binary_source_refused";
          check e.err_msg (contains e.err_msg "changed size")
        end
      | _ -> ());

  List.concat_map (fun r ->
      List.filter_map (fun (name, run) ->
          let named = String.length name >= 12 && String.sub name 0 12 = "send() names" in
          if named = has (plugin_of r) || (name = held_arguments && session_args r = []) then None
          else Some (r.r_entity ^ " (" ^ r.r_dialect ^ "): " ^ name, fun () ->
              s_fault := ""; s_patches := []; s_reads := 0;
              run r)) !cases) refs

let run_block label cases =
  let ran = ref 0 and failed = ref 0 in
  List.iter (fun (name, run) ->
      incr ran;
      arrivals := []; fault := ""; served_name := "take.bin"; reads := 0; recorded := [];
      cancels := 0; pulled := 0; calls := 0; defs := []; script := (fun _ _ _ -> Noval);
      match run () with
      | () -> print_endline ("PASS " ^ name)
      | exception e ->
        incr failed;
        print_endline ("FAIL " ^ name ^ " :: " ^ (match e with Check m -> m | e -> Printexc.to_string e)))
    cases;
  Printf.printf "%s %d case(s), %d failed\n%!" label !ran !failed;
  (!ran, !failed)

(* A block that needs what this SDK lacks is left out, and says so once,
   with its counted line at zero. *)
let lacking block why =
  let at = "binary: " ^ (if block = "" then "" else block ^ " ") in
  print_endline (at ^ "skipped, " ^ why);
  print_endline (at ^ "ran 0 case(s), 0 failed")

let no_read = "this SDK declares no binary slot to read"
let no_arguments = "this SDK declares no binary slot that takes an argument outside its path"
let only_sessions = "this SDK declares no binary slot, only upload sessions"

let () =
  let (read, write, multipart) = slots () in
  let read = List.filter reached read in
  let write = List.filter reached write in
  let multipart = List.filter reached multipart in
  s_refs := session_refs ();
  let first l = match l with s :: _ -> Some s | [] -> None in
  (* An upload session drives its entity's own operations, whether or not
     the SDK has a binary slot beside it. *)
  let session () =
    if !s_refs = [] then (lacking "session" "this SDK declares no upload session"; 0)
    else snd (run_block "binary: session ran" (session_cases !s_refs (first write))) in
  (* An SDK with no slot and no upload session has nothing to drive: every
     block skips, and one line says why; the binary lanes require the
     counted lines, so a skip there still fails them. *)
  if read = [] && write = [] && multipart = [] then begin
    if !s_refs = [] then begin
      print_endline "binary: skipped, this SDK declares no binary slot";
      List.iter (fun b -> print_endline ("binary: " ^ b ^ "ran 0 case(s), 0 failed"))
        [""; "store "; "arguments "; "resume "; "session "; "hardening "; "transport "];
      exit 0
    end;
    lacking "" only_sessions;
    lacking "store" no_read;
    lacking "arguments" no_arguments;
    lacking "resume" no_read;
    lacking "hardening" only_sessions;
    lacking "transport" only_sessions;
    let failed = session () in
    cleanup ();
    exit (if failed > 0 then 1 else 0)
  end;
  print_endline ("binary: the listener is a system.fetch in memory: this SDK ships no transport, " ^
                 "so redirects are the supplied fetch's to follow or refuse");
  let all = List.concat_map read_cases read @ List.concat_map write_cases write
            @ List.concat_map multipart_cases multipart @ vector_cases ()
            @ List.concat_map join_cases write @ limit_cases () in
  if all = [] then print_endline "FAIL this SDK has a binary slot to drive: none was found";
  let stored = store_cases read write
               @ (if read <> [] && has "stream" then List.map store_part_case multipart else []) in
  if read <> [] && stored = [] then print_endline "FAIL this SDK has a slot to store: none was found";
  let sfailed = if read = [] then (lacking "store" no_read; 0) else snd (run_block "binary: store ran" stored) in
  let argued = List.concat_map argument_cases (read @ write) in
  let afailed = if argued = [] then (lacking "arguments" no_arguments; 0)
    else snd (run_block "binary: arguments ran" argued) in
  let (_, failed) = run_block "binary: ran" all in
  let hardening = hardening_cases (first read) (first write) (first multipart)
                  @ (match first read with Some r -> resume_hardening_cases r | None -> []) in
  if hardening = [] then print_endline "FAIL this SDK has a binary slot to harden: none was found";
  let (_, hfailed) = run_block "binary: hardening ran" hardening in
  (* This SDK ships no transport: these cases run around a scripted
     system.fetch, and a connection closed early is a body read that fails. *)
  let transport = transport_cases (first read) (first write) (first multipart)
                  @ (match first read with Some r -> resume_transport_cases r @ fault_transport_cases r
                                         | None -> []) in
  if transport = [] then print_endline "FAIL this SDK has a binary slot to send over the wire: none was found";
  let (_, tfailed) = run_block "binary: transport ran" transport in
  let resumed = match first read with Some r -> resume_cases r | None -> [] in
  let unbuilt = resumed = [] && first read <> None && has "fs" in
  if unbuilt then print_endline "FAIL this SDK has a save() to resume: no resume case was built";
  let rfailed = if read = [] then (lacking "resume" no_read; 0) else snd (run_block "binary: resume ran" resumed) in
  let sessfailed = session () in
  cleanup ();
  exit (if all = [] || (read <> [] && stored = []) || hardening = [] || transport = []
           || failed > 0 || sfailed > 0 || afailed > 0 || hfailed > 0 || tfailed > 0 || unbuilt || rfailed > 0
           || sessfailed > 0 then 1 else 0)

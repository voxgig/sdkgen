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

let plugins = Sdk_config.binary_plugins ()

let has name =
  List.exists (function
      | Stream_plugin _ -> name = "stream"
      | Fs_plugin _ -> name = "fs"
      | Digest_plugin _ -> name = "digest") plugins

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
        answer 206 [("content-range", Str (Printf.sprintf "bytes %d-%d/%d" start stop size));
                    ("content-length", Str (string_of_int (String.length part)))] ("body", Str part)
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

let params (point : value) : (string * value) list =
  match getp point "parts" with
  | List r -> List.filter_map (function
      | Str p when String.length p > 2 && p.[0] = '{' -> Some (String.sub p 1 (String.length p - 2), Str "p1")
      | _ -> None) !r
  | _ -> []

let url_of (point : value) : string =
  match getp point "parts" with
  | List r -> "/" ^ String.concat "/" (List.map (function
      | Str p when String.length p > 0 && p.[0] = '{' -> "p1" | Str p -> p | _ -> "") !r)
  | _ -> "/"

let action (point : value) = match getp (getp point "select") "$action" with Str a -> a | _ -> ""

let select (point : value) = match action point with "" -> [] | a -> [("$action", Str a)]

let slots () =
  let entities = getp (Sdk_config.make_config ()) "entity" in
  let read = ref [] and write = ref [] and multipart = ref [] in
  List.iter (fun ename ->
      let ops = getp (getp entities ename) "op" in
      List.iter (fun op ->
          let pts = match getp (getp ops op) "points" with List r -> !r | _ -> [] in
          List.iter (fun point ->
              let s = { s_entity = ename; s_slot = action point; s_op = op; s_point = point; s_url = url_of point } in
              let res = getp point "response" and body = getp point "body" in
              if op = "load" && getp res "kind" = Str "raw" && getp res "binary" = Bool true then
                read := !read @ [s];
              if List.mem op ["update"; "patch"; "create"] && getp body "kind" = Str "raw"
                 && getp body "binary" = Bool true
                 && not (List.exists (fun w -> w.s_entity = ename && w.s_slot = s.s_slot) !write) then
                write := !write @ [s];
              if List.mem op ["create"; "update"; "patch"] && getp body "kind" = Str "multipart"
                 && (match getp body "fields" with
                     | List r -> List.exists (fun f -> getp f "binary" = Bool true) !r | _ -> false) then
                multipart := !multipart @ [s]) pts)
        (List.sort compare (keysof ops)))
    (List.sort compare (keysof entities));
  points := List.map (fun s -> (s.s_url, s.s_point)) (!read @ !write);
  (!read, !write, !multipart)

let client ?(opts = []) ?(sdk = []) () : sdk_client =
  Sdk_client.make (jo ([("base", Str "http://listener.test"); ("system", jo [("fetch", fetch)]);
                        ("feature", jo [("binary", jo (("active", Bool true) :: opts))])] @ sdk))

let handle (cl : sdk_client) (s : slot) : entity_obj * binary_handle =
  match Sdk_client.entity cl s.s_entity Noval with
  | Some ent ->
    ent.e_data_set (jo (params s.s_point));
    ent.e_match_set (jo (params s.s_point));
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
  let dir = Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "binary-test-%06x" (Random.State.bits st land 0xffffff)) in
  Unix.mkdir dir 0o700;
  made := dir :: !made;
  dir

let cleanup () =
  List.iter (fun dir ->
      (try Array.iter (fun f -> try Unix.unlink (Filename.concat dir f) with _ -> ()) (Sys.readdir dir)
       with _ -> ());
      try Unix.rmdir dir with _ -> ()) !made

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

  add "past maxBuffer is refused in memory, before a byte is read" (fun () ->
      let (_, h) = handle (client ~sdk:[("maxBuffer", Num 100.)] ()) s in
      check_eq "code" (code (fun () -> h.bh_bytes ())) "binary_too_large";
      check "no chunk read" (!reads = 0));

  add "past maxBuffer with no declared length is refused as it arrives" (fun () ->
      fault := "chunked";
      let (_, h) = handle (client ~sdk:[("maxBuffer", Num 100.)] ()) s in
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

  add "requireDigest refuses a file with no digest" (fun () ->
      fault := "nodigest";
      let (_, h) = handle (client ~opts:[("requireDigest", Bool true)] ()) s in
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

    add "an undeclared length past maxBytes fails, and leaves no partial file" (fun () ->
        fault := "chunked";
        let dir = tmpdir () in
        let (_, h) = handle (client ~opts:[("maxBytes", Num 100.)] ()) s in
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
  if not (has "fs" || has "stream") then []
  else begin
    let fieldname = match getp (getp s.s_point "body") "fields" with
      | List r -> (match List.find_opt (fun f -> getp f "binary" = Bool true) !r with
          | Some f -> get_str_d f "name" "" | None -> "")
      | _ -> "" in
    let content = "part\000\255" ^ label in
    [(label ^ ": a multipart body streams its file part", fun () ->
         let cl = client () in
         let src =
           if has "fs" then begin
             let path = Filename.concat (tmpdir ()) "part.bin" in
             write_file path content;
             Sdk_binary.path cl ~type_:"application/octet-stream" path
           end
           else
             let q = ref [content] in
             Sdk_binary.stream cl ~name:"part.bin" (fun () -> match !q with [] -> None | c :: r -> q := r; Some c) in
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
  end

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
  Sdk_client.make (jo ([("base", Str "http://listener.test"); ("system", jo [("fetch", fetch)]);
                        ("feature", jo [("binary", jo [("active", Bool true); ("connect", Num 5000.); ("idle", Num 5000.)])])] @ sdk))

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
    add "a source's own failure wins over the transport's" (fun () ->
        let cl = join_client (recording (fun d -> pull (getp d "body"))) in
        let (_, h) = handle cl s in
        let first = ref true in
        let src = Sdk_binary.stream cl (fun () ->
            if !first then (first := false; Some (String.make 65536 'x'))
            else failwith "the source broke mid-send") in
        let e = refused (fun () -> h.bh_put src) in
        check ("message: " ^ e.err_msg) (contains e.err_msg "the source broke mid-send"));
    add "a stream source moves past maxBuffer" (fun () ->
        arrivals := [];
        let cl = join_client ~sdk:[("maxBuffer", Num 1024.)] (recording (fun d -> pull (getp d "body"))) in
        let (_, h) = handle cl s in
        ignore (h.bh_put (Sdk_binary.stream cl (chunks 64 512)));
        check "arrived" (String.length (first_arrival ()).a_body = 32768))
  end;
  if has "fs" then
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
        | [] -> raise (Check "nothing sent"));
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
  Sdk_client.make (jo [("base", Str "http://limits.test"); ("system", jo [("fetch", limit_fetch)]);
                       ("feature", jo ([("binary", jo (("now", now) :: opts))]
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
  Sdk_client.test_with (jo [("entity", records); ("binary", seeds)])
    (jo [("feature", jo [("binary", jo [("active", Bool true)])])])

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
              check_eq "read back" (rh.bh_bytes ()) "two chunks"))
    writes;
  !out

let run_block label cases =
  let ran = ref 0 and failed = ref 0 in
  List.iter (fun (name, run) ->
      incr ran;
      arrivals := []; fault := ""; served_name := "take.bin"; reads := 0; recorded := [];
      match run () with
      | () -> print_endline ("PASS " ^ name)
      | exception e ->
        incr failed;
        print_endline ("FAIL " ^ name ^ " :: " ^ (match e with Check m -> m | e -> Printexc.to_string e)))
    cases;
  Printf.printf "%s %d case(s), %d failed\n%!" label !ran !failed;
  (!ran, !failed)

let () =
  let (read, write, multipart) = slots () in
  (* An SDK need not declare a binary slot; the binary lanes require the
     counted lines, so a skip there still fails them. *)
  if read = [] && write = [] && multipart = [] then begin
    print_endline "binary: skipped, this SDK declares no binary slot";
    exit 0
  end;
  print_endline ("binary: the listener is a system.fetch in memory: this SDK ships no transport, " ^
                 "so redirects are the supplied fetch's to follow or refuse");
  let all = List.concat_map read_cases read @ List.concat_map write_cases write
            @ List.concat_map multipart_cases multipart @ vector_cases ()
            @ List.concat_map join_cases write @ limit_cases () in
  if all = [] then print_endline "FAIL this SDK has a binary slot to drive: none was found";
  let stored = store_cases read write in
  let (sran, sfailed) = run_block "binary: store ran" stored in
  let (ran, failed) = run_block "binary: ran" all in
  cleanup ();
  exit (if all = [] || stored = [] || failed > 0 || sfailed > 0 || sran = 0 || ran = 0 then 1 else 0)

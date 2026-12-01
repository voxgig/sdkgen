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
        check_eq "code" e.err_code "binary_source_refused";
        check ("message: " ^ e.err_msg) (contains e.err_msg "The stream source failed while it was sent (");
        check ("its own text: " ^ e.err_msg) (not (contains e.err_msg "the source broke mid-send")));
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

let scripted = Func (fun _ args _ _ ->
    let url = match getelem args (Num 0.) with Str u -> u | _ -> "" in
    let def = getelem args (Num 1.) in
    incr calls;
    defs := !defs @ [(url, def)];
    !script !calls url def)

let sclient ?(opts = []) ?(sdk = []) () : sdk_client =
  Sdk_client.make (jo ([("base", Str "http://api.test"); ("system", jo [("fetch", scripted)]);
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
             let (_, h) = handle (sclient ~opts:[("maxBytes", v)] ()) r in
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
         let (_, h) = handle (sclient ()) r in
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
         let (_, h) = handle (sclient ()) r in
         released "304" (fun () -> reply ~status:304 media ["x"]) (fun () -> ignore (h.bh_bytes ()));
         released "a wrong type" (fun () -> reply "text/html" ["x"]) (fun () -> ignore (h.bh_bytes ()));
         released "a 500" (fun () -> reply ~status:500 media ["x"]) (fun () -> ignore (h.bh_bytes ()));
         released "a body that breaks" (fun () -> reply ~broken:"reset" media ["x"]) (fun () -> ignore (h.bh_bytes ()));
         released "a range ignored" (fun () -> reply ~headers:[("content-length", "100")] media ["x"])
           (fun () -> ignore (h.bh_bytes ~opts:(jo [("range", jo [("start", Num 0.); ("length", Num 10.)])]) ()));
         if has "stream" then
           released "stream() cancelled" (fun () -> reply media ["a"; "b"; "c"])
             (fun () -> let rd = h.bh_stream () in ignore (rd.br_read ()); rd.br_cancel ()));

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
             let cl = Sdk_client.make (jo [("base", Str "http://api.test"); ("system", jo [("fetch", scripted)]);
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
         let (_, h) = handle (sclient ~opts:[("identity", Bool false); ("requireDigest", Bool true)] ()) r in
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

     if has "fs" then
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
           end);

     add "H22 B10: a progress callback that throws never changes a put; info() has the bytes sent" (fun () ->
         script := reads_body;
         let (ent, h) = handle (sclient ()) w in
         check "entity" (h.bh_put ~ctrl:raising (Sdk_binary.bytes content) == ent);
         check "size" ((info_of h).ti_size = Some (String.length content)));

     add "B10: a put the store answers counts the bytes sent" (fun () ->
         let cl = Sdk_client.test_with (jo [("entity", jo [(w.s_entity, jo [("p1", jo (params w.s_point))])])])
             (jo [("feature", jo [("binary", jo [("active", Bool true)])])]) in
         let (_, h) = handle cl w in
         ignore (h.bh_put (Sdk_binary.bytes content));
         check "size" ((info_of h).ti_size = Some (String.length content))));

  (match m with
   | None -> ()
   | Some m when has "fs" || has "stream" ->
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
         check "as a GET" (get_str_d (snd (List.nth !defs 1)) "method" "" = "GET"))
   | Some _ -> ());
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
           let (_, h) = handle (sclient ()) r in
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

     add "H30: the idle limit times the network, not a reader that waits" (fun () ->
         let clock = ref 0. in
         let cl = Sdk_client.make (jo [("base", Str "http://api.test"); ("system", jo [("fetch", scripted)]);
                                       ("feature", jo [("binary", jo [("active", Bool true); ("idle", Num 200.);
                                                                      ("now", Func (fun _ _ _ _ -> Num !clock))])])]) in
         let chunks () = List.init 4 (fun _ -> String.make 50000 'i') in
         script := (fun _ _ _ -> reply media (chunks ()));
         let (_, h) = handle cl r in
         if has "stream" then begin
           let rd = h.bh_stream () in
           let n = ref 0 in
           let rec go () = match rd.br_read () with Some c -> n := !n + String.length c; clock := !clock +. 300.; go () | None -> () in
           go ();
           check "stream" (!n = 200000);
           let n = ref 0 in
           ignore (h.bh_pipe (Sink_fn (fun c -> n := !n + String.length c; clock := !clock +. 300.)));
           check "pipe" (!n = 200000);
           let rd = h.bh_stream () in
           clock := !clock +. 500.;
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
                      | c :: t -> q := t; if List.length t = 2 then clock := !clock +. 300.; Str c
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
  let first l = match l with s :: _ -> Some s | [] -> None in
  let hardening = hardening_cases (first read) (first write) (first multipart) in
  if hardening = [] then print_endline "FAIL this SDK has a binary slot to harden: none was found";
  let (hran, hfailed) = run_block "binary: hardening ran" hardening in
  (* This SDK ships no transport: these cases run around a scripted
     system.fetch, and a connection closed early is a body read that fails. *)
  let transport = transport_cases (first read) (first write) (first multipart) in
  if transport = [] then print_endline "FAIL this SDK has a binary slot to send over the wire: none was found";
  let (tran, tfailed) = run_block "binary: transport ran" transport in
  cleanup ();
  exit (if all = [] || stored = [] || failed > 0 || sfailed > 0 || sran = 0 || ran = 0
           || hran = 0 || hfailed > 0 || tran = 0 || tfailed > 0 then 1 else 0)

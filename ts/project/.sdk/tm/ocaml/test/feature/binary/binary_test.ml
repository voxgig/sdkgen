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
      check "etag" ((info_of h).ti_etag = Some "\"v2\""));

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

let () =
  print_endline "binary: the listener is a system.fetch in memory: this SDK ships no transport";
  let (read, write, multipart) = slots () in
  let all = List.concat_map read_cases read @ List.concat_map write_cases write
            @ List.concat_map multipart_cases multipart @ vector_cases () in
  let ran = ref 0 and failed = ref 0 in
  if all = [] then print_endline "FAIL this SDK has a binary slot to drive: none was found";
  List.iter (fun (name, run) ->
      incr ran;
      arrivals := []; fault := ""; served_name := "take.bin"; reads := 0;
      match run () with
      | () -> print_endline ("PASS " ^ name)
      | exception e ->
        incr failed;
        print_endline ("FAIL " ^ name ^ " :: " ^ (match e with Check m -> m | e -> Printexc.to_string e)))
    all;
  cleanup ();
  Printf.printf "binary: ran %d case(s), %d failed\n%!" !ran !failed;
  exit (if all = [] || !failed > 0 then 1 else 0)

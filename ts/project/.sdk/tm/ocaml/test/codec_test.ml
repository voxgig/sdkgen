(* ProjectName SDK codec suite: every form, multipart and raw point, found in
 * the client's own config, driven through a real entity operation against a
 * local listener on its own thread. The SDK ships no transport, so
 * system.fetch here speaks HTTP/1.1 to the listener over a socket. *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers

(* ---- the listener ---- *)

type arrival = { a_method : string; a_path : string; a_headers : (string * string) list;
                 a_body : string }

type answer = { an_status : int; an_type : string; an_body : string }

(* Clients of options written where the generator sets them, at this SDK's model paths. *)
let make_client (opts : value) : sdk_client = Sdk_client.make (Testutil.at_path opts)

let test_client (testopts : value) (opts : value) : sdk_client =
  Sdk_client.test_with testopts (Testutil.at_path opts)

let lock = Mutex.create ()
let arrivals : arrival list ref = ref []
let current = ref { an_status = 200; an_type = "application/json"; an_body = "" }

let read_all (fd : Unix.file_descr) : string =
  let b = Buffer.create 1024 and chunk = Bytes.create 4096 in
  let rec go () =
    match Unix.read fd chunk 0 4096 with
    | 0 -> ()
    | n -> Buffer.add_subbytes b chunk 0 n; go () in
  (try go () with Unix.Unix_error _ -> ());
  Buffer.contents b

let find (hay : string) (needle : string) (from : int) : int option =
  let n = String.length needle in
  let rec go i =
    if i + n > String.length hay then None
    else if String.sub hay i n = needle then Some i else go (i + 1) in
  go from

(* The head lines and the body of an HTTP message, by its content length. *)
let split_message (fd : Unix.file_descr) : string list * string =
  let b = Buffer.create 1024 and chunk = Bytes.create 4096 in
  let rec head () =
    match find (Buffer.contents b) "\r\n\r\n" 0 with
    | Some at -> at
    | None ->
      (match Unix.read fd chunk 0 4096 with
       | 0 -> failwith "the message ended in its head"
       | n -> Buffer.add_subbytes b chunk 0 n; head ()) in
  let at = head () in
  let text = Buffer.contents b in
  let lines = String.split_on_char '\n' (String.sub text 0 at)
              |> List.map (fun l -> String.trim l) in
  let length = List.fold_left (fun acc l ->
      match String.index_opt l ':' with
      | Some i when String.lowercase_ascii (String.sub l 0 i) = "content-length" ->
        int_of_string (String.trim (String.sub l (i + 1) (String.length l - i - 1)))
      | _ -> acc) 0 lines in
  let body = Buffer.create length in
  Buffer.add_string body (String.sub text (at + 4) (String.length text - at - 4));
  while Buffer.length body < length do
    match Unix.read fd chunk 0 4096 with
    | 0 -> failwith "the message ended in its body"
    | n -> Buffer.add_subbytes body chunk 0 n
  done;
  (lines, Buffer.contents body)

let header_pairs (lines : string list) : (string * string) list =
  List.filter_map (fun l ->
      match String.index_opt l ':' with
      | Some i -> Some (String.lowercase_ascii (String.sub l 0 i),
                        String.trim (String.sub l (i + 1) (String.length l - i - 1)))
      | None -> None) lines

let serve (sock : Unix.file_descr) : unit =
  while true do
    let (fd, _) = Unix.accept sock in
    (try
       let (lines, body) = split_message fd in
       let first = match lines with l :: _ -> String.split_on_char ' ' l | [] -> [] in
       let (meth, path) = match first with m :: p :: _ -> (m, p) | _ -> ("", "") in
       Mutex.lock lock;
       arrivals := !arrivals @ [{ a_method = meth; a_path = path;
                                  a_headers = header_pairs (List.tl lines); a_body = body }];
       let a = !current in
       Mutex.unlock lock;
       let out = Printf.sprintf "HTTP/1.1 %d OK\r\ncontent-type: %s\r\ncontent-length: %d\r\nconnection: close\r\n\r\n%s"
           a.an_status a.an_type (String.length a.an_body) a.an_body in
       ignore (Unix.write_substring fd out 0 (String.length out))
     with _ -> ());
    Unix.close fd
  done

let listen () : int =
  let sock = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in
  Unix.setsockopt sock Unix.SO_REUSEADDR true;
  Unix.bind sock (Unix.ADDR_INET (Unix.inet_addr_loopback, 0));
  Unix.listen sock 16;
  ignore (Thread.create serve sock);
  match Unix.getsockname sock with Unix.ADDR_INET (_, port) -> port | _ -> 0

(* ---- system.fetch over the socket ---- *)

let fetch (port : int) : value =
  Func (fun _ args _ _ ->
      let url = match getelem args (Num 0.) with Str s -> s | _ -> "" in
      let def = getelem args (Num 1.) in
      let path = match find url "://" 0 with
        | Some i -> (match String.index_from_opt url (i + 3) '/' with
            | Some j -> String.sub url j (String.length url - j)
            | None -> "/")
        | None -> url in
      let body = match getp def "body" with Str s -> s | Noval | Null -> "" | v -> json_encode v in
      let headers = getp def "headers" in
      let head = Buffer.create 256 in
      Buffer.add_string head (get_str_d def "method" "GET" ^ " " ^ path ^ " HTTP/1.1\r\n");
      Buffer.add_string head ("host: 127.0.0.1:" ^ string_of_int port ^ "\r\n");
      List.iter (fun k ->
          match getp headers k with
          | Str v -> Buffer.add_string head (k ^ ": " ^ v ^ "\r\n")
          | _ -> ()) (keysof headers);
      Buffer.add_string head ("content-length: " ^ string_of_int (String.length body) ^
                              "\r\nconnection: close\r\n\r\n");
      let fd = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in
      Unix.setsockopt_float fd Unix.SO_RCVTIMEO 10.;
      Unix.connect fd (Unix.ADDR_INET (Unix.inet_addr_loopback, port));
      let msg = Buffer.contents head ^ body in
      ignore (Unix.write_substring fd msg 0 (String.length msg));
      let (lines, rbody) = Fun.protect ~finally:(fun () -> Unix.close fd)
          (fun () -> split_message fd) in
      let status = match lines with
        | l :: _ -> (match String.split_on_char ' ' l with _ :: c :: _ -> int_of_string c | _ -> 0)
        | [] -> 0 in
      let rheaders = empty_map () in
      List.iter (fun (k, v) -> setp rheaders k (Str v)) (header_pairs (List.tl lines));
      jo [("status", vint_of status); ("statusText", Str "OK"); ("headers", rheaders);
          ("body", Str rbody);
          ("json", Func (fun _ _ _ _ -> if rbody = "" then Noval else Sdk_json.json_read rbody))])

(* ---- the cases ---- *)

let content (name : string) : string = "file:" ^ name ^ "\000\255\r\n--"

let named (list : value) : string list =
  match list with
  | List r -> List.filter_map (function Str n -> Some n | p -> (match getp p "name" with Str n -> Some n | _ -> None)) !r
  | _ -> []

(* Headers that state a transfer's length, coding, range or condition. A value of a
   test's own there would spoil it, so a point that requires one goes without. *)
let transfer_headers = ["accept-encoding"; "content-length"; "if-match"; "if-none-match"; "if-range"; "range"; "transfer-encoding"]

(* A value for each path parameter a point names and each field its selector
   requires; every call on a point is given these. *)
let params (point : value) : (string * value) list =
  let headers = match getp (getp point "args") "header" with List r -> !r | _ -> [] in
  let gone = List.filter_map (fun arg ->
      let name = get_str_d arg "name" "" in
      let wire = match getp arg "orig" with Str o when o <> "" -> o | _ -> name in
      if List.mem (String.lowercase_ascii wire) transfer_headers then Some name else None) headers in
  List.fold_left (fun acc n -> if List.mem n gone || List.mem_assoc n acc then acc else acc @ [(n, Str "p1")]) []
    (named (getp (getp point "args") "params") @ named (getp (getp point "select") "exist"))

let action (point : value) : string option =
  match getp (getp point "select") "$action" with Str a -> Some a | _ -> None

let points_of (ops : value) (op : string) : value list =
  match getp (getp ops op) "points" with List r -> !r | _ -> []

(* The transfer header a call must give to reach an endpoint. The suite has no value for
   one, so it leaves the endpoint out and says so. A call reaches its operation's only
   endpoint, and the only one without an action, whatever it lacks. *)
let transfer_header (ops : value) (op : string) (point : value) : string option =
  let rivals = List.filter (fun p -> action point <> None || action p = None) (points_of ops op) in
  let exist = named (getp (getp point "select") "exist") in
  if List.length rivals < 2 then None
  else List.find_map (fun arg ->
      let name = get_str_d arg "name" "" in
      let wire = match getp arg "orig" with Str o when o <> "" -> o | _ -> name in
      if List.mem name exist && List.mem (String.lowercase_ascii wire) transfer_headers then Some wire else None)
      (match getp (getp point "args") "header" with List r -> !r | _ -> [])

(* An operation's endpoints, less those left out. *)
let reachable (ops : value) (op : string) : value list =
  List.filter (fun p -> transfer_header ops op p = None) (points_of ops op)

let write_ops = ["create"; "update"; "patch"]

let label_of (ename : string) (op : string) (point : value) : string =
  ename ^ "." ^ op ^ (match action point with Some a -> ":" ^ a | None -> "")

let is_coded (side : value) : bool = List.mem (get_str_d side "kind" "") ["form"; "multipart"; "raw"]

(* Every endpoint whose body or answer is no JSON, and whether the suite drives it: it
   sends the body of a write and reads the answer of a load. *)
let coded () : (string * bool) list =
  let entities = getp (Sdk_config.make_config ()) "entity" in
  List.concat_map (fun ename ->
      let ops = getp (getp entities ename) "op" in
      List.concat_map (fun op ->
          List.filter_map (fun point ->
              let sends = is_coded (getp point "body") and answers = is_coded (getp point "response") in
              if sends || answers then
                Some (label_of ename op point, (sends && List.mem op write_ops) || (answers && op = "load"))
              else None) (points_of ops op))
        (List.sort compare (keysof ops)))
    (List.sort compare (keysof entities))

(* The label of each endpoint left out with a line that names it. *)
let left_out () : (string * string) list =
  let entities = getp (Sdk_config.make_config ()) "entity" in
  List.concat_map (fun ename ->
      let ops = getp (getp entities ename) "op" in
      List.concat_map (fun op ->
          List.filter_map (fun point ->
              match transfer_header ops op point with
              | Some wire when is_coded (getp point "body") || is_coded (getp point "response") ->
                let label = label_of ename op point in
                Some (label, "codec: " ^ label ^ " left out, its endpoint requires " ^ wire)
              | _ -> None) (points_of ops op))
        (List.sort compare (keysof ops)))
    (List.sort compare (keysof entities))

let raw_binary (side : value) : bool = getp side "kind" = Str "raw" && getp side "binary" = Bool true

let config_points (ename : string) (op : string) : value list =
  let ops = getp (getp (getp (Sdk_config.make_config ()) "entity") ename) "op" in
  match getp (getp ops op) "points" with List r -> !r | _ -> []

let has_slot (ename : string) (point : value) : bool =
  action point <> None
  || List.exists (fun p -> raw_binary (getp p "response") && action p = None) (config_points ename "load")

(* Whether a point of op moves the bytes of the slot named by its action, as
   the generator derives slots: a load point answering raw bytes is a read; a
   create, update or patch point taking raw bytes is the slot's write when op
   is the first of update, patch and create to have one, and an unnamed one
   only beside an unnamed read. Every block reads slots here. *)
let slot_of (ename : string) (op : string) (point : value) : bool =
  if op = "load" then raw_binary (getp point "response")
  else raw_binary (getp point "body") && has_slot ename point
       && List.find_opt (fun o ->
              List.exists (fun p -> raw_binary (getp p "body") && action p = action point) (config_points ename o))
            ["update"; "patch"; "create"] = Some op

let select (point : value) : (string * value) list =
  match action point with Some a -> [("$action", Str a)] | None -> []

exception Check of string

let check (what : string) (ok : bool) = if not ok then raise (Check what)

let check_eq (what : string) (got : string) (want : string) =
  if got <> want then raise (Check (what ^ ": got " ^ String.escaped got ^ ", want " ^ String.escaped want))

type expect = EValue of string * string | EFile of string * string * string * string

(* The part of a file's name that is sent, after its last separator. *)
let base_name (name : string) : string =
  let after sep s = match String.rindex_opt s sep with
    | Some i -> String.sub s (i + 1) (String.length s - i - 1)
    | None -> s in
  after '\\' (after '/' name)

(* The data a form or multipart point is sent, the sources beside it, and
 * the parts it must arrive as. *)
let plan (body : value) =
  let form = getp body "kind" = Str "form" in
  let fields = match getp body "fields" with List r -> !r | _ -> [] in
  List.fold_left (fun (data, sources, expect) f ->
      let n = get_str_d f "name" "" in
      if getp f "binary" = Bool true then begin
        let type_ = if form then None
          else Some (match getp f "media" with Str m -> m | _ -> "application/octet-stream") in
        let src = Sdk_binary.bytes ~name:("/local/dir/" ^ n ^ ".bin") ?type_ (content n) in
        (data, sources @ [(n, src)],
         expect @ [if form then EValue (n, content n)
                   else EFile (n, content n, base_name n ^ ".bin", Option.value type_ ~default:"")])
      end
      else if getp f "style" = Str "deepObject" then
        if getp f "list" = Bool true then
          (data @ [(n, ja [Str "a"; Str "b c"])], sources,
           expect @ [EValue (n ^ "[]", "a"); EValue (n ^ "[]", "b c")])
        else
          (data @ [(n, jo [("a", Str "b c"); ("d", ja [jo [("e", ja [Str "f"])]])])], sources,
           expect @ [EValue (n ^ "[a]", "b c"); EValue (n ^ "[d][0][e][]", "f")])
      else if getp f "list" = Bool true then
        (data @ [(n, ja [Str "a"; Str "b c"])], sources,
         expect @ [EValue (n, "a"); EValue (n, "b c")])
      else match getp f "join" with
        | Str sep ->
          (data @ [(n, ja [Str "a"; Str "b"])], sources, expect @ [EValue (n, "a" ^ sep ^ "b")])
        | _ ->
          let v = "v\"" ^ n ^ "\r\n" in
          (data @ [(n, Str v)], sources, expect @ [EValue (n, v)]))
    ([], [], []) fields

let unescape_form (s : string) : string =
  let b = Buffer.create (String.length s) in
  let i = ref 0 in
  while !i < String.length s do
    (match s.[!i] with
     | '+' -> Buffer.add_char b ' '
     | '%' -> Buffer.add_char b (Char.chr (int_of_string ("0x" ^ String.sub s (!i + 1) 2))); i := !i + 2
     | c -> Buffer.add_char b c);
    incr i
  done;
  Buffer.contents b

let form_items (body : string) : expect list =
  if body = "" then []
  else List.map (fun pair ->
      match String.index_opt pair '=' with
      | Some i -> EValue (unescape_form (String.sub pair 0 i),
                          unescape_form (String.sub pair (i + 1) (String.length pair - i - 1)))
      | None -> EValue (unescape_form pair, "")) (String.split_on_char '&' body)

let between (s : string) (pre : string) (post : char) : string option =
  match find s pre 0 with
  | Some i ->
    let at = i + String.length pre in
    let stop = match String.index_from_opt s at post with Some j -> j | None -> String.length s in
    Some (String.sub s at (stop - at))
  | None -> None

let multipart_items (arrived : arrival) : expect list =
  let ctype = Option.value (List.assoc_opt "content-type" arrived.a_headers) ~default:"" in
  let bnd = match between ctype "boundary=" ';' with Some b -> b | None -> raise (Check ("no boundary in " ^ ctype)) in
  let body = arrived.a_body in
  let close = "--" ^ bnd ^ "--\r\n" in
  check "the body closes" (String.length body >= String.length close &&
                           String.sub body (String.length body - String.length close)
                             (String.length close) = close);
  let delim = "--" ^ bnd in
  let rec chunks from acc =
    match find body delim from with
    | Some i ->
      let next = i + String.length delim in
      (match find body delim next with
       | Some j -> chunks j (acc @ [String.sub body next (j - next)])
       | None -> acc)
    | None -> acc in
  List.map (fun chunk ->
      let at = match find chunk "\r\n\r\n" 0 with Some a -> a | None -> raise (Check "a part has no head") in
      let head = String.sub chunk 2 (at - 2) in
      let part = String.sub chunk (at + 4) (String.length chunk - at - 6) in
      let name = match between head "name=\"" '"' with Some n -> n | None -> raise (Check "no name") in
      match between head "filename=\"" '"' with
      | None -> EValue (name, part)
      | Some file ->
        EFile (name, part, file, Option.value (between head "Content-Type: " '\r') ~default:""))
    (chunks 0 [])

let item_name = function EValue (n, _) | EFile (n, _, _, _) -> n

let show = function
  | EValue (n, v) -> n ^ "=" ^ String.escaped v
  | EFile (n, v, f, t) -> n ^ "=<" ^ f ^ " " ^ t ^ " " ^ String.escaped v ^ ">"

let check_items (got : expect list) (want : expect list) =
  let got = List.filter (fun g -> List.exists (fun w -> item_name w = item_name g) want) got in
  check_eq "parts" (String.concat "; " (List.map show got)) (String.concat "; " (List.map show want))

let run_op (ent : entity_obj) (op : string) ?sources (data : value) : entity_obj =
  match op with
  | "create" -> ent.e_create ?sources data Noval
  | "update" -> ent.e_update ?sources data Noval
  | "patch" -> ent.e_patch ?sources data Noval
  | "load" -> ent.e_load data Noval
  | other -> raise (Check ("no op " ^ other))

let answer (a : answer) = Mutex.lock lock; current := a; Mutex.unlock lock

let arrived () : arrival =
  Mutex.lock lock;
  let all = !arrivals in
  Mutex.unlock lock;
  match List.rev all with a :: _ -> a | [] -> raise (Check "nothing arrived")

let json_answer = { an_status = 200; an_type = "application/json"; an_body = "{\"id\":\"p1\"}" }

let at_params (ent : entity_obj) (point : value) =
  ent.e_data_set (jo (params point));
  ent.e_match_set (jo (params point))

(* An upload session's append is its driver's, not a slot: the generator
   marks a session entity, and the scans below leave it out. *)
let session_entity (ename : string) : bool =
  match Sdk_client.entity (make_client (jo [("base", Str "http://probe.test"); ("auth", Testutil.auth_off ())])) ename Noval with
  | Some ent -> ent.e_session <> None
  | None -> false

let cases (client : unit -> sdk_client) : (string * (unit -> unit)) list =
  let config = Sdk_config.make_config () in
  let entities = getp config "entity" in
  List.concat_map (fun ename ->
      let ops = getp (getp entities ename) "op" in
      List.concat_map (fun opname ->
          List.concat_map (fun point ->
              let label = label_of ename opname point in
              let entity () = match Sdk_client.entity (client ()) ename Noval with
                | Some e -> e
                | None -> raise (Check ("no entity " ^ ename)) in
              let rb = getp point "body" and rs = getp point "response" in
              let writes = List.mem opname write_ops in
              let kind = get_str_d rb "kind" "" in
              let encoded =
                if writes && (kind = "form" || kind = "multipart") then
                  [(label ^ " sends a " ^ kind ^ " body", fun () ->
                       let (data, sources, expect) = plan rb in
                       answer json_answer;
                       let ent = entity () in
                       ignore (run_op ent opname ~sources (jo (params point @ select point @ data)));
                       let a = arrived () in
                       if kind = "form" then begin
                         check_eq "content-type"
                           (Option.value (List.assoc_opt "content-type" a.a_headers) ~default:"")
                           (get_str_d rb "media" "");
                         check_items (form_items a.a_body) expect
                       end
                       else check_items (multipart_items a) expect)]
                else [] in
              let raw_sent =
                if writes && kind = "raw" && not (session_entity ename) then
                  let binary = getp rb "binary" = Bool true in
                  [(label ^ " sends a raw " ^ (if binary then "binary" else "text") ^ " body", fun () ->
                       answer json_answer;
                       let ent = entity () in
                       at_params ent point;
                       if binary then begin
                         let src = Sdk_binary.bytes ?type_:(get_str rb "media") (content label) in
                         let got =
                           if slot_of ename opname point then (ent.e_binary (action point)).bh_put src
                           else run_op ent opname ~sources:[(Sdk_binary.raw_body_key, src)]
                               (jo (params point @ select point)) in
                         check "resolves to the entity" (got == ent);
                         check_eq "body" (arrived ()).a_body (content label)
                       end
                       else begin
                         let text = "text \"" ^ label ^ "\"\n" in
                         ignore (run_op ent opname (jo (select point @ [("$body", Str text)])));
                         check_eq "body" (arrived ()).a_body text
                       end;
                       check_eq "content-type"
                         (Option.value (List.assoc_opt "content-type" (arrived ()).a_headers) ~default:"")
                         (get_str_d rb "media" ""))]
                else [] in
              let raw_read =
                if opname = "load" && get_str_d rs "kind" "" = "raw" then
                  let binary = getp rs "binary" = Bool true in
                  [(label ^ " reads a raw " ^ (if binary then "binary" else "text") ^ " body", fun () ->
                       let ent = entity () in
                       at_params ent point;
                       let media = get_str_d rs "media" "" in
                       if binary then begin
                         answer { an_status = 200; an_type = media; an_body = content label };
                         check_eq "bytes" ((ent.e_binary (action point)).bh_bytes ()) (content label);
                         let code = try ignore (run_op ent "load" (jo (params point @ select point))); ""
                           with Sdk_error_exc e -> e.err_code in
                         check_eq "the plain op" code "binary_sink_required"
                       end
                       else begin
                         answer { an_status = 200; an_type = media; an_body = "caf\195\169 " ^ label };
                         let explain = jo [] in
                         let got = ent.e_load (jo (params point @ select point)) (jo [("explain", explain)]) in
                         check "load resolves to the entity" (got == ent);
                         check_eq "$body" (get_str_d (ent.e_data_get ()) "$body" "") ("caf\195\169 " ^ label);
                         check_eq "the result's text" (get_str_d (getp explain "result") "text" "")
                           ("caf\195\169 " ^ label)
                       end)]
                else [] in
              encoded @ raw_sent @ raw_read) (reachable ops opname))
        (List.sort compare (keysof ops)))
    (List.sort compare (keysof entities))


let contains hay needle =
  let n = String.length needle in
  let rec go i = i + n <= String.length hay && (String.sub hay i n = needle || go (i + 1)) in
  go 0

(* Characters outside the alphabet, padding among them, end the text. *)
let base64_decode (text : string) : string =
  let buf = Buffer.create (String.length text) in
  let acc = ref 0 and bits = ref 0 in
  (try
     String.iter (fun c ->
         acc := ((!acc lsl 6) lor String.index b64_alphabet c) land 0xffffff;
         bits := !bits + 6;
         if !bits >= 8 then begin
           bits := !bits - 8;
           Buffer.add_char buf (Char.chr ((!acc lsr !bits) land 0xff))
         end) text
   with Not_found -> ());
  Buffer.contents buf

let refusal (f : unit -> 'a) : sdk_error =
  match f () with
  | _ -> raise (Check "expected a refusal")
  | exception Sdk_error_exc e -> e

(* A caller's bare reader as a raw body is read into memory first, within
 * limit.buffer, for every raw body; and the test feature's byte store keeps a
 * slot outside the record, offline. *)
let file_cases (base : string) (port : int) : (string * (unit -> unit)) list =
  let config = Sdk_config.make_config () in
  let entities = getp config "entity" in
  let points ename op = reachable (getp (getp entities ename) "op") op in
  let out = ref [] in
  let add name run = out := !out @ [(name, run)] in
  (* Every raw request body, an upload session's append among them. *)
  let raw_writes = List.concat_map (fun ename ->
      List.concat_map (fun op ->
          List.filter (fun p -> get_str_d (getp p "body") "kind" "" = "raw") (points ename op)
          |> List.map (fun p -> (ename, op, p)))
        ["create"; "patch"; "update"]) (List.sort compare (keysof entities)) in
  List.iter (fun (ename, op, point) ->
      let send n size =
        let pulled = ref 0 in
        let reader = Func (fun _ _ _ _ -> if !pulled >= n then Noval else (incr pulled; Str (String.make size 'b'))) in
        let cl = make_client (jo [("base", Str base); ("auth", Testutil.auth_off ()); ("system", jo [("fetch", fetch port)]);
                                   ("limit", jo [("buffer", Num 1024.)])]) in
        let ent = match Sdk_client.entity cl ename Noval with Some e -> e | None -> raise (Check "entity") in
        at_params ent point;
        let data = jo (params point @ select point @ [("$body", reader)]) in
        let run () = match op with
          | "create" -> ent.e_create data Noval | "patch" -> ent.e_patch data Noval | _ -> ent.e_update data Noval in
        (run, pulled) in
      let label = label_of ename op point in
      add (label ^ " refuses a bare stream past limit.buffer, read no further") (fun () ->
          answer json_answer;
          let (run, pulled) = send 64 512 in
          let e = refusal run in
          check_eq "code" e.err_code "binary_too_large";
          check ("message: " ^ e.err_msg) (contains e.err_msg "Sdk_binary.stream");
          check "pulled" (!pulled <= 4);
          Mutex.lock lock; let none = !arrivals = [] in Mutex.unlock lock;
          check "nothing arrived" none;
          let (run, _) = send 2 512 in
          ignore (run ());
          check_eq "body" (arrived ()).a_body (String.make 1024 'b'))) raw_writes;
  List.iter (fun ename ->
      (* A raw binary body that is no slot is the operation's own: in test
         mode it answers as declared, a record or text, and no bytes are kept. *)
      if not (session_entity ename) then
        List.iter (fun op ->
            List.iter (fun point ->
                let rb = getp point "body" in
                if raw_binary rb && not (has_slot ename point) then
                  add (ename ^ "." ^ op ^ ": a plain raw binary body answers a record offline") (fun () ->
                      let match_ = params point in
                      let cl = test_client (jo [("entity", jo [(ename, jo [("p1", jo match_)])])]) Noval in
                      let ent = match Sdk_client.entity cl ename Noval with Some e -> e | None -> raise (Check "entity") in
                      if op <> "create" then at_params ent point;
                      let src = Sdk_binary.bytes ?type_:(get_str rb "media") (content ("plain " ^ op)) in
                      let got = run_op ent op ~sources:[(Sdk_binary.raw_body_key, src)] (jo (match_ @ select point)) in
                      check "resolves to the entity" (got == ent);
                      let made = ent.e_data_get () in
                      let text = getp (getp point "response") "kind" = Str "raw" in
                      check ("the record has no id: " ^ jsonify made) (text || not (is_nullish (getp made "id")));
                      check "the bytes reached the record" (not (contains (jsonify made) "plain "));
                      check "the bytes were kept" (keysof (getp (Sdk_features.test_slots cl) ename) = []))
              ) (points ename op)) ["create"; "update"; "patch"];
      let reads = List.filter_map (fun p ->
          let rs = getp p "response" in
          if getp rs "kind" = Str "raw" && getp rs "binary" = Bool true then Some (action p, p) else None)
          (points ename "load") in
      let offline point extra =
        let cl = test_client (jo ([("entity", jo [(ename, jo [("p1", jo (params point))])])] @ extra)) Noval in
        let ent = match Sdk_client.entity cl ename Noval with Some e -> e | None -> raise (Check "entity") in
        at_params ent point;
        (cl, ent) in
      let handle ent slot = ent.e_binary (match slot with None -> None | Some a -> Some a) in
      List.iter (fun (slot, point) ->
          let name = Option.value slot ~default:"" in
          add (ename ^ ": slot \"" ^ name ^ "\" never written answers 404, and a seeded one its bytes") (fun () ->
              let (_, ent) = offline point [] in
              check "404" (getp (refusal (fun () -> (handle ent slot).bh_bytes ())).err_result "status" = Num 404.);
              let seed = "seed\000" ^ name in
              let (_, seeded) = offline point [("binary", jo [(ename, jo [("p1", jo [((if name = "" then "$body" else name),
                                                                                jo [("data", Str seed);
                                                                                    ("type", Str (get_str_d (getp point "response") "media" ""))])])])])] in
              check_eq "seeded" ((handle seeded slot).bh_bytes ()) seed);
          List.iter (fun op ->
              List.iter (fun wp ->
                  let rb = getp wp "body" in
                  if action wp = slot && slot_of ename op wp then
                    add (ename ^ "." ^ op ^ ": slot \"" ^ name ^ "\" round-trips offline, outside the record") (fun () ->
                        let (cl, ent) = offline wp [] in
                        ent.e_match_set (jo (params point @ params wp));
                        let bytes = "offline " ^ name in
                        let got = (handle ent slot).bh_put (Sdk_binary.bytes ?type_:(get_str rb "media") bytes) in
                        check "entity" (got == ent);
                        check_eq "read back" ((handle ent slot).bh_bytes ()) bytes;
                        check "not in the record" (not (contains (jsonify (ent.e_data_get ())) "offline"));
                        let desc = getp (getp (getp (Sdk_features.test_slots cl) ename) "p1") (if name = "" then "$body" else name) in
                        check "described" (List.sort compare (keysof desc) = ["etag"; "size"; "type"]);
                        check "size" (getp desc "size" = Num (float_of_int (String.length bytes)))))
                (points ename op)) ["update"; "patch"; "create"])
        reads)
    (List.sort compare (keysof entities));
  !out

(* A slot's transfer and another origin, through the client's own handle and
 * a scripted fetch with two logical origins: a download follows bare of
 * every credential, an upload is refused, and the Location's query never
 * reaches a diagnostic. *)
let origins_cases () : (string * (unit -> unit)) list * (unit -> unit) * string list =
  let secret = "ORIGIN-SECRET-w2e3r4t5" and capability = "CAPSIG-q1w2e3r4t5" in
  let api = "http://127.0.0.1:1" and other = "http://localhost:2" in
  let refused = ref 0 and followed = ref 0 and leaked = ref 0 in
  let seen : (string * string * string * (string * string) list) list ref = ref [] in
  let starts p u = String.length u >= String.length p && String.sub u 0 (String.length p) = p in
  let fetch ~self = Func (fun _ args _ _ ->
      let url = match getelem args (Num 0.) with Str u -> u | _ -> "" in
      let def = getelem args (Num 1.) in
      let meth = get_str_d def "method" "GET" in
      let hs = getp def "headers" in
      let pairs = List.map (fun k -> (String.lowercase_ascii k, match getp hs k with Str v -> v | v -> js_string v)) (keysof hs) in
      let where = if starts other url then "other" else "api" in
      seen := !seen @ [(where, meth, url, pairs)];
      if self then
        jo [("status", vint_of 200); ("statusText", Str "OK"); ("redirected", Bool true);
            ("url", Str (other ^ "/far")); ("headers", jo [("content-type", Str "application/octet-stream")]);
            ("body", Str "FAR-BYTES"); ("json", json_thunk Noval)]
      else if where = "other" then
        jo [("status", vint_of 200); ("statusText", Str "OK");
            ("headers", jo [("content-type", Str (Option.value (List.assoc_opt "x-want" pairs) ~default:"application/octet-stream"))]);
            ("body", Str (if meth = "GET" then "FAR-BYTES" else "{}"));
            ("json", json_thunk (empty_map ()))]
      else
        jo [("status", vint_of (if meth = "GET" then 302 else 307)); ("statusText", Str "Found");
            ("headers", jo [("location", Str (other ^ "/far?sig=" ^ capability))]);
            ("json", json_thunk Noval)]) in
  (* Where this SDK carries it, retry is on: it repeats no refusal. *)
  let retrying = not (is_nullish (getp (getp (Sdk_config.make_config ()) "feature") "retry")) in
  let feature () =
    if retrying then jo [("retry", jo [("active", Bool true); ("delay", jo [("min", Num 1.)])])] else empty_map () in
  let client ?(self = false) want =
    make_client (Testutil.signed (Testutil.bound ~key:secret ~pass:secret
                                    (jo [("base", Str api); ("feature", feature ());
                                         ("system", jo [("fetch", fetch ~self)]);
                                         ("clean", jo [("values", lst [Str secret])]);
                                         ("headers", jo [("authorization", Str ("Bearer " ^ secret)); ("x-want", Str want)])]))) in
  (* The credential where a listener may see it: where this API's own auth
   * puts it (a header, a Basic pair, a cookie, the query), or in the header
   * these cases set, which is all an API declaring no auth carries. *)
  let carries url h =
    contains url secret || List.exists (fun (_, v) -> contains v secret) h ||
    (match List.assoc_opt "authorization" h with
     | Some v when String.length v > 6 && String.lowercase_ascii (String.sub v 0 6) = "basic " ->
       contains (base64_decode (String.trim (String.sub v 6 (String.length v - 6)))) secret
     | _ -> false) in
  let bare () =
    check "the API itself was sent the credential"
      (List.exists (fun (w, _, u, h) -> w = "api" && carries u h) !seen);
    List.iter (fun (w, _, u, h) -> if w = "other" && carries u h then incr leaked) !seen;
    check "a credential reached another origin" (!leaked = 0) in
  let config = Sdk_config.make_config () in
  let entities = getp config "entity" in
  let out = ref [] and reads = ref false and writes = ref false in
  List.iter (fun ename ->
      List.iter (fun opname ->
          let pts = reachable (getp (getp entities ename) "op") opname in
          List.iter (fun point ->
              let rs = getp point "response" and rb = getp point "body" in
              let read = opname = "load" && slot_of ename opname point in
              let write = opname <> "load" && slot_of ename opname point in
              let slot = action point in
              let handle cl = match Sdk_client.entity cl ename Noval with
                | Some ent -> at_params ent point; ent.e_binary slot
                | None -> raise (Check "entity") in
              let label = ename ^ " slot \"" ^ Option.value slot ~default:"" ^ "\": " in
              if read then reads := true;
              if write then writes := true;
              if read then begin
                out := !out @ [(label ^ "a download follows to another origin, bare", fun () ->
                    seen := [];
                    let h = handle (client (get_str_d rs "media" "application/octet-stream")) in
                    check_eq "bytes" (h.bh_bytes ()) "FAR-BYTES";
                    check "where" (List.map (fun (w, _, _, _) -> w) !seen = ["api"; "other"]);
                    bare ();
                    incr followed)];
                out := !out @ [(label ^ "a fetch that followed a redirect by itself is refused", fun () ->
                    seen := [];
                    let h = handle (client ~self:true (get_str_d rs "media" "")) in
                    let e = refusal (fun () -> h.bh_bytes ()) in
                    check_eq "code" e.err_code "binary_redirect_refused";
                    incr refused)]
              end;
              if write then
                out := !out @ [(label ^ "an upload never follows to another origin", fun () ->
                    seen := [];
                    let explain = empty_map () in
                    let h = handle (client "application/json") in
                    let e = refusal (fun () ->
                        h.bh_put ~ctrl:(jo [("explain", explain)]) (Sdk_binary.bytes ?type_:(get_str rb "media") "UP")) in
                    check_eq "code" e.err_code "binary_redirect_refused";
                    check "upload rule" (contains e.err_msg "an upload never follows");
                    check "where" (List.map (fun (w, _, _, _) -> w) !seen = ["api"]);
                    check "explain" (not (is_nullish (getp explain "fetchdef")) && not (is_nullish (getp explain "err")));
                    check "the Location reached a diagnostic"
                      (not (contains (e.err_msg ^ jsonify e.err_result ^ jsonify e.err_spec ^ jsonify explain) capability));
                    incr refused)]) pts)
        ["load"; "update"; "patch"; "create"])
    (List.filter (fun e -> not (session_entity e)) (List.sort compare (keysof entities)));
  (!out, (fun () ->
      Printf.printf "binary: origins refused %d redirect(s), followed %d, leaked %d credential(s)\n%!"
        !refused !followed !leaked),
   (if !reads then [] else ["no read slot to follow"]) @ (if !writes then [] else ["no write slot to refuse"]))


(* The core read, the binary feature off: a file is a 200's body, as stored,
 * of a declared type and its declared length, whatever system.fetch did. *)
let core_cases () : (string * (unit -> unit)) list =
  let entities = getp (Sdk_config.make_config ()) "entity" in
  let found = List.find_map (fun ename ->
      let pts = reachable (getp (getp entities ename) "op") "load" in
      List.find_map (fun p ->
          let rs = getp p "response" in
          if getp rs "kind" = Str "raw" && getp rs "binary" = Bool true then Some (ename, p) else None) pts)
      (List.filter (fun e -> not (session_entity e)) (List.sort compare (keysof entities))) in
  match found with
  | None -> []
  | Some (ename, point) ->
    let media = get_str_d (getp point "response") "media" "application/octet-stream" in
    let sent = ref [] and cancels = ref 0 in
    let answer = ref (fun () -> Noval) in
    let fetch = Func (fun _ args _ _ ->
        let def = getelem args (Num 1.) in
        let hs = getp def "headers" in
        sent := List.map (fun k -> (String.lowercase_ascii k, match getp hs k with Str v -> v | v -> js_string v)) (keysof hs);
        !answer ()) in
    let reply ?(status = 200) ?(headers = []) ?broken chunks =
      answer := (fun () ->
          let q = ref chunks in
          jo [("status", vint_of status); ("statusText", Str "OK");
              ("headers", jo (List.map (fun (k, v) -> (k, Str v)) (("content-type", media) :: headers)));
              ("stream", Func (fun _ _ _ _ -> match !q with
                   | c :: t -> q := t; Str c
                   | [] -> (match broken with Some m -> failwith m | None -> Noval)));
              ("cancel", Func (fun _ _ _ _ -> incr cancels; Noval))]) in
    let read () =
      cancels := 0;
      let cl = make_client (jo [("base", Str "http://core.test"); ("auth", Testutil.auth_off ()); ("system", jo [("fetch", fetch)])]) in
      match Sdk_client.entity cl ename Noval with
      | Some ent -> at_params ent point; (ent.e_binary (action point)).bh_bytes ()
      | None -> raise (Check "entity") in
    let label = "H31 " ^ ename ^ ": " in
    [(label ^ "an answer listing only identity is the file, asked for as stored", fun () ->
         reply ~headers:[("content-encoding", "identity, IDENTITY")] ["stored"];
         check_eq "bytes" (read ()) "stored";
         check "asked as stored" (List.assoc_opt "accept-encoding" !sent = Some "identity"));
     (label ^ "a coded answer is refused", fun () ->
         reply ~headers:[("content-encoding", "gzip")] ["decoded"];
         let e = refusal read in
         check_eq "code" e.err_code "binary_type_unexpected";
         check ("message: " ^ e.err_msg) (contains e.err_msg "content-encoding gzip");
         check "released" (!cancels = 1));
     (label ^ "an undeclared type is refused", fun () ->
         answer := (fun () -> jo [("status", vint_of 200); ("statusText", Str "OK");
                                  ("headers", jo [("content-type", Str "text/html")]); ("body", Str "<html>")]);
         check_eq "code" (refusal read).err_code "binary_type_unexpected");
     (label ^ "a body short of its declared length is truncated", fun () ->
         reply ~headers:[("content-length", "200")] [String.make 100 'x'];
         let e = refusal read in
         check_eq "code" e.err_code "binary_truncated";
         check ("message: " ^ e.err_msg) (contains e.err_msg "100 of the 200 bytes"));
     (label ^ "a body longer than its declared length is truncated", fun () ->
         reply ~headers:[("content-length", "10")] [String.make 100 'x'];
         let e = refusal read in
         check ("message: " ^ e.err_msg) (e.err_code = "binary_truncated" && contains e.err_msg "more than the 10 bytes"));
     (label ^ "a read that fails is truncated, its text unseen", fun () ->
         reply ~headers:[("content-length", "100")] ~broken:"PLATFORM-TEXT reset" [String.make 40 'x'];
         let e = refusal read in
         check_eq "code" e.err_code "binary_truncated";
         check ("message: " ^ e.err_msg) (contains e.err_msg "The transfer stopped after 40 of 100 bytes.");
         check "unseen" (not (contains (e.err_msg ^ jsonify e.err_result) "PLATFORM-TEXT")));
     (label ^ "a length that does not fit is too large; one not all digits is undeclared", fun () ->
         reply ~headers:[("content-length", "99999999999999999999")] ["x"];
         check_eq "unfit" (refusal read).err_code "binary_too_large";
         reply ~headers:[("content-length", "0x1")] ["xyz"];
         check_eq "undeclared" (read ()) "xyz");
     (label ^ "only a 200 carries the file", fun () ->
         List.iter (fun status ->
             reply ~status ["x"];
             let e = refusal read in
             check_eq ("code " ^ string_of_int status) e.err_code "request_status";
             check "status" (getp e.err_result "status" = vint_of status)) [204; 206; 304])]

let () =
  let port = listen () in
  let base = "http://127.0.0.1:" ^ string_of_int port in
  let client () = make_client (jo [("base", Str base); ("auth", Testutil.auth_off ());
                                           ("system", jo [("fetch", fetch port)])]) in
  let (origins, origins_line, origins_lack) = origins_cases () in
  if origins <> [] && origins_lack <> [] then
    print_endline ("binary: origins has " ^ String.concat " and " origins_lack);
  let all = cases client @ file_cases base port @ core_cases () @ origins in
  let left = left_out () in
  let ran = ref 0 and failed = ref 0 in
  let points = coded () in
  let missed = List.filter_map (fun (label, driven) ->
      let ran_for (name, _) = starts_with name (label ^ " ") in
      if driven && not (List.mem_assoc label left) && not (List.exists ran_for all) then Some label else None)
      points in
  if points = [] then
    print_endline "FAIL this SDK has a point to drive: no form, multipart or raw point was found";
  if missed <> [] then
    print_endline ("FAIL this SDK has a point to drive: no case drives " ^ String.concat ", " missed);
  if points <> [] && not (List.exists snd points) then
    print_endline ("codec: skipped, the suite sends what a write sends and reads what a load reads, " ^
                   "so it drives none of " ^ String.concat ", " (List.map fst points));
  List.iter (fun (name, run) ->
      incr ran;
      Mutex.lock lock; arrivals := []; Mutex.unlock lock;
      match run () with
      | () -> print_endline ("PASS " ^ name)
      | exception e ->
        incr failed;
        print_endline ("FAIL " ^ name ^ " :: " ^
                       (match e with Check m -> m | e -> Printexc.to_string e))) all;
  if origins <> [] then origins_line ()
  else begin
    print_endline "binary: origins skipped, this SDK declares no binary slot";
    print_endline "binary: origins refused 0 redirect(s), followed 0, leaked 0 credential(s)"
  end;
  List.iter (fun (_, line) -> print_endline line) left;
  Printf.printf "codec: ran %d case(s), %d failed\n%!" !ran !failed;
  exit (if points = [] || missed <> [] || !failed > 0 then 1 else 0)

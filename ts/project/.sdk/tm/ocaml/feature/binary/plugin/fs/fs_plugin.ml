(* ProjectName SDK binary feature, fs plugin: the only code in the SDK that
 * opens a file. A path source the caller named in their own code, and
 * save() and saveInto() writing atomically beside the destination. It
 * links the unix library: the standard library cannot create a file
 * exclusively with owner-only mode, nor lstat, link or fsync. *)

open Sdk_types
open Sdk_helpers

let chunk_size = 65536

let fail code msg = raise (Sdk_error_exc (mk_error code msg))

let absolute (path : string) : string =
  if Filename.is_relative path then Filename.concat (Sys.getcwd ()) path else path

(* The platform's name for a failure, never its text: that names the path. *)
let errno (e : exn) : string =
  match e with
  | Unix.Unix_error (err, _, _) ->
    (match err with
     | Unix.ENOENT -> "ENOENT" | Unix.ENOTDIR -> "ENOTDIR" | Unix.ENAMETOOLONG -> "ENAMETOOLONG"
     | Unix.EACCES -> "EACCES" | Unix.EPERM -> "EPERM" | Unix.EEXIST -> "EEXIST"
     | Unix.EISDIR -> "EISDIR" | Unix.ELOOP -> "ELOOP" | Unix.ENOSPC -> "ENOSPC"
     | Unix.EROFS -> "EROFS" | Unix.EXDEV -> "EXDEV" | Unix.EBADF -> "EBADF" | Unix.EIO -> "EIO"
     | Unix.EMFILE -> "EMFILE" | Unix.ENFILE -> "ENFILE" | Unix.ENXIO -> "ENXIO"
     | Unix.EAGAIN -> "EAGAIN" | Unix.EINVAL -> "EINVAL" | Unix.EBUSY -> "EBUSY"
     | Unix.EFBIG -> "EFBIG" | Unix.ENOSYS -> "ENOSYS"
     | Unix.EOPNOTSUPP -> "EOPNOTSUPP" | Unix.EINTR -> "EINTR"
     | Unix.EUNKNOWNERR n -> "E" ^ string_of_int n
     | _ -> "Unix_error")
  | Sdk_error_exc err -> err.err_code
  | e -> Printexc.exn_slot_name e

let failed code what (e : exn) = fail code (what ^ " (" ^ errno e ^ ").")

(* The same file: device and inode, where the platform has inodes. *)
let same_file (a : Unix.stats) (b : Unix.stats) : bool =
  a.Unix.st_ino = 0 || b.Unix.st_ino = 0 || (a.Unix.st_dev = b.Unix.st_dev && a.Unix.st_ino = b.Unix.st_ino)

(* A path is opened without blocking (a FIFO opens at once), and the open
 * file is what is checked: the file named, its size unchanged. *)
let source ?name ?type_ (path : string) : binary_source =
  if path = "" then fail "binary_source_refused" "binary.path() takes the path of a file.";
  let st = (try Unix.stat path
            with Unix.Unix_error _ ->
              fail "binary_source_refused" "The file given to binary.path() cannot be read.") in
  if st.Unix.st_kind <> Unix.S_REG then
    fail "binary_source_refused" "The path given to binary.path() is not a file.";
  let size = st.Unix.st_size in
  let changed () =
    fail "binary_source_refused" "The file given to binary.path() changed size since it was named." in
  let open_fds : Unix.file_descr list ref = ref [] in
  let close_fd d =
    if List.memq d !open_fds then begin
      open_fds := List.filter (fun x -> x != d) !open_fds;
      (try Unix.close d with _ -> ())
    end in
  let reader (offset : int) : (unit -> string option) * (unit -> unit) =
    let fd = ref None in
    let left = ref (size - offset) in
    let close () = match !fd with Some d -> fd := None; close_fd d | None -> () in
    let rec next () =
      match !fd with
      | None ->
        let d = (try Unix.openfile path [Unix.O_RDONLY; Unix.O_NONBLOCK; Unix.O_CLOEXEC] 0
                 with e -> failed "binary_source_refused" "The file given to binary.path() cannot be opened" e) in
        fd := Some d;
        open_fds := d :: !open_fds;
        let now = (try Unix.fstat d
                   with e -> close (); failed "binary_source_refused" "The file given to binary.path() cannot be read" e) in
        if now.Unix.st_kind <> Unix.S_REG || not (same_file now st) then begin
          close ();
          fail "binary_source_refused" "The path given to binary.path() is no longer the file it named."
        end;
        if now.Unix.st_size <> size then (close (); changed ());
        (try Unix.clear_nonblock d with _ -> ());
        if 0 < offset then
          (try ignore (Unix.lseek d offset Unix.SEEK_SET)
           with e -> close (); failed "binary_source_refused" "The file given to binary.path() cannot be read" e);
        next ()
      | Some d ->
        if !left = 0 then (close (); None)
        else begin
          let buf = Bytes.create (min chunk_size !left) in
          let n = (try Unix.read d buf 0 (Bytes.length buf)
                   with e -> close (); failed "binary_source_refused" "The file given to binary.path() cannot be read" e) in
          if n = 0 then (close (); changed ());
          left := !left - n;
          Some (Bytes.sub_string buf 0 n)
        end in
    (next, close) in
  { bs_kind = "path"; bs_data = "";
    bs_name = (match name with Some n -> Some n | None -> Some (Filename.basename path));
    bs_type = (match type_ with Some "" -> None | t -> t);
    bs_size = Some size; bs_replayable = true;
    bs_spent = (fun () -> false);
    bs_release = (fun () -> List.iter close_fd !open_fds);
    bs_open = (fun () -> fst (reader 0));
    (* OCaml 4.14 has no O_NOFOLLOW: the open file is checked as bs_open's
     * is, and then seeked. A read of nothing opens nothing. *)
    bs_open_at = Some (fun offset ->
        if size <= offset then ((fun () -> None), (fun () -> ())) else reader offset) }

let kind_name (k : Unix.file_kind) : string =
  match k with
  | Unix.S_LNK -> "link"
  | Unix.S_DIR -> "directory"
  | _ -> "special file"

(* The caller's destination, checked before any request: a link or a
 * directory there is refused, and an existing file is kept unless overwrite. *)
let target (path : string) (overwrite : bool) : string =
  if path = "" then fail "binary_path_refused" "save() takes the path of the file to write.";
  let file = absolute path in
  (match Unix.stat (Filename.dirname file) with
   | st when st.Unix.st_kind <> Unix.S_DIR ->
     fail "binary_path_refused" "The destination's directory is not a directory."
   | _ -> ()
   | exception e -> failed "binary_path_refused" "The destination's directory cannot be used" e);
  match Unix.lstat file with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> file
  | exception e -> failed "binary_path_refused" "The destination cannot be inspected" e
  | st when st.Unix.st_kind <> Unix.S_REG ->
    fail "binary_path_refused"
      ("The destination is a " ^ kind_name st.Unix.st_kind ^ ", which a download never writes through.")
  | _ when not overwrite ->
    fail "binary_exists" "The destination exists; pass overwrite: true to replace it."
  | _ -> file

let directory (dir : string) : string =
  match Unix.realpath dir with
  | real when (try (Unix.stat real).Unix.st_kind = Unix.S_DIR with _ -> false) -> real
  | _ -> fail "binary_path_refused" "saveInto() takes an existing directory."
  | exception _ -> fail "binary_path_refused" "saveInto() takes an existing directory."

(* A name joined to the directory, which the result must stay inside. *)
let inside (dir : string) (name : string) : string =
  if name = "" || name = "." || name = ".." || String.contains name '/' || String.contains name '\\'
  then fail "binary_path_refused" "The file name does not stay inside the directory.";
  Filename.concat dir name

(* The start of every partial of a destination: its base cut to fit the
 * file system's name limit beside the suffix, at a character. *)
let part_prefix (file : string) : string =
  "." ^ Sdk_binary.cut_utf8 (Filename.basename file) 232 ^ "."

let part_name (file : string) : string =
  let st = Random.State.make_self_init () in
  let hex = String.concat "" (List.init 8 (fun _ -> Printf.sprintf "%02x" (Random.State.int st 256))) in
  Filename.concat (Filename.dirname file) (part_prefix file ^ hex ^ ".part")

let exists () = fail "binary_exists" "The destination exists; pass overwrite: true to replace it."

(* What follows a destination's prefix in the name of its partial. *)
let part_tail (tail : string) : bool =
  String.length tail = 21 && String.sub tail 16 5 = ".part"
  && String.for_all (fun c -> (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) (String.sub tail 0 16)

let sha256_base64 (h : hasher) : string = Sdk_helpers.base64_encode (h.hs_digest ())

(* A partial already open: its name, descriptor, identity, size, and the
 * running SHA-256 of what it holds. *)
type kept = { k_part : string; k_fd : Unix.file_descr; k_id : Unix.stats; k_size : int;
              k_hash : hasher; k_close : unit -> unit }

let closer (fd : Unix.file_descr) : unit -> unit =
  let opened = ref true in
  fun () -> if !opened then (opened := false; Unix.close fd)

let write_some (fd : Unix.file_descr) (chunk : string) (at : int) (len : int) : int =
  let platform s at len = Unix.single_write_substring fd s at len in
  match !Sdk_binary.file_write with Some call -> call platform chunk at len | None -> platform chunk at len

let set_length (fd : Unix.file_descr) (len : int) : unit =
  let platform len = Unix.ftruncate fd len in
  match !Sdk_binary.file_truncate with Some call -> call platform len | None -> platform len

(* A temporary file beside the destination, owner-only and created afresh,
 * or a kept partial already opened; written at its end, moved into place
 * whole, removed, or kept for a later resume. Only the file this sink wrote
 * is ever moved or removed. Where the filesystem makes no hard link, a
 * check then a rename. *)
let open_sink ?(kept : kept option) (file : string) (overwrite : bool) : sink_ops =
  let part, fd, close, id = match kept with
    | Some k -> (k.k_part, k.k_fd, k.k_close, k.k_id)
    | None ->
      let part = part_name file in
      let fd = (try Unix.openfile part [Unix.O_RDWR; Unix.O_CREAT; Unix.O_EXCL; Unix.O_CLOEXEC] 0o600
                with e -> failed "binary_path_refused" "The partial file cannot be created" e) in
      let close = closer fd in
      let id = (try Unix.fstat fd
                with e -> (try close () with _ -> ()); (try Unix.unlink part with _ -> ());
                  failed "binary_path_refused" "The partial file cannot be created" e) in
      (part, fd, close, id) in
  (* The SHA-2 here keeps no copy of its state, so the running hash is
   * finished only when the partial is kept. *)
  let hash = ref (match kept with Some k -> k.k_hash | None -> Sdk_sha2.raw "sha-256") in
  let position = ref (match kept with Some k -> k.k_size | None -> 0) in
  let ours path = match Unix.lstat path with
    | st -> st.Unix.st_kind = Unix.S_REG && same_file st id
    | exception _ -> false in
  let unlink_part () = if ours part then (try Unix.unlink part with _ -> ()) in
  let placing e = failed "binary_path_refused" "The download cannot be moved into place" e in
  let writing e = failed "binary_path_refused" "The download cannot be written" e in
  let replaced () = fail (if kept = None then "binary_path_refused" else "binary_resume_invalid")
      "The partial file was replaced while it was written." in
  let move () =
    if overwrite then begin
      (match Unix.lstat file with
       | st when st.Unix.st_kind <> Unix.S_REG ->
         fail "binary_path_refused" "The destination became a link or a directory."
       | _ -> ()
       | exception Unix.Unix_error _ -> ());
      (try Unix.rename part file with e -> placing e)
    end
    else begin
      match Unix.link part file with
      | () -> (try Unix.unlink part with _ -> ())
      | exception Unix.Unix_error (Unix.EEXIST, _, _) -> exists ()
      | exception Unix.Unix_error ((Unix.EPERM | Unix.EXDEV | Unix.ENOSYS | Unix.EACCES
                                   | Unix.EOPNOTSUPP | Unix.EUNKNOWNERR _), _, _) ->
        (match Unix.lstat file with
         | _ -> exists ()
         | exception Unix.Unix_error _ -> (try Unix.rename part file with e -> placing e))
      | exception e -> placing e
    end in
  let place () =
    if not (ours part) then replaced ();
    move ();
    if not (ours file) then ((try Unix.unlink file with _ -> ()); replaced ()) in
  let partial = {
    pt_part = Filename.basename part;
    pt_size = (fun () -> !position);
    pt_truncate = (fun () ->
        (try set_length fd 0 with e -> writing e);
        position := 0;
        hash := Sdk_sha2.raw "sha-256");
    pt_read = (fun () ->
        let at = ref 0 in
        let stop = !position in
        fun () ->
          if !at >= stop then None
          else begin
            let buf = Bytes.create (min chunk_size (stop - !at)) in
            let n = (try ignore (Unix.lseek fd !at Unix.SEEK_SET); Unix.read fd buf 0 (Bytes.length buf)
                     with e -> writing e) in
            if n = 0 then None else (at := !at + n; Some (Bytes.sub_string buf 0 n))
          end);
    pt_keep = (fun () -> (try Unix.fsync fd with _ -> ()); (try close () with _ -> ()));
    pt_sha256 = (fun () -> sha256_base64 !hash);
  } in
  { so_write = (fun chunk ->
        (try ignore (Unix.lseek fd !position Unix.SEEK_SET) with e -> writing e);
        let start = !position in
        let at = ref 0 in
        while !at < String.length chunk do
          match write_some fd chunk !at (String.length chunk - !at) with
          | n -> at := !at + n; position := !position + n
          | exception e ->
            (* A chunk is kept whole or not at all; a partial that cannot be
             * cut back keeps the position of what it holds. *)
            if start < !position then
              (match set_length fd start with () -> position := start | exception _ -> ());
            writing e
        done;
        !hash.hs_update chunk);
    so_commit = (fun () ->
        (try
           (try Unix.fsync fd; close () with e -> writing e);
           place ()
         with e -> (try close () with _ -> ()); unlink_part (); raise e));
    so_abort = (fun () -> (try close () with _ -> ()); unlink_part ());
    so_partial = Some partial }

let sink (file : string) (overwrite : bool) : sink_ops = open_sink file overwrite

(* The partial a resume token names, opened before any request and checked
 * on the open handle: this destination's own, never through a link, a
 * regular file with one name, of the process's user, holding exactly the
 * bytes the token binds. Everything after uses the handle. *)
let resume_part (file : string) (token : resume_token) : kept_part =
  let refused why = fail "binary_resume_invalid" ("The resume token does not fit this download: " ^ why ^ ".") in
  let prefix = part_prefix file in
  let name = token.tk_part in
  let np = String.length prefix in
  if not (String.length name > np && String.sub name 0 np = prefix
          && part_tail (String.sub name np (String.length name - np))) then
    refused "it names no partial file of this destination";
  let part = Filename.concat (Filename.dirname file) name in
  let alone () = refused "its partial file is not a file of this download alone" in
  (* The standard library's open has no no-follow flag: the name is read
   * without following before the open, and held to the opened file after
   * it. The window between is the platform's. *)
  let named = (try Unix.lstat part
               with e -> refused ("its partial file cannot be opened (" ^ errno e ^ ")")) in
  if named.Unix.st_kind = Unix.S_LNK then refused "its partial file cannot be opened (ELOOP)";
  let fd = (try Unix.openfile part [Unix.O_RDWR; Unix.O_NONBLOCK; Unix.O_CLOEXEC] 0
            with e -> refused ("its partial file cannot be opened (" ^ errno e ^ ")")) in
  let close = closer fd in
  try
    let st = Unix.fstat fd in
    if st.Unix.st_kind <> Unix.S_REG || st.Unix.st_nlink <> 1 || st.Unix.st_uid <> Unix.getuid () then alone ();
    (match Unix.lstat part with
     | now when now.Unix.st_kind = Unix.S_REG && same_file now st && same_file named st -> ()
     | _ -> alone ()
     | exception _ -> alone ());
    (try Unix.clear_nonblock fd with _ -> ());
    if st.Unix.st_size <> token.tk_offset then
      refused ("its partial file holds " ^ string_of_int st.Unix.st_size ^ " bytes, not " ^
               string_of_int token.tk_offset);
    (* The SHA-2 here keeps no copy of its state: the partial is read into a
       hash finished for the check and a hash the sink writes on into. *)
    let check = Sdk_sha2.raw "sha-256" and run = Sdk_sha2.raw "sha-256" in
    let buf = Bytes.create chunk_size in
    let rec feed at =
      if at < st.Unix.st_size then begin
        let n = Unix.read fd buf 0 (min chunk_size (st.Unix.st_size - at)) in
        if n > 0 then begin
          let c = Bytes.sub_string buf 0 n in
          check.hs_update c; run.hs_update c;
          feed (at + n)
        end
      end in
    feed 0;
    if sha256_base64 check <> token.tk_sha256 then
      refused "its partial file does not hold the bytes it was kept with";
    let k = { k_part = part; k_fd = fd; k_id = st; k_size = st.Unix.st_size; k_hash = run; k_close = close } in
    { kp_sink = (fun overwrite -> open_sink ~kept:k file overwrite);
      kp_close = (fun () -> try close () with _ -> ()) }
  with e -> (try close () with _ -> ()); raise e

let plugin () : binary_plugin =
  Fs_plugin { fp_source = source; fp_target = target; fp_directory = directory;
              fp_inside = inside; fp_sink = sink; fp_resume_part = resume_part }

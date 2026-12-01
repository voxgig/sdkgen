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
  { bs_kind = "path"; bs_data = "";
    bs_name = (match name with Some n -> Some n | None -> Some (Filename.basename path));
    bs_type = (match type_ with Some "" -> None | t -> t);
    bs_size = Some size; bs_replayable = true;
    bs_spent = (fun () -> false);
    bs_release = (fun () -> List.iter close_fd !open_fds);
    bs_open = (fun () ->
        let fd = ref None in
        let left = ref size in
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
        next) }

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

(* A temporary file beside the destination, owner-only and created afresh,
 * moved into place whole or removed: only the file this sink wrote. Where
 * the filesystem makes no hard link, a check then a rename. *)
let sink (file : string) (overwrite : bool) : sink_ops =
  let part = part_name file in
  let fd = (try Unix.openfile part [Unix.O_WRONLY; Unix.O_CREAT; Unix.O_EXCL; Unix.O_CLOEXEC] 0o600
            with e -> failed "binary_path_refused" "The partial file cannot be created" e) in
  let opened = ref true in
  let close () = if !opened then (opened := false; Unix.close fd) in
  let id = (try Unix.fstat fd
            with e -> (try close () with _ -> ()); (try Unix.unlink part with _ -> ());
              failed "binary_path_refused" "The partial file cannot be created" e) in
  let ours path = match Unix.lstat path with
    | st -> st.Unix.st_kind = Unix.S_REG && same_file st id
    | exception _ -> false in
  let unlink_part () = if ours part then (try Unix.unlink part with _ -> ()) in
  let placing e = failed "binary_path_refused" "The download cannot be moved into place" e in
  let replaced () = fail "binary_path_refused" "The partial file was replaced while it was written." in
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
  { so_write = (fun chunk ->
        let at = ref 0 in
        while !at < String.length chunk do
          at := !at + (try Unix.write_substring fd chunk !at (String.length chunk - !at)
                       with e -> failed "binary_path_refused" "The download cannot be written" e)
        done);
    so_commit = (fun () ->
        (try
           (try Unix.fsync fd; close ()
            with e -> failed "binary_path_refused" "The download cannot be written" e);
           place ()
         with e -> (try close () with _ -> ()); unlink_part (); raise e));
    so_abort = (fun () -> (try close () with _ -> ()); unlink_part ()) }

let plugin () : binary_plugin =
  Fs_plugin { fp_source = source; fp_target = target; fp_directory = directory;
              fp_inside = inside; fp_sink = sink }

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
  { bs_kind = "path"; bs_data = "";
    bs_name = (match name with Some n -> Some n | None -> Some (Filename.basename path));
    bs_type = (match type_ with Some "" -> None | t -> t);
    bs_size = Some size; bs_replayable = true;
    bs_spent = (fun () -> false);
    bs_open = (fun () ->
        let fd = ref None in
        let left = ref size in
        let close () = match !fd with Some d -> fd := None; (try Unix.close d with _ -> ()) | None -> () in
        let rec next () =
          match !fd with
          | None ->
            let d = (try Unix.openfile path [Unix.O_RDONLY; Unix.O_CLOEXEC] 0
                     with Unix.Unix_error _ ->
                       fail "binary_source_refused" "The file given to binary.path() cannot be read.") in
            fd := Some d;
            if (Unix.fstat d).Unix.st_size <> size then (close (); changed ());
            next ()
          | Some d ->
            if !left = 0 then (close (); None)
            else begin
              let buf = Bytes.create (min chunk_size !left) in
              let n = (try Unix.read d buf 0 (Bytes.length buf) with e -> close (); raise e) in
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
  match Unix.lstat file with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> file
  | exception Unix.Unix_error (e, _, _) ->
    fail "binary_path_refused" ("The destination cannot be inspected (" ^ Unix.error_message e ^ ").")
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

(* The partial's name stays within the file system's name limit, cut at a character. *)
let cut_utf8 (text : string) (max : int) : string =
  let n = ref (min max (String.length text)) in
  while !n > 0 && !n < String.length text && Char.code text.[!n] land 0xc0 = 0x80 do decr n done;
  String.sub text 0 !n

let part_name (file : string) : string =
  let st = Random.State.make_self_init () in
  let hex = String.concat "" (List.init 8 (fun _ -> Printf.sprintf "%02x" (Random.State.int st 256))) in
  Filename.concat (Filename.dirname file) ("." ^ cut_utf8 (Filename.basename file) 232 ^ "." ^ hex ^ ".part")

let exists () = fail "binary_exists" "The destination exists; pass overwrite: true to replace it."

(* A temporary file beside the destination, owner-only and created afresh,
 * moved into place whole or removed. Where the filesystem makes no hard
 * link, a check then a rename. *)
let sink (file : string) (overwrite : bool) : sink_ops =
  let part = part_name file in
  let fd = Unix.openfile part [Unix.O_WRONLY; Unix.O_CREAT; Unix.O_EXCL; Unix.O_CLOEXEC] 0o600 in
  let opened = ref true in
  let close () = if !opened then (opened := false; Unix.close fd) in
  let unlink_part () = try Unix.unlink part with _ -> () in
  let place () =
    if overwrite then begin
      (match Unix.lstat file with
       | st when st.Unix.st_kind <> Unix.S_REG ->
         fail "binary_path_refused" "The destination became a link or a directory."
       | _ -> ()
       | exception Unix.Unix_error _ -> ());
      Unix.rename part file
    end
    else begin
      match Unix.link part file with
      | () -> unlink_part ()
      | exception Unix.Unix_error (Unix.EEXIST, _, _) -> exists ()
      | exception Unix.Unix_error ((Unix.EPERM | Unix.EXDEV | Unix.ENOSYS | Unix.EACCES
                                   | Unix.EOPNOTSUPP | Unix.EUNKNOWNERR _), _, _) ->
        (match Unix.lstat file with
         | _ -> exists ()
         | exception Unix.Unix_error _ -> Unix.rename part file)
    end in
  { so_write = (fun chunk ->
        let at = ref 0 in
        while !at < String.length chunk do
          at := !at + Unix.write_substring fd chunk !at (String.length chunk - !at)
        done);
    so_commit = (fun () ->
        (try Unix.fsync fd; close (); place ()
         with e -> (try close () with _ -> ()); unlink_part (); raise e));
    so_abort = (fun () -> (try close () with _ -> ()); unlink_part ()) }

let plugin () : binary_plugin =
  Fs_plugin { fp_source = source; fp_target = target; fp_directory = directory;
              fp_inside = inside; fp_sink = sink }

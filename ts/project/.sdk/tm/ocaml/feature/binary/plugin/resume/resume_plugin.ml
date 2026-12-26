(* ProjectName SDK binary feature, resume plugin: a save() whose body breaks
 * is asked again from the verified offset with If-Range, appended where the
 * answer is the same version, restarted from zero where it is not, and
 * never a file that joins one version to another. This SDK ships no
 * transport: the request again goes through the utility's fetcher, so the
 * supplied system.fetch and every feature wrapping it answer it. Runs in
 * the receive step, so the operation is still one. *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers

let attempts_default = 5

(* Failures another attempt cannot mend. *)
let final = ["binary_truncated"; "binary_too_large"; "binary_digest_mismatch";
             "binary_type_unexpected"; "binary_changed"; "binary_range_ignored"; "binary_resume_invalid";
             "binary_path_refused"; "binary_exists"; "request_aborted"]

let error code msg = Sdk_error_exc (mk_error code msg)

let header = Sdk_binary.header_value

(* Only a strong validator names one version of a file. *)
let strong (etag : string) : bool =
  let e = String.trim etag in
  let n = String.length e in
  n >= 2 && e.[0] = '"' && e.[n - 1] = '"' && not (String.contains (String.sub e 1 (n - 2)) '"')

(* A partial answer that continues a partial file: the same strong
 * validator, from the offset, to the end of the file. The file's length, or
 * None where it does not continue; one not yet known is the answer's. *)
let continues (res : response) (offset : int) (total : int option) (etag : string) : int option =
  if res.rs_status <> 206 || not (strong etag) || String.trim (header res.rs_headers "etag") <> etag
  then None
  else match Sdk_binary.content_range (header res.rs_headers "content-range") with
    | Some (first, last, t) when first = offset ->
      let end_ = match total, t with Some n, _ | None, Some n -> n | None, None -> last + 1 in
      if (total = None || t = total) && last = end_ - 1 then Some end_ else None
    | _ -> None

let invalid why = error "binary_resume_invalid" ("The resume token does not fit this download: " ^ why ^ ".")

let sha256_form (s : string) : bool =
  let b64 c = (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c = '+' || c = '/' in
  String.length s = 44 && s.[43] = '=' && String.for_all b64 (String.sub s 0 43)

(* A token the caller kept, checked against the call that would use it, whose
 * match reads as one of `matches`. *)
let check (token : resume_token) ~(entity : string) ~(matches : (string * string) list list) ~(slot : string)
  : resume_token =
  if token.tk_entity <> entity || token.tk_slot <> slot then raise (invalid "it is for another entity or slot");
  let tm = List.sort compare token.tk_match in
  if not (List.exists (fun held -> tm = List.sort compare held) matches) then
    raise (invalid "it is for another record");
  if not (strong token.tk_etag) then raise (invalid "it holds no strong validator");
  if token.tk_offset < 1 || token.tk_size <= token.tk_offset then
    raise (invalid "its offset is not within its size");
  if not (sha256_form token.tk_sha256) then raise (invalid "it does not bind its partial file's content");
  { token with tk_match = tm }

let code_of (e : exn) : string =
  match e with Sdk_error_exc err | Body_error err -> err.err_code | _ -> ""

let receive (env : resume_env) (ctx : ctx) (response : response) (tmap : value)
    (from : resume_token option) (first : resume_expect) (out : sink_ops) (p : partial_ops) : unit =
  let opts = env.rv_options in
  (* A range the caller asked for is one answer, never resumed. *)
  let attempts = match getp tmap "range", from with
    | Map _, None -> 1
    | _ -> Sdk_binary.numeric_option ~min:1 (getp opts "attempts") attempts_default in
  let restart = getp opts "restart" <> Bool false in
  let hasher_of = function
    | Some (alg, _) -> Option.map (fun h -> h alg) env.rv_hasher
    | None -> None in
  let res = ref response in
  let etag = ref (String.trim (header response.rs_headers "etag")) in
  let expect = ref first in
  let total = ref first.re_length in
  let digest = ref first.re_digest in
  let offset = ref 0 in
  (* A continuation's own digest: of its part, never of the file. *)
  let part : (string * string * hasher) option ref = ref None in
  let short : exn option ref = ref None in
  let set key v = setp tmap key v in

  let fail : 'a. exn -> 'a = fun failure ->
    let err = Sdk_binary.body_failure failure !offset !total in
    Sdk_binary.cancel_response !res;
    (* A partial is kept only while it holds exactly the bytes its token binds. *)
    let keep = getp tmap "keepPartial" = Bool true && 0 < !offset && !offset = p.pt_size () && strong !etag
               && (match !total with Some t -> !offset < t | None -> false)
               && err.err_code <> "binary_digest_mismatch" in
    if keep then begin
      p.pt_keep ();
      let token = { tk_entity = env.rv_entity; tk_match = env.rv_match; tk_slot = env.rv_slot;
                    tk_part = p.pt_part; tk_offset = !offset; tk_size = Option.get !total;
                    tk_etag = !etag; tk_sha256 = p.pt_sha256 () } in
      env.rv_keep token;
      err.err_resume <- Some token
    end
    else begin
      (try out.so_abort () with _ -> ());
      env.rv_drop p.pt_part
    end;
    raise (Sdk_error_exc err) in

  (* The Content-Digest a continuation offers, checked over its own bytes. *)
  let part_of (answer : response) =
    let offered = if Sdk_binary.content_coding answer.rs_headers <> "" || env.rv_hasher = None then None
      else env.rv_offered (header answer.rs_headers "content-digest") in
    match offered with
    | Some (Invalid alg) ->
      fail (error "binary_digest_mismatch" ("The server's " ^ alg ^ " digest is not a base64 value."))
    | Some (Offered (alg, v)) ->
      part := Option.map (fun h -> (alg, v, h alg)) env.rv_hasher
    | None -> part := None in

  (* A whole answer (a 200) replaces whatever the partial held. *)
  let whole (answer : response) (ex : resume_expect) =
    p.pt_truncate ();
    offset := 0;
    total := ex.re_length;
    digest := ex.re_digest;
    etag := String.trim (header answer.rs_headers "etag") in

  (* A token's partial takes only its continuation, or a whole file where a
     restart is allowed; anything else leaves it as it was. *)
  (match from with
   | None -> ()
   | Some tk ->
     if continues !res tk.tk_offset (Some tk.tk_size) tk.tk_etag <> None then begin
       offset := tk.tk_offset;
       total := Some tk.tk_size;
       let offered = if first.re_coded then None else env.rv_offered (header !res.rs_headers "repr-digest") in
       (match offered with
        | Some (Invalid alg) ->
          fail (error "binary_digest_mismatch" ("The server's " ^ alg ^ " digest is not a base64 value."))
        | _ -> ());
       digest := (match offered, env.rv_hasher with
           | Some (Offered (alg, v)), Some _ -> Some (alg, v)
           | _ -> None);
       (* Only a digest of the whole file can stand for it. *)
       if !digest = None && getp opts "requireDigest" = Bool true then begin
         Sdk_binary.cancel_response !res;
         p.pt_keep ();
         raise (error "binary_digest_required" ("The server offered no digest of the whole " ^
                                                "file with the rest of it, and this SDK requires one (option " ^
                                                Sdk_option.feature_path "binary" "requireDigest" ^ ")."))
       end;
       part_of !res;
       set "restarted" (Bool false)
     end
     else if !res.rs_status = 206 || not restart then begin
       Sdk_binary.cancel_response !res;
       p.pt_keep ();
       raise (if !res.rs_status = 206 then invalid "the server answered a range other than the rest of the file"
              else if !etag <> tk.tk_etag then error "binary_changed" "The file changed since the partial was kept."
              else invalid "the server answered the whole file where the rest was asked for")
     end
     else begin
       (try whole !res first with e -> fail e);
       set "restarted" (Bool true)
     end);

  let hash = ref (hasher_of !digest) in
  (match !hash with
   | Some h when 0 < !offset ->
     (* Raised as it is, past fail(): the answer in hand is still let go. *)
     (try
        let next = p.pt_read () in
        let rec feed () = match next () with Some c -> h.hs_update c; feed () | None -> () in
        feed ()
      with e -> Sdk_binary.cancel_response !res; raise e)
   | _ -> ());
  (match !total with Some t -> set "total" (vint_of t) | None -> ());
  set "count" (vint_of !offset);
  let tick () = match getp tmap "tick" with Func _ as t -> ignore (call_vfn t (Bool false)) | _ -> () in

  let append () : exn option =
    let next = env.rv_body_chunks !res in
    let rec loop () =
      if env.rv_cancelled () then raise (error "request_aborted" "The file transfer was cancelled.");
      match next () with
      | None -> ()
      | Some "" -> loop ()
      | Some chunk ->
        let n = String.length chunk in
        (match !total with
         | Some t when t < !offset + n ->
           raise (error "binary_truncated" ("The server sent more than the " ^ string_of_int t ^ " bytes it declared."))
         | _ -> ());
        (match !expect.re_cap with
         | Some (cap, name) when cap < !offset + n ->
           raise (error "binary_too_large" ("response: body is longer than " ^ name ^ " (" ^ string_of_int cap ^ " bytes)"))
         | _ -> ());
        Option.iter (fun h -> h.hs_update chunk) !hash;
        Option.iter (fun (_, _, h) -> h.hs_update chunk) !part;
        out.so_write chunk;
        offset := !offset + n;
        set "count" (vint_of !offset);
        tick ();
        loop () in
    match loop () with
    | () ->
      (match !total with
       | Some t when !offset <> t ->
         let e = error "binary_truncated" ("The server sent " ^ string_of_int !offset ^ " of the " ^
                                           string_of_int t ^ " bytes it declared.") in
         short := Some e;
         Some e
       | _ -> None)
    | exception e -> Some e in

  (* One answer's body appended to the partial: None when it is whole. The
     answer is let go however its body ends, before the rest is asked for. *)
  let drain () : exn option =
    Fun.protect ~finally:(fun () -> Sdk_binary.cancel_response !res) append in

  let resumable (e : exn) =
    ((match !short with Some s -> s == e | None -> false) || not (List.mem (code_of e) final))
    && not (env.rv_cancelled ()) in

  (* The rest of the file asked again, from what is verified so far. *)
  let again () : (response, exn) Stdlib.result =
    let u = cu ctx in
    match u.u_make_fetch_def ctx with
    | (_, Some e) -> Error (Sdk_error_exc e)
    | (def, None) ->
      let headers = empty_map () in
      let given = getp def "headers" in
      List.iter (fun k ->
          let l = String.lowercase_ascii k in
          if l <> "range" && l <> "if-range" then setp headers k (getp given k)) (keysof given);
      setp headers "range" (Str ("bytes=" ^ string_of_int !offset ^ "-" ^
                                 (match !total with Some t -> string_of_int (t - 1) | None -> "")));
      setp headers "if-range" (Str !etag);
      setp def "headers" headers;
      let url = match getp def "url" with Str s -> s | _ -> "" in
      match u.u_fetcher ctx url def with
      | (_, Some e) -> Error (Sdk_error_exc e)
      | (Map _ as m, None) -> Ok (Sdk_runtime.new_response m)
      | _ -> Error (error "request_no_response" "response: undefined")
      | exception e -> Error e in

  let attempt = ref 1 in
  set "attempt" (vint_of !attempt);
  let rec run (failure : exn option) =
    match failure with
    | None -> ()
    | Some f ->
      if not (resumable f) || !offset = 0 || not (strong !etag) || attempts <= !attempt then fail f;
      let rec ask () =
        incr attempt;
        set "attempt" (vint_of !attempt);
        match again () with
        | Error e ->
          if attempts <= !attempt || not (resumable e) then fail e;
          ask ()
        | Ok next when next.rs_status = 206 ->
          res := next;
          (match continues next !offset !total !etag with
           | Some end_ ->
             total := Some end_;
             set "total" (vint_of end_)
           | None ->
             fail (error "binary_truncated" "The server answered a resume with a range other than the rest of the file."));
          (try ignore (Sdk_binary.answered_file ctx.c_point next.rs_headers (getp opts "identity" <> Bool false))
           with e -> fail e);
          part_of next;
          set "restarted" (Bool false)
        | Ok next when next.rs_status = 200 ->
          res := next;
          if not restart && String.trim (header next.rs_headers "etag") <> !etag then
            fail (error "binary_changed"
                    "The file changed during the download, and this SDK does not restart one (option restart: false).");
          let ex = (try env.rv_whole next with e -> fail e) in
          part := None;
          (try whole next ex with e ->
             (* Raised as it is, past fail(): the answer in hand and the
                partial are still let go. *)
             Sdk_binary.cancel_response !res;
             (try out.so_abort () with _ -> ());
             env.rv_drop p.pt_part;
             raise e);
          expect := ex;
          hash := hasher_of !digest;
          (match !total with Some t -> set "total" (vint_of t) | None -> ());
          set "count" (vint_of 0);
          set "restarted" (Bool true)
        | Ok next ->
          res := next;
          fail (error "binary_truncated"
                  ("The download broke at " ^ string_of_int !offset ^
                   (match !total with Some t -> " of " ^ string_of_int t | None -> "") ^
                   " bytes, and a resume was answered with status " ^ string_of_int next.rs_status ^ ".")) in
      ask ();
      run (drain ()) in
  run (drain ());

  (match !part with
   | Some (alg, v, h) when h.hs_digest () <> v ->
     fail (error "binary_digest_mismatch" ("The rest of the file does not match its " ^ alg ^ " digest."))
   | _ -> ());
  (match !hash, !digest with
   | Some h, Some (alg, v) ->
     if h.hs_digest () <> v then
       fail (error "binary_digest_mismatch" ("The file does not match its " ^ alg ^ " digest."));
     env.rv_digest alg true
   | None, Some (alg, _) -> env.rv_digest alg false
   | _ -> ());
  (try out.so_commit () with e -> (try out.so_abort () with _ -> ()); raise e);
  env.rv_drop p.pt_part

let plugin () : binary_plugin = Resume_plugin { rp_check = check; rp_receive = receive }

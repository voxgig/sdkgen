(* ProjectName SDK utility: make_url *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers
open Sdk_param

let make_url_util (ctx : ctx) : (string * sdk_error option) =
  match ctx.c_spec, ctx.c_result with
  | None, _ -> ("", Some (ctx_make_error ctx "url_no_spec" "Expected context spec property to be defined."))
  | _, None -> ("", Some (ctx_make_error ctx "url_no_result" "Expected context result property to be defined."))
  | Some spec, Some result ->
    let url = ref (join ~sep:(Str "/") ~url:true (ja [Str spec.sp_base; Str spec.sp_prefix; Str spec.sp_path; Str spec.sp_suffix])) in
    (* A route ending in a slash keeps it, as defined or as passed to direct(), for
     * Django, and a host with no path takes /, or luasocket reads a query as the host. *)
    let ends_slash s = String.length s > 0 && '/' = s.[String.length s - 1] in
    let orig_slash = match getp ctx.c_point "orig" with Str o -> ends_slash o | _ -> false in
    if (orig_slash || ends_slash spec.sp_path) && spec.sp_suffix = "" && not (ends_slash !url)
    then url := !url ^ "/";
    let ulen = String.length !url in
    let rec scheme_end i =
      if i + 3 > ulen then -1 else if String.sub !url i 3 = "://" then i else scheme_end (i + 1) in
    let authority = scheme_end 0 in
    if 0 < authority && not (String.exists (fun c -> c = '/' || c = '?' || c = '#')
                               (String.sub !url (authority + 3) (ulen - authority - 3)))
    then url := !url ^ "/";
    let resmatch = empty_map () in
    List.iter (fun key ->
        let v = getp spec.sp_params key in
        if not (is_noval v) then begin
          let encoded = escurl_s (vstring v) in
          url := str_replace_all !url ("{" ^ key ^ "}") encoded;
          setp resmatch key v
        end) (keysof spec.sp_params);
    (* A placeholder left in the route would send the request to the wrong
     * route. The base's own placeholders are server variables, resolved with
     * the options. *)
    let rec root s = if ends_slash s then root (String.sub s 0 (String.length s - 1)) else s in
    let base = root spec.sp_base in
    let blen = String.length base in
    let route =
      if String.length !url >= blen && String.sub !url 0 blen = base
      then String.sub !url blen (String.length !url - blen) else !url in
    (* A whole . or .. is a dot segment, which moves the request to another route. *)
    let dot = List.find_opt (fun key ->
        let v = getp spec.sp_params key in
        not (is_noval v) && List.mem (vstring v) ["."; ".."]) (keysof spec.sp_params) in
    match dot with
    | Some key ->
      ("", Some (ctx_make_error ctx "url_param_invalid"
         ("URL path parameter " ^ key ^ " cannot be \"" ^ vstring (getp spec.sp_params key) ^ "\".")))
    | None ->
    match placeholders route with
    | _ :: _ as unfilled ->
      ("", Some (ctx_make_error ctx "url_param_missing"
         ("URL path has no value for " ^ String.concat ", " unfilled ^ ".")))
    | [] ->
      let qsep = ref "?" in
      List.iter (fun key ->
          let v = getp spec.sp_query key in
          if not (is_noval v) then begin
            url := !url ^ !qsep ^ escurl_s key ^ "=" ^ escurl_s (vstring v);
            qsep := "&";
            (* Sent with the request, never recorded as the entity's match. *)
            if not (List.mem key spec.sp_authquery) then setp resmatch key v
          end) (keysof spec.sp_query);
      result.rt_resmatch <- resmatch;
      (!url, None)

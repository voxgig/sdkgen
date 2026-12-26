(* ProjectName SDK utility: result_basic *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers

(* A 401 or 403 to a request the auth step marked as sent without a
 * credential names the options the set takes that the client has not set and
 * the feature it needs that is off, or says auth is switched off. No mark, no hint. *)
let credential_hint (ctx : ctx) (status : int) : string =
  let mark = match scratch_get ctx "credential" with Some m -> m | None -> Noval in
  let needs = match getp mark "needs" with List r -> !r | _ -> [] in
  let unset = match getp mark "unset" with List r -> List.map stringify !r | _ -> [] in
  let unsent = match getp mark "sent" with Bool false -> true | _ -> false in
  if (status <> 401 && status <> 403) || not unsent || [] = needs then ""
  else match getp mark "off" with
    | Bool true -> ": auth is switched off for this client"
    | _ ->
      let many = 1 < List.length unset in
      let named = match List.rev unset with
        | last :: (_ :: _ :: _ as before) -> String.concat ", " (List.rev before) ^ " and " ^ last
        | _ -> String.concat " and " unset in
      let missing =
        (if [] = unset then []
         else ["the " ^ named ^ (if many then " options are" else " option is") ^ " not set"])
        @ (match getp mark "feature" with
            | Str feature -> ["the " ^ feature ^ " feature is not active"]
            | _ -> []) in
      if [] = missing then "" else ": " ^ String.concat (if many then ", and " else " and ") missing

let result_basic_util (ctx : ctx) : unit =
  match ctx.c_response, ctx.c_result with
  | Some response, Some result ->
    result.rt_status <- response.rs_status;
    result.rt_status_text <- response.rs_status_text;
    if result.rt_status >= 400 then begin
      let msg = "request: " ^ string_of_int result.rt_status ^ ": " ^ result.rt_status_text
                ^ credential_hint ctx result.rt_status in
      (match result.rt_err with
       | Some prev -> result.rt_err <- Some (ctx_make_error ctx "request_status" (prev.err_msg ^ ": " ^ msg))
       | None -> result.rt_err <- Some (ctx_make_error ctx "request_status" msg))
    end else (match response.rs_err with Some e -> result.rt_err <- Some e | None -> ())
  | _ -> ()

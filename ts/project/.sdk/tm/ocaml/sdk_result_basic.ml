(* ProjectName SDK utility: result_basic *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers

let result_basic_util (ctx : ctx) : unit =
  match ctx.c_response, ctx.c_result with
  | Some response, Some result ->
    result.rt_status <- response.rs_status;
    result.rt_status_text <- response.rs_status_text;
    if result.rt_status >= 400 then begin
      let msg = "request: " ^ string_of_int result.rt_status ^ ": " ^ result.rt_status_text in
      (match result.rt_err with
       | Some prev -> result.rt_err <- Some (ctx_make_error ctx "request_status" (prev.err_msg ^ ": " ^ msg))
       | None -> result.rt_err <- Some (ctx_make_error ctx "request_status" msg))
    end else (match response.rs_err with Some e -> result.rt_err <- Some e | None -> ())
  | _ -> ()

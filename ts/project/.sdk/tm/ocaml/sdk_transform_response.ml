(* ProjectName SDK utility: transform_response *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers

let transform_response_util (ctx : ctx) : value =
  (match ctx.c_spec with Some s -> s.sp_step <- "resform" | None -> ());
  match ctx.c_result with
  | None -> Noval
  | Some result ->
    if not result.rt_ok then Noval
    else if Sdk_result_body.is_event_record ctx result then
      (result.rt_resdata <- result.rt_body; result.rt_body)
    else
      (match to_map (getp ctx.c_point "transform") with
       | Map _ as tr ->
         (match getp tr "res" with
          | Noval -> Noval
          | resform ->
            let input = jo [
              ("ok", Bool result.rt_ok); ("status", vint_of result.rt_status);
              ("statusText", Str result.rt_status_text); ("headers", result.rt_headers);
              ("body", result.rt_body);
              ("err", (match result.rt_err with Some e -> jo [("message", Str e.err_msg)] | None -> Noval));
              ("resdata", result.rt_resdata); ("resmatch", result.rt_resmatch) ] in
            let resdata = match Sdk_transform_request.form_path resform with
              | Some path -> getpath input (Str path)
              | None -> transform input resform in
            result.rt_resdata <- resdata; resdata)
       | _ -> Noval)

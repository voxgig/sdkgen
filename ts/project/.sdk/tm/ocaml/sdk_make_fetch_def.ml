(* ProjectName SDK utility: make_fetch_def *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers
open Sdk_media

let make_fetch_def_util (ctx : ctx) : (value * sdk_error option) =
  match ctx.c_spec with
  | None -> (Noval, Some (ctx_make_error ctx "fetchdef_no_spec" "Expected context spec property to be defined."))
  | Some spec ->
    if ctx.c_result = None then ctx.c_result <- Some (new_result (empty_map ()));
    spec.sp_step <- "prepare";
    (match (cu ctx).u_make_url ctx with
     | (_, Some err) -> (Noval, Some err)
     | (url, None) ->
       spec.sp_url <- url;
       let fetchdef = jo [("url", Str url); ("method", Str spec.sp_method); ("headers", spec.sp_headers)] in
       (match ctx.c_ctrl.ctrl_signal with Func _ as s -> setp fetchdef "signal" s | _ -> ());
       (* A map or a list is JSON, and so is a scalar on a point that declares
          a JSON body. Anything else goes as given. *)
       (match spec.sp_body with
        | Noval -> ()
        | (Map _ | List _) as b -> setp fetchdef "body" (Str (jsonify b))
        | (Str _ | Num _ | Bool _) as b when is_json_request ctx.c_point ->
          setp fetchdef "body" (Str (jsonify b))
        | b -> setp fetchdef "body" b);
       (fetchdef, None))

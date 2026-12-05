(* ProjectName SDK utility: make_error *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers
open Sdk_clean

(* The error prints as the cleaned pieces make_error attached. *)
let () =
  Printexc.register_printer (function
      | Sdk_error_exc e ->
        Some ("Sdk_error_exc " ^ jsonify ~flags:(jo [("indent", Num 0.)])
                (jo [("code", Str e.err_code); ("message", Str e.err_msg);
                     ("result", e.err_result); ("spec", e.err_spec)]))
      | _ -> None)

let make_error_util (ctx : ctx) (err_opt : sdk_error option) : value =
  let op = ctx.c_op in
  let opname = if op.op_name = "" || op.op_name = "_" then "unknown operation" else op.op_name in
  let result = match ctx.c_result with Some r -> r | None -> new_result (empty_map ()) in
  result.rt_ok <- false;
  let err =
    match err_opt with
    | Some e -> e
    | None -> (match result.rt_err with Some e -> e | None -> ctx_make_error ctx "unknown" "unknown error")
  in
  let msg = "ProjectNameSDK: " ^ opname ^ ": " ^ err.err_msg in
  let msg = match (cu ctx).u_clean ctx (Str msg) with Str s -> s | _ -> msg in
  result.rt_err <- None;
  clean_explain ctx;
  (match ctx.c_ctrl.ctrl_explain with
   | Map _ -> setp ctx.c_ctrl.ctrl_explain "err" (jo [("message", Str msg)])
   | _ -> ());
  (* Cleaned COPIES of the result and spec, never the live objects. *)
  (* A hook's own error supplies the code as well as the message. *)
  let code = match (cu ctx).u_clean ctx (Str err.err_code) with Str s -> s | _ -> err.err_code in
  let sdk_err = {
    err_code = code; err_msg = msg;
    err_result = (cu ctx).u_clean ctx (result_to_value result);
    err_spec = (match ctx.c_spec with Some s -> (cu ctx).u_clean ctx (spec_to_value s) | None -> Noval);
    err_resume = Option.map (clean_token ctx) err.err_resume;
  } in
  ctx.c_ctrl.ctrl_err <- Some sdk_err;
  (* Fire PreUnexpected so features hooked on it close/record error paths
     that never reach PreDone (e.g. a PrePoint short-circuit). Fires after
     ctrl_err is set so hooks can read the error; features guard against
     double-recording when PreDone already fired. *)
  ctx.c_unexpected_fired <- true;
  (cu ctx).u_feature_hook ctx "PreUnexpected";
  if ctx.c_ctrl.ctrl_throw = Some false then result.rt_resdata
  else raise (Sdk_error_exc sdk_err)

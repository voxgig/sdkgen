(* ProjectName SDK utility: make_response *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers

let make_response_util (ctx : ctx) : (response option * sdk_error option) =
  match Hashtbl.find_opt ctx.c_out "response" with
  | Some (OErr e) -> (None, Some e)
  | Some (OResponse r) -> (Some r, None)
  | _ ->
    let u = cu ctx in
    (match ctx.c_spec with
     | None -> (None, Some (ctx_make_error ctx "response_no_spec" "Expected context spec property to be defined."))
     | Some spec ->
       (match ctx.c_response with
        | None -> (None, Some (ctx_make_error ctx "response_no_response" "Expected context response property to be defined."))
        | Some response ->
          (match ctx.c_result with
           | None -> (None, Some (ctx_make_error ctx "response_no_result" "Expected context result property to be defined."))
           | Some result ->
             spec.sp_step <- "response";
             (* A body reader that raises (a non-JSON body) fails the result,
              * as in ts; it must not escape the pipeline with the raw spec
              * still on the explain record. *)
             (try
                u.u_result_basic ctx; u.u_result_headers ctx; u.u_result_body ctx;
                (* GraphQL reports failures as a top-level `errors` array under
                 * HTTP 200, so result_basic's status check never sees them.
                 * Lift them here, before the response transform tries to
                 * unwrap data that is not there. *)
                ignore (u.u_graphql_errors ctx);
                ignore (u.u_transform_response ctx);
                if result.rt_err = None then result.rt_ok <- true
              with
              | Body_error err -> result.rt_err <- Some err
              | e ->
                result.rt_err <- Some (ctx_make_error ctx "response_body" (Printexc.to_string e)));
             (match ctx.c_ctrl.ctrl_explain with Map _ -> setp ctx.c_ctrl.ctrl_explain "result" (result_to_value result) | _ -> ());
             (Some response, None))))

(* ProjectName SDK utility: make_result *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers

let make_result_util (ctx : ctx) : (result option * sdk_error option) =
  match Hashtbl.find_opt ctx.c_out "result" with
  | Some (OErr e) -> (None, Some e)
  | Some (OResult r) -> (Some r, None)
  | _ ->
    let u = cu ctx in
    let op = ctx.c_op in
    (match ctx.c_spec with
     | None -> (None, Some (ctx_make_error ctx "result_no_spec" "Expected context spec property to be defined."))
     | Some spec ->
       (match ctx.c_result with
        | None -> (None, Some (ctx_make_error ctx "result_no_result" "Expected context result property to be defined."))
        | Some result ->
          spec.sp_step <- "result";
          ignore (u.u_transform_response ctx);
          if op.op_name = "list" then begin
            let resdata = result.rt_resdata in
            result.rt_resdata <- empty_list ();
            (match resdata, ctx.c_entity with
             | List r, Some entity ->
               let entries = List.map (fun entry ->
                   let ent = entity.e_make () in
                   ent.e_data_set entry;
                   entry) !r in
               result.rt_resdata <- lst entries
             | _ -> ())
          end;
          (match ctx.c_ctrl.ctrl_explain with Map _ -> setp ctx.c_ctrl.ctrl_explain "result" (result_to_value result) | _ -> ());
          (Some result, None)))

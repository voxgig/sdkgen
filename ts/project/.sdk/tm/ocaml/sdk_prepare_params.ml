(* ProjectName SDK utility: prepare_params *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers
open Sdk_param

let prepare_params_util (ctx : ctx) : value =
  let params =
    match getp ctx.c_point "args" with
    | Map _ as args -> (match getp args "params" with List r -> !r | _ -> [])
    | _ -> []
  in
  let out = empty_map () in
  List.iter (function
      | Map _ as pv ->
        let pd = param_def_of_value pv in
        let v = (cu ctx).u_param ctx pd in
        if not (is_noval v) && pd.pd_name <> "" then setp out pd.pd_name v
      | _ -> ()) params;
  out

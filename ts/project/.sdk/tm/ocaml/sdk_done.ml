(* ProjectName SDK utility: done *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers
open Sdk_clean

let done_util (ctx : ctx) : value =
  clean_explain ctx;
  match ctx.c_result with
  | Some result when result.rt_ok -> result.rt_resdata
  | _ -> (cu ctx).u_make_error ctx None

(* ProjectName SDK utility: prepare_path *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers

let prepare_path_util (ctx : ctx) : string =
  let parts = match getp ctx.c_point "parts" with List _ as l -> l | _ -> empty_list () in
  join ~sep:(Str "/") ~url:true parts

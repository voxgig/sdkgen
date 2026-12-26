(* ProjectName SDK utility: feature_init *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers

let feature_init_util (ctx : ctx) (f : feature) : unit =
  let fopts = Sdk_option.feature_options ctx f.f_name in
  if getp fopts "active" = Bool true then f.f_init ctx fopts

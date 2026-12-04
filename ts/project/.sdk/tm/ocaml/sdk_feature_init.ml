(* ProjectName SDK utility: feature_init *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers

let feature_init_util (ctx : ctx) (f : feature) : unit =
  let fname = f.f_name in
  let fopts = ref (empty_map ()) in
  (match getp ctx.c_options "feature" with
   | Map _ as feature_opts ->
     (match getp feature_opts fname with Map _ as fo -> fopts := fo | _ -> ())
   | _ -> ());
  if getp !fopts "active" = Bool true then f.f_init ctx !fopts

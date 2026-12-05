(* ProjectName SDK utility: result_headers *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers

let result_headers_util (ctx : ctx) : unit =
  match ctx.c_result with
  | None -> ()
  | Some result ->
    (match ctx.c_response with
     | Some response -> (match response.rs_headers with Map _ as m -> result.rt_headers <- m | _ -> result.rt_headers <- empty_map ())
     | None -> result.rt_headers <- empty_map ())

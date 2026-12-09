(* ProjectName SDK utility: feature_add *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers

let feature_add_util (ctx : ctx) (f : feature) : unit =
  let client = cc ctx in
  let pos key =
    match to_map f.f_options with
    | Map _ -> (match getp f.f_options key with Str s -> Some s | _ -> None)
    | _ -> None
  in
  let before = pos "__before__" and after = pos "__after__" and replace = pos "__replace__" in
  let feats = client.cl_features in
  let positioned =
    if before <> None || after <> None || replace <> None then begin
      let rec go acc = function
        | [] -> None
        | ef :: rest ->
          let n = ef.f_name in
          if before = Some n then Some (List.rev_append acc (f :: ef :: rest))
          else if after = Some n then Some (List.rev_append acc (ef :: f :: rest))
          else if replace = Some n then Some (List.rev_append acc (f :: rest))
          else go (ef :: acc) rest
      in go [] feats
    end else None
  in
  match positioned with
  | Some l -> client.cl_features <- l
  | None -> client.cl_features <- feats @ [f]

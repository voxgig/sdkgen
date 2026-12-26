(* ProjectName SDK utility: make_context *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers

let default_ctxspec () : ctxspec =
  { cs_opname = None; cs_client = None; cs_utility = None; cs_ctrl = None;
    cs_meta = None; cs_config = None; cs_entopts = None; cs_options = None;
    cs_entity = None; cs_shared = None; cs_opmap = None; cs_data = None;
    cs_reqdata = None; cs_match = None; cs_reqmatch = None; cs_point = None;
    cs_spec = None; cs_result = None; cs_response = None; cs_sources = None }

(* Every request racing to build this Operation gets the one stored first. *)
let rec store_op (opmap : operation OpMap.t Atomic.t) (key : string) (op : operation) : operation =
  let seen = Atomic.get opmap in
  match OpMap.find_opt key seen with
  | Some stored -> stored
  | None ->
    if Atomic.compare_and_set opmap seen (OpMap.add key op seen) then op
    else store_op opmap key op

let resolve_op (ctx : ctx) (opname : string) : operation =
  let entname = match ctx.c_entity with Some e -> e.e_name | None -> "_" in
  let cache_key = entname ^ ":" ^ opname in
  match OpMap.find_opt cache_key (Atomic.get ctx.c_opmap) with
  | Some op -> op
  | None ->
    if opname = "" then new_operation (empty_map ())
    else begin
      let opcfg = getpath_s ctx.c_config ("entity." ^ entname ^ ".op." ^ opname) in
      let inpt = if opname = "update" || opname = "create" || opname = "patch" then "data" else "match" in
      let points =
        match to_map opcfg with
        | Map _ -> (match getp opcfg "points" with List _ as l -> l | _ -> empty_list ())
        | _ -> empty_list ()
      in
      let op = new_operation
          (jo [("entity", Str entname); ("name", Str opname);
               ("input", Str inpt); ("points", points)]) in
      store_op ctx.c_opmap cache_key op
    end

let make_context_impl (cs : ctxspec) (basectx : ctx option) : ctx =
  let id = "C" ^ string_of_int (10000000 + Random.int 90000000) in
  let client =
    match cs.cs_client with Some _ as c -> c
    | None -> (match basectx with Some b -> b.c_client | None -> None) in
  let utility =
    match cs.cs_utility with Some _ as u -> u
    | None -> (match basectx with Some b -> b.c_utility | None -> None) in
  let ctrl =
    match cs.cs_ctrl with
    | Some (Map _ as cr) ->
      let c = new_control () in
      (match getp cr "throw_err" with
       | Bool b -> c.ctrl_throw <- Some b
       | _ -> (match getp cr "throw" with Bool b -> c.ctrl_throw <- Some b | _ -> ()));
      (match getp cr "explain" with Map _ as m -> c.ctrl_explain <- m | _ -> ());
      (match getp cr "actor" with Noval -> () | a -> c.ctrl_actor <- a);
      (match getp cr "paging" with Map _ as m -> c.ctrl_paging <- m | _ -> ());
      (match getp cr "transfer" with Map _ as m -> c.ctrl_transfer <- m | _ -> ());
      (match getp cr "signal" with Func _ as s -> c.ctrl_signal <- s | _ -> ());
      (match getp cr "accept" with Str a -> c.ctrl_accept <- Some a | _ -> ());
      (match getp cr "headers" with Map _ as m -> c.ctrl_headers <- m | _ -> ());
      c
    | _ -> (match basectx with
        | Some b when cs.cs_opname = None -> b.c_ctrl
        | _ -> new_control ())
  in
  let meta =
    match cs.cs_meta with Some (Map _ as m) -> m
    | _ -> (match basectx with
        | Some b -> (match b.c_meta with Map _ as m -> m | _ -> empty_map ())
        | None -> empty_map ()) in
  let config =
    match cs.cs_config with Some (Map _ as m) -> m
    | _ -> (match basectx with Some b -> b.c_config | None -> Noval) in
  let entopts =
    match cs.cs_entopts with Some (Map _ as m) -> m
    | _ -> (match basectx with Some b -> b.c_entopts | None -> Noval) in
  let options =
    match cs.cs_options with Some (Map _ as m) -> m
    | _ -> (match basectx with Some b -> b.c_options | None -> Noval) in
  let optable = match basectx with Some b -> b.c_optable | None -> None in
  let cleancfg = match basectx with Some b -> b.c_cleancfg | None -> Noval in
  let entity =
    match cs.cs_entity with Some _ as e -> e
    | None -> (match basectx with Some b -> b.c_entity | None -> None) in
  let shared =
    match cs.cs_shared with Some (Map _ as m) -> m
    | _ -> (match basectx with Some b -> b.c_shared | None -> Noval) in
  let opmap =
    match cs.cs_opmap with Some h -> h
    | None -> (match basectx with Some b -> b.c_opmap | None -> Atomic.make OpMap.empty) in
  let mapof = function Some d -> (match to_map d with Map _ as m -> m | _ -> empty_map ()) | None -> empty_map () in
  let data = mapof cs.cs_data and reqdata = mapof cs.cs_reqdata
  and mtch = mapof cs.cs_match and reqmatch = mapof cs.cs_reqmatch in
  let point =
    match cs.cs_point with Some (Map _ as m) -> m
    | _ -> (match basectx with Some b -> b.c_point | None -> Noval) in
  let spec = match cs.cs_spec with Some _ as s -> s | None -> (match basectx with Some b -> b.c_spec | None -> None) in
  let result = match cs.cs_result with Some _ as r -> r | None -> (match basectx with Some b -> b.c_result | None -> None) in
  let response = match cs.cs_response with Some _ as r -> r | None -> (match basectx with Some b -> b.c_response | None -> None) in
  let ctx = {
    c_id = id; c_out = Hashtbl.create 8; c_ctrl = ctrl; c_meta = meta;
    c_client = client; c_utility = utility; c_op = new_operation (empty_map ());
    c_point = point; c_config = config; c_entopts = entopts; c_options = options;
    c_optable = optable; c_cleancfg = cleancfg;
    c_opmap = opmap; c_response = response; c_result = result; c_spec = spec;
    c_data = data; c_reqdata = reqdata; c_match = mtch; c_reqmatch = reqmatch;
    c_entity = entity; c_shared = shared; c_scratch = Hashtbl.create 8;
    c_unexpected_fired = false;
    c_given = Option.value cs.cs_sources ~default:[]; c_sources = None;
  } in
  let opname = match cs.cs_opname with Some s -> s | None -> "" in
  ctx.c_op <- resolve_op ctx opname;
  ctx

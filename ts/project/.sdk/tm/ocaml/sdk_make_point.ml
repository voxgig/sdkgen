(* ProjectName SDK utility: make_point *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers
open Sdk_op_key
open Sdk_param

(* The path parameters of a point that neither the call nor the entity gives
   a value for, looked up as param_util looks them up. *)
let unfilled_params (ctx : ctx) (point : value) : string list =
  match getp point "parts" with
  | List r ->
    List.concat_map (fun part -> match part with Str s -> placeholders s | _ -> []) !r
    |> List.filter_map (fun found ->
        let name = String.sub found 1 (String.length found - 2) in
        match param_value ctx point name with Noval | Null -> Some name | _ -> None)
  | _ -> []

let path_params (point : value) : value list =
  match getp (getp point "args") "params" with List r -> !r | _ -> []

(* Whether the call or its entity holds a select.exist key of a point: one of
   the point's path parameters wherever param_util would find it, any other
   key in the call's argument, the entity's selector or what a handle's call
   takes. *)
let point_has (ctx : ctx) (reqselector : value) (selector : value)
    (point : value) (key : string) : bool =
  if List.exists (fun pd -> match getp pd "name" with Str n -> n = key | _ -> false)
       (path_params point)
  then given (param_value ctx point key)
  else not (is_noval (getp reqselector key)) || not (is_noval (getp selector key))
       || List.exists (fun kind ->
           List.exists (fun arg -> getp arg "name" = Str key && given (handle_arg ctx point kind arg))
             (declared_args point kind))
         ["query"; "header"; "cookie"]

(* Whether the call gives what another point asks for beyond all this one does. *)
let point_outdone (ctx : ctx) (reqselector : value) (point : value) : bool =
  match getp (to_map (getp point "select")) "unless" with
  | List others ->
    List.exists (function
        | List names ->
          List.for_all (fun name -> point_has ctx reqselector Noval point (vstring name)) !names
        | _ -> false) !others
  | _ -> false

(* How many of a point's path parameters the call's own argument names, under
   the parameter's name or the point's alias for it. *)
let point_named (reqselector : value) (point : value) : int =
  List.length (List.filter (fun pd ->
      match getp pd "name" with
      | Str name ->
        let akey = param_alias point name in
        given (getp reqselector name) || (akey <> "" && given (getp reqselector akey))
      | _ -> false) (path_params point))

let rec make_point_util (ctx : ctx) : (value * sdk_error option) =
  match select_point ctx with
  | (point, None) ->
    (* Once the point is known, a body of bytes it answers is refused and the
     * sources its binary fields carry are lifted out of the data. *)
    (match Sdk_binary.bytes_refused ctx with
     | Some err -> (Noval, Some err)
     | None ->
       match Sdk_binary.lift_sources ctx with
       | Some err -> (Noval, Some err)
       | None -> (point, None))
  | refused -> refused

and select_point (ctx : ctx) : (value * sdk_error option) =
  match Hashtbl.find_opt ctx.c_out "point" with
  | Some (OErr e) -> (Noval, Some e)
  | Some (OPoint p) -> ctx.c_point <- p; (p, None)
  | _ ->
    let op = ctx.c_op in
    let allowop = Sdk_option.option ctx Sdk_option.derived_allowop in
    if not (List.exists (Sdk_option.allows allowop) (op_keys ctx)) then
      let action = match op_action ctx with Some a -> ":" ^ a | None -> "" in
      let allow_op = Sdk_option.listed (Sdk_option.option ctx (Sdk_option.entry "allow.op")) in
      (Noval, Some (ctx_make_error ctx "point_op_allow"
        ("Operation \"" ^ op.op_name ^ action ^ "\" not allowed by SDK option " ^
         Sdk_option.path "allow.op" ^ " value: \"" ^ allow_op ^ "\"")))
    else begin
      let points = match op.op_points with List r -> !r | _ -> [] in
      let reqselector, selector =
        if op.op_input = "data" then ctx.c_reqdata, ctx.c_data
        else ctx.c_reqmatch, ctx.c_match in
      (* A lone point still needs the call's action to agree with its own; the
         selection below refuses a mismatch either way. *)
      let agrees single =
        getp reqselector "$action" = getp (to_map (getp single "select")) "$action" in
      match points with
      | [] -> (Noval, Some (ctx_make_error ctx "point_no_points"
          ("Operation \"" ^ op.op_name ^ "\" has no endpoint definitions.")))
      | [single] when agrees single -> ctx.c_point <- single; (ctx.c_point, None)
      | _ ->
        (* Of the points the call satisfies, the one whose path it names most
           closely; the first of equals. *)
        let chosen = ref Noval in
        let best = ref (-1) in
        List.iter (fun point ->
          let select_def = to_map (getp point "select") in
          let found = ref true in
          (match select_def with
           | Map _ ->
             (match getp select_def "exist" with
              | List r ->
                List.iter (fun ek ->
                    if !found then begin
                      if not (point_has ctx reqselector selector point (vstring ek))
                      then found := false
                    end) !r
              | _ -> ())
           | _ -> ());
          if !found then begin
            let req_action = getp reqselector "$action" in
            let select_action = getp select_def "$action" in
            if req_action <> select_action then found := false
          end;
          if !found && not (point_outdone ctx reqselector point) then begin
            let score = point_named reqselector point in
            if !best < score then begin chosen := point; best := score end
          end) points;
        let matched = -1 < !best in
        (* select.exist can list more than the params needed to pick a point
           (for /boards/{id} it is Trello's 17 optional query-includes), so a
           plain {id} call matches NOTHING. Fall back to the entity's own
           route rather than whichever point came last. *)
        if not matched then begin
          (* A request naming an action reaches here only because that
             action's own point failed its exist test, so it is unbuildable
             whatever we pick. Refuse it BEFORE choosing a fallback: the guard
             below compares the chosen point's $action and would wave the
             request through whenever the fallback lands on the action point
             itself. *)
          let unmatched_action = getp reqselector "$action" in
          let acting = if is_noval unmatched_action then [] else
              List.filter (fun p -> getp (to_map (getp p "select")) "$action" = unmatched_action) points in
          (match acting with
           | [] -> ()
           | _ ->
             let missing = List.fold_left (fun acc p ->
                 let keys = match getp (to_map (getp p "select")) "exist" with
                   | List r -> List.map vstring !r
                   | _ -> [] in
                 List.fold_left (fun acc k ->
                     if not (point_has ctx reqselector selector p k) && not (List.mem k acc)
                     then acc @ [k] else acc) acc keys) [] acting in
             raise (Sdk_error_exc (ctx_make_error ctx "point_no_match"
               ("Operation \"" ^ op.op_name ^ "\" action \"" ^ stringify unmatched_action ^
                "\" has no endpoint whose required fields are all given (missing: " ^
                String.concat ", " missing ^ ")."))));
          if not (is_noval unmatched_action) then
            raise (Sdk_error_exc (ctx_make_error ctx "point_action_invalid"
              ("Operation \"" ^ op.op_name ^ "\" action \"" ^ (stringify unmatched_action) ^ "\" is not valid.")));
          (* A terminal parameter marks a record route (/boards/{id}); a
             cross-reference ends in the relationship's name
             (/posts/{id}/author). Failing that, the shallower path wins. The
             same rule runs at generation time, in helpers/opShape.ts — both
             sides must move together. *)
          let parts_len p =
            match getp p "parts" with List r -> List.length !r | _ -> 0 in
          let terminal_param p =
            match getp p "parts" with
            | List r ->
              (match List.rev !r with
               | last :: _ ->
                 let s = vstring last in
                 String.length s > 0 && s.[0] = '{'
               | [] -> false)
            | _ -> false in
          let own_point pts =
            List.fold_left (fun best cand ->
                let ct = terminal_param cand and bt = terminal_param best in
                if ct <> bt then (if ct then cand else best)
                else if parts_len cand < parts_len best then cand else best)
              (List.hd pts) pts in
          (* A call without an action falls back to a point without one, as
             generation does, and only to a route the call can fill. *)
          let plain = List.filter (fun p ->
              is_noval (getp (to_map (getp p "select")) "$action")) points in
          if plain = [] then
            raise (Sdk_error_exc (ctx_make_error ctx "point_action_required"
              ("Operation \"" ^ op.op_name ^ "\" has only action endpoints; pass $action to choose one.")));
          match List.filter (fun p -> unfilled_params ctx p = []) plain with
          | [] ->
            raise (Sdk_error_exc (ctx_make_error ctx "point_no_match"
              ("Operation \"" ^ op.op_name ^ "\" has no endpoint whose path parameters are all given (missing: " ^
               String.concat ", " (unfilled_params ctx (own_point plain)) ^ ").")))
          | fillable -> chosen := own_point fillable
        end;
        let req_action = getp reqselector "$action" in
        if not (is_noval req_action) && not (is_noval !chosen) then begin
          let point_select = to_map (getp !chosen "select") in
          let point_action = getp point_select "$action" in
          if req_action <> point_action then
            raise (Sdk_error_exc (ctx_make_error ctx "point_action_invalid"
              ("Operation \"" ^ op.op_name ^ "\" action \"" ^ (match stringify req_action with s -> s) ^ "\" is not valid.")))
        end;
        ctx.c_point <- !chosen;
        (ctx.c_point, None)
    end

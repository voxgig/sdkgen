(* ProjectName SDK utility: make_request *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers
open Sdk_transfer

(* A request that declares no bytes is whole with its headers, so what its
 * sources give is seen before they go. *)
let check_empty (spec : spec) (fetchdef : value) : unit =
  match spec.sp_plan with
  | Some plan when plan_size plan = Some 0 -> ignore (call_vfn (getp fetchdef "body") Noval)
  | _ -> ()

let make_request_util (ctx : ctx) : (response option * sdk_error option) =
  match Hashtbl.find_opt ctx.c_out "request" with
  | Some (OErr e) -> (None, Some e)
  | Some (OResponse r) -> (Some r, None)
  | _ ->
    let u = cu ctx in
    let response = ref (new_response (empty_map ())) in
    let result = new_result (empty_map ()) in
    ctx.c_result <- Some result;
    (match ctx.c_spec with
     | None -> (None, Some (ctx_make_error ctx "request_no_spec" "Expected context spec property to be defined."))
     | Some spec ->
       (match u.u_make_fetch_def ctx with
        | (_, Some err) ->
          (!response).rs_err <- Some err;
          ctx.c_response <- Some !response;
          spec.sp_step <- "postrequest";
          (Some !response, None)
        | (fetchdef, None) ->
          (* The transfer record holds a read's bytes once it ends: explain
             is given the definition without it. *)
          (match ctx.c_ctrl.ctrl_explain with
           | Map _ ->
             let shown = empty_map () in
             List.iter (fun k -> if k <> "transfer" && k <> "reopen" then setp shown k (getp fetchdef k))
               (keysof fetchdef);
             setp ctx.c_ctrl.ctrl_explain "fetchdef" shown
           | _ -> ());
          (* What the transport is handed, for the hooks after this step. *)
          scratch_set ctx "fetchdef" fetchdef;
          spec.sp_step <- "prerequest";
          let url = match getp fetchdef "url" with Str s -> s | _ -> "" in
          (* A source that failed while the transport read it says why; the
           * transport's own report names only itself. *)
          let failure () = match spec.sp_plan with Some p -> p.bp_failure | None -> None in
          let cancelled () = signal_cancelled ctx.c_ctrl.ctrl_signal in
          let aborted () = ctx_make_error ctx "request_aborted" "request aborted" in
          let release () = match spec.sp_plan with Some p -> Sdk_binary.plan_release p | None -> () in
          let (fetched, fetch_err) =
            if cancelled () then (Noval, Some (aborted ()))
            else
              Fun.protect ~finally:release (fun () ->
                  try check_empty spec fetchdef; u.u_fetcher ctx url fetchdef
                  with e -> (match failure () with Some f -> (Noval, Some f) | None -> raise e)) in
          let fetch_err = match fetch_err, failure () with
            | Some _, Some f -> Some f
            | e, _ -> e in
          (* A request that failed once its signal cancelled failed because of
             it, whatever the transport returned for it. *)
          (match fetch_err with
           | Some _ when cancelled () -> Sdk_binary.cancel_answer fetched; (!response).rs_err <- Some (aborted ())
           | Some fe -> Sdk_binary.cancel_answer fetched; (!response).rs_err <- Some fe
           | None ->
             if is_noval fetched || fetched = Null then begin
               response := new_response (empty_map ());
               (!response).rs_err <- Some (ctx_make_error ctx "request_no_response" "response: undefined")
             end else (match fetched with
               | Map _ -> register_location ctx url fetched; response := new_response fetched
               | _ -> (!response).rs_err <- Some (ctx_make_error ctx "request_invalid_response" "response: invalid type")));
          spec.sp_step <- "postrequest";
          ctx.c_response <- Some !response;
          (Some !response, None)))

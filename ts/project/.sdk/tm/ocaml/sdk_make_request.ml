(* ProjectName SDK utility: make_request *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers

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
          (match ctx.c_ctrl.ctrl_explain with Map _ -> setp ctx.c_ctrl.ctrl_explain "fetchdef" fetchdef | _ -> ());
          (* What the transport is handed, for the hooks after this step. *)
          scratch_set ctx "fetchdef" fetchdef;
          spec.sp_step <- "prerequest";
          let url = match getp fetchdef "url" with Str s -> s | _ -> "" in
          let cancelled () = signal_cancelled ctx.c_ctrl.ctrl_signal in
          let aborted () = ctx_make_error ctx "request_aborted" "request aborted" in
          let (fetched, fetch_err) =
            if cancelled () then (Noval, Some (aborted ())) else u.u_fetcher ctx url fetchdef in
          (* A request that failed once its signal cancelled failed because of
             it, whatever the transport returned for it. *)
          (match fetch_err with
           | Some _ when cancelled () -> (!response).rs_err <- Some (aborted ())
           | Some fe -> (!response).rs_err <- Some fe
           | None ->
             if is_noval fetched || fetched = Null then begin
               response := new_response (empty_map ());
               (!response).rs_err <- Some (ctx_make_error ctx "request_no_response" "response: undefined")
             end else (match fetched with
               | Map _ -> response := new_response fetched
               | _ -> (!response).rs_err <- Some (ctx_make_error ctx "request_invalid_response" "response: invalid type")));
          spec.sp_step <- "postrequest";
          ctx.c_response <- Some !response;
          (Some !response, None)))

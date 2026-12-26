(* ProjectName SDK utility: make_fetch_def *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers
open Sdk_media

(* A body streamed from its sources: a reader system.fetch pulls as it sends,
 * sized where every part is, and opened again for another attempt only
 * where every source can be read again. Never buffered here. *)
let plan_body (ctx : ctx) (plan : body_plan) (fetchdef : value) : unit =
  let reader () =
    let read = Sdk_binary.plan_open ctx plan in
    Func (fun _ _ _ _ -> match read () with Some chunk -> Str chunk | None -> Noval) in
  setp fetchdef "body" (reader ());
  let headers = empty_map () in
  let given = getp fetchdef "headers" in
  List.iter (fun k ->
      if String.lowercase_ascii k <> "content-length" then setp headers k (getp given k))
    (keysof given);
  (match plan_size plan with
   | Some n -> setp headers "content-length" (Str (string_of_int n))
   | None -> ());
  setp fetchdef "headers" headers;
  if Sdk_binary.plan_replayable plan then
    setp fetchdef "reopen" (Func (fun _ _ _ _ -> reader ()))

(* A server may refuse a content type without a body. A GET, where none does,
 * keeps the client's, and a call that passes a type itself keeps its own. *)
let drop_unused_type (ctx : ctx) (sp : spec) : unit =
  let undeclared = getp (getp ctx.c_point "body") "kind" = Str "none" in
  let bare = Option.is_none sp.sp_plan && is_nullish sp.sp_body
             && (sp.sp_method = "DELETE" || undeclared) in
  if bare && not (List.mem (Sdk_prepare_headers.placed "header" "content-type")
                    (Sdk_prepare_headers.own_names ctx)) then
    Sdk_prepare_headers.drop_headers sp.sp_headers ["content-type"]

let make_fetch_def_util (ctx : ctx) : (value * sdk_error option) =
  match ctx.c_spec with
  | None -> (Noval, Some (ctx_make_error ctx "fetchdef_no_spec" "Expected context spec property to be defined."))
  | Some spec ->
    if ctx.c_result = None then ctx.c_result <- Some (new_result (empty_map ()));
    spec.sp_step <- "prepare";
    (match (cu ctx).u_make_url ctx with
     | (_, Some err) -> (Noval, Some err)
     | (url, None) ->
       spec.sp_url <- url;
       drop_unused_type ctx spec;
       let fetchdef = jo [("url", Str url); ("method", Str spec.sp_method); ("headers", spec.sp_headers)] in
       (match ctx.c_ctrl.ctrl_transfer with
        | Map _ as t ->
          setp fetchdef "transfer" t;
          (* The core read asks for the bytes as stored; the feature's own
             read sets its headers itself. *)
          (match getp t "direction", getp t "receive" with
           | Str "read", (Noval | Null) ->
             let headers = empty_map () in
             let given = spec.sp_headers in
             List.iter (fun k ->
                 if String.lowercase_ascii k <> "accept-encoding" then setp headers k (getp given k))
               (keysof given);
             setp headers "accept-encoding" (Str "identity");
             setp fetchdef "headers" headers
           | _ -> ())
        | _ -> ());
       (match ctx.c_ctrl.ctrl_signal with Func _ as s -> setp fetchdef "signal" s | _ -> ());
       match spec.sp_plan with
       | Some plan when Sdk_binary.plan_spent plan -> (Noval, Some (Sdk_binary.spent_error ()))
       | Some plan -> plan_body ctx plan fetchdef; (fetchdef, None)
       | None ->
         (* A map or a list is JSON, and so is a scalar on a point that declares
            a JSON body. Anything else goes as given. *)
         let json b = Str (jsonify ~flags:(jo [("indent", Num 0.)]) b) in
         (match spec.sp_body with
          | Noval -> ()
          | (Map _ | List _) as b -> setp fetchdef "body" (json b)
          | (Str _ | Num _ | Bool _) as b when is_json_request ctx.c_point ->
            setp fetchdef "body" (json b)
          | b -> setp fetchdef "body" b);
         (fetchdef, None))

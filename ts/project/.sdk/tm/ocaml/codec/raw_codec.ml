(* ProjectName SDK raw codec: a response body the model declares raw. *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers

(* A raw success body: text into the record under `$body`, and as the result's
 * text; bytes only into a binary handle's read, never into the record. *)
let read (ctx : ctx) : unit =
  match ctx.c_response, ctx.c_result with
  | Some response, Some result ->
    if getp (getp ctx.c_point "response") "binary" = Bool true then begin
      result.rt_body <- Noval;
      let transfer = ctx.c_ctrl.ctrl_transfer in
      match getp transfer "receive" with
      | Func _ as receive -> ignore (call_vfn receive Noval)
      | _ ->
        if getp transfer "direction" = Str "read" then begin
          (* A file is a 200's body; any other answer is its status's error. *)
          if response.rs_status <> 200 then begin
            Sdk_binary.cancel_response response;
            raise (Body_error (mk_error "request_status"
                                 ("request: " ^ string_of_int response.rs_status ^ ": " ^ response.rs_status_text)))
          end;
          (try ignore (Sdk_binary.answered_file ctx.c_point response.rs_headers true)
           with Sdk_error_exc e -> Sdk_binary.cancel_response response; raise (Body_error e));
          setp transfer "bytes"
            (Str (Sdk_binary.read_bounded ~file:true response (Sdk_binary.max_buffer ctx) "binary_too_large"))
        end
        else Sdk_binary.cancel_response response
    end
    else begin
      let text = Sdk_binary.read_text ctx response in
      result.rt_body <- Sdk_binary.text_record text;
      result.rt_text <- text
    end
  | _ -> ()

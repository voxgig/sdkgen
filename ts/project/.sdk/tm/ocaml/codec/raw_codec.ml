(* ProjectName SDK raw codec: a response body read whole, to a bound. *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers

let default_max = 16777216

let max_buffer (ctx : ctx) : int =
  let limit = Sdk_option.entry "limit.buffer" in
  Sdk_binary.numeric_option (Sdk_option.option ctx limit)
    (Sdk_binary.numeric_option (Sdk_option.walk (Sdk_schema.opt_spec_value ()) limit.oe_keys) default_max)

let too_large (code : string) (max : int) (declared : int option) : exn =
  Body_error (mk_error code
                ("response: body " ^
                 (match declared with
                  | Some n -> "of " ^ string_of_int n ^ " bytes exceeds"
                  | None -> "is longer than") ^
                 " " ^ Sdk_option.path "limit.buffer" ^ " (" ^ string_of_int max ^ " bytes)"))

(* What system.fetch returned as the body: a string, a list of chunks, or a
 * reader called for each next chunk until it answers none. Refused past the
 * bound by its declared length before a chunk is taken, else by the count.
 * A file is held to its declared length as well, and a failed read of it is
 * the SDK's. *)
let read_bounded ?(file = false) (response : response) (max : int) (code : string) : string =
  let stated = Sdk_binary.header_integer response.rs_headers "content-length" in
  (match stated with
   | Sdk_binary.Unfit -> Sdk_binary.cancel_response response; raise (too_large code max None)
   | Sdk_binary.Declared n when max < n -> Sdk_binary.cancel_response response; raise (too_large code max (Some n))
   | _ -> ());
  let length = match stated with Sdk_binary.Declared n -> Some n | _ -> None in
  let out = Buffer.create 256 in
  let refusal = ref None in
  let fail e = refusal := Some e; raise e in
  let take chunk =
    let bytes = match chunk with Str s -> s | v -> Sdk_binary.item_text v in
    if max < Buffer.length out + String.length bytes then fail (too_large code max None);
    Buffer.add_string out bytes;
    if file then
      match Sdk_binary.length_failure (Buffer.length out) length false with
      | Some e -> fail (Body_error e)
      | None -> () in
  (try
     match (match response.rs_stream with Func _ as f -> f | _ -> response.rs_body) with
     | Noval | Null -> ()
     | List r -> List.iter take !r
     | Func _ as reader ->
       let rec loop () =
         match call_vfn reader Noval with
         | Noval | Null -> ()
         | chunk -> take chunk; loop () in
       loop ()
     | v -> take v
   with e ->
     Sdk_binary.cancel_response response;
     match !refusal with
     | Some r when r == e -> raise e
     | _ when file -> raise (Body_error (Sdk_binary.body_failure e (Buffer.length out) length))
     | _ -> raise e);
  if file then
    (match Sdk_binary.length_failure (Buffer.length out) length true with
     | Some e -> raise (Body_error e)
     | None -> ());
  Buffer.contents out

(* A raw success body: text into the record under `$body`, and as the result's
 * text; bytes only into a binary handle's read, never into the record. *)
let read (ctx : ctx) : unit =
  match ctx.c_response, ctx.c_result with
  | Some response, Some result ->
    let max = max_buffer ctx in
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
          setp transfer "bytes" (Str (read_bounded ~file:true response max "binary_too_large"))
        end
        else Sdk_binary.cancel_response response
    end
    else begin
      let text = Str (read_bounded response max "response_too_large") in
      result.rt_body <- jo [(Sdk_binary.raw_body_key, text)];
      result.rt_text <- text
    end
  | _ -> ()

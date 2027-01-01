(* ProjectName SDK binary feature, stream plugin: a source read as it is
 * sent, once, and the sinks pipe() writes into. OCaml's reader here is a
 * pull function answering `Some chunk` until `None`; it is never buffered
 * to be sent again. *)

open Sdk_types
open Sdk_helpers

let refused msg = Sdk_error_exc (mk_error "binary_source_refused" msg)

(* A caller's reader that fails is reported by what failed, never by its
 * text. `close` is the caller's, called once when the reader is let go
 * before it ends. *)
let source ?size ?name ?type_ ?close (reader : unit -> string option) : binary_source =
  (match size with
   | Some n when n < 0 -> raise (refused "The size given to binary.stream() is not a whole number of bytes.")
   | _ -> ());
  let spent = ref false in
  let ended = ref false in
  let release () =
    if not !ended then begin
      ended := true;
      match close with Some c -> (try c () with _ -> ()) | None -> ()
    end in
  { bs_kind = "stream"; bs_data = ""; bs_name = name;
    bs_type = (match type_ with Some "" -> None | t -> t);
    bs_size = size; bs_replayable = false;
    bs_spent = (fun () -> !spent);
    (* A stream never read is let go too, and cannot be read after. *)
    bs_release = (fun () -> spent := true; release ());
    bs_open_at = None;
    bs_open = (fun () ->
        if !spent then raise (Sdk_error_exc (Sdk_binary.spent_error ()));
        spent := true;
        let count = ref 0 in
        let over = ref false in
        let next () =
          try reader () with
          | Sdk_error_exc _ as e -> release (); raise e
          | e ->
            release ();
            raise (refused ("The stream source failed while it was sent (" ^
                            Printexc.exn_slot_name e ^ ").")) in
        fun () ->
          if !ended || !over then begin ended := true; None end
          else
            match next () with
            | Some chunk ->
              count := !count + String.length chunk;
              (* A request is whole with the bytes declared, so the last go once
               * the source has ended. *)
              while size = Some !count && not !over do
                match next () with
                | Some more -> count := !count + String.length more
                | None -> over := true
              done;
              (match size with
               | Some n when n < !count ->
                 release ();
                 raise (refused ("A stream source gave more than the " ^ string_of_int n ^
                                 " bytes it declared."))
               | _ -> ());
              Some chunk
            | None ->
              ended := true;
              (match size with
               | Some n when n <> !count ->
                 raise (refused ("A stream source gave " ^ string_of_int !count ^ " of the " ^
                                 string_of_int n ^ " bytes it declared."))
               | _ -> ());
              None) }

(* A callback per chunk, or a channel the caller opened and keeps. *)
let sink (target : binary_sink) : sink_ops =
  match target with
  | Sink_fn write -> { so_write = write; so_commit = (fun () -> ()); so_abort = (fun () -> ()); so_partial = None }
  | Sink_channel oc ->
    { so_write = output_string oc; so_commit = (fun () -> flush oc); so_abort = (fun () -> ());
      so_partial = None }

let plugin () : binary_plugin = Stream_plugin { sm_source = source; sm_sink = sink }

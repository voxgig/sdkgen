(* ProjectName SDK utility: make_spec *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers
open Sdk_media
open Sdk_graphql

(* An operation that declares servers goes to the first, unless the caller
 * gave a base; any other goes to the client's base. *)
let spec_base (ctx : ctx) : (string, sdk_error) Stdlib.result =
  match getp ctx.c_point "servers", getp (Sdk_option.option ctx Sdk_option.derived_server) "base" with
  | List { contents = first :: _ }, Bool false ->
    (match Sdk_origin.server_url ctx first with
     | (url, []) -> Ok url
     | (_, name :: _) ->
       Error (ctx_make_error ctx "server_var_required"
         ("The server variable '" ^ name ^ "' is required: operation \"" ^ ctx.c_op.op_name ^
          "\" is sent to " ^ Sdk_origin.declared_url first ^
          ", which has no default for it. Pass it in the SDK option " ^
          Sdk_option.path "server.variable" ^ ".")))
  | _ -> Ok (Sdk_origin.client_base ctx)

let make_spec_util (ctx : ctx) : (spec option * sdk_error option) =
  match Hashtbl.find_opt ctx.c_out "spec" with
  | Some (OErr e) -> (None, Some e)
  | Some (OSpec s) -> ctx.c_spec <- Some s; (Some s, None)
  | _ ->
    match spec_base ctx with
    | Error err -> (None, Some err)
    | Ok base ->
    let u = cu ctx in
    let text id = match Sdk_option.option ctx (Sdk_option.entry id) with Str s -> s | _ -> "" in
    let prefix = text "path.prefix" in
    let suffix = text "path.suffix" in
    let parts = match getp ctx.c_point "parts" with List _ as l -> l | _ -> empty_list () in
    let refused = ref None in
    let sp = new_spec (jo [("base", Str base); ("prefix", Str prefix);
                           ("parts", parts); ("suffix", Str suffix); ("step", Str "start")]) in
    ctx.c_spec <- Some sp;
    sp.sp_method <- u.u_prepare_method ctx;
    if not (Sdk_option.allows (Sdk_option.option ctx Sdk_option.derived_allowmethod) sp.sp_method) then
      (None, Some (ctx_make_error ctx "spec_method_allow"
        ("Method \"" ^ sp.sp_method ^ "\" not allowed by SDK option " ^ Sdk_option.path "allow.method" ^
         " value: \"" ^ Sdk_option.listed (Sdk_option.option ctx (Sdk_option.entry "allow.method")) ^ "\"")))
    else begin
      sp.sp_params <- u.u_prepare_params ctx;
      sp.sp_query <- u.u_prepare_query ctx;
      sp.sp_headers <- u.u_prepare_headers ctx;
      (* A call's accept names one declared response type, and wins over the client's. *)
      let accerr = match ctx.c_ctrl.ctrl_accept with
        | None -> None
        | Some want ->
          (match chosen_media ctx.c_point want with
           | Some accept ->
             List.iter (fun k ->
                 if String.lowercase_ascii k = "accept" then ignore (delprop sp.sp_headers (Str k)))
               (keysof sp.sp_headers);
             setp sp.sp_headers "accept" (Str accept);
             None
           | None ->
             let declared = String.concat ", " (declared_media ctx.c_point) in
             Some (ctx_make_error ctx "spec_accept_undeclared"
                     ("Accept \"" ^ want ^ "\" is not a response type operation \"" ^
                      ctx.c_op.op_name ^ "\" declares (declared: " ^
                      (if declared = "" then "none" else declared) ^ ")."))) in
      if get_str_d ctx.c_point "kind" "" = "graphql" then begin
        (* GraphQL addresses one endpoint: no path parts, no query string, and
         * the body carries the operation. prepare_body is skipped
         * deliberately — it builds only a REST body, whereas
         * every GraphQL op posts one, including load/list/remove. *)
        sp.sp_body <- u.u_graphql_body ctx;
        sp.sp_path <- "";
        (* prepare_query already copied the op's match arguments into the query
         * string. Those same values are bound as operation variables, so
         * leaving them would send /graphql?id=i1. *)
        sp.sp_query <- empty_map ();
        setp sp.sp_headers "content-type" (Str graphql_content_type)
      end
      else begin
        sp.sp_body <- (try u.u_prepare_body ctx with Body_error err -> refused := Some err; Noval);
        sp.sp_path <- u.u_prepare_path ctx
      end;
      match !refused with
      | Some err -> (None, Some err)
      | None ->
      (match ctx.c_ctrl.ctrl_explain with Map _ -> setp ctx.c_ctrl.ctrl_explain "spec" (spec_to_value sp) | _ -> ());
      (* Whatever prepare_auth sets in the query, under whichever name, is a
       * credential, and so is what the caller sends under a scheme's name. *)
      let query = List.map (fun k -> (k, getp sp.sp_query k)) (keysof sp.sp_query) in
      let note (s : spec) =
        let names = Sdk_prepare_headers.credential_names ctx (Sdk_prepare_headers.config_sets ctx) in
        s.sp_authquery <- List.filter (fun k ->
            match List.assoc_opt k query with
            | Some was when deepequal was (getp s.sp_query k) ->
              List.mem (Sdk_prepare_headers.placed "query" k) names
            | _ -> true) (keysof s.sp_query) in
      match (match accerr with Some e -> (None, Some e) | None -> u.u_prepare_auth ctx) with
      | (_, Some err) -> (None, Some err)
      | (Some spec2, None) -> note spec2; ctx.c_spec <- Some spec2; (Some spec2, None)
      | (None, None) -> note sp; (Some sp, None)
    end

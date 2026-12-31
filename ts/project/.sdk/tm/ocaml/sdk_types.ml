(* ProjectName SDK core types.
 *
 * The SDK data model is the vendored voxgig struct `value` type
 * (utility/voxgig_struct.ml): a JSON-shaped, reference-stable node used for
 * ctx data, specs, options, transport payloads and results — exactly as the
 * Python/Go SDKs pass map[string]any around.
 *
 * OCaml is functional, but the operation pipeline is inherently a
 * shared-mutable state machine (feature hooks observe and mutate the context
 * across stages, transport wrappers re-bind the fetcher). So the pipeline
 * objects — context, control, spec, response, result, operation, the utility
 * bundle, features and entities — are modelled as mutable records, and the
 * feature/utility indirection that the dynamic donors get from late binding
 * is reproduced here with closure-valued record fields (the `utility`
 * registrar pattern). Everything is defined in one mutually-recursive block
 * so context <-> utility <-> feature <-> entity can reference each other. *)

open Voxgig_struct

module OpMap = Map.Make (String)

(* A form an option took before: a value of JSON kind `oee_from` at
 * `oee_at` is refused with `oee_code`, as "the <at> option <text>". *)
type option_earlier = {
  oee_at : string;
  oee_from : string;
  oee_code : string;
  oee_text : string;
}

(* An option as the generated table holds it (Sdk_schema.option_table): its
 * slot, the path a caller sets it at, split once so a read parses nothing,
 * the generator's path where the model moved it, the earlier paths a caller
 * is refused at, its flags, its default, what a test gives it where the model
 * requires it, the form it took before, and whether it is retired. *)
type option_entry = {
  oe_id : string;
  oe_slot : int;
  oe_path : string;
  oe_keys : string list;
  oe_home : string option;
  oe_was : string list;
  oe_active : bool;
  oe_required : bool;
  oe_secret : bool;
  oe_retired : string option;
  oe_unused : string option;
  oe_default : value;
  oe_example : value;
  oe_earlier : option_earlier option;
  oe_feature : string option;
  oe_key : string option;
}

let blank_option = {
  oe_id = ""; oe_slot = -1; oe_path = ""; oe_keys = []; oe_home = None; oe_was = [];
  oe_active = false; oe_required = false; oe_secret = false; oe_retired = None; oe_unused = None;
  oe_default = Noval; oe_example = Noval; oe_earlier = None; oe_feature = None; oe_key = None;
}

(* The token of a kept partial download: plain data, never bytes or a path.
 * `tk_part` is the partial's base name beside the destination, `tk_sha256`
 * binds its content. The request data is a closed value union, so the token
 * is a record of its own; its JSON form is Sdk_binary's. *)
type resume_token = {
  tk_entity : string;
  tk_match : (string * string) list;  (* sorted by key *)
  tk_slot : string;
  tk_part : string;
  tk_offset : int;
  tk_size : int;
  tk_etag : string;
  tk_sha256 : string;
}

(* An upload session's token: plain data, never a value, and a capability.
 * `sk_match` names the record, by key; `sk_url` is the create's Location;
 * `sk_sha256` binds the bytes the server had acknowledged at `sk_offset`;
 * `sk_refused` is the status its target refused the upload with.
 * Its JSON form is Sdk_binary's. *)
type session_token = {
  sk_entity : string;
  sk_dialect : string;
  sk_match : (string * string) list;  (* sorted by key *)
  sk_offset : int;
  sk_size : int option;
  sk_url : string option;
  sk_sha256 : string option;
  sk_refused : int option;
}

(* What a session entity is, written on it by the generator: the marker a
 * session entity is found by, and the operations its driver runs. *)
type session_def = {
  sd_dialect : string;
  sd_append : string;
  sd_offset : string;
}

(* What the SDK knows of one session, kept on its entity instance and gone
 * with it: where the create said it is, and how far it has gone. *)
type session_state = {
  mutable ss_location : string option;
  mutable ss_origin : string option;
  mutable ss_size : int option;
  mutable ss_offset : int option;
  mutable ss_sha256 : string option;
  mutable ss_resumed : bool;
  mutable ss_refused : int option;
}

(* A header's whole number: absent, past this platform's integer, or stated. *)
type stated_int = Not_stated | Unfit_int | Stated of int

(* Branded SDK error. Raised as `Sdk_error_exc` on the throwing path; carried
 * as `sdk_error option` on the (value, err) pipeline return tuples. *)
type sdk_error = {
  mutable err_code : string;
  mutable err_msg : string;
  mutable err_result : value;
  mutable err_spec : value;
  (* A failed save's token, where it kept its partial. *)
  mutable err_resume : resume_token option;
}

exception Sdk_error_exc of sdk_error

(* One entry of a point's [args.params], as the model declares it. *)
type param_def = {
  pd_name : string;
  pd_orig : string;
  pd_type : string;
  pd_kind : string;
  pd_reqd : bool;
  pd_example : value option;
}

(* Refuses a request body or a response body by its code; the pipeline stage
 * that called the codec turns it into the operation's error. *)
exception Body_error of sdk_error

(* File content a caller hands the SDK. A string is content, never a path,
 * and OCaml's string is the byte carrier. Every source answers its size when
 * known, whether it can be read again, and a fresh pull reader for one
 * attempt (`Some chunk` until `None`). Only a plugin builds a `stream` or a
 * `path` source; `bs_data` holds a `bytes` source's content. *)
type binary_source = {
  bs_kind : string;
  bs_data : string;
  bs_name : string option;
  bs_type : string option;
  bs_size : int option;
  bs_replayable : bool;
  bs_spent : unit -> bool;
  bs_open : unit -> (unit -> string option);
  (* A reader from an offset, with its close, where the source can be read
   * again; a stream has none, and is spent after a failure. *)
  bs_open_at : (int -> (unit -> string option) * (unit -> unit)) option;
  (* Lets go of whatever an unfinished read holds: a file closed, the
   * caller's stream told it is no longer read. *)
  bs_release : unit -> unit;
}

(* A body sent from its sources as the transport reads it: literal bytes
 * and sources in wire order. A source's failure while the transport reads
 * it is kept, to be reported in place of the transport's own. *)
type plan_part = PBytes of string | PSource of binary_source

(* What an encoder answers: the body's bytes, or a plan when a part streams. *)
type encoded_body = EBytes of string | EPlan of body_plan

and body_plan = {
  bp_parts : plan_part list;
  bp_type : string option;
  mutable bp_failure : sdk_error option;
}

(* A value lifted out of the request data under a binary name: a source the
 * caller passed beside the data, or what the data itself held there. *)
type lifted = LSource of binary_source | LValue of value

(* What a bare request was built with. Nothing changes it: a wrapper reads a copy. *)
type bare_record = {
  bare_url : string;
  bare_method : string;
  bare_headers : (string * string) list;
}

(* A pipeline stage stashes its product (or a feature-supplied short-circuit
 * error) on ctx.out under the stage name (mirrors the py ctx.out dict). *)
type out_entry =
  | OErr of sdk_error
  | OPoint of value
  | OSpec of spec
  | OResponse of response
  | OResult of result
  | OBare of bare_record list
  | OClean of string list

(* Per-call control state (throw policy, error, explain trace, actor, paging). *)
and control = {
  mutable ctrl_throw : bool option;
  mutable ctrl_err : sdk_error option;
  mutable ctrl_explain : value;   (* Map when explain is on, else Noval *)
  mutable ctrl_actor : value;     (* Str or Noval *)
  mutable ctrl_paging : value;    (* Map or Noval *)
  (* A binary handle's slot and direction; a read leaves `bytes` in it. *)
  mutable ctrl_transfer : value;  (* Map or Noval *)
  (* Cancels the request: a Func answering true once cancelled, else Noval. *)
  mutable ctrl_signal : value;
  mutable ctrl_accept : string option; (* one of the point's declared response types *)
  (* Headers for this call alone, over the client's headers option: a Map. *)
  mutable ctrl_headers : value;
}

and operation = {
  mutable op_entity : string;
  mutable op_name : string;
  mutable op_input : string;
  mutable op_points : value;      (* List *)
  mutable op_alias : value;       (* Map or Noval *)
}

and spec = {
  mutable sp_parts : value;
  mutable sp_headers : value;     (* Map *)
  mutable sp_alias : value;       (* Map *)
  mutable sp_base : string;
  mutable sp_prefix : string;
  mutable sp_suffix : string;
  mutable sp_params : value;      (* Map *)
  mutable sp_query : value;       (* Map *)
  mutable sp_step : string;
  mutable sp_method : string;
  mutable sp_body : value;
  mutable sp_url : string;
  mutable sp_path : string;
  (* The query parameters prepare_auth placed: the credential, which the
   * request sends and the entity's match leaves out. *)
  mutable sp_authquery : string list;
  (* Whether the path is a followed link's, not the route's. *)
  mutable sp_followed : bool;
  (* A body streamed from its sources, in place of sp_body. *)
  mutable sp_plan : body_plan option;
}

and response = {
  mutable rs_status : int;
  mutable rs_status_text : string;
  mutable rs_headers : value;
  mutable rs_json : value;        (* Func thunk or Noval *)
  mutable rs_body : value;
  (* An answer that names no body is read by its json alone. *)
  rs_json_only : bool;
  mutable rs_err : sdk_error option;
  (* Set by a transport that could not read a non-blank body as JSON. *)
  mutable rs_unreadable : bool;
  (* A reader of the body (a Func answering Str chunks, then Noval), its
   * headers readable before the first byte; and how to release it unread. *)
  mutable rs_stream : value;
  mutable rs_cancel : value;
}

and result = {
  mutable rt_ok : bool;
  mutable rt_status : int;
  mutable rt_status_text : string;
  mutable rt_headers : value;     (* Map *)
  mutable rt_body : value;
  mutable rt_text : value;        (* the body verbatim, where read as text *)
  mutable rt_err : sdk_error option;
  mutable rt_resdata : value;
  mutable rt_resmatch : value;    (* Map or Noval *)
  mutable rt_paging : value;      (* paging feature *)
  mutable rt_streaming : bool;    (* streaming feature *)
  mutable rt_stream : (unit -> value list) option;
}

(* A lean view of the vendored struct, exposed on utility.struct as required
 * so consumers reach the same data utilities the pipeline is built on. *)
and struct_api = {
  s_getprop : value -> value -> value;
  s_setprop : value -> value -> value -> value;
  s_getpath : value -> value -> value;
  s_setpath : value -> value -> value -> value;
  s_getelem : value -> value -> value;
  s_haskey : value -> value -> bool;
  s_clone : value -> value;
  s_merge : value list -> value;
  s_items : value -> value;
  s_keysof : value -> string list;
  s_size : value -> int;
  s_isempty : value -> bool;
  s_isnode : value -> bool;
  s_ismap : value -> bool;
  s_islist : value -> bool;
  s_stringify : value -> string;
  s_jsonify : value -> string;
  s_escurl : value -> string;
  s_escre : value -> string;
  s_transform : value -> value -> value;
  s_validate : value -> value -> value;
  s_select : value -> value -> value;
}

(* The utility bundle. `fetcher` (transport) and `custom` (caller utilities)
 * vary per client; the rest are wired once by Sdk_runtime.register. Every
 * function is a closure-valued field so utilities/features can reference each
 * other through the record without an OCaml module cycle. The (value, err)
 * tuple return mirrors the py utilities. *)
and utility = {
  mutable u_custom : value;       (* Map of custom callables *)
  mutable u_struct : struct_api;
  mutable u_fetcher : ctx -> string -> value -> (value * sdk_error option);
  mutable u_clean : ctx -> value -> value;
  mutable u_clean_add : ctx -> string -> unit;
  mutable u_clean_add_call : ctx -> string -> unit;
  mutable u_done : ctx -> value;
  mutable u_make_error : ctx -> sdk_error option -> value;
  mutable u_feature_add : ctx -> feature -> unit;
  mutable u_feature_hook : ctx -> string -> unit;
  mutable u_feature_init : ctx -> feature -> unit;
  mutable u_make_fetch_def : ctx -> (value * sdk_error option);
  mutable u_make_context : ctxspec -> ctx option -> ctx;
  mutable u_make_options : ctx -> value;
  mutable u_make_request : ctx -> (response option * sdk_error option);
  mutable u_make_response : ctx -> (response option * sdk_error option);
  mutable u_make_result : ctx -> (result option * sdk_error option);
  mutable u_make_point : ctx -> (value * sdk_error option);
  mutable u_make_spec : ctx -> (spec option * sdk_error option);
  mutable u_make_url : ctx -> (string * sdk_error option);
  mutable u_param : ctx -> param_def -> value;
  mutable u_prepare_auth : ctx -> (spec option * sdk_error option);
  mutable u_prepare_body : ctx -> value;
  mutable u_prepare_headers : ctx -> value;
  mutable u_prepare_method : ctx -> string;
  mutable u_prepare_params : ctx -> value;
  mutable u_prepare_path : ctx -> string;
  mutable u_prepare_query : ctx -> value;
  mutable u_graphql_body : ctx -> value;
  mutable u_graphql_errors : ctx -> bool;
  mutable u_result_basic : ctx -> unit;
  mutable u_result_body : ctx -> unit;
  mutable u_result_headers : ctx -> unit;
  mutable u_transform_request : ctx -> value;
  mutable u_transform_response : ctx -> value;
  (* The body codecs this SDK was generated with (Sdk_codec): an absent one
   * is None, never a call into a trimmed module. *)
  mutable u_codec : codec;
  mutable u_multipart_boundary : (ctx -> string) option;
}

and codec = {
  cd_form : (ctx -> value -> (string * lifted) list -> (string * encoded_body, sdk_error) Stdlib.result) option;
  cd_multipart : (ctx -> value -> (string * lifted) list -> (string * encoded_body, sdk_error) Stdlib.result) option;
  cd_raw : (ctx -> unit) option;
}

(* A pipeline feature: name/version/active bookkeeping, the `f_options`
 * ordering carrier consulted by feature_add (__before__/__after__/__replace__),
 * an `init` and a name-keyed hook dispatch (the dynamic getattr(f,name) of the
 * py port, expressed as a closure that pattern-matches the hook name). *)
and feature = {
  mutable f_name : string;
  mutable f_version : string;
  mutable f_active : bool;
  mutable f_options : value;      (* ordering carrier; Map or Noval *)
  mutable f_init : ctx -> value -> unit;
  mutable f_hook : string -> ctx -> unit;
}

and sdk_client = {
  mutable cl_mode : string;
  mutable cl_features : feature list;
  (* The validated options, the client's own, which the table on the root
   * context was read from: client_options hands out a copy. ocaml stops
   * an assignment here, not a write inside the map. *)
  cl_held : value;
  mutable cl_utility : utility;
  mutable cl_rootctx : ctx option;
  (* Feature tracking sink (py's dynamic client._retry / _cache / ...): a
   * struct Map keyed by feature name. Reference-stable so a feature can grab
   * its bucket once and keep mutating it. *)
  mutable cl_track : value;
  (* The active binary feature, which a binary handle delegates to. *)
  mutable cl_binary : binary_api option;
  (* The hmac feature's signer, for a redirect hop the SDK follows itself. *)
  mutable cl_signer : (ctx -> string -> value -> (value, sdk_error) Stdlib.result) option;
}

and entity_obj = {
  mutable e_name : string;
  mutable e_client : sdk_client;
  mutable e_utility : utility;
  mutable e_entopts : value;
  mutable e_data : value;
  mutable e_match : value;
  mutable e_entctx : ctx;
  mutable e_make : unit -> entity_obj;
  mutable e_data_set : value -> unit;
  mutable e_data_get : unit -> value;
  mutable e_match_set : value -> unit;
  mutable e_match_get : unit -> value;
  (* Every operation resolves to the ENTITY, not the raw record - e_list to
   * one per record. The record is reached through e_data_get. `value` is a
   * closed data union with no slot for an entity, so the CONTRACT lives in
   * these signatures. *)
  mutable e_load : value -> value -> entity_obj;
  mutable e_list : value -> value -> entity_obj list;
  (* `value` has no variant for file content, so a source travels beside the
   * data, by field name; a raw body's under `$body`. *)
  mutable e_create : ?sources:(string * binary_source) list -> value -> value -> entity_obj;
  mutable e_update : ?sources:(string * binary_source) list -> value -> value -> entity_obj;
  mutable e_patch : ?sources:(string * binary_source) list -> value -> value -> entity_obj;
  mutable e_remove : value -> value -> entity_obj;
  (* e_remove resolves to the entity, marked. The instance KEEPS the data it
   * held - a caller can still read what was deleted - but it is no longer a
   * live record. *)
  mutable e_deleted : bool;
  mutable e_mark_deleted : unit -> unit;
  (* stream action args callopts -> a lazy Seq over result items. *)
  mutable e_stream : string -> value -> value -> value Seq.t;
  (* The handle on a binary slot (None: the entity's own bytes). *)
  mutable e_binary : string option -> binary_handle;
  (* What the last transfer of each slot recorded: kept on the entity, so it
   * lives exactly as long as the entity does. *)
  mutable e_info : (string * transfer_info) list;
  (* The token of each slot's last kept partial. *)
  mutable e_tokens : (string * resume_token) list;
  (* Set by the generator on an upload session entity alone. *)
  mutable e_session : session_def option;
  (* What this instance knows of its session. *)
  mutable e_sstate : session_state option;
}

(* An entity's named bytes. Each call is one run of the entity's own
 * operation on the slot's point; in core only whole, in-memory bodies move.
 * A read answers the bytes as a string, the target's byte carrier. *)
and binary_handle = {
  bh_name : string;
  bh_bytes : ?opts:value -> ?ctrl:value -> unit -> string;
  bh_put : ?opts:value -> ?ctrl:value -> binary_source -> entity_obj;
  bh_stream : ?opts:value -> ?ctrl:value -> unit -> binary_reader;
  bh_open : ?opts:value -> ?ctrl:value -> unit -> binary_reader;
  bh_pipe : ?opts:value -> ?ctrl:value -> binary_sink -> entity_obj;
  bh_save : ?opts:value -> ?ctrl:value -> string -> entity_obj;
  bh_save_into : ?opts:value -> ?ctrl:value -> string -> entity_obj;
  bh_info : unit -> transfer_info option;
  (* save() continuing the partial a token names. *)
  bh_save_resume : ?opts:value -> ?ctrl:value -> string -> resume_token -> entity_obj;
  bh_token : unit -> resume_token option;
}

(* A download as it arrives: `br_read` answers chunks until None, and its
 * last read verifies the length and the digest. *)
and binary_reader = {
  br_read : unit -> string option;
  br_info : unit -> transfer_info option;
  br_cancel : unit -> unit;
}

(* Where pipe() writes: a callback per chunk, or a channel the caller opened. *)
and binary_sink = Sink_fn of (string -> unit) | Sink_channel of out_channel

(* What the server said of a transfer: plain data, copied out by info(). *)
and transfer_info = {
  mutable ti_status : int;
  mutable ti_name : string option;
  mutable ti_size : int option;
  mutable ti_type : string option;
  mutable ti_etag : string option;
  mutable ti_digest : (string * bool) option;
  (* Why an offered digest was not compared: "coded". *)
  mutable ti_digest_reason : string option;
  mutable ti_range : (int * int * int option) option;
}

(* A handle call as the feature receives it. *)
and binary_call = {
  bc_entity : entity_obj;
  bc_slot : string;
  bc_op : string;
  bc_select : value;
  bc_direction : string;
}

(* The active feature as the handle and the source constructors reach it:
 * each method takes the call, its options map and the caller's control. *)
and binary_api = {
  ba_bytes : binary_call -> value -> value -> string;
  ba_put : binary_call -> binary_source -> value -> value -> entity_obj;
  ba_stream : binary_call -> value -> value -> binary_reader;
  ba_pipe : binary_call -> binary_sink -> value -> value -> entity_obj;
  ba_save : binary_call -> string -> value -> value -> entity_obj;
  ba_save_into : binary_call -> string -> value -> value -> entity_obj;
  ba_info : entity_obj -> string -> transfer_info option;
  ba_save_resume : binary_call -> string -> resume_token -> value -> value -> entity_obj;
  ba_token : entity_obj -> string -> resume_token option;
  (* An upload session's send(), token() and resume(). *)
  ba_send : entity_obj -> binary_source -> value -> value -> entity_obj;
  ba_session_token : entity_obj -> session_token;
  ba_resume : entity_obj -> session_token -> entity_obj;
  ba_plugins : binary_plugin list;
}

(* The feature's plugins, as Config lists the active ones. The feature never
 * names a plugin module, so a trimmed plugin leaves nothing dangling. *)
and binary_plugin =
  | Stream_plugin of stream_plugin
  | Fs_plugin of fs_plugin
  | Digest_plugin of digest_plugin
  | Resume_plugin of resume_plugin
  | Session_plugin of session_plugin

and sink_ops = {
  so_write : string -> unit;
  so_commit : unit -> unit;
  so_abort : unit -> unit;
  (* A sink over a partial file, which a resume can keep. *)
  so_partial : partial_ops option;
}

(* The partial behind a sink: its base name, its size, written at its end;
 * emptied, read back, or kept (closed and left) for a token. *)
and partial_ops = {
  pt_part : string;
  pt_size : unit -> int;
  pt_truncate : unit -> unit;
  pt_read : unit -> (unit -> string option);
  pt_keep : unit -> unit;
  pt_sha256 : unit -> string;
}

(* A kept partial reopened and checked before any request: the sink that
 * writes on at its end, and the close the save owes it either way. *)
and kept_part = {
  kp_sink : bool -> sink_ops;
  kp_close : unit -> unit;
}

and stream_plugin = {
  sm_source : ?size:int -> ?name:string -> ?type_:string -> ?close:(unit -> unit) -> (unit -> string option) -> binary_source;
  sm_sink : binary_sink -> sink_ops;
}

and fs_plugin = {
  fp_source : ?name:string -> ?type_:string -> string -> binary_source;
  fp_target : string -> bool -> string;
  fp_directory : string -> string;
  fp_inside : string -> string -> string;
  fp_sink : string -> bool -> sink_ops;
  fp_resume_part : string -> resume_token -> kept_part;
}

and digest_plugin = {
  dg_hasher : string -> hasher;
}

and hasher = {
  hs_update : string -> unit;
  hs_digest : unit -> string;
}

(* A digest field's strongest SHA-2 value, or the algorithm whose value is
 * not base64. *)
and offered = Offered of string * string | Invalid of string

(* The checks a whole answer passes, as a resume restarted from zero needs
 * them: its length, the cap on an undeclared one, a comparable digest. *)
and resume_expect = {
  re_length : int option;
  re_cap : (int * string) option;
  re_digest : (string * string) option;
  re_coded : bool;
}

(* What the resume plugin needs of the feature, as plain functions, so the
 * plugin names no feature module and the feature none of the plugin's. *)
and resume_env = {
  rv_entity : string;
  rv_match : (string * string) list;
  rv_slot : string;
  rv_options : value;
  rv_hasher : (string -> hasher) option;
  rv_body_chunks : response -> (unit -> string option);
  rv_offered : string -> offered option;
  rv_whole : response -> resume_expect;
  rv_keep : resume_token -> unit;
  rv_drop : string -> unit;
  rv_digest : string -> bool -> unit;
  rv_cancelled : unit -> bool;
}

and resume_plugin = {
  rp_check : resume_token -> entity:string -> matches:(string * string) list list -> slot:string -> resume_token;
  rp_receive : resume_env -> ctx -> response -> value -> resume_token option -> resume_expect -> sink_ops -> partial_ops -> unit;
}

(* An upload session's dialect, over header lists with lowercase names. *)
and session_plugin = {
  sp_name : string;
  sp_dialect : string;
  sp_revision : string;
  sp_offset_headers : unit -> (string * string) list;
  (* offset, length, whether it is the last append *)
  sp_append_headers : int -> int -> bool -> (string * string) list;
  sp_offset_of : (string * string) list -> stated_int;
  sp_size_of : (string * string) list -> stated_int;
  sp_limit_of : ((string * string) list -> int option) option;
  sp_complete_of : ((string * string) list -> bool option) option;
}

(* Construction spec for a context (py passes an untyped ctxmap dict that
 * mixes struct data with live objects; OCaml uses this typed optional-field
 * builder, mirroring the rust CtxSpec). *)
and ctxspec = {
  mutable cs_opname : string option;
  mutable cs_client : sdk_client option;
  mutable cs_utility : utility option;
  mutable cs_ctrl : value option;       (* ctrl as a {throw,explain,actor,paging} map *)
  mutable cs_meta : value option;
  mutable cs_config : value option;
  mutable cs_entopts : value option;
  mutable cs_options : value option;
  mutable cs_entity : entity_obj option;
  mutable cs_shared : value option;
  mutable cs_opmap : operation OpMap.t Atomic.t option;
  mutable cs_data : value option;
  mutable cs_reqdata : value option;
  mutable cs_match : value option;
  mutable cs_reqmatch : value option;
  mutable cs_point : value option;
  mutable cs_spec : spec option;
  mutable cs_result : result option;
  mutable cs_response : response option;
  mutable cs_sources : (string * binary_source) list option;
}

and ctx = {
  mutable c_id : string;
  mutable c_out : (string, out_entry) Hashtbl.t;
  mutable c_ctrl : control;
  mutable c_meta : value;
  mutable c_client : sdk_client option;
  mutable c_utility : utility option;
  mutable c_op : operation;
  mutable c_point : value;        (* Map or Noval *)
  mutable c_config : value;
  mutable c_entopts : value;
  (* The validated options, as a hook sees them: the root context's is a copy,
   * so a write inside it reaches no request. ocaml stops an assignment here,
   * not a write inside the map. *)
  c_options : value;
  (* Each option read once at construction, by slot: what the pipeline reads,
   * shared by every context of one client. *)
  mutable c_optable : value array option;
  (* The clean registry, beside the options rather than in them. *)
  mutable c_cleancfg : value;
  (* Shared by every context of one client, so by requests on other domains:
   * a map replaced whole, never changed in place. *)
  mutable c_opmap : operation OpMap.t Atomic.t;
  mutable c_response : response option;
  mutable c_result : result option;
  mutable c_spec : spec option;
  mutable c_data : value;
  mutable c_reqdata : value;
  mutable c_match : value;
  mutable c_reqmatch : value;
  mutable c_entity : entity_obj option;
  mutable c_shared : value;
  (* per-op feature scratch (telemetry span, metrics start, debug entry,
   * audit-seen flag): keyed by feature, holding a struct value. *)
  mutable c_scratch : (string, value) Hashtbl.t;
  (* Set by make_error as it fires PreUnexpected, which fires once per
   * operation. *)
  mutable c_unexpected_fired : bool;
  (* The sources passed beside the data, and, once the point is known, every
   * value of its binary names (None until then). *)
  mutable c_given : (string * binary_source) list;
  mutable c_sources : (string * lifted) list option;
}

(* ProjectName SDK runtime: the utility registry.
 *
 * Each utility is its own module, sdk_<name>.ml. This one includes them all,
 * so every caller still reaches a utility through Sdk_runtime, and builds the
 * utility record from them. Utilities reference each other through the
 * closure-valued `utility` record (the registrar pattern), so there is no
 * OCaml module cycle. *)

open Voxgig_struct
open Sdk_types
open Sdk_helpers

include Sdk_media
include Sdk_prepare_method
include Sdk_clean
include Sdk_op_key
include Sdk_make_error
include Sdk_done
include Sdk_feature_hook
include Sdk_feature_add
include Sdk_feature_init
include Sdk_param
include Sdk_prepare_headers
include Sdk_prepare_params
include Sdk_prepare_path
include Sdk_prepare_query
include Sdk_transform_request
include Sdk_prepare_body
include Sdk_graphql
include Sdk_transform_response
include Sdk_result_basic
include Sdk_result_body
include Sdk_result_headers
include Sdk_make_point
include Sdk_origin
include Sdk_make_spec
include Sdk_make_url
include Sdk_make_fetch_def
include Sdk_transfer
include Sdk_make_request
include Sdk_make_response
include Sdk_make_result
include Sdk_fetcher
include Sdk_make_options
include Sdk_make_context

(* The helpers the utilities share live in Sdk_helpers. *)
let substr_contains = substr_contains
let str_replace_all = str_replace_all
let escurl_s = escurl_s
let escre_s = escre_s
let random_hex4 = random_hex4
let random_id16 = random_id16
let vstring = vstring
let new_control = new_control
let new_operation = new_operation
let new_spec = new_spec
let new_response = new_response
let new_result = new_result
let spec_to_value = spec_to_value
let result_to_value = result_to_value
let err_to_value = err_to_value

(* prepare_auth lives in its own GENERATED module, Sdk_prepare_auth
 * (src/cmp/ocaml/PrepareAuth_ocaml.ts), and this is the binding every caller
 * still reaches it by.
 *
 * WHY IT LEFT THIS FILE. WHERE the credential goes - a header, a query
 * parameter or a cookie, and under what name - is a fact about the API, which
 * apidef resolves into main.kit.info.security. A template can hold only one
 * answer, so this one hardcoded an `authorization` header and an
 * apiKey-in-query API (joplin's `?token=`) got a header it does not read and
 * never got the parameter it does. The three placements need three different
 * bodies, so the body is generated and the name stays here.
 *
 * The alias is not cosmetic: `new_utility`/`register` below bind
 * `u_prepare_auth` to this name, make_spec_util calls it through the utility
 * record, and test/primary_utility_test.ml reaches `prepare_auth_util` by
 * `open Sdk_runtime` to drive the shared corpus section. All of that is
 * unchanged. The secrets feature does not call it: it re-places a refreshed
 * token by the same gate. *)
let prepare_auth_util = Sdk_prepare_auth.prepare_auth_util

let struct_api_instance : struct_api = {
  s_getprop = (fun v k -> getprop v k);
  s_setprop = (fun p k v -> setprop p k v);
  s_getpath = (fun store path -> getpath store path);
  s_setpath = (fun store path v -> setpath store path v);
  s_getelem = (fun v k -> getelem v k);
  s_haskey = (fun v k -> haskey v k);
  s_clone = clone;
  s_merge = (fun l -> merge (lst l));
  s_items = items;
  s_keysof = keysof;
  s_size = size;
  s_isempty = isempty;
  s_isnode = isnode;
  s_ismap = ismap;
  s_islist = islist;
  s_stringify = (fun v -> stringify v);
  s_jsonify = (fun v -> jsonify v);
  s_escurl = (fun v -> match escurl v with Str s -> s | _ -> "");
  s_escre = (fun v -> match escre v with Str s -> s | _ -> "");
  s_transform = (fun d s -> transform d s);
  s_validate = (fun d s -> validate d s);
  s_select = (fun c q -> select c q);
}

let new_utility () : utility =
  {
    u_custom = empty_map ();
    u_struct = struct_api_instance;
    u_fetcher = fetcher_util;
    u_clean = clean_util;
    u_clean_add = clean_add_util;
    u_clean_add_call = clean_add_call_util;
    u_done = done_util;
    u_make_error = make_error_util;
    u_feature_add = feature_add_util;
    u_feature_hook = feature_hook_util;
    u_feature_init = feature_init_util;
    u_make_fetch_def = make_fetch_def_util;
    u_make_context = make_context_impl;
    u_make_options = make_options_util;
    u_make_request = make_request_util;
    u_make_response = make_response_util;
    u_make_result = make_result_util;
    u_make_point = make_point_util;
    u_make_spec = make_spec_util;
    u_make_url = make_url_util;
    u_param = param_util;
    u_prepare_auth = prepare_auth_util;
    u_prepare_body = prepare_body_util;
    u_prepare_headers = prepare_headers_util;
    u_prepare_method = prepare_method_util;
    u_prepare_params = prepare_params_util;
    u_prepare_path = prepare_path_util;
    u_prepare_query = prepare_query_util;
    u_graphql_body = graphql_body_util;
    u_graphql_errors = graphql_errors_util;
    u_result_basic = result_basic_util;
    u_result_body = result_body_util;
    u_result_headers = result_headers_util;
    u_transform_request = transform_request_util;
    u_transform_response = transform_response_util;
    u_codec = Sdk_codec.codec ();
    u_multipart_boundary = Sdk_codec.multipart_boundary;
  }

(* register: rebind every util field (idempotent — new_utility already sets
 * them; kept for parity with the py registrar and to allow re-wiring). *)
let register (u : utility) : unit =
  u.u_fetcher <- fetcher_util;
  u.u_clean <- clean_util;
  u.u_clean_add <- clean_add_util;
  u.u_clean_add_call <- clean_add_call_util;
  u.u_done <- done_util;
  u.u_make_error <- make_error_util;
  u.u_feature_add <- feature_add_util;
  u.u_feature_hook <- feature_hook_util;
  u.u_feature_init <- feature_init_util;
  u.u_make_fetch_def <- make_fetch_def_util;
  u.u_make_context <- make_context_impl;
  u.u_make_options <- make_options_util;
  u.u_make_request <- make_request_util;
  u.u_make_response <- make_response_util;
  u.u_make_result <- make_result_util;
  u.u_make_point <- make_point_util;
  u.u_make_spec <- make_spec_util;
  u.u_make_url <- make_url_util;
  u.u_param <- param_util;
  u.u_prepare_auth <- prepare_auth_util;
  u.u_prepare_body <- prepare_body_util;
  u.u_prepare_headers <- prepare_headers_util;
  u.u_prepare_method <- prepare_method_util;
  u.u_prepare_params <- prepare_params_util;
  u.u_prepare_path <- prepare_path_util;
  u.u_prepare_query <- prepare_query_util;
  u.u_graphql_body <- graphql_body_util;
  u.u_graphql_errors <- graphql_errors_util;
  u.u_result_basic <- result_basic_util;
  u.u_result_body <- result_body_util;
  u.u_result_headers <- result_headers_util;
  u.u_transform_request <- transform_request_util;
  u.u_transform_response <- transform_response_util

let copy_utility (src : utility) : utility =
  let u = new_utility () in
  u.u_fetcher <- src.u_fetcher;
  u.u_struct <- src.u_struct;
  u.u_codec <- src.u_codec;
  u.u_multipart_boundary <- src.u_multipart_boundary;
  let custom = empty_map () in
  (match src.u_custom with Map _ -> List.iter (fun k -> setp custom k (getp src.u_custom k)) (keysof src.u_custom) | _ -> ());
  u.u_custom <- custom;
  u

// The names a source of the SDK calls in their scoped form: what one answers
// belongs to the scope, and a value taken out of a node or replaced in one
// lives until the scope ends.

#ifndef PROJECTNAME_SCOPE_NAMES_H
#define PROJECTNAME_SCOPE_NAMES_H

// The struct library's (core/scope.c).
#undef voxgig_new_undef
#define voxgig_new_undef scoped_voxgig_new_undef
#undef voxgig_new_null
#define voxgig_new_null scoped_voxgig_new_null
#undef voxgig_new_bool
#define voxgig_new_bool scoped_voxgig_new_bool
#undef voxgig_new_int
#define voxgig_new_int scoped_voxgig_new_int
#undef voxgig_new_double
#define voxgig_new_double scoped_voxgig_new_double
#undef voxgig_new_string
#define voxgig_new_string scoped_voxgig_new_string
#undef voxgig_new_string_n
#define voxgig_new_string_n scoped_voxgig_new_string_n
#undef voxgig_new_string_take
#define voxgig_new_string_take scoped_voxgig_new_string_take
#undef voxgig_new_list
#define voxgig_new_list scoped_voxgig_new_list
#undef voxgig_new_map
#define voxgig_new_map scoped_voxgig_new_map
#undef voxgig_new_injector
#define voxgig_new_injector scoped_voxgig_new_injector
#undef voxgig_retain
#define voxgig_retain scoped_voxgig_retain
#undef voxgig_clone
#define voxgig_clone scoped_voxgig_clone
#undef voxgig_parse_json
#define voxgig_parse_json scoped_voxgig_parse_json
#undef voxgig_getelem
#define voxgig_getelem scoped_voxgig_getelem
#undef voxgig_getprop
#define voxgig_getprop scoped_voxgig_getprop
#undef voxgig_getpath
#define voxgig_getpath scoped_voxgig_getpath
#undef voxgig_walk
#define voxgig_walk scoped_voxgig_walk
#undef voxgig_merge
#define voxgig_merge scoped_voxgig_merge
#undef voxgig_transform
#define voxgig_transform scoped_voxgig_transform
#undef voxgig_validate
#define voxgig_validate scoped_voxgig_validate
#undef voxgig_select
#define voxgig_select scoped_voxgig_select
#undef voxgig_list_push
#define voxgig_list_push scoped_voxgig_list_push
#undef voxgig_list_set
#define voxgig_list_set scoped_voxgig_list_set
#undef voxgig_list_insert
#define voxgig_list_insert scoped_voxgig_list_insert
#undef voxgig_list_erase
#define voxgig_list_erase scoped_voxgig_list_erase
#undef voxgig_map_set
#define voxgig_map_set scoped_voxgig_map_set
#undef voxgig_map_set_n
#define voxgig_map_set_n scoped_voxgig_map_set_n
#undef voxgig_map_erase
#define voxgig_map_erase scoped_voxgig_map_erase
#undef voxgig_map_clear
#define voxgig_map_clear scoped_voxgig_map_clear
#undef voxgig_setprop
#define voxgig_setprop scoped_voxgig_setprop
#undef voxgig_delprop
#define voxgig_delprop scoped_voxgig_delprop

// The helpers' (core/helpers.c, core/error.c, core/scope.c).
#undef v_map
#define v_map scoped_v_map
#undef v_list
#define v_list scoped_v_list
#undef v_str
#define v_str scoped_v_str
#undef v_int
#define v_int scoped_v_int
#undef v_num
#define v_num scoped_v_num
#undef v_bool
#define v_bool scoped_v_bool
#undef v_null
#define v_null scoped_v_null
#undef v_undef
#define v_undef scoped_v_undef
#undef cmap
#define cmap scoped_cmap
#undef clist
#define clist scoped_clist
#undef getp
#define getp scoped_getp
#undef getpath_c
#define getpath_c scoped_getpath_c
#undef getpath2
#define getpath2 scoped_getpath2
#undef getpath3
#define getpath3 scoped_getpath3
#undef setp
#define setp scoped_setp
#undef v_clone
#define v_clone scoped_v_clone
#undef v_share
#define v_share scoped_v_share
#undef call_vfn
#define call_vfn scoped_call_vfn
#undef call_json
#define call_json scoped_call_json
#undef vfn
#define vfn scoped_vfn
#undef json_thunk
#define json_thunk scoped_json_thunk
#undef text_thunk
#define text_thunk scoped_text_thunk
#undef pn_error_new
#define pn_error_new scoped_pn_error_new
#undef pn_error_to_value
#define pn_error_to_value scoped_pn_error_to_value

// The SDK's own, whose public form core/scope.c makes of the scoped one.
#undef context_to_value
#define context_to_value scoped_context_to_value
#undef ctx_out_extra_get
#define ctx_out_extra_get scoped_ctx_out_extra_get
#undef spec_to_value
#define spec_to_value scoped_spec_to_value
#undef result_to_value
#define result_to_value scoped_result_to_value
#undef sdk_options
#define sdk_options scoped_sdk_options
#undef option_value
#define option_value scoped_option_value
#undef config_option
#define config_option scoped_config_option
#undef option_at
#define option_at scoped_option_at
#undef feature_option
#define feature_option scoped_feature_option
#undef feature_options
#define feature_options scoped_feature_options
#undef make_option_table
#define make_option_table scoped_make_option_table
#undef option_held
#define option_held scoped_option_held
#undef option_slot_value
#define option_slot_value scoped_option_slot_value
#undef allow_set
#define allow_set scoped_allow_set
#undef option_walk
#define option_walk scoped_option_walk
#undef clean_util
#define clean_util scoped_clean_util
#undef clean_cfg
#define clean_cfg scoped_clean_cfg
#undef clean_make_config
#define clean_make_config scoped_clean_make_config
#undef clean_values
#define clean_values scoped_clean_values
#undef clean_defaults
#define clean_defaults scoped_clean_defaults
#undef param_value
#define param_value scoped_param_value
#undef param_default
#define param_default scoped_param_default
#undef direct_args
#define direct_args scoped_direct_args
#undef direct_params
#define direct_params scoped_direct_params
#undef call_args
#define call_args scoped_call_args
#undef handle_arg
#define handle_arg scoped_handle_arg
#undef map_copied
#define map_copied scoped_map_copied
#undef direct_ctrl
#define direct_ctrl scoped_direct_ctrl
#undef link_origins
#define link_origins scoped_link_origins
#undef server_url
#define server_url scoped_server_url
#undef bare_of
#define bare_of scoped_bare_of
#undef mark_bare
#define mark_bare scoped_mark_bare
#undef bare_checked
#define bare_checked scoped_bare_checked
#undef bare_refusal
#define bare_refusal scoped_bare_refusal
#undef bare_request
#define bare_request scoped_bare_request
#undef media_declared
#define media_declared scoped_media_declared
#undef media_raw_body
#define media_raw_body scoped_media_raw_body
#undef deep_pairs
#define deep_pairs scoped_deep_pairs
#undef binary_names
#define binary_names scoped_binary_names
#undef binary_source_describe
#define binary_source_describe scoped_binary_source_describe
#undef body_plan_describe
#define body_plan_describe scoped_body_plan_describe
#undef form_path
#define form_path scoped_form_path
#undef canonical_request
#define canonical_request scoped_canonical_request
#undef json_parse
#define json_parse scoped_json_parse
#undef binary_json_scan
#define binary_json_scan scoped_binary_json_scan
#undef fopt_map
#define fopt_map scoped_fopt_map
#undef fopt_list
#define fopt_list scoped_fopt_list
#undef fheader_get
#define fheader_get scoped_fheader_get
#undef feature_track
#define feature_track scoped_feature_track
#undef fetcher_util
#define fetcher_util scoped_fetcher_util
#undef http_fetch
#define http_fetch scoped_http_fetch
#undef http_fetch_hop
#define http_fetch_hop scoped_http_fetch_hop
#undef utility_fetch
#define utility_fetch scoped_utility_fetch
#undef done_util
#define done_util scoped_done_util
#undef make_error_util
#define make_error_util scoped_make_error_util
#undef make_fetch_def_util
#define make_fetch_def_util scoped_make_fetch_def_util
#undef make_options_util
#define make_options_util scoped_make_options_util
#undef param_util
#define param_util scoped_param_util
#undef prepare_body_util
#define prepare_body_util scoped_prepare_body_util
#undef prepare_headers_util
#define prepare_headers_util scoped_prepare_headers_util
#undef prepare_params_util
#define prepare_params_util scoped_prepare_params_util
#undef prepare_query_util
#define prepare_query_util scoped_prepare_query_util
#undef graphql_body_util
#define graphql_body_util scoped_graphql_body_util
#undef result_read_text
#define result_read_text scoped_result_read_text
#undef transform_request_util
#define transform_request_util scoped_transform_request_util
#undef transform_response_util
#define transform_response_util scoped_transform_response_util
#undef transfer_timed_fetch
#define transfer_timed_fetch scoped_transfer_timed_fetch
#undef transfer_faults_apply
#define transfer_faults_apply scoped_transfer_faults_apply
#undef binary_transfer_value
#define binary_transfer_value scoped_binary_transfer_value
#undef context_make_error
#define context_make_error scoped_context_make_error
#undef unreadable_body
#define unreadable_body scoped_unreadable_body
#undef fetcher_getonly_refusal
#define fetcher_getonly_refusal scoped_fetcher_getonly_refusal
#undef circular_arg_refusal
#define circular_arg_refusal scoped_circular_arg_refusal
#undef circular_body_refusal
#define circular_body_refusal scoped_circular_body_refusal
#undef body_plan_open
#define body_plan_open scoped_body_plan_open
#undef result_too_large
#define result_too_large scoped_result_too_large
#undef binary_lift_sources
#define binary_lift_sources scoped_binary_lift_sources
#undef binary_bytes_refused
#define binary_bytes_refused scoped_binary_bytes_refused
#undef transfer_body_failure
#define transfer_body_failure scoped_transfer_body_failure
#undef transfer_answered_file
#define transfer_answered_file scoped_transfer_answered_file
#undef transfer_length_failure
#define transfer_length_failure scoped_transfer_length_failure
#undef transfer_timeout_error
#define transfer_timeout_error scoped_transfer_timeout_error
#undef request_timeout_error
#define request_timeout_error scoped_request_timeout_error
#undef transfer_redirect_refused
#define transfer_redirect_refused scoped_transfer_redirect_refused
#undef make_point_util
#define make_point_util scoped_make_point_util
#undef make_spec_util
#define make_spec_util scoped_make_spec_util
#undef make_request_util
#define make_request_util scoped_make_request_util
#undef make_response_util
#define make_response_util scoped_make_response_util
#undef make_result_util
#define make_result_util scoped_make_result_util
#undef make_url_util
#define make_url_util scoped_make_url_util
#undef prepare_auth_util
#define prepare_auth_util scoped_prepare_auth_util
#undef response_body_read
#define response_body_read scoped_response_body_read
#undef body_plan_read
#define body_plan_read scoped_body_plan_read

#endif

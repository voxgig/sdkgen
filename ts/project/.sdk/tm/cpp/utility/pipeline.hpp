// ProjectName SDK - every pipeline utility, one header each, named as the ts
// target names them. Each is defined in its own source in libsdk.a, and bound
// onto the Utility function fields by register_all (utility.cpp).

#ifndef SDK_UTILITY_PIPELINE_HPP
#define SDK_UTILITY_PIPELINE_HPP

#include "../core/types.hpp"

#include "binary.hpp"
#include "clean.hpp"
#include "done.hpp"
#include "feature_add.hpp"
#include "feature_hook.hpp"
#include "feature_init.hpp"
#include "fetcher.hpp"
#include "graphql.hpp"
#include "make_context.hpp"
#include "make_error.hpp"
#include "make_fetch_def.hpp"
#include "make_options.hpp"
#include "make_point.hpp"
#include "make_request.hpp"
#include "make_response.hpp"
#include "make_result.hpp"
#include "make_spec.hpp"
#include "make_url.hpp"
#include "media.hpp"
#include "op_key.hpp"
#include "option.hpp"
#include "origin.hpp"
#include "param.hpp"
#include "prepare_auth.hpp"
#include "prepare_body.hpp"
#include "prepare_headers.hpp"
#include "prepare_method.hpp"
#include "prepare_params.hpp"
#include "prepare_path.hpp"
#include "prepare_query.hpp"
#include "result_basic.hpp"
#include "result_body.hpp"
#include "result_headers.hpp"
#include "transform_request.hpp"
#include "transform_response.hpp"

// GENERATED per model: the codecs its points use.
#include "codec/index.hpp"

#endif // SDK_UTILITY_PIPELINE_HPP

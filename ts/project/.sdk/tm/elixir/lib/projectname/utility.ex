# ProjectName SDK utility
#
# The utility object is a struct map node whose members are closures — the
# exact registrar shape of the donor. Features wrap `utility.fetcher` (and
# may override any member) by setprop on this reference-stable node, so the
# whole pipeline observes the change. The module functions below dispatch
# through the node, preserving that override contract.
#
# Each utility is a module of its own, in lib/projectname/<name>.ex: this
# module registers them, and delegates to them every helper a caller
# reaches here.

defmodule ProjectName.Utility do
  alias Voxgig.Struct, as: S
  alias ProjectName.{
    Clean, Done, FeatureAdd, FeatureHook, FeatureInit, Fetcher,
    Graphql, MakeContext, MakeError, MakeFetchDef, MakeOptions, MakePoint,
    MakeRequest, MakeResponse, MakeResult, MakeSpec, MakeUrl, Media,
    Param, PrepareBody, PrepareHeaders, PrepareMethod, PrepareParams, PreparePath,
    PrepareQuery, ResultBasic, ResultBody, ResultHeaders, TransformRequest, TransformResponse
  }
  # prepare_auth IS GENERATED, not templated: where the credential goes
  # (header | query | cookie, and under what name) is a fact about the API,
  # which apidef resolves into main.kit.info.security and a template cannot
  # express. It lives in ProjectName.PrepareAuth, emitted by
  # src/cmp/elixir/PrepareAuth_elixir.ts into lib/<app>/prepare_auth.ex.
  alias ProjectName.PrepareAuth

  @typedoc "A struct port map node, read with `Voxgig.Struct.getprop`."
  @type vmap :: {:vmap, term()}

  @typedoc """
  One entry of a point's `args.params`: a map node holding `name`, `orig`,
  `type` and `kind` (strings), `reqd` (boolean) and an optional `example`.
  """
  @type param_def :: vmap()

  @type sdk_error :: Exception.t()

  @typedoc "A value and no error, or no value and the error."
  @type pair(value) :: {value | nil, sdk_error() | nil}

  # ---- construction / registration ----------------------------------------

  @spec new() :: vmap()
  def new do
    u = S.jm([])
    S.setprop(u, "struct", Voxgig.Struct)
    S.setprop(u, "custom", S.jm([]))

    reg = [
      {"clean", &Clean.clean_impl/2},
      {"clean_add", &Clean.clean_add_impl/2},
      {"clean_add_call", &Clean.clean_add_call_impl/2},
      {"clean_secret", &Clean.clean_secret_impl/3},
      {"done", &Done.done_impl/1},
      {"make_error", &MakeError.make_error_impl/2},
      {"feature_add", &FeatureAdd.feature_add_impl/2},
      {"feature_hook", &FeatureHook.feature_hook_impl/2},
      {"feature_init", &FeatureInit.feature_init_impl/2},
      {"fetcher", &Fetcher.fetcher_impl/3},
      {"make_fetch_def", &MakeFetchDef.make_fetch_def_impl/1},
      {"make_context", &MakeContext.make_context_impl/2},
      {"make_options", &MakeOptions.make_options_impl/1},
      {"make_request", &MakeRequest.make_request_impl/1},
      {"make_response", &MakeResponse.make_response_impl/1},
      {"make_result", &MakeResult.make_result_impl/1},
      {"make_point", &MakePoint.make_point_impl/1},
      {"make_spec", &MakeSpec.make_spec_impl/1},
      {"make_url", &MakeUrl.make_url_impl/1},
      {"param", &Param.param_impl/2},
      {"prepare_auth", &PrepareAuth.prepare_auth_impl/1},
      {"prepare_body", &PrepareBody.prepare_body_impl/1},
      {"prepare_headers", &PrepareHeaders.prepare_headers_impl/1},
      {"prepare_method", &PrepareMethod.prepare_method_impl/1},
      {"prepare_params", &PrepareParams.prepare_params_impl/1},
      {"prepare_path", &PreparePath.prepare_path_impl/1},
      {"prepare_query", &PrepareQuery.prepare_query_impl/1},
      {"graphql_body", &Graphql.graphql_body_impl/1},
      {"graphql_errors", &Graphql.graphql_errors_impl/1},
      {"result_basic", &ResultBasic.result_basic_impl/1},
      {"result_body", &ResultBody.result_body_impl/1},
      {"result_headers", &ResultHeaders.result_headers_impl/1},
      {"transform_request", &TransformRequest.transform_request_impl/1},
      {"transform_response", &TransformResponse.transform_response_impl/1}
    ]

    Enum.each(reg, fn {k, f} -> S.setprop(u, k, f) end)

    # The body codecs this SDK was generated with; see codec/index.ex.
    codec = ProjectName.Codec.Index.codec()
    S.setprop(u, "codec", codec)
    S.setprop(u, "multipart_boundary", S.getprop(codec, "multipart_boundary"))
    u
  end

  defp u(ctx, name), do: S.getprop(S.getprop(ctx, "utility"), name)

  # ---- dispatch wrappers ---------------------------------------------------

  @spec feature_hook(vmap(), binary()) :: term()
  def feature_hook(ctx, name), do: u(ctx, "feature_hook").(ctx, name)
  @spec feature_add(vmap(), term()) :: term()
  def feature_add(ctx, f), do: u(ctx, "feature_add").(ctx, f)
  @spec feature_init(vmap(), term()) :: term()
  def feature_init(ctx, f), do: u(ctx, "feature_init").(ctx, f)
  @spec make_point(vmap()) :: pair(vmap())
  def make_point(ctx), do: u(ctx, "make_point").(ctx)
  @spec make_spec(vmap()) :: pair(vmap())
  def make_spec(ctx), do: u(ctx, "make_spec").(ctx)
  @spec make_request(vmap()) :: pair(vmap())
  def make_request(ctx), do: u(ctx, "make_request").(ctx)
  @spec make_response(vmap()) :: pair(vmap())
  def make_response(ctx), do: u(ctx, "make_response").(ctx)
  @spec make_result(vmap()) :: pair(vmap())
  def make_result(ctx), do: u(ctx, "make_result").(ctx)
  @spec make_error(vmap() | nil, term()) :: term()
  def make_error(ctx, err), do: u(ctx, "make_error").(ctx, err)
  @spec done(vmap()) :: term()
  def done(ctx), do: u(ctx, "done").(ctx)
  @spec make_fetch_def(vmap()) :: pair(vmap())
  def make_fetch_def(ctx), do: u(ctx, "make_fetch_def").(ctx)
  @spec make_url(vmap()) :: {binary() | nil, sdk_error() | nil}
  def make_url(ctx), do: u(ctx, "make_url").(ctx)
  @spec make_options(vmap()) :: vmap()
  def make_options(ctx), do: u(ctx, "make_options").(ctx)
  @spec fetcher(vmap(), binary(), vmap()) :: pair(term())
  def fetcher(ctx, url, fetchdef), do: u(ctx, "fetcher").(ctx, url, fetchdef)
  @spec param(vmap(), param_def()) :: term()
  def param(ctx, pd), do: u(ctx, "param").(ctx, pd)
  @spec clean(vmap() | nil, term()) :: term()
  def clean(ctx, v), do: u(ctx, "clean").(ctx, v)
  @spec clean_add(vmap() | nil, term()) :: term()
  def clean_add(ctx, v), do: u(ctx, "clean_add").(ctx, v)
  @spec clean_add_call(vmap() | nil, term()) :: term()
  def clean_add_call(ctx, v), do: u(ctx, "clean_add_call").(ctx, v)

  # The shipped predicate where a caller-built utility carries none.
  @spec clean_secret(vmap() | nil, term(), term()) :: boolean()
  def clean_secret(ctx, k, v) do
    f = u(ctx, "clean_secret")
    if S.isfunc(f), do: f.(ctx, k, v), else: Clean.clean_secret_impl(ctx, k, v)
  end

  @spec prepare_auth(vmap()) :: pair(vmap())
  def prepare_auth(ctx), do: u(ctx, "prepare_auth").(ctx)
  @spec prepare_body(vmap()) :: term()
  def prepare_body(ctx), do: u(ctx, "prepare_body").(ctx)
  @spec prepare_headers(vmap()) :: vmap()
  def prepare_headers(ctx), do: u(ctx, "prepare_headers").(ctx)
  @spec prepare_method(vmap()) :: binary() | nil
  def prepare_method(ctx), do: u(ctx, "prepare_method").(ctx)
  @spec prepare_params(vmap()) :: vmap()
  def prepare_params(ctx), do: u(ctx, "prepare_params").(ctx)
  @spec prepare_path(vmap()) :: binary()
  def prepare_path(ctx), do: u(ctx, "prepare_path").(ctx)
  @spec prepare_query(vmap()) :: vmap()
  def prepare_query(ctx), do: u(ctx, "prepare_query").(ctx)
  @spec graphql_body(vmap()) :: vmap() | nil
  def graphql_body(ctx), do: u(ctx, "graphql_body").(ctx)
  @spec graphql_errors(vmap()) :: boolean()
  def graphql_errors(ctx), do: u(ctx, "graphql_errors").(ctx)
  @spec result_basic(vmap()) :: vmap() | nil
  def result_basic(ctx), do: u(ctx, "result_basic").(ctx)
  @spec result_body(vmap()) :: vmap() | nil
  def result_body(ctx), do: u(ctx, "result_body").(ctx)
  @spec result_headers(vmap()) :: vmap() | nil
  def result_headers(ctx), do: u(ctx, "result_headers").(ctx)
  @spec transform_request(vmap()) :: term()
  def transform_request(ctx), do: u(ctx, "transform_request").(ctx)
  @spec transform_response(vmap()) :: term()
  def transform_response(ctx), do: u(ctx, "transform_response").(ctx)

  # The helpers callers reach through this module.

  defdelegate splitvalues(values), to: Clean
  defdelegate make_clean_config(cleanopts), to: Clean
  defdelegate clean_add_impl(ctx, value), to: Clean
  defdelegate clean_add_call_impl(ctx, value), to: Clean
  defdelegate clean_add_sensitive(ctx, val), to: Clean
  defdelegate clean_impl(ctx, val), to: Clean
  defdelegate clean_exception(ctx, e), to: Clean
  defdelegate clean_explain(ctx), to: Clean
  defdelegate clean_secret_impl(ctx, key, value), to: Clean
  defdelegate done_impl(ctx), to: Done
  defdelegate feature_add_impl(ctx, f), to: FeatureAdd
  defdelegate feature_hook_impl(ctx, name), to: FeatureHook
  defdelegate feature_init_impl(ctx, f), to: FeatureInit
  defdelegate fetcher_impl(ctx, fullurl, fetchdef), to: Fetcher
  defdelegate getonly_error(ctx, method, url), to: Fetcher
  defdelegate lossy_text(body), to: Fetcher
  defdelegate aborted(ctx), to: Fetcher
  defdelegate graphql_error_code(gqlerr), to: Graphql
  defdelegate graphql_body_impl(ctx), to: Graphql
  defdelegate graphql_errors_impl(ctx), to: Graphql
  defdelegate make_error_impl(ctx, err), to: MakeError
  defdelegate make_fetch_def_impl(ctx), to: MakeFetchDef
  defdelegate make_options_impl(ctx), to: MakeOptions
  defdelegate make_point_impl(ctx), to: MakePoint
  defdelegate make_request_impl(ctx), to: MakeRequest
  defdelegate make_response_impl(ctx), to: MakeResponse
  defdelegate make_result_impl(ctx), to: MakeResult
  defdelegate make_spec_impl(ctx), to: MakeSpec
  defdelegate make_url_impl(ctx), to: MakeUrl
  defdelegate json_media?(media), to: Media
  defdelegate text_media?(media), to: Media
  defdelegate binary_response?(point, type), to: Media
  defdelegate event_stream?(status, headers), to: Media
  defdelegate declared_media(point), to: Media
  defdelegate chosen_media(point, accept), to: Media
  defdelegate accept_of(point), to: Media
  defdelegate raw_request?(point), to: Media
  defdelegate json_request?(point), to: Media
  defdelegate media_headers(point, headers), to: Media
  defdelegate raw_body(reqdata), to: Media
  defdelegate param_impl(ctx, paramdef), to: Param
  defdelegate param_value(ctx, point, key), to: Param
  defdelegate param_default(ctx, name, orig \\ nil), to: Param
  defdelegate direct_params(ctx, path, params), to: Param
  defdelegate call_args(ctx, kind), to: Param
  defdelegate declared_args(point, kind), to: Param
  defdelegate handle_arg(ctx, point, kind, arg), to: Param
  defdelegate through_handle?(ctx), to: Param
  defdelegate prepare_body_impl(ctx), to: PrepareBody
  defdelegate prepare_headers_impl(ctx), to: PrepareHeaders
  defdelegate prepare_method_impl(ctx), to: PrepareMethod
  defdelegate prepare_params_impl(ctx), to: PrepareParams
  defdelegate prepare_path_impl(ctx), to: PreparePath
  defdelegate prepare_query_impl(ctx), to: PrepareQuery
  defdelegate result_basic_impl(ctx), to: ResultBasic
  defdelegate result_body_impl(ctx), to: ResultBody
  defdelegate unreadable_body(ctx, status, headers, text, sent, failed), to: ResultBody
  defdelegate body_error(ctx, status, headers, sent, failed, err), to: ResultBody
  defdelegate result_headers_impl(ctx), to: ResultHeaders
  defdelegate transform_request_impl(ctx), to: TransformRequest
  defdelegate canonical_request(point, data), to: TransformRequest
  defdelegate transform_response_impl(ctx), to: TransformResponse
end

# ProjectName SDK utility: make_spec
require_relative 'struct/voxgig_struct'
require_relative 'graphql'
require_relative 'prepare_method'
require_relative 'media'
require_relative 'option'
require_relative 'prepare_headers'
require_relative 'origin'
require_relative '../core/spec'
module ProjectNameUtilities
  # @param ctx [ProjectNameContext]
  # @return [Array(ProjectNameSpec, nil), Array(nil, ProjectNameError)]
  MakeSpec = ->(ctx) {
    if ctx.out["spec"]
      # A PreSpec hook (validate) rejects the operation by placing its error
      # here; the pipeline raises it, and ctx.spec stays a request spec.
      return nil, ctx.out["spec"] if ctx.out["spec"].is_a?(Exception)
      ctx.spec = ctx.out["spec"]
      return ctx.spec, nil
    end

    point = ctx.point
    utility = ctx.utility

    base, err = ProjectNameUtilities.spec_base(ctx)
    return nil, err unless err.nil?
    prefix = ProjectNameUtilities.option(ctx, OPTION["path.prefix"]) || ""
    suffix = ProjectNameUtilities.option(ctx, OPTION["path.suffix"]) || ""

    parts = []
    parts = ProjectNameStruct.getprop(point, "parts") if point
    parts = [] unless parts.is_a?(Array)

    ctx.spec = ProjectNameSpec.new({
      "base" => base, "prefix" => prefix, "parts" => parts,
      "suffix" => suffix, "step" => "start",
    })

    ctx.spec.method = utility.prepare_method.call(ctx)

    unless ProjectNameUtilities.allows(ProjectNameUtilities.option(ctx, DERIVED["allowmethod"]), ctx.spec.method)
      return nil, ctx.make_error("spec_method_allow",
        "Method \"#{ctx.spec.method}\" not allowed by SDK option #{OPTION["allow.method"]["path"]} " \
        "value: \"#{ProjectNameUtilities.listed(ProjectNameUtilities.option(ctx, OPTION["allow.method"]))}\"")
    end

    ctx.spec.params = utility.prepare_params.call(ctx)
    ctx.spec.query = utility.prepare_query.call(ctx)
    ctx.spec.headers = utility.prepare_headers.call(ctx)

    # A call's accept names one declared response type, and wins over the client's.
    want = ctx.ctrl.respond_to?(:accept) ? ctx.ctrl.accept : nil
    unless want.nil?
      accept = ProjectNameUtilities.chosen_media(point, want)
      if accept.nil?
        declared = ProjectNameUtilities.declared_media(point).join(", ")
        return nil, ctx.make_error("spec_accept_undeclared",
          "Accept \"#{want}\" is not a response type operation \"#{ctx.op.name}\" declares " \
          "(declared: #{declared.empty? ? 'none' : declared}).")
      end
      headers = ctx.spec.headers.is_a?(Hash) ? ctx.spec.headers : {}
      headers.delete_if { |key, _| "accept" == key.to_s.downcase }
      headers["accept"] = accept
      ctx.spec.headers = headers
    end

    if 'graphql' == ProjectNameStruct.getprop(point, 'kind')
      # GraphQL addresses one endpoint: no path parts, no query string, and
      # the body carries the operation. prepare_body is skipped
      # deliberately — it builds only a REST body, whereas
      # every GraphQL op posts one, including load/list/remove.
      ctx.spec.body = utility.graphql_body.call(ctx)
      ctx.spec.path = ''
      # prepare_query already copied the op's match arguments into the
      # query string. Those same values are bound as operation variables,
      # so leaving them would send /graphql?id=i1.
      ctx.spec.query = {}
      ctx.spec.headers['content-type'] = GRAPHQL_CONTENT_TYPE
    else
      ctx.spec.body = utility.prepare_body.call(ctx)
      return nil, ctx.spec.body if ctx.spec.body.is_a?(ProjectNameError)
      ctx.spec.path = utility.prepare_path.call(ctx)
    end

    ctx.ctrl.explain["spec"] = ctx.spec if ctx.ctrl.explain

    # Whatever prepare_auth sets in the query, under whichever name, is a
    # credential, and so is what the caller sends under a scheme's name.
    query = (ctx.spec.query || {}).dup

    spec, err = utility.prepare_auth.call(ctx)
    return nil, err if err

    names = ProjectNameUtilities.credential_names(ctx, ProjectNameUtilities.config_sets(ctx))
    spec.authquery = (spec.query || {}).keys.select { |k|
      !query.key?(k) || query[k] != spec.query[k] || names.include?(ProjectNameUtilities.placed("query", k))
    }

    ctx.spec = spec
    return spec, nil
  }

  # An operation that declares servers goes to the first, unless the caller
  # gave a base; any other goes to the client's base.
  # @param ctx [ProjectNameContext]
  # @return [Array(Object, nil), Array(nil, ProjectNameError)]
  def self.spec_base(ctx)
    servers = ProjectNameStruct.getprop(ctx.point, "servers")
    server = servers.is_a?(Array) ? servers[0] : nil
    derived = option(ctx, DERIVED["server"])
    if server.nil? || (derived.is_a?(Hash) ? derived["base"] : nil) != false
      return option(ctx, OPTION["base"]) || "", nil
    end
    filled = server_url(ctx, server)
    unless filled["missing"].empty?
      declared = server["template"].is_a?(String) && !server["template"].empty? ? server["template"] : server["url"]
      return nil, ctx.make_error("server_var_required", "The server variable '#{filled["missing"][0]}' " \
        "is required: operation \"#{ctx.op.name}\" is sent to #{declared}, which has no default for it. " \
        "Pass it in the SDK option #{(OPTION["server.variable"] || {})["path"] || "server.variable"}.")
    end
    [filled["url"], nil]
  end
end

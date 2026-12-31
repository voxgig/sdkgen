# ProjectName SDK

require_relative 'utility/struct/voxgig_struct'
require_relative 'core/utility_type'
require_relative 'core/spec'
require_relative 'core/helpers'

# Load utility registration
require_relative 'utility/register'
require_relative 'utility/binary'
require_relative 'utility/option'
require_relative 'utility/origin'

# Load config and features
require_relative 'config'
require_relative 'feature/base_feature'
require_relative 'features'

# Load typed models (Struct value objects).
require_relative 'ProjectName_types'


class ProjectNameSDK
  attr_accessor :mode, :features

  def initialize(options = {})
    @mode = "live"
    @features = []

    utility = ProjectNameUtility.new
    @_utility = utility

    config = ProjectNameConfig.shared_config

    @_rootctx = utility.make_context.call({
      "client" => self,
      "utility" => utility,
      "config" => config,
      "options" => options || {},
      "shared" => {},
    }, nil)

    @_options = utility.make_options.call(@_rootctx)

    rootctx = @_rootctx

    if ProjectNameUtilities.feature_option(rootctx, "test", "active") == true
      @mode = "test"
    end

    @_rootctx.options = ProjectNameHelpers.options_copy(@_options)
    @_rootctx.fix_options

    # Add features in the resolved order (make_options puts an explicit array
    # order first, else defaults to test-first). Ordering matters: the `test`
    # feature installs the base mock transport and the features whose model
    # declares `transport: 'wrap'` wrap whatever is current, so `test`
    # must be added before them to sit at the base of the chain.
    extend_val = ProjectNameUtilities.option(rootctx, ProjectNameUtilities::OPTION["extend"])
    extend_list = (extend_val.is_a?(Array) ? extend_val : []).select { |f| f.respond_to?(:get_name) }
    placed = []
    featureorder = ProjectNameUtilities.option(rootctx, ProjectNameUtilities::DERIVED["featureorder"])
    (featureorder.is_a?(Array) ? featureorder : []).each do |fname|
      next unless ProjectNameUtilities.feature_option(rootctx, fname, "active") == true
      gen = ProjectNameFeatures.make_feature(fname)
      # An active name with no generated class is legal when an
      # extend-supplied instance carries that name (station's adopt
      # path): the instance takes the slot the order gives its name.
      carried = gen.get_name == fname ? nil : extend_list.find { |f| f.get_name == fname }
      if carried
        placed << carried
        utility.feature_add.call(@_rootctx, carried)
      else
        utility.feature_add.call(@_rootctx, gen)
      end
    end

    # An extend feature is active by its option, else by its own flag.
    ext_active = lambda do |f|
      fa = ProjectNameUtilities.feature_option(rootctx, f.get_name, "active")
      next fa == true unless fa.nil?
      f.respond_to?(:get_active) && f.get_active == true
    end
    extend_list.each do |f|
      next if placed.any? { |p| p.equal?(f) } || !ext_active.call(f)
      utility.feature_add.call(@_rootctx, f)
    end

    # Base features init first, then the check of a bare request wraps
    # their transport, then signers, wherever they sit in the order, then
    # the rest.
    role = ->(f) {
      name = f.respond_to?(:get_name) ? f.get_name : nil
      name.nil? ? nil : ProjectNameStruct.getpath(config, ["feature", name, "transport"])
    }
    rest = @features.reject { |f| role.(f) == "sign" }
    last = rest.rindex { |f| role.(f) == "base" }
    at = last.nil? ? 0 : last + 1
    signers = @features.select { |f| role.(f) == "sign" }
    rest[0...at].each { |f| utility.feature_init.call(@_rootctx, f) }
    utility.fetcher = ProjectNameUtilities.bare_guard(utility.fetcher)
    (signers + rest[at..]).each { |f| utility.feature_init.call(@_rootctx, f) }

    utility.feature_hook.call(@_rootctx, "PostConstruct")
  end

  # A copy of the options as construction validated them, made on each
  # read; there is no writer. The client reads each one once, at
  # construction, from a map of its own, so build another client for other
  # options.
  def options
    out = ProjectNameHelpers.options_copy(@_options)
    out.is_a?(Hash) ? out : {}
  end

  def get_utility
    ProjectNameUtility.copy(@_utility)
  end

  def get_root_ctx
    @_rootctx
  end

  # The active binary feature, set by its init; nil without it.
  attr_accessor :_binary

  # Builds the file sources a binary field or a raw body takes.
  def binary
    @binary ||= ProjectNameBinaryMaker.new(self)
  end

  # The options and the root context both hold the credential, so the
  # client's printed form is its name alone; `options` is the
  # documented way to read them back.
  def to_s
    "ProjectName " + ProjectNameStruct.jsonify({ "name" => "ProjectName" })
  end

  def inspect
    to_s
  end

  def prepare(fetchargs = {})
    utility = @_utility
    fetchargs = ProjectNameUtilities.direct_args(fetchargs)

    ctx = utility.make_context.call({
      "opname" => "prepare",
      "ctrl" => ProjectNameUtilities.direct_ctrl(fetchargs),
    }, @_rootctx)
    raise ctx.make_error("request_args_invalid", fetchargs.message) if fetchargs.is_a?(ArgumentError)
    ctx.out["direct"] = fetchargs.slice("query", "path")

    path = fetchargs["path"]
    method_val = fetchargs["method"].upcase
    unless ProjectNameUtilities.allows(ProjectNameUtilities.option(ctx, ProjectNameUtilities::DERIVED["allowmethod"]), method_val)
      allow_method = ProjectNameUtilities::OPTION["allow.method"]
      raise ctx.make_error("spec_method_allow",
        "Method \"#{method_val}\" not allowed by SDK option #{allow_method["path"]} value: " \
        "\"#{ProjectNameUtilities.listed(ProjectNameUtilities.option(ctx, allow_method))}\"")
    end
    params = ProjectNameUtilities.direct_params(ctx, path, fetchargs["params"])
    query = (fetchargs["query"] || {}).dup
    headers = utility.prepare_headers.call(ctx)

    base = ProjectNameUtilities.option(ctx, ProjectNameUtilities::OPTION["base"]) || ""
    base = "" unless base.is_a?(String)
    prefix = ProjectNameUtilities.option(ctx, ProjectNameUtilities::OPTION["path.prefix"]) || ""
    prefix = "" unless prefix.is_a?(String)
    suffix = ProjectNameUtilities.option(ctx, ProjectNameUtilities::OPTION["path.suffix"]) || ""
    suffix = "" unless suffix.is_a?(String)

    ctx.spec = ProjectNameSpec.new({
      "base" => base, "prefix" => prefix, "suffix" => suffix,
      "path" => path, "method" => method_val,
      "params" => params, "query" => query, "headers" => headers,
      "body" => fetchargs["body"],
      "step" => "start",
    })

    # A raw request has no point to declare its response type, so it asks
    # for the JSON it reads: an API that negotiates on Accept otherwise
    # answers in its own default format. A caller's own accept wins.
    unless ctx.spec.headers.keys.any? { |k| k.to_s.downcase == "accept" }
      ctx.spec.headers["accept"] = "application/json"
    end

    _, err = utility.prepare_auth.call(ctx)
    raise err if err

    # make_fetch_def returns a (fetchdef, err) tuple; destructure it and
    # return just the fetchdef Hash (raising on error) so callers — including
    # direct(), which indexes fetchdef["url"] — receive a Hash, mirroring the
    # ts/py prepare().
    fetchdef, fd_err = utility.make_fetch_def.call(ctx)
    raise fd_err if fd_err

    fetchdef
  end

  # Raw endpoint access is operator-controllable, like every entity op.
  # Blocking it means denying BOTH the 'direct' and 'graphql' tokens, since
  # either one reaches the same endpoint.
  def direct(fetchargs = {})
    return op_denied("direct") unless op_allowed?("direct")

    raw_request(fetchargs)
  end

  # Is this raw-access op permitted by the SDK's allow.op option?
  def op_allowed?(op)
    ProjectNameUtilities.allows(ProjectNameUtilities.option(@_rootctx, ProjectNameUtilities::DERIVED["allowop"]), op)
  end

  def op_denied(op)
    allow_op = ProjectNameUtilities::OPTION["allow.op"]
    {
      "ok" => false,
      "err" => ProjectNameError.new(
        "ProjectNameSDK: #{op}: operation not allowed by" \
        " SDK option #{allow_op["path"]} value: " \
        "\"#{ProjectNameUtilities.listed(ProjectNameUtilities.option(@_rootctx, allow_op))}\"",
        code: "#{op}_allow"),
    }
  end

  # Ungated request path shared by direct and graphql, each of which checks
  # its own allow.op token first. Separate, rather than a flag on fetchargs:
  # a caller-supplied marker would let anyone opt straight back out of the
  # gate by passing it.
  def raw_request(fetchargs = {})
    utility = @_utility
    # An Enumerator among the arguments can be read once, and prepare reads them again.
    fetchargs = ProjectNameUtilities.direct_args(fetchargs)

    # direct() is the raw-HTTP escape hatch: it always returns a result hash
    # ({ "ok" => ..., ... }) and never raises. prepare() raises on error, so
    # trap that and surface it in the hash.
    begin
      fetchdef = prepare(fetchargs)
    rescue ProjectNameError => err
      return { "ok" => false, "err" => err }
    end

    ctx = utility.make_context.call({
      "opname" => "direct",
      "ctrl" => ProjectNameUtilities.direct_ctrl(fetchargs),
    }, @_rootctx)
    ctx.out["direct"] = fetchargs.slice("query", "path")

    url = fetchdef["url"] || ""
    fetched, fetch_err = utility.fetcher.call(ctx, url, fetchdef)

    if fetch_err
      ProjectNameUtilities.cancel_body(fetched)
      return { "ok" => false, "err" => utility.clean.call(ctx, fetch_err) }
    end

    if fetched.nil?
      return {
        "ok" => false,
        "err" => ctx.make_error("direct_no_response", "response: undefined"),
      }
    end

    if fetched.is_a?(Hash)
      status = ProjectNameHelpers.to_int(ProjectNameStruct.getprop(fetched, "status"))
      headers = ProjectNameStruct.getprop(fetched, "headers") || {}

      # No-body responses (204, 304) and explicit zero content-length must
      # skip JSON parsing — calling json() on an empty body errors.
      content_length = headers.is_a?(Hash) ? headers["content-length"] : nil
      no_body = status == 204 || status == 304 || content_length.to_s == "0"
      events = ProjectNameUtilities.event_stream?(status, headers)

      json_data = nil
      raised = nil
      body_err = nil
      jf = ProjectNameStruct.getprop(fetched, "json")
      reads = !no_body && jf.is_a?(Proc) && ProjectNameUtilities.body?(fetched)
      unless no_body
        if reads
          begin
            json_data = jf.call
          rescue StandardError => e
            raised = e
          end
        end
        body = ProjectNameStruct.getprop(fetched, "body")
        if (raised || true == ProjectNameStruct.getprop(fetched, "unreadable")) &&
            !(events && body.is_a?(String))
          sent = fetchdef["headers"]
          failed = status >= 200 && status < 300 ? nil : ctx.make_error("request_status",
            "request: #{status}: #{ProjectNameStruct.getprop(fetched, 'statusText')}")
          body_err = if raised
            ProjectNameUtilities::BodyError.call(ctx, status, headers, sent, failed, raised)
          else
            ProjectNameUtilities::UnreadableBody.call(ctx, status, headers, body, sent, failed)
          end
        end
      end
      # An answer whose body direct() does not read is let go.
      ProjectNameUtilities.cancel_body(fetched) unless reads

      out = {
        "ok" => body_err.nil? && status >= 200 && status < 300,
        "status" => status,
        "headers" => headers,
        "data" => json_data,
      }
      # Bytes are not text: decoding them would invent characters.
      text = no_body ? "" : ProjectNameStruct.getprop(fetched, "body")
      if text.is_a?(String) &&
          !ProjectNameUtilities.binary_response?(nil, ProjectNameUtilities.header_value(headers, "content-type"))
        out["text"] = text
        out["data"] = ProjectNameUtilities.body_text(text) if events && json_data.nil?
      end
      unless body_err.nil?
        body_err.status = status
        out["err"] = utility.clean.call(ctx, body_err)
      end
      return out
    end

    return {
      "ok" => false,
      "err" => ctx.make_error("direct_invalid", "invalid response type"),
    }
  end

  # Raw GraphQL access: the pressure valve that makes the generated surface's
  # deliberate omissions (per-call selection sets, typed filter builders,
  # batching, subscriptions) livable — the whole schema stays reachable.
  #
  # Thin wrapper over the same prepare/fetch path direct uses, with the one
  # thing raw direct cannot do for GraphQL: a GraphQL failure rides HTTP 200
  # as a top-level `errors` array, so status alone would report a failed
  # query as ok.
  #
  # NOTE: like direct, this bypasses the feature pipeline: no feature
  # hook runs on this path.
  def graphql(query, variables = nil, ctrl = nil)
    return op_denied("graphql") unless op_allowed?("graphql")

    res = raw_request({
      "method" => "POST",
      "headers" => { "content-type" => "application/json" },
      "body" => { "query" => query, "variables" => variables || {} },
      "ctrl" => ctrl || {},
    })

    # Errors are read BEFORE any status check: a GraphQL parse or validation
    # failure comes back as HTTP 400 carrying the standard { errors: [...] }
    # body, and the raw path represents a non-2xx as ok:false with no err —
    # so returning early on status would discard the server's own
    # diagnostics, which are the only useful part of that response.
    errors = ProjectNameStruct.getpath(res, "data.errors")

    if errors.is_a?(Array) && !errors.empty?
      msg = ProjectNameStruct.getprop(errors[0], "message")
      msg = "graphql error" if msg.nil? || msg.to_s.empty?
      err = @_rootctx.make_error(ProjectNameUtilities::GraphqlErrorCode.call(errors[0]),
        "ProjectNameSDK: graphql: #{msg}")
      err.status = res["status"]
      res["ok"] = false
      res["err"] = @_utility.clean.call(@_rootctx, err)
      res["graphql"] = errors
    end

    res
  end

  # <[SLOT]>

  def self.test(testopts = nil, sdkopts = nil)
    sdkopts = ProjectNameUtilities.own_copy(ProjectNameUtilities.named_options(sdkopts || {}))
    sdkopts = {} unless sdkopts.is_a?(Hash)

    testopts = ProjectNameUtilities.own_copy(ProjectNameUtilities.text_keys(testopts || {}))
    testopts = {} unless testopts.is_a?(Hash)
    testopts["active"] = true

    # Each test option goes where the model puts it.
    ProjectNameStruct.setpath(sdkopts, ProjectNameUtilities::OPTION["feature"]["path"] + ".test", {})
    testopts.each do |key, val|
      ProjectNameStruct.setpath(sdkopts, ProjectNameUtilities.feature_path("test", key), val)
    end

    sdk = ProjectNameSDK.new(sdkopts)
    sdk.mode = "test"
    sdk
  end
end

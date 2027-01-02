# ProjectName SDK utility: make_fetch_def
require_relative 'struct/voxgig_struct'
require_relative 'media'
require_relative 'binary'
require_relative 'param'
require_relative 'plain'
require_relative 'prepare_headers'
require_relative 'transfer'
require_relative '../core/result'
module ProjectNameUtilities
  # @param ctx [ProjectNameContext]
  # @return [Array(Hash, nil), Array(nil, ProjectNameError)]
  MakeFetchDef = ->(ctx) {
    spec = ctx.spec
    return nil, ctx.make_error("fetchdef_no_spec", "Expected context spec property to be defined.") unless spec

    ctx.result = ProjectNameResult.new({}) unless ctx.result
    spec.step = "prepare"

    # A hook may have set these.
    spec.params = ProjectNameUtilities.plain(spec.params)
    spec.query = ProjectNameUtilities.plain(spec.query)

    refused = ProjectNameUtilities.refused_text(ctx, spec)
    return nil, refused unless refused.nil?

    url, err = ctx.utility.make_url.call(ctx)
    return nil, err if err

    spec.url = url
    ProjectNameUtilities.drop_unused_type(ctx, spec)

    fetchdef = { "url" => url, "method" => spec.method, "headers" => spec.headers }
    transfer = ProjectNameUtilities.transfer_of(ctx)
    fetchdef["transfer"] = transfer unless transfer.nil?

    # The core read of a file asks for its bytes as stored.
    if transfer.is_a?(Hash) && transfer["direction"] == "read" && !transfer["receive"].respond_to?(:call)
      headers = (spec.headers || {}).reject { |k, _| k.to_s.downcase == "accept-encoding" }
      headers["accept-encoding"] = "identity"
      spec.headers = headers
      fetchdef["headers"] = headers
    end
    fetchdef["signal"] = ctx.ctrl.signal unless ctx.ctrl&.signal.nil?

    if spec.body.is_a?(ProjectNameBodyPlan)
      if spec.body.spent
        return nil, ctx.make_error("binary_source_spent", "A stream source is read once, and this " \
          "one has been: build a new one to send it again.")
      end
      ProjectNameUtilities.plan_body(ctx, spec.body, fetchdef)
    elsif !spec.body.nil?
      body = ProjectNameUtilities.request_body(ctx.point, spec.body)
      if body.is_a?(ArgumentError)
        # The error holds a copy of the body, which one that holds itself would never end.
        spec.body = ProjectNameUtilities.plain(spec.body)
        return nil, ctx.make_error("request_body_encode", body.message)
      end
      fetchdef["body"] = body
    end

    return fetchdef, nil
  }

  # The refusal of a value that the URL or a header has no text for, by the name
  # its call gives it. A GraphQL operation's parameters travel in its body.
  # @param ctx [ProjectNameContext]
  # @param spec [ProjectNameSpec]
  # @return [ProjectNameError, nil]
  def self.refused_text(ctx, spec)
    point = ctx.point
    params = "graphql" == ProjectNameStruct.getprop(point, "kind") ? {} : spec.params || {}
    given = params.map { |name, val| [given_name(ctx, name, param_alias(point, name)), val] }
    given += (spec.query || {}).map do |wire, val|
      name, style = (query_arg(point, wire) || {}).values_at("name", "style")
      [given_name(ctx, name || wire, wire), val, "deepObject" == style]
    end
    given += %w[header cookie].flat_map { |kind| carried_args(ctx, kind).map { |name, _wire, val| [name, val] } }
    given += [ctx.ctrl&.headers, spec.headers].flat_map { |headers| name_map(headers).to_a }

    given.each do |name, val, deep|
      place, kind = textless(val, [name.to_s], true, deep)
      next if kind.nil?
      # The error holds a copy of the headers, which one that holds itself would never end.
      spec.headers = plain(spec.headers)
      return ctx.make_error("request_param_encode", "the value of \"#{place_text(place)}\" has no text (#{kind})")
    end
    nil
  end

  # A server may refuse a content type without a body. None does for a GET or a
  # HEAD, which keep the client's, and a call that passes a type itself keeps it.
  # @param ctx [ProjectNameContext]
  # @param spec [ProjectNameSpec]
  # @return [void]
  def self.drop_unused_type(ctx, spec)
    bare = spec.body.nil? && !["GET", "HEAD"].include?(spec.method)
    return if !bare || own_names(ctx).include?(placed("header", "content-type"))
    drop_headers(spec.headers, ["content-type"])
  end

  # A body streamed from its sources: sized where every part is, and opened
  # again for another attempt only where every source can be read again.
  # @param ctx [ProjectNameContext]
  # @param plan [ProjectNameBodyPlan]
  # @param fetchdef [Hash]
  # @return [void]
  def self.plan_body(ctx, plan, fetchdef)
    fetchdef["body"] = plan.open(ctx)
    size = plan.size
    headers = (fetchdef["headers"] || {}).reject { |k, _| k.to_s.downcase == "content-length" }
    headers["content-length"] = size.to_s unless size.nil?
    fetchdef["headers"] = headers
    fetchdef["reopen"] = -> { plan.open(ctx) } if plan.replayable
  end
end

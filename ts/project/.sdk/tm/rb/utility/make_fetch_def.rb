# ProjectName SDK utility: make_fetch_def
require_relative 'struct/voxgig_struct'
require_relative 'media'
require_relative 'binary'
require_relative 'prepare_headers'
require_relative '../core/result'
module ProjectNameUtilities
  # @param ctx [ProjectNameContext]
  # @return [Array(Hash, nil), Array(nil, ProjectNameError)]
  MakeFetchDef = ->(ctx) {
    spec = ctx.spec
    return nil, ctx.make_error("fetchdef_no_spec", "Expected context spec property to be defined.") unless spec

    ctx.result = ProjectNameResult.new({}) unless ctx.result
    spec.step = "prepare"

    url, err = ctx.utility.make_url.call(ctx)
    return nil, err if err

    spec.url = url
    ProjectNameUtilities.drop_unused_type(ctx, spec)

    fetchdef = { "url" => url, "method" => spec.method, "headers" => spec.headers }
    fetchdef["transfer"] = ctx.transfer unless ctx.transfer.nil?

    # The core read of a file asks for its bytes as stored.
    transfer = ctx.transfer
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

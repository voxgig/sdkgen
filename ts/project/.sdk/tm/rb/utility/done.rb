# ProjectName SDK utility: done
module ProjectNameUtilities
  # @param ctx [ProjectNameContext]
  # @return [Object]
  Done = ->(ctx) {
    CleanExplain.call(ctx)
    if ctx.result && ctx.result.ok
      return ctx.result.resdata
    end
    # On error, make_error raises the exception (or, when throw_err is
    # disabled, returns the bare result data). Propagate its value.
    ctx.utility.make_error.call(ctx, nil)
  }

  # The caller's own hash is the explain record (the control is built from
  # it, and a stream copies only its ctrl), so the cleaned copy is written
  # back INTO it: assigning a fresh hash would leave the caller holding the
  # raw one.
  # @param ctx [ProjectNameContext]
  # @return [void]
  CleanExplain = ->(ctx) {
    explain = ctx.ctrl.explain
    return unless explain.is_a?(Hash)
    cleaned = ctx.utility.clean.call(ctx, explain)
    if cleaned.is_a?(Hash) && !cleaned.equal?(explain)
      live = explain["fetchdef"]
      if live.is_a?(Hash) && cleaned["fetchdef"].is_a?(Hash)
        cleaned["fetchdef"] = sent_fetchdef(cleaned["fetchdef"], live)
      end
      explain.replace(cleaned)
    end
    # With clean off, explain.result is the live result object, not a Hash.
    er = explain["result"]
    explain["result"] = er.reject { |k, _| k == "err" } if er.is_a?(Hash)
  }

  # The body is serialised here, where clean cannot mask a field by its name,
  # so only its size is kept; explain.spec.body holds the payload. A record
  # cleaned before has no body left, and keeps the size it was given.
  # @param cleaned [Hash]
  # @param live [Hash]
  # @return [Hash]
  def self.sent_fetchdef(cleaned, live)
    fetchdef = cleaned.slice("url", "method", "headers")
    body = live["body"]
    if body.is_a?(String)
      fetchdef["bodySize"] = body.encoding == Encoding::BINARY ? body.bytesize : body.length
    elsif live.key?("bodySize")
      fetchdef["bodySize"] = live["bodySize"]
    end
    fetchdef
  end
end

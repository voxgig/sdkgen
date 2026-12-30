# ProjectName SDK debug feature
#
# Request/response capture for debugging: a bounded ring buffer ("max") of
# per-operation traces, cleaned whole, with header names in "redact" masked
# on top. With "trace" on, each entry also holds the context, the spec and
# the fetch definition, by step. "onEntry" receives each finished entry.

require_relative 'base_feature'

class ProjectNameDebugFeature < ProjectNameBaseFeature
  def initialize
    super
    @version = "0.0.1"
    @name = "debug"
    # Inactive until init (feature_init only fires init when active).
    @active = false
    @client = nil
    @options = {}
    @entries = {}
    @lock = Mutex.new
  end

  def init(ctx, options)
    @client = ctx.client
    @options = options.is_a?(Hash) ? options : {}
    @active = @options["active"] == true
    @entries = {}

    return unless @active

    if @client.instance_variable_get(:@_debug).nil?
      @client.instance_variable_set(:@_debug, { "entries" => [] })
    end
  end

  # A trace opens the entry with the call, so a call that stops before its
  # request is recorded too.
  def PrePoint(ctx)
    return unless @active && @options["trace"] == true
    _open(ctx)["trace"]["context"] = _context(ctx)
  end

  def PreRequest(ctx)
    return unless @active
    spec = ctx.spec
    entry = _open(ctx)
    if spec
      entry["url"] = spec.url.to_s.empty? ? spec.path : spec.url
      entry["method"] = spec.method
    end
    entry["headers"] = _redact(ctx, spec ? spec.headers : nil)

    # Copied now: a later hook adds to the live spec.
    trace = entry["trace"]
    if trace && spec
      trace["spec"] = {
        "method" => spec.method,
        "url" => spec.url.to_s.empty? ? nil : spec.url,
        "path" => spec.path,
        "params" => (spec.params || {}).dup,
        "query" => (spec.query || {}).dup,
        "headers" => entry["headers"],
        "body" => spec.body,
      }
    end
  end

  def PreResponse(ctx)
    return unless @active
    entry = @entries[ctx]
    return if entry.nil?
    response = ctx.response
    unless response.nil?
      entry["status"] = response.status
      if (entry["url"].nil? || entry["url"].to_s.empty?) && ctx.spec
        entry["url"] = ctx.spec.url
      end
    end

    # The body is serialised here, where clean cannot mask a field by its
    # name, so only its size is kept; trace.spec.body holds the payload.
    trace = entry["trace"]
    fetchdef = ctx.out.is_a?(Hash) ? ctx.out["fetchdef"] : nil
    if trace && fetchdef.is_a?(Hash)
      sent = {
        "url" => fetchdef["url"],
        "method" => fetchdef["method"],
        "headers" => _redact(ctx, fetchdef["headers"]),
      }
      body = fetchdef["body"]
      if body.is_a?(String)
        sent["bodySize"] = body.encoding == Encoding::BINARY ? body.bytesize : body.length
      end
      trace["fetchdef"] = sent
    end
  end

  def PreDone(ctx)
    return unless @active
    _finish(ctx, true)
  end

  def PreUnexpected(ctx)
    return unless @active
    entry = @entries[ctx]
    if !entry.nil? && ctx.ctrl && ctx.ctrl.err
      entry["error"] = ctx.ctrl.err.to_s
    end
    _finish(ctx, false)
  end

  def _open(ctx)
    entry = @entries[ctx]
    return entry unless entry.nil?
    entry = {
      "op" => "#{ctx.op ? ctx.op.entity : '_'}.#{ctx.op ? ctx.op.name : '_'}",
      "correlationId" => ctx.id,
      "method" => nil,
      "url" => nil,
      "headers" => nil,
      "start" => _now,
      "status" => nil,
      "ok" => nil,
      "durationMs" => nil,
      "error" => nil,
    }
    entry["trace"] = {} if @options["trace"] == true
    @entries[ctx] = entry
  end

  # Names, never values: bounded whatever the call carries.
  def _context(ctx)
    keys = ->(val) { val.is_a?(Hash) ? val.keys.map(&:to_s).sort : [] }
    {
      "op" => ctx.op ? ctx.op.name : nil,
      "entity" => ctx.op ? ctx.op.entity : nil,
      "match" => keys.call(ctx.match),
      "data" => keys.call(ctx.data),
      "reqmatch" => keys.call(ctx.reqmatch),
      "reqdata" => keys.call(ctx.reqdata),
    }
  end

  def _finish(ctx, ok)
    entry = @entries.delete(ctx)
    return if entry.nil?
    entry["ok"] = ok && (ctx.result.nil? || ctx.result.ok == true)
    entry["durationMs"] = [0, _now - entry["start"]].max
    if entry["status"].nil? && !ctx.result.nil?
      entry["status"] = ctx.result.status
    end

    # The whole entry leaves through the buffer and the callback: the url
    # and the error message can carry a query credential the header mask
    # above never saw.
    entry = ctx.utility.clean.call(ctx, entry)

    max = @options["max"].nil? ? 100 : @options["max"]
    @lock.synchronize do
      track = @client.instance_variable_get(:@_debug)
      if track.nil?
        track = { "entries" => [] }
        @client.instance_variable_set(:@_debug, track)
      end
      buf = track["entries"]
      buf << entry
      buf.shift while !buf.empty? && buf.length > max
    end

    on_entry = @options["onEntry"]
    if on_entry.is_a?(Proc)
      begin
        on_entry.call(entry)
      rescue StandardError
      end
    end
  end

  # The core clean rules apply (clean.keys, every registered value); the
  # feature's own `redact` list ADDS header names on top of them.
  def _redact(ctx, headers)
    return {} if headers.nil?
    patterns = (@options["redact"] || []).map { |n| n.to_s.downcase }
    out = {}
    headers.each do |k, v|
      out[k] = patterns.include?(k.to_s.downcase) ? "[redacted]" : v
    end
    ctx.utility.clean.call(ctx, out)
  end

  def _now
    now = @options["now"]
    return now.call if now.is_a?(Proc)
    (Time.now.to_f * 1000).to_i
  end
end

# ProjectName SDK ratelimit feature
#
# Client-side rate limiting via a token bucket. Each request consumes a
# token; when the bucket is empty the request waits until the bucket
# refills at "rate" tokens per second (with capacity "burst", default:
# rate). This keeps the client under a server's published quota rather than
# discovering it via 429s. The clock ("now", ms) and the wait ("sleep") are
# injectable so the accounting can be tested deterministically.

require_relative 'base_feature'
require_relative '../utility/origin'

class ProjectNameRatelimitFeature < ProjectNameBaseFeature
  def initialize
    super
    @version = "0.0.1"
    @name = "ratelimit"
    # Inactive until init (feature_init only fires init when active).
    @active = false
    @client = nil
    @options = {}
    @tokens = 0
    @last = 0
    @lock = Mutex.new
  end

  def init(ctx, options)
    @client = ctx.client
    @options = options.is_a?(Hash) ? options : {}
    @active = @options["active"] == true

    return unless @active

    burst = @options["burst"].nil? ? (@options["rate"] || 5) : @options["burst"]
    @tokens = burst
    @last = _now

    feature = self
    utility = ctx.utility
    inner = utility.fetcher

    # A request to another origin is not the API's to pace.
    utility.fetcher = ->(fctx, fullurl, fetchdef) {
      if ProjectNameUtilities.bare_of(fctx, fullurl, fetchdef).nil? && feature.acquire(fctx, fetchdef)
        next nil, feature._aborted(fctx)
      end
      inner.call(fctx, fullurl, fetchdef)
    }
  end

  def acquire(ctx, fetchdef = nil)
    rate = @options["rate"] || 5
    burst = @options["burst"].nil? ? rate : @options["burst"]

    # Refill, then reserve this call's token before any wait: a negative
    # count is the calls already queued, so overlapping calls pace in turn.
    wait_ms = @lock.synchronize do
      now = _now
      elapsed = now - @last
      @last = now
      @tokens = [burst, @tokens + (elapsed / 1000.0) * rate].min - 1
      next 0 if @tokens >= 0
      ms = ((-@tokens / rate.to_f) * 1000).ceil
      _track(ctx, ms)
      ms
    end
    _sleep(wait_ms, fetchdef)
  end

  def _now
    now = @options["now"]
    return now.call if now.is_a?(Proc)
    (Time.now.to_f * 1000).to_i
  end

  def _sleep(ms, fetchdef = nil)
    _wait(ms, @options["sleep"], fetchdef)
  end

  def _track(ctx, wait_ms)
    track = @client.instance_variable_get(:@_ratelimit)
    if track.nil?
      track = { "throttled" => 0, "waitMs" => 0 }
      @client.instance_variable_set(:@_ratelimit, track)
    end
    track["throttled"] += 1
    track["waitMs"] += wait_ms
  end
end

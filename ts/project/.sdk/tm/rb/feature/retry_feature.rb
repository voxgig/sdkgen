# ProjectName SDK retry feature
#
# Automatic retry of transient failures with exponential backoff and
# jitter. Wraps the active transport so a single operation call may make
# several HTTP attempts. A failure is retryable when the transport returns
# an error, or responds with a status in "statuses"
# (default: 408, 425, 429, 500, 502, 503, 504). An HTTP 429/503 with a
# "Retry-After" header overrides the computed backoff.

require_relative 'base_feature'
require_relative '../utility/transfer'

class ProjectNameRetryFeature < ProjectNameBaseFeature
  def initialize
    super
    @version = "0.0.1"
    @name = "retry"
    # Inactive until init (feature_init only fires init when active).
    @active = false
    @client = nil
    @options = {}
    @lock = Mutex.new
  end

  def init(ctx, options)
    @client = ctx.client
    @options = options.is_a?(Hash) ? options : {}
    @active = @options["active"] == true

    return unless @active

    feature = self
    utility = ctx.utility
    inner = utility.fetcher

    utility.fetcher = ->(fctx, fullurl, fetchdef) {
      feature.with_retry(fctx, fullurl, fetchdef, inner)
    }
  end

  def with_retry(ctx, url, fetchdef, inner)
    max = @options["retries"].nil? ? 2 : @options["retries"].to_i
    min_delay = @options["minDelay"].nil? ? 50 : @options["minDelay"]
    max_delay = @options["maxDelay"].nil? ? 2000 : @options["maxDelay"]
    factor = @options["factor"].nil? ? 2 : @options["factor"]

    attempt = 0
    loop do
      res, err = inner.call(ctx, url, fetchdef)

      retryable = _retryable(res, err)
      if ProjectNameControl.cancelled?(fetchdef.is_a?(Hash) ? fetchdef["signal"] : nil) ||
         !retryable || attempt >= max
        # Out of attempts: return the last response/error tuple to preserve
        # pipeline semantics.
        return res, err
      end

      # A stream body is sent again only from its reopen, and only where the
      # method may be repeated; nothing buffers it to make it so.
      streamed = ProjectNameUtilities.stream_body?(fetchdef["body"])
      return res, err if streamed && !ProjectNameUtilities.idempotent?(ctx, fetchdef)
      if streamed && !fetchdef["reopen"].respond_to?(:call)
        ProjectNameUtilities.cancel_body(res)
        return nil, _spent(ctx, res, err)
      end

      wait = _backoff(res, attempt, min_delay, max_delay, factor)
      _track(ctx, attempt + 1, res, err, wait)
      ProjectNameUtilities.cancel_body(res)
      return nil, _aborted(ctx) if _sleep(wait, fetchdef)
      attempt += 1
      fetchdef = fetchdef.merge("body" => ProjectNameUtilities.resend_body(fetchdef)["body"]) if streamed
    end
  end

  def _spent(ctx, res, err)
    failed = err.nil? ? "status #{res.is_a?(Hash) ? res['status'] : 'none'}" :
      (err.respond_to?(:message) ? err.message : err.to_s)
    spent = ctx.make_error("binary_source_spent", "The request failed (#{failed}) and is not " \
      "retried: its body is a stream, which cannot be sent again.")
    spent.failure = err.nil? ? res : err
    spent
  end

  # The SDK's own refusals: another attempt would be refused the same way.
  REFUSED = %w[
    binary_redirect_refused binary_source_refused binary_source_spent
    fetch_getonly_block fetch_invalid fetch_mode_block fetch_test_block fetch_tls
    hmac_body hmac_credential hmac_secret request_aborted request_body_encode
  ].freeze

  def _retryable(res, err)
    return !(err.respond_to?(:code) && REFUSED.include?(err.code)) unless err.nil?
    return true if res.nil?
    status = res.is_a?(Hash) ? res["status"] : nil
    return false unless status.is_a?(Numeric)
    statuses = @options["statuses"] || [408, 425, 429, 500, 502, 503, 504]
    statuses.include?(status.to_i)
  end

  def _backoff(res, attempt, min_delay, max_delay, factor)
    # A server-provided Retry-After wins over the computed backoff.
    ra = _retry_after(res)
    return [max_delay, ra].min unless ra.nil?
    base = min_delay * (factor**attempt)
    jitter = @options["jitter"] == false ? 0 : (rand * min_delay).floor
    [max_delay, base + jitter].min
  end

  def _retry_after(res)
    return nil unless res.is_a?(Hash)
    headers = res["headers"]
    return nil unless headers.is_a?(Hash)
    v = nil
    headers.each { |k, hv| v = hv if k.to_s.downcase == "retry-after" }
    return nil if v.nil?
    ProjectNameRetryFeature.retry_after_ms(v.to_s, (Time.now.to_f * 1000).to_i)
  end

  MONTHS = %w[Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec].freeze

  IMF_FIXDATE = /\A(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun), (\d{2}) ([A-Z][a-z]{2}) (\d{4}) (\d{2}):(\d{2}):(\d{2}) GMT\z/

  # RFC 9110 Retry-After: delay-seconds or an IMF-fixdate, else nil.
  def self.retry_after_ms(value, now)
    s = value.gsub(/\A[ \t]+|[ \t]+\z/, "")
    return s.to_i * 1000 if s.match?(/\A[0-9]+\z/)
    m = IMF_FIXDATE.match(s)
    return nil if m.nil? || !MONTHS.include?(m[2])
    day, year, hour, min, sec = [1, 3, 4, 5, 6].map { |i| m[i].to_i }
    return nil if day < 1 || day > 31 || hour > 23 || min > 59 || sec > 60
    at = Time.utc(year, MONTHS.index(m[2]) + 1, day, hour, min, [sec, 59].min).to_i * 1000
    at += 1000 if sec == 60
    [0, at - now].max
  end

  def _sleep(ms, fetchdef = nil)
    _wait(ms, @options["sleep"], fetchdef)
  end

  def _track(ctx, attempt, res, err, wait)
    retried = {
      "attempt" => attempt,
      "status" => res.is_a?(Hash) ? res["status"] : nil,
      "error" => err.nil? ? nil : ctx.utility.clean.call(ctx, err.to_s),
      "wait" => wait,
    }
    @lock.synchronize do
      track = @client.instance_variable_get(:@_retry)
      if track.nil?
        track = { "attempts" => 0, "retries" => [] }
        @client.instance_variable_set(:@_retry, track)
      end
      track["attempts"] += 1
      retries = track["retries"]
      retries << retried
      max = @options["max"].nil? ? 1000 : @options["max"]
      retries.shift while !retries.empty? && retries.length > max
    end
  end
end

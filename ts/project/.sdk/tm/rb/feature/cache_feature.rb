# ProjectName SDK cache feature
#
# Response caching for safe (read) requests, per client: see the features
# reference for the key, the write invalidation and the Cache-Control rules.

require 'json'
require 'openssl'
require 'securerandom'

require_relative 'base_feature'
require_relative '../utility/media'
require_relative '../utility/struct/voxgig_struct'
require_relative '../utility/transfer'
require_relative '../utility/origin'

class ProjectNameCacheFeature < ProjectNameBaseFeature
  SAFE_METHODS = ["GET", "HEAD"].freeze
  UNSTORED = ["no-store", "private", "no-cache"].freeze
  MAX_AGE = /\Amax-age\s*=\s*"?(\d+)"?\z/

  def initialize
    super
    @version = "0.0.1"
    @name = "cache"
    # Inactive until init (feature_init only fires init when active).
    @active = false
    @client = nil
    @options = {}
    # The store, the total of its entries' sizes and the client's @_cache
    # record change under the lock.
    @lock = Mutex.new
    @store = {}
    @size = 0
  end

  def init(ctx, options)
    @client = ctx.client
    @options = options.is_a?(Hash) ? options : {}
    @active = @options["active"] == true

    return unless @active

    @store = {}
    @size = 0
    @secret = SecureRandom.random_bytes(32)

    feature = self
    utility = ctx.utility
    inner = utility.fetcher

    utility.fetcher = ->(fctx, fullurl, fetchdef) {
      next inner.call(fctx, fullurl, fetchdef) unless ProjectNameUtilities.bare_of(fctx, fullurl, fetchdef).nil?
      feature.through(fctx, fullurl, fetchdef, inner)
    }
  end

  def through(ctx, url, fetchdef, inner)
    method = ((fetchdef.is_a?(Hash) && fetchdef["method"]) || "GET").to_s.upcase
    methods = @options["methods"] || ["GET"]

    unless methods.include?(method)
      return inner.call(ctx, url, fetchdef) if SAFE_METHODS.include?(method)
      begin
        return inner.call(ctx, url, fetchdef)
      ensure
        _invalidate(url)
      end
    end

    # A link to a file is good for a while, and may be good once: a stored one
    # would answer the call that asks for a fresh one.
    if ctx.point.is_a?(Hash) && !ctx.point["links"].nil?
      _track("bypass")
      return inner.call(ctx, url, fetchdef)
    end

    headers = fetchdef.is_a?(Hash) ? fetchdef["headers"] : nil
    key = "#{method} #{url} #{_digest(ctx, headers)}"
    now = _now
    hit = @lock.synchronize do
      found = @store[key]
      _drop(key) if !found.nil? && found["expiry"] <= now
      @store[key]
    end

    unless hit.nil?
      _track("hit")
      return _replay(hit["snapshot"], _body(hit["snapshot"])), nil
    end

    res, err = inner.call(ctx, url, fetchdef)

    ttl = 0
    if err.nil? && _cacheable(res)
      ttl = self.class.lifetime(res["headers"], @options["ttl"].nil? ? 5000 : @options["ttl"])
    end

    if ttl > 0
      given = nil
      json = res["json"]
      told = json.is_a?(ProjectNameUtilities::TextJson) && json.reads?(res["body"])
      if json.is_a?(Proc) && ProjectNameUtilities.body?(res)
        begin
          given = json.call
        rescue StandardError => failed
          # Not stored: the operation meets the failure.
          _track("bypass")
          return res.merge("json" => -> { raise failed }), nil
        end
      else
        ProjectNameUtilities.cancel_body(res)
      end
      snapshot, data = _snapshot(res, given, told)
      size = self.class.size(snapshot)
      if size > _size_max
        _track("bypass")
      else
        entry = { "expiry" => now + ttl, "scope" => self.class.scope(url), "size" => size, "snapshot" => snapshot }
        @lock.synchronize { _put(key, entry) }
        _track("miss")
      end
      return _replay(snapshot, data), nil
    end

    _track("bypass")
    return res, err
  end

  # A header that a feature writes anew for each call is no part of the request.
  def _digest(ctx, headers)
    percall = ctx.out["percall"] || []
    pairs = []
    if headers.is_a?(Hash)
      headers.each do |k, v|
        pairs << [k.to_s.downcase, ProjectNameUtilities.header_text(k, v)] unless v.nil? || percall.include?(k)
      end
    end
    text = pairs.sort.map { |k, v| "#{k}:#{v}\n" }.join
    OpenSSL::HMAC.hexdigest("SHA256", @secret, text)
  end

  def _invalidate(url)
    path = self.class.scope(url)
    collection = self.class.parent(path)
    @lock.synchronize do
      stale = @store.select { |_k, e| self.class.under(e["scope"], path) || e["scope"] == collection }
      stale.each_key { |key| _drop(key) }
    end
  end

  # The configured ttl capped by the response's Cache-Control; zero when the
  # response may not be stored.
  def self.lifetime(headers, ttl)
    control = ""
    (headers.is_a?(Hash) ? headers : {}).each { |k, v| control = v.to_s if k.to_s.downcase == "cache-control" }
    life = ttl
    control.downcase.split(",").each do |part|
      directive = part.strip
      return 0 if UNSTORED.include?(directive)
      age = MAX_AGE.match(directive)
      life = [life, age[1].to_i * 1000].min unless age.nil?
    end
    life
  end

  def self.scope(url)
    url.to_s.split(/[?#]/, 2).first.to_s.sub(%r{/+\z}, "")
  end

  def self.parent(scope)
    scheme = scope.index("://")
    root = scheme.nil? ? 0 : scope.index("/", scheme + 3)
    return scope if root.nil?
    cut = scope.rindex("/") || 0
    scope[0, [cut, root].max]
  end

  def self.under(scope, prefix)
    scope == prefix || scope.start_with?(prefix + "/")
  end

  # Marshal writes each value with its kind and a hash in its own order, so
  # equal bytes are equal bodies. What it cannot write, a proc, is different.
  def self.same(a, b)
    Marshal.dump(a) == Marshal.dump(b)
  rescue StandardError
    false
  end

  # Only hashes, arrays and strings are copied: any other object is handed on
  # as it is.
  def self.copy(val)
    if val.instance_of?(Hash)
      val.dup.transform_values! { |v| copy(v) }
    elsif val.instance_of?(Array)
      val.map { |v| copy(v) }
    else
      val.is_a?(String) ? val.dup : val
    end
  end

  def self.size(snapshot)
    size = snapshot["text"].to_s.bytesize
    size += ProjectNameStruct.jsonify(snapshot["data"], { "indent" => 0 }).bytesize if snapshot["valued"]
    size
  end

  # A body the transport could not read as JSON passes through, for the operation to report.
  # A body that declares another type than JSON, or is too long, passes by unread.
  # An answer that says when to ask again is none for the request that does.
  def _cacheable(res)
    return false unless res.is_a?(Hash)
    return false if true == res["unreadable"]
    status = res["status"]
    return false unless status.is_a?(Numeric) && status >= 200 && status < 300
    return false if status == 202 && !ProjectNameUtilities.header_value(res["headers"], "retry-after").empty?
    return false if res["body"].is_a?(String) && res["body"].bytesize > _size_max
    _json(res)
  end

  def _json(res)
    type = ProjectNameUtilities.header_value(res["headers"], "content-type")
    type.empty? || ProjectNameUtilities.json_media?(type)
  end

  # What the store keeps of a response, and the body of this answer. It keeps
  # the text where reading it gives what the answer's json gave, else a copy of
  # those values.
  def _snapshot(res, given, told)
    snapshot = {
      "status" => res["status"],
      "statusText" => res["statusText"],
      "headers" => res["headers"].is_a?(Hash) ? res["headers"].dup : {},
      "text" => res["body"].is_a?(String) ? res["body"].dup : nil,
      "url" => res["url"],
      "empty" => !ProjectNameUtilities.body?(res),
      "valued" => false,
      "data" => nil,
    }
    unless snapshot["text"].nil?
      data = told ? given : _body(snapshot)
      return snapshot, data if told || self.class.same(data, given)
    end
    snapshot["valued"] = true
    snapshot["data"] = self.class.copy(given)
    return snapshot, _body(snapshot)
  end

  # A body of one answer's own.
  def _body(snapshot)
    return self.class.copy(snapshot["data"]) if snapshot["valued"]
    JSON.parse(ProjectNameUtilities.json_text(snapshot["text"]))
  rescue StandardError
    nil
  end

  # The text the transport read, or chunks when it read none: a replay offers
  # no text the original did not.
  def _replay(snapshot, data)
    {
      "status" => snapshot["status"],
      "statusText" => snapshot["statusText"],
      "body" => snapshot["empty"] ? nil : snapshot["text"]&.dup || ["not-used"],
      "json" => -> { data },
      "headers" => snapshot["headers"].dup,
    }.tap do |res|
      # Where the answer came from, which the cost feature checks before it reads a price.
      res["url"] = snapshot["url"] if snapshot["url"].is_a?(String)
    end
  end

  # _put and _drop run under the lock.
  def _put(key, entry)
    _drop(key)
    max = @options["max"].nil? ? 256 : @options["max"]
    # Ruby hashes preserve insertion order, so the first key is the oldest.
    while !@store.empty? && (@store.size >= max || @size + entry["size"] > _size_max)
      _drop(@store.first[0])
    end
    @store[key] = entry
    @size += entry["size"]
  end

  def _drop(key)
    entry = @store.delete(key)
    @size -= entry["size"] unless entry.nil?
  end

  # No text where the store may hold no entry.
  def _size_max
    return -1 if !@options["max"].nil? && @options["max"] < 1
    size = @options["size"]
    max = size["max"] if size.is_a?(Hash)
    max.nil? ? 33554432 : max
  end

  def _now
    now = @options["now"]
    return now.call if now.is_a?(Proc)
    (Time.now.to_f * 1000).to_i
  end

  def _track(kind)
    @lock.synchronize do
      track = @client.instance_variable_get(:@_cache)
      if track.nil?
        track = { "hit" => 0, "miss" => 0, "bypass" => 0 }
        @client.instance_variable_set(:@_cache, track)
      end
      track[kind] += 1
    end
  end
end

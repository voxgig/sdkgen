# ProjectName SDK utility: fetcher
require_relative 'struct/voxgig_struct'
require 'net/http'
require 'openssl'
require 'uri'
require 'json'
require 'zlib'
require 'timeout'
require_relative 'transfer_utility'

# A response body as it arrives: each chunk read from the connection when the
# caller takes it, so nothing is held but the chunk in hand.
class ProjectNameResponseStream
  class Cancelled < StandardError; end

  def initialize(fiber, idle = 0)
    @fiber = fiber
    @idle = idle
    @done = false
  end

  # Once a limit has expired the stream refuses to read again.
  def each
    until @done
      kind, chunk = @fiber.resume(:next)
      if kind == :chunk
        yield chunk.b
      else
        @done = true
      end
    end
  rescue Net::ReadTimeout
    @done = true
    raise ProjectNameUtilities.timeout_error("idle", @idle)
  rescue StandardError
    @done = true
    raise
  end

  # Releases the connection without reading the rest.
  def close
    return if @done
    @done = true
    @fiber.resume(:cancel) if @fiber.alive?
  rescue StandardError
    nil
  end

  def to_h
    { "binary$" => "stream" }
  end

  def inspect
    "ResponseStream"
  end
end

module ProjectNameUtilities
  # Started Net::HTTP connections keyed by scheme, host, port and proxy,
  # checked out for one request and returned. A Net::HTTP serves one
  # request at a time, so the pool holds idle ones rather than sharing one.
  HTTP_POOL = Hash.new { |h, k| h[k] = [] }
  HTTP_POOL_LOCK = Mutex.new
  HTTP_POOL_IDLE_MAX = 4

  def self.http_checkout(key, uri, proxy, trust = nil)
    http = HTTP_POOL_LOCK.synchronize { HTTP_POOL[key].pop }
    return http if http && http.started?

    if proxy
      purl = URI.parse(proxy)
      http = Net::HTTP.new(uri.host, uri.port, purl.host, purl.port, purl.user, purl.password)
    else
      http = Net::HTTP.new(uri.host, uri.port)
    end
    http.use_ssl = (uri.scheme == "https")
    apply_trust(http, uri.host, trust) if http.use_ssl? && trust
    http.start
  end

  # The tls option: a SHA-256 pin, bare or colon-paired, and a PEM trusted as
  # the authority. Empty is unset; nil for neither.
  def self.tls_trust(ctx)
    options = ctx.client.options_map
    fingerprint = ProjectNameStruct.getpath(options, "tls.fingerprint")
    ca = ProjectNameStruct.getpath(options, "tls.ca")
    fingerprint = fingerprint.is_a?(String) ? fingerprint.strip : ""
    ca = ca.is_a?(String) ? ca.strip : ""
    return nil, nil if fingerprint.empty? && ca.empty?
    pin = fingerprint.downcase.delete_prefix("sha256:").delete(":")
    if !fingerprint.empty? && pin !~ /\A[0-9a-f]{64}\z/
      return nil, "tls.fingerprint is not a SHA-256 fingerprint of 64 hex digits"
    end
    [[fingerprint.empty? ? nil : pin, ca], nil]
  end

  # Verification is replaced, never dropped: under a pin the certificate
  # presented must be the pinned one, which stands in for the trust store,
  # and its dates and name are still checked; a ca is the only authority.
  CHAIN_UNTRUSTED = [2, 18, 19, 20, 21, 27].freeze

  def self.apply_trust(http, host, trust)
    pin, ca = trust
    http.verify_mode = OpenSSL::SSL::VERIFY_PEER
    store = OpenSSL::X509::Store.new
    unless ca.empty?
      ca.scan(/-----BEGIN CERTIFICATE-----.+?-----END CERTIFICATE-----/m) do |pem|
        store.add_cert(OpenSSL::X509::Certificate.new(pem))
      end
    end
    http.cert_store = store
    return if pin.nil?
    http.verify_callback = lambda do |ok, sctx|
      return ok || (ca.empty? && CHAIN_UNTRUSTED.include?(sctx.error)) if sctx.error_depth > 0
      cert = sctx.current_cert
      chained = ok || (ca.empty? && CHAIN_UNTRUSTED.include?(sctx.error))
      chained && OpenSSL::Digest::SHA256.hexdigest(cert.to_der) == pin &&
        OpenSSL::SSL.verify_certificate_identity(cert, host)
    end
  end

  def self.http_checkin(key, http)
    kept = HTTP_POOL_LOCK.synchronize do
      HTTP_POOL[key].size < HTTP_POOL_IDLE_MAX && HTTP_POOL[key].push(http)
    end
    http.finish unless kept
  rescue IOError
    nil
  end

  def self.http_discard(http)
    http.finish if http.started?
  rescue IOError
    nil
  end

  # A compressed body, decoded here rather than by Net::HTTP: its inflater
  # stops at the end of the first gzip member and silently drops the rest of a
  # body sent as several, and it cannot read a raw deflate stream either.
  def self.decode_body(body, encoding)
    return body if body.nil? || body.empty?
    case encoding
    when "gzip", "x-gzip"
      out = "".b
      rest = body.b
      while rest.bytesize > 2 && rest.start_with?("\x1f\x8b".b)
        inflate = Zlib::Inflate.new(32 + Zlib::MAX_WBITS)
        begin
          out << inflate.inflate(rest)
          used = inflate.total_in
        ensure
          inflate.close
        end
        break if used <= 0
        rest = rest.byteslice(used..)
      end
      out
    when "deflate"
      begin
        Zlib::Inflate.inflate(body)
      rescue Zlib::DataError
        inflate = Zlib::Inflate.new(-Zlib::MAX_WBITS)
        begin
          inflate.inflate(body)
        ensure
          inflate.close
        end
      end
    else
      body
    end
  end

  GETONLY_ENV = "VOXGIG_GETONLY_GUARD"

  # A GET-only live run refuses any other method before it is sent. The error
  # names the path alone: the query can carry a credential.
  def self.getonly_refusal(ctx, fullurl, method)
    method = method.to_s.upcase
    method = "GET" if method.empty?
    return nil if ENV[GETONLY_ENV] != "TRUE" || method == "GET"
    rest = fullurl.to_s
    rest = rest.split("://", 2)[1].sub(%r{\A[^/?#]*}, "") if rest.include?("://")
    path = rest[/\A[^?#]*/]
    path = "/" if path.empty?
    ctx.make_error("fetch_getonly_block", "[GET-ONLY GUARD] blocked #{method} #{path}")
  end

  REDIRECT_STATUS = [301, 302, 303, 307, 308].freeze
  REDIRECT_MAX = 5
  CREDENTIAL_HEADERS = %w[authorization cookie proxy-authorization].freeze

  def self.redirect_origin(url)
    uri = URI.parse(url)
    [uri.scheme, uri.host, uri.port]
  end

  # What another origin is not sent: the names every client drops, and
  # whatever the SDK holds as a secret, by its name or by its value.
  def self.credential?(ctx, name, value)
    return true if CREDENTIAL_HEADERS.include?(name.to_s.downcase)
    secret = ctx.utility.respond_to?(:clean_secret) ? ctx.utility.clean_secret : nil
    secret.respond_to?(:call) && secret.call(ctx, name, value) == true
  end

  # Net::HTTP never follows a redirect. A GET or HEAD follows one, unless the
  # fetch definition says "manual", each hop passing the GET-only guard first;
  # past REDIRECT_MAX hops, or where a body would go to another origin, the
  # 3xx is the answer. Another origin is not sent the request's credentials.
  # A file transfer (rule: the fetch definition carries its record) decides
  # each hop for itself, whatever its method: another origin, a scheme, a
  # body that cannot be sent again. Any other request keeps the rule above.
  def self.follow_redirects(ctx, fullurl, fetchdef, limits = nil)
    trust, untrusted = tls_trust(ctx)
    return nil, untrusted if untrusted
    method = fetchdef["method"].to_s.upcase
    transfer = fetchdef["transfer"]
    follow = (!transfer.nil? || ["", "GET", "HEAD"].include?(method)) && fetchdef["redirect"] != "manual"
    url = fullurl
    hops = 0
    loop do
      refused = getonly_refusal(ctx, url, fetchdef["method"])
      return nil, refused if refused
      res, err = DefaultHttpFetch.call(url, fetchdef, trust, limits)
      location = res.is_a?(Hash) && res["headers"].is_a?(Hash) ? res["headers"]["location"] : nil
      return res, err unless follow && location.is_a?(String) && hops < REDIRECT_MAX &&
        REDIRECT_STATUS.include?(res["status"])
      nxt = begin
        URI.join(url, location.strip).tap { |u| u.fragment = nil }.to_s
      rescue URI::Error
        nil
      end
      return res, err if nxt.nil?
      cross = redirect_origin(nxt) != redirect_origin(url)
      unless transfer.nil?
        to = URI.parse(nxt)
        register_capability(ctx, to) if cross
        toget = res["status"] == 303 ? !["GET", "HEAD"].include?(method) :
          method == "POST" && ![307, 308].include?(res["status"])
        resent = toget || fetchdef["body"].nil? ? { "body" => nil, "spent" => false } : resend_body(fetchdef)
        why = hop_refusal(ctx, transfer, fetchdef, URI.parse(url), to) ||
          (resent["spent"] ? "its body, a stream, cannot be sent again" : nil)
        return nil, redirect_refused(ctx, res["status"], why) unless why.nil?
        fetchdef = fetchdef.merge("body" => resent["body"])
        if toget
          fetchdef = fetchdef.merge("method" => "GET")
          method = "GET"
        end
      end
      if cross
        return res, err if transfer.nil? && !fetchdef["body"].nil?
        headers = (fetchdef["headers"] || {}).reject { |k, v| credential?(ctx, k, v) }
        fetchdef = fetchdef.merge("headers" => headers)
      end
      url = nxt
      hops += 1
    end
  end

  # A download of a binary transfer is answered as a stream: its headers
  # first, its body read as the caller takes it.
  def self.streamed_read?(fetchdef)
    transfer = fetchdef["transfer"]
    transfer.is_a?(Hash) && transfer["direction"] == "read"
  end

  def self.response_headers(resp)
    out = {}
    resp.each_header { |k, v| out[k.downcase] = v }
    out
  end

  # Net::HTTP reads a body only inside the block a request is given, so the
  # request runs in a Fiber that hands out its headers, then one chunk per
  # resume. A connection of its own is closed when the body ends or is
  # cancelled. A redirect or an error status is read whole, as before.
  def self.stream_fetch(uri, proxy, request, limits = nil, streamed = true, trust = nil)
    connect = limits.nil? ? 0 : limits["connect"]
    idle = limits.nil? ? 0 : limits["idle"]
    seconds = ->(ms) { ms.to_f > 0 ? ms.to_f / 1000.0 : nil }
    sent = !request.body_stream.nil? || !request.body.nil?
    headed = false
    http = if proxy
             purl = URI.parse(proxy)
             Net::HTTP.new(uri.host, uri.port, purl.host, purl.port, purl.user, purl.password)
           else
             Net::HTTP.new(uri.host, uri.port)
           end
    http.use_ssl = (uri.scheme == "https")
    apply_trust(http, uri.host, trust) if http.use_ssl? && trust
    # The connect limit runs from the start to the first byte moved: the TCP
    # connect, then the answer's headers, or the first byte of a body sent.
    # Net::HTTP sees each phase, so the limits are its own timeouts.
    http.open_timeout = seconds.call(connect)
    http.write_timeout = seconds.call(idle)
    http.read_timeout = seconds.call(sent ? idle : connect)
    # A transfer is never sent again by Net::HTTP itself: retry and its
    # reopen own that.
    http.max_retries = 0
    fiber = Fiber.new do
      begin
        begin
          http.start
        rescue Net::OpenTimeout
          raise timeout_error("connect", connect)
        end
        http.request(request) do |res|
          res.decode_content = false
          http.read_timeout = seconds.call(idle)
          headed = true
          raise ProjectNameResponseStream::Cancelled if Fiber.yield([:head, res]) == :cancel
          res.read_body do |chunk|
            raise ProjectNameResponseStream::Cancelled if Fiber.yield([:chunk, chunk]) == :cancel
          end
        end
        [:end]
      rescue ProjectNameResponseStream::Cancelled
        [:end]
      rescue Net::WriteTimeout
        raise timeout_error("idle", idle)
      rescue Net::ReadTimeout
        moved = sent || headed
        raise timeout_error(moved ? "idle" : "connect", moved ? idle : connect)
      ensure
        ProjectNameUtilities.http_discard(http)
      end
    end

    kind, resp = fiber.resume
    raise IOError, "no response" unless kind == :head
    stream = ProjectNameResponseStream.new(fiber, idle)
    headers = response_headers(resp)
    status = resp.code.to_i
    unless streamed && (200..299).cover?(status)
      body = +""
      stream.each { |chunk| body << chunk }
      body = decode_body(body.b, headers["content-encoding"].to_s.strip.downcase)
      unreadable = false
      json_body = begin
        body.strip.empty? ? nil : JSON.parse(body)
      rescue JSON::ParserError
        unreadable = true
        nil
      end
      headers.delete("content-encoding")
      return {
        "status" => status, "statusText" => resp.message, "headers" => headers,
        "json" => -> { json_body }, "body" => body, "unreadable" => unreadable,
      }, nil
    end

    return {
      "status" => status,
      "statusText" => resp.message,
      "headers" => headers,
      "json" => -> { nil },
      "stream" => stream,
    }, nil
  end

  # A supplied fetch is timed from outside: connect until it answers, idle
  # between the chunks of the response stream it returns. Ruby cannot see
  # inside it, so the limits are Timeout's, which interrupts the call.
  def self.timed_system_fetch(fetch, fullurl, fetchdef, limits)
    connect = limits["connect"].to_f
    idle = limits["idle"].to_f
    res, err = begin
      connect > 0 ? Timeout.timeout(connect / 1000.0) { fetch.call(fullurl, fetchdef) } :
        fetch.call(fullurl, fetchdef)
    rescue Timeout::Error
      return nil, timeout_error("connect", connect)
    end
    return res, err unless res.is_a?(Hash) && idle > 0
    stream = res["stream"]
    return res, err if stream.nil? || stream.is_a?(String) || !stream.respond_to?(:each)
    source = stream.is_a?(Enumerator) ? stream : stream.each
    timed = Enumerator.new do |out|
      loop do
        chunk = begin
          Timeout.timeout(idle / 1000.0) { source.next }
        rescue StopIteration
          break
        rescue Timeout::Error
          raise timeout_error("idle", idle)
        end
        out << chunk
      end
    end
    [res.merge("stream" => timed), err]
  end

  DefaultHttpFetch = ->(fullurl, fetchdef, trust = nil, limits = nil) {
    method_str = fetchdef["method"] || "GET"
    body_str = fetchdef["body"]
    headers = fetchdef["headers"] || {}

    begin
      uri = URI.parse(fullurl)
      proxy = fetchdef["proxy"]
      proxy = nil unless proxy.is_a?(String) && !proxy.empty?
      key = [uri.scheme, uri.host, uri.port, proxy, trust]

      klass = case method_str.upcase
              when "POST" then Net::HTTP::Post
              when "PUT" then Net::HTTP::Put
              when "DELETE" then Net::HTTP::Delete
              when "PATCH" then Net::HTTP::Patch
              else Net::HTTP::Get
              end

      request = klass.new(uri)
      has_ua = false
      headers.each do |k, v|
        next unless v.is_a?(String)
        has_ua = true if k.to_s.downcase == 'user-agent'
        request[k] = v.to_s
      end
      # Default User-Agent — Net::HTTP sets "Ruby" which some CDNs block.
      # Use the project's agent (main.kit.http.useragent, browser-shaped by
      # default) unless the caller already set one, and record it with the
      # headers the request sent.
      unless has_ua
        request['User-Agent'] = 'PROJECTUSERAGENT'
        fetchdef["headers"]['user-agent'] = request['User-Agent'] if fetchdef["headers"].is_a?(Hash)
      end
      if body_str.is_a?(String)
        request.body = body_str
      elsif body_str.respond_to?(:read)
        # Read as it is sent: a declared length, else chunked.
        request.body_stream = body_str
        if request['Content-Length'].nil? && body_str.respond_to?(:size) && body_str.size
          request['Content-Length'] = body_str.size.to_s
        elsif request['Content-Length'].nil?
          request['Transfer-Encoding'] = 'chunked'
        end
      end

      # A file transfer runs on a connection of its own, under its limits.
      unless fetchdef["transfer"].nil?
        return ProjectNameUtilities.stream_fetch(uri, proxy, request, limits,
          ProjectNameUtilities.streamed_read?(fetchdef), trust)
      end

      http = ProjectNameUtilities.http_checkout(key, uri, proxy, trust)
      # A bound in milliseconds, for a caller beneath the timeout feature;
      # a pooled connection goes back with Net::HTTP's own.
      bound = fetchdef["timeout"]
      bound = bound.is_a?(Numeric) && bound > 0 ? bound / 1000.0 : 60
      http.read_timeout = bound
      http.write_timeout = bound
      begin
        # Net::HTTP retries idempotent requests; an EOF can follow a committed POST.
        resp = http.request(request) do |r|
          r.decode_content = false
          r.read_body
        end
      rescue StandardError
        ProjectNameUtilities.http_discard(http)
        raise
      end
      ProjectNameUtilities.http_checkin(key, http)

      resp_headers = {}
      resp.each_header { |k, v| resp_headers[k.downcase] = v }

      body = resp.body
      encoding = resp_headers["content-encoding"].to_s.strip.downcase
      if resp_headers["content-range"].nil? && %w[gzip x-gzip deflate identity none].include?(encoding)
        body = ProjectNameUtilities.decode_body(body, encoding)
        resp_headers.delete("content-encoding")
        resp_headers["content-length"] = body.bytesize.to_s if resp_headers.key?("content-length") && body
      end

      json_body = nil
      unreadable = false
      begin
        json_body = JSON.parse(body) if body && !body.strip.empty?
      rescue JSON::ParserError
        unreadable = true
      end

      return {
        "status" => resp.code.to_i,
        "statusText" => resp.message,
        "headers" => resp_headers,
        "json" => -> { json_body },
        "body" => body,
        "unreadable" => unreadable,
      }, nil
    rescue ProjectNameError => e
      return nil, e
    rescue StandardError => e
      # A request that got no answer (DNS, TCP, TLS, a timeout) fails the operation.
      return nil, "#{e.class}: #{e.message}"
    end
  }

  Fetcher = ->(ctx, fullurl, fetchdef) {
    if ctx.client.mode != "live"
      return nil, ctx.make_error("fetch_mode_block",
        "Request blocked by mode: \"#{ctx.client.mode}\" (URL was: \"#{fullurl}\")")
    end

    options = ctx.client.options_map
    if ProjectNameStruct.getpath(options, "feature.test.active") == true
      return nil, ctx.make_error("fetch_test_block",
        "Request blocked as test feature is active (URL was: \"#{fullurl}\")")
    end

    sys_fetch = ProjectNameStruct.getpath(options, "system.fetch")
    transfer = ProjectNameUtilities.transfer_of(ctx, fetchdef)
    limits = transfer.nil? ? nil : ProjectNameUtilities.transfer_limits(ctx)

    return ProjectNameUtilities.follow_redirects(ctx, fullurl, fetchdef, limits) if sys_fetch.nil?
    if sys_fetch.is_a?(Proc)
      return sys_fetch.call(fullurl, fetchdef) if limits.nil?
      return ProjectNameUtilities.timed_system_fetch(sys_fetch, fullurl, fetchdef, limits)
    end

    return nil, ctx.make_error("fetch_invalid", "system.fetch is not a valid function")
  }
end

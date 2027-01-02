# ProjectName SDK utility: fetcher
require_relative 'struct/voxgig_struct'
require 'delegate'
require 'net/http'
require 'openssl'
require 'uri'
require 'json'
require 'zlib'
require 'timeout'
require_relative 'transfer'
require_relative 'option'
require_relative 'origin'

# A server may answer an upload, and close, before it has read all of it. What it said is
# the call's answer then; where it said nothing, the failure of the sending stands.
# Net::HTTP goes on to the answer after an EPIPE alone, which a source may raise as well.
module ProjectNameEarlyAnswer
  # A connection as a request is written to it, which tells its own failure from a source's.
  class Wire < SimpleDelegator
    # @return [StandardError, nil]
    attr_reader :broke

    # @return [Integer]
    def write(*args)
      __getobj__.write(*args)
    rescue SystemCallError, OpenSSL::SSL::SSLError => e
      @broke = e
      raise
    end
  end

  # What ended the sending of the request before its end, if anything did.
  # @return [StandardError, nil]
  attr_reader :broke

  # @param sock [Net::BufferedIO]
  # @return [void]
  def exec(sock, *rest)
    @broke = nil
    wire = Wire.new(sock)
    super(wire, *rest)
  rescue SystemCallError, OpenSSL::SSL::SSLError => e
    @broke = e
    raise e.equal?(wire.broke) ? Errno::EPIPE : IOError, e.message
  end
end

# A response body as it arrives: each chunk read from the connection when the
# caller takes it, so nothing is held but the chunk in hand.
class ProjectNameResponseStream
  class Cancelled < StandardError; end

  # @param fiber [Fiber]
  # @param idle [Integer]
  # @return [void]
  def initialize(fiber, idle = 0)
    @fiber = fiber
    @idle = idle
    @done = false
  end

  # Once a limit has expired the stream refuses to read again.
  # @yieldparam chunk [String]
  # @return [void]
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
  # @return [void]
  def close
    return if @done
    @done = true
    @fiber.resume(:cancel) if @fiber.alive?
  rescue StandardError
    nil
  end

  # @return [Hash]
  def to_h
    { "binary$" => "stream" }
  end

  # @return [String]
  def inspect
    "ResponseStream"
  end
end

# Ends a supplied fetch in which nothing moves for a limit, from beside it as Timeout
# does, since Ruby cannot see inside it: connect until the request's body is first read,
# then idle until the next read and until the answer. Of a body held in memory no move is
# seen: each piece of it has the idle limit, and the connection its own before them.
class ProjectNameFetchWatch
  PIECE = 65_536

  # No StandardError, which the fetch could rescue.
  class Lapse < Exception; end

  # A request's body, each read of which is a move.
  class Body < SimpleDelegator
    def initialize(body, watch)
      super(body)
      @watch = watch
    end

    def read(*args)
      __getobj__.read(*args).tap { @watch.arm("idle") }
    end

    def readpartial(*args)
      __getobj__.readpartial(*args).tap { @watch.arm("idle") }
    end
  end

  # @param limits [Hash] "connect" and "idle", in milliseconds
  # @return [void]
  def initialize(limits)
    @limits = limits
    @lock = Mutex.new
    @woken = ConditionVariable.new
    @lapse = Lapse.new
    @done = false
  end

  # @param kind [String] the limit that holds from now on
  # @param times [Integer] how often it may pass, after `more` milliseconds
  # @return [void]
  def arm(kind, times = 1, more = 0)
    ms = @limits[kind].to_f
    @lock.synchronize do
      @kind = kind
      @due = ms > 0 ? now + (ms * times + more) / 1000.0 : nil
      @woken.signal
    end
  end

  # @param body [Object] the body of the request that the fetch sends
  # @return [Array(Hash, nil), Array(nil, Object)]
  def run(body = nil, &fetch)
    pieces = body.is_a?(String) ? (body.bytesize / PIECE.to_f).ceil : 0
    pieces > 0 ? arm("idle", pieces, @limits["connect"].to_f) : arm("connect")
    fetching = Thread.current
    Thread.new { wait(fetching) }
    begin
      fetch.call
    ensure
      @lock.synchronize do
        @done = true
        @woken.signal
      end
    end
  rescue Lapse => e
    raise unless e.equal?(@lapse)
    [nil, ProjectNameUtilities.timeout_error(@kind, @limits[@kind])]
  end

  private

  def now
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end

  def wait(fetching)
    @lock.synchronize do
      until @done
        left = @due.nil? ? nil : @due - now
        if !left.nil? && left <= 0
          @done = true
          fetching.raise(@lapse)
        else
          @woken.wait(@lock, left)
        end
      end
    end
  end
end

module ProjectNameUtilities
  # Started Net::HTTP connections keyed by scheme, host, port and proxy,
  # checked out for one request and returned. A Net::HTTP serves one
  # request at a time, so the pool holds idle ones rather than sharing one.
  HTTP_POOL = Hash.new { |h, k| h[k] = [] }
  HTTP_POOL_LOCK = Mutex.new
  HTTP_POOL_IDLE_MAX = 4

  # @param key [Array]
  # @param uri [URI::Generic]
  # @param proxy [String, nil]
  # @param trust [Array, nil]
  # @return [Net::HTTP]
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
  # @param ctx [ProjectNameContext]
  # @return [Array(Array, nil), Array(nil, String)]
  def self.tls_trust(ctx)
    fingerprint = ProjectNameUtilities.option(ctx, OPTION["tls.fingerprint"])
    ca = ProjectNameUtilities.option(ctx, OPTION["tls.ca"])
    fingerprint = fingerprint.is_a?(String) ? fingerprint.strip : ""
    ca = ca.is_a?(String) ? ca.strip : ""
    return nil, nil if fingerprint.empty? && ca.empty?
    pin = fingerprint.downcase.delete_prefix("sha256:").delete(":")
    if !fingerprint.empty? && pin !~ /\A[0-9a-f]{64}\z/
      return nil, "#{OPTION["tls.fingerprint"]["path"]} is not a SHA-256 fingerprint of 64 hex digits"
    end
    [[fingerprint.empty? ? nil : pin, ca], nil]
  end

  # Verification is replaced, never dropped: under a pin the certificate
  # presented must be the pinned one, which stands in for the trust store,
  # and its dates and name are still checked; a ca is the only authority.
  CHAIN_UNTRUSTED = [2, 18, 19, 20, 21, 27].freeze

  # @param http [Net::HTTP]
  # @param host [String]
  # @param trust [Array, nil]
  # @return [void]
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

  # @param key [Array]
  # @param http [Net::HTTP]
  # @return [void]
  def self.http_checkin(key, http)
    kept = HTTP_POOL_LOCK.synchronize do
      HTTP_POOL[key].size < HTTP_POOL_IDLE_MAX && HTTP_POOL[key].push(http)
    end
    http.finish unless kept
  rescue IOError
    nil
  end

  # @param http [Net::HTTP]
  # @return [void]
  def self.http_discard(http)
    http.finish if http.started?
  rescue IOError
    nil
  end

  # A compressed body, decoded here rather than by Net::HTTP: its inflater
  # stops at the end of the first gzip member and silently drops the rest of a
  # body sent as several, and it cannot read a raw deflate stream either.
  # @param body [String, nil]
  # @param encoding [String, nil]
  # @param whole [Boolean] whether the body is all that was sent
  # @return [String, nil]
  def self.decode_body(body, encoding, whole = true)
    return body if body.nil? || body.empty? || !Decoder::CODINGS.include?(encoding)
    out = "".b
    decoder = Decoder.new(encoding)
    begin
      decoder.feed(body.b) { |piece| out << piece }
      raise EOFError, decoder.short if whole && decoder.short
    ensure
      decoder.close
    end
    out
  end

  # Decodes a body as it arrives: each member of a gzip one in turn, and a
  # deflate stream with a zlib header or without.
  class Decoder
    CODINGS = %w[gzip x-gzip deflate].freeze

    # @param encoding [String]
    # @return [void]
    def initialize(encoding)
      @encoding = encoding
      @held = "".b
      @inflate = nil
      @begun = false
      @ended = false
    end

    # @param chunk [String]
    # @yieldparam piece [String]
    # @return [void]
    def feed(chunk, &take)
      return if @ended
      return take.call(chunk) unless CODINGS.include?(@encoding)
      @held << chunk
      until @held.empty?
        @inflate ||= start or return
        data, @held = @held, "".b
        before = @inflate.total_in
        @inflate.inflate(data, &take)
        return take.call(@inflate.flush_next_out) unless @inflate.finished?
        @held = data.byteslice((@inflate.total_in - before)..)
        close
      end
    end

    # What is wrong with a body that ends here, which zlib does not say.
    # @return [String, nil]
    def short
      "response body ended inside its #{@encoding} data" unless @ended ||
        @inflate.nil? && (@begun || @held.empty?)
    end

    # @return [void]
    def close
      @inflate&.reset
      @inflate&.close
      @inflate = nil
    end

    private

    # @return [Zlib::Inflate, nil]
    def start
      return nil if @held.bytesize < 2
      gzip = @encoding != "deflate"
      @ended = @begun && !(gzip && @held.start_with?("\x1f\x8b".b))
      return nil if @ended
      @begun = true
      return Zlib::Inflate.new(32 + Zlib::MAX_WBITS) if gzip
      # Deflate is zlib-wrapped, or raw as some servers send it.
      head = (@held.getbyte(0) << 8) | @held.getbyte(1)
      Zlib::Inflate.new((head & 0x0f00) == 0x0800 && (head % 31).zero? ? Zlib::MAX_WBITS : -Zlib::MAX_WBITS)
    end
  end

  # Net::HTTP takes a body that stops before its stated length for whole.
  # @param resp [Net::HTTPResponse]
  # @param size [Integer]
  # @return [String, nil]
  def self.short_of_length(resp, size)
    missing = resp.chunked? ? 0 : resp.content_length.to_i - size
    "response body ended #{missing} bytes before its declared length" if missing > 0
  end

  # The start of a body, decoded as it arrives, `most` bytes of it at the most,
  # and what is wrong with its end.
  # @param resp [Net::HTTPResponse]
  # @param most [Integer]
  # @return [Array(String, String), Array(String, nil)]
  def self.body_start(resp, most)
    out = "".b
    return out, nil if most.zero?
    size = 0
    decoder = Decoder.new(resp["content-range"].nil? ? resp["content-encoding"].to_s.strip.downcase : "")
    begin
      resp.read_body do |chunk|
        size += chunk.bytesize
        decoder.feed(chunk) do |piece|
          out << piece
          return out.byteslice(0, most), nil if most <= out.bytesize
        end
      end
      return out, short_of_length(resp, size) || decoder.short
    ensure
      decoder.close
    end
  end

  GETONLY_ENV = "VOXGIG_GETONLY_GUARD"

  # A GET-only live run refuses any other method before it is sent. The error
  # names the path alone: the query can carry a credential.
  # @param ctx [ProjectNameContext]
  # @param fullurl [String]
  # @param method [String]
  # @return [ProjectNameError, nil]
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

  # What another origin is not sent: the names every client drops, and
  # whatever the SDK holds as a secret, by its name or by its value.
  # @param ctx [ProjectNameContext]
  # @param name [String]
  # @param value [Object]
  # @return [Boolean]
  def self.credential?(ctx, name, value)
    return true if CREDENTIAL_HEADERS.include?(name.to_s.downcase)
    secret = ctx.utility.respond_to?(:clean_secret) ? ctx.utility.clean_secret : nil
    secret.respond_to?(:call) && secret.call(ctx, name, value) == true
  end

  FILE_REDIRECT = [301, 302, 307, 308].freeze

  # A request whose body was built from a binary source.
  # @param ctx [ProjectNameContext]
  # @return [Boolean]
  def self.carries_file?(ctx)
    sources = ctx.respond_to?(:sources) ? ctx.sources : nil
    sources.is_a?(Hash) && !sources.empty?
  end

  # Whether a request's body is a file, its operation's or one written by a link.
  # @param ctx [ProjectNameContext]
  # @param fetchdef [Hash]
  # @return [Boolean]
  def self.sends_file?(ctx, fetchdef)
    return true if carries_file?(ctx)
    transfer = transfer_of(ctx, fetchdef)
    !fetchdef["body"].nil? && transfer.is_a?(Hash) && transfer["direction"] == "write"
  end

  # A transfer, or a request that carries a file.
  # @param ctx [ProjectNameContext]
  # @param fetchdef [Hash]
  # @return [Boolean]
  def self.governed?(ctx, fetchdef)
    !transfer_of(ctx, fetchdef).nil? || carries_file?(ctx)
  end

  # Net::HTTP never follows a redirect. A GET or HEAD follows one, unless the
  # fetch definition says "manual", each hop passing the GET-only guard first;
  # past REDIRECT_MAX hops, or where a body would go to another origin, the
  # 3xx is the answer. Another origin is not sent the request's credentials
  # unless both are the API's own.
  # A file transfer, or a request that carries a file, decides each hop for
  # itself, whatever its method and whatever fetch sends it: a supplied
  # fetch is asked not to follow, and one that followed anyway is refused.
  # @param ctx [ProjectNameContext]
  # @param fetch [#call]
  # @param fullurl [String]
  # @param fetchdef [Hash]
  # @return [Array(Hash, nil), Array(nil, Object)]
  def self.follow_redirects(ctx, fetch, fullurl, fetchdef)
    governed = governed?(ctx, fetchdef)
    client = ctx.respond_to?(:client) ? ctx.client : nil
    signer = client.nil? || bare?(fetchdef) ? nil : client.instance_variable_get(:@_signer)
    url = fullurl
    fdef = governed ? fetchdef.merge("redirect" => "manual") : fetchdef
    link = link_of(ctx, fetchdef)
    hops = 0
    left = false
    loop do
      res, err = fetch.call(url, fdef)
      return res, err unless err.nil? && res.is_a?(Hash)
      status = res["status"]

      if governed && (res["redirected"] == true ||
          (res["url"].is_a?(String) && !res["url"].empty? && origin_of(res["url"]) != origin_of(url)))
        cancel_body(res)
        return nil, redirect_refused(ctx, status, "the transport followed a redirect itself")
      end

      # A request that carries a file never resolves on a redirect it leaves.
      filed = transfer_of(ctx, fdef).nil? && carries_file?(ctx) && FILE_REDIRECT.include?(status)
      unfollowed = lambda do |why|
        cancel_body(res)
        [nil, redirect_refused(ctx, status, why)]
      end

      location = header_value(res["headers"], "location")
      if location.empty? || !REDIRECT_STATUS.include?(status) || REDIRECT_MAX <= hops
        return [res, err] unless filed
        return unfollowed.call(location.empty? ? "it names no location" : "it is past the redirect limit")
      end
      nxt = begin
        joined(url, location.strip).tap { |u| u.fragment = nil }.to_s
      rescue URI::Error, ArgumentError
        nil
      end
      if nxt.nil?
        return [res, err] unless filed
        return unfollowed.call("its location is not a URL")
      end

      # As a browser does: a 303, or a 301 or 302 to a POST, becomes a GET.
      method = (fdef["method"] || "GET").to_s.upcase
      toget = status == 303 ? !["GET", "HEAD"].include?(method) :
        method == "POST" && ![307, 308].include?(status)
      cross = origin_of(nxt) != origin_of(url)
      # A credential crosses origins only between two of the API's own.
      leaves = cross && !(api_origin?(ctx, url, link) && api_origin?(ctx, nxt, link))
      body = toget ? nil : fdef["body"]

      if toget && status != 303 && sends_file?(ctx, fdef)
        return unfollowed.call("it would send the request again without its file")
      end

      transfer = transfer_of(ctx, fdef) || (!body.nil? && carries_file?(ctx) ? { "direction" => "write" } : nil)
      if !transfer.nil?
        to = URI.parse(nxt)
        register_capability(ctx, to) if cross
        resent = body.nil? ? { "body" => nil, "spent" => false } : resend_body(fdef)
        why = hop_refusal(ctx, transfer, fdef, URI.parse(url), to) ||
          (resent["spent"] ? "its body, a stream, cannot be sent again" : nil)
        return unfollowed.call(why) unless why.nil?
        body = resent["body"]
      elsif !body.nil? && (cross || stream_body?(body))
        return res, err
      end

      headers = (fdef["headers"] || {}).reject do |k, v|
        (toget && k.to_s.downcase.start_with?("content-")) || (leaves && credential?(ctx, k, v))
      end
      nextdef = fdef.merge("method" => toget ? "GET" : method, "headers" => headers)
      if body.nil?
        nextdef.delete("body")
      else
        nextdef["body"] = body
      end

      refused = getonly_refusal(ctx, nxt, nextdef["method"])
      if refused
        cancel_body(res)
        return nil, refused
      end

      # A signature covers one request, so a hop is signed afresh while the
      # chain stays on the API's origins; once it has left them, no hop is
      # signed, and a bare request never is.
      left ||= leaves
      unless left || signer.nil?
        nextdef, refused = signer.call(ctx, nxt, nextdef)
        if refused
          cancel_body(res)
          return nil, refused
        end
      end

      cancel_body(res)
      url = nxt
      fdef = nextdef
      hops += 1
    end
  end

  # Whether a transfer is answered as a stream: its headers first, its body read
  # as the caller takes it. A download is, and a file sent to a link, of whose
  # answer little is read.
  # @param transfer [Hash]
  # @return [Boolean]
  def self.streamed?(transfer)
    transfer["direction"] == "read" || transfer["via"] == "link"
  end

  # A response stream without its content coding.
  class DecodedStream
    # @param stream [ProjectNameResponseStream]
    # @param encoding [String]
    # @return [void]
    def initialize(stream, encoding)
      @stream = stream
      @encoding = encoding
    end

    # @yieldparam piece [String]
    # @return [void]
    def each(&take)
      decoder = Decoder.new(@encoding)
      @stream.each { |chunk| decoder.feed(chunk, &take) }
    ensure
      decoder&.close
    end

    # @return [void]
    def close
      @stream.close
    end
  end

  # @param resp [Net::HTTPResponse]
  # @return [Hash]
  def self.response_headers(resp)
    out = {}
    resp.each_header { |k, v| out[k.downcase] = v }
    out
  end

  # Net::HTTP reads a body only inside the block a request is given, so the
  # request runs in a Fiber that hands out its headers, then one chunk per
  # resume. A connection of its own is closed when the body ends or is
  # cancelled. Of a refused file's answer the preview is read, and of a redirect
  # nothing: the text of either may have no end.
  # @param uri [URI::Generic]
  # @param proxy [String, nil]
  # @param request [Net::HTTPRequest]
  # @param limits [Array, nil]
  # @param streamed [Boolean]
  # @param trust [Hash, nil]
  # @param signal [Object, nil]
  # @return [Array(Hash, nil), Array(nil, Object)]
  def self.stream_fetch(uri, proxy, request, limits = nil, streamed = true, trust = nil, signal = nil)
    connect = limits.nil? ? 0 : limits["connect"]
    idle = limits.nil? ? 0 : limits["idle"]
    seconds = ->(ms) { ms.to_f > 0 ? ms.to_f / 1000.0 : nil }
    sent = !request.body_stream.nil? || !request.body.nil?
    headed = false
    watch = nil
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
        # What is blocked on the network is interrupted by closing its
        # connection, from beside it, once the call is cancelled.
        unless signal.nil?
          watch = Thread.new do
            sleep 0.05 until ProjectNameControl.cancelled?(signal)
            begin
              http.finish
            rescue StandardError
              nil
            end
          end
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
      rescue IOError, SystemCallError
        raise if watch.nil? || !ProjectNameControl.cancelled?(signal)
        raise ProjectNameError.new("request: aborted by the caller's signal", code: "request_aborted")
      rescue Net::WriteTimeout
        raise timeout_error("idle", idle)
      rescue Net::ReadTimeout
        moved = sent || headed
        raise timeout_error(moved ? "idle" : "connect", moved ? idle : connect)
      ensure
        # A watch stopped as it closes the connection would leave it open.
        ProjectNameControl.cancelled?(signal) ? watch&.join : watch&.kill
        ProjectNameUtilities.http_discard(http)
      end
    end

    kind, resp = fiber.resume
    raise IOError, "no response" unless kind == :head
    stream = ProjectNameResponseStream.new(fiber, idle)
    headers = response_headers(resp)
    status = resp.code.to_i
    unless streamed && ((200..299).cover?(status) || REDIRECT_STATUS.include?(status))
      body = +""
      # An error answer to a file is read only as far as its preview.
      bound = streamed && 400 <= status ? ERROR_BODY_MAX : nil
      begin
        stream.each do |chunk|
          body << chunk
          break if !bound.nil? && bound <= body.bytesize
        end
      rescue StandardError
        # A preview that breaks off leaves the status that it came with.
        raise if bound.nil?
      end
      if bound.nil?
        short = short_of_length(resp, body.bytesize)
        raise EOFError, short if short
      else
        stream.close
        body = body.byteslice(0, bound)
      end
      body = begin
        decode_body(body.b, headers["content-encoding"].to_s.strip.downcase, bound.nil?)
      rescue Zlib::Error
        bound.nil? ? body.b : "".b
      end
      unreadable = false
      json_body = begin
        text = json_text(body)
        text.strip.empty? ? nil : JSON.parse(text)
      rescue JSON::ParserError
        unreadable = true
        nil
      end
      headers.delete("content-encoding")
      return {
        "status" => status, "statusText" => resp.message, "headers" => headers,
        "json" => TextJson.new(body) { json_body }, "body" => body, "unreadable" => unreadable,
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

  # A supplied fetch is timed from outside: each limit interrupts the call, and idle
  # holds between the chunks of the response stream it returns as well.
  # @param fetch [#call]
  # @param fullurl [String]
  # @param fetchdef [Hash]
  # @param limits [Array]
  # @return [Array(Hash, nil), Array(nil, Object)]
  def self.timed_system_fetch(fetch, fullurl, fetchdef, limits)
    idle = limits["idle"].to_f
    watch = ProjectNameFetchWatch.new(limits)
    body = fetchdef["body"]
    fetchdef = fetchdef.merge("body" => ProjectNameFetchWatch::Body.new(body, watch)) if body.respond_to?(:read)
    res, err = watch.run(body) { fetch.call(fullurl, fetchdef) }
    return res, err unless res.is_a?(Hash) && idle > 0
    stream = res["stream"]
    return res, err if stream.nil? || stream.is_a?(String) || !stream.respond_to?(:each)
    source = stream.is_a?(Enumerator) ? stream : stream.to_enum(:each)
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
    # Letting the timed stream go lets the supplied one go.
    timed.define_singleton_method(:close) { stream.close if stream.respond_to?(:close) }
    [res.merge("stream" => timed), err]
  end

  # A bare request carries the headers it states, and none that Net::HTTP adds of
  # its own: a signature may cover each one that is sent.
  # @param request [Net::HTTPGenericRequest]
  # @return [void]
  def self.undress(request)
    %w[Accept Accept-Encoding User-Agent].each { |name| request.delete(name) }
    request.define_singleton_method(:supply_default_content_type) { nil }
  end

  # `text_bound` gives the most bytes to read of an answer that is text.
  DefaultHttpFetch = ->(fullurl, fetchdef, trust = nil, limits = nil, text_bound = nil) {
    method_str = (fetchdef["method"] || "GET").to_s.upcase
    body_str = ProjectNameUtilities.sent_body(fetchdef["body"])
    if body_str.is_a?(ArgumentError)
      return nil, ProjectNameError.new(body_str.message, code: "request_body_encode")
    end
    headers = fetchdef["headers"] || {}

    begin
      uri = URI.parse(fullurl)
      proxy = fetchdef["proxy"]
      proxy = nil unless proxy.is_a?(String) && !proxy.empty?
      key = [uri.scheme, uri.host, uri.port, proxy, trust]

      # Net::HTTP would declare the empty body of a write without one as a form.
      writes = %w[POST PUT PATCH].include?(method_str)
      empty = writes && body_str.nil? &&
        headers.none? { |k, v| !v.nil? && k.to_s.downcase == "content-type" }
      request = Net::HTTPGenericRequest.new(method_str, writes && !empty, method_str != "HEAD", uri,
        empty ? { "Content-Length" => "0" } : nil).extend(ProjectNameEarlyAnswer)
      bare = ProjectNameUtilities.bare?(fetchdef)
      ProjectNameUtilities.undress(request) if bare
      has_ua = false
      headers.each do |k, v|
        next if v.nil?
        has_ua = true if k.to_s.downcase == 'user-agent'
        request[k] = ProjectNameUtilities.header_text(k, v)
      end
      # Default User-Agent — Net::HTTP sets "Ruby" which some CDNs block.
      # Use the project's agent (main.kit.http.useragent, browser-shaped by
      # default) unless the caller already set one, and record it with the
      # headers the request sent.
      unless has_ua || bare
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
      transfer = fetchdef["transfer"]
      unless transfer.nil?
        answer, err = ProjectNameUtilities.stream_fetch(uri, proxy, request, limits,
          ProjectNameUtilities.streamed?(transfer), trust, fetchdef["signal"])
        if transfer["direction"] == "write" && !answer["stream"].nil?
          coding = answer["headers"].delete("content-encoding").to_s.strip.downcase
          answer["stream"] = ProjectNameUtilities::DecodedStream.new(answer["stream"], coding)
        end
        return answer, err
      end

      http = ProjectNameUtilities.http_checkout(key, uri, proxy, trust)
      # A bound in milliseconds, for a caller beneath the timeout feature;
      # a pooled connection goes back with Net::HTTP's own.
      bound = fetchdef["timeout"]
      bound = bound.is_a?(Numeric) && bound > 0 ? bound / 1000.0 : 60
      http.read_timeout = bound
      http.write_timeout = bound
      # Net::HTTP sends an idempotent request once more by itself where its
      # connection broke. A body read as it is sent would go on from there.
      http.max_retries = request.body_stream.nil? ? 1 : 0
      text = short = nil
      cut = false
      begin
        # Net::HTTP retries idempotent requests; an EOF can follow a committed POST.
        resp = catch(:cut) do
          http.request(request) do |r|
            r.decode_content = false
            if text_bound && r.class.body_permitted?
              most = text_bound.call(r.code.to_i, ProjectNameUtilities.response_headers(r))
            end
            if most.nil?
              whole = r.read_body
              short = ProjectNameUtilities.short_of_length(r, whole.bytesize) unless whole.nil?
              next
            end
            text, short = ProjectNameUtilities.body_start(r, most)
            cut = most <= text.bytesize
            throw :cut, r if cut
          end
        end
        raise EOFError, short if short
      rescue StandardError
        ProjectNameUtilities.http_discard(http)
        raise
      end
      if cut || request.broke
        ProjectNameUtilities.http_discard(http)
      else
        ProjectNameUtilities.http_checkin(key, http)
      end

      resp_headers = ProjectNameUtilities.response_headers(resp)

      body = text.nil? ? resp.body : text
      encoding = resp_headers["content-encoding"].to_s.strip.downcase
      if cut
        resp_headers.delete("content-encoding")
        return {
          "status" => resp.code.to_i, "statusText" => resp.message, "headers" => resp_headers,
          "json" => -> { nil }, "body" => body, "unreadable" => false,
        }, nil
      end
      if resp_headers["content-range"].nil? && %w[gzip x-gzip deflate identity none].include?(encoding)
        body = ProjectNameUtilities.decode_body(body, encoding) if text.nil?
        resp_headers.delete("content-encoding")
        resp_headers["content-length"] = body.bytesize.to_s if resp_headers.key?("content-length") && body
      end

      json_body = nil
      unreadable = false
      begin
        text = ProjectNameUtilities.json_text(body.to_s)
        json_body = JSON.parse(text) unless text.strip.empty?
      rescue JSON::ParserError
        unreadable = true
      end

      return {
        "status" => resp.code.to_i,
        "statusText" => resp.message,
        "headers" => resp_headers,
        "json" => ProjectNameUtilities::TextJson.new(body) { json_body },
        "body" => body,
        "unreadable" => unreadable,
      }, nil
    rescue ProjectNameError => e
      return nil, e
    rescue StandardError => e
      # A request that got no answer (DNS, TCP, TLS, a timeout) fails the operation.
      e = request&.broke || e
      return nil, "#{e.class}: #{e.message}"
    end
  }

  Fetcher = ->(ctx, fullurl, fetchdef) {
    checked, changed = ProjectNameUtilities.bare_checked(ctx, fullurl, fetchdef)
    return nil, changed if checked.nil?
    fetchdef = checked

    if ctx.client.mode != "live"
      return nil, ctx.make_error("fetch_mode_block",
        "Request blocked by mode: \"#{ctx.client.mode}\" (URL was: \"#{fullurl}\")")
    end

    if ProjectNameUtilities.feature_option(ctx, "test", "active") == true
      return nil, ctx.make_error("fetch_test_block",
        "Request blocked as test feature is active (URL was: \"#{fullurl}\")")
    end

    sys_fetch = ProjectNameUtilities.option(ctx, OPTION["system.fetch"])
    transfer = ProjectNameUtilities.transfer_of(ctx, fetchdef)
    limits = transfer.nil? ? nil : ProjectNameUtilities.transfer_limits(ctx)
    # The caller's own "manual" keeps every 3xx as the answer.
    follows = fetchdef["redirect"].nil? || fetchdef["redirect"] == "follow"

    if sys_fetch.nil?
      trust, untrusted = ProjectNameUtilities.tls_trust(ctx)
      return nil, ctx.make_error("fetch_tls", untrusted) if untrusted
      refused = ProjectNameUtilities.getonly_refusal(ctx, fullurl, fetchdef["method"])
      return nil, refused if refused
      text_bound = ->(status, headers) { ProjectNameUtilities.text_bound(ctx, status, headers) }
      # Each answer names the URL that gave it, which the cost feature checks
      # before it reads a price. Every attempt and every hop looks at an empty
      # body: a file can have grown since the last one.
      own = lambda do |url, fdef|
        failure = ProjectNameUtilities.check_empty(fdef)
        next nil, failure if failure
        held = trust if trust && ProjectNameUtilities.trust_holds?(ctx, url, fullurl, fdef)
        res, err = ProjectNameUtilities::DefaultHttpFetch.call(url, fdef, held, limits, text_bound)
        res["url"] = url if res.is_a?(Hash)
        [res, err]
      end
      method = fetchdef["method"].to_s.upcase
      return own.call(fullurl, fetchdef) unless follows && (ProjectNameUtilities.governed?(ctx, fetchdef) ||
        ["", "GET", "HEAD"].include?(method))
      return ProjectNameUtilities.follow_redirects(ctx, own, fullurl, fetchdef)
    end
    unless sys_fetch.is_a?(Proc)
      return nil, ctx.make_error("fetch_invalid", "#{OPTION["system.fetch"]["path"]} is not a valid function")
    end

    supplied = lambda do |url, fdef|
      failure = ProjectNameUtilities.check_empty(fdef)
      next nil, failure if failure
      limits.nil? ? sys_fetch.call(url, fdef) :
        ProjectNameUtilities.timed_system_fetch(sys_fetch, url, fdef, limits)
    end
    # A transfer, or a request carrying a file, is held to the hop rule
    # whatever fetch sends it.
    return supplied.call(fullurl, fetchdef) unless follows && ProjectNameUtilities.governed?(ctx, fetchdef)
    ProjectNameUtilities.follow_redirects(ctx, supplied, fullurl, fetchdef)
  }

  # The one way to send a request to another origin: bare, with the headers
  # given and nothing of the client's. A credential among them is the link's
  # own, sent as stated and masked for this call.
  # @param ctx [ProjectNameContext]
  # @param fullurl [String]
  # @param spec [Hash]
  # @return [Array(Hash, nil), Array(nil, Object)]
  def self.bare_request(ctx, fullurl, spec = {})
    headers = {}
    (spec["headers"] || {}).each do |name, value|
      value = value.to_s
      headers[name.to_s.downcase] = value
      stated(ctx, value) if credential?(ctx, name, value)
    end
    method = spec["method"].to_s.upcase
    fetchdef = { "method" => method.empty? ? "GET" : method, "headers" => headers, "credentials" => "omit" }
    %w[body signal transfer reopen].each { |key| fetchdef[key] = spec[key] unless spec[key].nil? }
    fetchdef = mark_bare(fullurl, fetchdef)
    record = fetchdef["bare"]
    calls = ctx.out["bare"].is_a?(Array) ? ctx.out["bare"] : []
    ctx.out["bare"] = calls + [record]
    # What bare_of asks once this has returned: the last request to each URL.
    sent = ctx.out["bared"].is_a?(Array) ? ctx.out["bared"] : []
    ctx.out["bared"] = sent.reject { |one| fullurl == one["url"] } + [record]
    begin
      ctx.utility.fetcher.call(ctx, fullurl, fetchdef)
    ensure
      calls = ctx.out["bare"].is_a?(Array) ? ctx.out["bare"] : []
      at = calls.index { |one| one.equal?(record) }
      ctx.out["bare"] = calls.reject.with_index { |_one, i| i == at } unless at.nil?
    end
  end

  # The whole value, and the token after a scheme word.
  # @param ctx [ProjectNameContext]
  # @param value [String]
  # @return [void]
  def self.stated(ctx, value)
    add = ctx.utility.respond_to?(:clean_add_call) ? ctx.utility.clean_add_call : nil
    return unless add.respond_to?(:call)
    add.call(ctx, value)
    token = value.strip[/\A[A-Za-z][\w.+-]*\s+(\S+)\z/, 1]
    add.call(ctx, token) unless token.nil?
  end
end

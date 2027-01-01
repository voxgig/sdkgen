# ProjectName SDK utility: transfer
require 'json'
require 'uri'
require_relative 'struct/voxgig_struct'
require_relative '../core/error'
require_relative 'media'
require_relative 'option'

module ProjectNameUtilities
  # A file transfer is bounded by connect and idle time, never by a deadline
  # on the whole exchange.
  TRANSFER_CONNECT = 10000
  TRANSFER_IDLE = 30000
  TRANSFER_LOOPBACK = ["127.0.0.1", "[::1]", "::1", "localhost"].freeze
  TRANSFER_IDEMPOTENT = ["GET", "HEAD", "OPTIONS", "PUT", "DELETE", "TRACE"].freeze
  # The shortest text in a URL's query that is taken for a secret by its length.
  TRANSFER_SECRET_LENGTH = 16
  TRANSFER_STATED_LENGTH = 8
  TRANSFER_NUMBER = /\A\d+(\.\d+)?\z/.freeze
  TRANSFER_MEDIA_TYPE = %r{\A(?:application|audio|font|image|message|model|multipart|text|video)/}.freeze

  # The transfer record a request carries: the fetch definition's mark, else
  # the call's own. A call by a link also sends the request that asks for the
  # link, which carries none: its record is the leg's, while one is on its way.
  # @param ctx [ProjectNameContext, nil]
  # @param fetchdef [Hash, nil]
  # @return [Hash, nil]
  def self.transfer_of(ctx, fetchdef = nil)
    found = fetchdef.is_a?(Hash) ? fetchdef["transfer"] : nil
    return found unless found.nil?
    own = call_transfer(ctx)
    own.is_a?(Hash) && own["via"] == "link" && own["leg"] != true ? nil : own
  end

  # @param ctx [ProjectNameContext, nil]
  # @return [Hash, nil]
  def self.call_transfer(ctx)
    found = ctx.transfer if ctx.respond_to?(:transfer)
    found ||= ctx.ctrl.transfer if ctx.respond_to?(:ctrl) && ctx.ctrl.respond_to?(:transfer)
    found
  end

  # @param ctx [ProjectNameContext]
  # @return [Hash]
  def self.binary_options(ctx)
    feature_options(ctx, "binary")
  end

  # What an error answer to a file point is read to; the rest is let go.
  ERROR_BODY_MAX = 65536

  # The largest whole number every target holds exactly.
  MAX_SAFE = 9007199254740991

  # A header or a range number past MAX_SAFE.
  UNFIT = :unfit

  # A numeric option: a whole number within MAX_SAFE, at least `min`;
  # anything else, a string included, takes the default and never "no limit".
  # @param value [Object]
  # @param fallback [Object]
  # @param min [Integer]
  # @return [Integer, Object]
  def self.numeric_option(value, fallback, min = 0)
    whole = value.is_a?(Integer) || (value.is_a?(Float) && value.finite? && value == value.floor)
    whole && min <= value && value <= MAX_SAFE ? value.to_i : fallback
  end

  # A numeric header, digits only: its value, nil when absent or not all
  # digits, UNFIT past MAX_SAFE.
  # @param headers [Hash]
  # @param name [String]
  # @return [Integer, Symbol, nil]
  def self.header_integer(headers, name)
    text = header_value(headers, name).strip
    return nil unless text.match?(/\A\d+\z/)
    n = text.to_i
    n <= MAX_SAFE ? n : UNFIT
  end

  # `bytes <first>-<last>/<total or *>`, digits only and within MAX_SAFE,
  # first <= last < total; nil for anything else.
  # @param header [String, nil]
  # @return [Hash, nil]
  def self.content_range(header)
    m = header.to_s.strip.match(/\Abytes (\d+)-(\d+)\/(\d+|\*)\z/)
    return nil if m.nil?
    first = m[1].to_i
    last = m[2].to_i
    total = m[3] == "*" ? nil : m[3].to_i
    return nil if MAX_SAFE < first || MAX_SAFE < last || last < first ||
      (!total.nil? && (MAX_SAFE < total || total <= last))
    total.nil? ? { "first" => first, "last" => last } : { "first" => first, "last" => last, "total" => total }
  end

  # A 206's range is the one asked for: `{ start, length }` from its start to
  # its end, or the file's end; `{ last }` the file's last bytes, all of them.
  # @param asked [Hash, nil]
  # @param answered [Hash, nil]
  # @return [Boolean]
  def self.range_answered?(asked, answered)
    return false if asked.nil? || answered.nil?
    total = answered["total"]
    unless asked["last"].nil?
      return !total.nil? && answered["last"] == total - 1 && answered["first"] == [0, total - asked["last"]].max
    end
    stop = asked["start"] + asked["length"] - 1
    answered["first"] == asked["start"] && answered["last"] == (total.nil? ? stop : [stop, total - 1].min)
  end

  # A failure while a body was read, as the SDK's own: one it already coded
  # stands; anything else is a truncated transfer, the cause kept unseen.
  # @param ctx [ProjectNameContext]
  # @param err [Exception]
  # @param count [Integer]
  # @param total [Integer, nil]
  # @return [ProjectNameError]
  def self.body_failure(ctx, err, count, total = nil)
    code = err.is_a?(ProjectNameError) ? err.code.to_s : ""
    return err if code.start_with?("binary_") || code == "timeout" || code == "request_aborted"
    failed = ctx.make_error("binary_truncated", "The transfer stopped after #{count}" \
      "#{total.nil? ? '' : " of #{total}"} bytes.")
    failed.failure = err
    failed
  end

  # @param type [String, nil]
  # @return [String]
  def self.essence(type)
    type.to_s.split(";").first.to_s.strip.downcase
  end

  # The codings an answer lists, "" where it lists none but identity.
  # @param headers [Hash]
  # @return [String]
  def self.content_coding(headers)
    header_value(headers, "content-encoding").split(",").map { |c| c.strip.downcase }
      .reject { |c| c.empty? || c == "identity" }.join(", ")
  end

  # A declared type, or a `type/*` or `*/*` pattern, that the answered one is.
  # @param point [Hash, nil]
  # @param answered [String]
  # @return [Boolean]
  def self.declared_type?(point, answered)
    res = ProjectNameStruct.getprop(point, "response")
    alts = ProjectNameStruct.getprop(res, "alternatives")
    declared = ([ProjectNameStruct.getprop(res, "media")] +
      (alts.is_a?(Array) ? alts.map { |a| ProjectNameStruct.getprop(a, "media") } : []))
      .map { |m| essence(m) }.reject(&:empty?)
    !answered.empty? && declared.any? { |media|
      media == answered || media == "*/*" || (media.end_with?("/*") && answered.start_with?(media[0...-1]))
    }
  end

  # What a file answer must be before a byte of it is taken: uncoded where
  # `identity` holds, and of a type the operation, or its link, declares. A link
  # that takes any type takes a file whose server states none. Its essence.
  # @param ctx [ProjectNameContext]
  # @param headers [Hash]
  # @param identity [Boolean]
  # @param linked [String, nil]
  # @return [String]
  def self.answered_file(ctx, headers, identity, linked = nil)
    coding = content_coding(headers)
    if !coding.empty? && identity
      raise ctx.make_error("binary_type_unexpected", "The server answered a file compressed " \
        "(content-encoding #{coding}), which a file transfer never decodes.")
    end
    type = essence(header_value(headers, "content-type"))
    point = linked.nil? ? ctx.point : { "response" => { "media" => linked } }
    unless linked == "*/*" || declared_type?(point, type)
      raise ctx.make_error("binary_type_unexpected", "The server answered " +
        (type.empty? ? "no media type" : type) + " where the #{linked.nil? ? 'operation' : 'link'} declares " +
        essence(ProjectNameStruct.getpath(point, "response.media")) + ".")
    end
    type
  end

  # A body's count against its declared length: past it as it arrives, short
  # of it at the end.
  # @param ctx [ProjectNameContext]
  # @param count [Integer]
  # @param length [Integer, nil]
  # @param ended [Boolean]
  # @return [ProjectNameError, nil]
  def self.length_failure(ctx, count, length, ended)
    return nil if length.nil?
    if length < count
      return ctx.make_error("binary_truncated", "The server sent more than the #{length} bytes it declared.")
    end
    if ended && count != length
      return ctx.make_error("binary_truncated", "The server sent #{count} of the #{length} bytes it declared.")
    end
    nil
  end

  # Zero switches a limit off.
  # @param ctx [ProjectNameContext]
  # @return [Hash]
  def self.transfer_limits(ctx)
    opts = binary_options(ctx)
    {
      "connect" => numeric_option(opts["connect"], TRANSFER_CONNECT),
      "idle" => numeric_option(opts["idle"], TRANSFER_IDLE),
    }
  end

  # @param ctx [ProjectNameContext]
  # @return [Array<String>]
  def self.transfer_hosts(ctx)
    hosts = binary_options(ctx)["hosts"]
    return [] unless hosts.is_a?(Array)
    hosts.select { |h| h.is_a?(String) && !h.empty? }.map { |h| h.strip.downcase }
  end

  # @param transfer [Hash, nil]
  # @param fetchdef [Hash, nil]
  # @return [Boolean]
  def self.transfer_upload?(transfer, fetchdef)
    (transfer.is_a?(Hash) && transfer["direction"] == "write") ||
      (fetchdef.is_a?(Hash) && !fetchdef["body"].nil?)
  end

  # The bytes a transfer moved, for a record of it; never the bytes themselves.
  # A stream handed to the caller is read after the record: it has no count.
  # @param ctx [ProjectNameContext]
  # @return [Hash, nil]
  def self.transfer_moved(ctx)
    transfer = call_transfer(ctx)
    return nil unless transfer.is_a?(Hash)
    moved = { "slot" => transfer["slot"].to_s, "direction" => transfer["direction"].to_s }
    moved["via"] = "link" if transfer["via"] == "link"
    return moved.merge("streamed" => true) if transfer["streamed"] == true
    bytes = transfer["count"]
    unless bytes.is_a?(Numeric)
      body = transfer["direction"] == "read" ? transfer["bytes"] :
        (ctx.respond_to?(:spec) && ctx.spec ? ctx.spec.body : nil)
      bytes = if body.is_a?(String)
                body.bytesize
              elsif body.respond_to?(:size) && body.size.is_a?(Integer)
                body.size
              else
                0
              end
    end
    moved.merge("bytes" => bytes)
  end

  # What a capability URL holds that is a secret: the whole of it, its query,
  # and each value there that may be one.
  # @param ctx [ProjectNameContext]
  # @param uri [URI::Generic]
  # @return [Array<String>]
  def self.capability_forms(ctx, uri)
    at = "#{uri.port == uri.default_port ? uri.host : "#{uri.host}:#{uri.port}"}#{uri.path}"
    return [uri.to_s, at] if uri.query.nil? || uri.query.empty?
    [uri.to_s, "#{at}?#{uri.query}", uri.query] + URI.decode_www_form(uri.query)
      .select { |name, value| secret_value?(ctx, name, value) }.map(&:last)
  end

  # A capability URL on another origin is a secret of this call from the moment
  # it is seen.
  # @param ctx [ProjectNameContext]
  # @param uri [URI::Generic]
  # @return [void]
  def self.register_capability(ctx, uri)
    add = ctx.respond_to?(:utility) && ctx.utility ? ctx.utility.clean_add_call : nil
    return unless add.respond_to?(:call)
    capability_forms(ctx, uri).each { |form| add.call(ctx, form) }
  end

  # What a link states as a header or a form field is a secret of its call too,
  # but for a media type, a short word, or a number whose name does not say so.
  # @param ctx [ProjectNameContext]
  # @param stated [Hash, nil]
  # @return [void]
  def self.register_stated(ctx, stated)
    add = ctx.respond_to?(:utility) && ctx.utility ? ctx.utility.clean_add_call : nil
    return unless add.respond_to?(:call)
    (stated || {}).each do |name, given|
      value = given.to_s
      held = value.split(/\s+/).select do |part|
        secret_value?(ctx, name, part, part.match?(TRANSFER_NUMBER) ? Float::INFINITY : TRANSFER_STATED_LENGTH)
      end
      [value, *held].each { |form| add.call(ctx, form) } unless held.empty?
    end
  end

  # By its name, or as text too long for a word. A signed URL states plain
  # values too, such as `host` and `3600`, which a mask would hide wherever they
  # occur.
  # @param ctx [ProjectNameContext]
  # @param name [String]
  # @param value [String]
  # @param length [Integer, Float]
  # @return [Boolean]
  def self.secret_value?(ctx, name, value, length = TRANSFER_SECRET_LENGTH)
    secret = ctx.utility.clean_secret
    (secret.respond_to?(:call) && secret.call(ctx, name, "") == true) ||
      (length <= value.length && !value.match?(/[[:space:]]/) &&
        !value.match?(TRANSFER_MEDIA_TYPE))
  end

  # A Location an answer gives on another origin than the request's names a
  # resource there, such as an upload session: a capability from the moment
  # the answer arrives.
  # @param ctx [ProjectNameContext]
  # @param requested [String]
  # @param response [Hash, nil]
  # @return [void]
  def self.register_location(ctx, requested, response)
    location = header_value(response.is_a?(Hash) ? response["headers"] : nil, "location")
    return if location.empty?
    from = URI.parse(requested.to_s)
    to = joined(from, location)
    register_capability(ctx, to) if transfer_origin(from) != transfer_origin(to)
  rescue URI::Error, ArgumentError
    nil
  end

  # An answer the SDK does not hand on, its body unread.
  # @param res [Hash, ProjectNameResponse, nil]
  # @return [void]
  def self.cancel_body(res)
    body = if res.is_a?(Hash)
             res["stream"].nil? ? res["body"] : res["stream"]
           elsif res.respond_to?(:stream) && res.respond_to?(:body)
             res.stream.nil? ? res.body : res.stream
           end
    body.close if !body.is_a?(String) && body.respond_to?(:close)
  rescue StandardError
    nil
  end

  # @param uri [URI::Generic]
  # @return [Array]
  def self.transfer_origin(uri)
    [uri.scheme.to_s.downcase, uri.host.to_s.downcase, uri.port]
  end

  # @param uri [URI::Generic]
  # @return [Boolean]
  def self.loopback?(uri)
    TRANSFER_LOOPBACK.include?(uri.host.to_s.downcase)
  end

  # @param ctx [ProjectNameContext]
  # @param uri [URI::Generic]
  # @return [Boolean]
  def self.host_listed?(ctx, uri)
    hosts = transfer_hosts(ctx)
    host = uri.host.to_s.downcase
    hosts.include?(host) || hosts.include?("#{host}:#{uri.port}")
  end

  # Why a file transfer may not go from one URL to another by its scheme.
  # @param from [URI::Generic, nil]
  # @param to [URI::Generic]
  # @return [String, nil]
  def self.scheme_refusal(from, to)
    return "it leaves http and https" unless ["http", "https"].include?(to.scheme.to_s.downcase)
    from&.scheme == "https" && to.scheme == "http" ? "it leaves https for http" : nil
  end

  # Why a file transfer may not reach a URL on another origin.
  # @param ctx [ProjectNameContext]
  # @param from [URI::Generic, nil]
  # @param to [URI::Generic]
  # @return [String, nil]
  def self.host_refusal(ctx, from, to)
    listed = host_listed?(ctx, to)
    return "its host is not one the binary feature's hosts option names" if !transfer_hosts(ctx).empty? && !listed
    if to.scheme == "http" && !listed && !(!from.nil? && loopback?(from) && loopback?(to))
      return "another origin is reached only over https"
    end
    nil
  end

  # Why a file transfer may not take a redirect hop, or nil.
  # @param ctx [ProjectNameContext]
  # @param transfer [Hash, nil]
  # @param fetchdef [Hash]
  # @param from [URI::Generic]
  # @param to [URI::Generic]
  # @return [String, nil]
  def self.hop_refusal(ctx, transfer, fetchdef, from, to)
    scheme = scheme_refusal(from, to)
    return scheme if !scheme.nil? || transfer_origin(from) == transfer_origin(to)
    if transfer_upload?(transfer, fetchdef) && !host_listed?(ctx, to)
      return "an upload never follows a redirect to another origin"
    end
    host_refusal(ctx, from, to)
  end

  # Why a file transfer may not go to the URL a link states, or nil. `from` is
  # the request that answered the link, where its URL can be read. An upload may
  # go to another origin: the API's own answer names it.
  # @param ctx [ProjectNameContext]
  # @param from [URI::Generic, nil]
  # @param to [URI::Generic]
  # @return [String, nil]
  def self.link_refusal(ctx, from, to)
    scheme = scheme_refusal(from, to)
    return scheme unless scheme.nil?
    return "it holds a user name or a password" unless to.user.to_s.empty? && to.password.to_s.empty?
    !from.nil? && transfer_origin(from) == transfer_origin(to) ? nil : host_refusal(ctx, from, to)
  end

  # Whether a token's match is the call's. The token that an error carries is a
  # cleaned copy, its match too.
  # @param ctx [ProjectNameContext]
  # @param held [Hash, nil]
  # @param match [Hash, nil]
  # @return [Boolean]
  def self.same_match?(ctx, held, match)
    data = ->(value) { JSON.parse(JSON.generate(value || {})) }
    [match, ctx.utility.clean.call(ctx, match || {})].map(&data).include?(data.call(held))
  rescue JSON::JSONError, EncodingError
    false
  end

  # @param ctx [ProjectNameContext]
  # @param status [Integer]
  # @param why [String]
  # @return [ProjectNameError]
  def self.redirect_refused(ctx, status, why)
    ctx.make_error("binary_redirect_refused", "The file transfer was answered by a redirect " \
      "(#{status}) that it does not follow: #{why}.")
  end

  # A method whose request may be sent again with the same effect, or one the
  # idempotency feature keyed.
  # @param ctx [ProjectNameContext]
  # @param fetchdef [Hash]
  # @return [Boolean]
  def self.idempotent?(ctx, fetchdef)
    method = (fetchdef["method"] || "GET").to_s.upcase
    return true if TRANSFER_IDEMPOTENT.include?(method)
    name = feature_option(ctx, "idempotency", "header")
    name = (name.is_a?(String) && !name.empty? ? name : "idempotency-key").downcase
    (fetchdef["headers"] || {}).keys.any? { |k| k.to_s.downcase == name }
  end

  # @param body [Object]
  # @return [Boolean]
  def self.stream_body?(body)
    !body.nil? && !body.is_a?(String) && (body.respond_to?(:read) || body.respond_to?(:each))
  end

  # The body for another attempt: a stream only from its reopen, never a
  # stream read twice and never one buffered to make it re-sendable.
  # @param fetchdef [Hash]
  # @return [Hash]
  def self.resend_body(fetchdef)
    body = fetchdef["body"]
    return { "body" => body, "spent" => false } unless stream_body?(body)
    reopen = fetchdef["reopen"]
    return { "body" => reopen.call, "spent" => false } if reopen.respond_to?(:call)
    { "spent" => true }
  end

  # A request that failed and cannot go again, with its failure as the cause.
  # @param ctx [ProjectNameContext]
  # @param res [Hash, nil]
  # @param err [Object, nil]
  # @param again [String]
  # @return [ProjectNameError]
  def self.body_spent(ctx, res, err, again)
    failed = err.nil? ? "status #{res.is_a?(Hash) ? res['status'] : 'none'}" :
      (err.respond_to?(:message) ? err.message : err.to_s)
    spent = ctx.make_error("binary_source_spent", "The request failed (#{failed}) and is not " \
      "#{again}: its body is a stream, which cannot be sent again.")
    spent.failure = err.nil? ? res : err
    spent
  end

  # A request that states no bytes is whole with its headers, so what its body
  # gives is read before they go.
  # @param fetchdef [Hash]
  # @return [StandardError, nil]
  def self.check_empty(fetchdef)
    body = fetchdef["body"]
    body.read(1) if body.respond_to?(:read) && header_value(fetchdef["headers"], "content-length") == "0"
    nil
  rescue StandardError => e
    e
  end

  # @param kind [String]
  # @param ms [Integer]
  # @return [ProjectNameError]
  def self.timeout_error(kind, ms)
    err = ProjectNameError.new("File transfer " + (kind == "connect" ?
      "did not start within its connect timeout" : "moved no byte within its idle timeout") +
      " of #{ms.to_i}ms", code: "timeout")
    err.timeout = { "kind" => kind, "ms" => ms.to_i }
    err
  end

  BODY_FAULTS = ["cut", "stall", "corrupt"].freeze

  # Faults inside an answer's body, for a simulated network: the body fails
  # after N bytes, waits T ms after N bytes, or has byte N flipped. Each kind
  # applies to the next `times` answers (default 1) to a file transfer that
  # have a 2xx status and a body; any other answer passes untouched and
  # leaves the count as it was.
  # @param spec [Hash, nil]
  # @param sleep [#call]
  # @return [Proc]
  def self.body_faults(spec, sleep)
    spec = nil unless spec.is_a?(Hash)
    left = {}
    BODY_FAULTS.each do |kind|
      fault = spec.nil? ? nil : spec[kind]
      left[kind] = fault.is_a?(Hash) ? numeric_option(fault["times"], 1) : 0
    end

    lambda do |ctx, res, fetchdef = nil|
      next res unless res.is_a?(Hash) && !spec.nil? && !transfer_of(ctx, fetchdef).nil?
      # An Array there stands in for the text that a mock's record does not have.
      raw = res["stream"].nil? && !res["body"].is_a?(Array) ? res["body"] : res["stream"]
      status = res["status"]
      next res unless (raw.is_a?(String) || stream_body?(raw)) && status.is_a?(Integer) &&
        200 <= status && status < 300
      apply = {}
      left.each do |kind, n|
        next unless 0 < n
        left[kind] = n - 1
        apply[kind] = spec[kind]
      end
      next res if apply.empty?
      res.merge("stream" => faulty_body(ctx, raw, apply, sleep), "body" => nil)
    end
  end

  # @param ctx [ProjectNameContext]
  # @param raw [Object]
  # @param apply [Hash]
  # @param sleep [#call]
  # @return [Object]
  def self.faulty_body(ctx, raw, apply, sleep)
    cut = apply["cut"].nil? ? nil : numeric_option(apply["cut"]["after"], 0)
    stall = apply["stall"].nil? ? nil : numeric_option(apply["stall"]["after"], 0)
    corrupt = apply["corrupt"].nil? ? nil : numeric_option(apply["corrupt"]["at"], 0)
    marks = [cut, stall].compact
    cutting = -> { ctx.make_error("netsim_cut", "Simulated connection cut after #{cut} bytes") }
    stalled = false

    body = Enumerator.new do |out|
      at = 0
      chunks = if raw.is_a?(String)
                 [raw]
               elsif raw.respond_to?(:each)
                 raw
               else
                 Enumerator.new do |y|
                   while (piece = raw.read(65536)) && !piece.empty?
                     y << piece
                   end
                 end
               end
      # Each chunk split at the marks, so a cut or a stall falls on its byte.
      chunks.each do |whole|
        chunk = whole.to_s.b
        until chunk.empty?
          mark = marks.select { |m| at < m && m < at + chunk.bytesize }.min
          piece = mark.nil? ? chunk : chunk.byteslice(0, mark - at)
          chunk = mark.nil? ? "".b : chunk.byteslice((mark - at)..)
          if !corrupt.nil? && at <= corrupt && corrupt < at + piece.bytesize
            piece = piece.dup
            piece.setbyte(corrupt - at, piece.getbyte(corrupt - at) ^ 0xff)
          end
          raise cutting.call if !cut.nil? && cut <= at
          if !stall.nil? && !stalled && stall <= at
            stalled = true
            sleep.call(numeric_option(apply["stall"]["ms"], 0))
          end
          at += piece.bytesize
          out << piece
        end
      end
      raise cutting.call if !cut.nil? && cut <= at
    end
    body.define_singleton_method(:close) do
      raw.close if !raw.is_a?(String) && raw.respond_to?(:close)
    end
    body
  end
end

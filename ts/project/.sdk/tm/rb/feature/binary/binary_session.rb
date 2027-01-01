# ProjectName SDK binary feature: upload sessions
#
# send() is a loop over the entity's own operations, reading the offset and
# appending from it in chunks, each one run of the pipeline; the dialect's
# plugin, read from the feature's plugin table, says what goes on the wire.
require 'digest'
require 'json'
require 'uri'
require_relative '../../utility/binary'
require_relative '../../utility/media'
require_relative '../../utility/transfer'
require_relative '../../utility/origin'

module ProjectNameBinarySession
  PLUGIN = { "tus" => "session-tus", "ietf" => "session-rufh" }.freeze
  CHUNK = 8388608
  ATTEMPTS = 5
  PROGRESS_INTERVAL = 0.1
  TOKEN = "session"
  # The least a server may hold an append to while more than that is left.
  APPEND_FLOOR = 1024
  DIGEST = %r{\A[A-Za-z0-9+/]{43}=\z}
  # What the SDK knows of one session is kept on its entity instance, as the
  # feature's slot records are: it goes when the instance does.
  STATE = :@_binary_session

  def self.whole?(n, min = 0)
    n.is_a?(Integer) && min <= n && n <= ProjectNameUtilities::MAX_SAFE
  end

  def self.scalar?(value)
    value.nil? || value.is_a?(String) || value.is_a?(Numeric) || value == true || value == false
  end

  def self.opt(opts, key)
    return nil unless opts.is_a?(Hash)
    opts.key?(key) ? opts[key] : opts[key.to_sym]
  end

  def self.gone(ctx, status)
    err = ctx.make_error("binary_session_expired", "The upload session is gone (HTTP #{status}): " \
      "it expired or was abandoned; open a new one.")
    err.status = status
    err
  end

  def self.unfit(ctx)
    conflict(ctx, "answered an offset or a length that does not fit a safe integer")
  end

  def self.conflict(ctx, why)
    err = ctx.make_error("binary_session_conflict", "The session #{why}.")
    err.status = 409
    err
  end

  def self.spent(ctx)
    ctx.make_error("binary_source_spent", "A stream source is read once: an append that failed " \
      "after its bytes left cannot be sent again. Send a source that can be read again (bytes or " \
      "a file) to resume.")
  end

  # The URL is on an origin the entity's operations go to: the client's base, or
  # a server one of them declares.
  def self.own_origin?(ctx, entity, uri)
    ops = (ctx.config || {}).dig("entity", entity, "op") || {}
    servers = ops.values.flat_map { |op| op["points"] || [] }.flat_map { |point| point["servers"] || [] }
    ProjectNameUtilities.api_origin?(ctx, uri.to_s,
      { "origins" => servers.map { |server| ProjectNameUtilities.server_url(ctx, server)["url"] } })
  end

  # The API's own origin, or a host the hosts option names.
  def self.reachable?(ctx, own, uri)
    return true if own
    hosts = ProjectNameUtilities.transfer_hosts(ctx)
    host = uri.host.to_s.downcase
    hosts.include?(host) || hosts.include?("#{host}:#{uri.port}")
  end

  # The record a session transfer's answer leaves for the driver.
  def self.answer(transfer, headers)
    session = transfer.is_a?(Hash) ? transfer["session"] : nil
    return unless session.is_a?(Hash)
    out = {}
    (headers.is_a?(Hash) ? headers : {}).each { |k, v| out[k.to_s.downcase] = v.to_s }
    session["answer"] = out
  end
end

# A running SHA-256 of a source's bytes from its start: `base` holds the
# bytes the server has acknowledged, `run` those read in order beyond them.
class ProjectNameBinarySessionPrefix
  attr_reader :at

  def initialize
    @base = Digest::SHA256.new
    @run = @base.dup
    @at = 0
    @run_at = 0
  end

  def feed(at, chunk)
    return unless at <= @run_at && @run_at < at + chunk.bytesize
    @run.update(chunk.byteslice((@run_at - at)..))
    @run_at = at + chunk.bytesize
  end

  # The digest moves to a stated offset; false when the bytes up to it
  # cannot be read again.
  def settle(ctx, cursor, offset)
    if offset != @run_at
      return false unless cursor.replayable
      from = offset < @at ? 0 : @at
      @run = from.zero? ? Digest::SHA256.new : @base.dup
      @run_at = from
      if @run_at < offset
        cursor.source.open_at(ctx, from).each do |chunk|
          part = chunk.byteslice(0, [0, offset - @run_at].max)
          @run.update(part)
          @run_at += part.bytesize
          break if offset <= @run_at
        end
      end
      return false if offset != @run_at
    end
    @base = @run.dup
    @at = offset
    true
  end

  def digest
    @base.dup.base64digest
  end
end

# The bytes of a source from an offset, one attempt each. A source that can
# be read again opens there afresh; a stream is read once, by every slice in
# turn, and is spent the moment a slice it fed fails.
class ProjectNameBinarySessionCursor
  attr_reader :source
  attr_accessor :prefix, :failed

  def initialize(source)
    @source = source
    @reader = nil
    @pending = nil
    @at = 0
    @failed = false
    @prefix = nil
  end

  def replayable
    @source.replayable == true
  end

  def slice(start, length)
    ProjectNameBinarySessionSlice.new(self, start, length, @source.type)
  end

  # No append reads a source that declares no bytes: what it gives is seen
  # here.
  def check_empty(ctx)
    return unless @source.size == 0
    @source.open_at(ctx, 0).each { |_chunk| nil }
    @reader = [].each unless replayable
  end

  def read(ctx, start, length)
    Enumerator.new do |out|
      left = length
      if replayable
        if 0 < left
          @source.open_at(ctx, start).each do |chunk|
            part = chunk.bytesize > left ? chunk.byteslice(0, left) : chunk
            @prefix&.feed(start + length - left, part)
            left -= part.bytesize
            out << part
            break if left <= 0
          end
        end
      else
        if @reader.nil?
          @reader = @source.open_at(ctx, start)
          @at = start
        end
        raise ProjectNameBinarySession.spent(ctx) if @failed || start != @at
        while 0 < left
          chunk = @pending
          @pending = nil
          if chunk.nil?
            begin
              chunk = ProjectNameUtilities.to_bytes(@reader.next)
            rescue StopIteration
              break
            end
          end
          if chunk.bytesize > left
            @pending = chunk.byteslice(left..)
            chunk = chunk.byteslice(0, left)
          end
          left -= chunk.bytesize
          @prefix&.feed(@at, chunk)
          @at += chunk.bytesize
          out << chunk
        end
      end
      if 0 < left
        raise ctx.make_error("binary_source_refused", "The source ended #{left} bytes before the " \
          "size the session was given.")
      end
    end
  end

  # The caller's source is let go: a stream closed, a file closed.
  def release
    @reader = nil
    @failed = true
    @source.release if @source.respond_to?(:release)
  rescue StandardError
    nil
  end
end

# One append's share of a source. It has no release of its own, so the end
# of one append's body never lets the caller's stream go.
class ProjectNameBinarySessionSlice < ProjectNameBinarySourceBase
  def initialize(cursor, start, length, type)
    super({ "type" => type })
    @cursor = cursor
    @start = start
    @length = length
  end

  def kind
    "bytes"
  end

  def size
    @length
  end

  def replayable
    @cursor.replayable
  end

  def open(ctx)
    @cursor.read(ctx, @start, @length)
  end
end

# An upload session's driver: send(), token() and resume() of a session
# entity, over the entity's own operations.
class ProjectNameBinarySessions
  S = ProjectNameBinarySession

  def initialize(feature)
    @feature = feature
  end

  def state(entity)
    entity.instance_variable_get(S::STATE) || entity.instance_variable_set(S::STATE, {})
  end

  def driver(entity, sdef)
    {
      "send" => ->(source, opts, ctrl) { send_source(entity, sdef, source, opts, ctrl) },
      "token" => -> { token(entity, sdef) },
      "resume" => ->(token) { resume(entity, sdef, token) },
    }
  end

  # A create of a session entity says where the session is.
  def done(ctx)
    entity = ctx.entity
    result = ctx.result
    return unless ctx.op&.name == "create" && entity.respond_to?(:_binary_session, true) &&
      !result.nil? && result.ok == true
    state = state(entity)
    from = URI.parse(ctx.spec&.url.to_s)
    state["origin"] = ProjectNameUtilities.transfer_origin(from)
    location = ProjectNameUtilities.header_value(result.headers, "location")
    return if location.empty?
    at = from.merge(location)
    state["location"] = at.to_s
    # The session keeps this URL, so its mask outlives the call that met it.
    capability(ctx, { "url" => at.to_s }) if ProjectNameUtilities.transfer_origin(at) != state["origin"]
  rescue URI::Error, ArgumentError
    nil
  end

  def token(entity, sdef)
    state = state(entity)
    record = entity.data_get || {}
    match = {}
    match["id"] = record["id"] unless record["id"].nil?
    # resume() takes no list and no map in a token's match.
    match.merge!((entity.match_get || {}).select { |_name, val| S.scalar?(val) })
    token = {
      "binary$" => S::TOKEN,
      "entity" => entity.get_name,
      "dialect" => sdef["dialect"],
      "match" => match,
      "offset" => S.whole?(state["offset"]) ? state["offset"] : 0,
    }
    size = S.whole?(state["size"]) ? state["size"] : S.whole?(record["size"]) ? record["size"] : nil
    token["size"] = size unless size.nil?
    token["url"] = state["location"] unless state["location"].nil?
    token["sha256"] = state["sha256"] if !state["sha256"].nil? && S.whole?(state["offset"])
    token["refused"] = state["refused"] unless state["refused"].nil?
    capability(root(entity), token)
    token
  end

  def resume(entity, sdef, token)
    ctx = root(entity)
    invalid = ->(why) { ctx.make_error("binary_resume_invalid", "The resume token #{why}.") }
    token = token.transform_keys(&:to_s) if token.is_a?(Hash)
    raise invalid.call("is not an upload session's") unless token.is_a?(Hash) && S::TOKEN == token["binary$"]
    if entity.get_name != token["entity"] || sdef["dialect"] != token["dialect"]
      raise invalid.call("is for another entity or dialect")
    end
    match = token["match"]
    unless match.is_a?(Hash) && match.values.all? { |v| S.scalar?(v) }
      raise invalid.call("names no record")
    end
    if !S.whole?(token["offset"]) || (!token["size"].nil? && !S.whole?(token["size"]))
      raise invalid.call("holds no whole offset and size")
    end
    raise invalid.call("holds an offset past its size") if !token["size"].nil? && token["size"] < token["offset"]
    sha = token["sha256"]
    if !sha.nil? && !(sha.is_a?(String) && sha.match?(S::DIGEST))
      raise invalid.call("holds a digest that is not a SHA-256 value")
    end
    raise invalid.call("is of an upload that was refused: open a new one") unless token["refused"].nil?
    url = nil
    unless token["url"].nil?
      url = begin
        token["url"].is_a?(String) ? URI.parse(token["url"]) : nil
      rescue URI::Error
        nil
      end
      if url.nil? || !%w[http https].include?(url.scheme.to_s.downcase) || url.host.to_s.empty?
        raise invalid.call("holds a session URL that is not http or https")
      end
      raise invalid.call("holds a session URL with credentials in it") unless url.userinfo.nil?
      unless S.reachable?(ctx, S.own_origin?(ctx, entity.get_name, url), url)
        raise invalid.call("holds a session URL on an origin this client does not reach")
      end
    end
    capability(ctx, token)

    fresh = entity.make
    fresh.match_set(match.dup)
    fresh.data_set(match.dup)
    state = state(fresh)
    state["offset"] = token["offset"]
    state["size"] = token["size"]
    state["sha256"] = sha
    state["location"] = url&.to_s
    state["origin"] = url.nil? ? nil : ProjectNameUtilities.transfer_origin(url)
    state["resumed"] = true
    fresh
  end

  def send_source(entity, sdef, source, opts, ctrl)
    ctx = root(entity)
    name = S::PLUGIN[sdef["dialect"]]
    dialect = name.nil? ? nil : @feature.plugins[name]
    if dialect.nil?
      raise ctx.make_error("binary_feature_inactive", "send() needs the binary feature's " \
        "#{name || 'session'} plugin, which this SDK does not have active.")
    end
    raise @feature._denied(ctx, "write") if @feature.options["write"] == false

    state = state(entity)
    origins(ctx, state)

    src = if ProjectNameUtilities.source?(source)
            source
          elsif source.is_a?(String)
            ProjectNameBinary.bytes(source)
          end
    unless !src.nil? && src.respond_to?(:open_at)
      raise ctx.make_error("binary_source_refused", "send() takes bytes, a String or a source " \
        "built by client.binary.")
    end
    cursor = ProjectNameBinarySessionCursor.new(src)
    begin
      run(ctx, entity, sdef, dialect, state, cursor, opts, ctrl)
    ensure
      cursor.release
    end
  end

  private

  def root(entity)
    entity.get_client.get_root_ctx
  end

  def run(ctx, entity, sdef, dialect, state, cursor, opts, ctrl)
    unless state["refused"].nil?
      raise S.conflict(ctx, "ended with HTTP #{state['refused']} and takes no more bytes: open a new one")
    end
    options = @feature.options["session"].is_a?(Hash) ? @feature.options["session"] : {}
    attempts = ProjectNameUtilities.numeric_option(options["attempts"], S::ATTEMPTS, 1)
    chunk = ProjectNameUtilities.numeric_option(S.opt(opts, "chunk"),
      ProjectNameUtilities.numeric_option(options["chunk"], S::CHUNK, 1), 1)
    signals = dialect.key?("complete_of")
    signal = ProjectNameUtilities.binary_opt(ctrl, "signal")

    progress = ProjectNameUtilities.binary_opt(ctrl, "progress")
    last = nil
    attempt = 1
    # A report to the caller never changes the upload it reports on.
    report = lambda do |offset, size, final|
      now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      next unless progress.respond_to?(:call) && (final || last.nil? || S::PROGRESS_INTERVAL <= now - last)
      last = now
      begin
        progress.call({ "slot" => "", "direction" => "write", "count" => offset, "total" => size,
          "attempt" => attempt, "restarted" => 1 < attempt })
      rescue StandardError
        nil
      end
    end

    first = offset_read(ctx, entity, sdef, dialect, ctrl)
    known = [S.opt(opts, "size"), cursor.source.size, state["size"], first["size"]].select { |n| S.whole?(n) }
    if known.empty?
      raise ctx.make_error("binary_source_refused", "send() needs the size of what it sends: give " \
        "a source that knows it, or the size option.")
    end
    size = known.first
    if known.any? { |n| n != size }
      raise state["resumed"] == true ?
        ctx.make_error("binary_resume_invalid", "The source is not the file the session holds: " \
          "their sizes differ.") :
        ctx.make_error("binary_source_refused", "The source's size, the size option and the " \
          "session's size do not agree.")
    end
    raise S.conflict(ctx, "answered an offset past the size of the upload") if size < first["offset"]
    limit = first["limit"]
    unless limit.nil?
      if limit < S::APPEND_FLOOR && limit < size - first["offset"]
        raise S.conflict(ctx, "limits an append to #{limit} bytes, below the least this SDK " \
          "sends (#{S::APPEND_FLOOR})")
      end
      chunk = [chunk, limit].min
    end
    state["size"] = size

    verify(ctx, state, cursor, first["offset"])
    cursor.check_empty(ctx)

    offset = first["offset"]
    acked = offset
    sent = offset
    failures = 0
    rewinds = 0
    complete = false

    # An offset the server states: whole, within what was sent and the size;
    # one behind what it acknowledged is a rewind, which no later success
    # forgives.
    stated = lambda do |told|
      raise S.unfit(ctx) if told == ProjectNameUtilities::UNFIT
      if !S.whole?(told) || size < told || [sent, acked].max < told
        raise S.conflict(ctx, "answered an offset past the bytes sent or the size of the upload")
      end
      if told < acked
        rewinds += 1
        if attempts <= rewinds
          raise S.conflict(ctx, "moved its offset back behind bytes it had acknowledged, more " \
            "often than the attempts option allows")
        end
      end
      acked = [acked, told].max
      told
    end
    # The server's word completes an upload at its last byte, and refuses one before it.
    judge = lambda do |said|
      if said == true && offset < size
        raise S.conflict(ctx, "marked the upload complete before its last byte")
      end
      complete = offset == size && (!signals || said == true)
    end
    settle = lambda do |at|
      offset = at
      state["offset"] = at
      prefix = cursor.prefix
      state["sha256"] = !prefix.nil? && prefix.settle(ctx, cursor, at) ? prefix.digest : nil
      cursor.prefix = nil if state["sha256"].nil?
    end
    reread = lambda do
      read = offset_read(ctx, entity, sdef, dialect, ctrl)
      settle.call(stated.call(read["offset"]))
      judge.call(read["complete"])
    end
    judge.call(first["complete"])

    until complete
      length = [chunk, size - offset].min
      finish = offset + length
      final = finish == size
      sent = [sent, finish].max
      transfer = transfer(dialect, "append", dialect["append_headers"].call(offset, length, final))
      failed = nil
      begin
        append(entity, sdef, transfer, cursor, offset, length, ctrl)
      rescue StandardError => e
        failed = e
      end
      answer = transfer["session"]["answer"] || {}

      unless failed.nil?
        code = failed.respond_to?(:code) ? failed.code : nil
        raise failed if code == "request_aborted" || ProjectNameControl.cancelled?(signal)
        status = failed.respond_to?(:status) ? failed.status.to_i : -1
        # The upload is whole, and what it was for refused it: no append changes that.
        if 400 <= status && signals && dialect["complete_of"].call(answer) == true
          state["refused"] = status
          raise failed
        end
        raise S.gone(ctx, status) if [404, 410].include?(status)
        unless cursor.replayable
          cursor.failed = true
          raise failed if code == "binary_source_spent"
          raise S.spent(ctx)
        end
        failures += 1
        attempt += 1
        raise failed if attempts <= failures
        reread.call
        next
      end

      moved = dialect["offset_of"].call(answer)
      confirms = signals ? dialect["complete_of"].call(answer) : nil
      # An answer that says only whether the upload is complete took the whole append.
      moved = finish if moved.nil? && !final && !confirms.nil?
      if moved.nil?
        raise S.conflict(ctx, "answered an append without the offset it reached") unless signals && final
        if confirms != true
          reread.call
          raise S.conflict(ctx, "did not confirm the upload complete") unless complete
          break
        end
        moved = size
      end
      was = offset
      settle.call(stated.call(moved))
      judge.call(true) if confirms == true
      if final && offset == size
        if !signals || confirms != false
          complete = true
        else
          reread.call
          raise S.conflict(ctx, "did not confirm the upload complete") unless complete
        end
      elsif offset <= was
        failures += 1
        attempt += 1
        if attempts <= failures
          raise S.conflict(ctx, "took no bytes of an append, more often than the attempts " \
            "option allows")
        end
        next
      else
        failures = 0
      end
      report.call(offset, size, false)
    end

    report.call(offset, size, true)
    entity
  end

  # A source that can be read from its start must begin with the bytes the
  # session already holds, as far as a digest of them was kept.
  def verify(ctx, state, cursor, offset)
    cursor.prefix = ProjectNameBinarySessionPrefix.new
    if !state["sha256"].nil? && S.whole?(state["offset"]) && cursor.replayable
      if !cursor.prefix.settle(ctx, cursor, state["offset"]) || state["sha256"] != cursor.prefix.digest
        raise ctx.make_error("binary_resume_invalid", "The source is not the file the session " \
          "holds: its first #{state['offset']} bytes differ.")
      end
    end
    state["offset"] = offset
    state["sha256"] = cursor.prefix.settle(ctx, cursor, offset) ? cursor.prefix.digest : nil
    cursor.prefix = nil if state["sha256"].nil?
  end

  # A session URL is a capability and no request follows it. One on another
  # origin refuses the session unless the hosts option names its host.
  def origins(ctx, state)
    return if state["location"].nil?
    uri = URI.parse(state["location"])
    return if S.reachable?(ctx, ProjectNameUtilities.transfer_origin(uri) == state["origin"], uri)
    raise ctx.make_error("binary_redirect_refused", "The upload session is on another origin, " \
      "which no append reaches unless the binary feature's hosts option names it.")
  end

  def capability(ctx, token)
    add = ctx.respond_to?(:utility) && ctx.utility ? ctx.utility.clean_add : nil
    return unless add.respond_to?(:call)
    unless token["url"].nil?
      ProjectNameUtilities.capability_forms(ctx, URI.parse(token["url"])).each { |form| add.call(ctx, form) }
    end
    (token["match"] || {}).each_value { |value| add.call(ctx, value) if value.is_a?(String) }
  end

  def transfer(dialect, phase, headers)
    transfer = @feature._session_transfer
    transfer["session"] = { "dialect" => dialect["dialect"], "phase" => phase, "headers" => headers }
    transfer
  end

  # The caller's control for one run of an operation, less its progress,
  # which only send() reports to.
  def call_ctrl(ctrl, transfer)
    (ctrl.is_a?(Hash) ? ctrl : {}).merge("progress" => nil, "transfer" => transfer)
  end

  def offset_read(ctx, entity, sdef, dialect, ctrl)
    transfer = transfer(dialect, "offset", dialect["offset_headers"].call)
    begin
      entity.public_send(sdef["offset"], {}, call_ctrl(ctrl, transfer))
    rescue StandardError => e
      status = e.respond_to?(:status) ? e.status.to_i : -1
      raise S.gone(ctx, status) if [404, 410].include?(status)
      raise
    end
    answer = transfer["session"]["answer"] || {}
    record = entity.data_get || {}
    told = dialect["offset_of"].call(answer)
    given = dialect["size_of"].call(answer)
    raise S.unfit(ctx) if told == ProjectNameUtilities::UNFIT || given == ProjectNameUtilities::UNFIT
    {
      "offset" => told.nil? ? (S.whole?(record["offset"]) ? record["offset"] : 0) : told,
      "size" => given.nil? ? (S.whole?(record["size"]) ? record["size"] : nil) : given,
      "limit" => dialect.key?("limit_of") ? dialect["limit_of"].call(answer) : nil,
      "complete" => dialect.key?("complete_of") ? dialect["complete_of"].call(answer) : nil,
    }
  end

  def append(entity, sdef, transfer, cursor, offset, length, ctrl)
    body = cursor.slice(offset, length)
    transfer["total"] = length
    entity.public_send(sdef["append"], { ProjectNameUtilities::RAW_BODY => body }, call_ctrl(ctrl, transfer))
  end
end

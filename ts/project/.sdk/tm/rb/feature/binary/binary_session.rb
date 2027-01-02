# ProjectName SDK binary feature: upload sessions
#
# send() is a loop that reads the offset and appends from it in chunks,
# whichever way the session is reached; the dialect's plugin, read from the
# feature's plugin table, says what goes on the wire.
require 'digest'
require 'json'
require 'uri'
require_relative '../../core/control'
require_relative '../../utility/binary'
require_relative '../../utility/media'
require_relative '../../utility/option'
require_relative '../../utility/transfer'
require_relative '../../utility/origin'
require_relative '../../utility/plain'
require_relative '../../utility/prepare_headers'

module ProjectNameBinarySession
  PLUGIN = {
    "tus" => "session-tus", "ietf" => "session-rufh",
    "graph" => "session-graph", "google" => "session-google",
  }.freeze
  # An upload in parts is reached by its entity's operations alone, and never at a link.
  PARTS = "parts"
  PARTS_PLUGIN = "session-parts"
  CHUNK = 8388608
  ATTEMPTS = 5
  TOKEN = "session"
  # The least a server may hold an append to while more than that is left.
  APPEND_FLOOR = 1024
  DIGEST = %r{\A[A-Za-z0-9+/]{43}=\z}
  # The refusals that say how long to wait before another request.
  WAITED = [429, 503].freeze
  # The SDK's own refusals, which another request would meet again.
  REFUSAL = /\A(binary|cost|fetch|hmac|spec|url)_/.freeze
  # Begins the path of a value that stands in a header of the answer.
  HEADER = "header:"
  # What a control says of its own call alone.
  OWN_CTRL = %w[accept explain progress].freeze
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

  # The HTTP status that an error states, -1 for none.
  def self.status_of(err)
    err.respond_to?(:status) ? err.status.to_i : -1
  end

  # `sent` says that the file's last bytes went to the session before.
  def self.gone(ctx, status, sent)
    err = ctx.make_error("binary_session_expired", "The upload session is gone (HTTP #{status}): " \
      "it expired or was abandoned; open a new one." + (sent ? " The last bytes of the file had " \
      "been sent to it, so the file may have arrived." : ""))
    err.status = status
    err
  end

  def self.unfit(ctx)
    conflict(ctx, "answered no offset that can be read, or an offset or a length that does not fit " \
      "a safe integer")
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

  def self.header_map(headers)
    (headers.is_a?(Hash) ? headers : {}).to_h { |name, value| [name.to_s.downcase, value.to_s] }
  end

  # The value at a path of an answer: in its record, or among its headers.
  def self.value_at(path, record, headers)
    return nil if !path.is_a?(String) || path.empty?
    if path.start_with?(HEADER)
      value = ProjectNameUtilities.header_value(headers, path.delete_prefix(HEADER).downcase)
      return value.empty? ? nil : value
    end
    path.split(".", -1).reduce(record) { |at, name| member(at, name) }
  end

  def self.member(at, name)
    return at[name.to_i] if at.is_a?(Array) && name.match?(/\A\d+\z/)
    at.is_a?(Hash) ? opt(at, name) : nil
  end

  def self.key_header(ctx)
    named = ProjectNameUtilities.feature_option(ctx, "idempotency", "header").to_s
    named.empty? ? "Idempotency-Key" : named
  end

  # What the caller's control says to a call that the SDK makes for another one:
  # all but what is that one's own, such as its idempotency key.
  def self.inner_ctrl(ctx, ctrl)
    passed = (ctrl.is_a?(Hash) ? ctrl : {}).reject { |name, _| ProjectNameControl::HEARD.equal?(name) }
    passed = ProjectNameUtilities.text_keys(passed).reject { |name, _| OWN_CTRL.include?(name) }
    unless passed["headers"].nil?
      passed["headers"] = (ProjectNameUtilities.name_map(passed["headers"]) || {}).dup
      ProjectNameUtilities.drop_headers(passed["headers"], [key_header(ctx).downcase])
    end
    passed
  end

  # An instance with an entity's record and match, which a call changes in its place.
  def self.copy_of(entity)
    copy = entity.make
    %i[@_data @_match].each do |held|
      copy.instance_variable_set(held, ProjectNameStruct.clone(entity.instance_variable_get(held)))
    end
    copy
  end

  # The record a session transfer's answer leaves for the driver.
  def self.answer(transfer, headers)
    session = transfer.is_a?(Hash) ? transfer["session"] : nil
    session["answer"] = header_map(headers) if session.is_a?(Hash)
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
    if offset == @at
      @run = @base.dup
      @run_at = offset
      return true
    end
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
  # Each of `taps` takes every byte once and in order, however often it is read.
  attr_reader :source
  attr_accessor :prefix, :failed, :taps

  def initialize(source)
    @source = source
    @taps = []
    @tapped = 0
    @held = nil
    @held_at = 0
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
    ProjectNameBinarySessionSlice.new(self, start, length, { "name" => @source.name, "type" => @source.type })
  end

  # The bytes of one append, which are kept until those of another are asked for.
  def hold(ctx, start, length)
    if !@held.nil? && start == @held_at && length == @held.bytesize
      @prefix&.feed(start, @held)
      return @held
    end
    @held = nil
    bytes = String.new(capacity: length, encoding: Encoding::BINARY)
    read(ctx, start, length).each { |chunk| bytes << chunk } if 0 < length
    @held_at = start
    @held = bytes
  end

  # Whether an append from this offset can be made again.
  def again?(at)
    replayable || (!@held.nil? && [@held_at, @held_at + @held.bytesize].include?(at))
  end

  # The digest of the bytes before an offset, for as long as one can be kept.
  def settled(ctx, at)
    @prefix = nil unless !@prefix.nil? && @prefix.settle(ctx, self, at)
    @prefix&.digest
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
            feed(start + length - left, part)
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
          feed(@at, chunk)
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

  private

  def feed(at, chunk)
    @prefix&.feed(at, chunk)
    finish = at + chunk.bytesize
    return unless at <= @tapped && @tapped < finish
    fresh = chunk.byteslice((@tapped - at)..)
    @taps.each { |tap| tap.update(fresh) }
    @tapped = finish
  end
end

# One append's share of a source. It has no release of its own, so the end
# of one append's body never lets the caller's stream go.
class ProjectNameBinarySessionSlice < ProjectNameBinarySourceBase
  def initialize(cursor, start, length, opts)
    super(opts)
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

# How the loop reaches a session. `offset` answers { offset, size, limit,
# complete, own }: the offset is `own` where the SDK counted it, which says
# nothing of a lost answer. `append` answers { offset, complete, err, after }: a
# refusal, and the time that the refusal asks to wait.
class ProjectNameBinarySessionWay
  # The context and the call that the loop runs for, and whether the dialect
  # says when an upload is complete.
  attr_reader :ctx, :call_name, :signals

  # Each append but the last is a multiple of `grain`, and none is over `most`.
  def grain
    1
  end

  def most
    nil
  end

  # False where the dialect has no empty append.
  def empty
    true
  end

  # The size of each append but the last, where the way has a say in it.
  def cut(_size, _chunk)
    nil
  end

  # Told of each offset that the loop goes on from.
  def keep(_state); end
end

# A session reached by its entity's own operations, each request one run of the
# pipeline; the dialect's plugin says what goes on the wire.
class ProjectNameBinaryEntityWay < ProjectNameBinarySessionWay
  S = ProjectNameBinarySession
  UNFIT = ProjectNameUtilities::UNFIT

  def initialize(feature, entity, sdef, dialect, ctrl = nil)
    super()
    @feature = feature
    @entity = entity
    @def = sdef
    @dialect = dialect
    @ctrl = ctrl
    @ctx = entity.get_client.get_root_ctx
    @call_name = "send()"
    @signals = dialect.key?("complete_of")
  end

  def offset
    transfer = transfer("offset", @dialect["offset_headers"].call)
    @entity.public_send(@def["offset"], {}, passed(transfer))
    answer = transfer["session"]["answer"] || {}
    record = @entity.data_get || {}
    told = @dialect["offset_of"].call(answer)
    stated = @dialect["size_of"].call(answer)
    raise S.unfit(@ctx) if UNFIT == told || UNFIT == stated
    {
      "offset" => told.nil? ? whole(record["offset"]) || 0 : told,
      "size" => stated.nil? ? whole(record["size"]) : stated,
      "limit" => @dialect["limit_of"]&.call(answer),
      "complete" => @dialect["complete_of"]&.call(answer),
    }
  end

  def append(cursor, offset, length, final)
    transfer = transfer("append", @dialect["append_headers"].call(offset, length, final))
    transfer["total"] = length
    err = nil
    begin
      @entity.public_send(@def["append"], { ProjectNameUtilities::RAW_BODY => cursor.slice(offset, length) },
        passed(transfer))
    rescue StandardError => e
      err = e
    end
    answer = transfer["session"]["answer"] || {}
    {
      "offset" => @dialect["offset_of"].call(answer), "complete" => @dialect["complete_of"]&.call(answer),
      "err" => err, "after" => answer["retry-after"],
    }
  end

  private

  def whole(n)
    S.whole?(n) ? n : nil
  end

  def passed(transfer)
    (@ctrl.is_a?(Hash) ? @ctrl : {}).merge("progress" => nil, "transfer" => transfer)
  end

  def transfer(phase, headers)
    transfer = @feature._session_transfer
    transfer["session"] = { "dialect" => @dialect["dialect"], "phase" => phase, "headers" => headers }
    transfer
  end
end

# An upload session's driver: send() is a loop that reads the offset and
# appends from it in chunks, whichever way the session is reached.
class ProjectNameBinarySessions
  S = ProjectNameBinarySession

  def initialize(feature)
    @feature = feature
  end

  def state(entity)
    entity.instance_variable_get(S::STATE) || keep(entity, {})
  end

  def driver(entity, sdef)
    {
      "send" => ->(source, opts, ctrl) { send_source(entity, sdef, source, opts, ctrl) },
      "token" => -> { token(entity, sdef) },
      "resume" => ->(token) { resume(entity, sdef, token) },
    }
  end

  # A call that is one of a loop's says what it was answered, and a create of a
  # session entity where the session is.
  def done(ctx)
    result = ctx.result
    ctx.ctrl.heard&.merge!({
      "sent" => !ctx.out["fetchdef"].nil?, "status" => result&.status, "record" => result&.resdata,
      "headers" => S.header_map(ctx.response&.headers),
    })
    entity = ctx.entity
    return if !entity.respond_to?(:_binary_session, true) || result.nil? || result.ok != true
    if S::PARTS == (ctx.config || {}).dig("entity", entity.get_name, "session", "dialect")
      parts = @feature.plugins[S::PARTS_PLUGIN]
      keep(entity, parts["found"].call(ctx, state(entity))) unless parts.nil?
    elsif ctx.op&.name == "create"
      located(ctx, state(entity))
    end
  end

  def token(entity, sdef)
    state = state_of(entity, sdef, "token()")
    if S::PARTS == sdef["dialect"]
      made = spoken(entity, sdef, "token()")["token"].call(entity, state)
      capability(root(entity), { "match" => { "key" => made["key"] } })
      return { "binary$" => S::TOKEN, "entity" => entity.get_name, "dialect" => sdef["dialect"] }
          .merge(made["token"])
    end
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
    if token.key?("slot")
      raise invalid.call("is a binary slot's: give it to the slot's put() as its resume option")
    end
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
    if S::PARTS == sdef["dialect"]
      taken = spoken(entity, sdef, "resume()")["resume"].call(entity, token, invalid)
      capability(ctx, { "match" => { "key" => taken["key"] } })
      keep(taken["next"], taken["state"])
      return taken["next"]
    end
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
    dialect = spoken(entity, sdef, "send()")
    raise @feature._denied(ctx, "write") if @feature.options["write"] == false

    state = state_of(entity, sdef, "send()")
    origins(ctx, state)

    src = ProjectNameUtilities.as_source(source)
    unless src.respond_to?(:open_at)
      raise ctx.make_error("binary_source_refused", "send() takes bytes, a String or a source " \
        "built by client.binary.")
    end
    unless state["answer"].nil?
      ProjectNameBinarySessionCursor.new(src).release
      return state["answer"]
    end
    transfer = @feature._session_transfer(ctrl)
    way = if S::PARTS == sdef["dialect"]
            dialect["way"].call({ "feature" => @feature, "entity" => entity, "state" => state, "source" => src,
              "transfer" => transfer, "ctrl" => ctrl })
          else
            ProjectNameBinaryEntityWay.new(@feature, entity, sdef, dialect, ctrl)
          end
    drive(way, state, src, transfer, opts, ctrl)
    transfer["tick"].call(true)
    state["answer"].nil? ? entity : state["answer"]
  end

  # Sends a source to a session, however it is reached, and lets the source go.
  def drive(way, state, source, transfer, opts = nil, ctrl = nil)
    cursor = ProjectNameBinarySessionCursor.new(source)
    run(way, state, cursor, transfer, opts, ctrl)
  ensure
    cursor&.release
  end

  private

  def root(entity)
    entity.get_client.get_root_ctx
  end

  def keep(entity, state)
    entity.instance_variable_set(S::STATE, state)
  end

  # An upload in parts counts for itself, and its plugin says of which record.
  def state_of(entity, sdef, what)
    state = state(entity)
    return state unless S::PARTS == sdef["dialect"]
    keep(entity, spoken(entity, sdef, what)["counted"].call(entity, state))
  end

  def spoken(entity, sdef, what)
    name = S::PARTS == sdef["dialect"] ? S::PARTS_PLUGIN : S::PLUGIN[sdef["dialect"]]
    dialect = name.nil? ? nil : @feature.plugins[name]
    return dialect unless dialect.nil?
    raise root(entity).make_error("binary_feature_inactive", "#{what} needs the binary feature's " \
      "#{name || 'session'} plugin, which this SDK does not have active.")
  end

  def located(ctx, state)
    from = URI.parse(ctx.spec&.url.to_s)
    state["origin"] = ProjectNameUtilities.transfer_origin(from)
    location = ProjectNameUtilities.header_value(ctx.result.headers, "location")
    return if location.empty?
    at = ProjectNameUtilities.joined(from, location)
    state["location"] = at.to_s
    # The session keeps this URL, so its mask outlives the call that met it.
    capability(ctx, { "url" => at.to_s }) if ProjectNameUtilities.transfer_origin(at) != state["origin"]
  rescue URI::Error, ArgumentError
    nil
  end

  # The transfer is the whole upload's: what it has moved is what was acknowledged.
  def run(way, state, cursor, transfer, opts, ctrl)
    ctx = way.ctx
    signals = way.signals
    signal = ProjectNameUtilities.binary_opt(ctrl, "signal")
    unless state["refused"].nil?
      raise S.conflict(ctx, "ended with HTTP #{state['refused']} and takes no more bytes: open a new one")
    end
    options = @feature.options["session"].is_a?(Hash) ? @feature.options["session"] : {}
    attempts = ProjectNameUtilities.numeric_option(options["attempts"], S::ATTEMPTS, 1)
    chunk = ProjectNameUtilities.numeric_option(S.opt(opts, "chunk"),
      ProjectNameUtilities.numeric_option(options["chunk"], S::CHUNK, 1), 1)

    # Whether the session may hold the file's last bytes: they were sent to it.
    tail = S.whole?(state["size"], 1) && state["size"] == state["offset"]
    read = lambda do
      way.offset
    rescue StandardError => e
      status = S.status_of(e)
      raise [404, 410].include?(status) ? S.gone(ctx, status, tail) : e
    end

    first = read.call
    known = [S.opt(opts, "size"), cursor.source.size, state["size"], first["size"]].select { |n| S.whole?(n) }
    if known.empty?
      raise ctx.make_error("binary_source_refused", "#{way.call_name} needs the size of what it " \
        "sends: give a source that knows it, or the size option.")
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
    chunk = [chunk, way.most].compact.min
    chunk = way.cut(size, chunk) || [way.grain, chunk - chunk % way.grain].max
    state["size"] = size

    verify(ctx, state, cursor, first["offset"])
    cursor.check_empty(ctx)
    way.keep(state)

    offset = first["offset"]
    acked = offset
    sent = offset
    attempt = 1
    failures = 0
    rewinds = 0
    complete = false
    refusal = nil
    counted = -> { transfer.merge!("count" => offset, "total" => size, "attempt" => attempt) }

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
      digest = cursor.settled(ctx, at)
      offset = at
      state.merge!("offset" => at, "sha256" => digest)
      way.keep(state)
    end
    reread = lambda do
      again = read.call
      settle.call(stated.call(again["offset"]))
      judge.call(again["complete"])
      tail = offset == size || (again["own"] == true && tail)
    end
    judge.call(first["complete"])

    until complete
      length = [chunk, size - offset].min
      if length.zero? && way.empty == false
        raise refusal || S.conflict(ctx, "holds the whole file and has not completed it")
      end
      finish = offset + length
      final = finish == size
      before = tail
      tail ||= final
      sent = [sent, finish].max
      said = way.append(cursor, offset, length, final)
      failed = said["err"]
      confirms = said["complete"]

      unless failed.nil?
        code = failed.respond_to?(:code) ? failed.code : nil
        raise failed if code == "request_aborted" || ProjectNameControl.cancelled?(signal)
        status = S.status_of(failed)
        # The upload is whole, and what it was for refused it: no append changes that.
        if 400 <= status && confirms == true
          state["refused"] = status
          raise failed
        end
        raise S.gone(ctx, status, before) if [404, 410].include?(status)
        unless cursor.again?(offset)
          cursor.failed = true
          raise failed if code == "binary_source_spent"
          raise S.spent(ctx)
        end
        failures += 1
        attempt += 1
        raise failed if attempts <= failures
        refusal = 400 <= status ? failed : nil
        wait(ctx, status, said["after"], signal)
        reread.call
        next
      end

      moved = said["offset"]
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
      counted.call["tick"].call(false)
    end
    counted.call
  end

  # The time that a refusal names passes before the session is asked again, by a
  # request that fails at once where the call was given up on.
  def wait(ctx, status, after, signal)
    return unless S::WAITED.include?(status)
    asked = ProjectNameUtilities.retry_after_ms(after.to_s, (Time.now.to_f * 1000).to_i)
    @feature._pause(ctx, asked, signal) unless asked.nil?
  rescue ProjectNameError
    nil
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
    state.merge!("offset" => offset, "sha256" => cursor.settled(ctx, offset))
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
end

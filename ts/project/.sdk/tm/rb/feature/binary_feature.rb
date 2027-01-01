# ProjectName SDK binary feature
#
# Moves an entity's bytes through its binary handle: ranges, conditional
# requests, verified downloads into memory or a plugin's sink, uploads from
# any source, progress and cancellation. Each call is one run of the
# entity's own operation. The plugins (stream, fs, digest, resume and the
# session dialects) are read from the config's plugin table, never required
# here, so a trimmed one leaves nothing behind. An upload session's driver is
# the feature's own.

require 'json'
require 'weakref'
require_relative 'base_feature'
require_relative '../utility/binary'
require_relative '../utility/media'
require_relative '../utility/transfer'
require_relative '../utility/option'
require_relative 'binary/binary_session'

class ProjectNameBinaryFeature < ProjectNameBaseFeature
  PROGRESS_INTERVAL = 0.1
  # What the last transfer of each slot recorded is kept on the entity, so
  # that it lives exactly as long as the entity does: a weak map would hold
  # the record itself weakly too, and lose it at a collection.
  INFO = :@_binary_info
  # By slot, its token's holder and what of it is that slot's own, held as the
  # record is. Each slot that keeps the same upload session shares one holder:
  # what ends the session empties it.
  TOKENS = :@_binary_tokens
  DIGESTS = ["sha-512", "sha-256"].freeze
  DIGEST_VALUE = %r{\A:(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=|[A-Za-z0-9+/]{4}):\z}
  MAX_BUFFER = 16777216
  MAX_BYTES = 1073741824
  ATTEMPTS = 5
  # Controls (C0, C1), line and paragraph separators, format characters (the
  # bidirectional and zero-width ones among them), and the characters a file
  # system reserves.
  UNSAFE_NAME = /[\u0000-\u001f\u007f-\u009f\u2028\u2029\p{Cf}:*?"<>|]/

  def initialize
    super
    @version = "0.1.0"
    @name = "binary"
    @active = false
    @options = {}
    @plugins = {}
    @mine = ObjectSpace::WeakMap.new
    @open = {}
    @lock = Mutex.new
    @sessions = ProjectNameBinarySessions.new(self)
  end

  attr_reader :plugins, :options, :sessions

  def init(ctx, options)
    @options = options.is_a?(Hash) ? options : {}
    @active = @options["active"] == true
    table = defined?(ProjectNameConfig::FEATURE_PLUGINS) ? ProjectNameConfig::FEATURE_PLUGINS : {}
    @plugins = {}
    (table[@name] || []).each { |plugin| @plugins[plugin["name"]] = plugin }
    ctx.client._binary = self if @active && ctx.client.respond_to?(:_binary=)
  end

  SOURCES = { "stream" => "stream", "path" => "fs", "link" => "indirect", "abort" => "indirect" }.freeze

  # What an active plugin adds to the client's `binary`.
  def source(kind)
    plugin = @plugins[SOURCES[kind]]
    plugin.nil? ? nil : plugin[kind == "abort" ? "abort" : "source"]
  end

  # How an upload session at a link is spoken, where this SDK has its dialect.
  def _spoken(dialect)
    plugin = @plugins[ProjectNameBinarySession::PLUGIN[dialect]]
    plugin.nil? ? nil : plugin["link"]
  end

  # An upload session entity's driver: send(), token() and resume().
  def session(entity, sdef)
    @sessions.driver(entity, sdef)
  end

  # A transfer record of this feature's, for a session or one of its requests.
  def _session_transfer(ctrl = nil)
    make_transfer({ "slot" => "", "direction" => "write" }, nil, ctrl)
  end

  def _denied(ctx, way)
    denied(ctx, way)
  end

  def info(entity, slot)
    found = (entity.instance_variable_get(INFO) || {})[slot]
    found.nil? ? nil : Marshal.load(Marshal.dump(found))
  end

  def token(entity, slot)
    found = (entity.instance_variable_get(TOKENS) || {})[slot]
    token = found.nil? ? nil : found["kept"]["token"]
    token.nil? ? nil : JSON.parse(JSON.generate(token.merge(found["own"]).compact))
  end

  # The slot's last kept partial, a convenience: the call that kept it also
  # has it on its error.
  def _keep_token(entity, slot, token, kept = {}, own = {})
    kept["token"] = token
    slots = entity.instance_variable_get(TOKENS) || {}
    slots[slot] = { "kept" => kept, "own" => own }
    entity.instance_variable_set(TOKENS, slots)
  end

  # An upload session's token, which its URL alone finds again. One that is
  # `begun`, so of bytes that this call has not sent, gives way to any that is
  # there, which may hold their digest. A holder that no slot has any more is let
  # go as the next session opens.
  def _keep_session(entity, slot, token, begun = false)
    url = token["url"]
    kept = @lock.synchronize do
      held = open_session(url)
      if held.nil?
        @open.delete_if { |_url, ref| !ref.weakref_alive? }
        held = {}
        @open[url] = WeakRef.new(held)
      end
      held
    end
    _keep_token(entity, slot, begun && !kept["token"].nil? ? kept["token"] : token, kept,
      { "entity" => token["entity"], "slot" => slot, "match" => token["match"], "completes" => token["completes"] })
  end

  def _drop_session(url)
    @lock.synchronize do
      kept = open_session(url)
      kept["token"] = nil unless kept.nil?
      @open.delete(url)
    end
  end

  # A call forgets the slot's token only when it is that call's own partial.
  def _drop_token(entity, slot, part)
    slots = entity.instance_variable_get(TOKENS)
    found = slots.nil? ? nil : slots[slot]
    slots.delete(slot) if !found.nil? && found["kept"]["token"].is_a?(Hash) && found["kept"]["token"]["part"] == part
  end

  # The checks of a first answer, for the resume plugin's restart.
  def _expect(ctx, response, transfer, mode)
    expected(ctx, response, transfer, mode)
  end

  # The name a server gives a file, made safe to join to a directory: its
  # base name, without control or reserved characters, never a dotfile, `.`
  # or `..`.
  def self.safe_name(name)
    return nil unless name.is_a?(String)
    name = name.dup.force_encoding(Encoding::UTF_8)
    return nil unless name.valid_encoding?
    base = name.split(/[\\\/]/, -1).last.to_s
    base = base.gsub(UNSAFE_NAME, "").sub(/\A\.+/, "").sub(/[. ]+\z/, "")
    return nil if base.gsub(/[[:space:].]/, "").empty?
    base = "_" + base if base.match?(/\A(con|prn|aux|nul|com[0-9]|lpt[0-9])(\.|\z)/i)
    ProjectNameUtilities.cut_utf8(base, 255)
  end

  # The parameters after a Content-Disposition type, by lowercased name: each
  # value a token or a quoted string, so a quoted value never holds a
  # parameter. The first of a repeated name counts.
  def self.disposition_params(header)
    params = {}
    at = header.index(";")
    until at.nil?
      eq = header.index("=", at + 1)
      semi = header.index(";", at + 1)
      break if eq.nil?
      if !semi.nil? && semi < eq
        at = semi
        next
      end
      name = header[(at + 1)...eq].strip.downcase
      i = eq + 1
      i += 1 while header[i] == " " || header[i] == "\t"
      value = +""
      if header[i] == '"'
        i += 1
        while i < header.length && header[i] != '"'
          i += 1 if header[i] == "\\" && i + 1 < header.length
          value << header[i]
          i += 1
        end
        at = header.index(";", i)
      else
        at = header.index(";", i)
        value = header[i...(at.nil? ? header.length : at)].to_s.strip
      end
      params[name] = value unless params.key?(name)
    end
    params
  end

  # RFC 6266: an extended `filename*` wins over a plain `filename`. An
  # extended value that does not decode to UTF-8 is no name.
  def self.disposition_name(header)
    text = header.to_s
    text = text.dup.force_encoding(Encoding::UTF_8)
    return nil unless text.valid_encoding?
    params = disposition_params(text)
    ext = params["filename*"].to_s.match(/\Autf-8'[^']*'(.*)\z/im)
    unless ext.nil?
      encoded = ext[1]
      unless encoded.match?(/%(?![0-9A-Fa-f]{2})/)
        decoded = encoded.gsub(/%([0-9A-Fa-f]{2})/) { Regexp.last_match(1).hex.chr }.force_encoding(Encoding::UTF_8)
        return safe_name(decoded) if decoded.valid_encoding?
      end
    end
    safe_name(params["filename"])
  end

  # Digest fields: the strongest SHA-2 digest offered, if any. An offered
  # SHA-2 value that is not `:<base64>:` fails closed: it is answered as
  # invalid, never as no digest. The last of a repeated key counts.
  def self.offered_digest(header)
    found = {}
    header.to_s.split(",").each do |item|
      m = item.match(/\A\s*([a-z0-9-]+)\s*=\s*(.*?)\s*\z/i)
      found[m[1].downcase] = m[2] unless m.nil?
    end
    offered = DIGESTS.select { |alg| found.key?(alg) }
    bad = offered.find { |alg| !found[alg].match?(DIGEST_VALUE) }
    return { "algorithm" => bad, "value" => "", "invalid" => true } unless bad.nil?
    algorithm = offered.first
    algorithm.nil? ? nil : { "algorithm" => algorithm, "value" => found[algorithm][1...-1] }
  end

  def self.range_header(range)
    return "bytes=-#{range['last']}" unless range["last"].nil?
    "bytes=#{range['start']}-#{range['start'] + range['length'] - 1}"
  end

  def self.valid_range?(range)
    safe = ProjectNameUtilities::MAX_SAFE
    whole = ->(n, min) { n.is_a?(Integer) && min <= n && n <= safe }
    return false unless range.is_a?(Hash)
    (whole.call(range["last"], 1) && range["start"].nil? && range["length"].nil?) ||
      (whole.call(range["start"], 0) && whole.call(range["length"], 1) && range["last"].nil? &&
        range["start"] <= safe - range["length"] + 1)
  end

  # Every chunk of a response body, as bytes: from its reader where it has one.
  def self.body_chunks(response)
    stream = response.respond_to?(:stream) ? response.stream : nil
    body = response.respond_to?(:body) ? response.body : nil
    Enumerator.new do |out|
      if !stream.nil? && stream.respond_to?(:each) && !stream.is_a?(String)
        stream.each { |chunk| out << ProjectNameUtilities.to_bytes(chunk) }
      elsif !stream.nil? && stream.respond_to?(:read)
        while (piece = stream.read(65536)) && !piece.empty?
          out << ProjectNameUtilities.to_bytes(piece)
        end
      elsif body.is_a?(String)
        out << body.b
      elsif !body.nil?
        out << ProjectNameUtilities.to_bytes(body.to_s)
      end
    end
  end

  def self.cancel_body(response)
    reader = response.respond_to?(:stream) && !response.stream.nil? ? response.stream : response&.body
    reader.close if !reader.is_a?(String) && reader.respond_to?(:close)
  rescue StandardError
    nil
  end

  # A stream() completes its operation before it is read, so a failure while
  # it is read takes the operation's prefix here, as any other call's does.
  def self.reported(ctx, chunks)
    name = ctx.op.respond_to?(:name) ? ctx.op.name.to_s : ""
    prefix = "ProjectNameSDK: #{name.empty? || name == '_' ? 'unknown operation' : name}: "
    Enumerator.new do |out|
      chunks.each { |chunk| out << chunk }
    rescue ProjectNameError => e
      e.msg = prefix + e.msg.to_s unless e.msg.to_s.start_with?(prefix)
      raise e
    end
  end

  # Of a link the caller gave: nothing else could find its file again.
  def self.url_of(entity)
    entity.respond_to?(:_url) ? entity._url : nil
  end

  # An upload whose body went from memory counts its bytes as sent once the
  # answer arrives, before anything records the count.
  def self.sent(transfer)
    return unless transfer["attempt"] == 0
    transfer["attempt"] = 1
    transfer["count"] = transfer["total"] || 0
  end

  # A plain operation that moves bytes is held to the switches too; a
  # transfer of this feature's also gets its headers. By a link, those of the
  # file are the leg's, and this request is only the one that asks for it.
  def PreRequest(ctx)
    transfer = ctx.transfer
    way = moves(ctx)
    if !way.nil? && @options[way] == false
      ctx.out["request"] = denied(ctx, way)
      return
    end

    return if transfer.nil? || !@mine.key?(transfer) || ctx.spec.nil?

    headers = ctx.spec.headers ||= {}
    set = lambda do |name, value|
      headers.delete_if { |k, _| k.to_s.downcase == name }
      headers[name] = value.to_s
    end

    session = transfer["session"]
    (session.is_a?(Hash) && session["headers"].is_a?(Hash) ? session["headers"] : {}).each do |name, value|
      set.call(name.to_s.downcase, value)
    end

    if transfer["via"] == "link"
      transfer["before"].call(ctx)
    elsif transfer["direction"] == "read"
      _file_headers(transfer).each { |name, value| set.call(name, value) }
    elsif !transfer["reprDigest"].nil?
      set.call("repr-digest", transfer["reprDigest"])
    end

    set.call("if-match", transfer["ifMatch"]) unless transfer["ifMatch"].nil?
    set.call("if-none-match", transfer["ifNoneMatch"]) unless transfer["ifNoneMatch"].nil?
  end

  # What a request for a file asks of it: a part, unchanged, uncoded.
  def _file_headers(transfer)
    {
      "range" => transfer["range"].nil? ? nil : self.class.range_header(transfer["range"]),
      "accept-encoding" => @options["identity"] == false ? nil : "identity",
      "if-range" => transfer["ifRange"],
    }.compact
  end

  def PreDone(ctx)
    transfer = ctx.transfer
    ProjectNameBinarySession.answer(transfer, ctx.result&.headers)
    @sessions.done(ctx)
    return if transfer.nil? || !@mine.key?(transfer) || transfer["direction"] != "write" || transfer["via"] == "link"
    self.class.sent(transfer)
    _stored(transfer, ctx.result)
  end

  # What an upload's answer says of the stored version.
  def _stored(transfer, answer)
    info = { "status" => answer&.status, "size" => transfer["count"] }
    etag = ProjectNameUtilities.header_value(answer&.headers, "etag")
    info["etag"] = etag unless etag.empty?
    transfer["status"] = info["status"]
    transfer["info"] = info
  end

  def bytes(call, opts, ctrl)
    transfer = read(call, opts, ctrl, "memory", lambda { |_ctx, into|
      chunks = []
      {
        "write" => ->(chunk) { chunks << chunk },
        "commit" => -> { into["bytes"] = chunks.join.b },
        "abort" => -> { chunks.clear },
      }
    })
    transfer["bytes"] || "".b
  end

  # Where a slot's bytes move, as its link states it; none of them moves.
  def link(call, opts, ctrl)
    allowed(call)
    transfer = make_transfer(call, opts, ctrl)
    @plugins["indirect"]["show"].call(self, call, opts, ctrl, transfer)
    transfer["stated"]
  end

  def stream(call, opts, ctrl)
    plugin = plugin_of(call, "stream", "stream()")
    transfer = read(call, opts, ctrl, "defer", nil)
    record(call, transfer)
    plugin["readable"].call(transfer["chunks"] || [].each, transfer)
  end

  def pipe(call, sink, opts, ctrl)
    plugin = plugin_of(call, "stream", "pipe()")
    target = plugin["sink"].call(root(call), sink)
    read(call, opts, ctrl, "sink", ->(_ctx, _transfer) { target })
    call["entity"]
  end

  def save(call, path, opts, ctrl)
    plugin = plugin_of(call, "fs", "save()")
    allowed(call)
    resume = resume_from(call, opts)
    file = plugin["target"].call(root(call), path, opts)
    kept = resume.nil? ? nil : plugin["resume_part"].call(root(call), file, resume["token"])
    begin
      read(call, resume.nil? ? opts : resume["opts"], ctrl, "sink",
        ->(ctx, _transfer) { plugin["sink"].call(ctx, file, opts, kept) }, resume&.dig("resuming"))
    ensure
      kept["close"].call rescue nil unless kept.nil?
    end
    call["entity"]
  end

  def save_into(call, dir, opts, ctrl)
    plugin = plugin_of(call, "fs", "save_into()")
    allowed(call)
    unless opt(opts, "resume").nil?
      raise root(call).make_error("binary_resume_invalid", "save_into() takes no resume token: resume " \
        "with save() and the path the partial belongs to.")
    end
    into = plugin["directory"].call(root(call), dir)
    read(call, opts, ctrl, "sink", lambda { |ctx, transfer|
      given = transfer["info"]["name"]
      name = given || self.class.safe_name(opt(opts, "name"))
      if name.nil?
        raise ctx.make_error("binary_path_refused", "The server gave no usable file name, and " \
          "save_into() was given none in its name option.")
      end
      # overwrite is the caller's say over the caller's own name only.
      own = given.nil? ? opts : (opts.is_a?(Hash) ? opts : {}).reject { |k, _| k.to_s == "overwrite" }
      file = begin
        plugin["target"].call(ctx, plugin["inside"].call(ctx, into, name), own)
      rescue ProjectNameError => e
        raise e unless !given.nil? && e.code == "binary_exists"
        raise ctx.make_error("binary_exists", "The server named the file \"#{name}\", and a file of " \
          "that name exists: a name the server gives never replaces a file.")
      end
      plugin["sink"].call(ctx, file, own)
    })
    call["entity"]
  end

  def put(call, source, opts, ctrl)
    allowed(call)
    transfer = make_transfer(call, opts, ctrl)
    unless call["filed"].nil?
      @plugins["indirect"]["write"].call(self, call, source, opts, ctrl, transfer)
      finish(call, transfer)
      return call["entity"]
    end
    transfer["total"] = if ProjectNameUtilities.source?(source)
                          source.size
                        elsif source.is_a?(String)
                          source.bytesize
                        end

    digest = opt(opts, "digest")
    transfer["reprDigest"] = upload_digest(call, source, digest) unless digest.nil?

    call["entity"].public_send(call["op"], call["select"].merge(ProjectNameUtilities::RAW_BODY => source),
      (ctrl || {}).merge("transfer" => transfer))

    self.class.sent(transfer)
    finish(call, transfer)
    call["entity"]
  end

  # The API answers for a file that is still to be made with status 202 and a time
  # to wait. A GET is then sent again, after `idle` at the latest, and in one call
  # fewer times than `attempts`.
  def _ready(ctx, transfer, method, ask)
    attempts = ProjectNameUtilities.numeric_option(@options["attempts"], ATTEMPTS, 1)
    loop do
      response, err = ask.call
      wait = nil
      if err.nil? && response.is_a?(Hash) && response["status"] == 202 && method.to_s.upcase == "GET"
        stated = ProjectNameUtilities.header_value(response["headers"], "retry-after")
        wait = ProjectNameUtilities.retry_after_ms(stated, (Time.now.to_f * 1000).to_i)
      end
      waits = 1 + (transfer["waits"] || 0)
      return response, err if wait.nil? || attempts <= waits
      transfer["waits"] = waits
      ProjectNameUtilities.cancel_body(response)
      begin
        _pause(ctx, wait)
      rescue ProjectNameError => e
        return nil, e
      end
    end
  end

  # Waits as long as an answer asks, after `idle` at the latest. Nothing
  # interrupts a sleep, so the caller's signal is asked between short ones.
  def _pause(ctx, wait, signal = ctx.ctrl&.signal)
    idle = ProjectNameUtilities.transfer_limits(ctx)["idle"]
    stop = monotonic + (0 < idle ? [wait, idle].min : wait) / 1000.0
    loop do
      if ProjectNameControl.cancelled?(signal)
        raise ctx.make_error("request_aborted", "request: aborted by the caller's signal")
      end
      left = stop - monotonic
      break if left <= 0
      sleep([left, 0.05].min)
    end
  end

  def _plugin(ctx, name, what)
    return @plugins[name] unless @plugins[name].nil?
    raise ctx.make_error("binary_feature_inactive", "#{what} needs the binary feature's " \
      "#{name} plugin, which this SDK does not have active.")
  end

  private

  def monotonic
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end

  # The holder that a session's URL names, while a slot still has it.
  def open_session(url)
    @open[url]&.__getobj__
  rescue WeakRef::RefError
    nil
  end

  def opt(opts, key)
    return nil unless opts.is_a?(Hash)
    opts.key?(key) ? opts[key] : opts[key.to_sym]
  end

  # A link of the caller's own has a context, in which its URL is a secret.
  def root(call)
    entity = call["entity"]
    entity.respond_to?(:_entctx) ? entity._entctx : entity.get_client.get_root_ctx
  end

  # A save asked to continue a kept partial: its token checked against this
  # call, and the request it makes, from the offset, only if unchanged. The
  # resume's own transfer fields travel beside the options, out of the
  # caller's reach.
  def resume_from(call, opts)
    given = opt(opts, "resume")
    return nil if given.nil?
    plugin = plugin_of(call, "resume", "save() with a resume token")
    entity = call["entity"]
    token = plugin["check"].call(root(call), given, {
      "entity" => entity.get_name, "match" => entity.match_get, "slot" => call["slot"],
      "url" => self.class.url_of(entity),
    })
    {
      "token" => token,
      "opts" => opts.merge("range" => { "start" => token["offset"], "length" => token["size"] - token["offset"] },
        "acceptWhole" => true),
      "resuming" => { "ifRange" => token["etag"], "resumeFrom" => token },
    }
  end

  def resume_env
    @resume_env ||= {
      "body_chunks" => ->(res) { self.class.body_chunks(res) },
      "cancel_body" => ->(res) { self.class.cancel_body(res) },
      "offered_digest" => ->(header) { self.class.offered_digest(header) },
      "header_value" => ->(headers, name) { ProjectNameUtilities.header_value(headers, name) },
    }
  end

  def moves(ctx)
    point = ctx.point
    response = ProjectNameStruct.getprop(point, "response")
    if ProjectNameStruct.getprop(response, "kind") == "raw" && ProjectNameStruct.getprop(response, "binary") == true &&
        !ctx.transfer.nil?
      return "read"
    end
    body = ProjectNameStruct.getprop(point, "body")
    if (ProjectNameStruct.getprop(body, "kind") == "raw" && ProjectNameStruct.getprop(body, "binary") == true) ||
        (ctx.sources.is_a?(Hash) && !ctx.sources.empty?)
      return "write"
    end
    nil
  end

  def denied(ctx, way)
    ctx.make_error("binary_denied", "This SDK's binary feature is set not to " \
      "#{way == 'read' ? 'download' : 'upload'} bytes (option #{way}: false).")
  end

  def allowed(call)
    raise denied(root(call), call["direction"]) if @options[call["direction"]] == false
  end

  def plugin_of(call, name, what)
    _plugin(root(call), name, what)
  end

  def make_transfer(call, opts, ctrl)
    transfer = {
      "slot" => call["slot"],
      "direction" => call["direction"],
      "count" => 0,
      "attempt" => 0,
    }
    ["ifMatch", "ifNoneMatch"].each do |key|
      value = opt(opts, key)
      transfer[key] = value if value.is_a?(String)
    end
    if call["direction"] == "read"
      transfer["ready"] = ->(ctx, method, ask) { _ready(ctx, transfer, method, ask) }
    end
    progress = ProjectNameUtilities.binary_opt(ctrl, "progress")
    last = nil
    transfer["tick"] = lambda do |final = false|
      now = monotonic
      next unless progress.respond_to?(:call) && (final == true || last.nil? || PROGRESS_INTERVAL <= now - last)
      last = now
      # A report to the caller never changes the transfer it reports on.
      begin
        progress.call({
          "slot" => transfer["slot"], "direction" => transfer["direction"], "count" => transfer["count"],
          "total" => transfer["total"], "attempt" => transfer["attempt"],
          **(transfer["part"].nil? ? {} : { "part" => transfer["part"] }),
          "restarted" => transfer["restarted"].nil? ? transfer["attempt"] > 1 : transfer["restarted"],
        })
      rescue StandardError
        nil
      end
    end
    @mine[transfer] = true
    transfer
  end

  def read(call, opts, ctrl, mode, sink, resuming = nil)
    allowed(call)
    range = opt(opts, "range")
    unless range.nil?
      range = range.transform_keys(&:to_s) if range.is_a?(Hash)
      unless self.class.valid_range?(range)
        raise root(call).make_error("binary_range_invalid", "A range is { start, length } or " \
          "{ last }, in whole bytes, with length and last at least 1.")
      end
    end
    transfer = make_transfer(call, opts, ctrl)
    transfer["range"] = range unless range.nil?
    transfer.merge!(resuming) unless resuming.nil?
    transfer["acceptWhole"] = opt(opts, "acceptWhole") == true
    transfer["keepPartial"] = opt(opts, "keepPartial") == true
    transfer["streamed"] = true if mode == "defer"
    transfer["receive"] = ->(ctx, response) { receive(ctx, response, transfer, sink, mode) }

    if call["filed"].nil?
      call["entity"].public_send(call["op"], call["select"], (ctrl || {}).merge("transfer" => transfer))
    else
      @plugins["indirect"]["read"].call(self, call, opts, ctrl, transfer)
    end

    finish(call, transfer) unless mode == "defer"
    transfer
  end

  def finish(call, transfer)
    record(call, transfer)
    transfer["tick"].call(true)
  end

  def record(call, transfer)
    return if transfer["info"].nil?
    entity = call["entity"]
    slots = entity.instance_variable_get(INFO) || {}
    slots[call["slot"]] = transfer["info"]
    entity.instance_variable_set(INFO, slots)
  end

  def receive(ctx, response, transfer, sink, mode)
    expect = begin
      expected(ctx, response, transfer, mode)
    rescue StandardError
      self.class.cancel_body(response)
      raise
    end

    if mode == "defer" || sink.nil?
      chunks = verified(ctx, response, transfer, expect)
      transfer["chunks"] = self.class.reported(ctx, chunks)
      transfer["cancel"] = -> { self.class.cancel_body(response) }
      return
    end

    out = begin
      sink.call(ctx, transfer)
    rescue StandardError
      self.class.cancel_body(response)
      raise
    end

    # A sink that can be kept is resumed through, where the plugin is.
    resume = @plugins["resume"]
    return resume["receive"].call(self, resume_env, ctx, response, transfer, expect, out) if
      !resume.nil? && out.key?("keep")

    chunks = verified(ctx, response, transfer, expect)
    # Whatever ends the copy before its commit, an exception or a non-local
    # exit, removes what the sink wrote.
    done = false
    begin
      chunks.each { |chunk| out["write"].call(chunk) }
      out["commit"].call
      done = true
    ensure
      unless done
        begin
          out["abort"].call
        rescue StandardError
          nil
        end
        self.class.cancel_body(response)
      end
    end
  end

  # The checks an answer must pass before a byte of it is taken, and what
  # its body must then add up to.
  def expected(ctx, response, transfer, mode)
    headers = response.headers
    status = response.status.to_i
    info = { "status" => status }
    transfer["status"] = status
    transfer["info"] = info
    value = ->(name) { ProjectNameUtilities.header_value(headers, name) }

    # Only a 200, or a 206 to a range, carries the file; any other answer is
    # its status's error, before a sink exists.
    if status != 200 && status != 206
      raise ctx.make_error("request_status", "request: #{status}: #{response.status_text}")
    end

    type = ProjectNameUtilities.answered_file(ctx, headers, @options["identity"] != false, transfer["media"])
    encoded = !ProjectNameUtilities.content_coding(headers).empty?
    info["type"] = type

    etag = value.call("etag")
    info["etag"] = etag unless etag.empty?
    name = self.class.disposition_name(value.call("content-disposition"))
    info["name"] = name unless name.nil?

    declared = encoded ? nil : ProjectNameUtilities.header_integer(headers, "content-length")
    if declared == ProjectNameUtilities::UNFIT
      raise ctx.make_error("binary_too_large", "response: body declares a length that does not fit " \
        "a safe integer")
    end
    length = declared
    range = transfer["range"]

    if status == 206
      answered = ProjectNameUtilities.content_range(value.call("content-range"))
      unless ProjectNameUtilities.range_answered?(range, answered)
        unless transfer["resumeFrom"].nil?
          raise ctx.make_error("binary_resume_invalid", "The resume token does not fit this download: " \
            "the server answered a range other than the rest of the file.")
        end
        raise ctx.make_error("binary_truncated", range.nil? ?
          "The server answered part of a file where the whole was asked for." :
          "The server answered a range other than the one asked for " \
          "(#{self.class.range_header(range).sub('bytes=', '')}).")
      end
      first = answered["first"]
      lastbyte = answered["last"]
      total = answered["total"]
      length = lastbyte - first + 1
      info["range"] = { "start" => first, "end" => lastbyte }
      info["range"]["total"] = total unless total.nil?
      info["size"] = total unless total.nil?
    elsif !range.nil? && transfer["acceptWhole"] != true
      raise ctx.make_error("binary_range_ignored", "The server answered the whole file where a " \
        "range was asked for; pass acceptWhole: true to take it.")
    elsif !declared.nil?
      info["size"] = declared
    end

    transfer["total"] = length

    memory = mode == "memory"
    buffer = ProjectNameUtilities::OPTION["limit.buffer"]
    max = ProjectNameUtilities.numeric_option(ProjectNameUtilities.option(ctx, buffer), MAX_BUFFER)
    if memory && !length.nil? && length > max
      raise ctx.make_error("binary_too_large", "response: body of #{length} bytes exceeds " \
        "#{buffer["path"]} (#{max} bytes)")
    end

    # Of the whole file: what its link states, and a Repr-Digest.
    whole = status == 200
    named = (whole ? transfer["digest"] : nil) || self.class.offered_digest(value.call("content-digest")) ||
      (whole ? self.class.offered_digest(value.call("repr-digest")) : nil)
    # Both digest fields cover the coded bytes (RFC 9530), and a coded answer
    # reaches the SDK decoded: neither can be compared.
    digest = encoded ? nil : named
    if !digest.nil? && digest["invalid"] == true
      raise ctx.make_error("binary_digest_mismatch", "The server's #{digest['algorithm']} digest is " \
        "not a base64 value.")
    end
    # A resume's partial answer: the plugin asks for a digest of the whole file.
    resuming = status == 206 && !transfer["resumeFrom"].nil?
    if digest.nil? && @options["requireDigest"] == true && !resuming
      raise ctx.make_error("binary_digest_required", encoded ? "The server answered a coded file, " \
        "whose digest cannot be verified, and this SDK requires one (option " \
        "#{ProjectNameUtilities.feature_path("binary", "requireDigest")})." :
        "The server offered no SHA-256 or SHA-512 digest, and this SDK requires one " \
        "(option #{ProjectNameUtilities.feature_path("binary", "requireDigest")}).")
    end
    if encoded && !named.nil? && named["invalid"] != true
      info["digest"] = { "algorithm" => named["algorithm"], "verified" => false, "reason" => "coded" }
    end
    unless digest.nil?
      if @plugins["digest"].nil? && @options["requireDigest"] == true
        raise ctx.make_error("binary_feature_inactive", "A digest cannot be verified without the " \
          "binary feature's digest plugin, which this SDK does not have active.")
      end
      info["digest"] = { "algorithm" => digest["algorithm"], "verified" => false }
    end

    {
      "length" => length,
      "cap" => memory ? max : length.nil? ? ProjectNameUtilities.numeric_option(@options["maxBytes"], MAX_BYTES) : nil,
      "capName" => memory ? buffer["path"] : ProjectNameUtilities.feature_path("binary", "maxBytes"),
      "digest" => @plugins["digest"].nil? ? nil : digest,
      "coded" => encoded,
    }
  end

  # The body's chunks, counted and hashed as they pass; the last one fails
  # when the count or the digest is not what the answer declared.
  def verified(ctx, response, transfer, expect)
    digest = expect["digest"]
    hasher = digest.nil? ? nil : @plugins["digest"]["hasher"].call(digest["algorithm"])
    transfer["attempt"] += 1
    transfer["count"] = 0
    Enumerator.new do |out|
      body = self.class.body_chunks(response)
      ended = false
      loop do
        chunk = begin
          body.next
        rescue StopIteration
          ended = true
          break
        rescue StandardError => e
          ended = true
          ProjectNameUtilities.binary_cancelled!(ctx)
          raise ProjectNameUtilities.body_failure(ctx, e, transfer["count"], expect["length"])
        end
        transfer["count"] += chunk.bytesize
        more = ProjectNameUtilities.length_failure(ctx, transfer["count"], expect["length"], false)
        raise more unless more.nil?
        if !expect["cap"].nil? && expect["cap"] < transfer["count"]
          raise ctx.make_error("binary_too_large", "response: body is longer than " \
            "#{expect['capName']} (#{expect['cap']} bytes)")
        end
        hasher&.update(chunk)
        transfer["tick"].call(false)
        out << chunk
        # Checked before the next chunk is asked of the transport.
        ProjectNameUtilities.binary_cancelled!(ctx)
      end

      short = ProjectNameUtilities.length_failure(ctx, transfer["count"], expect["length"], true)
      raise short unless short.nil?

      unless hasher.nil?
        unless hasher.digest == digest["value"]
          raise ctx.make_error("binary_digest_mismatch", "The file does not match its " \
            "#{digest['algorithm']} digest.")
        end
        transfer["info"]["digest"]["verified"] = true
      end
    ensure
      # Left before its end, by a refusal or a reader that stopped: the
      # response is let go.
      self.class.cancel_body(response) unless ended
    end
  end

  def upload_digest(call, source, algorithm)
    plugin = plugin_of(call, "digest", "put() with a digest")
    ctx = root(call)
    unless DIGESTS.include?(algorithm)
      raise ctx.make_error("binary_source_refused", "A digest is sha-256 or sha-512.")
    end
    src = ProjectNameUtilities.as_source(source)
    if src.nil? || !src.replayable
      raise ctx.make_error("binary_source_refused", "A digest is sent only for a source that can " \
        "be read twice: bytes or a file.")
    end
    hasher = plugin["hasher"].call(algorithm)
    src.open(ctx).each { |chunk| hasher.update(chunk) }
    "#{algorithm}=:#{hasher.digest}:"
  end
end

# ProjectName SDK binary feature
#
# Moves an entity's bytes through its binary handle: ranges, conditional
# requests, verified downloads into memory or a plugin's sink, uploads from
# any source, progress and cancellation. Each call is one run of the
# entity's own operation. The plugins (stream, fs, digest) are read from the
# config's plugin table, never required here, so a trimmed one leaves
# nothing behind.

require 'json'
require_relative 'base_feature'
require_relative '../utility/binary_utility'
require_relative '../utility/media'

class ProjectNameBinaryFeature < ProjectNameBaseFeature
  PROGRESS_INTERVAL = 0.1
  # What the last transfer of each slot recorded is kept on the entity, so
  # that it lives exactly as long as the entity does: a weak map would hold
  # the record itself weakly too, and lose it at a collection.
  INFO = :@_binary_info
  DIGESTS = ["sha-512", "sha-256"].freeze
  DEFAULT_MAX_BUFFER = 16777216

  def initialize
    super
    @version = "0.1.0"
    @name = "binary"
    @active = false
    @options = {}
    @plugins = {}
    @mine = ObjectSpace::WeakMap.new
  end

  attr_reader :plugins

  def init(ctx, options)
    @options = options.is_a?(Hash) ? options : {}
    @active = @options["active"] == true
    table = defined?(ProjectNameConfig::FEATURE_PLUGINS) ? ProjectNameConfig::FEATURE_PLUGINS : {}
    @plugins = {}
    (table[@name] || []).each { |plugin| @plugins[plugin["name"]] = plugin }
    ctx.client._binary = self if @active && ctx.client.respond_to?(:_binary=)
  end

  # A source constructor of an active plugin, for the client's `binary`.
  def source(kind)
    plugin = kind == "stream" ? @plugins["stream"] : kind == "path" ? @plugins["fs"] : nil
    plugin.nil? ? nil : plugin["source"]
  end

  def info(entity, slot)
    found = (entity.instance_variable_get(INFO) || {})[slot]
    found.nil? ? nil : Marshal.load(Marshal.dump(found))
  end

  # The name a server gives a file, made safe to join to a directory: its
  # base name, without control or reserved characters, never `.` or `..`.
  def self.safe_name(name)
    return nil unless name.is_a?(String) && name.valid_encoding?
    base = name.split(/[\\\/]/, -1).last.to_s
    base = base.gsub(/[\u0000-\u001f\u007f:*?"<>|]/, "").sub(/[. ]+\z/, "")
    return nil if base.delete(".").strip.empty?
    base = "_" + base if base.match?(/\A(con|prn|aux|nul|com[0-9]|lpt[0-9])(\.|\z)/i)
    base = base[0...-1] while base.bytesize > 255
    base
  end

  # RFC 6266: an extended `filename*` wins over a plain `filename`.
  def self.disposition_name(header)
    ext = header.to_s.match(/filename\*\s*=\s*[^']*'[^']*'([^;]*)/i)
    unless ext.nil?
      text = ext[1].strip.gsub(/%([0-9A-Fa-f]{2})/) { Regexp.last_match(1).hex.chr }
      named = safe_name(text.force_encoding(Encoding::UTF_8))
      return named unless named.nil?
    end
    plain = header.to_s.match(/filename\s*=\s*(?:"((?:[^"\\]|\\.)*)"|([^;]*))/i)
    return nil if plain.nil?
    safe_name(plain[1].nil? ? plain[2].strip : plain[1].gsub(/\\(.)/, '\1'))
  end

  # Digest fields: the strongest SHA-2 digest offered, if any.
  def self.offered_digest(header)
    found = {}
    header.to_s.split(",").each do |item|
      m = item.match(/\A\s*([a-z0-9-]+)\s*=\s*:([A-Za-z0-9+\/=]*):\s*\z/i)
      found[m[1].downcase] = m[2] unless m.nil?
    end
    algorithm = DIGESTS.find { |alg| found.key?(alg) }
    algorithm.nil? ? nil : { "algorithm" => algorithm, "value" => found[algorithm] }
  end

  def self.essence(type)
    type.to_s.split(";").first.to_s.strip.downcase
  end

  # A declared type, or a `type/*` or `*/*` pattern, that the answered one is.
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

  def self.range_header(range)
    return "bytes=-#{range['last']}" unless range["last"].nil?
    "bytes=#{range['start']}-#{range['start'] + range['length'] - 1}"
  end

  def self.valid_range?(range)
    whole = ->(n, min) { n.is_a?(Integer) && min <= n }
    return false unless range.is_a?(Hash)
    (whole.call(range["last"], 1) && range["start"].nil? && range["length"].nil?) ||
      (whole.call(range["start"], 0) && whole.call(range["length"], 1) && range["last"].nil?)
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

  # A plain operation that moves bytes is held to the switches too; a
  # transfer of this feature's also gets its headers.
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

    if transfer["direction"] == "read"
      set.call("range", self.class.range_header(transfer["range"])) unless transfer["range"].nil?
      set.call("accept-encoding", "identity") unless @options["identity"] == false
    elsif !transfer["reprDigest"].nil?
      set.call("repr-digest", transfer["reprDigest"])
    end

    set.call("if-match", transfer["ifMatch"]) unless transfer["ifMatch"].nil?
    set.call("if-none-match", transfer["ifNoneMatch"]) unless transfer["ifNoneMatch"].nil?
  end

  # What an upload's answer says of the stored version.
  def PreDone(ctx)
    transfer = ctx.transfer
    return if transfer.nil? || !@mine.key?(transfer) || transfer["direction"] != "write"
    result = ctx.result
    info = { "status" => result&.status, "size" => transfer["count"] }
    etag = ProjectNameUtilities.header_value(result&.headers, "etag")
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
    file = plugin["target"].call(root(call), path, opts)
    read(call, opts, ctrl, "sink", ->(ctx, _transfer) { plugin["sink"].call(ctx, file, opts) })
    call["entity"]
  end

  def save_into(call, dir, opts, ctrl)
    plugin = plugin_of(call, "fs", "save_into()")
    allowed(call)
    into = plugin["directory"].call(root(call), dir)
    read(call, opts, ctrl, "sink", lambda { |ctx, transfer|
      name = transfer["info"]["name"] || self.class.safe_name(opt(opts, "name"))
      if name.nil?
        raise ctx.make_error("binary_path_refused", "The server gave no usable file name, and " \
          "save_into() was given none in its name option.")
      end
      file = plugin["target"].call(ctx, plugin["inside"].call(ctx, into, name), opts)
      plugin["sink"].call(ctx, file, opts)
    })
    call["entity"]
  end

  def put(call, source, opts, ctrl)
    allowed(call)
    transfer = make_transfer(call, opts, ctrl)
    transfer["total"] = if ProjectNameUtilities.source?(source)
                          source.size
                        elsif source.is_a?(String)
                          source.bytesize
                        end

    digest = opt(opts, "digest")
    transfer["reprDigest"] = upload_digest(call, source, digest) unless digest.nil?

    call["entity"].public_send(call["op"], call["select"].merge(ProjectNameUtilities::RAW_BODY => source),
      (ctrl || {}).merge("transfer" => transfer))

    if transfer["attempt"] == 0
      transfer["attempt"] = 1
      transfer["count"] = transfer["total"] || 0
    end
    finish(call, transfer)
    call["entity"]
  end

  private

  def opt(opts, key)
    return nil unless opts.is_a?(Hash)
    opts.key?(key) ? opts[key] : opts[key.to_sym]
  end

  def root(call)
    call["entity"].get_client.get_root_ctx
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
    plugin = @plugins[name]
    if plugin.nil?
      raise root(call).make_error("binary_feature_inactive", "#{what} needs the binary feature's " \
        "#{name} plugin, which this SDK does not have active.")
    end
    plugin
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
    progress = ctrl.is_a?(Hash) ? ctrl["progress"] : nil
    last = nil
    transfer["tick"] = lambda do |final = false|
      now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      next unless progress.respond_to?(:call) && (final == true || last.nil? || PROGRESS_INTERVAL <= now - last)
      last = now
      progress.call({
        "slot" => transfer["slot"], "direction" => transfer["direction"], "count" => transfer["count"],
        "total" => transfer["total"], "attempt" => transfer["attempt"], "restarted" => transfer["attempt"] > 1,
      })
    end
    @mine[transfer] = true
    transfer
  end

  def read(call, opts, ctrl, mode, sink)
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
    transfer["acceptWhole"] = opt(opts, "acceptWhole") == true
    transfer["receive"] = ->(ctx, response) { receive(ctx, response, transfer, sink, mode) }

    call["entity"].public_send(call["op"], call["select"], (ctrl || {}).merge("transfer" => transfer))

    finish(call, transfer) unless mode == "defer"
    transfer
  end

  def finish(call, transfer)
    transfer["tick"].call(true)
    record(call, transfer)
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

    chunks = verified(ctx, response, transfer, expect)
    if mode == "defer" || sink.nil?
      transfer["chunks"] = chunks
      transfer["cancel"] = -> { self.class.cancel_body(response) }
      return
    end

    out = begin
      sink.call(ctx, transfer)
    rescue StandardError
      self.class.cancel_body(response)
      raise
    end
    begin
      chunks.each { |chunk| out["write"].call(chunk) }
      out["commit"].call
    rescue StandardError
      begin
        out["abort"].call
      rescue StandardError
        nil
      end
      self.class.cancel_body(response)
      raise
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

    encoding = self.class.essence(value.call("content-encoding"))
    encoded = !encoding.empty? && encoding != "identity"
    if encoded && @options["identity"] != false
      raise ctx.make_error("binary_type_unexpected", "The server answered a file compressed " \
        "(content-encoding #{encoding}), which a file transfer never decodes.")
    end

    type = self.class.essence(value.call("content-type"))
    unless self.class.declared_type?(ctx.point, type)
      raise ctx.make_error("binary_type_unexpected", "The server answered " +
        (type.empty? ? "no media type" : type) + " where the operation declares " +
        self.class.essence(ProjectNameStruct.getpath(ctx.point, "response.media")) + ".")
    end
    info["type"] = type

    etag = value.call("etag")
    info["etag"] = etag unless etag.empty?
    name = self.class.disposition_name(value.call("content-disposition"))
    info["name"] = name unless name.nil?

    length_text = value.call("content-length").strip
    declared = length_text.match?(/\A\d+\z/) && !encoded ? length_text.to_i : nil
    length = declared
    range = transfer["range"]

    if status == 206
      m = value.call("content-range").strip.match(/\Abytes\s+(\d+)-(\d+)\/(\d+|\*)\z/i)
      first = m.nil? ? nil : m[1].to_i
      lastbyte = m.nil? ? nil : m[2].to_i
      total = m.nil? || m[3] == "*" ? nil : m[3].to_i
      asked = if m.nil? || range.nil?
                false
              elsif !range["last"].nil?
                total.nil? ? lastbyte - first + 1 <= range["last"] :
                  lastbyte == total - 1 && lastbyte - first + 1 == [range["last"], total].min
              else
                first == range["start"] && first <= lastbyte &&
                  (lastbyte == range["start"] + range["length"] - 1 ||
                    (!total.nil? && lastbyte == total - 1 && lastbyte < range["start"] + range["length"] - 1))
              end
      unless asked
        raise ctx.make_error("binary_truncated", range.nil? ?
          "The server answered part of a file where the whole was asked for." :
          "The server answered a range other than the one asked for " \
          "(#{self.class.range_header(range).sub('bytes=', '')}).")
      end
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
    max = max_buffer(ctx)
    if memory && !length.nil? && length > max
      raise ctx.make_error("binary_too_large", "response: body of #{length} bytes exceeds " \
        "maxBuffer (#{max} bytes)")
    end

    offered = status == 206 ? nil : value.call("repr-digest")
    digest = self.class.offered_digest(value.call("content-digest"))
    digest = self.class.offered_digest(offered) if digest.nil? && !offered.nil?
    if digest.nil? && @options["requireDigest"] == true
      raise ctx.make_error("binary_digest_required", "The server offered no SHA-256 or SHA-512 " \
        "digest, and this SDK requires one (option requireDigest).")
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
      "cap" => memory ? max : length.nil? ? (@options["maxBytes"] || 1073741824).to_i : nil,
      "capName" => memory ? "maxBuffer" : "maxBytes",
      "digest" => @plugins["digest"].nil? ? nil : digest,
    }
  end

  def max_buffer(ctx)
    n = Float(ctx.options.is_a?(Hash) ? ctx.options["maxBuffer"].to_s : "", exception: false)
    n.nil? || n.negative? ? DEFAULT_MAX_BUFFER : n.floor
  end

  # The body's chunks, counted and hashed as they pass; the last one fails
  # when the count or the digest is not what the answer declared.
  def verified(ctx, response, transfer, expect)
    digest = expect["digest"]
    hasher = digest.nil? ? nil : @plugins["digest"]["hasher"].call(digest["algorithm"])
    transfer["attempt"] += 1
    transfer["count"] = 0
    Enumerator.new do |out|
      self.class.body_chunks(response).each do |chunk|
        transfer["count"] += chunk.bytesize
        if !expect["length"].nil? && expect["length"] < transfer["count"]
          raise ctx.make_error("binary_truncated", "The server sent more than the " \
            "#{expect['length']} bytes it declared.")
        end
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

      if !expect["length"].nil? && transfer["count"] != expect["length"]
        raise ctx.make_error("binary_truncated", "The server sent #{transfer['count']} of the " \
          "#{expect['length']} bytes it declared.")
      end

      unless hasher.nil?
        unless hasher.digest == digest["value"]
          raise ctx.make_error("binary_digest_mismatch", "The file does not match its " \
            "#{digest['algorithm']} digest.")
        end
        transfer["info"]["digest"]["verified"] = true
      end
    end
  end

  def upload_digest(call, source, algorithm)
    plugin = plugin_of(call, "digest", "put() with a digest")
    ctx = root(call)
    unless DIGESTS.include?(algorithm)
      raise ctx.make_error("binary_source_refused", "A digest is sha-256 or sha-512.")
    end
    src = if ProjectNameUtilities.source?(source)
            source
          elsif source.is_a?(String)
            ProjectNameBinary.bytes(source)
          end
    if src.nil? || !src.replayable
      raise ctx.make_error("binary_source_refused", "A digest is sent only for a source that can " \
        "be read twice: bytes or a file.")
    end
    hasher = plugin["hasher"].call(algorithm)
    src.open(ctx).each { |chunk| hasher.update(chunk) }
    "#{algorithm}=:#{hasher.digest}:"
  end
end

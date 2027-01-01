# ProjectName SDK utility: binary
require 'json'
require_relative 'struct/voxgig_struct'
require_relative 'media'

# What every source answers: its size when known, whether it can be read
# again for another attempt, and a fresh reader of its content. A source
# serialised anywhere is described, never copied, and never names a path.
class ProjectNameBinarySourceBase
  attr_reader :name, :type

  # @param opts [Hash]
  # @return [void]
  def initialize(opts = {})
    name = ProjectNameUtilities.binary_opt(opts, "name")
    type = ProjectNameUtilities.binary_opt(opts, "type")
    @name = name if name.is_a?(String)
    @type = type if type.is_a?(String) && !type.empty?
  end

  # @return [Integer, nil]
  def size
    nil
  end

  # @return [Boolean]
  def replayable
    false
  end

  # A source that is not replayable and has been read.
  # @return [Boolean]
  def spent
    false
  end

  # @return [Hash]
  def to_h
    desc = { "binary$" => kind }
    desc["size"] = size unless size.nil?
    desc["type"] = @type unless @type.nil?
    desc
  end

  # @param args [Array]
  # @return [String]
  def to_json(*args)
    to_h.to_json(*args)
  end

  # @return [String]
  def to_s
    "BinarySource " + JSON.generate(to_h)
  end

  # @return [String]
  def inspect
    to_s
  end
end

# File content a caller hands the SDK, held as bytes. A String is content,
# sent as its UTF-8 encoding: nothing here reads a path.
class ProjectNameBinarySource < ProjectNameBinarySourceBase
  attr_reader :data

  # @param data [String]
  # @param opts [Hash]
  # @return [void]
  def initialize(data, opts = {})
    super(opts)
    @data = data
  end

  # @return [String]
  def kind
    "bytes"
  end

  # @return [Integer]
  def size
    @data.bytesize
  end

  # @return [Boolean]
  def replayable
    true
  end

  # Each chunk of the content for one attempt.
  # @param ctx [ProjectNameContext]
  # @return [Enumerator]
  def open(ctx)
    open_at(ctx, 0)
  end

  # The content from an offset, for one attempt.
  # @param _ctx [ProjectNameContext]
  # @param offset [Integer]
  # @return [Enumerator]
  def open_at(_ctx, offset)
    [@data.byteslice(offset..) || "".b].each
  end
end

# The one source core builds. Ruby has no platform blob: a String of bytes
# (binary encoding) is taken as it is, any other String as its UTF-8.
module ProjectNameBinary
  # @param data [String]
  # @param opts [Hash]
  # @return [ProjectNameBinarySource]
  def self.bytes(data, opts = {})
    ProjectNameBinarySource.new(ProjectNameUtilities.to_bytes(data), opts || {})
  end
end

# A client's source constructors, the file at a link, and the end of an upload
# session. Those beyond bytes belong to a plugin of the binary feature,
# reached through the client while it is active.
class ProjectNameBinaryMaker
  # @param client [Object]
  # @return [void]
  def initialize(client)
    @client = client
  end

  # @param data [String]
  # @param opts [Hash]
  # @return [ProjectNameBinarySource]
  def bytes(data, opts = {})
    ProjectNameBinary.bytes(data, opts)
  end

  # @param stream [Object]
  # @param opts [Hash]
  # @return [ProjectNameBinarySourceBase]
  def stream(stream, opts = {})
    make("stream plugin", "stream", stream, opts)
  end

  # @param path [String]
  # @param opts [Hash]
  # @return [ProjectNameBinarySourceBase]
  def path(path, opts = {})
    make("fs plugin", "path", path, opts)
  end

  # A file at a URL the caller holds, moved as a slot handle moves an entity's.
  # @param url [String]
  # @param opts [Hash] "method", "headers", "type", "digest", "expires", and
  #   "session", the kind of upload session that the URL opens
  # @return [Object]
  def link(url, opts = {})
    make("indirect plugin", "link", url, opts)
  end

  # Ends the upload session that a slot's token names, with what it holds.
  # @param token [Hash]
  # @param ctrl [Hash]
  # @return [nil]
  def abort(token, ctrl = {})
    make("indirect plugin", "abort", token, ctrl)
  end

  # @return [String]
  def inspect
    "BinaryMaker"
  end

  private

  # @param plugin [String]
  # @param kind [String]
  # @param arg [Object]
  # @param opts [Hash]
  # @return [ProjectNameBinarySourceBase]
  def make(plugin, kind, arg, opts)
    feature = @client._binary
    source = feature.nil? ? nil : feature.source(kind)
    if source.nil?
      raise @client.get_root_ctx.make_error("binary_feature_inactive", "client.binary.#{kind}() " \
        "needs the binary feature's #{plugin}, which this SDK does not have active.")
    end
    source.call(@client.get_root_ctx, arg, opts || {})
  end
end

# A body that streams from its sources, read part by part per attempt. Only
# a source of the binary feature's plugins makes one.
class ProjectNameBodyPlan
  attr_reader :parts, :type
  # What a source raised while the transport read it, which the transport
  # reports as its own failure.
  attr_accessor :failure

  # @param parts [Array<String, ProjectNameBinarySourceBase>]
  # @param type [String, nil]
  # @return [void]
  def initialize(parts, type = nil)
    @parts = parts
    @type = type
    @failure = nil
  end

  # @return [Integer, nil]
  def size
    @parts.sum do |part|
      n = part.is_a?(ProjectNameBinarySourceBase) ? part.size : part.bytesize
      return nil if n.nil?
      n
    end
  end

  # @return [Boolean]
  def replayable
    @parts.all? { |part| !part.is_a?(ProjectNameBinarySourceBase) || part.replayable }
  end

  # @return [Boolean]
  def spent
    @parts.any? { |part| part.is_a?(ProjectNameBinarySourceBase) && part.spent }
  end

  # @param ctx [ProjectNameContext]
  # @return [ProjectNameBodyReader]
  def open(ctx)
    ProjectNameBodyReader.new(self, ctx)
  end

  # A request that declares no bytes is whole with its headers, so what its
  # sources give is seen before they go.
  # @param body [ProjectNameBodyReader]
  # @return [StandardError, nil]
  def check_empty(body)
    body.read(1) if size == 0
    nil
  rescue StandardError
    @failure
  end

  # A request that ended before its body was read whole lets its sources go:
  # a caller's stream is closed, a file closed.
  # @return [void]
  def release
    @parts.each do |part|
      next unless part.respond_to?(:release)
      begin
        part.release
      rescue StandardError
        nil
      end
    end
  end

  # @return [Hash]
  def to_h
    desc = { "binary$" => "stream" }
    desc["size"] = size unless size.nil?
    desc["type"] = @type unless @type.nil?
    desc
  end

  # @param args [Array]
  # @return [String]
  def to_json(*args)
    to_h.to_json(*args)
  end

  # @return [String]
  def inspect
    "BodyPlan " + JSON.generate(to_h)
  end
end

# One attempt's request body, read as the transport sends it: the IO a
# Net::HTTP body_stream reads, one part at a time. Counts the bytes of its
# sources into the transfer, not those of a form around them.
class ProjectNameBodyReader
  # @param plan [ProjectNameBodyPlan]
  # @param ctx [ProjectNameContext]
  # @return [void]
  def initialize(plan, ctx)
    @plan = plan
    @ctx = ctx
    @at = 0
    @reader = nil
    @pending = "".b
    @transfer = ctx.respond_to?(:transfer) ? ctx.transfer : nil
    return if @transfer.nil?
    @transfer["attempt"] = (@transfer["attempt"] || 0) + 1
    @transfer["count"] = 0
  end

  # IO#read semantics: up to length bytes, nil at the end; everything when
  # length is nil.
  # @param length [Integer, nil]
  # @param outbuf [String, nil]
  # @return [String, nil]
  def read(length = nil, outbuf = nil)
    if length.nil?
      out = "".b
      while (chunk = next_chunk)
        out << chunk
      end
      return outbuf.nil? ? out : outbuf.replace(out)
    end
    while @pending.bytesize < length
      chunk = next_chunk
      break if chunk.nil?
      @pending << chunk
    end
    return nil if @pending.empty? && 0 < length
    out = @pending.byteslice(0, length)
    @pending = @pending.byteslice(length..) || "".b
    outbuf.nil? ? out : outbuf.replace(out)
  end

  # @param length [Integer]
  # @param outbuf [String, nil]
  # @return [String]
  def readpartial(length, outbuf = nil)
    got = read(length, outbuf)
    raise EOFError if got.nil?
    got
  end

  # @return [void]
  def close
    @reader = nil
  end

  # @return [Hash]
  def to_h
    @plan.to_h
  end

  # @return [String]
  def inspect
    "BodyReader"
  end

  private

  # @return [String, nil]
  def next_chunk
    loop do
      ProjectNameUtilities.binary_cancelled!(@ctx)
      unless @reader.nil?
        begin
          chunk = @reader.next
          return count(ProjectNameUtilities.to_bytes(chunk))
        rescue StopIteration
          @reader = nil
        end
      end
      return nil if @plan.parts.length <= @at
      part = @plan.parts[@at]
      @at += 1
      if part.is_a?(ProjectNameBinarySourceBase)
        @reader = part.open(@ctx)
      elsif 0 < part.bytesize
        return part.b
      end
    end
  rescue StandardError => e
    @plan.failure = e
    raise
  end

  # @param chunk [String]
  # @return [String]
  def count(chunk)
    unless @transfer.nil?
      @transfer["count"] = (@transfer["count"] || 0) + chunk.bytesize
      tick = @transfer["tick"]
      # A report that fails is the caller's, never the body's.
      begin
        tick.call(false) if tick.respond_to?(:call)
      rescue StandardError
        nil
      end
    end
    chunk
  end
end

module ProjectNameUtilities
  BINARY_MAXDEPTH = 32

  # @param opts [Hash]
  # @param key [String]
  # @return [Object]
  def self.binary_opt(opts, key)
    return nil unless opts.is_a?(Hash)
    opts.key?(key) ? opts[key] : opts[key.to_sym]
  end

  # A string cut to at most `max` bytes of UTF-8, never inside a character.
  # @param text [String]
  # @param max [Integer]
  # @return [String]
  def self.cut_utf8(text, max)
    out = +""
    size = 0
    text.each_char do |char|
      size += char.bytesize
      break if max < size
      out << char
    end
    out
  end

  # @param value [Object]
  # @return [Boolean]
  def self.bytes?(value)
    value.is_a?(String) && value.encoding == Encoding::BINARY
  end

  # One whose read takes a length, since a record may have a member named read.
  # @param value [Object]
  # @return [Boolean]
  def self.stream?(value)
    return false if value.is_a?(String) || !value.respond_to?(:read)
    0 != Kernel.instance_method(:method).bind_call(value, :read).arity
  rescue NameError
    true
  end

  # A Pathname reads its file from the start at each read, so it is opened once.
  # @param value [Object]
  # @return [Boolean]
  def self.pathname?(value)
    defined?(::Pathname) ? value.is_a?(::Pathname) : false
  end

  # @param value [Object]
  # @return [String]
  def self.to_bytes(value)
    return value.b if value.is_a?(String) && value.encoding == Encoding::BINARY
    return value.encode(Encoding::UTF_8).b if value.is_a?(String)
    scalar_text(value).encode(Encoding::UTF_8).b
  end

  # @param value [Object]
  # @return [Boolean]
  def self.source?(value)
    value.is_a?(ProjectNameBinarySourceBase)
  end

  # What a write was handed, as a source; nil for what is none, such as a bare
  # stream.
  # @param value [Object]
  # @return [ProjectNameBinarySourceBase, nil]
  def self.as_source(value)
    return value if source?(value)
    value.is_a?(String) ? ProjectNameBinary.bytes(value) : nil
  end

  # A caller's cancellation, checked between chunks.
  # @param ctx [ProjectNameContext]
  # @return [Boolean]
  def self.binary_cancelled?(ctx)
    ctrl = ctx.respond_to?(:ctrl) ? ctx.ctrl : nil
    ProjectNameControl.cancelled?(ctrl.respond_to?(:signal) ? ctrl.signal : nil)
  end

  # @param ctx [ProjectNameContext]
  # @return [void]
  def self.binary_cancelled!(ctx)
    return unless binary_cancelled?(ctx)
    raise ctx.make_error("request_aborted", "request: aborted by the caller's signal")
  end

  # The path of the first source in a value, or nil.
  # @param value [Object]
  # @param path [String]
  # @param depth [Integer]
  # @param seen [Hash] the hashes and arrays it has been through, by identity
  # @return [String, nil]
  def self.source_at(value, path = "", depth = 0, seen = {}.compare_by_identity)
    return nil if settled?(value) || depth >= BINARY_MAXDEPTH || seen.key?(value)
    return path if source?(value)
    return nil unless value.is_a?(Hash) || value.is_a?(Array)
    seen[value] = true
    pairs = value.is_a?(Hash) ? value : value.each_with_index.map { |item, at| [at, item] }
    pairs.each do |key, item|
      next if settled?(item)
      found = source_at(item, path.empty? ? key.to_s : "#{path}.#{key}", depth + 1, seen)
      return found unless found.nil?
    end
    nil
  end

  # The data keys whose values are file content: a multipart or form body's
  # binary fields, and the whole of a raw body.
  # @param point [Hash, nil]
  # @return [Array<String>]
  def self.binary_names(point)
    body = ProjectNameStruct.getprop(point, "body")
    kind = ProjectNameStruct.getprop(body, "kind")
    return [RAW_BODY] if kind == "raw"
    return [] unless kind == "multipart" || kind == "form"
    fields = ProjectNameStruct.getprop(body, "fields")
    (fields.is_a?(Array) ? fields : []).select { |f|
      f.is_a?(Hash) && true == f["binary"] && f["name"].is_a?(String)
    }.map { |f| f["name"] }
  end

  # Moves the values of binary fields out of the request data, before a hook,
  # a transform, validation or clean reads it. A source anywhere else is
  # refused, and a value in pieces is the list of them. Answers the refusal, or
  # nil.
  # @param ctx [ProjectNameContext]
  # @return [ProjectNameError, nil]
  def self.lift_sources(ctx)
    return nil unless ctx.sources.nil?

    names = binary_names(ctx.point)
    lifted = {}
    reqdata = ctx.reqdata

    if reqdata.is_a?(Hash) && names.any? { |name| reqdata.key?(name) }
      reqdata = reqdata.dup
      names.each do |name|
        lifted[name] = reqdata.delete(name) if reqdata.key?(name)
      end
    end
    reqdata = plain(reqdata) if reqdata.is_a?(Hash) && !in_pieces(reqdata).empty?

    stray = source_at(reqdata) || source_at(ctx.reqmatch)
    unless stray.nil?
      return ctx.make_error("binary_source_refused",
        "A binary source was passed in \"#{stray}\", which is not a field the operation declares binary.")
    end

    ctx.reqdata = reqdata
    ctx.sources = lifted
    nil
  end

  # A response the model declares to be bytes is read only through the
  # entity's binary handle, never into its data.
  # @param ctx [ProjectNameContext]
  # @return [ProjectNameError, nil]
  def self.bytes_refused(ctx)
    response = ProjectNameStruct.getprop(ctx.point, "response")
    return nil unless ProjectNameStruct.getprop(response, "kind") == "raw" &&
      true == ProjectNameStruct.getprop(response, "binary") && ctx.ctrl.transfer.nil?
    action = ProjectNameStruct.getprop(ProjectNameStruct.getprop(ctx.point, "select"), "$action")
    call = action.nil? ? "binary" : "binary(\"#{action}\")"
    ctx.make_error("binary_sink_required",
      "Operation \"#{ctx.op&.name}\" on entity \"#{ctx.op&.entity}\" answers bytes, which never " \
      "enter the entity's data: read them with entity.#{call}.bytes.")
  end

  # A value's text, a number as JavaScript writes it: an exponent only below
  # 0.000001 and from 1e21 on.
  # @param value [Object]
  # @return [String]
  def self.scalar_text(value)
    text = value.to_s
    found = value.is_a?(Numeric) ? /\A(-?)(\d+)\.(\d+)(?:e([-+]?\d+))?\z/.match(text) : nil
    return text if found.nil?
    digits = (found[2] + found[3]).sub(/\A0+/, "")
    point = digits.length - found[3].length + found[4].to_i
    digits = digits.sub(/0+\z/, "")
    return "0" if digits.empty?
    found[1] +
      if point < -5 || point > 21
        digits.sub(/\A.(?=.)/, '\0.') + format("e%+d", point - 1)
      elsif point <= 0
        "0." + "0" * -point + digits
      else
        digits.ljust(point, "0").insert(point, ".").delete_suffix(".")
      end
  end

  # A plain value as the text of a form pair or a multipart part.
  # @param value [Object]
  # @return [String]
  def self.item_text(value)
    return value if value.is_a?(String)
    return scalar_text(value) if value.is_a?(Numeric) || value == true || value == false
    JSON.generate(value)
  end

  # A value as the pairs that brackets send: a map's under each name, a list's
  # under [] where every item is plain, else under its position. A nil sends
  # nothing.
  # @param name [String]
  # @param value [Object]
  # @return [Array<Array(String, Object)>]
  def self.deep_pairs(name, value)
    return [] if value.nil?
    return value.flat_map { |key, item| deep_pairs("#{name}[#{key}]", item) } if value.is_a?(Hash)
    return [[name, value]] unless value.is_a?(Array)
    nested = value.any? { |item| item.is_a?(Hash) || item.is_a?(Array) }
    value.each_with_index.flat_map { |item, at| deep_pairs("#{name}[#{at if nested}]", item) }
  end

  # The values a form or multipart body carries, in wire order: the fields
  # the model declares, in its order, then any other key of the data, in
  # code point order. An array repeats its field per item, or is one value
  # joined by the field's `join`; an absent or nil value sends nothing.
  # @param body [Hash, nil]
  # @param data [Hash, nil]
  # @param lifted [Hash, nil]
  # @return [Array<Hash>]
  def self.body_items(body, data, lifted)
    fields = ProjectNameStruct.getprop(body, "fields")
    fields = (fields.is_a?(Array) ? fields : []).select { |f| f.is_a?(Hash) && f["name"].is_a?(String) }
    declared = fields.map { |f| f["name"] }
    plain = data.is_a?(Hash) ? data : {}

    names = declared.select { |name| plain.key?(name) || lifted.key?(name) } +
      plain.keys.map(&:to_s).reject { |key| declared.include?(key) }.sort

    items = []
    names.each do |name|
      field = fields.find { |f| f["name"] == name } || { "name" => name }
      value = lifted.key?(name) ? lifted[name] : plain[name]
      file = true == field["binary"]
      if "deepObject" == field["style"]
        deep_pairs(name, value).each { |at, item| items << { "name" => at, "field" => field, "value" => item, "binary" => file } }
        next
      end
      next if value.nil?
      if value.is_a?(Array)
        present = value.reject(&:nil?)
        if !file && field["join"].is_a?(String)
          items << { "name" => name, "field" => field, "binary" => file,
            "value" => present.map { |item| item_text(item) }.join(field["join"]) }
        else
          present.each { |item| items << { "name" => name, "field" => field, "value" => item, "binary" => file } }
        end
      else
        items << { "name" => name, "field" => field, "value" => value, "binary" => file }
      end
    end
    items
  end
end

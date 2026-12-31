# ProjectName SDK utility: clean
require 'json'
require 'set'
require_relative '../schema'
require_relative '../core/error'
require_relative 'struct/voxgig_struct'
require_relative 'media'
require_relative 'ring'

module ProjectNameUtilities
  # Everything that leaves the pipeline passes through clean: the error, the
  # explain record, the serialised context, and whatever a feature emits.
  # Two layers: every registered secret VALUE (and its encoded forms) is
  # replaced wherever it appears in a string, and every value under a
  # sensitive KEY name is masked whatever it holds. Inside the pipeline data
  # stays raw, so a hook can still read the header it must add to.
  module CleanSupport
    MAXDEPTH = 32
    CIRCULAR = "[circular]"

    # What a copy does not enter: the values it is within, and each it cut
    # short, as the ways through many that all hold one another are countless.
    class Seen
      # @return [Hash]
      attr_reader :held
      # @return [Integer]
      attr_accessor :cuts

      def initialize
        @held = {}.compare_by_identity
        @cuts = 0
      end
    end

    # Marks a value the copy must omit (a Proc), as ts omits `undefined`.
    DROP = Object.new.freeze

    # The key of what stands in for a body of bytes; its value is the kind.
    BINARY = "binary$"

    # @param key [Object]
    # @return [String]
    def self.normkey(key)
      key.to_s.downcase.gsub(/[-_]/, "")
    end

    # The names a list of keys gives, each as a key is compared.
    # @param keys [Array, nil]
    # @return [Array<String>]
    def self.clean_keys(keys)
      clean_values(keys).map { |k| normkey(k) }.reject(&:empty?)
    end

    # @param values [Array, nil]
    # @return [Array<String>]
    def self.clean_values(values)
      values.is_a?(Array) ? values.select { |v| v.is_a?(String) } : []
    end

    # @param val [Object]
    # @param dflt [Integer]
    # @return [Integer]
    def self.count(val, dflt)
      val = val.to_i if val.is_a?(Float) && val.finite? && val == val.floor
      val.is_a?(Integer) && 0 <= val ? val : dflt
    end

    # Each clean setting's default: the table's where the spec holds a type, else the spec's.
    # @return [Hash]
    def self.defaults
      %w[active keys values mask hint min].to_h do |key|
        entry = ProjectNameSchema::OPTION["clean.#{key}"] || {}
        [key, entry.key?("default") ? ProjectNameStruct.clone(entry["default"]) :
          ProjectNameStruct.getpath(ProjectNameSchema::OPTSPEC, option_path("clean.#{key}"))]
      end
    end

    # The registry make_options builds; a context without one (make_error is
    # reached with a bare one) falls back to the schema defaults, so nothing
    # leaves raw for want of a constructor. A Hash stands in for a context
    # before one exists (make_options).
    # @param ctx [ProjectNameContext, #cleancfg]
    # @return [Hash]
    def self.config(ctx)
      cfg = ctx.respond_to?(:cleancfg) ? ctx.cleancfg : (ctx.is_a?(Hash) ? ctx["cleancfg"] : nil)
      return cfg if cfg.is_a?(Hash)
      make_config(defaults)
    end

    # @param id [String]
    # @return [String]
    def self.option_path(id)
      entry = ProjectNameSchema::OPTION[id]
      entry.nil? ? id : entry["path"]
    end

    # @param cleanopts [Hash, nil]
    # @return [Hash]
    def self.make_config(cleanopts)
      opts = cleanopts.is_a?(Hash) ? cleanopts : {}
      {
        "active" => opts["active"] != false,
        "keys" => clean_keys(opts["keys"]),
        "values" => [],
        "mask" => opts["mask"].is_a?(String) ? opts["mask"] : "[redacted]",
        "hint" => count(opts["hint"], 0),
        "min" => [1, count(opts["min"], 4)].max,
      }
    end

    # encodeURIComponent, byte for byte: the form a query credential travels in.
    # @param value [String]
    # @return [String]
    def self.pct(value)
      value.gsub(/[^A-Za-z0-9\-_.!~*'()]/) { |c| c.bytes.map { |b| format("%%%02X", b) }.join }
    end

    # The encoded forms a value travels in: Basic and Bearer both carry
    # base64, a query credential is percent-encoded, and a JSON dump escapes it.
    # @param value [String]
    # @return [Array<String>]
    def self.forms(value)
      out = [value]
      add = ->(s) { out << s unless s.empty? || out.include?(s) }
      add.call([value].pack("m0"))
      add.call(pct(value))
      begin
        add.call(JSON.generate(value)[1..-2])
      rescue StandardError
        nil
      end
      out
    end

    # Requests on other threads clean while one registers, so a registration
    # publishes a new list and never changes a published one.
    REGISTERING = Mutex.new

    # Register a secret value. Idempotent; shorter than `min` is not a secret
    # the SDK can mask without blanking ordinary text.
    # @param ctx [ProjectNameContext, #cleancfg]
    # @param value [Object]
    # @return [void]
    def self.add(ctx, value)
      cfg = config(ctx)
      return unless value.is_a?(String) && value.length >= cfg["min"]
      REGISTERING.synchronize do
        values = cfg["values"]
        added = forms(value).reject { |form| form.length < cfg["min"] || values.include?(form) }
        cfg["values"] = (values + added).sort_by { |v| -v.length } unless added.empty?
      end
      nil
    end

    # @param cfg [Hash]
    # @param value [String]
    # @return [String]
    def self.mask_value(cfg, value)
      hint = cfg["hint"]
      return cfg["mask"] + value[-hint..] if hint > 0 && value.length > 2 * hint
      cfg["mask"]
    end

    # @param cfg [Hash]
    # @param text [String]
    # @return [String]
    def self.clean_string(cfg, text)
      out = text
      cfg["values"].each do |value|
        next unless out.include?(value)
        masked = mask_value(cfg, value)
        out = out.gsub(value) { masked }
      end
      out
    end

    # @param cfg [Hash]
    # @param key [Object]
    # @return [Boolean]
    def self.sensitive_key?(cfg, key)
      return false if key.nil? || key.is_a?(Integer)
      nk = normkey(key)
      cfg["keys"].any? { |k| nk.include?(k) }
    end

    # The request body of a point the model marks binary, an encoded body
    # that carries a file, and a response body that is bytes, each with its
    # type. A response read as text does
    # not say how many bytes it was, so it is not sized.
    # @param ctx [ProjectNameContext, #cleancfg]
    # @return [Array<Hash>]
    def self.binary_bodies(ctx)
      # A String shorter than the registry accepts is not told from ordinary text.
      min = config(ctx)["min"]
      known = ->(v) { !v.nil? && !(v.is_a?(String) && v.length < min) }
      point = ctx.respond_to?(:point) ? ctx.point : nil
      bodies = []

      body = ProjectNameStruct.getprop(point, "body")
      if ProjectNameStruct.getprop(body, "kind") == "raw" && ProjectNameStruct.getprop(body, "binary") == true
        spec = ctx.respond_to?(:spec) ? ctx.spec : nil
        reqdata = ctx.respond_to?(:reqdata) ? ctx.reqdata : nil
        sources = ctx.respond_to?(:sources) ? ctx.sources : nil
        raw = sources.is_a?(Hash) ? sources[RAW_BODY] : nil
        raw = reqdata[RAW_BODY] if raw.nil? && reqdata.is_a?(Hash)
        media = ProjectNameStruct.getprop(body, "media")
        bodies << {
          "live" => [spec.respond_to?(:body) ? spec.body : nil, raw,
            raw.respond_to?(:data) ? raw.data : nil].select(&known),
          "type" => media.is_a?(String) ? media : nil,
          "sized" => true,
        }
      end

      # An encoded multipart body, and a form body that carries a file.
      kind = ProjectNameStruct.getprop(body, "kind")
      fields = ProjectNameStruct.getprop(body, "fields")
      files = fields.is_a?(Array) && fields.any? { |f| f.is_a?(Hash) && true == f["binary"] }
      if kind == "multipart" || (kind == "form" && files)
        spec = ctx.respond_to?(:spec) ? ctx.spec : nil
        type = ProjectNameUtilities.header_value(spec.respond_to?(:headers) ? spec.headers : nil,
          "content-type")
        bodies << {
          "live" => [spec.respond_to?(:body) ? spec.body : nil].select(&known),
          "type" => type.empty? ? nil : type,
          "sized" => true,
        }
      end

      # What a binary handle read into memory travels in its transfer record.
      transfer = ctx.respond_to?(:transfer) ? ctx.transfer : nil
      if transfer.is_a?(Hash) && transfer["bytes"].is_a?(String)
        bodies << { "live" => [transfer["bytes"]].select(&known), "type" => nil, "sized" => true }
      end

      response = ctx.respond_to?(:response) ? ctx.response : nil
      if response.respond_to?(:body) && response.respond_to?(:headers)
        type = ProjectNameUtilities.header_value(response.headers, "content-type")
        if ProjectNameUtilities.binary_response?(point, type)
          result = ctx.respond_to?(:result) ? ctx.result : nil
          text = result.respond_to?(:text) ? result.text : nil
          bodies << { "live" => [response.body, text].select(&known),
            "type" => type.empty? ? nil : type, "sized" => false }
        end
      end

      bodies.reject { |bin| bin["live"].empty? }
    end

    # The same object, or a String of the same bytes whatever its encoding.
    # @param live [Object]
    # @param val [Object]
    # @return [Boolean]
    def self.same_body?(live, val)
      return true if live.equal?(val)
      return false unless live.is_a?(String) && val.is_a?(String) && live.bytesize == val.bytesize
      live == val || (live.encoding != val.encoding && live.b == val.b)
    end

    # Bytes are described, never copied (ADR-006): the kind, and the size and
    # media type where they are known. A String is bytes only as a live
    # body; an IO is read once, so it is a stream.
    # @param val [Object]
    # @param bins [Array<Hash>]
    # @return [Hash, nil]
    def self.describe_binary(val, bins)
      bin = bins.find { |b| b["live"].any? { |live| same_body?(live, val) } }
      desc = nil
      if val.is_a?(String)
        unless bin.nil?
          desc = { BINARY => "bytes" }
          desc["size"] = val.bytesize if bin["sized"]
        end
      elsif ProjectNameUtilities.stream?(val) || val.is_a?(Enumerator)
        desc = { BINARY => "stream" }
      end
      desc["type"] = bin["type"] if !desc.nil? && !bin.nil? && !bin["type"].nil?
      desc
    end

    # A plain-data copy of what is about to leave: `to_h` is honoured (an
    # entity gives its data, a context its record), procs are dropped,
    # cycles are cut, and no live object is shared with the copy - masking
    # the copy must never mask the pipeline's own spec. An object without a
    # `to_h` copies as its instance variables, an exception as its message
    # and fields; its `ctx` is the one field never copied, as the context
    # holds the error that holds the context.
    # @param cfg [Hash]
    # @param bin [Array<Hash>]
    # @param val [Object]
    # @param key [Object]
    # @param depth [Integer]
    # @param seen [Seen]
    # @return [Object]
    def self.snapshot(cfg, bin, val, key, depth, seen)
      return val if val.nil?

      if val.is_a?(String)
        return mask_value(cfg, val) if sensitive_key?(cfg, key)
        return describe_binary(val, bin) || clean_string(cfg, val)
      end

      return DROP if val.is_a?(Proc) || val.is_a?(Method)

      if val.is_a?(Numeric) || val == true || val == false || val.is_a?(Symbol)
        return sensitive_key?(cfg, key) ? cfg["mask"] : val
      end

      return CIRCULAR if depth >= MAXDEPTH || LOOP.equal?(val)
      if seen.held.key?(val)
        seen.cuts += 1
        return CIRCULAR
      end

      return cfg["mask"] if sensitive_key?(cfg, key)

      desc = describe_binary(val, bin)
      return desc unless desc.nil?

      cuts = seen.cuts
      seen.held[val] = true
      begin
        if val.is_a?(Array)
          out = []
          val.each_with_index do |item, i|
            v = snapshot(cfg, bin, item, i, depth + 1, seen)
            out << v unless v.equal?(DROP)
          end
          return out
        end

        return plain(cfg, bin, val, depth, seen) if val.is_a?(Hash)

        if val.is_a?(Exception)
          out = { "message" => clean_string(cfg, val.message.to_s) }
          val.instance_variables.each do |ivar|
            name = ivar.to_s.delete_prefix("@")
            next if name == "ctx"
            v = snapshot(cfg, bin, val.instance_variable_get(ivar), name, depth + 1, seen)
            out[clean_name(cfg, out, name)] = v unless v.equal?(DROP)
          end
          return out
        end

        if val.is_a?(Struct) || (val.respond_to?(:to_h) && !val.is_a?(Enumerable))
          begin
            return snapshot(cfg, bin, val.to_h, key, depth + 1, seen)
          rescue StandardError
            nil
          end
        end

        return snapshot(cfg, bin, val.to_a, key, depth + 1, seen) if val.is_a?(Set)

        ivars(cfg, bin, val, depth, seen)
      ensure
        seen.held.delete(val) if cuts == seen.cuts
      end
    end

    # @param cfg [Hash]
    # @param bin [Array<Hash>]
    # @param val [Hash]
    # @param depth [Integer]
    # @param seen [Seen]
    # @return [Hash]
    def self.plain(cfg, bin, val, depth, seen)
      out = {}
      val.each do |k, v|
        c = snapshot(cfg, bin, v, k, depth + 1, seen)
        out[clean_name(cfg, out, k)] = c unless c.equal?(DROP)
      end
      out
    end

    # @param cfg [Hash]
    # @param bin [Array<Hash>]
    # @param val [Object]
    # @param depth [Integer]
    # @param seen [Seen]
    # @return [Hash]
    def self.ivars(cfg, bin, val, depth, seen)
      out = {}
      val.instance_variables.each do |ivar|
        name = ivar.to_s.delete_prefix("@")
        c = snapshot(cfg, bin, val.instance_variable_get(ivar), name, depth + 1, seen)
        out[clean_name(cfg, out, name)] = c unless c.equal?(DROP)
      end
      out
    end

    # A registered value used as a property name is masked like any other
    # string; names that mask alike take a counter, so none is lost.
    # @param cfg [Hash]
    # @param out [Hash]
    # @param key [String]
    # @return [String]
    def self.clean_name(cfg, out, key)
      return key unless key.is_a?(String)
      name = clean_string(cfg, key)
      return name if name == key || !out.key?(name)
      i = 1
      i += 1 while out.key?("#{name}##{i}")
      "#{name}##{i}"
    end

    # Does any message along the cause chain hold a registered value?
    # @param cfg [Hash]
    # @param err [Exception]
    # @return [Boolean]
    def self.dirty_chain?(cfg, err)
      seen = []
      until err.nil? || seen.any? { |s| s.equal?(err) }
        return true if clean_string(cfg, err.message.to_s) != err.message.to_s
        seen << err
        err = err.cause
      end
      false
    end

    # Clean a value on its way out. A string is redacted; an SDK error is
    # redacted IN PLACE (it is about to be raised, and its identity matters
    # to the caller); another exception's message cannot be rewritten, so a
    # changed one comes back as the same class carrying the cleaned text;
    # anything else comes back as a masked plain-data copy.
    # @param ctx [ProjectNameContext, #cleancfg]
    # @param val [Object]
    # @return [Object]
    def self.clean(ctx, val)
      cfg = config(ctx)

      return val if cfg["active"] == false

      return clean_string(cfg, val) if val.is_a?(String)

      bin = binary_bodies(ctx)

      if val.is_a?(Exception)
        if val.is_a?(ProjectNameError)
          val.msg = clean_string(cfg, val.msg.to_s)
          val.instance_variables.each do |ivar|
            name = ivar.to_s.delete_prefix("@")
            next if name == "ctx" || name == "msg"
            v = val.instance_variable_get(ivar)
            if v.is_a?(String)
              val.instance_variable_set(ivar,
                sensitive_key?(cfg, name) ? mask_value(cfg, v) : clean_string(cfg, v))
            elsif !v.nil? && !v.is_a?(Numeric) && v != true && v != false
              val.instance_variable_set(ivar, snapshot(cfg, bin, v, name, 1, Seen.new))
            end
          end
          return val
        end

        # full_message prints the cause chain, so a dirty cause is dropped:
        # a fresh exception carries none until it is raised.
        return val unless dirty_chain?(cfg, val)
        msg = clean_string(cfg, val.message.to_s)
        out = val.class.exception(msg)
        out.set_backtrace(val.backtrace) if val.backtrace
        return out
      end

      out = snapshot(cfg, bin, val, nil, 0, Seen.new)
      out.equal?(DROP) ? nil : out
    end

    # Every scalar under a sensitive name, at any depth and of any shape: a
    # credential mistyped as a map or a number is still a credential, and
    # the validation error that rejects it quotes it.
    # @param ctx [ProjectNameContext, #cleancfg]
    # @param val [Object]
    # @param under [Boolean]
    # @param depth [Integer]
    # @param seen [Array]
    # @return [void]
    def self.add_sensitive(ctx, val, under = false, depth = 0, seen = [])
      return if val.nil? || depth >= MAXDEPTH
      if val.is_a?(String) || val.is_a?(Numeric)
        [val.to_s, ProjectNameUtilities.scalar_text(val)].each { |text| add(ctx, text) } if under
        return
      end
      return unless val.is_a?(Hash) || val.is_a?(Array)
      return if seen.any? { |s| s.equal?(val) }
      seen << val
      if val.is_a?(Hash)
        val.each { |k, v| add_sensitive(ctx, v, under || key?(ctx, k), depth + 1, seen) }
      else
        val.each { |v| add_sensitive(ctx, v, under, depth + 1, seen) }
      end
    end

    # Registration skips these, wherever the model places them: entity blocks
    # hold settings and seeded records, the clean settings are no credential,
    # and each feature block is registered alone.
    UNREGISTERED = (["clean"] + (%w[feature] +
      %w[active keys values mask hint min].map { |key| "clean.#{key}" })
      .map { |id| option_path(id) }).uniq.freeze

    # A feature's name is not a field name: only the sensitive names inside
    # its settings count, so `secrets` does not make every setting a secret.
    # Entity blocks (per-entity settings, seeded records) hold no credential,
    # and nor do rbac's rules, keyed by entity and operation names.
    # @param ctx [ProjectNameContext, #cleancfg]
    # @param opts [Hash]
    # @return [void]
    def self.add_options(ctx, opts)
      add_sensitive(ctx, UNREGISTERED.reduce(opts) { |node, path| without(node, path.split(".")) })
      feature = ProjectNameStruct.getpath(opts, option_path("feature"))
      blocks = if feature.is_a?(Hash)
                 feature.to_a
               elsif feature.is_a?(Array)
                 feature.map { |b| [b.is_a?(Hash) ? b["name"] : nil, b] }
               else
                 [[nil, feature]]
               end
      blocks.each { |name, fopts| add_sensitive(ctx, plain_settings(fopts, name)) }
    end

    # A copy of the map with the value at the path left out; the given map is untouched.
    # @param node [Object]
    # @param keys [Array<String>]
    # @return [Object]
    def self.without(node, keys)
      return node unless node.is_a?(Hash) && node.key?(keys[0])
      out = node.dup
      if keys.length == 1
        out.delete(keys[0])
      else
        out[keys[0]] = without(node[keys[0]], keys[1..])
      end
      out
    end

    # @param block [Object]
    # @param name [String, nil]
    # @return [Object]
    def self.plain_settings(block, name)
      return block unless block.is_a?(Hash)
      block.reject { |k, _| k == "entity" || (name == "rbac" && k == "rules") }
    end

    # Is this key name sensitive under the context's clean configuration?
    # @param ctx [ProjectNameContext, #cleancfg]
    # @param key [Object]
    # @return [Boolean]
    def self.key?(ctx, key)
      sensitive_key?(config(ctx), key)
    end

    # Whether a named value is a secret: by its name, or by a registered value
    # it holds. Answered with clean off too: a redirect asks, not a diagnostic.
    # @param ctx [ProjectNameContext, #cleancfg]
    # @param key [Object]
    # @param value [Object]
    # @return [Boolean]
    def self.secret?(ctx, key, value)
      cfg = config(ctx)
      sensitive_key?(cfg, key) ||
        (value.is_a?(String) && cfg["values"].any? { |v| value.include?(v) })
    end
  end

  # @param ctx [ProjectNameContext, #cleancfg]
  # @param val [Object]
  # @return [Object]
  Clean = ->(ctx, val) { CleanSupport.clean(ctx, val) }

  # @param ctx [ProjectNameContext, #cleancfg]
  # @param value [Object]
  # @return [void]
  CleanAdd = ->(ctx, value) { CleanSupport.add(ctx, value) }

  # @param ctx [ProjectNameContext, #cleancfg]
  # @param key [Object]
  # @param value [Object]
  # @return [Boolean]
  CleanSecret = ->(ctx, key, value) { CleanSupport.secret?(ctx, key, value) }
end

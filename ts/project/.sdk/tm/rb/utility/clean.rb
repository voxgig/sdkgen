# ProjectName SDK utility: clean
require 'json'
require 'set'
require_relative '../schema'
require_relative '../core/error'
require_relative 'struct/voxgig_struct'
require_relative 'media'

module ProjectNameUtilities
  # Everything that leaves the pipeline passes through clean: the error, the
  # explain record, the serialised context, and whatever a feature emits.
  # Two layers: every registered secret VALUE (and its encoded forms) is
  # replaced wherever it appears in a string, and every value under a
  # sensitive KEY name is masked whatever it holds, in the JSON a string
  # holds as well. Inside the pipeline data stays raw, so a hook can still
  # read the header it must add to.
  module CleanSupport
    MAXDEPTH = 32
    CIRCULAR = "[circular]"

    # Marks a value the copy must omit (a Proc), as ts omits `undefined`.
    DROP = Object.new.freeze

    # The key of what stands in for a body of bytes; its value is the kind.
    BINARY = "binary$"

    # The escapes that a JSON string may hide a name, a value or a link behind.
    ESCAPED = /\\["\/u\\]/.freeze

    # An escape that the end of a text cuts short.
    CUT = /\\(?:u\h{0,3})?\z/i.freeze

    # Where a URL begins in a text, its scheme in any case: as it stands,
    # percent-encoded or in base64.
    URL_START = %r{https?(?:://|%3A%2F%2F)|[as][hf]r[0u][cu](?:[hf]m6ly|dovl)}i.freeze

    # The search of a text for held links stays linear while no link holds more
    # URLs than this.
    MOST_URLS = 8

    # How many JSON strings deep a text is searched: each doubles the backslashes
    # of what it holds.
    MAXNEST = 8

    # An escape in a JSON string, both halves of a surrogate pair in one; and
    # what no such string holds between its quotes.
    ESCAPE = /\\(?:u(?:[dD][89abAB]\h\h\\u[dD][c-fC-F]\h\h|\h{4})|["\\\/bfnrt])?|[\x00-\x1f"]/.freeze

    # What a JSON string escapes, half of a surrogate pair among it.
    UNSAFE = /[\x00-\x1f"\\]|\xED[\xA0-\xBF][\x80-\xBF]/n.freeze

    ESCAPES = { '"' => '\"', "\\" => "\\\\", "\b" => '\b', "\f" => '\f', "\n" => '\n', "\r" => '\r',
                "\t" => '\t' }.freeze
    SAID = ESCAPES.invert.merge('\/' => "/").freeze

    QUOTE, COLON, BACKSLASH, SPACE = "\":\\ ".bytes

    # What ends a value that is no list or map, and what matters in one that is.
    VALUE = /[\x00-\x20",\[\]{}]/.freeze
    NESTED = /"|[\[{]+|[\]}]+/.freeze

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

    # What one clean masks: beside the client's, the values that are secret to
    # its call alone, and the links that the call's records hold.
    # @param ctx [ProjectNameContext, #cleancfg]
    # @return [Hash]
    def self.call_config(ctx)
      cfg = config(ctx)
      own = ctx.respond_to?(:out) ? ctx.out["clean"] : nil
      links = call_links(ctx, cfg["min"])
      return cfg if own.nil? && links.nil?
      cfg.merge("values" => longest_first(cfg["values"] + (own || [])), "links" => links)
    end

    # The model says where a link may stand: its name need not tell a
    # capability. None is registered, for a list holds many, and an entity
    # keeps its own. The URLs come sorted, each with the place of the longest
    # other that it begins with; the forms that name no host are told by
    # standing alone.
    # @param ctx [ProjectNameContext, #cleancfg]
    # @param min [Integer]
    # @return [Hash, nil]
    def self.call_links(ctx, min)
      entity = ctx.respond_to?(:entity) ? ctx.entity : nil
      return nil unless entity.respond_to?(:get_name) && ctx.config.is_a?(Hash)
      paths = ctx.config.dig("entity", entity.get_name, "links")
      return nil unless paths.is_a?(Array)

      met = {}
      held = {}
      alone = {}
      add = lambda do |link|
        return unless link.is_a?(String) && min <= link.length && link.b.match?(%r{[/?]}) && !met.key?(link.b)
        met[link.b] = true
        forms(link.dup.force_encoding(Encoding::UTF_8)).each do |form|
          searched = form.b.start_with?(URL_START) && form.b.scan(URL_START).length <= MOST_URLS
          (searched ? held : alone)[form.b] = true
        end
      end

      fields = []
      paths.each do |path|
        if path.start_with?("header:")
          headers = ctx.response.respond_to?(:headers) ? ctx.response.headers : nil
          add.call(ProjectNameUtilities.header_value(headers, path.delete_prefix("header:").downcase))
        else
          fields << path.split(".")
        end
      end

      # Each value is read once, by identity: a record may hold itself.
      result = ctx.result
      body = result&.body
      resdata = result&.resdata
      nodes = [entity, ctx.reqdata, body, *(resdata.is_a?(Array) ? resdata : [resdata])]
      read = {}.compare_by_identity
      until nodes.empty?
        node = nodes.pop
        node = node.instance_variable_get(:@_data) if node.respond_to?(:get_name)
        next unless (node.is_a?(Hash) || node.is_a?(Array)) && !read.key?(node)
        read[node] = true
        if node.is_a?(Hash)
          fields.each { |names| add.call(names.reduce(node) { |at, name| at.is_a?(Hash) ? at[name] : nil }) }
          nodes.concat(node.values)
        else
          nodes.concat(node)
        end
      end

      # An answer already read has its text on the response before a result is made.
      text = result&.text
      if text.nil? && (response = ctx.response).respond_to?(:body)
        type = ProjectNameUtilities.header_value(response.headers, "content-type")
        text = response.body unless ProjectNameUtilities.binary_response?(ctx.point, type)
      end
      # An event stream, or an answer that did not parse, has its fields there alone.
      if text.is_a?(String) && (body.nil? || (body.is_a?(Hash) && !body[RAW_BODY].nil?))
        field_texts(text.b, fields.map { |names| names.last.b }).each(&add)
      end

      return nil if held.empty? && alone.empty?
      sort_links(held.keys).merge("alone" => alone)
    end

    # @param urls [Array<String>]
    # @return [Hash]
    def self.sort_links(urls)
      urls = urls.sort
      inner = []
      urls.each_with_index do |url, i|
        at = i - 1
        at = inner[at] while -1 < at && !url.start_with?(urls[at])
        inner << at
      end
      { "urls" => urls, "inner" => inner }
    end

    # The longest URL held that a text begins with at a place. Each one that it
    # does begins the last of them sorted before the text as well. A slice
    # copies, so the text is read only as far as a URL held still follows it.
    # @param links [Hash]
    # @param text [String]
    # @param start [Integer]
    # @return [String, nil]
    def self.link_at(links, text, start)
      urls = links["urls"]
      at = 0
      size = 64
      head = text.byteslice(start, size)
      loop do
        at = (at...urls.size).bsearch { |i| urls[i] > head } || urls.size
        break if head.bytesize < size || urls.size <= at || !urls[at].start_with?(head)
        size *= 2
        head = text.byteslice(start, size)
      end
      at -= 1
      at = links["inner"][at] while -1 < at && !head.start_with?(urls[at])
      -1 < at ? urls[at] : nil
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

    PCT = (0..255).to_h { |byte| [byte.chr, format("%%%02X", byte)] }.freeze

    # encodeURIComponent, byte for byte: the form a query credential travels in.
    # @param value [String]
    # @return [String]
    def self.pct(value)
      value.b.gsub(/[^A-Za-z0-9\-_.!~*'()]/, PCT)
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

    # Longest first, so a prefix of one value cannot break another.
    # @param values [Array<String>]
    # @return [Array<String>]
    def self.longest_first(values)
      values.sort_by { |v| -v.length }
    end

    # Requests on other threads clean while one registers, so a registration
    # publishes a new list and never changes a published one.
    REGISTERING = Mutex.new

    # The values with one more secret among them, as bytes. Idempotent; shorter
    # than `min` is not a secret the SDK can mask without blanking ordinary text.
    # @param values [Array<String>]
    # @param min [Integer]
    # @param value [Object]
    # @return [Array<String>]
    def self.register(values, min, value)
      return values unless value.is_a?(String) && value.length >= min
      added = forms(value).select { |form| form.length >= min }.map(&:b) - values
      added.empty? ? values : longest_first(values + added)
    end

    # @param ctx [ProjectNameContext, #cleancfg]
    # @param value [Object]
    # @return [void]
    def self.add(ctx, value)
      cfg = config(ctx)
      REGISTERING.synchronize { cfg["values"] = register(cfg["values"], cfg["min"], value) }
      nil
    end

    # For a value that is a secret of this call alone, which ends with it: a
    # client that kept each would hold and search more with every download.
    # @param ctx [ProjectNameContext, #cleancfg]
    # @param value [Object]
    # @return [void]
    def self.add_call(ctx, value)
      return add(ctx, value) unless ctx.respond_to?(:out)
      ctx.out["clean"] = register(ctx.out["clean"] || [], config(ctx)["min"], value)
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

    # As mask_value, for bytes out of a text.
    # @param cfg [Hash]
    # @param bytes [String]
    # @return [String]
    def self.mask_bytes(cfg, bytes)
      mask_value(cfg, characters(bytes)).b
    end

    # Read as bytes, so that a place in the text is found without counting its
    # characters, and no text is refused for how it is encoded.
    # @param cfg [Hash]
    # @param text [String]
    # @param nest [Integer]
    # @return [String]
    def self.clean_string(cfg, text, nest = 0)
      bytes = text.b
      links = cfg["links"]
      return mask_bytes(cfg, bytes).force_encoding(text.encoding) if links && links["alone"].key?(bytes)
      spans = bytes.include?('"') ? field_spans(cfg, bytes, nest) : []
      spans.concat(link_spans(cfg, links, bytes)) if links
      out = mask_spans(cfg, bytes, spans)
      cfg["values"].each do |value|
        next unless out.include?(value)
        masked = mask_bytes(cfg, value)
        out = out.gsub(value) { masked }
      end
      out.equal?(bytes) ? text : out.force_encoding(text.encoding)
    end

    # The secrets of a text are masked at once: a mask could hide a name or a
    # link from the next search. A registered value that holds a field, as a key
    # file does, is masked whole. A span is where it stands, from one place to
    # another, and what to write there.
    # @param cfg [Hash]
    # @param text [String]
    # @param spans [Array<Array>]
    # @return [String]
    def self.mask_spans(cfg, text, spans)
      return text if spans.empty?

      cfg["values"].each do |value|
        at = text.index(value)
        until at.nil?
          spans << [at, at + value.bytesize, mask_bytes(cfg, value)]
          at = text.index(value, at + value.bytesize)
        end
      end

      out = "".b
      last = [0, 0, ""]
      # Of two that stand in one place, the first found is written.
      spans.sort_by.with_index { |(from, to, _), i| [from, -to, i] }.each do |span|
        if last[1] <= span[0]
          out << last[2] << text.byteslice(last[1], span[0] - last[1])
          last = span
        elsif last[1] < span[1]
          last = [last[0], span[1], cfg["mask"].b]
        end
      end
      out << last[2] << text.byteslice(last[1], text.bytesize)
    end

    # @param cfg [Hash]
    # @param links [Hash]
    # @param text [String]
    # @return [Array<Array>]
    def self.link_spans(cfg, links, text)
      spans = []
      text.scan(URL_START) do
        at = $~.begin(0)
        link = link_at(links, text, at)
        spans << [at, at + link.bytesize, mask_bytes(cfg, link)] unless link.nil?
      end
      spans
    end

    # JSON inside a text: what stands under a sensitive name, and each string
    # that holds JSON or a link in turn. A text need not begin where a string
    # does, so each quote may open one: every second quote belongs to the same
    # reading, which masks a value within another once.
    # @param cfg [Hash]
    # @param text [String]
    # @param nest [Integer]
    # @return [Array<Array>]
    def self.field_spans(cfg, text, nest)
      spans = []
      named = Hash.new do |names, token|
        name = unquote(token)
        names[token] = !name.nil? && sensitive_key?(cfg, characters(name))
      end
      alone = cfg["links"] ? cfg["links"]["alone"] : {}
      masked = [0, 0]
      reading = 0
      at = text.index('"')
      until at.nil?
        ends = string_end(text, at)
        token = text.byteslice(at, ends - at)
        start = field_value(text, ends)
        if masked[reading] <= start && named[token]
          to = masked[reading] = value_end(text, start)
          value = text.byteslice(start, to - start)
          unless value.empty? || "null" == value
            held = unquote(value)
            spans << [start, to, quote(held.nil? ? cfg["mask"].b : mask_bytes(cfg, held))]
          end
        end
        held = token.match?(ESCAPED) ? unquote_cut(token) : nil
        unless held.nil?
          clear = nest < MAXNEST ? clean_string(cfg, held, nest + 1) : cfg["mask"].b
          spans << [at, ends, quote(clear)] unless held == clear
        end
        link = alone.empty? ? "" : between(token)
        spans << [at + 1, at + 1 + link.bytesize, mask_bytes(cfg, link)] if alone.key?(link)
        reading = 1 - reading
        at = text.index('"', [at + 1, ends - 1].max)
      end
      spans
    end

    # Where the value of a JSON field begins, for a name that ends at a place;
    # -1 where no value follows it.
    # @param text [String]
    # @param at [Integer]
    # @return [Integer]
    def self.field_value(text, at)
      colon = past_space(text, at)
      COLON == text.getbyte(colon) ? past_space(text, colon + 1) : -1
    end

    # @param text [String]
    # @param at [Integer]
    # @return [Integer]
    def self.past_space(text, at)
      return at if (text.getbyte(at) || SPACE) > SPACE
      text.index(/[^\x00-\x20]/, at) || text.bytesize
    end

    # What a text states, as JSON does, for each field of these names, however
    # it spells them.
    # @param text [String]
    # @param names [Array<String>]
    # @return [Array<String, nil>]
    def self.field_texts(text, names)
      out = []
      at = text.index('"')
      until at.nil?
        ends = string_end(text, at)
        start = field_value(text, ends)
        if -1 < start && QUOTE == text.getbyte(start) && names.include?(unquote(text.byteslice(at, ends - at)))
          out << unquote_cut(text.byteslice(start, string_end(text, start) - start))
        end
        at = text.index('"', [at + 1, ends - 1].max)
      end
      out
    end

    # Past the JSON string that begins at a place: a quote ends it unless an odd
    # run of backslashes stands before that quote.
    # @param text [String]
    # @param at [Integer]
    # @return [Integer]
    def self.string_end(text, at)
      while (at = text.index('"', at + 1))
        return at + 1 if BACKSLASH != text.getbyte(at - 1) || (at - text.rindex(/[^\\]/, at - 1)).odd?
      end
      text.bytesize
    end

    # Past the JSON value that begins at a place, a list or a map whole.
    # @param text [String]
    # @param at [Integer]
    # @return [Integer]
    def self.value_end(text, at)
      depth = 0
      while (at = text.index(depth.zero? ? VALUE : NESTED, at))
        run = $~[0]
        if '"' == run
          at = string_end(text, at)
          return at if depth.zero?
        elsif run.start_with?("[", "{")
          depth += run.bytesize
          at += run.bytesize
        elsif depth <= run.bytesize
          return at + depth
        else
          depth -= run.bytesize
          at += run.bytesize
        end
      end
      text.bytesize
    end

    # What a JSON string says; nil where the text is no whole one. By hand, as
    # JSON.parse takes escapes that JSON has not, and refuses half of a
    # surrogate pair.
    # @param token [String]
    # @return [String, nil]
    def self.unquote(token)
      return nil unless 1 < token.bytesize && token.start_with?('"') && token.end_with?('"')
      inside = token.byteslice(1, token.bytesize - 2)
      return inside unless inside.include?("\\")
      inside.gsub(ESCAPE) do |found|
        next SAID[found] if SAID.key?(found)
        return nil unless found.start_with?('\u')
        high, low = found.delete_prefix('\u').split('\u').map(&:hex)
        [low.nil? ? high : 0x10000 + ((high - 0xD800) << 10) + low - 0xDC00].pack("U").b
      end
    end

    # A JSON string as JSON.stringify writes it.
    # @param text [String]
    # @return [String]
    def self.quote(text)
      '"' + text.gsub(UNSAFE) { |found| ESCAPES[found] || format('\u%04x', found.unpack1("U")) } + '"'
    end

    # What stands between a string's quotes, the last of which a cut text lacks.
    # @param token [String]
    # @return [String]
    def self.between(token)
      token.byteslice(1...(1 < token.bytesize && token.end_with?('"') ? -1 : nil))
    end

    # As unquote, for a string that may run past the end of its text.
    # @param token [String]
    # @return [String, nil]
    def self.unquote_cut(token)
      unquote(token) || unquote(token + '"') || unquote(token.sub(CUT, "") + '"')
    end

    # Bytes out of a text, as the characters they stand for.
    # @param bytes [String]
    # @return [String]
    def self.characters(bytes)
      bytes.dup.force_encoding(Encoding::UTF_8).scrub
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
        if untaken_link?(ctx) || ProjectNameUtilities.binary_response?(point, type)
          result = ctx.respond_to?(:result) ? ctx.result : nil
          text = result.respond_to?(:text) ? result.text : nil
          bodies << { "live" => [response.body, text].select(&known),
            "type" => type.empty? ? nil : type, "sized" => false }
        end
      end

      bodies.reject { |bin| bin["live"].empty? }
    end

    # What a link states for itself is a secret of its call once the link is taken, so
    # the text of the answer that holds the link is not shown before.
    # @param ctx [ProjectNameContext, #cleancfg]
    # @return [Boolean]
    def self.untaken_link?(ctx)
      transfer = ProjectNameUtilities.call_transfer(ctx)
      transfer.is_a?(Hash) && !transfer["answered"].nil? && ctx.respond_to?(:result) &&
        !ctx.result.nil? && ctx.result.body.nil?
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
    # @param seen [Array]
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

      return CIRCULAR if depth >= MAXDEPTH || seen.any? { |s| s.equal?(val) }

      return cfg["mask"] if sensitive_key?(cfg, key)

      desc = describe_binary(val, bin)
      return desc unless desc.nil?

      seen.push(val)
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
        seen.pop
      end
    end

    # @param cfg [Hash]
    # @param bin [Array<Hash>]
    # @param val [Hash]
    # @param depth [Integer]
    # @param seen [Array]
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
    # @param seen [Array]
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
      return val if config(ctx)["active"] == false

      cfg = call_config(ctx)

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
              val.instance_variable_set(ivar, snapshot(cfg, bin, v, name, 1, []))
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

      out = snapshot(cfg, bin, val, nil, 0, [])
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

    # Whether a named value is a secret: by its name, or by what in it a clean
    # would mask. Answered with clean off too: a redirect asks, not a diagnostic.
    # @param ctx [ProjectNameContext, #cleancfg]
    # @param key [Object]
    # @param value [Object]
    # @return [Boolean]
    def self.secret?(ctx, key, value)
      cfg = call_config(ctx)
      sensitive_key?(cfg, key) || (value.is_a?(String) && clean_string(cfg, value) != value)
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
  # @param value [Object]
  # @return [void]
  CleanAddCall = ->(ctx, value) { CleanSupport.add_call(ctx, value) }

  # @param ctx [ProjectNameContext, #cleancfg]
  # @param key [Object]
  # @param value [Object]
  # @return [Boolean]
  CleanSecret = ->(ctx, key, value) { CleanSupport.secret?(ctx, key, value) }
end

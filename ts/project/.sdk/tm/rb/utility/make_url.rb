# ProjectName SDK utility: make_url
require_relative 'struct/voxgig_struct'
require_relative 'param'
module ProjectNameUtilities
  # @param ctx [ProjectNameContext]
  # @return [Array(String, nil), Array(nil, ProjectNameError)]
  MakeUrl = ->(ctx) {
    spec = ctx.spec
    result = ctx.result

    return "", ctx.make_error("url_no_spec", "Expected context spec property to be defined.") unless spec
    return "", ctx.make_error("url_no_result", "Expected context result property to be defined.") unless result

    # join merges the // in a path's own query or a followed link; with no origin before it, a leading // names a host.
    path = spec.path.is_a?(String) ? spec.path : ""
    route = PartUrl.call(path)[0]
    tail = path[route.length..]
    url = ProjectNameStruct.join([spec.base, spec.prefix, route, spec.suffix], "/", true)
    followed = spec.respond_to?(:followed) && spec.followed
    url = "#{spec.base}/#{route.sub(spec.base.empty? ? %r{\A/+} : %r{\A/}, "")}" if followed
    handled = ProjectNameUtilities.through_handle?(ctx)
    resmatch = handled && ctx.match.is_a?(Hash) ? ctx.match.dup : {}

    # Sent with the request, never recorded as the entity's match.
    authquery = (spec.respond_to?(:authquery) ? spec.authquery : nil) || []

    # A route ending in a slash keeps it, as defined or as passed to direct(), for
    # Django, and a host with no path takes /, or luasocket reads a query as the host.
    # A followed link keeps its own ending, whatever the route's.
    orig = ctx.point && !followed ? ProjectNameStruct.getprop(ctx.point, "orig") : nil
    slashed = (orig.is_a?(String) && PartUrl.call(orig)[0].end_with?("/")) || route.end_with?("/")
    if slashed && spec.suffix.to_s.empty? && !url.end_with?("/")
      url += "/"
    end
    authority = url.index("://")
    url += "/" if authority && 0 < authority && url[(authority + 3)..] !~ %r{[/?#]}

    param_items = ProjectNameStruct.items(spec.params)
    if param_items
      param_items.each do |item|
        key = item[0]
        val = item[1]
        sent = ProjectNameUtilities.simple_items(val).map { |part| ProjectNameUtilities.utf8(ProjectNameUtilities.wire_text(part)) }
        if !sent.empty? && key.is_a?(String)
          placeholder = "{#{key}}"
          val_str = sent.join(",")
          # A whole . or .. in the route is a dot segment, which moves the request to another one.
          if [".", ".."].include?(val_str) && url.include?(placeholder)
            return "", ctx.make_error("url_param_invalid", "URL path parameter #{key} cannot be \"#{val_str}\".")
          end
          encoded = sent.map { |text| ProjectNameStruct.escurl(text) }.join(",")
          url = url.gsub(placeholder, encoded)
          tail = tail.gsub(placeholder, encoded)
          resmatch[key] = val
        end
      end
    end

    # A placeholder left in the route would send the request to the wrong route.
    # The base's own placeholders are server variables, resolved with the options.
    base = spec.base.is_a?(String) ? spec.base.sub(%r{/+\z}, "") : ""
    unfilled = (url.delete_prefix(base) + tail).scan(/\{[^{}\/]+\}/)
    unless unfilled.empty?
      return "", ctx.make_error("url_param_missing", "URL path has no value for #{unfilled.join(', ')}.")
    end

    # Append query string from spec.query.
    _, own, fragment = PartUrl.call(tail)
    url += own
    qsep = own.empty? ? "?" : own.end_with?("?", "&") ? "" : "&"
    query_items = ProjectNameStruct.items(spec.respond_to?(:query) ? spec.query : nil)
    if query_items
      query_items.each do |item|
        key = item[0]
        val = item[1]
        if !val.nil? && key.is_a?(String)
          MakeUrlQueryPairs.call(ctx, key, val).each do |pair|
            url += qsep + pair
            qsep = "&"
          end
          resmatch[key] = val unless handled || authquery.include?(key)
        end
      end
    end

    # A read that sends the match leaves it as it was.
    result.resmatch = resmatch unless ProjectNameUtilities.sends_match?(ctx)
    return url + fragment, nil
  }

  # A text in the encoding a URL holds it in, whatever its own. Bytes that are no
  # UTF-8 stay as they are.
  # @param text [String]
  # @return [String]
  def self.utf8(text)
    return text.encode(Encoding::UTF_8) unless Encoding::BINARY == text.encoding
    read = text.dup.force_encoding(Encoding::UTF_8)
    read.valid_encoding? ? read : text
  rescue EncodingError
    text
  end

  # A URL's or a path's route, its query with the ?, and its fragment with the #.
  PartUrl = ->(url) { url.match(/\A([^?#]*)(\??[^#]*)(.*)\z/m).captures }

  MAKE_URL_QUERY_DELIMITER = {
    "spaceDelimited" => "%20", "pipeDelimited" => "%7C", "tabDelimited" => "%09"
  }.freeze

  # A query value as its parameter's style and explode send it, where OpenAPI's
  # default is form and exploded. An empty list or map sends nothing, and a nil
  # no text.
  MakeUrlQueryPairs = ->(ctx, key, val) {
    esc = ->(v) { v.nil? ? "" : ProjectNameStruct.escurl(ProjectNameUtilities.utf8(ProjectNameUtilities.wire_text(v))) }
    islist = ProjectNameStruct.islist(val)
    ismap = ProjectNameStruct.ismap(val)
    return [esc.(key) + "=" + esc.(val)] unless islist || ismap
    # A name that a followed link repeats goes out as the link has it.
    followed = ctx.spec.respond_to?(:followed) && ctx.spec.followed
    arg = followed ? nil : ProjectNameUtilities.query_arg(ctx.point, key)
    style = ProjectNameStruct.getprop(arg, "style")
    style = "form" unless style.is_a?(String)
    explode = ProjectNameStruct.getprop(arg, "explode")
    explode = "form" == style unless [true, false].include?(explode)
    entries = ProjectNameStruct.items(val)
    if "deepObject" == style
      brackets = ->(name, v) { ProjectNameUtilities.deep_pairs(name, v).map { |at, item| esc.(at) + "=" + esc.(item) } }
      return brackets.(key, val) if islist
      # A list of plain values under a name of the map is one text, with commas.
      return entries.flat_map do |k, v|
        name = key + "[" + k + "]"
        next brackets.(name, v.nil? ? "" : v) unless ProjectNameUtilities.flat?(v)
        sent = ProjectNameUtilities.simple_items(v)
        sent.empty? ? [] : [esc.(name) + "=" + sent.map(&esc).join("%2C")]
      end
    end
    return entries.map { |k, v| esc.(islist ? key : k) + "=" + esc.(v) } if explode
    parts = entries.flat_map { |k, v| islist ? [esc.(v)] : [esc.(k), esc.(v)] }
    parts.empty? ? [] : [esc.(key) + "=" + parts.join(MAKE_URL_QUERY_DELIMITER.fetch(style, ","))]
  }
end

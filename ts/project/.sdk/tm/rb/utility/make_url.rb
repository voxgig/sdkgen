# ProjectName SDK utility: make_url
require_relative 'struct/voxgig_struct'
module ProjectNameUtilities
  # @param ctx [ProjectNameContext]
  # @return [Array(String, nil), Array(nil, ProjectNameError)]
  MakeUrl = ->(ctx) {
    spec = ctx.spec
    result = ctx.result

    return "", ctx.make_error("url_no_spec", "Expected context spec property to be defined.") unless spec
    return "", ctx.make_error("url_no_result", "Expected context result property to be defined.") unless result

    url = ProjectNameStruct.join([spec.base, spec.prefix, spec.path, spec.suffix], "/", true)
    # join merges the // a followed link may hold; with no origin before it, a leading // names a host.
    followed = spec.respond_to?(:followed) && spec.followed
    url = "#{spec.base}/#{spec.path.sub(spec.base.empty? ? %r{\A/+} : %r{\A/}, "")}" if followed
    resmatch = {}

    # Sent with the request, never recorded as the entity's match.
    authquery = (spec.respond_to?(:authquery) ? spec.authquery : nil) || []

    # A route ending in a slash keeps it, as defined or as passed to direct(), for
    # Django, and a host with no path takes /, or luasocket reads a query as the host.
    # A followed link keeps its own ending, whatever the route's.
    orig = ctx.point && !followed ? ProjectNameStruct.getprop(ctx.point, "orig") : nil
    slashed = (orig.is_a?(String) && orig.end_with?("/")) ||
      (spec.path.is_a?(String) && spec.path.end_with?("/"))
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
        if val && key.is_a?(String)
          placeholder = "{#{key}}"
          val_str = val.is_a?(String) ? val : val.to_s
          # A whole . or .. is a dot segment, which moves the request to another route.
          if [".", ".."].include?(val_str)
            return "", ctx.make_error("url_param_invalid", "URL path parameter #{key} cannot be \"#{val_str}\".")
          end
          encoded = ProjectNameStruct.escurl(val_str)
          url = url.gsub(placeholder, encoded)
          resmatch[key] = val
        end
      end
    end

    # A placeholder left in the route would send the request to the wrong route.
    # The base's own placeholders are server variables, resolved with the options.
    base = spec.base.is_a?(String) ? spec.base.sub(%r{/+\z}, "") : ""
    route = url.delete_prefix(base)
    unfilled = route.scan(/\{[^{}\/]+\}/)
    unless unfilled.empty?
      return "", ctx.make_error("url_param_missing", "URL path has no value for #{unfilled.join(', ')}.")
    end

    # Append query string from spec.query.
    qsep = "?"
    query_items = ProjectNameStruct.items(spec.respond_to?(:query) ? spec.query : nil)
    if query_items
      query_items.each do |item|
        key = item[0]
        val = item[1]
        if val && key.is_a?(String)
          MakeUrlQueryPairs.call(ctx, key, val).each do |pair|
            url += qsep + pair
            qsep = "&"
          end
          resmatch[key] = val unless authquery.include?(key)
        end
      end
    end

    result.resmatch = resmatch
    return url, nil
  }

  MAKE_URL_QUERY_DELIMITER = {
    "spaceDelimited" => "%20", "pipeDelimited" => "%7C", "tabDelimited" => "%09"
  }.freeze

  # A query value as its parameter's style and explode send it, where OpenAPI's
  # default is form and exploded. An empty list or map sends nothing.
  MakeUrlQueryPairs = ->(ctx, key, val) {
    esc = ->(v) { ProjectNameStruct.escurl(v.is_a?(String) ? v : v.to_s) }
    islist = ProjectNameStruct.islist(val)
    ismap = ProjectNameStruct.ismap(val)
    return [esc.(key) + "=" + esc.(val)] unless islist || ismap
    ql = ctx.point ? ProjectNameStruct.getpath(ctx.point, "args.query") : nil
    ql = [] unless ql.is_a?(Array)
    arg = ql.find { |a| key == ProjectNameStruct.getprop(a, "orig") } ||
      ql.find { |a| key == ProjectNameStruct.getprop(a, "name") }
    style = ProjectNameStruct.getprop(arg, "style")
    style = "form" unless style.is_a?(String)
    explode = ProjectNameStruct.getprop(arg, "explode")
    explode = "form" == style unless [true, false].include?(explode)
    entries = ProjectNameStruct.items(val)
    if ismap && "deepObject" == style
      return entries.map { |k, v| esc.(key + "[" + k + "]") + "=" + esc.(v) }
    end
    return entries.map { |k, v| esc.(islist ? key : k) + "=" + esc.(v) } if explode
    parts = entries.flat_map { |k, v| islist ? [esc.(v)] : [esc.(k), esc.(v)] }
    parts.empty? ? [] : [esc.(key) + "=" + parts.join(MAKE_URL_QUERY_DELIMITER.fetch(style, ","))]
  }
end

# ProjectName SDK paging feature
#
# Pagination support for list operations. On the way out (PreRequest) it
# stamps page/limit (or a cursor) into the request query; on the way back
# (PreResult) it reads the server's pagination signals - a Link rel="next"
# header, X-Page/X-Next-Page/X-Total-Count headers, or next/cursor/
# nextCursor/hasMore fields in the body (snake_case forms too) - and records
# them on result.paging and the caller's ctrl paging. A per-call ctrl paging value (page or cursor) takes
# priority. Parameter names ("pageParam", "limitParam", "cursorParam"),
# "startPage" (default 1) and page size ("limit") are configurable.

require 'uri'
require_relative 'base_feature'
require_relative '../utility/option'

class ProjectNamePagingFeature < ProjectNameBaseFeature
  def initialize
    super
    @version = "0.0.1"
    @name = "paging"
    # Inactive until init (feature_init only fires init when active).
    @active = false
    @client = nil
    @options = {}
  end

  def init(ctx, options)
    @client = ctx.client
    @options = options.is_a?(Hash) ? options : {}
    @active = @options["active"] == true
  end

  def PreRequest(ctx)
    return unless @active
    return unless _list?(ctx)
    spec = ctx.spec
    return if spec.nil?
    spec.query = {} if spec.query.nil?

    page_param = @options["pageParam"] || "page"
    limit_param = @options["limitParam"] || "limit"
    cursor_param = @options["cursorParam"] || "cursor"

    # A per-call cursor/page from ctrl takes priority (used by auto-iteration).
    paging = {}
    if ctx.ctrl && ctx.ctrl.respond_to?(:paging) && ctx.ctrl.paging.is_a?(Hash)
      paging = ctx.ctrl.paging
    end

    # GraphQL paginates through operation VARIABLES, not the query string.
    # This hook runs after make_spec, so spec.body already holds the
    # { query, variables } envelope, and before make_fetch_def serialises it.
    if "graphql" == ProjectNameStruct.getprop(ctx.point, "kind")
      _graphql_pre_request(ctx, paging)
      return
    end

    if !paging["cursor"].nil?
      _place(ctx, cursor_param)[cursor_param] = paging["cursor"]
    elsif paging["next"].is_a?(String) && !_foreign?(paging["next"], spec.base)
      _follow(spec, paging["next"])
    else
      # A record written back by PreResult holds the page just fetched as
      # "page" and the one to fetch as "nextPage", so nextPage wins.
      page = paging["nextPage"].nil? ? paging["page"] : paging["nextPage"]
      if page.nil? && !_by_cursor?(ctx.point, cursor_param, page_param)
        page = @options["startPage"] || 1
      end
      _fill(ctx, page_param, page)
    end

    _fill(ctx, limit_param, @options["limit"])
  end

  # Relay pagination: the cursor is the `after` variable (or whatever the
  # model named it), and the page size is `first`.
  def _graphql_pre_request(ctx, paging)
    body = ctx.spec.body
    return unless body.is_a?(Hash)

    variables = body["variables"]
    unless variables.is_a?(Hash)
      variables = {}
      body["variables"] = variables
    end

    after_var = @options["afterVar"] || "after"
    first_var = @options["firstVar"] || "first"

    # Only bind variables the operation actually declares, or the server
    # rejects the document.
    declared = {}
    varlist = ProjectNameStruct.getpath(ctx.point, "graphql.vars")
    if varlist.is_a?(Array)
      varlist.each do |v|
        name = ProjectNameStruct.getprop(v, "name")
        declared[name] = true unless name.nil?
      end
    end

    if !paging["cursor"].nil? && declared[after_var]
      variables[after_var] = paging["cursor"]
    end

    if !@options["limit"].nil? && variables[first_var].nil? && declared[first_var]
      variables[first_var] = @options["limit"]
    end
  end

  def PreResult(ctx)
    return unless @active
    return unless _list?(ctx)
    result = ctx.result
    return if result.nil?

    headers = result.headers || {}
    body = result.body

    # The parts of a page the model finds in the answer. Each is read at its
    # path alone, and the others under their usual names in the body.
    form = _form(ctx.point)

    paging = {
      "page" => _num(_header(headers, "x-page")),
      "totalCount" => _num(_header(headers, "x-total-count")),
      "nextPage" => _num(_header(headers, "x-next-page")),
      "next" => nil,
      "cursor" => nil,
      "foreign" => nil,
      "hasMore" => false,
    }
    paging["totalCount"] = _num(_mark(_at(result, form["total"]))) if paging["totalCount"].nil?

    # Set when the response states hasMore outright, rather than leaving it
    # to be inferred from the presence of a cursor.
    explicit_more = false

    # Relay connections carry the cursor in pageInfo, at the path the model
    # recorded for this op.
    page = ProjectNameStruct.getpath(ctx.point, "graphql.page")
    if page.is_a?(Hash) && body.is_a?(Hash)
      # `connpath` locates the connection object inside the response envelope
      # (data.<field>); the cursor/more paths are relative to it.
      connpath = page["connpath"]
      conn = body
      if connpath.is_a?(String) && "" != connpath
        sub = ProjectNameStruct.getpath(body, connpath)
        conn = sub unless sub.nil?
      end

      cursorpath = page["cursor"]
      if cursorpath.is_a?(String) && "" != cursorpath
        cursor = ProjectNameStruct.getpath(conn, cursorpath)
        paging["cursor"] = cursor unless cursor.nil?
      end

      morepath = page["more"]
      if morepath.is_a?(String) && "" != morepath
        more = ProjectNameStruct.getpath(conn, morepath)
        if more == true || more == false
          paging["hasMore"] = more
          explicit_more = true
        end
      end
    end

    # Link: <...>; rel="next"
    link = _header(headers, "link")
    unless link.nil?
      m = /<([^>]+)>\s*;\s*rel="?next"?/i.match(link.to_s)
      paging["next"] = m[1] if m
    end

    nxt = _mark(_at(result, form["next"]))
    paging[_link?(nxt) ? "next" : "cursor"] = nxt unless nxt.nil?
    paging["cursor"] = _mark(_at(result, form["cursor"])) unless form["cursor"].nil?
    more = _at(result, form["more"])
    if more == true || more == false
      paging["hasMore"] = more
      explicit_more = true
    end

    # Body-level signals; snake_case forms are read first so camelCase wins.
    if body.is_a?(Hash)
      if form["next"].nil? && !body["next"].nil?
        if _link?(body["next"])
          paging["next"] = paging["next"] || body["next"]
        elsif form["cursor"].nil?
          paging["cursor"] = body["next"]
        end
      end
      if form["cursor"].nil?
        ["next_cursor", "cursor", "nextCursor"].each do |name|
          paging["cursor"] = body[name] unless body[name].nil?
        end
      end
      if paging["nextPage"].nil?
        np = body["nextPage"].nil? ? body["next_page"] : body["nextPage"]
        paging["nextPage"] = np if np.is_a?(Numeric) || np.is_a?(String)
      end
      ["has_more", "hasMore"].each do |name|
        next unless form["more"].nil? && [true, false].include?(body[name])
        paging["hasMore"] = body[name]
        explicit_more = true
      end
    end

    # A link to another origin is recorded, never followed, and ends the walk.
    base = ctx.spec ? ctx.spec.base : ProjectNameUtilities.option(ctx, ProjectNameUtilities::OPTION["base"])
    paging["next"] = _resolve(paging["next"], ctx.spec.url) if paging["next"].is_a?(String) && ctx.spec
    if !paging["next"].nil? && _foreign?(paging["next"], base)
      paging["foreign"] = paging["next"]
      paging["next"] = nil
    end

    # Cursor presence only INFERS another page. When the server stated the
    # answer outright — relay's `hasNextPage: false`, or a body `hasMore` —
    # that wins: a final page normally carries both an end cursor and
    # hasNextPage false, and inferring from the cursor there would send the
    # caller back for a page that does not exist, forever.
    unless explicit_more
      paging["hasMore"] = paging["hasMore"] ||
        !paging["next"].nil? || !paging["cursor"].nil? || !paging["nextPage"].nil?
    end

    if !paging["foreign"].nil? && paging["cursor"].nil? && paging["nextPage"].nil?
      paging["hasMore"] = false
    end

    result.paging = paging

    if ctx.ctrl && ctx.ctrl.respond_to?(:paging=)
      # The Context shares the caller's paging hash by reference, so refill
      # it in place; a fresh hash on ctrl never reaches the caller.
      if ctx.ctrl.paging.is_a?(Hash)
        ctx.ctrl.paging.clear
        ctx.ctrl.paging.merge!(paging)
      else
        ctx.ctrl.paging = paging
      end
    end

    @client.instance_variable_set(:@_paging, { "last" => paging })
  end

  # Where the model says a list on this point puts the parts of a page.
  def _form(point)
    form = ProjectNameStruct.getpath(point, "transform.page")
    form.is_a?(Hash) ? form : {}
  end

  # What the answer holds at a path the model writes between backticks.
  def _at(result, path)
    return nil unless path.is_a?(String)
    ProjectNameStruct.getpath({ "headers" => result.headers, "body" => result.body }, path.delete("`"))
  end

  # A cursor, a link or a count is text or a number. An empty text is none, as
  # a last page's cursor often is.
  def _mark(val)
    (val.is_a?(Numeric) || val.is_a?(String)) && "" != val ? val : nil
  end

  # Where a name travels: in the body where the route's body declares it, else
  # in the query.
  def _place(ctx, name)
    spec = ctx.spec
    return spec.query unless _in_body?(ctx.point, name)
    spec.body = {} if spec.body.nil?
    spec.body.is_a?(Hash) ? spec.body : spec.query
  end

  def _fill(ctx, name, val)
    place = _place(ctx, name)
    place[name] = val if !val.nil? && place[name].nil?
  end

  def _in_body?(point, name)
    fields = ProjectNameStruct.getprop(point, "fields")
    fields.is_a?(Array) && fields.include?(name)
  end

  def _declares?(point, name)
    query = ProjectNameStruct.getpath(point, "args.query")
    _in_body?(point, name) || (query.is_a?(Array) ? query : []).any? do |arg|
      name == ProjectNameStruct.getprop(arg, "name") || name == ProjectNameStruct.getprop(arg, "orig")
    end
  end

  # A route that takes or answers a cursor and declares no page number starts
  # without one, since its server may refuse a parameter it does not declare.
  def _by_cursor?(point, cursor_param, page_param)
    !_declares?(point, page_param) &&
      (!_form(point)["cursor"].nil? || _declares?(point, cursor_param))
  end

  PAGING_ORIGIN = %r{\A[a-z][a-z0-9+.-]*://[^/?#]*}i

  # Under the `next` option's default, a URL or an absolute path is a link and
  # anything else a cursor; `cursor` and `url` pin the reading.
  def _link?(nxt)
    return false unless nxt.is_a?(String)
    mode = @options["next"] || "auto"
    mode == "url" ||
      (mode != "cursor" && (PAGING_ORIGIN.match?(nxt) || nxt.start_with?("/")))
  end

  def _origin(text)
    m = text.is_a?(String) ? PAGING_ORIGIN.match(text) : nil
    m ? m[0].downcase : ""
  end

  def _foreign?(link, base)
    origin = _origin(link)
    origin != "" && origin != _origin(base)
  end

  PAGING_SCHEME = /\A[a-z][a-z0-9+.-]*:/i
  PAGING_HOLDER = "http://placeholder.invalid"

  # RFC 3986 reference resolution against the URL of the request that
  # returned the link. A link on that URL's origin comes back as its path and
  # query; an absolute link is left as the server wrote it.
  def _resolve(link, url)
    return link if !url.is_a?(String) || url.empty? || PAGING_SCHEME.match?(link)
    from = URI(PAGING_ORIGIN.match?(url) ? url : PAGING_HOLDER + (url.start_with?("/") ? "" : "/") + url)
    out = from.merge(link)
    return out.to_s.sub(/#.*\z/, "") if out.scheme != from.scheme || out.authority != from.authority
    out.path + (out.query.nil? ? "" : "?" + out.query)
  rescue URI::Error
    link
  end

  # The request goes to the link's path and query, on the SDK's own origin.
  def _follow(spec, nxt)
    rest = nxt.sub(PAGING_ORIGIN, "").split("#", 2)[0] || ""
    path, rawquery = rest.split("?", 2)

    query = {}
    (rawquery || "").split("&").each do |pair|
      next if pair.empty?
      key, val = pair.split("=", 2)
      query[_unescape(key)] = _unescape(val || "")
    end
    (spec.authquery || []).each { |key| query[key] = spec.query[key] }

    origin = PAGING_ORIGIN.match(spec.base.to_s)
    spec.base = origin ? origin[0] : ""
    spec.prefix = ""
    spec.path = path || ""
    spec.suffix = ""
    spec.followed = true
    spec.query = query
  end

  def _unescape(text)
    URI.decode_www_form_component(text)
  rescue ArgumentError
    text
  end

  def _list?(ctx)
    ops = @options["ops"] || ["list"]
    ops.include?(ctx.op ? ctx.op.name : nil)
  end

  def _header(headers, name)
    lower = name.downcase
    headers.each do |k, v|
      return v if k.to_s.downcase == lower
    end
    nil
  end

  def _num(v)
    return nil if v.nil?
    n = Integer(v.to_s, exception: false)
    return n unless n.nil?
    Float(v.to_s, exception: false)
  end
end

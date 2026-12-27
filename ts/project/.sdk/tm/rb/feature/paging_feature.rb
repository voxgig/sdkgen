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
require_relative '../utility/origin'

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
      spec.query[cursor_param] = paging["cursor"]
    elsif paging["next"].is_a?(String) && !_foreign?(ctx, paging["next"])
      ctx.out["paging"] = { "origin" => ProjectNameUtilities.origin_of(spec.base.to_s) }
      _follow(spec, paging["next"])
    elsif spec.query[page_param].nil?
      # A record written back by PreResult holds the page just fetched as
      # "page" and the one to fetch as "nextPage", so nextPage wins.
      page = paging["nextPage"].nil? ? paging["page"] : paging["nextPage"]
      spec.query[page_param] = page.nil? ? (@options["startPage"] || 1) : page
    end

    if !@options["limit"].nil? && spec.query[limit_param].nil?
      spec.query[limit_param] = @options["limit"]
    end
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

    paging = {
      "page" => _num(_header(headers, "x-page")),
      "totalCount" => _num(_header(headers, "x-total-count")),
      "nextPage" => _num(_header(headers, "x-next-page")),
      "next" => nil,
      "cursor" => nil,
      "foreign" => nil,
      "hasMore" => false,
    }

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

    # Body-level signals; snake_case forms are read first so camelCase wins.
    if body.is_a?(Hash)
      unless body["next"].nil?
        if _link?(body["next"])
          paging["next"] = paging["next"] || body["next"]
        else
          paging["cursor"] = body["next"]
        end
      end
      paging["cursor"] = body["next_cursor"] unless body["next_cursor"].nil?
      paging["cursor"] = body["cursor"] unless body["cursor"].nil?
      paging["cursor"] = body["nextCursor"] unless body["nextCursor"].nil?
      if paging["nextPage"].nil?
        np = body["nextPage"].nil? ? body["next_page"] : body["nextPage"]
        paging["nextPage"] = np if np.is_a?(Numeric) || np.is_a?(String)
      end
      if body["has_more"] == true || body["has_more"] == false
        paging["hasMore"] = body["has_more"]
        explicit_more = true
      end
      if body["hasMore"] == true || body["hasMore"] == false
        paging["hasMore"] = body["hasMore"]
        explicit_more = true
      end
    end

    # A link to an origin that is not the API's is recorded, never followed,
    # and ends the walk.
    if paging["next"].is_a?(String) && ctx.spec
      own = ctx.out["paging"].is_a?(Hash) ? ctx.out["paging"]["origin"] : nil
      paging["next"] = _resolve(paging["next"], ctx.spec.url, own)
    end
    if !paging["next"].nil? && _foreign?(ctx, paging["next"])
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

  def _foreign?(ctx, link)
    _origin(link) != "" && !ProjectNameUtilities.api_origin?(ctx, link)
  end

  PAGING_SCHEME = /\A[a-z][a-z0-9+.-]*:/i
  PAGING_HOLDER = "http://placeholder.invalid"

  # RFC 3986 reference resolution against the URL of the request that
  # returned the link. A link on the operation's own origin, which a followed
  # request passes as own, comes back as its path and query, any other whole;
  # an absolute link is left as the server wrote it.
  def _resolve(link, url, own = nil)
    return link if !url.is_a?(String) || url.empty? || PAGING_SCHEME.match?(link)
    bare = !PAGING_ORIGIN.match?(url)
    from = URI(bare ? PAGING_HOLDER + (url.start_with?("/") ? "" : "/") + url : url)
    out = from.merge(link)
    home = bare || !own.is_a?(String) || own.empty? ? ProjectNameUtilities.origin_of(from.to_s) : own
    return out.to_s.sub(/#.*\z/, "") if ProjectNameUtilities.origin_of(out.to_s) != home
    out.path + (out.query.nil? ? "" : "?" + out.query)
  rescue URI::Error
    link
  end

  # The request goes to the link's path and query, on its base's origin
  # unless the link names another of the API's.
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
    other = ProjectNameUtilities.origin_of(nxt)
    spec.base = !other.empty? && other != ProjectNameUtilities.origin_of(spec.base.to_s) ? other :
      (origin ? origin[0] : "")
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

# ProjectName SDK paging feature
#
# Pagination support for list operations. On the way out (PreRequest) it
# stamps page/limit (or a cursor) into the request query; on the way back
# (PreResult) it reads the server's pagination signals - a Link rel="next"
# header, X-Page/X-Next-Page/X-Total-Count headers, or next/cursor/
# nextCursor/hasMore fields in the body (snake_case forms too) - and records
# them on result.paging and the caller's ctrl paging. A per-call ctrl paging value (page or cursor) takes
# priority. Parameter names ("pageParam", "limitParam", "cursorParam") and the
# first page ("startPage") are the model's where no option sets them.

require 'uri'
require_relative 'base_feature'
require_relative '../utility/option'
require_relative '../utility/origin'

class ProjectNamePagingFeature < ProjectNameBaseFeature
  # What the next page can be asked for with, best first.
  PAGING_PARTS = %w[cursor next nextPage].freeze

  # The places of a next page in a body. A body with one of them, even an empty
  # one, says there whether a page follows, and its counts are not read.
  PAGING_PLACES = %w[next cursor nextCursor next_cursor nextPage next_page hasMore has_more].freeze

  PAGING_PAGES = %w[totalPages total_pages pageCount page_count lastPage last_page
    numPages num_pages pages].freeze

  PAGING_SIZES = %w[pageSize page_size perPage per_page itemsPerPage items_per_page limit].freeze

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

    # A per-call cursor/page from ctrl takes priority (used by auto-iteration).
    paging = {}
    if ctx.ctrl && ctx.ctrl.respond_to?(:paging) && ctx.ctrl.paging.is_a?(Hash)
      paging = ProjectNameUtilities.text_keys(ctx.ctrl.paging)
    end

    # GraphQL paginates through operation VARIABLES, not the query string.
    # This hook runs after make_spec, so spec.body already holds the
    # { query, variables } envelope, and before make_fetch_def serialises it.
    if _graphql?(ctx.point)
      _graphql_pre_request(ctx, paging)
      return
    end

    linked = paging["next"].is_a?(String) && !_foreign?(ctx, paging["next"])
    part = _order(ctx.point).find { |name| "next" == name ? linked : !paging[name].nil? }

    case part
    when "cursor"
      name = _name(ctx.point, part)
      _place(ctx, name)[name] = paging["cursor"]
    when "next"
      ctx.out["paging"] = { "origin" => ProjectNameUtilities.origin_of(spec.base.to_s) }
      _follow(spec, paging["next"])
    else
      # A record written back by PreResult holds the page just fetched as
      # "page" and the one to fetch as "nextPage", so nextPage wins.
      page_param = _name(ctx.point, "nextPage")
      page = paging["nextPage"].nil? ? paging["page"] : paging["nextPage"]
      page = _first(ctx.point) if page.nil?
      _fill(ctx, page_param, page)
    end

    _fill(ctx, _name(ctx.point, "limit"), @options["limit"])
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
    _read(ctx, false)
  end

  # Only now are the records of a page unwrapped, and one without any ends a
  # scroll.
  def PreDone(ctx)
    result = ctx.result
    _read(ctx, true) if !result.nil? && !result.paging.nil? && [] == result.resdata
  end

  def _read(ctx, empty)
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
      "nextPage" => _next(_num(_header(headers, "x-next-page"))),
      "next" => nil,
      "cursor" => nil,
      "foreign" => nil,
      "hasMore" => false,
    }
    paging["totalCount"] = _num(_mark(_at(result, form["total"]))) if paging["totalCount"].nil?

    # Whether another page follows, where the answer states it.
    explicit_more = nil
    flag = ->(val) { explicit_more = val if [true, false].include?(val) }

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
        paging["cursor"] = _mark(ProjectNameStruct.getpath(conn, cursorpath))
      end

      morepath = page["more"]
      flag.(ProjectNameStruct.getpath(conn, morepath)) if morepath.is_a?(String) && "" != morepath
    end

    # Link: <...>; rel="next"
    link = _header(headers, "link")
    unless link.nil?
      m = /<([^>]+)>\s*;\s*rel="?next"?/i.match(link.to_s)
      paging["next"] = _mark(m[1]) if m
    end

    # A `next` is a link, the number of a page, a cursor, or whether one follows.
    keyed = body.is_a?(Hash) ? body : {}
    held = form["next"].nil? ? keyed["next"] : _at(result, form["next"])
    nxt = _cursor(ctx.point, held)
    href = _link(held)
    if !href.nil?
      paging["next"] = href unless form["next"].nil? && !paging["next"].nil?
    elsif _by_number?(ctx.point, nxt)
      paging["nextPage"] = nxt.to_i if paging["nextPage"].nil?
    elsif !nxt.nil?
      paging["cursor"] = nxt
    end
    paging["cursor"] = _cursor(ctx.point, _at(result, form["cursor"])) unless form["cursor"].nil?
    flag.(form["more"].nil? ? held : _at(result, form["more"]))

    # Body-level signals; camelCase forms win over snake_case ones.
    if form["cursor"].nil?
      # Beside a next cursor, even an empty one, `cursor` names the page at hand.
      named = keyed.key?("nextCursor") || keyed.key?("next_cursor")
      (named ? ["next_cursor", "nextCursor"] : ["cursor"]).each do |name|
        cursor = _cursor(ctx.point, keyed[name])
        paging["cursor"] = cursor unless cursor.nil?
      end
    end
    page = _next(keyed["nextPage"])
    page = _next(keyed["next_page"]) if page.nil?
    href = _whole(page).nil? ? _link(keyed["nextPage"]) || _link(keyed["next_page"]) : nil
    if href.nil?
      paging["nextPage"] = page if paging["nextPage"].nil?
    elsif form["next"].nil? && paging["next"].nil?
      paging["next"] = href
    end
    ["has_more", "hasMore"].each { |name| flag.(keyed[name]) } if form["more"].nil?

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

    # An unchanged cursor is no next one where no record came with it, or where
    # the link that was followed held it.
    if (empty || ctx.spec&.followed) && _same?(ctx, "cursor", paging["cursor"])
      paging["cursor"] = nil
    end

    # What the server states wins over what a cursor implies: a last page
    # normally carries both an end cursor and `hasNextPage: false`.
    given = [*PAGING_PARTS, "foreign"].any? { |part| !paging[part].nil? }
    follows = given || (!empty && _counts?(ctx, paging))
    if explicit_more.nil? ? follows : explicit_more
      paging["nextPage"] = _page_after(ctx) unless given
      _advance(ctx, paging)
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

  # What the answer holds at a path the model writes between backticks. The
  # last name can hold dots, as `@odata.nextLink` does.
  def _at(result, path)
    return nil unless path.is_a?(String)
    held = { "headers" => result.headers, "body" => result.body }
    rest = path.delete("`")
    while ProjectNameStruct.getprop(held, rest).nil? && rest.include?(".")
      name, rest = rest.split(".", 2)
      held = ProjectNameStruct.getprop(held, name)
    end
    ProjectNameStruct.getprop(held, rest)
  end

  # A last page often holds blank text where the others hold a cursor.
  def _none?(val)
    val.nil? || (val.is_a?(String) && val.strip.empty?)
  end

  # A link, a page number or a count is text or a number.
  def _mark(val)
    (val.is_a?(Numeric) || val.is_a?(String)) && !_none?(val) ? val : nil
  end

  # What stands for a next page. A scan that is over holds 0 there.
  def _next(val)
    mark = _mark(val)
    [0, "0"].include?(mark) ? nil : mark
  end

  # A whole number, or text of digits alone.
  def _whole(val)
    /\A[0-9]+\z/.match?(ProjectNameUtilities.wire_text(val)) ? val.to_i : nil unless _mark(val).nil?
  end

  # Whether a `next` is the number of a page: the route takes one, and no cursor.
  def _by_number?(point, nxt)
    !_whole(nxt).nil? && "cursor" != @options["next"] &&
      _declares?(point, _name(point, "nextPage")) &&
      !_declares?(point, _name(point, "cursor"))
  end

  # The link a value holds. HAL writes one as an object.
  def _link(val)
    return [val["href"], val["url"], val["uri"]].find { |text| text.is_a?(String) && !_none?(text) } if val.is_a?(Hash)
    nxt = _next(val)
    _link?(nxt) ? nxt : nil
  end

  # Text or a number, and an object or a list too where the body carries it.
  def _cursor(point, val)
    node = val.is_a?(Hash) || val.is_a?(Array)
    node && !val.empty? && _in_body?(point, _name(point, "cursor")) ? val : _next(val)
  end

  # The walk goes on with the first part that asks for something new, else with
  # the cursor of a scroll. A part that comes before it leaves the record.
  def _advance(ctx, paging)
    point = ctx.point
    order = _order(point)
    given = order.reject { |part| paging[part].nil? }
    part = given.find { |name| !_same?(ctx, name, paging[name]) } ||
      given.find { |name| "cursor" == name && _declares?(point, _name(point, name)) }
    paging["hasMore"] = !part.nil?
    if part.nil?
      paging["unreachable"] = true
      return
    end
    order.take(order.index(part)).each { |before| paging[before] = nil }
  end

  # The parts a route can be asked with, best first. A link holds its own
  # request, and a server may ignore a name that its route does not declare.
  def _order(point)
    loose, firm = PAGING_PARTS.partition { |part| "next" != part && !_declares?(point, _name(point, part)) }
    return firm & ["cursor"] if _graphql?(point)
    firm + loose
  end

  def _graphql?(point)
    "graphql" == ProjectNameStruct.getprop(point, "kind")
  end

  # What a route calls a part: an option's name for it, else the model's.
  def _name(point, part)
    return @options["afterVar"] || "after" if "cursor" == part && _graphql?(point)
    kind = "nextPage" == part ? "page" : part
    @options["#{kind}Param"] || (_form(point)["param"] || {})[kind] || kind
  end

  def _start(point)
    @options["startPage"] || _form(point)["start"] || 1
  end

  # The number that asks for the first page, where the route declares one or an
  # option does. Else none, as a server may refuse what it does not declare.
  def _first(point)
    cursor = !_form(point)["cursor"].nil? || _declares?(point, _name(point, "cursor"))
    set = !@options["pageParam"].nil? || !@options["startPage"].nil?
    _start(point) if _declares?(point, _name(point, "nextPage")) || (set && !cursor)
  end

  # Whether a part holds what the request just answered was asked for with.
  def _same?(ctx, part, val)
    return _repeats?(ctx, val) if "next" == part && !val.nil?
    asked = _asked(ctx, part)
    !asked.nil? && !val.nil? && _text(asked) == _text(val)
  end

  # A cursor's text, whatever the order of the names in one that is a map.
  def _text(val)
    ProjectNameStruct.isnode(val) ? ProjectNameStruct.stringify(val) : ProjectNameUtilities.wire_text(val)
  end

  def _asked(ctx, part)
    spec = ctx.spec
    return nil if spec.nil?
    name = _name(ctx.point, part)
    body = spec.body.is_a?(Hash) ? spec.body : {}
    return (body["variables"] || {})[name] if _graphql?(ctx.point)
    (_in_body?(ctx.point, name) ? body : spec.query || {})[name]
  end

  # The page after the one asked for, on a route that takes a page number.
  def _page_after(ctx)
    point = ctx.point
    return nil if _graphql?(point) ||
      !_declares?(point, _name(point, "nextPage"))
    page = _num(_asked(ctx, "nextPage"))
    page.nil? ? nil : page + 1
  end

  # Whether the counts in an answer leave a page after this one: the number of
  # pages, else a page's size and the total.
  def _counts?(ctx, paging)
    form = _form(ctx.point)
    body = ctx.result.body
    held = body.is_a?(Hash) ? body : {}
    headers = ctx.result.headers || {}
    after = _page_after(ctx)
    return false if after.nil? || %w[cursor next more].any? { |part| !form[part].nil? } ||
      PAGING_PLACES.any? { |name| held.key?(name) } ||
      %w[link x-next-page].any? { |name| !_header(headers, name).nil? }

    count = lambda do |part, names|
      vals = form[part].nil? ? names.map { |name| held[name] } : [_at(ctx.result, form[part])]
      vals.map { |val| _whole(val) }.find { |val| !val.nil? }
    end
    asked = after - _start(ctx.point)
    pages = count.("pages", PAGING_PAGES)
    return asked < pages unless pages.nil?
    size = count.("size", PAGING_SIZES) || 0
    size > 0 && asked * size < (paging["totalCount"] || 0)
  end

  # Whether following a link would send the request just answered once more,
  # with the credential and the page size a followed link is given.
  def _repeats?(ctx, link)
    spec = ctx.spec
    url = spec&.url
    return false unless url.is_a?(String) && !url.empty?
    limit_param = _name(ctx.point, "limit")
    home = ctx.out["paging"].is_a?(Hash) ? ctx.out["paging"]["origin"].to_s : ""
    home = ProjectNameUtilities.origin_of(url) if home.empty?
    sent, nxt = [url, link].map do |text|
      path, query = _split(text)
      if !@options["limit"].nil? && query.none? { |key, _| limit_param == key }
        query += [[limit_param, ProjectNameUtilities.wire_text(@options["limit"])]]
      end
      own = query.reject { |key, _| (spec.authquery || []).include?(key) }
      origin = ProjectNameUtilities.origin_of(text)
      [origin.empty? ? home : origin, path.sub(%r{\A/+}, ""), own.sort]
    end
    sent == nxt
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
    args = ["args.query", "graphql.vars"].flat_map do |path|
      held = ProjectNameStruct.getpath(point, path)
      held.is_a?(Array) ? held : []
    end
    _in_body?(point, name) || args.any? do |arg|
      name == ProjectNameStruct.getprop(arg, "name") || name == ProjectNameStruct.getprop(arg, "orig")
    end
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
    out = ProjectNameUtilities.joined(from, link)
    home = bare || !own.is_a?(String) || own.empty? ? ProjectNameUtilities.origin_of(from.to_s) : own
    return out.to_s.sub(/#.*\z/, "") if ProjectNameUtilities.origin_of(out.to_s) != home
    out.path + (out.query.nil? ? "" : "?" + out.query)
  rescue URI::Error
    link
  end

  # A URL's path as it is written, and the pairs of its query decoded.
  def _split(url)
    rest = url.sub(PAGING_ORIGIN, "").split("#", 2)[0] || ""
    path, rawquery = rest.split("?", 2)
    pairs = (rawquery || "").split("&").reject(&:empty?).map do |pair|
      key, val = pair.split("=", 2)
      [_unescape(key || ""), _unescape(val || "")]
    end
    [path || "", pairs]
  end

  # The request goes to the link's path and query, on its base's origin
  # unless the link names another of the API's. A name that the link repeats
  # holds a list.
  def _follow(spec, nxt)
    path, pairs = _split(nxt)
    query = pairs.group_by(&:first).transform_values { |named| 1 == named.size ? named[0][1] : named.map(&:last) }
    (spec.authquery || []).each { |key| query[key] = spec.query[key] }

    origin = PAGING_ORIGIN.match(spec.base.to_s)
    other = ProjectNameUtilities.origin_of(nxt)
    spec.base = !other.empty? && other != ProjectNameUtilities.origin_of(spec.base.to_s) ? other :
      (origin ? origin[0] : "")
    spec.prefix = ""
    spec.path = path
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
    return nil if _none?(v)
    n = Integer(v.to_s, exception: false)
    return n unless n.nil?
    Float(v.to_s, exception: false)
  end
end

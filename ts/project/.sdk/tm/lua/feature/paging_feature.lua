-- ProjectName SDK paging feature
--
-- Pagination support for list operations. On the way out (PreRequest) it
-- stamps page/limit (or a cursor) into the request query; on the way back
-- (PreResult) it reads the server's pagination signals — a
-- `Link: <...>; rel="next"` header, `X-Page`/`X-Next-Page`/
-- `X-Total-Count` headers, or `next`/`cursor`/`nextCursor`/`hasMore`
-- fields in the body (snake_case forms too) — and records them on
-- `ctx.result.paging` and the caller's `ctrl.paging`. A per-call
-- `ctrl.paging` (cursor or page) wins over the option defaults,
-- so auto-iteration can advance the cursor/page and re-issue the list
-- call until `hasMore` is false. Parameter names (`pageParam`,
-- `limitParam`, `cursorParam`) and `startPage` are the model's where no
-- option sets them.

local json = require("dkjson")
local BaseFeature = require("feature.base_feature")
local vs = require("utility.struct.struct")
local ascii = require("utility.ascii")
local originmod = require("utility.origin")
local api_origin = originmod.api_origin
local url_origin = originmod.url_origin

local PagingFeature = {}
PagingFeature.__index = PagingFeature
setmetatable(PagingFeature, { __index = BaseFeature })

-- What the next page can be asked for with, best first.
local PARTS = { "cursor", "next", "nextPage" }

-- The places of a next page in a body. A body with one of them, even an empty
-- one, says there whether a page follows, and its counts are not read.
local PLACES = { "next", "cursor", "nextCursor", "next_cursor", "nextPage", "next_page",
  "hasMore", "has_more" }

local PAGES = { "totalPages", "total_pages", "pageCount", "page_count", "lastPage", "last_page",
  "numPages", "num_pages", "pages" }

local SIZES = { "pageSize", "page_size", "perPage", "per_page", "itemsPerPage", "items_per_page",
  "limit" }


-- Case-insensitive header lookup on a plain header table.
local function header_get(headers, name)
  if type(headers) ~= "table" then
    return nil
  end
  local lower = ascii.lower(name)
  for k, v in pairs(headers) do
    if type(k) == "string" and ascii.lower(k) == lower then
      return v
    end
  end
  return nil
end


-- Under the `next` option's default, a URL or an absolute path is a link and
-- anything else a cursor; `cursor` and `url` pin the reading.
local function is_link(nxt, mode)
  if type(nxt) ~= "string" then
    return false
  end
  if mode == "url" then
    return true
  end
  if mode == "cursor" then
    return false
  end
  return string.match(nxt, "^%a[%w+.-]*://") ~= nil or string.sub(nxt, 1, 1) == "/"
end


local function origin_of(text)
  if type(text) ~= "string" then
    return ""
  end
  return string.match(text, "^%a[%w+.-]*://[^/?#]*") or ""
end


local function foreign(ctx, link)
  return origin_of(link) ~= "" and not api_origin(ctx, link)
end


local function unescape(text)
  text = string.gsub(text, "+", " ")
  return (string.gsub(text, "%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end


-- RFC 3986 section 5.2.4.
local function remove_dots(path)
  local abs = string.sub(path, 1, 1) == "/"
  local segs = {}
  for seg in string.gmatch(path .. "/", "([^/]*)/") do
    table.insert(segs, seg)
  end
  local out = {}
  for i = abs and 2 or 1, #segs do
    local seg = segs[i]
    if seg == "." or seg == ".." then
      if seg == ".." then
        table.remove(out)
      end
      if i == #segs then
        table.insert(out, "")
      end
    else
      table.insert(out, seg)
    end
  end
  return (abs and "/" or "") .. table.concat(out, "/")
end


-- RFC 3986 reference resolution against the URL of the request that returned
-- the link, by hand: Lua has no resolver. A link on the operation's own
-- origin, which a followed request passes as own, comes back as its path and
-- query, any other whole; an absolute link is left as it is.
local function resolve(link, url, own)
  if type(url) ~= "string" or url == "" or string.match(link, "^%a[%w+.-]*:") then
    return link
  end
  link = string.match(link, "^[^#]*")
  local origin = origin_of(url)
  if string.sub(link, 1, 2) == "//" then
    return origin == "" and link or (string.match(origin, "^[^:]*:") .. link)
  end
  local from = string.match(string.sub(url, #origin + 1), "^[^#]*")
  local bpath, bquery = string.match(from, "^([^?]*)%??(.*)$")
  if not string.find(from, "?", 1, true) then
    bquery = nil
  end
  local rpath, rquery = string.match(link, "^([^?]*)%??(.*)$")
  if not string.find(link, "?", 1, true) then
    rquery = nil
  end
  local path, query
  if rpath == "" then
    path, query = bpath, rquery or bquery
  elseif string.sub(rpath, 1, 1) == "/" then
    path, query = remove_dots(rpath), rquery
  else
    path, query = remove_dots((string.match(bpath, "^(.*/)") or "") .. rpath), rquery
  end
  if string.sub(path, 1, 1) ~= "/" then
    path = "/" .. path
  end
  local out = query == nil and path or (path .. "?" .. query)
  if type(own) == "string" and own ~= "" and origin ~= "" and ascii.lower(origin) ~= own then
    return origin .. out
  end
  return out
end


-- A URL's path as it is written, and its query decoded, as a list of pairs.
local function split(text)
  local link = string.match(string.sub(text, #origin_of(text) + 1), "^[^#]*")
  local path, rawquery = string.match(link, "^([^?]*)%??(.*)$")
  local query = {}
  for pair in string.gmatch(rawquery or "", "[^&]+") do
    local key, val = string.match(pair, "^([^=]*)=?(.*)$")
    query[#query + 1] = { unescape(key), unescape(val) }
  end
  return path or "", query
end


-- The request goes to the link's path and query, on the SDK's own origin. A
-- name that the link repeats holds a list.
local function follow(spec, nxt)
  local path, pairs_of = split(nxt)
  local query = {}
  for _, pair in ipairs(pairs_of) do
    local held = query[pair[1]]
    if type(held) == "table" then
      held[#held + 1] = pair[2]
    else
      query[pair[1]] = held == nil and pair[2] or { held, pair[2] }
    end
  end
  for _, key in ipairs(spec.authquery or {}) do
    query[key] = spec.query[key]
  end

  local other = origin_of(nxt)
  local base = origin_of(spec.base)
  spec.base = (other ~= "" and ascii.lower(other) ~= ascii.lower(base)) and other or base
  spec.prefix = ""
  spec.path = path
  spec.suffix = ""
  spec.followed = true
  spec.query = query
end


-- Where the model says a list on this point puts the parts of a page.
local function form(point)
  return vs.getpath(point, "transform.page") or {}
end


-- What a value holds at a path, which the model writes between backticks. The
-- last name can hold dots, as `@odata.nextLink` does.
local function at(val, path)
  if type(path) ~= "string" or path == "" then
    return nil
  end
  local rest = string.gsub(path, "`", "")
  local dot = string.find(rest, ".", 1, true)
  while dot ~= nil and vs.getprop(val, rest) == nil do
    val = vs.getprop(val, string.sub(rest, 1, dot - 1))
    rest = string.sub(rest, dot + 1)
    dot = string.find(rest, ".", 1, true)
  end
  return vs.getprop(val, rest)
end


-- The SDK reads a null as a missing key, but one that stands for the next page
-- says that none follows. An answer that may hold one there is read again.
local function body_of(result)
  local body, text = result.body, result.text
  if type(body) == "table" and type(text) == "string" and string.find(text, "null", 1, true) then
    for _, name in ipairs(PLACES) do
      if body[name] == nil and string.find(text, '"' .. name .. '"%s*:%s*null') then
        return json.decode(text, 1, json.null) or body
      end
    end
  end
  return body
end


local function graphql(point)
  return vs.getprop(point, "kind") == "graphql"
end


local function text_of(val)
  return type(val) == "table" and vs.stringify(val) or ascii.text(val)
end


-- A link, a page number or a count is text or a number. A last page often
-- holds blank text where the others hold a cursor.
local function mark(val)
  if type(val) == "number" or (type(val) == "string" and string.find(val, "[^ \t\r\n]")) then
    return val
  end
  return nil
end


-- What stands for a next page. A scan that is over holds 0 there.
local function next_mark(val)
  if val == 0 or val == "0" then
    return nil
  end
  return mark(val)
end


-- A whole number, or text of digits alone.
local function whole(val)
  val = mark(val)
  if val ~= nil and #text_of(val) <= 18 and string.find(text_of(val), "^[0-9]+$") then
    return math.tointeger(tonumber(text_of(val)))
  end
  return nil
end


-- What an answer says of a page after this one, where it is a flag.
local function flag(val, before)
  if type(val) == "boolean" then
    return val
  end
  return before
end


-- The link a value holds, if any. HAL writes one as an object.
local function link_of(val, mode)
  if type(val) == "table" then
    for _, name in ipairs({ "href", "url", "uri" }) do
      local href = mark(val[name])
      if type(href) == "string" then
        return href
      end
    end
    return nil
  end
  val = next_mark(val)
  return is_link(val, mode) and val or nil
end


local function in_body(point, name)
  for _, field in ipairs(vs.getprop(point, "fields") or {}) do
    if field == name then
      return true
    end
  end
  return false
end


local function declares(point, name)
  for _, path in ipairs({ "args.query", "graphql.vars" }) do
    for _, arg in ipairs(vs.getpath(point, path) or {}) do
      if vs.getprop(arg, "name") == name or vs.getprop(arg, "orig") == name then
        return true
      end
    end
  end
  return in_body(point, name)
end


-- Where a name travels: in the body where the route's body declares it, else
-- in the query.
local function place(ctx, name)
  local spec = ctx.spec
  if in_body(ctx.point, name) then
    if spec.body == nil then
      spec.body = {}
    end
    if type(spec.body) == "table" then
      return spec.body
    end
  end
  return spec.query
end


local function fill(ctx, name, val)
  local to = place(ctx, name)
  if val ~= nil and to[name] == nil then
    to[name] = val
  end
end


function PagingFeature.new()
  local self = setmetatable(BaseFeature.new(), PagingFeature)
  self.version = "0.0.1"
  self.name = "paging"
  self.active = true
  self.client = nil
  self.options = nil
  return self
end


function PagingFeature:init(ctx, options)
  self.client = ctx.client
  self.options = options or {}

  if options["active"] == true then
    self.active = true
  else
    self.active = false
  end
end


function PagingFeature:PreRequest(ctx)
  if not self.active then
    return
  end
  if not self:_is_list(ctx) then
    return
  end
  local spec = ctx.spec
  if spec == nil then
    return
  end
  if spec.query == nil then
    spec.query = {}
  end

  -- A per-call cursor/page from ctrl takes priority (used by
  -- auto-iteration).
  local paging = {}
  if ctx.ctrl ~= nil and type(ctx.ctrl.paging) == "table" then
    paging = ctx.ctrl.paging
  end

  -- GraphQL paginates through operation VARIABLES, not the query string.
  -- This hook runs after make_spec, so spec.body already holds the
  -- { query, variables } envelope, and before make_fetch_def serialises it.
  if graphql(ctx.point) then
    self:_graphql_pre_request(ctx, paging)
    return
  end

  local linked = type(paging["next"]) == "string" and not foreign(ctx, paging["next"])
  local part = nil
  for _, one in ipairs(self:_order(ctx.point)) do
    if part == nil and paging[one] ~= nil and (one ~= "next" or linked) then
      part = one
    end
  end

  if part == "cursor" then
    local name = self:_param(ctx.point, part)
    place(ctx, name)[name] = paging["cursor"]
  elseif part == "next" then
    ctx.out["paging"] = { origin = ascii.lower(origin_of(spec.base)) }
    follow(spec, paging["next"])
  else
    -- A record written back by PreResult holds the page just fetched as
    -- "page" and the one to fetch as "nextPage", so nextPage wins.
    local page_param = self:_param(ctx.point, "nextPage")
    local page = paging["nextPage"]
    if page == nil then
      page = paging["page"]
    end
    if page == nil then
      page = self:_first(ctx.point)
    end
    fill(ctx, page_param, page)
  end

  fill(ctx, self:_param(ctx.point, "limit"), self.options["limit"])
end


-- Relay pagination: the cursor is the `after` variable (or whatever the model
-- named it), and the page size is `first`.
function PagingFeature:_graphql_pre_request(ctx, paging)
  local body = ctx.spec.body
  if type(body) ~= "table" then
    return
  end

  local variables = body["variables"]
  if type(variables) ~= "table" then
    variables = {}
    body["variables"] = variables
  end

  local after_var = self.options["afterVar"] or "after"
  local first_var = self.options["firstVar"] or "first"

  -- Only bind variables the operation actually declares, or the server
  -- rejects the document.
  local declared = {}
  local varlist = vs.getpath(ctx.point, "graphql.vars")
  if type(varlist) == "table" then
    for _, v in ipairs(varlist) do
      local name = vs.getprop(v, "name")
      if name ~= nil then
        declared[name] = true
      end
    end
  end

  if paging["cursor"] ~= nil and declared[after_var] then
    variables[after_var] = paging["cursor"]
  end

  if self.options["limit"] ~= nil and variables[first_var] == nil
    and declared[first_var] then
    variables[first_var] = self.options["limit"]
  end
end


function PagingFeature:PreResult(ctx)
  self:_read(ctx, false)
end


-- Only now are the records of a page unwrapped, and one without any ends a
-- scroll.
function PagingFeature:PreDone(ctx)
  local result = ctx.result
  if result ~= nil and result.paging ~= nil and type(result.resdata) == "table"
    and next(result.resdata) == nil then
    self:_read(ctx, true)
  end
end


function PagingFeature:_read(ctx, empty)
  if not self.active then
    return
  end
  if not self:_is_list(ctx) then
    return
  end
  local result = ctx.result
  if result == nil then
    return
  end

  local headers = result.headers or {}
  local body = body_of(result)

  -- The parts of a page the model finds in the answer. Each is read at its
  -- path alone, and the others under their usual names in the body.
  local parts = form(ctx.point)
  local answer = { headers = headers, body = body }

  local total = self:_num(header_get(headers, "x-total-count"))
  if total == nil then
    total = self:_num(at(answer, parts.total))
  end

  local paging = {
    page = self:_num(header_get(headers, "x-page")),
    totalCount = total,
    nextPage = next_mark(self:_num(header_get(headers, "x-next-page"))),
    hasMore = false,
  }

  -- Link: <...>; rel="next"
  local link = header_get(headers, "link")
  if link ~= nil then
    local next_url = string.match(link,
      '<([^>]+)>%s*;%s*[Rr][Ee][Ll]="?[Nn][Ee][Xx][Tt]"?')
    paging.next = mark(next_url)
  end

  -- Whether another page follows, where the answer states it.
  local explicit_more = nil

  -- Relay connections carry the cursor in pageInfo, at the path the model
  -- recorded for this op.
  local page = vs.getpath(ctx.point, "graphql.page")
  if type(page) == "table" and type(body) == "table" then
    -- `connpath` locates the connection object inside the response envelope
    -- (data.<field>); the cursor/more paths are relative to it.
    local conn = at(body, page["connpath"]) or body
    paging.cursor = mark(at(conn, page["cursor"]))
    explicit_more = flag(at(conn, page["more"]), explicit_more)
  end

  local fields = type(body) == "table" and body or {}
  local mode = self.options["next"] or "auto"

  -- A `next` is a link, the number of a page, a cursor, or whether one follows.
  local held = fields["next"]
  if parts.next ~= nil then
    held = at(answer, parts.next)
  end
  local onward = self:_cursor(ctx.point, held)
  local href = link_of(held, mode)
  if href ~= nil then
    if parts.next ~= nil or paging.next == nil then
      paging.next = href
    end
  elseif whole(onward) ~= nil and self:_by_number(ctx.point) then
    paging.nextPage = paging.nextPage or whole(onward)
  elseif onward ~= nil then
    paging.cursor = onward
  end
  if parts.cursor ~= nil then
    paging.cursor = self:_cursor(ctx.point, at(answer, parts.cursor))
  end
  if parts.more == nil then
    explicit_more = flag(held, explicit_more)
  else
    explicit_more = flag(at(answer, parts.more), explicit_more)
  end

  -- Body-level signals; snake_case forms are read first so camelCase wins.
  if parts.cursor == nil then
    -- Beside a next cursor, even an empty one, `cursor` names the page at hand.
    local beside = fields["nextCursor"] ~= nil or fields["next_cursor"] ~= nil
    for _, key in ipairs(beside and { "next_cursor", "nextCursor" } or { "cursor" }) do
      paging.cursor = self:_cursor(ctx.point, fields[key]) or paging.cursor
    end
  end
  local number = next_mark(fields["nextPage"]) or next_mark(fields["next_page"])
  local along = whole(number) == nil and
    (link_of(fields["nextPage"], mode) or link_of(fields["next_page"], mode)) or nil
  if along == nil then
    paging.nextPage = paging.nextPage or number
  elseif parts.next == nil then
    paging.next = paging.next or along
  end
  if parts.more == nil then
    explicit_more = flag(fields["hasMore"], flag(fields["has_more"], explicit_more))
  end

  -- A link to an origin that is not the API's is recorded, never followed,
  -- and ends the walk.
  if type(paging.next) == "string" and ctx.spec ~= nil then
    local followed = type(ctx.out["paging"]) == "table" and ctx.out["paging"].origin or nil
    paging.next = resolve(paging.next, ctx.spec.url, followed)
  end
  if paging.next ~= nil and foreign(ctx, paging.next) then
    paging.foreign = paging.next
    paging.next = nil
  end

  -- An unchanged cursor is no next one where no record came with it, or where
  -- the link that was followed held it.
  if (empty or (ctx.spec ~= nil and ctx.spec.followed)) and
    self:_same(ctx, "cursor", paging.cursor) then
    paging.cursor = nil
  end

  -- What the server states wins over what a cursor implies: a last page
  -- normally carries both an end cursor and `hasNextPage: false`.
  local given = paging.foreign ~= nil or paging.cursor ~= nil or paging.next ~= nil
    or paging.nextPage ~= nil
  if explicit_more == nil then
    explicit_more = given or (not empty and self:_counts(ctx, answer, paging))
  end
  if explicit_more then
    if not given then
      paging.nextPage = self:_page_after(ctx)
    end
    self:_advance(ctx, paging)
  end

  result.paging = paging

  if ctx.ctrl ~= nil then
    -- The Context shares the caller's paging table by reference, so refill
    -- it in place; a fresh table on ctrl never reaches the caller.
    if type(ctx.ctrl.paging) == "table" then
      local shared = ctx.ctrl.paging
      for k in pairs(shared) do
        shared[k] = nil
      end
      for k, v in pairs(paging) do
        shared[k] = v
      end
    else
      ctx.ctrl.paging = paging
    end
  end

  local client = self.client
  client._paging = { last = paging }
end


function PagingFeature:_is_list(ctx)
  local ops = self.options["ops"] or { "list" }
  local opname = ctx.op ~= nil and ctx.op.name or nil
  for _, o in ipairs(ops) do
    if o == opname then
      return true
    end
  end
  return false
end


-- Text or a number, and an object or a list too where the body carries it.
function PagingFeature:_cursor(point, val)
  if type(val) == "table" then
    return next(val) ~= nil and in_body(point, self:_param(point, "cursor")) and val or nil
  end
  return next_mark(val)
end


-- Whether a number in `next` is that of a page: the route takes one, and no
-- cursor.
function PagingFeature:_by_number(point)
  return self.options["next"] ~= "cursor" and declares(point, self:_param(point, "nextPage"))
    and not declares(point, self:_param(point, "cursor"))
end


-- What a route calls a part: an option's name for it, else the model's.
function PagingFeature:_param(point, part)
  if part == "cursor" and graphql(point) then
    return self.options["afterVar"] or "after"
  end
  local kind = part == "nextPage" and "page" or part
  return self.options[kind .. "Param"] or (form(point).param or {})[kind] or kind
end


function PagingFeature:_start(point)
  return self.options["startPage"] or form(point).start or 1
end


-- The number that asks for the first page, where the route declares one or an
-- option does. Else none, as a server may refuse what it does not declare.
function PagingFeature:_first(point)
  local cursor = form(point).cursor ~= nil or declares(point, self:_param(point, "cursor"))
  local set = self.options["pageParam"] ~= nil or self.options["startPage"] ~= nil
  if declares(point, self:_param(point, "nextPage")) or (set and not cursor) then
    return self:_start(point)
  end
  return nil
end


-- The parts a route can be asked with, best first. A link holds its own
-- request, and a server may ignore a name that its route does not declare.
function PagingFeature:_order(point)
  local known, loose = {}, {}
  for _, part in ipairs(graphql(point) and { "cursor" } or PARTS) do
    local declared = part == "next" or declares(point, self:_param(point, part))
    table.insert(declared and known or loose, part)
  end
  if not graphql(point) then
    for _, part in ipairs(loose) do
      table.insert(known, part)
    end
  end
  return known
end


function PagingFeature:_asked(ctx, part)
  local spec = ctx.spec or {}
  local name = self:_param(ctx.point, part)
  local body = type(spec.body) == "table" and spec.body or nil
  if graphql(ctx.point) then
    return ((body or {}).variables or {})[name]
  end
  if body ~= nil and in_body(ctx.point, name) then
    return body[name]
  end
  return (spec.query or {})[name]
end


-- Whether a part holds what the request just answered was asked for with.
function PagingFeature:_same(ctx, part, val)
  if part == "next" and type(val) == "string" then
    return self:_repeats(ctx, val)
  end
  local asked = self:_asked(ctx, part)
  return asked ~= nil and val ~= nil and text_of(asked) == text_of(val)
end


-- The walk goes on with the first part that asks for something new, else with
-- the cursor of a scroll. A part that comes before it leaves the record.
function PagingFeature:_advance(ctx, paging)
  local given, go = {}, nil
  for _, part in ipairs(self:_order(ctx.point)) do
    if paging[part] ~= nil then
      table.insert(given, part)
      if go == nil and not self:_same(ctx, part, paging[part]) then
        go = part
      end
    end
  end
  if go == nil and paging.cursor ~= nil and
    declares(ctx.point, self:_param(ctx.point, "cursor")) then
    go = "cursor"
  end
  paging.hasMore = go ~= nil
  if go == nil then
    paging.unreachable = true
    return
  end
  for _, part in ipairs(given) do
    if part == go then
      break
    end
    paging[part] = nil
  end
end


-- The page after the one asked for, on a route that takes a page number.
function PagingFeature:_page_after(ctx)
  if graphql(ctx.point) or not declares(ctx.point, self:_param(ctx.point, "nextPage")) then
    return nil
  end
  local page = self:_num(self:_asked(ctx, "nextPage"))
  return page ~= nil and page + 1 or nil
end


-- Whether the counts in an answer leave a page after this one: the number of
-- pages, else a page's size and the total.
function PagingFeature:_counts(ctx, answer, paging)
  local parts = form(ctx.point)
  local body = type(answer.body) == "table" and answer.body or {}
  local after = self:_page_after(ctx)
  if after == nil or parts.cursor ~= nil or parts.next ~= nil or parts.more ~= nil or
    header_get(answer.headers, "link") ~= nil or header_get(answer.headers, "x-next-page") ~= nil then
    return false
  end
  for _, name in ipairs(PLACES) do
    if body[name] ~= nil then
      return false
    end
  end

  local function count(part, names)
    if parts[part] ~= nil then
      return whole(at(answer, parts[part]))
    end
    for _, name in ipairs(names) do
      if whole(body[name]) ~= nil then
        return whole(body[name])
      end
    end
    return nil
  end
  local asked = after - self:_start(ctx.point)
  local pages = count("pages", PAGES)
  if pages ~= nil then
    return asked < pages
  end
  local size = count("size", SIZES) or 0
  return 0 < size and asked * size < (paging.totalCount or 0)
end


-- Whether following a link would send the request just answered once more.
function PagingFeature:_repeats(ctx, link)
  local spec = ctx.spec
  if spec == nil or type(spec.url) ~= "string" or spec.url == "" then
    return false
  end
  local paging = ctx.out["paging"]
  local home = url_origin(type(paging) == "table" and paging.origin or nil) or url_origin(spec.url) or ""
  return self:_own(ctx, spec.url, home) == self:_own(ctx, link, home)
end


-- A URL's origin, or home where it has none, its path and its query in order,
-- without the credential and with the page size a followed link is given.
function PagingFeature:_own(ctx, text, home)
  local path, query = split(text)
  local limit_param = self:_param(ctx.point, "limit")
  local own, sized = {}, self.options["limit"] == nil
  local auth = {}
  for _, key in ipairs(ctx.spec.authquery or {}) do
    auth[key] = true
  end
  for _, pair in ipairs(query) do
    sized = sized or pair[1] == limit_param
    if not auth[pair[1]] then
      table.insert(own, pair[1] .. "=" .. pair[2])
    end
  end
  if not sized and not auth[limit_param] then
    table.insert(own, limit_param .. "=" .. text_of(self.options["limit"]))
  end
  table.sort(own, ascii.less)
  return (url_origin(text) or home) .. "/" .. string.gsub(path, "^/+", "") .. "?" .. table.concat(own, "&")
end


function PagingFeature:_num(v)
  if v == nil then
    return nil
  end
  return tonumber(v)
end


return PagingFeature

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
-- `limitParam`, `cursorParam`), `startPage` (default 1) and `limit` are
-- configurable.

local BaseFeature = require("feature.base_feature")
local vs = require("utility.struct.struct")
local optionmod = require("utility.option")
local ascii = require("utility.ascii")

local PagingFeature = {}
PagingFeature.__index = PagingFeature
setmetatable(PagingFeature, { __index = BaseFeature })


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


local function foreign(link, base)
  local origin = ascii.lower(origin_of(link))
  return origin ~= "" and origin ~= ascii.lower(origin_of(base))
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
-- the link, by hand: Lua has no resolver. A link on that URL's origin comes
-- back as its path and query; an absolute link is left as it is.
local function resolve(link, url)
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
  return query == nil and path or (path .. "?" .. query)
end


-- The request goes to the link's path and query, on the SDK's own origin.
local function follow(spec, nxt)
  local link = string.sub(nxt, #origin_of(nxt) + 1)
  link = string.match(link, "^[^#]*")
  local path, rawquery = string.match(link, "^([^?]*)%??(.*)$")

  local query = {}
  for pair in string.gmatch(rawquery or "", "[^&]+") do
    local key, val = string.match(pair, "^([^=]*)=?(.*)$")
    query[unescape(key)] = unescape(val)
  end
  for _, key in ipairs(spec.authquery or {}) do
    query[key] = spec.query[key]
  end

  spec.base = origin_of(spec.base)
  spec.prefix = ""
  spec.path = path or ""
  spec.suffix = ""
  spec.followed = true
  spec.query = query
end


-- Where the model says a list on this point puts the parts of a page.
local function form(point)
  return vs.getpath(point, "transform.page") or {}
end


-- What the answer holds at a path the model writes between backticks.
local function at(answer, path)
  if type(path) ~= "string" then
    return nil
  end
  return vs.getpath(answer, (string.gsub(path, "`", "")))
end


-- A cursor or a link is text or a number. An empty text is none, as a last
-- page's cursor often is.
local function mark(val)
  if type(val) == "number" or (type(val) == "string" and val ~= "") then
    return val
  end
  return nil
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
  for _, arg in ipairs(vs.getpath(point, "args.query") or {}) do
    if vs.getprop(arg, "name") == name or vs.getprop(arg, "orig") == name then
      return true
    end
  end
  return in_body(point, name)
end


-- A route that takes or answers a cursor and declares no page number starts
-- without one, since its server may refuse a parameter it does not declare.
local function by_cursor(point, cursor_param, page_param)
  return not declares(point, page_param) and
    (form(point).cursor ~= nil or declares(point, cursor_param))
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

  local page_param = self.options["pageParam"] or "page"
  local limit_param = self.options["limitParam"] or "limit"
  local cursor_param = self.options["cursorParam"] or "cursor"

  -- A per-call cursor/page from ctrl takes priority (used by
  -- auto-iteration).
  local paging = {}
  if ctx.ctrl ~= nil and type(ctx.ctrl.paging) == "table" then
    paging = ctx.ctrl.paging
  end

  -- GraphQL paginates through operation VARIABLES, not the query string.
  -- This hook runs after make_spec, so spec.body already holds the
  -- { query, variables } envelope, and before make_fetch_def serialises it.
  if vs.getprop(ctx.point, "kind") == "graphql" then
    self:_graphql_pre_request(ctx, paging)
    return
  end

  if paging["cursor"] ~= nil then
    place(ctx, cursor_param)[cursor_param] = paging["cursor"]
  elseif type(paging["next"]) == "string" and not foreign(paging["next"], spec.base) then
    follow(spec, paging["next"])
  else
    -- A record written back by PreResult holds the page just fetched as
    -- "page" and the one to fetch as "nextPage", so nextPage wins.
    local page = paging["nextPage"]
    if page == nil then
      page = paging["page"]
    end
    if page == nil and not by_cursor(ctx.point, cursor_param, page_param) then
      page = self.options["startPage"] or 1
    end
    fill(ctx, page_param, page)
  end

  fill(ctx, limit_param, self.options["limit"])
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
  local body = result.body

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
    nextPage = self:_num(header_get(headers, "x-next-page")),
    hasMore = false,
  }

  -- Link: <...>; rel="next"
  local link = header_get(headers, "link")
  if link ~= nil then
    local next_url = string.match(link,
      '<([^>]+)>%s*;%s*[Rr][Ee][Ll]="?[Nn][Ee][Xx][Tt]"?')
    if next_url ~= nil then
      paging.next = next_url
    end
  end

  -- Set when the response states hasMore outright, rather than leaving it to
  -- be inferred from the presence of a cursor.
  local explicit_more = false

  -- Relay connections carry the cursor in pageInfo, at the path the model
  -- recorded for this op.
  local page = vs.getpath(ctx.point, "graphql.page")
  if type(page) == "table" and type(body) == "table" then
    -- `connpath` locates the connection object inside the response envelope
    -- (data.<field>); the cursor/more paths are relative to it.
    local conn = body
    local connpath = page["connpath"]
    if type(connpath) == "string" and connpath ~= "" then
      local sub = vs.getpath(body, connpath)
      if sub ~= nil then
        conn = sub
      end
    end

    local cursorpath = page["cursor"]
    if type(cursorpath) == "string" and cursorpath ~= "" then
      local cursor = vs.getpath(conn, cursorpath)
      if cursor ~= nil then
        paging.cursor = cursor
      end
    end

    local morepath = page["more"]
    if type(morepath) == "string" and morepath ~= "" then
      local more = vs.getpath(conn, morepath)
      if type(more) == "boolean" then
        paging.hasMore = more
        explicit_more = true
      end
    end
  end

  local mode = self.options["next"] or "auto"
  local onward = mark(at(answer, parts.next))
  if onward ~= nil then
    paging[is_link(onward, mode) and "next" or "cursor"] = onward
  end
  if parts.cursor ~= nil then
    paging.cursor = mark(at(answer, parts.cursor))
  end
  local more = at(answer, parts.more)
  if type(more) == "boolean" then
    paging.hasMore = more
    explicit_more = true
  end

  -- Body-level signals; snake_case forms are read first so camelCase wins.
  if type(body) == "table" then
    if parts.next == nil then
      local bnext = body["next"]
      if is_link(bnext, mode) then
        if paging.next == nil then
          paging.next = bnext
        end
      elseif parts.cursor == nil and (type(bnext) == "string" or type(bnext) == "number") then
        paging.cursor = bnext
      end
    end
    if parts.cursor == nil then
      for _, key in ipairs({ "next_cursor", "cursor", "nextCursor" }) do
        if body[key] ~= nil then
          paging.cursor = body[key]
        end
      end
    end
    if paging.nextPage == nil then
      local np = body["nextPage"]
      if np == nil then
        np = body["next_page"]
      end
      if type(np) == "number" or type(np) == "string" then
        paging.nextPage = np
      end
    end
    if parts.more == nil then
      for _, key in ipairs({ "has_more", "hasMore" }) do
        if type(body[key]) == "boolean" then
          paging.hasMore = body[key]
          explicit_more = true
        end
      end
    end
  end

  -- A link to another origin is recorded, never followed, and ends the walk.
  local base = ctx.spec ~= nil and ctx.spec.base or optionmod.option(ctx, optionmod.OPTION.base)
  if type(paging.next) == "string" and ctx.spec ~= nil then
    paging.next = resolve(paging.next, ctx.spec.url)
  end
  if paging.next ~= nil and foreign(paging.next, base) then
    paging.foreign = paging.next
    paging.next = nil
  end

  -- Cursor presence only INFERS another page. When the server stated the
  -- answer outright — relay's `hasNextPage: false`, or a body `hasMore` —
  -- that wins: a final page normally carries both an end cursor and
  -- hasNextPage false, and inferring from the cursor there would send the
  -- caller back for a page that does not exist, forever.
  if not explicit_more then
    paging.hasMore = paging.hasMore or
      paging.next ~= nil or paging.cursor ~= nil or paging.nextPage ~= nil
  end

  if paging.foreign ~= nil and paging.cursor == nil and paging.nextPage == nil then
    paging.hasMore = false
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


function PagingFeature:_num(v)
  if v == nil then
    return nil
  end
  return tonumber(v)
end


return PagingFeature

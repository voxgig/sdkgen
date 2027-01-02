-- ProjectName SDK utility: origin

local optionmod = require("utility.option")
local ascii = require("utility.ascii")
local transfermod = require("utility.transfer")

local option = optionmod.option
local OPTION = optionmod.OPTION
local DERIVED = optionmod.DERIVED


-- Scheme, host and port, as luasocket reads a URL.
---@param u string
---@return string
local function origin_of(u)
  local parsed = require("socket.url").parse(u) or {}
  local scheme = ascii.lower(parsed.scheme or "")
  return scheme .. "://" .. ascii.lower(parsed.host or "") .. ":" ..
    tostring(parsed.port or (scheme == "https" and 443 or 80))
end


-- An absolute http or https URL's origin, read as luasocket reads it; nil
-- for any other text, and for a host or port that reading leaves in doubt.
---@param url any
---@return string?
local function url_origin(url)
  if type(url) ~= "string" then
    return nil
  end
  local ok, parsed = pcall(function() return require("socket.url").parse(url) end)
  if not ok or type(parsed) ~= "table" or type(parsed.host) ~= "string" then
    return nil
  end
  local scheme = ascii.lower(parsed.scheme or "")
  if scheme ~= "http" and scheme ~= "https" then
    return nil
  end
  local host = parsed.host
  if string.sub(string.gsub(parsed.authority or "", "^[^@]*@", ""), 1, 1) == "[" then
    if not string.match(host, "^[0-9A-Fa-f:.]+$") or not string.find(host, ":", 1, true) then
      return nil
    end
    host = "[" .. host .. "]"
  elseif not string.match(host, "^[A-Za-z0-9._~-]+$") then
    return nil
  end
  local port = parsed.port
  if port == nil or port == "" then
    port = scheme == "https" and 443 or 80
  elseif string.match(port, "^[0-9]+$") and tonumber(port) <= 65535 then
    port = math.tointeger(tonumber(port))
  else
    return nil
  end
  return scheme .. "://" .. ascii.lower(host) .. ":" .. tostring(port)
end


-- The origins a link declares for itself; the model's bn.link.origins.
---@param link table?
---@return table
local function link_origins(link)
  local origins = type(link) == "table" and link.origins or nil
  return type(origins) == "table" and origins or {}
end


---@param value any
---@return string
local function text(value)
  return type(value) == "string" and value or ""
end


---@param map any
---@param name string
---@return string
local function own(map, name)
  return type(map) == "table" and text(map[name]) or ""
end


-- A variable that opens the URL stands for its origin, as apidef reads it.
---@param url string
---@return boolean
local function opens_with_variable(url)
  return string.match(url, "^{[^{}]+}$") ~= nil or string.match(url, "^{[^{}]+}[/?#]") ~= nil
end


-- A point's server as the client reaches it: each variable at the caller's
-- value by its name, else its default, else, in test mode, a stand-in.
---@param ctx ProjectNameContext?
---@param server table
---@return table "url" and the names left "missing"
local function server_url(ctx, server)
  local derived = option(ctx, DERIVED.server)
  local given = type(derived) == "table" and derived.variable or nil
  local testmode = option(ctx, DERIVED.testmode) == true
  local declared = type(server) == "table" and server or {}
  local variables = declared.variables
  local missing = {}
  local template = text(declared.template) ~= "" and text(declared.template) or text(declared.url)
  local url = (string.gsub(template, "{([^{}]+)}", function(name)
    local value = own(given, name)
    if value == "" then
      value = own(variables, name)
    end
    if value ~= "" then
      return value
    end
    if testmode then
      return "test-" .. name
    end
    missing[#missing + 1] = name
    return nil
  end))
  if 0 < #missing then
    return { url = url, missing = missing }
  end
  if opens_with_variable(template) and not string.match(url, "^[A-Za-z][A-Za-z0-9+.-]*://")
      and string.sub(url, 1, 1) ~= "/" then
    url = "https://" .. url
  end
  local base = text(option(ctx, OPTION.base))
  if url ~= "" and not string.match(url, "^[A-Za-z][A-Za-z0-9+.-]*:") and base ~= "" then
    local ok, joined = pcall(require("socket.url").absolute, base, url)
    if ok and type(joined) == "string" then
      url = joined
    end
  end
  return { url = url, missing = missing }
end


-- The API's origins: the client's base, a server the point declares, an
-- origin the link declares, and, without a base, a direct() call's URL. A
-- server with a variable left names none.
---@param ctx ProjectNameContext?
---@param url any
---@param link table?
---@return boolean
local function api_origin(ctx, url, link)
  local origin = url_origin(url)
  if origin == nil then
    return false
  end
  local base = option(ctx, OPTION.base)
  local point = type(ctx) == "table" and ctx.point or nil
  local servers = type(point) == "table" and point.servers or nil
  local declared = { base or false }
  for _, server in ipairs(type(servers) == "table" and servers or {}) do
    local filled = server_url(ctx, server)
    declared[#declared + 1] = #filled.missing == 0 and filled.url or false
  end
  for _, one in ipairs(link_origins(link)) do
    declared[#declared + 1] = one
  end
  local out = type(ctx) == "table" and ctx.out or nil
  if text(base) == "" and type(out) == "table" and type(out.direct) == "table" then
    declared[#declared + 1] = out.direct.path or false
  end
  for _, one in ipairs(declared) do
    if type(one) == "string" and not string.find(one, "[{}]") and origin == url_origin(one) then
      return true
    end
  end
  return false
end


-- The link whose URL a transfer is at: its definition's, else its call's.
---@param ctx ProjectNameContext?
---@param fetchdef any
---@return table?
local function link_of(ctx, fetchdef)
  local own = type(fetchdef) == "table" and fetchdef["transfer"] or nil
  local transfer = type(own) == "table" and own or transfermod.call_transfer(ctx)
  return transfer ~= nil and transfer.link or nil
end


-- luasocket sends each string or number value its headers yield in pairs,
-- under the name lower-cased; a name spelled twice is read joined, in the
-- byte order of the names as given.
---@param headers any
---@return table?
local function header_record(headers)
  if headers == nil or headers == false then
    return {}
  end
  local meta = getmetatable(headers)
  if type(headers) ~= "table" and not (type(meta) == "table" and meta.__pairs ~= nil) then
    return nil
  end
  local ok, entries = pcall(function()
    local out = {}
    for name, value in pairs(headers) do
      local nt, vt = type(name), type(value)
      if (nt ~= "string" and nt ~= "number") or (vt ~= "string" and vt ~= "number") then
        error("unreadable", 0)
      end
      out[#out + 1] = { ascii.lower(ascii.text(name)), ascii.text(value), ascii.text(name) .. "\0" .. nt }
    end
    return out
  end)
  if not ok then
    return nil
  end
  table.sort(entries, function(a, b) return ascii.less(a[3], b[3]) end)
  local record = {}
  for _, entry in ipairs(entries) do
    local name = entry[1]
    record[name] = record[name] ~= nil and record[name] .. ", " .. entry[2] or entry[2]
  end
  return record
end


-- What a frozen table holds, read through it, and never written.
---@param held table
---@return table
local function frozen(held)
  return setmetatable({}, {
    __index = held,
    __newindex = function() error("a bare request is fixed when it is built", 2) end,
    __pairs = function() return next, held, nil end,
  })
end


---@param fetchdef table
---@return string
local function bare_method(fetchdef)
  local method = fetchdef["method"]
  return (method == nil or method == "") and "GET" or ascii.upper(ascii.text(method))
end


-- A bare request's "bare" key holds its URL, method and headers as built,
-- and bare_request records the same on its call, so a wrapper that rebuilds
-- the definition does not lose it. No wrapper signs it or adds to it, and it
-- is refused unless all three still read as built.
---@param url string
---@param fetchdef table
---@return table
local function mark_bare(url, fetchdef)
  fetchdef["bare"] = frozen({
    url = url,
    method = bare_method(fetchdef),
    headers = frozen(header_record(fetchdef["headers"]) or {}),
  })
  return fetchdef
end


---@param fetchdef any
---@return boolean
local function is_bare(fetchdef)
  return type(fetchdef) == "table" and type(fetchdef["bare"]) == "table"
end


-- The client's own tls trust judges the API's origins, and where a request that
-- is not bare began.
---@param ctx ProjectNameContext?
---@param url string
---@param first string
---@param fetchdef any
---@return boolean
local function trust_holds(ctx, url, first, fetchdef)
  return (not is_bare(fetchdef) and origin_of(first) == origin_of(url))
    or api_origin(ctx, url, link_of(ctx, fetchdef))
end


-- The record of a bare request: its definition's, else its call's latest for the
-- URL, an ended one too: an attempt given up on can still come. One to neither
-- such a URL nor one of the API's origins is bare with its URL changed.
---@param ctx ProjectNameContext?
---@param url string
---@param fetchdef any
---@return table?
local function bare_of(ctx, url, fetchdef)
  if is_bare(fetchdef) then
    return fetchdef["bare"]
  end
  local out = type(ctx) == "table" and type(ctx.out) == "table" and ctx.out or {}
  local live = type(out.bare) == "table" and out.bare or {}
  local ended = type(out.bared) == "table" and out.bared or {}
  for _, calls in ipairs({ live, ended }) do
    for i = #calls, 1, -1 do
      if url == calls[i].url then
        return calls[i]
      end
    end
  end
  local latest = live[#live] or ended[#ended]
  if latest == nil or api_origin(ctx, url, link_of(ctx, fetchdef))
      or (#live == 0 and url_origin(url) == nil) then
    return nil
  end
  return latest
end


---@param ctx ProjectNameContext
---@param url string
---@param fetchdef table
---@param built table
---@return ProjectNameError?
local function bare_refusal(ctx, url, fetchdef, built)
  local changed = nil
  if url ~= built.url then
    changed = "URL"
  elseif bare_method(fetchdef) ~= built.method then
    changed = "method"
  end
  if changed ~= nil then
    return ctx:make_error("binary_link_refused",
      "a request to another origin had its " .. changed .. " changed after it was built")
  end
  local now = header_record(fetchdef["headers"])
  if now == nil then
    return ctx:make_error("binary_link_refused",
      "a request to another origin carries headers that cannot be read")
  end
  local names, seen = {}, {}
  for _, side in ipairs({ built.headers, now }) do
    for name in pairs(side) do
      if not seen[name] and built.headers[name] ~= now[name] then
        names[#names + 1] = name
      end
      seen[name] = true
    end
  end
  if #names == 0 then
    return nil
  end
  table.sort(names, ascii.less)
  return ctx:make_error("binary_link_refused",
    "a request to another origin had its headers changed after it was built: " ..
    table.concat(names, ", "))
end


-- A bare request as sent, with its own headers and none of the platform's
-- credentials, else refused; any other request as it is.
---@param ctx ProjectNameContext
---@param url string
---@param fetchdef table
---@return table?
---@return ProjectNameError?
local function bare_checked(ctx, url, fetchdef)
  local bare = bare_of(ctx, url, fetchdef)
  if bare == nil then
    return fetchdef, nil
  end
  local refused = bare_refusal(ctx, url, fetchdef, bare)
  if refused ~= nil then
    return nil, refused
  end
  local checked, headers = {}, {}
  for k, v in pairs(fetchdef) do
    checked[k] = v
  end
  for k, v in pairs(bare.headers) do
    headers[k] = v
  end
  checked["headers"] = headers
  checked["credentials"] = "omit"
  checked["bare"] = bare
  return checked, nil
end


-- The check in front of the transport the client installed: its own, the
-- test feature's mock or a caller's fetcher.
---@param inner fun(ctx: ProjectNameContext, url: string, fetchdef: table): table?, any
---@return fun(ctx: ProjectNameContext, url: string, fetchdef: table): table?, any
local function bare_guard(inner)
  return function(ctx, url, fetchdef)
    local checked, refused = bare_checked(ctx, url, fetchdef)
    if checked == nil then
      return nil, refused
    end
    return inner(ctx, url, checked)
  end
end


return {
  api_origin = api_origin,
  bare_checked = bare_checked,
  bare_guard = bare_guard,
  bare_of = bare_of,
  bare_refusal = bare_refusal,
  is_bare = is_bare,
  link_of = link_of,
  link_origins = link_origins,
  mark_bare = mark_bare,
  origin_of = origin_of,
  server_url = server_url,
  trust_holds = trust_holds,
  url_origin = url_origin,
}

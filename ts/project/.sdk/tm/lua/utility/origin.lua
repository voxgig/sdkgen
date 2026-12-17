-- ProjectName SDK utility: origin

local optionmod = require("utility.option")

local option = optionmod.option
local OPTION = optionmod.OPTION


-- Scheme, host and port, as luasocket reads a URL.
---@param u string
---@return string
local function origin_of(u)
  local parsed = require("socket.url").parse(u) or {}
  local scheme = string.lower(parsed.scheme or "")
  return scheme .. "://" .. string.lower(parsed.host or "") .. ":" ..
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
  local scheme = string.lower(parsed.scheme or "")
  if scheme ~= "http" and scheme ~= "https" then
    return nil
  end
  local host = parsed.host
  if string.sub(string.gsub(parsed.authority or "", "^[^@]*@", ""), 1, 1) == "[" then
    if not string.match(host, "^[%x:.]+$") or not string.find(host, ":", 1, true) then
      return nil
    end
    host = "[" .. host .. "]"
  elseif not string.match(host, "^[%w._~-]+$") then
    return nil
  end
  local port = parsed.port
  if port == nil or port == "" then
    port = scheme == "https" and 443 or 80
  elseif string.match(port, "^%d+$") and tonumber(port) <= 65535 then
    port = math.tointeger(tonumber(port))
  else
    return nil
  end
  return scheme .. "://" .. string.lower(host) .. ":" .. tostring(port)
end


-- The origins a link declares for itself; the model's bn.link.origins.
---@param link table?
---@return table
local function link_origins(link)
  local origins = type(link) == "table" and link.origins or nil
  return type(origins) == "table" and origins or {}
end


-- The API's origins: the client's base, a server the context's point
-- declares, and an origin the link declares, compared by exact origin. A URL
-- that does not parse, and a server still naming a variable, name none.
---@param ctx ProjectNameContext?
---@param url any
---@param link table?
---@return boolean
local function api_origin(ctx, url, link)
  local origin = url_origin(url)
  if origin == nil then
    return false
  end
  local point = type(ctx) == "table" and ctx.point or nil
  local servers = type(point) == "table" and point.servers or nil
  local declared = { option(ctx, OPTION.base) or false }
  for _, server in ipairs(type(servers) == "table" and servers or {}) do
    declared[#declared + 1] = type(server) == "table" and server.url or false
  end
  for _, one in ipairs(link_origins(link)) do
    declared[#declared + 1] = one
  end
  for _, one in ipairs(declared) do
    if type(one) == "string" and not string.find(one, "[{}]") and origin == url_origin(one) then
      return true
    end
  end
  return false
end


-- luasocket sends each string or number value its headers yield in pairs,
-- under the name lower-cased; a name spelled twice is read joined, in
-- sorted order.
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
      out[#out + 1] = { string.lower(name), tostring(value), tostring(name) .. "\0" .. nt }
    end
    return out
  end)
  if not ok then
    return nil
  end
  table.sort(entries, function(a, b) return a[3] < b[3] end)
  local record = {}
  for _, entry in ipairs(entries) do
    local name = entry[1]
    record[name] = record[name] ~= nil and record[name] .. ", " .. entry[2] or entry[2]
  end
  return record
end


-- A bare request is a fetch definition whose "bare" key holds its headers as
-- the transport sends them. No wrapper adds to it, signs it or answers its
-- refusal with a credential; the base transport refuses it unless its
-- headers still read the same, and sends that record.
---@param fetchdef table
---@return table
local function mark_bare(fetchdef)
  local record = header_record(fetchdef["headers"]) or {}
  fetchdef["bare"] = setmetatable({}, {
    __index = record,
    __newindex = function() error("a bare request's headers are fixed when it is built", 2) end,
    __pairs = function() return next, record, nil end,
  })
  return fetchdef
end


---@param fetchdef any
---@return boolean
local function is_bare(fetchdef)
  return type(fetchdef) == "table" and type(fetchdef["bare"]) == "table"
end


---@param ctx ProjectNameContext
---@param fetchdef table
---@return ProjectNameError?
local function bare_refusal(ctx, fetchdef)
  local built = fetchdef["bare"]
  local now = header_record(fetchdef["headers"])
  if now == nil then
    return ctx:make_error("binary_link_refused",
      "a request to another origin carries headers that cannot be read")
  end
  local names, seen = {}, {}
  for _, side in ipairs({ built, now }) do
    for name in pairs(side) do
      if not seen[name] and built[name] ~= now[name] then
        names[#names + 1] = name
      end
      seen[name] = true
    end
  end
  if #names == 0 then
    return nil
  end
  table.sort(names)
  return ctx:make_error("binary_link_refused",
    "a request to another origin had its headers changed after it was built: " ..
    table.concat(names, ", "))
end


return {
  api_origin = api_origin,
  bare_refusal = bare_refusal,
  is_bare = is_bare,
  link_origins = link_origins,
  mark_bare = mark_bare,
  origin_of = origin_of,
  url_origin = url_origin,
}

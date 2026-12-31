-- ProjectName SDK utility: make_url

local vs = require("utility.struct.struct")
local binary = require("utility.binary")
local helpers = require("core.helpers")
local plainmod = require("utility.plain")


local QUERY_DELIMITER = {
  spaceDelimited = "%20", pipeDelimited = "%7C", tabDelimited = "%09",
}


local function esc(val)
  return vs.escurl(plainmod.wire_text(val))
end


-- What a name of a deepObject's map holds: a list of plain values is one text, with
-- commas, and a null no text.
local function deep_held(val)
  if not plainmod.given(val) then
    return ""
  elseif not plainmod.is_flat(val) then
    return val
  end
  local texts = {}
  for at, item in ipairs(plainmod.simple_items(val)) do
    texts[at] = plainmod.wire_text(item)
  end
  return 0 < #texts and table.concat(texts, ",") or nil
end


-- A query value as its parameter's style and explode send it, where OpenAPI's
-- default is form and exploded. An empty list or map sends nothing.
local function query_pairs(ctx, key, val)
  if type(val) ~= "table" then
    return { esc(key) .. "=" .. esc(val) }
  end
  local entries, islist = plainmod.entries(val)
  -- A name that a followed link repeats goes out as the link has it.
  local arg = helpers.query_arg(not ctx.spec.followed and ctx.point or nil, key)
  local style = arg ~= nil and vs.getprop(arg, "style") or nil
  style = type(style) == "string" and style or "form"
  local explode = nil
  if arg ~= nil then
    explode = vs.getprop(arg, "explode")
  end
  if type(explode) ~= "boolean" then
    explode = "form" == style
  end
  local pairs_, parts = {}, {}
  if "deepObject" == style then
    local function whole(item)
      return not rawequal(item, val) and plainmod.own_text(item) ~= nil
    end
    local held = { { key, val } }
    for at, item in ipairs(islist and {} or entries) do
      held[at] = { key .. "[" .. item[1] .. "]", deep_held(item[2]) }
    end
    for _, item in ipairs(held) do
      for _, pair in ipairs(binary.deep_pairs(item[1], item[2], whole)) do
        table.insert(pairs_, esc(pair[1]) .. "=" .. esc(pair[2]))
      end
    end
    return pairs_
  end
  for _, item in ipairs(entries) do
    local k, v = item[1], item[2]
    if explode then
      table.insert(pairs_, esc(islist and key or k) .. "=" .. esc(v))
    elseif islist then
      table.insert(parts, esc(v))
    else
      table.insert(parts, esc(k))
      table.insert(parts, esc(v))
    end
  end
  if 0 < #parts then
    table.insert(pairs_, esc(key) .. "=" .. table.concat(parts, QUERY_DELIMITER[style] or ","))
  end
  return pairs_
end

-- Plain string replacement (not pattern-based)
local function replace_all(text, from, to)
  local i, j = text:find(from, 1, true)
  while i do
    text = text:sub(1, i - 1) .. to .. text:sub(j + 1)
    i, j = text:find(from, i + #to, true)
  end
  return text
end

---@param ctx ProjectNameContext
---@return string
---@return ProjectNameError?
local function make_url_util(ctx)
  local spec = ctx.spec
  local result = ctx.result

  if spec == nil then
    return "", ctx:make_error("url_no_spec",
      "Expected context spec property to be defined.")
  end
  if result == nil then
    return "", ctx:make_error("url_no_result",
      "Expected context result property to be defined.")
  end

  -- join merges the // in a path's own query or a followed link; with no origin before it, a leading // names a host.
  local path = type(spec.path) == "string" and spec.path or ""
  local route = helpers.part_url(path)
  local tail = path:sub(#route + 1)
  local url = vs.join({ spec.base, spec.prefix, route, spec.suffix }, "/", true)
  if spec.followed then
    url = spec.base .. "/" .. string.gsub(route, spec.base == "" and "^/+" or "^/", "")
  end
  local handled = helpers.through_handle(ctx)
  local resmatch = {}
  for key, val in pairs(handled and type(ctx.match) == "table" and ctx.match or {}) do
    resmatch[key] = val
  end

  -- Sent with the request, never recorded as the entity's match.
  local authquery = {}
  for _, name in ipairs(spec.authquery or {}) do
    authquery[name] = true
  end

  -- A route ending in a slash keeps it, as defined or as passed to direct(), for
  -- Django, and a host with no path takes /, or luasocket reads a query as the host.
  -- A followed link keeps its own ending, whatever the route's.
  local orig = not spec.followed and ctx.point ~= nil and vs.getprop(ctx.point, "orig") or nil
  local slashed = (type(orig) == "string" and helpers.part_url(orig):sub(-1) == "/") or route:sub(-1) == "/"
  if slashed and (spec.suffix == nil or spec.suffix == "") and url:sub(-1) ~= "/" then
    url = url .. "/"
  end
  local authority = url:find("://", 1, true)
  if authority ~= nil and 1 < authority and not url:find("[/?#]", authority + 3) then
    url = url .. "/"
  end

  local param_items = vs.items(spec.params)
  if param_items ~= nil then
    for _, item in ipairs(param_items) do
      local key = item[1]
      local val = item[2]
      local texts, escaped = {}, {}
      for i, sent in ipairs(plainmod.simple_items(val)) do
        texts[i], escaped[i] = plainmod.wire_text(sent), esc(sent)
      end
      if 0 < #texts and type(key) == "string" then
        local placeholder = "{" .. key .. "}"
        local val_str = table.concat(texts, ",")
        -- A whole . or .. in the route is a dot segment, which moves the request to another one.
        if string.find(url, placeholder, 1, true) and (val_str == "." or val_str == "..") then
          return "", ctx:make_error("url_param_invalid",
            "URL path parameter " .. key .. " cannot be \"" .. val_str .. "\".")
        end
        local encoded = table.concat(escaped, ",")
        url = replace_all(url, placeholder, encoded)
        tail = replace_all(tail, placeholder, encoded)
        resmatch[key] = val
      end
    end
  end

  -- A placeholder left in the route would send the request to the wrong route.
  -- The base's own placeholders are server variables, resolved with the options.
  local base = type(spec.base) == "string" and (spec.base:gsub("/+$", "")) or ""
  local filled = (url:sub(1, #base) == base and url:sub(#base + 1) or url) .. tail
  local unfilled = {}
  for found in filled:gmatch("{[^{}/]+}") do
    unfilled[#unfilled + 1] = found
  end
  if #unfilled > 0 then
    return "", ctx:make_error("url_param_missing",
      "URL path has no value for " .. table.concat(unfilled, ", ") .. ".")
  end

  -- Append query string from spec.query.
  local _, own, fragment = helpers.part_url(tail)
  url = url .. own
  local qsep = own == "" and "?" or own:find("[?&]$") and "" or "&"
  local query_items = vs.items(spec.query)
  if query_items ~= nil then
    for _, item in ipairs(query_items) do
      local key = item[1]
      local val = item[2]
      if plainmod.given(val) and type(key) == "string" then
        for _, pair in ipairs(query_pairs(ctx, key, val)) do
          url = url .. qsep .. pair
          qsep = "&"
        end
        if not handled and not authquery[key] then
          resmatch[key] = val
        end
      end
    end
  end

  result.resmatch = resmatch

  return url .. fragment, nil
end

return make_url_util

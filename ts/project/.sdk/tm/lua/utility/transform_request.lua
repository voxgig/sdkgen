-- ProjectName SDK utility: transform_request

local vs = require("utility.struct.struct")
local helpers = require("core.helpers")
local plainmod = require("utility.plain")

-- `$action` selects the point (see make_point_util); it is never an API
-- field, so the body is a copy without it. The caller's table is left
-- untouched.
local function omit(reqdata, names)
  if not vs.ismap(reqdata) then
    return reqdata
  end
  local skip = {}
  local found = false
  for _, name in ipairs(names) do
    skip[name] = true
    found = found or reqdata[name] ~= nil
  end
  if not found then
    return reqdata
  end
  local body = {}
  for k, v in pairs(reqdata) do
    if not skip[k] then
      body[k] = v
    end
  end
  return body
end

local function strip_action(reqdata)
  return omit(reqdata, { "$action" })
end

local function field_arg(ctx, name)
  for _, kind in ipairs({ "header", "cookie", "query" }) do
    local defs = ctx.point ~= nil and vs.getpath(ctx.point, "args." .. kind) or nil
    if type(defs) == "table" then
      for _, ad in ipairs(defs) do
        if vs.getprop(ad, "name") == name and vs.getprop(ad, "field") == true then
          return true
        end
      end
    end
  end
  return false
end

-- A header, cookie or query argument travels where prepare_headers_util or
-- prepare_query_util sends it, and a `path` one in the URL, so the body is
-- built from the request data without it, unless the point marks it as a field
-- the body keeps.
local function routed_arg_names(ctx)
  local names = {}
  for _, kind in ipairs({ "header", "cookie", "query", "path" }) do
    for _, arg in ipairs(helpers.call_args(ctx, kind)) do
      if not field_arg(ctx, arg.name) then
        names[#names + 1] = arg.name
      end
    end
  end
  return names
end

-- The {original, canonical} name pairs of a request transform that maps each
-- top-level body field to one request data field; nil for any other shape.
local function body_fields(reqform)
  if not vs.ismap(reqform) or next(reqform) == nil then
    return nil
  end
  local fields = {}
  for key, val in pairs(reqform) do
    local canon = type(val) == "string" and val:match("^`reqdata%.([A-Za-z_][A-Za-z0-9_]*)`$") or nil
    if canon == nil then
      return nil
    end
    fields[#fields + 1] = { key, canon }
  end
  return fields
end

-- The request data with each field given only under its original name copied
-- to its canonical name, which the transform reads.
local function canonical(data, fields)
  if fields == nil or not vs.ismap(data) then
    return data
  end
  local out = data
  for _, f in ipairs(fields) do
    local orig, canon = f[1], f[2]
    if orig ~= canon and data[canon] == nil and data[orig] ~= nil then
      if out == data then
        out = {}
        for k, v in pairs(data) do
          out[k] = v
        end
      end
      out[canon] = data[orig]
    end
  end
  return out
end

-- The request data read the way the transform reads it, as a copy holding each
-- field of a flat transform under its canonical name only.
---@param point table?
---@param data table
---@return table
local function canonical_request(point, data)
  local transform = point ~= nil and helpers.to_map(vs.getprop(point, "transform")) or nil
  local fields = transform ~= nil and body_fields(vs.getprop(transform, "req")) or nil
  if fields == nil or not vs.ismap(data) then
    return data
  end
  local out = {}
  for k, v in pairs(canonical(data, fields)) do
    out[k] = v
  end
  local canons = {}
  for _, f in ipairs(fields) do
    canons[f[2]] = true
  end
  for _, f in ipairs(fields) do
    if not canons[f[1]] then
      out[f[1]] = nil
    end
  end
  return out
end

-- Every name, in either spelling, of a point's arguments and its id alias.
local function point_names(point)
  local names = {}
  if point == nil then
    return names
  end
  for _, kind in ipairs({ "params", "header", "cookie", "query" }) do
    local defs = vs.getpath(point, "args." .. kind)
    if type(defs) == "table" then
      for _, ad in ipairs(defs) do
        for _, key in ipairs({ "name", "orig" }) do
          local n = vs.getprop(ad, key)
          if type(n) == "string" then
            names[n] = true
          end
        end
      end
    end
  end
  local alias = vs.getprop(point, "alias")
  if type(alias) == "table" then
    for k, v in pairs(alias) do
      names[k] = true
      if type(v) == "string" then
        names[v] = true
      end
    end
  end
  return names
end

-- A field the point neither sends nor routes keeps the name the caller gave.
local function pass_through(ctx, data, body, fields)
  local kind = ctx.point ~= nil and vs.getpath(ctx.point, "body.kind") or nil
  if fields == nil or not vs.ismap(data) or not vs.ismap(body) or kind == "form" or kind == "multipart" then
    return body
  end
  local known = point_names(ctx.point)
  for _, f in ipairs(fields) do
    known[f[1]] = true
    known[f[2]] = true
  end
  for k, v in pairs(data) do
    if body[k] == nil and not known[k] and not (type(k) == "string" and k:sub(1, 1) == "$") then
      body[k] = v
    end
  end
  return body
end

---@param ctx ProjectNameContext
---@return any
local function transform_request_util(ctx)
  local spec = ctx.spec
  local point = ctx.point

  if spec ~= nil then
    spec.step = "reqform"
  end

  local data = omit(ctx.reqdata, routed_arg_names(ctx))
  -- A hook may have set it.
  data = plainmod.record(data) or data

  local transform = helpers.to_map(vs.getprop(point, "transform"))
  if transform == nil then
    return strip_action(data)
  end

  local reqform = vs.getprop(transform, "req")
  if reqform == nil then
    return strip_action(data)
  end

  local path = helpers.form_path(reqform)
  if path ~= nil then
    -- A copy, since a step or a hook may write into the body.
    return strip_action(vs.clone(vs.getpath({ reqdata = data }, path)))
  end

  local fields = body_fields(reqform)

  local reqdata = vs.transform({
    reqdata = canonical(data, fields),
  }, reqform)

  return strip_action(pass_through(ctx, data, reqdata, fields))
end

-- Called as the utility; `canonical_request` is the same reading for the
-- validate feature.
return setmetatable({ canonical_request = canonical_request }, {
  __call = function(_, ctx)
    return transform_request_util(ctx)
  end,
})

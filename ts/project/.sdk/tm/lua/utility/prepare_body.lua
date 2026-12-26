-- ProjectName SDK utility: prepare_body

local vs = require("utility.struct.struct")
local media = require("utility.media")
local binary = require("utility.binary")
local optionmod = require("utility.option")
local helpers = require("core.helpers")
local ascii = require("utility.ascii")

-- A list, load or remove routed to a method with a body sends the match
-- fields that body declares, never a path parameter, and never a header,
-- cookie or query argument the body does not also declare as a field.
local function match_body(ctx, fields)
  local point = ctx.point
  local routed = {}
  local params = vs.getprop(point, "params")
  if type(params) == "table" then
    for _, name in ipairs(params) do
      routed[name] = true
    end
  end
  for _, kind in ipairs({ "params", "header", "cookie", "query" }) do
    local defs = vs.getpath(point, "args." .. kind)
    if type(defs) == "table" then
      for _, ad in ipairs(defs) do
        local name = vs.getprop(ad, "name")
        if name ~= nil and (kind == "params" or vs.getprop(ad, "field") ~= true) then
          routed[name] = true
        end
      end
    end
  end

  local body = {}
  for _, name in ipairs(fields) do
    local val = vs.getprop(ctx.reqmatch or {}, name)
    if val ~= nil and name ~= "$action" and not routed[name] then
      body[name] = val
    end
  end
  return body
end

-- The encoded body, with its content type replacing any the headers carry:
-- a multipart boundary is the encoder's alone to choose.
local function encode_body(ctx, kind, data)
  local codec = ctx.utility.codec
  local encode = type(codec) == "table" and codec[kind] or nil
  if type(encode) ~= "function" then
    return nil, ctx:make_error("body_codec_missing",
      "This SDK was generated without a " .. kind .. " encoder.")
  end

  local encoded, err = encode(ctx, data, ctx.sources or {})
  if err ~= nil then
    return nil, err
  end

  local headers = ctx.spec ~= nil and ctx.spec.headers or nil
  if type(headers) == "table" then
    local drop = {}
    for key in pairs(headers) do
      if type(key) == "string" and ascii.lower(key) == "content-type" then
        drop[#drop + 1] = key
      end
    end
    for _, key in ipairs(drop) do
      headers[key] = nil
    end
    headers["content-type"] = encoded.type
  end
  return encoded.body, nil
end

-- The definition declares no body, so one goes out only where the call gives more
-- than the operation's arguments. Without one, no content type is left to declare it.
local function undeclared_body(ctx, body)
  if not vs.isempty(body) then
    return body
  end
  if ctx.spec ~= nil and not helpers.own_names(ctx)[helpers.placed("header", "content-type")] then
    helpers.drop_headers(ctx.spec.headers, { "content-type" })
  end
  return nil
end

-- Answers the body, or nil and an error for make_spec to raise.
---@param ctx ProjectNameContext
---@return any
local function prepare_body_util(ctx)
  local op = ctx.op
  local kind = vs.getpath(ctx.point, "body.kind")
  local body

  if op.input == "data" then
    local refused = binary.lift_sources(ctx)
    if refused ~= nil then
      return nil, refused
    end

    if media.is_raw_request(ctx.point) then
      -- A caller's bare stream can be read once; it is read now, within
      -- maxBuffer, so that a retry sends the same bytes. A source's stream is
      -- never buffered.
      local buffer = optionmod.OPTION["limit.buffer"]
      local max = optionmod.option(ctx, buffer)
      max = type(max) == "number" and max or 16777216
      local raw = media.raw_body(ctx.sources, max)
      if raw == nil and type(ctx.sources) == "table" and ctx.sources[media.RAW_BODY] ~= nil then
        return nil, ctx:make_error("binary_too_large", "A stream given as the body is read into " ..
          "memory before it is sent, and this one is longer than " .. buffer.path .. " (" ..
          string.format("%d", max) .. " bytes): send it as client.binary.stream(...), which " ..
          "the binary feature streams.")
      end
      if binary.in_memory(raw) then
        return raw.data
      end
      if binary.is_source(raw) then
        return binary.plan({ raw }, raw.type)
      end
      return raw
    end
    body = ctx.utility.transform_request(ctx)
    if kind == "form" or kind == "multipart" then
      return encode_body(ctx, kind, body)
    end
  else
    local fields = ctx.point ~= nil and vs.getprop(ctx.point, "fields") or nil
    if type(fields) == "table" and 0 < #fields then
      body = match_body(ctx, fields)
    end
  end

  if kind == "none" then
    return undeclared_body(ctx, body)
  end
  return body
end

return prepare_body_util

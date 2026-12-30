-- ProjectName SDK utility: result_body

local vs = require("utility.struct.struct")
local response_body = require("utility.response_body")
local unreadable_body = require("utility.unreadable_body")

-- What an error answer to a file point is read to.
local ERROR_BODY_MAX = 65536

---@param ctx ProjectNameContext
---@return ProjectNameResult?
local function result_body_util(ctx)
  local response = ctx.response
  local result = ctx.result

  local codec = ctx.utility ~= nil and ctx.utility.codec or nil
  local raw = type(codec) == "table" and codec.raw or nil
  if result ~= nil and response ~= nil and type(raw) == "function"
      and vs.getpath(ctx.point, "response.kind") == "raw"
      and result.err == nil and response.err == nil and (result.status or 0) < 400 then
    local err = raw(ctx)
    if err ~= nil then
      result.err = err
    end
    return result
  end

  -- An error answer to a file point is read to a bound, the rest cancelled.
  if result ~= nil and response ~= nil and response.err == nil and 400 <= (result.status or 0)
      and vs.getpath(ctx.point, "response.binary") == true and type(response.stream) == "function" then
    local parts, count = {}, 0
    while count < ERROR_BODY_MAX do
      local ok, chunk = pcall(response.stream)
      if not ok or chunk == nil then
        break
      end
      parts[#parts + 1] = chunk
      count = count + #chunk
    end
    if type(response.cancel) == "function" then
      pcall(response.cancel)
    end
    local text = string.sub(table.concat(parts), 1, ERROR_BODY_MAX)
    if string.find(text, "%S") then
      local decoded, _, jerr = require("dkjson").decode(text)
      if jerr == nil and decoded ~= nil then
        result.body = decoded
      end
    end
    return result
  end

  if result ~= nil and response ~= nil and result.err == nil
      and (response.stream ~= nil or response.body ~= nil)
      and response_body.is_event_answer(ctx, result.status, response.headers) then
    local ok, err = pcall(response_body.read_events, ctx, response, result)
    result.err = ok and err or
      (not ok and response_body.read_error(ctx, result.status, result.headers, err) or nil)
    return result
  end

  if result ~= nil then
    local sent = ctx.spec ~= nil and ctx.spec.headers or nil
    local read = true
    if response ~= nil and response.json_func ~= nil and (response.body ~= nil or response.json_only) then
      local given
      read, given = pcall(response.json_func)
      if read then
        result.body = given
      else
        result.err = response_body.body_error(ctx, result.status, result.headers, sent, result.err, given)
      end
    elseif response ~= nil and result.err ~= nil then
      require("utility.transfer").cancel_body(response)
    end
    if response ~= nil and type(response.body) == "string" then
      result.text = response.body
    end
    if response ~= nil and response.unreadable and read then
      result.err = unreadable_body(ctx, result.status, result.headers, response.body,
        sent, result.err)
    end
  end

  return result
end

return result_body_util

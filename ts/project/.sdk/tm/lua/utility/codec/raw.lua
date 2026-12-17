-- ProjectName SDK body codec: raw

local vs = require("utility.struct.struct")
local media = require("utility.media")
local schema = require("schema")
local xfer = require("utility.transfer")
local optionmod = require("utility.option")

local BUFFER = optionmod.OPTION["limit.buffer"]

local M = {}

local DEFAULT_MAX = 16777216


---@param ctx ProjectNameContext
---@return integer
function M.max_buffer(ctx)
  return xfer.numeric_option(optionmod.option(ctx, BUFFER),
    xfer.numeric_option(optionmod.walk(schema.OPTSPEC, BUFFER.path), DEFAULT_MAX))
end


local function too_large(ctx, code, max, declared)
  return ctx:make_error(code, "response: body " .. (declared == nil and "is longer than" or
    "of " .. string.format("%d", declared) .. " bytes exceeds") ..
    " " .. BUFFER.path .. " (" .. string.format("%d", max) .. " bytes)")
end


-- The whole body, refused past the bound: by its declared length before a
-- byte is read, else by the count as it arrives. A file is held to its
-- declared length as well, and a failed read of it is the SDK's. A body is a
-- string, or a function answering the next chunk and nil at the end.
-- Answers (bytes, nil) or (nil, error).
---@param ctx ProjectNameContext
---@param response ProjectNameResponse?
---@param max integer
---@param code string
---@param file boolean?
---@return string?
---@return ProjectNameError?
function M.read_bounded(ctx, response, max, code, file)
  local body = response.stream or response.body
  local length, unfit = media.header_integer(response.headers, "content-length")
  local function cancel()
    if type(response.cancel) == "function" then
      response.cancel()
    end
  end
  if unfit or (length ~= nil and max < length) then
    cancel()
    return nil, too_large(ctx, code, max, length)
  end

  local next_chunk
  if type(body) == "function" then
    next_chunk = body
  else
    local whole = type(body) == "string" and body or ""
    next_chunk = function()
      local c = whole
      whole = nil
      return c
    end
  end

  local chunks = {}
  local count = 0
  while true do
    local ok, chunk, failed = pcall(next_chunk)
    if not ok then
      chunk, failed = nil, chunk
    end
    if chunk == nil then
      if failed ~= nil then
        cancel()
        return nil, file and xfer.body_failure(ctx, failed, count, length) or failed
      end
      break
    end
    chunk = tostring(chunk)
    count = count + #chunk
    local over = max < count and too_large(ctx, code, max, nil)
      or (file and xfer.length_failure(ctx, count, length, false) or nil)
    if over then
      cancel()
      return nil, over
    end
    chunks[#chunks + 1] = chunk
  end
  local short = file and xfer.length_failure(ctx, count, length, true) or nil
  if short ~= nil then
    return nil, short
  end
  return table.concat(chunks), nil
end


-- A raw success body: text into the record under `$body`, and as the result's
-- text; bytes only into a binary handle's read, never into the record. Answers
-- an error, else nil.
---@param ctx ProjectNameContext
---@return ProjectNameError?
function M.read_raw(ctx)
  local response = ctx.response
  local result = ctx.result
  local transfer = ctx.ctrl ~= nil and ctx.ctrl.transfer or nil
  local max = M.max_buffer(ctx)

  if vs.getpath(ctx.point, "response.binary") == true then
    result.body = nil
    if type(transfer) == "table" and type(transfer.receive) == "function" then
      local ok, err = pcall(transfer.receive, ctx, response)
      return (not ok) and err or nil
    elseif type(transfer) == "table" and transfer.direction == "read" then
      -- A file is a 200's body; any other answer is its status's error.
      local refused
      if response.status ~= 200 then
        refused = ctx:make_error("request_status", "request: " .. tostring(response.status) ..
          ": " .. tostring(response.status_text or ""))
      else
        local _, wrong = xfer.answered_file(ctx, response.headers, true)
        refused = wrong
      end
      if refused ~= nil then
        if type(response.cancel) == "function" then
          response.cancel()
        end
        return refused
      end
      local bytes, err = M.read_bounded(ctx, response, max, "binary_too_large", true)
      if err ~= nil then
        return err
      end
      transfer.bytes = bytes
    elseif type(response.cancel) == "function" then
      response.cancel()
    end
    return nil
  end

  local text, err = M.read_bounded(ctx, response, max, "response_too_large")
  if err ~= nil then
    return err
  end
  result.body = { [media.RAW_BODY] = text }
  result.text = text
  return nil
end


return M

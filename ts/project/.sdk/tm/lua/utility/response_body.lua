-- ProjectName SDK utility: response_body

local json = require("dkjson")
local vs = require("utility.struct.struct")
local Control = require("core.control")
local media = require("utility.media")
local schema = require("schema")
local xfer = require("utility.transfer")
local optionmod = require("utility.option")
local unreadable = require("utility.unreadable_body")

local BUFFER = optionmod.OPTION["limit.buffer"]

local M = {}

local DEFAULT_MAX = 16777216

-- What an answer that carries no file is read to, for what it says.
M.ERROR_BODY_MAX = 65536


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


-- The whole body as text, within the bound: (text, nil) or (nil, refusal).
---@param ctx ProjectNameContext
---@param response ProjectNameResponse?
---@return string?
---@return ProjectNameError?
function M.read_text(ctx, response)
  local text, err = M.read_bounded(ctx, response, M.max_buffer(ctx), "response_too_large")
  if err ~= nil then
    return nil, M.read_error(ctx, response.status, response.headers, err)
  end
  return text, nil
end


-- The start of a body, as text; the rest is cancelled.
---@param response table
---@param max integer
---@return string
function M.bounded_text(response, max)
  local body = response.stream or response.body
  if type(body) ~= "function" then
    return type(body) == "string" and string.sub(body, 1, max) or ""
  end
  local parts, count = {}, 0
  while count < max do
    local ok, chunk = pcall(body)
    if not ok or chunk == nil then
      break
    end
    parts[#parts + 1] = chunk
    count = count + #chunk
  end
  xfer.cancel_body(response)
  return string.sub(table.concat(parts), 1, max)
end


-- What an answer that carries no file says of it: the start of a text body,
-- and none of any other.
---@param ctx ProjectNameContext
---@param response table
---@return string
function M.answer_detail(ctx, response)
  local ctype = media.header_value(response.headers, "content-type")
  local quoted = not media.is_binary_response(nil, ctype)
  local text = quoted and M.bounded_text(response, M.ERROR_BODY_MAX) or ""
  if not quoted then
    xfer.cancel_body(response)
  end
  return "HTTP " .. tostring(response.status) .. ", content-type " .. (ctype == "" and "none" or ctype) ..
    (string.find(text, "%S") and ", body: " .. unreadable.preview(ctx, text) or "")
end


-- An event stream where the model gives JSON. A list keeps its error: a
-- stream is no list of records.
---@param ctx ProjectNameContext
---@param status integer?
---@param headers table?
---@return boolean
function M.is_event_answer(ctx, status, headers)
  return not (ctx.op ~= nil and ctx.op.name == "list")
    and vs.getpath(ctx.point, "response.kind") ~= "raw"
    and media.is_event_stream(status or 0, headers)
end


-- The most bytes a transport reads of an answer that is text: one past the
-- bound, by which it is refused, and none where it states a length past it.
-- nil for an answer that is read whole, as each one to a raw request is.
---@param ctx ProjectNameContext
---@param status integer
---@param headers table
---@return integer?
function M.text_bound(ctx, status, headers)
  local text
  if vs.getpath(ctx.point, "response.kind") == "raw" then
    text = status < 400 and vs.getpath(ctx.point, "response.binary") ~= true
  else
    text = not (type(ctx.out) == "table" and ctx.out.direct ~= nil) and M.is_event_answer(ctx, status, headers)
  end
  if not text then
    return nil
  end
  local length, unfit = media.header_integer(headers, "content-length")
  local max = M.max_buffer(ctx)
  return (unfit or (length ~= nil and max < length)) and 0 or max + 1
end


-- Whether a transport's json failed at its text: a JSON parser raises a string,
-- which names JSON or the place it stopped at.
---@param err any
---@return boolean
local function is_json_error(err)
  return type(err) == "string" and (string.find(err, "JSON", 1, true) or
    string.find(err, "at character %d") or string.find(err, "at line %d+,? col")) ~= nil
end


-- An event stream's text as the record. JSON sent under this type is read as
-- JSON. A stream is read once, so its text comes first. Answers the refusal.
---@param ctx ProjectNameContext
---@param response ProjectNameResponse
---@param result ProjectNameResult
---@return ProjectNameError?
function M.read_events(ctx, response, result)
  if response.stream == nil and response.json_func ~= nil then
    local ok, data = pcall(response.json_func)
    if ok and data ~= nil then
      result.body = data
      result.text = type(response.body) == "string" and response.body or nil
      return nil
    end
    if not ok and not is_json_error(data) then
      return M.read_error(ctx, response.status, response.headers, data)
    end
  end

  local text, err = M.read_text(ctx, response)
  if err ~= nil then
    return err
  end
  result.text = text
  local data, pos, failed = json.decode(text)
  if data ~= nil and failed == nil and string.find(text, "%S", pos) == nil then
    result.body = data
  else
    result.body = { [media.RAW_BODY] = text }
  end
  return nil
end


-- A body that stopped before its end. Its message can carry a value, so it is
-- kept as the cause alone.
---@param ctx ProjectNameContext
---@param status integer
---@param headers table?
---@param err any
---@return ProjectNameError
function M.read_error(ctx, status, headers, err)
  if type(err) == "table" and err.is_sdk_error then
    return err
  end
  if Control.cancelled(type(ctx.ctrl) == "table" and ctx.ctrl.signal or nil) then
    return ctx:make_error("request_aborted", "request: aborted by the caller's signal")
  end
  local ctype = media.header_value(headers, "content-type")
  local out = ctx:make_error("response_body_read", "response: body could not be read (HTTP " ..
    tostring(status) .. ", content-type " .. (ctype == "" and "none" or ctype) .. ")")
  out:cause(err)
  return out
end


-- What a transport's json raised, as a call reports it.
---@param ctx ProjectNameContext
---@param status integer
---@param headers table?
---@param sent any
---@param failed any
---@param err any
---@return any
function M.body_error(ctx, status, headers, sent, failed, err)
  if is_json_error(err) then
    return unreadable.unreadable_body(ctx, status, headers, nil, sent, failed)
  end
  return failed or M.read_error(ctx, status, headers, err)
end


-- Whether the record is an event stream's text, which no response transform
-- reads.
---@param ctx ProjectNameContext
---@return boolean
function M.is_event_record(ctx)
  local body = ctx.result.body
  return type(body) == "table" and type(body[media.RAW_BODY]) == "string" and ctx.response ~= nil
    and M.is_event_answer(ctx, ctx.result.status, ctx.response.headers)
end


return M

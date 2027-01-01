-- ProjectName SDK binary feature: session-rufh plugin
--
-- "Resumable Uploads for HTTP", pinned to draft-ietf-httpbis-resumable-upload-16
-- (interop version 11): appends carry Upload-Offset and Upload-Complete, the
-- last one true, and a server's Upload-Limit max-append-size bounds each.

local media = require("utility.media")

local REVISION = "draft-ietf-httpbis-resumable-upload-16"

local INTEROP_VERSION = "11"

local APPEND_TYPE = "application/partial-upload"


-- A header's value without the parameters a structured field may carry.
local function bare_item(headers, name)
  local item = string.match(media.header_value(headers, name), "^[^;]*")
  return string.match(item, "^%s*(.-)%s*$")
end


-- Digits only; nil and true when the value does not fit a safe integer.
local function integer_of(headers, name)
  return media.header_integer({ [name] = bare_item(headers, name) }, name)
end


local function offset_of(headers)
  return integer_of(headers, "upload-offset")
end


local function size_of(headers)
  return integer_of(headers, "upload-length")
end


-- Upload-Complete is a structured boolean; anything else says nothing.
local function complete_of(headers)
  local text = bare_item(headers, "upload-complete")
  if text == "?1" then
    return true
  end
  if text == "?0" then
    return false
  end
  return nil
end


-- Upload-Limit is a structured dictionary; only max-append-size bounds an append.
local function limit_of(headers)
  for item in string.gmatch(media.header_value(headers, "upload-limit"), "[^,]+") do
    local digits = string.match(string.match(item, "^[^;]*"), "^%s*max%-append%-size%s*=%s*(%d+)%s*$")
    if digits ~= nil and media.safe_digits(digits) then
      local n = math.tointeger(tonumber(digits))
      if 0 < n then
        return n
      end
    end
  end
  return nil
end


local function offset_headers()
  return { ["upload-draft-interop-version"] = INTEROP_VERSION }
end


local function append_headers(offset, _length, last)
  return {
    ["upload-draft-interop-version"] = INTEROP_VERSION,
    ["upload-offset"] = string.format("%d", offset),
    ["upload-complete"] = last and "?1" or "?0",
    ["content-type"] = APPEND_TYPE,
  }
end


local function told(said)
  local offset, unfit = offset_of(said.headers)
  local size, unsized = size_of(said.headers)
  return { offset = offset, unfit = unfit, size = size, unsized = unsized,
    limit = limit_of(said.headers), complete = complete_of(said.headers) }
end


local function asked(method, headers)
  if method == "PATCH" then
    return { phase = "append", offset = (offset_of(headers)) }
  end
  return { phase = method == "HEAD" and "offset" or "abandon" }
end


local function answer(made)
  local headers = offset_headers()
  if made.phase ~= "abandon" then
    headers["upload-offset"] = string.format("%d", made.offset)
    headers["upload-complete"] = made.complete and "?1" or "?0"
  end
  if made.phase == "offset" and made.size ~= nil then
    headers["upload-length"] = string.format("%d", made.size)
  end
  return { status = made.phase == "append" and made.complete and 200 or 204, headers = headers }
end


return {
  binarySessionRufh = {
    name = "session-rufh",
    dialect = "ietf",
    revision = REVISION,
    offset_headers = offset_headers,
    append_headers = append_headers,
    offset_of = offset_of,
    size_of = size_of,
    limit_of = limit_of,
    complete_of = complete_of,
    link = {
      signals = true,
      offset = function() return { method = "HEAD", headers = offset_headers() } end,
      append = function(offset, length, _size, last)
        return { method = "PATCH", headers = append_headers(offset, length, last) }
      end,
      abandon = function() return { method = "DELETE", headers = offset_headers() } end,
      told = told,
      far = { asked = asked, answer = answer },
    },
  },
}

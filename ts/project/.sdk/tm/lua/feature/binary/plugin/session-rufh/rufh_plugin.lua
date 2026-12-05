-- ProjectName SDK binary feature: session-rufh plugin
--
-- "Resumable Uploads for HTTP", pinned to draft-ietf-httpbis-resumable-upload-15
-- (interop version 10): appends carry Upload-Offset and Upload-Complete, the
-- last one true, and a server's Upload-Limit max-append-size bounds each.

local media = require("utility.media")

local REVISION = "draft-ietf-httpbis-resumable-upload-15"

local INTEROP_VERSION = "10"

local APPEND_TYPE = "application/partial-upload"


-- Digits only; nil and true when the value does not fit a safe integer.
local function offset_of(headers)
  return media.header_integer(headers, "upload-offset")
end


local function size_of(headers)
  return media.header_integer(headers, "upload-length")
end


-- Upload-Complete is a structured boolean; anything else says nothing.
local function complete_of(headers)
  local text = string.match(media.header_value(headers, "upload-complete"), "^%s*(.-)%s*$")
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
    local digits = string.match(item, "^%s*max%-append%-size%s*=%s*(%d+)%s*$")
    if digits ~= nil and media.safe_digits(digits) then
      local n = math.tointeger(tonumber(digits))
      if 0 < n then
        return n
      end
    end
  end
  return nil
end


return {
  binarySessionRufh = {
    name = "session-rufh",
    dialect = "ietf",
    revision = REVISION,
    offset_headers = function()
      return { ["upload-draft-interop-version"] = INTEROP_VERSION }
    end,
    append_headers = function(offset, _length, last)
      return {
        ["upload-draft-interop-version"] = INTEROP_VERSION,
        ["upload-offset"] = string.format("%d", offset),
        ["upload-complete"] = last and "?1" or "?0",
        ["content-type"] = APPEND_TYPE,
      }
    end,
    offset_of = offset_of,
    size_of = size_of,
    limit_of = limit_of,
    complete_of = complete_of,
  },
}

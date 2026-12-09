-- ProjectName SDK binary feature: session-tus plugin
--
-- tus 1.0.0, the core protocol: the client sends Tus-Resumable on every
-- request, appends with Upload-Offset, and reads the offset back from the
-- answer. No extension is asked for.

local media = require("utility.media")

local TUS_VERSION = "1.0.0"

local APPEND_TYPE = "application/offset+octet-stream"


-- Digits only; nil and true when the value does not fit a safe integer.
local function offset_of(headers)
  return media.header_integer(headers, "upload-offset")
end


local function size_of(headers)
  return media.header_integer(headers, "upload-length")
end


return {
  binarySessionTus = {
    name = "session-tus",
    dialect = "tus",
    revision = "tus 1.0.0",
    offset_headers = function()
      return { ["tus-resumable"] = TUS_VERSION }
    end,
    append_headers = function(offset, _length, _last)
      return {
        ["tus-resumable"] = TUS_VERSION,
        ["upload-offset"] = string.format("%d", offset),
        ["content-type"] = APPEND_TYPE,
      }
    end,
    offset_of = offset_of,
    size_of = size_of,
  },
}

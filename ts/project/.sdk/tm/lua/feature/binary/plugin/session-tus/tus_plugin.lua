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


local function offset_headers()
  return { ["tus-resumable"] = TUS_VERSION }
end


local function append_headers(offset)
  return {
    ["tus-resumable"] = TUS_VERSION,
    ["upload-offset"] = string.format("%d", offset),
    ["content-type"] = APPEND_TYPE,
  }
end


local function told(said)
  local offset, unfit = offset_of(said.headers)
  local size, unsized = size_of(said.headers)
  return { offset = offset, unfit = unfit, size = size, unsized = unsized }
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
  end
  if made.phase == "offset" and made.size ~= nil then
    headers["upload-length"] = string.format("%d", made.size)
  end
  return { status = made.phase == "offset" and 200 or 204, headers = headers }
end


return {
  binarySessionTus = {
    name = "session-tus",
    dialect = "tus",
    revision = "tus 1.0.0",
    offset_headers = offset_headers,
    append_headers = append_headers,
    offset_of = offset_of,
    size_of = size_of,
    link = {
      signals = false,
      offset = function() return { method = "HEAD", headers = offset_headers() } end,
      append = function(offset) return { method = "PATCH", headers = append_headers(offset) } end,
      abandon = function() return { method = "DELETE", headers = offset_headers() } end,
      told = told,
      far = { asked = asked, answer = answer },
    },
  },
}

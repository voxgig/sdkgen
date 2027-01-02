-- ProjectName SDK binary feature: session-google plugin
--
-- Google's resumable upload: ranges put to the URL that opening one answers. Its
-- status says whether the file is there, and a header how much of it is until then.

local ascii = require("utility.ascii")
local media = require("utility.media")

local REVISION = "google resumable upload"

local PARTIAL = 308

-- Each append but the last is a multiple of this.
local GRAIN = 262144


-- How many bytes are held: none where the answer names no range. Nil and true
-- where the range is none that can be read.
local function offset_of(headers)
  local range = media.header_value(headers, "range")
  if range == "" then
    return 0, false
  end
  local digits = string.match(ascii.lower(range), "^%s*bytes=0%-(%d+)%s*$")
  local last = digits ~= nil and media.safe_digits(digits) and math.tointeger(tonumber(digits)) or nil
  if last == nil or media.MAX_SAFE <= last then
    return nil, true
  end
  return 1 + last, false
end


local function told(said)
  if said.status == PARTIAL then
    local offset, unfit = offset_of(said.headers)
    return { offset = offset, unfit = unfit, complete = false }
  end
  if said.status ~= 200 and said.status ~= 201 then
    return {}
  end
  return { offset = said.phase == "offset" and said.size or nil, complete = true }
end


local function offset(size)
  return { method = "PUT", headers = {
    ["content-length"] = "0", ["content-range"] = "bytes */" .. tostring(size or ""),
  } }
end


local function append(from, length, size)
  local range = length == 0 and "*" or string.format("%d-%d", from, from + length - 1)
  return { method = "PUT", headers = { ["content-range"] = "bytes " .. range .. "/" .. tostring(size or "") } }
end


local function asked(method, headers)
  if method == "DELETE" then
    return { phase = "abandon" }
  end
  local range = media.header_value(headers, "content-range")
  local from = string.match(range, "^bytes (%d+)")
  if from == nil and not string.find(range, "/0$") then
    return { phase = "offset" }
  end
  return { phase = "append", offset = math.tointeger(tonumber(from or "0")) }
end


local function answer(made)
  if made.phase == "abandon" then
    return { status = 499 }
  end
  if made.complete then
    return { status = 200, json = made.record }
  end
  return { status = PARTIAL,
    headers = 0 < made.offset and { range = string.format("bytes=0-%d", made.offset - 1) } or {} }
end


return {
  binarySessionGoogle = {
    name = "session-google",
    dialect = "google",
    revision = REVISION,
    link = {
      signals = true,
      grain = GRAIN,
      sized = true,
      partial = { PARTIAL },
      offset = offset,
      append = append,
      abandon = function() return { method = "DELETE", headers = { ["content-length"] = "0" } } end,
      told = told,
      far = { asked = asked, answer = answer },
    },
  },
}

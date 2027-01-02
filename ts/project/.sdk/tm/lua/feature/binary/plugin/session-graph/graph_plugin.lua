-- ProjectName SDK binary feature: session-graph plugin
--
-- Microsoft Graph's upload session: ranges put to the URL that
-- createUploadSession answers, which says in JSON what it still expects.

local vs = require("utility.struct.struct")
local media = require("utility.media")

local REVISION = "microsoft graph 1.0"

-- Each append but the last is a multiple of this, and each is under 60 MiB.
local GRAIN = 327680
local MOST = 191 * GRAIN


-- The lowest start of the ranges a session expects: its list need not name
-- each of them. Nil and true where the answer holds no list that can be read.
local function offset_of(record, size)
  local ranges = type(record) == "table" and record.nextExpectedRanges or nil
  if type(ranges) ~= "table" or not vs.islist(ranges) then
    return nil, true
  end
  local low = nil
  for _, range in ipairs(ranges) do
    local digits = type(range) == "string" and string.match(range, "^%s*(%d+)%s*%-%s*%d*%s*$") or nil
    if digits == nil or not media.safe_digits(digits) then
      return nil, true
    end
    low = math.min(low or media.MAX_SAFE, math.tointeger(tonumber(digits)))
  end
  return low or size, false
end


-- An offset read never completes an upload: the URL is gone once one is.
local function told(said)
  local status, record = said.status, said.record
  if said.phase == "append" and (status == 200 or status == 201) then
    return { complete = true }
  end
  if status < 200 or 300 <= status then
    return {}
  end
  local offset, unfit = offset_of(record, said.size)
  return { offset = offset, unfit = unfit, complete = false,
    expires = type(record) == "table" and record.expirationDateTime or nil }
end


local function append(offset, length, size)
  return { method = "PUT", headers = {
    ["content-range"] = string.format("bytes %d-%d/", offset, offset + length - 1) .. tostring(size or ""),
  } }
end


local function asked(method, headers)
  if method ~= "PUT" then
    return { phase = method == "GET" and "offset" or "abandon" }
  end
  local from = string.match(media.header_value(headers, "content-range"), "%d+")
  return { phase = "append", offset = math.tointeger(tonumber(from or "0")) }
end


local function answer(made)
  if made.phase == "abandon" then
    return { status = 204 }
  end
  local appended = made.phase == "append"
  if made.complete then
    return appended and { status = 201, json = made.record } or { status = 404 }
  end
  return { status = appended and 202 or 200, json = {
    expirationDateTime = made.expires, nextExpectedRanges = { string.format("%d-", made.offset) },
  } }
end


return {
  binarySessionGraph = {
    name = "session-graph",
    dialect = "graph",
    revision = REVISION,
    link = {
      signals = true,
      grain = GRAIN,
      most = MOST,
      empty = false,
      sized = true,
      bodied = true,
      offset = function() return { method = "GET", headers = {} } end,
      append = append,
      abandon = function() return { method = "DELETE", headers = {} } end,
      told = told,
      far = { asked = asked, answer = answer },
    },
  },
}

-- ProjectName SDK utility: media

-- The media types a point declares: `response` (the model's `rs`) for the
-- Accept header, and `body` (the model's `rb`) for the request body.

local vs = require("utility.struct.struct")
local json = require("dkjson")
local ascii = require("utility.ascii")

local M = {}

-- The data key holding a raw request body. Like `$action`, it can never be a
-- declared argument name.
M.RAW_BODY = "$body"

---@param media any
---@return boolean
function M.is_json_media(media)
  local m = ascii.lower((tostring(media or ""):match("^[^;]*")):match("^%s*(.-)%s*$"))
  return m == "application/json" or m == "text/json" or m:sub(-5) == "+json"
end

-- The values of a body's text past a byte-order mark at its start, and whether
-- it is not JSON. A blank one has no values.
---@param text string
---@return any
---@return boolean
function M.read_json(text)
  if string.sub(text, 1, 3) == "\239\187\191" then
    text = string.sub(text, 4)
  end
  if not string.find(text, "%S") then
    return nil, false
  end
  local decoded, pos, err = json.decode(text)
  if err ~= nil or string.find(text, "%S", pos) then
    return nil, true
  end
  return decoded, false
end

-- Whether a json is still to give what its text holds, by the json.
local GIVES = setmetatable({}, { __mode = "k" })

-- The json of an answer whose text its transport has read already.
---@param text string?
---@param value any
---@return fun(): any
function M.text_json(text, value)
  local unread = text ~= nil
  local function read()
    unread = false
    return value
  end
  GIVES[read] = function(body)
    return unread and body == text
  end
  return read
end

-- Whether a reading of an answer's text would give what its json is to give.
-- One who took that value may have changed it, so not once it is taken.
---@param res table
---@return boolean
function M.gives_text(res)
  local gives = GIVES[res["json"]]
  return gives ~= nil and gives(res["body"])
end

local TEXT_MEDIA = { "json", "xml", "html", "javascript", "ecmascript", "yaml", "urlencoded", "graphql" }

-- A type whose body is text: none declared, text/*, or a structured text
-- format.
---@param ctype any
---@return boolean
function M.is_text_media(ctype)
  local m = ascii.lower((string.match(tostring(ctype or ""), "^%s*([^;]*)") or ""))
  m = string.gsub(m, "%s+$", "")
  if m == "" or string.sub(m, 1, 5) == "text/" then
    return true
  end
  for _, part in ipairs(TEXT_MEDIA) do
    if string.find(m, part, 1, true) then
      return true
    end
  end
  return false
end

-- A response whose body is bytes: by the model, or by the type it declares.
---@param point table?
---@param ctype any
---@return boolean
function M.is_binary_response(point, ctype)
  return vs.getprop(vs.getprop(point, "response"), "binary") == true or not M.is_text_media(ctype)
end

-- Whether an answer has a body to read. A json.null one is no content; one left
-- out is read by the answer's json, unless its status or its length says none.
---@param res table
---@return boolean
function M.has_body(res)
  if res.body ~= nil then
    return res.body ~= json.null
  end
  return res.status ~= 204 and res.status ~= 304 and M.header_value(res.headers, "content-length") ~= "0"
end

-- A header's value, whatever the spelling of its name.
---@param headers table?
---@param name string
---@return string
function M.header_value(headers, name)
  if type(headers) ~= "table" then
    return ""
  end
  for k, v in pairs(headers) do
    if ascii.lower(tostring(k)) == name then
      return ascii.text(v)
    end
  end
  return ""
end

-- A server's event stream: text, and no record. A 204 or a 304 has no body.
---@param status integer
---@param headers table?
---@return boolean
function M.is_event_stream(status, headers)
  local ctype = ascii.lower((string.match(M.header_value(headers, "content-type"), "^%s*([^;]*)")))
  return status < 400 and status ~= 204 and status ~= 304
    and string.gsub(ctype, "%s+$", "") == "text/event-stream"
end

M.MAX_SAFE = 9007199254740991

-- Digits within 2^53 - 1, compared as text so a long one is never read as a
-- float or wrapped first.
---@param text string
---@return boolean
function M.safe_digits(text)
  if type(text) ~= "string" or string.match(text, "^%d+$") == nil then
    return false
  end
  local bare = string.match(text, "^0*(%d.*)$")
  return #bare < 16 or (#bare == 16 and bare <= "9007199254740991")
end


-- A numeric header: its integer when all digits; nil when not (undeclared);
-- with the second answer true when the digits do not fit.
---@param headers table?
---@param name string
---@return integer?
---@return boolean
function M.header_integer(headers, name)
  local text = string.match(M.header_value(headers, name), "^%s*(.-)%s*$")
  if string.match(text, "^%d+$") == nil then
    return nil, false
  end
  if not M.safe_digits(text) then
    return nil, true
  end
  return math.tointeger(tonumber(text)), false
end


-- Days from the epoch to a proleptic Gregorian date.
---@param y integer
---@param m integer
---@param d integer
---@return integer
function M.days_from_civil(y, m, d)
  if m <= 2 then
    y = y - 1
  end
  local era = y // 400
  local yoe = y - era * 400
  local doy = (153 * ((m + 9) % 12) + 2) // 5 + d - 1
  return era * 146097 + yoe * 365 + yoe // 4 - yoe // 100 + doy - 719468
end


local MONTHS = "JanFebMarAprMayJunJulAugSepOctNovDec"
local DAYS = " Mon Tue Wed Thu Fri Sat Sun "

-- RFC 9110 Retry-After: delay-seconds or an IMF-fixdate, else nil.
---@param value string
---@param now number
---@return number?
function M.retry_after_ms(value, now)
  local s = string.match(value, "^[ \t]*(.-)[ \t]*$")
  if string.match(s, "^%d+$") then
    return tonumber(s) * 1000
  end
  local wd, day, mon, year, hour, min, sec =
    string.match(s, "^(%a%a%a), (%d%d) (%a%a%a) (%d%d%d%d) (%d%d):(%d%d):(%d%d) GMT$")
  if wd == nil or not string.find(DAYS, " " .. wd .. " ", 1, true) then
    return nil
  end
  local mi = string.find(MONTHS, mon, 1, true)
  day, year, hour = math.tointeger(tonumber(day)), math.tointeger(tonumber(year)), math.tointeger(tonumber(hour))
  min, sec = math.tointeger(tonumber(min)), math.tointeger(tonumber(sec))
  if mi == nil or (mi - 1) % 3 ~= 0 or day < 1 or day > 31 or hour > 23 or min > 59 or sec > 60 then
    return nil
  end
  local at = (((M.days_from_civil(year, (mi - 1) // 3 + 1, day) * 24 + hour) * 60 + min) * 60 + sec) * 1000
  return math.max(0, at - now)
end


-- Every response type a point declares, in model order.
---@param point table?
---@return string[]
function M.declared_media(point)
  local res = vs.getprop(point, "response")
  local types = {}
  local media = vs.getprop(res, "media")
  if type(media) == "string" and media ~= "" then
    types[#types + 1] = media
  end
  local alts = vs.getprop(res, "alternatives")
  if type(alts) == "table" then
    for _, alt in ipairs(alts) do
      local m = vs.getprop(alt, "media")
      if type(m) == "string" and m ~= "" then
        types[#types + 1] = m
      end
    end
  end
  return types
end


-- The declared type a call names with ctrl.accept, in its declared spelling.
---@param point table?
---@param accept string
---@return string?
function M.chosen_media(point, accept)
  local want = ascii.lower((tostring(accept):gsub("^%s+", ""):gsub("%s+$", "")))
  for _, media in ipairs(M.declared_media(point)) do
    if want == ascii.lower(media) then
      return media
    end
  end
  return nil
end


-- The declared JSON type alone, else every declared type in the model's
-- order; nil when no success response declares a body.
---@param point table?
---@return string?
function M.accept_of(point)
  local res = vs.getprop(point, "response")
  local media = vs.getprop(res, "media")
  if type(media) ~= "string" or media == "" then
    return nil
  end
  if vs.getprop(res, "kind") == "json" then
    return media
  end
  local types = { media }
  local alts = vs.getprop(res, "alternatives")
  if type(alts) == "table" then
    for _, alt in ipairs(alts) do
      local m = vs.getprop(alt, "media")
      if type(m) == "string" and m ~= "" then
        types[#types + 1] = m
      end
    end
  end
  return table.concat(types, ", ")
end

---@param point table?
---@return boolean
function M.is_raw_request(point)
  return vs.getpath(point, "body.kind") == "raw"
end

---@param point table?
---@return boolean
function M.is_json_request(point)
  return vs.getpath(point, "body.kind") == "json"
end

-- A stream as a function that answers its next chunk, nil at the end. Nil for a
-- value that is none.
---@param body any
---@return fun(): string?|nil
function M.chunk_reader(body)
  if io.type(body) == "file" then
    return function() return body:read(65536) end
  end
  return type(body) == "function" and body or nil
end

-- A stream goes as given. On a point that declares no JSON body so do text, an
-- object that is text among it, and a body of a type JSON has no form for: the
-- transport decides. Anything else is JSON; the second answer says what cannot be.
---@param point table?
---@param body any
---@return any
---@return string?
function M.request_body(point, body)
  if M.chunk_reader(body) ~= nil then
    return body, nil
  end
  local plainmod = require("utility.plain")
  if not M.is_json_request(point) then
    local text = plainmod.body_text(body)
    if text ~= nil or plainmod.unknown_body(body) then
      return text or body, nil
    end
  end
  return plainmod.json_body(body)
end

local function has_header(headers, name)
  for key in pairs(headers) do
    if type(key) == "string" and ascii.lower(key) == name then
      return true
    end
  end
  return false
end

-- A caller's accept wins. A declared request type replaces each JSON
-- content-type, the SDK default, and leaves any other the caller set.
---@param point table?
---@param headers table
---@return table
function M.media_headers(point, headers)
  local accept = M.accept_of(point)
  if accept ~= nil and not has_header(headers, "accept") then
    headers["accept"] = accept
  end

  local body = vs.getprop(point, "body")
  local kind = vs.getprop(body, "kind")
  local media = vs.getprop(body, "media")
  if (kind == "raw" or kind == "json") and type(media) == "string" and media ~= "" then
    local drop = {}
    for key, val in pairs(headers) do
      if type(key) == "string" and ascii.lower(key) == "content-type" and M.is_json_media(val) then
        drop[#drop + 1] = key
      end
    end
    for _, key in ipairs(drop) do
      headers[key] = nil
    end
    if not has_header(headers, "content-type") then
      headers["content-type"] = media
    end
  end

  return headers
end

return M

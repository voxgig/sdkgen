-- ProjectName SDK binary feature: a request at a link's URL
--
-- What the indirect plugin's calls and its upload sessions share: when a link
-- ends, what must hold before its URL is asked, and what its answers say.
-- Refusals are raised (`error(err, 0)`).

local ascii = require("utility.ascii")
local media = require("utility.media")
local optionmod = require("utility.option")
local originmod = require("utility.origin")
local plainmod = require("utility.plain")
local xfer = require("utility.transfer")
local fetcher = require("utility.fetcher")
local response_body = require("utility.response_body")
local helpers = require("core.helpers")
local Control = require("core.control")
local ProjectNameError = require("core.error")
local Response = require("core.response")
local Result = require("core.result")
local Spec = require("core.spec")
local session = require("feature.binary.binary_session")

local M = {}

-- A number this large is a time, in milliseconds or seconds: a smaller one is
-- how long the link lasts.
local EPOCH_MS = 1e12
local EPOCH_S = 1e9
-- The last time that a date holds in every target, in milliseconds.
local TIME_MAX = 8.64e15

local MONTHS = { jan = 1, feb = 2, mar = 3, apr = 4, may = 5, jun = 6, jul = 7, aug = 8, sep = 9,
  oct = 10, nov = 11, dec = 12 }

-- What a URL does not hold as it is. Each goes percent-encoded, as a browser
-- sends most of them; a bracket stands in a host and in a query as it is.
local LOOSE = "[^!#-;=?@A-Z%[%]_a-z~]"
local BARRED = '[\0-\32\127-\255%[%]"<>%%^`{|}@\\]'

local PREFIX = "ProjectNameSDK: direct: "


local function raise(err)
  error(err, 0)
end


-- A new map of what one holds, with what another holds over it.
local function over(held, given)
  local out = {}
  for _, map in ipairs({ held or {}, given or {} }) do
    for name, value in pairs(map) do
      out[name] = value
    end
  end
  return out
end
M.over = over


-- By its own count of days: os.date answers no year that the platform has no
-- time for.
function M.iso_time(at)
  local part = at % 1000
  local secs = (at - part) // 1000
  local left, days = secs % 86400, secs // 86400 + 719468
  local era = days // 146097
  local doe = days - era * 146097
  local yoe = (doe - doe // 1460 + doe // 36524 - doe // 146096) // 365
  local doy = doe - (365 * yoe + yoe // 4 - yoe // 100)
  local from_march = (5 * doy + 2) // 153
  local month = from_march < 10 and from_march + 3 or from_march - 9
  return string.format("%04d-%02d-%02dT%02d:%02d:%02d.%03dZ",
    yoe + era * 400 + (month <= 2 and 1 or 0), month, doy - (153 * from_march + 2) // 5 + 1,
    left // 3600, left // 60 % 60, left % 60, part)
end


-- Each value as text, under its name in small letters.
function M.header_texts(given)
  local map, names = plainmod.given(given) and plainmod.name_map(given) or {}, {}
  for name, value in pairs(map) do
    names[#names + 1] = plainmod.given(value) and name or nil
  end
  table.sort(names, ascii.less)
  local out = {}
  for _, name in ipairs(names) do
    out[ascii.lower(name)] = plainmod.wire_text(map[name])
  end
  return out
end


-- A URL as it goes out, on its own or relative to a base. Nil for what is no
-- URL, so for a relative one without a base.
function M.parsed(url, base)
  if not plainmod.given(url) or type(url) == "table" then
    return nil
  end
  local text = string.gsub(string.match(ascii.text(url), "^[\0-\32]*(.-)[\0-\32]*$"), "[\t\r\n]", "")
  local scheme, rest = string.match(text, "^([A-Za-z][A-Za-z0-9+.-]*:)(.*)$")
  local at, after = string.match(rest or text, "^([/\\][/\\][^/\\?#]*)(.*)$")
  local path, query, fragment = string.match(after or rest or text, "^([^?#]*)([^#]*)(.*)$")
  local function escaped(part, class)
    return (string.gsub(part, class, function(c) return string.format("%%%02X", string.byte(c)) end))
  end
  local function sent(part)
    part = string.gsub(part, "%%(%x?%x?)", function(hex) return #hex < 2 and "%25" .. hex or nil end)
    return escaped(part, LOOSE)
  end
  at, path = string.gsub(at or "", "\\", "/"), string.gsub(path, "\\", "/")
  path, query, fragment = escaped(sent(path), "[%[%]]"), sent(query), sent(fragment)
  text = (scheme or "") .. at .. path .. query
  if scheme == nil then
    text = base ~= nil and xfer.resolve_url(base, text) or nil
  end
  if text == nil then
    return nil
  end

  local kind, place, tail = string.match(text, "^([A-Za-z][A-Za-z0-9+.-]*)://([^/?]*)(.*)$")
  local name = ascii.lower(kind or string.match(text, "^([^:/?]*):") or "")
  if name ~= "http" and name ~= "https" then
    return text .. fragment
  end
  local user = string.match(place or "", "^(.*@)") or ""
  place = string.sub(place or "", #user + 1)
  local host, port = string.match(place, "^(%[[0-9A-Fa-f:.]+%])(.*)$")
  if host == nil then
    host, port = string.match(place, "^([^:]*)(.*)$")
  end
  local digits = port == "" and "" or string.match(port, "^:(%d*)$")
  local number = digits ~= "" and tonumber(digits) or nil
  if host == "" or digits == nil or 65535 < (number or 0)
      or (string.sub(host, 1, 1) ~= "[" and string.find(host, BARRED)) then
    return nil
  end
  local usual = number == nil or number == (name == "https" and 443 or 80)
  return name .. "://" .. user .. ascii.lower(host) .. (usual and "" or ":" .. string.format("%d", number)) ..
    (string.sub(tail, 1, 1) == "/" and "" or "/") .. tail .. fragment
end


-- A clock that stands in a text after `lead`, and what follows it: the text as
-- it is where there is none.
local function clock_of(text, lead)
  local hour, min, rest = string.match(text, lead .. "(%d%d?):(%d%d)(.*)$")
  if hour == nil then
    return { 0, 0, 0, 0 }, text
  end
  local sec, after = string.match(rest, "^:(%d%d)(.*)$")
  rest = after or rest
  local part, left = string.match(rest, "^%.(%d+)(.*)$")
  return { tonumber(hour), tonumber(min), tonumber(sec or "0"),
    tonumber(string.sub((part or "") .. "000", 1, 3)) }, left or rest
end


-- A time in ISO 8601.
local function iso_parts(text)
  local year, month, day, rest = string.match(text, "^(%d%d%d%d)%-(%d%d)%-(%d%d)(.*)$")
  if year == nil then
    return nil
  end
  local clock, zone = clock_of(rest, "^[t ]")
  zone = string.match(zone, "^ ?(.*)$")
  return year, tonumber(month), day, clock, zone == "z" and "" or zone
end


-- A time as a header holds it, with the month by its name.
local function header_parts(text)
  local day, month, year, rest = string.match(text, "^(%d%d?)[ -]([a-z][a-z][a-z])[a-z]*[ -](%d%d%d%d)(.*)$")
  if day == nil then
    return nil
  end
  local clock, zone = clock_of(rest, "^ +")
  zone = string.match(zone, "^ *(.*)$")
  for _, name in ipairs({ "gmt", "utc", "ut", "z" }) do
    if string.sub(zone, 1, #name) == name then
      zone = string.match(zone, "^ *(.*)$", #name + 1)
      break
    end
  end
  return year, MONTHS[month], day, clock, zone
end


-- A time as C prints one.
local function printed_parts(text)
  local month, day, rest = string.match(text, "^([a-z][a-z][a-z])[a-z]* +(%d%d?),?( .*)$")
  local clock, after = clock_of(rest or "", "^ +")
  local year = after ~= rest and string.match(after, "^ +(%d%d%d%d)$") or nil
  return year, MONTHS[month], day, clock, ""
end


-- The minutes that an offset lies east of UTC; nil for a text that is none.
local function east_of(zone)
  if zone == "" then
    return 0
  end
  local sign, hours, minutes = string.match(zone, "^([+-])(%d%d):?(%d%d)$")
  return sign ~= nil and (sign == "-" and -1 or 1) * (60 * tonumber(hours) + tonumber(minutes)) or nil
end


local function time_of(stated)
  local text = ascii.lower(stated)
  local past_name = string.match(text, "^[a-z]+,? +(.*)$") or text
  for _, form in ipairs({ { iso_parts, text }, { header_parts, text }, { header_parts, past_name },
    { printed_parts, text }, { printed_parts, past_name } }) do
    local year, month, day, clock, zone = form[1](form[2])
    if year ~= nil then
      year, day = tonumber(year), tonumber(day)
      local hour, min, sec, part = table.unpack(clock)
      local east = east_of(zone)
      if month == nil or month < 1 or 12 < month or east == nil or 24 < hour or 59 < min or 59 < sec
          or (hour == 24 and 0 < min + sec + part) then
        return nil
      end
      local first = media.days_from_civil(year, month, 1)
      local most = media.days_from_civil(year + month // 12, month % 12 + 1, 1) - first
      if day < 1 or most < day then
        return nil
      end
      return 1000 * (86400 * (first + day - 1) + 3600 * hour + 60 * (min - east) + sec) + part
    end
  end
  return nil
end


-- When a link ends: at a time, one without an offset taken as UTC, or after
-- a number of seconds from now. Nil where the text is neither, or is a time
-- that no date holds.
function M.end_of(stated)
  local text = string.match(plainmod.wire_text(stated), "^%s*(.-)%s*$")
  local count = (string.find(text, "^%d+$") or string.find(text, "^%d+%.%d+$")) and tonumber(text) or nil
  if count ~= nil and count < EPOCH_S then
    return { at = helpers.now_ms() + math.floor(1000 * count), lasting = true }
  end
  local at = count
  if count == nil then
    at = time_of(text)
  elseif count < EPOCH_MS then
    at = 1000 * count
  end
  return at ~= nil and math.abs(at) <= TIME_MAX and { at = math.floor(at), lasting = false } or nil
end


function M.cancelled(ctx)
  if Control.cancelled(ctx.ctrl.signal) then
    raise(ctx:make_error("request_aborted", "request: aborted by the caller's signal"))
  end
end


-- What must hold before a request goes to a link's URL. `unfit` is what the
-- call itself has against the link.
function M.admit(ctx, link, method, unfit)
  xfer.register_capability(ctx, link.url)
  xfer.register_stated(ctx, link.headers)
  xfer.register_stated(ctx, link.form ~= nil and link.form.fields or nil)

  local why = xfer.link_refusal(ctx, link.from, link.url) or unfit
  if why ~= nil then
    raise(ctx:make_error("binary_link_refused", "The file transfer does not use its link: " .. why .. "."))
  end
  local allowed = optionmod.option(ctx, optionmod.DERIVED.allowmethod)
  -- A HEAD asks for less than the GET does.
  if not (optionmod.allows(allowed, method)
      or (method == "HEAD" and optionmod.allows(allowed, "GET"))) then
    local option = optionmod.OPTION["allow.method"]
    raise(ctx:make_error("spec_method_allow", 'Method "' .. method .. '" not allowed by SDK option ' ..
      option.path .. ' value: "' .. optionmod.listed(optionmod.option(ctx, option)) .. '"'))
  end
  M.cancelled(ctx)
end


-- The secrets feature places a credential at the transport, so nothing is
-- resolved for it here.
local function own(ctx, url, given)
  local utility, transfer = ctx.utility, given.transfer
  local origin, path = string.match(url, "^([^:]*://[^/?#]*)([^#]*)")
  local made = utility.make_context({ opname = "direct",
    ctrl = { headers = ctx.ctrl.headers, signal = ctx.ctrl.signal } }, ctx.client:get_root_ctx())
  made.out.direct = { path = path, headers = given.headers }
  local sent = utility.prepare_headers(made)
  helpers.drop_headers(sent, { ascii.lower(session.key_header(ctx)) })
  if transfer.direction == "read" and media.header_value(sent, "accept") == "" then
    sent.accept = transfer.media
  end
  made.spec = Spec.new({ base = origin, path = path, followed = true, method = given.method,
    headers = sent, step = "start" })
  local _, err = utility.prepare_auth(made)
  if err ~= nil then
    raise(err)
  end
  local fetchdef, failed = utility.make_fetch_def(made)
  if failed ~= nil then
    raise(failed)
  end
  local headers, names = over(fetchdef.headers), {}
  for name in pairs(given.headers) do
    names[#names + 1] = name
  end
  helpers.drop_headers(headers, names)
  transfer.names = helpers.own_names(made)
  local asked = over(fetchdef, given)
  asked.headers = over(headers, given.headers)
  return utility.fetcher(ctx, fetchdef.url, asked)
end


-- Sends the request as direct() would to one of the API's origins, and bare to
-- any other. Answers as the transport does.
function M.ask(ctx, link, given)
  if originmod.api_origin(ctx, link.url, link.fact) then
    return own(ctx, link.url, given)
  end
  return fetcher.bare_request(ctx, link.url, given)
end


-- A transport's answer, or what it failed with raised. The transport runs to
-- its end, so a call cancelled meanwhile is cancelled whatever it answered.
function M.answered(ctx, fetched, err)
  if Control.cancelled(ctx.ctrl.signal) or err ~= nil then
    xfer.cancel_body(fetched)
    M.cancelled(ctx)
    raise(err)
  end
  if fetched == nil then
    raise(ctx:make_error("request_no_response", "response: undefined"))
  end
  if type(fetched) ~= "table" then
    raise(ctx:make_error("request_invalid_response", "response: invalid type"))
  end
  return Response.new(fetched)
end


-- The call's result takes an answer without its body, which is the far end's.
function M.noted(ctx, link, response)
  xfer.register_location(ctx, link.url, { headers = response.headers })
  ctx.result.status, ctx.result.status_text = response.status, response.status_text
  ctx.response = Response.new({ status = response.status, statusText = response.status_text,
    headers = response.headers })
end


-- The error for a far end's refusal, with its status and the start of its text.
function M.failed(ctx, response, what, code)
  local err = ctx:make_error(code or "binary_link_failed",
    what .. " (" .. response_body.answer_detail(ctx, response) .. ").")
  err.status = response.status
  return err
end


function M.direct_allowed(root)
  local client = root.client
  if not client:_op_allowed("direct") then
    raise(ProjectNameError.new("direct_allow", client:_op_denied("direct").err, root))
  end
end


-- Runs a call that is no operation, so that has no hooks, and gives its
-- failure as direct() does.
function M.hookless(root, ctrl, transfer, work)
  local utility = root.utility
  local ctx = utility.make_context({ opname = "direct",
    ctrl = over(type(ctrl) == "table" and ctrl or nil, { transfer = transfer }) }, root)
  ctx.result = Result.new({})
  transfer.via = "link"
  local ok, err = pcall(work, ctx)
  if ok then
    ctx.result.ok = true
    return
  end
  if type(err) ~= "table" or err.is_sdk_error ~= true then
    err = ProjectNameError.new("", tostring(err), ctx)
  end
  if string.sub(err.msg, 1, #PREFIX) ~= PREFIX then
    err.msg = PREFIX .. err.msg
  end
  err.status = ctx.result.status
  err = utility.clean(ctx, err)
  Control.failed(ctx.ctrl, err)
  if ctx.ctrl.throw_err ~= false then
    raise(err)
  end
end


return M

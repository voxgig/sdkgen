-- ProjectName SDK binary feature test
--
-- Every binary slot this SDK has, moved through the binary feature against a
-- local listener that honours ranges and validators, serves digests and a
-- file name, and misbehaves when a case asks it to. The slots come from the
-- client's own config, so no case names an entity. The listener is a second
-- Lua process: the transport blocks this one.

local sdk = require("project-name-_sdk")
local json = require("dkjson")
local runner = require("test.runner")
local support = require("test.feature.binary.binary_support")
local ascii = require("utility.ascii")

local PROBE = support.PROBE
local CONFIG = PROBE:get_root_ctx().config
local has, say, interpreter = support.has, support.say, support.interpreter
local tmpdir, cleanup, listing, slurp, spew = support.tmpdir, support.cleanup, support.listing, support.slurp,
  support.spew

local ETAG = '"v1"'
local SIZE = 70000

local function hex(s)
  return (string.gsub(s, ".", function(c) return string.format("%02x", string.byte(c)) end))
end


local function unhex(s)
  return (string.gsub(s, "%x%x", function(h) return string.char(tonumber(h, 16)) end))
end


local function file_for(url)
  local out = {}
  for i = 0, SIZE - 1 do
    out[#out + 1] = string.char((i * 7 + #url) & 255)
  end
  return table.concat(out)
end


local CTL = tmpdir()


-- The listener, as a script of its own: it serves one connection at a time,
-- reads the case's fault and file name from a file, and records every
-- request, one hex-encoded line each.
local LISTENER = [==[
local socket = require("socket")
local CTL, SIZE, ETAG = arg[1], tonumber(arg[2]), arg[3]
local ok, digest = pcall(dofile, "project-name-_sdk/feature/binary/plugin/digest/digest_plugin.lua")
local function hex(s) return (s:gsub(".", function(c) return string.format("%02x", c:byte()) end)) end
local function file_for(url)
  local out = {}
  for i = 0, SIZE - 1 do out[#out + 1] = string.char((i * 7 + #url) & 255) end
  return table.concat(out)
end
local function sha(alg, body)
  if not ok then return alg .. "=:AAAA:" end
  local h = digest.binaryDigest.hasher(alg)
  h.update(body)
  return alg .. "=:" .. h.digest() .. ":"
end
local function escape(s)
  return (s:gsub("[^%w%-_%.!~%*'%(%)]", function(c) return string.format("%%%02X", c:byte()) end))
end
local server = assert(socket.bind("127.0.0.1", 0))
local _, port = server:getsockname()
io.write(port, "\n")
io.flush()
server:settimeout(0.2)
local stalled = {}
while true do
  local stop = io.open(CTL .. "/stop", "rb")
  if stop then stop:close() break end
  local conn = server:accept()
  if conn then
    conn:settimeout(10)
    local line = conn:receive("*l") or ""
    -- A TLS handshake gets no answer. Two of its random bytes can look like an empty line.
    if line:byte() == 22 then
      conn:receive("*a")
      conn:close()
      goto next
    end
    local headers = {}
    while true do
      local h = conn:receive("*l")
      if h == nil or h == "" then break end
      local k, v = h:match("^([^:]+):%s*(.*)$")
      if k then headers[k:lower()] = v end
    end
    local cf = io.open(CTL .. "/fault", "rb")
    local fault, name = "", "take.bin"
    if cf then local t = load(cf:read("a"))() cf:close() fault, name = t.fault, t.name end
    -- Answers, or not, and closes the connection with the request's body unread: at once,
    -- which resets it, or once it has ended its own side.
    local early = ({ refuses = "413 Too Large", takes = "200 OK", drops = "" })[fault]
    if early then
      conn:send(early == "" and early or "HTTP/1.1 " .. early ..
        '\r\nContent-Type: application/json\r\nContent-Length: 21\r\n\r\n{"error":"too large"}')
      if name ~= "at once" then
        conn:shutdown("send")
        socket.sleep(0.4)
      end
      conn:close()
      goto next
    end
    -- Answers by the first part of the path, a file of the type that the case names. What
    -- states no length has no end either: its connection stays open.
    if fault == "odd" then
      local function say(status, kind, text)
        return "HTTP/1.1 " .. status .. "\r\nconnection: close\r\ncontent-type: " .. kind .. "\r\n\r\n" .. text
      end
      local function coded(text)
        return say("403 Forbidden", "application/json\r\ncontent-encoding: gzip\r\ncontent-length: " .. #text, text)
      end
      local why = '{"why":"held"}'
      -- The same words in gzip.
      local zipped = ("1f8b08000000000002ffab562acfa854b252ca48cd4951aa05004c6622f50e000000")
        :gsub("%x%x", function(h) return string.char(tonumber(h, 16)) end)
      local kind = line:match("^%S+ /(%w+)")
      conn:send(({
        open = say("403 Forbidden", "application/json", why), coded = coded(zipped), ["false"] = coded(why),
        cut = say("403 Forbidden", "application/json\r\ncontent-length: 99", why),
        moved = say("302 Found", "application/json\r\nlocation: /file", why),
        file = say("200 OK", name .. "\r\ncontent-length: 4", "FILE"),
      })[kind])
      if kind == "cut" then conn:close() else stalled[#stalled + 1] = conn end
      goto next
    end
    -- Reads bit by bit, and says so at the first of them.
    if fault == "slowly" then
      local size, err = 0, nil
      local function say()
        local log = io.open(CTL .. "/arrivals", "ab")
        log:write(size, "\n")
        log:close()
      end
      while err == nil do
        local part, rest
        part, err, rest = conn:receive(65536)
        part = part or rest or ""
        if size == 0 and part ~= "" then say() end
        size = size + #part
        socket.sleep(0.01)
      end
      say()
      conn:close()
      goto next
    end
    local body, came = "", "whole"
    if headers["content-length"] and headers["transfer-encoding"] then
      error("a request states two lengths")
    elseif headers["content-length"] then
      local n = tonumber(headers["content-length"])
      if n > 0 then body = conn:receive(n) or "" end
      if #body < n then came = "cut" end
    elseif (headers["transfer-encoding"] or ""):lower():find("chunked") then
      while true do
        local head = conn:receive("*l")
        if head == nil then came = "cut" break end
        local size = tonumber(head:match("%x+") or "0", 16)
        if size == 0 then conn:receive("*l") break end
        body = body .. (conn:receive(size) or "")
        conn:receive("*l")
      end
    end
    local method, target = line:match("^(%S+)%s+(%S+)")
    local url = (target or ""):match("^[^?]*")
    local log = io.open(CTL .. "/arrivals", "ab")
    local hs = {}
    for k, v in pairs(headers) do hs[#hs + 1] = hex(k) .. "=" .. hex(v) end
    log:write(hex(method or ""), " ", hex(url), " ", table.concat(hs, ","), " ", hex(body), " ", came, "\n")
    log:close()
    if fault == "late" then socket.sleep(1.5) end
    local function send(status, h, content)
      local out = { "HTTP/1.1 " .. status .. " X\r\n" }
      for k, v in pairs(h) do out[#out + 1] = k .. ": " .. v .. "\r\n" end
      out[#out + 1] = "Connection: close\r\n\r\n"
      conn:send(table.concat(out) .. (content or ""))
    end
    local keep = false
    if method ~= "GET" then
      if (headers["if-match"] and headers["if-match"] ~= ETAG) or headers["if-none-match"] == "*" then
        local e = '{"error":"precondition"}'
        send(412, { ["content-type"] = "application/json", ["content-length"] = #e }, e)
      else
        local o = '{"id":"p1"}'
        send(200, { ["content-type"] = "application/json", etag = '"v2"', ["content-length"] = #o }, o)
      end
    else
      local file = file_for(url)
      local media = assert(load(io.open(CTL .. "/media", "rb"):read("a")))()[url] or "application/octet-stream"
      local h = {
        ["content-type"] = fault == "wrongtype" and "text/html" or media,
        etag = ETAG,
        ["accept-ranges"] = "bytes",
        ["content-disposition"] = name:match("^[\32-\126]*$")
          and 'attachment; filename="' .. name:gsub('(["\\])', "\\%1") .. '"'
          or "attachment; filename*=UTF-8''" .. escape(name),
      }
      if fault ~= "nodigest" and fault ~= "sha512" then
        h["repr-digest"] = sha("sha-256", fault == "corrupt" and "x" or file)
      end
      if fault == "sha512" then h["content-digest"] = sha("sha-512", file) end
      local a, b = (headers.range or ""):match("^bytes=(%d*)%-(%d*)$")
      -- A body closed early is the whole file sixteen times, its rest served
      -- by range, with no digest.
      local whole = fault == "early" and string.rep(file, 16) or file
      if fault == "early" then h["repr-digest"] = nil end
      if a and fault ~= "norange" then
        local n = #whole
        local s, e
        if a == "" then s, e = n - tonumber(b), n - 1 else s, e = tonumber(a), math.min(tonumber(b) or n - 1, n - 1) end
        if fault == "badrange" then s, e = s + 1, e + 1 end
        local part = whole:sub(s + 1, e + 1)
        h["content-range"] = "bytes " .. s .. "-" .. e .. "/" .. n
        h["content-length"] = #part
        send(206, h, part)
      elseif fault == "gzip" then
        h["content-encoding"] = "gzip"
        h["content-length"] = #file
        send(200, h, file)
      elseif fault == "chunked" then
        h["transfer-encoding"] = "chunked"
        send(200, h, string.format("%X\r\n", 1000) .. file:sub(1, 1000) .. "\r\n" ..
          string.format("%X\r\n", #file - 1000) .. file:sub(1001) .. "\r\n0\r\n\r\n")
      elseif fault == "early" then
        -- A body declared whole, cut after a part of it, the connection closed.
        h["content-length"] = #whole
        send(200, h, whole:sub(1, 200000))
      elseif fault == "stall" then
        h["content-length"] = #file
        send(200, h, file:sub(1, 1000))
        keep = true
        stalled[#stalled + 1] = conn
      else
        h["content-length"] = #file
        send(200, h, file)
      end
    end
    if not keep then conn:close() end
    ::next::
  end
end
]==]


local function set_fault(fault, name)
  -- The listener may read it for an earlier connection, so it is never half written.
  local file = CTL .. "/fault"
  spew(file .. ".new", string.format("return { fault = %q, name = %q }", fault or "", name or "take.bin"))
  if not os.rename(file .. ".new", file) then
    os.remove(file)
    assert(os.rename(file .. ".new", file))
  end
  spew(CTL .. "/arrivals", "")
end


local function arrivals()
  local out = {}
  local f = io.open(CTL .. "/arrivals", "rb")
  if f == nil then
    return out
  end
  for line in f:lines() do
    local m, u, hs, b, came = line:match("^(%x*) (%x*) ([%x=,]*) (%x*) (%a+)$")
    if m ~= nil then
      local headers = {}
      for k, v in hs:gmatch("(%x*)=(%x*)") do
        headers[unhex(k)] = unhex(v)
      end
      out[#out + 1] = { method = unhex(m), url = unhex(u), headers = headers, body = unhex(b), came = came }
    end
  end
  f:close()
  return out
end


local function sha(alg, body)
  local digest = dofile("project-name-_sdk/feature/binary/plugin/digest/digest_plugin.lua")
  local h = digest.binaryDigest.hasher(alg)
  h.update(body)
  return alg .. "=:" .. h.digest() .. ":"
end


-- What a call on a point must give: each path parameter, and each field its
-- selector requires.
local function params(point)
  local out = {}
  for _, part in ipairs(point.parts or {}) do
    local name = type(part) == "string" and part:match("^{(.+)}$") or nil
    if name ~= nil then
      out[name] = "p1"
    end
  end
  local exist = type(point.select) == "table" and point.select.exist or nil
  for _, name in ipairs(type(exist) == "table" and exist or {}) do
    out[name] = out[name] or "p1"
  end
  return out
end


-- Headers that state a transfer's length, range or condition.
local TRANSFER_HEADERS = { ["accept-encoding"] = true, ["content-length"] = true, ["if-match"] = true,
  ["if-none-match"] = true, ["if-range"] = true, range = true }

-- Headers that the client, a transfer, or a feature that is on, sends by itself.
local SET_HEADERS = {}
for name in string.gmatch("accept content-digest content-type cookie idempotency-key repr-digest traceparent " ..
  "user-agent x-client-id x-request-id x-span-id x-trace-id", "[^ ]+") do
  SET_HEADERS[name] = true
end
for name in pairs(TRANSFER_HEADERS) do SET_HEADERS[name] = true end
for name in pairs(type(CONFIG.options) == "table" and CONFIG.options.headers or {}) do
  SET_HEADERS[ascii.lower(name)] = true
end


local function declared(point, ...)
  local args = type(point) == "table" and type(point.args) == "table" and point.args or {}
  local out = {}
  for _, kind in ipairs({ ... }) do
    for _, arg in ipairs(type(args[kind]) == "table" and args[kind] or {}) do out[#out + 1] = arg end
  end
  return out
end


local function selects(point, name)
  local exist = type(point) == "table" and type(point.select) == "table" and point.select.exist or nil
  for _, one in ipairs(type(exist) == "table" and exist or {}) do
    if one == name then return true end
  end
  return false
end


-- What a slot's entity holds: what the endpoint requires, less each transfer header, and
-- less any other header sent by itself where the endpoint is its operation's only one.
local function held(slot)
  local out = params(slot.point)
  local sent = #CONFIG.entity[slot.entity].op[slot.op].points == 1 and SET_HEADERS or TRANSFER_HEADERS
  for _, arg in ipairs(declared(slot.point, "header")) do
    if sent[ascii.lower(arg.orig or arg.name)] then out[arg.name] = nil end
  end
  return out
end


local function action_of(point)
  return type(point.select) == "table" and point.select["$action"] or nil
end


local function url_of(point)
  local parts = {}
  for _, p in ipairs(point.parts or {}) do
    parts[#parts + 1] = p:match("^{") and "p1" or p
  end
  return "/" .. table.concat(parts, "/")
end


local function sorted(tbl)
  local keys = {}
  for k in pairs(tbl) do keys[#keys + 1] = k end
  table.sort(keys, ascii.less)
  return keys
end


-- An upload session entity, by the driver the generator emits on it. An upload in
-- parts has a suite of its own.
local function is_session(accessor)
  local ent = accessor ~= nil and PROBE[accessor](PROBE) or {}
  return type(ent._binary_session) == "function" and
    (CONFIG.entity[ent:get_name()].session or {}).dialect ~= "parts"
end


-- An entity's slots, as the generator defines them: a raw binary load is a
-- read; a raw binary update, patch or create a write, an unnamed one only
-- beside an unnamed read (else it is a session's append or a plain body).
-- Answers each slot name's reading and writing operation.
local function entity_slots(ops)
  local function raw(side)
    return type(side) == "table" and side.kind == "raw" and side.binary == true
  end
  local out = {}
  for _, point in ipairs((ops.load or {}).points or {}) do
    if raw(point.response) then
      local name = action_of(point) or ""
      out[name] = out[name] or {}
      out[name].read = "load"
    end
  end
  for _, opname in ipairs({ "update", "patch", "create" }) do
    for _, point in ipairs((ops[opname] or {}).points or {}) do
      local name = action_of(point) or ""
      if raw(point.body) and (name ~= "" or out[""] ~= nil) then
        out[name] = out[name] or {}
        out[name].write = out[name].write or opname
      end
    end
  end
  return out
end


-- Whether a call reaches a slot's endpoint without a transfer header, for which the
-- suite has no value: else it is left out, by name. A call reaches its operation's only
-- endpoint, and the only one without an action, whatever it lacks.
local function reached(slot)
  local rivals = 0
  for _, one in ipairs(CONFIG.entity[slot.entity].op[slot.op].points) do
    if slot.slot ~= "" or action_of(one) == nil then rivals = rivals + 1 end
  end
  for _, arg in ipairs(declared(slot.point, "header")) do
    local wire = arg.orig or arg.name
    if rivals > 1 and selects(slot.point, arg.name)
      and TRANSFER_HEADERS[ascii.lower(wire)] then
      say("binary: " .. slot.entity .. "." .. slot.op .. (slot.slot == "" and "" or ":" .. slot.slot) ..
        " left out, its endpoint requires " .. wire)
      return false
    end
  end
  return true
end


-- Each slot's points, and every multipart point with a binary field.
local function slots()
  local acc = runner.accessors(PROBE)
  local out = { read = {}, write = {}, multipart = {} }
  for _, ename in ipairs(sorted(CONFIG.entity)) do
    local accessor = acc[ename]
    local ops = accessor ~= nil and (CONFIG.entity[ename].op or {}) or {}
    local defs = entity_slots(ops)
    for _, opname in ipairs(sorted(ops)) do
      for _, point in ipairs(ops[opname].points or {}) do
        local slot = action_of(point) or ""
        local one = { entity = ename, accessor = accessor, slot = slot, op = opname, point = point }
        local rs, rb = point.response, point.body
        if opname == "load" and type(rs) == "table" and rs.kind == "raw" and rs.binary == true then
          out.read[#out.read + 1] = one
        end
        if opname == (defs[slot] or {}).write and type(rb) == "table" and rb.kind == "raw"
          and rb.binary == true then
          out.write[#out.write + 1] = one
        end
        local writes = opname == "update" or opname == "patch" or opname == "create"
        if writes and type(rb) == "table" and rb.kind == "multipart" then
          for _, f in ipairs(rb.fields or {}) do
            if f.binary == true then
              out.multipart[#out.multipart + 1] = one
              break
            end
          end
        end
      end
    end
  end
  for _, way in ipairs({ "read", "write", "multipart" }) do
    local found = out[way]
    out[way] = {}
    for _, slot in ipairs(found) do
      if reached(slot) then table.insert(out[way], slot) end
    end
  end
  return out
end


local FOUND = slots()

-- An SDK built with every feature need not declare a binary slot; the binary
-- lane requires the counted lines, so a skip there still fails it. Without a
-- slot, an upload session is still driven.
local NO_SLOT = 0 == #FOUND.read + #FOUND.write + #FOUND.multipart
local NOTHING = NO_SLOT
for _, accessor in pairs(runner.accessors(PROBE)) do
  NOTHING = NOTHING and not is_session(accessor)
end
if NOTHING then
  say("binary: skipped, this SDK declares no binary slot")
  for _, block in ipairs({ "", "store ", "arguments ", "resume ", "session ", "hardening ", "transport " }) do
    say("binary: " .. block .. "ran 0 case(s), 0 failed")
  end
end
local ANY = NO_SLOT and "this SDK declares no binary slot, only upload sessions" or nil
local READ = 0 == #FOUND.read and "this SDK declares no binary slot to read" or nil


-- A block left out says why, with its counted line at zero.
local function lacking(block, why)
  if why ~= nil and not NOTHING then
    say("binary: " .. block .. "skipped, " .. why)
    say("binary: " .. block .. "ran 0 case(s), 0 failed")
  end
  return why ~= nil
end


-- The listener finds a file by its route, to which a project may add a prefix.
local function client(base, opts, sdkopts, feature)
  local options = { base = base, auth = { active = false }, path = { prefix = "", suffix = "" } }
  for k, v in pairs(sdkopts or {}) do
    options[k] = v
  end
  local fopts = { active = true }
  for k, v in pairs(opts or {}) do
    fopts[k] = v
  end
  options.feature = { binary = fopts }
  for k, v in pairs(feature or {}) do
    options.feature[k] = v
  end
  return sdk.new(runner.at_path(options))
end


local function handle(c, slot)
  local ent = c[slot.accessor](c)
  ent:data_set(held(slot))
  ent:match_set(held(slot))
  return ent, slot.slot == "" and ent:binary() or ent:binary(slot.slot)
end


-- The first slot that takes a file of any size at its own endpoint, by no link.
local function takes_any()
  for _, slot in ipairs(FOUND.write) do
    local _, h = handle(client("http://127.0.0.1:9"), slot)
    if h:_link_of("write") == nil then return slot end
  end
end


-- What a call refused with: its second answer, or what it raised.
local function refused(fn)
  local ok, out, err = pcall(fn)
  if not ok then
    return out
  end
  assert(err ~= nil, "expected a refusal")
  return err
end


local function code_of(err)
  return type(err) == "table" and err.code or tostring(err)
end


local function msg_of(err)
  return type(err) == "table" and tostring(err.msg) or tostring(err)
end


-- A transport that answers with the listener's headers and fewer bytes than
-- they declare, as a reader: the response `stream` of the transport contract.
local function short_fetch()
  return function(url, def)
    local http = require("socket.http")
    local ltn12 = require("ltn12")
    local got = {}
    local headers = {}
    for k, v in pairs(def.headers or {}) do
      if type(v) ~= "table" then
        headers[k] = tostring(v)
      end
    end
    local _, code, rheaders = http.request({ url = url, method = def.method or "GET",
      headers = headers, sink = ltn12.sink.table(got), redirect = false })
    local all = table.concat(got)
    local once = all:sub(1, #all - 1)
    local h = {}
    for k, v in pairs(rheaders or {}) do
      h[ascii.lower(k)] = v
    end
    return { status = code, statusText = "OK", headers = h, json = function() return nil end,
      stream = function() local c = once once = nil return c end }, nil
  end
end


local function text_of(err, ...)
  local parts = { tostring(type(err) == "table" and err.msg or err) }
  if type(err) == "table" and type(err.to_json) == "function" then
    parts[#parts + 1] = err:to_json()
  end
  for _, extra in ipairs({ ... }) do
    parts[#parts + 1] = json.encode(extra, { exception = function() return "null" end })
  end
  return table.concat(parts, "\n")
end


local function read_cases(slot)
  local label = slot.entity .. "." .. slot.op .. (slot.slot == "" and "" or ":" .. slot.slot)
  local url = url_of(slot.point)
  local out = {}
  local function add(name, run)
    out[#out + 1] = { name = label .. ": " .. name, run = run }
  end

  -- The feature's bookkeeping knows a transfer by identity without keeping it:
  -- its tables hold weak keys, so a collection frees what nothing else holds.
  add("the feature keeps no transfer record, and info only while the entity lives", function(base)
    local held = setmetatable({}, { __mode = "v" })
    local live = client(base)
    local ent, h = handle(live, slot)
    assert.are.equal(SIZE, #assert(h:bytes()))
    local feature = live._binary
    local mine = 0
    for _ in pairs(feature._mine) do mine = mine + 1 end
    held[1] = h:info()
    assert.is_truthy(held[1], "info answers while the entity lives")
    collectgarbage()
    collectgarbage()
    local after = 0
    for _ in pairs(feature._mine) do after = after + 1 end
    assert.are.equal(0, after, "no transfer record outlives its call (" .. mine .. " before)")
    ent, h = nil, nil
    collectgarbage()
    collectgarbage()
    assert.is_nil(held[1], "info is freed with the entity")
  end)

  add("bytes() reads the whole file, verified", function(base)
    local _, h = handle(client(base), slot)
    local got = assert(h:bytes())
    assert.are.equal(file_for(url), got)
    local info = h:info()
    assert.are.equal(SIZE, info.size)
    assert.are.equal(ETAG, info.etag)
    assert.are.equal("take.bin", info.name)
    assert.are.equal(has("digest"), info.digest.verified)
    assert.are.equal("identity", arrivals()[1].headers["accept-encoding"])
  end)

  add("bytes() reads a range { start, length }", function(base)
    local _, h = handle(client(base), slot)
    assert.are.equal(file_for(url):sub(11, 15), h:bytes({ range = { start = 10, length = 5 } }))
    assert.are.equal("bytes=10-14", arrivals()[1].headers.range)
    assert.are.same({ start = 10, ["end"] = 14, total = SIZE }, h:info().range)
  end)

  add("bytes() reads a range { last }", function(base)
    local _, h = handle(client(base), slot)
    assert.are.equal(file_for(url):sub(SIZE - 3), h:bytes({ range = { last = 4 } }))
  end)

  add("a range the server ignores is refused, unless taken whole", function(base)
    set_fault("norange")
    local _, h = handle(client(base), slot)
    assert.are.equal("binary_range_ignored",
      code_of(refused(function() return h:bytes({ range = { start = 0, length = 4 } }) end)))
    assert.are.equal(SIZE, #h:bytes({ range = { start = 0, length = 4 }, acceptWhole = true }))
  end)

  add("a 206 for another range is refused", function(base)
    set_fault("badrange")
    local _, h = handle(client(base), slot)
    assert.are.equal("binary_truncated",
      code_of(refused(function() return h:bytes({ range = { start = 0, length = 4 } }) end)))
  end)

  add("an invalid range is refused before any request", function(base)
    local _, h = handle(client(base), slot)
    assert.are.equal("binary_range_invalid",
      code_of(refused(function() return h:bytes({ range = { start = -1, length = 4 } }) end)))
    assert.are.equal(0, #arrivals())
  end)

  add("an undeclared media type is refused", function(base)
    set_fault("wrongtype")
    local _, h = handle(client(base), slot)
    assert.are.equal("binary_type_unexpected", code_of(refused(function() return h:bytes() end)))
  end)

  add("a compressed answer is refused", function(base)
    set_fault("gzip")
    local _, h = handle(client(base), slot)
    assert.are.equal("binary_type_unexpected", code_of(refused(function() return h:bytes() end)))
  end)

  add("fewer bytes than declared is a failed transfer", function(base)
    local _, h = handle(client(base, {}, { system = { fetch = short_fetch() } }), slot)
    assert.are.equal("binary_truncated", code_of(refused(function() return h:bytes() end)))
  end)

  add("past limit.buffer is refused in memory", function(base)
    local _, h = handle(client(base, {}, { limit = { buffer = 100 } }), slot)
    assert.are.equal("binary_too_large", code_of(refused(function() return h:bytes() end)))
  end)

  add("past limit.buffer with no declared length is refused as it arrives", function(base)
    set_fault("chunked")
    local _, h = handle(client(base, {}, { limit = { buffer = 100 } }), slot)
    assert.are.equal("binary_too_large", code_of(refused(function() return h:bytes() end)))
  end)

  add("a digest that does not match fails closed", function(base)
    set_fault("corrupt")
    local _, h = handle(client(base), slot)
    if has("digest") then
      assert.are.equal("binary_digest_mismatch", code_of(refused(function() return h:bytes() end)))
    else
      assert(h:bytes())
      assert.are.equal(false, h:info().digest.verified)
    end
  end)

  add("a SHA-512 Content-Digest is verified", function(base)
    set_fault("sha512")
    local _, h = handle(client(base), slot)
    assert(h:bytes())
    assert.are.same({ algorithm = "sha-512", verified = has("digest") }, h:info().digest)
  end)

  add("digest.required refuses a file with no digest", function(base)
    set_fault("nodigest")
    local _, h = handle(client(base, { digest = { required = true } }), slot)
    assert.are.equal("binary_digest_required", code_of(refused(function() return h:bytes() end)))
  end)

  add("read: false refuses before any request", function(base)
    local _, h = handle(client(base, { read = false }), slot)
    assert.are.equal("binary_denied", code_of(refused(function() return h:bytes() end)))
    if has("fs") then
      local dir = tmpdir()
      spew(dir .. "/kept.bin", "mine")
      assert.are.equal("binary_denied",
        code_of(refused(function() return h:save(dir .. "/kept.bin") end)))
    end
    assert.are.equal(0, #arrivals())
  end)

  add("progress reports the count, and once at the end", function(base)
    local seen = {}
    local _, h = handle(client(base), slot)
    assert(h:bytes(nil, { progress = function(p) seen[#seen + 1] = p end }))
    assert.is_true(0 < #seen)
    assert.are.same({ slot = slot.slot, direction = "read", count = SIZE, total = SIZE,
      attempt = 1, restarted = false }, seen[#seen])
  end)

  add("a progress callback that errors changes nothing in a read", function(base)
    local _, h = handle(client(base), slot)
    local calls = 0
    assert.are.equal(file_for(url), assert(h:bytes(nil, { progress = function()
      calls = calls + 1
      error("caller bug")
    end })))
    assert.is_true(0 < calls)
    assert.are.equal(1, #arrivals())
  end)

  if has("stream") then
    add("stream() yields the file a chunk at a time", function(base)
      local _, h = handle(client(base), slot)
      local reader = assert(h:stream())
      local chunks = {}
      while true do
        local chunk = reader:read()
        if chunk == nil then break end
        chunks[#chunks + 1] = chunk
      end
      assert.are.equal(file_for(url), table.concat(chunks))
      assert.are.equal(SIZE, reader:info().size)
    end)

    add("stream() fails on its last read when bytes are missing", function(base)
      local _, h = handle(client(base, {}, { system = { fetch = short_fetch() } }), slot)
      local reader = assert(h:stream())
      local ok, err = pcall(function() while reader:read() ~= nil do end end)
      assert.is_false(ok)
      assert.are.equal("binary_truncated", code_of(err))
    end)

    add("pipe() writes into a function and a file handle", function(base)
      local ent, h = handle(client(base), slot)
      local got = {}
      assert.are.equal(ent, h:pipe(function(chunk) got[#got + 1] = chunk end))
      assert.are.equal(file_for(url), table.concat(got))
      local f = io.tmpfile()
      assert(h:pipe(f))
      f:seek("set", 0)
      assert.are.equal(file_for(url), f:read("a"))
      f:close()
    end)
  else
    add("stream() and pipe() name the stream plugin", function(base)
      local _, h = handle(client(base), slot)
      for _, err in ipairs({ refused(function() return h:stream() end),
        refused(function() return h:pipe(function() end) end) }) do
        assert.are.equal("binary_feature_inactive", code_of(err))
        assert.is_truthy(msg_of(err):find("stream plugin", 1, true))
      end
    end)
  end

  if has("fs") then
    add("save() writes the file whole, and never over one", function(base)
      local dir = tmpdir()
      local file = dir .. "/out.bin"
      local ent, h = handle(client(base), slot)
      assert.are.equal(ent, h:save(file))
      assert.are.equal(file_for(url), slurp(file))
      spew(file, "mine")
      set_fault()
      assert.are.equal("binary_exists", code_of(refused(function() return h:save(file) end)))
      assert.are.equal("mine", slurp(file))
      assert.are.equal(0, #arrivals())
      assert(h:save(file, { overwrite = true }))
      assert.are.equal(file_for(url), slurp(file))
      for _, name in ipairs(listing(dir)) do
        assert.is_falsy(name:find("%.part$"))
      end
    end)

    -- Lua cannot tell a link from its target before the request; replacing
    -- the destination by rename still never writes through the link.
    add("save() never writes through a link", function(base)
      local dir = tmpdir()
      spew(dir .. "/aim.txt", "kept")
      if not os.execute("ln -s '" .. dir .. "/aim.txt' '" .. dir .. "/link.bin' 2>/dev/null") then
        return
      end
      local _, h = handle(client(base), slot)
      local _, err = h:save(dir .. "/link.bin", { overwrite = true })
      assert.is_true(err == nil or code_of(err) == "binary_path_refused")
      assert.are.equal("kept", slurp(dir .. "/aim.txt"))
    end)

    add("a failed save leaves no partial file", function(base)
      local dir = tmpdir()
      local _, h = handle(client(base, {}, { system = { fetch = short_fetch() } }), slot)
      assert.are.equal("binary_truncated", code_of(refused(function() return h:save(dir .. "/x.bin") end)))
      assert.are.same({}, listing(dir))
    end)

    add("an undeclared length past size.max fails, and leaves no partial file", function(base)
      set_fault("chunked")
      local dir = tmpdir()
      local _, h = handle(client(base, { size = { max = 100 } }), slot)
      assert.are.equal("binary_too_large", code_of(refused(function() return h:save(dir .. "/x.bin") end)))
      assert.are.same({}, listing(dir))
    end)

    add("a cancelled save leaves no partial file", function(base)
      set_fault("stall")
      local dir = tmpdir()
      local cancelled = false
      local _, h = handle(client(base), slot)
      local err = refused(function()
        return h:save(dir .. "/x.bin", nil, {
          signal = function() return cancelled end,
          progress = function() cancelled = true end,
        })
      end)
      assert.are.equal("request_aborted", code_of(err))
      assert.are.same({}, listing(dir))
    end)

    for _, pair in ipairs({ { "../../etc/passwd", "passwd" }, { "/abs/x.wav", "x.wav" },
      { "C:\\dir\\y.wav", "y.wav" }, { "CON.wav", "_CON.wav" }, { "a\1b\r\n.wav", "ab.wav" },
      { "..", false } }) do
      local given, expected = pair[1], pair[2]
      add("saveInto() makes the name " .. string.format("%q", given) .. " safe", function(base)
        set_fault(nil, given)
        local dir = tmpdir()
        local _, h = handle(client(base), slot)
        if expected == false then
          assert.are.equal("binary_path_refused", code_of(refused(function() return h:saveInto(dir) end)))
          assert(h:saveInto(dir, { name = "mine.bin" }))
          assert.are.same({ "mine.bin" }, listing(dir))
        else
          assert(h:saveInto(dir))
          assert.are.same({ expected }, listing(dir))
          assert.are.equal(file_for(url), slurp(dir .. "/" .. expected))
        end
      end)
    end
  else
    add("save() and saveInto() name the fs plugin", function(base)
      local _, h = handle(client(base), slot)
      for _, err in ipairs({ refused(function() return h:save("x") end),
        refused(function() return h:saveInto(".") end) }) do
        assert.are.equal("binary_feature_inactive", code_of(err))
        assert.is_truthy(msg_of(err):find("fs plugin", 1, true))
      end
    end)
  end

  return out
end


local function write_cases(slot)
  local label = slot.entity .. "." .. slot.op .. (slot.slot == "" and "" or ":" .. slot.slot)
  local content = "RIFF\0\255" .. label .. "\r\n--"
  local out = {}
  local function add(name, run)
    out[#out + 1] = { name = label .. ": " .. name, run = run }
  end

  add("put() sends bytes and resolves to the entity", function(base)
    local c = client(base)
    local ent, h = handle(c, slot)
    assert.are.equal(ent, h:put(c.binary.bytes(content)))
    assert.are.equal(content, arrivals()[1].body)
    assert.are.equal('"v2"', h:info().etag)
  end)

  add("a string is content, never a path", function(base)
    local _, h = handle(client(base), slot)
    assert(h:put("/etc/passwd"))
    assert.are.equal("/etc/passwd", arrivals()[1].body)
  end)

  add("put() is conditional", function(base)
    local c = client(base)
    local _, h = handle(c, slot)
    assert.are.equal(412, refused(function() return h:put(c.binary.bytes(content), { ifMatch = '"other"' }) end).status)
    assert(h:put(c.binary.bytes(content), { ifMatch = ETAG }))
    assert.are.equal(ETAG, arrivals()[2].headers["if-match"])
    assert.are.equal(412, refused(function() return h:put(c.binary.bytes(content), { ifNoneMatch = "*" }) end).status)
  end)

  add("write: false refuses before any request, by handle and by operation", function(base)
    local c = client(base, { write = false })
    local ent, h = handle(c, slot)
    assert.are.equal("binary_denied", code_of(refused(function() return h:put(c.binary.bytes(content)) end)))
    local data = params(slot.point)
    if slot.slot ~= "" then
      data["$action"] = slot.slot
    end
    data["$body"] = c.binary.bytes(content)
    assert.are.equal("binary_denied", code_of(refused(function() return ent[slot.op](ent, data) end)))
    assert.are.equal(0, #arrivals())
  end)

  -- The server waits before it closes, so this runs on one slot. Elsewhere than on Linux the
  -- reset that follows can take its answer with it before it is read (RFC 9112, 9.6).
  if slot == takes_any() then
    add("an upload answered before it was read whole ends with that answer", function(base)
      local c = client(base, { idle = 20000, connect = 20000 })
      local large = string.rep("x", 16 << 20)
      local function pieces()
        local left = 16
        return function()
          left = left - 1
          return 0 <= left and string.sub(large, 1, 1 << 20) or nil
        end
      end
      local sources = { function() return c.binary.bytes(large) end }
      if has("stream") then
        sources[2] = function() return c.binary.stream(pieces(), { size = #large }) end
        sources[3] = function() return c.binary.stream(pieces()) end
      end
      local function put(fault, source, how)
        set_fault(fault, how)
        local _, h = handle(c, slot)
        local began = require("socket").gettime()
        local out, err = h:put(source())
        assert.is_true(require("socket").gettime() - began < 10, tostring(err))
        return out, err
      end
      local linux = io.open("/proc/version", "rb") ~= nil
      for at = 0, 2 * #sources - 1 do
        local source, how = sources[at // 2 + 1], at % 2 == 0 and "at once" or "ended"
        local out, err = put("refuses", source, how)
        if linux or err.status ~= -1 then
          assert.are.same({ "request_status", 413 }, { code_of(err), err.status }, at .. ": " .. msg_of(err))
        end
        out, err = put("takes", source, how)
        assert.is_true(out ~= nil or not linux and err.status == -1, at .. ": " .. tostring(err))
        out, err = put("drops", source, how)
        assert.are.same({ nil, -1 }, { out, err.status }, at .. ": " .. tostring(err))
      end
    end)
  end

  if has("digest") then
    add("put() sends a digest of the content", function(base)
      local c = client(base)
      local _, h = handle(c, slot)
      assert(h:put(c.binary.bytes(content), { digest = "sha-256" }))
      assert.are.equal(sha("sha-256", content), arrivals()[1].headers["repr-digest"])
    end)

    add("SHA-256 and SHA-512 match the published vectors", function()
      local digest = dofile("project-name-_sdk/feature/binary/plugin/digest/digest_plugin.lua")
      local vectors = {
        { "sha-256", "", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855" },
        { "sha-256", "abc", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad" },
        { "sha-256", "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq",
          "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1" },
        { "sha-256", string.rep("a", 1000000),
          "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0" },
        { "sha-512", "", "cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce" ..
          "47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e" },
        { "sha-512", "abc", "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a" ..
          "2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f" },
        { "sha-512", "abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmno" ..
          "ijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu",
          "8e959b75dae313da8cf4f72814fc143f8f7779c6eb9f7fa17299aeadb6889018" ..
          "501d289e4900f7e4331b99dec4b5433ac7d329eeb6dd26545e96e55b874be909" },
        { "sha-512", string.rep("a", 1000000),
          "e718483d0ce769644e2e42c7bc15b4638e1f98b13b2044285632a803afa973eb" ..
          "de0ff244877ea60a4cb0432ce577c31beb009c5c2c49aa2e4eadb217ad8cc09b" },
      }
      for _, v in ipairs(vectors) do
        assert.are.equal(v[3], digest.hex(v[1], v[2]))
      end
    end)
  end

  if has("fs") then
    add("put() streams a file named in code", function(base)
      local dir = tmpdir()
      spew(dir .. "/up.bin", content)
      local c = client(base)
      local _, h = handle(c, slot)
      local seen = {}
      assert(h:put(c.binary.path(dir .. "/up.bin"), nil, { progress = function(p) seen[#seen + 1] = p end }))
      assert.are.equal(content, arrivals()[1].body)
      assert.are.equal(tostring(#content), arrivals()[1].headers["content-length"])
      assert.are.equal(#content, seen[#seen].count)
    end)

    add("a progress callback that errors changes nothing in a put()", function(base)
      local dir = tmpdir()
      spew(dir .. "/up.bin", content)
      local c = client(base)
      local ent, h = handle(c, slot)
      local calls = 0
      assert.are.equal(ent, assert(h:put(c.binary.path(dir .. "/up.bin"), nil, { progress = function()
        calls = calls + 1
        error("caller bug")
      end })))
      assert.is_true(0 < calls)
      assert.are.equal(1, #arrivals())
      assert.are.equal(content, arrivals()[1].body)
    end)

    add("a file that holds no bytes arrives with a length of zero", function(base)
      local dir = tmpdir()
      spew(dir .. "/empty.bin", "")
      local c = client(base)
      local _, h = handle(c, slot)
      assert(h:put(c.binary.path(dir .. "/empty.bin")))
      local sent = arrivals()[1]
      assert.are.same({ "", "0" }, { sent.body, sent.headers["content-length"] })
    end)

    add("a failed upload of a file carries neither its bytes nor its path", function(base)
      local dir = tmpdir()
      spew(dir .. "/secret-name.bin", content)
      local c = client(base)
      local _, h = handle(c, slot)
      local err = refused(function()
        return h:put(c.binary.path(dir .. "/secret-name.bin"), { ifMatch = '"other"' })
      end)
      local text = json.encode(err, { exception = function() return "null" end }) .. msg_of(err)
      assert.is_falsy(text:find(label, 1, true))
      assert.is_falsy(text:find("secret-name", 1, true))
    end)
  else
    add("client.binary.path() names the fs plugin", function(base)
      local err = refused(function() return client(base).binary.path("x") end)
      assert.are.equal("binary_feature_inactive", code_of(err))
      assert.is_truthy(msg_of(err):find("fs plugin", 1, true))
    end)
  end

  -- The transport sees the transfer it carries, and a reopen only where the
  -- source can be read again.
  local function recording(seen)
    return { system = { fetch = function(_, def)
      seen[#seen + 1] = def
      if type(def.body) == "function" then
        repeat until def.body() == nil
      end
      return { status = 200, statusText = "OK", headers = { ["content-type"] = "application/json" },
        json = function() return {} end, body = "{}" }, nil
    end } }
  end

  if has("stream") then
    add("a stream is sent as a write transfer, with no reopen", function(base)
      local seen = {}
      local c = client(base, {}, recording(seen))
      local _, h = handle(c, slot)
      local pieces = { content }
      assert(h:put(c.binary.stream(function() return table.remove(pieces) end)))
      assert.are.equal("write", seen[1].transfer.direction)
      assert.are.equal(slot.slot, seen[1].transfer.slot)
      assert.is_nil(seen[1].reopen)
    end)

    add("a stream that holds no bytes arrives with a length of zero", function(base)
      local c = client(base)
      local _, h = handle(c, slot)
      assert(h:put(c.binary.stream(function() return nil end, { size = 0 })))
      local sent = arrivals()[1]
      assert.are.same({ "", "0" }, { sent.body, sent.headers["content-length"] })
    end)

    for _, why in ipairs({ "the source broke mid-send", "closed" }) do
      add("a source that fails mid-send under its transfer limits reports its own error at once: " .. why,
      function(base)
        local c = client(base, { idle = 5000, connect = 5000 })
        local _, h = handle(c, slot)
        local sent, began = 0, require("socket").gettime()
        local src = c.binary.stream(function()
          sent = sent + 1
          if sent > 1 then error(why, 0) end
          return string.rep("x", 65536)
        end)
        local err = refused(function() return h:put(src) end)
        assert.is_true(require("socket").gettime() - began < 4, msg_of(err))
        assert.are.equal("binary_source_refused", code_of(err), msg_of(err))
        assert.is_nil(text_of(err):find(why, 1, true), msg_of(err))
        -- The listener records the broken request once it sees the connection
        -- end, which must not land in the next case.
        for _ = 1, 100 do
          if 0 < #arrivals() then break end
          require("socket").sleep(0.02)
        end
        assert.are.equal("cut", (arrivals()[1] or {}).came)
      end)
    end

    add("a stream source moves past limit.buffer", function(base)
      local c = client(base, {}, { limit = { buffer = 1024 } })
      local _, h = handle(c, slot)
      local n = 0
      assert(h:put(c.binary.stream(function()
        n = n + 1
        return n <= 64 and string.rep("y", 512) or nil
      end)))
      assert.are.equal(32768, #arrivals()[1].body)
    end)
  end

  if has("fs") then
    add("a file is sent with a reopen that reads it again", function(base)
      local dir = tmpdir()
      spew(dir .. "/again.bin", content)
      local seen = {}
      local c = client(base, {}, recording(seen))
      local _, h = handle(c, slot)
      assert(h:put(c.binary.path(dir .. "/again.bin")))
      assert.are.equal("function", type(seen[1].reopen))
      local again, read = seen[1].reopen(), {}
      while true do
        local chunk = again()
        if chunk == nil then break end
        read[#read + 1] = chunk
      end
      assert.are.equal(content, table.concat(read))
    end)
  end

  if has("stream") then
    add("put() streams a source once, and refuses it spent", function(base)
      local c = client(base)
      local _, h = handle(c, slot)
      local pieces = { content:sub(1, 3), content:sub(4) }
      local src = c.binary.stream(function() return table.remove(pieces, 1) end)
      assert(h:put(src))
      assert.are.equal(content, arrivals()[1].body)
      assert.are.equal("binary_source_spent", code_of(refused(function() return h:put(src) end)))
    end)
  else
    add("client.binary.stream() names the stream plugin", function(base)
      local err = refused(function() return client(base).binary.stream(function() return nil end) end)
      assert.are.equal("binary_feature_inactive", code_of(err))
      assert.is_truthy(msg_of(err):find("stream plugin", 1, true))
    end)
  end

  return out
end


local function multipart_cases(slot)
  local action = action_of(slot.point)
  local label = slot.entity .. "." .. slot.op .. (action == nil and "" or ":" .. action)
  local field
  for _, f in ipairs(slot.point.body.fields) do
    if f.binary == true then
      field = f
      break
    end
  end
  local content = "part\0\255" .. label
  return { {
    name = label .. ": a multipart body carries its file part",
    run = function(base)
      local c = client(base)
      local src
      if has("fs") then
        local dir = tmpdir()
        spew(dir .. "/part.bin", content)
        src = c.binary.path(dir .. "/part.bin", { type = "application/octet-stream" })
      elseif has("stream") then
        local once = content
        src = c.binary.stream(function() local x = once once = nil return x end, { name = "part.bin" })
      else
        src = c.binary.bytes(content, { name = "part.bin" })
      end
      local data = params(slot.point)
      if action ~= nil then
        data["$action"] = action
      end
      data[field.name] = src
      local ent = c[slot.accessor](c)
      local _, err = ent[slot.op](ent, data)
      assert.is_nil(err)
      local body = arrivals()[1].body
      assert.is_truthy(body:find('filename="part.bin"', 1, true))
      assert.is_truthy(body:find(content, 1, true))
    end,
  } }
end


-- The test feature's byte store under the binary feature, offline: no
-- listener, the mock answers every slot.
local function store_cases()
  local out = {}
  local reads = {}
  for _, slot in ipairs(FOUND.read) do
    reads[slot.entity .. "\0" .. slot.slot] = slot
    local label = slot.entity .. "." .. slot.op .. (slot.slot == "" and "" or ":" .. slot.slot)
    local seedb = {}
    for i = 0, 999 do seedb[#seedb + 1] = string.char((i * 13 + #slot.slot) & 255) end
    local seed = table.concat(seedb)
    local function add(name, run) out[#out + 1] = { name = label .. " (store): " .. name, run = run } end
    local function offline(extra)
      local c = sdk.test({
        entity = { [slot.entity] = { p1 = params(slot.point) } },
        binary = { [slot.entity] = { p1 = { [slot.slot == "" and "$body" or slot.slot] = (function()
          local seedopts = { data = seed, type = slot.point.response.media }
          for k, v in pairs(extra or {}) do seedopts[k] = v end
          return seedopts
        end)() } } },
      }, runner.at_path({ feature = { binary = { active = true } } }))
      return c, handle(c, slot)
    end

    add("bytes() answers the seed", function()
      local _, _, h = offline()
      assert.are.equal(seed, assert(h:bytes()))
      local info = h:info()
      assert.are.equal(1000, info.size)
      assert.are.equal(34, #info.etag)
      assert.are.equal(has("digest"), info.digest ~= nil and info.digest.verified == true)
    end)

    add("a seed with no type is answered as the declared type", function()
      local c = sdk.test({
        entity = { [slot.entity] = { p1 = params(slot.point) } },
        binary = { [slot.entity] = { p1 = { [slot.slot == "" and "$body" or slot.slot] = seed } } },
      }, runner.at_path({ feature = { binary = { active = true } } }))
      local _, h = handle(c, slot)
      assert.are.equal(seed, assert(h:bytes()))
      assert.are.equal(slot.point.response.media, h:info().type)
    end)

    add("bytes() reads ranges", function()
      local _, _, h = offline()
      assert.are.equal(seed:sub(11, 15), assert(h:bytes({ range = { start = 10, length = 5 } })))
      assert.are.same({ start = 10, ["end"] = 14, total = 1000 }, h:info().range)
      assert.are.equal(seed:sub(-4), assert(h:bytes({ range = { last = 4 } })))
    end)

    add("bytes() is conditional", function()
      local _, _, h = offline()
      assert(h:bytes())
      local etag = h:info().etag
      assert.are.equal(seed, assert(h:bytes({ ifMatch = etag })))
      assert.are.equal(412, refused(function() return h:bytes({ ifMatch = '"other"' }) end).status)
    end)

    add("a seeded digest that does not hold", function()
      local sha = require("utility.sha")
      local _, _, h = offline({ digest = "sha-256=:" .. sha.base64(sha.sha256("not the content")) .. ":" })
      if has("digest") then
        assert.are.equal("binary_digest_mismatch", code_of(refused(function() return h:bytes() end)))
      else
        assert.are.equal(seed, assert(h:bytes()))
        assert.is_falsy(h:info().digest and h:info().digest.verified)
      end
    end)

    if has("stream") then
      add("stream() and pipe() answer the seed", function()
        local _, _, h = offline()
        local reader, got = assert(h:stream()), {}
        while true do
          local chunk = reader:read()
          if chunk == nil then break end
          got[#got + 1] = chunk
        end
        assert.are.equal(seed, table.concat(got))
        local piped = {}
        assert(h:pipe(function(chunk) piped[#piped + 1] = chunk end))
        assert.are.equal(seed, table.concat(piped))
      end)
    end

    if has("fs") then
      for _, long in ipairs({ { "ASCII", string.rep("a", 251) .. ".bin" },
        { "multi-byte", string.rep("\u{20ac}", 85) } }) do
        add("save() to a 255-byte " .. long[1] .. " name leaves no partial", function()
          local _, ent, h = offline()
          local dir = tmpdir()
          local probe = io.open(dir .. "/" .. long[2], "wb")
          if probe == nil then
            print("skipped: save() to a 255-byte " .. long[1] .. " name: this file system holds no 255-byte name")
            return
          end
          probe:close()
          os.remove(dir .. "/" .. long[2])
          assert.are.equal(ent, assert(h:save(dir .. "/" .. long[2])))
          assert.are.equal(seed, slurp(dir .. "/" .. long[2]))
          assert.are.same({ long[2] }, listing(dir))
        end)
      end

      add("save() writes the seed", function()
        local _, ent, h = offline()
        local dir = tmpdir()
        assert.are.equal(ent, assert(h:save(dir .. "/seed.bin")))
        assert.are.equal(seed, slurp(dir .. "/seed.bin"))
      end)
    end
  end

  for _, slot in ipairs(FOUND.write) do
    local read = reads[slot.entity .. "\0" .. slot.slot]
    if read ~= nil then
      local label = slot.entity .. "." .. slot.op .. (slot.slot == "" and "" or ":" .. slot.slot)
      local function add(name, run) out[#out + 1] = { name = label .. " (store): " .. name, run = run } end
      local function offline(net, features)
        local c = sdk.test({
          entity = { [slot.entity] = { p1 = params(slot.point) } },
          binary = { [slot.entity] = { p1 = { [slot.slot == "" and "$body" or slot.slot] =
            { data = "before", type = read.point.response.media } } } },
          net = net,
        }, runner.at_path({ feature = features or { binary = { active = true } } }))
        local ent, h = handle(c, slot)
        local match = held(read)
        for name, value in pairs(held(slot)) do match[name] = value end
        ent:match_set(match)
        return c, ent, h
      end

      add("put() is conditional, then read back", function()
        local c, _, h = offline()
        assert.are.equal(412, refused(function() return h:put(c.binary.bytes("after"), { ifMatch = '"other"' }) end).status)
        assert.are.equal(412, refused(function() return h:put(c.binary.bytes("after"), { ifNoneMatch = "*" }) end).status)
        assert(h:bytes())
        local before = h:info().etag
        assert(h:put(c.binary.bytes("after"), { ifMatch = before }))
        assert.are.equal("after", assert(h:bytes()))
        assert.are_not.equal(before, h:info().etag)
      end)

      add("a fault inside a body strikes the next read, not the answer to a put()", function()
        local c, _, h = offline({ body = { cut = { after = 3, times = 1 } } },
          { binary = { active = true, attempts = 1 }, retry = { active = false } })
        assert(h:put(c.binary.bytes("after")))
        assert.are.equal("binary_truncated", code_of(refused(function() return h:bytes() end)))
        assert.are.equal("after", assert(h:bytes()))
      end)

      if has("digest") then
        add("put() with a digest is accepted", function()
          local c, _, h = offline()
          assert(h:put(c.binary.bytes("digested"), { digest = "sha-256" }))
          assert.are.equal("digested", assert(h:bytes()))
        end)
      end

      if has("stream") then
        add("put() of a stream is read back whole", function()
          local c, _, h = offline()
          local pieces = { "two ", "chunks" }
          assert(h:put(c.binary.stream(function() return table.remove(pieces, 1) end)))
          assert.are.equal("two chunks", assert(h:bytes()))
        end)
      end
    end
  end
  return out
end


-- What a server, a supplied transport or the local file system may do to a
-- transfer, each answered by a rule: mostly on a scripted system.fetch, so no
-- case depends on a clock.

-- A SHA-256 digest field, without the digest plugin a trimmed SDK lacks.
local function sha256_field(body)
  local s = require("utility.sha")
  return "sha-256=:" .. s.base64(s.sha256(body)) .. ":"
end


local function partials(dir)
  local out = {}
  for _, name in ipairs(listing(dir)) do
    if name:match("%.part$") then out[#out + 1] = name end
  end
  return out
end


local function uri_escape(s)
  return (s:gsub("[^%w%-_%.!~%*'%(%)]", function(c) return string.format("%%%02X", c:byte()) end))
end


-- A system.fetch answering each request from a script, counting them; the
-- request body is read whole only where `drain` says so.
local function scripted(reply, drain)
  local calls = {}
  local fetch = function(url, def)
    local size = 0
    if drain and type(def.body) == "function" then
      while true do
        local c, berr = def.body()
        if c == nil then
          if berr ~= nil then return nil, berr end
          break
        end
        size = size + #c
      end
    elseif type(def.body) == "string" then
      size = #def.body
    end
    local shown = {}
    for k, v in pairs(def) do
      if k ~= "transfer" then shown[k] = v end
    end
    calls[#calls + 1] = { url = url, def = shown, size = size }
    return reply(url, def, #calls), nil
  end
  return calls, fetch
end


-- An answer of the transport contract: its body a string, or a reader; its
-- cancel recorded in `seen`.
local function reply(status, headers, body, seen)
  seen = seen or {}
  local whole = body
  local stream = type(body) == "function" and body or function()
    local c = whole
    whole = nil
    return c
  end
  local h = {}
  for k, v in pairs(headers or {}) do h[k] = tostring(v) end
  return { status = status, statusText = "X", headers = h, json = function() return nil end,
    stream = stream, cancel = function() seen.cancelled = (seen.cancelled or 0) + 1 end }
end


-- A body of `chunks` chunks of `size` bytes that counts what was pulled.
local function counted(chunks, size)
  local seen = { pulls = 0 }
  local reader = function()
    seen.pulls = seen.pulls + 1
    if chunks < seen.pulls then return nil end
    return string.rep(string.char(seen.pulls & 255), size)
  end
  return seen, reader
end


local function via(fetch, opts, sdkopts, feature)
  local o = {}
  for k, v in pairs(sdkopts or {}) do o[k] = v end
  o.system = { fetch = fetch }
  return client("http://api.test", opts, o, feature)
end


-- A project may start retry for every client, which asks again after an error.
local ONCE = { retry = { active = false } }


local function json_reply(body)
  return reply(200, { ["content-type"] = "application/json" }, body or "{}")
end


local function header_of(headers, name)
  for k, v in pairs(headers or {}) do
    if ascii.lower(tostring(k)) == name then return tostring(v) end
  end
  return ""
end


local function mkfifo(path)
  return os.execute("mkfifo '" .. path .. "' 2>/dev/null") == true
end


local function hardening_cases(listener)
  local out = {}
  local function add(name, run) out[#out + 1] = { name = name, run = run } end
  local read = FOUND.read[1]
  local write
  for _, w in ipairs(FOUND.write) do
    for _, r in ipairs(FOUND.read) do
      if write == nil and r.entity == w.entity and r.slot == w.slot then write = w end
    end
  end
  write = write or FOUND.write[1]
  local multi = FOUND.multipart[1]
  local media = read ~= nil and read.point.response.media or "application/octet-stream"
  local FILE = "FILE-" .. string.rep("x", 995)
  local function typed(extra)
    local h = { ["content-type"] = media }
    for k, v in pairs(extra or {}) do h[k] = v end
    return h
  end
  local function hbytes(fetch, opts, bopts, ctrl)
    local _, h = handle(via(fetch, opts), read)
    return h:bytes(bopts, ctrl)
  end

  if read ~= nil then
    add("H1: a 204, a 300 and a redirect past the hop limit are their status errors", function()
      for _, pair in ipairs({ { 204 }, { 300, "CHOICES" } }) do
        local _, fetch = scripted(function() return reply(pair[1], typed(), pair[2]) end)
        local err = refused(function() return hbytes(fetch) end)
        assert.are.equal("request_status", code_of(err))
        assert.are.equal(pair[1], err.status)
      end
      local calls, fetch = scripted(function(url) return reply(302, typed({ location = url }), "NOT-THE-FILE") end)
      local err = refused(function() return hbytes(fetch) end)
      assert.are.equal("request_status", code_of(err))
      assert.are.equal(302, err.status)
      assert.are.equal(6, #calls)
    end)

    add("H2: a Content-Range other than the range asked, or unparsable, is refused", function()
      for _, row in ipairs({
        { { last = 10 }, "bytes 0-9/*" }, { { start = 0, length = 10 }, "bytes 0-9/5" },
        { { start = 5, length = 3 }, "bytes 7-5/*" },
        { { start = 0, length = 10 }, "bytes 0-9/99999999999999999999" },
        { { start = 0, length = 10 }, "bytes +0-9/10" }, { { start = 0, length = 10 }, "bytes 0x0-9/10" },
        { { last = 4 }, "bytes 6-9/abc" }, { { last = 4 }, "bytes 6-9/0x0a" },
      }) do
        local _, fetch = scripted(function() return reply(206, typed({ ["content-range"] = row[2],
          ["content-length"] = 10 }), FILE:sub(1, 10)) end)
        assert.are.equal("binary_truncated", code_of(refused(function()
          return hbytes(fetch, nil, { range = row[1] }) end)), row[2])
      end
      local _, fetch = scripted(function() return reply(206, typed({ ["content-range"] = "bytes 0-9/1000",
        ["content-length"] = 10 }), FILE:sub(1, 10)) end)
      assert.are.equal(FILE:sub(1, 10), assert(hbytes(fetch, nil, { range = { start = 0, length = 10 } })))
    end)

    add("H3: a Content-Length not all digits is undeclared; one that does not fit is too large", function()
      local _, hex = scripted(function() return reply(200, typed({ ["content-length"] = "0x10" }), FILE) end)
      assert.are.equal(#FILE, #assert(hbytes(hex)))
      local _, big = scripted(function() return reply(200, typed({ ["content-length"] = "99999999999999999999" }),
        FILE) end)
      assert.are.equal("binary_too_large", code_of(refused(function() return hbytes(big) end)))
    end)

    add("H4: a body that ends before its declared length is binary_truncated, its cause unseen", function()
      local n = 0
      local _, fetch = scripted(function() return reply(200, typed({ ["content-length"] = 10 }), function()
        n = n + 1
        if n > 1 then return nil, "terminated at /local/x" end
        return string.rep("\0", 5)
      end) end)
      local err = refused(function() return hbytes(fetch) end)
      assert.are.equal("binary_truncated", code_of(err))
      assert.is_nil(text_of(err):find("/local/x", 1, true))
      local m = 0
      local _, raising = scripted(function() return reply(200, typed({ ["content-length"] = 10 }), function()
        m = m + 1
        if m > 1 then error("terminated at /local/y", 0) end
        return string.rep("\0", 5)
      end) end)
      local rerr = refused(function() return hbytes(raising) end)
      assert.are.equal("binary_truncated", code_of(rerr))
      assert.is_nil(text_of(rerr):find("/local/y", 1, true))
    end)

    add("H5: a numeric option out of range takes its default; a range past 2^53 is invalid", function()
      if has("stream") then
        for _, bad in ipairs({ -1, 0 / 0, math.huge, 1.5 }) do
          local _, fetch = scripted(function() return reply(200, typed(), FILE) end)
          local ok, c = pcall(via, fetch, { size = { max = bad } })
          if not ok then
            print("H5: size.max " .. tostring(bad) .. " is refused by the options validation")
          else
            local _, h = handle(c, read)
            local reader = assert(h:stream())
            local n = 0
            while true do
              local chunk = reader:read()
              if chunk == nil then break end
              n = n + #chunk
            end
            assert.are.equal(#FILE, n, "size.max " .. tostring(bad))
          end
        end
      end
      local calls, fetch = scripted(function() return reply(200, typed(), FILE) end)
      assert.are.equal("binary_range_invalid", code_of(refused(function()
        return hbytes(fetch, nil, { range = { start = 9007199254740991, length = 2 } }) end)))
      assert.are.equal(0, #calls)
    end)

    add("H6: a digest that does not parse fails closed; of two, the last counts", function()
      local _, bad = scripted(function() return reply(200, typed({ ["repr-digest"] = "sha-256=:not base64!:" }),
        FILE) end)
      assert.are.equal("binary_digest_mismatch", code_of(refused(function() return hbytes(bad) end)))
      local _, twice = scripted(function() return reply(200, typed({ ["repr-digest"] = sha256_field("x") ..
        ", " .. sha256_field(FILE) }), FILE) end)
      local _, h = handle(via(twice), read)
      assert.are.equal(FILE, assert(h:bytes()))
      assert.are.equal(has("digest"), h:info().digest ~= nil and h:info().digest.verified == true)
    end)

    add("H7: an error answer to a file point is read to 64 KiB, the rest cancelled", function()
      local seen, body = counted(1024, 1024)
      local _, fetch = scripted(function() return reply(500, { ["content-type"] = "application/json" }, body,
        seen) end)
      local err = refused(function() return hbytes(fetch) end)
      assert.are.equal(500, err.status)
      assert.is_true(seen.pulls <= 64 + 3, "pulled " .. seen.pulls)
      assert.is_truthy(seen.cancelled, "the rest was not cancelled")
    end)

    add("H13: the explain record never holds the transfer record", function()
      local canary = "H13-CANARY-" .. string.rep("z", 40)
      local _, fetch = scripted(function() return reply(200, typed(), canary) end)
      local explain = {}
      assert(hbytes(fetch, nil, nil, { explain = explain }))
      assert.are.equal("table", type(explain.fetchdef))
      assert.is_nil(explain.fetchdef.transfer)
      assert.is_nil(explain.fetchdef.reopen)
      assert.is_nil(text_of("", explain):find("H13-CANARY", 1, true))
    end)

    add("H16: a refused or abandoned download releases its body", function()
      local wrong, body = counted(10, 100)
      local _, fetch = scripted(function() return reply(200, { ["content-type"] = "text/html" }, body, wrong) end)
      assert.are.equal("binary_type_unexpected", code_of(refused(function() return hbytes(fetch) end)))
      assert.is_truthy(wrong.cancelled, "the refused body was not cancelled")
      if has("stream") then
        local left, lbody = counted(10, 100)
        local _, t = scripted(function() return reply(200, typed(), lbody, left) end)
        local _, h = handle(via(t), read)
        local reader = assert(h:stream())
        assert.is_truthy(reader:read())
        reader = nil
        collectgarbage()
        collectgarbage()
        assert.is_truthy(left.cancelled, "an abandoned stream() did not cancel its body")
      end
    end)

    add("H17: the feature knows its records weakly", function()
      local feature = rawget(client("http://api.test"), "_binary")
      assert.are.equal("k", getmetatable(feature._mine).__mode)
      assert.are.equal("k", getmetatable(feature._info).__mode)
    end)

    if has("stream") then
      add("H42: a stream() that was never read is let go by cancel()", function()
        for _, times in ipairs({ 1, 2 }) do
          local seen, body = counted(64, 1024)
          local _, fetch = scripted(function() return reply(200, typed(), body, seen) end)
          local _, h = handle(via(fetch), read)
          local reader = assert(h:stream())
          for _ = 1, times do reader:cancel() end
          assert.is_truthy(seen.cancelled, times .. ": the response of an unread stream was kept")
          assert.are.equal(0, seen.pulls)
        end
      end)

      add("H19: a slow reader holds the download back", function()
        local seen, body = counted(64, 1024)
        local _, fetch = scripted(function() return reply(200, typed(), body, seen) end)
        local _, h = handle(via(fetch), read)
        local reader = assert(h:stream())
        for _ = 1, 3 do reader:read() end
        assert.is_true(seen.pulls <= 3 + 3, "pulled " .. seen.pulls .. " for 3 read")
        reader:cancel()
      end)
    end

    add("H20: a supplied fetch is asked not to follow, and its own redirect is refused", function()
      local calls, hop = scripted(function() return reply(302, typed({ location = "http://elsewhere.test/f" }), "") end)
      assert.are.equal("binary_redirect_refused", code_of(refused(function() return hbytes(hop) end)))
      assert.are.equal("manual", calls[1].def.redirect)
      local _, followed = scripted(function()
        local r = reply(200, typed(), FILE)
        r.redirected = true
        r.url = "http://elsewhere.test/f"
        return r
      end)
      assert.are.equal("binary_redirect_refused", code_of(refused(function() return hbytes(followed) end)))
      local _, moved = scripted(function()
        local r = reply(200, typed(), FILE)
        r.url = "http://elsewhere.test/f"
        return r
      end)
      assert.are.equal("binary_redirect_refused", code_of(refused(function() return hbytes(moved) end)))
    end)

    add("a file that is not ready is asked for again by the same request, and no cache keeps that answer", function()
      for _, cached in ipairs(support.featured("cache") and { false, true } or { false }) do
        local calls, fetch = scripted(function(_, _, n)
          if 2 < n then return reply(200, typed(), FILE) end
          return reply(202, { ["content-type"] = "application/json", ["retry-after"] = "0" }, "{}")
        end)
        local _, h = handle(client("http://api.test", nil, { system = { fetch = fetch } },
          cached and { cache = { active = true } } or nil), read)
        assert.are.equal(FILE, assert(h:bytes()))
        assert.are.equal(3, #calls)
        for _, call in ipairs(calls) do
          assert.are.same({ calls[1].url, calls[1].def.method, calls[1].def.headers },
            { call.url, call.def.method, call.def.headers })
        end
      end
    end)

    add("a wait is a count of seconds or an HTTP date, and nothing else", function()
      local function wait(text) return require("utility.media").retry_after_ms(text, 1767323045000) end
      for text, ms in pairs({ ["7"] = 7000, [" 7\t"] = 7000, ["0"] = 0, ["Fri, 02 Jan 2026 03:04:12 GMT"] = 7000,
        ["Fri, 02 Jan 2026 03:04:60 GMT"] = 55000, ["Fri, 02 Jan 2026 03:04:04 GMT"] = 0,
        ["Fri, 01 Jan 2027 03:04:05 GMT"] = 364 * 86400000 }) do
        assert.are.equal(ms, wait(text), text)
      end
      for _, text in ipairs({ "", "-5", "1e3", "0x7", "soon", "Fri, 00 Jan 2026 03:04:12 GMT",
        "Fri, 32 Jan 2026 03:04:12 GMT", "Fri, 02 Foo 2026 03:04:12 GMT", "Fri, 02 Jan 2026 24:04:12 GMT",
        "Fri, 02 Jan 2026 03:60:12 GMT", "Fri, 02 Jan 2026 03:04:61 GMT" }) do
        assert.is_nil(wait(text), text)
      end
    end)

    add("a file asked for by another method than GET is not asked for again", function()
      local calls, fetch = scripted(function() return reply(202, { ["retry-after"] = "0" }) end)
      local point = read.point
      local method = point.method
      point.method = "POST"
      local ok, err = pcall(function() return refused(function() return hbytes(fetch) end) end)
      point.method = method
      if not ok then error(err, 0) end
      assert.are.same({ "request_status", 202, 1, "POST" }, { code_of(err), err.status, #calls, calls[1].def.method })
    end)

    add("H22: a progress callback that errors never changes a read", function()
      local calls, fetch = scripted(function() return reply(200, typed(), FILE) end)
      assert.are.equal(FILE, assert(hbytes(fetch, nil, nil, { progress = function() error("CALLER-CALLBACK") end })))
      assert.are.equal(1, #calls)
      if has("stream") then
        local _, t = scripted(function() return reply(200, typed(), FILE) end)
        local _, h = handle(via(t), read)
        local reader = assert(h:stream(nil, { progress = function() error("CALLER-CALLBACK") end }))
        local got = {}
        while true do
          local c = reader:read()
          if c == nil then break end
          got[#got + 1] = c
        end
        assert.are.equal(FILE, table.concat(got))
      end
    end)

    add("H29: a coded answer is never digest-verified; identity listed twice is identity", function()
      local coded = "GZIP-BYTES-" .. FILE
      local digests = { ["content-digest"] = sha256_field(coded), ["repr-digest"] = sha256_field(coded) }
      local function headers(extra)
        local h = typed(digests)
        for k, v in pairs(extra) do h[k] = v end
        return h
      end
      local _, fetch = scripted(function() return reply(200, headers({ ["content-encoding"] = "gzip" }), FILE) end)
      local _, h = handle(via(fetch, { identity = false }), read)
      assert.are.equal(FILE, assert(h:bytes()))
      assert.are.same({ algorithm = "sha-256", verified = false, reason = "coded" }, h:info().digest)
      local _, required = scripted(function() return reply(200, headers({ ["content-encoding"] = "gzip" }), FILE) end)
      assert.are.equal("binary_digest_required", code_of(refused(function()
        return hbytes(required, { identity = false, digest = { required = true } }) end)))
      for _, listed in ipairs({ "identity, identity", " IDENTITY ,identity" }) do
        local _, t = scripted(function() return reply(200, typed({ ["content-encoding"] = listed,
          ["repr-digest"] = sha256_field(FILE) }), FILE) end)
        local _, one = handle(via(t), read)
        assert.are.equal(FILE, assert(one:bytes()), listed)
        assert.are.equal(has("digest"), one:info().digest ~= nil and one:info().digest.verified == true, listed)
      end
    end)

    add("A11: a slot name is never a key of a plain table, nor is a digest name", function()
      local _, fetch = scripted(function() return reply(200, typed({ ["repr-digest"] = "__index=:AAAA:, " ..
        "__proto__=x, " .. sha256_field(FILE) }), FILE) end)
      local ent, h = handle(via(fetch), read)
      assert(h:bytes())
      assert.are.equal(has("digest"), h:info().digest ~= nil and h:info().digest.verified == true)
      for _, name in ipairs({ "__index", "__gc", "toString", "__proto__" }) do
        assert.are.equal("binary_slot_unknown", code_of(refused(function() return ent:binary(name):info() end)), name)
      end
    end)

    add("A11: an unread body is released, whatever refused it", function()
      for _, status in ipairs({ 304, 200 }) do
        local seen, body = counted(10, 10)
        local _, fetch = scripted(function() return reply(status, { ["content-type"] =
          status == 304 and media or "text/html" }, body, seen) end)
        refused(function() return hbytes(fetch) end)
        assert.is_truthy(seen.cancelled, "the body of a " .. status .. " was not released")
      end
    end)

    if has("stream") and has("digest") then
      add("A6: a stream() that fails while it is read is the SDK's error, with its prefix", function()
        local _, fetch = scripted(function() return reply(200, typed({ ["repr-digest"] = sha256_field("other") }),
          FILE) end)
        local _, h = handle(via(fetch), read)
        local reader = assert(h:stream())
        local err = refused(function() while reader:read() ~= nil do end end)
        assert.are.equal("binary_digest_mismatch", code_of(err))
        assert.is_truthy(msg_of(err):match("^%w+SDK: %w+: The file does not match"), msg_of(err))
      end)
    end
  end

  if read ~= nil and has("fs") then
    add("H1: a 304 to a conditional save leaves the file and creates nothing", function()
      local dir = tmpdir()
      local file = dir .. "/keep.wav"
      spew(file, "PRECIOUS-LOCAL-COPY")
      local _, fetch = scripted(function() return reply(304, typed({ etag = '"v1"' })) end)
      local _, h = handle(via(fetch), read)
      local err = refused(function() return h:save(file, { overwrite = true, ifNoneMatch = '"v1"' }) end)
      assert.are.equal("request_status", code_of(err))
      assert.are.equal(304, err.status)
      assert.are.equal("PRECIOUS-LOCAL-COPY", slurp(file))
      assert.are.same({}, partials(dir))
    end)

    add("H8 H9: a missing directory and a long name are refused before any request, naming no path", function()
      local dir = tmpdir()
      for _, pair in ipairs({ { dir .. "/no-such-sub/x.wav", "no-such-sub" },
        { dir .. "/" .. string.rep("n", 300) .. ".wav", "nnnnnnnnnn" } }) do
        local calls, fetch = scripted(function() return reply(200, typed(), FILE) end)
        local explain = {}
        local _, h = handle(via(fetch), read)
        local err = refused(function() return h:save(pair[1], nil, { explain = explain }) end)
        assert.are.equal("binary_path_refused", code_of(err), msg_of(err))
        assert.are.equal(0, #calls)
        local text = text_of(err, explain)
        assert.is_nil(text:find(dir, 1, true), text)
        assert.is_nil(text:find(pair[2], 1, true), text)
      end
    end)

    add("H9: a special file is never a destination, nor a source, and never blocks", function()
      local dir = tmpdir()
      local fifo = dir .. "/pipe"
      if mkfifo(fifo) then
        local calls, fetch = scripted(function() return reply(200, typed(), FILE) end)
        local _, h = handle(via(fetch), read)
        assert.are.equal("binary_path_refused", code_of(refused(function()
          return h:save(fifo, { overwrite = true }) end)))
        assert.are.equal(0, #calls)
        assert.are.equal("binary_source_refused", code_of(refused(function()
          return via(fetch).binary.path(fifo) end)))
      else
        print("H9: this platform makes no FIFO")
      end
      for _, dev in ipairs({ "/dev/zero", "/proc/self/status" }) do
        if io.open(dev, "rb") ~= nil then
          assert.are.equal("binary_source_refused", code_of(refused(function()
            return client("http://api.test").binary.path(dev) end)), dev)
        end
      end
    end)

    add("H10: a server name of 250 bytes saves whole; of 300, cut at a character", function()
      for _, name in ipairs({ string.rep("a", 246) .. ".wav", string.rep("\u{e9}", 150) .. ".wav" }) do
        local dir = tmpdir()
        local _, fetch = scripted(function() return reply(200, typed({ ["content-disposition"] =
          "attachment; filename*=UTF-8''" .. uri_escape(name) }), FILE) end)
        local _, h = handle(via(fetch), read)
        assert(h:saveInto(dir))
        local saved = listing(dir)[1]
        assert.is_true(#saved <= 255, tostring(#saved))
        assert.is_truthy(utf8.len(saved), "whole characters")
        local stem = saved:gsub("%.wav$", "")
        assert.is_true(name:sub(1, #stem) == stem or saved == name, saved)
        assert.are.same({}, partials(dir))
      end
    end)

    add("H11 A11: controls, format characters and dotfiles never reach a saved name", function()
      local function ext(s) return "attachment; filename*=UTF-8''" .. uri_escape(s) end
      for _, row in ipairs({
        { 'attachment; filename=".bashrc"', "bashrc" },
        { ext("invoice\u{202e}txt.exe"), "invoicetxt.exe" },
        { ext("a\u{85}b\u{2028}c.wav"), "abc.wav" },
        { "attachment; filename=\"plain.wav\"; filename*=UTF-8''bad%ZZ.wav", "plain.wav" },
        { "attachment; filename*=UTF-8''%E3%80%80", false },
        { ext("invoice\u{61c}txt.exe"), "invoicetxt.exe" },
        { ext("pay\u{200b}pal.exe"), "paypal.exe" },
        { ext("\u{feff}report.pdf"), "report.pdf" },
        { ext("\u{200b}"), false },
        { "attachment; filename=\"safe.txt; filename*=UTF-8''evil.exe\"", "safe.txt; filename=UTF-8''evil.exe" },
        { 'attachment; xfilename="chosen.exe"', false },
        { "attachment; filename=\"a.wav\"; xfilename*=UTF-8''b.wav", "a.wav" },
      }) do
        local dir = tmpdir()
        local _, fetch = scripted(function() return reply(200, typed({ ["content-disposition"] = row[1] }), FILE) end)
        local _, h = handle(via(fetch), read)
        if row[2] == false then
          assert.are.equal("binary_path_refused", code_of(refused(function() return h:saveInto(dir) end)), row[1])
        else
          assert(h:saveInto(dir))
          assert.are.same({ row[2] }, listing(dir), row[1])
        end
      end
    end)

    add("H12: a progress callback that errors is ignored; a body that breaks, or a call left in an " ..
      "abandoned coroutine, leaves no partial", function()
      local dir = tmpdir()
      local _, fetch = scripted(function() return reply(200, typed(), FILE) end)
      local _, h = handle(via(fetch), read)
      assert(h:save(dir .. "/p.wav", nil, { progress = function() error("caller") end }))
      assert.are.same({ "p.wav" }, listing(dir))
      local broken = tmpdir()
      local n = 0
      local _, t = scripted(function() return reply(200, typed({ ["content-length"] = #FILE }), function()
        n = n + 1
        if n > 1 then return nil, "cut" end
        return FILE:sub(1, 100)
      end) end)
      local _, bh = handle(via(t), read)
      refused(function() return bh:save(broken .. "/p.wav") end)
      assert.are.same({}, listing(broken))
      local left = tmpdir()
      local _, u = scripted(function() return reply(200, typed(), FILE) end)
      local co = coroutine.create(function()
        local _, ch = handle(via(u), read)
        return ch:save(left .. "/p.wav", nil, { progress = function() coroutine.yield("left") end })
      end)
      assert.are.equal("left", select(2, coroutine.resume(co)))
      co = nil
      collectgarbage()
      collectgarbage()
      assert.are.same({}, listing(left))
    end)

    add("H22: a progress callback that errors never changes a save, nor makes it ask again", function()
      local dir = tmpdir()
      local calls, fetch = scripted(function() return reply(200, typed({ etag = '"k1"' }), FILE) end)
      local _, h = handle(via(fetch), read)
      local seen = {}
      assert(h:save(dir .. "/g.bin", nil, { progress = function()
        seen[#seen + 1] = (h:info() or {}).status or false
        error("CALLER-CALLBACK")
      end }))
      assert.are.equal(FILE, slurp(dir .. "/g.bin"))
      assert.are.equal(1, #calls)
      assert.are.equal(200, seen[#seen], "the final report came before the record")
      assert.are.same({ "g.bin" }, listing(dir))
    end)

    add("H27: a name the server gives never replaces a file, whatever overwrite says", function()
      local dir = tmpdir()
      spew(dir .. "/keep-me.cfg", "LOCAL")
      local _, fetch = scripted(function() return reply(200, typed({ ["content-disposition"] =
        'attachment; filename="keep-me.cfg"' }), FILE) end)
      local _, h = handle(via(fetch), read)
      local err = refused(function() return h:saveInto(dir, { overwrite = true, name = "mine.bin" }) end)
      assert.are.equal("binary_exists", code_of(err))
      assert.is_truthy(msg_of(err):find("keep-me.cfg", 1, true) and msg_of(err):find("server", 1, true))
      assert.is_nil(msg_of(err):find(dir, 1, true))
      assert.are.equal("LOCAL", slurp(dir .. "/keep-me.cfg"))
      assert.are.same({ "keep-me.cfg" }, listing(dir))
      spew(dir .. "/mine.bin", "OLD")
      local _, t = scripted(function() return reply(200, typed(), FILE) end)
      local _, th = handle(via(t), read)
      assert(th:saveInto(dir, { overwrite = true, name = "mine.bin" }))
      assert.are.equal(FILE, slurp(dir .. "/mine.bin"))
    end)

    add("H14: a cancel set while a read is stalled interrupts the save, and leaves nothing", function()
      local socket = require("socket")
      local dir = tmpdir()
      set_fault("stall")
      local began = socket.gettime()
      local _, h = handle(client(listener), read)
      local err = refused(function() return h:save(dir .. "/s.wav", nil,
        { signal = function() return began + 0.5 < socket.gettime() end }) end)
      assert.are.equal("request_aborted", code_of(err))
      assert.is_true(socket.gettime() - began < 5, "the stalled read was not interrupted")
      assert.are.same({}, listing(dir))
      set_fault()
    end)

    -- A kept partial and its continuation: a 20000-byte file under "k1",
    -- broken at an offset, then answered from there.
    if has("resume") then
      local RSIZE = 20000
      local fullb = {}
      for i = 0, RSIZE - 1 do fullb[#fullb + 1] = string.char((i * 11 + 17) & 255) end
      local FULL = table.concat(fullb)
      -- A 200 under "k1" that gives `at` bytes and then fails.
      local function cut(at, extra)
        local h = typed({ etag = '"k1"', ["content-length"] = RSIZE })
        for k, v in pairs(extra or {}) do h[k] = v end
        local pulls = 0
        return reply(200, h, function()
          pulls = pulls + 1
          if pulls == 1 then return FULL:sub(1, at) end
          return nil, "cut"
        end)
      end
      -- A 206 for the rest of the file from `first`, each header overridable,
      -- or left out when given as false.
      local function rest(first, over, body)
        local h = typed({ etag = '"k1"', ["content-range"] = "bytes " .. first .. "-" .. (RSIZE - 1) ..
          "/" .. RSIZE, ["content-length"] = RSIZE - first })
        for k, v in pairs(over or {}) do h[k] = v or nil end
        return reply(206, h, body or FULL:sub(first + 1))
      end
      -- A save broken at `at` bytes that kept its partial.
      local function kept(at)
        local dir = tmpdir()
        local file = dir .. "/k.bin"
        local _, fetch = scripted(function() return cut(at or 5000) end)
        local _, h = handle(via(fetch, { attempts = 1 }), read)
        local err = refused(function() return h:save(file, { keepPartial = true }) end)
        local token = h:token()
        local part = dir .. "/" .. tostring(token and token.part)
        return { dir = dir, file = file, err = err, token = token, part = part, h = h,
          bytes = function() return slurp(part) end }
      end
      local function exists(path)
        local f = io.open(path, "rb")
        if f ~= nil then f:close() end
        return f ~= nil
      end
      local function with(token, over)
        local out = {}
        for k, v in pairs(token) do out[k] = v end
        for k, v in pairs(over) do out[k] = v end
        return out
      end

      add("H24: a token resume takes a 206 only as its continuation; the partial is left as it was", function()
        local k = kept()
        assert.are.equal("binary_truncated", code_of(k.err))
        local before = k.bytes()
        local others = {
          { "no etag", function() return rest(5000, { etag = false }) end },
          { "a weak etag", function() return rest(5000, { etag = 'W/"k1"' }) end },
          { "another etag", function() return rest(5000, { etag = '"k2"' }) end },
          { "another first byte", function() return rest(4000) end },
          { "another total", function() return rest(5000, { ["content-range"] = "bytes 5000-19999/30000" }) end },
          { "no total", function() return rest(5000, { ["content-range"] = "bytes 5000-19999/*" }) end },
        }
        for _, other in ipairs(others) do
          local _, fetch = scripted(other[2])
          local _, h = handle(via(fetch), read)
          local err = refused(function() return h:save(k.file, { resume = k.token }) end)
          assert.are.equal("binary_resume_invalid", code_of(err), other[1])
          assert.are.equal(before, k.bytes(), other[1])
          assert.is_false(exists(k.file), other[1])
        end
        local _, whole = scripted(function() return reply(200, typed({ etag = '"k2"',
          ["content-length"] = RSIZE }), FULL) end)
        local _, wh = handle(via(whole, { restart = false }), read)
        assert.are.equal("binary_changed", code_of(refused(function() return wh:save(k.file,
          { resume = k.token }) end)))
        assert.are.equal(before, k.bytes())
        local elsewhere = with(k.token, { match = with(k.token.match, { other = "p2" }) })
        local calls, fetch = scripted(function() return rest(5000) end)
        local _, eh = handle(via(fetch), read)
        assert.are.equal("binary_resume_invalid", code_of(refused(function() return eh:save(k.file,
          { resume = elsewhere }) end)))
        assert.are.equal(0, #calls)
        local _, t = scripted(function() return rest(5000, { ["content-digest"] =
          sha256_field(FULL:sub(5001)) }) end)
        local _, th = handle(via(t), read)
        assert(th:save(k.file, { resume = k.token }))
        assert.are.equal(FULL, slurp(k.file))
        local info = th:info() or {}
        assert.is_true(info.digest == nil or info.digest.verified ~= true, "a digest of the part verified the file")
        assert.are.same({}, partials(k.dir))
      end)

      add("H24: a continuation that sends more than it declared, or starts elsewhere, is final", function()
        local k = kept()
        local more, mfetch = scripted(function() return rest(5000, {}, FULL:sub(5001) .. string.rep("\0", 100)) end)
        local _, mh = handle(via(mfetch), read)
        assert.are.equal("binary_truncated", code_of(refused(function() return mh:save(k.file,
          { resume = k.token }) end)))
        assert.are.equal(1, #more)
        assert.is_false(exists(k.file))
        local dir = tmpdir()
        local calls, fetch = scripted(function(_, _, n) if n == 1 then return cut(5000) end return rest(6000) end)
        local _, h = handle(via(fetch), read)
        assert.are.equal("binary_truncated", code_of(refused(function() return h:save(dir .. "/g.bin") end)))
        assert.are.equal(2, #calls)
        assert.are.same({}, listing(dir))
      end)

      add("H40: a continuation is checked as the first answer is: its media type and its coding", function()
        local wrongs = {
          { "another media type", { ["content-type"] = "text/html" } },
          { "a coded answer", { ["content-encoding"] = "gzip" } },
        }
        for _, wrong in ipairs(wrongs) do
          local name, over = wrong[1], wrong[2]
          local dir = tmpdir()
          local file = dir .. "/g.bin"
          local calls, fetch = scripted(function(_, _, n) if n == 1 then return cut(5000) end
            return rest(5000, over) end)
          local _, h = handle(via(fetch), read)
          local err = refused(function() return h:save(file, { keepPartial = true }) end)
          assert.are.equal("binary_type_unexpected", code_of(err), name)
          assert.are.equal(2, #calls, name)
          assert.is_false(exists(file), name)
          assert.are.equal(FULL:sub(1, 5000), slurp(dir .. "/" .. tostring(err.resume and err.resume.part)),
            name .. ": the continuation was written")

          local bare = tmpdir()
          local _, t = scripted(function(_, _, n) if n == 1 then return cut(5000) end return rest(5000, over) end)
          local _, th = handle(via(t), read)
          assert.are.equal("binary_type_unexpected", code_of(refused(function() return th:save(bare .. "/g.bin") end)),
            name)
          assert.are.same({}, listing(bare), name)

          local k = kept()
          local before = k.bytes()
          local _, u = scripted(function() return rest(5000, over) end)
          local _, uh = handle(via(u), read)
          assert.are.equal("binary_type_unexpected", code_of(refused(function() return uh:save(k.file,
            { resume = k.token }) end)), name)
          assert.are.equal(before, k.bytes(), name)
          assert.is_false(exists(k.file), name)
        end
      end)

      if has("digest") then
        add("H41: a digest on a resumed download is verified, or it does not count", function()
          local function part(alg) return sha(alg, FULL:sub(5001)) end
          local wrong = sha("sha-256", "another file")
          local function resumed(over, opts)
            local k = kept()
            local before = k.bytes()
            local _, fetch = scripted(function() return rest(5000, over) end)
            local _, h = handle(via(fetch, opts), read)
            local ok, out, err = pcall(h.save, h, k.file, { resume = k.token })
            return { k = k, h = h, err = (not ok) and out or err, before = before }
          end

          local r = resumed({ ["content-digest"] = wrong })
          assert.are.equal("binary_digest_mismatch", code_of(r.err), "a wrong digest of the part passed")
          assert.is_false(exists(r.k.file))

          r = resumed({ ["content-digest"] = part("sha-256") }, { digest = { required = true } })
          assert.are.equal("binary_digest_required", code_of(r.err), "a digest of the part stood for the file")
          assert.is_false(exists(r.k.file))
          assert.are.equal(r.before, r.k.bytes())

          r = resumed({ ["content-digest"] = part("sha-256") })
          assert.is_nil(r.err, text_of(r.err))
          local info = r.h:info() or {}
          assert.is_true(info.digest == nil or info.digest.verified ~= true, "a digest of the part verified the file")

          for _, alg in ipairs({ "sha-256", "sha-512" }) do
            r = resumed({ ["repr-digest"] = sha(alg, FULL) }, { digest = { required = true } })
            assert.is_nil(r.err, alg .. ": " .. text_of(r.err))
            assert.are.equal(FULL, slurp(r.k.file), alg)
            assert.are.same({ algorithm = alg, verified = true }, r.h:info().digest, alg)
          end

          r = resumed({ ["repr-digest"] = wrong })
          assert.are.equal("binary_digest_mismatch", code_of(r.err))
          assert.is_false(exists(r.k.file))

          local dir = tmpdir()
          local _, s = scripted(function(_, _, n) if n == 1 then return cut(5000) end
            return rest(5000, { ["content-digest"] = wrong }) end)
          local _, sh = handle(via(s), read)
          assert.are.equal("binary_digest_mismatch", code_of(refused(function() return sh:save(dir .. "/g.bin") end)),
            "a continuation's wrong digest passed")
          assert.are.same({}, listing(dir))
          local _, t = scripted(function(_, _, n)
            if n == 1 then return cut(5000, { ["repr-digest"] = sha("sha-256", FULL) }) end
            return rest(5000, { ["content-digest"] = part("sha-256") })
          end)
          local _, th = handle(via(t), read)
          assert(th:save(dir .. "/g.bin"))
          assert.are.equal(FULL, slurp(dir .. "/g.bin"))
          assert.is_true(th:info().digest.verified)
        end)
      end

      -- A link is made by the platform and seen by a library, or the case
      -- that needs one says so and runs without it.
      local function links()
        local ok, lfs = pcall(require, "lfs")
        if not ok or type(lfs) ~= "table" or type(lfs.symlinkattributes) ~= "function" then
          return false
        end
        local dir = tmpdir()
        spew(dir .. "/a", "a")
        if os.execute("ln -s '" .. dir .. "/a' '" .. dir .. "/l' 2>/dev/null") ~= true then
          return false
        end
        local seen = lfs.symlinkattributes(dir .. "/l")
        return type(seen) == "table" and seen.mode == "link"
      end

      add("H25: a kept partial that is a link, has another name, or other content is refused", function()
        local k = kept()
        assert.is_true(type(k.token.sha256) == "string", "the token binds no content")
        local before = k.bytes()
        local victim = tmpdir() .. "/victim.bin"
        local function resume(file, token)
          local calls, fetch = scripted(function() return rest(5000) end)
          local _, h = handle(via(fetch), read)
          local err = refused(function() return h:save(file or k.file, { resume = token or k.token }) end)
          assert.are.equal(0, #calls)
          return code_of(err)
        end

        if links() then
          spew(victim, before)
          assert(os.rename(k.part, k.part .. ".away"))
          assert(os.execute("ln -s '" .. victim .. "' '" .. k.part .. "'"))
          assert.are.equal("binary_resume_invalid", resume(), "a link")
          assert.are.equal(before, slurp(victim))
          os.remove(k.part)
          assert(os.rename(k.part .. ".away", k.part))

          assert(os.execute("ln '" .. k.part .. "' '" .. victim .. ".hard'"))
          assert.are.equal("binary_resume_invalid", resume(), "a second link")
          os.remove(victim .. ".hard")
        else
          print("H25: a link or a second name is not seen here: those checks did not run")
        end

        local other = before:sub(1, 100) .. string.char(before:byte(101) ~ 0xff) .. before:sub(102)
        spew(k.part, other)
        assert.are.equal("binary_resume_invalid", resume(), "other content")
        assert.are.equal(other, k.bytes())
        spew(k.part, before)

        assert.are.equal("binary_resume_invalid", resume(k.dir .. "/z.bin"), "another destination")
        assert.are.equal("binary_resume_invalid", resume(k.dir .. "/k"), "a destination it prefixes")
        assert.are.equal("binary_resume_invalid", resume(k.file, with(k.token, { sha256 = false })), "no hash")
        assert.are.equal(before, k.bytes())
        assert.is_false(exists(k.file))
      end)

      if links() then
        add("H25: a partial swapped for a link while it is written is never moved into place", function()
          local k = kept()
          local victim = tmpdir() .. "/victim.bin"
          spew(victim, "VICTIM")
          local swapped = false
          local _, fetch = scripted(function() return rest(5000) end)
          local _, h = handle(via(fetch), read)
          local err = refused(function() return h:save(k.file, { resume = k.token }, {
            progress = function()
              if swapped then return end
              swapped = true
              assert(os.rename(k.part, k.part .. ".away"))
              assert(os.execute("ln -s '" .. victim .. "' '" .. k.part .. "'"))
            end,
          }) end)
          assert.is_true(swapped, "no progress was reported")
          assert.are.equal("binary_resume_invalid", code_of(err), text_of(err))
          assert.are.equal("VICTIM", slurp(victim))
          assert.is_false(exists(k.file), "the destination was written")
        end)
      else
        print("H25: a link is not seen here: the swapped partial case did not run")
      end

      add("H26: a failed save's token is on its error, and a later save of the slot keeps it", function()
        local dir = tmpdir()
        local _, fetch = scripted(function(_, def, n)
          if n == 1 then return cut(7000) end
          local ranged = false
          for name in pairs(def.headers or {}) do ranged = ranged or ascii.lower(name) == "range" end
          if ranged then return rest(7000) end
          return reply(200, typed({ etag = '"k1"', ["content-length"] = RSIZE }), FULL)
        end)
        local _, h = handle(via(fetch, { attempts = 1 }), read)
        local err = refused(function() return h:save(dir .. "/a.bin", { keepPartial = true }) end)
        assert.are.equal(7000, err.resume and err.resume.offset, text_of(err))
        assert.is_nil(text_of(err, err.resume):find(dir, 1, true), "the error names a path")
        -- The error masks a credential that the token's match holds.
        local token, shown = h:token(), {}
        for name, value in pairs(err.resume) do shown[name] = value end
        shown.match = token.match
        assert.are.same(token, shown)
        assert(h:save(dir .. "/b.bin"))
        assert.are.same(token, h:token())
        assert(h:save(dir .. "/a.bin", { resume = err.resume }))
        assert.are.equal(FULL, slurp(dir .. "/a.bin"))
        assert.is_nil(h:token())
        assert.are.same({ "a.bin", "b.bin" }, listing(dir))
      end)

      -- The methods every open file shares.
      local methods = getmetatable(io.stdout).__index
      -- Each hook, made from the function it replaces, stands in for it in
      -- `where` while `run` runs.
      local function faulted(where, hooks, run)
        local was = {}
        for name, hook in pairs(hooks) do
          was[name] = where[name]
          where[name] = hook(was[name])
        end
        local ok, out = pcall(run)
        for name, real in pairs(was) do where[name] = real end
        if not ok then error(out, 0) end
        return out
      end
      -- A disk that fills: the first write passes, the second writes half of
      -- what it is given and fails, and every one after fails.
      local function filling(real)
        local calls = 0
        return function(f, chunk, ...)
          calls = calls + 1
          if calls == 1 then return real(f, chunk, ...) end
          if calls == 2 then real(f, chunk:sub(1, #chunk // 2)) end
          return nil, "No space left on device", 28
        end
      end
      -- A truncation that fails: Lua cuts a partial short by opening it again
      -- empty, and that open fails.
      local function stuck(real)
        return function(path, mode)
          if mode == "w+b" then return nil, path .. ": Input/output error", 5 end
          return real(path, mode)
        end
      end
      -- A buffer whose flush fails, as stdio's does: the second write stays in
      -- the buffer, and the next `by` of its file (a seek flushes too) fails
      -- and loses it.
      local function unflushed(by)
        local writes, held = 0, nil
        local hooks = {
          write = function(real)
            return function(f, ...)
              writes = writes + 1
              if writes ~= 2 then return real(f, ...) end
              held = f
              return f
            end
          end,
        }
        hooks[by] = function(real)
          return function(f, ...)
            if f ~= held then return real(f, ...) end
            held = nil
            return nil, "No space left on device", 28
          end
        end
        return hooks
      end
      -- The whole file, with a strong validator, a quarter at a time; its body
      -- breaks after `upto` bytes where given.
      local function quarters(etag, seen, upto)
        local at = 0
        return reply(200, typed({ etag = etag or '"k1"', ["content-length"] = RSIZE }), function()
          if upto ~= nil and upto <= at then return nil, "cut" end
          if RSIZE <= at then return nil end
          at = at + RSIZE // 4
          return FULL:sub(at - RSIZE // 4 + 1, at)
        end, seen)
      end

      -- Lua cannot cut a file short, so a partial that a write failed partway
      -- through is never kept: no token resumes one.
      add("H44: a partial that cannot be rolled back is not kept", function()
        local dir = tmpdir()
        local file = dir .. "/w.bin"
        local _, fetch = scripted(function() return quarters() end)
        local _, h = handle(via(fetch), read)
        local err = faulted(methods, { write = filling }, function()
          return refused(function() return h:save(file, { keepPartial = true }) end)
        end)
        assert.are.equal("binary_path_refused", code_of(err), text_of(err))
        assert.is_nil(err.resume, "the error carries a token from " ..
          tostring(err.resume and err.resume.offset))
        assert.is_nil(h:token(), "the client holds a token for the slot")
        assert.are.same({}, partials(dir), "a partial is left beside the destination")
        assert.is_false(exists(file), "the destination was written")
      end)

      -- The next write would land short of its offset, and the file saved
      -- would differ from the bytes its digest was taken over.
      add("H44: a seek whose flush fails is a failed write", function()
        local dir = tmpdir()
        local file = dir .. "/s.bin"
        local _, fetch = scripted(function()
          local answer = quarters()
          answer.headers["repr-digest"] = sha256_field(FULL)
          return answer
        end)
        local _, h = handle(via(fetch), read)
        local err = faulted(methods, unflushed("seek"), function()
          local ok, out, failure = pcall(h.save, h, file, { keepPartial = true })
          if ok then return failure end
          return out
        end)
        local saved = exists(file)
        local intact = saved and slurp(file) == FULL
        local verified = ((h:info() or {}).digest or {}).verified == true
        assert.is_false(saved, "the destination was saved" ..
          (intact and "" or ", and it differs from what was sent") ..
          (verified and ", its digest verified" or ""))
        assert.are.equal("binary_path_refused", code_of(err), text_of(err))
        assert.is_nil(err.resume, "the error carries a token from " ..
          tostring(err.resume and err.resume.offset))
        assert.is_nil(h:token(), "the client holds a token for the slot")
        assert.are.same({}, partials(dir), "a partial is left beside the destination")
      end)

      add("H44: a partial whose flush fails is not kept", function()
        local dir = tmpdir()
        local file = dir .. "/f.bin"
        local _, fetch = scripted(function() return quarters(nil, nil, RSIZE // 2) end)
        local _, h = handle(via(fetch, { attempts = 1 }), read)
        local err = faulted(methods, unflushed("flush"), function()
          return refused(function() return h:save(file, { keepPartial = true }) end)
        end)
        assert.are.equal("binary_truncated", code_of(err), text_of(err))
        local token = err.resume
        assert.is_nil(token, token and "the error carries a token from " ..
          tostring(token.offset) .. ", and its partial holds " ..
          #slurp(dir .. "/" .. token.part) .. " bytes")
        assert.is_nil(h:token(), "the client holds a token for the slot")
        assert.are.same({}, partials(dir), "a partial is left beside the destination")
        assert.is_false(exists(file), "the destination was written")
      end)

      add("H44: a restart whose truncation fails lets its answer go", function()
        local dir = tmpdir()
        local seen = {}
        local calls, fetch = scripted(function(_, _, n)
          if n == 1 then return cut(5000) end
          return quarters('"k2"', seen)
        end)
        local _, h = handle(via(fetch), read)
        local err = faulted(io, { open = stuck }, function()
          return refused(function() return h:save(dir .. "/g.bin", { keepPartial = true }) end)
        end)
        assert.are.equal("binary_path_refused", code_of(err), text_of(err))
        assert.are.equal(2, #calls)
        local released = seen.cancelled or 0
        assert.are.equal(1, released, "the restart's answer was let go " .. released .. " time(s)")
        assert.are.same({}, partials(dir), "a partial is left beside the destination")
        assert.is_nil(h:token(), "the client holds a token for the slot")
      end)

      if has("digest") then
        add("H44: a resume whose partial cannot be re-read lets its answer go", function()
          local k = kept()
          local seen = {}
          local armed = false
          local _, fetch = scripted(function()
            armed = true
            local r = rest(5000, { ["repr-digest"] = sha("sha-256", FULL) })
            r.cancel = function() seen.cancelled = (seen.cancelled or 0) + 1 end
            return r
          end)
          local function unreadable(real)
            return function(f, ...)
              if armed then return nil, "Input/output error", 5 end
              return real(f, ...)
            end
          end
          local _, h = handle(via(fetch), read)
          faulted(methods, { read = unreadable }, function()
            return refused(function() return h:save(k.file, { resume = k.token }) end)
          end)
          local released = seen.cancelled or 0
          assert.are.equal(1, released, "the continuation was let go " .. released .. " time(s)")
        end)
      end

      -- Lua has no sync: a partial is committed by its flush and its close.
      add("H45: a save whose final sync or close fails places nothing", function()
        local function failing(call, save)
          local written = {}
          return faulted(methods, {
            write = function(real)
              return function(f, ...)
                written[f] = true
                return real(f, ...)
              end
            end,
            [call] = function(real)
              return function(f, ...)
                if not written[f] then return real(f, ...) end
                -- A close that fails has still let its handle go.
                if call == "close" then real(f, ...) end
                return nil, "Input/output error", 5
              end
            end,
          }, function() return refused(save) end)
        end
        for _, call in ipairs({ "flush", "close" }) do
          local dir = tmpdir()
          local file = dir .. "/c.bin"
          local _, fetch = scripted(function() return quarters() end)
          local _, h = handle(via(fetch), read)
          local err = failing(call, function() return h:save(file) end)
          assert.are.equal("binary_path_refused", code_of(err), call .. ": " .. text_of(err))
          assert.is_false(exists(file), call .. ": the destination was written")
          assert.are.same({}, partials(dir), call .. ": a partial is left beside the destination")
        end
        local k = kept()
        local _, fetch = scripted(function() return rest(5000) end)
        local _, h = handle(via(fetch), read)
        local err = failing("close", function() return h:save(k.file, { resume = k.token }) end)
        assert.are.equal("binary_path_refused", code_of(err), "resumed: " .. text_of(err))
        assert.is_false(exists(k.file), "resumed: the destination was written")
        assert.are.same({}, partials(k.dir), "resumed: a partial is left beside the destination")
      end)

      -- Every answer the loop leaves behind is let go once: a cut one before
      -- the rest is asked for, a refused continuation as it fails, an aborted
      -- one where the signal stopped it.
      add("every answer the loop leaves is let go once, a broken one before the rest is asked for", function()
        local head = 5000
        local dir = tmpdir()
        local problems = {}
        local function expect(good, what)
          if not good then problems[#problems + 1] = what end
        end
        -- A body that gives its pieces in turn, a function called for its
        -- piece, and its cancels counted.
        local function let(...)
          local pieces = { ... }
          return { cancelled = 0 }, function()
            local piece = table.remove(pieces, 1)
            if type(piece) == "function" then return piece() end
            return piece
          end
        end
        local function whole(seen, body)
          return reply(200, typed({ etag = '"k1"', ["content-length"] = RSIZE }), body, seen)
        end
        local function from(first, seen, body)
          local answer = rest(first, nil, body)
          answer.cancel = function() seen.cancelled = seen.cancelled + 1 end
          return answer
        end
        local function reset() return nil, "connection reset" end
        local function asked(seen) return "[" .. table.concat(seen, ", ") .. "]" end

        local one, onebody = let(FULL:sub(1, head), reset)
        local two, twobody = let(FULL:sub(head + 1, 2 * head), reset)
        local three, threebody = let(FULL:sub(2 * head + 1))
        local seen = {}
        local _, twice = scripted(function(_, _, n)
          if n == 1 then return whole(one, onebody) end
          seen[#seen + 1] = (n == 2 and one or two).cancelled
          if n == 2 then return from(head, two, twobody) end
          return from(2 * head, three, threebody)
        end)
        local _, h = handle(via(twice), read)
        assert(h:save(dir .. "/cut.bin"))
        assert.are.equal(FULL, slurp(dir .. "/cut.bin"), "the cut file is not the whole")
        expect(asked(seen) == "[1, 1]", "cut: released before each ask " .. asked(seen))
        expect(one.cancelled == 1 and two.cancelled == 1 and three.cancelled == 1,
          "cut: released " .. one.cancelled .. ", " .. two.cancelled .. ", " .. three.cancelled)

        local four, fourbody = let(FULL:sub(1, head), reset)
        local five, fivebody = let(FULL:sub(head + 2))
        local _, refusing = scripted(function(_, _, n)
          if n == 1 then return whole(four, fourbody) end
          return from(head + 1, five, fivebody)
        end)
        local _, rh = handle(via(refusing), read)
        assert.are.equal("binary_truncated", code_of(refused(function() return rh:save(dir .. "/refused.bin") end)))
        expect(four.cancelled == 1 and five.cancelled == 1,
          "refused: released " .. four.cancelled .. ", " .. five.cancelled)

        local six, sixbody = let(FULL:sub(1, head), FULL:sub(head + 1))
        local stopped = false
        local _, aborting = scripted(function() return whole(six, sixbody) end)
        local _, ah = handle(via(aborting), read)
        assert.are.equal("request_aborted", code_of(refused(function()
          return ah:save(dir .. "/aborted.bin", nil, {
            signal = function() return stopped end,
            progress = function() stopped = true end,
          })
        end)))
        expect(six.cancelled == 1, "aborted: released " .. six.cancelled)

        -- A supplied fetch cannot be interrupted, so the stalled body times
        -- out as a socket's read does at the idle limit.
        local seven, sevenbody = let(FULL:sub(1, head), function()
          require("socket").sleep(0.2)
          return nil, "timeout"
        end)
        local eight, eightbody = let(FULL:sub(head + 1))
        local stall_seen = {}
        local _, stalling = scripted(function(_, _, n)
          if n == 1 then return whole(seven, sevenbody) end
          stall_seen[#stall_seen + 1] = seven.cancelled
          return from(head, eight, eightbody)
        end)
        local _, sh = handle(via(stalling, { idle = 200 }), read)
        assert(sh:save(dir .. "/stall.bin"))
        assert.are.equal(FULL, slurp(dir .. "/stall.bin"), "the stalled file is not the whole")
        expect(asked(stall_seen) == "[1]" and seven.cancelled == 1 and eight.cancelled == 1,
          "stall: at ask " .. asked(stall_seen) .. ", released " .. seven.cancelled .. ", " .. eight.cancelled)

        local nine, ninebody = let(FULL:sub(1, head))
        local ten, tenbody = let(FULL:sub(head + 1))
        local short_seen = {}
        local _, ending = scripted(function(_, _, n)
          if n == 1 then return whole(nine, ninebody) end
          short_seen[#short_seen + 1] = nine.cancelled
          return from(head, ten, tenbody)
        end)
        local _, eh = handle(via(ending), read)
        assert(eh:save(dir .. "/short.bin"))
        assert.are.equal(FULL, slurp(dir .. "/short.bin"), "the short file is not the whole")
        expect(asked(short_seen) == "[1]" and nine.cancelled == 1 and ten.cancelled == 1,
          "short: at ask " .. asked(short_seen) .. ", released " .. nine.cancelled .. ", " .. ten.cancelled)
        assert.are.same({}, problems, table.concat(problems, "; "))
      end)

      -- A transport of the caller's may return an answer and an error at once.
      for _, first in ipairs({ false, true }) do
        add(first and "H46: an answer returned beside an error to a save's first request is let go"
          or "H46: an answer returned beside an error is let go", function()
          local function beside_error(seen)
            local asked = 0
            local fetch = function()
              asked = asked + 1
              if not first and asked == 1 then return cut(5000), nil end
              local answer = nil
              if seen ~= nil and first then
                answer = reply(200, typed({ etag = '"k1"', ["content-length"] = RSIZE }), FULL, seen)
              elseif seen ~= nil then
                answer = rest(5000)
                answer.cancel = function() seen.cancelled = seen.cancelled + 1 end
              end
              return answer, "read: connection reset by peer"
            end
            local _, h = handle(via(fetch, { attempts = 2 }, nil, ONCE), read)
            local err = refused(function() return h:save(tmpdir() .. "/e.bin") end)
            return asked, err
          end
          local function failure(err) return code_of(err) .. ": " .. msg_of(err) end
          local _, alone = beside_error(nil)
          local seen = { cancelled = 0 }
          local asked, err = beside_error(seen)
          assert.are.equal(first and 1 or 2, asked, asked .. " request(s)")
          assert.are.equal(failure(alone), failure(err), "the save failed otherwise than with the error alone")
          assert.are.equal(1, seen.cancelled,
            "the answer returned beside the error was let go " .. seen.cancelled .. " time(s)")
        end)
      end
    end
  end

  if read ~= nil and has("stream") then
    -- A file handle is committed by its flush. A table cannot stand in for
    -- one, so a real handle's own write or flush fails.
    add("H45: a stream sink whose final flush fails fails the transfer", function()
      local methods = getmetatable(io.stdout).__index
      local function piped(call)
        local f = io.tmpfile()
        local real = methods[call]
        methods[call] = function(g, ...)
          if g == f then return nil, "No space left on device", 28 end
          return real(g, ...)
        end
        local _, fetch = scripted(function() return reply(200, typed(), FILE) end)
        local _, h = handle(via(fetch), read)
        local ok, err = pcall(refused, function() return h:pipe(f) end)
        methods[call] = real
        local size = f:seek("end")
        f:close()
        if not ok then error(err, 0) end
        return err, size
      end
      local wrote = piped("write")
      local flushed, size = piped("flush")
      assert.are.equal(#FILE, size, "the flush came before the last write")
      -- Each assert names its own line.
      local function unplaced(err) return (msg_of(err):gsub("%S+%.lua:%d+: ", "", 1)) end
      assert.are.same({ code_of(wrote), unplaced(wrote) }, { code_of(flushed), unplaced(flushed) })
    end)
  end

  if write ~= nil then
    local function drained() return scripted(function() return json_reply() end, true) end

    if has("fs") then
      add("H8: a path source removed after it was made fails naming no path", function()
        local dir = tmpdir()
        local src = dir .. "/secret-source-name.wav"
        spew(src, FILE)
        local _, fetch = drained()
        local c = via(fetch)
        local source = c.binary.path(src)
        os.remove(src)
        local _, h = handle(c, write)
        local err = refused(function() return h:put(source) end)
        assert.are.equal("binary_source_refused", code_of(err), msg_of(err))
        local text = text_of(err)
        assert.is_nil(text:find(dir, 1, true), text)
        assert.is_nil(text:find("secret-source-name", 1, true), text)
      end)

      add("H37: a path source replaced by a FIFO is refused, without blocking", function()
        local dir = tmpdir()
        local src = dir .. "/src.bin"
        local _, fetch = drained()
        local c = via(fetch)
        spew(src, FILE)
        local fifo = c.binary.path(src)
        os.remove(src)
        if mkfifo(src) then
          local _, h = handle(c, write)
          assert.are.equal("binary_source_refused", code_of(refused(function() return h:put(fifo) end)))
        else
          print("H37: this platform makes no FIFO")
        end
      end)

      add("an empty file that has grown when it is sent again is refused", function()
        local src = tmpdir() .. "/grown.bin"
        spew(src, "")
        local calls, fetch = scripted(function()
          spew(src, "late")
          return reply(307, { location = "/moved" })
        end)
        local c = via(fetch)
        local source = c.binary.path(src)
        local _, h = handle(c, write)
        assert.are.equal("binary_source_refused", code_of(refused(function() return h:put(source) end)))
        assert.are.equal(1, #calls)
      end)
    end

    if has("stream") then
      add("a stream source declaring more bytes than it yields, or fewer, is refused", function()
        for _, size in ipairs({ 10, 3 }) do
          local _, fetch = drained()
          local c = via(fetch)
          local once = string.rep("\0", 5)
          local source = c.binary.stream(function() local x = once once = nil return x end, { size = size })
          local _, h = handle(c, write)
          assert.are.equal("binary_source_refused", code_of(refused(function() return h:put(source) end)),
            "size " .. size)
        end
      end)

      add("a stream that declares no bytes and gives some sends nothing", function()
        local calls = 0
        local c = via(function()
          calls = calls + 1
          return json_reply()
        end)
        local pieces = { "abc" }
        local source = c.binary.stream(function() return table.remove(pieces) end, { size = 0 })
        local _, h = handle(c, write)
        assert.are.equal("binary_source_refused", code_of(refused(function() return h:put(source) end)))
        assert.are.equal(0, calls)
      end)

      add("a stream longer than it declares gives no request the whole of that length", function()
        local got = 0
        local c = via(function(_, def)
          while true do
            local piece, err = def.body()
            if piece == nil then
              if err ~= nil then return nil, err end
              return json_reply()
            end
            got = got + #piece
          end
        end)
        local pieces = { "abc", "de" }
        local source = c.binary.stream(function() return table.remove(pieces, 1) end, { size = 3 })
        local _, h = handle(c, write)
        assert.are.equal("binary_source_refused", code_of(refused(function() return h:put(source) end)))
        assert.is_true(got < 3, got .. " of the 3 bytes went")
      end)

      add("H8: a stream source that fails while it is sent is refused, without its message", function()
        local _, fetch = drained()
        local c = via(fetch)
        local n = 0
        local source = c.binary.stream(function()
          n = n + 1
          if n > 1 then error("SOURCE-SECRET /local/y", 0) end
          return "abc"
        end)
        local _, h = handle(c, write)
        local err = refused(function() return h:put(source) end)
        assert.are.equal("binary_source_refused", code_of(err), msg_of(err))
        assert.is_nil(text_of(err):find("SOURCE-SECRET", 1, true))
      end)

      add("H15: an upload answered early releases its stream source", function()
        local _, fetch = scripted(function() return reply(413, { ["content-type"] = "application/json" }, "{}") end)
        local c = via(fetch)
        local fh = io.tmpfile()
        fh:write(string.rep("\0", 100000))
        fh:seek("set", 0)
        local source = c.binary.stream(fh)
        local _, h = handle(c, write)
        assert.are.equal(413, refused(function() return h:put(source) end).status)
        assert.are.equal("closed file", io.type(fh))
      end)

      add("H19: a slow transport holds the upload back", function()
        local produced, seen = 0, -1
        local _, fetch = scripted(function(_, def)
          def.body()
          def.body()
          seen = produced
          return reply(413, { ["content-type"] = "application/json" }, "{}")
        end)
        local c = via(fetch)
        local source = c.binary.stream(function() produced = produced + 1 return string.rep("\0", 1024) end)
        local _, h = handle(c, write)
        refused(function() return h:put(source) end)
        assert.is_true(0 <= seen and seen <= 2 + 3, "produced " .. seen)
      end)
    end

    add("an upload that is answered 202 is done, whatever the answer says to ask", function()
      local calls, fetch = scripted(function()
        return reply(202, { ["content-type"] = "application/json", ["retry-after"] = "0" }, "{}")
      end, true)
      local ent, h = handle(via(fetch), write)
      assert.is_true(ent == assert(h:put(FILE)))
      assert.are.same({ 1, 202 }, { #calls, h:info().status })
    end)

    add("H22 B10: a progress callback that errors never changes a put; info() has the bytes sent", function()
      local _, fetch = drained()
      local c = via(fetch)
      local _, h = handle(c, write)
      local calls = 0
      local function progress() calls = calls + 1 error("CALLER-CALLBACK") end
      assert(h:put(string.rep("\0", 300), nil, { progress = progress }))
      assert.are.equal(300, h:info().size)
      assert.is_true(0 < calls)
      if has("stream") then
        local once = string.rep("\0", 400)
        assert(h:put(c.binary.stream(function() local x = once once = nil return x end, { size = 400 }), nil,
          { progress = progress }))
        assert.are.equal(400, h:info().size)
      end
    end)
  end

  if multi ~= nil then
    add("H21: a multipart create answered 302 is refused; a 303 is followed", function()
      local field
      for _, f in ipairs(multi.point.body.fields) do if f.binary == true and field == nil then field = f end end
      local action = action_of(multi.point)
      local function data(c)
        local d = params(multi.point)
        if action ~= nil then d["$action"] = action end
        d[field.name] = c.binary.bytes(FILE)
        return d
      end
      for _, status in ipairs({ 302, 301 }) do
        local _, fetch = scripted(function(_, def) return def.method == "POST"
          and reply(status, { location = "/elsewhere" }, "") or json_reply('{"id":"p1"}') end, true)
        local c = via(fetch)
        local ent = c[multi.accessor](c)
        assert.are.equal("binary_redirect_refused", code_of(refused(function()
          return ent[multi.op](ent, data(c)) end)), tostring(status))
      end
      local calls, fetch = scripted(function(_, def) return def.method == "POST"
        and reply(303, { location = "/done" }, "") or json_reply('{"id":"p1"}') end, true)
      local c = via(fetch)
      local ent = c[multi.accessor](c)
      assert(ent[multi.op](ent, data(c)))
      assert.are.same({ "POST", "GET" }, { calls[1].def.method, calls[2] and calls[2].def.method })
    end)
  end

  local function featured(name)
    local ok, f = pcall(function() return require("features")[name] end)
    return ok and f ~= nil
  end
  if read ~= nil and has("stream") and featured("metrics") and featured("audit") then
    add("A6: a stream() is recorded as handed over, with no byte count", function()
      local _, fetch = scripted(function() return reply(200, typed({ ["content-length"] = #FILE }), FILE) end)
      local c = sdk.new(runner.at_path({ base = "http://api.test", auth = { active = false }, system = { fetch = fetch },
        feature = { binary = { active = true }, metrics = { active = true }, audit = { active = true } } }))
      local _, h = handle(c, read)
      local reader = assert(h:stream())
      local size = 0
      while true do
        local chunk = reader:read()
        if chunk == nil then break end
        size = size + #chunk
      end
      assert.are.equal(#FILE, size)
      local records = rawget(c, "_audit").records
      assert.is_nil(rawget(c, "_metrics").total.bytes)
      assert.is_true(records[#records].streamed == true)
      assert.is_nil(records[#records].bytes)
      assert.are.equal(FILE, assert(h:bytes()))
      assert.are.same({ read = #FILE, written = 0 }, rawget(c, "_metrics").total.bytes)
      assert.are.equal(#FILE, records[#records].bytes)
      assert.is_nil(records[#records].streamed)
    end)
  end
  return out
end


local function transport_cases(listener)
  local out = {}
  local function add(name, run) out[#out + 1] = { name = name, run = run } end
  local read = FOUND.read[1]
  local write = FOUND.write[1]
  local multi = FOUND.multipart[1]
  local media = read ~= nil and read.point.response.media or "application/octet-stream"
  local FILE = "FILE-" .. string.rep("y", 995)
  local function typed(extra)
    local h = { ["content-type"] = media }
    for k, v in pairs(extra or {}) do h[k] = v end
    return h
  end

  if read ~= nil then
    if has("stream") then
      add("H23: a body closed early under a slow reader fails the call, not the process", function()
        local socket = require("socket")
        set_fault("early")
        local took = 0
        local _, h = handle(client(listener), read)
        local err = refused(function() return h:pipe(function(chunk)
          took = took + #chunk
          socket.sleep(0.015)
        end) end)
        assert.are.equal("binary_truncated", code_of(err), msg_of(err))
        assert.is_true(0 < took and took <= 200000, "took " .. took)
      end)
    end

    if has("fs") then
      add("H23: a body closed early fails a save and leaves nothing behind", function()
        set_fault("early")
        local dir = tmpdir()
        local _, h = handle(client(listener, { attempts = 1 }), read)
        assert.are.equal("binary_truncated", code_of(refused(function() return h:save(dir .. "/early.bin") end)))
        assert.are.same({}, listing(dir))
      end)

      if has("resume") then
        add("H23: a body closed early is asked again from where it stopped, and completes", function()
          set_fault("early")
          local file = tmpdir() .. "/resumed.bin"
          local _, h = handle(client(listener), read)
          assert(h:save(file))
          local asked = arrivals()
          assert.are.equal(2, #asked)
          assert.is_nil(asked[1].headers.range)
          local at = tonumber((asked[2].headers.range or ""):match("^bytes=(%d+)%-"))
          assert.is_true(at ~= nil and 0 < at and at <= 200000, tostring(asked[2].headers.range))
          assert.is_true(string.rep(file_for(url_of(read.point)), 16) == slurp(file), "the file is not whole")
        end)
      end
    end

    add("a refusal keeps its status and a redirect is followed, whatever becomes of their text", function()
      local socket = require("socket")
      set_fault("odd", media)
      local function reads(path, limit)
        local _, h = handle(client(listener .. path, { connect = limit, idle = limit }), read)
        return h:bytes()
      end
      local function says(of, run, why)
        local err = refused(run)
        local body = type(err) == "table" and err.result and err.result.body
        assert.are.same({ "request_status", 403, why },
          { code_of(err), err.status, type(body) == "table" and body.why or nil }, of .. ": " .. msg_of(err))
      end
      for _, case in ipairs({ { "/open", "held" }, { "/cut", "held" }, { "/coded", "held" }, { "/false", nil } }) do
        says(case[1], function() return reads(case[1], 1000) end, case[2])
      end
      local pulls = 0
      local _, supplied = handle(via(function()
        return reply(403, { ["content-type"] = "application/json" }, function()
          pulls = pulls + 1
          return pulls == 1 and '{"why":"held"}' or error("cut")
        end)
      end), read)
      says("a supplied fetch", function() return supplied:bytes() end, "held")
      local began = socket.gettime()
      assert.are.equal("FILE", (reads("/moved", 20000)))
      assert.is_true(socket.gettime() - began < 10, "after " .. socket.gettime() - began)
    end)

    add("H28: a suffix range is answered whole, or refused", function()
      local _, short = scripted(function() return reply(206, typed({ ["content-range"] = "bytes 998-999/1000",
        ["content-length"] = 2 }), FILE:sub(1, 2)) end)
      local _, sh = handle(via(short), read)
      assert.are.equal("binary_truncated", code_of(refused(function() return sh:bytes({ range = { last = 100 } }) end)))
      local _, whole = scripted(function() return reply(206, typed({ ["content-range"] = "bytes 0-69/70",
        ["content-length"] = 70 }), FILE:sub(1, 70)) end)
      local _, wh = handle(via(whole), read)
      assert.are.equal(FILE:sub(1, 70), assert(wh:bytes({ range = { last = 100 } })))
    end)

    if has("stream") then
      add("H30: the idle limit times the network, not a reader that waits", function()
        local socket = require("socket")
        -- Each reader waits once, half as long again as the limit: the reader
        -- after its first chunk and the unread stream wait while the sink does.
        local opts = { idle = 1000 }
        local wait = 1.5
        local _, h = handle(client(listener, opts), read)
        local reader = assert(h:stream())
        local _, uh = handle(client(listener, opts), read)
        local unread = assert(uh:stream())
        local got = #(reader:read() or "")
        local piped = 0
        local _, ph = handle(client(listener, opts), read)
        assert(ph:pipe(function(chunk)
          if piped == 0 then socket.sleep(wait) end
          piped = piped + #chunk
        end))
        while true do
          local chunk = reader:read()
          if chunk == nil then break end
          got = got + #chunk
        end
        local late = 0
        while true do
          local chunk = unread:read()
          if chunk == nil then break end
          late = late + #chunk
        end
        assert.are.equal(SIZE, got)
        assert.are.equal(SIZE, piped)
        assert.are.equal(SIZE, late)
      end)
    end

    local fok, features = pcall(require, "features")
    if fok and type(features) == "table" and features.netsim ~= nil then
      add("H38: a simulated body fault touches a transfer and nothing else", function()
        local body = '{"id":"p1","pad":"' .. string.rep("z", 40) .. '"}'
        local _, fetch = scripted(function(url)
          if url:match("/plain$") then
            local r = reply(200, { ["content-type"] = "application/json" }, body)
            r.json = function() return json.decode(body) end
            return r
          end
          return reply(200, typed(), FILE)
        end)
        local c = sdk.new(runner.at_path({ base = "http://api.test", auth = { active = false }, system = { fetch = fetch },
          feature = { binary = { active = true },
            netsim = { active = true, body = { cut = { after = 10 }, corrupt = { at = 2 } } } } }))
        local plain = c:direct({ path = "/plain" })
        assert.is_true(plain.ok)
        assert.are.same({ id = "p1", pad = string.rep("z", 40) }, plain.data)
        local _, h = handle(c, read)
        assert.are.equal("binary_truncated", code_of(refused(function() return h:bytes() end)))
        local _, again = handle(c, read)
        assert.are.equal(FILE, assert(again:bytes()))
      end)
    end

    add("A11: a redirect's body is released, followed or refused", function()
      local released = {}
      local function hopping(name, location)
        local r = reply(302, { location = location }, "x")
        r.cancel = function() released[name] = true end
        return r
      end
      local _, hop = scripted(function(url) return url:match("/g$") and reply(200, typed(), FILE)
        or hopping("hop", "/g") end)
      local _, hh = handle(via(hop), read)
      assert.are.equal(FILE, assert(hh:bytes()))
      local _, away = scripted(function() return hopping("away", "http://elsewhere.test/f") end)
      local _, ah = handle(via(away), read)
      assert.are.equal("binary_redirect_refused", code_of(refused(function() return ah:bytes() end)))
      assert.is_true(released.hop == true and released.away == true)
    end)
  end

  -- A request that carries a file follows a 307 or 308 by the upload rule, or
  -- fails; the redirect is never its answer.
  local function redirected(send, mtype)
    for _, status in ipairs({ 307, 308 }) do
      local near, fetch = scripted(function(url) return url:match("/moved$") and reply(200,
        { ["content-type"] = "application/json" }, '{"id":"p1"}') or reply(status, { location = "/moved" }, "") end,
        true)
      local c = via(fetch)
      assert(send(c, function(s)
        if not has("fs") then return s.binary.bytes(FILE, { type = mtype }) end
        local dir = tmpdir()
        spew(dir .. "/up.bin", FILE)
        return s.binary.path(dir .. "/up.bin", { type = mtype })
      end))
      assert.are.equal(2, #near, status .. ": two requests")
      assert.are.equal("http://api.test/moved", near[2].url)
      assert.are.equal(near[1].size, near[2].size)
      assert.is_true(#FILE <= near[2].size)
      for _, location in ipairs({ "https://elsewhere.test/moved", false }) do
        local far, ffetch = scripted(function() return reply(status, location and { location = location } or {}, "") end,
          true)
        local err = refused(function() return send(via(ffetch), function(s)
          return s.binary.bytes(FILE, { type = mtype }) end) end)
        assert.are.equal("binary_redirect_refused", code_of(err), status .. " " .. tostring(location))
        assert.are.equal(1, #far)
      end
    end
  end

  if multi ~= nil then
    add("H34: a multipart create answered 307 or 308 follows by the upload rule, or fails", function()
      local field
      for _, f in ipairs(multi.point.body.fields) do if f.binary == true and field == nil then field = f end end
      local action = action_of(multi.point)
      redirected(function(c, source)
        local d = params(multi.point)
        if action ~= nil then d["$action"] = action end
        d[field.name] = source(c)
        local ent = c[multi.accessor](c)
        return ent[multi.op](ent, d)
      end, field.media or "application/octet-stream")
    end)
  end

  local own = takes_any()
  if own ~= nil then
    -- A project may start retry for every client, which asks again after an error.
    local function putting(base, opts, more)
      local features = { retry = { active = false } }
      for k, v in pairs(more or {}) do features[k] = v end
      local c = client(base, opts, nil, features)
      return c, function(source)
        local _, h = handle(c, own)
        return h:put(source)
      end
    end

    add("an upload from memory runs on past the connect limit while it moves", function()
      local bytes = string.sub(string.rep("0123456789abcde", 14000), 1, 200000)
      set_fault("late")
      local _, put = putting(listener, { connect = 1000, idle = 20000 })
      assert(put(bytes))
      local came = arrivals()[1]
      assert.are.equal("200000", came.headers["content-length"])
      assert.is_true(bytes == came.body, "its bytes")
      _, put = putting(listener, { connect = 20000, idle = 300 })
      local err = refused(function() return put(bytes) end)
      assert.are.same({ "timeout", { kind = "idle", ms = 300 } }, { code_of(err), err.timeout }, msg_of(err))
    end)

    add("an upload from memory ends with its caller's signal", function()
      set_fault("slowly")
      local socket = require("socket")
      local large, came, ends = string.rep("x", 1 << 24), nil, socket.gettime() + 20
      local function said()
        came = {}
        for line in io.lines(CTL .. "/arrivals") do came[#came + 1] = tonumber(line) end
        return #came
      end
      local _, h = handle(client(listener, {}, nil, { retry = { active = false } }), own)
      local err = refused(function() return h:put(large, nil, { signal = function() return said() > 0 end }) end)
      assert.are.equal("request_aborted", code_of(err), msg_of(err))
      while said() < 2 and socket.gettime() < ends do socket.sleep(0.05) end
      assert.is_true(came[2] < #large, tostring(came[2]) .. " bytes arrived")
    end)

    if pcall(require, "ssl") then
      add("a connection that is never made ends at the connect limit", function()
        local mute = string.gsub(listener, "^http:", "https:")
        for _, on in ipairs({ {}, { "timeout" }, { "retry", "timeout" } }) do
          local more = {}
          for _, name in ipairs(on) do
            more[name] = support.featured(name) and { active = true } or nil
          end
          local c, put = putting(mute, { connect = 300, idle = 20000 }, more)
          local sources = { "FILE", has("stream") and c.binary.stream(function() return nil end, { size = 4 }) or nil }
          for _, source in ipairs(sources) do
            local err = refused(function() return put(source) end)
            assert.are.same({ "timeout", { kind = "connect", ms = 300 } }, { code_of(err), err.timeout }, msg_of(err))
          end
        end
      end)
    end
  end

  if write ~= nil then
    add("H34: a plain operation sending a file as $body follows a 307 or 308 by the upload rule, or fails", function()
      local action = action_of(write.point)
      redirected(function(c, source)
        local d = params(write.point)
        if action ~= nil then d["$action"] = action end
        d["$body"] = source(c)
        local ent = c[write.accessor](c)
        return ent[write.op](ent, d)
      end, write.point.body.media or "application/octet-stream")
    end)
  end
  return out
end


describe("binary: store", function()
  if lacking("store ", READ) then
    return
  end
  local STORE = store_cases()
  local ran, failed = 0, 0

  teardown(function()
    say("binary: store ran " .. ran .. " case(s), " .. failed .. " failed")
  end)

  for _, kase in ipairs(STORE) do
    it(kase.name, function()
      ran = ran + 1
      local ok, err = pcall(kase.run)
      if not ok then
        failed = failed + 1
        error(err, 0)
      end
    end)
  end
end)


-- Each call through a slot's handle takes the query, header and cookie
-- arguments of its endpoint from the entity's match. The transport is scripted:
-- it keeps what each request carried of them.

local ARGFILE = "FILE-" .. string.rep("z", 995)

-- A value of its own for the nth argument, where its type is a plain one.
local function plain_value(arg, n)
  local kind = string.gsub(tostring(arg.type), "[^A-Z]", "")
  if kind == "STRING" or kind == "ANY" then return "a" .. n end
  if kind == "INTEGER" or kind == "NUMBER" then return 10 + n end
  if kind == "BOOLEAN" then return true end
  return nil
end


-- The arguments an endpoint takes outside its path that hold one plain value,
-- each by a name no other one has.
local function slot_args(point)
  local out, named = {}, {}
  for _, arg in ipairs(declared(point, "params", "query", "header", "cookie")) do
    named[arg.name] = (named[arg.name] or 0) + 1
  end
  for _, kind in ipairs({ "query", "header", "cookie" }) do
    for _, arg in ipairs(declared(point, kind)) do
      local wire = arg.orig or arg.name
      local value = plain_value(arg, #out)
      if value ~= nil and named[arg.name] == 1 and not (kind == "header" and SET_HEADERS[ascii.lower(wire)]) then
        out[#out + 1] = { kind = kind, name = arg.name, wire = wire, value = value,
          needed = selects(point, arg.name) }
      end
    end
  end
  return out
end


local function picked(args, when)
  local out = {}
  for _, arg in ipairs(args) do
    if when(arg) then out[#out + 1] = arg end
  end
  return out
end


-- The arguments, with another value for each, or for each of one kind.
local function changed(args, kind)
  local out = {}
  for i, arg in ipairs(args) do
    local value = arg.value
    if kind == nil or kind == arg.kind then
      if type(value) == "number" then value = value + 100 end
      if type(value) == "string" then value = value .. "x" end
    end
    out[i] = { kind = arg.kind, name = arg.name, wire = arg.wire, value = value, needed = arg.needed }
  end
  return out
end


local function naming(match, args)
  for _, arg in ipairs(args) do match[arg.name] = arg.value end
  return match
end


local function cased(kind, name)
  return kind == "header" and ascii.lower(name) or name
end


-- What a request carries under any name of these arguments, and what it is to.
local function carried(url, headers, args)
  local out = {}
  local function note(kind, name, value)
    if kind == "header" and SET_HEADERS[ascii.lower(name)] then return end
    local known = picked(args, function(arg)
      return cased(kind, name) == cased(kind, arg.name) or cased(kind, name) == cased(kind, arg.wire)
    end)
    if #known > 0 then
      out[#out + 1] = kind .. " " .. cased(kind, name) .. "=" .. value
    end
  end
  for name, value in string.gmatch(string.match(url, "%?([^#]*)") or "", "([^&=]+)=([^&]*)") do
    note("query", (string.gsub(name, "%%(%x%x)", unhex)), (string.gsub(value, "%%(%x%x)", unhex)))
  end
  for name, value in pairs(headers or {}) do
    note("header", name, tostring(value))
    if ascii.lower(name) == "cookie" then
      for cookie, held in string.gmatch(tostring(value), "([^;= ]+)=([^;]*)") do
        note("cookie", cookie, held)
      end
    end
  end
  table.sort(out, ascii.less)
  return out
end


local function expected(args)
  local out = {}
  for i, arg in ipairs(args) do
    out[i] = arg.kind .. " " .. cased(arg.kind, arg.wire) .. "=" .. tostring(arg.value)
  end
  table.sort(out, ascii.less)
  return out
end


local function repeated(times, args)
  local out = {}
  for i = 1, times do out[i] = expected(args) end
  return out
end


-- The slot's handle on an entity that holds `match` alone, and what each
-- request carried. A read is cut short once at `cut`, or answered by a record.
local function argued(slot, args, match, with)
  with = with or {}
  local reads, cut = slot.op == "load", with.cut
  local calls, fetch = scripted(function(_, def)
    if with.record or not reads then
      return { status = 200, statusText = "OK", headers = { ["content-type"] = "application/json" },
        json = function() return { id = "p1" } end, body = '{"id":"p1"}' }
    end
    local first, last = string.match(header_of(def.headers, "range"), "^bytes=(%d+)%-(%d+)$")
    local start = tonumber(first or 0)
    local part = ARGFILE:sub(start + 1, tonumber(last or #ARGFILE - 1) + 1)
    local headers = { ["content-type"] = slot.point.response.media or "application/octet-stream",
      ["content-length"] = #part, etag = ETAG }
    if first ~= nil then
      headers["content-range"] = "bytes " .. start .. "-" .. (start + #part - 1) .. "/" .. #ARGFILE
    end
    local body = part:sub(1, cut or #part)
    cut = nil
    return reply(first ~= nil and 206 or 200, headers, body)
  end, true)
  local c = client("http://api.test", with.opts, { params = with.params, system = { fetch = fetch } }, with.feature)
  local ent = c[slot.accessor](c)
  ent:match_set(match)
  local h = slot.slot == "" and ent:binary() or ent:binary(slot.slot)
  local function sent()
    local out = {}
    for i, one in ipairs(calls) do out[i] = carried(one.url, one.def.headers, args) end
    return out
  end
  local function ask(ctrl)
    if reads then return h:bytes(nil, ctrl) end
    return h:put(c.binary.bytes(ARGFILE), nil, ctrl)
  end
  local function call(ctrl) return assert(ask(ctrl)) end
  return sent, ent, h, call, ask
end


-- None where another endpoint of the operation serves the slot too.
local function argument_cases(slot)
  local out = {}
  local args = slot_args(slot.point)
  local ops = CONFIG.entity[slot.entity].op
  local points = ops[slot.op].points
  local serving = picked(points, function(point) return slot.slot == (action_of(point) or "") end)
  if #args == 0 or #serving ~= 1 then
    return out
  end
  local label = slot.entity .. "." .. slot.op .. ":" .. (slot.slot == "" and "(unnamed)" or slot.slot) .. ": "
  local function add(name, run) out[#out + 1] = { name = label .. name, run = run } end
  local function matching(given) return naming(held(slot), given) end
  local reads = slot.op == "load"
  local needed = picked(args, function(arg) return arg.needed end)
  local header = picked(args, function(arg) return arg.kind == "header" end)[1]
  -- The client's params are strings and numbers.
  local query = picked(args, function(arg) return arg.kind == "query" and arg.value ~= true end)

  add("each argument the match holds is sent once, by its own name", function()
    local sent, _, h, call = argued(slot, args, matching(args))
    local times = 1
    call()
    if reads then
      assert(h:bytes({ range = { start = 0, length = 5 } }))
      times = times + 1
    end
    if reads and has("stream") then
      local reader = assert(h:stream())
      while reader:read() ~= nil do end
      times = times + 1
    end
    assert.are.same(repeated(times, args), sent())
  end)

  add("an argument the match leaves out is not sent", function()
    local sent, _, _, call = argued(slot, args, matching(needed))
    call()
    assert.are.same({ expected(needed) }, sent())
  end)

  local names = {}
  for _, arg in ipairs(declared(slot.point, "params", "query", "header", "cookie")) do names[arg.name] = true end
  local renamed = picked(args, function(arg) return not names[arg.wire] end)
  if #renamed > 0 then
    add("the match may hold an argument by the name it is sent under", function()
      local match = matching(args)
      for _, arg in ipairs(renamed) do
        match[arg.name] = nil
        match[arg.wire] = arg.value
      end
      local sent, _, _, call = argued(slot, args, match)
      call()
      assert.are.same({ expected(args) }, sent())
    end)
  end

  add("a call leaves the match as it was, and the next one sends what it then holds", function()
    local sent, ent, _, call = argued(slot, args, matching(args))
    call()
    call()
    assert.are.same(matching(args), ent:match_get())
    ent:match_set(matching(changed(args)))
    call()
    assert.are.same({ expected(args), expected(args), expected(changed(args)) }, sent())
  end)

  if header ~= nil then
    add("a header the call passes itself is sent instead", function()
      local sent, _, _, call = argued(slot, args, matching(args))
      call({ headers = { [header.wire] = "own" } })
      local want = picked(args, function(arg) return arg ~= header end)
      want[#want + 1] = { kind = "header", wire = header.wire, value = "own" }
      assert.are.same({ expected(want) }, sent())
    end)
  end

  if #query > 0 then
    add("the match comes before the client's params, which give what it lacks", function()
      local sent, ent, _, call = argued(slot, args, matching(args), { params = naming({}, changed(query)) })
      call()
      local less = matching(args)
      for _, arg in ipairs(query) do less[arg.name] = nil end
      ent:match_set(less)
      call()
      assert.are.same({ expected(args), expected(changed(args, "query")) }, sent())
    end)
  end

  -- An operation's only endpoint is taken whatever the match lacks.
  if #needed > 0 and slot.slot ~= "" and #points > 1 then
    add("a required argument the match lacks stops the call before a request", function()
      local match = matching(args)
      match[needed[#needed].name] = nil
      local sent, _, _, _, ask = argued(slot, args, match)
      assert.are.equal("point_no_match", code_of(refused(ask)))
      assert.are.same({}, sent())
    end)
  end

  local plain = picked((ops.load or {}).points or {}, function(point)
    return action_of(point) == nil and not (type(point.response) == "table" and point.response.binary == true)
  end)[1]
  local shared = picked(args, function(arg)
    local its = picked(declared(plain, arg.kind), function(one) return one.name == arg.name end)
    return #its > 0 and not selects(plain, arg.name)
  end)
  if #shared > 0 then
    add("the entity's own load takes them from its call alone", function()
      local sent, ent = argued(slot, shared, matching(args), { record = true })
      assert(ent:load(params(plain)))
      assert(ent:load(naming(params(plain), shared)))
      assert.are.same({ {}, expected(shared) }, sent())
    end)
  end

  -- What every call gives, each a value of its type where that is a plain one.
  local every, typed = {}, type(CONFIG.feature) == "table" and CONFIG.feature.validate ~= nil
  for _, arg in ipairs(declared(slot.point, "params", "query", "header", "cookie")) do
    if held(slot)[arg.name] ~= nil then
      every[#every + 1] = { name = arg.name, value = plain_value(arg, 0) }
      typed = typed and every[#every].value ~= nil
    end
  end
  if typed then
    add("validate passes what the match holds, strict or not", function()
      for _, strict in ipairs({ false, true }) do
        local sent, _, _, call = argued(slot, args, naming(matching(every), args),
          { feature = { validate = { active = true, strict = strict } } })
        call()
        assert.are.same({ expected(args) }, sent())
      end
    end)
  end

  if reads and has("fs") and has("resume") then
    add("a save that is resumed sends them on each request, from a kept token too", function()
      local file = tmpdir() .. "/args.bin"
      local sent, _, h = argued(slot, args, matching(args), { cut = 400 })
      assert(h:save(file))
      assert.is_true(ARGFILE == slurp(file), "the saved file is not whole")
      assert.are.same(repeated(2, args), sent())

      os.remove(file)
      local _, _, first = argued(slot, args, matching(args), { cut = 400, opts = { attempts = 1 } })
      local err = refused(function() return first:save(file, { keepPartial = true }) end)
      assert.are.equal("table", type(err) == "table" and type(err.resume) or nil, msg_of(err))
      local rest, _, last = argued(slot, args, matching(args))
      assert(last:save(file, { resume = err.resume }))
      assert.is_true(ARGFILE == slurp(file), "the resumed file is not whole")
      assert.are.same({ expected(args) }, rest())
    end)
  end
  return out
end


describe("binary: arguments", function()
  local CASES = {}
  for _, found in ipairs({ FOUND.read, FOUND.write }) do
    for _, slot in ipairs(found) do
      for _, kase in ipairs(argument_cases(slot)) do CASES[#CASES + 1] = kase end
    end
  end
  if lacking("arguments ", #CASES == 0 and
      "this SDK declares no binary slot that takes an argument outside its path" or nil) then
    return
  end
  local ran, failed = 0, 0

  teardown(function()
    say("binary: arguments ran " .. ran .. " case(s), " .. failed .. " failed")
  end)

  for _, kase in ipairs(CASES) do
    it(kase.name, function()
      ran = ran + 1
      local ok, err = pcall(kase.run)
      if not ok then
        failed = failed + 1
        error(err, 0)
      end
    end)
  end
end)


describe("binary", function()
  if NO_SLOT then
    lacking("", ANY)
    lacking("hardening ", ANY)
    lacking("transport ", ANY)
    cleanup()
    return
  end
  local CASES = {}
  for _, s in ipairs(FOUND.read) do for _, k in ipairs(read_cases(s)) do CASES[#CASES + 1] = k end end
  for _, s in ipairs(FOUND.write) do for _, k in ipairs(write_cases(s)) do CASES[#CASES + 1] = k end end
  for _, s in ipairs(FOUND.multipart) do for _, k in ipairs(multipart_cases(s)) do CASES[#CASES + 1] = k end end

  local media = {}
  for _, s in ipairs(FOUND.read) do
    media[url_of(s.point)] = s.point.response.media
  end
  local mparts = {}
  for k, v in pairs(media) do mparts[#mparts + 1] = string.format("[%q] = %q", k, v) end
  spew(CTL .. "/media", "return { " .. table.concat(mparts, ", ") .. " }")
  set_fault()

  local script = CTL .. "/listener.lua"
  spew(script, LISTENER)
  local proc = assert(io.popen(interpreter() .. " " .. script .. " " .. CTL .. " " .. SIZE ..
    " '" .. ETAG .. "'", "r"))
  local port = proc:read("*l")
  local base = "http://127.0.0.1:" .. tostring(port)
  local ran, failed = 0, 0

  local blocks = {
    { name = "hardening", cases = hardening_cases(base), ran = 0, failed = 0 },
    { name = "transport", cases = transport_cases(base), ran = 0, failed = 0 },
  }

  teardown(function()
    spew(CTL .. "/stop", "")
    proc:close()
    say("binary: ran " .. ran .. " case(s), " .. failed .. " failed")
    for _, block in ipairs(blocks) do
      say("binary: " .. block.name .. " ran " .. block.ran .. " case(s), " .. block.failed .. " failed")
    end
    cleanup()
  end)

  it("this SDK has a binary slot to drive", function()
    assert.is_true(port ~= nil, "the listener did not start")
    assert.is_true(0 < #CASES, "no binary slot was found")
  end)

  for _, kase in ipairs(CASES) do
    it(kase.name, function()
      ran = ran + 1
      set_fault()
      local ok, err = pcall(kase.run, base)
      if not ok then
        failed = failed + 1
        error(err, 0)
      end
    end)
  end

  for _, block in ipairs(blocks) do
    it("this SDK has a slot for the " .. block.name .. " block", function()
      assert.is_true(0 < #block.cases, "no binary slot was found")
    end)
    for _, kase in ipairs(block.cases) do
      it(block.name .. ": " .. kase.name, function()
        block.ran = block.ran + 1
        set_fault()
        local ok, err = pcall(kase.run)
        if not ok then
          block.failed = block.failed + 1
          error(err, 0)
        end
      end)
    end
  end
end)


-- A listener for the resume cases, as a script of its own: one file of SIZE
-- bytes per version, cut, re-tagged or made to ignore a range as the plan
-- says. It serves one connection at a time and reads the plan as a request
-- arrives, before it answers a byte, so a late answer never takes the next
-- case's plan. An answer of no declared length is chunked, and a cut one
-- stops inside its chunk.
local RESUME_LISTENER = [==[
local socket = require("socket")
local CTL, SIZE, MEDIA = arg[1], tonumber(arg[2]), arg[3]
local ok, digest = pcall(dofile, "project-name-_sdk/feature/binary/plugin/digest/digest_plugin.lua")
local function hex(s) return (s:gsub(".", function(c) return string.format("%02x", c:byte()) end)) end
local files, digests = {}, {}
local function version(v)
  if files[v] == nil then
    local out = {}
    for i = 0, SIZE - 1 do out[#out + 1] = string.char((i * 7 + v * 31) & 255) end
    files[v] = table.concat(out)
    if ok then
      local h = digest.binaryDigest.hasher("sha-256")
      h.update(files[v])
      digests[v] = "sha-256=:" .. h.digest() .. ":"
    end
  end
  return files[v], digests[v]
end
local server = assert(socket.bind("127.0.0.1", 0))
local _, port = server:getsockname()
io.write(port, "\n")
io.flush()
server:settimeout(0.2)
local gen, cuts, count, starShort = nil, {}, 0, nil
while true do
  local stop = io.open(CTL .. "/stop", "rb")
  if stop then stop:close() break end
  local conn = server:accept()
  if conn then
    conn:settimeout(10)
    conn:receive("*l")
    local headers = {}
    while true do
      local h = conn:receive("*l")
      if h == nil or h == "" then break end
      local k, v = h:match("^([^:]+):%s*(.*)$")
      if k then headers[k:lower()] = v end
    end
    local pf = io.open(CTL .. "/plan", "rb")
    local plan = load(pf:read("a"))()
    pf:close()
    if plan.gen ~= gen then
      gen, cuts, count, starShort = plan.gen, { table.unpack(plan.cuts) }, 0, plan.starShort
    end
    count = count + 1
    local hs = {}
    for k, v in pairs(headers) do hs[#hs + 1] = hex(k) .. "=" .. hex(v) end
    local log = io.open(CTL .. "/arrivals", "ab")
    log:write(table.concat(hs, ","), "\n")
    log:close()
    local v = (plan.retagAfter ~= nil and plan.retagAfter < count) and 2 or 1
    local tag = function(n) return (plan.weak and "W/" or "") .. '"r' .. n .. '"' end
    local body, repr = version(v)
    local h = { ["content-type"] = MEDIA, etag = tag(v), ["accept-ranges"] = "bytes" }
    if repr and not plan.nodigest then h["repr-digest"] = repr end
    local a, b = (headers.range or ""):match("^bytes=(%d+)%-(%d*)$")
    local honour = a ~= nil and not plan.norange and (headers["if-range"] == nil or headers["if-range"] == tag(v))
    local status, part, star = 200, body, false
    if honour or (plan.lie and a ~= nil) then
      local s = tonumber(a)
      local e = (b == "" and SIZE - 1 or tonumber(b)) - (plan.shortRange or 0)
      part = body:sub(s + 1, e + 1)
      status = 206
      star = starShort ~= nil
      h["content-range"] = "bytes " .. s .. "-" .. e .. "/" .. (star and "*" or SIZE)
      if star then
        part = part:sub(1, #part - starShort)
        starShort = nil
      end
    end
    local chunked = star or (plan.unsized and status == 200)
    if chunked then
      h["transfer-encoding"] = "chunked"
    else
      h["content-length"] = #part
    end
    local cut = table.remove(cuts, 1)
    local out = { "HTTP/1.1 " .. status .. " X\r\n" }
    for k, val in pairs(h) do out[#out + 1] = k .. ": " .. val .. "\r\n" end
    out[#out + 1] = "Connection: close\r\n\r\n"
    local sent = cut == nil and part or part:sub(1, cut)
    if chunked then
      sent = string.format("%x", #part) .. "\r\n" .. sent .. (cut == nil and "\r\n0\r\n\r\n" or "")
    end
    conn:send(table.concat(out) .. sent)
    conn:close()
  end
end
]==]


local function resume_version(v)
  local out = {}
  for i = 0, SIZE - 1 do out[#out + 1] = string.char((i * 7 + v * 31) & 255) end
  return table.concat(out)
end


describe("binary: resume", function()
  if lacking("resume ", READ) then
    return
  end
  local read = FOUND.read[1]
  local ran, failed = 0, 0
  local cases = {}
  local function add(name, run) cases[#cases + 1] = { name = name, run = run } end
  local ctl, proc, base
  local gen = 0
  local plan = {}

  local function arrived()
    local out = {}
    local f = io.open(ctl .. "/arrivals", "rb")
    for line in f:lines() do
      local headers = {}
      for k, v in line:gmatch("(%x*)=(%x*)") do headers[unhex(k)] = unhex(v) end
      out[#out + 1] = headers
    end
    f:close()
    return out
  end

  local function planned(over)
    gen = gen + 1
    plan = { cuts = {}, weak = false, norange = false, lie = false }
    for k, v in pairs(over or {}) do plan[k] = v end
    local parts = { "gen = " .. gen }
    for k, v in pairs(plan) do
      if type(v) == "table" then
        local items = {}
        for _, n in ipairs(v) do items[#items + 1] = tostring(n) end
        parts[#parts + 1] = k .. " = { " .. table.concat(items, ", ") .. " }"
      else
        parts[#parts + 1] = k .. " = " .. tostring(v)
      end
    end
    spew(ctl .. "/arrivals", "")
    spew(ctl .. "/plan", "return { " .. table.concat(parts, ", ") .. " }")
  end

  if read ~= nil and has("fs") and has("resume") then
    add("a cut body is asked again from where it stopped, If-Range on its validator", function()
      planned({ cuts = { 1000 } })
      local _, h = handle(client(base), read)
      local file = tmpdir() .. "/r.bin"
      local seen = {}
      assert(h:save(file, nil, { progress = function(p) seen[#seen + 1] = p end }))
      assert.is_true(resume_version(1) == slurp(file), "the file is not version 1")
      local got = arrived()
      assert.are.equal(2, #got)
      assert.are.equal("bytes=1000-" .. (SIZE - 1), got[2].range)
      assert.are.equal('"r1"', got[2]["if-range"])
      local last = seen[#seen]
      assert.are.equal(SIZE, last.count)
      assert.are.equal(2, last.attempt)
      assert.are.equal(false, last.restarted)
      assert.are.same({}, partials(file:match("^(.*)/")))
    end)

    add("a cut body of no declared length takes its length from the resume", function()
      planned({ cuts = { 1000 }, unsized = true })
      local _, h = handle(client(base), read)
      local file = tmpdir() .. "/r.bin"
      local seen = {}
      assert(h:save(file, nil, { progress = function(p) seen[#seen + 1] = p end }))
      assert.is_true(resume_version(1) == slurp(file), "the file is not version 1")
      assert.are.equal("bytes=1000-", arrived()[2].range)
      assert.are.equal(SIZE, seen[#seen].total)
    end)

    add("a resume of no declared length that stops short of the file is refused", function()
      planned({ cuts = { 1000 }, unsized = true, shortRange = 100, nodigest = true })
      local _, h = handle(client(base), read)
      local dir = tmpdir()
      assert.are.equal("binary_truncated", code_of(refused(function() return h:save(dir .. "/r.bin") end)))
      assert.are.same({}, listing(dir))
    end)

    add("a resume of unknown total is held to its own range, and asked again", function()
      planned({ cuts = { 1000 }, unsized = true, starShort = 2000, nodigest = true })
      local _, h = handle(client(base), read)
      local file = tmpdir() .. "/r.bin"
      assert(h:save(file))
      assert.is_true(resume_version(1) == slurp(file), "the file is not version 1")
      local got = arrived()
      local ranges = {}
      for i = 2, #got do ranges[#ranges + 1] = got[i].range end
      assert.are.same({ "bytes=1000-", "bytes=" .. (SIZE - 2000) .. "-" .. (SIZE - 1) }, ranges)
    end)

    add("three cuts at different offsets still make one whole file", function()
      planned({ cuts = { 500, 20000, 9000 } })
      local _, h = handle(client(base), read)
      local file = tmpdir() .. "/r.bin"
      assert(h:save(file))
      assert.is_true(resume_version(1) == slurp(file), "the file is not version 1")
      local got = arrived()
      assert.are.equal(4, #got)
      assert.are.same({ "bytes=500-69999", "bytes=20500-69999", "bytes=29500-69999" },
        { got[2].range, got[3].range, got[4].range })
    end)

    add("a server that ignores the range restarts the file from zero, and says so", function()
      planned({ cuts = { 4000 }, norange = true })
      local _, h = handle(client(base), read)
      local file = tmpdir() .. "/r.bin"
      local seen = {}
      assert(h:save(file, nil, { progress = function(p) seen[#seen + 1] = p end }))
      assert.is_true(resume_version(1) == slurp(file), "the file is not version 1")
      assert.are.equal(true, seen[#seen].restarted)
    end)

    add("a file that changes between attempts is never joined: it restarts whole", function()
      planned({ cuts = { 30000 }, retagAfter = 1 })
      local _, h = handle(client(base), read)
      local file = tmpdir() .. "/r.bin"
      assert(h:save(file))
      assert.is_true(resume_version(2) == slurp(file), "the file is not version 2")
      assert.are.equal('"r1"', arrived()[2]["if-range"])
    end)

    add("with restart: false a changed file fails binary_changed, and leaves nothing", function()
      planned({ cuts = { 30000 }, retagAfter = 1 })
      local _, h = handle(client(base, { restart = false }), read)
      local dir = tmpdir()
      assert.are.equal("binary_changed", code_of(refused(function() return h:save(dir .. "/r.bin") end)))
      assert.are.same({}, listing(dir))
    end)

    add("a server that answers a resume with another version is refused", function()
      planned({ cuts = { 30000 }, retagAfter = 1, lie = true })
      local _, h = handle(client(base), read)
      local dir = tmpdir()
      assert.are.equal("binary_truncated", code_of(refused(function() return h:save(dir .. "/r.bin") end)))
      assert.are.same({}, listing(dir))
    end)

    add("a weak validator means no resume: one request, and the failure is final", function()
      planned({ cuts = { 1000 }, weak = true })
      local _, h = handle(client(base), read)
      local dir = tmpdir()
      refused(function() return h:save(dir .. "/r.bin", { keepPartial = true }) end)
      assert.are.equal(1, #arrived())
      assert.are.same({}, listing(dir))
      assert.is_nil(h:token())
    end)

    add("the attempts option bounds the loop", function()
      planned({ cuts = { 100, 100, 100, 100 } })
      local _, h = handle(client(base, { attempts = 3 }), read)
      local dir = tmpdir()
      refused(function() return h:save(dir .. "/r.bin") end)
      assert.are.equal(3, #arrived())
      assert.are.same({}, listing(dir))
    end)

    if has("digest") then
      add("the digest is verified over the whole resumed file", function()
        planned({ cuts = { 33333 } })
        local _, h = handle(client(base), read)
        assert(h:save(tmpdir() .. "/r.bin"))
        assert.are.same({ algorithm = "sha-256", verified = true }, h:info().digest)
      end)
    end

    add("a kept partial resumes in another client from its token", function()
      planned({ cuts = { 5000 } })
      local dir = tmpdir()
      local file = dir .. "/r.bin"
      local _, first = handle(client(base, { attempts = 1 }), read)
      refused(function() return first:save(file, { keepPartial = true }) end)
      local token = first:token()
      assert.are.equal(5000, token.offset)
      assert.are.equal(SIZE, token.size)
      assert.are.equal('"r1"', token.etag)
      assert.is_nil(json.encode(token):find(dir, 1, true), "the token names a path")
      assert.are.equal(1, #partials(dir))

      local _, other = handle(client(base), read)
      local function with(over)
        local out = {}
        for k, v in pairs(token) do out[k] = v end
        for k, v in pairs(over) do out[k] = v end
        return out
      end
      for _, bad in ipairs({ with({ slot = "other" }), with({ offset = 4000 }), with({ etag = 'W/"r1"' }),
        with({ part = "../x.part" }) }) do
        assert.are.equal("binary_resume_invalid", code_of(refused(function() return other:save(file,
          { resume = bad }) end)))
      end
      assert.are.equal(1, #arrived())
      assert(other:save(file, { resume = token }))
      assert.is_true(resume_version(1) == slurp(file), "the file is not version 1")
      local got = arrived()
      assert.are.equal("bytes=5000-69999", got[2].range)
      assert.are.equal('"r1"', got[2]["if-range"])
      assert.are.same({}, partials(dir))
    end)

    if has("stream") then
      add("stream() is not resumed: a cut stream fails once", function()
        planned({ cuts = { 1000 } })
        local _, h = handle(client(base), read)
        local reader = assert(h:stream())
        refused(function()
          while true do
            local chunk, err = reader:read()
            if err ~= nil then return nil, err end
            if chunk == nil then break end
          end
          return true
        end)
        assert.are.equal(1, #arrived())
      end)
    end
  elseif read ~= nil and has("fs") then
    add("without the resume plugin a cut save fails once, and a token is refused", function()
      planned({ cuts = { 1000 } })
      local _, h = handle(client(base), read)
      local dir = tmpdir()
      refused(function() return h:save(dir .. "/r.bin", { keepPartial = true }) end)
      assert.are.equal(1, #arrived())
      assert.are.same({}, listing(dir))
      local err = refused(function() return h:save(dir .. "/r.bin", { resume = { ["binary$"] = "resume" } }) end)
      assert.are.equal("binary_feature_inactive", code_of(err))
      assert.is_truthy(msg_of(err):find("resume plugin", 1, true), msg_of(err))
    end)
  end

  -- The same loop against the store and its simulated faults: no socket.
  if read ~= nil and has("fs") and has("resume") then
    local seed = resume_version(3)
    local function offline(net, opts)
      local fopts = { active = true }
      for k, v in pairs(opts or {}) do fopts[k] = v end
      -- The seed is text: an options merge walks a list element by element.
      local c = sdk.test({
        entity = { [read.entity] = { p1 = params(read.point) } },
        binary = { [read.entity] = { p1 = { [read.slot == "" and "$body" or read.slot] = {
          data = seed, type = read.point.response.media } } } },
        net = net,
      }, runner.at_path({ feature = { binary = fopts } }))
      local _, h = handle(c, read)
      return h
    end

    add("offline: a cut in the store's answer is resumed to the whole file", function()
      local h = offline({ body = { cut = { after = 12345, times = 2 } } })
      local file = tmpdir() .. "/r.bin"
      assert(h:save(file))
      assert.is_true(seed == slurp(file), "the file is not the seed")
      if has("digest") then
        assert.is_true(h:info().digest.verified)
      end
    end)

    if has("digest") then
      add("offline: a corrupt byte fails the digest, and nothing is kept", function()
        local h = offline({ body = { corrupt = { at = 777 } } })
        local dir = tmpdir()
        assert.are.equal("binary_digest_mismatch", code_of(refused(function() return h:save(dir .. "/r.bin",
          { keepPartial = true }) end)))
        assert.are.same({}, listing(dir))
      end)
    end

    add("offline: a stall shorter than the idle limit is waited through", function()
      local slept = {}
      local h = offline({ sleep = function(ms) slept[#slept + 1] = ms end,
        body = { stall = { after = 100, ms = 5 } } })
      local file = tmpdir() .. "/r.bin"
      assert(h:save(file))
      assert.is_true(seed == slurp(file), "the file is not the seed")
      assert.are.same({ 5 }, slept)
    end)
  end

  setup(function()
    ctl = tmpdir()
    planned()
    local media = read ~= nil and read.point.response.media or "application/octet-stream"
    spew(ctl .. "/listener.lua", RESUME_LISTENER)
    proc = assert(io.popen(interpreter() .. " " .. ctl .. "/listener.lua " .. ctl .. " " .. SIZE ..
      " '" .. media .. "'", "r"))
    base = "http://127.0.0.1:" .. tostring(proc:read("*l"))
  end)

  teardown(function()
    spew(ctl .. "/stop", "")
    proc:close()
    say("binary: resume ran " .. ran .. " case(s), " .. failed .. " failed")
    cleanup()
  end)

  it("this SDK has a save() to resume, or says why not", function()
    assert.is_true(0 < #cases or read == nil or not has("fs"), "no resume case was built")
  end)

  for _, kase in ipairs(cases) do
    it(kase.name, function()
      ran = ran + 1
      planned()
      local ok, err = pcall(kase.run)
      if not ok then
        failed = failed + 1
        error(err, 0)
      end
    end)
  end
end)


-- Every upload session entity, driven by send() against a listener that
-- speaks its dialect by path and misbehaves per case. It serves one
-- connection at a time in one process and reads the case's fault as a
-- request arrives, before it answers a byte, so no late answer can take the
-- next case's fault.
local SESSION_LISTENER = [==[
local socket = require("socket")
local CTL, SIGNED = arg[1], arg[2]
local routes = dofile(CTL .. "/routes")
local function hex(s) return (s:gsub(".", function(c) return string.format("%02x", c:byte()) end)) end
local function dialect_of(url)
  for _, r in ipairs(routes) do
    if url:sub(1, #r.path) == r.path then return r.dialect end
  end
  return ""
end
local function spew(file, content)
  local f = assert(io.open(file, "wb"))
  f:write(content)
  f:close()
end
local function log(line)
  local f = assert(io.open(CTL .. "/log", "ab"))
  f:write(line, "\n")
  f:close()
end
local function record(id, k)
  return string.format('{"id":"%s","size":%d,"offset":%d}', id, k.size, #k.bytes)
end
local server = assert(socket.bind("127.0.0.1", 0))
local _, port = server:getsockname()
io.write(port, "\n")
io.flush()
server:settimeout(0.2)
local kept, count = {}, 0
while true do
  local stop = io.open(CTL .. "/stop", "rb")
  if stop then stop:close() break end
  local conn = server:accept()
  if conn then
    conn:settimeout(10)
    local line = conn:receive("*l") or ""
    local headers = {}
    while true do
      local h = conn:receive("*l")
      if h == nil or h == "" then break end
      local k, v = h:match("^([^:]+):%s*(.*)$")
      if k then headers[k:lower()] = v end
    end
    local fault = dofile(CTL .. "/fault")
    local method, target = line:match("^(%S+)%s+(%S+)")
    local url = (target or ""):match("^[^?]*")
    local dialect = dialect_of(url)
    local id = url:match("/([^/]+)$") or ""
    local n = tonumber(headers["content-length"] or "") or 0
    local body = ""
    if headers["content-length"] and headers["transfer-encoding"] then
      error("a request states two lengths")
    elseif fault == "drop" and method == "PATCH" and 1000 <= n then
      spew(CTL .. "/fault", 'return ""')
      body = conn:receive(1000) or ""
      local k = kept[id]
      if k then
        k.bytes = k.bytes .. body:sub(1, 600)
        spew(CTL .. "/" .. id .. ".bin", k.bytes)
      end
      conn:close()
    else
      if 0 < n then
        body = conn:receive(n) or ""
      elseif (headers["transfer-encoding"] or ""):lower():find("chunked") then
        while true do
          local size = tonumber((conn:receive("*l") or "0"):match("%x+") or "0", 16)
          if size == 0 then conn:receive("*l") break end
          body = body .. (conn:receive(size) or "")
          conn:receive("*l")
        end
      end
      local function send(status, h, content)
        content = content or ""
        local out = { "HTTP/1.1 " .. status .. " X\r\n" }
        for k, v in pairs(h) do out[#out + 1] = k .. ": " .. v .. "\r\n" end
        out[#out + 1] = "Content-Length: " .. #content .. "\r\nConnection: close\r\n\r\n"
        conn:send(table.concat(out) .. content)
      end
      local function own(h)
        if dialect == "tus" then h["tus-resumable"] = "1.0.0" end
        return h
      end
      local json = "application/json"
      local k = kept[id]
      if method == "POST" then
        local nid = "s" .. count
        count = count + 1
        local location = url .. "/" .. nid
        if fault == "elsewhere" then
          location = "http://localhost:" .. port .. location .. "?signature=" .. SIGNED
        end
        kept[nid] = { size = tonumber(body:match('"size"%s*:%s*(%d+)')) or 0, bytes = "", dialect = dialect }
        spew(CTL .. "/" .. nid .. ".bin", "")
        send(201, own({ ["content-type"] = json, location = location }), record(nid, kept[nid]))
      elseif k == nil or fault == "expire" or (fault == "lapse" and method == "PATCH") then
        send(404, { ["content-type"] = json }, '{"error":"gone"}')
      elseif method == "GET" then
        log("GET " .. id)
        local h = own({ ["content-type"] = json })
        if k.dialect == "ietf" then h["upload-offset"] = tostring(#k.bytes) end
        if fault == "limit" then h["upload-limit"] = "max-append-size=1024" end
        send(200, h, record(id, k))
      elseif method == "DELETE" then
        kept[id] = nil
        send(204, own({}))
      else
        local hs = {}
        for hk, hv in pairs(headers) do hs[#hs + 1] = hex(hk) .. "=" .. hex(hv) end
        log("PATCH " .. #body .. " " .. table.concat(hs, ","))
        local ctype = headers["content-type"] or ""
        local offset = tonumber(headers["upload-offset"] or "")
        if k.dialect == "tus" and (headers["tus-resumable"] ~= "1.0.0"
            or ctype ~= "application/offset+octet-stream") then
          send(412, own({}))
        elseif k.dialect == "ietf" and (headers["upload-draft-interop-version"] ~= "11"
            or ctype ~= "application/partial-upload") then
          send(400, {})
        else
          if fault == "advance" then
            spew(CTL .. "/fault", 'return ""')
            k.bytes = k.bytes .. body:sub(1, 100)
            spew(CTL .. "/" .. id .. ".bin", k.bytes)
          end
          if offset ~= #k.bytes then
            local h = own({ ["upload-offset"] = tostring(#k.bytes) })
            if k.dialect == "ietf" then h["upload-complete"] = "?0" end
            send(409, h)
          else
            k.bytes = k.bytes .. body
            local complete = #k.bytes == k.size
            spew(CTL .. "/" .. id .. ".bin", k.bytes)
            if k.dialect == "ietf" and complete ~= (headers["upload-complete"] == "?1") then
              send(400, {})
            else
              local h = own({ ["upload-offset"] = tostring(#k.bytes) })
              if k.dialect == "ietf" then h["upload-complete"] = complete and "?1" or "?0" end
              send(204, h)
            end
          end
        end
      end
      conn:close()
    end
  end
end
]==]


local SESSION_SIZE = 5000
local SESSION_SIGNED = "q8Zt4LmW2xYb"

local function session_content(seed)
  local out = {}
  for i = 0, SESSION_SIZE - 1 do out[#out + 1] = string.char((i * 13 + seed) & 255) end
  return table.concat(out)
end


local function sessions()
  local acc = runner.accessors(PROBE)
  local out = {}
  for _, ename in ipairs(sorted(CONFIG.entity)) do
    local accessor = acc[ename]
    if is_session(accessor) then
      local c = client("http://127.0.0.1:1")
      local token = c[accessor](c):token()
      local create = ((CONFIG.entity[ename].op or {}).create or {}).points
      if type(token) == "table" and type(create) == "table" and create[1] ~= nil then
        out[#out + 1] = { entity = ename, accessor = accessor, dialect = token.dialect,
          path = "/" .. table.concat(create[1].parts, "/") }
      end
    end
  end
  return out
end


local function merged(...)
  local out = {}
  for _, t in ipairs({ ... }) do
    for k, v in pairs(t) do out[k] = v end
  end
  return out
end


local function body_of(body)
  if body == nil then return "" end
  if type(body) == "string" then return body end
  local parts = {}
  while true do
    local c, err = body()
    if c == nil then
      if err ~= nil then error(err, 0) end
      break
    end
    parts[#parts + 1] = c
  end
  return table.concat(parts)
end


local function sha256_of(bytes)
  local s = require("utility.sha")
  return s.base64(s.sha256(bytes))
end


-- A stream source's caller: an open file handle of `total` bytes, which the
-- SDK lets go by closing it.
local function caller_stream(total)
  local f = io.tmpfile()
  f:write(string.rep("\1", total))
  f:seek("set", 0)
  return f
end


-- A stream of `content` in chunks of `size` bytes.
local function chunks_of(content, size)
  local at = 0
  return function()
    if #content <= at then return nil end
    local part = content:sub(at + 1, at + size)
    at = at + size
    return part
  end
end


-- The arguments outside their path that both endpoints send() calls declare.
local function session_args(ref)
  local ops = CONFIG.entity[ref.entity].op
  local appends = {}
  for _, opname in ipairs({ "update", "patch", "create" }) do
    for _, point in ipairs((ops[opname] or {}).points or {}) do
      local body = point.body
      if type(body) == "table" and body.kind == "raw" and body.binary == true then
        appends[#appends + 1] = point
      end
    end
  end
  local others = slot_args(appends[1])
  return picked(slot_args(((ops.load or {}).points or {})[1]), function(arg)
    return #picked(others, function(one)
      return one.kind == arg.kind and one.name == arg.name and one.wire == arg.wire
    end) > 0
  end)
end


local HELD_ARGUMENTS = "send() takes the arguments its entity's match holds"


describe("binary: session", function()
  local FOUND_S = sessions()
  if lacking("session ", 0 == #FOUND_S and "this SDK declares no upload session" or nil) then
    return
  end
  local SOCKET = pcall(require, "socket")
  local ctl, proc, base, port
  local ran, failed = 0, 0
  local cases = {}
  local function add(name, run, listener)
    cases[#cases + 1] = { name = name, run = run, listener = listener == true }
  end
  local function plugin(ref) return ref.dialect == "tus" and "session-tus" or "session-rufh" end

  local function set_fault(f) spew(ctl .. "/fault", string.format("return %q", f or "")) end

  local function logged()
    local out = { reads = 0, patches = {} }
    local f = io.open(ctl .. "/log", "rb")
    for line in f:lines() do
      if line:match("^GET ") then
        out.reads = out.reads + 1
      else
        local n, hs = line:match("^PATCH (%d+) ([%x=,]*)$")
        local headers = {}
        for k, v in (hs or ""):gmatch("(%x*)=(%x*)") do headers[unhex(k)] = unhex(v) end
        out.patches[#out.patches + 1] = { length = tonumber(n), headers = headers }
      end
    end
    f:close()
    return out
  end

  local function opened(c, ref)
    local ent = c[ref.accessor](c)
    assert(ent:create({ size = SESSION_SIZE }))
    return ent
  end

  local function stored(id)
    local f = io.open(ctl .. "/" .. tostring(id) .. ".bin", "rb")
    if f == nil then return nil end
    local out = f:read("a")
    f:close()
    return out
  end

  local function same(want, got, why)
    assert.is_true(want == got, (why or "the bytes differ") .. " (" .. #want .. " wanted, " ..
      tostring(got and #got) .. " got)")
  end

  local function refuses(code, fn)
    local err = refused(fn)
    assert.are.equal(code, code_of(err), msg_of(err))
    return err
  end

  add("send() moves the whole source in chunks, with the dialect's own headers", function(ref)
    local c = client(base, { session = { chunk = 1000 } })
    local ent = opened(c, ref)
    local seen = {}
    local out, err = ent:send(session_content(1), nil, { progress = function(p) seen[#seen + 1] = p end })
    assert.is_nil(err)
    assert.are.equal(ent, out)
    same(session_content(1), stored(ent:data_get().id))
    local patches = logged().patches
    assert.are.equal(5, #patches)
    local last = patches[#patches].headers
    if ref.dialect == "tus" then
      assert.are.equal("1.0.0", last["tus-resumable"])
    else
      assert.are.equal("?1", last["upload-complete"])
      assert.are.equal("?0", patches[1].headers["upload-complete"])
    end
    assert.are.equal(SESSION_SIZE, seen[#seen].count)
  end, true)

  add("a dropped append resumes from the offset the server holds", function(ref)
    if not has("fs") then return end
    local file = tmpdir() .. "/up.bin"
    spew(file, session_content(2))
    local c = client(base, { session = { chunk = 2000 } })
    local ent = opened(c, ref)
    set_fault("drop")
    assert(ent:send(c.binary.path(file)))
    same(session_content(2), stored(ent:data_get().id))
  end, true)

  add("a stream source that failed after bytes left is spent, never buffered", function(ref)
    if not has("stream") then return end
    local c = client(base, { session = { chunk = 2000 } })
    local ent = opened(c, ref)
    set_fault("drop")
    local content = session_content(3)
    local src = c.binary.stream(chunks_of(content, 500), { size = #content })
    refuses("binary_source_spent", function() return ent:send(src) end)
    assert.are.equal(1, logged().reads)
  end, true)

  add("a 409 moves the append to the offset read after it", function(ref)
    local c = client(base, { session = { chunk = 1000 } })
    local ent = opened(c, ref)
    set_fault("advance")
    assert(ent:send(session_content(4)))
    same(session_content(4), stored(ent:data_get().id))
    assert.are.equal(2, logged().reads)
  end, true)

  add("an expired session is final, with its status", function(ref)
    for _, lapse in ipairs({ "expire", "lapse" }) do
      local c = client(base)
      local ent = opened(c, ref)
      set_fault(lapse)
      local err = refuses("binary_session_expired", function() return ent:send(session_content(5)) end)
      assert.are.equal(404, err.status, lapse)
    end
  end, true)

  add("a token resumes the session in another client", function(ref)
    local c = client(base, { session = { chunk = 2000, attempts = 1 } })
    local ent = opened(c, ref)
    set_fault("drop")
    assert.is_not_nil(refused(function() return ent:send(session_content(6)) end))
    local token = json.decode(json.encode((ent:token())))
    assert.are.equal("session", token["binary$"])
    assert.are.equal(ref.entity, token.entity)
    local other = client(base, { session = { chunk = 2000 } })
    local again = assert(other[ref.accessor](other):resume(token))
    assert(again:send(session_content(6)))
    same(session_content(6), stored(token.match.id))
  end, true)

  add("a token on the server its operations declare resumes there", function(ref)
    local points, held = {}, {}
    for _, op in pairs(CONFIG.entity[ref.entity].op) do
      for _, point in ipairs(op.points) do
        points[#points + 1], held[#points + 1] = point, point.servers
        point.servers = { { url = base } }
      end
    end
    local ok, err = pcall(function()
      local function own()
        local c = client("", { session = { chunk = 2000, attempts = 1 } })
        return c[ref.accessor](c)
      end
      local ent = own()
      assert(ent:create({ size = SESSION_SIZE }))
      set_fault("drop")
      assert.is_not_nil(refused(function() return ent:send(session_content(10)) end))
      local token = json.decode(json.encode((ent:token())))
      assert.are.equal(base, token.url:sub(1, #base), token.url)
      assert(assert(own():resume(token)):send(session_content(10)))
      same(session_content(10), stored(token.match.id))
      token.url = "http://localhost:" .. port .. "/x"
      refuses("binary_resume_invalid", function() return own():resume(token) end)
    end)
    for i, point in ipairs(points) do point.servers = held[i] end
    if not ok then error(err, 0) end
  end, true)

  add("a token for another entity, or none, is refused", function(ref)
    local c = client(base)
    local ent = c[ref.accessor](c)
    for _, token in ipairs({ false,
      { ["binary$"] = "session", entity = "other", dialect = ref.dialect, match = {}, offset = 0 },
      { ["binary$"] = "session", entity = ref.entity, dialect = ref.dialect, match = { id = {} }, offset = 0 },
      { ["binary$"] = "session", entity = ref.entity, dialect = ref.dialect, match = {}, offset = -1 } }) do
      refuses("binary_resume_invalid", function() return ent:resume(token or nil) end)
    end
  end)

  add("a session on another origin is refused, and its URL is a secret", function(ref)
    local c = client(base)
    set_fault("elsewhere")
    local ent = opened(c, ref)
    set_fault()
    local other = "http://localhost:" .. port
    local told = other .. ref.path .. "/" .. tostring(ent:data_get().id) .. "?signature=" .. SESSION_SIGNED
    local clean = c:get_utility().clean
    assert.is_nil(tostring(clean(c:get_root_ctx(), { told = told }).told):find(told, 1, true))
    local function masked(own)
      local forms = { told, told:sub(#"http://" + 1), "signature=" .. SESSION_SIGNED, SESSION_SIGNED }
      for _, form in ipairs(forms) do
        assert.are.equal("[redacted]", clean(own:get_root_ctx(), form), form)
      end
    end
    masked(c)
    refuses("binary_redirect_refused", function() return ent:send(session_content(7)) end)
    local token = assert(ent:token())
    local url = token.url
    assert.are.equal(other, url:sub(1, #other), url)
    assert.is_nil(tostring(clean(c:get_root_ctx(), { url = url }).url):find(url, 1, true))
    assert.are.equal(told, url)
    local later = client(base, { hosts = { "localhost" } })
    assert(later[ref.accessor](later):resume(token))
    masked(later)
  end, true)

  add("write: false refuses before any request", function(ref)
    local ent = opened(client(base, { write = false }), ref)
    spew(ctl .. "/log", "")
    refuses("binary_denied", function() return ent:send(session_content(8)) end)
    assert.are.equal(0, #logged().patches)
  end, true)

  add("a server's max-append-size bounds each append", function(ref)
    if ref.dialect ~= "ietf" then return end
    local c = client(base, { session = { chunk = 4000 } })
    local ent = opened(c, ref)
    set_fault("limit")
    assert(ent:send(session_content(9)))
    for _, p in ipairs(logged().patches) do
      assert.is_true(p.length <= 1024, "an append of " .. p.length .. " bytes")
    end
    same(session_content(9), stored(ent:data_get().id))
  end, true)

  add("send() names the dialect's plugin when the SDK lacks it", function(ref)
    if has(plugin(ref)) then return end
    local ent = opened(client(base), ref)
    local err = refuses("binary_feature_inactive", function() return ent:send(session_content(10)) end)
    assert.is_truthy(msg_of(err):find(plugin(ref) .. " plugin", 1, true), msg_of(err))
  end, true)

  -- What a session server, a token or the caller's own code may not do to a
  -- send(): each case scripts the server on system.fetch, so none depends on
  -- the listener above or on a clock.

  local function ietf_done(ref, done)
    return ref.dialect == "ietf" and { ["upload-complete"] = done and "?1" or "?0" } or {}
  end

  -- A session server that keeps one upload and answers as its dialect does,
  -- unless the case's script answers first.
  local function scripted_session(ref, script)
    script = script or {}
    local s = { size = 0, bytes = "", patches = 0, reads = 0, puts = {}, complete = false, asked = "" }
    local function say(said)
      local data = said.body
      return { status = said.status, statusText = "X", body = data ~= nil and json.encode(data) or "",
        headers = merged({ ["content-type"] = "application/json" },
          ref.dialect == "tus" and { ["tus-resumable"] = "1.0.0" } or {}, said.headers or {}),
        json = function() return data end }
    end
    s.fetch = function(url, def)
      local method = ascii.upper(def.method or "GET")
      local ok, body = pcall(body_of, def.body)
      if not ok then return nil, body end
      if method == "POST" then
        s.size = tonumber(json.decode(body ~= "" and body or "{}").size)
        s.complete = ref.dialect == "tus" and s.size == 0
        s.asked = url
        local location = script.location or url:match("^%a+://[^/]+([^?]*)") .. "/s1"
        return say({ status = 201, headers = { location = location },
          body = { id = "s1", size = s.size, offset = 0 } }), nil
      end
      if method == "GET" then
        s.reads = s.reads + 1
        return say((script.read and script.read(s)) or { status = 200,
          headers = merged({ ["upload-offset"] = tostring(#s.bytes) }, ietf_done(ref, s.complete)),
          body = { id = "s1", size = s.size, offset = #s.bytes } }), nil
      end
      s.patches = s.patches + 1
      s.puts[#s.puts + 1] = header_of(def.headers, "upload-complete")
      local offset = tonumber(header_of(def.headers, "upload-offset"))
      local last = header_of(def.headers, "upload-complete") == "?1"
      local answer = script.append and script.append(s, offset, body, last)
      if answer ~= nil then return say(answer), nil end
      if offset ~= #s.bytes then
        return say({ status = 409, headers = { ["upload-offset"] = tostring(#s.bytes) } }), nil
      end
      s.bytes = s.bytes .. body
      s.complete = #s.bytes == s.size and (ref.dialect == "tus" or last)
      return say({ status = 204,
        headers = merged({ ["upload-offset"] = tostring(#s.bytes) }, ietf_done(ref, s.complete)) }), nil
    end
    return s
  end

  local function scripted_open(ref, s, opts, size, sdkopts)
    local c = client("http://api.test", opts, merged(sdkopts or {}, { system = { fetch = s.fetch } }))
    local ent = c[ref.accessor](c)
    assert(ent:create({ size = size or SESSION_SIZE }))
    return c, ent
  end

  local function conflicted(fn, why)
    local err = refused(fn)
    assert.are.equal("binary_session_conflict", code_of(err), why .. ": " .. msg_of(err))
    assert.are.equal(409, err.status, why)
    return err
  end

  add(HELD_ARGUMENTS, function(ref)
    local args = session_args(ref)
    local s = scripted_session(ref)
    local inner, sent = s.fetch, {}
    s.fetch = function(url, def)
      if ascii.upper(def.method or "GET") ~= "POST" then
        sent[#sent + 1] = carried(url, def.headers, args)
      end
      return inner(url, def)
    end
    local _, ent = scripted_open(ref, s, { session = { chunk = 2000 } })
    ent:match_set(naming(ent:match_get(), args))
    assert(ent:send(session_content(16)))
    same(session_content(16), s.bytes)
    assert.is_true(0 < s.reads and 0 < s.patches, s.reads .. " read(s), " .. s.patches .. " append(s)")
    assert.are.same(repeated(s.reads + s.patches, args), sent)
  end)

  add("the session's size is its record's, and its offset what the answer's header states first", function(ref)
    if not support.has("stream") then return end
    local s = scripted_session(ref, { read = function(s)
      return { status = 200, headers = merged({ ["upload-offset"] = tostring(#s.bytes) }, ietf_done(ref, s.complete)),
        body = { id = "s1", size = SESSION_SIZE, offset = 7 } }
    end })
    local c, ent = scripted_open(ref, s, { session = { chunk = 2000 } })
    assert(ent:send(c.binary.stream(chunks_of(session_content(17), 500))))
    same(session_content(17), s.bytes)
  end)

  add("H32: an append answered with an offset past what it sent is refused for good", function(ref)
    local s = scripted_session(ref, { append = function(s, _offset, body)
      s.bytes = s.bytes .. body
      return { status = 204, headers = { ["upload-offset"] = tostring(SESSION_SIZE) } }
    end })
    local _, ent = scripted_open(ref, s, { session = { chunk = 1000 } })
    conflicted(function() return ent:send(session_content(11)) end, "offset past the bytes sent")
    assert.are.equal(1, s.patches)
    assert.are.equal(1000, #s.bytes)
  end)

  add("H32: an offset read past the size is refused before any append", function(ref)
    local s = scripted_session(ref, { read = function(s) return { status = 200,
      headers = { ["upload-offset"] = "999999" }, body = { id = "s1", size = s.size, offset = 999999 } } end })
    local _, ent = scripted_open(ref, s, { session = { chunk = 1000 } })
    conflicted(function() return ent:send(session_content(12)) end, "read past the size")
    assert.are.equal(0, s.patches)
  end)

  add("H32: an offset that does not fit a safe integer is refused, read or answered", function(ref)
    local huge = "99999999999999999999"
    local read = scripted_session(ref, { read = function(s) return { status = 200,
      headers = { ["upload-offset"] = huge }, body = { id = "s1", size = s.size } } end })
    local _, first = scripted_open(ref, read)
    conflicted(function() return first:send(session_content(13)) end, "read")
    assert.are.equal(0, read.patches)
    local answered = scripted_session(ref, { append = function()
      return { status = 204, headers = { ["upload-offset"] = huge } } end })
    local _, second = scripted_open(ref, answered, { session = { chunk = 1000 } })
    local err = conflicted(function() return second:send(session_content(13)) end, "answered")
    assert.is_truthy(msg_of(err):find("safe integer", 1, true), msg_of(err))
    assert.are.equal(1, answered.patches)
  end)

  add("H32: a 409 is judged by the offset read after it, never by its own header", function(ref)
    local s = scripted_session(ref, { append = function()
      return { status = 409, headers = { ["upload-offset"] = tostring(SESSION_SIZE) } } end })
    local _, ent = scripted_open(ref, s, { session = { chunk = 1000, attempts = 3 } })
    refused(function() return ent:send(session_content(14)) end)
    assert.are.equal(0, #s.bytes)
    assert.are.equal(3, s.patches)
    assert.are.equal(3, s.reads)
  end)

  add("H32: an append answered without the offset it reached is refused", function(ref)
    local s = scripted_session(ref, { append = function(s, _offset, body)
      s.bytes = s.bytes .. body
      return { status = 204 }
    end })
    local _, ent = scripted_open(ref, s, { session = { chunk = 1000 } })
    local err = conflicted(function() return ent:send(session_content(15)) end, "no offset")
    assert.is_truthy(msg_of(err):find("without the offset", 1, true), msg_of(err))
    assert.are.equal(1, s.patches)
  end)

  add("H32: an offset short of what was sent is continued from", function(ref)
    local s = scripted_session(ref, { append = function(s, offset, body, last)
      if offset ~= #s.bytes then return nil end
      s.bytes = s.bytes .. (#body <= 100 and body or body:sub(1, #body - 100))
      s.complete = #s.bytes == s.size and (ref.dialect == "tus" or last)
      return { status = 204,
        headers = merged({ ["upload-offset"] = tostring(#s.bytes) }, ietf_done(ref, s.complete)) }
    end })
    local _, ent = scripted_open(ref, s, { session = { chunk = 1000 } })
    assert(ent:send(session_content(16)))
    same(session_content(16), s.bytes)
  end)

  add("H32: an append the server takes no bytes of is a failure", function(ref)
    local s = scripted_session(ref, { append = function(s)
      if 20 < s.patches then return { status = 410, body = {} } end
      return { status = 204, headers = merged({ ["upload-offset"] = tostring(#s.bytes) }, ietf_done(ref, false)) }
    end })
    local _, ent = scripted_open(ref, s, { session = { chunk = 1000, attempts = 3 } })
    conflicted(function() return ent:send(session_content(17)) end, "no advance")
    assert.are.equal(3, s.patches)
  end)

  add("H32: an empty source completes the session the dialect's way", function(ref)
    for kinds = 1, has("stream") and 2 or 1 do
      local s = scripted_session(ref)
      local c, ent = scripted_open(ref, s, {}, 0)
      local source = kinds == 2 and c.binary.stream(function() return nil end, { size = 0 }) or ""
      local out, err = ent:send(source)
      assert.is_nil(err)
      assert.are.equal(ent, out)
      assert.are.same(ref.dialect == "ietf" and { "?1" } or {}, s.puts)
      assert.is_true(s.complete, "the server does not hold the upload complete")
    end
  end)

  add("a stream that declares no bytes and gives some is refused by send()", function(ref)
    if not has("stream") then return end
    local s = scripted_session(ref)
    local c, ent = scripted_open(ref, s, {}, 0)
    local pieces = { "abc" }
    local source = c.binary.stream(function() return table.remove(pieces) end, { size = 0 })
    refuses("binary_source_refused", function() return ent:send(source) end)
    assert.are.equal(0, s.patches)
  end)

  add("H32: the IETF upload ends only when the server says it is complete", function(ref)
    if ref.dialect ~= "ietf" then return end
    local unconfirmed = scripted_session(ref, { append = function(s, offset, body, last)
      if offset ~= #s.bytes then return nil end
      s.bytes = s.bytes .. body
      return { status = 204, headers = merged({ ["upload-offset"] = tostring(#s.bytes) },
        last and { ["upload-complete"] = "?0" } or {}) }
    end })
    local _, first = scripted_open(ref, unconfirmed, { session = { chunk = 1000 } })
    conflicted(function() return first:send(session_content(18)) end, "unconfirmed")
    assert.are.equal(2, unconfirmed.reads)

    local confirmed = scripted_session(ref, { append = function(s, offset, body, last)
      if offset ~= #s.bytes then return nil end
      s.bytes = s.bytes .. body
      s.complete = last
      if last then
        return { status = 200, headers = { ["upload-complete"] = "?1" }, body = { id = "s1" } }
      end
      return { status = 204, headers = { ["upload-offset"] = tostring(#s.bytes) } }
    end })
    local _, second = scripted_open(ref, confirmed, { session = { chunk = 1000 } })
    assert.are.equal(second, (second:send(session_content(18))))
    same(session_content(18), confirmed.bytes)
  end)

  add("H32: an IETF append answered with Upload-Complete alone took all it was sent", function(ref)
    if ref.dialect ~= "ietf" then return end
    local s = scripted_session(ref, { append = function(s, offset, body, last)
      if offset ~= #s.bytes then return nil end
      s.bytes = s.bytes .. body
      s.complete = last
      return { status = 204, headers = ietf_done(ref, last) }
    end })
    local _, ent = scripted_open(ref, s, { session = { chunk = 1000 } })
    assert.are.equal(ent, (ent:send(session_content(18))))
    same(session_content(18), s.bytes)
    assert.are.same({ 5, 1 }, { s.patches, s.reads })
  end)

  add("H32: an IETF upload whose target refuses it is over", function(ref)
    if ref.dialect ~= "ietf" then return end
    for _, case in ipairs({ { 403, 1 }, { 422, 5 } }) do
      local status, at = case[1], case[2]
      local s = scripted_session(ref, { append = function(s, _offset, body)
        if at ~= s.patches then return nil end
        s.bytes = s.bytes .. body
        s.complete = true
        return { status = status, headers = ietf_done(ref, true), body = { message = "refused" } }
      end })
      local c, ent = scripted_open(ref, s, { session = { chunk = 1000 } })
      assert.are.equal(status, refused(function() return ent:send(session_content(18)) end).status)
      local again = conflicted(function() return ent:send(session_content(18)) end, "sent again")
      assert.is_truthy(msg_of(again):find("ended with HTTP " .. status, 1, true), msg_of(again))
      assert.are.same({ at, 1 }, { s.patches, s.reads })
      local token = json.decode(json.encode((ent:token())))
      assert.are.equal(status, token.refused)
      assert.are.equal("binary_resume_invalid",
        code_of(refused(function() return c[ref.accessor](c):resume(token) end)))
    end
  end)

  add("H32: an IETF upload that is complete before its last byte is refused", function(ref)
    if ref.dialect ~= "ietf" then return end
    local function early(patches, script)
      local s = scripted_session(ref, script)
      local _, ent = scripted_open(ref, s, { session = { chunk = 1000 } })
      local err = conflicted(function() return ent:send(session_content(18)) end, "complete early")
      assert.is_truthy(msg_of(err):find("before its last byte", 1, true), msg_of(err))
      assert.are.same({ patches, 1 }, { s.patches, s.reads })
    end
    for _, stated in ipairs({ { ["upload-offset"] = "1000" }, {} }) do
      early(1, { append = function()
        return { status = 204, headers = merged(stated, ietf_done(ref, true)) }
      end })
    end
    early(0, { read = function(s)
      return { status = 200, headers = merged({ ["upload-offset"] = "1000" }, ietf_done(ref, true)),
        body = { id = "s1", size = s.size, offset = 1000 } }
    end })
  end)

  add("H32: a parameter on a header of the IETF dialect changes nothing", function(ref)
    if ref.dialect ~= "ietf" then return end
    local function stated(s)
      return { ["upload-offset"] = #s.bytes .. ";a=1", ["upload-length"] = s.size .. ";a",
        ["upload-complete"] = (s.complete and "?1" or "?0") .. ';a="b;c"',
        ["upload-limit"] = 'max-size=9000;a, max-append-size=2000;a="b"' }
    end
    local s = scripted_session(ref, {
      read = function(s) return { status = 200, headers = stated(s), body = { id = "s1", offset = #s.bytes } } end,
      append = function(s, offset, body, last)
        if offset ~= #s.bytes then return nil end
        s.bytes = s.bytes .. body
        s.complete = last
        return { status = 204, headers = stated(s) }
      end,
    })
    local _, ent = scripted_open(ref, s, {})
    assert.are.equal(ent, (ent:send(session_content(18))))
    same(session_content(18), s.bytes)
    assert.are.same({ 3, 1 }, { s.patches, s.reads })
  end)

  add("H33: a server that rewinds after every success fails within attempts", function(ref)
    local s = scripted_session(ref, { append = function(s, offset, body)
      if 50 < s.patches then return nil end
      if offset ~= 0 then
        s.bytes = ""
        return { status = 409, headers = { ["upload-offset"] = "0" } }
      end
      s.bytes = body
      return { status = 204, headers = merged({ ["upload-offset"] = tostring(#s.bytes) }, ietf_done(ref, false)) }
    end })
    local _, ent = scripted_open(ref, s, { session = { chunk = 1000, attempts = 3 } })
    conflicted(function() return ent:send(session_content(19)) end, "rewinds")
    assert.is_true(s.patches <= 6, "appends sent: " .. s.patches)
  end)

  -- Lua has no promise: a callback fails by raising, a string or a table.
  add("H22: a progress callback that throws, or rejects, changes nothing in send()", function(ref)
    local sources = { { "bytes", function() return session_content(20) end } }
    if has("stream") then
      sources[#sources + 1] = { "stream", function(c)
        return c.binary.stream(chunks_of(session_content(20), 500), { size = SESSION_SIZE }) end }
    end
    for _, source in ipairs(sources) do
      for _, fail in ipairs({ function() error("caller bug") end,
        function() error({ code = "caller_bug" }, 0) end }) do
        local s = scripted_session(ref)
        local c, ent = scripted_open(ref, s, { session = { chunk = 1000 } })
        local calls = 0
        local out, err = ent:send(source[2](c), nil, { progress = function() calls = calls + 1 fail() end })
        assert.is_nil(err, source[1])
        assert.are.equal(ent, out, source[1])
        same(session_content(20), s.bytes, source[1])
        assert.are.equal(1, s.reads, source[1])
        assert.is_true(0 < calls, source[1])
      end
    end
  end)

  add("H22: a progress callback that throws does not cut a put()'s body", function(ref)
    local write = FOUND.write[1]
    if ref ~= FOUND_S[1] or write == nil then return end
    local content = string.rep("\7", 70000)
    local file = tmpdir() .. "/up.bin"
    spew(file, content)
    local sources = {}
    if has("stream") then
      sources[#sources + 1] = { "stream", function(c)
        return c.binary.stream(chunks_of(content, 7000), { size = #content }) end }
    end
    if has("fs") then
      sources[#sources + 1] = { "path", function(c) return c.binary.path(file) end }
    end
    for _, source in ipairs(sources) do
      local arrived = {}
      local c = via(function(_url, def)
        local ok, body = pcall(body_of, def.body)
        if not ok then return nil, body end
        arrived[#arrived + 1] = #body
        return json_reply(), nil
      end)
      local ent, h = handle(c, write)
      local out, err = h:put(source[2](c), nil, { progress = function() error("caller bug") end })
      assert.is_nil(err, source[1])
      assert.are.equal(ent, out, source[1])
      assert.are.same({ #content }, arrived, source[1])
    end
  end)

  -- A caller's stream is a function or a file handle: the handle is what the
  -- SDK can let go, by closing it.
  add("H35: send() lets the caller's stream go, whatever the end", function(ref)
    if not has("stream") then return end
    for _, status in ipairs({ 410, 413 }) do
      local s = scripted_session(ref, { append = function() return { status = status, body = {} } end })
      local c, ent = scripted_open(ref, s, { session = { chunk = 1000 } })
      local f = caller_stream(SESSION_SIZE)
      assert.is_not_nil(refused(function() return ent:send(c.binary.stream(f, { size = SESSION_SIZE })) end))
      assert.are.equal("closed file", io.type(f), status .. ": the caller's stream was kept")
    end
    local unread = scripted_session(ref, { read = function() return { status = 410, body = {} } end })
    local early_c, early = scripted_open(ref, unread)
    local f = caller_stream(SESSION_SIZE)
    refuses("binary_session_expired", function()
      return early:send(early_c.binary.stream(f, { size = SESSION_SIZE })) end)
    assert.are.equal("closed file", io.type(f), "the unread stream was kept")

    local s = scripted_session(ref)
    local c, ent = scripted_open(ref, s, { session = { chunk = 1000 } }, 3000)
    local g = caller_stream(SESSION_SIZE)
    assert.are.equal(ent, (ent:send(c.binary.stream(g), { size = 3000 })))
    assert.are.equal(3000, #s.bytes)
    assert.are.equal("closed file", io.type(g), "the longer stream was kept after the send")
  end)

  -- A session the server dropped after its first append, and its token.
  local function dropped(ref, content)
    local s = scripted_session(ref, { append = function(s)
      if s.patches == 2 then return { status = 500, body = {} } end
    end })
    local _, ent = scripted_open(ref, s, { session = { chunk = 1000, attempts = 1 } })
    assert.is_not_nil(refused(function() return ent:send(content) end))
    return s, json.decode(json.encode((ent:token())))
  end

  add("H36: a resumed session refuses a source of another size", function(ref)
    local s, token = dropped(ref, session_content(21))
    assert.are.equal(1000, token.offset)
    local other = client("http://api.test", {}, { system = { fetch = s.fetch } })
    local again = other[ref.accessor](other)
    local patches = s.patches
    local bigger = session_content(21) .. session_content(21)
    refuses("binary_resume_invalid", function() return assert(again:resume(token)):send(bigger) end)
    refuses("binary_resume_invalid", function()
      return assert(again:resume(token)):send(session_content(21), { size = 6000 }) end)
    assert.are.equal(patches, s.patches)

    local fresh = scripted_session(ref)
    local _, ent = scripted_open(ref, fresh)
    refuses("binary_source_refused", function() return ent:send(session_content(21), { size = 6000 }) end)
    local told = scripted_session(ref, { read = function(s) return { status = 200,
      headers = { ["upload-offset"] = "0", ["upload-length"] = "6000" },
      body = { id = "s1", size = s.size, offset = 0 } } end })
    local _, opened_ent = scripted_open(ref, told)
    refuses("binary_source_refused", function() return opened_ent:send(session_content(21)) end)
    assert.are.equal(0, fresh.patches + told.patches)
  end)

  add("H36: a resumed session refuses a source of other content, and takes its own", function(ref)
    local s, token = dropped(ref, session_content(22))
    assert.are.equal(sha256_of(session_content(22):sub(1, 1000)), token.sha256)
    local other = client("http://api.test", { session = { chunk = 1000 } }, { system = { fetch = s.fetch } })
    local again = other[ref.accessor](other)
    local patches = s.patches
    refuses("binary_resume_invalid", function()
      return assert(again:resume(token)):send(session_content(23)) end)
    assert.are.equal(patches, s.patches)
    local resumed = assert(again:resume(token))
    assert.are.equal(resumed, (resumed:send(session_content(22))))
    same(session_content(22), s.bytes)
    assert.are.equal(sha256_of(session_content(22)), assert(resumed:token()).sha256)
  end)

  add("H39: a token naming credentials, another scheme or an unlisted origin is refused", function(ref)
    local function token(extra)
      return merged({ ["binary$"] = "session", entity = ref.entity, dialect = ref.dialect,
        match = { id = "s1" }, offset = 0, size = 10 }, extra)
    end
    local c = client("http://api.test", { hosts = { "cdn.test" } })
    local ent = c[ref.accessor](c)
    for _, extra in ipairs({
      { url = "http://user:pw@api.test/upload/s1" },
      { url = "ftp://api.test/upload/s1" },
      { url = "ftp://cdn.test/upload/s1" },
      { url = "javascript:alert(1)" },
      { url = "http://elsewhere.test/upload/s1" },
      { offset = 11 },
      { sha256 = "not a digest" },
    }) do
      refuses("binary_resume_invalid", function() return ent:resume(token(extra)) end)
    end
    for _, url in ipairs({ "http://api.test/upload/s1", "https://cdn.test/upload/s1" }) do
      assert.are.equal(url, assert(assert(ent:resume(token({ url = url }))):token()).url)
    end
  end)

  add("H39: a session whose Location is a query alone keeps the path of its create", function(ref)
    local s = scripted_session(ref, { location = "?upload_id=s1" })
    local _, ent = scripted_open(ref, s)
    assert.are.equal(s.asked:match("^[^?]*") .. "?upload_id=s1", (ent:token()).url)
  end)

  add("H39: resume() makes the token's URL and record a secret of the client", function(ref)
    local c = client("http://api.test")
    local url = "http://api.test/upload/s1?sig=CAPSIG-r5t6y7u8i9"
    local id = "CAPID-o9i8u7y6t5"
    assert(c[ref.accessor](c):resume({ ["binary$"] = "session", entity = ref.entity,
      dialect = ref.dialect, match = { id = id }, offset = 0, url = url }))
    local seen = json.encode(c:get_utility().clean(c:get_root_ctx(), { url = url, id = id }))
    assert.is_true(seen:find("CAPSIG", 1, true) == nil and seen:find(id, 1, true) == nil, seen)
  end)

  add("H39: an append limit below the floor is refused; a limit of zero is none", function(ref)
    if ref.dialect ~= "ietf" then return end
    for _, row in ipairs({ { "500", 0 }, { "0", 5 } }) do
      local limit, patches = row[1], row[2]
      local s = scripted_session(ref, { read = function(s) return { status = 200,
        headers = merged({ ["upload-offset"] = tostring(#s.bytes),
          ["upload-limit"] = "max-append-size=" .. limit }, ietf_done(ref, s.complete)),
        body = { id = "s1", size = s.size, offset = #s.bytes } } end })
      local _, ent = scripted_open(ref, s, { session = { chunk = 1000 } })
      if limit == "500" then
        local err = conflicted(function() return ent:send(session_content(24)) end, "limit")
        assert.is_truthy(msg_of(err):find("500", 1, true), msg_of(err))
      else
        assert(ent:send(session_content(24)))
      end
      assert.are.equal(patches, s.patches, "max-append-size=" .. limit)
    end
  end)

  add("a chunk option of 0 takes the default chunk", function(ref)
    local s = scripted_session(ref)
    local _, ent = scripted_open(ref, s, { session = { chunk = 0 } })
    assert(ent:send(session_content(25)))
    assert.are.equal(1, s.patches)
    same(session_content(25), s.bytes)
  end)

  add("a source in a field the operation does not declare binary is refused, unsent", function(ref)
    local s = scripted_session(ref)
    local c = client("http://api.test", {}, { system = { fetch = s.fetch } })
    refuses("binary_source_refused", function()
      return c[ref.accessor](c):create({ size = 5, note = c.binary.bytes("x") }) end)
    assert.are.equal(0, s.size)
  end)

  add("a source that changes, says more than it has, or is spent is refused", function(ref)
    local write = FOUND.write[1]
    if ref ~= FOUND_S[1] or write == nil then return end
    local calls = {}
    local c = via(function(_url, def)
      local ok, body = pcall(body_of, def.body)
      if not ok then return nil, body end
      calls[#calls + 1] = #body
      return json_reply(), nil
    end)
    if has("stream") then
      local more = c.binary.stream(chunks_of(string.rep("\0", 4000), 4000), { size = 3000 })
      local _, h = handle(c, write)
      local err = refuses("binary_source_refused", function() return h:put(more) end)
      assert.is_truthy(msg_of(err):find("more than the 3000 bytes", 1, true), msg_of(err))

      calls = {}
      local once = c.binary.stream(chunks_of(string.rep("\0", 100), 100), { size = 100 })
      local _, h1 = handle(c, write)
      assert(h1:put(once))
      local _, h2 = handle(c, write)
      refuses("binary_source_spent", function() return h2:put(once) end)
      assert.are.same({ 100 }, calls)
    end
    if has("fs") then
      local file = tmpdir() .. "/grows.bin"
      spew(file, string.rep("\1", 3000))
      local named = c.binary.path(file)
      local f = assert(io.open(file, "ab"))
      f:write(string.rep("\2", 10))
      f:close()
      local _, h = handle(c, write)
      local err = refuses("binary_source_refused", function() return h:put(named) end)
      assert.is_truthy(msg_of(err):find("changed size", 1, true), msg_of(err))
    end
  end)

  setup(function()
    if not SOCKET then return end
    ctl = tmpdir()
    local routes = {}
    for _, ref in ipairs(FOUND_S) do
      routes[#routes + 1] = string.format("{ path = %q, dialect = %q }", ref.path, ref.dialect)
    end
    spew(ctl .. "/routes", "return { " .. table.concat(routes, ", ") .. " }")
    set_fault()
    spew(ctl .. "/log", "")
    spew(ctl .. "/listener.lua", SESSION_LISTENER)
    proc = assert(io.popen(interpreter() .. " " .. ctl .. "/listener.lua " .. ctl .. " " .. SESSION_SIGNED, "r"))
    port = proc:read("*l")
    base = "http://127.0.0.1:" .. tostring(port)
  end)

  teardown(function()
    if proc ~= nil then
      spew(ctl .. "/stop", "")
      proc:close()
    end
    say("binary: session ran " .. ran .. " case(s), " .. failed .. " failed")
    cleanup()
  end)

  for _, ref in ipairs(FOUND_S) do
    for _, kase in ipairs(cases) do
      local named = kase.name:sub(1, #"send() names") == "send() names"
      local name = ref.entity .. " (" .. ref.dialect .. "): " .. kase.name
      local moot = kase.name == HELD_ARGUMENTS and #session_args(ref) == 0
      if named ~= has(plugin(ref)) and not moot then
        if kase.listener and not SOCKET then
          pending(name .. ": needs LuaSocket for its listener")
        else
          it(name, function()
            ran = ran + 1
            if ctl ~= nil then
              set_fault()
              spew(ctl .. "/log", "")
            end
            local ok, err = pcall(kase.run, ref)
            if not ok then
              failed = failed + 1
              error(err, 0)
            end
          end)
        end
      end
    end
  end
end)

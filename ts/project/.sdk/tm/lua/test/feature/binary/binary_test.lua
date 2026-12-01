-- ProjectName SDK binary feature test
--
-- Every binary slot this SDK has, moved through the binary feature against a
-- local listener that honours ranges and validators, serves digests and a
-- file name, and misbehaves when a case asks it to. The slots come from the
-- client's own config, so no case names an entity. The listener is a second
-- Lua process: the transport blocks this one.

local sdk = require("project-name-_sdk")
local json = require("dkjson")

local PROBE = sdk.new({ base = "http://127.0.0.1:1" })
local CONFIG = PROBE:get_root_ctx().config

-- The plugins this SDK was generated with, as the active feature holds them.
local PLUGINS = {}
for _, name in ipairs(rawget(sdk.new({ base = "http://127.0.0.1:1",
  feature = { binary = { active = true } } }), "_binary"):plugin_names()) do
  PLUGINS[name] = true
end
local function has(name) return PLUGINS[name] == true end

local ETAG = '"v1"'
local SIZE = 70000


local function interpreter()
  if os.getenv("LUA") ~= nil then
    return os.getenv("LUA")
  end
  local i = -1
  while arg ~= nil and arg[i - 1] ~= nil do
    i = i - 1
  end
  local first = arg ~= nil and arg[i] or nil
  if type(first) == "string" and first:match("lua[%d%.]*$") then
    return first
  end
  return "lua"
end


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


local function tmpdir()
  local name = os.tmpname()
  os.remove(name)
  assert(os.execute("mkdir -p '" .. name .. "'"))
  return name
end


local function listing(dir)
  local out = {}
  local p = io.popen("ls -A '" .. dir .. "'")
  for line in p:lines() do
    out[#out + 1] = line
  end
  p:close()
  table.sort(out)
  return out
end


local function slurp(file)
  local f = assert(io.open(file, "rb"))
  local out = f:read("a")
  f:close()
  return out
end


local function spew(file, content)
  local f = assert(io.open(file, "wb"))
  f:write(content)
  f:close()
end


local CTL = tmpdir()


-- The listener, as a script of its own: it serves one connection at a time,
-- reads the case's fault and file name from a file, and records every
-- request, one hex-encoded line each.
local LISTENER = [==[
local socket = require("socket")
local CTL, SIZE, ETAG = arg[1], tonumber(arg[2]), arg[3]
local ok, digest = pcall(dofile, "feature/binary/plugin/digest/digest_plugin.lua")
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
    local headers = {}
    while true do
      local h = conn:receive("*l")
      if h == nil or h == "" then break end
      local k, v = h:match("^([^:]+):%s*(.*)$")
      if k then headers[k:lower()] = v end
    end
    local body = ""
    if headers["content-length"] then
      local n = tonumber(headers["content-length"])
      if n > 0 then body = conn:receive(n) or "" end
    elseif (headers["transfer-encoding"] or ""):lower():find("chunked") then
      while true do
        local size = tonumber((conn:receive("*l") or "0"):match("%x+") or "0", 16)
        if size == 0 then conn:receive("*l") break end
        body = body .. (conn:receive(size) or "")
        conn:receive("*l")
      end
    end
    local method, target = line:match("^(%S+)%s+(%S+)")
    local url = (target or ""):match("^[^?]*")
    local cf = io.open(CTL .. "/fault", "rb")
    local fault, name = "", "take.bin"
    if cf then local t = load(cf:read("a"))() cf:close() fault, name = t.fault, t.name end
    local log = io.open(CTL .. "/arrivals", "ab")
    local hs = {}
    for k, v in pairs(headers) do hs[#hs + 1] = hex(k) .. "=" .. hex(v) end
    log:write(hex(method or ""), " ", hex(url), " ", table.concat(hs, ","), " ", hex(body), "\n")
    log:close()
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
      if a and fault ~= "norange" then
        local s, e
        if a == "" then s, e = SIZE - tonumber(b), SIZE - 1 else s, e = tonumber(a), math.min(tonumber(b), SIZE - 1) end
        if fault == "badrange" then s, e = s + 1, e + 1 end
        local part = file:sub(s + 1, e + 1)
        h["content-range"] = "bytes " .. s .. "-" .. e .. "/" .. SIZE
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
  end
end
]==]


local function set_fault(fault, name)
  spew(CTL .. "/fault", string.format("return { fault = %q, name = %q }", fault or "", name or "take.bin"))
  spew(CTL .. "/arrivals", "")
end


local function arrivals()
  local out = {}
  local f = io.open(CTL .. "/arrivals", "rb")
  if f == nil then
    return out
  end
  for line in f:lines() do
    local m, u, hs, b = line:match("^(%x*) (%x*) ([%x=,]*) (%x*)$")
    if m ~= nil then
      local headers = {}
      for k, v in hs:gmatch("(%x*)=(%x*)") do
        headers[unhex(k)] = unhex(v)
      end
      out[#out + 1] = { method = unhex(m), url = unhex(u), headers = headers, body = unhex(b) }
    end
  end
  f:close()
  return out
end


local function sha(alg, body)
  local digest = dofile("feature/binary/plugin/digest/digest_plugin.lua")
  local h = digest.binaryDigest.hasher(alg)
  h.update(body)
  return alg .. "=:" .. h.digest() .. ":"
end


local function accessors(client)
  local out = {}
  for name in pairs(CONFIG.entity) do
    local accessor = name:gsub("_(%l)", string.upper):gsub("^%l", string.upper)
    local ok, ent = pcall(function() return client[accessor](client) end)
    if ok and type(ent) == "table" and ent.get_name ~= nil and ent:get_name() == name then
      out[name] = accessor
    end
  end
  return out
end


local function params(point)
  local out = {}
  for _, part in ipairs(point.parts or {}) do
    local name = type(part) == "string" and part:match("^{(.+)}$") or nil
    if name ~= nil then
      out[name] = "p1"
    end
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
  table.sort(keys)
  return keys
end


-- The slots: an action's (or the entity's own) raw binary load, and its raw
-- binary upload by update, patch or create.
local function slots()
  local acc = accessors(PROBE)
  local out = { read = {}, write = {}, multipart = {} }
  for _, ename in ipairs(sorted(CONFIG.entity)) do
    local accessor = acc[ename]
    local ops = accessor ~= nil and (CONFIG.entity[ename].op or {}) or {}
    for _, opname in ipairs(sorted(ops)) do
      for _, point in ipairs(ops[opname].points or {}) do
        local slot = action_of(point) or ""
        local one = { entity = ename, accessor = accessor, slot = slot, op = opname, point = point }
        local rs, rb = point.response, point.body
        if opname == "load" and type(rs) == "table" and rs.kind == "raw" and rs.binary == true then
          out.read[#out.read + 1] = one
        end
        local writes = opname == "update" or opname == "patch" or opname == "create"
        if writes and type(rb) == "table" and rb.kind == "raw" and rb.binary == true then
          local seen = false
          for _, w in ipairs(out.write) do
            seen = seen or (w.entity == ename and w.slot == slot)
          end
          if not seen then
            out.write[#out.write + 1] = one
          end
        end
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
  return out
end


local FOUND = slots()

-- An SDK built with every feature need not declare a binary slot; the binary
-- lane requires the counted lines, so a skip there still fails it.
local NO_SLOT = 0 == #FOUND.read + #FOUND.write + #FOUND.multipart
if NO_SLOT then
  print("binary: skipped, this SDK declares no binary slot")
end


local function client(base, opts, sdkopts)
  local options = { base = base }
  for k, v in pairs(sdkopts or {}) do
    options[k] = v
  end
  local fopts = { active = true }
  for k, v in pairs(opts or {}) do
    fopts[k] = v
  end
  options.feature = { binary = fopts }
  return sdk.new(options)
end


local function handle(c, slot)
  local ent = c[slot.accessor](c)
  ent:data_set(params(slot.point))
  ent:match_set(params(slot.point))
  return ent, slot.slot == "" and ent:binary() or ent:binary(slot.slot)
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
      h[k:lower()] = v
    end
    return { status = code, statusText = "OK", headers = h, json = function() return nil end,
      stream = function() local c = once once = nil return c end }, nil
  end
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

  add("past maxBuffer is refused in memory", function(base)
    local _, h = handle(client(base, {}, { maxBuffer = 100 }), slot)
    assert.are.equal("binary_too_large", code_of(refused(function() return h:bytes() end)))
  end)

  add("past maxBuffer with no declared length is refused as it arrives", function(base)
    set_fault("chunked")
    local _, h = handle(client(base, {}, { maxBuffer = 100 }), slot)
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

  add("requireDigest refuses a file with no digest", function(base)
    set_fault("nodigest")
    local _, h = handle(client(base, { requireDigest = true }), slot)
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

    add("an undeclared length past maxBytes fails, and leaves no partial file", function(base)
      set_fault("chunked")
      local dir = tmpdir()
      local _, h = handle(client(base, { maxBytes = 100 }), slot)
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

  if has("digest") then
    add("put() sends a digest of the content", function(base)
      local c = client(base)
      local _, h = handle(c, slot)
      assert(h:put(c.binary.bytes(content), { digest = "sha-256" }))
      assert.are.equal(sha("sha-256", content), arrivals()[1].headers["repr-digest"])
    end)

    add("SHA-256 and SHA-512 match the published vectors", function()
      local digest = dofile("feature/binary/plugin/digest/digest_plugin.lua")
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

    add("a source that breaks mid-send fails with its own error", function(base)
      local c = client(base, { idle = 5000, connect = 5000 })
      local _, h = handle(c, slot)
      local sent = 0
      local src = c.binary.stream(function()
        sent = sent + 1
        if sent > 1 then error("the source broke mid-send", 0) end
        return string.rep("x", 65536)
      end)
      local err = refused(function() return h:put(src) end)
      assert.is_truthy(msg_of(err):find("the source broke mid-send", 1, true), msg_of(err))
      -- The listener records the broken request once it sees the connection
      -- end, which must not land in the next case.
      for _ = 1, 100 do
        if 0 < #arrivals() then break end
        require("socket").sleep(0.02)
      end
    end)

    add("a stream source moves past maxBuffer", function(base)
      local c = client(base, {}, { maxBuffer = 1024 })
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
  if not has("fs") and not has("stream") then
    return {}
  end
  local field
  for _, f in ipairs(slot.point.body.fields) do
    if f.binary == true then
      field = f
      break
    end
  end
  local content = "part\0\255" .. label
  return { {
    name = label .. ": a multipart body streams its file part",
    run = function(base)
      local c = client(base)
      local src
      if has("fs") then
        local dir = tmpdir()
        spew(dir .. "/part.bin", content)
        src = c.binary.path(dir .. "/part.bin", { type = "application/octet-stream" })
      else
        local once = content
        src = c.binary.stream(function() local x = once once = nil return x end, { name = "part.bin" })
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
      }, { feature = { binary = { active = true } } })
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
      }, { feature = { binary = { active = true } } })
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
      local function offline()
        local c = sdk.test({
          entity = { [slot.entity] = { p1 = params(slot.point) } },
          binary = { [slot.entity] = { p1 = { [slot.slot == "" and "$body" or slot.slot] =
            { data = "before", type = read.point.response.media } } } },
        }, { feature = { binary = { active = true } } })
        return c, handle(c, slot)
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


describe("binary: store", function()
  if NO_SLOT then
    pending("this SDK declares no binary slot")
    return
  end
  local STORE = store_cases()
  local ran, failed = 0, 0

  teardown(function()
    print("binary: store ran " .. ran .. " case(s), " .. failed .. " failed")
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


describe("binary", function()
  if NO_SLOT then
    pending("this SDK declares no binary slot")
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

  teardown(function()
    spew(CTL .. "/stop", "")
    proc:close()
    print("binary: ran " .. ran .. " case(s), " .. failed .. " failed")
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
end)

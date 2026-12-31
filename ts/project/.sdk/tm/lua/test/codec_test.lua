-- ProjectName SDK body codec test
--
-- Every form, multipart and raw point this SDK has, driven through a real
-- entity operation against a local listener that decodes what arrives. The
-- cases come from the client's own config, so no case names an entity. The
-- listener is a second Lua process: the transport blocks this one.

local sdk = require("project-name-_sdk")
local runner = require("test.runner")
local ascii = require("utility.ascii")

local PROBE = sdk.new(runner.at_path({ base = "http://127.0.0.1:1", auth = { active = false } }))
local CONFIG = PROBE:get_root_ctx().config
-- Only an SDK with an operation that answers a text carries its reader.
local READS_TEXT = type((PROBE:get_utility().codec or {}).raw) == "function"

-- Busted's progress marks share stdout, so a suite line starts a line of
-- its own.
local function say(line)
  io.write("\n", line, "\n")
end


-- The interpreter running this suite, for the listener.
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


local LISTENER = [[
local socket = require("socket")
local answer = dofile(arg[1])
local server = assert(socket.bind("127.0.0.1", 0))
local _, port = server:getsockname()
io.write(port, "\n")
io.flush()
server:settimeout(30)
local conn = assert(server:accept())
conn:settimeout(30)
local line = conn:receive("*l")
local headers = {}
while true do
  local h = conn:receive("*l")
  if h == nil or h == "" then break end
  local k, v = h:match("^([^:]+):%s*(.*)$")
  if k ~= nil then headers[k:lower()] = v end
end
local body = ""
local len = tonumber(headers["content-length"] or "0") or 0
if 0 < len then body = conn:receive(len) or "" end
local out = answer.body or ""
conn:send("HTTP/1.1 " .. (answer.status or 200) .. " OK\r\nContent-Type: " ..
  (answer.type or "application/json") .. "\r\n" ..
  (answer.more or "Content-Length: " .. #out .. "\r\nConnection: close\r\n") .. "\r\n" .. out)
-- With headers of the answer's own the body is no end: the client is to go,
-- unless they say that the connection closes.
if answer.more ~= nil and answer.more:find("^Connection: close") == nil then
  conn:settimeout(5)
  conn:receive(1)
end
conn:close()
local hex = function(s) return (s:gsub(".", function(c) return string.format("%02x", c:byte()) end)) end
io.write(hex(line or ""), "\n", hex(headers["content-type"] or ""), "\n", hex(body), "\n")
]]


local function unhex(s)
  return (s:gsub("%x%x", function(h) return string.char(tonumber(h, 16)) end))
end


local function lua_string(s)
  return string.format("%q", s)
end


-- One listener per request: it answers one connection with the given answer
-- and reports what arrived.
local function serve(answer)
  local script = os.tmpname()
  local f = assert(io.open(script, "w"))
  f:write(LISTENER)
  f:close()
  local afile = os.tmpname()
  f = assert(io.open(afile, "w"))
  f:write("return { status = ", tostring(answer.status or 200), ", type = ",
    lua_string(answer.type or "application/json"), ", body = ", lua_string(answer.body or ""),
    ", more = ", answer.more ~= nil and lua_string(answer.more) or "nil", " }")
  f:close()
  local proc = assert(io.popen(interpreter() .. " " .. script .. " " .. afile, "r"))
  local port = proc:read("*l")
  assert(port ~= nil, "the listener did not start")
  return {
    base = "http://127.0.0.1:" .. port,
    arrived = function()
      local line = proc:read("*l")
      local ctype = proc:read("*l")
      local body = proc:read("*l")
      proc:close()
      os.remove(script)
      os.remove(afile)
      assert(line ~= nil, "nothing arrived")
      return { line = unhex(line), type = unhex(ctype or ""), body = unhex(body or "") }
    end,
  }
end


-- An upload session's append is its driver's, not a slot: the generator
-- marks a session entity with the driver it emits.
local function session(accessor)
  return accessor ~= nil and type(PROBE[accessor](PROBE)._binary_session) == "function"
end


-- Headers that state a transfer's length, coding, range or condition. A value of a
-- test's own there would spoil it, so a point that requires one goes without.
local TRANSFER_HEADERS = { ["accept-encoding"] = true, ["content-length"] = true, ["if-match"] = true,
  ["if-none-match"] = true, ["if-range"] = true, range = true, ["transfer-encoding"] = true }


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
  local args = type(point.args) == "table" and point.args or {}
  for _, arg in ipairs(type(args.header) == "table" and args.header or {}) do
    if TRANSFER_HEADERS[ascii.lower(arg.orig or arg.name)] then out[arg.name] = nil end
  end
  return out
end


local function action_of(point)
  return type(point.select) == "table" and point.select["$action"] or nil
end


local function raw_binary(side)
  return type(side) == "table" and side.kind == "raw" and side.binary == true
end


-- The label of each endpoint left out, by the line that names it.
local LEFT = {}

local WRITES = { create = true, update = true, patch = true }


local function label_of(ename, opname, point)
  local action = action_of(point)
  return ename .. "." .. opname .. (action == nil and "" or ":" .. action)
end


local function is_coded(side)
  return type(side) == "table" and (side.kind == "form" or side.kind == "multipart" or side.kind == "raw")
end


-- An operation's endpoints that a call reaches without a transfer header, for which the
-- suite has no value: another one is left out, by name. A call reaches its operation's
-- only endpoint, and the only one without an action, whatever it lacks.
local function reachable(ename, opname)
  local points = ((CONFIG.entity[ename].op or {})[opname] or {}).points or {}
  local out, unnamed = {}, 0
  for _, point in ipairs(points) do
    if action_of(point) == nil then unnamed = unnamed + 1 end
  end
  for _, point in ipairs(points) do
    local rivals = action_of(point) == nil and unnamed or #points
    local needed, header = {}, nil
    for _, name in ipairs((point.select or {}).exist or {}) do needed[name] = 1 < rivals end
    for _, arg in ipairs((point.args or {}).header or {}) do
      local wire = arg.orig or arg.name
      if needed[arg.name] and TRANSFER_HEADERS[ascii.lower(wire)] then header = header or wire end
    end
    local label = label_of(ename, opname, point)
    if header == nil then
      out[#out + 1] = point
    elseif is_coded(point.body) or is_coded(point.response) then
      LEFT["codec: " .. label .. " left out, its endpoint requires " .. header] = label
    end
  end
  return out
end


-- Whether the entity has the point's slot: one by its action, or its own file's by a plain load.
local function has_slot(ops, point)
  local held = action_of(point) ~= nil
  for _, load in ipairs((ops.load or {}).points or {}) do
    held = held or (action_of(load) == nil and raw_binary(load.response))
  end
  return held
end


-- Whether a point moves a slot's bytes, as the generator defines a slot: a
-- raw binary load is a read; a raw binary update, patch or create a write, an
-- unnamed one only beside an unnamed read, and by the first of those
-- operations that writes it.
local function is_slot(ops, opname, point)
  if opname == "load" then
    return raw_binary(point.response)
  end
  if not (raw_binary(point.body) and has_slot(ops, point)) then
    return false
  end
  local name = action_of(point) or ""
  for _, writer in ipairs({ "update", "patch", "create" }) do
    for _, p in ipairs((ops[writer] or {}).points or {}) do
      if raw_binary(p.body) and (action_of(p) or "") == name then
        return writer == opname
      end
    end
  end
  return false
end


local function merge(...)
  local out = {}
  for _, t in ipairs({ ... }) do
    for k, v in pairs(t) do
      out[k] = v
    end
  end
  return out
end


local function select_of(point)
  local action = action_of(point)
  return action == nil and {} or { ["$action"] = action }
end


local function content(name)
  return "file:" .. name .. "\0\255\r\n--"
end


-- The data a form or multipart point is sent, and the parts it must arrive as.
local function plan(client, body)
  local data, expect = {}, {}
  local form = body.kind == "form"
  for _, field in ipairs(body.fields or {}) do
    local name = field.name
    if field.binary == true then
      local ftype = (not form) and (field.media or "application/octet-stream") or nil
      data[name] = client.binary.bytes(content(name), { name = "/local/dir/" .. name .. ".bin", type = ftype })
      expect[#expect + 1] = form and { name = name, value = content(name) } or
        { name = name, file = content(name), filename = name:match("[^/\\]*$") .. ".bin", type = ftype }
    elseif field.style == "deepObject" then
      data[name] = field.list == true and { "a", "b c" } or { a = "b c", d = { { e = { "f" } } } }
      for _, pair in ipairs(field.list == true and { { "[]", "a" }, { "[]", "b c" } } or
        { { "[a]", "b c" }, { "[d][0][e][]", "f" } }) do
        expect[#expect + 1] = { name = name .. pair[1], value = pair[2] }
      end
    elseif field.list == true then
      data[name] = { "a", "b c" }
      expect[#expect + 1] = { name = name, value = "a" }
      expect[#expect + 1] = { name = name, value = "b c" }
    elseif type(field.join) == "string" then
      data[name] = { "a", "b" }
      expect[#expect + 1] = { name = name, value = "a" .. field.join .. "b" }
    else
      data[name] = 'v"' .. name .. "\r\n"
      expect[#expect + 1] = { name = name, value = 'v"' .. name .. "\r\n" }
    end
  end
  return data, expect
end


local function plain_find(s, needle, init)
  return string.find(s, needle, init, true)
end


local function multipart_parts(arrived)
  local boundary = arrived.type:match("boundary=([^;]+)")
  assert(boundary ~= nil, "no boundary in " .. arrived.type)
  local text = arrived.body
  local close = "--" .. boundary .. "--\r\n"
  assert(text:sub(-#close) == close, "the body does not close")
  local delim = "--" .. boundary
  local parts = {}
  local at = select(2, plain_find(text, delim, 1)) + 1
  while true do
    local nxt = plain_find(text, delim, at)
    if nxt == nil then break end
    local chunk = text:sub(at, nxt - 1)
    at = nxt + #delim
    local headend = plain_find(chunk, "\r\n\r\n", 1)
    local head = chunk:sub(3, headend - 1)
    local body = chunk:sub(headend + 4, -3)
    local name, filename, ctype
    for line in (head .. "\r\n"):gmatch("(.-)\r\n") do
      local n, rest = line:match('^Content%-Disposition: form%-data; name="([^"]*)"(.*)$')
      if n ~= nil then
        name = n
        filename = rest:match('^; filename="([^"]*)"$')
      end
      ctype = line:match("^Content%-Type: (.*)$") or ctype
    end
    assert(name ~= nil, "a part without a disposition: " .. head)
    parts[#parts + 1] = filename ~= nil and { name = name, file = body, filename = filename, type = ctype }
      or { name = name, value = body }
    if text:sub(at, at + 1) == "--" then break end
  end
  return parts
end


local function form_pairs(text)
  local out = {}
  for pair in text:gmatch("[^&]+") do
    local n, v = pair:match("^([^=]*)=?(.*)$")
    local dec = function(s)
      return (s:gsub("+", " "):gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
    end
    out[#out + 1] = { name = dec(n), value = dec(v) }
  end
  return out
end


local function only(list, expect)
  local want = {}
  for _, e in ipairs(expect) do
    want[e.name] = true
  end
  local out = {}
  for _, g in ipairs(list) do
    if want[g.name] then
      out[#out + 1] = g
    end
  end
  return out
end


local function sorted(tbl)
  local keys = {}
  for k in pairs(tbl) do keys[#keys + 1] = k end
  table.sort(keys, ascii.less)
  return keys
end


local function code_of(err)
  return type(err) == "table" and err.code or tostring(err)
end


-- A hook that adds request headers and keeps what the mock answered.
local function store_hook()
  local BaseFeature = require("feature.base_feature")
  local hook = setmetatable(BaseFeature.new(), { __index = BaseFeature })
  hook.name = "storehook"
  hook.active = true
  hook.add = {}
  hook.init = function() end
  -- The types stored are the test's own, so its read declares any.
  hook.PreRequest = function(self, ctx)
    for k, v in pairs(self.add) do
      ctx.spec.headers[k] = v
    end
    local response = ctx.point.response
    if type(response) == "table" and response.binary == true then
      ctx.point = merge(ctx.point, { response = merge(response, { media = "*/*" }) })
    end
  end
  hook.PreResponse = function(self, ctx)
    local res = ctx.response
    local headers = {}
    for k, v in pairs(res.headers or {}) do headers[k] = v end
    -- The body as the mock sent it, whatever the core read then takes of it.
    local body
    if type(res.stream) == "function" then
      local parts = {}
      while true do
        local c = res.stream()
        if c == nil then break end
        parts[#parts + 1] = c
      end
      body = table.concat(parts)
      local again = body
      res.stream = function() local c = again again = nil return c end
    elseif type(res.body) == "string" then
      body = res.body
    end
    self.seen = { status = res.status, headers = headers, body = body }
  end
  return hook
end


local function b64sha(text)
  local sha = require("utility.sha")
  return "sha-256=:" .. sha.base64(sha.sha256(text)) .. ":"
end


-- The mock's byte store answered at the transport, as a server would:
-- ranges, validators and digests on the slot of a seeded record.
local function mock_store_case(ename, accessor, read, write)
  local slot = action_of(read) or ""
  return { name = ename .. ': the mock answers slot "' .. slot .. '" as a server would', run = function()
    local hook = store_hook()
    local idmap = {}
    for _, point in ipairs({ read, write }) do
      for k in pairs(params(point)) do idmap[k] = "d1" end
    end
    local mock = function(opts)
      local client = runner.extended_client({ feature = { test = merge({ active = true }, opts) }, extend = { hook } })
      client.mode = "test"
      return client
    end
    local client = mock({ entity = { [ename] = { d1 = merge({ id = "d1" }, idmap) } },
      binary = { [ename] = { d1 = { [slot == "" and "$body" or slot] =
        { data = "0123456789", type = read.response.media } } } } })
    local handle = function(c)
      local ent = (c or client)[accessor](c or client)
      ent:data_set(merge({ id = "d1" }, idmap))
      ent:match_set(merge({ id = "d1" }, idmap))
      return ent:binary(slot ~= "" and slot or nil)
    end
    local get = function(add)
      hook.add = add or {}
      handle():bytes()
      hook.add = {}
      return hook.seen
    end
    local put = function(source, add)
      hook.add = add or {}
      handle():put(source)
      hook.add = {}
      return hook.seen.status
    end

    local whole = get()
    local etag = whole.headers.etag
    assert.are.same({ 200, "0123456789", "10", "bytes", b64sha("0123456789") }, { whole.status, whole.body,
      whole.headers["content-length"], whole.headers["accept-ranges"], whole.headers["repr-digest"] })
    assert.is_truthy(etag:match('^"%x+"$') and #etag == 34, "a strong etag")
    for _, r in ipairs({ { "bytes=2-4", "234", "bytes 2-4/10" }, { "bytes=7-", "789", "bytes 7-9/10" },
      { "bytes=-3", "789", "bytes 7-9/10" }, { "bytes=8-20", "89", "bytes 8-9/10" },
      { "bytes=-20", "0123456789", "bytes 0-9/10" } }) do
      local got = get({ range = r[1] })
      assert.are.same({ 206, r[2], r[3], tostring(#r[2]) },
        { got.status, got.body, got.headers["content-range"], got.headers["content-length"] }, r[1])
    end
    for _, r in ipairs({ "bytes=10-", "bytes=-0" }) do
      local got = get({ range = r })
      assert.are.same({ 416, "bytes */10" }, { got.status, got.headers["content-range"] }, r)
    end
    for _, r in ipairs({ "bytes=4-2", "bytes=0-1,4-5" }) do
      local got = get({ range = r })
      assert.are.same({ 200, "0123456789" }, { got.status, got.body }, r)
    end
    for _, inm in ipairs({ etag, '"other", W/' .. etag }) do
      local got = get({ ["if-none-match"] = inm })
      assert.are.same({ 304, { etag = etag } }, { got.status, got.headers }, inm)
    end
    assert.are.equal(200, get({ ["if-none-match"] = '"other"' }).status)
    assert.are.equal(412, get({ ["if-match"] = '"other"' }).status)
    assert.are.equal(200, get({ ["if-match"] = etag }).status)
    assert.are.equal(412, get({ ["if-match"] = "W/" .. etag }).status)
    assert.are.equal(200, get({ range = "bytes=0-0", ["if-range"] = '"other"' }).status)
    assert.are.equal(206, get({ range = "bytes=0-0", ["if-range"] = etag }).status)

    if write ~= nil then
      local bytes = function(data) return client.binary.bytes(data) end
      assert.are.equal(412, put(bytes("x"), { ["if-match"] = '"other"' }))
      assert.are.equal(412, put(bytes("x"), { ["if-none-match"] = "*" }))
      assert.are.equal(400, put(bytes("x"), { ["repr-digest"] = "sha-256=:AAAA:" }))
      assert.are.equal(200, put(bytes("\0\255\1"), { ["if-match"] = etag, ["content-type"] = "image/png" }))
      local after = get()
      assert.are.same({ "\0\255\1", "image/png" }, { after.body, after.headers["content-type"] })
      assert.are_not.equal(etag, after.headers.etag)
      local abc = { "bc", "a" }
      assert.are.equal(200, put(function() return table.remove(abc) end, { ["repr-digest"] = b64sha("abc") }))
      assert.are.equal("abc", get().body)
    end

    local none = mock({ entity = { [ename] = { d1 = merge({ id = "d1" }, idmap) } } })
    for _, add in ipairs({ {}, { ["if-match"] = "*" } }) do
      hook.add = add
      handle(none):bytes()
      assert.are.equal(404, hook.seen.status)
    end
    hook.add = {}
    if write ~= nil then
      -- A route with no path parameter names the one record held, so a
      -- record not held is written through a client that holds none.
      local in_path = table.concat(write.parts or {}, "/"):find("{", 1, true) ~= nil
      local owner = in_path and none or mock({ entity = { [ename] = {} } })
      local gone = owner[accessor](owner)
      local gid = { id = "gone" }
      for k in pairs(params(write)) do gid[k] = "gone" end
      gone:match_set(gid)
      gone:binary(slot ~= "" and slot or nil):put(owner.binary.bytes("x"))
      assert.are.equal(404, hook.seen.status)
    end
    local described = {}
    for _, f in ipairs(client.features) do
      if f.slots ~= nil then described[#described + 1] = f:slots() end
    end
    local text = require("dkjson").encode(described)
    assert.is_nil(text:find("0123456789", 1, true))
    assert.is_nil(text:find("abc", 1, true))
  end }
end


-- The slots of an entity that answer bytes, by name, and the write points of
-- any binary field, so the test feature's byte store is driven offline.
local function store_cases(acc)
  local out = {}
  for _, ename in ipairs(sorted(CONFIG.entity)) do
    local accessor = acc[ename]
    local ops = accessor ~= nil and (CONFIG.entity[ename].op or {}) or {}
    local reads, writes = {}, {}
    for _, point in ipairs(accessor ~= nil and reachable(ename, "load") or {}) do
      if raw_binary(point.response) then
        reads[action_of(point) or ""] = point
      end
    end
    for _, opname in ipairs({ "update", "patch", "create" }) do
      for _, point in ipairs(accessor ~= nil and reachable(ename, opname) or {}) do
        local slot = action_of(point) or ""
        if is_slot(ops, opname, point) and writes[slot] == nil then
          writes[slot] = { point = point, op = opname }
        end
      end
    end

    if next(reads) ~= nil then
      out[#out + 1] = { name = ename .. ": data_set() refuses a binary source, and keeps the record it had",
        run = function()
        local client = sdk.new(runner.at_path({ base = "http://127.0.0.1:1", auth = { active = false } }))
        local ent = client[accessor](client)
        ent:data_set({ title = "kept" })
        local ok, refused = pcall(ent.data_set, ent, { title = "lost", meta = { file = client.binary.bytes("x") } })
        assert.is_false(ok)
        assert.are.equal("binary_source_refused", code_of(refused))
        assert.is_truthy(tostring(refused.msg):find("meta.file", 1, true))
        assert.are.same({ title = "kept" }, ent:data_get())
      end }
    end

    local offline = function(point, extra)
      local client = sdk.test(merge({ entity = { [ename] = { p1 = params(point) } } }, extra or {}))
      local ent = client[accessor](client)
      ent:data_set(params(point))
      ent:match_set(params(point))
      return client, ent
    end

    for _, slot in ipairs(sorted(reads)) do
      local point = reads[slot]
      out[#out + 1] = mock_store_case(ename, accessor, point, (writes[slot] or {}).point)
      out[#out + 1] = { name = ename .. ': slot "' .. slot .. '" never written answers 404, and a seeded one its bytes',
        run = function()
        local _, ent = offline(point)
        local _, missing = ent:binary(slot ~= "" and slot or nil):bytes()
        assert.are.equal(404, type(missing) == "table" and missing.status or missing)
        local _, seeded = offline(point, { binary = { [ename] = { p1 = { [slot == "" and "$body" or slot] =
          { data = "seed\0" .. slot, type = point.response.media } } } } })
        assert.are.equal("seed\0" .. slot, (seeded:binary(slot ~= "" and slot or nil):bytes()))
      end }
      if writes[slot] ~= nil then
        local wpoint = writes[slot].point
        out[#out + 1] = { name = ename .. "." .. writes[slot].op .. ': slot "' .. slot ..
          '" round-trips offline, outside the record', run = function()
          local client, ent = offline(wpoint)
          ent:match_set(merge(params(reads[slot]), params(wpoint)))
          local bytes = content("offline " .. slot)
          local h = ent:binary(slot ~= "" and slot or nil)
          local got, err = h:put(client.binary.bytes(bytes, { type = wpoint.body.media }))
          assert.is_nil(err)
          assert.are.equal(ent, got)
          assert.are.equal(bytes, (h:bytes()))
          assert.is_nil(require("dkjson").encode(ent:data_get()):find("offline", 1, true))
          local store
          for _, f in ipairs(client.features) do
            if f.name == "test" then store = f:slots() end
          end
          local d = store[ename].p1[slot]
          assert.are.same({ "etag", "size", "type" }, sorted(d))
          assert.are.equal(#bytes, d.size)
        end }
      end
    end

    for _, point in ipairs(accessor ~= nil and reachable(ename, "create") or {}) do
      local rb = point.body
      if type(rb) == "table" and rb.kind == "multipart" then
        for _, field in ipairs(rb.fields or {}) do
          if field.binary == true and reads[field.name] ~= nil then
            out[#out + 1] = { name = ename .. '.create: multipart field "' .. field.name .. '" fills its slot offline',
              run = function()
              local client = sdk.test()
              local bytes = content("part " .. field.name)
              local ent = client[accessor](client)
              local _, err = ent:create(merge(params(point), select_of(point),
                { [field.name] = client.binary.bytes(bytes, { type = field.media }) }))
              assert.is_nil(err)
              assert.is_nil(require("dkjson").encode(ent:data_get()):find("part ", 1, true))
              local made = ent:data_get()
              local m = {}
              for k in pairs(params(reads[field.name])) do m[k] = made[k] or made.id end
              ent:match_set(m)
              assert.are.equal(bytes, (ent:binary(field.name):bytes()))
            end }
          end
        end
      end
    end

    -- A raw binary body that is no slot is the operation's own: in test mode
    -- it answers as declared, a record or text, and no bytes are kept.
    for _, opname in ipairs({ "create", "update", "patch" }) do
      for _, point in ipairs(accessor ~= nil and reachable(ename, opname) or {}) do
        local rb = point.body
        if type(rb) == "table" and rb.kind == "raw" and rb.binary == true
          and not has_slot(ops, point) and not session(accessor) then
          out[#out + 1] = { name = ename .. "." .. opname .. ": a plain raw binary body answers a record offline",
            run = function()
            local client = sdk.test({ entity = { [ename] = { p1 = params(point) } } })
            local ent = client[accessor](client)
            if opname ~= "create" then
              ent:data_set(params(point))
              ent:match_set(params(point))
            end
            local got, err = ent[opname](ent, merge(params(point), select_of(point),
              { ["$body"] = client.binary.bytes(content("plain " .. opname), { type = rb.media }) }))
            assert.is_nil(err)
            assert.are.equal(ent, got)
            local record = ent:data_get()
            if (point.response or {}).kind ~= "raw" then
              assert.is_not_nil(record.id, "the record has no id")
            end
            assert.is_nil(require("dkjson").encode(record):find("plain ", 1, true), "the bytes reached the record")
            for _, f in ipairs(client.features) do
              if f.name == "test" then assert.are.same({}, f:slots()[ename] or {}) end
            end
          end }
        end
      end
    end
  end
  return out
end


local function cases()
  local out = {}
  local acc = runner.accessors(PROBE)
  for _, ename in ipairs(sorted(CONFIG.entity)) do
    local accessor = acc[ename]
    local ops = accessor ~= nil and (CONFIG.entity[ename].op or {}) or {}
    for _, opname in ipairs(sorted(ops)) do
      for _, point in ipairs(reachable(ename, opname)) do
        local action = action_of(point)
        local label = label_of(ename, opname, point)
        local rb, rs = point.body, point.response
        local writes = WRITES[opname] == true

        if type(rb) == "table" and writes and (rb.kind == "form" or rb.kind == "multipart") then
          out[#out + 1] = { name = label .. " sends a " .. rb.kind .. " body", run = function()
            local net = serve({ body = '{"id":"p1"}' })
            local client = sdk.new(runner.at_path({ base = net.base, auth = { active = false } }))
            local data, expect = plan(client, rb)
            local ent = client[accessor](client)
            local _, err = ent[opname](ent, merge(params(point), select_of(point), data))
            local arrived = net.arrived()
            assert.is_nil(err)
            if rb.kind == "form" then
              assert.are.equal(rb.media, arrived.type)
              local want = {}
              for i, e in ipairs(expect) do want[i] = { name = e.name, value = e.value } end
              assert.are.same(want, only(form_pairs(arrived.body), expect))
            else
              assert.are.same(expect, only(multipart_parts(arrived), expect))
            end
          end }
        end

        local slot = writes and is_slot(ops, opname, point)
        -- Beside no slot, an upload session's append is its driver's.
        if type(rb) == "table" and writes and rb.kind == "raw"
          and (slot or rb.binary ~= true or not session(accessor)) then
          out[#out + 1] = { name = label .. " sends a raw " .. (rb.binary == true and "binary" or "text") ..
            " body", run = function()
            local net = serve({ body = '{"id":"p1"}' })
            local client = sdk.new(runner.at_path({ base = net.base, auth = { active = false } }))
            local ent = client[accessor](client)
            ent:data_set(params(point))
            ent:match_set(params(point))
            if slot then
              local got, err = ent:binary(action):put(client.binary.bytes(content(label), { type = rb.media }))
              local arrived = net.arrived()
              assert.is_nil(err)
              assert.are.equal(ent, got)
              assert.are.equal(content(label), arrived.body)
              assert.are.equal(rb.media, arrived.type)
            else
              local text = 'text "' .. label .. '"\n'
              local sent = rb.binary == true and client.binary.bytes(content(label), { type = rb.media }) or text
              local got, err = ent[opname](ent, merge(params(point), select_of(point), { ["$body"] = sent }))
              local arrived = net.arrived()
              assert.is_nil(err)
              assert.are.equal(ent, got)
              assert.are.equal(rb.binary == true and content(label) or text, arrived.body)
              assert.are.equal(rb.media, arrived.type)
            end
          end }
        end

        if type(rb) == "table" and writes and rb.kind == "raw" then
          out[#out + 1] = { name = label .. " refuses a bare stream past limit.buffer, read no further",
            run = function()
            local client = sdk.new(runner.at_path({ base = "http://127.0.0.1:1", auth = { active = false }, limit = { buffer = 1024 } }))
            local pulled = 0
            local stream = function()
              if 64 <= pulled then return nil end
              pulled = pulled + 1
              return string.rep("\0", 512)
            end
            local ent = client[accessor](client)
            ent:data_set(params(point))
            ent:match_set(params(point))
            local _, refused = ent[opname](ent, merge(params(point), select_of(point), { ["$body"] = stream }))
            assert.are.equal("binary_too_large", code_of(refused))
            assert.is_truthy(tostring(refused.msg):find("binary.stream(", 1, true))
            assert.is_true(pulled <= 4, "read past the bound: " .. pulled)

            local net = serve({ body = '{"id":"p1"}' })
            local sclient = sdk.new(runner.at_path({ base = net.base, auth = { active = false } }))
            local sent = sclient[accessor](sclient)
            sent:data_set(params(point))
            sent:match_set(params(point))
            local once = { string.rep("\1", 1024) }
            local _, err = sent[opname](sent, merge(params(point), select_of(point),
              { ["$body"] = function() return table.remove(once) end }))
            assert.is_nil(err)
            assert.are.equal(1024, #net.arrived().body)
          end }
        end

        if type(rs) == "table" and opname == "load" and rs.kind == "raw" then
          out[#out + 1] = { name = label .. " reads a raw " .. (rs.binary == true and "binary" or "text") ..
            " body", run = function()
            if rs.binary == true then
              local net = serve({ type = rs.media, body = content(label) })
              local client = sdk.new(runner.at_path({ base = net.base, auth = { active = false } }))
              local ent = client[accessor](client)
              ent:data_set(params(point))
              ent:match_set(params(point))
              local bytes, err = ent:binary(action):bytes()
              net.arrived()
              assert.is_nil(err)
              assert.are.equal(content(label), bytes)
              local _, refused = ent:load(merge(params(point), select_of(point)))
              assert.are.equal("binary_sink_required", type(refused) == "table" and refused.code or refused)
            else
              local net = serve({ type = rs.media, body = "caf\195\169 " .. label })
              local client = sdk.new(runner.at_path({ base = net.base, auth = { active = false } }))
              local ent = client[accessor](client)
              local explain = {}
              local got, err = ent:load(merge(params(point), select_of(point)), { explain = explain })
              net.arrived()
              assert.is_nil(err)
              assert.are.equal(ent, got)
              assert.are.equal("caf\195\169 " .. label, ent:data_get()["$body"])
              assert.are.equal("caf\195\169 " .. label, explain.result.text)
            end
          end }
        end
      end
    end
  end
  for _, kase in ipairs(store_cases(acc)) do
    out[#out + 1] = kase
  end
  return out
end


-- A listener that serves many connections at once, each by its path, and
-- appends what arrived to a log: `origins` answers as an API that redirects
-- or as the other origin, `limits` misbehaves on a schedule. A stall holds
-- its connection until its client goes, or for STALL seconds.
local MULTI = [==[
local socket = require("socket")
local json = require("dkjson")
local MODE, LOG, STOP, OTHER, CAP = arg[1], arg[2], arg[3], arg[4], arg[5]
-- Past every limit put against a stall, so one that never fires fails its
-- case rather than hanging the suite.
local STALL = 10
local server = assert(socket.bind("127.0.0.1", 0))
local _, port = server:getsockname()
io.write(port, "\n")
io.flush()
server:settimeout(0)
local conns = {}
local function hex(s) return (s:gsub(".", function(c) return string.format("%02x", c:byte()) end)) end
local function reply(status, headers, body)
  body = body or ""
  local out = { "HTTP/1.1 " .. status .. " X\r\n" }
  for k, v in pairs(headers) do out[#out + 1] = k .. ": " .. v .. "\r\n" end
  out[#out + 1] = "Content-Length: " .. #body .. "\r\nConnection: close\r\n\r\n" .. body
  return table.concat(out)
end
local function plan(c)
  local path = c.url:gsub("%?.*$", "")
  local now = socket.gettime()
  if MODE == "other" then
    return { { at = now, data = reply(200, { ["Content-Type"] = c.headers["x-want"] or "application/octet-stream" },
      c.method == "GET" and "FAR-BYTES" or "{}") } }
  end
  if MODE == "api" then
    local to = ({ ["/dl-out"] = { 302, OTHER .. "/file?sig=" .. CAP .. "&x=1" }, ["/dl-in"] = { 302, "/file" },
      ["/up-out"] = { 307, OTHER .. "/up" }, ["/up-in"] = { 307, "/up-landed" } })[path]
    if to then return { { at = now, data = reply(to[1], { Location = to[2] }) } } end
    if path == "/file" or path == "/up-landed" then
      return { { at = now, data = reply(200, { ["Content-Type"] = "application/octet-stream" }, "BYTES") } }
    end
    return { { at = now, data = reply(c.method == "GET" and 302 or 307,
      { Location = OTHER .. "/far?sig=" .. CAP }) } }
  end
  local head = "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\n"
  if path == "/stall-headers" then return { { at = now, data = head .. "Content-Length: 100\r\n\r\n", hold = true } } end
  if path == "/stall-body" then return { { at = now, data = head .. "Content-Length: 100\r\n\r\nabc", hold = true } } end
  if path == "/trickle" then
    local steps = { { at = now, data = head .. "Content-Length: 8\r\nConnection: close\r\n\r\n" } }
    for i = 1, 8 do steps[#steps + 1] = { at = now + i * 0.025, data = "x" } end
    return steps
  end
  return { { at = now, hold = true } }
end
local function readable(c)
  local data, err, partial = c.sock:receive(65536)
  local got = data or partial or ""
  c.buf = c.buf .. got
  if err == "closed" then c.closed = true end
  if c.state == "head" then
    local split = c.buf:find("\r\n\r\n", 1, true)
    if split then
      local head = c.buf:sub(1, split - 1)
      c.buf = c.buf:sub(split + 4)
      local line = head:match("^[^\r\n]*")
      c.method, c.url = line:match("^(%S+)%s+(%S+)")
      c.headers = {}
      for k, v in head:gmatch("\r\n([^:\r\n]+):%s*([^\r\n]*)") do c.headers[k:lower()] = v end
      if MODE == "limits" and c.url:match("^/stall%-upload") then
        c.upload, c.state, c["until"] = true, "hold", socket.gettime() + STALL
      else
        c.state = "body"
      end
    end
  end
  if c.state == "body" then
    local done, body = false, nil
    local len = tonumber(c.headers["content-length"] or "")
    if (c.headers["transfer-encoding"] or ""):lower():find("chunked") then
      local out, rest = {}, c.buf
      while true do
        local size, after = rest:match("^(%x+)\r\n()")
        if not size then break end
        size = tonumber(size, 16)
        if size == 0 then done = true break end
        if #rest < after + size + 1 then break end
        out[#out + 1] = rest:sub(after, after + size - 1)
        rest = rest:sub(after + size + 2)
      end
      body = table.concat(out)
    else
      len = len or 0
      done = len <= #c.buf
      body = c.buf:sub(1, len)
    end
    if done or c.closed then
      local f = io.open(LOG, "a")
      f:write(json.encode({ where = MODE, method = c.method, url = c.url, headers = c.headers, body = hex(body) }), "\n")
      f:close()
      c.state = "answer"
      c.steps = plan(c)
    end
  end
end
while not io.open(STOP, "rb") do
  local conn = server:accept()
  if conn then
    conn:settimeout(0)
    conns[#conns + 1] = { sock = conn, buf = "", state = "head" }
  end
  local socks = {}
  for _, c in ipairs(conns) do
    -- A held upload is never read, so the client's own send stalls.
    if c.state == "head" or c.state == "body" or (c.state == "hold" and not c.upload) then
      socks[#socks + 1] = c.sock
    end
  end
  local ready = #socks > 0 and socket.select(socks, nil, 0.005) or {}
  if #socks == 0 then socket.sleep(0.005) end
  for _, c in ipairs(conns) do
    if ready[c.sock] then readable(c) end
    local now = socket.gettime()
    if c.state == "answer" then
      while c.steps[1] and c.steps[1].at <= now do
        local step = table.remove(c.steps, 1)
        if step.data then c.sock:settimeout(1) c.sock:send(step.data) c.sock:settimeout(0) end
        if step.hold then c.state, c["until"] = "hold", now + STALL end
      end
      if c.state == "answer" and #c.steps == 0 then c.sock:close() c.state = "done" end
    end
    if c.state == "hold" and (c.closed or c["until"] <= now) then c.sock:close() c.state = "done" end
  end
end
for _, c in ipairs(conns) do pcall(c.sock.close, c.sock) end
]==]


local function multi(mode, other, cap)
  local script = os.tmpname()
  local f = assert(io.open(script, "w"))
  f:write(MULTI)
  f:close()
  local log, stop = os.tmpname(), os.tmpname()
  os.remove(stop)
  local proc = assert(io.popen(interpreter() .. " " .. script .. " " .. mode .. " " .. log .. " " .. stop ..
    " " .. (other or "-") .. " " .. (cap or "-"), "r"))
  local port = proc:read("*l")
  assert(port ~= nil, "the listener did not start")
  local json = require("dkjson")
  return {
    base = "http://127.0.0.1:" .. port,
    port = port,
    arrived = function()
      local out = {}
      local lf = io.open(log, "r")
      if lf == nil then return out end
      for line in lf:lines() do
        if line:find("%S") then
          local rec = json.decode(line)
          rec.body = unhex(rec.body or "")
          out[#out + 1] = rec
        end
      end
      lf:close()
      return out
    end,
    clear = function() local cf = io.open(log, "w") cf:close() end,
    stop = function()
      local sf = io.open(stop, "w") sf:close()
      proc:close()
      os.remove(script)
      os.remove(log)
      os.remove(stop)
    end,
  }
end


-- Every endpoint whose body or answer is no JSON, and whether the suite drives it: it
-- sends the body of a write and reads the answer of a load.
local function coded()
  local out = {}
  for _, ename in ipairs(sorted(CONFIG.entity)) do
    local ops = CONFIG.entity[ename].op or {}
    for _, opname in ipairs(sorted(ops)) do
      for _, point in ipairs(ops[opname].points or {}) do
        local sends, answers = is_coded(point.body), is_coded(point.response)
        if sends or answers then
          out[#out + 1] = { label = label_of(ename, opname, point),
            driven = (sends and WRITES[opname] == true) or (answers and opname == "load") }
        end
      end
    end
  end
  return out
end


local function drain(res)
  if type(res.stream) ~= "function" then
    return res.body
  end
  local out = {}
  while true do
    local chunk, err = res.stream()
    if chunk == nil then
      if err ~= nil then error(err, 0) end
      return table.concat(out)
    end
    out[#out + 1] = chunk
  end
end


describe("codec", function()
  local CASES = cases()
  local ran, failed = 0, 0

  teardown(function()
    for _, line in ipairs(sorted(LEFT)) do say(line) end
    say("codec: ran " .. ran .. " case(s), " .. failed .. " failed")
  end)

  it("this SDK has a point to drive", function()
    local reached, names, missed, driven = {}, {}, {}, false
    for _, label in pairs(LEFT) do reached[label] = true end
    for _, point in ipairs(coded()) do
      names[#names + 1] = point.label
      driven = driven or point.driven
      for _, kase in ipairs(CASES) do
        if kase.name:sub(1, #point.label + 1) == point.label .. " " then reached[point.label] = true end
      end
      if point.driven and not reached[point.label] then missed[#missed + 1] = point.label end
    end
    assert.is_true(0 < #names, "no form, multipart or raw point was found")
    assert.are.same({}, missed, "no case drives these")
    if not driven then
      pending("the suite sends what a write sends and reads what a load reads, so it drives none of " ..
        table.concat(names, ", "))
    end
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


-- An answer that is text is read to one byte past limit.buffer. The server
-- has more to send, or says so, and waits for the client to go.
describe("codec: a text answer past limit.buffer", function()
  local BOUND = 5000
  local LONG = string.rep("x", 8192)
  -- 10,000 letters, in a body that is longer than they need.
  local PACKED = unhex("1f8b08000000000002ffedc1010d000000c2a0da8f6f0e37a0000000000000000000e0df00a3a4550d10270000") .. string.rep("\0", 4096)

  local function refused(point, media, body, more)
    if point.kind == "raw" and not READS_TEXT then
      return
    end
    local server = serve({ type = media, body = body, more = more })
    local client = sdk.new(runner.at_path({ base = server.base, auth = { active = false },
      limit = { buffer = BOUND }, feature = { retry = { active = false }, cache = { active = false } } }))
    local utility = client:get_utility()
    local ctx = utility.make_context({ opname = "load", client = client, utility = utility }, client:get_root_ctx())
    ctx.point = { response = point }
    ctx.spec = require("core.spec").new({ base = server.base, path = "thing", method = "GET", headers = {}, step = "s" })
    local began = require("socket").gettime()
    for _, step in ipairs({ "make_request", "make_response", "make_result" }) do
      local _, err = utility[step](ctx)
      assert.is_nil(err)
    end
    assert.is_true(require("socket").gettime() - began < 3, "it was read to its end")
    assert.are.equal("response_too_large", code_of(ctx.result.err))
    server.arrived()
  end

  for how, frame in pairs({
    ["with no length"] = { LONG, "" },
    ["in chunks"] = { "2000\r\n" .. LONG .. "\r\n", "Transfer-Encoding: chunked\r\n" },
    ["with a length past it"] = { "", "Content-Length: " .. BOUND + 1 .. "\r\n" },
    ["compressed"] = { PACKED, "Content-Encoding: gzip\r\nContent-Length: " .. #PACKED + 1 .. "\r\n" },
  }) do
    it(how .. " is refused before it ends", function()
      refused({ kind = "json", media = "application/json" }, "text/event-stream", frame[1], frame[2])
      refused({ kind = "raw", media = "text/vtt" }, "text/vtt", frame[1], frame[2])
    end)
  end
end)


-- A server hears the method a call asks for, and a HEAD's answer states a length but has no body.
describe("codec: the method of a direct request", function()
  local METHODS = { "HEAD", "OPTIONS", "PURGE" }
  local function ask(base, method)
    return sdk.new(runner.at_path({ base = base, auth = { active = false }, allow = { method = METHODS },
      feature = { retry = { active = false }, cache = { active = false } } })):direct({ path = "a", method = method })
  end

  for _, method in ipairs(METHODS) do
    it(method .. " goes out as it is", function()
      local server = serve({ body = method == "HEAD" and "" or '{"id":"e1"}',
        more = "Connection: close\r\nContent-Length: 11\r\n" })
      local res = ask(server.base, method)
      assert.are.equal(method, server.arrived().line:match("^%S+"))
      assert.are.same({ true, 200 }, { res.ok, res.status })
      assert.are.same(method ~= "HEAD" and { id = "e1" } or nil, res.data)
    end)
  end

  it("one the client does not allow is refused, by the names it does", function()
    local res = ask("http://127.0.0.1", "TRACE")
    assert.are.same({ false, "spec_method_allow" }, { res.ok, res.err.code })
    assert.is_truthy(res.err.msg:find('"HEAD,OPTIONS,PURGE"', 1, true))
  end)
end)


-- A connection that ends in the middle of an answer.
describe("codec: an answer that breaks off", function()
  local LINES = string.rep("data: one\n\n", 40)
  local TITLE = string.rep("one ", 100)
  local function half(data) return data:sub(1, #data // 2) end
  local function chunk(data) return string.format("%x\r\n%s\r\n", #data, data) end

  local kinds = {
    {
      name = "a JSON answer", type = "application/json", point = { kind = "json" },
      text = '{"id":"mock01","title":"' .. TITLE .. '"}', body = { id = "mock01", title = TITLE },
      gzip = unhex("1f8b08000000000002ffab56ca4c51b252cacd4fce363054d2512ac92cc949050ae4e7a52a8ce2c183956a01eca185c4aa010000"),
      deflate = unhex("78daab56ca4c51b252cacd4fce363054d2512ac92cc949050ae4e7a52a8ce2c183956a01f82691eb"),
    },
    {
      name = "an event stream", type = "text/event-stream", point = { kind = "json" },
      text = LINES, body = { ["$body"] = LINES },
      gzip = unhex("1f8b08000000000002ff4b492c49b452c8cf4be5e24a19650e1d2600a137a408b8010000"),
      deflate = unhex("78da4b492c49b452c8cf4be5e24a19650e1d2600d13f8391"),
    },
  }
  kinds[3] = setmetatable({ name = "a declared text", type = "text/csv",
    point = { kind = "raw", media = "text/csv" } }, { __index = kinds[2] })

  -- Each form of its end: the headers, what is sent of the body, and whether
  -- that is all of it.
  local ends = {
    ["at its length"] = function(k) return "Content-Length: " .. #k.text, k.text, true end,
    ["at its last chunk"] = function(k) return "Transfer-Encoding: chunked", chunk(k.text) .. "0\r\n\r\n", true end,
    ["with its gzip data"] = function(k) return "Content-Encoding: gzip", k.gzip, true end,
    ["with its deflate data"] = function(k) return "Content-Encoding: deflate", k.deflate, true end,
    ["short of its length"] = function(k) return "Content-Length: " .. #k.text, half(k.text), false end,
    ["between two chunks"] = function(k) return "Transfer-Encoding: chunked", chunk(k.text), false end,
    ["inside a chunk"] = function(k) return "Transfer-Encoding: chunked", half(chunk(k.text)), false end,
    ["inside its gzip data"] = function(k) return "Content-Encoding: gzip", half(k.gzip), false end,
    ["inside its deflate data"] = function(k) return "Content-Encoding: deflate", half(k.deflate), false end,
  }

  local function client_of(base)
    return sdk.new(runner.at_path({ base = base, auth = { active = false },
      feature = { retry = { active = false }, cache = { active = false } } }))
  end

  for _, kind in ipairs(kinds) do
    for form, ending in pairs(ends) do
      it(kind.name .. " that ends " .. form, function()
        if kind.point.kind == "raw" and not READS_TEXT then
          return
        end
        local more, sent, whole = ending(kind)
        local answer = { type = kind.type, body = sent, more = "Connection: close\r\n" .. more .. "\r\n" }
        local server = serve(answer)
        local client = client_of(server.base)
        local utility = client:get_utility()
        local ctx = utility.make_context({ opname = "load", client = client, utility = utility }, client:get_root_ctx())
        ctx.point = { response = kind.point }
        ctx.spec = require("core.spec").new({ base = server.base, path = "thing", method = "GET", headers = {}, step = "s" })
        utility.make_request(ctx)
        utility.make_response(ctx)
        server.arrived()
        assert.are.same({ whole, whole }, { ctx.result.ok, ctx.result.err == nil })
        if whole then
          assert.are.same(kind.body, ctx.result.body)
          return
        end
        server = serve(answer)
        local res = client_of(server.base):direct({ path = "thing" })
        server.arrived()
        assert.are.same({ false, false }, { res.ok, res.err == nil })
      end)
    end
  end

  -- As a supplied transport's body may.
  it("a text whose read fails is a failed read, or a cancelled call", function()
    for code, cancel in pairs({ response_body_read = false, request_aborted = true }) do
      local cancelled, chunks = false, { "data: " }
      local client = client_of("http://127.0.0.1")
      local ctx = client:get_utility().make_context({ opname = "load", client = client, utility = client:get_utility(),
        ctrl = { signal = function() return cancelled end } }, client:get_root_ctx())
      local text, err = require("utility.response_body").read_text(ctx, require("core.response").new({
        status = 200, headers = {}, body = function()
          if #chunks > 0 then return table.remove(chunks) end
          cancelled = cancel
          error("gone", 0)
        end,
      }))
      assert.is_nil(text)
      assert.are.equal(code, code_of(err))
      assert.are.equal(not cancel and "gone" or nil, err:cause())
    end
  end)
end)


-- Other origins on a file transfer: a download follows bare of every
-- credential, an upload is refused, and the Location's query never reaches a
-- diagnostic.
describe("binary: origins", function()
  local SECRET = "ORIGIN-SECRET-w2e3r4t5"
  local CAPABILITY = "CAPSIG-q1w2e3r4t5"
  local tally = { refused = 0, followed = 0, leaked = 0 }
  local other = multi("other")
  local otherbase = "http://localhost:" .. other.port
  local api = multi("api", otherbase, CAPABILITY)
  local slots = {}

  teardown(function()
    api.stop()
    other.stop()
    local lack = {}
    for _, way in ipairs({ "read", "write" }) do
      local found = false
      for _, s in ipairs(slots) do
        found = found or s.way == way
      end
      if not found then
        lack[#lack + 1] = way == "read" and "no read slot to follow" or "no write slot to refuse"
      end
    end
    if 0 == #slots then
      say("binary: origins skipped, this SDK declares no binary slot")
    elseif 0 < #lack then
      say("binary: origins has " .. table.concat(lack, " and "))
    end
    say("binary: origins refused " .. tally.refused .. " redirect(s), followed " .. tally.followed ..
      ", leaked " .. tally.leaked .. " credential(s)")
  end)

  local function wheres()
    local out = {}
    for _, a in ipairs(api.arrived()) do out[#out + 1] = a.where end
    for _, a in ipairs(other.arrived()) do out[#out + 1] = a.where end
    return out
  end
  local function clear() api.clear() other.clear() end
  -- The credential where a listener may see it: where this API's own auth
  -- puts it (a header, a Basic pair, a cookie, the query), or in the header
  -- these cases set, which is all an API declaring no auth carries.
  local function carries(a)
    local pair = tostring(a.headers.authorization or ""):match("^[Bb][Aa][Ss][Ii][Cc]%s+(%S+)")
    return require("dkjson").encode(a.headers):find(SECRET, 1, true) ~= nil
      or tostring(a.url or ""):find(SECRET, 1, true) ~= nil
      or (pair ~= nil and (require("mime").unb64(pair) or ""):find(SECRET, 1, true) ~= nil)
  end
  local function bare()
    for _, a in ipairs(other.arrived()) do
      if carries(a) then
        tally.leaked = tally.leaked + 1
      end
    end
    assert.are.equal(0, tally.leaked, "a credential reached another origin")
  end
  local function client_opts(extra)
    return runner.signed(merge({ base = api.base }, runner.credential(SECRET, SECRET),
      { clean = { values = { SECRET } }, headers = { authorization = "Bearer " .. SECRET } }, extra or {}))
  end
  local function client_with(extra)
    return sdk.new(runner.at_path(client_opts(extra)))
  end
  -- A signer that hashes the body cannot read a stream, so a stream goes out
  -- on the scheme keyed pins; nil where the API declares none.
  local function stream_with(extra)
    local opts = runner.keyed(client_opts(extra))
    return opts ~= nil and sdk.new(runner.at_path(opts)) or nil
  end
  local function fetch(client, path, def)
    local ctx = client:get_root_ctx()
    return ctx.utility.fetcher(ctx, api.base .. path,
      merge({ method = "GET", headers = { authorization = "Bearer " .. SECRET } }, def))
  end
  local function refused(err, why)
    assert.are.equal("binary_redirect_refused", code_of(err))
    if why then assert.is_truthy(tostring(err.msg):find(why, 1, true), tostring(err.msg)) end
    assert.is_nil(tostring(err.msg):find(CAPABILITY, 1, true))
    tally.refused = tally.refused + 1
  end

  local acc = runner.accessors(PROBE)
  for _, ename in ipairs(sorted(CONFIG.entity)) do
    local ops = acc[ename] ~= nil and (CONFIG.entity[ename].op or {}) or {}
    for _, opname in ipairs({ "load", "update", "patch", "create" }) do
      for _, point in ipairs(acc[ename] ~= nil and reachable(ename, opname) or {}) do
        local read = opname == "load" and is_slot(ops, opname, point)
        local write = opname ~= "load" and is_slot(ops, opname, point)
        if read or write then
          slots[#slots + 1] = { accessor = acc[ename], slot = action_of(point) or "", point = point,
            way = read and "read" or "write" }
        end
      end
    end
  end

  -- Without a slot the teardown says so: busted would print a pending under
  -- this block's name, as if a line of the suite.
  if 0 < #slots then
    it("this SDK has a slot to send to another origin", function()
      assert.is_true(0 < #slots)
    end)
  end

  for _, s in ipairs(slots) do
    it(s.accessor .. ' slot "' .. s.slot .. '": ' .. (s.way == "read" and
      "a download follows to another origin, bare" or "an upload never follows to another origin"), function()
      clear()
      local want = s.way == "read" and s.point.response.media or "application/json"
      local client = sdk.new(runner.at_path(runner.signed(merge({ base = api.base }, runner.credential(SECRET, SECRET),
        { clean = { values = { SECRET } }, headers = { authorization = "Bearer " .. SECRET, ["x-want"] = want } }))))
      local ent = client[s.accessor](client)
      ent:data_set(params(s.point))
      ent:match_set(params(s.point))
      local handle = ent:binary(s.slot ~= "" and s.slot or nil)
      local explain = {}
      if s.way == "read" then
        local got, err = handle:bytes(nil, { explain = explain })
        assert.is_nil(err)
        assert.are.equal("FAR-BYTES", got)
        assert.are.same({ "api", "other" }, wheres())
        assert.is_true(carries(api.arrived()[1]), "the API itself was not sent the credential")
        bare()
        tally.followed = tally.followed + 1
      else
        local _, err = handle:put(client.binary.bytes("UP", { type = s.point.body.media }), nil, { explain = explain })
        refused(err, "an upload never follows")
        assert.are.same({ "api" }, wheres())
        assert.is_truthy(explain.err ~= nil, "the explain record holds the error")
        assert.is_nil(require("dkjson").encode(explain, { exception = function() return "x" end }):find(CAPABILITY, 1, true))
      end
    end)
  end

  if 0 < #slots then
    it("origins at the fetcher (O1 to O8)", function()
      local client = client_with()
      local read = { transfer = { direction = "read", slot = "file" } }

      clear()
      local res, err = fetch(client, "/dl-out", read)
      assert.is_nil(err)
      assert.are.equal("FAR-BYTES", drain(res))
      assert.are.same({ "api", "other" }, wheres())
      bare()
      local ctx = client:get_root_ctx()
      assert.is_nil(ctx.utility.clean(ctx, "went to " .. otherbase .. "/file?sig=" .. CAPABILITY .. "&x=1")
        :find(CAPABILITY, 1, true), "O1: the capability is masked")
      tally.followed = tally.followed + 1

      local plain = client_with()
      clear()
      res = fetch(plain, "/dl-out", {})
      assert.are.equal("FAR-BYTES", drain(res))
      local pctx = plain:get_root_ctx()
      assert.is_truthy(pctx.utility.clean(pctx, CAPABILITY):find(CAPABILITY, 1, true), "O2: nothing registered")
      res = fetch(plain, "/up-out", { method = "PUT", body = "UP" })
      assert.are.equal(307, res.status)

      local streamed = function(...)
        local parts = { ... }
        local i = 0
        return function() i = i + 1 return parts[i] end
      end
      -- Where this SDK carries it, retry is on: it repeats no refusal.
      local carried = require("config_shared")().feature or {}
      local feature = carried.retry and { retry = { active = true, delay = { min = 1 } } } or {}
      local uploader = client_with({ feature = feature })
      local streamer = stream_with({ feature = feature })
      for _, up in ipairs({ { { body = "UP", transfer = { direction = "write" } }, "bytes" },
        { { body = streamed("U", "P"), transfer = { direction = "write" } }, "stream" },
        { { body = "UP", transfer = { direction = "read" } }, "read direction" } }) do
        local via = uploader
        if up[2] == "stream" then via = streamer end
        if via == nil then
          say("binary: origins O3 " .. up[2] .. " skipped: " .. runner.UNKEYED)
        else
          clear()
          res, err = fetch(via, "/up-out", merge({ method = "PUT" }, up[1]))
          refused(err, "an upload never follows")
          assert.are.same({ "api" }, wheres(), up[2])
        end
      end

      clear()
      local listed = client_with({ feature = { binary = { hosts = { "localhost" } } } })
      res, err = fetch(listed, "/up-out", { method = "PUT", body = "UP", transfer = { direction = "write" } })
      assert.is_nil(err)
      assert.are.equal(200, res.status)
      assert.are.equal("UP", other.arrived()[1].body)
      bare()
      tally.followed = tally.followed + 1

      if streamer == nil then
        say("binary: origins O5 and O6 skipped: " .. runner.UNKEYED)
      else
        clear()
        res, err = fetch(streamer, "/up-in", { method = "PUT", body = streamed("ON", "CE"),
          transfer = { direction = "write" } })
        refused(err, "cannot be sent again")
        assert.are.equal(1, #api.arrived())

        clear()
        local reopened = 0
        res, err = fetch(streamer, "/up-in", { method = "PUT", body = streamed("RE", "OPEN"),
          reopen = function() reopened = reopened + 1 return streamed("RE", "OPEN") end,
          transfer = { direction = "write" } })
        assert.is_nil(err)
        assert.are.equal(200, res.status)
        assert.are.equal(1, reopened)
        local arr = api.arrived()
        assert.are.same({ "REOPEN", "REOPEN" }, { arr[1].body, arr[2] and arr[2].body })
        assert.is_true(carries(arr[2]))
        tally.followed = tally.followed + 1
      end

      clear()
      local cdn = client_with({ feature = { binary = { hosts = { "cdn.example.com" } } } })
      res, err = fetch(cdn, "/dl-out", read)
      refused(err, "hosts option")
      assert.are.same({ "api" }, wheres())

      local transfer = require("utility.transfer")
      local hop = function(from, to, hosts, up)
        local hctx = { options = runner.at_path({ feature = { binary = { hosts = hosts or {} } } }) }
        return transfer.hop_refusal(hctx, { direction = up and "write" or "read" }, {}, from, to)
      end
      assert.is_nil(hop("https://a.example.com/x", "https://b.example.com/y"))
      assert.is_truthy(hop("https://a.example.com/x", "http://b.example.com/y"))
      assert.is_truthy(hop("https://a.example.com/x", "http://a.example.com/y"))
      assert.is_truthy(hop("https://127.0.0.1/x", "http://localhost/y"))
      assert.is_truthy(hop("http://a.example.com/x", "http://b.example.com/y"))
      assert.is_truthy(hop("http://a.example.com/x", "ftp://b.example.com/y"))
      assert.is_nil(hop("http://127.0.0.1:1/x", "http://localhost:2/y"))
      assert.is_nil(hop("http://a.example.com/x", "http://b.example.com/y", { "b.example.com" }))
      assert.is_truthy(hop("https://a.example.com/x", "http://b.example.com/y", { "b.example.com" }))
      assert.is_truthy(hop("https://a.example.com/x", "https://b.example.com/y", nil, true))
    end)
  end
end)


-- Connect and idle limits on a file transfer, in place of a deadline on the
-- whole exchange; a record request keeps the timeout feature's deadline.
-- luasocket bounds each socket call, so the default transport puts the
-- limits on its socket; a supplied system.fetch cannot be interrupted.
describe("binary: limits", function()
  local net = multi("limits")

  teardown(function() net.stop() end)

  -- With cache off: it would read a body that declares no type.
  local function fetch(binary, path, def, extra)
    local client = sdk.new(runner.at_path({ base = net.base, auth = { active = false },
      feature = merge({ binary = binary, cache = { active = false } }, extra or {}) }))
    local ctx = client:get_root_ctx()
    return ctx.utility.fetcher(ctx, net.base .. path, merge({ method = "GET" }, def))
  end
  local read = { transfer = { direction = "read" } }
  local function timeout(err, kind, ms)
    assert.are.equal("timeout", code_of(err))
    assert.are.same({ kind = kind, ms = ms }, err.timeout)
  end
  local function fails(fn)
    local ok, err = pcall(fn)
    assert.is_false(ok, "expected a failure")
    return err
  end

  it("L1: a silent server fails its connect limit", function()
    local _, err = fetch({ connect = 60 }, "/silent", read)
    timeout(err, "connect", 60)
  end)

  for _, path in ipairs({ "/stall-headers", "/stall-body" }) do
    it(path .. ": the headers arrive, and the body fails its idle limit", function()
      local res, err = fetch({ idle = 1000 }, path, read)
      assert.is_nil(err)
      assert.are.equal(200, res.status)
      timeout(fails(function() drain(res) end), "idle", 1000)
    end)
  end

  -- With retry off: another attempt would find the stream spent.
  it("L4: an upload the server never reads fails its idle limit", function()
    local started = require("socket").gettime()
    local _, err = fetch({ idle = 100 }, "/stall-upload", { method = "PUT",
      body = function() return string.rep("u", 65536) end, transfer = { direction = "write" } },
      { retry = { active = false } })
    timeout(err, "idle", 100)
    assert.is_true(require("socket").gettime() - started < 10)
  end)

  it("L5 and L6: a trickle within the limits", function()
    -- Wider than the trickle's gap by more than a loaded machine's stall.
    local res = fetch({ idle = 1500 }, "/trickle", read)
    assert.are.equal("xxxxxxxx", drain(res))
    res = fetch({ connect = 1, idle = 1 }, "/trickle", {})
    assert.are.equal("xxxxxxxx", drain(res))
  end)

  it("L7: under the timeout feature", function()
    if type(CONFIG.feature) ~= "table" or CONFIG.feature.timeout == nil then
      print("L7: this SDK carries no timeout feature")
      return
    end
    local res = fetch({ idle = 1500 }, "/trickle", read, { timeout = { active = true, ms = 50 } })
    assert.are.equal("xxxxxxxx", drain(res))
    res = fetch({ idle = 1000 }, "/stall-body", read, { timeout = { active = true, ms = 50 } })
    timeout(fails(function() drain(res) end), "idle", 1000)
  end)
end)


-- The core read, with the binary feature off, holds a file answer to its
-- coding, its type and its length, by the functions the feature uses.
describe("codec: core read", function()
  it("H31: the core read refuses a coded answer, another type and a short body", function()
    local acc = runner.accessors(PROBE)
    local read
    for _, ename in ipairs(sorted(CONFIG.entity)) do
      for _, point in ipairs(acc[ename] ~= nil and reachable(ename, "load") or {}) do
        if read == nil and raw_binary(point.response) then
          read = { accessor = acc[ename], point = point }
        end
      end
    end
    if read == nil then
      return
    end
    local FILE = "CORE-" .. string.rep("c", 95)
    local media = read.point.response.media
    local function core(status, headers, body)
      local sent = {}
      local c = sdk.new(runner.at_path({ base = "http://api.test", auth = { active = false }, system = { fetch = function(_, def)
        sent[#sent + 1] = def.headers
        local once = body
        return { status = status, statusText = "X", headers = headers, json = function() return nil end,
          stream = type(body) == "function" and body or function() local x = once once = nil return x end }, nil
      end } }))
      local ent = c[read.accessor](c)
      ent:data_set(params(read.point))
      ent:match_set(params(read.point))
      local action = action_of(read.point)
      return sent, action ~= nil and ent:binary(action) or ent:binary()
    end
    local function refusal(fn)
      local ok, out, err = pcall(fn)
      if not ok then return out end
      assert.is_not_nil(err, "expected a refusal")
      return err
    end
    local function typed(extra)
      local h = { ["content-type"] = media, ["content-length"] = tostring(#FILE) }
      for k, v in pairs(extra or {}) do h[k] = v end
      return h
    end

    local sent, h = core(200, typed({ ["content-encoding"] = "identity, IDENTITY" }), FILE)
    assert.are.equal(FILE, assert(h:bytes()))
    local asked = {}
    for k, v in pairs(sent[1] or {}) do
      if ascii.lower(k) == "accept-encoding" then asked[#asked + 1] = v end
    end
    assert.are.same({ "identity" }, asked)

    local coded = refusal(function() return select(2, core(200, typed({ ["content-encoding"] = "gzip" }), FILE)):bytes() end)
    assert.are.equal("binary_type_unexpected", code_of(coded))
    assert.is_truthy(tostring(coded.msg):find("content-encoding gzip", 1, true))

    local other = refusal(function() return select(2, core(200, { ["content-type"] = "text/html" }, "<b>x")):bytes() end)
    assert.are.equal("binary_type_unexpected", code_of(other))

    local short = refusal(function() return select(2, core(200, typed({ ["content-length"] = "200" }), FILE)):bytes() end)
    assert.are.equal("binary_truncated", code_of(short))
    assert.is_truthy(tostring(short.msg):find("100 of the 200 bytes", 1, true), tostring(short.msg))

    local n = 0
    local failed = refusal(function() return select(2, core(200, typed(), function()
      n = n + 1
      if n > 1 then return nil, "socket hang up" end
      return FILE:sub(1, 40)
    end)):bytes() end)
    assert.are.equal("binary_truncated", code_of(failed))
    assert.is_nil(tostring(failed.msg):find("socket hang up", 1, true))

    local status = refusal(function() return select(2, core(304, typed(), nil)):bytes() end)
    assert.are.equal("request_status", code_of(status))
  end)
end)

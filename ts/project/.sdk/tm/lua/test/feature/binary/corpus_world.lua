-- ProjectName SDK binary feature: one shared case as it runs
--
-- Each kind of case extends this, and says what the calls are made on (`start`), what a
-- mock holds (`mocked`), a step's `call`, the `token` that it leaves, how its `outcome`
-- differs, and how a request is held (`check`) and answered (`reply`).

local sdk = require("project-name-_sdk")
local socket = require("socket")
local runner = require("test.runner")
local support = require("test.feature.binary.binary_support")
local corpus = require("test.feature.binary.corpus_support")
local ascii = require("utility.ascii")
local helpers = require("core.helpers")
local media = require("utility.media")

local differs, misses = corpus.differs, corpus.misses
local merged, shown = support.merged, support.shown

local TRANSPORT_HEADERS = { "accept", "accept-encoding", "connection", "content-length", "host", "user-agent" }

-- The client's own secrets, with the mark of its requests, and what the signature of
-- every link begins with.
local COOKIE = "sid-w5Nc8Jd2"
local SECRETS = { support.SECRETS[1], support.SECRETS[2], support.BASIC, COOKIE }
local OWN = { support.CANARY, table.unpack(SECRETS) }
local STEM = support.signature("")

local BLOCK = {}
for i = 0, 65535 do BLOCK[i + 1] = string.char((i * 7 + (i >> 8)) & 255) end
BLOCK = table.concat(BLOCK)


local World = {}
World.__index = World


function World.extend()
  local class = setmetatable({}, World)
  class.__index = class
  return class
end


-- `own` is what of the client's own the API was sent first, as it is then to be each time,
-- `open` says that a client of this case holds no credential, `wire` what a step has yet
-- to send, and `at` the number of the step and of its request.
function World.new(class, kase, more)
  return setmetatable(merged({ kase = kase, open = false, wire = {}, at = { 0, 0 }, lines = {}, found = {} }, more),
    class)
end


-- Runs the steps. What is wrong with the case: a control must have a finding of its
-- own, and no other case has any.
function World:run()
  local control = self.kase.control
  for _, step in ipairs(self.kase.steps) do self:run_step(step) end
  if control == nil then return self.found end
  local other = {}
  for _, what in ipairs(self.found) do
    if string.sub(what, 1, #control + 2) ~= control .. ": " then other[#other + 1] = what end
  end
  return #other < #self.found and other or { "the check that it is a control of found nothing" }
end


-- Bytes as a case writes them: a text, JSON after `pad` spaces, or a part of its file,
-- `from` where and how many, else to the file's end.
function World:bytes_of(body)
  if type(body) ~= "table" then return body or "" end
  if body.json ~= nil then return string.rep(" ", body.pad or 0) .. shown(body.json) end
  local from = body.from or 0
  local stop = body.size ~= nil and from + body.size or self.kase.file.size
  return string.sub(string.rep(BLOCK, 1 + stop // #BLOCK), from + 1, stop)
end


function World:note(kind, what)
  for _, one in ipairs(type(what) == "table" and what or { what }) do
    self.found[#self.found + 1] = kind .. ": step " .. self.at[1] .. " request " .. self.at[2] .. ": " .. one
  end
end


-- Holds what a request carries against the case. A bare one has nothing of the client's,
-- and no header that neither the case names nor a transport adds.
function World:_check_carried(want, got, bare)
  local headers, stated, length = got.headers, want.headers or {}, ascii.text(#got.body)
  self:note("wire", differs(headers, stated, "its header"))
  self:note("wire", differs(headers["content-length"] or length, length, "its length"))
  local all = table.concat({ got.url, shown(headers), got.body }, "\n")
  self:note("wire", misses(all, want, "it"))
  if bare then
    for _, name in ipairs(support.sorted(headers)) do
      if stated[name] == nil and not support.includes(TRANSPORT_HEADERS, name) then
        self:note("bare", "it has a header that no one stated: " .. name)
      end
    end
    return self:note("bare", misses(all, { lacks = OWN }, "it"))
  end
  local own = ""
  for _, secret in ipairs(OWN) do
    if string.find(all, secret, 1, true) ~= nil then own = own .. secret .. "," end
  end
  self.own = self.own or own
  self:note("wire", differs(headers, { ["x-canary"] = support.CANARY }, "its header"))
  self:note("wire", differs(own, self.own, "what it has of the client"))
end


-- A fault of the runner's own, which an SDK would take for a lost request.
function World:_sure(method, ...)
  local out = table.pack(pcall(self[method], self, ...))
  if not out[1] then
    self:note("wire", "the runner failed: " .. tostring(out[2]))
    error(out[2], 0)
  end
  return table.unpack(out, 2, out.n)
end


-- A request as it arrived, its body read whole.
local function arrived(url, fetchdef)
  local headers, parts = {}, {}
  for name, value in pairs(fetchdef.headers or {}) do headers[ascii.lower(name)] = ascii.text(value) end
  local next_chunk = media.chunk_reader(fetchdef.body)
  while next_chunk ~= nil do
    local chunk, err = next_chunk()
    if err ~= nil then return nil, err end
    if chunk == nil then break end
    parts[#parts + 1] = chunk
  end
  return { url = url, method = ascii.upper(fetchdef.method or "GET"), headers = headers,
    body = next_chunk ~= nil and table.concat(parts) or fetchdef.body or "" }
end


-- The transport of a case: holds each request against the next one expected, and answers it.
function World:_answer(url, fetchdef)
  self.at[2] = self.at[2] + 1
  local expected = table.remove(self.wire, 1) or {}
  local want, res = expected.req, expected.res or {}
  local got, err = arrived(url, fetchdef)
  if got == nil then return nil, err end
  if self.kase.control == "bare" then got.headers["x-added"] = support.CANARY end
  if want == nil then
    self:note("wire", "it is one more than the case has: " .. got.method .. " " .. got.url)
    return nil, "the case answers no such request"
  end
  self:_sure("_check_carried", want, got, self:_sure("check", want, got))
  if res.delay ~= nil then socket.sleep(res.delay / 1000) end
  if res.lost == true then return nil, "the connection was lost" end
  local said = self:_sure("reply", want, res, got)
  local text, status, headers = self:bytes_of(said.body), said.status or 200, {}
  for name, value in pairs(said.headers or {}) do headers[ascii.lower(name)] = value end
  -- A body that is no JSON is marked, as the SDK's own transport marks it, and a
  -- download is a stream.
  local read, unreadable = media.read_json(text)
  local made = { status = status, statusText = "", headers = headers, unreadable = text ~= "" and unreadable,
    json = function() return read end, body = text }
  if (fetchdef.transfer or {}).direction == "read" and 200 <= status and status < 300 then
    local left = text
    made.body = nil
    made.stream = function()
      local part = left
      left = nil
      return part
    end
  end
  return made
end


function World:_open_client(how)
  local kase, feature, named = self.kase, setmetatable({}, { __jsontype = "array" }), {}
  for _, one in ipairs(how.feature or kase.feature or {}) do
    feature[#feature + 1] = one.name == "test" and self:mocked(one) or one
  end
  if support.featured("log") then
    self.lines = {}
    local function line(_, ...) self.lines[#self.lines + 1] = shown({ ... }) end
    feature[#feature + 1] = { name = "log", active = true, logger = { trace = line, debug = line, info = line,
      warn = line, error = line, fatal = line } }
  end
  -- What the project starts for every client would add to the requests of a case.
  for _, one in ipairs(feature) do named[one.name] = true end
  for _, name in ipairs(support.sorted(support.CONFIG.feature)) do
    if not named[name] and runner.turned_on({}, name) then feature[#feature + 1] = { name = name, active = false } end
  end
  local headers = { headers = { ["x-canary"] = support.CANARY, cookie = "sid=" .. COOKIE } }
  self.client = sdk.new(runner.filled(runner.translated(merged(
    { base = kase.origin.api, path = { prefix = "", suffix = "" },
      system = { fetch = function(url, fetchdef) return self:_answer(url, fetchdef) end } },
    self.open and headers or support.credentialed(headers), how.options or kase.options, { feature = feature }))))
  self:start()
end


function World:run_step(step)
  self.at, self.wire = { self.at[1] + 1, 0 }, { table.unpack(step.wire or {}) }
  if self.client == nil or step.client ~= nil then
    self:_open_client(type(step.client) == "table" and step.client or {})
  end
  local ctrl, out, began = merged({ explain = {} }, step.ctrl), step.out or {}, helpers.now_ms()
  debug.sethook(function()
    if began + 10000 < helpers.now_ms() then error("the call did not end in 10 seconds", 0) end
  end, "", 1000000)
  local done, got, err = pcall(self.call, self, step, ctrl)
  debug.sethook()
  if not done then got, err = nil, got end
  local took, left = helpers.now_ms() - began, self:token()
  self.held = left or self.held
  if 0 < #self.wire then self:note("wire", #self.wire .. " more were to follow") end
  self:note("out", self:_ended(out, err, took))
  self:note("out", self:outcome(out, got, left))

  -- A token's own URL is all that shows a link.
  local lacks = { lacks = { STEM, table.unpack(SECRETS) } }
  for _, secret in ipairs(self.kase.secret or {}) do table.insert(lacks.lacks, secret) end
  for name, text in pairs({ error = err ~= nil and support.quoted(err) or "", explain = shown(ctrl.explain),
    log = table.concat(self.lines, "\n"), token = shown(merged(left, { url = "" })),
    feature = support.kept(self.client) }) do
    self:note("secret", misses(text, lacks, "its " .. name))
  end
end


-- How a call ended, against what the case says of it.
function World:_ended(out, err, took)
  local found, want = {}, out.err
  if took < (out.took or 0) then found[#found + 1] = "it took no more than " .. took .. " ms" end
  if want ~= nil and err == nil then found[#found + 1] = "the call was to fail" end
  if want == nil and err ~= nil then
    found[#found + 1] = "the call failed: " .. support.code_of(err) .. " " .. tostring(err)
  end
  if want ~= nil and err ~= nil then
    differs(err, { code = want.code, status = want.status }, "the error", found)
    for _, what in ipairs(misses(tostring(err), want, "the message " .. tostring(err))) do
      found[#found + 1] = what
    end
  end
  for name, kept in pairs(out.kept or {}) do differs(support.record(self.client, name), kept, name, found) end
  return found
end


return World

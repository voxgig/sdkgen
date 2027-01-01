-- ProjectName SDK: what the suites of a file that goes by a link share

local json = require("dkjson")
local ltn12 = require("ltn12")
local socket = require("socket")
local http = require("socket.http")
local assert = require("luassert")
local sdk = require("project-name-_sdk")
local runner = require("test.runner")
local support = require("test.feature.binary.binary_support")
local corpus = require("test.feature.binary.corpus_support")
local LinkFar = require("test.feature.binary.link_far")
local BaseFeature = require("feature.base_feature")
-- An SDK that declares no slot has no module for one.
local _, BinaryHandle = pcall(require, "utility.codec.handle")
local ascii = require("utility.ascii")

local merged, shown = support.merged, support.shown

local M = { WITHOUT = "this SDK does not have the indirect plugin active" }

-- The most that a call may hold of a file of 64 MB.
M.LITTLE = 4 << 20

local FOLDER = string.match(debug.getinfo(1, "S").source, "^@(.+/)") or "./"

-- The far ends in use: their script, its process and ports, and the connection that hands
-- it a plan.
local served = {}


function M.ended()
  support.cleanup()
  if served.process ~= nil then
    served.control:close()
    served.process:close()
  end
  served = {}
end


local function serve(script)
  if served.script == script then return end
  M.ended()
  local process = assert(io.popen(string.format("LUA_PATH='%s' LUA_CPATH='%s' %s '%s%s' serve", package.path,
    package.cpath, support.interpreter(), FOLDER, script), "r"))
  local ports = json.decode(process:read("*l") or "{}")
  served = { script = script, process = process, ports = ports,
    control = assert(socket.connect("127.0.0.1", ports.control)) }
end


local function tell(line)
  assert(served.control:send(shown(line) .. "\n"))
  return json.decode((assert(served.control:receive("*l"), "the far ends have stopped")))
end
M.tell = tell


-- A case's own API and storage, or without a slot the storage alone and `url`, a link at it.
-- `facts` is what the slot's link states, and where; `states` what each link states beside its
-- URL, `{n}` for its number, or false for none of it; `beside` what else the record holds;
-- `before` how many links were handed out before those of a plan.
local Site = {}
Site.__index = Site
M.Site = Site


function Site.new(class, ref, more, dialect, script)
  serve(script or "link_far.lua")
  local s = setmetatable({ ref = ref, dialect = dialect, states = {}, before = 0, dir = support.tmpdir() }, class)
  s.api, s.far = "http://127.0.0.1:" .. served.ports.api, "http://127.0.0.1:" .. served.ports.far
  s.signalled = s.dir .. "/signal"
  s.url = s.far .. "/files/take?sig=" .. support.signature(1)
  s.facts = { more and ref and merged({ url = "link.href", expires = "link.until", method = "link.method",
    headers = "link.headers", slot = ref.slot, dir = ref.way }, more) }
  for _, fact in ipairs(more == nil and ref and ref.point.links or {}) do
    if fact.slot == ref.slot and fact.dir == ref.way and fact.session == dialect then
      s.facts[#s.facts + 1] = fact
    end
  end
  return s
end


-- Runs a case at far ends of its own, whose links state what `more` says, or else what the
-- model does.
function M.with(ref, more, run, dialect)
  local s = Site:new(ref, more, dialect)
  local function begun()
    s:plan({ afresh = true })
    return run(s)
  end
  if ref == nil then return begun() end
  return support.stating(ref, s.facts, begun)
end


-- The rules by the number of each request, which JSON takes as a text.
local function numbered(rules)
  local out = {}
  for n, rule in pairs(rules or {}) do out[ascii.text(n)] = rule end
  return out
end


-- What the far ends do from now on where it is not the usual, by the number of each request,
-- or 0 for any other: `holds` at the storage, `hands` at the API, and for an upload session
-- `keeps`, `breaks` and `length`. Forgets what has come, and with `afresh` every session.
function Site:plan(given)
  given = given or {}
  self.planned = given
  os.remove(self.signalled)
  tell(merged(self:answers(), { holds = numbered(given.holds), hands = numbered(given.hands),
    keeps = numbered(given.keeps), breaks = numbered(given.breaks), length = given.length, afresh = given.afresh,
    session = self.dialect, signal = self.signalled, before = self.before }))
end


-- What the API answers: the record of the point that is asked, with the next link.
function Site:answers()
  local ref, fact = self.ref, self.facts[1]
  if ref == nil then return {} end
  local function said(point, held, headers)
    local out = corpus.recorded(point, held, headers)
    return { headers = out.headers, body = shown(out.body.json) }
  end
  local parts = merged({ url = self.far .. "/files/take?sig=" .. support.signature("{n}") }, self.states)
  for name, value in pairs(parts) do parts[name] = value or nil end
  local record = merged({ id = "p1" }, (support.needs(ref.point)), self.beside)
  local headers = support.linked(record, fact, parts)
  local media = string.gsub(fact.media or "*/*", "^%*/%*$", "application/octet-stream")
  local out = { media = (string.gsub(media, "/%*$", "/x-take")),
    link = said(ref.point, ref.op == "list" and { record } or record, headers) }
  if fact.complete ~= nil then
    local point, path = support.completing(ref), {}
    for i, part in ipairs(point.parts) do path[i] = string.sub(part, 1, 1) == "{" and "p1" or part end
    out["end"] = merged(said(point, merged({ id = "p1" }, (support.needs(point)))),
      { to = point.method .. " /" .. table.concat(path, "/") })
  end
  return out
end


-- What has come since `plan`, each body that is the file's given back.
local function seen(name)
  local out = tell({})[name]
  for _, req in ipairs(out) do
    req.body = req.body or req.size ~= nil and LinkFar.file(req.size) or nil
    req.sum = (req.same or 0) .. " of " .. (req.size or "none")
  end
  return out
end

function Site:asked() return seen("asked") end
function Site:took() return seen("took") end


-- The upload session that the nth link opens.
function Site:session(n)
  return tell({}).sessions["/files/take?sig=" .. support.signature(n or 1)]
end


function Site:counts()
  local all = tell({})
  return { #all.asked, #all.took }
end


-- The links that the storage was asked by, as the number in each one's signature.
function Site:sigs()
  local out = {}
  for i, req in ipairs(tell({}).took) do
    out[i] = select(2, string.match(req.url, "^(.*" .. support.signature("") .. ")(.*)$"))
  end
  return table.concat(out, ",")
end


-- How often the API is asked for a link: never where the record has it already.
function Site:asks() return self.ref.kind == "record" and 0 or 1 end


function Site:let_go(many)
  for _ = 1, 500 do
    if (many or 1) <= tell({}).left then return true end
    socket.sleep(0.01)
  end
  return false
end


-- What a call is given up on by: a far end says so, or `give_up`.
function Site:signal()
  return function()
    local file = io.open(self.signalled, "rb")
    if file ~= nil then file:close() end
    return file ~= nil
  end
end


function Site:give_up() support.spew(self.signalled, "") end


-- A client of the case's own, with `retry` off, which a project can start, but where asked for.
function Site:client(binary, feature, options)
  local features = merged({ binary = merged({ active = true }, binary),
    retry = support.featured("retry") and { active = false } or nil }, feature)
  return sdk.new(runner.at_path(merged({ base = self.api, auth = { active = false },
    path = { prefix = "", suffix = "" }, headers = { ["x-canary"] = support.CANARY, cookie = "sid=" .. support.CANARY },
    feature = features }, options)))
end


-- A client in test mode, whose slot holds the file.
function Site:offline(net)
  local given, ref = { net = net }, self.ref
  if ref ~= nil then
    local media = self.facts[1].media or "*"
    if string.find(media, "*", 1, true) then media = "application/octet-stream" end
    local held = { data = LinkFar.file(), type = media }
    given.entity = { [ref.entity] = { p1 = merged({ id = "p1" }, (support.needs(ref.point))) } }
    given.binary = { [ref.entity] = { p1 = { [ref.slot == "" and "$body" or ref.slot] = held } } }
  end
  return sdk.test(given, runner.at_path({ feature = { binary = { active = true } } }))
end


-- An entity that has what the slot's link comes from, and the slot's handle, or that of a
-- slot as `definition` has it. The call that answers a record is no part of a case.
function Site:on(client, definition)
  local ref, ent = self.ref, nil
  if ref.kind ~= "record" then
    ent = support.handle(client, ref)
  else
    local plan = self.planned
    self:plan()
    ent = self:record(client)
    self:plan(merged(plan, { afresh = false }))
  end
  return ent, definition ~= nil and BinaryHandle.new(ent, { [ref.slot] = definition }, ref.slot) or
    support.bound(ent, ref)
end


-- What a plain call of the operation that hands the link out answers, or the first of it.
function Site:record(client)
  local ref = self.ref
  local _, data = support.needs(ref.point)
  local ent = client[ref.accessor](client)
  local made, err = ent[ref.op](ent, merged(data, { id = "p1" }))
  if err ~= nil then error(err, 0) end
  return ref.op == "list" and made[1] or made
end


function M.mock(client)
  for _, feature in ipairs(client.features) do
    if feature.name == "test" then return feature end
  end
end


function Site:stored(client)
  return M.mock(client):slots()[self.ref.entity].p1[self.ref.slot == "" and "$body" or self.ref.slot]
end


-- Runs a case, which ends with its time: each wait of this SDK runs Lua now and then.
local function limited(run)
  local ends = socket.gettime() + 60
  debug.sethook(function()
    if ends < socket.gettime() then error("it did not end in 60 seconds", 0) end
  end, "", 1000000)
  local ok, err = pcall(run)
  debug.sethook()
  return ok, err
end


-- Runs the cases of a block, each `{ name, run }`, and says how many ran and failed.
function M.counted(busted, block, lacking, cases)
  busted.describe("binary: " .. block, function()
    local ran, failed = 0, 0
    busted.teardown(function()
      M.ended()
      if lacking ~= nil then support.say("binary: " .. block .. " skipped, " .. lacking) end
      support.say("binary: " .. block .. " ran " .. ran .. " case(s), " .. failed .. " failed")
    end)
    if lacking ~= nil then
      busted.it("is left out", function() busted.pending(lacking) end)
      return
    end
    for _, case in ipairs(cases) do
      busted.it(case[1], function()
        ran = ran + 1
        local ok, err = limited(case[2])
        if not ok then
          failed = failed + 1
          error(err, 0)
        end
      end)
    end
  end)
end


-- Whether this SDK, or a slot, has each thing that a case needs: a plugin, a feature, a form,
-- an operation that ends the write, or a link that can be asked for again.
function M.able(ref, needs)
  local can = { form = type((support.PROBE:get_utility().codec or {}).multipart) == "function",
    ["end"] = ref ~= nil and ref.complete ~= nil, again = ref ~= nil and ref.kind ~= "record" }
  for _, need in ipairs(needs) do
    local has = can[need]
    if has == nil then has = support.has(need) or support.featured(need) end
    if not has then return false end
  end
  return true
end


-- A reader of these pieces, each a text, or a function that answers one or raises.
function M.let(...)
  local pieces, at = { ... }, 0
  return function()
    at = at + 1
    if type(pieces[at]) == "function" then return pieces[at]() end
    return pieces[at]
  end
end


-- A file to send, in each thing that can hold one: its name, what makes it, whether it can be
-- sent again, and whether its request states a length.
function M.sources(client, dir, file)
  local by = client.binary
  local out = {
    { "bytes", function() return file end, true, true },
    { "typed bytes", function() return by.bytes(file, { type = "audio/x-take" }) end, true, true },
  }
  if support.has("fs") then
    support.spew(dir .. "/take.wav", file)
    out[#out + 1] = { "a path", function() return by.path(dir .. "/take.wav") end, true, true }
  end
  if support.has("stream") then
    local function halves() return M.let(string.sub(file, 1, 9), string.sub(file, 10)) end
    out[#out + 1] = { "a stream of its size", function() return by.stream(halves(), { size = #file }) end, false, true }
    out[#out + 1] = { "a stream", function() return by.stream(halves()) end, false, false }
  end
  return out
end


-- The most that is held at once while `run` moves bytes, beyond what was before: looked at
-- every so many steps of Lua, and seldom where there are many.
function M.held_by(run)
  collectgarbage()
  local from, most, at, limit = collectgarbage("count"), 0, 0, table.pack(debug.gethook())
  debug.sethook(function()
    at = at + 1
    if 10 < at and at % 200 ~= 0 then return end
    collectgarbage()
    most = math.max(most, collectgarbage("count") - from)
  end, "", 20000)
  local ok, err = pcall(run)
  debug.sethook(table.unpack(limit, 1, limit.n))
  if not ok then error(err, 0) end
  assert.is_true(2 < at, "only " .. at .. " looks at what is held")
  return most * 1024
end


-- How much outlives a call: each context that its stages have seen, and the file it is given.
function M.outliving(client, make, run)
  local held, out = setmetatable({}, { __mode = "k" }), 0
  M.hooked(client, function(_, ctx) held[ctx] = true end)
  local function call()
    local file = make()
    if type(file) == "table" then held[file] = true end
    run(file)
  end
  call()
  collectgarbage()
  collectgarbage()
  for _ in pairs(held) do out = out + 1 end
  return out
end


function M.has_text(text, all) return string.find(all, text, 1, true) ~= nil end


function M.drained(reader)
  local out = {}
  for piece in function() return reader:read() end do out[#out + 1] = piece end
  return table.concat(out)
end


-- Runs a call that is to end at once. A busy machine takes its time, so what the call would
-- wait for lasts twice as long as it may.
function M.soon(run)
  local began = socket.gettime()
  local out = run()
  assert.is_true(socket.gettime() - began < 10, "the call took too long")
  return out
end


-- What a call answers, or its own error raised, of which busted's assert makes a text.
function M.done(out, err)
  if err ~= nil then error(err, 0) end
  return out
end


-- Whether the answer of a server that closes with the request half read arrives in any case:
-- elsewhere the reset that follows can take it along (RFC 9112, 9.6).
M.HEARD = io.open("/proc/version", "rb") ~= nil


-- What a call refused with, by its code where one is given, and with this text in it.
function M.refused(code, run, says)
  local err = support.refused(run)
  if code ~= nil then assert.are.equal(code, support.code_of(err), tostring(err)) end
  if says ~= nil then assert.is_truthy(string.find(tostring(err), says, 1, true), tostring(err)) end
  return err
end


-- A request at the storage has these headers and no others, each once: none of the client's,
-- and of those that a transport adds only its connection, the host and an encoding.
function M.bare(req, ...)
  local known, seen_of = { "accept-encoding", "connection", "host", ... }, {}
  for _, name in ipairs(req.names) do
    assert.is_true(support.includes(known, name), "it has the header " .. name)
    assert.is_nil(seen_of[name], "it has twice the header " .. name)
    seen_of[name] = true
  end
  local all = req.url .. shown(req.headers)
  for _, secret in ipairs(support.SECRETS) do assert.is_nil(string.find(all, secret, 1, true)) end
end


-- A client with a feature of the program's own, which tells each stage of a call.
function M.hooked(client, saw)
  local feature = BaseFeature.new()
  feature.name = "stages" .. #client.features
  for _, stage in ipairs({ "PrePoint", "PreSpec", "PreRequest", "PreResponse", "PreResult", "PreDone",
    "PreUnexpected" }) do
    feature[stage] = function(_, ctx) saw(stage, ctx) end
  end
  client:get_utility().feature_add(client:get_root_ctx(), feature)
  return client
end


-- The stages at which a client shows a text in what it cleans of its call.
function M.showing(client, text)
  local out = {}
  M.hooked(client, function(stage, ctx)
    local all = shown(client:get_utility().clean(ctx, ctx))
    if string.find(all, text, 1, true) ~= nil then out[#out + 1] = stage end
  end)
  return out
end


-- A client whose every request goes through a wrapper of the program's own, which is given
-- the transport that it wraps.
function M.wrapped(client, wrap)
  local utility = client:get_root_ctx().utility
  local inner = utility.fetcher
  utility.fetcher = function(ctx, url, fetchdef) return wrap(inner, ctx, url, fetchdef) end
  return client
end


-- A transport of a program's own over luasocket, for `system.fetch`.
function M.fetch(url, fetchdef)
  local out, body = {}, fetchdef.body
  local ok, status, headers, line = http.request({ url = url, method = fetchdef.method, headers = fetchdef.headers,
    source = type(body) == "string" and ltn12.source.string(body) or body, sink = ltn12.sink.table(out),
    redirect = false })
  if not ok then return nil, type(status) == "table" and status[1] or status end
  local text = table.concat(out)
  return { status = status, statusText = line, headers = headers, body = text, json = function()
    return (json.decode(text))
  end }
end


-- Gives each answer of the storage a body that the transport leaves open, as one of a
-- program's own can, and lists for each whether it has ended: read to its end, or let go.
-- `more` follows an answer's own text, and `beside` is an error given with each.
function M.left(s, client, more, beside)
  local out = {}
  M.wrapped(client, function(fetch, ctx, url, fetchdef)
    local answer, err = fetch(ctx, url, fetchdef)
    if answer == nil or string.sub(url, 1, #s.far) ~= s.far then return answer, err end
    local pieces = {}
    for piece in answer.stream or M.let(answer.body) do pieces[#pieces + 1] = piece end
    pieces[#pieces + 1] = more
    local at, next_piece = #out + 1, M.let(table.unpack(pieces))
    out[at], answer.body = false, nil
    return merged(answer, { cancel = function() out[at] = true end, stream = function()
      local piece = next_piece()
      out[at] = out[at] or piece == nil
      return piece
    end }), beside
  end)
  return out
end


return M

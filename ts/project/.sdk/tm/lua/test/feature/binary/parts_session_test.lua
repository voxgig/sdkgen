-- ProjectName SDK binary feature: a file that an entity sends in numbered parts
--
-- What the shared cases cannot say: streams, files on a disk, sockets, a call given up on, a
-- call inside another, memory, and test mode by hand. Each upload of this SDK goes to an API
-- and to the storage that its links lead to, in a process of their own.

local json = require("dkjson")
local socket = require("socket")
local sha = require("utility.sha")
local sdk = require("project-name-_sdk")
local runner = require("test.runner")
local link = require("test.feature.binary.link_support")
local support = require("test.feature.binary.binary_support")
local uploads = require("test.feature.binary.parts_uploads")
local PartsFar = require("test.feature.binary.parts_far")

local merged, has, featured, includes = support.merged, support.has, support.featured, support.includes
local shown = support.shown
local refused, done, soon = link.refused, link.done, link.soon
local TAPE, PART = PartsFar.TAPE, 1000
local SIZE = #TAPE
local ONCE = { session = { attempts = 1 } }


-- One upload of the SDK, as the model states it. A case can set what each part's record has
-- beside its own (`more`), and what an upload's has in the answer to a kind of request
-- (`tells`).
local Site = setmetatable({}, { __index = link.Site })
Site.__index = Site


local function site_of(entity, kase)
  local s = link.Site.new(Site, nil, nil, nil, "parts_far.lua")
  s.entity, s.kase, s.opening = entity, kase, uploads.opening_of(entity, kase)
  s.facts, s.kind = uploads.facts_of(entity), uploads.kind_of(entity)
  return s
end


function Site:answers()
  return { entity = self.entity, kase = self.kase, far = self.far, more = self.more, tells = self.tells,
    headers = self.headers, links = self.links, says = self.says }
end


-- Forgets the requests. `says` has the rule of the nth request of a kind, or under "0" that
-- of every one.
function Site:plan(says)
  self.says = says
  link.Site.plan(self, {})
end


function Site:state() return link.tell({}) end


function Site:upload()
  local all = self:state().uploads
  return all[#all]
end


-- The client's credential, but where a signer would refuse the parts.
function Site:client(binary, feature, options)
  local unsigned = uploads.HASHES and (self.kind.bytes == "form" or (options or {}).limit ~= nil)
  return link.Site.client(self, binary, feature,
    unsigned and merged({ auth = { active = false } }, options) or support.credentialed(options))
end


-- The entities beside its own that an upload's file goes to, or is completed into, each with
-- a record of these ids.
function Site:beside(ids)
  local out = {}
  for _, to in ipairs({ self.facts.complete or {}, self.facts.slot or {} }) do
    if to.entity ~= nil then
      out[to.entity] = {}
      for _, id in ipairs(ids or { "p1" }) do out[to.entity][id] = {} end
    end
  end
  return out
end


-- What names the record of each that an upload is for.
function Site:naming(id)
  local out = {}
  for name in pairs(self:beside()) do out[name .. "_id"] = id end
  return out
end


-- A client in test mode, with records for a file to go to.
function Site:offline(ids, binary, net)
  return sdk.test({ entity = self:beside(ids), net = net },
    runner.at_path({ feature = { binary = merged({ active = true }, binary) } }))
end


function Site:fresh(client) return uploads.entity_of(client, self.entity) end


-- An entity whose upload is open, with the requests before it forgotten.
function Site:opened(client, more, says)
  local ent = self:fresh(client)
  done(ent:create(merged(self.opening, more)))
  self:plan(says)
  return ent
end


-- One in test mode, which is for the records of this id.
function Site:opened_mock(client, id) return self:opened(client, self:naming(id)) end


-- Another entity that loads the last upload, by what the endpoint takes.
function Site:loaded(client)
  local ent, match = self:fresh(client), { [uploads.key_of(self.entity)] = self:upload().id }
  for _, name in ipairs(uploads.arguments_for(self.entity, "load")) do
    match[name] = match[name] or self.opening[name]
  end
  done(ent:load(match))
  self:plan()
  return ent
end


-- The requests so far, but for those that ask for a link.
function Site:roles(state)
  local out = {}
  for _, one in ipairs((state or self:state()).roles) do
    if one.role ~= "ask" then out[#out + 1] = one.role end
  end
  return out
end


-- The requests of so many parts of an upload, and of its completion, and then these.
function Site:flow(parts, ...)
  local out = {}
  for _ = 1, parts or 3 do out[#out + 1] = "part" end
  if self.facts.complete ~= nil then out[#out + 1] = "complete" end
  for _, role in ipairs({ ... }) do out[#out + 1] = role end
  return out
end


local function sizes_of(upload)
  local out = {}
  for i, part in ipairs(upload.parts) do out[i] = part.size end
  return out
end


-- The API has the file whole, and was asked just this for it.
local function came(s, what, roles)
  local state = s:state()
  assert.are.same(roles, s:roles(state), what .. ": what is asked")
  assert.is_true(state.uploads[#state.uploads].whole, what .. ": the file")
  return state
end


-- As a token has it, and as a program keeps one.
local function digest_of(text) return sha.base64(sha.sha256(text)) end

local function kept(token) return (json.decode(json.encode(token), 1, json.null)) end


-- A stream of the file, which says its size unless `opts` does not, and how far it is read.
local function tape(client, opts, size)
  local read = { at = 0 }
  return client.binary.stream(function()
    local piece = string.sub(TAPE .. "more", read.at + 1, math.min(read.at + 700, size or SIZE))
    read.at = read.at + #piece
    return piece ~= "" and piece or nil
  end, opts or { size = size or SIZE }), read
end


local CASES, UPLOADS = {}, {}

for _, entity in ipairs(support.sorted(support.CONFIG.entity)) do
  if (support.CONFIG.entity[entity].session or {}).dialect == "parts" then UPLOADS[#UPLOADS + 1] = entity end
end


-- A case can need plugins, or what its upload has, as `:held` or `:abort`, or a feature, as
-- `:retry`. It can be about some carriers of the bytes alone (`of`). `file` is its length,
-- with the size of its parts, and `more` is of the case as the shared ones have it.
local function add(name, run, is)
  CASES[#CASES + 1] = merged({ name = name, run = run, needs = {}, file = { SIZE, PART } }, is)
end


add("each thing that holds a file goes as it is, in requests that state their length", function(s)
  local client = s:client()
  for _, source in ipairs(link.sources(client, s.dir, TAPE)) do
    local what, make, _, sized = table.unpack(source, 1, 4)
    local ent = s:opened(client)
    if sized then
      local answers = done(ent:send(make()))
      assert.are.equal(not s.kind.made, rawequal(answers, ent), what .. ": what it answers")
      local state = came(s, what, s:flow())
      assert.are.same({ PART, PART, 600 }, sizes_of(state.uploads[#state.uploads]), what)
      for _, one in ipairs(state.roles) do
        assert.is_true(one.role ~= "part" or one.length ~= nil, what .. ": its length")
      end
      for _, req in ipairs(state.took) do link.bare(req, "content-length", "content-type") end
    else
      refused("binary_source_refused", function() return ent:send(make()) end)
      assert.are.same({}, s:roles(), what .. " of no size")
    end
  end
end)


-- The size of the parts alone is the case's, so the one that the record states is its own.
add("a stream of no size goes by the one that the upload's record states", function(s)
  local client = s:client()
  local ent = s:opened(client)
  ent:data_set(merged(ent:data_get(), { bytes = SIZE }))
  done(ent:send((tape(client, {}))))
  came(s, "a stream", s:flow())
end, { needs = { "stream" }, more = { size = { part = PART, total = "bytes" } } })


-- Smaller than elsewhere, since each byte of it is hashed in Lua.
add("a file of 3 MB goes in the memory of its parts, and in less where that holds none", function(s)
  local size, path = s.kase.file.size, s.dir .. "/huge.wav"
  local function runs(what, buffer, most, source)
    local client = s:client({}, {}, { limit = { buffer = buffer } })
    local ent = s:opened(client)
    local held = link.held_by(function() done(ent:send(source(client))) end)
    assert.are.same(s:flow(8), s:roles(), what .. ": what is asked")
    local upload = s:upload()
    assert.are.same({ 0, 8 }, { upload.odd, #upload.parts }, what .. ": each byte of it")
    assert.is_true(held < most, what .. " holds " .. held)
  end
  if has("fs") then
    local file = io.open(path, "wb")
    for piece in PartsFar.pieces(size) do file:write(piece) end
    file:close()
    local function named(client) return client.binary.path(path) end
    runs("a path", 3 << 20, 3 << 19, named)
    runs("a path whose parts are not held", 3 << 16, 3 << 17, named)
  end
  if has("stream") then
    runs("a stream", 3 << 20, 3 << 19, function(client)
      return client.binary.stream(PartsFar.pieces(size), { size = size })
    end)
  end
end, { of = { "raw", "link" }, file = { 3 << 20, 3 << 17 } })


add("a part that memory holds is read once, and a larger one each time it goes", function(s)
  for _, buffer in ipairs({ PART, PART - 1 }) do
    local client = s:client({}, {}, { limit = { buffer = buffer } })
    local source, opens = client.binary.bytes(TAPE), 0
    local open_at = source.open_at
    source.open_at = function(self, ctx, offset, ...)
      if offset == PART then opens = opens + 1 end
      return open_at(self, ctx, offset, ...)
    end
    local ent = s:opened(client, nil, { part = { ["2"] = { "say", 500 } } })
    done(ent:send(source))
    came(s, "a buffer of " .. buffer, s:flow(4))
    assert.are.equal(buffer == PART, opens < 2, "its second part is read " .. opens .. " times")
    if buffer < PART and has("stream") then
      ent = s:opened(client)
      refused("binary_source_refused", function() return ent:send((tape(client))) end, "raise it")
      assert.are.same({}, s:roles(), "a stream that cannot give its parts again is refused before one goes")
    end
  end
end)


add("a stream goes where its whole alone is over limit.buffer, and where its one part is not", function(s)
  for _, case in ipairs({ { PART, SIZE }, { PART - 1, 600 } }) do
    local client = s:client({}, {}, { limit = { buffer = case[1] } })
    s.kase.file.size = case[2]
    local ent = s:opened(client)
    done(ent:send((tape(client, nil, case[2]))))
    local size = 0
    for _, each in ipairs(sizes_of(s:upload())) do size = size + each end
    assert.are.equal(case[2], size)
    assert.are.same(s:flow(case[2] == SIZE and 3 or 1), s:roles())
  end
end, { needs = { "stream" } })


add("each part in a form has the name of the file and its type", function(s)
  support.spew(s.dir .. "/tape.wav", TAPE)
  for _, buffer in ipairs({ PART, PART - 1 }) do
    local client = s:client({}, {}, { limit = { buffer = buffer } })
    local files = { client.binary.bytes(TAPE, { type = "audio/wav", name = "tape.wav" }) }
    if has("fs") then files[2] = client.binary.path(s.dir .. "/tape.wav", { type = "audio/wav" }) end
    for _, file in ipairs(files) do
      done(s:opened(client):send(file))
      local one = { "tape.wav", "audio/wav" }
      assert.are.same({ one, one, one }, s:state().names)
    end
  end
end, { of = { "form" } })


add("a part goes again, alone, where its answer is lost, late or cut, as does a completion", function(s)
  local client = s:client({ connect = 300, idle = 300 })
  local faults = { { "lost", "part", "2", { "lost", "answer" } }, { "late", "part", "2", { "read", { "wait" } } } }
  -- What a storage says beside its headers is not read.
  if s.kind.bytes ~= "link" then faults[3] = { "cut", "part", "2", { "lost", "rest" } } end
  for _, what in ipairs(s.kind.complete and { "answer", "rest" } or {}) do
    faults[#faults + 1] = { what .. " of the end", "complete", "1", { "lost", what } }
  end
  for _, fault in ipairs(faults) do
    local what, role, nth, rule = table.unpack(fault)
    local ent = s:opened(client, nil, { [role] = { [nth] = rule } })
    done(ent:send(TAPE))
    came(s, what, role == "part" and s:flow(4) or s:flow(3, role))
    assert.are.same({ PART, PART, 600 }, sizes_of(s:upload()), what .. ": its parts")
    local token = done(ent:token())
    assert.are.same({ SIZE, digest_of(TAPE) }, { token.offset, token.sha256 }, what .. ": what the token says")
  end
end)


add("a stream is read once, and a part of it that failed goes again", function(s)
  local client = s:client()
  local ent = s:opened(client, nil, { part = { ["2"] = { "say", 503 }, ["4"] = { "say", 503 } } })
  done(ent:send((tape(client))))
  came(s, "a stream", s:flow(5))
  assert.are.equal(digest_of(TAPE), done(ent:token()).sha256, "each byte of it is hashed once")
end, { needs = { "stream" } })


add("of a stream, the last part alone goes again once the API has lost it", function(s)
  local client = s:client()
  -- Also after a completion that failed for now.
  done(s:opened(client, nil, { complete = { ["1"] = { "drop", 2 } } }):send((tape(client))))
  came(s, "the first completion", s:flow(3, "held", "part", "complete"))
  done(s:opened(client, nil, { complete = { ["1"] = { "say", 500 }, ["2"] = { "drop", 2 } } }):send((tape(client))))
  came(s, "the next completion", s:flow(3, "complete", "held", "part", "complete"))
  local ent = s:opened(client, nil, { complete = { ["1"] = { "drop", 1 } } })
  local err = refused("binary_parts_incomplete", function() return ent:send((tape(client))) end, "stream")
  assert.are.same({ 400, "request_status", 400 }, { err.status, err:cause().code, err:cause().status })
  assert.are.same(s:flow(3, "held"), s:roles(), "another part of it cannot go again")
end, { needs = { "stream", ":held" } })


add("a stream whose parts are all there is asked for its size alone, also where the completion failed", function(s)
  local token
  for _, binary in ipairs({ {}, ONCE, {} }) do
    local client, parts, ent = s:client(binary), token and 0 or 3, nil
    if token == nil then ent = s:opened(client) else ent = done(s:fresh(client):resume(token)) end
    s:plan({ complete = { ["1"] = { "say", 500 } } })
    if binary == ONCE then
      refused(nil, function() return ent:send((tape(client))) end)
      came(s, "given up on", s:flow(parts))
    else
      done(ent:send((tape(client))))
      came(s, parts .. " parts", s:flow(parts, "complete"))
    end
    token = done(ent:token())
  end
end, { needs = { "stream", ":complete" } })


add("a part that the API's list gives without what is null is not missing", function(s)
  s.more = { kind = "part", ["until"] = json.null }
  local ent = s:opened(s:client(), nil, { complete = { ["1"] = { "drop", 1 } } })
  done(ent:send(TAPE))
  came(s, "a part that is lost", s:flow(3, "held", "part", "complete"))
end, { needs = { ":held", ":list" } })


add("a stream is let go at each end of its upload, and where that is complete before", function(s)
  support.spew(s.dir .. "/long.wav", string.rep("x", 1 << 20))
  local client = s:client()
  local function long(size)
    local file = io.open(s.dir .. "/long.wav", "rb")
    return client.binary.stream(file, { size = size }), file
  end
  local ent = s:opened(client)
  done(ent:send(TAPE))
  local source, file = long(SIZE)
  done(ent:send(source))
  assert.are.equal("closed file", io.type(file), "the upload is complete")
  s.kase.file.size = 1 << 20
  ent = s:opened(client, nil, { part = { ["0"] = { "say", 422 } } })
  source, file = long(1 << 20)
  assert.are.equal(422, refused(nil, function() return ent:send(source) end).status)
  assert.are.equal("closed file", io.type(file), "a part is refused")
end, { needs = { "stream" } })


add("a source that breaks ends the upload by its own error, and another goes on from there", function(s)
  local client = s:client()
  local ent, at = s:opened(client), 0
  refused("binary_source_refused", function()
    return ent:send(client.binary.stream(function()
      at = at + 700
      if 1400 < at then error("the tape broke", 0) end
      return string.sub(TAPE, at - 699, at)
    end, { size = SIZE }))
  end, "failed while it was sent")
  local token = kept(done(ent:token()))
  assert.are.same({ { "part" }, PART }, { s:roles(), token.offset }, "the token has the part that went")
  done(done(s:fresh(client):resume(token)):send((tape(client))))
  came(s, "another stream", s:flow())
  ent = s:opened(client)
  refused("binary_source_refused", function() return ent:send((tape(client, { size = SIZE }, 1500))) end,
    "1500 of the 2600 bytes")
  assert.are.same({ "part" }, s:roles(), "one that ends early")
end, { needs = { "stream" } })


add("a stream sends no part before it is known to hold what it declares", function(s)
  local client = s:client()
  -- A part goes once it is there whole, and the last one once the stream has ended.
  for _, gives in ipairs({ SIZE + 4, SIZE - 100 }) do
    local ent = s:opened(client)
    refused("binary_source_refused", function() return ent:send((tape(client, { size = SIZE }, gives))) end)
    assert.are.same({ { "part", "part" }, 2 * PART }, { s:roles(), done(ent:token()).offset }, gives .. " bytes")
  end
  s.kase.file.size = 0
  local ent = s:opened(client)
  refused("binary_source_refused", function() return ent:send((tape(client, { size = 0 }))) end)
  assert.are.same({}, s:roles(), "one that declares none")
end, { needs = { "stream" } })


add("a part that memory does not hold comes cut where its file breaks, and the upload has nothing of it", function(s)
  local client = s:client(ONCE, {}, { limit = { buffer = PART - 1 } })
  local ent, torn = s:opened(client), client.binary.bytes(TAPE)
  local open_at = torn.open_at
  torn.open_at = function(self, ctx, offset, ...)
    if offset == 0 then return open_at(self, ctx, offset, ...) end
    local gives = link.let(string.sub(TAPE, offset + 1, offset + 300))
    return function()
      return gives() or error(ctx:make_error("binary_source_refused", "The file cannot be read."), 0)
    end
  end
  refused("binary_source_refused", function() return ent:send(torn) end, "cannot be read")
  assert.are.same({ PART, { PART } }, { done(ent:token()).offset, sizes_of(s:upload()) }, "the first part is there")
  done(ent:send(TAPE))
  assert.is_true(s:upload().whole)
end)


add("no stage of a call shows what the link of a part states for itself", function(s)
  local part = s.facts.part
  for _, fact in ipairs(uploads.points_of(s.entity, part)[1].links) do
    if fact.dir == "write" and fact.slot == part.bytes.slot then
      local own = fact.headers
      fact.headers, s.headers = "own", "own"
      local client = s:client()
      local shown = link.showing(client, "own-5Vd8Yq2m")
      local ok, err = pcall(function() done(s:opened(client):send(TAPE)) end)
      fact.headers = own
      if not ok then error(err, 0) end
      assert.are.same({}, shown)
      for i, req in ipairs(s:state().took) do assert.are.equal("own-5Vd8Yq2m-" .. i, req.headers["x-part"]) end
      return
    end
  end
  error("no link is for the bytes of a part")
end, { of = { "link" } })


-- Only a form has no hash of its bytes, and only some signers ask for one.
if uploads.HASHES then
  add("a signature that holds a hash of the body refuses a part in a form before any request", function(s)
    local client = link.Site.client(s, {}, { hmac = { active = true } }, support.credentialed())
    local ent = s:opened(client)
    refused("hmac_body", function() return ent:send(TAPE) end)
    assert.are.same({ {}, 0 }, { s:roles(), done(ent:token()).offset }, "nothing goes")
  end, { needs = { ":hmac" }, of = { "form" } })
end


add("progress names the part under way and counts whole parts, and a token fits it", function(s)
  local first, list = s.facts.part.first or 1, s.kind.list
  local ent = s:opened(s:client(), nil, { part = { ["2"] = { "say", 500 } } })
  local parts, last, tokens = {}, nil, {}
  done(ent:send(TAPE, nil, { progress = function(p)
    local token = done(ent:token())
    tokens[#tokens + 1] = { token, #(token.parts or {}) }
    local now = { p.count, p.total, token.offset, #(token.parts or {}) }
    if p.part == nil then last = now else parts[#parts + 1] = { p.part, p.attempt, table.unpack(now) } end
  end }))
  local want = {}
  for i, one in ipairs({ { 0, 1 }, { 1, 1 }, { 1, 2 }, { 2, 2 } }) do
    local n = one[1]
    want[i] = { first + n, one[2], n * PART, SIZE, n * PART, list and n or 0 }
  end
  assert.are.same(want, parts, "each part as it begins")
  assert.are.same({ SIZE, SIZE, SIZE, list and 3 or 0 }, last, "and the whole at last")
  for _, one in ipairs(tokens) do assert.are.equal(one[2], #(one[1].parts or {}), "a token does not change") end
end)


local function emptied(map)
  for name in pairs(map or {}) do map[name] = nil end
end

add("a token changes with no upload, and an upload with no token", function(s)
  local client = s:client(ONCE)
  local ent = s:opened(client, nil, { part = { ["3"] = { "say", 500 } } })
  refused(nil, function() return ent:send(TAPE) end)
  local token = done(ent:token())
  local text, given = shown(token), kept(token)
  local other = done(s:fresh(client):resume(given))
  for _, spoilt in ipairs({ given, done(ent:token()), done(other:token()) }) do
    for _, part in ipairs(spoilt.parts or {}) do
      if type(part) == "table" then emptied(part) end
    end
    emptied(spoilt.parts)
    emptied(spoilt.match)
  end
  for _, one in ipairs({ ent, other }) do assert.are.equal(text, shown(done(one:token())), "the token is as before") end
  for _, one in ipairs({ other, ent }) do
    s:plan()
    done(one:send(TAPE))
    came(s, "its last part", s:flow(1))
    assert.are.equal(text, shown(token), "and the token that was read stays")
  end
end)


add("what a hook does to the answer of a part that went changes nothing that the completion lists", function(s)
  local told = {}
  local client = link.hooked(s:client(), function(stage, ctx)
    if stage == "PrePoint" then
      for i = #told, 1, -1 do emptied(table.remove(told, i)) end
    end
    local record = (ctx.result or {}).resdata
    if stage == "PreDone" and type(record) == "table" and record.data_get == nil then told[#told + 1] = record end
  end)
  local ent = s:opened(client)
  told = {}
  done(ent:send(TAPE))
  came(s, "a file", s:flow())
end, { needs = { ":complete" } })


add("explain has the last request of an upload and what ended one, and its control can serve again", function(s)
  local control = { explain = {} }
  local ent = s:opened(s:client())
  done(ent:send(TAPE, nil, control))
  assert.are.same({ "explain" }, support.sorted(control), "the control has nothing more")
  local asked = s:state().asked
  local url = asked[#asked].url
  assert.are.equal(url, string.sub(control.explain.fetchdef.url, -#url), "it names the last request")
  ent = s:opened(s:client(), nil, { part = { ["0"] = { "say", 403 } } })
  local err = refused(nil, function() return ent:send(TAPE, nil, control) end)
  assert.are.equal(tostring(err), control.explain.err.message, "and what ended it")
  s:plan()
  assert.is_true(rawequal(ent, done(ent:create(s.opening, control))), "it serves again")
end)


add("an upload that has begun keeps the size of its parts, whatever the chunk of a later call", function(s)
  local ent = s:opened(s:client(ONCE), nil, { part = { ["2"] = { "say", 500 } } })
  refused(nil, function() return ent:send(TAPE, { chunk = PART }) end)
  done(ent:send(TAPE, { chunk = 700 }))
  came(s, "a file", s:flow(4))
  assert.are.same({ PART, PART, 600 }, sizes_of(s:upload()))
end, { more = { size = { max = 5000 } } })


add("a completion that lists no part goes again alone once every part is there", function(s)
  local ent = s:opened(s:client(ONCE), nil, { complete = { ["1"] = { "say", 500 } } })
  refused(nil, function() return ent:send(TAPE) end)
  done(ent:send(TAPE))
  came(s, "a file", s:flow(3, "complete"))
end, { needs = { ":complete" }, more = { session = { complete = { list = json.null, item = json.null } } } })


add("a completion that the API puts off until a date is asked for again then", function(s)
  local later = { ["retry-after"] = support.http_time(os.time() + 1) }
  local ent = s:opened(s:client(), nil, { complete = { ["1"] = { "say", 202, later } } })
  soon(function() return done(ent:send(TAPE)) end, 3)
  came(s, "a file", s:flow(3, "complete"))
end, { needs = { ":complete" } })


add("a token of an upload that has every part sends none", function(s)
  local client = s:client()
  local ent = s:opened(client)
  done(ent:send(TAPE))
  local other = done(s:fresh(client):resume(done(ent:token())))
  s:plan()
  done(other:send(TAPE))
  came(s, "a file", s:flow(0))
end)


add("the match of a token gives an entity its key and what found it, and its record the rest", function(s)
  local client = s:client()
  local token = done(s:opened(client):token())
  local ent, finds = done(s:fresh(client):resume(token)), {}
  local taken = { [uploads.key_of(s.entity)] = true }
  for _, role in ipairs(uploads.ROLES) do
    local op, takes = s.facts[role] or {}, {}
    for _, point in ipairs(s.facts[role] and uploads.points_of(s.entity, op) or {}) do
      for _, arg in ipairs(uploads.arguments_of(point)) do takes[arg.name] = true end
    end
    for _, name in ipairs(op.args or {}) do taken[name] = taken[name] or takes[name] end
  end
  for name, value in pairs(token.match) do
    finds[name] = taken[name] and value or nil
    assert.are.same(value, ent:data_get()[name], name .. " of its record")
  end
  assert.are.equal(shown(finds), shown(ent:match_get()), "what finds it")
end)


add("a token of an upload ends nothing at a link, and the refusal names the operation that does", function(s)
  local client, abort = s:client(), s.facts.abort
  local token = done(s:opened(client):token())
  local action = (abort or {}).action and '{ ["$action"] = "' .. abort.action .. '" }' or ""
  refused("binary_resume_invalid", function() return client.binary.abort(token) end,
    abort and "call its " .. abort.op .. "(" .. action .. ") to give it up"
      or "its API has no operation that gives it up")
end, { needs = { "indirect" } })


add("a token names its upload, also where no operation takes the key", function(s)
  local facts = s.facts
  facts.part = merged(facts.part)
  facts.part.args, facts.part.fields = nil, nil
  facts.complete, facts.abort, facts.held, facts.loads = nil, nil, nil, nil
  local client, name = s:client(), uploads.key_of(s.entity)
  local token = done(s:opened(client):token())
  local id = s:upload().id
  assert.are.same({ id, id }, { token.match[name], done(s:fresh(client):resume(token)):match_get()[name] })
end)


add("a call that fails leaves the upload as it was", function(s)
  local ent = s:opened(s:client(), nil, { part = { ["1"] = { "usual" }, ["0"] = { "say", 422 } } })
  assert.are.equal(422, refused(nil, function() return ent:send(TAPE) end).status)
  local token = done(ent:token())
  s:plan({ open = { ["0"] = { "say", 422 } } })
  assert.are.equal(422, refused(nil, function() return ent:create(s.opening) end).status)
  assert.are.same({ { "open" }, PART, shown(token) }, { s:roles(), token.offset, shown(done(ent:token())) })
  s:plan()
  done(ent:send(TAPE))
  came(s, "the rest", s:flow(2))
end)


add("an upload that another entity loads goes on with what the path of that load has", function(s)
  local client, none = s:client(), {}
  s:opened(client)
  -- The record says nothing of what it was loaded by.
  for _, name in ipairs(uploads.arguments_for(s.entity, "load")) do
    if s.opening[name] ~= nil then none[name] = json.null end
  end
  s.tells = { load = none }
  local ent = s:loaded(client)
  local match = shown(ent:match_get())
  assert.are.equal(match, shown(done(s:fresh(client):resume(done(ent:token()))):match_get()))
  done(ent:send(TAPE))
  came(s, "a file", s:flow())
  assert.are.equal(match, shown(ent:match_get()), "the match that loaded it")
end, { needs = { ":loads" } })


add("a size that the upload's record alone states is loaded once, before a part goes", function(s)
  s.tells = { load = { bytes = SIZE } }
  local client = s:client()
  local ent = s:opened(client, nil, { part = { ["1"] = { "say", 500 } } })
  done(ent:send((tape(client, {}))))
  came(s, "a stream", { "load", table.unpack(s:flow(4)) })
end, { needs = { "stream", ":loads" }, more = { size = { part = PART, total = "bytes" } } })


add("a link is asked for with each part, whatever the upload's own record holds", function(s)
  local part = s.facts.part
  local own, links = uploads.points_of(s.entity, { op = "load" })[1], uploads.points_of(s.entity, part)[1].links
  local good, keeps, kept_links = {}, {}, own.links
  for _, fact in ipairs(links) do
    if fact.dir == "write" and fact.slot == part.bytes.slot then
      support.place(good, fact.url, s.far .. "/parts/none")
      if fact.expires ~= nil then support.place(good, fact.expires, support.iso_time(socket.gettime() + 3600)) end
      break
    end
  end
  for name in pairs(part.fields) do keeps[name] = { load = false } end
  local args = { table.unpack(part.args) }
  args[#args + 1] = uploads.key_of(s.entity)
  -- The completion then lists each answer whole, but for its link.
  s.kase = merged(s.kase, { args = keeps, session = { complete = { item = json.null },
    part = { entity = json.null, accessor = json.null, args = args } } })
  s.links, s.tells, own.links = links, { open = good }, links
  local ok, err = pcall(uploads.stating, s.entity, s.kase, function()
    s.opening = uploads.opening_of(s.entity, s.kase)
    done(s:opened(s:client()):send(TAPE))
    assert.are.equal(3, #came(s, "a file", s:flow()).took, "each part goes to a link of its own")
  end)
  own.links = kept_links
  if not ok then error(err, 0) end
end, { needs = { ":reads", ":loads" }, of = { "link" } })


add("a call given up on ends at once, and leaves a token to go on by", function(s)
  local client, after = s:client(), { ["retry-after"] = "20" }
  -- As a part is sent, and as the upload waits to send it, or its completion, again.
  local ends = { { "part", { "signal" }, PART }, { "part", { "soon", { "say", 503, after } }, PART } }
  for _, status in ipairs(s.kind.complete and { 503, 202 } or {}) do
    ends[#ends + 1] = { "complete", { "soon", { "say", status, after } }, SIZE }
  end
  for _, one in ipairs(ends) do
    local role, rule, offset = table.unpack(one)
    local ent = s:opened(client, nil, { [role] = { [role == "part" and "2" or "1"] = rule } })
    soon(function()
      return refused("request_aborted", function() return ent:send(TAPE, nil, { signal = s:signal() }) end)
    end)
    local token = done(ent:token())
    assert.are.same({ offset, digest_of(string.sub(TAPE, 1, offset)) }, { token.offset, token.sha256 })
    s:plan()
    done(ent:send(TAPE))
    came(s, "the rest", s:flow(offset == PART and 2 or 0))
  end
  local ent = s:opened(client)
  refused("request_aborted", function() return ent:send(TAPE, nil, { signal = function() return true end }) end)
  assert.are.same({}, s:roles(), "one that is over before it begins asks for nothing")
end)


add("the retry feature sends a part again by itself, which the upload does not count", function(s)
  local client = s:client(ONCE, { retry = { active = true, delay = { min = 1, max = 2 } } })
  for _, source in ipairs(link.sources(client, s.dir, TAPE)) do
    if source[4] then
      done(s:opened(client, nil, { part = { ["2"] = { "say", 503 } } }):send(source[2]()))
      came(s, source[1], s:flow(4))
    end
  end
end, { needs = { ":retry" } })


-- How many members a value has, at any depth, but for those of an object.
local function members(value, seen)
  local meta, out = getmetatable(value), 0
  if type(value) ~= "table" or seen[value] or meta ~= nil and (meta.__index ~= nil or meta.__mode ~= nil) then
    return 0
  end
  seen[value] = true
  for name, held in pairs(value) do out = out + 1 + members(name, seen) + members(held, seen) end
  return out
end

add("what an upload leaves on its client and its calls does not grow with its parts", function(s)
  local left = {}
  for i, count in ipairs({ 3, 12 }) do
    local outs = {}
    local client = link.hooked(s:client(), function(stage, ctx)
      if stage == "PreDone" then outs[#outs + 1] = members(ctx.out, {}) end
    end)
    s.kase.file.size = 100 * count
    local ent = s:opened(client)
    outs = {}
    done(ent:send(string.sub(TAPE, 1, 100 * count)))
    assert.are.equal(count, #s:upload().parts)
    local held = 0
    for _, value in pairs(rawget(client, "_binary")) do held = held + members(value, {}) end
    left[i] = { outs[count], held }
  end
  assert.are.same(left[1], left[2])
end, { file = { SIZE, 100 } })


add("an upload's entity and its client go with their last reference", function(s)
  for _, says in ipairs({ {}, { part = { ["2"] = { "say", 500 } } } }) do
    local held = setmetatable({}, { __mode = "k" })
    do
      local client = s:client(ONCE)
      local ent = s:opened(client, nil, says)
      held[client], held[ent] = true, true
      local out, err = ent:send(TAPE)
      assert.are.equal(says.part == nil, err == nil, out and "complete" or tostring(err))
    end
    collectgarbage()
    collectgarbage()
    assert.is_nil(next(held), says.part and "one whose upload failed" or "one whose upload is complete")
  end
end)


add("an upload that is over, or has failed, leaves neither its contexts nor its file", function(s)
  -- A part that memory does not hold is read from its file as it is sent.
  for _, buffer in ipairs({ PART, PART - 1 }) do
    for _, source in ipairs(link.sources(s:client(), s.dir, TAPE)) do
      local what, make, again, sized = table.unpack(source, 1, 4)
      for _, fails in ipairs(sized and (buffer == PART or again) and { false, true } or {}) do
        local client = s:client(ONCE, {}, { limit = { buffer = buffer } })
        local ent = s:opened(client, nil, fails and { part = { ["1"] = { "usual" }, ["0"] = { "say", 422 } } })
        local left = link.outliving(client, make, function(file)
          local _, err = ent:send(file)
          assert.are.equal(fails, err ~= nil, tostring(err))
        end)
        assert.are.equal(0, left, what .. ", by a buffer of " .. buffer .. (fails and ", that fails" or ""))
      end
    end
  end
end)


add("a plugin that an upload needs is named before any request, and no other is needed", function(s)
  local needed = merged({ ["session-parts"] = true })
  for _, name in ipairs(s.kind.plugins) do needed[name] = true end
  local token = done(s:opened(s:client()):token())
  for _, name in ipairs({ "session-parts", "digest", "indirect" }) do
    local client = s:client()
    local ent = s:opened(client)
    rawget(client, "_binary").plugins[name] = nil
    if needed[name] then
      refused("binary_feature_inactive", function() return ent:send(TAPE) end, name)
      if name == "session-parts" then
        refused("binary_feature_inactive", function() return ent:token() end, name)
        refused("binary_feature_inactive", function() return s:fresh(client):resume(token) end, name)
      end
      assert.are.same({}, s:roles(), "nothing is asked without " .. name)
    else
      done(ent:send(TAPE))
      came(s, "without " .. name, s:flow())
    end
  end
end)


add("a hash that the completion alone states needs its plugin before anything is loaded", function(s)
  local client = s:client()
  local ent, plugins = s:opened(client), rawget(client, "_binary").plugins
  local data, digest = ent:data_get(), plugins.digest
  data.limits = nil
  ent:data_set(data)
  plugins.digest = nil
  refused("binary_feature_inactive", function() return ent:send(TAPE) end, "digest")
  assert.are.same({}, s:roles(), "nothing is asked")
  plugins.digest = digest
  done(ent:send(TAPE))
  came(s, "a file", { "load", table.unpack(s:flow()) })
end, { needs = { "digest", ":complete", ":loads" }, more = { size = { part = "limits.part" },
  session = { complete = { fields = { ["x-sum"] = "{sha256}" } } } } })


-- Runs what a case does as the nth request with a part's bytes goes out, whose answer it can
-- give, and counts those requests.
local function meeting(client, nth, does)
  local sent = { 0 }
  link.wrapped(client, function(inner, ctx, url, fetchdef)
    local part = fetchdef.body ~= nil and (fetchdef.transfer or {}).direction == "write"
    sent[1] = sent[1] + (part and 1 or 0)
    local answer, err
    if part and sent[1] == nth then answer, err = does() end
    if answer ~= nil or err ~= nil then return answer, err end
    return inner(ctx, url, fetchdef)
  end)
  return sent
end


-- Each waits for its answers, so the next runs as a part of the one before is to go.
add("uploads of one client at once do not mix, and their tokens can be read", function(s)
  local client, ents, offsets = s:client(), {}, {}
  for i = 1, 3 do ents[i] = s:opened(client) end
  meeting(client, 2, function()
    done(ents[2]:send(TAPE))
    for i, ent in ipairs(ents) do offsets[i] = done(ent:token()).offset end
  end)
  meeting(client, 4, function() done(ents[3]:send(TAPE)) end)
  done(ents[1]:send(TAPE))
  for _, upload in ipairs(s:state().uploads) do assert.is_true(upload.whole, "each has the file") end
  assert.are.same({ PART, SIZE, SIZE }, offsets, "a token is that of its own upload")
  for _, ent in ipairs(ents) do assert.are.equal(SIZE, done(ent:token()).offset, "at the end as well") end
end)


-- What the mock has in the slot that an upload is for.
local function in_slot(client, ent, beside)
  local name = ent:get_name()
  local slot, _, field = uploads.facts_of(name).slot, uploads.key_of(name)
  local entity = slot.entity or name
  local id = entity == name and ent:data_get()[field] or beside or "p1"
  return (((link.mock(client):slots()[entity] or {})[id] or {})[slot.action] or {}).etag
end

local function tag_of(text)
  local sum = string.gsub(string.sub(sha.sha256(text), 1, 16), ".", function(c)
    return string.format("%02x", string.byte(c))
  end)
  return '"' .. sum .. '"'
end


add("in test mode a stream goes in parts to the slot that its upload is for, beside another", function(s)
  local client, other = s:offline({ "p1", "p2" }), string.reverse(TAPE)
  local first, second = s:opened_mock(client, "p1"), s:opened_mock(client, "p2")
  meeting(client, 2, function()
    done(second:send(client.binary.stream(link.let(other), { size = SIZE })))
  end)
  done(first:send((tape(client))))
  assert.are.same({ tag_of(TAPE), tag_of(other) }, { in_slot(client, first, "p1"), in_slot(client, second, "p2") })
end, { needs = { "stream" } })


add("in test mode a call of the same operations by hand is answered as any, and changes no upload", function(s)
  local client = s:offline()
  local ent = s:opened_mock(client, "p1")
  for _, op in ipairs({ s.facts.part, s.facts.complete }) do
    if op.op == "create" then
      local other = op.entity and client[op.accessor](client) or s:fresh(client)
      local _, given = support.needs(uploads.points_of(s.entity, op)[1])
      given = merged(given, not op.entity and ent:data_get() or nil)
      for name, path in pairs(op.fields or {}) do
        if not string.find(path, "{", 1, true) then given[name] = uploads.value_of(path, {}, ent:data_get()) end
      end
      if op.list ~= nil then given[op.list] = {} end
      assert.is_true(rawequal(other, done(other:create(given))), "a create answers its entity")
    end
  end
  assert.is_nil(next(link.mock(client):slots()), "no slot has a file")
  done(ent:send(TAPE))
  assert.are.equal(tag_of(TAPE), in_slot(client, ent), "the upload goes")
end)


add("in test mode an upload that is given up as the bytes of a part come is no file", function(s)
  local client, abort = s:offline(), s.facts.abort
  local ent = s:opened_mock(client, "p1")
  meeting(client, 2, function()
    local other = s:fresh(client)
    other:data_set(ent:data_get())
    done(other[abort.op](other, { ["$action"] = abort.action }))
  end)
  refused("binary_session_expired", function() return ent:send(TAPE) end)
  assert.is_nil(next(link.mock(client):slots()), "no slot has a file")
end, { needs = { ":abort" } })


add("in test mode a part that the mock has lost goes again, and no other", function(s)
  local client = s:offline()
  local ent = s:opened_mock(client, "p1")
  local sent = meeting(client, 3, function()
    for _, upload in pairs(link.mock(client).uploads) do
      if type(upload) == "table" then upload[2] = nil end
    end
  end)
  done(ent:send(TAPE))
  assert.are.same({ 4, tag_of(TAPE) }, { sent[1], in_slot(client, ent) }, "one part more")
end, { needs = { ":held" } })


add("in test mode an upload is its entity's, and another's with its key changes nothing of it", function(s)
  local client = s:offline({ "p1" }, ONCE)
  local ent = s:opened_mock(client, "p1")
  meeting(client, 2, function() return nil, "the connection was lost" end)
  refused(nil, function() return ent:send(TAPE) end)
  local _, field = uploads.key_of(s.entity)
  for _, name in ipairs(UPLOADS) do
    if name ~= s.entity then
      local opening, _, own = uploads.opening_of(name, { file = { part = PART } }), uploads.key_of(name)
      opening[own] = ent:data_get()[field]
      done(uploads.entity_of(client, name):create(opening))
    end
  end
  done(ent:send(TAPE))
  assert.are.equal(tag_of(TAPE), in_slot(client, ent), "the upload goes on")
end)


add("in test mode what a hook does to an answer changes no record of the mock", function(s)
  local told = {}
  local client = link.hooked(s:offline(), function(stage, ctx)
    local record = (ctx.result or {}).resdata
    if stage == "PreDone" and type(record) == "table" and record.data_get == nil then told[#told + 1] = record end
  end)
  done(s:opened_mock(client, "p1"):send(TAPE))
  local text = shown(link.mock(client).records)
  for _, record in ipairs(told) do emptied(record) end
  assert.are.equal(text, shown(link.mock(client).records))
  assert.is_true(3 < #told, "the hook sees each answer")
end)


add("in test mode the answers of an upload are whole, whatever the network does to a file", function(s)
  local client = s:offline(nil, nil, { body = { corrupt = { at = 1 } } })
  local ent = s:opened_mock(client, "p1")
  done(ent:send(TAPE))
  assert.are.equal(tag_of(TAPE), in_slot(client, ent), "the slot has the file")
end)


local ROWS = {}

for _, entity in ipairs(UPLOADS) do
  local kind, lacks = uploads.kind_of(entity), nil
  for _, plugin in ipairs({ "session-parts", table.unpack(kind.plugins) }) do
    if not has(plugin) then lacks = plugin end
  end
  local function row(name, run, file, more)
    ROWS[#ROWS + 1] = { entity .. ": " .. name, function()
      local kase = merged({ file = { size = file[1], part = file[2] } }, more)
      return uploads.stating(entity, kase, function()
        local s = site_of(entity, kase)
        link.Site.plan(s, { afresh = true })
        local ok, err = pcall(run, s)
        assert.are.same({}, s:state().wrong)
        if not ok then error(err, 0) end
      end)
    end }
  end
  if lacks ~= nil then
    row("an upload is refused for the plugin that this SDK lacks", function(s)
      refused("binary_feature_inactive", function() return s:opened(s:client()):send(TAPE) end, lacks)
      assert.are.same({}, s:roles())
    end, { SIZE, PART })
  end
  for _, case in ipairs(lacks == nil and CASES or {}) do
    local able = case.of == nil or includes(case.of, kind.bytes)
    for _, need in ipairs(case.needs) do
      local of = string.match(need, "^:(.*)")
      if of == nil then able = able and has(need) else able = able and (kind[of] or featured(of)) end
    end
    if able then row(case.name, case.run, case.file, case.more) end
  end
end

link.counted({ describe = describe, it = it, pending = pending, teardown = teardown }, "uploads in parts",
  #UPLOADS == 0 and "this SDK declares no upload in parts" or nil, ROWS)

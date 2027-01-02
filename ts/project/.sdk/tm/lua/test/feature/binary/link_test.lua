-- ProjectName SDK binary feature: files that go by a link
--
-- What the shared cases of a link cannot say: streams and files on a disk, real sockets,
-- a call that is given up on, and hooks.

local json = require("dkjson")
local socket = require("socket")
local sdk = require("project-name-_sdk")
local runner = require("test.runner")
local support = require("test.feature.binary.binary_support")
local link = require("test.feature.binary.link_support")
local LinkFar = require("test.feature.binary.link_far")
local _, BinaryHandle = pcall(require, "utility.codec.handle")
local ascii = require("utility.ascii")
local helpers = require("core.helpers")
local sha = require("utility.sha")
local transfer = require("utility.transfer")

local BUSTED = { describe = describe, it = it, pending = pending, teardown = teardown }

local merged, refused, shown = support.merged, link.refused, support.shown
local has_text, drained, soon, done = link.has_text, link.drained, link.soon, link.done

local FILE, SIZE, ETAG, CONFIG = LinkFar.file(), LinkFar.SIZE, LinkFar.ETAG, support.CONFIG
local WHOLE = SIZE .. " of " .. SIZE
local HUGE = LinkFar.HUGE .. " of " .. LinkFar.HUGE
local RESUMES = { "fs", "resume" }
-- The headers of a request that carries a file.
local SENT = { "content-length", "content-type", "transfer-encoding" }
-- What a link states for itself is a secret of its call.
local OWN = "own-5Vd8Yq2mHj"
-- "The signature does not fit." in gzip.
local GZIPPED = (string.gsub("1f8b08000000000002ff0bc9485528ce4ccf4b2c292d4a5548c94f2d56c8cb2f5148cb2cd10300d392" ..
  "15951b000000", "%x%x", function(hex) return string.char(tonumber(hex, 16)) end))

-- The cases of a slot by its direction, and those of a link of the caller's own. Each needs
-- plugins, a feature, `form`, `end`, or `again`: a link that is asked for again, as a
-- record's cannot be.
local ALL = { read = {}, write = {}, own = {} }

local function add(way, name, needs, run)
  ALL[way][#ALL[way] + 1] = { name = name, needs = needs, run = run }
end


-- How many bytes of a text are the file's, before the first that is not, and how many it has.
local function sum(text)
  local seen = { size = 0, same = 0 }
  LinkFar.count(seen, text)
  return seen.same .. " of " .. seen.size
end


-- Reads the file in each way that this SDK has, and says how many those are.
local function readings(h, dir)
  local out = { sum(assert(h:bytes())) }
  if support.has("stream") then
    local pieces = {}
    assert(h:pipe(function(piece) pieces[#pieces + 1] = piece end))
    for _, text in ipairs({ drained(assert(h:stream())), drained(assert(h:open())), table.concat(pieces) }) do
      out[#out + 1] = sum(text)
    end
  end
  if support.has("fs") then
    assert(h:save(dir .. "/own.bin"))
    assert(h:saveInto(dir))
    for _, name in ipairs({ "/own.bin", "/take.bin" }) do out[#out + 1] = sum(support.slurp(dir .. name)) end
  end
  for _, one in ipairs(out) do assert.are.equal(WHOLE, one) end
  return #out
end


-- Saves the slot's file by a client of its own. Says how many links were asked for, which
-- were used, and in how many attempts it came.
local function saved(s, opts, binary)
  local last = nil
  local _, h = s:on(s:client(binary))
  done(h:save(s.dir .. "/own.bin", merged({ overwrite = true }, opts),
    { progress = function(report) last = report end }))
  assert.are.equal(WHOLE, sum(support.slurp(s.dir .. "/own.bin")))
  assert.are.equal(SIZE, last.count)
  return { s:counts()[1], s:sigs(), last.attempt }
end


-- The headers of that name among what each request had.
local function header_of(requests, name)
  local out = {}
  for i, req in ipairs(requests) do out[i] = req.headers[name] or "" end
  return out
end


add("read", "each way of reading gives the file, and nothing of the client goes with it", {}, function(s)
  local ent, h = s:on(s:client())
  local held = shown(ent:data_get())
  local ways, took = readings(h, s.dir), s:took()
  assert.are.equal(ways, #took)
  for _, req in ipairs(took) do
    link.bare(req)
    assert.are.equal("identity", req.headers["accept-encoding"])
  end
  -- Only a load answers the entity's own record.
  assert.are.equal(s.ref.kind == "load", held ~= shown(ent:data_get()))
  assert.are.same({ SIZE, "take.bin" }, { h:info().size, h:info().name })
end)


add("read", "a file of 64 MB is read in constant memory", { "stream" }, function(s)
  s:plan({ holds = { [0] = { "huge" } } })
  local _, h = s:on(s:client())
  local seen = { size = 0, same = 0 }
  local most = link.held_by(function() assert(h:pipe(function(piece) LinkFar.count(seen, piece) end)) end)
  assert.are.equal(HUGE, seen.same .. " of " .. seen.size)
  assert.is_true(most < link.LITTLE, "it held " .. most)
end)


add("read", "a file cut short, one that stalls, and no answer at all", {}, function(s)
  local client = s:client({ connect = 200, idle = 200 })
  local function broken(rule, code, status, kind)
    s:plan({ holds = { [0] = { rule } } })
    local _, h = s:on(client)
    local err = refused(code, function() return h:bytes() end)
    assert.are.same({ status, kind }, { err.status, (err.timeout or {}).kind })
    assert.are.same({ s:asks(), 1 }, s:counts())
    assert.is_true(rule == "cut" or s:let_go())
  end
  broken("cut", "binary_truncated", 200)
  broken("stall", "timeout", 200, "idle")
  broken("wait", "timeout", -1, "connect")
  s.states.url = "http://127.0.0.1:1/files/take"
  s:plan()
  local _, h = s:on(client)
  assert.are.equal(-1, refused(nil, function() return h:bytes() end).status)
end)


add("read", "a save that breaks goes on by its link, from the bytes it has", RESUMES, function(s)
  s:plan({ holds = { { "cut" } } })
  assert.are.same({ s:asks(), "1,1", 2 }, saved(s))
  local again = s:took()[2]
  link.bare(again, "range", "if-range")
  assert.are.same({ "bytes=1000-69999", ETAG }, { again.headers.range, again.headers["if-range"] })
end)


add("read", "one that breaks past the end of its link goes on by another", { "fs", "resume", "again" }, function(s)
  -- A lifetime counts from the answer: the first is over once it is used.
  s.states.expires = 1
  s:plan({ holds = { { "cut" } } })
  assert.are.same({ 2, "1,2", 2 }, saved(s))
  s.states = {}
  s:plan({ holds = { { "cut" }, { "say", 403 } } })
  assert.are.same({ 2, "1,1,2", 3 }, saved(s))
end)


add("read", "one whose next link is refused too asks no further, and keeps what it has", RESUMES, function(s)
  s:plan({ holds = { { "cut" }, [0] = { "say", 403 } } })
  local err = refused("binary_link_expired", function() return saved(s, { keepPartial = true }) end)
  assert.are.equal(403, err.status)
  assert.are.same({ 2 * s:asks(), 2 + s:asks() }, s:counts())
  assert.are.same({ 1000, 1 }, { err.resume.offset, #support.listing(s.dir) })
end)


add("read", "a kept part's token holds no link, and goes on in another client by a new one", RESUMES, function(s)
  s:plan({ holds = { [0] = { "cut" } } })
  local err = refused("binary_truncated", function() return saved(s, { keepPartial = true }, { attempts = 1 }) end)
  local text = shown(err.resume)
  assert.is_false(has_text("sig", text) or has_text("http", text))
  s:plan()
  assert.are.equal(s:asks(), saved(s, { resume = json.decode(text) })[1])
  assert.are.same({ "bytes=1000-69999" }, header_of(s:took(), "range"))
end)


add("read", "a save that gives up the part that an earlier one kept takes its token along", RESUMES, function(s)
  s:plan({ holds = { [0] = { "cut" } } })
  local _, h = s:on(s:client({ attempts = 1 }))
  local function save(opts)
    refused("binary_truncated", function() return h:save(s.dir .. "/own.bin", opts) end)
    return h:token()
  end
  local token = save({ keepPartial = true })
  assert.are.same({ 1000, 1 }, { token.offset, #support.listing(s.dir) })
  assert.is_nil(save({ resume = token }))
  assert.are.equal(0, #support.listing(s.dir))
end)


add("read", "a stream that is let go before its end closes its connection", { "stream" }, function(s)
  s:plan({ holds = { [0] = { "stall" } } })
  local _, h = s:on(s:client())
  assert(h:stream()):cancel()
  assert.is_true(s:let_go())
  -- One that nothing refers to any more is let go as well.
  local function begun() return #assert(h:stream()):read() end
  assert.is_true(0 < begun())
  collectgarbage()
  collectgarbage()
  assert.is_true(s:let_go(2))
end)


add("read", "a redirect is followed with nothing of the client's, where hosts let it", {}, function(s)
  local client = s:client()
  s:plan({ holds = { { "say", 302, { location = s.api .. "/files/back" } } } })
  local _, h = s:on(client)
  assert.are.equal(WHOLE, sum(assert(h:bytes())))
  local took = s:took()
  assert.are.same({ 2, "/files/back" }, { #took, took[2].url })
  link.bare(took[2])
  local other = string.gsub(s.far, "127%.0%.0%.1", "0.0.0.0")
  s:plan({ holds = { [0] = { "say", 302, { location = other .. "/files/next" } } } })
  _, h = s:on(client)
  refused("binary_redirect_refused", function() return h:bytes() end)
  assert.are.equal(1, s:counts()[2])
end)


-- A request whose answer has not begun runs to its end, and the call goes no further.
add("read", "a call given up on fails as soon as it can, and sends no more", {}, function(s)
  local client = s:client()
  local function given_up(plan, links, files)
    s:plan(plan)
    local _, h = s:on(client)
    local opts = { signal = s:signal() }
    soon(function() return refused("request_aborted", function() return h:bytes(nil, opts) end) end)
    assert.are.same({ links, files }, s:counts())
  end
  given_up({ holds = { { "soon", { "stall" } } } }, s:asks(), 1)
  assert.is_true(s:let_go())
  given_up({ holds = { { "soon", { "say", 202, { ["retry-after"] = "15" } } } } }, s:asks(), 1)
  given_up({ holds = { { "signal" } } }, s:asks(), 1)
  if s:asks() == 1 then given_up({ hands = { { "signal" } } }, 1, 0) end
end)


add("read", "a call that a hook gives up on sends no request for the file", {}, function(s)
  local _, h = s:on(link.hooked(s:client(), function(stage)
    if stage == "PreResponse" then s:give_up() end
  end))
  local opts = { signal = s:signal() }
  if s:asks() == 0 then s:give_up() end
  refused("request_aborted", function() return h:bytes(nil, opts) end)
  assert.are.equal(0, s:counts()[2])
end)


add("read", "a call is one run of the pipeline, done after its file, and leaves nothing behind", {}, function(s)
  local stages, left = {}, {}
  local _, h = s:on(link.hooked(s:client(), function(stage, ctx)
    stages[#stages + 1] = stage .. ":" .. s:counts()[2]
    left[ctx], left[ctx.transfer or ctx] = true, true
  end))
  stages, left = {}, setmetatable({}, { __mode = "k" })
  assert(h:bytes())
  assert.are.same({ "PrePoint:0", "PreSpec:0", "PreRequest:0", "PreResponse:0", "PreResult:1", "PreDone:1" }, stages)
  collectgarbage()
  collectgarbage()
  assert.is_nil(next(left))
end)


add("read", "a wrapper that adds a header to each request fails every leg", {}, function(s)
  local client = s:client()
  local _, h = s:on(client)
  link.wrapped(client, function(fetch, ctx, url, def)
    return fetch(ctx, url, merged(def, { headers = merged(def.headers, { ["x-trace"] = "t1" }) }))
  end)
  refused("binary_link_refused", function() return h:bytes() end)
  assert.are.equal(0, s:counts()[2])
end)


add("read", "the deadline of the timeout feature holds the request for a link, and not the file's", { "timeout" },
  function(s)
  local client = s:client(nil, { timeout = { active = true, ms = 300 } })
  s:plan({ holds = { [0] = { "sleep", 0.5 } } })
  local _, h = s:on(client)
  assert.are.equal(WHOLE, sum(assert(h:bytes())))
  if s:asks() == 0 then return end
  s:plan({ hands = { [0] = { "sleep", 0.5 } } })
  _, h = s:on(client)
  refused("timeout", function() return h:bytes() end)
  assert.are.equal(0, s:counts()[2])
end)


-- This SDK makes one call at a time, but what one calls back can make another.
add("read", "a call made as the file of another comes takes a link of its own", { "again" }, function(s)
  local client, inner = s:client(), nil
  local _, one = s:on(client)
  local _, other = s:on(client)
  local outer = assert(one:bytes(nil, { progress = function() inner = inner or assert(other:bytes()) end }))
  assert.are.same({ WHOLE, WHOLE }, { sum(outer), sum(inner) })
  assert.are.equal("1,2", s:sigs())
end)


add("read", "what a wrapper of a program's own sends once its call is over is as bare", {}, function(s)
  local late = nil
  local _, h = s:on(link.wrapped(s:client(), function(fetch, ctx, url, def)
    if string.sub(url, 1, #s.far) ~= s.far then return fetch(ctx, url, def) end
    late = function() return fetch(ctx, url, def) end
    return nil, "given up"
  end))
  refused(nil, function() return h:bytes() end, "given up")
  local res = assert(late())
  assert.are.equal(200, res.status)
  transfer.cancel_body(res)
  link.bare(s:took()[1])
end)


for _, way in ipairs({ "read", "write" }) do add(way, "a link asked for again goes under a key of its own",
  { "again", "idempotency" }, function(s)
  local keys = s.ref.point.method ~= "GET" and { "", "mine" } or { "mine" }
  for _, name in ipairs({ "idempotency-key", "x-once" }) do
    local client = s:client(nil, { idempotency = { active = true, header = name } })
    for _, key in ipairs(keys) do
      s:plan({ holds = { { "say", 403 } } })
      local _, h = s:on(client)
      local ctrl = { headers = key ~= "" and { [name] = key } or {} }
      if way == "write" then assert(h:put(FILE, {}, ctrl)) else assert.are.equal(WHOLE, sum(assert(h:bytes(nil, ctrl)))) end
      local sent = header_of(s:asked(), name)
      assert.is_true(#sent == 2 and sent[1] ~= sent[2] and sent[1] ~= "" and sent[2] ~= "", shown(sent))
      assert.is_false(has_text(",", sent[1] .. sent[2]))
      if #keys == 2 then assert.are.equal(sent[2], support.record(client, "idempotency").last) end
      for _, req in ipairs(s:took()) do link.bare(req, "content-length", "content-type") end
    end
  end
end) end


add("read", "a file that is not ready is waited for as long as it says, where nothing limits that", {}, function(s)
  s:plan({ holds = { { "say", 202, { ["retry-after"] = "1" } } } })
  local _, h = s:on(s:client({ idle = 0 }))
  local began = socket.gettime()
  assert.are.equal(WHOLE, sum(assert(h:bytes())))
  assert.is_true(0.9 < socket.gettime() - began)
end)


add("read", "a refusal that says when to ask again is no file that is not ready", {}, function(s)
  s:plan({ holds = { [0] = { "say", 503, { ["retry-after"] = "0" } } } })
  local _, h = s:on(s:client())
  assert.are.equal(503, refused("binary_link_failed", function() return h:bytes() end).status)
  assert.are.same({ s:asks(), 1 }, s:counts())
end)


add("read", "a file that is to be ready at a time is asked for again then", {}, function(s)
  s:plan({ holds = { { "say", 202, { ["retry-after"] = support.http_time(os.time() + 1) } } } })
  local _, h = s:on(s:client())
  assert.are.equal(WHOLE, sum(soon(function() return assert(h:bytes()) end)))
  assert.are.equal("1,1", s:sigs())
end)


add("read", "a file is asked for uncoded, unless the client leaves that to the storage", {}, function(s)
  for _, case in ipairs({ { {}, "identity" }, { { identity = false }, "" } }) do
    s:plan()
    local _, h = s:on(s:client(case[1]))
    assert.are.equal(WHOLE, sum(assert(h:bytes())))
    assert.are.same({ case[2] }, header_of(s:took(), "accept-encoding"))
  end
end)


add("read", "a link that a header states is asked for again in that header", { "again" }, function(s)
  link.with(s.ref, { url = "header:x-take" }, function(by)
    by:plan({ holds = { { "say", 403 } } })
    local _, h = by:on(by:client())
    assert.are.equal(WHOLE, sum(assert(h:bytes())))
    assert.are.equal("1,2", by:sigs())
  end)
end)


add("read", "an answer that no file is read from is let go, whatever the transport leaves open", { "again" },
  function(s)
  local client = s:client()
  local left = link.left(s, client)
  local long = string.rep("x", 200000)
  s:plan({ holds = { { "say", 202, { ["retry-after"] = "0" }, long }, { "say", 403, {}, long } } })
  local _, h = s:on(client)
  assert.are.equal(WHOLE, sum(assert(h:bytes())))
  assert.are.equal("1,1,2", s:sigs())
  s:plan({ holds = { { "signal", { "file" } } } })
  _, h = s:on(client)
  local opts = { signal = s:signal() }
  refused("request_aborted", function() return h:bytes(nil, opts) end)
  assert.are.same({ true, true, true, true }, left)
  -- One that is given beside an error is an answer that the SDK does not read.
  client = s:client()
  left = link.left(s, client, nil, "the cable is out")
  s:plan()
  _, h = s:on(client)
  refused(nil, function() return h:bytes() end, "the cable is out")
  assert.are.same({ true }, left)
end)


add("read", "a digest in a form that is none counts as no digest", { "digest" }, function(s)
  link.with(s.ref, { digest = "link.sum" }, function(by)
    local function read(digest)
      by.states.digest = digest
      by:plan()
      local _, h = by:on(by:client())
      return h:bytes()
    end
    for _, none in ipairs({ string.rep("z", 64), string.rep("-", 43), "sha-256=:" .. string.rep("z", 64) .. ":" }) do
      assert.are.equal(WHOLE, sum(assert(read(none))))
    end
    refused("binary_digest_mismatch", function() return read(string.rep("0", 64)) end)
  end)
end)


add("read", "a link at the API is asked with the headers of the call and the client's own", {}, function(s)
  s.states.url = "/files/take?sig=" .. support.signature("{n}")
  s:plan()
  local _, h = s:on(s:client())
  local mine = { Accept = "audio/wav", ["x-call"] = "c1" }
  assert.are.equal(WHOLE, sum(assert(h:bytes(nil, { headers = mine }))))
  assert.are.same({ Accept = "audio/wav", ["x-call"] = "c1" }, mine)
  local got = s:took()[1].headers
  assert.are.same({ "audio/wav", "c1", support.CANARY }, { got.accept, got["x-call"], got["x-canary"] })
end)


-- Moves the slot's file by a handle of its own, which it answers.
local function moves(s, client, ctrl, file)
  local _, h = s:on(client)
  if s.ref.way == "read" then
    assert.are.equal(WHOLE, sum(done(h:bytes(nil, ctrl))))
  else
    done(h:put(file or FILE, nil, ctrl))
  end
  return h
end


add("read", "a wrapper that builds each request anew leaves the file outside the deadline", { "timeout" }, function(s)
  local client = link.wrapped(s:client(nil, { timeout = { active = true, ms = 300 } }), function(fetch, ctx, url, def)
    return fetch(ctx, url, { method = def.method, headers = def.headers, body = def.body })
  end)
  for _, at in ipairs({ s.far, s.api }) do
    s.states.url = at .. "/files/take?sig=" .. support.signature("{n}")
    s:plan({ holds = { [0] = { "sleep", 0.6 } } })
    moves(s, client)
  end
end)


-- How often each name comes.
local function times(names)
  local out = {}
  for _, name in ipairs(names) do out[name] = (out[name] or 0) + 1 end
  return out
end


add("read", "an operation that goes without a key is asked again without one", { "again" }, function(s)
  s:plan({ holds = { { "say", 403 } } })
  moves(s, s:client())
  local one, two = table.unpack(s:asked())
  assert.are.same(times(one.names), times(two.names))
end)


add("read", "an answer that is a list hands out the link of its first record, and an empty one none", { "again" },
  function(s)
  for _, many in ipairs({ 2, 0 }) do
    local client = s:client()
    local utility = client:get_root_ctx().utility
    local inner = utility.transform_response
    utility.transform_response = function(ctx)
      local one, out = inner(ctx), setmetatable({}, { __jsontype = "array" })
      for at = 1, many do out[at] = one end
      ctx.result.resdata = out
      return out
    end
    s:plan()
    if many == 0 then
      refused("binary_link_missing", function() return moves(s, client) end)
    else
      moves(s, client)
    end
  end
end)


add("read", "an action is asked for its link, whatever its entity holds", { "again" }, function(s)
  local ent, h = s:on(s:client())
  ent:data_set(merged(ent:data_get(), { link = { href = s.far .. "/files/take?sig=" .. support.signature(9),
    ["until"] = "2999-01-01T00:00:00Z" } }))
  assert.are.equal(WHOLE, sum(assert(h:bytes())))
  assert.are.same({ s.ref.kind == "load" and 0 or 1, 1 }, s:counts())
end)


add("read", "each header that a link needs can have a place of its own in the answer", {}, function(s)
  link.with(s.ref, { headers = { ["X-Way"] = "link.method" } }, function(by)
    by.states.method = "GET"
    by:plan()
    moves(by, by:client())
    assert.are.same({ "GET" }, header_of(by:took(), "x-way"))
  end)
end)


add("read", "an error shows no bytes of an answer, nor a place that it names", {}, function(s)
  s:plan({ holds = { [0] = { "say", 500, { ["content-type"] = "application/octet-stream",
    location = s.far .. "/files/other?sig=" .. support.signature(7) }, "BYTES of a take" } } })
  local client = s:client()
  local err = refused("binary_link_failed", function() return moves(s, client) end)
  assert.are.equal(500, err.status)
  for _, hidden in ipairs({ "BYTES", support.signature(7) }) do
    assert.is_false(has_text(hidden, support.quoted(err)), hidden)
  end
end)


add("read", "a save is held to the digest that its link states", { "fs", "resume", "digest" }, function(s)
  link.with(s.ref, { digest = "link.sum" }, function(by)
    for _, case in ipairs({ { FILE }, { string.sub(FILE, 2), "binary_digest_mismatch" } }) do
      by.states.digest = (string.gsub(sha.sha256(case[1]), ".", function(c)
        return string.format("%02x", string.byte(c))
      end))
      by:plan({ holds = { { "cut" } } })
      if case[2] == nil then saved(by) else refused(case[2], function() return saved(by) end) end
      assert.are.equal(2, by:counts()[2])
    end
  end)
end)


add("read", "at the API a link replaces what the client states, and no hosts hold it", {}, function(s)
  s.states = { url = s.api .. "/files/take?sig=" .. support.signature("{n}"), headers = { ["X-Canary"] = "mine" } }
  s:plan()
  moves(s, s:client({ hosts = { "files.example.test" } }))
  local req = s:took()[1]
  assert.are.same({ 1, "mine", "sid=" .. support.CANARY },
    { times(req.names)["x-canary"], req.headers["x-canary"], req.headers.cookie })
end)


add("read", "a link that states a host is asked under that of its URL", {}, function(s)
  s.states.headers = { Host = "other.example.test", ["x-ref"] = "r1" }
  s:plan()
  moves(s, s:client())
  local req = s:took()[1]
  link.bare(req, "x-ref")
  assert.are.equal(s.far, "http://" .. req.headers.host)
end)


-- Where the client's own credential goes, a link's may as well, but not in a header that the
-- client signs.
add("read", "a refusal of the credential that a link states for itself refreshes no token", { "secrets" }, function(s)
  local client = sdk.new(runner.at_path(support.credentialed({ base = s.api, path = { prefix = "", suffix = "" },
    feature = { binary = { active = true }, retry = support.featured("retry") and { active = false } or nil,
      secrets = { active = true, exchange = { active = true, url = s.api .. "/token", statuses = { 401 } } } },
    refresh = "cred-w8Vz4Cs6" })))
  client:direct({ path = "/take" })
  local sent, signed, headers = {}, {}, {}
  for _, req in ipairs(s:asked()) do
    if string.find(req.url, "^/take") then sent = req.headers end
  end
  for _, scheme in pairs(CONFIG.schemes or {}) do
    if type(scheme.hmac) == "table" then signed[ascii.lower(scheme.hmac.header or "")] = true end
  end
  for name, value in pairs(sent) do
    local now = value
    for _, secret in ipairs({ support.BASIC, support.SECRETS[1], support.SECRETS[2] }) do
      now = string.gsub(now, (string.gsub(secret, "%W", "%%%0")), "cred-x9Kd2Lm5")
    end
    if now ~= value and not signed[name] then headers[name] = now end
  end
  if next(headers) == nil then return end
  s.states = { url = s.api .. "/files/take?sig=" .. support.signature("{n}"), headers = headers }
  s:plan({ holds = { [0] = { "say", 401 } } })
  refused("binary_link_expired", function() return moves(s, client) end)
  local took = s:took()
  assert.are.equal(1 + s:asks(), #took)
  for _, req in ipairs(took) do
    for name, value in pairs(headers) do assert.are.equal(value, req.headers[name]) end
  end
  for _, req in ipairs(s:asked()) do assert.is_false(has_text("/token", req.url)) end
end)


add("read", "of an operation's endpoints, the one that states the link is asked", { "again" }, function(s)
  local op, other = CONFIG.entity[s.ref.entity].op[s.ref.op], merged(s.ref.point)
  local points = op.points
  other.links = nil
  op.points = { other, s.ref.point }
  local ok, err = pcall(moves, s, s:client())
  op.points = points
  if not ok then error(err, 0) end
end)


add("read", "a call adds nothing to what it is given, nor to the record and the config it reads", RESUMES, function(s)
  s:plan({ holds = { { "cut" } } })
  local ent, h = s:on(s:client({ attempts = 1 }))
  local given, was = { opts = { keepPartial = true }, ctrl = { headers = {} }, match = ent:match_get(),
    fact = s.facts[1], config = CONFIG }, {}
  for name, value in pairs(given) do was[name] = shown(value) end
  local path = s.dir .. "/own.bin"
  local err = refused("binary_truncated", function() return h:save(path, given.opts, given.ctrl) end)
  given.opts = { resume = err.resume, overwrite = true }
  was.opts = shown(given.opts)
  assert(h:save(path, given.opts, given.ctrl))
  given.match = ent:match_get()
  for name, value in pairs(given) do assert.are.equal(was[name], shown(value), "its " .. name) end
end)


add("read", "in test mode a cut falls in the file, not in the answer that its link came in, and it goes on", RESUMES,
  function(s)
  local last = nil
  local _, h = s:on(s:offline({ body = { cut = { after = 1000 } } }))
  assert(h:save(s.dir .. "/own.bin", nil, { progress = function(report) last = report.attempt end }))
  assert.are.same({ WHOLE, 2 }, { sum(support.slurp(s.dir .. "/own.bin")), last })
end)


add("read", "in test mode the slot is read by a link to no real host, signed for it alone", {}, function(s)
  local client = s:offline()
  local way = assert(moves(s, client):link("read"))
  assert.is_true(has_text(".invalid/", way.url))
  assert.are.same({ "GET", true }, { way.method, way.expires ~= nil })
  assert.are.equal(WHOLE, sum(assert(client.binary.link(way.url):bytes())))
  for was, now in pairs({ ["/p1/"] = "/p2/", ["expires="] = "expires=9" }) do
    local other = string.gsub(way.url, was, now, 1)
    assert.are_not.equal(way.url, other)
    local by = client.binary.link(other)
    assert.are.equal(403, refused("binary_link_expired", function() return by:bytes() end).status)
  end
  assert.are.same({ 0, 0 }, s:counts())
end)


add("read", "in test mode a link ends as a real one does, and its end is worded as the model names it", {}, function(s)
  for path, form in pairs({ ["link.until"] = "^%d%d%d%d%-%d%d%-%d%dT", ["link.expires_in"] = "^%d+$" }) do
    link.with(s.ref, { expires = path }, function(by)
      local record = by:record(by:offline()):data_get()
      assert.is_truthy(string.find(ascii.text(record.link[string.sub(path, 6)]), form), path)
    end)
  end
  local client, clock = s:offline(), helpers.now_ms
  local _, h = s:on(client)
  local url = assert(h:link("read")).url
  helpers.now_ms = function() return 86400000 + clock() end
  local ok, err = pcall(function()
    local by = client.binary.link(url)
    assert.are.equal(403, refused("binary_link_expired", function() return by:bytes() end).status)
    if s:asks() == 0 then
      refused("binary_link_expired", function() return h:bytes() end)
    else
      assert.are.equal(WHOLE, sum(assert(h:bytes())))
    end
  end)
  helpers.now_ms = clock
  if not ok then error(err, 0) end
end)


for _, way in ipairs({ "read", "write" }) do
  add(way, "no stage of a call shows what its link states for itself", { "again" }, function(s)
    s.states.headers = { ["x-part"] = OWN }
    local client, raw = s:client(), 0
    local stages = link.showing(client, OWN)
    link.hooked(client, function(stage, ctx)
      local body = stage == "PreResponse" and ctx.response.body or nil
      if type(body) == "string" and has_text(OWN, body) then raw = raw + 1 end
    end)
    s:plan({ holds = { [2] = { "say", 500 } } })
    moves(s, client)
    refused("binary_link_failed", function() return moves(s, client) end)
    assert.are.same({ {}, 2, { OWN, OWN } }, { stages, raw, header_of(s:took(), "x-part") })
  end)


  add(way, "another place that an answer at a link names is a secret of the whole call, as the link is", { "again" },
    function(s)
    local place, said = s.api .. "/files/" .. support.signature("kept"), nil
    s:plan({ holds = { { "say", 403, { location = place } } } })
    local client = s:client()
    link.hooked(client, function(stage, ctx)
      if stage == "PreDone" then said = client:get_utility().clean(ctx, "at " .. place) end
    end)
    moves(s, client)
    assert.is_false(has_text(support.signature("kept"), said))
  end)


  add(way, "the link to another slot's file, beside this one's, is not taken for it", {}, function(s)
    s.beside = { another = { href = s.far .. "/none" } }
    s:plan()
    support.stating(s.ref, { merged(s.facts[1], { slot = "another", url = "another.href" }), s.facts[1] },
      function() moves(s, s:client()) end)
    local took = s:took()
    assert.are.same({ 1, "/files/take" }, { #took, string.match(took[1].url, "^[^?]*") })
  end)


  add(way, "a link relative to its answer is sought from where a redirect took the request", { "again" }, function(s)
    -- The transport follows a redirect of a GET alone.
    if s.ref.point.method ~= "GET" then return end
    s.states.url = "files/take?sig=" .. support.signature("{n}")
    s:plan({ hands = { { "say", 307, { location = "/record" } } } })
    moves(s, s:client())
    local took = s:took()
    assert.are.same({ 2, 1, "/files/take?sig=" .. support.signature(1) }, { #s:asked(), #took, took[1].url })
  end)


  add(way, "a call is counted once, by a link, as the slot's own operation", { "metrics", "audit" }, function(s)
    local ref, client = s.ref, s:client(nil, { metrics = { active = true }, audit = { active = true } })
    local _, h = s:on(client)
    local metrics, audit, before, new = support.record(client, "metrics"), support.record(client, "audit"), {}, {}
    local count, reads = #((audit or {}).records or {}), way == "read"
    for key in pairs((metrics or {}).ops or {}) do before[key] = true end
    if reads then assert(h:bytes()) else assert(h:put(FILE)) end
    metrics, audit = support.record(client, "metrics"), support.record(client, "audit")
    local op = reads and "load" or support.includes({ "create", "update", "patch" }, ref.op) and ref.op or "update"
    local key = ref.entity .. "." .. op .. (ref.slot == "" and "" or ":" .. ref.slot)
    for name in pairs(metrics.ops) do
      if not before[name] then new[#new + 1] = name end
    end
    assert.are.same({ count + 1, { key } }, { #audit.records, new })
    local of, last = metrics.ops[key], audit.records[#audit.records]
    assert.are.same({ 1, 1, { read = reads and SIZE or 0, written = reads and 0 or SIZE }, { link = 1 } },
      { of.count, of.ok, of.bytes, of.via })
    assert.are.same({ ref.entity, op, "link", SIZE, "ok", 200 },
      { last.entity, last.op, last.via, last.bytes, last.outcome, last.status })
  end)


  add(way, "a refusal is told of in its own words, in whatever coding they come", {}, function(s)
    -- Text that is not coded as it says is told of by its status alone.
    for _, case in ipairs({ { GZIPPED, "The signature does not fit." }, { "no gzip", "403" } }) do
      s:plan({ holds = { [0] = { "say", 403, { ["content-type"] = "text/plain", ["content-encoding"] = "gzip" },
        case[1] } } })
      local client = s:client()
      refused("binary_link_expired", function() return moves(s, client) end, case[2])
    end
  end)


  add(way, "a call that is over, or has failed, leaves neither its context nor its file", {}, function(s)
    local function none() end
    local function streamed(client)
      local _, h = s:on(client)
      drained(done(h:stream()))
    end
    local files = way == "write" and link.sources(s:client(), s.dir, FILE) or { { "bytes()", none } }
    if way == "read" and support.has("stream") then files[2] = { "stream()", none, by = streamed } end
    for _, fails in ipairs({ false, true }) do
      for _, of in ipairs(files) do
        s:plan({ holds = { [0] = fails and { "say", 500 } or nil } })
        local client = s:client()
        local left = link.outliving(client, of[2], function(file)
          local function call()
            if of.by ~= nil then of.by(client) else moves(s, client, nil, file) end
          end
          if fails then refused("binary_link_failed", call) else call() end
        end)
        assert.are.equal(0, left, of[1] .. (fails and " that fails" or ""))
      end
    end
  end)
end


add("write", "a call for a link is filed as what writes the slot, or as what stands for it", {}, function(s)
  local ent = s:on(s:client())
  for _, of in ipairs({ { "patch", "update", "patch" }, { false, "create", "create" }, { false, "load", "update" } }) do
    local slot = { write = of[1] or nil, link = { write = { op = of[2], action = "x" } } }
    local call = assert(BinaryHandle.new(ent, { take = slot }, "take"):_linked("write"))
    assert.are.same({ op = of[3], action = "take" }, call.filed)
  end
end)


add("write", "a write lets go of its file as it ends, before any collection", {}, function(s)
  for _, fails in ipairs({ false, true }) do
    s:plan({ holds = { [0] = fails and { "say", 500 } or nil } })
    local client, seen = s:client(), {}
    link.hooked(client, function(_, ctx) seen[#seen + 1] = transfer.call_transfer(ctx) end)
    local function call() return moves(s, client) end
    if fails then refused("binary_link_failed", call) else call() end
    assert.is_true(#seen > 0)
    for _, moved in ipairs(seen) do assert.is_nil(moved.source) end
  end
end)


for _, words in ipairs({ { "read", "PUT", "read with GET" },
  { "write", "GET", "written with PUT or POST or PATCH" } }) do
  add(words[1], "a link for another method, and a call without one, are told of in words", {}, function(s)
    local ref, client = s.ref, s:client()
    s.states.method = words[2]
    s:plan()
    refused("binary_link_refused", function() return moves(s, client) end,
      "it is for a " .. words[2] .. ", and a file is " .. words[3] .. ".")
    s.states.url = false
    s:plan()
    refused("binary_link_missing", function() return moves(s, client) end, string.match(words[3], "^%a+") ..
      " by a link, and " .. (s:asks() == 1 and "the answer to " or "the record that the entity has from ") .. ref.op ..
      (ref.action == nil and "" or " (" .. ref.action .. ")") .. " holds none at link.href.")
  end)
end


add("write", "no stage of a call shows the form that its link states", { "form", "again" }, function(s)
  s.states.fields = { part = OWN }
  s:plan()
  local client = s:client()
  local stages = link.showing(client, OWN)
  moves(s, client)
  assert.are.same({}, stages)
  assert.is_true(has_text(OWN, s:took()[1].body))
end)


add("read", "in test mode a link comes in a header where the model names one", {}, function(s)
  if s:asks() == 0 then return end
  link.with(s.ref, { url = "header:X-Take" }, function(by)
    local _, h = by:on(by:offline())
    assert.are.equal(WHOLE, sum(assert(h:bytes())))
  end)
end)


add("write", "each thing that holds a file is sent as it is, with its length", {}, function(s)
  local client = s:client()
  local ent, h = s:on(client)
  local function sent(file)
    assert.is_true(ent == assert(h:put(file)), "it answers its entity")
    local took = s:took()
    return took[#took]
  end
  for _, source in ipairs(link.sources(client, s.dir, FILE)) do
    local req = sent(source[2]())
    assert.are.same({ "PUT", WHOLE, source[4] and tostring(SIZE) or nil },
      { req.method, req.sum, req.headers["content-length"] }, source[1])
    link.bare(req, table.unpack(SENT))
    local info = h:info()
    assert.are.same({ SIZE, ETAG, 200 }, { info.size, info.etag, info.status })
  end
  for _, file in ipairs({ "h\u{20ac}llo", "" }) do
    local req = sent(file)
    assert.are.same({ file, ascii.text(#file) }, { req.body, req.headers["content-length"] })
  end
  if support.has("stream") then
    local req = sent(client.binary.stream(link.let(), { size = 0 }))
    assert.are.equal("0", req.headers["content-length"])
  end
end)


add("write", "a file of 64 MB is sent in constant memory", { "stream", "fs" }, function(s)
  local client, path, size = s:client(), s.dir .. "/huge.bin", LinkFar.HUGE
  local by, file = client.binary, assert(io.open(path, "wb"))
  for piece in LinkFar.pieces(size) do file:write(piece) end
  file:close()
  for name, make in pairs({ ["a path"] = function() return by.path(path) end,
    ["a stream of its size"] = function() return by.stream(LinkFar.pieces(size), { size = size }) end,
    ["a stream"] = function() return by.stream(LinkFar.pieces(size)) end }) do
    s:plan()
    local _, h = s:on(client)
    local most = link.held_by(function() assert(h:put(make())) end)
    assert.are.equal(HUGE, s:took()[1].sum, name)
    assert.is_true(most < link.LITTLE, name .. " held " .. most)
  end
end)


add("write", "what is no file, or cannot be sent, is refused before a link is asked for", {}, function(s)
  local client = s:client()
  local _, h = s:on(client)
  refused("binary_source_refused", function() return h:put(nil) end)
  for _, what in ipairs({ 7, {}, { "take" } }) do
    refused("binary_source_refused", function() return h:put(what) end)
  end
  refused("binary_link_refused", function() return h:put(FILE, { digest = "sha-256" }) end)
  if support.has("stream") then
    local spent = client.binary.stream(link.let(FILE))
    spent:open(client:get_root_ctx())
    refused("binary_source_spent", function() return h:put(spent) end)
  end
  assert.are.same({ 0, 0 }, s:counts())
end)


add("write", "a link that is refused is asked for again, with what can be sent again", {}, function(s)
  local client = s:client()
  for _, source in ipairs(link.sources(client, s.dir, FILE)) do
    s:plan({ holds = { { "say", 403 } } })
    local _, h = s:on(client)
    local last = nil
    local function put() return h:put(source[2](), nil, { progress = function(report) last = report end }) end
    if source[3] and s:asks() == 1 then
      assert(put())
      local took = s:took()
      assert.are.same({ "1,2", WHOLE, WHOLE }, { s:sigs(), took[1].sum, took[2].sum }, source[1])
      assert.are.same({ 2, SIZE, "write" }, { last.attempt, last.count, last.direction })
    else
      assert.are.equal(403, refused("binary_link_expired", put).status, source[1])
      assert.are.equal(1, s:counts()[2])
    end
  end
end)


add("write", "a source that fails, or is not as long as it says, ends the call by its own error", { "stream" },
  function(s)
  local client = s:client()
  local _, h = s:on(client)
  local function fails() error("the disk is gone") end
  for _, case in ipairs({ { "failed while it was sent", nil, FILE, FILE, fails },
    { "gave 70000 of the 70009", SIZE + 9, FILE }, { "more than the 69991", SIZE - 9, FILE },
    { "more than the 0", 0, FILE }, { "failed while it was sent", 0, fails } }) do
    s:plan()
    local err = refused("binary_source_refused", function()
      return h:put(client.binary.stream(link.let(table.unpack(case, 3, 5)), { size = case[2] }))
    end, case[1])
    assert.are.equal(-1, err.status)
    assert.is_false(has_text("the disk is gone", support.quoted(err)))
    local took = s:took()
    assert.is_true(case[2] ~= 0 or #took == 0)
    for _, req in ipairs(took) do assert.is_falsy(req.whole, "the far end has it whole") end
  end
end)


add("write", "a stream that declares no bytes and gives some is not sent to the link", { "stream" }, function(s)
  local client, path = s:client(), s.dir .. "/take.wav"
  support.spew(path, FILE)
  local file = assert(io.open(path, "rb"))
  refused("binary_source_refused", function()
    return moves(s, client, nil, client.binary.stream(file, { size = 0 }))
  end)
  assert.are.same({ "closed file", {} }, { io.type(file), s:took() })
end)


add("write", "a file that holds no bytes is opened again for each leg, and goes only while it holds none",
  { "fs", "again" }, function(s)
  local client, path = s:client(), s.dir .. "/take.wav"
  support.spew(path, "")
  s:plan({ holds = { { "say", 403 } } })
  local _, h = s:on(client)
  assert(h:put(client.binary.path(path)))
  assert.are.same({ "0", "0" }, header_of(s:took(), "content-length"))
  s:plan({ holds = { { "say", 403 } } })
  link.wrapped(client, function(fetch, ctx, url, def)
    local res, err = fetch(ctx, url, def)
    if string.sub(url, 1, #s.far) == s.far then support.spew(path, "a take") end
    return res, err
  end)
  refused("binary_source_refused", function() return h:put(client.binary.path(path)) end, "changed size")
  assert.are.equal(1, s:counts()[2])
end)


add("write", "a source that fails says why, whatever the transport says", { "stream" }, function(s)
  local client = s:client(nil, nil, { system = { fetch = link.fetch } })
  local _, h = s:on(client)
  refused("binary_source_refused", function()
    return h:put(client.binary.stream(link.let(string.rep(FILE, 3), function() error("the disk is gone") end),
      { size = 15 * SIZE }))
  end, "failed while it was sent")
end)


add("write", "a storage that answers before it has the whole file is heard", {}, function(s)
  local file, client = string.rep(FILE, 200), s:client()
  s:plan({ holds = { [0] = { "early", 413, { ["content-type"] = "text/plain" }, "too large" } } })
  local _, h = s:on(client)
  local err = refused(nil, function() return h:put(file) end)
  if link.HEARD or err.status ~= -1 then
    assert.are.same({ 413, 1, "binary_link_failed" }, { err.status, s:counts()[2], support.code_of(err) })
    assert.is_truthy(tostring(err):find("too large", 1, true), tostring(err))
  end
  s:plan({ holds = { [0] = { "early", 200 } } })
  _, h = s:on(client)
  local out
  out, err = h:put(file)
  assert.is_true(out ~= nil or not link.HEARD and err.status == -1, tostring(err))
end)


add("write", "a bare stream that fails, or is given up on, as it is read sends nothing", {}, function(s)
  local _, h = s:on(s:client())
  refused(nil, function()
    return h:put(link.let(string.sub(FILE, 1, 9), function() error("the disk is gone", 0) end))
  end, "the disk is gone")
  local reads = 0
  local function long()
    reads = reads + 1
    return reads < 99 and "x" or nil
  end
  refused("request_aborted", function() return h:put(long, nil, { signal = function() return 0 < reads end }) end)
  assert.are.same({ 1, { 0, 0 } }, { reads, s:counts() })
end)


add("write", "the answer to a file is let go, whatever the transport leaves open", {}, function(s)
  s:plan({ holds = { { "say", 403 } } })
  local client, ended = s:client(), { true }
  local left = link.left(s, client, string.rep("x", 200000))
  if s:asks() == 1 then
    moves(s, client)
    ended[2] = true
  else
    refused("binary_link_expired", function() return moves(s, client) end)
  end
  assert.are.same(ended, left)
end)


add("write", "a link at the API is asked for no type, and its own header stands for the client's of that name", {},
  function(s)
  link.with(s.ref, { media = "audio/x-take" }, function(by)
    by.states = { url = "/files/take?sig=" .. support.signature("{n}"), headers = { ["x-tag"] = "link" } }
    by:plan()
    moves(by, by:client(nil, nil, { headers = { ["X-Tag"] = "client" } }))
    local req = by:took()[1]
    assert.are.same({ 1, "link", "audio/x-take" },
      { times(req.names)["x-tag"], req.headers["x-tag"], req.headers["content-type"] })
    assert.are_not.equal("audio/x-take", req.headers.accept)
  end)
end)


-- The file is more than the sockets take at once: its owner keeps one that is read whole.
add("write", "a stream is let go at each end of its call", { "stream" }, function(s)
  local client, path = s:client(), s.dir .. "/long.wav"
  support.spew(path, string.rep(FILE, 250))
  for _, case in ipairs({ { "binary_link_refused", { method = "GET" }, {} },
    { link.HEARD and "binary_link_failed" or nil, {}, { holds = { [0] = { "early", 500 } } } },
    { "request_status", {}, { hands = { [0] = { "say", 500 } } } },
    { nil, {}, { holds = { [0] = { "lose" } } } },
    { "request_aborted", {}, { holds = { [0] = { "bite", { "signal", { "lose" } } } } } } }) do
    if s:asks() == 1 or case[1] ~= "request_status" then
      s.states = case[2]
      s:plan(case[3])
      local _, h = s:on(client)
      local file = assert(io.open(path, "rb"))
      refused(case[1], function() return h:put(client.binary.stream(file), nil, { signal = s:signal() }) end)
      assert.are.equal("closed file", io.type(file), tostring(case[1]))
    end
  end
end)


add("write", "a far end that does not answer, and an answer that is lost, have no status", {}, function(s)
  local client = s:client({ connect = 200, idle = 200 })
  for _, ends in ipairs({ "lose", "wait" }) do
    for _, source in ipairs(link.sources(client, s.dir, FILE)) do
      s:plan({ holds = { [0] = { "read", { ends } } } })
      local _, h = s:on(client)
      local err = refused(ends == "wait" and "timeout" or nil, function() return h:put(source[2]()) end)
      assert.are.same({ -1, 1 }, { err.status, s:counts()[2] }, source[1])
    end
  end
end)


add("write", "a call that is told not to throw answers its entity, and explains what ended it", {}, function(s)
  s:plan({ holds = { [0] = { "say", 500 } } })
  local ent, h = s:on(s:client())
  local explain = {}
  local out, err = h:put(FILE, nil, { throw = false, explain = explain })
  assert.is_true(ent == out and err == nil)
  assert.is_nil(h:info())
  assert.is_not_nil(explain.err)
  assert.is_false(has_text(support.signature(1), shown(explain)))
end)


add("write", "a file that the far end took is there, whatever follows in its answer", {}, function(s)
  s:plan({ holds = { [0] = { "say", 200, { ["content-length"] = "9", etag = ETAG }, "x" } } })
  local client = s:client()
  assert.are.equal(ETAG, soon(function() return moves(s, client) end):info().etag)
end)


add("write", "a file's request is tried again only where that stores it once", { "retry" }, function(s)
  local client = s:client(nil, { retry = { active = true, delay = { min = 1, max = 2 } } })
  for _, method in ipairs({ "PUT", "POST", "PATCH" }) do
    for _, source in ipairs(link.sources(client, s.dir, FILE)) do
      s.states.method = method
      s:plan({ holds = { { "say", 503 } } })
      local _, h = s:on(client)
      local twice = source[3] and method == "PUT"
      local function put() return h:put(source[2]()) end
      if twice then assert(put()) else refused(nil, put) end
      local took = s:took()
      assert.are.same({ twice and 2 or 1, WHOLE }, { #took, took[#took].sum }, method .. " of " .. source[1])
    end
  end
end)


add("write", "a stream that cannot go again is told of with what its request failed of", { "retry", "stream" },
  function(s)
  local client = s:client(nil, { retry = { active = true, delay = { min = 1, max = 2 } } })
  s.states.method = "PUT"
  for why, rule in pairs({ ["failed (status 503)"] = { "say", 503 }, ["failed (closed"] = { "lose" } }) do
    s:plan({ holds = { [0] = rule } })
    local _, h = s:on(client)
    local source = client.binary.stream(link.let(FILE))
    local cause = refused("binary_source_spent", function() return h:put(source) end, why):cause()
    local told = type(cause) == "table" and (cause.msg or "status " .. tostring(cause.status) .. ")") or tostring(cause)
    assert.is_truthy(("failed (" .. told):find(why, 1, true), told)
  end
end)


add("write", "a redirect is followed with the file at the link's own origin, and no other way", {}, function(s)
  local client = s:client()
  for _, case in ipairs({ { 307, "/files/next", "PUT", true }, { 308, "/files/next", "POST", true },
    { 302, "/files/next", "POST" }, { 301, "/files/next", "POST" }, { 307, s.api .. "/files/back", "PUT" } }) do
    s.states.method = case[3]
    s:plan({ holds = { { "say", case[1], { location = case[2] } } } })
    if case[4] then
      moves(s, client)
      local took = s:took()
      assert.are.same({ 2, case[3], WHOLE }, { #took, took[2].method, took[2].sum })
      link.bare(took[2], table.unpack(SENT))
    else
      refused("binary_redirect_refused", function() return moves(s, client) end)
      assert.are.equal(1, s:counts()[2])
    end
  end
end)


-- The parts of a form in their order, each as `name=text`.
local function parts_of(req)
  local edge, out = "--" .. string.match(req.headers["content-type"], 'boundary="?([^"]+)'), {}
  local from = string.find(req.body, edge, 1, true)
  while from ~= nil do
    local ends = string.find(req.body, edge, from + #edge, true)
    if ends == nil then break end
    local head, body = string.match(string.sub(req.body, from + #edge + 2, ends - 3), "^(.-)\r\n\r\n(.*)$")
    out[#out + 1] = string.match(head, 'name="([^"]*)"') .. "=" .. (body == FILE and "the file" or body)
    from = ends
  end
  return out
end


add("write", "a link that states form fields takes the file after them, in a form", { "form" }, function(s)
  s.states.fields = { policy = "cG9saWN5", key = "take/1", size = 7 }
  s:plan()
  local client = s:client()
  for _, source in ipairs(link.sources(client, s.dir, FILE)) do
    local _, h = s:on(client)
    local last = nil
    assert(h:put(source[2](), nil, { progress = function(report) last = report end }))
    local took = s:took()
    local req = took[#took]
    link.bare(req, table.unpack(SENT))
    assert.are.same({ "POST", source[4] and ascii.text(#req.body) or nil },
      { req.method, req.headers["content-length"] }, source[1])
    assert.are.same({ "key=take/1", "policy=cG9saWN5", "size=7", "file=the file" }, parts_of(req), source[1])
    assert.are.same({ SIZE, SIZE }, { last.count, h:info().size })
  end
end)


-- A request that waits for its answer's head runs on until that, and the call no further.
add("write", "a call given up on lets its source go, and ends nothing", {}, function(s)
  local client, sent = s:client(), 0
  for _, source in ipairs(link.sources(client, s.dir, FILE)) do
    s:plan({ holds = { [0] = { "read", { "signal" } } } })
    local _, h = s:on(client)
    soon(function()
      return refused("request_aborted", function() return h:put(source[2](), nil, { signal = s:signal() }) end)
    end)
    assert.are.same({ s:asks(), 1 }, s:counts(), source[1])
  end
  if not support.has("stream") then return end
  s:plan()
  local _, h = s:on(client)
  local function long()
    sent = sent + 1
    return sent < 900 and FILE or nil
  end
  refused("request_aborted", function()
    return h:put(client.binary.stream(long), nil, { signal = function() return 1 < sent end })
  end)
  assert.is_true(sent < 5, "it is read no further")
end)


add("write", "the operation that ends a write is a call of its own, once the file is there", { "end" }, function(s)
  local steps = {}
  local client = link.hooked(s:client(), function(stage)
    if stage == "PrePoint" or stage == "PreDone" then steps[#steps + 1] = stage .. " " .. s:counts()[2] end
  end)
  local ent, h = s:on(client)
  steps = {}
  assert.is_true(ent == assert(h:put(FILE, nil, { headers = { ["x-call"] = "c1" } })))
  assert.are.same({ "PrePoint 0", "PreDone 1", "PrePoint 1", "PreDone 1" }, steps)
  local asked = s:asked()
  assert.are.equal("c1", asked[#asked].headers["x-call"])
  -- Given up on as it is asked for, the file is there and the call is not done.
  s:plan({ hands = { [1 + s:asks()] = { "signal" } } })
  _, h = s:on(client)
  refused("request_aborted", function() return h:put(FILE, nil, { signal = s:signal() }) end)
  assert.are.equal(1, s:counts()[2])
end)


add("write", "in test mode what is put at a link is kept, and is none to read by", {}, function(s)
  local client = s:offline()
  local _, h = s:on(client)
  assert(h:put(link.let("another ", "take")))
  assert.are.equal(12, s:stored(client).size)
  local by = client.binary.link(assert(h:link("write")).url)
  assert.is_true(by == assert(by:put("one more")))
  assert.are.equal(8, s:stored(client).size)
  refused("binary_link_expired", function() return by:bytes() end)
end)


add("write", "in test mode a file in a form is kept without the form", { "form" }, function(s)
  local client = s:offline()
  local _, h = s:on(client)
  local way = assert(h:link("write"))
  assert.are.equal("POST", way.method)
  assert.is_not_nil(way.fields.key)
  assert(h:put(client.binary.bytes("another take", { type = "audio/x-take" })))
  local held = s:stored(client)
  assert.are.same({ 12, "audio/x-take" }, { held.size, held.type })
  local by = client.binary.link(way.url, { method = "POST",
    headers = { ["content-type"] = "multipart/form-data; boundary=x" } })
  assert.are.equal(400, refused(nil, function() return by:put("--x--") end).status)
end)


add("own", "each way of reading gives the file, and a printed link shows nothing", {}, function(s)
  local by = s:client().binary.link(s.url, { headers = { ["X-Ref"] = "r1" } })
  assert.is_true(by:info() == nil and by:token() == nil)
  local ways, took = readings(by, s.dir), s:took()
  for _, text in ipairs({ tostring(by), json.encode(by), json.encode({ by }) }) do
    assert.is_false(has_text("127.0.0.1", text) or has_text(support.signature(""), text), text)
  end
  assert.are.same({ SIZE, "take.bin", { 0, ways } }, { by:info().size, by:info().name, s:counts() })
  for _, req in ipairs(took) do link.bare(req, "x-ref") end
end)


add("own", "each thing that holds a file is sent as the link says, and it answers the link", {}, function(s)
  local client = s:client()
  for _, source in ipairs(link.sources(client, s.dir, FILE)) do
    local by = client.binary.link(s.url, { method = "post", type = "audio/wav" })
    assert.is_true(by == assert(by:put(source[2]())), source[1])
    local took = s:took()
    local req = took[#took]
    assert.are.same({ "POST", source[1] == "typed bytes" and "audio/x-take" or "audio/wav", WHOLE,
      source[4] and tostring(SIZE) or nil },
      { req.method, req.headers["content-type"], req.sum, req.headers["content-length"] }, source[1])
    link.bare(req, table.unpack(SENT))
    assert.are.same({ SIZE, ETAG }, { by:info().size, by:info().etag })
  end
end)


add("own", "a type, a method or an end that is empty is none", {}, function(s)
  local by = s:client().binary.link(s.url, { type = "", method = "", expires = "" })
  assert.are.equal(WHOLE, sum(assert(by:bytes())))
  assert(by:put(FILE))
  local one, two = table.unpack(s:took())
  assert.are.same({ "GET", "PUT", "application/octet-stream" }, { one.method, two.method, two.headers["content-type"] })
end)


-- Its digest is reckoned as it comes, which takes a second or more for each 8 MB.
add("own", "a file of 8 MB is saved in constant memory", { "fs" }, function(s)
  local size = 8 << 20
  s:plan({ holds = { [0] = { "huge", size } } })
  local by, seen = s:client().binary.link(s.url), { size = 0, same = 0 }
  local most = link.held_by(function() assert(by:save(s.dir .. "/huge.bin")) end)
  for piece in io.lines(s.dir .. "/huge.bin", 65536) do LinkFar.count(seen, piece) end
  assert.are.same({ size, size }, { seen.same, seen.size })
  assert.is_true(most < link.LITTLE, "it held " .. most)
end)


add("own", "a file's request is tried again only where that stores it once", { "retry" }, function(s)
  local client = s:client(nil, { retry = { active = true, delay = { min = 1, max = 2 } } })
  for method, many in pairs({ PUT = 2, POST = 1, PATCH = 1 }) do
    s:plan({ holds = { { "say", 503 } } })
    local function put() return client.binary.link(s.url, { method = method }):put(FILE) end
    if many == 2 then assert(put()) else refused(nil, put) end
    assert.are.equal(many, s:counts()[2], method)
  end
end)


add("own", "a link leads to plain http only where that is this machine, from it, or is named", {}, function(s)
  local function why(from, to, hosts)
    return (transfer.link_refusal(s:client({ hosts = hosts or {} }):get_root_ctx(), from, to))
  end
  local api, here = "http://api.example.com/v1", "http://localhost:1/v1"
  local over, named = "another origin is reached only over https", { "files.example.com" }
  assert.are.equal(over, why(api, here))
  assert.are.equal(over, why(here, api))
  assert.is_nil(why(here, "http://127.0.0.1:2/f"))
  assert.is_nil(why(api, "http://api.example.com/f"))
  for _, host in ipairs({ "files", "api" }) do assert.is_nil(why(api, "http://" .. host .. ".example.com/f", named)) end
  assert.is_true(has_text("hosts option", why(api, "https://other.example.com/f", named)))
  assert.are.equal("it leaves https for http", why("https://api.example.com/v1", "http://files.example.com/f", named))
end)


add("own", "an end is a time, in seconds, milliseconds or words, or a number of seconds from now", {}, function()
  local end_of, at = require("feature.binary.plugin.indirect.link_request").end_of, 1767263400000
  for _, text in ipairs({ at, "1767263400000", 1767263400, "1767263400", "2026-01-01T10:30",
    "2026-01-01 10:30:00.000Z", "2026-01-01T12:30:00+02:00", "2026-01-01T12:30+0200",
    "Thu, 01 Jan 2026 10:30:00 GMT" }) do
    assert.are.same({ at = at, lasting = false }, end_of(text), text)
  end
  assert.are.equal(1767225600000, end_of("2026-01-01").at)
  for _, lasts in ipairs({ 60, "60", "0.5" }) do
    local got = end_of(lasts)
    assert.is_true(got.lasting and math.abs(got.at - helpers.now_ms() - 1000 * lasts) < 500, tostring(lasts))
  end
  assert.is_nil(end_of(nil))
  for _, none in ipairs({ "", "soon", "10:30", "2026-13-01", "2026-W01", "9000000000000001", string.rep("9", 5000),
    1 / 0, 0 / 0 }) do
    assert.is_nil(end_of(none), tostring(none))
  end
end)


add("own", "what is no URL of a file, or is over, is refused before a request there", {}, function(s)
  local client = s:client()
  for url, why in pairs({ ["http://localhost:70000/files/take"] = "not a URL", ["file:///files/take"] = "http",
    ["http://localhost:" .. string.rep("9", 5000) .. "/files/take"] = "not a URL",
    [(string.gsub(s.url, "//", "//:pw@", 1))] = "a user name or a password",
    [(string.gsub(s.url, "//", "//me@", 1))] = "a user name" }) do
    refused("binary_link_refused", function() return client.binary.link(url):bytes() end, why)
  end
  for _, over in ipairs({ "2020-01-01", "2020-01-01T10:30" }) do
    refused("binary_link_expired", function() return client.binary.link(s.url, { expires = over }):bytes() end)
  end
  assert.are.same({ 0, 0 }, s:counts())
end)


add("own", "an end is read in each form that a far end writes a time in", {}, function()
  local request = require("feature.binary.plugin.indirect.link_request")
  for _, case in ipairs({ { "2026-08-31T10:00:00Z", "2026-08-31T10:00:00.000Z" },
    { "2026-08-31T10:00:00.25-05:30", "2026-08-31T15:30:00.250Z" },
    { "2026-12-31T23:59:59+02:00", "2026-12-31T21:59:59.000Z" }, { "2000-02-29", "2000-02-29T00:00:00.000Z" },
    { "2100-03-01T00:00", "2100-03-01T00:00:00.000Z" }, { "2026-08-31T24:00:00Z", "2026-09-01T00:00:00.000Z" },
    { "Mon, 31 Aug 2026 10:00:00 GMT", "2026-08-31T10:00:00.000Z" },
    { "Mon Aug 31 10:00:00 2026", "2026-08-31T10:00:00.000Z" }, { "2026-13-01" }, { "2026-00-10" },
    { "2026-08-00" }, { "2026-08-31T25:00:00Z" }, { "2026-08-31T10:60:00Z" }, { "2026-08-31T10:00:61Z" },
    { "2026-08-31T24:00:01Z" }, { "Mon, 31 Foo 2026 10:00:00 GMT" }, { "soon" } }) do
    local text, want = case[1], case[2]
    local ends = request.end_of(text)
    assert.are.equal(want, ends and request.iso_time(ends.at) or nil, text)
  end
end)


add("own", "what a supplied fetch gives that is no answer ends the call, and its refusal is told of in text alone", {},
  function(s)
  local said = {}
  local by = s:client(nil, nil, { system = { fetch = function() return said[1], said[2] end } }).binary.link(s.url)
  local function read() return by:bytes() end
  refused("request_no_response", read)
  said = { "no answer" }
  refused("request_invalid_response", read)
  said = { nil, "the cable is out" }
  refused(nil, read, "the cable is out")
  for kind, quoted in pairs({ ["image/png"] = false, ["text/plain"] = true }) do
    local gone, left = false, { "what it says" }
    said = { { status = 500, headers = { ["content-type"] = kind }, unreadable = true,
      body = function() return table.remove(left) end, cancel = function() gone = true end } }
    assert.are.equal(quoted, has_text("what it says", tostring(refused("binary_link_failed", read))), kind)
    assert.is_true(gone, kind)
  end
end)


add("own", "what the client allows holds it as it holds direct()", {}, function(s)
  for _, allow in ipairs({ { op = { "load" } }, { method = { "PUT" } } }) do
    local client = s:client(nil, nil, { allow = allow })
    local raw = client:direct({ path = "/thing" }).err
    local err = refused(nil, function() return client.binary.link(s.url):bytes() end)
    -- A method that it does not allow is refused before direct() has a request to send.
    local text, code = raw, "direct_allow"
    if type(raw) == "table" then text, code = "ProjectNameSDK: direct: " .. raw.msg, raw.code end
    assert.are.same({ code, text }, { err.code, err.msg })
  end
  assert.are.same({ 0, 0 }, s:counts())
end)


add("own", "at the API it carries what direct() sends, the credential of a provider too", { "secrets" }, function(s)
  local schemes = CONFIG.schemes or {}
  if #schemes == 0 then return end
  local found = { lookup = function() return support.SECRETS[1] end, describe = function() return "the case" end }
  local client = s:client(nil, { secrets = { active = true, providers = { found } } }, { auth = { active = true } })
  client:direct({ path = "/files/take" })
  assert.are.equal(WHOLE, sum(assert(client.binary.link(s.api .. "/files/take"):bytes())))
  -- A signature is of its one request, and the two accept each its own answer.
  local signer, sent = ascii.lower((schemes[1].hmac or {}).header or ""), {}
  for i, req in ipairs(s:took()) do
    sent[i] = { req.url, req.headers[signer] ~= nil, req.headers }
    for _, name in ipairs({ signer, "accept", "accept-encoding", "connection", "te", "user-agent" }) do
      req.headers[name] = nil
    end
  end
  assert.are.equal(2, #sent)
  assert.are.same(sent[1], sent[2])
end)


add("own", "one that is about to end is used to its end", RESUMES, function(s)
  s:plan({ holds = { { "cut" } } })
  assert(s:client().binary.link(s.url, { expires = 1 }):save(s.dir .. "/own.bin"))
  assert.are.same({ WHOLE, "1,1" }, { sum(support.slurp(s.dir .. "/own.bin")), s:sigs() })
end)


add("own", "its first refusal is final, and its error shows none of it", {}, function(s)
  s:plan({ holds = { [0] = { "say", 403, { ["content-type"] = "text/plain" }, "gone: " .. s.url } } })
  local client = s:client()
  local err = refused("binary_link_expired", function() return client.binary.link(s.url):bytes() end, "gone: ")
  assert.are.equal(1, s:counts()[2])
  assert.is_false(has_text(support.signature(1), support.quoted(err) .. support.kept(client)))
end)


-- The SDK's own transport goes by no proxy: one that the program supplies is told of it.
add("own", "a transport of the program's own is told of the proxy at a link, and of no credential", { "proxy" },
  function(s)
  local proxy, told = "http://puser:pw-e2Hc7Dv5@127.0.0.1:9", nil
  local client = s:client(nil, { proxy = { active = true, url = proxy } }, { system = { fetch = function(_, def)
    told = def
    return { status = 200, headers = { ["content-type"] = "application/octet-stream" }, body = FILE }
  end } })
  assert.are.equal(WHOLE, sum(assert(client.binary.link(s.url):bytes())))
  assert.are.equal(proxy, told.proxy)
  for name, value in pairs(told.headers) do
    assert.is_false(has_text("pw-e2Hc7Dv5", value) or has_text("authorization", ascii.lower(name)), name)
  end
end)


add("own", "in test mode what is put at a URL is read there, and is in no slot", {}, function(s)
  local client, url = s:offline(), "https://files.example.test/take?sig=" .. support.signature(1)
  local function by() return client.binary.link(url) end
  assert.are.equal(404, refused(nil, function() return by():bytes() end).status)
  assert(by():put("a take"))
  assert.are.equal("a take", assert(by():bytes()))
  assert.are.same({}, link.mock(client):slots())
  assert.are.same({ 0, 0 }, s:counts())
end)


add("own", "its URL is the one that a browser reads in the same text", {}, function(s)
  local of = s:offline().binary.link
  assert(of("HTTPS://Files.example.test:443/a b/\u{e9}\\take?sig='\"\u{e9}"):put("a take"))
  assert.are.equal("a take", assert(of("https://files.example.test/a%20b/%C3%A9/take?sig=%27%22%C3%A9"):bytes()))
  assert(of("https://files.example.test?sig=1"):put("one"))
  assert.are.equal("one", assert(of("https://files.example.test/?sig=1"):bytes()))
  local err = refused(nil, function() return of("https://files.example.test:80/?sig=1"):bytes() end)
  assert.are.equal(404, err.status)
end)


add("own", "a kept part's token names the link, and goes on by one signed anew", RESUMES, function(s)
  s:plan({ holds = { [0] = { "cut" } } })
  local client, other, path = s:client({ attempts = 1 }), s:client(), s.dir .. "/own.bin"
  local by = client.binary.link(s.url)
  local err = refused("binary_truncated", function() return by:save(path, { keepPartial = true }) end)
  local token = json.decode(shown(by:token()))
  assert.are.equal(s.url, token.url)
  -- A token is kept for later, so its URL is a secret from then on.
  assert.is_false(has_text(support.signature(1),
    support.quoted(err) .. client:get_utility().clean(client:get_root_ctx(), s.url)))
  s:plan()
  local function save(url) return other.binary.link(url):save(path, { resume = token }) end
  refused("binary_resume_invalid", function() return save((string.gsub(s.url, "take", "other"))) end)
  assert(save((string.gsub(s.url, support.signature(1), support.signature(2)))))
  assert.are.equal(WHOLE, sum(support.slurp(path)))
  assert.are.same({ "bytes=1000-69999" }, header_of(s:took(), "range"))
end)


add("own", "the token that an error carries shows no link, and goes on by the same one", RESUMES, function(s)
  s:plan({ holds = { { "cut" } } })
  local client, other, path = s:client({ attempts = 1 }), s:client(), s.dir .. "/own.bin"
  local err = refused("binary_truncated", function()
    return client.binary.link(s.url):save(path, { keepPartial = true })
  end)
  local text = shown(err.resume)
  assert.is_false(has_text(support.signature(1), text))
  assert(other.binary.link(s.url):save(path, { resume = json.decode(text) }))
  assert.are.same({ WHOLE, "1,1" }, { sum(support.slurp(path)), s:sigs() })
end)


-- A slot goes by the links that the model itself states.
local function modelled(s)
  local ref, fact, named = s.ref, s.facts[1], { table.unpack(SENT) }
  moves(s, s:client())
  local req = s:took()[1]
  for _, headers in ipairs({ fact.headers or {}, (fact.send or {}).headers or {} }) do
    for name in pairs(type(headers) == "table" and headers or {}) do named[#named + 1] = ascii.lower(name) end
  end
  link.bare(req, table.unpack(named))
  assert.are.same({ s:asks() + (ref.way == "write" and ref.complete ~= nil and 1 or 0), 1 }, s:counts())
  assert.is_true(ref.way == "read" or has_text(FILE, req.body))
end


-- A slot that its own operation writes up to `max` bytes, and a link beyond.
local function written(ref, max)
  return { action = ref.slot, write = support.direct_ops(ref)[1], max = max,
    link = { write = { op = ref.op, action = ref.action or "", session = { "tus" } } } }
end


local function typed(s)
  local _, h = s:on(s:client(), written(s.ref, 1))
  assert(h:put(FILE))
  local media = support.direct_ways(s.ref.entity, s.ref.slot, "write")[1].media or "*"
  assert.are.equal(has_text("*", media) and "audio/other" or media, s:took()[1].headers["content-type"])
end


local function limited(s)
  local client = s:client()
  for _, max in ipairs({ false, SIZE, SIZE - 1 }) do
    for _, file in ipairs({ function() return FILE end, function() return link.let(FILE) end }) do
      local _, h = s:on(client, written(s.ref, max or nil))
      s:plan()
      assert(h:put(file(), { size = SIZE }))
      assert.are.equal(max == SIZE - 1 and 1 or 0, s:counts()[2])
      if max ~= SIZE - 1 then
        -- A stream of its own is read whole first, so its request states a length.
        assert.is_true(has_text(FILE, s:asked()[1].body))
        assert.are.equal(tostring(#s:asked()[1].body), s:asked()[1].headers["content-length"])
      end
    end
  end
  local none = BinaryHandle.new((s:on(client)), {}, "none")
  for _, call in ipairs({ { "bytes" }, { "put", FILE, { resume = {} } }, { "link", "write" } }) do
    refused("binary_slot_unknown", function() return none[call[1]](none, table.unpack(call, 2)) end)
  end
end


-- The methods of a slot that a link moves, where this SDK cannot use one.
local function off(s)
  local ref = s.ref
  local told = "is " .. (ref.way == "read" and "read" or "written") ..
    " by a link: that needs the binary feature's indirect plugin"
  local calls = ref.way == "write" and { { "put", FILE } } or { { "bytes" }, { "stream" }, { "open" },
    { "pipe", function() end }, { "save", "x" }, { "saveInto", "x" } }
  for _, state in ipairs(support.has("indirect") and { { active = false } } or { { active = false }, {} }) do
    s:plan()
    local client = s:client(state)
    local _, h = support.handle(client, ref)
    for _, call in ipairs(0 < #support.direct_ops(ref) and {} or calls) do
      refused("binary_feature_inactive", function() return h[call[1]](h, table.unpack(call, 2)) end, told)
    end
    refused("binary_feature_inactive", function() return h:link(ref.way) end, "indirect plugin")
    refused("binary_feature_inactive", function() return client.binary.link(s.url) end, "indirect plugin")
    assert.are.same({ 0, 0 }, s:counts())
    local ent, _, data = client[ref.accessor](client), support.needs(ref.point)
    assert(ent[ref.op](ent, data), "the operation itself is there")
  end
end


-- Each slot by what the model states, and the other cases on one slot of each kind.
local function slot_cases(slots)
  local out, seen = {}, {}
  for _, ref in ipairs(slots) do
    local kind = ref.way .. " " .. ref.kind
    local function row(name, more, run)
      out[#out + 1] = { ref.entity .. "." .. ref.op .. ":" .. ref.slot .. " " .. ref.way .. ": " .. name,
        function() link.with(ref, more, run) end }
    end
    if 0 < #support.direct_ops(ref) then
      if ref.way == "write" then
        row("a file without a type has that of its own operation", { media = "audio/other" }, typed)
        row("its own operation takes a file up to the limit of the slot", {}, limited)
      end
    else
      row("its file goes by the link that the model states", nil, modelled)
      for _, case in ipairs(seen[kind] and {} or ALL[ref.way]) do
        if link.able(ref, case.needs) then
          row(case.name, { fields = support.includes(case.needs, "form") and "link.fields" or nil,
            complete = support.includes(case.needs, "end") and ref.complete or nil }, case.run)
        end
      end
      seen[kind] = true
    end
  end
  return out
end


local function off_cases(slots)
  local out = {}
  for _, ref in ipairs(slots) do
    out[#out + 1] = { ref.entity .. "." .. ref.op .. ":" .. ref.slot .. " " .. ref.way .. " names the plugin",
      function() link.with(ref, nil, off) end }
  end
  return out
end


local function own_cases()
  local out = {}
  for _, case in ipairs(ALL.own) do
    if link.able(nil, case.needs) then
      out[#out + 1] = { case.name, function() link.with(nil, nil, case.run) end }
    end
  end
  return out
end


local SLOTS, WITHOUT = support.link_slots(), not support.has("indirect") and link.WITHOUT or nil
link.counted(BUSTED, "indirect", #SLOTS == 0 and "this SDK declares no slot that a link moves" or WITHOUT,
  slot_cases(SLOTS))
-- A link of the caller's own: no operation is behind it.
link.counted(BUSTED, "link", WITHOUT, own_cases())
link.counted(BUSTED, "indirect off", nil, off_cases(SLOTS))

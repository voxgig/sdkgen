-- ProjectName SDK binary feature: upload sessions that a link opens
--
-- What the shared cases cannot say: streams and files on a disk, sockets that are cut or
-- stall, what the HTTP client adds, a call given up on, a call inside another, several
-- endpoints, and what a client or the mock holds of an upload.

local json = require("dkjson")
local support = require("test.feature.binary.binary_support")
local link = require("test.feature.binary.link_support")
local LinkFar = require("test.feature.binary.link_far")
local BinaryHandle = require("utility.codec.handle")
local helpers = require("core.helpers")
local sha = require("utility.sha")

local BUSTED = { describe = describe, it = it, pending = pending, teardown = teardown }
local merged, refused, shown, soon = support.merged, link.refused, support.shown, link.soon
local CONFIG, SIZE, STEP = support.CONFIG, 700000, 327680
local FILE, STEPS = LinkFar.file(SIZE), { session = { chunk = STEP } }
local DIALECTS = { "google", "graph", "ietf", "tus" }
local PLUGIN = { google = "session-google", graph = "session-graph", ietf = "session-rufh", tus = "session-tus" }
-- What the length of an append is a multiple of.
local GRAIN = { google = 262144, graph = 327680, ietf = 1, tus = 1 }
local VENDOR = { google = true, graph = true }
local SENT = { "content-length", "content-type", "content-range", "tus-resumable", "upload-complete",
  "upload-draft-interop-version", "upload-offset" }
-- What a link states for itself is a secret of its call.
local OWN = "own-5Vd8Yq2mHj"
local CASES = {}

-- A case needs plugins, or `again`, and can be about some dialects alone.
local function add(name, needs, run, of)
  CASES[#CASES + 1] = { name = name, needs = needs, run = run, of = of or DIALECTS }
end


-- The slot as its writes go by the link alone.
local function definition(s)
  local ref = s.ref
  local direct = support.direct_ops(ref)[1]
  return { action = ref.slot, write = direct, max = direct ~= nil and 1 or nil,
    link = { write = { op = ref.op, action = ref.action or "", session = { s.dialect } } } }
end


local function opened(s, client) return select(2, s:on(client, definition(s))) end


-- The same, of the record that a token names.
local function again(s, client, token)
  local ent = client[s.ref.accessor](client)
  ent:match_set(token.match)
  return BinaryHandle.new(ent, { [s.ref.slot] = definition(s) }, s.ref.slot)
end


-- A plan with no session, and no link, of before.
local function afresh(s, plan)
  s.before = 0
  s:plan(merged({ afresh = true }, plan))
end


-- The session of the nth link holds the file whole, each byte of it once.
local function whole(s, n)
  local one = s:session(n)
  assert.are.same({ SIZE, SIZE }, { one.size, one.same }, shown(one.took))
  return one.took
end


-- A token as a program keeps it.
local function kept(h) return json.decode(shown(h:token())) end


-- An upload that is given up on as its session has taken an append, and its token.
local function halved(s, h, opts)
  s:plan({ breaks = { { "signal" } } })
  soon(function()
    return refused("request_aborted", function() return h:put(FILE, opts, { signal = s:signal() }) end)
  end)
  s.before = s.before + s:counts()[1]
  s:plan()
  return kept(h)
end


add("each thing that holds a file goes in appends of a stated length, and nothing of the client's with it", {},
  function(s)
  local client = s:client(STEPS)
  for _, source in ipairs(link.sources(client, s.dir, FILE)) do
    local what = source[1]
    afresh(s)
    local ent, h = s:on(client, definition(s))
    if what == "a stream" then
      refused("binary_source_refused", function() return h:put(source[2]()) end)
      -- Only a dialect that can learn the size from the session asks for a link.
      assert.are.same(VENDOR[s.dialect] and { 0, 0 } or { s:asks(), 1 }, s:counts(), what)
    else
      assert.is_true(ent == assert(h:put(source[2]())), what)
      assert.are.equal(3, #whole(s), what)
      local info = h:info()
      assert.are.same({ SIZE, VENDOR[s.dialect] and { id = "far-1", name = "take.bin" } or nil },
        { info.size, info.answer }, what)
      assert.is_nil(h:token())
      for _, req in ipairs(s:took()) do
        link.bare(req, table.unpack(SENT))
        assert.is_true(req.headers["content-length"] ~= nil or support.includes({ "GET", "HEAD" }, req.method), what)
      end
    end
  end
end)


-- A file's digest is reckoned as it goes, in Lua. One beyond a dialect's limit goes without.
add("a large file goes in constant memory, and no more at once than its dialect takes", { "stream", "fs" }, function(s)
  local size, new_hash = s.dialect == "graph" and LinkFar.HUGE or 4 << 20, sha.new_hash
  local function none() return { update = none, copy = none, raw = function() return string.rep("\0", 32) end } end
  local client, path = s:client({ session = { chunk = 2 * size } }), s.dir .. "/huge.bin"
  local by, file = client.binary, assert(io.open(path, "wb"))
  for piece in LinkFar.pieces(size) do file:write(piece) end
  file:close()
  local ways = { ["a path"] = function() return by.path(path) end }
  if s.dialect ~= "graph" then
    ways["a stream of its size"] = function() return by.stream(LinkFar.pieces(size), { size = size }) end
  end
  for name, make in pairs(ways) do
    afresh(s)
    local h = opened(s, client)
    if s.dialect == "graph" then sha.new_hash = none end
    local ok, most = pcall(link.held_by, function() assert(h:put(make())) end)
    sha.new_hash = new_hash
    if not ok then error(most, 0) end
    local one = s:session()
    assert.are.same({ size, size, s.dialect == "graph" and { 62586880, 4521984 } or { size } },
      { one.size, one.same, one.took }, name)
    assert.is_true(most < math.min(link.LITTLE, size // 4), name .. " held " .. most)
  end
end)


add("a stream of no size goes by the one that the option, its token or the session states", { "stream" }, function(s)
  local client = s:client(STEPS)
  local function stream() return client.binary.stream(link.let(FILE)) end
  assert(opened(s, client):put(stream(), { size = SIZE }))
  whole(s)
  afresh(s)
  local token = halved(s, opened(s, client))
  assert(again(s, client, token):put(stream(), { resume = token }))
  whole(s)
  if VENDOR[s.dialect] then return end
  afresh(s, { length = SIZE })
  assert(opened(s, client):put(stream()))
  whole(s)
end)


add("a source that breaks ends the upload by its own error, and another goes on from there", { "stream" }, function(s)
  local client = s:client(STEPS)
  local h = opened(s, client)
  refused("binary_source_refused", function()
    return h:put(client.binary.stream(link.let(string.sub(FILE, 1, 400000),
      function() error("the disk is gone") end), { size = SIZE }))
  end)
  local token, took = kept(h), s:took()
  assert.are.equal(STEP // GRAIN[s.dialect] * GRAIN[s.dialect], token.offset)
  assert.is_falsy(took[#took].whole, "the append that it broke in came cut")
  assert(again(s, client, token):put(FILE, { resume = token }))
  whole(s)
end)


add("a source that breaks says why, whatever the transport says", { "stream" }, function(s)
  local client = s:client(STEPS, nil, { system = { fetch = link.fetch } })
  refused("binary_source_refused", function()
    return opened(s, client):put(client.binary.stream(link.let(string.sub(FILE, 1, 400000),
      function() error("the disk is gone") end), { size = SIZE }))
  end, "failed while it was sent")
end)


add("the JSON of an answer is read where a supplied transport gives that alone", {}, function(s)
  local client = s:client(STEPS, nil, { system = { fetch = function(...)
    local res, err = link.fetch(...)
    if res ~= nil then res.body = nil end
    return res, err
  end } })
  local h = opened(s, client)
  assert(h:put(FILE))
  whole(s)
  assert.are.same({ id = "far-1", name = "take.bin" }, h:info().answer)
end, { "google", "graph" })


add("a stream whose size the option states goes by the link where its operation takes less", { "stream" }, function(s)
  local client, ref = s:client(STEPS), s.ref
  local _, h = s:on(client, { action = ref.slot, write = "update", max = SIZE - 1,
    link = { write = { op = ref.op, action = ref.action or "", session = { s.dialect } } } })
  assert(h:put(client.binary.stream(link.let(FILE)), { size = SIZE }))
  whole(s)
end)


add("a stream that declares no bytes goes as an empty file, and sends no append where it gives some", { "stream" },
  function(s)
  local client, path = s:client(STEPS), s.dir .. "/some.bin"
  support.spew(path, FILE)
  local h, file = opened(s, client), assert(io.open(path, "rb"))
  refused("binary_source_refused", function() return h:put(client.binary.stream(file, { size = 0 })) end)
  assert.are.equal("closed file", io.type(file))
  assert.is_true(#s:took() < 2, "no append goes")
  assert.are.equal(0, (s:session() or { size = 0 }).size)
  if VENDOR[s.dialect] then return end
  h = opened(s, client)
  assert(h:put(client.binary.stream(link.let(), { size = 0 })))
  assert.is_nil(h:token())
end)


add("no stage of an upload shows what the link of its session states for itself", { "again" }, function(s)
  s.states.headers = { ["x-part"] = OWN }
  s:plan()
  local client = s:client(STEPS)
  local stages = link.showing(client, OWN)
  assert(opened(s, client):put(FILE))
  assert.are.same({}, stages)
  for _, req in ipairs(s:took()) do assert.are.equal(OWN, req.headers["x-part"]) end
  whole(s)
end)


add("an upload that is over, or has failed, leaves neither its context nor its file", {}, function(s)
  for _, fails in ipairs({ false, true }) do
    for _, source in ipairs(link.sources(s:client(), s.dir, FILE)) do
      if source[1] ~= "a stream" then
        afresh(s, { breaks = fails and { { "say", 400 } } or nil })
        local client = s:client({ session = { chunk = STEP, attempts = 1 } })
        local left = link.outliving(client, source[2], function(file)
          local h = opened(s, client)
          local function put() return h:put(file) end
          -- A stream gives the bytes of an append once.
          if fails then refused(source[3] and "binary_link_failed" or "binary_source_spent", put) else assert(put()) end
        end)
        assert.are.equal(0, left, source[1] .. (fails and " that fails" or ""))
      end
    end
  end
end)


add("a stream is read once, so what an append loses of it another file has to bring", { "stream" }, function(s)
  local client = s:client(STEPS)
  -- Of the first append its answer is lost, or it says that the session took less.
  for _, loses in ipairs({ { 0, { "lose" } }, { 1000 } }) do
    afresh(s, { keeps = { 1000 }, breaks = { loses[2] } })
    local h = opened(s, client)
    refused("binary_source_spent", function()
      return h:put(client.binary.stream(link.let(FILE), { size = SIZE }))
    end)
    s:plan()
    local token = kept(h)
    assert.are.equal(loses[1], token.offset)
    assert(again(s, client, token):put(FILE, { resume = token }))
    whole(s)
  end
end)


add("what an append is refused with is told of, in the far end's own words", {}, function(s)
  s:plan({ keeps = { 0 }, breaks = { { "say", 400, { ["content-type"] = "application/json" },
    '{"error":"no such take"}' } } })
  local h = opened(s, s:client({ session = { chunk = STEP, attempts = 1 } }))
  assert.are.equal(400, refused("binary_link_failed", function() return h:put(FILE) end, "no such take").status)
end)


add("an append that is refused until a date is made again then", {}, function(s)
  local h = opened(s, s:client({ session = { chunk = STEP }, idle = 5000 }))
  s:plan({ breaks = { { "say", 503, { ["retry-after"] = support.http_time(os.time() + 1) } } } })
  soon(function() return assert(h:put(FILE)) end, 3)
  whole(s)
end)


add("a session that says it is complete before a byte of the call's went is refused", {}, function(s)
  s:plan({ holds = { [0] = { "say", 204, { ["upload-draft-interop-version"] = "11", ["upload-offset"] = 5,
    ["upload-complete"] = "?1" } } } })
  local h = opened(s, s:client(STEPS))
  refused("binary_session_conflict", function() return h:put(FILE) end, "held a whole file")
  assert.is_nil(h:token())
end, { "ietf" })


add("an append whose answer is lost or late, or that is cut in two, goes on from what the session has", {}, function(s)
  local client = s:client({ session = { chunk = STEP }, connect = 400, idle = 400 })
  for _, way in ipairs({ { "lost", { breaks = { { "lose" } } } }, { "late", { breaks = { { "wait" } } } },
    { "cut", { keeps = { 100000 }, breaks = { { "lose" } } } } }) do
    for _, source in ipairs(link.sources(client, s.dir, FILE)) do
      if source[3] then
        afresh(s, way[2])
        assert(opened(s, client):put(source[2]()))
        assert.is_true(3 <= #whole(s), way[1] .. " of " .. source[1])
      end
    end
  end
end)


add("a session that does not answer in time is given up on", {}, function(s)
  s:plan({ holds = { [0] = { "wait" } } })
  local h = opened(s, s:client({ session = { chunk = STEP, attempts = 2 }, connect = 200, idle = 200 }))
  local err = soon(function() return refused("timeout", function() return h:put(FILE) end) end)
  assert.are.equal("connect", err.timeout.kind)
end)


add("a call given up on ends, and leaves what it has to another client", {}, function(s)
  local ends = support.iso_time(os.time() + 3600)
  s.states.expires = ends
  s:plan()
  local token = halved(s, opened(s, s:client(STEPS)))
  assert.are.same({ SIZE, ends }, { token.size, token.expires })
  assert.are.same({ "binary$", "dialect", "entity", "expires", "match", "offset", "sha256", "size", "slot", "url" },
    support.sorted(token))
  assert.is_true(link.has_text(support.signature(1), token.url))
  -- Taken up again, it still ends when its link said.
  token = halved(s, again(s, s:client(STEPS), token), { resume = token })
  assert.are.equal(ends, token.expires)
  local after = again(s, s:client(STEPS), token)
  assert(after:put(FILE, { resume = token }))
  whole(s)
  assert.is_nil(after:token())
  -- As it waits for a refusal's time to pass, and before it begins.
  afresh(s, { keeps = { 0 }, breaks = { { "soon", { "say", 503, { ["retry-after"] = "30" } } } } })
  local h = opened(s, s:client(STEPS))
  soon(function()
    return refused("request_aborted", function() return h:put(FILE, nil, { signal = s:signal() }) end)
  end)
  assert.is_not_nil(h:token())
  afresh(s)
  h = opened(s, s:client(STEPS))
  refused("request_aborted", function() return h:put(FILE, nil, { signal = function() return true end }) end)
  assert.are.same({ 0, 0 }, s:counts())
end)


add("the answers are let go, whatever a transport of the program's own leaves", {}, function(s)
  local client, token = s:client({ session = { chunk = STEP, attempts = 1 } }), nil
  local left, h = link.left(s, client), opened(s, client)
  assert(h:put(FILE, nil, { progress = function() token = token or h:token() end }))
  assert(client.binary.abort(token))
  assert.is_true(3 < #left)
  for _, ended in ipairs(left) do assert.is_true(ended) end
end)


add("an answer is read no further than it has to be, and one that breaks is none the less an answer", {}, function(s)
  s:plan({ breaks = { [3] = { "say", s.dialect == "tus" and 200 or 201, { ["content-length"] = 9,
    ["upload-offset"] = SIZE, ["upload-complete"] = "?1" }, "{}", true } } })
  local h = opened(s, s:client({ session = { chunk = STEP }, idle = 300 }))
  soon(function() return assert(h:put(FILE)) end)
  whole(s)
end)


-- How many entries the plain tables of what a call leaves have.
local function entries(node, seen)
  if type(node) ~= "table" or seen[node] or getmetatable(node) ~= nil then return 0 end
  seen[node] = true
  local many = 0
  for _, value in pairs(node) do many = many + 1 + entries(value, seen) end
  return many
end


add("what an upload leaves on its call does not grow with its appends", {}, function(s)
  local on = {}
  for _, name in ipairs({ "audit", "cache", "clienttrack", "cost", "debug", "idempotency", "metrics", "ratelimit",
    "retry", "telemetry", "timeout" }) do
    if support.featured(name) then on[name] = { active = true } end
  end
  local function leaves(chunk)
    local out = nil
    local client = link.hooked(s:client({ session = { chunk = chunk } }, on), function(stage, ctx)
      if stage == "PreDone" then out = entries(ctx.out, {}) end
    end)
    afresh(s)
    assert(opened(s, client):put(LinkFar.file(40 * 65536)))
    return #s:session().took, out
  end
  local few, less = leaves(4 * STEP)
  local many, more = leaves(STEP)
  assert.is_true(2 * few < many)
  assert.are.equal(less, more)
end)


add("abort() ends the session, and takes its token from every slot that holds it", {}, function(s)
  local client = s:client(STEPS)
  local h = opened(s, client)
  local token = halved(s, h)
  local other = again(s, client, token)
  halved(s, other, { resume = token })
  assert(client.binary.abort(token))
  assert.is_true(s:session().gone)
  assert.is_true(h:token() == nil and other:token() == nil)
  local took = s:took()
  link.bare(took[#took], table.unpack(SENT))
  -- One of no slot is ended as direct() asks, where the client allows that.
  client, token.entity, token.slot = s:client(nil, nil, { allow = { op = { "load" } } }), "link", ""
  local _, err = client.binary.abort(token)
  assert.are.equal(tostring(client:direct({ path = "/thing" }).err), tostring(err))
end)


add("a client holds nothing of an upload that is done, or whose entity is gone", {}, function(s)
  local client, held = s:client(STEPS), {}
  local function open()
    collectgarbage()
    collectgarbage()
    local out = 0
    for _ in pairs(rawget(client, "_binary")._open) do out = out + 1 end
    return out
  end
  for i = 1, 4 do
    s.before = i - 1
    s:plan()
    held[i] = opened(s, client)
    if i % 2 == 0 then assert(held[i]:put(FILE)) else halved(s, held[i]) end
    assert.are.equal(i % 2 == 0, held[i]:token() == nil)
  end
  assert.are.equal(2, open())
  held = nil
  assert.are.equal(0, open())
end)


-- Each waits for its answers, so the one runs as the other is about to append.
add("uploads of one client at once go each by a session of its own, and their tokens can be read", {}, function(s)
  local one, two, mine, other, appends = nil, nil, nil, nil, 0
  local client = link.wrapped(s:client(STEPS), function(fetch, ctx, url, def)
    if (def.transfer or {}).append then appends = appends + 1 end
    if appends == 2 and two ~= nil then
      local now = two
      two = nil
      assert(now:put(FILE))
      mine, other = one:token(), now:token()
    end
    return fetch(ctx, url, def)
  end)
  one = opened(s, client)
  if s:asks() == 0 then s.before = 1 end
  two = opened(s, client)
  assert(one:put(FILE))
  whole(s, 1)
  whole(s, 2)
  if s:asks() == 1 then assert.is_true(link.has_text(support.signature(1), mine.url)) end
  assert.is_nil(other)
end)


add("an upload is one run of the pipeline, and its progress is the file's", {}, function(s)
  local stages, counts = {}, {}
  local h = opened(s, link.hooked(s:client(STEPS), function(stage) stages[#stages + 1] = stage end))
  for i = #stages, 1, -1 do stages[i] = nil end
  assert(h:put(FILE, nil, { progress = function(report) counts[#counts + 1] = report.count end }))
  assert.are.same({ "PrePoint", "PreSpec", "PreRequest", "PreResponse", "PreResult", "PreDone" }, stages)
  for i = 2, #counts do assert.is_true(counts[i - 1] <= counts[i]) end
  assert.are.equal(SIZE, counts[#counts])
end)


add("an upload that goes on needs no route, and takes no other endpoint's session", {}, function(s)
  local ref = s.ref
  local token = halved(s, opened(s, s:client(STEPS)))
  local op, chosen, other = CONFIG.entity[ref.entity].op[ref.op], ref.point.select or {}, nil
  local points = op.points
  for _, dialect in ipairs(DIALECTS) do
    if dialect ~= s.dialect and support.has(PLUGIN[dialect]) then other = other or dialect end
  end
  local ok, err = pcall(function()
    op.points = {}
    for i, name in ipairs({ "quality", "bitrate" }) do
      local exist = { table.unpack(chosen.exist or {}) }
      exist[#exist + 1] = name
      op.points[i] = merged(ref.point, { select = merged(chosen, { exist = exist }) })
    end
    if ref.kind ~= "record" then
      refused("point_no_match", function() return again(s, s:client(STEPS), token):put(FILE) end)
    end
    assert(again(s, s:client(STEPS), token):put(FILE, { resume = token }))
    assert.are.equal(0, s:counts()[1])
    whole(s)
    if ref.kind == "action" and other ~= nil then
      op.points = { ref.point, merged(ref.point, { links = { merged(s.facts[1], { session = other }) },
        select = merged(chosen, { ["$action"] = "other" }) }) }
      s:plan()
      refused("binary_resume_invalid", function()
        return again(s, s:client(), token):put(FILE, { resume = merged(token, { dialect = other }) })
      end)
      assert.are.same({ 0, 0 }, s:counts())
    end
  end)
  op.points = points
  if not ok then error(err, 0) end
end)


add("a request without a body states that length, once", {}, function(s)
  s:plan({ breaks = { { "say", 500 } } })
  local client, said = s:client({ session = { chunk = STEP, attempts = 1 } }), {}
  local h = opened(s, client)
  assert.are.equal(500, refused(nil, function() return h:put(FILE) end).status)
  assert(client.binary.abort(h:token()))
  for i, req in ipairs(s:took()) do
    said[i] = { req.method, req.headers["content-length"], req.headers["transfer-encoding"] }
  end
  assert.are.same({ { "PUT", "0" }, { "PUT", "262144" }, { "DELETE", "0" } }, said)
end, { "google" })


-- The entity tag that the mock gives a file.
local function tag(bytes)
  local hex = string.gsub(sha.sha256(bytes), ".", function(c) return string.format("%02x", string.byte(c)) end)
  return '"' .. string.sub(hex, 1, 32) .. '"'
end


add("in test mode a file goes in a session of the mock's, and one that is ended is gone", {}, function(s)
  local appends = 0
  local client = link.wrapped(s:offline(), function(fetch, ctx, url, def)
    if (def.transfer or {}).append then appends = appends + 1 end
    return fetch(ctx, url, def)
  end)
  local function begun()
    local h = opened(s, client)
    appends = 0
    refused("request_aborted", function()
      return h:put(FILE, { chunk = STEP }, { signal = function() return 1 < appends end })
    end)
    return h, kept(h)
  end
  local h, token = begun()
  assert(h:put(FILE, { resume = token }))
  assert.are.equal(tag(FILE), s:stored(client).etag)
  assert.are.equal(3, appends)
  h, token = begun()
  assert(client.binary.abort(token))
  assert.are.equal(404, refused("binary_session_expired", function()
    return h:put(FILE, { resume = token })
  end).status)
end)


add("in test mode a session is one of the mock's own, and takes each byte once", {}, function(s)
  local first, ended = nil, false
  local client = link.wrapped(s:offline(), function(fetch, ctx, url, def)
    if (def.transfer or {}).append and first ~= nil then
      local run = first
      first = nil
      run()
    end
    return fetch(ctx, url, def)
  end)
  local h = opened(s, client)
  local function put(url, dialect)
    return client.binary.link(url, { session = dialect }):put(FILE, { chunk = STEP })
  end
  local url = assert(h:link("write")).url
  if s.ref.kind ~= "record" then assert.are_not.equal(url, assert(h:link("write")).url) end
  for _, other in ipairs({ "https://files.example.test/take", (string.gsub(url, "%?.*", "")),
    (string.gsub(url, "/p1/", "/p2/")), (string.gsub(url, "expires=", "expires=9", 1)),
    (string.gsub(url, "upload=", "upload=9", 1)) }) do
    local err = refused("binary_session_expired", function() return put(other, s.dialect) end)
    assert.are.equal(404, err.status, other)
  end
  for _, other in ipairs(DIALECTS) do
    if other ~= s.dialect and support.has(PLUGIN[other]) then
      refused("binary_session_expired", function() return put(url, other) end)
    end
  end
  local clock = helpers.now_ms
  helpers.now_ms = function() return 86400000 + clock() end
  local ok, err = pcall(function()
    return refused("binary_session_expired", function() return put(url, s.dialect) end)
  end)
  helpers.now_ms = clock
  assert.are.equal(404, ok and err.status or err)
  -- The one has read that the session holds nothing as the other sends it all.
  first = function() ended = put(url, s.dialect) ~= nil end
  put(url, s.dialect)
  assert.is_true(ended)
  assert.are.equal(tag(FILE), s:stored(client).etag)
  refused(s.dialect == "graph" and "binary_session_expired" or "binary_session_conflict",
    function() return put(url, s.dialect) end)
end)


add("in test mode a session's own answers are whole, whatever the network does to a file", {}, function(s)
  local client = s:offline({ body = { corrupt = { at = 1 } } })
  assert(opened(s, client):put(FILE, { chunk = STEP }))
  assert.are.equal(SIZE, s:stored(client).size)
end)


-- What a far end answers to a read of the offset, to an append, to the last one, to an
-- offset of no size, and to a request to end it.
local ANSWERS = {
  tus = { { 200, { ["upload-offset"] = "0", ["upload-length"] = "10" } }, { 204, { ["upload-offset"] = "5" } },
    { 204, { ["upload-offset"] = "10" } }, { 200, { ["upload-offset"] = "0" } }, { 204, {} } },
  ietf = { { 204, { ["upload-offset"] = "0", ["upload-complete"] = "?0", ["upload-length"] = "10" } },
    { 204, { ["upload-offset"] = "5", ["upload-complete"] = "?0" } },
    { 200, { ["upload-offset"] = "10", ["upload-complete"] = "?1" } },
    { 204, { ["upload-offset"] = "0", ["upload-complete"] = "?0" } }, { 204, {} } },
  google = { { 308, {} }, { 308, { range = "bytes=0-4" } }, { 200, {}, { id = "r1" } }, { 308, {} }, { 499, {} } },
  graph = { { 200, {}, { expirationDateTime = "then", nextExpectedRanges = { "0-" } } },
    { 202, {}, { expirationDateTime = "then", nextExpectedRanges = { "5-" } } }, { 201, {}, { id = "r1" } },
    { 200, {}, { expirationDateTime = "then", nextExpectedRanges = { "0-" } } }, { 204, {} } },
}
local OF_EACH = { tus = { ["tus-resumable"] = "1.0.0" }, ietf = { ["upload-draft-interop-version"] = "11" } }

add("in test mode a session answers as its protocol has it", {}, function(s)
  local plugin = rawget(s:client(), "_binary").plugins[PLUGIN[s.dialect]]
  for i, asked in ipairs({ { "offset", 0, 10 }, { "append", 5, 10 }, { "append", 10, 10 }, { "offset", 0 },
    { "abandon", nil, 10 } }) do
    local got = plugin.link.far.answer({ phase = asked[1], offset = asked[2], size = asked[3],
      complete = asked[2] == 10, record = { id = "r1" }, expires = "then" })
    local want = ANSWERS[s.dialect][i]
    assert.are.same({ want[1], merged(OF_EACH[s.dialect] or {}, want[2]), want[3] },
      { got.status, got.headers or {}, got.json }, tostring(i))
  end
end)


add("a token that no upload wrote is refused before a request goes", {}, function(s)
  local client, url = s:client(STEPS), s.far .. "/files/take?sig=" .. support.signature(1)
  local token = halved(s, opened(s, client))
  local many = string.rep("9", 5000)
  for _, bad in ipairs({ { "user name or a password", { url = (string.gsub(url, "//", "//:pw@", 1)) } },
    { "user name or a password", { url = (string.gsub(url, "//", "//me@", 1)) } }, { "no SHA-256", { sha256 = 7 } },
    { nil, { offset = many } }, { nil, { size = many } } }) do
    refused("binary_resume_invalid", function()
      return again(s, client, token):put(FILE, { resume = merged(token, bad[2]) })
    end, bad[1])
  end
  local own = { ["binary$"] = "session", entity = "link", slot = "", dialect = s.dialect, url = url, match = {},
    size = SIZE, offset = 0 }
  for _, is in ipairs({ { slot = "take" }, { dialect = "zip" }, { entity = "no-such" } }) do
    refused("binary_resume_invalid", function() return client.binary.abort(merged(own, is)) end, "no slot")
  end
  assert.are.same({ 0, 0 }, s:counts())
  assert(client.binary.abort(own))
  assert.is_true(s:session().gone)
end)


add("an answer that is no JSON tells of none", {}, function(s)
  if not VENDOR[s.dialect] then return end
  s:plan({ breaks = { [3] = { "say", s.dialect == "graph" and 200 or 201, {}, "it is there" } } })
  local h = opened(s, s:client(STEPS))
  assert(h:put(FILE))
  assert.are.equal(3, #whole(s))
  assert.is_nil(h:info().answer)
end)


add("an offset of thousands of digits is none", {}, function(s)
  local many = string.rep("9", 5000)
  s:plan({ breaks = { { "say", s.dialect == "google" and 308 or s.dialect == "graph" and 202 or 204,
    { ["upload-offset"] = many, range = "bytes=0-" .. many, ["tus-resumable"] = "1.0.0", ["upload-complete"] = "?0",
      ["content-type"] = "application/json" },
    s.dialect == "graph" and '{"nextExpectedRanges":["' .. many .. '-"]}' or "" } } })
  local out, err = opened(s, s:client(STEPS)):put(FILE)
  -- The session is asked for what it holds, or the call is refused: never an error of Lua's own.
  assert.is_true(out ~= nil and 3 <= #whole(s) or type(err) == "table" and err.is_sdk_error == true, tostring(err))
end)


add("a link of the caller's own opens a session, and its token names it", {}, function(s)
  local url = s.far .. "/files/take?sig=" .. support.signature(1)
  local function by() return s:client(STEPS).binary.link(url, { session = s.dialect }) end
  local token = halved(s, by())
  assert.are.equal(url, token.url)
  local after = by()
  assert.is_true(after == assert(after:put(FILE, { resume = token })))
  whole(s)
  assert.are.same({ 0, SIZE }, { s:counts()[1], after:info().size })
  refused("binary_link_refused", function() return after:bytes() end)
end)


local function modelled(s)
  assert(opened(s, s:client(STEPS)):put(FILE))
  whole(s)
end


local function unplugged(s)
  refused("binary_feature_inactive", function() return opened(s, s:client()):put(FILE) end, PLUGIN[s.dialect])
end


-- Each session that the model states, and the cases in each dialect: all on the first slot,
-- of those that no operation writes itself before any other, and on another kind the first.
local SLOTS, ROWS = {}, {}

local function row(ref, dialect, name, more, run)
  ROWS[#ROWS + 1] = { ref.entity .. "." .. ref.op .. ":" .. ref.slot .. " " .. dialect .. ": " .. name,
    function() link.with(ref, more, run, dialect) end }
end


for _, ref in ipairs(support.link_slots(DIALECTS)) do
  if ref.way == "write" then SLOTS[#SLOTS + 1] = ref end
end
for _, ref in ipairs(SLOTS) do
  for _, fact in ipairs(ref.point.links) do
    if fact.slot == ref.slot and fact.session ~= nil and support.has(PLUGIN[fact.session] or "") then
      row(ref, fact.session, "a file goes by the link that the model itself states", nil, modelled)
    end
  end
end

local firsts, seen = {}, {}
for _, direct in ipairs({ false, true }) do
  for _, ref in ipairs(SLOTS) do
    if (0 < #support.direct_ops(ref)) == direct and not seen[ref.kind] then
      firsts[#firsts + 1], seen[ref.kind] = ref, true
    end
  end
end
for i, ref in ipairs(firsts) do
  for _, dialect in ipairs(DIALECTS) do
    local more = { session = dialect }
    if not support.has(PLUGIN[dialect]) then
      row(ref, dialect, "without its plugin a session is refused by that name", more, unplugged)
    end
    for at, case in ipairs(support.has(PLUGIN[dialect]) and CASES or {}) do
      if (i == 1 or at == 1) and support.includes(case.of, dialect) and link.able(ref, case.needs) then
        row(ref, dialect, case.name, more, case.run)
      end
    end
  end
end

link.counted(BUSTED, "linked sessions", not support.has("indirect") and link.WITHOUT or
  #SLOTS == 0 and "this SDK declares no slot that such a session writes" or nil, ROWS)

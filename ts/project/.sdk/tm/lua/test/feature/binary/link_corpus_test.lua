-- ProjectName SDK binary feature: the shared cases of a file that goes by a link
--
-- A file that goes by a link which an answer hands out, and one sent in an upload
-- session at such a link: calls on a slot's handle.

local json = require("dkjson")
local support = require("test.feature.binary.binary_support")
local corpus = require("test.feature.binary.corpus_support")
local World = require("test.feature.binary.corpus_world")
local _, BinaryHandle = pcall(require, "utility.codec.handle")
local ascii = require("utility.ascii")
local helpers = require("core.helpers")
local vs = require("utility.struct.struct")

local differs, merged, shown = corpus.differs, support.merged, support.shown

local SESSION_PLUGIN = { graph = "session-graph", google = "session-google", ietf = "session-rufh",
  tus = "session-tus" }
local SLOTS = support.link_slots(support.sorted(SESSION_PLUGIN))
-- A link's form takes the encoder that only an SDK with such a body has.
local FORMS = type((support.PROBE:get_utility().codec or {}).multipart) == "function"


local function keyed(ref, op, action)
  return ref.entity .. "." .. (op or "") .. ((action or "") == "" and "" or ":" .. action)
end


-- What the words of a case stand for: `#FAR` for an origin and `#FARHOST` for its host,
-- `#SLOTOP` for the key of the slot's own operation, `#LINKOP` for that of the one that
-- hands its link out, and `#ENDOP` for that of the one that completes a write.
local function words_of(ref, origin)
  local words, ends = {}, ref.complete or {}
  for name, url in pairs(origin) do
    words[ascii.upper(name)] = url
    words[ascii.upper(name) .. "HOST"] = string.match(url, "^[^:]+://([^/:?#]+)")
  end
  local writes = support.includes({ "create", "update", "patch" }, ref.op) and ref.op or "update"
  words.SLOTOP = keyed(ref, ref.way == "read" and "load" or writes, ref.slot)
  words.LINKOP = keyed(ref, ref.op, ref.action)
  words.ENDOP = keyed(ref, ends.op, ends.action)
  return words
end


-- The slot that a case runs on: the first of its kind, by default of one whose link can be
-- asked for again, which no operation moves the bytes of. `apart` says whether its own
-- operation has another key than the one that hands out its link.
local function slot_of(want)
  for _, ref in ipairs(SLOTS) do
    local words = words_of(ref, {})
    if want.way == ref.way
      and (want.kind == nil and ref.kind ~= "record" or want.kind == ref.kind)
      and (want.method == nil or want.method == ref.point.method)
      and (want.direct ~= nil) == (0 < #support.direct_ops(ref))
      and (want.complete ~= true or ref.complete ~= nil)
      and (want.form ~= true or FORMS)
      and (want.apart == nil or want.apart == (words.SLOTOP ~= words.LINKOP)) then
      return ref
    end
  end
  return nil
end


local function missing(kase)
  local want = kase.slot
  return corpus.lacks_of(kase, "indirect", SESSION_PLUGIN[want.session]) or
    (slot_of(want) == nil and "a slot like " .. shown(want) or nil) or
    (corpus.is_late(kase) and "a supplied transport that a limit can interrupt" or nil)
end


-- A case runs on a slot of this SDK, with what the model is to say of its links. `links`
-- is how many the API gave, and `url` the URL of the last.
local LinkWorld = World.extend()


-- The point that a request calls: of the link, of a completion, or of the slot's own operation.
function LinkWorld:point_of(which)
  local ref = self.ref
  if which == nil or which == "link" then return ref.point end
  if which == "complete" then return support.completing(ref) end
  for _, point in ipairs(support.CONFIG.entity[ref.entity].op[support.direct_ops(ref)[1]].points) do
    if ref.slot == (support.action_of(point) or "") then return point end
  end
end


-- A link's URL as it is sent: '' where it is none.
local function absolute(url, base)
  if type(url) ~= "string" then return "" end
  local origin, path = string.match(base, "^(%a+://[^/?#]+)([^?#]*)")
  local whole = url
  if string.sub(url, 1, 2) == "//" then whole = string.match(origin, "^%a+:") .. url
  elseif string.sub(url, 1, 1) == "/" then whole = origin .. url
  elseif string.sub(url, 1, 1) == "?" then whole = origin .. path .. url
  elseif string.find(url, "^%a[%w+.-]*:") == nil then whole = origin .. string.match(path, "^(.*/)") .. url end
  return string.find(whole, "^%a+://[^/?#]+$") ~= nil and whole .. "/" or whole
end


-- What the API answers with a record: the case's own, and in it each part of a link where
-- the model says that it stands, as the operation's answer holds it.
function LinkWorld:reply(want, res, got)
  if res.link == nil and res.record == nil then return res end
  local ref, point, headers = self.ref, self:point_of(want.op), {}
  local record = merged(support.needs(point), { id = "p1" }, res.record)
  if res.link ~= nil then
    self.links = self.links + 1
    local parts = merged({ url = self.kase.origin.far .. "/files/take?sig=" .. support.signature(self.links) },
      res.link)
    self.url = absolute(parts.url, got.url)
    headers = support.linked(record, self.facts[1], parts)
  end
  local listed = ref.op == "list" and point == ref.point
  return merged(corpus.recorded(point, listed and { record } or record, headers), { status = res.status })
end


local function split(path)
  local out = {}
  for part in string.gmatch(path .. "/", "([^/]*)/") do out[#out + 1] = part end
  return out
end


-- Holds a request against the one expected, and says whether it leaves the API's origin.
function LinkWorld:check(want, got)
  local api = self.kase.origin.api .. "/"
  if want.to == "api" and want.url == nil and want.op ~= "file" then
    local point = self:point_of(want.op)
    local path = split(string.match(string.sub(got.url, #api + 1), "^[^?]*"))
    local same = string.sub(got.url, 1, #api) == api and #path == #point.parts
    for i, part in ipairs(point.parts) do
      same = same and (string.sub(part, 1, 1) == "{" or part == path[i])
    end
    if not same then self:note("wire", "it goes to " .. got.url .. ", not to " .. table.concat(point.parts, "/")) end
    self:note("wire", differs(got.method, want.method or point.method, "its method"))
  else
    self:note("wire", differs(got.url, want.url or self.url, "its url"))
    if want.method ~= nil then self:note("wire", differs(got.method, want.method, "its method")) end
  end
  local bare = want.to ~= "api"
  if want.bare ~= nil then bare = want.bare end
  local body = want.body or (bare and "" or "#ANY")
  if body ~= "#ANY" and got.body ~= self:bytes_of(body) then
    self:note("wire", "its body of " .. #got.body .. " byte(s) is not " .. shown(body))
  end
  return bare
end


-- In test mode a mock holds a record of the slot's entity, and a file in the slot.
function LinkWorld:mocked(one)
  local ref, file, out = self.ref, one.file, merged(one)
  local function at(held) return { [ref.entity] = { p1 = held } } end
  out.file, out.record = nil, nil
  out.entity = at(merged(support.needs(ref.point), one.record))
  out.binary = file == nil and {} or at({ [ref.slot == "" and "$body" or ref.slot] =
    { type = file.type, data = self:bytes_of(file.body) } })
  return out
end


-- The entity is one that names its record: that of a token, where there is one.
function LinkWorld:start()
  local ref, token = self.ref, self.held
  self.handle = nil
  self.ent = self.client[ref.accessor](self.client)
  if token ~= nil then
    self.ent:match_set(token.match or {})
  elseif ref.kind ~= "record" then
    self.ent:data_set(support.held(ref))
    self.ent:match_set(support.held(ref))
  end
end


-- The handle that a step calls: a link of the caller's own, by default the last, or the
-- slot by its link alone, but where the case is about one that an operation writes as well.
function LinkWorld:handle_of(step)
  local ref, want = self.ref, self.kase.slot
  if step.own ~= nil then
    local opts = merged(step.own)
    self.url, opts.url = opts.url or self.url, nil
    return self.client.binary.link(self.url, opts)
  end
  local slot = { action = ref.slot, link = {} }
  for _, fact in ipairs(self.facts) do
    slot.link[fact.dir] = { op = ref.op, action = ref.action or "", session = want.session and { want.session } }
  end
  if want.direct ~= nil then slot[ref.way], slot.max = support.direct_ops(ref)[1], want.direct end
  return BinaryHandle.new(self.ent, { [ref.slot] = slot }, ref.slot)
end


function LinkWorld:call(step, ctrl)
  local what, source, opts = step["do"], step.source, step.opts
  -- The last token, or else the last link's URL.
  local token = corpus.changed(merged({ url = self.url }, self.held), step.token or {})
  if what == "abort" then return self.client.binary.abort(token, ctrl) end
  if what == "call" then
    local _, data = support.needs(self.ref.point)
    local answered, err = self.ent[self.ref.op](self.ent, data, ctrl)
    if err ~= nil then return nil, err end
    self.ent = self.ref.op == "list" and answered[1] or answered
    return nil
  end
  local handle = self:handle_of(step)
  self.handle = handle
  if what == "link" then
    local link, err = handle:link(self.ref.way, opts, ctrl)
    if link ~= nil then self.url = link.url end
    return link, err
  end
  if what ~= "put" then return handle:bytes(opts, ctrl) end
  local given = self:bytes_of(source or {})
  if type(source) == "table" and source.type ~= nil then
    given = self.client.binary.bytes(given, { type = source.type })
  end
  return handle:put(given, step.token ~= nil and merged(opts, { resume = token }) or opts, ctrl)
end


function LinkWorld:token() return self.handle ~= nil and self.handle:token() or nil end


function LinkWorld:outcome(out, got, token)
  local found = {}
  local held = { link = got, token = token, info = self.handle ~= nil and self.handle:info() or nil,
    record = self.ent:data_get() }
  for _, name in ipairs({ "info", "link", "record", "token" }) do
    if out[name] ~= nil then differs(held[name], out[name], name, found) end
  end
  if out.bytes ~= nil and got ~= self:bytes_of(out.bytes) then
    found[#found + 1] = "the " .. #(got or "") .. " byte(s) read are not " .. shown(out.bytes)
  end
  return found
end


local function run(raw)
  local origin = merged(corpus.ORIGIN, raw.origin)
  local ref = slot_of(raw.slot)
  local now = math.ceil(helpers.now_ms() / 1000)
  local kase = merged(corpus.filled_in(raw, now, words_of(ref, origin)), { origin = origin })
  local facts, given = {}, kase.fact or {}
  for _, fact in ipairs(next(given) ~= nil and vs.islist(given) and given or { given }) do
    fact = merged({ url = "link.href", slot = ref.slot, dir = ref.way, session = kase.slot.session,
      complete = kase.slot.complete == true and ref.complete or nil }, fact)
    for name, value in pairs(fact) do
      if value == json.null then fact[name] = nil end
    end
    facts[#facts + 1] = fact
  end
  return support.stating(ref, facts, function()
    return LinkWorld:new(kase, { ref = ref, facts = facts, links = 0 }):run()
  end)
end


local CORPUS = corpus.corpus()
local BUSTED = { describe = describe, it = it, pending = pending, teardown = teardown, assert = assert }
for _, name in ipairs({ "link", "session" }) do
  corpus.run_section(BUSTED, CORPUS[name], name, missing, run)
end

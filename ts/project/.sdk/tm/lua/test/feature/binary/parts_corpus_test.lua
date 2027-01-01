-- ProjectName SDK binary feature: the shared cases of a file that an entity sends in numbered parts
--
-- Each runs on every upload of this SDK that it is for, with what it states in place of
-- the model's facts.

local json = require("dkjson")
local support = require("test.feature.binary.binary_support")
local corpus = require("test.feature.binary.corpus_support")
local uploads = require("test.feature.binary.parts_uploads")
local World = require("test.feature.binary.corpus_world")
local ascii = require("utility.ascii")
local helpers = require("core.helpers")

local changed, differs = corpus.changed, corpus.differs
local merged, place, shown = support.merged, support.place, support.shown
local NULL = json.null


local function listed()
  return setmetatable({}, { __jsontype = "array" })
end


-- A case on one upload. `uploads` is how many the API has opened, `records` its record of each
-- by its key, and `record` that of the one which the entity stands for. `entries` is what a
-- completion is to list of each part, `asked` how many parts were asked for, and `url` the
-- link of the last. `before` is what the upload's entity held before a send, and `made`
-- what it is to hold, or answer, after it.
local PartsWorld = World.extend()


function PartsWorld.on(kase, entity)
  return PartsWorld:new(kase, { entity = entity, opening = uploads.opening_of(entity, kase), uploads = 0,
    open = uploads.HASHES and uploads.kind_of(entity).bytes == "form", records = {}, entries = {}, asked = 0,
    url = "" })
end


function PartsWorld:facts() return uploads.facts_of(self.entity) end


function PartsWorld:values(n) return uploads.values_of(self.entity, self.kase, n) end


local function named_in(point, kind, name)
  for _, arg in ipairs((point.args or {})[kind] or {}) do
    if arg.name == name then return arg.orig or name end
  end
  return nil
end


function PartsWorld:check(want, got)
  local role = want.op == "ask" and "part" or want.op
  local n = want.part or #self.kase.file.parts
  local values = self:values(n)
  local function is_part(bytes)
    if bytes ~= self:bytes_of({ from = values.offset, size = values.size }) then
      self:note("wire", "its " .. #bytes .. " byte(s) are not part " .. n)
    end
  end
  if role == "leg" then
    self:note("wire", differs(got, { url = self.url, method = "PUT" }, "it"))
    is_part(got.body)
    return true
  end
  local args = uploads.args_of(self, role, n)
  local point = uploads.point_of(self, role, args) or {}
  local url, query = string.match(got.url, "^([^?]*)%??(.*)$")
  self:note("wire", differs({ method = got.method, url = url },
    { method = point.method, url = uploads.addressed(point, args) }, "it"))

  local bytes = self:facts().part.bytes
  if want.op == "part" then is_part(bytes.kind == "raw" and got.body or uploads.file_in(got.body, bytes.field)) end
  local typed = got.body ~= "" and string.find(got.headers["content-type"] or "", "^application/json") ~= nil
  local sent, asked = typed and json.decode(got.body, 1, NULL) or {}, uploads.searched(query)
  for _, name in ipairs(support.sorted(args)) do
    if not support.includes(point.parts or {}, "{" .. name .. "}") then
      local wanted, is = args[name], sent[name]
      local at, header = named_in(point, "query", name), named_in(point, "header", name)
      if at ~= nil then is = asked[at] elseif header ~= nil then is = got.headers[ascii.lower(header)] end
      if at ~= nil or header ~= nil then wanted = ascii.text(wanted) end
      if args[name] == "#ANY" and is == nil or args[name] ~= "#ANY" and shown(is) ~= shown(wanted) then
        self:note("wire", "its " .. name .. " is " .. shown(is) .. ", not " .. shown(wanted))
      end
    end
  end
  return false
end


-- The headers that state a part's tag, which the completion is to list.
function PartsWorld:tags(n)
  local out = {}
  for _, path in ipairs(uploads.texts_of((self:facts().complete or {}).item)) do
    if string.sub(path, 1, 7) == "header:" then out[string.sub(path, 8)] = '"tag-' .. n .. '"' end
  end
  return out
end


-- What the API answers, where the case does not say it: a part with values for the
-- completion to list, which a link's bytes are answered with in part.
function PartsWorld:reply(req, res)
  local given, entity, kase = res.record, self.entity, self.kase
  if given == nil and (res.status ~= nil or res.body ~= nil) then return res end
  if req.op == "leg" then return { headers = self:tags(self.asked) } end
  local role = req.op == "ask" and "part" or req.op
  local _, field = uploads.key_of(entity)
  local point = uploads.point_of(self, role,
    role == "open" and self.opening or uploads.args_of(self, role, req.part or 0))
  if role == "part" then return self:part_reply(req, point) end
  if role == "open" then
    self.uploads, self.entries, self.made = self.uploads + 1, {}, nil
    self.record = uploads.record_of(entity, kase, "up-" .. self.uploads, given)
  elseif role == "load" then
    self.record = merged(self.opening, uploads.record_of(entity, kase, self.record[field], given))
  elseif role == "complete" then
    local other = self:facts().complete.entity
    local made = self.record
    if other ~= nil then made = { [select(2, uploads.key_of(other))] = "made-1" } end
    self.made = changed(merged(made, { title = "finished" }), given or {})
    return merged(res, corpus.recorded(point, self.made, res.headers))
  end
  return corpus.recorded(point, role == "held" and (given or self:held_parts(res.parts)) or self.record, res.headers)
end


-- The API lists its parts in records of its own, with their tags bare of quotes. It
-- gives the number of each only where the completion lists nothing.
function PartsWorld:held_parts(parts)
  local out, lists = listed(), (self:facts().complete or {}).list ~= nil
  local function bare(value) return type(value) == "string" and string.match(value, '^"(.*)"$') or value end
  for _, n in ipairs(parts) do
    local entry, record = self.entries[n + 1], {}
    if not lists then
      record.no = self:values(n).number
    elseif type(entry) ~= "table" then
      record.tag = bare(entry)
    else
      for name, value in pairs(entry) do record[name] = bare(value) end
    end
    out[#out + 1] = record
  end
  return out
end


function PartsWorld:part_reply(req, point)
  local part, complete, n = self:facts().part, self:facts().complete, self.asked + 1
  local item, ends = (complete or {}).item, complete == nil and part.entity == nil
  self.asked = n
  local record = merged(ends and self.record or { id = "part-" .. n }, { note = "n" .. n })
  for _, path in ipairs(uploads.texts_of(item)) do
    if string.find(path, "[{:]") == nil and path ~= "id" then place(record, path, "value-" .. n) end
  end
  local headers, values = self:tags(n), self:values(req.part)
  local function at(path)
    local header = string.match(path, "^header:(.*)$")
    if header ~= nil then return headers[header] end
    return uploads.value_of(path, values, record)
  end
  local entry = item == nil and merged(record) or type(item) == "string" and at(item) or {}
  for name, path in pairs(type(item) == "table" and item or {}) do entry[name] = at(path) end
  self.entries[req.part + 1] = entry
  if ends then self.made = record end
  if req.op == "ask" then
    for _, fact in ipairs(point.links) do
      if fact.dir == "write" and fact.slot == part.bytes.slot then
        self.url = corpus.ORIGIN.far .. "/parts/" .. n .. "?sig=" .. support.signature(n)
        place(record, fact.url, self.url)
        if fact.expires ~= nil then place(record, fact.expires, support.iso_time(os.time() + 3600)) end
        break
      end
    end
  end
  return corpus.recorded(point, record, headers)
end


-- A new client's entity stands for the upload that there is.
function PartsWorld:start()
  self.ent = uploads.entity_of(self.client, self.entity)
  if self.record ~= nil then self.ent:data_set(merged(self.opening, self.record)) end
end


-- In test mode a mock holds records of each entity that an upload's file can go to.
function PartsWorld:mocked(one)
  local out, facts = merged(one, { entity = {} }), self:facts()
  for _, other in ipairs(one.empty ~= true and { facts.complete or {}, facts.slot or {} } or {}) do
    if other.entity ~= nil then out.entity[other.entity] = { p1 = {}, p2 = {} } end
  end
  out.empty = nil
  return out
end


function PartsWorld:named(names, more)
  local out = {}
  for _, name in ipairs(names) do out[name] = self.opening[name] end
  return merged(out, more)
end


function PartsWorld:call(step, ctrl)
  local what, ent, abort = step["do"], self.ent, self:facts().abort
  local name, field = uploads.key_of(self.entity)
  self.before = nil
  if what == "open" then
    self.record = nil
    local _, err = ent:create(changed(self.opening, step.give or {}), ctrl)
    if err ~= nil then return nil, err end
    self.record = self.record or ent:data_get()
    self.records[ascii.text(self.record[field])] = self.record
    return nil
  end
  -- A step can name another upload, by what it loads or by its match.
  local key = merged(step.give, step.match)[name]
  if key ~= nil then self.record = merged(self.records[ascii.text(key)], { [field] = key }) end
  if what == "load" then
    local args = self:named(uploads.arguments_for(self.entity, "load"), { [name] = self.record[field] })
    return nil, select(2, ent:load(merged(args, step.give), ctrl))
  elseif what == "give up" then
    return ent[abort.op](ent, self:named(abort.args or {}, { ["$action"] = abort.action }), ctrl)
  elseif what == "abort" then
    return self.client.binary.abort(self.held, ctrl)
  end
  if step.token ~= nil then
    local err
    self.ent, err = uploads.entity_of(self.client, self.entity):resume(changed(self.held, step.token))
    if err ~= nil then
      self.ent = ent
      return nil, err
    end
    ent = self.ent
  end
  if step.match ~= nil then ent:match_set(merged(self.opening, ent:match_get(), step.match)) end
  if step.data ~= nil then ent:data_set(changed(ent:data_get(), step.data)) end
  return self:send_file(step, ctrl)
end


-- A link is asked for each part before its bytes go, and nothing completes an upload
-- that its last part ends.
function PartsWorld:send_file(step, ctrl)
  local facts, file, wire = self:facts(), self.kase.file, {}
  local linked = facts.part.bytes.kind == "link"
  file.parts = step.parts or file.parts
  for _, one in ipairs(self.wire) do
    local op, leg = one.req.op, { req = { op = "leg", part = one.req.part,
      headers = { ["content-type"] = "#ANY" } }, res = one.res }
    if linked and op == "part" then wire[#wire + 1] = { req = merged(one.req, { op = "ask" }) } end
    if op == "leg" or linked and op == "part" then
      wire[#wire + 1] = leg
    elseif op ~= "complete" or facts.complete ~= nil then
      wire[#wire + 1] = { req = merged(one.req, { op = not linked and op == "ask" and "part" or op }), res = one.res }
    end
  end
  self.wire = wire
  local held, source = self.ent:data_get(), step.source or {}
  local bytes = self:bytes_of(merged({ size = file.size }, source))
  if source.name ~= nil then bytes = self.client.binary.bytes(bytes, { name = source.name, type = source.type }) end
  local answer, err = self.ent:send(bytes, step.opts, ctrl)
  if err == nil then self.before = held end
  return answer, err
end


function PartsWorld:token() return (self.ent:token()) end


-- What send() leaves: the token, the entity that it answers, and in test mode the file.
function PartsWorld:outcome(out, got, token)
  local facts, file, before, ent = self:facts(), self.kase.file, self.before, self.ent
  local complete, found = facts.complete or {}, out.token ~= nil and differs(token, out.token, "the token") or {}
  local function is(what, value, want)
    if shown(value) == shown(want) then return end
    found[#found + 1] = what .. " is " .. shown(value) .. ", not " .. shown(want)
  end
  if type(out.token) == "table" and out.token.offset ~= nil and next(self.entries) ~= nil then
    local went = listed()
    for at = 1, #file.parts do
      if self:values(at - 1).offset < token.offset or file.size == 0 then went[#went + 1] = self.entries[at] end
    end
    is("what the token lists", token.parts, complete.list ~= nil and 0 < #went and went or nil)
  end
  if before ~= nil then
    local other, record, _, field = complete.entity, got:data_get(), uploads.key_of(self.entity)
    is("the entity that send() answers", got:get_name(), other or self.entity)
    if other ~= nil then is("the record of the upload", ent:data_get(), before)
    elseif got ~= ent then found[#found + 1] = "send() does not answer its own entity" end
    -- The entity keeps its record where nothing that it sends answers one.
    local own = other ~= nil and record or facts.complete == nil and facts.part.entity ~= nil and before
      or self.records[ascii.text(record[field])]
    if out.made ~= nil then is("the key of the file", record[select(2, uploads.key_of(other or self.entity))], out.made)
    else is("the record of the file", record, changed(nil, self.made or own)) end
  end
  if out.slot ~= nil then
    local slot, want = facts.slot or {}, merged(out.slot ~= NULL and out.slot or nil)
    local of, id, mock = slot.entity or self.entity, want.id, nil
    for _, one in ipairs(self.client.features) do mock = one.name == "test" and one or mock end
    if id == nil then id = of == self.entity and ent:data_get()[select(2, uploads.key_of(of))] or "p1" end
    local held = ((mock:slots()[of] or {})[id] or {})[slot.action or ""]
    want.id = nil
    is("the file in the slot", held ~= nil, out.slot ~= NULL)
    differs(held, want, "the file in the slot", found)
  end
  return found
end


local function missing(kase)
  return corpus.lacks_of(kase, "session-parts") or
    (#uploads.uploads_for(kase) == 0 and "an upload like " .. shown(kase.upload or {}) or nil)
end


local function run(raw)
  local found, stated = {}, corpus.filled_in(raw, 0, {})
  for _, entity in ipairs(uploads.uploads_for(stated)) do
    for _, what in ipairs(uploads.stating(entity, stated, function()
      local now, words = math.ceil(helpers.now_ms() / 1000), uploads.words_of(entity)
      return PartsWorld.on(merged(corpus.filled_in(raw, now, words), { origin = corpus.ORIGIN }), entity):run()
    end)) do
      found[#found + 1] = what .. " (" .. entity .. ")"
    end
  end
  return found
end


corpus.run_section({ describe = describe, it = it, pending = pending, teardown = teardown, assert = assert },
  corpus.corpus().parts, "parts", missing, run)

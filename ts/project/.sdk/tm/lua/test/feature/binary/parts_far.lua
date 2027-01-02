-- ProjectName SDK: an API that takes a file in numbered parts, and the storage that its
-- links lead to, in a process of their own
--
-- It reads the model as the SDK does, and holds each request of an upload against it: what
-- is not as the model has it stands in `wrong`.

local json = require("dkjson")
local socket = require("socket")
local ascii = require("utility.ascii")
local helpers = require("core.helpers")
local sha = require("utility.sha")
local support = require("test.feature.binary.binary_support")
local corpus = require("test.feature.binary.corpus_support")
local uploads = require("test.feature.binary.parts_uploads")
local LinkFar = require("test.feature.binary.link_far")

local merged, place, texts_of = support.merged, support.place, uploads.texts_of
local TYPE = { ["content-type"] = "application/json" }
local SUMS = { md5 = "md5", sha1 = "sha-1", sha256 = "sha-256", sha512 = "sha-512" }

local PartsFar = setmetatable({}, { __index = LinkFar })
PartsFar.__index = PartsFar

-- No run of these bytes comes twice, so a part says itself where it stands.
local TAPE = {}
for i = 0, 89 do TAPE[i + 1] = sha.sha256("block " .. i) end
TAPE = string.sub(table.concat(TAPE), 1, 2600)
PartsFar.TAPE = TAPE


function PartsFar.new()
  local self = LinkFar.new(PartsFar)
  self.uploads, self.places, self.parts = {}, {}, 0
  self.roles, self.counts, self.wrong, self.names = {}, {}, {}, {}
  return self
end


-- The last version of each part, in the order of the file.
local function held(upload)
  local last, out = {}, {}
  for _, part in ipairs(upload.parts) do last[part.offset] = part end
  for _, part in pairs(last) do out[#out + 1] = part end
  table.sort(out, function(a, b) return a.offset < b.offset end)
  return out
end


local function whole(upload)
  local pieces = {}
  for i, part in ipairs(held(upload)) do pieces[i] = part.bytes or "" end
  return table.concat(pieces)
end


-- A plan has the upload's `entity` and its `kase`, what each part's record has beside its
-- own (`more`), what an upload's has in the answer to a kind of request (`tells`), and the
-- rule of the nth request of a kind (`says`), where "part" is the kind that holds bytes.
function PartsFar:planned(plan)
  LinkFar.planned(self, plan)
  if plan.afresh then self.uploads, self.places, self.parts, self.wrong = {}, {}, 0, {} end
  self.roles, self.counts, self.names = {}, {}, {}
  return {}
end


function PartsFar:seen()
  local all = {}
  for i, one in ipairs(self.uploads) do
    local parts = {}
    for j, part in ipairs(held(one)) do parts[j] = { offset = part.offset, size = part.size, entry = part.entry } end
    all[i] = { id = one.id, record = one.record, gone = one.gone, parts = parts, odd = one.odd,
      whole = whole(one) == TAPE }
  end
  return merged(LinkFar.seen(self), { roles = self.roles, uploads = all, wrong = self.wrong, names = self.names })
end


function PartsFar:fault(text) self.wrong[#self.wrong + 1] = text end


function PartsFar:take(name)
  self.lost = nil
  local done, err = pcall(uploads.stating, self.plan.entity, self.plan.kase, function() LinkFar.take(self, name) end)
  if not done then
    self:fault(tostring(err))
    self.sock:close()
  end
end


function PartsFar:facts() return uploads.facts_of(self.plan.entity) end

function PartsFar:kind() return uploads.kind_of(self.plan.entity) end


-- Of an answer that is lost nothing goes, or of its `rest` the first byte.
function PartsFar:answer(status, headers, body)
  if self.lost == nil then return LinkFar.answer(self, status, headers, body) end
  if self.lost == "answer" then return end
  self:begin(status, merged({ ["content-length"] = #(body or "") }, headers))
  self:send(string.sub(body or "", 1, 1))
end


PartsFar.ACTS = setmetatable({
  lost = function(self, what, after)
    self.lost = what
    self:act(after)
  end,
  -- The API has lost a part by the time that it does what is asked.
  drop = function(self, index, after)
    local parts = self.uploads[#self.uploads].parts
    for at = #parts, 1, -1 do
      if parts[at].offset == index * self.plan.kase.file.part then table.remove(parts, at) end
    end
    self:act(after)
  end,
}, { __index = LinkFar.ACTS })


-- A request of this kind: the nth has a rule of the case's, or the usual answer.
function PartsFar:as(role, usual)
  local nth = (self.counts[role] or 0) + 1
  self.counts[role], self.usual = nth, usual
  self.roles[#self.roles + 1] = { role = role, url = self.req.url, length = self.req.headers["content-length"] }
  local own = (self.plan.says or {})[role] or {}
  self:act(own[ascii.text(nth)] or own["0"])
end


function PartsFar:tell(point, record, headers)
  local said = corpus.recorded(point, record, headers)
  return self:reply(200, said.headers, json.encode(said.body.json))
end


function PartsFar:text()
  local pieces = {}
  self:body(function(piece) pieces[#pieces + 1] = piece end)
  local text = table.concat(pieces)
  self.req.size = #text
  return text
end


-- The members of a form. It keeps the name and the type that a file has there.
function PartsFar:members(text, content)
  local mark, sent = "--" .. string.match(content, 'boundary="?([^";]+)'), {}
  local from = string.find(text, mark, 1, true)
  while true do
    local to = string.find(text, mark, from + #mark, true)
    if to == nil then return sent end
    local part = string.sub(text, from + #mark, to - 1)
    local head, start = string.match(part, "^(.-)\r\n\r\n()")
    local file = string.match(head, '; filename="([^"]*)"')
    if file ~= nil then
      self.names[#self.names + 1] = { file, string.match(head, "[Tt]ype: *([^%s;]+)") }
    end
    sent[string.match(head, '; name="([^"]*)"')] = string.sub(part, start, -3)
    from = to
  end
end


-- What a request gives an endpoint, by the model's names, or nothing where it is another's.
function PartsFar:given(point, sent)
  local path, query = string.match(self.req.url, "^([^?]*)%??(.*)$")
  local at, parts, args = {}, point.parts or {}, merged(sent)
  for part in string.gmatch(path, "/([^/]*)") do at[#at + 1] = part end
  if self.req.method ~= point.method or #at ~= #parts then return nil end
  for i, part in ipairs(parts) do
    local name = string.match(part, "^{(.+)}$")
    if name ~= nil then
      args[name] = helpers.unescaped(at[i])
    elseif part ~= at[i] then
      return nil
    end
  end
  local searched = uploads.searched(query)
  for _, arg in ipairs((point.args or {}).query or {}) do args[arg.name] = searched[arg.orig or arg.name] end
  for _, arg in ipairs((point.args or {}).header or {}) do
    args[arg.name] = self.req.headers[ascii.lower(arg.orig or arg.name)]
  end
  return args
end


-- The endpoint that a request is for: the one that asks for the most of what it is given,
-- and of a part before the plain load that it can share one with.
function PartsFar:meant(sent)
  local ops, most, best = {}, -1, nil
  for _, role in ipairs(uploads.ROLES) do ops[#ops + 1] = { role, self:facts()[role] } end
  ops[#ops + 1], ops[#ops + 2] = { "open", { op = "create" } }, { "load", { op = "load" } }
  for _, of in ipairs(ops) do
    for _, point in ipairs(of[2] ~= nil and uploads.points_of(self.plan.entity, of[2]) or {}) do
      local args, asks = self:given(point, sent), (point.select or {}).exist or {}
      local all = args ~= nil
      for _, name in ipairs(asks) do all = all and args[name] ~= nil end
      if all and most < #asks then most, best = #asks, { of[1], of[2], point, args } end
    end
  end
  if best == nil then error("no operation of the upload's is a " .. self.req.method .. " of " .. self.req.url, 0) end
  return table.unpack(best)
end


-- An operation has what opened the upload, where it takes that.
function PartsFar:given_on(role, op, args)
  local opening = uploads.opening_of(self.plan.entity, self.plan.kase)
  for _, name in ipairs(op.args or uploads.arguments_for(self.plan.entity, role)) do
    local want, is = opening[name], ascii.text(args[name] or "not there")
    if want ~= nil and is ~= ascii.text(want) then
      self:fault("the " .. name .. " of a " .. role .. " is " .. is .. ", not " .. ascii.text(want))
    end
  end
end


-- Holds what the model's braces stand for in an operation against what it was given.
function PartsFar:stated(role, op, args, values)
  for name, text in pairs(op.fields or {}) do
    if string.find(text, "{", 1, true) then
      local want, is = ascii.text(uploads.value_of(text, values)), ascii.text(args[name] or "")
      if want ~= "#ANY" and is ~= want then
        self:fault("the " .. name .. " of a " .. role .. " is " .. is .. ", not " .. want)
      end
    end
  end
end


local function sums_of(bytes)
  local out = {}
  for name, kind in pairs(SUMS) do
    local sum = sha.new_hash(kind)
    sum.update(bytes)
    local raw = sum.raw()
    out[name] = sha.base64(raw)
    out[name .. ":hex"] = string.gsub(raw, ".", function(c) return string.format("%02x", string.byte(c)) end)
  end
  return out
end


-- The API: what each of the upload's operations answers.
function PartsFar:hand()
  local content = self.req.headers["content-type"] or ""
  local form, sent = string.find(content, "^multipart/") ~= nil, {}
  if form or string.find(content, "^application/json") then
    local text = self:text()
    if not self.req.whole then return end
    sent = form and self:members(text, content) or json.decode(text, 1, json.null) or {}
  end
  local role, op, point, args = self:meant(sent)
  local kind = self:kind()
  self:as(role == "part" and kind.bytes == "link" and "ask" or role, function()
    if role == "open" then return self:open(point) end
    local upload
    for _, one in ipairs(self.uploads) do
      for _, value in pairs(args) do
        local text = ascii.text(value)
        if not one.gone and (text == one.id or string.sub(text, 1, #one.id + 1) == one.id .. "-") then upload = one end
      end
    end
    if upload == nil then return self:reply(404, TYPE, '{"reason":"no such upload"}') end
    self:given_on(role, op, args)
    if role == "part" then return self:part(point, args, upload, form and sent[op.bytes.field] or nil) end
    if role == "complete" then return self:complete(op, point, args, upload) end
    if role == "held" then return self:tell(point, self:listed(upload)) end
    if role == "abort" then upload.gone = true end
    return self:tell(point, role == "load" and self:loaded(point, upload) or upload.record)
  end)
end


function PartsFar:open(point)
  local id = "up-" .. #self.uploads + 1
  local record = uploads.record_of(self.plan.entity, self.plan.kase, id)
  self.uploads[#self.uploads + 1] = { id = id, record = record, parts = {}, gone = false, odd = 0 }
  return self:tell(point, corpus.changed(record, (self.plan.tells or {}).open or {}))
end


-- The record has what opened the upload, but not what the path says already.
function PartsFar:loaded(point, upload)
  local record = merged(uploads.opening_of(self.plan.entity, self.plan.kase))
  for _, part in ipairs(point.parts or {}) do record[string.match(part, "^{(.+)}$") or ""] = nil end
  return corpus.changed(merged(record, upload.record), (self.plan.tells or {}).load or {})
end


-- Takes a part, or answers the link that its bytes are to go to.
function PartsFar:part(point, args, upload, text)
  self.parts = self.parts + 1
  local n, kind, facts = self.parts, self:kind(), self:facts()
  local record = corpus.changed((kind.complete or kind.apart) and { id = "part-" .. n } or upload.record,
    self.plan.more or {})
  for _, path in ipairs(texts_of((facts.complete or {}).item)) do
    if not string.find(path, "[{:]") and path ~= "id" then place(record, path, "value-" .. n) end
  end
  if kind.bytes ~= "link" then
    local tags = self:keep(args, upload, record, text)
    return tags and self:tell(point, record, tags)
  end
  local url = "/parts/" .. n .. "?sig=" .. support.signature(n)
  self.places[url] = { args, upload, (json.decode(json.encode(record), 1, json.null)) }
  for _, fact in ipairs(self.plan.links or point.links) do
    local headers = self.plan.headers or fact.headers
    if fact.dir == "write" and fact.slot == facts.part.bytes.slot then
      place(record, fact.url, self.plan.far .. url)
      if fact.expires ~= nil then place(record, fact.expires, support.iso_time(socket.gettime() + 3600)) end
      if headers ~= nil then place(record, headers, { ["x-part"] = "own-5Vd8Yq2m-" .. n }) end
      break
    end
  end
  return self:tell(point, record)
end


function PartsFar:store()
  local at = self.places[self.req.url]
  if at == nil then error("no part has the link " .. self.req.url, 0) end
  self:as("part", function()
    local tags = self:keep(table.unpack(at))
    return tags and self:reply(200, tags)
  end)
end


-- Holds what a request states of its bytes against them: those of a form's `text`, or its
-- body. Answers the headers that the completion is to list, or nothing where the client
-- went before the end of its bytes.
function PartsFar:keep(args, upload, record, text)
  local small, after, pieces = self.plan.kase.file.size <= #TAPE, 0, {}
  for _, part in ipairs(upload.parts) do after = after + part.size end
  local now = { size = after, same = after }
  local function take(piece)
    self.count(now, piece)
    if small then pieces[#pieces + 1] = piece end
  end
  if text ~= nil then
    take(text)
  else
    self:body(take)
    self.req.size = now.size - after
    if not self.req.whole then return nil end
  end
  local size, bytes, offset = now.size - after, table.concat(pieces), after
  if small then
    offset = (string.find(TAPE, bytes, 1, true) or 0) - 1
  elseif now.same < now.size then
    upload.odd = upload.odd + 1
  end
  local part, item = self:facts().part, (self:facts().complete or {}).item
  local number, tags = (part.first or 1) + offset // self.plan.kase.file.part, {}
  local values = merged({ number = number, offset = offset, size = size,
    range = "bytes " .. offset .. "-" .. offset + size - 1 .. "/" .. self.plan.kase.file.size },
    small and sums_of(bytes) or {})
  self:stated("part", part, args, values)
  local function value(path)
    local name = string.match(path, "^header:(.*)")
    if name == nil then return uploads.value_of(path, values, record) end
    tags[name] = '"tag-' .. number .. '"'
    return tags[name]
  end
  local entry = record
  if type(item) == "table" then
    entry = {}
    for name, path in pairs(item) do entry[name] = value(path) end
  elseif item ~= nil then
    entry = value(item)
  end
  upload.parts[#upload.parts + 1] = { offset = offset, size = size, bytes = small and bytes or nil, entry = entry }
  return tags
end


-- The API lists its parts in records of its own, with their tags bare of quotes, and
-- without what is null. It gives the number of each only where no completion lists them.
function PartsFar:listed(upload)
  local out, first = {}, self:facts().part.first or 1
  for i, part in ipairs(held(upload)) do
    local entry, one = part.entry, {}
    if not self:kind().list then entry = { no = first + part.offset // self.plan.kase.file.part } end
    for name, value in pairs(type(entry) == "table" and entry or { tag = entry }) do
      if value ~= json.null then one[name] = type(value) == "string" and string.gsub(value, '"', "") or value end
    end
    out[i] = one
  end
  return out
end


function PartsFar:complete(op, point, args, upload)
  local size, list, want = 0, {}, self.plan.kase.file.size
  for i, part in ipairs(held(upload)) do size, list[i] = size + part.size, part.entry end
  if size ~= want or op.list ~= nil and support.shown(args[op.list]) ~= support.shown(list) then
    return self:reply(400, TYPE, '{"reason":"not every part is here"}')
  end
  if want <= #TAPE then self:stated("complete", op, args, merged({ size = want }, sums_of(whole(upload)))) end
  if op.entity == nil then return self:tell(point, merged(upload.record, { title = "finished" })) end
  local _, field = uploads.key_of(op.entity)
  return self:tell(point, { title = "finished", [field] = "made-" .. upload.id })
end


if ... == "serve" then PartsFar.new():serve() end

return PartsFar

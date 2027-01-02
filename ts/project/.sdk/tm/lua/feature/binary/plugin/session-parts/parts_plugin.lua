-- ProjectName SDK binary feature: session-parts plugin
--
-- Upload sessions in parts: the API's operations open an upload, take a part
-- each, and complete the file.
-- Refusals are raised (`error(err, 0)`).

local ascii = require("utility.ascii")
local binary = require("utility.binary")
local media = require("utility.media")
local optionmod = require("utility.option")
local plainmod = require("utility.plain")
local response_body = require("utility.response_body")
local xfer = require("utility.transfer")
local vs = require("utility.struct.struct")
local helpers = require("core.helpers")
local Control = require("core.control")
local session = require("feature.binary.binary_session")
local far = require("feature.binary.plugin.session-parts.parts_far")

local given, over, text_of, whole = plainmod.given, session.over, plainmod.wire_text, session.whole

-- The answers after which the same request can succeed, beside a 5xx and none.
local PASSING = { [408] = true, [425] = true, [429] = true }
-- The refusals of a completion that no list of parts explains.
local UNEXPLAINED = { [401] = true, [403] = true, [404] = true, [410] = true }
local WRITES = { create = true, update = true, patch = true }
local HASHES = { "md5", "sha1", "sha256", "sha512" }
-- The values that the model names in braces, each with what follows its name.
local BRACES = "{([%w_]+)(:?%a*)}"
local FORMS = { [""] = true, [":hex"] = true }
-- One of these alone is sent as the number it is.
local LONE = { number = true, offset = true, size = true }
local ARGUMENTS = { "params", "query", "header", "cookie" }
local ROLES = { "part", "complete", "abort", "held" }


local function raise(err)
  error(err, 0)
end


local function scalar(value)
  local kind = type(value)
  return kind == "string" or kind == "number" or kind == "boolean"
end


-- The first of some values that is one, as a JSON null is not.
local function first_of(...)
  for at = 1, select("#", ...) do
    local value = (select(at, ...))
    if given(value) then
      return value
    end
  end
  return nil
end


local function present(map)
  local held = {}
  for name, value in pairs(map) do
    if scalar(value) then
      held[name] = value
    end
  end
  return held
end


local function counted(value)
  if type(value) == "string" and string.find(value, "^%d+$") ~= nil then
    value = tonumber(value)
  end
  return whole(value)
end


-- How many of a size hold this many.
local function ceiling(count, size)
  return (count + size - 1) // size
end


local function model_of(entity, name)
  return (entity._entctx.config.entity or {})[name or entity:get_name()] or {}
end


local function session_of(entity)
  return model_of(entity).session
end


local function points_of(entity, op)
  return ((model_of(entity, op.entity).op or {})[op.op] or {}).points or {}
end


-- The arguments of an operation's endpoints.
local function args_of(entity, op)
  local args = {}
  for _, point in ipairs(points_of(entity, op)) do
    if (op.action or "") == ((point.select or {})["$action"] or "") then
      for _, kind in ipairs(ARGUMENTS) do
        for _, arg in ipairs((point.args or {})[kind] or {}) do
          args[#args + 1] = arg
        end
      end
    end
  end
  return args
end


-- The operations of an upload, and the plain load of its entity with what that requires.
local function operations(entity)
  local load, def, ops = { op = "load", args = {} }, session_of(entity), {}
  for _, arg in ipairs(args_of(entity, load)) do
    load.args[#load.args + 1] = arg.reqd == true and arg.name or nil
  end
  for _, role in ipairs(ROLES) do
    ops[#ops + 1] = def[role]
  end
  ops[#ops + 1] = load
  return ops
end


local function braced(text)
  for _, form in string.gmatch(text, BRACES) do
    if FORMS[form] then
      return true
    end
  end
  return false
end


local function texts_of(item)
  if type(item) == "string" then
    return { item }
  end
  local texts = {}
  for _, text in pairs(item or {}) do
    texts[#texts + 1] = text
  end
  return texts
end


-- The paths of the values that operations take from the session's record.
local function record_paths(ops)
  local paths = {}
  for _, op in ipairs(ops) do
    for _, path in ipairs(texts_of(op.fields)) do
      paths[#paths + 1] = not braced(path) and path or nil
    end
  end
  return paths
end


-- An entity's key: its name in a match, and its field in a record.
local function key_of(entity)
  local id = model_of(entity).id or {}
  local name = (id.name or "") ~= "" and id.name or "id"
  return name, (id.field or "") ~= "" and id.field or name
end


-- The key of the record that an entity stands for, which its match names first.
local function record_key(entity)
  local name, field = key_of(entity)
  local named, held = (entity._match or {})[name], (entity._data or {})[field]
  return scalar(named) and named or scalar(held) and held or nil
end


-- The record that an entity holds, unless its match names another.
local function record_of(entity)
  local _, field = key_of(entity)
  local key = (entity._data or {})[field]
  if scalar(key) and text_of(key) ~= text_of(record_key(entity)) then
    return nil
  end
  return entity._data
end


-- The value at a path of the session's record, from the entity or else from what a load
-- told. A token holds each under the whole of its path.
local function record_value(entity, path, told)
  local _, field = key_of(entity)
  local value = path == field and record_key(entity) or nil
  for _, from in ipairs({ record_of(entity) or {}, told or {} }) do
    value = first_of(value, from[path], session.value_at(path, from))
  end
  return value
end


-- The size of each part that the API fixes, by a number or in the session's record.
local function fixed_part(entity, told)
  local part = (session_of(entity).size or {}).part
  if type(part) == "string" then
    part = record_value(entity, part, told)
  end
  return whole(counted(part), 1)
end


-- The size of the parts that an upload has begun with, which the rest of it keeps.
local function begun(state)
  return (state.resumed == true or 0 < (state.offset or 0)) and state.part or nil
end


-- Whether a call must give an argument, for each endpoint that takes one of that name.
local function args_named(entity, op, name)
  local required = {}
  for _, arg in ipairs(args_of(entity, op)) do
    if arg.name == name then
      required[#required + 1] = arg.reqd == true
    end
  end
  return required
end


-- What the caller gave for an argument that the session leaves open. One that the
-- operation requires can also stand in the record, or in what opened the upload.
local function arg_of(entity, state, op, name)
  if name == (key_of(entity)) then
    return record_key(entity)
  end
  local value, required = first_of((entity._match or {})[name], (state.given or {})[name]), false
  local taken = args_named(entity, op, name)
  for _, reqd in ipairs(taken) do
    required = required or reqd
  end
  if value ~= nil or (0 < #taken and not required) then
    return value
  end
  return first_of((record_of(entity) or {})[name], (state.sent or {})[name])
end


local function hashes_in(texts)
  local named, names = {}, {}
  for _, text in ipairs(texts) do
    for name, form in string.gmatch(text, BRACES) do
      named[name] = named[name] or FORMS[form]
    end
  end
  for _, name in ipairs(HASHES) do
    names[#names + 1] = named[name] and name or nil
  end
  return names
end


-- What a text of the model stands for: of one part, or of the whole file.
local function filled(text, values)
  local lone = string.match(text, "^{(%a+)}$")
  if LONE[lone or ""] then
    return values[lone]
  end
  return (string.gsub(text, BRACES, function(name, form)
    local sum = (values.sums or {})[name]
    return FORMS[form] and (sum ~= nil and sum.digest(form ~= "") or text_of(values[name])) or nil
  end))
end


-- Whether another request can be answered otherwise: none answered this one, or
-- its answer says so.
local function passing(err)
  local status = session.status_of(err)
  return PASSING[status] == true or 500 <= status
    or (status < 300 and not session.is_refusal(err))
end


-- A value as it is compared: an entity tag without its quotes or its mark as weak.
local function plain(value)
  if vs.isnode(value) and given(value) then
    return vs.jsonify(value, { indent = 0 })
  end
  local text = string.gsub(text_of(value), "^W/", "")
  return string.match(text, '^"(.*)"$') or text
end


-- The values that a record has, and the maps in it, as a set.
local function values_in(record, held)
  held = held or {}
  for _, value in pairs(vs.ismap(record) and record or {}) do
    held[plain(value)] = true
    values_in(value, held)
  end
  return held
end


-- Whether a record of the API's own list is of the part that an entry names.
local function lists(record, entry)
  local has = values_in(record)
  if not vs.ismap(entry) then
    return has[plain(entry)] == true
  end
  for name, value in pairs(entry) do
    local known, fits = (vs.ismap(record) and record or {})[name], has[plain(value)] == true
    if given(known) then
      fits = plain(known) == plain(value)
    end
    if given(value) and not fits then
      return false
    end
  end
  return true
end


-- A record without its link, which is a secret that no receipt holds.
local function unlinked(entity, op, record)
  local out = vs.clone(record)
  for _, point in ipairs(points_of(entity, op)) do
    for _, fact in ipairs(point.links or {}) do
      local paths = texts_of(fact.headers)
      for _, name in ipairs({ "url", "expires", "method", "fields", "digest" }) do
        paths[#paths + 1] = fact[name]
      end
      for _, path in ipairs(paths) do
        local above, name = string.match(path, "^(.*)%.([^.]*)$")
        local at = out
        if above ~= nil then
          at = session.value_at(above, out)
        end
        if vs.ismap(at) then
          at[name or path] = nil
        end
      end
    end
  end
  return out
end


-- An entity whose upload goes in parts: each append is one part, run as an
-- operation of its own, and the last is followed by the operation that
-- completes the file.
local PartsWay = session.Way.extend()

-- `to` has feature, entity, state, source, transfer and ctrl.
function PartsWay.new(to)
  local way = over(to, {
    ctx = to.entity._entctx, call = "send()", signals = true, session = session_of(to.entity),
    buffer = response_body.max_buffer(to.entity._entctx),
    size = 0, ready = false, heard = {}, failures = 0, emptied = false,
    -- The parts that the API does not hold, and those of them that are still to go again.
    lacked = {}, owed = {},
  })
  return setmetatable(way, PartsWay)
end


-- How far the SDK itself has counted: no request asks the API for it.
function PartsWay:offset()
  local entity, state, size = self.entity, self.state, self.session.size or {}
  if not self.ready then
    self:_plugins()
    local paths = record_paths({ self.session.part, self.session.complete })
    if begun(state) == nil and type(size.part) == "string" then
      paths[#paths + 1] = size.part
    end
    if self.source:size() == nil and state.size == nil then
      paths[#paths + 1] = size.total
    end
    self:_reach(paths)
    self.ready = true
  end
  return { offset = state.offset or 0, own = true,
    size = size.total ~= nil and counted(record_value(entity, size.total, self.record)) or nil }
end


-- The size of each part but the last: the token's, the one that the API fixes, or
-- one that its limits allow.
function PartsWay:cut(size, chunk)
  local ctx, state = self.ctx, self.state
  local part = begun(state) or fixed_part(self.entity, self.record) or self:_chosen(size, chunk)
  if self.buffer < math.min(part, size - (state.offset or 0)) and not self.source:replayable() then
    raise(ctx:make_error("binary_source_refused", string.format("A stream is sent in parts that %s " ..
      "(%d bytes) can hold, and each of this upload has %d: raise it, or give a source that can be read " ..
      "again (bytes or a file).", optionmod.OPTION["limit.buffer"].path, self.buffer, part)))
  end
  if size == 0 then
    for _, text in ipairs(self:_stated()) do
      if string.find(text, "{range}", 1, true) ~= nil then
        raise(ctx:make_error("binary_source_refused", "This upload states the range of each part, and an " ..
          "empty file has none."))
      end
    end
  end
  self.size, state.part = size, part
  return part
end


function PartsWay:append(cursor, offset, length, final)
  self.heard = {}
  local ok, err = pcall(function()
    self:_sum(cursor, offset)
    if 0 < length or (self.size == 0 and not self.emptied and next(self.state.parts or {}) == nil) then
      self:_send(cursor, offset // self.state.part)
    elseif not cursor:again(offset) then
      cursor:hold(self.ctx, offset, 0)
    end
    if final then
      self:_finish(cursor)
    end
  end)
  if not ok then
    return self:_failed(err)
  end
  return { offset = offset + length, complete = final }
end


-- A failure that another request can mend goes to the loop, as does a session that
-- is gone. Any other ends the call, and the token stays as good as it was.
function PartsWay:_failed(err)
  local status = session.status_of(err)
  local gone = (status == 404 or status == 410)
    and string.find(session.code_of(err) or "", "binary_link_", 1, true) ~= 1
  if self.heard.sent ~= true or not (gone or passing(err)) then
    raise(err)
  end
  self.failures = self.failures + 1
  return { err = err, after = (self.heard.headers or {})["retry-after"] }
end


-- What the model says of one part, to its own operation and to the completion.
function PartsWay:_stated()
  local texts = texts_of(self.session.part.fields)
  for _, text in ipairs(texts_of((self.session.complete or {}).item)) do
    texts[#texts + 1] = text
  end
  return texts
end


-- The hashes that it asks for of the whole file, to the completion.
function PartsWay:_summed()
  return hashes_in(texts_of((self.session.complete or {}).fields))
end


function PartsWay:_plugins()
  local call = { entity = self.entity }
  if 0 < #self:_summed() + #hashes_in(self:_stated()) then
    self.feature:_plugin(call, "digest", "An upload in parts that states a hash")
  end
  if self.session.part.bytes.kind == "link" then
    self.feature:_plugin(call, "indirect", "An upload whose parts go to a link")
  end
end


-- Loads the session once where the entity lacks one of these values. What that tells
-- stands in `record`.
function PartsWay:_reach(paths)
  local entity, lacks = self.entity, false
  for _, path in ipairs(paths) do
    lacks = lacks or record_value(entity, path) == nil
  end
  if lacks and self.session.loads == true then
    local load = { op = "load", args = {} }
    for _, arg in ipairs(args_of(entity, load)) do
      load.args[#load.args + 1] = arg.name
    end
    self.record = self:_ask("load", self:_args(load))._data
  end
end


function PartsWay:_chosen(size, chunk)
  local limits = self.session.size or {}
  local multiple, max = limits.multiple or 1, limits.max or media.MAX_SAFE
  local least = math.max(limits.min or 1, limits.count ~= nil and ceiling(size, limits.count) or 1, 1)
  least = multiple * ceiling(least, multiple)
  local most = multiple * (max // multiple)
  if least <= most then
    return math.min(most, math.max(least, chunk - chunk % multiple))
  end
  if size <= max then
    return math.max(size, 1)
  end
  local stated = {}
  for _, limit in ipairs({ { "min", "at least %d bytes" }, { "max", "at most %d bytes" },
    { "multiple", "a multiple of %d bytes" }, { "count", "at most %d of them" } }) do
    local value = limits[limit[1]]
    stated[#stated + 1] = value ~= nil and string.format(limit[2], value) or nil
  end
  raise(self.ctx:make_error("binary_source_refused", string.format("No size of a part suits a file of %d " ..
    "bytes here: this upload takes parts of %s.", size, table.concat(stated, ", "))))
end


function PartsWay:_checksums(names)
  local sums = {}
  for _, name in ipairs(names) do
    sums[name] = self.feature.plugins.digest.checksum(name)
  end
  return sums
end


-- Begins the hashes of the whole file, of which another call can have sent the first parts.
function PartsWay:_sum(cursor, offset)
  if self.sums ~= nil then
    return
  end
  self.sums = self:_checksums(self:_summed())
  cursor.taps = texts_of(self.sums)
  if 0 < #cursor.taps and 0 < offset then
    for _ in cursor:read(self.ctx, 0, offset) do end
  end
end


-- Sends one part, from memory where it fits there. What it counts as it lands is
-- set at once, so that a token taken at any time is whole.
function PartsWay:_send(cursor, index)
  local ctx, state, transfer, part = self.ctx, self.state, self.transfer, self.session.part
  local offset = index * state.part
  local size = math.min(state.part, self.size - offset)
  local finish = offset + size
  self.heard = {}
  local bytes = size <= self.buffer and binary.binary.bytes(cursor:hold(ctx, offset, size),
    { name = self.source.name, type = self.source.type }) or cursor:slice(offset, size)
  local sums = self:_checksums(hashes_in(self:_stated()))
  if next(sums) ~= nil then
    for chunk in bytes:open(ctx) do
      for _, sum in pairs(sums) do
        sum.update(chunk)
      end
    end
  end
  local number = (part.first or 1) + index
  local values = { number = number, offset = offset, size = size, sums = sums,
    range = string.format("bytes %d-%d/%d", offset, finish - 1, self.size) }
  transfer.part, transfer.count, transfer.total = number, state.offset or 0, self.size
  transfer.attempt = 1 + self.failures
  transfer.tick(true)

  local told = self:_ask("part", self:_args(part, values), { bytes = bytes, index = index })
  local entry = nil
  if (self.session.complete or {}).list ~= nil then
    entry = self:_entry(values)
  end
  if (state.offset or 0) < finish then
    local sha256 = cursor:settled(ctx, finish)
    state.offset, state.sha256 = finish, sha256
  end
  if entry ~= nil then
    state.parts = state.parts or {}
    state.parts[index + 1] = entry
  end
  transfer.part = nil
  self.last, self.emptied = told, self.size == 0
end


-- What the completion will list of the part that has just been answered.
function PartsWay:_entry(values)
  local item, record, headers = self.session.complete.item, self.heard.record, self.heard.headers
  local function lacks(what)
    raise(session.conflict(self.ctx, string.format("answered part %d without %s, which the completion lists",
      values.number, what)))
  end
  local function at(path)
    local value
    if braced(path) then
      value = filled(path, values)
    else
      value = session.value_at(path, record, headers)
    end
    if not given(value) then
      lacks("its " .. path)
    end
    return value
  end
  if type(item) == "string" then
    return at(item)
  elseif item == nil then
    return given(record) and unlinked(self.entity, self.session.part, record) or lacks("a record")
  end
  local entry = {}
  for name, path in pairs(item) do
    entry[name] = at(path)
  end
  return entry
end


-- What an operation is given: what found the upload, then what the model names.
function PartsWay:_args(op, values)
  local entity, args, texts = self.entity, {}, {}
  for _, name in ipairs(op.args or {}) do
    args[name] = arg_of(entity, self.state, op, name)
  end
  for _, name in ipairs(op.text or {}) do
    texts[name] = true
  end
  for name, path in pairs(op.fields or {}) do
    local value
    if values ~= nil and braced(path) then
      value = filled(path, values)
    else
      value = record_value(entity, path, self.record)
    end
    if given(value) then
      args[name] = texts[name] and text_of(value) or value
    end
  end
  return args
end


-- Runs an operation of the upload on an instance of its own, which the caller's
-- entity learns nothing from, and hears what it was answered.
function PartsWay:_ask(role, args, sent, control)
  local feature, entity, client = self.feature, self.entity, self.entity._client
  local op = self.session[role] or { op = role }
  local told = op.entity == nil and session.copy_of(entity) or client[op.accessor](client)
  local select = { ["$action"] = op.action }
  control = control or self:_control()
  self.heard = control[Control.HEARD]
  self.heard.of = { entity = entity:get_name(), key = record_key(entity), role = role,
    index = sent ~= nil and sent.index or nil, count = self:_count() }
  local to, transfer = self.session.part.bytes, nil
  if sent ~= nil then
    transfer = feature:_transfer({ slot = "", direction = "write" }, nil, nil)
    transfer.total = sent.bytes:size()
  end
  if sent ~= nil and to.kind == "link" then
    local filed = { op = WRITES[op.op] and op.op or "update", action = op.action or "" }
    feature.plugins.indirect.write(feature, { entity = told, slot = to.slot, op = op.op, select = select,
      direction = "write", filed = filed, parts = true }, sent.bytes, { args = args }, control, transfer)
    return told
  end
  local field = to.kind == "raw" and media.RAW_BODY or to.field
  local data = sent ~= nil and { [field] = sent.bytes } or nil
  local answer, err = told[op.op](told, over(over(args, select), data), over(control, { transfer = transfer }))
  if err ~= nil then
    raise(err)
  end
  return op.op == "list" and answer or told
end


-- How many parts the file has. An empty one is a part.
function PartsWay:_count()
  local part = self.state.part
  return part ~= nil and math.max(1, ceiling(self.size, part)) or 1
end


function PartsWay:_control()
  local ctrl = type(self.ctrl) == "table" and self.ctrl or {}
  local passed = session.inner_ctrl(self.ctx, ctrl)
  passed.paging, passed.explain, passed.throw_err, passed[Control.HEARD] = nil, ctrl.explain, true, {}
  return passed
end


-- The end of the upload: its completion where it has one, else its last part.
function PartsWay:_finish(cursor)
  local entity, state, complete = self.entity, self.state, self.session.complete
  local told = complete == nil and self.last or nil
  while complete ~= nil and told == nil do
    while 0 < #self.owed do
      self:_send(cursor, self.owed[1])
      table.remove(self.owed, 1)
    end
    local ok, out = pcall(self._complete, self)
    if ok then
      told = out
    else
      self:_lack(cursor, out)
    end
  end
  if (complete or self.session.part).entity ~= nil then
    state.answer = complete ~= nil and told or entity
    return
  end
  if told ~= nil then
    entity._match = over(entity._match, { [key_of(entity)] = record_key(entity) })
    entity._data = told._data
  end
  state.answer = entity
end


-- An API that still puts the parts together says when to ask again.
function PartsWay:_complete()
  local feature, complete = self.feature, self.session.complete
  local options = type(feature.options.session) == "table" and feature.options.session or {}
  local attempts = xfer.numeric_option(options.attempts, session.ATTEMPTS, 1)
  local args = self:_args(complete, { size = self.size, sums = self.sums })
  if complete.list ~= nil then
    args[complete.list] = self.state.parts or {}
  end
  for asked = 1, attempts do
    local told = self:_ask("complete", args)
    local wait = self.heard.status == 202
      and media.retry_after_ms((self.heard.headers or {})["retry-after"] or "", helpers.now_ms()) or nil
    if wait == nil then
      return told
    end
    if asked == attempts then
      local err = session.conflict(self.ctx, "holds every part, and the API still works on them: send " ..
        "again later, with the token, to ask it once more")
      err.status = self.heard.status
      raise(err)
    end
    pcall(feature._pause, feature, self.ctx, wait, type(self.ctrl) == "table" and self.ctrl.signal or nil)
  end
end


-- A completion that was refused goes again after the parts that the API's own list
-- lacks. Without one, or where it lacks none, the refusal stands.
function PartsWay:_lack(cursor, refusal)
  local state, heard, status = self.state, self.heard, session.status_of(refusal)
  local part, held, complete = self.session.part, self.session.held, self.session.complete
  if status < 400 or 500 <= status or passing(refusal) or UNEXPLAINED[status] then
    raise(refusal)
  end
  if 0 < #self.lacked then
    raise(self:_incomplete(refusal, "also after they were sent again"))
  end
  if held == nil then
    raise(refusal)
  end
  local ok, records = pcall(self._listed, self, held)
  if not ok and self.heard.sent == true and passing(records) then
    raise(records)
  end
  self.heard = heard
  if not ok then
    raise(refusal)
  end
  local first, owed, again = part.first or 1, {}, true
  for index = 0, self:_count() - 1 do
    local entry, there = complete.list == nil and first + index or state.parts[index + 1], false
    for _, record in ipairs(records) do
      there = there or lists(record, entry)
    end
    if not there then
      owed[#owed + 1] = index
      again = again and cursor:again(index * state.part)
    end
  end
  if #owed == 0 then
    raise(refusal)
  end
  for at, index in ipairs(owed) do
    self.lacked[at] = first + index
  end
  if not again then
    raise(self:_incomplete(refusal, "and the source, a stream, cannot give them again"))
  end
  self.owed = owed
end


-- The API's own list of the parts. Each page holds one at least, which bounds how
-- many are asked for. A map as `paging` takes what the answer says of the next page.
function PartsWay:_listed(held)
  local control, args, records = self:_control(), self:_args(held), {}
  control.paging = {}
  for _ = 1, self:_count() do
    local page = self:_ask("held", args, nil, control)
    for _, one in ipairs(held.op == "list" and page or { page }) do
      records[#records + 1] = one:data_get()
    end
    if control.paging.hasMore ~= true then
      break
    end
  end
  return records
end


function PartsWay:_incomplete(refusal, why)
  local err = self.ctx:make_error("binary_parts_incomplete", string.format("The API does not hold these " ..
    "parts of the upload: %s. It refused to complete it (HTTP %d), %s.",
    table.concat(self.lacked, ", "), refusal.status, why))
  err.status = refusal.status
  err:cause(refusal)
  return err
end


-- An upload begins with a create, or goes on with the record that a load finds, and
-- its other operations take what either was given, but for the key of that call.
local function found(ctx, state)
  local entity, op = ctx.entity, (ctx.op or {}).name
  if (op ~= "create" and op ~= "load") or ((ctx.point or {}).select or {})["$action"] ~= nil then
    return state
  end
  local name, field = key_of(entity)
  local key = vs.ismap(ctx.result.resdata) and ctx.result.resdata[field] or nil
  local of = scalar(key) and text_of(key) or nil
  local own, taken, keys = ascii.lower(session.key_header(ctx)), over((ctx.spec or {}).params), {}
  for _, kind in ipairs({ "query", "header", "cookie" }) do
    for _, arg in ipairs(helpers.call_args(ctx, kind)) do
      taken = over(taken, { [arg.name] = arg.val })
      keys[arg.name] = keys[arg.name] or ascii.lower(arg.wire) == own or nil
    end
  end
  for arg in pairs(keys) do
    taken[arg] = nil
  end
  taken = present(taken)
  if op == "create" then
    -- A match from before this create would name another record.
    if of ~= nil and given((entity._match or {})[name]) then
      entity._match = over(entity._match, { [name] = key })
    end
    local sent = {}
    for _, one in ipairs(operations(entity)) do
      for _, arg in ipairs(one.args or {}) do
        if not keys[arg] then
          sent[arg] = first_of((ctx.reqdata or {})[arg])
        end
      end
    end
    return { of = of, given = taken, sent = sent }
  end
  if of ~= nil and state.of ~= nil and of ~= state.of then
    return { of = of, given = taken }
  end
  state.of, state.given = state.of or of, over(state.given, taken)
  return state
end


-- The count of an upload is that of one record: an entity that stands for another
-- begins afresh.
local function state_of(entity, state)
  local key = record_key(entity)
  local of = key ~= nil and text_of(key) or nil
  if of ~= nil and state.of ~= nil and of ~= state.of then
    return { of = of }
  end
  state.of = state.of or of
  return state
end


-- What another client needs to go on: all that the operations take from this entity.
local function token(entity, state)
  local ops, match, size = operations(entity), {}, state.size
  for _, op in ipairs(ops) do
    for _, name in ipairs(op.args or {}) do
      match[name] = arg_of(entity, state, op, name)
    end
  end
  for _, path in ipairs(record_paths(ops)) do
    match[path] = record_value(entity, path)
  end
  local key, total = record_key(entity), (session_of(entity).size or {}).total
  match[key_of(entity)] = key
  if size == nil and total ~= nil then
    size = counted(record_value(entity, total))
  end
  return { key = key, token = {
    match = present(over(match, entity:match_get())),
    offset = state.offset or 0,
    size = size,
    sha256 = state.sha256,
    part = state.part or fixed_part(entity),
    parts = state.parts ~= nil and vs.clone(state.parts) or nil,
  } }
end


-- The entity that a token stands for. Its match takes what found the upload alone, so
-- that a value of the record fills no argument that happens to have its name.
local function resume(entity, held, invalid)
  local offset, size, part, parts = whole(held.offset), whole(held.size), first_of(held.part), first_of(held.parts)
  local listed = (session_of(entity).complete or {}).list
  if part ~= nil and whole(part, 1) == nil then
    invalid("holds a size of its parts that is no whole number above 0")
  end
  part = whole(part)
  if part == nil and 0 < offset or part ~= nil and offset % part ~= 0 and offset ~= size then
    invalid("holds an offset that no part ends at")
  end
  local sent = part ~= nil and ceiling(offset, part) or 0
  local whole_list = parts == nil or type(parts) == "table" and (next(parts) == nil or vs.islist(parts))
  for _, entry in ipairs(whole_list and parts or {}) do
    whole_list = whole_list and given(entry)
  end
  if not whole_list then
    invalid("holds parts that are no list of what each was answered")
  end
  if parts == nil and 0 < sent and listed ~= nil
    or parts ~= nil and sent ~= #parts and not (size == 0 and part ~= nil and #parts == 1) then
    invalid("holds another number of parts than its offset says")
  end

  local name, ops, recorded, match = (key_of(entity)), operations(entity), {}, {}
  for _, path in ipairs(record_paths(ops)) do
    recorded[path] = true
  end
  for _, op in ipairs(ops) do
    for _, arg in ipairs(op.args or {}) do
      recorded[arg] = recorded[arg] or #args_named(entity, op, arg) == 0
    end
  end
  for arg, value in pairs(held.match) do
    if arg == name or not recorded[arg] then
      match[arg] = value
    end
  end
  local made = entity:make()
  made:data_set(over(held.match))
  made:match_set(match)
  return { next = made, key = record_key(made), state = state_of(made, {
    offset = offset, size = size, sha256 = held.sha256, part = part, resumed = true,
    parts = parts ~= nil and vs.clone(parts) or nil,
  }) }
end


return {
  binarySessionParts = {
    name = "session-parts",
    dialect = "parts",
    way = PartsWay.new,
    found = found,
    counted = state_of,
    token = token,
    resume = resume,
    far = far,
  },
}

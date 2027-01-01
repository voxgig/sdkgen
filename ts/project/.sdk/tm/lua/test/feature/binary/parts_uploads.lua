-- ProjectName SDK binary feature: the uploads in numbered parts that this SDK has
--
-- What the requests of a shared case hold, by the model of each upload.

local json = require("dkjson")
local runner = require("test.runner")
local support = require("test.feature.binary.binary_support")
local corpus = require("test.feature.binary.corpus_support")
local ascii = require("utility.ascii")
local helpers = require("core.helpers")

local CONFIG = support.CONFIG
local includes, merged, place, sorted = support.includes, support.merged, support.place, support.sorted
local NULL = json.null

local M = { ACCESSOR = runner.accessors(support.PROBE) }

-- Whether the API's own signature holds a hash of the body, which a form has none of.
M.HASHES = string.find(support.shown((((CONFIG.schemes or {})[1] or {}).hmac) or {}), "bodyhash", 1, true) ~= nil

local ROLES = { "part", "complete", "abort", "held" }
M.ROLES = ROLES


local function facts_of(entity) return CONFIG.entity[entity].session end
M.facts_of = facts_of


function M.entity_of(client, entity) return client[M.ACCESSOR[entity]](client) end


-- Each text of the model's, after the others.
local function texts_of(...)
  local out = {}
  for i = 1, select("#", ...) do
    local item = (select(i, ...))
    if type(item) == "string" then out[#out + 1] = item end
    for _, name in ipairs(type(item) == "table" and sorted(item) or {}) do out[#out + 1] = item[name] end
  end
  return out
end
M.texts_of = texts_of


local function is_path(text) return string.find(text, "{", 1, true) == nil end


local function inside(from, path)
  for name in string.gmatch(path, "[^.]+") do from = type(from) == "table" and from[name] or nil end
  return from
end


local function part_size(kase) return kase.file.part or kase.file.parts[1] end


local function arguments_of(point)
  local out = {}
  for _, kind in ipairs({ "params", "query", "header", "cookie" }) do
    for _, arg in ipairs((point.args or {})[kind] or {}) do out[#out + 1] = arg end
  end
  return out
end
M.arguments_of = arguments_of


local function points_of(own, op)
  local out = {}
  for _, point in ipairs(((CONFIG.entity[op.entity or own].op or {})[op.op] or {}).points or {}) do
    if (op.action or "") == (support.action_of(point) or "") then out[#out + 1] = point end
  end
  return out
end
M.points_of = points_of


-- The names of what a load is to be given, which the model's facts leave out.
function M.arguments_for(entity, role)
  local out = {}
  for _, point in ipairs(role == "load" and points_of(entity, { op = role }) or {}) do
    for _, arg in ipairs(arguments_of(point)) do out[#out + 1] = arg.name end
  end
  return out
end


function M.key_of(entity)
  local id = CONFIG.entity[entity].id or {}
  local name = id.name or "id"
  return name, id.field or name
end


local function operations(entity)
  local out = {}
  for _, role in ipairs(ROLES) do out[#out + 1] = facts_of(entity)[role] end
  return out
end


function M.kind_of(entity)
  local facts = facts_of(entity)
  local part, complete = facts.part, facts.complete or {}
  local stated = table.concat(texts_of(part.fields, complete.item, complete.fields), ",")
  local plugins = { part.bytes.kind == "link" and "indirect" or nil }
  if string.find(stated, "{md5") or string.find(stated, "{sha%d") then plugins[#plugins + 1] = "digest" end
  return {
    bytes = part.bytes.kind, reads = part.op == "load", loads = facts.loads == true,
    apart = part.entity ~= nil or not includes({ "create", "load" }, part.op),
    complete = facts.complete ~= nil, made = complete.entity ~= nil, list = complete.list ~= nil,
    held = facts.held ~= nil, abort = facts.abort ~= nil,
    ranged = string.find(stated, "{range}", 1, true) ~= nil, plugins = plugins,
  }
end


-- What the words of a case stand for, beside a signature.
function M.words_of(entity)
  local facts = facts_of(entity)
  local part, complete, abort = facts.part, facts.complete, facts.abort or {}
  local function key(op)
    return (op.entity or entity) .. "." .. op.op .. (op.action ~= nil and ":" .. op.action or "")
  end
  local name, field = M.key_of(entity)
  local words = {
    API = corpus.ORIGIN.api, FAR = corpus.ORIGIN.far, NO = ascii.text(part.first or 1),
    MADE = (complete or {}).entity or entity, PARTOP = key(part),
    WRITEOP = key(part.op == "load" and merged(part, { op = "update" }) or part),
    ENDOP = key(complete or { op = "create" }), OPENOP = key({ op = "create" }), LOADOP = key({ op = "load" }),
    GIVEUP = abort.op, GIVEACT = abort.action or "", KEY = name, FIELD = field,
  }
  for n = 0, 9 do words["NO" .. n] = ascii.text((part.first or 1) + n) end
  return words
end


-- Puts the size of the parts where the API states it, in the session's record.
local function state_part(entity, kase, record)
  local part = (facts_of(entity).size or {}).part
  if type(part) == "string" then place(record, part, part_size(kase)) end
end


-- What opens an upload: what its endpoint needs, the size of its parts where the API
-- says that, and what of this body another operation requires as well.
function M.opening_of(entity, kase)
  local declared, opening = {}, support.needs(points_of(entity, { op = "create" })[1])
  for _, op in ipairs(operations(entity)) do
    for _, point in ipairs(points_of(entity, op)) do
      for _, arg in ipairs(arguments_of(point)) do declared[arg.name] = true end
    end
  end
  for _, op in ipairs(operations(entity)) do
    for _, name in ipairs(op.args or {}) do
      if not declared[name] then opening[name] = name .. "-1" end
    end
  end
  state_part(entity, kase, opening)
  return opening
end


-- The API's record of an upload.
function M.record_of(entity, kase, id, given)
  local record, _, field = {}, M.key_of(entity)
  for _, op in ipairs(operations(entity)) do
    for _, path in ipairs(texts_of(op.fields)) do
      if is_path(path) then place(record, path, id .. "-" .. string.gsub(path, "[^%w_]", "-")) end
    end
  end
  state_part(entity, kase, record)
  return merged(record, { [field] = id }, given)
end


-- What the braces stand for in the nth part, or in the whole file after the last.
function M.values_of(entity, kase, n)
  local size, parts = kase.file.size, kase.file.parts
  local from, length = 0, size
  if n < #parts then
    length = parts[n + 1]
    for at = 1, n do from = from + parts[at] end
  end
  local values = { number = (facts_of(entity).part.first or 1) + n, offset = from, size = length,
    range = "bytes " .. from .. "-" .. (from + length - 1) .. "/" .. size }
  for name, all in pairs(kase.file.hash or {}) do values[name] = all[n + 1] end
  return values
end


-- What a text of the model stands for: a value alone in braces keeps its type, and a
-- text without braces is a path.
function M.value_of(text, values, from)
  if is_path(text) then return corpus.changed(nil, inside(from, text)) end
  local lone = string.match(text, "^{([%w_]+)}$")
  local value = lone ~= nil and values[lone] or nil
  if lone == nil then
    value = string.gsub(text, "{([%w_:]+)}", function(name) return ascii.text(values[name] or "#ANY") end)
  end
  return value ~= nil and string.find(ascii.text(value), "#ANY", 1, true) == nil and value or "#ANY"
end


-- What a request is to give its endpoint, by the model's names.
function M.args_of(world, role, n)
  local entity, opening, args, texts = world.entity, world.opening, {}, {}
  local op, values = facts_of(entity)[role] or {}, M.values_of(entity, world.kase, n)
  local key, field = M.key_of(entity)
  for _, name in ipairs(role == "open" and sorted(opening) or op.args or M.arguments_for(entity, role)) do
    args[name] = opening[name]
  end
  for _, name in ipairs(op.text or {}) do texts[name] = true end
  for name, text in pairs(op.fields or {}) do
    local value = M.value_of(text, values, world.record)
    args[name] = value
    if value ~= nil and texts[name] then args[name] = ascii.text(value) end
  end
  if op.entity == nil and role ~= "open" then args[key] = (world.record or {})[field] end
  if role == "complete" and op.list ~= nil then
    args[op.list] = setmetatable({}, { __jsontype = "array" })
    for at = 1, #world.kase.file.parts do table.insert(args[op.list], world.entries[at]) end
  end
  return args
end


-- The endpoint that a request is for: the one that asks for the most of what it is given.
function M.point_of(world, role, args)
  local found, most = nil, -1
  for _, point in ipairs(points_of(world.entity,
    facts_of(world.entity)[role] or { op = role == "open" and "create" or role })) do
    local asks, given = (point.select or {}).exist or {}, true
    for _, name in ipairs(asks) do given = given and args[name] ~= nil end
    if given and most < #asks then found, most = point, #asks end
  end
  return found
end


-- What a case adds to one operation, and the headers in which its endpoints take it: each
-- value whose name begins with `x-`, and each of the case's own arguments.
local function added(kase, role, op, field)
  local fields, args, headers = {}, { table.unpack((op or {}).args or {}) }, {}
  local function header(name, reqd)
    headers[#headers + 1] = { name = name, orig = name, type = "`$STRING`", kind = "header", reqd = reqd }
  end
  for _, name in ipairs(sorted((op or {}).fields)) do
    -- The model names the key of the record, which a case can spell otherwise.
    fields[name] = op.fields[name] == field and kase.key or op.fields[name]
    if string.sub(name, 1, 2) == "x-" then header(name, false) end
  end
  for _, name in ipairs(sorted(kase.args)) do
    if kase.args[name][role] ~= nil then
      args[#args + 1] = name
      header(name, kase.args[name][role])
    end
  end
  return op ~= nil and merged(op, { args = args, fields = fields }) or nil, headers
end


-- Runs with the facts of a case in place of the model's.
function M.stating(entity, kase, what)
  local model, given, undo = CONFIG.entity[entity], kase.session or {}, {}
  local session, id = model.session, model.id
  local name, field = M.key_of(entity)
  local facts = merged({ slot = { action = "whole" } }, corpus.changed(session, given))
  facts.size = type((session.size or {}).part) == "string" and session.size or { part = part_size(kase) }
  if given.slot == NULL then facts.slot = nil end
  if kase.size ~= nil then facts.size = kase.size ~= NULL and kase.size or nil end
  for _, role in ipairs({ "open", "load", table.unpack(ROLES) }) do
    local op, headers = facts[role], nil
    facts[role], headers = added(kase, role, op, field)
    for _, point in ipairs(points_of(entity, op or { op = role == "open" and "create" or role })) do
      local args = point.args
      undo[#undo + 1] = function() point.args = args end
      point.args = merged(args, { header = { table.unpack((args or {}).header or {}) } })
      for _, one in ipairs(headers) do table.insert(point.args.header, one) end
    end
  end
  model.session, model.id = facts, { name = name, field = kase.key or field }
  local out = table.pack(pcall(what))
  for at = #undo, 1, -1 do undo[at]() end
  model.session, model.id = session, id
  if not out[1] then error(out[2], 0) end
  return table.unpack(out, 2, out.n)
end


-- The uploads that a case is for: each that has what it asks of one.
function M.uploads_for(kase)
  local out = {}
  for _, entity in ipairs(sorted(M.ACCESSOR)) do
    local fits = (facts_of(entity) or {}).dialect == "parts"
    local kind = fits and M.kind_of(entity) or { plugins = {} }
    for _, plugin in ipairs(kind.plugins) do fits = fits and support.has(plugin) end
    for name, want in pairs(kase.upload or {}) do
      fits = fits and includes(type(want) == "table" and want or { want }, kind[name])
    end
    if fits then out[#out + 1] = entity end
  end
  return out
end


function M.addressed(point, args)
  local path = {}
  for _, part in ipairs(point.parts or {}) do
    local name = string.match(part, "^{(.+)}$")
    path[#path + 1] = name ~= nil and string.gsub(ascii.text(args[name] or ""), "[^%w._~-]",
      function(c) return string.format("%%%02X", string.byte(c)) end) or part
  end
  return corpus.ORIGIN.api .. "/" .. table.concat(path, "/")
end


function M.searched(query)
  local out = {}
  for name, value in string.gmatch(query, "([^&=]+)=([^&]*)") do
    out[name] = helpers.unescaped((string.gsub(value, "+", " ")))
  end
  return out
end


-- The bytes of the file that a form has under a name.
function M.file_in(body, field)
  local named = string.find(body, '; name="' .. field .. '"', 1, true) or 1
  local _, last = string.find(body, "\r\n\r\n", named, true)
  local stop = string.find(body, "\r\n" .. string.match(body, "^[^\r]*"), last, true)
  return string.sub(body, last + 1, stop - 1)
end


return M

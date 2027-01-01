-- ProjectName SDK binary feature: the far end of an upload in parts
--
-- The API where a file goes in parts, as the mock of test mode stands for it.

local ascii = require("utility.ascii")
local plainmod = require("utility.plain")
local vs = require("utility.struct.struct")
local helpers = require("core.helpers")
local session = require("feature.binary.binary_session")

local over = session.over

-- How large the parts are of an upload whose create says nothing of it.
local PART_SIZE = 8388608


local function upload_key(entity, key)
  return table.concat({ "parts", entity, plainmod.wire_text(key) }, "\0")
end


local function model_of(ctx, entity)
  local model = (ctx.config.entity or {})[entity] or {}
  return model, model.session or {}, model.id or {}
end


local function action_of(ctx)
  return ((ctx.point or {}).select or {})["$action"]
end


-- What the way says of its call, with what the mock has of the upload. Nil where
-- that has ended, or its record is gone.
local function upload_of(mock, ctx)
  local of = ctx.ctrl.heard.of
  local _, def, id = model_of(ctx, of.entity)
  local at, record = upload_key(of.entity, of.key), nil
  for _, one in pairs(mock.records[of.entity] or {}) do
    if plainmod.wire_text(one[id.field or "id"]) == plainmod.wire_text(of.key) then
      record = one
    end
  end
  if mock.uploads[at] == nil then
    mock.uploads[at] = {}
  end
  local parts = mock.uploads[at]
  return record ~= nil and parts and over(of, { at = at, record = record, session = def, parts = parts }) or nil
end


-- The parts that have their bytes: one has none while only its link has been asked for.
local function there(upload)
  local held = {}
  for at = 1, upload.count do
    local part = upload.parts[at]
    held[#held + 1] = part ~= nil and part.data ~= nil and part or nil
  end
  return held
end


-- The paths that an operation, or an entry of a list, takes its values from.
local function paths_in(texts)
  local paths = {}
  for _, path in pairs(type(texts) == "string" and { texts } or texts or {}) do
    paths[#paths + 1] = string.find(path, "{", 1, true) == nil and path or nil
  end
  return paths
end


-- The name of the header that a path reads, in small letters. Nil for one in a record.
local function header_in(path)
  local is_header = string.sub(path, 1, #session.HEADER) == session.HEADER
  return is_header and ascii.lower(string.sub(path, #session.HEADER + 1)) or nil
end


-- Puts a value at each of these paths where the record has none, as the API would.
local function fill(record, paths, value)
  for _, path in ipairs(paths) do
    if header_in(path) == nil and not plainmod.given(vs.getpath(record, path)) then
      vs.setpath(record, path, value or ascii.text(record.id) .. "-" .. path)
    end
  end
end


-- The record of another entity that an upload's own names, else the first there is.
local function beside(mock, entity, record)
  local all, keys = mock.records[entity] or {}, {}
  for key in pairs(all) do
    keys[#keys + 1] = key
  end
  table.sort(keys, ascii.less)
  return all[ascii.text(record[entity .. "_id"] or "")] or all[keys[1]]
end


local function joined(mock, upload)
  local slot, entity, record = upload.session.slot, upload.entity, upload.record
  local to = slot ~= nil and slot.entity or entity
  local made = to == entity and record or beside(mock, to, record)
  if slot == nil or made == nil then
    return
  end
  local chunks = {}
  for at, part in ipairs(there(upload)) do
    chunks[at] = part.data
  end
  mock.bytes[mock._slot_key(to, made.id, slot.action)] = mock._tagged({ data = table.concat(chunks),
    type = "application/octet-stream", untyped = true })
end


-- The last part ends an upload that no operation completes.
local function keep(mock, upload, sent)
  local complete, parts, index, headers = upload.session.complete, upload.parts, upload.index + 1, {}
  for _, path in ipairs(paths_in((complete or {}).item)) do
    local name = header_in(path)
    if name ~= nil then
      headers[name] = sent.etag
    end
  end
  parts[index] = { data = sent.data, record = over((parts[index] or {}).record, headers) }
  if complete == nil and index == upload.count and upload.count == #there(upload) then
    joined(mock, upload)
    mock.uploads[upload.at] = nil
  end
  return headers
end


local function part(mock, ctx, upload, fetchdef, respond)
  local record, def = upload.record, upload.session
  local number = (def.part.first or 1) + upload.index
  local told = { id = ascii.text(record.id) .. "-" .. ascii.text(number) }
  if def.complete == nil and def.part.entity == nil then
    told = vs.clone(record)
  end
  fill(told, paths_in((def.complete or {}).item))
  upload.parts[upload.index + 1] = { record = over({ number = number }, told) }
  local bytes, headers = def.part.bytes, nil
  if bytes.kind == "link" then
    headers = mock:_linked(ctx, told)
  else
    headers = keep(mock, upload, mock._tagged(mock._file_sent(fetchdef, bytes.field)))
  end
  return respond(200, told, { headers = headers })
end


local function complete(mock, upload, respond)
  local entity, count, has = upload.session.complete.entity, upload.count, #there(upload)
  local made = upload.record
  if entity ~= nil then
    made = beside(mock, entity, upload.record)
  end
  if has < count then
    return respond(400, nil, { statusText = "The upload has " .. has .. " of its " .. count .. " parts" })
  elseif made == nil then
    return respond(400, nil, { statusText = "The mock has no " .. entity .. " for the upload to go to" })
  end
  joined(mock, upload)
  mock.uploads[upload.at] = false
  return respond(200, vs.clone(made))
end


-- The call with which the model gives an upload up is the caller's own.
local function ended(mock, ctx)
  local op = ctx.op
  local _, def, id = model_of(ctx, op.entity)
  local abort = def.abort
  if abort ~= nil and abort.entity == nil and op.name == abort.op and action_of(ctx) == abort.action then
    mock.uploads[upload_key(op.entity, helpers.param_value(ctx, ctx.point, id.name or "id"))] = false
  end
end


-- Answers a call of the way's. Any other is the mock's to answer, which an
-- answer of nothing leaves to it.
local function answer(mock, ctx, fetchdef, respond)
  local of = ((ctx.ctrl or {}).heard or {}).of
  if of == nil then
    return ended(mock, ctx)
  end
  local upload = upload_of(mock, ctx)
  if upload == nil then
    return respond(404, nil, { statusText = "Not found" })
  elseif of.role == "part" then
    return part(mock, ctx, upload, fetchdef, respond)
  elseif of.role == "complete" then
    return complete(mock, upload, respond)
  elseif of.role == "held" then
    local records = {}
    for at, one in ipairs(there(upload)) do
      records[at] = one.record
    end
    return respond(200, records)
  end
end


-- An upload begins with its record, which has what its operations take from it.
local function opened(mock, ctx, record)
  local entity = ctx.op.entity
  local _, def, id = model_of(ctx, entity)
  if def.dialect ~= session.PARTS or action_of(ctx) ~= nil then
    return
  end
  mock.uploads[upload_key(entity, record[id.field or "id"])] = nil
  for _, role in ipairs({ "part", "complete", "abort", "held" }) do
    fill(record, paths_in((def[role] or {}).fields))
  end
  local size = def.size or {}
  fill(record, { type(size.part) == "string" and size.part or nil },
    math.min(size.max or PART_SIZE, PART_SIZE))
end


-- Takes the bytes of a part at its link. Nil where they are of no part.
local function takes(mock, ctx, sent)
  if ((ctx.ctrl or {}).heard or {}).of == nil then
    return nil
  end
  local upload = upload_of(mock, ctx)
  return upload ~= nil and keep(mock, upload, sent) or {}
end


-- What the mock calls: for each request, for a record that it has made, and for a
-- file that came by a link.
return { answer = answer, opened = opened, takes = takes }

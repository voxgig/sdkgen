-- ProjectName SDK body codec: handle

local media = require("utility.media")

-- An entity's named bytes. Each call is one run of the entity's own
-- operation on the slot's point; in core only whole, in-memory bodies move.
-- A slot, as the entity component derived it from the model, is the action
-- whose points move its bytes ('' for the entity's own) and the operations
-- that read and write them: `{ action, read?, write? }`. With the binary
-- feature active, every call is the feature's. A refusal is answered as
-- `nil, err`, as an operation answers one.
local BinaryHandle = {}
BinaryHandle.__index = BinaryHandle


function BinaryHandle.new(entity, slots, slot)
  local self = setmetatable({}, BinaryHandle)
  self._entity = entity
  self._slot = slot == nil and "" or tostring(slot)
  self._def = slots[self._slot]
  return self
end


function BinaryHandle:name()
  return self._slot
end


local function merged(ctrl, transfer)
  local out = {}
  for k, v in pairs(type(ctrl) == "table" and ctrl or {}) do
    out[k] = v
  end
  out.transfer = transfer
  return out
end


function BinaryHandle:_error(code, msg)
  return self._entity._entctx:make_error(code, msg)
end


function BinaryHandle:_inactive(what)
  return nil, self:_error("binary_feature_inactive", 'The binary slot "' .. self._slot ..
    '" of entity "' .. self._entity:get_name() .. '" cannot ' .. what ..
    " without the binary feature; in core it answers bytes() and put().")
end


function BinaryHandle:_direction(way)
  local def = self._def
  local name = self._entity:get_name()
  if def == nil then
    return nil, self:_error("binary_slot_unknown", 'Entity "' .. name ..
      '" has no binary slot "' .. self._slot .. '".')
  end
  if def[way] == nil then
    return nil, self:_error("binary_slot_direction", 'The binary slot "' .. self._slot ..
      '" of entity "' .. name .. '" cannot be ' .. (way == "read" and "read" or "written") .. ".")
  end
  return def, nil
end


-- What a call is, for the feature: the slot's operation and selection.
function BinaryHandle:_call(way)
  local def, err = self:_direction(way)
  if err ~= nil then
    return nil, err
  end
  return {
    entity = self._entity,
    slot = self._slot,
    op = def[way],
    select = def.action == "" and {} or { ["$action"] = def.action },
    direction = way,
  }, nil
end


function BinaryHandle:_feature()
  local client = self._entity._client
  return type(client) == "table" and rawget(client, "_binary") or nil
end


-- The feature's method, its refusals answered as `nil, err`.
function BinaryHandle:_delegate(what, method, way, ...)
  local feature = self:_feature()
  if feature == nil then
    return self:_inactive(what)
  end
  local call, err = self:_call(way)
  if err ~= nil then
    return nil, err
  end
  local ok, out, ferr = pcall(feature[method], feature, call, ...)
  if not ok then
    return nil, out
  end
  return out, ferr
end


-- The whole body, or one range of it, within maxBuffer.
function BinaryHandle:bytes(opts, ctrl)
  if self:_feature() ~= nil then
    return self:_delegate("bytes", "bytes", "read", opts, ctrl)
  end
  local call, err = self:_call("read")
  if err ~= nil then
    return nil, err
  end
  if type(opts) == "table" and opts.range ~= nil then
    return self:_inactive("read a range")
  end
  local transfer = { slot = self._slot, direction = "read" }
  local _, operr = self._entity[call.op](self._entity, call.select, merged(ctrl, transfer))
  if operr ~= nil then
    return nil, operr
  end
  return transfer.bytes or "", nil
end


-- Sends a source as the slot's body; answers the entity.
function BinaryHandle:put(source, opts, ctrl)
  if self:_feature() ~= nil then
    return self:_delegate("put", "put", "write", source, opts, ctrl)
  end
  local call, err = self:_call("write")
  if err ~= nil then
    return nil, err
  end
  local data = call.select
  data[media.RAW_BODY] = source
  local _, operr = self._entity[call.op](self._entity, data,
    merged(ctrl, { slot = self._slot, direction = "write" }))
  if operr ~= nil then
    return nil, operr
  end
  return self._entity, nil
end


-- The body as it arrives, at constant memory: a reader answering the next
-- chunk, nil at the end.
function BinaryHandle:stream(opts, ctrl)
  return self:_delegate("stream", "stream", "read", opts, ctrl)
end


function BinaryHandle:open(opts, ctrl)
  return self:_delegate("open", "stream", "read", opts, ctrl)
end


-- The body copied into a function or a file handle; answers the entity.
function BinaryHandle:pipe(sink, opts, ctrl)
  return self:_delegate("pipe", "pipe", "read", sink, opts, ctrl)
end


-- The body written to the caller's path; answers the entity.
function BinaryHandle:save(path, opts, ctrl)
  return self:_delegate("save", "save", "read", path, opts, ctrl)
end


-- Under the server's name, once made safe; answers the entity.
function BinaryHandle:saveInto(dir, opts, ctrl)
  return self:_delegate("saveInto", "saveInto", "read", dir, opts, ctrl)
end


-- What the server said of the last completed transfer of this slot.
function BinaryHandle:info()
  if self._def == nil then
    return nil, self:_error("binary_slot_unknown", 'Entity "' .. self._entity:get_name() ..
      '" has no binary slot "' .. self._slot .. '".')
  end
  local feature = self:_feature()
  return feature ~= nil and feature:info(self._entity, self._slot) or nil
end



-- The resume token of this slot's last download that kept its partial.
function BinaryHandle:token()
  if self._def == nil then
    return nil, self:_error("binary_slot_unknown", 'Entity "' .. self._entity:get_name() ..
      '" has no binary slot "' .. self._slot .. '".')
  end
  local feature = self:_feature()
  return feature ~= nil and feature:token(self._entity, self._slot) or nil
end


return BinaryHandle

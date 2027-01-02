-- ProjectName SDK body codec: handle

local binary = require("utility.binary")
local media = require("utility.media")

-- An entity's named bytes. Each call is one run of the entity's own
-- operation on the slot's point; in core only whole, in-memory bodies move.
-- With the binary feature active, every call is the feature's. A refusal is
-- answered as `nil, err`, as an operation answers one.
local BinaryHandle = {}
BinaryHandle.__index = BinaryHandle

-- The operations whose own name a write by a link is filed under.
local WRITES = { create = true, update = true, patch = true }


-- A slot is `{ action, read?, write?, max?, link? }`: the action whose points
-- move its bytes ('' for the entity's own), the operations that read and write
-- them, the most bytes that write takes, and by direction the operation that
-- hands out a link to them, `{ op, action, session? }`, with the sessions it opens.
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


-- The feature's method, its refusals answered as `nil, err`.
local function asked(feature, method, call, ...)
  local ok, out, err = pcall(feature[method], feature, call, ...)
  if not ok then
    return nil, out
  end
  return out, err
end


function BinaryHandle:_error(code, msg)
  return self._entity._entctx:make_error(code, msg)
end


function BinaryHandle:_named()
  return 'The binary slot "' .. self._slot .. '" of entity "' .. self._entity:get_name() .. '" '
end


function BinaryHandle:_inactive(what)
  return self:_error("binary_feature_inactive", self:_named() .. "cannot " .. what ..
    " without the binary feature; in core it answers bytes() and put().")
end


function BinaryHandle:_refused(way, why)
  return self:_error("binary_slot_direction", self:_named() .. "cannot be " ..
    (way == "read" and "read" or "written") .. why)
end


function BinaryHandle:_unlinked(way)
  return self:_error("binary_feature_inactive", self:_named() .. "is " ..
    (way == "read" and "read" or "written") .. " by a link: that needs the binary feature's indirect " ..
    "plugin, which this SDK does not have active.")
end


function BinaryHandle:_known()
  if self._def == nil then
    return nil, self:_error("binary_slot_unknown", 'Entity "' .. self._entity:get_name() ..
      '" has no binary slot "' .. self._slot .. '".')
  end
  return self._def, nil
end


-- The operation that hands out a link that way.
function BinaryHandle:_link_of(way)
  return self._def.link ~= nil and self._def.link[way] or nil
end


-- What a call is, for the feature: the slot's operation and selection.
function BinaryHandle:_of(way, op, action)
  return {
    entity = self._entity,
    slot = self._slot,
    op = op,
    select = (action == nil or action == "") and {} or { ["$action"] = action },
    direction = way,
  }
end


function BinaryHandle:_call(way, source, opts)
  local def, err = self:_known()
  if err ~= nil then
    return nil, err
  end
  if self:_link_of(way) ~= nil and (def[way] == nil or self:_over(source, opts)) then
    return self:_linked(way)
  end
  if def[way] == nil then
    return nil, self:_refused(way, ".")
  end
  return self:_of(way, def[way], def.action), nil
end


function BinaryHandle:_resumed()
  local def, err = self:_known()
  if err ~= nil then
    return nil, err
  end
  local link = self:_link_of("write")
  if (def.write ~= nil or link ~= nil) and not (link ~= nil and link.session) then
    return nil, self:_error("binary_resume_invalid", self:_named() .. "is not written in an upload " ..
      "session, so no token resumes a write of it.")
  end
  return self:_linked("write")
end


-- More than the direct write takes, which goes by the link where this SDK can.
function BinaryHandle:_over(source, opts)
  local max = self._def.max
  if max == nil then
    return false
  end
  local src = binary.as_source(source)
  local size = src ~= nil and src:size() or nil
  if size == nil and self:_link_of("write").session and type(opts) == "table" then
    size = opts.size
  end
  return type(size) == "number" and max < size and self:_links()
end


function BinaryHandle:_links()
  local feature = self:_feature()
  return feature ~= nil and feature:source("link") ~= nil
end


-- The call that gets the slot's link, filed as the one it stands for.
function BinaryHandle:_linked(way)
  local def, err = self:_known()
  if err ~= nil then
    return nil, err
  end
  local link = self:_link_of(way)
  if link == nil then
    return nil, self:_refused(way, " by a link.")
  end
  if not self:_links() then
    return nil, self:_unlinked(way)
  end
  local call = self:_of(way, link.op, link.action)
  call.filed = { op = def[way] or (way == "read" and "load") or (WRITES[link.op] and link.op) or "update",
    action = self._slot }
  return call, nil
end


function BinaryHandle:_feature()
  local client = self._entity._client
  return type(client) == "table" and rawget(client, "_binary") or nil
end


-- A read that only the feature makes.
function BinaryHandle:_read(what, method, ...)
  local feature, def = self:_feature(), self._def
  if feature == nil then
    local linked = def ~= nil and def.read == nil and self:_link_of("read") ~= nil
    return nil, linked and self:_unlinked("read") or self:_inactive(what)
  end
  local call, err = self:_call("read")
  if err ~= nil then
    return nil, err
  end
  return asked(feature, method, call, ...)
end


-- The whole body, or one range of it, within maxBuffer.
function BinaryHandle:bytes(opts, ctrl)
  local call, err = self:_call("read")
  if err ~= nil then
    return nil, err
  end
  local feature = self:_feature()
  if feature ~= nil then
    return asked(feature, "bytes", call, opts, ctrl)
  end
  if type(opts) == "table" and opts.range ~= nil then
    return nil, self:_inactive("read a range")
  end
  local transfer = { slot = self._slot, direction = "read" }
  local _, operr = self._entity[call.op](self._entity, call.select, merged(ctrl, transfer))
  if operr ~= nil then
    return nil, operr
  end
  return transfer.bytes or "", nil
end


-- Sends a source as the slot's body, or the rest of it to the upload session of
-- the token given as `resume`; answers the entity.
function BinaryHandle:put(source, opts, ctrl)
  local call, err
  if type(opts) == "table" and opts.resume ~= nil then
    call, err = self:_resumed()
  else
    call, err = self:_call("write", source, opts)
  end
  if err ~= nil then
    return nil, err
  end
  local feature = self:_feature()
  if feature ~= nil then
    return asked(feature, "put", call, source, opts, ctrl)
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


-- Where the slot's bytes move, for a caller that moves them itself: a
-- capability, so a secret. Its url and headers, and the method, session, fields,
-- file, expires and complete that the link has. The entity's record is left as
-- it is.
function BinaryHandle:link(way, opts, ctrl)
  local call, err = self:_linked(tostring(way))
  if err ~= nil then
    return nil, err
  end
  return asked(self:_feature(), "link", call, opts, ctrl)
end


-- The body as it arrives, at constant memory: a reader answering the next
-- chunk, nil at the end.
function BinaryHandle:stream(opts, ctrl)
  return self:_read("stream", "stream", opts, ctrl)
end


function BinaryHandle:open(opts, ctrl)
  return self:_read("open", "stream", opts, ctrl)
end


-- The body copied into a function or a file handle; answers the entity.
function BinaryHandle:pipe(sink, opts, ctrl)
  return self:_read("pipe", "pipe", sink, opts, ctrl)
end


-- The body written to the caller's path; answers the entity.
function BinaryHandle:save(path, opts, ctrl)
  return self:_read("save", "save", path, opts, ctrl)
end


-- Under the server's name, once made safe; answers the entity.
function BinaryHandle:saveInto(dir, opts, ctrl)
  return self:_read("saveInto", "saveInto", dir, opts, ctrl)
end


-- What the server said of the last completed transfer of this slot.
function BinaryHandle:info()
  local _, err = self:_known()
  if err ~= nil then
    return nil, err
  end
  local feature = self:_feature()
  return feature ~= nil and feature:info(self._entity, self._slot) or nil
end


-- What resumes this slot's last partial download or session upload: a secret.
function BinaryHandle:token()
  local _, err = self:_known()
  if err ~= nil then
    return nil, err
  end
  local feature = self:_feature()
  return feature ~= nil and feature:token(self._entity, self._slot) or nil
end


return BinaryHandle

-- ProjectName SDK utility: op_key

local helpers = require("core.helpers")

local M = {}


-- The custom action a call names: `$action` in its own request argument,
-- never in a response.
---@param ctx ProjectNameContext
---@return string?
function M.op_action(ctx)
  local op = ctx ~= nil and helpers.to_map(ctx.op) or nil
  local req
  if op ~= nil and op.input == "data" then
    req = helpers.to_map(ctx.reqdata)
  elseif ctx ~= nil then
    req = helpers.to_map(ctx.reqmatch)
  end
  local action = req ~= nil and req["$action"] or nil
  if type(action) == "string" and action ~= "" then
    return action
  end
  return nil
end


---@param val any
---@return string?
local function part(val)
  return type(val) == "string" and val ~= "" and val or nil
end


-- The operation a call runs, as `op` and `action`.
---@param ctx ProjectNameContext
---@return table
function M.op_called(ctx)
  local op = ctx ~= nil and helpers.to_map(ctx.op) or {}
  return { op = part(op.name) or "_", action = M.op_action(ctx) }
end


-- A file that a link moves is filed as its slot's own operation.
---@param ctx ProjectNameContext
---@return table
function M.op_filed(ctx)
  local transfer = ctx ~= nil and ctx.transfer or nil
  local filed = type(transfer) == "table" and transfer.filed or nil
  if type(filed) == "table" and part(filed.op) ~= nil then
    return { op = filed.op, action = part(filed.action) }
  end
  return M.op_called(ctx)
end


---@param ctx ProjectNameContext
---@return table[]
function M.ops_held(ctx)
  return { M.op_called(ctx), M.op_filed(ctx) }
end


-- The keys an operation is looked up and filed by, most specific first:
-- `<entity>.<op>:<action>`, `<entity>.<op>`, `<op>`, `*`.
---@param ctx ProjectNameContext
---@param filed table?
---@return string[]
function M.op_keys(ctx, filed)
  filed = filed or M.op_called(ctx)
  local op = ctx ~= nil and helpers.to_map(ctx.op) or {}
  local entity = part(op.entity)
  if entity == nil and ctx ~= nil and ctx.entity ~= nil then
    if type(ctx.entity.get_name) == "function" then
      entity = ctx.entity:get_name()
    elseif type(ctx.entity.name) == "string" then
      entity = ctx.entity.name
    end
    if entity == "" then
      entity = nil
    end
  end
  local base = (entity or "_") .. "." .. filed.op
  if filed.action == nil then
    return { base, filed.op, "*" }
  end
  return { base .. ":" .. filed.action, base, filed.op, "*" }
end


-- The key a call is filed under where a consumer reads it: the first key,
-- with the caller's action cleaned as a record's `action` field, so a
-- sensitive key name masks it as well as a registered value.
---@param ctx ProjectNameContext
---@return string
function M.op_file_key(ctx)
  local filed = M.op_filed(ctx)
  local keys, action = M.op_keys(ctx, filed), filed.action
  if action == nil then
    return keys[1]
  end
  local out = ctx.utility.clean(ctx, { action = action })
  local cleaned = type(out) == "table" and out.action or nil
  return keys[2] .. ":" .. (type(cleaned) == "string" and cleaned or action)
end


return M

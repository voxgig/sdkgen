-- ProjectName SDK utility: param

local vs = require("utility.struct.struct")
local helpers = require("core.helpers")

---@class ParamDef one entry of a point's args.params
---@field name string
---@field orig string
---@field type string
---@field kind string
---@field reqd boolean
---@field example? any

---@param ctx ProjectNameContext
---@param paramdef ParamDef
---@return any
local function param_util(ctx, paramdef)
  local key = paramdef.name

  local akey = helpers.param_alias(ctx.point, key)
  if ctx.spec ~= nil and akey ~= "" and
    vs.getprop(ctx.reqmatch, key) == nil and vs.getprop(ctx.match, key) == nil then
    ctx.spec.alias[akey] = key
  end

  return helpers.param_value(ctx, ctx.point, key)
end

return param_util

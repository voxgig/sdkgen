-- ProjectName SDK utility: feature_init

local optionmod = require("utility.option")

---@param ctx ProjectNameContext
---@param f table
local function feature_init_util(ctx, f)
  local fopts = optionmod.feature_options(ctx, f:get_name())

  if fopts["active"] == true then
    f:init(ctx, fopts)
  end
end

return feature_init_util

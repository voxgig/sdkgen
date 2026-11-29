-- ProjectName SDK base feature

local BaseFeature = {}
BaseFeature.__index = BaseFeature


function BaseFeature.new()
  local self = setmetatable({}, BaseFeature)
  self.version = "0.0.1"
  self.name = "base"
  self.active = true
  return self
end

function BaseFeature:get_version() return self.version end
function BaseFeature:get_name() return self.name end
function BaseFeature:get_active() return self.active end

function BaseFeature:init(ctx, options) end

-- Waits ms as sleep would, polling the call's signal; true when it cancelled.
-- With no sleep given the wait spins on the clock, as the features always did.
function BaseFeature:_wait(ms, sleep, fetchdef)
  local Control = require("core.control")
  local signal = type(fetchdef) == "table" and fetchdef["signal"] or nil
  if Control.cancelled(signal) then
    return true
  end
  if ms == nil or ms <= 0 then
    return false
  end
  if type(sleep) == "function" then
    sleep(ms)
  else
    local target = os.clock() + (ms / 1000)
    while os.clock() < target and not Control.cancelled(signal) do end
  end
  return Control.cancelled(signal)
end

function BaseFeature:_aborted(ctx)
  return ctx:make_error("request_aborted", "request aborted")
end
function BaseFeature:PostConstruct(ctx) end
function BaseFeature:PostConstructEntity(ctx) end
function BaseFeature:SetData(ctx) end
function BaseFeature:GetData(ctx) end
function BaseFeature:GetMatch(ctx) end
function BaseFeature:SetMatch(ctx) end
function BaseFeature:PrePoint(ctx) end
function BaseFeature:PreSpec(ctx) end
function BaseFeature:PreRequest(ctx) end
function BaseFeature:PreResponse(ctx) end
function BaseFeature:PreResult(ctx) end
function BaseFeature:PreDone(ctx) end
function BaseFeature:PreUnexpected(ctx) end


return BaseFeature

-- ProjectName SDK log feature

local BaseFeature = require("feature.base_feature")
local ascii = require("utility.ascii")

local LogFeature = {}
LogFeature.__index = LogFeature
setmetatable(LogFeature, { __index = BaseFeature })


local LEVELS = { trace = 10, debug = 20, info = 30, warn = 40, error = 50, fatal = 60 }


-- A function for each level the built-in logger writes, and none for one below
-- the level configured. An unknown name is read as info.
local function stderr_logger(level)
  local floor = level == "silent" and math.huge or LEVELS[level] or LEVELS.info
  local logger = {}
  for name, num in pairs(LEVELS) do
    if floor <= num then
      logger[name] = function(_, msg, ...)
        io.stderr:write("[" .. ascii.upper(name) .. "] " .. msg .. "\n")
      end
    end
  end
  return logger
end


function LogFeature.new()
  local self = setmetatable(BaseFeature.new(), LogFeature)
  self.version = "0.0.1"
  self.name = "log"
  self.active = true
  self.client = nil
  self.options = nil
  self.logger = nil
  return self
end


function LogFeature:init(ctx, options)
  self.client = ctx.client
  self.options = options

  if options["active"] == true then
    self.active = true
  else
    self.active = false
  end

  if self.active then
    if type(options["logger"]) == "table" then
      self.logger = options["logger"]
    else
      self.logger = stderr_logger(options["level"])
    end
  end
end


function LogFeature:_loghook(hook, ctx, level)
  if self.logger == nil then
    return
  end

  local log_fn = self.logger[level or "info"]
  if type(log_fn) ~= "function" then
    return
  end

  local opname = ""
  if ctx.op ~= nil then
    opname = ctx.op.name
  end

  -- A log line leaves the pipeline, so it is cleaned like every record.
  local msg = ctx.utility.clean(ctx, "hook=" .. hook .. " op=" .. opname)
  log_fn(self.logger, msg)
end


function LogFeature:PostConstruct(ctx) self:_loghook("PostConstruct", ctx) end
function LogFeature:PostConstructEntity(ctx) self:_loghook("PostConstructEntity", ctx) end
function LogFeature:SetData(ctx) self:_loghook("SetData", ctx) end
function LogFeature:GetData(ctx) self:_loghook("GetData", ctx) end
function LogFeature:SetMatch(ctx) self:_loghook("SetMatch", ctx) end
function LogFeature:GetMatch(ctx) self:_loghook("GetMatch", ctx) end
function LogFeature:PrePoint(ctx) self:_loghook("PrePoint", ctx) end
function LogFeature:PreSpec(ctx) self:_loghook("PreSpec", ctx) end
function LogFeature:PreRequest(ctx) self:_loghook("PreRequest", ctx) end
function LogFeature:PreResponse(ctx) self:_loghook("PreResponse", ctx) end
function LogFeature:PreResult(ctx) self:_loghook("PreResult", ctx) end


return LogFeature

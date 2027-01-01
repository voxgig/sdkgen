-- ProjectName SDK context

local json = require("dkjson")
local vs = require("utility.struct.struct")
local Control = require("core.control")
local Operation = require("core.operation")
local Spec = require("core.spec")
local Result = require("core.result")
local Response = require("core.response")
local ProjectNameError = require("core.error")
local helpers = require("core.helpers")
local plainmod = require("utility.plain")

---@class ProjectNameContext
local Context = {}

-- An operation's maps, each made when first read: an entity's context, made
-- for every listed record, reads none of them.
local OPMAPS = { out = true, data = true, reqdata = true, match = true, reqmatch = true }

Context.__index = function(self, key)
  if OPMAPS[key] then
    local map = {}
    rawset(self, key, map)
    return map
  end
  return Context[key]
end


function Context.new(ctxmap, basectx)
  local self = setmetatable({}, Context)

  self.id = "C" .. tostring(math.random(10000000, 99999999))
  -- Set by make_error as it fires PreUnexpected, which fires once per
  -- operation.
  self.unexpected_fired = false

  ctxmap = ctxmap or {}

  -- Client
  local c = helpers.get_ctx_prop(ctxmap, "client")
  if c ~= nil then
    self.client = c
  elseif basectx ~= nil then
    self.client = basectx.client
  end

  -- Utility
  local u = helpers.get_ctx_prop(ctxmap, "utility")
  if u ~= nil then
    self.utility = u
  elseif basectx ~= nil then
    self.utility = basectx.utility
  end

  -- Ctrl
  self.ctrl = Control.new()
  local ctrl_raw = helpers.get_ctx_prop(ctxmap, "ctrl")
  if type(ctrl_raw) == "table" then
    self.ctrl.heard = ctrl_raw[Control.HEARD]
    if ctrl_raw.throw_err ~= nil then
      self.ctrl.throw_err = ctrl_raw.throw_err
    elseif type(ctrl_raw["throw"]) == "boolean" then
      self.ctrl.throw_err = ctrl_raw["throw"]
    end
    if type(ctrl_raw.explain) == "table" then
      self.ctrl.explain = ctrl_raw.explain
    end
    if ctrl_raw.actor ~= nil then
      self.ctrl.actor = ctrl_raw.actor
    end
    if type(ctrl_raw.accept) == "string" then
      self.ctrl.accept = ctrl_raw.accept
    end
    self.ctrl.headers = plainmod.header_map(ctrl_raw.headers)
    if type(ctrl_raw.paging) == "table" then
      self.ctrl.paging = ctrl_raw.paging
    end
    if type(ctrl_raw.transfer) == "table" then
      self.ctrl.transfer = ctrl_raw.transfer
    end
    if type(ctrl_raw.progress) == "function" then
      self.ctrl.progress = ctrl_raw.progress
    end
    -- Lua's cancellation primitive: a function answering true once the call
    -- is to stop, asked between chunks.
    if type(ctrl_raw.signal) == "function" then
      self.ctrl.signal = ctrl_raw.signal
    end
  elseif basectx ~= nil and basectx.ctrl ~= nil
      and helpers.get_ctx_prop(ctxmap, "opname") == nil then
    self.ctrl = basectx.ctrl
  end

  -- Meta
  self.meta = {}
  local m = helpers.get_ctx_prop(ctxmap, "meta")
  if type(m) == "table" then
    self.meta = m
  elseif basectx ~= nil and basectx.meta ~= nil then
    self.meta = basectx.meta
  end

  -- Config
  local cfg = helpers.get_ctx_prop(ctxmap, "config")
  if type(cfg) == "table" then
    self.config = cfg
  elseif basectx ~= nil then
    self.config = basectx.config
  end

  -- Entopts
  local eo = helpers.get_ctx_prop(ctxmap, "entopts")
  if type(eo) == "table" then
    self.entopts = eo
  elseif basectx ~= nil then
    self.entopts = basectx.entopts
  end

  -- Options
  local o = helpers.get_ctx_prop(ctxmap, "options")
  if type(o) == "table" then
    self.options = o
  elseif basectx ~= nil then
    self.options = basectx.options
  end

  -- The clean registry, beside the options rather than in them.
  self.cleancfg = helpers.get_ctx_prop(ctxmap, "cleancfg")
  if self.cleancfg == nil and basectx ~= nil then
    self.cleancfg = basectx.cleancfg
  end

  -- The table make_options builds: every option, each read once at its path.
  local ot = helpers.get_ctx_prop(ctxmap, "optable")
  if type(ot) == "table" then
    self.optable = ot
  elseif basectx ~= nil then
    self.optable = basectx.optable
  end

  -- Entity
  local e = helpers.get_ctx_prop(ctxmap, "entity")
  if e ~= nil then
    self.entity = e
  elseif basectx ~= nil then
    self.entity = basectx.entity
  end

  -- Shared
  local s = helpers.get_ctx_prop(ctxmap, "shared")
  if type(s) == "table" then
    self.shared = s
  elseif basectx ~= nil then
    self.shared = basectx.shared
  end

  -- Opmap
  local om = helpers.get_ctx_prop(ctxmap, "opmap")
  if type(om) == "table" then
    self.opmap = om
  elseif basectx ~= nil then
    self.opmap = basectx.opmap
  end
  if self.opmap == nil then
    self.opmap = {}
  end

  -- Data
  self.data = helpers.to_map(helpers.get_ctx_prop(ctxmap, "data"))
  self.reqdata = plainmod.record(helpers.get_ctx_prop(ctxmap, "reqdata"))
  self.match = helpers.to_map(helpers.get_ctx_prop(ctxmap, "match"))
  self.reqmatch = plainmod.match(helpers.get_ctx_prop(ctxmap, "reqmatch"))

  -- The values of the point's binary fields, lifted out of reqdata.
  self.sources = helpers.to_map(helpers.get_ctx_prop(ctxmap, "sources"))

  -- A binary handle's transfer: the control's own record, counted in place.
  self.transfer = self.ctrl.transfer

  -- Point
  local pt = helpers.get_ctx_prop(ctxmap, "point")
  if type(pt) == "table" then
    self.point = pt
  elseif basectx ~= nil then
    self.point = basectx.point
  end

  -- Spec
  local sp = helpers.get_ctx_prop(ctxmap, "spec")
  if sp ~= nil and getmetatable(sp) == Spec then
    self.spec = sp
  elseif basectx ~= nil then
    self.spec = basectx.spec
  end

  -- Result
  local r = helpers.get_ctx_prop(ctxmap, "result")
  if r ~= nil and getmetatable(r) == Result then
    self.result = r
  elseif basectx ~= nil then
    self.result = basectx.result
  end

  -- Response
  local rp = helpers.get_ctx_prop(ctxmap, "response")
  if rp ~= nil and getmetatable(rp) == Response then
    self.response = rp
  elseif basectx ~= nil then
    self.response = basectx.response
  end

  -- Resolve operation
  local opname = helpers.get_ctx_prop(ctxmap, "opname") or ""
  self.op = self:resolve_op(opname)

  return self
end


function Context:resolve_op(opname)
  -- Cache key is `<entity>:<opname>` so two entities with the same op
  -- (e.g. both have a "list") get distinct cached Operations. Keying
  -- on opname alone caused the first-resolved entity's points to be
  -- served to every subsequent entity's call.
  local entname = "_"
  if self.entity ~= nil and type(self.entity.get_name) == "function" then
    entname = self.entity:get_name()
  end
  local cache_key = entname .. ":" .. opname

  if self.opmap[cache_key] ~= nil then
    return self.opmap[cache_key]
  end

  if opname == "" then
    return Operation.new({})
  end

  local opcfg = vs.getpath(self.config, "entity." .. entname .. ".op." .. opname)

  local input = "match"
  if opname == "update" or opname == "create" or opname == "patch" then
    input = "data"
  end

  local points = {}
  if type(opcfg) == "table" then
    local t = vs.getprop(opcfg, "points")
    if type(t) == "table" then
      points = t
    end
  end

  local op = Operation.new({
    entity = entname,
    name = opname,
    input = input,
    points = points,
  })

  self.opmap[cache_key] = op
  return op
end


function Context:make_error(code, msg)
  return ProjectNameError.new(code, msg, self)
end


-- The record a logger or an error dump sees; the live fields stay raw for
-- the pipeline's own use. Raw here, so clean's snapshot can take it.
function Context:to_record()
  return {
    id = self.id,
    op = self.op,
    spec = self.spec,
    entity = self.entity,
    result = self.result,
    response = self.response,
    meta = self.meta,
  }
end


-- The serialised context leaves the pipeline, so it is cleaned.
function Context:to_json()
  local record = self:to_record()
  local clean = self.utility ~= nil and self.utility.clean or nil
  if type(clean) == "function" then
    record = clean(self, record)
  end
  local ok, text = pcall(json.encode, record, {
    exception = function() return "null" end,
  })
  if ok and type(text) == "string" then
    return text
  end
  return json.encode({ id = self.id })
end


function Context:__tostring()
  return "Context " .. self:to_json()
end


function Context.__tojson(self)
  return self:to_json()
end


-- A built client's root context holds its options aside, so an assignment
-- meets __newindex, which refuses it.
local FIXED = setmetatable({}, { __mode = "k" })

local Fixed = {
  __index = function(self, key)
    if key == "options" then
      return FIXED[self]
    end
    return Context.__index(self, key)
  end,
  __newindex = function(self, key, val)
    if key == "options" then
      error("the client's options are fixed at construction: build another client for other options", 2)
    end
    rawset(self, key, val)
  end,
  __tostring = Context.__tostring,
  __tojson = Context.__tojson,
}


function Context:fix_options()
  FIXED[self] = rawget(self, "options")
  rawset(self, "options", nil)
  setmetatable(self, Fixed)
end


return Context

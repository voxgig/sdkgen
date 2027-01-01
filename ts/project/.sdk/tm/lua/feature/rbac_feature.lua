-- ProjectName SDK rbac feature
--
-- Client-side role/permission enforcement. Before an operation resolves
-- its endpoint (PrePoint), the required permission for that entity+op is
-- checked against the permissions the client holds; a disallowed call is
-- short-circuited with an `rbac_denied` error and never touches the
-- network. Required permissions come from `rules` (keyed by
-- `<entity>.<op>:<action>`, `<entity>.<op>`, `<op>`, or `*`, most specific
-- first); the default when no rule matches is
-- controlled by `deny` (default: allow when unspecified). Held
-- permissions are the `permissions` list (a `*` grants everything).
--
-- Short-circuit mechanism: the denial error is placed in
-- `ctx.out["point"]`; `make_point` recognises an SDK error there and
-- returns it as the operation error before any endpoint work happens.

local BaseFeature = require("feature.base_feature")
local op_key = require("utility.op_key")

local RbacFeature = {}
RbacFeature.__index = RbacFeature
setmetatable(RbacFeature, { __index = BaseFeature })


function RbacFeature.new()
  local self = setmetatable(BaseFeature.new(), RbacFeature)
  self.version = "0.0.1"
  self.name = "rbac"
  self.active = true
  self.client = nil
  self.options = nil
  self.granted = {}
  return self
end


function RbacFeature:init(ctx, options)
  self.client = ctx.client
  self.options = options or {}

  if options["active"] == true then
    self.active = true
  else
    self.active = false
  end

  self.granted = {}
  local perms = self.options["permissions"] or {}
  for _, p in ipairs(perms) do
    self.granted[p] = true
  end
end


function RbacFeature:PrePoint(ctx)
  if not self.active then
    return
  end

  local required, unruled = self:_required(ctx)
  -- No rule: honour the default policy.
  if unruled and self.options["deny"] == true then
    return self:_reject(ctx, "<default-deny>")
  end
  if #required == 0 then
    return
  end

  for _, permission in ipairs(required) do
    if not self.granted["*"] and not self.granted[permission] then
      return self:_reject(ctx, permission)
    end
  end
  self:_track(ctx, required[1], true)
end


-- What the rules ask of each operation, and whether one has no rule.
function RbacFeature:_required(ctx)
  local rules = self.options["rules"] or {}
  local required, unruled = {}, false
  for _, held in ipairs(op_key.ops_held(ctx)) do
    local rule = nil
    for _, key in ipairs(op_key.op_keys(ctx, held)) do
      if rule == nil then
        rule = rules[key]
      end
    end
    required[#required + 1] = rule
    unruled = unruled or rule == nil
  end
  return required, unruled
end


function RbacFeature:_reject(ctx, required)
  self:_track(ctx, required, false)
  local opname = "?"
  if ctx.op ~= nil and type(ctx.op.name) == "string" and ctx.op.name ~= "" then
    opname = ctx.op.name
  end
  local action = op_key.op_action(ctx)
  if action ~= nil then
    opname = opname .. ":" .. action
  end
  local err = ctx:make_error("rbac_denied",
    'Permission "' .. required .. '" required for operation "' .. opname .. '"')
  -- Short-circuit endpoint resolution; the pipeline surfaces this error.
  ctx.out["point"] = err
  return err
end


function RbacFeature:_track(ctx, required, allowed)
  local client = self.client
  if client._rbac == nil then
    client._rbac = { allowed = 0, denied = 0, last = nil }
  end
  if allowed then
    client._rbac.allowed = client._rbac.allowed + 1
  else
    client._rbac.denied = client._rbac.denied + 1
  end
  client._rbac.last = ctx.utility.clean(ctx, {
    required = required,
    allowed = allowed,
    op = ctx.op ~= nil and ctx.op.name or nil,
    action = op_key.op_action(ctx),
  })
end


return RbacFeature

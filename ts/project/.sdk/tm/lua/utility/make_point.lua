-- ProjectName SDK utility: make_point

local vs = require("utility.struct.struct")
local helpers = require("core.helpers")
local op_key = require("utility.op_key")
local binary = require("utility.binary")
local optionmod = require("utility.option")
local plainmod = require("utility.plain")

-- How many path segments a point has.
local function parts_len(point)
  local parts = vs.getprop(point, "parts")
  if type(parts) == "table" then
    return #parts
  end
  return 0
end


-- Does this point's path end in a parameter? A record route ends in the
-- record's identifier (/boards/{id}); a cross-reference that also returns
-- the entity ends in the relationship's name (/posts/{id}/author). That,
-- then fewest segments, is what tells the entity's own route from a
-- cross-reference. The same rule runs at generation time, in
-- helpers/opShape.ts — both sides must move together.
local function terminal_param(point)
  local parts = vs.getprop(point, "parts")
  if type(parts) ~= "table" or #parts == 0 then
    return false
  end
  local last = parts[#parts]
  return type(last) == "string" and last:sub(1, 1) == "{"
end


-- The entity's own route among some points.
local function own_point(points)
  local best = points[1]
  for i = 1, #points do
    local cand = points[i]
    local cand_term = terminal_param(cand)
    local best_term = terminal_param(best)
    if cand_term ~= best_term then
      if cand_term then
        best = cand
      end
    elseif parts_len(cand) < parts_len(best) then
      best = cand
    end
  end
  return best
end


-- The path parameters of a point that neither the call nor the entity gives
-- a value for, looked up as param looks them up.
local function unfilled(ctx, point)
  local missing = {}
  local parts = vs.getprop(point, "parts")
  if type(parts) ~= "table" then
    return missing
  end
  for _, part in ipairs(parts) do
    local name = type(part) == "string" and part:match("^{([^{}/]+)}$") or nil
    if name ~= nil and helpers.param_value(ctx, point, name) == nil then
      missing[#missing + 1] = name
    end
  end
  return missing
end


local function path_params(point)
  local names = {}
  local params = vs.getpath(point, "args.params")
  for _, pd in ipairs(type(params) == "table" and params or {}) do
    local name = vs.getprop(pd, "name")
    if type(name) == "string" then
      names[#names + 1] = name
    end
  end
  return names
end


local function holds(map, key)
  return plainmod.given(vs.getprop(map, key))
end


-- Whether the call or its entity holds a select.exist key of a point: one of
-- the point's path parameters wherever param finds it, any other key in the
-- call's argument, the entity's selector or what a handle's call takes.
local function present(ctx, reqselector, selector, point, key)
  for _, name in ipairs(path_params(point)) do
    if name == key then
      return helpers.param_value(ctx, point, key) ~= nil
    end
  end
  for _, kind in ipairs({ "query", "header", "cookie" }) do
    for _, arg in ipairs(helpers.declared_args(point, kind)) do
      if key == vs.getprop(arg, "name") and helpers.handle_arg(ctx, point, kind, arg) ~= nil then
        return true
      end
    end
  end
  return holds(reqselector, key) or holds(selector, key)
end


-- Whether the call gives what another point asks for beyond all this one does.
local function outdone(ctx, reqselector, point)
  for _, names in ipairs(vs.getpath(point, "select.unless") or {}) do
    local given = true
    for _, name in ipairs(names) do
      given = given and present(ctx, reqselector, nil, point, name)
    end
    if given then
      return true
    end
  end
  return false
end


-- How many of a point's path parameters the call's own argument names, under
-- the parameter's name or the point's alias for it.
local function named(reqselector, point)
  local count = 0
  for _, name in ipairs(path_params(point)) do
    local akey = helpers.param_alias(point, name)
    if holds(reqselector, name) or (akey ~= "" and holds(reqselector, akey)) then
      count = count + 1
    end
  end
  return count
end


local function select_point(ctx)
  if ctx.out["point"] ~= nil then
    local preset = ctx.out["point"]
    -- PrePoint short-circuit: a feature (e.g. rbac) may place an SDK error
    -- in ctx.out["point"] to abort the operation before any endpoint
    -- resolution or network work happens.
    if type(preset) == "table" and preset.is_sdk_error == true then
      return nil, preset
    end
    ctx.point = preset
    return ctx.point, nil
  end

  local op = ctx.op

  local allow_op = optionmod.option(ctx, optionmod.DERIVED.allowop)
  for _, held in ipairs(op_key.ops_held(ctx)) do
    local admitted = false
    for _, key in ipairs(op_key.op_keys(ctx, held)) do
      admitted = admitted or optionmod.allows(allow_op, key)
    end
    if not admitted then
      return nil, ctx:make_error("point_op_allow",
        'Operation "' .. held.op .. (held.action == nil and "" or ":" .. held.action) ..
        '" not allowed by SDK option ' .. optionmod.OPTION["allow.op"].path .. ' value: "' ..
        optionmod.listed(optionmod.option(ctx, optionmod.OPTION["allow.op"])) .. '"')
    end
  end

  if #op.points == 0 then
    return nil, ctx:make_error("point_no_points",
      'Operation "' .. op.name .. '" has no endpoint definitions.')
  end

  local transfer = type(ctx.transfer) == "table" and ctx.transfer or {}
  local points = op.points
  if transfer.linking ~= nil then
    points = {}
    for _, cand in ipairs(op.points) do
      if transfer.linking(cand) then
        points[#points + 1] = cand
      end
    end
  end

  local reqselector, selector
  if op.input == "data" then
    reqselector = ctx.reqdata
    selector = ctx.data
  else
    reqselector = ctx.reqmatch
    selector = ctx.match
  end

  -- A lone point still needs the call's action to agree with its own; the
  -- selection below refuses a mismatch either way.
  if #points == 1 and
      vs.getprop(reqselector, "$action") ==
        vs.getprop(vs.getprop(points[1], "select"), "$action") then
    ctx.point = points[1]
  else
    -- Of the points the call satisfies, the one whose path it names most
    -- closely; the first of equals.
    local point = nil
    local best = -1
    for i = 1, #points do
      local cand = points[i]
      local select_def = helpers.to_map(vs.getprop(cand, "select"))
      local found = true

      if selector ~= nil and select_def ~= nil then
        local exist = vs.getprop(select_def, "exist")
        if type(exist) == "table" then
          for _, ek in ipairs(exist) do
            if not present(ctx, reqselector, selector, cand, tostring(ek)) then
              found = false
              break
            end
          end
        end
      end

      if found then
        local req_action = vs.getprop(reqselector, "$action")
        local select_action = vs.getprop(select_def, "$action")
        if req_action ~= select_action then
          found = false
        end
      end

      if found and not outdone(ctx, reqselector, cand) then
        local score = named(reqselector, cand)
        if best < score then
          point = cand
          best = score
        end
      end
    end
    local matched = -1 < best

    -- select.exist can list more than the params needed to pick a point, so
    -- nothing matches — fall back to the entity's own route rather than
    -- whichever point came last.
    if not matched then
      -- A link that a record or a token holds needs no request, so no route.
      local held = transfer.held

      -- A request naming an action reaches here only because that action's
      -- own point failed its exist test, so it is unbuildable whatever we
      -- pick. Refuse it BEFORE choosing a fallback: the guard below compares
      -- the chosen point's $action and would wave the request through
      -- whenever the fallback lands on the action point itself.
      local unmatched_action = nil
      if reqselector ~= nil then
        unmatched_action = vs.getprop(reqselector, "$action")
      end
      local acting = {}
      for _, cand in ipairs(unmatched_action ~= nil and points or {}) do
        if unmatched_action == vs.getprop(vs.getprop(cand, "select"), "$action") then
          acting[#acting + 1] = cand
        end
      end
      if #acting > 0 and held then
        ctx.point = acting[1]
        return ctx.point, nil
      end
      if #acting > 0 then
        local missing, seen = {}, {}
        for _, cand in ipairs(acting) do
          local exist = vs.getprop(vs.getprop(cand, "select"), "exist")
          for _, ek in ipairs(type(exist) == "table" and exist or {}) do
            local key = tostring(ek)
            if not present(ctx, reqselector, selector, cand, key) and not seen[key] then
              seen[key] = true
              missing[#missing + 1] = key
            end
          end
        end
        return nil, ctx:make_error("point_no_match",
          'Operation "' .. op.name .. '" action "' .. vs.stringify(unmatched_action) ..
          '" has no endpoint whose required fields are all given (missing: ' ..
          table.concat(missing, ", ") .. ').')
      end
      if unmatched_action ~= nil then
        return nil, ctx:make_error("point_action_invalid",
          'Operation "' .. op.name ..
          '" action "' .. vs.stringify(unmatched_action) .. '" is not valid.')
      end

      -- A call without an action falls back to a point without one, as
      -- generation does, and only to a route the call can fill.
      local plain = {}
      for i = 1, #points do
        local cand = points[i]
        if vs.getprop(helpers.to_map(vs.getprop(cand, "select")), "$action") == nil then
          plain[#plain + 1] = cand
        end
      end
      if #plain == 0 then
        return nil, ctx:make_error("point_action_required",
          'Operation "' .. op.name ..
          '" has only action endpoints; pass $action to choose one.')
      end
      local fillable = {}
      for _, cand in ipairs(plain) do
        if held or #unfilled(ctx, cand) == 0 then
          fillable[#fillable + 1] = cand
        end
      end

      if #fillable == 0 then
        return nil, ctx:make_error("point_no_match",
          'Operation "' .. op.name ..
          '" has no endpoint whose path parameters are all given (missing: ' ..
          table.concat(unfilled(ctx, own_point(plain)), ", ") .. ').')
      end

      point = own_point(fillable)
    end

    if reqselector ~= nil then
      local req_action = vs.getprop(reqselector, "$action")
      if req_action ~= nil and point ~= nil then
        local point_select = helpers.to_map(vs.getprop(point, "select"))
        local point_action = vs.getprop(point_select, "$action")
        if req_action ~= point_action then
          return nil, ctx:make_error("point_action_invalid",
            'Operation "' .. op.name ..
            '" action "' .. vs.stringify(req_action) .. '" is not valid.')
        end
      end
    end

    ctx.point = point
  end

  return ctx.point, nil
end

-- Once the point is known, a body of bytes it answers is refused and the
-- sources its binary fields carry are lifted out of the data.
---@param ctx ProjectNameContext
---@return table?
---@return ProjectNameError?
local function make_point_util(ctx)
  local point, err = select_point(ctx)
  if err ~= nil then
    return nil, err
  end
  err = binary.bytes_refused(ctx) or binary.lift_sources(ctx)
  if err ~= nil then
    return nil, err
  end
  return point, nil
end

return make_point_util

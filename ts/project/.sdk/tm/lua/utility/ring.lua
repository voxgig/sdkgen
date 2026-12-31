-- ProjectName SDK utility: ring

local vs = require("utility.struct.struct")
local ascii = require("utility.ascii")

local M = {}

-- The levels a value may have before it is looked at for one that holds itself.
local DEPTH = 64

-- Stands in a form where a value holds itself, so that no later walk runs on and
-- on. The struct library's copy of one keeps its metatable.
local LOOP_META = { __tostring = function() return "a circular reference" end }

-- The form that each mark stands for, out of reach of a walk.
local FORMS = setmetatable({}, { __mode = "k" })


---@return table
function M.new_mark()
  return setmetatable({}, LOOP_META)
end


---@param val any
---@return boolean
function M.is_loop(val)
  return type(val) == "table" and rawequal(getmetatable(val), LOOP_META)
end


---@param mark table
---@param form any
function M.stand_for(mark, form)
  FORMS[mark] = form
end


-- What a mark stands for, where that is known, or the value itself.
---@param val any
---@return any
function M.form_of(val)
  return val ~= nil and FORMS[val] or val
end


---@param val any
---@param levels integer
---@return boolean
local function deep(val, levels)
  if type(val) ~= "table" or levels == 0 then
    return type(val) == "table"
  end
  for _, item in pairs(val) do
    if type(item) == "table" and deep(item, levels - 1) then
      return true
    end
  end
  return M.is_loop(val)
end


-- The tables a walk has met: true while it is within one, false from then on.
---@param val any
---@param met table<table, boolean>
---@return string[]?
local function ring_in(val, met)
  if M.is_loop(val) or met[val] then
    return {}
  end
  if type(val) ~= "table" or met[val] == false then
    return nil
  end
  met[val] = true
  local listed, keys = vs.islist(val), {}
  for key, item in pairs(val) do
    keys[#keys + 1] = type(item) == "table" and key or nil
  end
  table.sort(keys, function(a, b)
    return listed and a < b or not listed and ascii.less(tostring(a), tostring(b))
  end)
  for _, key in ipairs(keys) do
    local at = ring_in(val[key], met)
    if at ~= nil then
      table.insert(at, 1, tostring(listed and key - 1 or key))
      return at
    end
  end
  met[val] = false
  return nil
end


-- The dotted place where a value first meets one that holds it, or nil.
---@param val any
---@return string?
function M.ring_at(val)
  local at = deep(val, DEPTH) and ring_in(val, {}) or nil
  return at and table.concat(at, ".") or nil
end


---@param val any
---@param made table<table, table>
---@param shown string?
---@return any
local function copy_in(val, made, shown)
  if shown ~= nil and M.is_loop(val) then
    return shown
  end
  local held = M.form_of(val)
  if type(held) ~= "table" or made[held] ~= nil then
    return made[held] or held
  end
  local out = {}
  made[held] = out
  for key, item in pairs(held) do
    out[key] = copy_in(item, made, shown)
  end
  local meta = getmetatable(held)
  return type(meta) == "table" and setmetatable(out, meta) or out
end


-- A copy of one's own of a value or its form, as the struct library's clone makes
-- it. That has no end for a value that holds itself, whose copy here does so too.
---@param val any
---@return any
function M.own_copy(val)
  if M.ring_at(val) == nil then
    return vs.clone(val)
  end
  return copy_in(val, {})
end


-- What a reader is shown of a form, which says so where a value holds itself.
---@param form any
---@return any
function M.ended(form)
  return M.ring_at(form) ~= nil and copy_in(form, {}, "[circular]") or form
end


return M

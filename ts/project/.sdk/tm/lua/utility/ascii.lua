-- ProjectName SDK utility: ascii

-- Letters and order as ASCII has them, and a number with a point.
-- Lua's own lower, tostring and `<` follow the locale a program has set: in
-- Turkish the small letter of I is not i, and in German 2.5 is 2,5.

local vs = require("utility.struct.struct")

local ascii = {}

local LOWER, UPPER = {}, {}
for b = 65, 90 do
  LOWER[string.char(b)] = string.char(b + 32)
  UPPER[string.char(b + 32)] = string.char(b)
end


---@param s string
---@return string
function ascii.lower(s)
  return (string.gsub(s, "[A-Z]", LOWER))
end


---@param s string
---@return string
function ascii.upper(s)
  return (string.gsub(s, "[a-z]", UPPER))
end


-- Whether a comes before b, byte by byte.
---@param a any
---@param b any
---@return boolean
function ascii.less(a, b)
  if type(a) ~= "string" or type(b) ~= "string" then
    return a < b
  end
  for i = 1, math.min(#a, #b) do
    local x, y = string.byte(a, i), string.byte(b, i)
    if x ~= y then
      return x < y
    end
  end
  return #a < #b
end


-- A value's text, a number as JavaScript writes it.
---@param v any
---@return string
function ascii.text(v)
  if type(v) ~= "number" then
    return tostring(v)
  end
  if v ~= v or math.abs(v) == math.huge then
    return v ~= v and "NaN" or 0 < v and "Infinity" or "-Infinity"
  end
  return vs.jsonify(v)
end


return ascii

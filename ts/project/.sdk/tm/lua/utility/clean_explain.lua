-- ProjectName SDK utility: clean_explain

local helpers = require("core.helpers")

-- The body is serialised here, where clean cannot mask a field by its name,
-- so only its size is kept; explain.spec.body holds the payload. A record
-- cleaned before has no body left, and keeps the size it was given.
local function sent_fetchdef(cleaned, live)
  local fetchdef = {}
  for _, key in ipairs({ "url", "method", "headers" }) do
    if cleaned[key] ~= nil then
      fetchdef[key] = cleaned[key]
    end
  end
  if type(live.body) == "string" then
    fetchdef.bodySize = #live.body
  else
    fetchdef.bodySize = live.bodySize
  end
  return fetchdef
end

-- In place: the caller may hold the record, and a stream copies only its
-- ctrl. With clean off explain.result is the live result make_error reads, and
-- its data are the entity's own, so err is pruned from a copy of it.
---@param ctx ProjectNameContext
local function clean_explain_util(ctx)
  local explain = ctx.ctrl.explain
  if type(explain) ~= "table" then
    return
  end

  local cleaned = ctx.utility.clean(ctx, explain)
  if type(cleaned) == "table" and cleaned ~= explain then
    if type(explain.fetchdef) == "table" and type(cleaned.fetchdef) == "table" then
      cleaned.fetchdef = sent_fetchdef(cleaned.fetchdef, explain.fetchdef)
    end
    for k in pairs(explain) do
      explain[k] = nil
    end
    for k, v in pairs(cleaned) do
      explain[k] = v
    end
  end

  local result = explain["result"]
  if type(result) == "table" then
    local pruned = {}
    for k, v in pairs(result) do
      if k ~= "err" then
        pruned[k] = v
      end
    end
    if result == ctx.result then
      pruned.body = helpers.copy_value(result.body)
      pruned.resdata = helpers.copy_value(result.resdata)
    end
    explain["result"] = pruned
  end
end

return clean_explain_util

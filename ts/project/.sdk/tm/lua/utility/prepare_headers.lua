-- ProjectName SDK utility: prepare_headers

local vs = require("utility.struct.struct")
local helpers = require("core.helpers")
local media = require("utility.media")
local cleanmod = require("utility.clean")
local optionmod = require("utility.option")
local plainmod = require("utility.plain")

local OPTION = optionmod.OPTION

---@param ctx ProjectNameContext
---@return table<string, any>
local function prepare_headers_util(ctx)
  local headers = optionmod.option(ctx, OPTION.headers)

  local out = {}
  if headers ~= nil then
    local cloned = vs.clone(headers)
    if type(cloned) == "table" then
      out = cloned
    end
  end

  -- A call's own headers replace the client's of the same name, whatever its
  -- case. A table holds no nil, so a false value removes one.
  local call = type(ctx.ctrl) == "table" and plainmod.header_map(ctx.ctrl.headers) or nil
  if call ~= nil then
    ctx.ctrl.headers = call
    cleanmod.clean_add_sensitive(ctx, { headers = call })
    for name, val in pairs(call) do
      helpers.drop_headers(out, { helpers.fold(name) })
      if val ~= false then
        out[name] = val
      end
    end
  end

  out = media.media_headers(ctx.point, out)

  -- A header argument replaces a default of the same name, whatever its case.
  for _, arg in ipairs(helpers.carried_args(ctx, "header")) do
    local wire = helpers.fold(arg.wire)
    helpers.drop_headers(out, { wire })
    out[wire] = plainmod.header_text(wire, arg.val)
  end

  -- A cookie argument travels in the cookie header, form serialized and
  -- percent-encoded, replacing a same-named cookie the caller's headers send.
  local pairs_, names = {}, {}
  for _, arg in ipairs(helpers.carried_args(ctx, "cookie")) do
    local val = plainmod.sent_form(arg.val)
    if type(val) == "table" and not vs.islist(val) then
      for _, entry in ipairs(plainmod.entries(val)) do
        names[#names + 1] = vs.escurl(entry[1])
      end
    else
      names[#names + 1] = arg.wire
    end
    local pair = helpers.cookie_pair(arg.wire, arg.val)
    if pair ~= "" then
      pairs_[#pairs_ + 1] = pair
    end
  end
  local spelled = 0
  for key in pairs(out) do
    if helpers.fold(key) == "cookie" then
      spelled = spelled + 1
    end
  end
  -- One cookie header goes out, however often the caller spells its name.
  if #names > 0 or spelled > 1 then
    local cookies = helpers.sent_cookies(out, names)
    table.move(pairs_, 1, #pairs_, #cookies + 1, cookies)
    helpers.set_cookies(out, cookies)
  end

  return out
end

return prepare_headers_util

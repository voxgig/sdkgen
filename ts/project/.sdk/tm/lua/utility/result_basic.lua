-- ProjectName SDK utility: result_basic

-- A 401 or 403 to a request the auth step marked as sent without a
-- credential names the options the set takes that the client has not set,
-- and the feature it needed that is off, or says auth is switched off. No
-- mark, no hint.
local function credential_hint(ctx, status)
  local mark = ctx.out ~= nil and ctx.out.credential or nil
  if type(mark) ~= "table" then
    mark = {}
  end
  local needs = type(mark.needs) == "table" and mark.needs or {}
  local unset = type(mark.unset) == "table" and mark.unset or {}
  if (status ~= 401 and status ~= 403) or mark.sent ~= false or #needs == 0 then
    return ""
  end
  if true == mark.off then
    return ": auth is switched off for this client"
  end
  local named = table.concat(unset, " and ")
  if #unset > 2 then
    named = table.concat(unset, ", ", 1, #unset - 1) .. " and " .. unset[#unset]
  end
  local missing = {}
  if #unset > 0 then
    missing[#missing + 1] = "the " .. named .. (1 < #unset and " options are" or " option is") .. " not set"
  end
  if type(mark.feature) == "string" then
    missing[#missing + 1] = "the " .. mark.feature .. " feature is not active"
  end
  if #missing == 0 then
    return ""
  end
  return ": " .. table.concat(missing, 1 < #unset and ", and " or " and ")
end

---@param ctx ProjectNameContext
---@return ProjectNameResult?
local function result_basic_util(ctx)
  local response = ctx.response
  local result = ctx.result

  if result ~= nil and response ~= nil then
    result.status = response.status
    result.status_text = response.status_text

    if result.status >= 400 then
      local msg = "request: " .. tostring(result.status) .. ": " .. result.status_text ..
        credential_hint(ctx, result.status)
      if result.err ~= nil then
        local prevmsg = ""
        if type(result.err) == "table" and result.err.msg then
          prevmsg = result.err.msg
        else
          prevmsg = tostring(result.err)
        end
        result.err = ctx:make_error("request_status", prevmsg .. ": " .. msg)
      else
        result.err = ctx:make_error("request_status", msg)
      end
    elseif response.err ~= nil then
      result.err = response.err
    end
  end

  return result
end

return result_basic_util

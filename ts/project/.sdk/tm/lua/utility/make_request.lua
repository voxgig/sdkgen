-- ProjectName SDK utility: make_request

local Control = require("core.control")
local Response = require("core.response")
local Result = require("core.result")
local binary = require("utility.binary")
local transfermod = require("utility.transfer")

---@param ctx ProjectNameContext
---@return ProjectNameResponse?
---@return ProjectNameError?
local function make_request_util(ctx)
  local preset = ctx.out["request"]
  -- A PreRequest hook (binary's read and write switches) refuses the request
  -- by placing its error here.
  if type(preset) == "table" and preset.is_sdk_error == true then
    return nil, preset
  end
  if preset ~= nil then
    return preset, nil
  end

  local spec = ctx.spec
  local utility = ctx.utility

  local response = Response.new({})
  local result = Result.new({})
  ctx.result = result

  if spec == nil then
    return nil, ctx:make_error("request_no_spec",
      "Expected context spec property to be defined.")
  end

  local fetchdef, err = utility.make_fetch_def(ctx)
  if err ~= nil then
    response.err = err
    ctx.response = response
    spec.step = "postrequest"
    return response, nil
  end

  -- Not the transfer record, which later holds an in-memory read's bytes.
  if ctx.ctrl.explain ~= nil then
    local shown = {}
    for k, v in pairs(fetchdef) do
      if k ~= "transfer" and k ~= "reopen" then
        shown[k] = v
      end
    end
    ctx.ctrl.explain["fetchdef"] = shown
  end

  -- What the transport is handed, for the hooks after this step.
  ctx.out["fetchdef"] = fetchdef

  spec.step = "prerequest"

  local url = fetchdef["url"] or ""
  local signal = ctx.ctrl and ctx.ctrl.signal
  local plan = binary.is_plan(spec.body) and spec.body or nil
  local fetched, fetch_err
  if Control.cancelled(signal) then
    fetch_err = true
  elseif plan ~= nil then
    fetch_err = plan:check_empty(fetchdef["body"])
  end
  local function ask()
    return utility.fetcher(ctx, url, fetchdef)
  end
  local ready = (transfermod.call_transfer(ctx) or {}).ready
  if fetch_err == nil and type(ready) == "function" then
    fetched, fetch_err = ready(ctx, fetchdef["method"], ask)
  elseif fetch_err == nil then
    fetched, fetch_err = ask()
  end

  -- The transport runs to its end: a request whose signal cancelled
  -- meanwhile is cancelled, whatever the transport returned for it.
  if Control.cancelled(signal) then
    transfermod.cancel_body(fetched)
    response.err = ctx:make_error("request_aborted", "request aborted")
  elseif fetch_err ~= nil then
    transfermod.cancel_body(fetched)
    response.err = fetch_err
  elseif fetched == nil then
    response = Response.new({
      err = ctx:make_error("request_no_response", "response: undefined"),
    })
  elseif type(fetched) == "table" then
    local answered = fetched.url
    ctx.out["answerUrl"] = type(answered) == "string" and answered ~= "" and answered or url
    transfermod.register_location(ctx, url, fetched)
    response = Response.new(fetched)
  else
    response.err = ctx:make_error("request_invalid_response", "response: invalid type")
  end

  -- A source that failed while the transport read it says why; the
  -- transport's own report names only itself.
  if plan ~= nil then
    if plan.failure ~= nil and response.err ~= nil then
      response.err = plan.failure
    end
    plan:release()
  end

  spec.step = "postrequest"
  ctx.response = response

  return response, nil
end

return make_request_util

-- ProjectName SDK body codec: raw

local vs = require("utility.struct.struct")
local media = require("utility.media")
local response_body = require("utility.response_body")
local xfer = require("utility.transfer")

local M = {}

-- A raw success body: text into the record under `$body`, and as the result's
-- text; bytes only into a binary handle's read, never into the record. Answers
-- an error, else nil.
---@param ctx ProjectNameContext
---@return ProjectNameError?
function M.read_raw(ctx)
  local response = ctx.response
  local result = ctx.result
  local transfer = ctx.ctrl ~= nil and ctx.ctrl.transfer or nil

  if vs.getpath(ctx.point, "response.binary") == true then
    result.body = nil
    if type(transfer) == "table" and type(transfer.receive) == "function" then
      local ok, err = pcall(transfer.receive, ctx, response)
      return (not ok) and err or nil
    elseif type(transfer) == "table" and transfer.direction == "read" then
      -- A file is a 200's body; any other answer is its status's error.
      local refused
      if response.status ~= 200 then
        refused = ctx:make_error("request_status", "request: " .. tostring(response.status) ..
          ": " .. tostring(response.status_text or ""))
      else
        local _, wrong = xfer.answered_file(ctx, response.headers, true)
        refused = wrong
      end
      if refused ~= nil then
        if type(response.cancel) == "function" then
          response.cancel()
        end
        return refused
      end
      local bytes, err = response_body.read_bounded(ctx, response, response_body.max_buffer(ctx),
        "binary_too_large", true)
      if err ~= nil then
        return err
      end
      transfer.bytes = bytes
    elseif type(response.cancel) == "function" then
      response.cancel()
    end
    return nil
  end

  local text, err = response_body.read_text(ctx, response)
  if err ~= nil then
    return err
  end
  result.body = { [media.RAW_BODY] = text }
  result.text = text
  return nil
end


return M

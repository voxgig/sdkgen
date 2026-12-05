-- ProjectName SDK response

local vs = require("utility.struct.struct")

---@class ProjectNameResponse
local Response = {}
Response.__index = Response


function Response.new(resmap)
  local self = setmetatable({}, Response)
  resmap = resmap or {}

  self.status = -1
  local s = vs.getprop(resmap, "status")
  if s ~= nil and type(s) == "number" then
    self.status = math.floor(s)
  end

  self.status_text = ""
  local st = vs.getprop(resmap, "statusText")
  if type(st) == "string" then
    self.status_text = st
  end

  self.headers = vs.getprop(resmap, "headers")

  self.json_func = nil
  local jf = vs.getprop(resmap, "json")
  if type(jf) == "function" then
    self.json_func = jf
  end

  self.body = vs.getprop(resmap, "body")

  -- A reader of the body, its headers readable before the first byte: an
  -- ltn12 source answering the next chunk, or a source given as the body.
  local stream = vs.getprop(resmap, "stream")
  self.stream = type(stream) == "function" and stream
    or (type(self.body) == "function" and self.body or nil)
  local cancel = vs.getprop(resmap, "cancel")
  self.cancel = type(cancel) == "function" and cancel or nil

  -- Set by a transport that could not read a non-blank body as JSON.
  self.unreadable = vs.getprop(resmap, "unreadable") == true

  self.err = nil
  local e = vs.getprop(resmap, "err")
  if e ~= nil then
    self.err = e
  end

  return self
end


return Response

-- ProjectName SDK error

local json = require("dkjson")

---@class ProjectNameError
local ProjectNameError = {}
ProjectNameError.__index = ProjectNameError

-- Reachable for a debugger, absent from the table itself: the context holds
-- the live spec and options, and an error is what gets dumped or encoded.
local CONTEXT = setmetatable({}, { __mode = "k" })

-- What a failure was caused by, kept for a debugger and out of every dump:
-- a platform message can hold a path.
local CAUSE = setmetatable({}, { __mode = "k" })


function ProjectNameError.new(code, msg, ctx)
  local self = setmetatable({}, ProjectNameError)
  self.is_sdk_error = true
  self.sdk = "ProjectName"
  self.code = code or ""
  self.msg = msg or ""
  self.result = nil
  self.spec = nil
  self.status = -1
  CONTEXT[self] = ctx
  return self
end


function ProjectNameError:context()
  return CONTEXT[self]
end


function ProjectNameError:cause(...)
  if select("#", ...) > 0 then
    CAUSE[self] = ...
  end
  return CAUSE[self]
end


function ProjectNameError:error()
  return self.msg
end


-- A GraphQL server says so in its errors, under any status.
function ProjectNameError:not_found()
  return 404 == self.status or "request_notfound" == self.code
end


-- What make_error attached is already cleaned; the context is not part of
-- the record.
function ProjectNameError:to_table()
  return {
    sdk = self.sdk,
    code = self.code,
    msg = self.msg,
    status = self.status,
    result = self.result,
    spec = self.spec,
  }
end


function ProjectNameError:to_json()
  return json.encode(self:to_table())
end


function ProjectNameError:__tostring()
  return self.msg
end


function ProjectNameError.__tojson(self)
  return self:to_json()
end


return ProjectNameError

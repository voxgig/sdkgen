-- ProjectName SDK utility type

local Utility = {}
Utility.__index = Utility


function Utility.new()
  local self = setmetatable({}, Utility)
  self.custom = {}

  -- All utility functions are set by the register module
  self.clean = nil
  self.clean_add = nil
  self.clean_add_call = nil
  self.clean_secret = nil
  self.clean_explain = nil
  self.done = nil
  self.make_error = nil
  self.feature_add = nil
  self.feature_hook = nil
  self.feature_init = nil
  self.fetcher = nil
  self.make_fetch_def = nil
  self.make_context = nil
  self.make_options = nil
  self.make_request = nil
  self.make_response = nil
  self.make_result = nil
  self.make_point = nil
  self.make_spec = nil
  self.make_url = nil
  self.param = nil
  self.prepare_auth = nil
  self.prepare_body = nil
  self.prepare_headers = nil
  self.prepare_method = nil
  self.prepare_params = nil
  self.prepare_path = nil
  self.prepare_query = nil
  self.result_basic = nil
  self.result_body = nil
  self.result_headers = nil
  self.transform_request = nil
  self.transform_response = nil

  -- Let the registrar fill in all functions
  if Utility._registrar ~= nil then
    Utility._registrar(self)
  end

  return self
end


function Utility.copy(src)
  local u = Utility.new()
  for name, member in pairs(src) do
    u[name] = member
  end
  u.custom = {}
  for k, v in pairs(src.custom) do
    u.custom[k] = v
  end
  return u
end


return Utility

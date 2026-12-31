-- ProjectName SDK

-- The SDK's own modules are named under "project-name-_sdk.". This answers a name of an earlier
-- SDK, without that prefix, where the program has no module so named itself.
local searchers = package.searchers
if searchers["project-name-_sdk"] == nil then
  searchers["project-name-_sdk"] = function(name)
    local path, missing = package.searchpath("project-name-_sdk." .. name, package.path)
    if path == nil then
      return missing
    end
    return function() return require("project-name-_sdk." .. name) end, path
  end
  table.insert(searchers, searchers["project-name-_sdk"])
end

local json = require("dkjson")
local vs = require("utility.struct.struct")
local Utility = require("core.utility_type")
local Spec = require("core.spec")
local helpers = require("core.helpers")
local unreadable_body = require("utility.unreadable_body")
local response_body = require("utility.response_body")
local media = require("utility.media")
local transfer = require("utility.transfer")
local optionmod = require("utility.option")
local ascii = require("utility.ascii")
local bare_guard = require("utility.origin").bare_guard
local graphql = require("utility.graphql")
local plainmod = require("utility.plain")
local ring = require("utility.ring")

local option = optionmod.option
local OPTION = optionmod.OPTION
local DERIVED = optionmod.DERIVED

-- Load utility registration (populates Utility._registrar)
require("utility.register")

-- #TypesRequire

-- Load features
local BaseFeature = require("feature.base_feature")
local features_factory = require("features")


local ProjectNameSDK = {}

-- Returns the generated config, the one map every client of this SDK reads.
ProjectNameSDK.config = require("config_shared")

-- The options and the root context both hold the credential, so they live
-- in a side table that a dump of the client never reaches. options() copies
-- the options construction validated on each call: the client reads its own
-- map (`_options`) and takes no new one, so build another client for other
-- options.
local HIDDEN = { _options = true, _rootctx = true }
local SLOTS = setmetatable({}, { __mode = "k" })

ProjectNameSDK.__index = function(self, key)
  local member = rawget(ProjectNameSDK, key)
  if member ~= nil then
    return member
  end
  if HIDDEN[key] then
    local slots = SLOTS[self]
    return slots ~= nil and slots[key] or nil
  end
  return nil
end

ProjectNameSDK.__newindex = function(self, key, val)
  if key == "options" then
    error("the client's options are fixed at construction: build another client for other options", 2)
  end
  if HIDDEN[key] then
    local slots = SLOTS[self]
    if slots == nil then
      slots = {}
      SLOTS[self] = slots
    end
    slots[key] = val
  else
    rawset(self, key, val)
  end
end

-- Builds the file sources a binary field or a raw body takes. On the class,
-- `bytes` alone; per client, `stream` and `path` too, which belong to the
-- binary feature's plugins: `client.binary.bytes(data, { name = ..., type = ... })`.
ProjectNameSDK.binary = require("utility.binary").binary

-- The client's own record: what a serialiser or clean's snapshot sees in
-- place of the client, so neither reaches the options through it.
function ProjectNameSDK:to_record()
  return { sdk = "ProjectName", mode = self.mode }
end

ProjectNameSDK.__tostring = function(self)
  return "ProjectNameSDK mode=" .. tostring(self.mode)
end

ProjectNameSDK.__tojson = function(self)
  return json.encode(self:to_record())
end


-- Removes the value at a path, as make_options does.
local function drop(node, path)
  local parent, last = node, nil
  for key in string.gmatch(path, "[^.]+") do
    if last ~= nil then
      parent = type(parent) == "table" and parent[last] or nil
    end
    last = key
  end
  if type(parent) == "table" then
    parent[last] = nil
  end
end


local function _make_feature(name)
  local factory = features_factory[name]
  if factory ~= nil then
    return factory()
  end
  return features_factory.base()
end

ProjectNameSDK._make_feature = _make_feature


function ProjectNameSDK.new(options)
  local self = setmetatable({}, ProjectNameSDK)
  self.binary = require("utility.binary").make_binary(self)
  self.mode = "live"
  self.features = {}

  local utility = Utility.new()
  self._utility = utility

  local config = ProjectNameSDK.config()

  self._rootctx = utility.make_context({
    client = self,
    utility = utility,
    config = config,
    options = options or {},
    shared = {},
  }, nil)

  self._options = utility.make_options(self._rootctx)

  local rootctx = self._rootctx

  if optionmod.feature_option(rootctx, "test", "active") == true then
    self.mode = "test"
  end

  rootctx.options = self._options

  -- Add features in the resolved order (make_options puts an explicit list
  -- order first, else defaults to test-first). Ordering matters: the `test`
  -- feature installs the base mock transport and the features whose model
  -- declares `transport: 'wrap'` wrap whatever is current, so `test`
  -- must be added before them to sit at the base of the chain.
  local function active(fname)
    return optionmod.feature_option(rootctx, fname, "active") == true
  end
  local extend = {}
  local given = option(rootctx, OPTION.extend)
  if type(given) == "table" then
    for _, f in ipairs(given) do
      if type(f) == "table" and type(f.get_name) == "function" then
        table.insert(extend, f)
      end
    end
  end
  local placed = {}
  local featureorder = option(rootctx, DERIVED.featureorder)
  if type(featureorder) == "table" then
    for _, fname in ipairs(featureorder) do
      if active(fname) then
        -- An active name with no generated class is legal when an
        -- extend-supplied instance carries that name (station's adopt
        -- path): the instance takes the slot the order gives its name.
        local carried = nil
        if features_factory[fname] == nil then
          for _, f in ipairs(extend) do
            if f:get_name() == fname then
              carried = f
              break
            end
          end
        end
        if carried ~= nil then
          placed[carried] = true
          utility.feature_add(rootctx, carried)
        else
          utility.feature_add(rootctx, _make_feature(fname))
        end
      end
    end
  end

  -- An extend feature is active by its option, else by its own flag.
  local function ext_active(f)
    local fa = optionmod.feature_option(rootctx, f:get_name(), "active")
    if fa ~= nil then
      return fa == true
    end
    return f.active == true
  end
  for _, f in ipairs(extend) do
    if not placed[f] and ext_active(f) then
      utility.feature_add(rootctx, f)
    end
  end

  -- CONSUMED, not kept. `extend` holds feature INSTANCES, and every shipped
  -- feature's init stores `self.client = ctx.client` - so leaving the list
  -- in the options makes them CYCLIC (options.extend[1].client == client),
  -- and vs.clone, which has no cycle guard, blew the stack on the first
  -- options() of any client built with an extend feature. The instances
  -- live on self.features from here on, which is the only place anything
  -- reads them, so the options and their table both lose them.
  drop(self._options, OPTION.extend.path)
  if type(rootctx.optable) == "table" then
    rootctx.optable[OPTION.extend.slot] = nil
  end
  -- The root context holds a copy of its own and takes no other map, so no
  -- write into its options reaches the maps the option table reads.
  rootctx.options = vs.clone(self._options)
  rootctx:fix_options()

  -- Base features init first, then the check of a bare request wraps
  -- their transport, then signers, wherever they sit in the order, then
  -- the rest.
  local function role(f)
    return vs.getpath(config, "feature." .. f.name .. ".transport")
  end
  local rest, signers, at = {}, {}, 0
  for _, f in ipairs(self.features) do
    if role(f) == "sign" then
      table.insert(signers, f)
    else
      table.insert(rest, f)
      if role(f) == "base" then at = #rest end
    end
  end
  for i = 1, at do
    utility.feature_init(self._rootctx, rest[i])
  end
  utility.fetcher = bare_guard(utility.fetcher)
  for _, f in ipairs(signers) do
    utility.feature_init(self._rootctx, f)
  end
  for i = at + 1, #rest do
    utility.feature_init(self._rootctx, rest[i])
  end

  utility.feature_hook(self._rootctx, "PostConstruct")

  -- #BuildFeatures

  return self
end


-- What the client reads, in a copy of the caller's own.
function ProjectNameSDK:options()
  local out = vs.clone(self._options)
  if type(out) == "table" then
    return out
  end
  return {}
end


function ProjectNameSDK:get_utility()
  return Utility.copy(self._utility)
end


function ProjectNameSDK:get_root_ctx()
  return self._rootctx
end


function ProjectNameSDK:prepare(given)
  local utility = self._utility
  local fetchargs, refused = plainmod.direct_args(given)

  local ctx = utility.make_context({
    opname = "prepare",
    ctrl = helpers.direct_ctrl(fetchargs),
  }, self._rootctx)
  if refused ~= nil then
    return nil, ctx:make_error("request_args_invalid", refused)
  end
  local path = fetchargs.path
  ctx.out.direct = { query = fetchargs.query, path = path }

  local method = ascii.upper(fetchargs.method)

  if not optionmod.allows(option(ctx, DERIVED.allowmethod), method) then
    return nil, ctx:make_error("spec_method_allow",
      'Method "' .. method .. '" not allowed by SDK option ' .. OPTION["allow.method"].path ..
      ' value: "' .. optionmod.listed(option(ctx, OPTION["allow.method"])) .. '"')
  end

  local params = helpers.direct_params(ctx, path, fetchargs.params)
  local query = {}
  for name, val in pairs(fetchargs.query or {}) do
    query[name] = val
  end

  local headers = utility.prepare_headers(ctx)

  local base = option(ctx, OPTION.base) or ""
  if type(base) ~= "string" then base = "" end
  local prefix = option(ctx, OPTION["path.prefix"]) or ""
  if type(prefix) ~= "string" then prefix = "" end
  local suffix = option(ctx, OPTION["path.suffix"]) or ""
  if type(suffix) ~= "string" then suffix = "" end

  ctx.spec = Spec.new({
    base = base,
    prefix = prefix,
    suffix = suffix,
    path = path,
    method = method,
    params = params,
    query = query,
    headers = headers,
    body = fetchargs.body,
    step = "start",
  })

  -- A raw request has no point to declare its response type, so it asks
  -- for the JSON it reads: an API that negotiates on Accept otherwise
  -- answers in its own default format. A caller's own accept wins.
  local has_accept = false
  for k, _ in pairs(ctx.spec.headers) do
    if ascii.lower(tostring(k)) == "accept" then
      has_accept = true
      break
    end
  end
  if not has_accept then
    ctx.spec.headers["accept"] = "application/json"
  end

  local _, err = utility.prepare_auth(ctx)
  if err ~= nil then
    return nil, err
  end

  return utility.make_fetch_def(ctx)
end


-- Raw endpoint access is operator-controllable, like every entity op.
-- Blocking it means denying BOTH the 'direct' and 'graphql' tokens, since
-- either one reaches the same endpoint.
function ProjectNameSDK:direct(fetchargs)
  if not self:_op_allowed("direct") then
    return self:_op_denied("direct"), nil
  end

  return self:_raw_request(fetchargs)
end


-- Is this raw-access op permitted by the SDK's allow.op option?
function ProjectNameSDK:_op_allowed(op)
  return optionmod.allows(option(self._rootctx, DERIVED.allowop), op)
end


function ProjectNameSDK:_op_denied(op)
  local allow = option(self._rootctx, OPTION["allow.op"])
  if type(allow) ~= "string" then allow = "" end
  return {
    ok = false,
    err = "ProjectNameSDK: " .. op .. ": operation not allowed by" ..
      " SDK option " .. OPTION["allow.op"].path .. " value: \"" .. allow .. "\"",
  }
end


-- Ungated request path shared by direct and graphql, each of which checks its
-- own allow.op token first. Private, rather than a flag on fetchargs: a
-- caller-supplied marker would let anyone opt straight back out of the gate
-- by passing it.
function ProjectNameSDK:_raw_request(given)
  local utility = self._utility

  local fetchargs, refused = plainmod.direct_args(given)
  if refused == nil then
    given = fetchargs
  end
  local fetchdef, err = self:prepare(given)
  if err ~= nil then
    return { ok = false, err = err }, nil
  end

  local ctx = utility.make_context({
    opname = "direct",
    ctrl = helpers.direct_ctrl(fetchargs),
  }, self._rootctx)
  ctx.out.direct = { query = fetchargs.query, path = fetchargs.path }

  local url = fetchdef["url"] or ""
  local fetched, fetch_err = utility.fetcher(ctx, url, fetchdef)

  if fetch_err ~= nil then
    transfer.cancel_body(fetched)
    return { ok = false, err = utility.clean(ctx, fetch_err) }, nil
  end

  if fetched == nil then
    return {
      ok = false,
      err = ctx:make_error("direct_no_response", "response: undefined"),
    }, nil
  end

  if type(fetched) == "table" then
    local status = helpers.to_int(vs.getprop(fetched, "status"))
    local headers = vs.getprop(fetched, "headers") or {}

    -- No-body responses (204, 304) and explicit zero content-length
    -- must skip JSON parsing — calling json() on an empty body errors.
    local content_length = nil
    if type(headers) == "table" then
      content_length = headers["content-length"]
    end
    local no_body = status == 204 or status == 304 or tostring(content_length) == "0"
    local events = media.is_event_stream(status, headers)

    local json_data = nil
    local body_err = nil
    local jf = vs.getprop(fetched, "json")
    local reads = not no_body and type(jf) == "function" and media.has_body(fetched)
    if not no_body then
      local read, given = true, nil
      if reads then
        read, given = pcall(jf)
        if read then
          json_data = given
        end
      end
      local body = vs.getprop(fetched, "body")
      if (not read or vs.getprop(fetched, "unreadable") == true) and
          not (events and type(body) == "string") then
        local failed = nil
        if status < 200 or status >= 300 then
          failed = ctx:make_error("request_status",
            "request: " .. tostring(status) .. ": " .. tostring(vs.getprop(fetched, "statusText")))
        end
        local sent = fetchdef["headers"]
        if read then
          body_err = unreadable_body(ctx, status, headers, body, sent, failed)
        else
          body_err = response_body.body_error(ctx, status, headers, sent, failed, given)
        end
      end
    end
    -- An answer whose body direct() does not read is let go.
    if not reads then
      transfer.cancel_body(fetched)
    end

    local out = {
      ok = body_err == nil and status >= 200 and status < 300,
      status = status,
      headers = headers,
      data = json_data,
    }
    -- Bytes are not text: decoding them would invent characters.
    local text = no_body and "" or vs.getprop(fetched, "body")
    if type(text) == "string" and
        not media.is_binary_response(nil, media.header_value(headers, "content-type")) then
      out.text = text
      if events and json_data == nil then
        out.data = text
      end
    end
    if body_err ~= nil then
      body_err.status = status
      out.err = utility.clean(ctx, body_err)
    end
    return out, nil
  end

  return {
    ok = false,
    err = ctx:make_error("direct_invalid", "invalid response type"),
  }, nil
end


-- Raw GraphQL access: the pressure valve that makes the generated surface's
-- deliberate omissions (per-call selection sets, typed filter builders,
-- batching, subscriptions) livable — the whole schema stays reachable.
--
-- Thin wrapper over the same prepare/fetch path direct uses, with the one
-- thing raw direct cannot do for GraphQL: a GraphQL failure rides HTTP 200 as
-- a top-level `errors` array, so status alone would report a failed query as
-- ok.
--
-- NOTE: like direct, this bypasses the feature pipeline: no feature hook runs
-- on this path.
function ProjectNameSDK:graphql(query, variables, ctrl)
  if not self:_op_allowed("graphql") then
    return self:_op_denied("graphql"), nil
  end

  local res, err = self:_raw_request({
    method = "POST",
    headers = { ["content-type"] = "application/json" },
    body = {
      query = query,
      variables = plainmod.record(variables) or {},
    },
    ctrl = type(ctrl) == "table" and ctrl or {},
  })

  if err ~= nil or type(res) ~= "table" then
    return res, err
  end

  -- Errors are read BEFORE any status check: a GraphQL parse or validation
  -- failure comes back as HTTP 400 carrying the standard { errors = {...} }
  -- body, and the raw path represents a non-2xx as ok=false with no err — so
  -- returning early on status would discard the server's own diagnostics,
  -- which are the only useful part of that response.
  local errors = vs.getpath(res, "data.errors")

  if type(errors) == "table" and 0 < #errors then
    local msg = vs.getprop(errors[1], "message")
    if type(msg) ~= "string" or msg == "" then
      msg = "graphql error"
    end
    local failed = self._rootctx:make_error(graphql.error_code(errors[1]), "ProjectNameSDK: graphql: " .. msg)
    failed.status = res.status
    res.ok = false
    res.err = self._utility.clean(self._rootctx, failed)
    res.graphql = errors
  end

  return res, nil
end


-- <[SLOT]>


function ProjectNameSDK.test(testopts, sdkopts)
  if type(sdkopts) ~= "table" then
    sdkopts = {}
  end
  sdkopts = ring.own_copy(optionmod.named_options(sdkopts))

  testopts = ring.own_copy(plainmod.plain(testopts))
  if type(testopts) ~= "table" then
    testopts = {}
  end
  testopts["active"] = true

  -- Each setting at its option's path, wherever the model places it.
  vs.setpath(sdkopts, OPTION.feature.path .. ".test", {})
  for key, val in pairs(testopts) do
    vs.setpath(sdkopts, optionmod.feature_path("test", key), val)
  end

  local sdk = ProjectNameSDK.new(sdkopts)
  sdk.mode = "test"

  return sdk
end


return ProjectNameSDK

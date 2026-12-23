-- ProjectName SDK secrets feature
--
-- Secret access via a vendored @voxgig/sekreto provider chain, and the
-- access-token exchange some APIs require on top of it. The lua port of
-- tm/ts/src/feature/secrets/SecretsFeature.ts, seam for seam with the go
-- port (tm/go/feature/secrets_feature.go), whose structure this target
-- shares: a top-level feature/ container, synchronous hooks that cannot
-- fail an operation, and a transport that both raw paths cross.
--
-- The credential option the client's scheme binds keeps its meaning: an
-- explicit credential given in code. This feature makes it ONE SOURCE among
-- several rather than the only one: when active, the credential is resolved
-- through a sekreto chain in which the explicit option (when set) is the
-- FIRST provider - a `memory` store named `options` - so an explicit value
-- always wins, by sekreto's own first-hit rule rather than by special-case
-- logic.
--
-- WHY THE TRANSPORT, NOT A HOOK. Every entity op runs feature_hook("PreSpec")
-- before make_spec builds the auth header, so a hook COULD resolve in time -
-- but utility/feature_hook.lua discards a hook's return value, so a PreSpec
-- hook can neither fail an operation nor be awaited, and `direct()` /
-- `graphql()` run no hooks at all. The transport wrapper installed in init
-- is the one seam every wire path crosses: entity ops (make_request), the
-- raw paths (_raw_request) and the exchange retries all come through it. It
-- resolves there, rewrites the credential header prepare_auth built from
-- the credential option, and - this is the point - REFUSES TO SEND while the
-- chain is broken.
--
-- MISS vs ERROR (sekreto's invariant): a provider MISS falls through - the
-- op proceeds, unauthenticated if nothing else supplies a credential. A
-- provider ERROR (unreachable vault, bad creds) must FAIL the op: a broken
-- vault never degrades into an unauthenticated request. The same gate holds
-- a construction failure: a `providers` entry that is not a provider or a
-- spec, or a kind this SDK was not generated with, is recorded at init and
-- every request is refused with sekreto's own message. Fail-closed at the
-- one seam every request must pass, and never a silently shortened chain.
--
-- THE RESOLVED CREDENTIAL IS FEATURE STATE, not an options write - go's
-- discipline, kept here for the same reason it is right there: the options
-- map is read raw on every request, and a feature that wrote into it would
-- be racing its own readers in a runtime with coroutines. The header the
-- wire sees is identical, because the wrapper builds it the way prepare_auth
-- does, from the same options.auth.prefix.
--
-- EXCHANGE: some APIs will not take a long-lived credential at all. What
-- the chain resolves is then a REFRESH token, which buys a short-lived
-- ACCESS token from a token endpoint (`exchange.path`, relative to
-- options.base); the access token is what every request carries, and when
-- a response status in `exchange.statuses` (401) says it is spent the
-- wrapper buys another and retries the same request once. Test mode buys
-- nothing and answers with a deterministic fake token.
--
-- PLUGIN KINDS. The four built-in kinds (env, memory, dotenv, file) come
-- with the vendored core; every other kind is a voxgig/plugin definition
-- the generated config_plugins module hands in, and only the groups the
-- model activated are in the tree at all. Those kinds reach
-- feature/secrets/sekreto/plugins/net.lua, which runs the compiled
-- transport helper (feature/secrets/native/sekreto-net) because Lua 5.4
-- has no sockets and no TLS - `make build` compiles it whenever a plugin
-- group is active, and never otherwise.

local vs = require("utility.struct.struct")
local json = require("dkjson")
local helpers = require("core.helpers")
local BaseFeature = require("feature.base_feature")
local sekreto = require("feature.secrets.sekreto")
local base64 = require("utility.clean").base64
local fetcher_util = require("utility.fetcher")
local getonly_refusal = require("utility.getonly")
local optionmod = require("utility.option")

local option = optionmod.option
local OPTION = optionmod.OPTION


local SecretsFeature = {}
SecretsFeature.__index = SecretsFeature
setmetatable(SecretsFeature, { __index = BaseFeature })


-- Sekreto's own wording for a chain entry that is neither a provider nor a
-- spec (the dynamic-list refusal in the ts and kotlin constructors). The
-- lua constructor cannot be handed a non-table at all - a number entry
-- raises a bare "attempt to index" from inside sekreto, and a nil HOLE in
-- the list ends `ipairs` early and silently SHORTENS the chain - so the
-- classification is done here, with the constructor's message, and the
-- transport gate refuses to send. A shortened chain is exactly the
-- fail-open the gate exists to prevent.
local NOTAPROVIDER = "sekreto: not a provider or a provider spec: "


local REDIRECT_MAX = 5

local GRANT_CLIENT = "client_credentials"

-- An env store holds these as CLIENT_ID and CLIENT_SECRET.
local CLIENT_ID = "client.id"
local CLIENT_SECRET = "client.secret"


-- Renewed a minute early, as sekreto renews its own tokens, and never within
-- a second of the purchase. A response without expires_in sets no expiry.
local function expiry(expires)
  local seconds = tonumber(expires)
  if seconds == nil or seconds <= 0 then
    return nil
  end
  return os.time() + math.max(seconds - 60, 1)
end


-- The form codec ships only with a model whose points send a form body, and
-- the grant is chosen at run time, so its serialisation is repeated here.
local function form_part(value)
  local out = string.gsub(value, "[^A-Za-z0-9%*%-%._ ]", function(c)
    return string.format("%%%02X", string.byte(c))
  end)
  return (string.gsub(out, " ", "+"))
end


local function origin(u)
  local parsed = require("socket.url").parse(u) or {}
  local scheme = string.lower(parsed.scheme or "")
  return scheme .. "://" .. string.lower(parsed.host or "") .. ":" ..
    tostring(parsed.port or (scheme == "https" and 443 or 80))
end


-- Where a redirect keeping method and body (307 or 308) points, on the
-- exchange's own origin. Any other would drop the body or leave the origin.
local function moved(url, at, res)
  local status = type(res) == "table" and helpers.to_int(vs.getprop(res, "status")) or -1
  local headers = type(res) == "table" and vs.getprop(res, "headers") or nil
  local location = type(headers) == "table" and headers["location"] or nil
  if (status ~= 307 and status ~= 308) or type(location) ~= "string" or location == "" then
    return nil
  end
  local ok, next = pcall(function()
    local resolved = require("socket.url").absolute(at, (string.gsub(location, "%s", "")))
    return origin(resolved) == origin(url) and resolved or nil
  end)
  return ok and next or nil
end


local function optstr(map, key, dflt)
  local v = map ~= nil and map[key] or nil
  if type(v) == "string" and v ~= "" then
    return v
  end
  return dflt
end


local function optnum(map, key, dflt)
  local v = map ~= nil and map[key] or nil
  if type(v) == "number" then
    return math.floor(v)
  end
  return dflt
end


-- The URL with the credential's pair in its query, as make_url writes one,
-- holding the token in place of the one the API refused; with no token the
-- pair is taken out.
local function requery(url, name, token)
  local key = vs.escurl(name)
  local at = string.find(url, "?", 1, true)
  local kept, first = {}, nil
  if at ~= nil then
    for pair in string.gmatch(string.sub(url, at + 1) .. "&", "([^&]*)&") do
      if string.match(pair, "^[^=]*") == key then
        first = first or #kept + 1
      else
        kept[#kept + 1] = pair
      end
    end
  end
  if token ~= nil then
    table.insert(kept, first or #kept + 1, key .. "=" .. vs.escurl(token))
  end
  local base = at ~= nil and string.sub(url, 1, at - 1) or url
  return #kept == 0 and base or base .. "?" .. table.concat(kept, "&")
end


-- The cookie header as prepare_auth's cookie_set writes it: the caller's
-- other cookies kept, the credential's replaced, or taken out with no token.
local function recookie(headers, name, token)
  local existing = headers["cookie"]
  local kept = type(existing) == "string" and helpers.cookie_keep(existing, { [name] = true }) or {}
  if token ~= nil then
    kept[#kept + 1] = name .. "=" .. token
  end
  headers["cookie"] = #kept > 0 and table.concat(kept, "; ") or nil
end


-- The plugin DEFINITIONS the model selected for this feature, emitted by
-- Config_lua into config_plugins.lua from the catalogue's active
-- `plugin.def` entries. Upstream sekreto's contract since the registry
-- was retired: a kind not passed in `plugins` is unknown to that Sekreto,
-- so the model's choice of plugin groups IS the SDK's provider vocabulary.
--
-- Only a genuine module-not-found is tolerated (this template run against
-- the raw tm/ tree, with no generated config beside it): anything else is
-- a plugin module that failed to LOAD, and that must reach the gate rather
-- than quietly leave the chain without a kind it was configured with.
local function feature_plugins(name)
  local ok, accessor = pcall(require, "config_plugins")
  if not ok then
    if type(accessor) == "string"
      and accessor:find("module 'config_plugins' not found", 1, true) ~= nil
    then
      return {}, nil
    end
    return nil, accessor
  end
  if type(accessor) == "function" then
    return accessor(name) or {}, nil
  end
  return {}, nil
end


function SecretsFeature.new()
  local self = setmetatable(BaseFeature.new(), SecretsFeature)
  self.version = "0.1.0"
  self.name = "secrets"
  self.active = true
  self.client = nil
  self.options = nil

  -- What prepare_auth was generated from: the config declares auth only
  -- where it places a credential, and composes Basic where the primary or a
  -- scheme the caller may choose is Basic.
  self._declared = false
  self._basic = false
  self._where = "header"
  self._credname = "Authorization"

  self._secretname = ""
  self._cache = true
  self._sek = nil

  -- Exchange state: nil config when off; the refresh credential, or the
  -- client's own id and secret, the chain resolved; and when the token
  -- bought is to be renewed.
  self._exchange = nil
  self._refresh = nil
  self._clientid = nil
  self._clientsecret = nil
  self._renewat = nil

  -- The RESOLVED credential (nil when none), the resolved flag the cache
  -- keeps, and the construction failure the transport gate refuses on.
  self._cred = nil
  self._resolved = false
  self._initerr = nil

  -- The context this feature was initialised against: where clean_add is,
  -- and the table the client's options are read from.
  self._rootctx = nil

  return self
end


-- Every value this feature resolves or buys is a secret the SDK handles,
-- and none arrives under an option key the intake registration saw.
function SecretsFeature:_register(value)
  local ctx = self._rootctx
  if ctx ~= nil and ctx.utility ~= nil and type(ctx.utility.clean_add) == "function" then
    ctx.utility.clean_add(ctx, value)
  end
end


-- init is sync by feature contract: build the chain, never look anything
-- up here.
function SecretsFeature:init(ctx, options)
  self.client = ctx.client
  self.options = options or {}
  self._rootctx = ctx
  self.active = (self.options["active"] == true)

  -- What prepare_auth places: the config declares auth only where it places
  -- a credential, and the client's scheme gives its kind and placement.
  local scheme = optionmod.auth_scheme(ctx)
  local auth = type(scheme) == "table" and scheme.auth or nil
  self._declared = optionmod.config_option(ctx, OPTION.auth) ~= nil
  self._basic = type(scheme) == "table" and scheme.kind == "basic"
  local where = type(auth) == "table" and auth["in"] or nil
  self._where = (where == "query" or where == "cookie") and where or "header"
  local credname = optionmod.config_option(ctx, OPTION["auth.name"])
  self._credname = (type(credname) == "string" and credname ~= "") and credname or "Authorization"

  if not self.active then
    return
  end

  -- The provider chain is asked for the credential by its option's id.
  self._secretname = optstr(self.options, "name", optionmod.slot_id(scheme) or "")
  self._cache = (self.options["cache"] ~= false)

  -- Exchange config, normalised once. Nil when off, so every later
  -- decision is a nil check.
  local xopts = helpers.to_map(self.options["exchange"])
  if xopts ~= nil and xopts["active"] == true then
    local statuses = {}
    if type(xopts["statuses"]) == "table" then
      for _, s in ipairs(xopts["statuses"]) do
        statuses[#statuses + 1] = math.floor(tonumber(s) or 0)
      end
    end
    if #statuses == 0 then
      statuses = { 401 }
    end
    self._exchange = {
      grant = xopts["grant"] == GRANT_CLIENT and GRANT_CLIENT or "refresh_token",
      path = optstr(xopts, "path", "auth/token"),
      url = optstr(xopts, "url", ""),
      method = optstr(xopts, "method", "POST"),
      request = optstr(xopts, "request", "refresh_token"),
      response = optstr(xopts, "response", "access_token"),
      scope = optstr(xopts, "scope", ""),
      statuses = statuses,
      retries = optnum(xopts, "retries", 1),
      redirect = xopts["redirect"] == "same-origin" and "same-origin" or "refuse",
    }
  end

  -- WRAP FIRST, before anything below can fail. The gate lives in the
  -- wrapper, so a chain that cannot be built must still find it installed
  -- - otherwise a construction failure would leave the ORIGINAL transport
  -- in place and every request would go out unauthenticated, which is the
  -- one outcome this feature exists to prevent. Wrapping whatever
  -- transport is current at init also means the exchange (when on) SEES
  -- responses, which is the only place expiry is ever discovered.
  local secrets_self = self
  local utility = ctx.utility
  local inner = utility.fetcher
  utility.fetcher = function(fctx, fullurl, fetchdef)
    return secrets_self:_transport(fctx, fullurl, fetchdef, inner)
  end

  -- The explicit credential, when set, is the first store in the chain.
  --
  -- WHICH option that is depends on the exchange. Without one, the secret
  -- being resolved IS the credential the transport sends, so the scheme's
  -- credential option is it. With one, the secret is a REFRESH token, or
  -- the client's own id and secret, and the credential option means the
  -- opposite thing - an access token the caller already holds - so the
  -- explicit seats belong to `refresh` and `client`, and the credential
  -- option is left alone to serve as the starting access token (see _hold).
  local seats = {}
  if self._exchange == nil then
    seats = { { self._secretname, optionmod.slot_option(ctx, scheme) } }
  elseif self._exchange.grant == GRANT_CLIENT then
    seats = { { CLIENT_ID, xopts["clientid"] }, { CLIENT_SECRET, xopts["clientsecret"] } }
  else
    seats = { { self._secretname, xopts["refresh"] } }
  end

  local specs = {}
  local seated = nil

  for _, seat in ipairs(seats) do
    local explicit = seat[2]
    if type(explicit) == "string" and explicit ~= "" then
      self:_register(explicit)
      local ok, key = pcall(sekreto.envkey, seat[1], "")
      if ok then
        seated = seated or {}
        seated[key] = explicit
      else
        -- An invalid secret `name` is a misconfiguration, and sekreto's own
        -- message says which. Refused at the gate rather than skipped.
        self._initerr = self._initerr or key
      end
    end
  end

  if seated ~= nil then
    specs[#specs + 1] = { kind = "memory", name = "options", values = seated }
  end

  -- The chain, entry by entry. A table is handed to sekreto verbatim - a
  -- live provider (callable `lookup`, duck-typed) or a spec, and a spec
  -- naming a kind this SDK was not generated with is refused by sekreto's
  -- constructor with its own message. Anything else - a bare kind name
  -- ("hashicorp"), a number, a nil hole - is refused HERE (see
  -- NOTAPROVIDER); the list is walked to its highest integer key so a hole
  -- cannot end it early. The first refusal is the one reported.
  local given = self.options["providers"]
  if given ~= nil then
    if type(given) ~= "table" then
      self._initerr = self._initerr
        or sekreto.SekretoError(NOTAPROVIDER .. tostring(given))
    else
      local last = 0
      for k in pairs(given) do
        if math.type(k) == "integer" and k > last then
          last = k
        end
      end
      for i = 1, last do
        local entry = given[i]
        if type(entry) == "table" then
          specs[#specs + 1] = entry
        else
          self._initerr = self._initerr
            or sekreto.SekretoError(NOTAPROVIDER .. tostring(entry))
        end
      end
    end
  end

  local plugs, perr = feature_plugins(self.name)
  if perr ~= nil then
    self._initerr = self._initerr or perr
  end

  -- Construction contacts nothing: a provider opens nothing until its
  -- first lookup. A refusal here (unknown kind, a plugin kind not passed
  -- in, a spec the kind rejects) is kept for the gate: init cannot fail
  -- the construction the way ts's throwing init does, so the transport
  -- refuses to send instead, which keeps a misconfigured chain
  -- fail-closed rather than silently unauthenticated.
  local ok, sek = pcall(sekreto.sekreto, {
    providers = specs,
    plugins = plugs or {},
    cache = self._cache,
    -- A vault provider's own requests meet the GET-only guard too.
    refuse = function(method, url) return getonly_refusal(url, method) end,
  })
  if not ok then
    self._initerr = self._initerr or sek
    return
  end
  self._sek = sek
end


-- The LIVE Sekreto instance, for callers who want arbitrary secrets or
-- redaction (the lua spelling of ts's public sekreto() accessor):
--
--   feature:sekreto():get("db.password")
--   feature:sekreto():redact(logline)
--
-- Never a clone: sekreto holds provider state that has to stay live to be
-- worth anything. Nil while the chain could not be built.
function SecretsFeature:sekreto()
  return self._sek
end


-- The resolved credential (nil when none) - the state the transport
-- injects. Tests and callers read it here rather than from the options
-- map, which this feature never mutates.
function SecretsFeature:credential()
  return self._cred
end


-- The construction failure the gate refuses on, or nil.
function SecretsFeature:init_error()
  return self._initerr
end


-- One resolution. A settled SUCCESS is kept only when caching is on
-- (`cache = false` means every request asks the chain again); a FAILURE
-- is never kept, so a transient vault outage does not poison the client
-- permanently - the next operation asks the chain again.
function SecretsFeature:_resolve()
  if self._initerr ~= nil then
    return self._initerr
  end

  if self._resolved and self._cache then
    return nil
  end

  local err = self:_resolve_once()
  if err ~= nil then
    self._resolved = false
    return err
  end

  self._resolved = true
  return nil
end


-- prepare_auth's decision: auth the config declares, not switched off by the caller.
function SecretsFeature:_authon()
  return self._declared and option(self._rootctx, OPTION["auth.active"]) ~= false
end


function SecretsFeature:_resolve_once()
  if self._sek == nil or not self:_authon() then
    return nil
  end

  if self._exchange ~= nil and self._exchange.grant == GRANT_CLIENT then
    for _, held in ipairs({ { "_clientid", CLIENT_ID }, { "_clientsecret", CLIENT_SECRET } }) do
      local ok, found = pcall(self._sek.tryget, self._sek, held[2])
      if not ok then
        return found
      end
      self:_register(found)
      self[held[1]] = found
    end
    return self:_hold()
  end

  -- Miss-vs-error: `tryget` answers nil for "no store has it" and RAISES
  -- for "a store could not answer" - only the miss falls through.
  local ok, found = pcall(self._sek.tryget, self._sek, self._secretname)
  if not ok then
    return found
  end
  self:_register(found)

  if self._exchange == nil then
    -- A hit is the credential. An UNCACHED miss after an earlier hit is a
    -- revocation: the chain now says no provider has the secret, so the
    -- resolved value must not keep going out on the wire - nil RETRACTS
    -- it. (An explicit credential option is never lost here: it seats FIRST
    -- in the chain as a memory provider, so the chain HITS while one is
    -- set and the miss branch is unreachable.)
    self._cred = found
    return nil
  end

  -- Exchanging: what the chain resolved is the REFRESH token, kept for
  -- every later purchase. A miss is not fatal here - an explicit credential
  -- option may already hold a usable access token, and the API is what gets to
  -- say whether it does.
  self._refresh = found

  return self:_hold()
end


function SecretsFeature:_hold()
  local given = self._cred
  if type(given) ~= "string" or given == "" then
    -- A starting access token supplied as the credential option.
    local rootctx = self._rootctx
    given = optionmod.slot_option(rootctx, optionmod.auth_scheme(rootctx))
    if type(given) == "string" and given ~= "" then
      self._cred = given
    end
  end
  if type(given) == "string" and given ~= "" then
    -- A starting access token was supplied. Spend it: if it is stale the
    -- API answers with an expiry status and the transport wrapper buys
    -- another, which is the same path expiry takes anyway.
    return nil
  end

  local _, err = self:_buy()
  return err
end


-- The transport wrapper: whatever transport was current at init, behind
-- the fail-closed gate.
function SecretsFeature:_transport(ctx, fullurl, fetchdef, inner)
  -- Fail-closed, at the ONE seam every wire path crosses. A construction
  -- failure or a provider ERROR refuses the request with sekreto's own
  -- message - never an unauthenticated send. resolve() is cached: a
  -- settled success is free, and with `cache = false` the chain is asked
  -- once per REQUEST, which is that option's meaning.
  local refused = self:_resolve()
  if type(refused) == "table" and refused.is_sdk_error then
    return nil, refused
  end
  if refused ~= nil then
    return nil, ctx:make_error("secrets_refused", sekreto.errmessage(refused))
  end
  self:_renew()

  -- Inject the resolved credential into THIS request, where prepare_auth
  -- placed the credential option; the chain-resolved value lives in feature
  -- state instead (see _cred), so the wrapper writes it here - same
  -- construction, same suppression rule - and the shared options map stays
  -- untouched.
  -- A call that passes its own credential header sends that, as
  -- prepare_auth leaves it, and buys nothing on its refusal.
  local own = self:_own(ctx)
  local cred = self._cred
  if type(cred) == "string" and cred ~= "" and not own then
    fullurl = self:_reauth(fullurl, fetchdef, cred)
  end

  if self._exchange == nil or own then
    return inner(ctx, fullurl, fetchdef)
  end

  return self:_with_refresh(ctx, fullurl, fetchdef, inner)
end


-- Replaces a token past the life its purchase stated. A failed purchase
-- leaves the token held for the API to judge, as a failed purchase on a
-- refusal does.
function SecretsFeature:_renew()
  if self._renewat ~= nil and os.time() >= self._renewat then
    self:_buy()
  end
end


-- Buy a token and try the request again when the API says the current one
-- is spent. The retry places the credential again, because prepare_auth
-- placed it before this request left and it carries the token that just
-- failed.
function SecretsFeature:_with_refresh(ctx, fullurl, fetchdef, inner)
  -- A refusal of an unauthenticated request is not an expired token, and
  -- retrying would transmit the credential that auth off withholds.
  if not self:_authon() then
    return inner(ctx, fullurl, fetchdef)
  end

  local max = self._exchange.retries
  local attempt = 0

  while true do
    -- The credential THIS attempt goes out with, captured before it
    -- leaves: it is what tells a stale refusal apart from a fresh one.
    local used = self._cred

    local res, err = inner(ctx, fullurl, fetchdef)

    if err ~= nil or attempt >= max or not self:_spent(res) then
      return res, err
    end

    -- Another request may have bought a token while this one was in
    -- flight (a coroutine-driven caller): spend what is current before
    -- buying, because a second exchange for a token that is already fresh
    -- is wasted, and on a provider that invalidates the previous
    -- credential on issuance it breaks the first request's own retry.
    local current = self._cred
    local token = nil

    if type(current) == "string" and current ~= "" and current ~= used then
      token = current
    else
      local bought, berr = self:_buy()
      if berr ~= nil then
        -- The purchase failed: answer with the API's own refusal rather
        -- than this one. The caller asked for data, and the refusal is
        -- the more useful of the two - the exchange error is a symptom.
        return res, nil
      end
      token = bought
    end

    fullurl = self:_reauth(fullurl, fetchdef, token)

    attempt = attempt + 1
  end
end


function SecretsFeature:_spent(res)
  if type(res) ~= "table" then
    return false
  end
  local status = helpers.to_int(vs.getprop(res, "status"))
  for _, s in ipairs(self._exchange.statuses) do
    if s == status then
      return true
    end
  end
  return false
end


-- Write the credential into the request where prepare_auth places it and
-- the way it writes it: a header, the query of the URL it returns, or the
-- cookie. With auth off a query or cookie credential is taken away instead.
function SecretsFeature:_reauth(url, fetchdef, token)
  if self:_signs() then
    return url
  end

  local headers = helpers.to_map(type(fetchdef) == "table" and fetchdef["headers"] or nil)

  if self._where ~= "header" then
    local name = option(self._rootctx, OPTION["auth.name"])
    if type(name) ~= "string" or name == "" then
      name = self._credname
    end
    if not self:_authon() then
      token = nil
    end
    if self._where == "query" then
      return requery(url, name, token)
    end
    if headers ~= nil then
      recookie(headers, name, token)
    end
    return url
  end

  -- As prepare_auth: with auth off the headers go as they are.
  if headers == nil or not self:_authon() then
    return url
  end
  local rootctx = self._rootctx

  local name = self:_headername()

  local value = token
  if self._basic then
    value = self:_pair(token)
  end

  local prefix = option(rootctx, OPTION["auth.prefix"])
  if type(prefix) ~= "string" then
    prefix = ""
  end

  -- The credential replaces a header of either name, whatever its case, as
  -- prepare_auth's does.
  local declared = string.lower(self._credname)
  for key in pairs(headers) do
    local lower = string.lower(tostring(key))
    if key ~= name and (lower == name or lower == declared) then
      headers[key] = nil
    end
  end

  if prefix == "" then
    headers[name] = value
  else
    headers[name] = prefix .. " " .. value
  end
  return url
end


-- The header prepare_auth writes: auth.name, or the declared name, lower-cased.
function SecretsFeature:_headername()
  local name = option(self._rootctx, OPTION["auth.name"])
  if type(name) ~= "string" or name == "" then
    name = self._credname
  end
  return string.lower(name)
end


-- prepare_auth's first exit: the call passes the credential header itself,
-- under the declared or the run-time name, in any case.
function SecretsFeature:_own(ctx)
  if self._where ~= "header" or type(ctx) ~= "table" then
    return false
  end
  local declared = string.lower(self._credname)
  local name = self:_headername()
  local function given(key, val)
    local lower = string.lower(tostring(key))
    return val ~= nil and val ~= false and (lower == name or lower == declared)
  end
  for _, arg in ipairs(helpers.call_args(ctx, "header")) do
    if given(arg.wire, arg.val) then
      return true
    end
  end
  local call = type(ctx.ctrl) == "table" and ctx.ctrl.headers or nil
  if type(call) == "table" then
    for key, val in pairs(call) do
      if given(key, val) then
        return true
      end
    end
  end
  return false
end


-- prepare_auth's other exit: a signing scheme's credential is the signature
-- the hmac feature writes on each attempt.
function SecretsFeature:_signs()
  local scheme = optionmod.auth_scheme(self._rootctx)
  return type(scheme) == "table" and scheme.kind == "hmac"
end


-- Under Basic the token is the user half: prepare_auth's pair.
function SecretsFeature:_pair(token)
  local rootctx = self._rootctx
  local pass = optionmod.slot_option(rootctx, optionmod.auth_scheme(rootctx), "pass")
  if pass == nil then
    pass = ""
  end
  local pair = base64(token .. ":" .. tostring(pass))
  self:_register(pair)
  return pair
end


-- Buy an access token with the refresh token.
function SecretsFeature:_buy()
  -- TEST MODE BUYS NOTHING. The test feature replaces the transport so no
  -- request leaves the process; an exchange here would be the one HTTP
  -- call it could not stop, and it would need a live token endpoint for a
  -- suite whose whole point is not needing one. A deterministic,
  -- obviously-fake token instead - the same answer make_options gives a
  -- required server variable, for the same reason.
  if self.client.mode ~= "live" then
    local token = "test-" .. self._exchange.response
    self._cred = token
    return token, nil
  end

  local token, err = self:_buy_once()
  if err ~= nil then
    return nil, err
  end

  self._cred = token
  return token, nil
end


function SecretsFeature:_buy_once()
  local x = self._exchange
  local client = x.grant == GRANT_CLIENT

  if client then
    for _, held in ipairs({
      { self._clientid, CLIENT_ID, "clientid" },
      { self._clientsecret, CLIENT_SECRET, "clientsecret" },
    }) do
      if type(held[1]) ~= "string" or held[1] == "" then
        return nil, sekreto.SekretoError(
          "secrets: no client credentials: the provider chain has no '" ..
          held[2] .. "', and " .. optionmod.feature_path("secrets", "exchange." .. held[3]) ..
          " is unset")
      end
    end
  elseif type(self._refresh) ~= "string" or self._refresh == "" then
    return nil, sekreto.SekretoError(
      "secrets: no refresh token: the provider chain has no '" ..
      self._secretname .. "', and " .. optionmod.feature_path("secrets", "exchange.refresh") ..
      " is unset")
  end

  -- Without exchange.url the token endpoint is RELATIVE to the base, which
  -- already carries whatever account or tenant segment the server URL declares.
  local base = option(self._rootctx, OPTION.base)
  if type(base) ~= "string" then
    base = ""
  end
  base = base:gsub("/+$", "")
  local url = base .. "/" .. (x.path:gsub("^/+", ""))
  if x.url ~= "" then
    url = x.url
  end

  -- The SDK's own transport, beneath every feature's wrapper: it holds the
  -- test feature's block and the GET-only guard, and the wrapped one would
  -- recurse on the first expiry.
  local rootctx = self._rootctx
  local fetch = function(at, fd)
    return fetcher_util(rootctx, at, fd)
  end

  -- The body is ENCODED, never concatenated: a refresh token (or a
  -- configured request-field name) carrying a quote, backslash or newline
  -- must arrive as that literal value, not as malformed JSON.
  local fetchdef = {
    method = x.method,
    headers = client and {
      ["content-type"] = "application/x-www-form-urlencoded",
      authorization = "Basic " .. self:_clientpair(),
    } or { ["content-type"] = "application/json" },
    body = client and self:_grantbody() or json.encode({ [x.request] = self._refresh }),
    -- Never followed by the client: a redirect would carry the refresh token on.
    redirect = "manual",
    -- Its own bound, in milliseconds: the timeout feature's wrapper is above it.
    timeout = 30000,
  }
  local res, err = fetch(url, fetchdef)

  -- By option alone, and only while the exchange stays on its own origin.
  local at = url
  for _ = 1, x.redirect == "same-origin" and REDIRECT_MAX or 0 do
    local next = err == nil and moved(url, at, res) or nil
    if next == nil then
      break
    end
    at = next
    res, err = fetch(at, fetchdef)
  end

  if type(err) == "table" and err.is_sdk_error then
    return nil, err
  end
  if err ~= nil then
    return nil, sekreto.SekretoError(
      "secrets: token exchange failed: " .. tostring(err) .. " from " .. url)
  end

  local status = type(res) == "table" and helpers.to_int(vs.getprop(res, "status")) or -1
  if status < 200 or status >= 300 then
    return nil, sekreto.SekretoError(
      "secrets: token exchange failed: " .. tostring(status) .. " from " .. url)
  end

  local body = nil
  local jf = vs.getprop(res, "json")
  if type(jf) == "function" then
    local ok, decoded = pcall(jf)
    if ok then
      body = decoded
    end
  else
    body = vs.getprop(res, "body")
    if type(body) == "string" then
      body = json.decode(body)
    end
  end

  local token = type(body) == "table" and body[x.response] or nil

  if type(token) ~= "string" or token == "" then
    return nil, sekreto.SekretoError(
      "secrets: token exchange returned no '" .. x.response .. "' field from " .. url)
  end

  self:_register(token)
  self._renewat = expiry(body["expires_in"])

  return token, nil
end


-- RFC 6749 §2.3.1: each half form-encoded before the pair is joined.
function SecretsFeature:_clientpair()
  local pair = base64(form_part(self._clientid) .. ":" .. form_part(self._clientsecret))
  self:_register(pair)
  return pair
end


function SecretsFeature:_grantbody()
  local scope = self._exchange.scope
  return "grant_type=" .. GRANT_CLIENT .. (scope == "" and "" or "&scope=" .. form_part(scope))
end


return SecretsFeature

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
-- FIRST provider - one named `options` - so an explicit value always wins,
-- by sekreto's own first-hit rule rather than by special-case logic.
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
-- the chain resolves is then a REFRESH token, which refreshes a short-lived
-- ACCESS token from a token endpoint (`exchange.path`, relative to
-- options.base); the access token is what every request carries, and when
-- a response status in `exchange.statuses` (401) says it is spent the
-- wrapper refreshes it and retries the same request once. Test mode refreshes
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
local fetcher_util = require("utility.fetcher").fetcher
local transfer = require("utility.transfer")
local getonly_refusal = require("utility.getonly")
local optionmod = require("utility.option")
local ascii = require("utility.ascii")
local bare_of = require("utility.origin").bare_of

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

-- Each kind's slots in the order the model lists them.
local SLOT_ORDER = { "key", "token", "user", "pass", "id", "secret", "scope", "refresh" }
local SLOT_RANK = {}
for i, slot in ipairs(SLOT_ORDER) do
  SLOT_RANK[slot] = i
end


-- Renewed a minute early, as sekreto renews its own tokens, and never within
-- a second of the refresh. A response without expires_in sets no expiry.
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
  local scheme = ascii.lower(parsed.scheme or "")
  return scheme .. "://" .. ascii.lower(parsed.host or "") .. ":" ..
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


-- The refresh token an answer gives in place of the one sent, by the name that
-- one had, else `refresh_token`. An exchange can also send a key or a password,
-- which it is asked with again whatever the answer holds.
local function reissued(x, body)
  if string.find(ascii.lower(x.request), "refresh", 1, true) == nil then
    return nil
  end
  for _, name in ipairs({ x.request, "refresh_token" }) do
    local value = body[name]
    if name ~= x.response and type(value) == "string" and value ~= "" then
      return value
    end
  end
  return nil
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
  local base, query, fragment = helpers.part_url(url)
  local kept, first = {}, nil
  if #query > 1 then
    for pair in string.gmatch(string.sub(query, 2) .. "&", "([^&]*)&") do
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
  return base .. (#kept == 0 and "" or "?" .. table.concat(kept, "&")) .. fragment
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
      and accessor:find("^module '[^']*config_plugins' not found") ~= nil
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

  -- What prepare_auth places: the config declares auth only where it places
  -- a credential, and the client's set gives each scheme's kind and placement.
  self._declared = false
  self._target = nil
  self._schemes = {}
  self._lone = true
  self._basic = false
  self._where = "header"
  self._credname = "Authorization"
  self._prefix = ""
  self._tokenid = nil

  -- Each record the chain is asked for, by its option's id: the name it is
  -- asked by, whether a scheme sends it, and what the chain gave.
  self._names = {}
  self._order = {}
  self._sends = {}
  self._held = {}

  self._secretname = ""
  self._refreshname = ""
  self._clientnames = { CLIENT_ID, CLIENT_SECRET }
  self._cache = true
  self._sek = nil

  -- Exchange state: nil config when off; the refresh token the chain gave
  -- last, and the one the next refresh sends; or the client's own id and
  -- secret; and when the token refreshed is to be renewed.
  self._exchange = nil
  self._stored = nil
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


-- Every value this feature resolves or refreshes is a secret the SDK handles,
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
  -- a credential, and the client's set gives each scheme's kind and
  -- placement, with auth on or off. A refreshed token goes to the scheme that
  -- refreshes its token, else to the set's first that sends a credential.
  local set = optionmod.declared_set(ctx)
  local schemes = {}
  for _, s in ipairs(type(set) == "table" and type(set.scheme) == "table" and set.scheme or {}) do
    if type(s) == "table" then
      schemes[#schemes + 1] = s
    end
  end
  local target = nil
  for _, s in ipairs(schemes) do
    if target == nil and s.feature == self.name then
      target = s
    end
  end
  for _, s in ipairs(schemes) do
    if target == nil and s.kind ~= "hmac" then
      target = s
    end
  end
  self._target = target
  self._schemes = schemes
  self._lone = #schemes == 1
  local auth = type(target) == "table" and type(target.auth) == "table" and target.auth or {}
  self._declared = optionmod.config_option(ctx, OPTION.auth) ~= nil
  self._basic = type(target) == "table" and target.kind == "basic"
  local where = auth["in"]
  self._where = (where == "query" or where == "cookie") and where or "header"
  self._credname = optstr(auth, "name", "Authorization")
  self._prefix = type(auth.prefix) == "string" and auth.prefix or ""
  self._tokenid = optionmod.slot_id(target)

  if not self.active then
    return
  end

  -- The provider chain is asked for each credential by its option's id, or
  -- for the one of a set of one scheme by the name the caller gives.
  local named = optstr(self.options, "name", nil)
  local function name_of(scheme, id)
    if self._lone and named ~= nil and id == optionmod.slot_id(scheme) then
      return named
    end
    return id
  end
  if target == nil or self._tokenid == nil then
    self._secretname = named or ""
  else
    self._secretname = name_of(target, self._tokenid)
  end
  -- A refresh token is asked for by its record's id, else the credential's name.
  local refreshid = nil
  if type(target) == "table" and target.feature == self.name and type(target.slot) == "table" then
    refreshid = target.slot.refresh
  end
  if type(refreshid) ~= "string" then
    self._refreshname = self._secretname
  elseif self._lone and named ~= nil then
    self._refreshname = named
  else
    self._refreshname = refreshid
  end
  self._cache = (self.options["cache"] ~= false)

  -- Exchange config, normalised once. Nil when off, so every later
  -- decision is a nil check. A set with no scheme to place a refreshed
  -- token refreshes none.
  local xopts = helpers.to_map(self.options["exchange"])
  if target ~= nil and xopts ~= nil and xopts["active"] == true then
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
  local specs = {}
  local seated = nil

  local function give(name, explicit)
    if type(explicit) ~= "string" or explicit == "" then
      return
    end
    self:_register(explicit)
    if name ~= "" then
      seated = seated or {}
      seated[name] = explicit
    end
  end
  local function value(id)
    return id ~= nil and option(ctx, OPTION[id]) or nil
  end

  -- A scheme that refreshes its token is asked for that token alone, and with
  -- the exchange on, the chain holds what refreshes it instead.
  for _, s in ipairs(schemes) do
    if self._exchange == nil or s ~= target then
      local own = optionmod.slot_id(s)
      local ids = {}
      if s.feature == self.name then
        ids = { own }
      else
        local slots = {}
        for slot in pairs(type(s.slot) == "table" and s.slot or {}) do
          slots[#slots + 1] = slot
        end
        table.sort(slots, function(a, b)
          local ra, rb = SLOT_RANK[a] or #SLOT_ORDER + 1, SLOT_RANK[b] or #SLOT_ORDER + 1
          if ra ~= rb then
            return ra < rb
          end
          return ascii.less(a, b)
        end)
        for _, slot in ipairs(slots) do
          ids[#ids + 1] = s.slot[slot]
        end
      end
      for _, id in ipairs(ids) do
        if type(id) == "string" and self._names[id] == nil then
          self._names[id] = name_of(s, id)
          self._order[#self._order + 1] = id
          give(name_of(s, id), value(id))
          if id == own then
            self._sends[id] = true
          end
        end
      end
    end
  end

  -- The exchange reads the records of the scheme it refreshes for, where the
  -- set has one, else the feature's own options.
  local slot = {}
  if type(target) == "table" and target.feature == self.name and type(target.slot) == "table" then
    slot = target.slot
  end
  local function seat(id, key)
    if id ~= nil then
      return value(id)
    end
    return xopts[key]
  end
  if self._exchange ~= nil and self._exchange.grant == GRANT_CLIENT then
    self._clientnames = { slot.id or CLIENT_ID, slot.secret or CLIENT_SECRET }
    give(self._clientnames[1], seat(slot.id, "clientid"))
    give(self._clientnames[2], seat(slot.secret, "clientsecret"))
    if slot.scope ~= nil then
      local scope = value(slot.scope)
      self._exchange.scope = type(scope) == "string" and scope or ""
    end
  elseif self._exchange ~= nil then
    give(self._refreshname, seat(slot.refresh, "refresh"))
  end

  -- Each value under its record's own name: keyed as environment variables,
  -- two records could meet under one key.
  if seated ~= nil then
    specs[#specs + 1] = {
      lookup = function(name) return seated[name] end,
      describe = function() return "options" end,
    }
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


-- What the chain resolved for a record, or the token the exchange holds
-- (nil when none): the state the transport places. Tests and callers read
-- it here, as the options never carry it.
function SecretsFeature:credential(id)
  if id == nil or id == self._tokenid then
    return self._cred
  end
  return self._held[id]
end


-- The construction failure the gate refuses on, or nil.
function SecretsFeature:init_error()
  return self._initerr
end


-- One resolution. A settled HIT is kept only when caching is on
-- (`cache = false` means every request asks the chain again); a FAILURE
-- is never kept, so a transient vault outage does not poison the client
-- permanently - the next operation asks the chain again. Nor is a MISS,
-- which sekreto never caches either.
function SecretsFeature:_resolve()
  if self._initerr ~= nil then
    return self._initerr
  end

  if self._resolved and self._cache then
    return nil
  end

  local hit, err = self:_resolve_once()
  self._resolved = err == nil and hit
  return err
end


-- prepare_auth's decision: auth the config declares, not switched off by the caller.
function SecretsFeature:_authon()
  return self._declared and option(self._rootctx, OPTION["auth.active"]) ~= false
end


-- Miss-vs-error: `tryget` answers nil for "no store has it" and RAISES for
-- "a store could not answer" - only the miss falls through.
function SecretsFeature:_secret(name)
  local ok, found = pcall(self._sek.tryget, self._sek, name)
  if not ok then
    return nil, found
  end
  self:_register(found)
  if found == nil then
    return nil, nil
  end
  return tostring(found), nil
end


-- Resolve once, answering whether a credential came out of it, and the
-- error that stopped it.
function SecretsFeature:_resolve_once()
  if self._sek == nil or not self:_authon() then
    return false, nil
  end

  -- Each record is asked of the chain by its id. A hit is the credential. An
  -- UNCACHED miss after an earlier hit is a revocation: the chain now says
  -- no provider has the secret, so the resolved value must not keep going
  -- out on the wire - nil RETRACTS it. (An explicit credential option is
  -- never lost here: it seats FIRST in the chain, so the chain HITS while
  -- one is set.) A credential each scheme sends decides the hit.
  local hit = true
  for _, id in ipairs(self._order) do
    local found, err = self:_secret(self._names[id])
    if err ~= nil then
      return false, err
    end
    self._held[id] = found
    if self._sends[id] and found == nil then
      hit = false
    end
  end

  -- The client-credentials grant asks the chain for the client's pair, not for `name`.
  if self._exchange ~= nil and self._exchange.grant == GRANT_CLIENT then
    local id, iderr = self:_secret(self._clientnames[1])
    if iderr ~= nil then
      return false, iderr
    end
    local secret, secreterr = self:_secret(self._clientnames[2])
    if secreterr ~= nil then
      return false, secreterr
    end
    self._clientid = id
    self._clientsecret = secret
    local holderr = self:_hold()
    return holderr == nil and hit, holderr
  end

  if self._exchange == nil then
    self._cred = self._tokenid ~= nil and self._held[self._tokenid] or nil
    return hit, nil
  end

  local found, err = self:_secret(self._refreshname)
  if err ~= nil then
    return false, err
  end
  if found == nil and self._secretname ~= "" and self._secretname ~= self._refreshname then
    found, err = self:_secret(self._secretname)
    if err ~= nil then
      return false, err
    end
  end

  -- Exchanging: the chain resolves the REFRESH token. A miss is not fatal:
  -- an explicit credential option may hold a usable access token. A chain that
  -- answers as before leaves the token an exchange gave in place of it.
  if found ~= self._stored then
    self._stored = found
    self._refresh = found
  end

  local holderr = self:_hold()
  return holderr == nil and hit, holderr
end


function SecretsFeature:_hold()
  local given = self._cred
  if type(given) ~= "string" or given == "" then
    -- A starting access token supplied as the credential option.
    given = self._tokenid ~= nil and option(self._rootctx, OPTION[self._tokenid]) or nil
    if type(given) == "string" and given ~= "" then
      self._cred = given
    end
  end
  if type(given) == "string" and given ~= "" then
    -- A starting access token was supplied. Spend it: if it is stale the
    -- API answers with an expiry status and the transport wrapper refreshes
    -- it, which is the same path expiry takes anyway.
    return nil
  end

  local _, err = self:_refresh_now()
  return err
end


-- The transport wrapper: whatever transport was current at init, behind
-- the fail-closed gate.
function SecretsFeature:_transport(ctx, fullurl, fetchdef, inner)
  if bare_of(ctx, fullurl, fetchdef) ~= nil then
    return inner(ctx, fullurl, fetchdef)
  end

  -- A call that passes the client's one credential itself needs nothing
  -- resolved or refreshed for it.
  local moved = transfer.transfer_of(ctx, fetchdef)
  local own = moved ~= nil and moved.names or helpers.own_names(ctx)
  local owned = self._target ~= nil and self:_owns(own, self._target)
  if self._initerr == nil and self._lone and owned then
    helpers.register_query(self._rootctx, fullurl)
    return inner(ctx, fullurl, fetchdef)
  end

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

  if self:_authon() then
    fullurl = self:_place(own, fullurl, fetchdef)
  end
  helpers.register_query(self._rootctx, fullurl)

  -- A refusal of the call's own credential is not one of an expired token.
  if self._exchange == nil or owned then
    return inner(ctx, fullurl, fetchdef)
  end

  return self:_with_refresh(ctx, fullurl, fetchdef, inner)
end


-- Whether a call passes a scheme's credential itself.
function SecretsFeature:_owns(own, scheme)
  for _, name in ipairs(helpers.scheme_names(self._rootctx, { scheme }, self._lone)) do
    if own[name] then
      return true
    end
  end
  return false
end


-- Place each credential of the set the chain or the exchange holds, where
-- prepare_auth placed the scheme's option, over what the caller set under a
-- scheme's name and beside what the call passes: prepare_auth runs before
-- this seam and reads the options, and what is held here never lands in them.
-- A signing scheme's keys are the signer's to read.
function SecretsFeature:_place(own, url, fetchdef)
  local signing = optionmod.feature_option(self._rootctx, "hmac", "active") == true
  local held = {}
  local lacking = {}
  for _, scheme in ipairs(self._schemes) do
    local signs = scheme.kind == "hmac"
    if not (signs and signing) and not self:_owns(own, scheme) then
      local id = optionmod.slot_id(scheme)
      local value = nil
      if scheme == self._target then
        value = self._cred
      elseif not signs and id ~= nil then
        value = self._held[id]
      end
      if type(value) == "string" and value ~= "" then
        held[#held + 1] = { scheme = scheme, value = value }
      else
        lacking[#lacking + 1] = scheme
      end
    end
  end

  if #held > 0 then
    local headers = type(fetchdef) == "table" and fetchdef["headers"] or nil
    for _, name in ipairs(helpers.drop_caller(self._rootctx, headers, own, lacking)) do
      url = requery(url, name, nil)
    end
  end
  for _, each in ipairs(held) do
    url = self:_reauth(url, fetchdef, each.value, each.scheme)
  end
  return url
end


-- Replaces a token past the life its refresh stated. A failed refresh
-- leaves the token held for the API to judge, as a failed refresh on a
-- refusal does.
function SecretsFeature:_renew()
  if self._renewat ~= nil and os.time() >= self._renewat then
    self:_refresh_now()
  end
end


-- Refresh the token and try the request again when the API says the current one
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

    -- Another request may have refreshed a token while this one was in
    -- flight (a coroutine-driven caller): use what is current before
    -- refreshing, because a second exchange for a token that is already fresh
    -- is wasted, and on a provider that invalidates the previous
    -- credential on issuance it breaks the first request's own retry.
    local current = self._cred
    local token = nil

    if type(current) == "string" and current ~= "" and current ~= used then
      token = current
    else
      local refreshed, berr = self:_refresh_now()
      if berr ~= nil then
        -- The refresh failed: answer with the API's own refusal rather
        -- than this one. The caller asked for data, and the refusal is
        -- the more useful of the two - the exchange error is a symptom.
        return res, nil
      end
      token = refreshed
    end

    transfer.cancel_body(res)
    -- The token is renewed for the calls after this one even where its stream is spent.
    local body, spent = transfer.resend_body(fetchdef)
    if spent then
      return nil, transfer.body_spent(ctx, res, nil, "repeated with the new token")
    end
    local def = {}
    for k, v in pairs(fetchdef) do
      def[k] = v
    end
    def["body"] = body
    fetchdef = def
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


-- Where prepare_auth placed a scheme's credential, the target's by default:
-- a header, the query of the URL it returns, or the cookie. A set of one
-- scheme takes the client's auth.name and auth.prefix options.
function SecretsFeature:_reauth(url, fetchdef, token, scheme)
  scheme = scheme or self._target
  local target = self._target == nil or scheme == self._target
  local auth = type(scheme) == "table" and type(scheme.auth) == "table" and scheme.auth or {}
  local where, declared, basic = self._where, self._credname, self._basic
  if not target then
    local at = auth["in"]
    where = (at == "query" or at == "cookie") and at or "header"
    declared = optstr(auth, "name", "Authorization")
    basic = scheme.kind == "basic"
  end
  local rootctx = self._rootctx
  local given = self._lone and option(rootctx, OPTION["auth.name"]) or nil
  local name = (type(given) == "string" and given ~= "") and given or declared

  if where == "query" then
    return requery(url, name, token)
  end

  local headers = helpers.to_map(type(fetchdef) == "table" and fetchdef["headers"] or nil)
  if headers == nil then
    return url
  end

  if where == "cookie" then
    local cookies = helpers.sent_cookies(headers, { name })
    cookies[#cookies + 1] = name .. "=" .. token
    helpers.set_cookies(headers, cookies)
    return url
  end

  local value = basic and self:_pair(token, scheme) or token
  local prefix = auth.prefix
  if self._lone then
    prefix = option(rootctx, OPTION["auth.prefix"])
  end
  if type(prefix) ~= "string" then
    prefix = ""
  end

  -- Empty prefix (raw apiKey credential) must not add a leading space.
  local wire = helpers.fold(name)
  helpers.drop_headers(headers, { wire })
  headers[wire] = prefix == "" and value or prefix .. " " .. value
  return url
end


-- Under Basic the token is the user half: prepare_auth's pair.
function SecretsFeature:_pair(token, scheme)
  scheme = scheme or self._target
  local pass = optionmod.held_option(self._rootctx, optionmod.slot_id(scheme, "pass"))
  if type(pass) ~= "string" then
    pass = ""
  end
  local pair = base64(token .. ":" .. pass)
  self:_register(pair)
  return pair
end


-- Refresh an access token with the refresh token.
function SecretsFeature:_refresh_now()
  -- TEST MODE REFRESHES NOTHING. The test feature replaces the transport so no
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

  local token, err = self:_refresh_once()
  if err ~= nil then
    return nil, err
  end

  self._cred = token
  return token, nil
end


function SecretsFeature:_refresh_once()
  local x = self._exchange
  local client = x.grant == GRANT_CLIENT
  local refresh = self._refresh

  -- Each named by the option the caller sets it with.
  local target = self._target
  local slot = {}
  if type(target) == "table" and target.feature == self.name and type(target.slot) == "table" then
    slot = target.slot
  end
  local function path(id, key)
    if id ~= nil and OPTION[id] ~= nil then
      return OPTION[id].path
    end
    return optionmod.feature_path("secrets", key)
  end
  if client then
    local held = {
      { value = self._clientid, name = self._clientnames[1], at = path(slot.id, "exchange.clientid") },
      { value = self._clientsecret, name = self._clientnames[2], at = path(slot.secret, "exchange.clientsecret") },
    }
    for _, each in ipairs(held) do
      if type(each.value) ~= "string" or each.value == "" then
        return nil, sekreto.SekretoError(
          "secrets: no client credentials: the provider chain has no '" ..
          each.name .. "', and " .. each.at .. " is unset")
      end
    end
  elseif type(refresh) ~= "string" or refresh == "" then
    return nil, sekreto.SekretoError(
      "secrets: no refresh token: the provider chain has no '" .. self._refreshname ..
      ((self._secretname ~= "" and self._secretname ~= self._refreshname)
        and ("' or '" .. self._secretname) or "") ..
      "', and " .. path(slot.refresh, "exchange.refresh") .. " is unset")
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
    body = client and self:_grantbody() or json.encode({ [x.request] = refresh }),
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
    transfer.cancel_body(res)
    res, err = fetch(at, fetchdef)
  end

  if err ~= nil then
    transfer.cancel_body(res)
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
    transfer.cancel_body(res)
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

  if type(jf) ~= "function" then
    transfer.cancel_body(res)
  end

  if type(token) ~= "string" or token == "" then
    return nil, sekreto.SekretoError(
      "secrets: token exchange returned no '" .. x.response .. "' field from " .. url)
  end

  self:_register(token)

  -- The endpoint may refuse the token sent from now on, or revoke both.
  local next = not client and reissued(x, body) or nil
  if next ~= nil then
    self:_register(next)
    if self._refresh == refresh then
      self._refresh = next
    end
  end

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

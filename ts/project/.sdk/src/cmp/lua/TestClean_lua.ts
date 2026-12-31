import {
  cmp,
  File,
  Content,
  cleanSkips,
  fact,
} from '@voxgig/sdkgen'

import {
  KIT,
} from '@voxgig/apidef'

import { luaPackage } from './utility_lua'


// The canary sweep, the lua port of TestClean_ts.ts: see that component.
const TestClean = cmp(function TestClean(props: any) {
  const { model } = props.ctx$
  const authFact = fact(model.main[KIT], 'auth')
  const { target } = props

  const auth = {
    suppressed: authFact.suppressed,
    where: authFact.in,
    name: 'header' === authFact.in
      ? authFact.name.toLowerCase() : authFact.name,
    basic: authFact.basic,
  }

  File({ name: 'clean_test.' + target.ext }, () =>
    Content(render(model, auth, cleanSkips(model))))
})


function luabool(b: boolean): string {
  return b ? 'true' : 'false'
}


function luastr(s: string): string {
  return '"' + String(s).replace(/\\/g, '\\\\').replace(/"/g, '\\"') + '"'
}


function render(model: any, auth: {
  suppressed: boolean, where: string, name: string, basic: boolean
}, skips: { body: string, raw: string[], answer: string }): string {
  return `-- ${model.const.Name} SDK clean test
--
-- The canary sweep: every credential slot holds a distinctive value, every
-- diagnostic feature this SDK ships is switched on with a capturing sink, a
-- real operation runs through every outcome, and every string that leaves
-- is searched for the canaries and their encoded forms; further sweeps do
-- the same for a body of bytes, a response of bytes and a capability URL.
-- With clean off the canary MUST show.

local json = require("dkjson")
local vs = require("${luaPackage(model)}.utility.struct.struct")
local sdk = require("${model.name}_sdk")
local runner = require("test.runner")
local BaseFeature = require("${luaPackage(model)}.feature.base_feature")
local ascii = require("${luaPackage(model)}.utility.ascii")
local media = require("${luaPackage(model)}.utility.media")


-- Generated: the credential's wire placement is fixed when the SDK is built.
local AUTH = {
  suppressed = ${luabool(auth.suppressed)},
  where = ${luastr(auth.where)},
  name = ${luastr(auth.name)},
  basic = ${luabool(auth.basic)},
}

-- Generated: why no body of bytes is swept, "" where a write sends one, and why
-- no answer is.
local NO_BODY = ${luastr(skips.body)}
local NO_ANSWER = ${luastr(skips.answer)}

-- Generated: the operations that answer a plain call with text or bytes.
local RAW_ANSWERS = {${skips.raw.map((name) => '[' + luastr(name) + '] = true').join(', ')}}

local CANARY = {
  credential = "CANARY-APIKEY-k9x2m7q4p1",
  secret = "CANARY-SECRET-w3e8r5t2y6",
  header = "CANARY-HEADER-z1x4c7v0b3",
  value = "CANARY-VALUE-n5m8b2v9c4",
}

local MASK = "[redacted]"

-- Busted's progress marks share stdout, so a suite line starts a line of
-- its own.
local function say(line)
  io.write("\\n", line, "\\n")
end


local B64_ALPHABET =
  "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

local function base64(text)
  local out = {}
  local size = #text
  local index = 1
  while index <= size do
    local rest = size - index + 1
    local a = string.byte(text, index)
    local b = string.byte(text, index + 1) or 0
    local c = string.byte(text, index + 2) or 0
    local word = (a << 16) | (b << 8) | c
    local chunk = {}
    for shift = 18, 0, -6 do
      local at = (word >> shift) & 0x3f
      chunk[#chunk + 1] = string.sub(B64_ALPHABET, at + 1, at + 1)
    end
    if rest == 1 then
      chunk[3] = "="
      chunk[4] = "="
    elseif rest == 2 then
      chunk[4] = "="
    end
    out[#out + 1] = table.concat(chunk)
    index = index + 3
  end
  return table.concat(out)
end


local function percent(text)
  return (string.gsub(text, "[^%w%-_%.~!%*'%(%)]", function(c)
    return string.format("%%%02X", string.byte(c))
  end))
end


-- Every form a canary can travel in.
local FORMS = {}
for _, v in ipairs({ CANARY.credential, CANARY.secret, CANARY.header, CANARY.value }) do
  FORMS[#FORMS + 1] = v
  FORMS[#FORMS + 1] = base64(v)
  FORMS[#FORMS + 1] = percent(v)
end
FORMS[#FORMS + 1] = base64(CANARY.credential .. ":" .. CANARY.secret)

-- Every other credential record holds a canary of its own, which the client
-- registers by the record's secret flag, wherever the model moves it.
local RECORDS = {}
do
  local filling = runner.credential(CANARY.credential, CANARY.secret)
  local ids = {}
  for id, entry in pairs(require("${luaPackage(model)}.schema").OPTION) do
    if type(entry) == "table" and entry.active == true and entry.secret == true
      and runner.walk(filling, runner.setting_path(id)) == nil then
      ids[#ids + 1] = id
    end
  end
  table.sort(ids, ascii.less)
  for i, id in ipairs(ids) do
    RECORDS[i] = { id, "CANARY-RECORD" .. (i - 1) .. "-" .. (string.gsub(id, "[^%w]", "")) .. "-q7w3e1" }
    FORMS[#FORMS + 1] = RECORDS[i][2]
    FORMS[#FORMS + 1] = base64(RECORDS[i][2])
    FORMS[#FORMS + 1] = percent(RECORDS[i][2])
  end
end


-- The marker a body of bytes carries.
local CONTENT = "CANARY-CONTENT-b7n3v9x1c5"

-- The marker a response of bytes carries, as the transport hands it on.
local RESPONSE = "CANARY-RESPONSE-k2m8q4w6z0"

-- A secret that the SDK is never told of, which only its field's name gives away.
local FIELD = "CANARY-FIELD-h4g7j2k9l1"

-- Each text states it in a field that a cleaned structure masks by name.
local ANSWERS = {
  { name = "json", media = "application/json",
    text = '{ "id":"i1", "access_token" : "' .. FIELD .. '", "size": 12345678901234567890 }' },
  { name = "nested", media = "application/json",
    text = '{"id":"i1","note":"{\\\\"password\\\\":\\\\"' .. FIELD .. '\\\\"}"}' },
  { name = "events", media = "text/event-stream",
    text = 'data: {"token":"' .. FIELD .. '"}\\n\\ndata: {"id":"i1"}\\n' },
  { name = "lines", media = "application/json",
    text = '{"id":"i1"}\\n{"apikey":"' .. FIELD .. '"}\\n' },
  { name = "cut", media = "application/json",
    text = '{"id":"i1","access_token":"' .. FIELD },
}

-- Every value this SDK accepts as a raw body: a string, of bytes or text.
local CARRIERS = {
  { name = "string", make = function() return CONTENT end },
}


-- Header tables keep the caller's spelling; the assertion should not care.
local function header(map, name)
  for k, v in pairs(map or {}) do
    if type(k) == "string" and ascii.lower(k) == ascii.lower(name) then
      return v
    end
  end
  return nil
end


local function leaks(text)
  local found = {}
  for _, f in ipairs(FORMS) do
    if string.find(text, f, 1, true) ~= nil then
      found[#found + 1] = f
    end
  end
  return found
end


-- The forms bytes travel in once copied: text, a list of byte values (also
-- keyed by index, as a table dump prints one), hex, base64.
local function content_leaks(text, marker)
  marker = marker or CONTENT
  local flat = string.gsub(text, "%s+", "")
  local values = string.gsub(string.gsub(flat, '"%d+":', ""), "%d+=", "")
  local bytes = {}
  for i = 1, #marker do
    bytes[i] = tostring(string.byte(marker, i))
  end
  local hex = string.gsub(marker, ".", function(c)
    return string.format("%02x", string.byte(c))
  end)
  local found = {}
  if string.find(text, marker, 1, true) ~= nil then
    found[#found + 1] = "text"
  end
  if string.find(values, table.concat(bytes, ","), 1, true) ~= nil then
    found[#found + 1] = "byte values"
  end
  if string.find(ascii.lower(flat), hex, 1, true) ~= nil then
    found[#found + 1] = "hex"
  end
  if string.find(flat, base64(marker), 1, true) ~= nil then
    found[#found + 1] = "base64"
  end
  return found
end


local function tojson(val)
  local ok, text = pcall(json.encode, val, {
    exception = function() return "null" end,
  })
  if ok and type(text) == "string" then
    return text
  end
  return "<json failed: " .. tostring(text) .. ">"
end


-- A generic table dump, the way a REPL or a logger prints a value: it
-- honours __tostring, as print does, and otherwise walks every field.
local function dump(val, depth, seen)
  depth = depth or 0
  seen = seen or {}
  if type(val) == "string" then
    return string.format("%q", val)
  end
  if type(val) ~= "table" then
    return tostring(val)
  end
  local mt = getmetatable(val)
  if type(mt) == "table" and mt.__tostring ~= nil then
    return tostring(val)
  end
  if seen[val] or depth > 8 then
    return "{...}"
  end
  seen[val] = true
  local parts = {}
  for k, v in pairs(val) do
    parts[#parts + 1] = tostring(k) .. "=" .. dump(v, depth + 1, seen)
  end
  seen[val] = nil
  return "{" .. table.concat(parts, ", ") .. "}"
end


local function copy(tbl)
  local out = {}
  for k, v in pairs(tbl) do
    out[k] = v
  end
  return out
end


local function append(sinks, more)
  for _, s in ipairs(more) do
    sinks[#sinks + 1] = s
  end
end


-- Every default form a value leaves in: the SDK's JSON encoding, tostring,
-- a table dump, and an error's own fields.
local function surfaces(name, val)
  local out = {}
  local function push(kind, fn)
    local ok, text = pcall(fn)
    if ok and text ~= nil then
      out[#out + 1] = { name = name .. ":" .. kind, text = tostring(text) }
    end
  end
  push("json", function() return tojson(val) end)
  push("string", function() return tostring(val) end)
  push("dump", function() return dump(val) end)
  if type(val) == "table" then
    if type(val.to_json) == "function" then
      push("tojson", function() return val:to_json() end)
    end
    if val.is_sdk_error == true then
      push("msg", function() return val.msg end)
      push("result", function() return dump(val.result) end)
      push("spec", function() return dump(val.spec) end)
    end
  end
  return out
end


-- Captures the serialised context from inside the pipeline: what a hook
-- author would hand to a logger.
local CaptureFeature = {}
CaptureFeature.__index = CaptureFeature
setmetatable(CaptureFeature, { __index = BaseFeature })

function CaptureFeature.new(sinks)
  local self = setmetatable(BaseFeature.new(), CaptureFeature)
  self.name = "capture"
  self.version = "0.0.1"
  self.active = true
  -- A constructor searches a feature's fields for secrets, and would read every
  -- sink again for each client.
  self.keep = function(stage, ctx) append(sinks, surfaces("ctx@" .. stage, ctx)) end
  return self
end

function CaptureFeature:init(_ctx, _options) end
function CaptureFeature:PreRequest(ctx) self.keep("PreRequest", ctx) end
function CaptureFeature:PreResponse(ctx) self.keep("PreResponse", ctx) end
function CaptureFeature:PreUnexpected(ctx) self.keep("PreUnexpected", ctx) end


-- What a signed URL states beside its signature, which no mask may hide.
local PLAIN = { "host", "3600", "application/x-canary-plain", "attachment; filename=plain.bin" }


-- Asks each call, once it has its answer, whether it hides the plain words.
local PlainFeature = {}
PlainFeature.__index = PlainFeature
setmetatable(PlainFeature, { __index = BaseFeature })

function PlainFeature.new(seen)
  local self = setmetatable(BaseFeature.new(), PlainFeature)
  self.name = "plain"
  self.version = "0.0.1"
  self.active = true
  self.ask = function(ctx) seen[#seen + 1] = ctx.utility.clean(ctx, table.concat(PLAIN, " ")) end
  return self
end

function PlainFeature:init(_ctx, _options) end
function PlainFeature:PreResponse(ctx) self.ask(ctx) end


-- A feature that raises from inside the pipeline, quoting the request it
-- saw: an error make_error never handled. The unexpected variant raises
-- from PreUnexpected instead, which fires inside make_error.
local ThrowFeature = {}
ThrowFeature.__index = ThrowFeature
setmetatable(ThrowFeature, { __index = BaseFeature })

function ThrowFeature.new(unexpected)
  local self = setmetatable(BaseFeature.new(), ThrowFeature)
  self.name = "throwhook"
  self.version = "0.0.1"
  self.active = true
  self.unexpected = unexpected == true
  return self
end

function ThrowFeature:init(_ctx, _options) end
function ThrowFeature:PreResponse(ctx)
  if not self.unexpected then error("hook saw " .. tojson(ctx.spec)) end
end
function ThrowFeature:PreUnexpected(ctx)
  if self.unexpected then error("hook saw " .. tojson(ctx.spec)) end
end


-- A feature that refuses the operation with the SDK's own error, as rbac
-- does, whose code quotes a registered value.
local DenyFeature = {}
DenyFeature.__index = DenyFeature
setmetatable(DenyFeature, { __index = BaseFeature })

function DenyFeature.new()
  local self = setmetatable(BaseFeature.new(), DenyFeature)
  self.name = "denyhook"
  self.version = "0.0.1"
  self.active = true
  return self
end

function DenyFeature:init(_ctx, _options) end
function DenyFeature:PrePoint(ctx)
  ctx.out["point"] = ctx:make_error("denied:" .. CANARY.value, "denied")
end


-- A stream that fails while the caller iterates it, quoting a credential.
local StreamThrowFeature = {}
StreamThrowFeature.__index = StreamThrowFeature
setmetatable(StreamThrowFeature, { __index = BaseFeature })

function StreamThrowFeature.new()
  local self = setmetatable(BaseFeature.new(), StreamThrowFeature)
  self.name = "streamthrow"
  self.version = "0.0.1"
  self.active = true
  return self
end

function StreamThrowFeature:init(_ctx, _options) end
function StreamThrowFeature:PreDone(ctx)
  ctx.result.stream = function()
    return function() error("stream saw " .. CANARY.credential) end
  end
end


-- A stream that succeeds, so the pipeline's terminal step never runs.
local StreamOkFeature = {}
StreamOkFeature.__index = StreamOkFeature
setmetatable(StreamOkFeature, { __index = BaseFeature })

function StreamOkFeature.new()
  local self = setmetatable(BaseFeature.new(), StreamOkFeature)
  self.name = "streamok"
  self.version = "0.0.1"
  self.active = true
  return self
end

function StreamOkFeature:init(_ctx, _options) end
function StreamOkFeature:PreDone(ctx)
  local items = { ctx.result.resdata or {} }
  ctx.result.stream = function()
    local i = 0
    return function()
      i = i + 1
      return items[i]
    end
  end
end


-- Drops the result once the record holds it, so a later step fails.
local StepFailFeature = {}
StepFailFeature.__index = StepFailFeature
setmetatable(StepFailFeature, { __index = BaseFeature })

function StepFailFeature.new()
  local self = setmetatable(BaseFeature.new(), StepFailFeature)
  self.name = "stepfail"
  self.version = "0.0.1"
  self.active = true
  return self
end

function StepFailFeature:init(_ctx, _options) end
function StepFailFeature:PreResult(ctx) ctx.result = nil end


local function response(status, data, headers)
  local h = { ["content-type"] = "application/json" }
  for k, v in pairs(headers or {}) do
    h[ascii.lower(k)] = v
  end
  return {
    status = status,
    statusText = status < 400 and "OK" or "ERR",
    headers = h,
    json = function() return data end,
    body = tojson(data),
  }, nil
end


-- A response under the type it declares, as the transport hands one on: read
-- into text, and marked where it did not read as JSON. Bytes unless the caller
-- says what it holds.
local function text_response(status, ctype, text)
  text = text or RESPONSE
  local data, unreadable = media.read_json(text)
  return {
    status = status,
    statusText = status < 400 and "OK" or "ERR",
    headers = { ["content-type"] = ctype },
    json = function() return data end,
    body = text,
    unreadable = unreadable,
  }, nil
end


-- What a call may ask of its error: to raise it, and to explain the call.
local VARIANTS = {
  { name = "throw", ctrl = function() return {} end },
  { name = "explain", ctrl = function() return { explain = {} } end },
  { name = "nothrow", ctrl = function() return { throw = false, explain = {} } end },
}


local SCENARIOS = {
  { name = "ok", respond = function()
    return response(200, { id = "i1", name = "n1" },
      { ["x-session-token"] = "RESP-TOKEN-a1b2c3d4e5" })
  end },
  { name = "notfound", respond = function()
    return response(404, { error = "no such record" })
  end },
  { name = "server", respond = function()
    return response(500, { error = "boom" })
  end },
  -- The URL of a client whose key goes in the query.
  { name = "transport", respond = function(url)
    return nil, 'socket hang up (URL was: "' .. url .. '?key=' .. CANARY.credential .. '")'
  end },
  { name = "notjson", respond = function()
    return {
      status = 200,
      statusText = "OK",
      headers = {},
      json = function() error("Unexpected token < in JSON") end,
      body = "<html>",
    }, nil
  end },
}


-- True when this SDK was generated with the named feature.
local function has_feature(name)
  local ok, features = pcall(require, "features")
  return ok and type(features) == "table" and features[name] ~= nil
end


-- Offline, as every generated suite is: test mode resolves a required server
-- variable to test-<name>, and with the test feature off the scenario's own
-- transport answers.
local function offline(opts)
  local out = {}
  for k, v in pairs(opts) do
    out[k] = v
  end
  if has_feature("test") then
    local feature = {}
    for k, v in pairs(type(opts.feature) == "table" and opts.feature or {}) do
      feature[k] = v
    end
    local test = { active = false }
    for k, v in pairs(type(feature.test) == "table" and feature.test or {}) do
      test[k] = v
    end
    feature.test = test
    out.feature = feature
  end
  out.test = { active = true }
  return out
end


-- The maps given, each over those before it, as a spread writes them.
local function spread(...)
  local out = {}
  for i = 1, select("#", ...) do
    for k, v in pairs(select(i, ...) or {}) do
      out[k] = v
    end
  end
  return out
end


-- A client the sweep cannot build leaves nothing swept: a harness error, not
-- a leak.
local function construct(opts)
  local ok, client = pcall(runner.extended_client, offline(opts))
  if not ok then
    error("clean harness: the client could not be constructed, so nothing was swept: " ..
      tostring(client), 0)
  end
  return client
end


-- The options the client's set binds, its credential's first.
local KEYS = runner.set_ids(runner.set_of())

-- The values a sweep's client registers. Where the client takes no
-- credential, nothing else registers the credential canary the scenarios quote.
local VALUES = { CANARY.value }
if #KEYS == 0 then
  VALUES[#VALUES + 1] = CANARY.credential
end


-- A signing scheme places no credential in the request: its signature is
-- written on the transport's own copy, which no diagnostic reads.
local function signs()
  local client = construct(runner.credential(CANARY.credential, CANARY.secret))
  local name = vs.getpath(runner.at_home(client:options()), "auth.scheme")
  local sets = vs.getpath(client:get_root_ctx().config, "sets")
  for _, set in ipairs(type(sets) == "table" and sets or {}) do
    if set.name == name and type(set.scheme) == "table" then
      local every = #set.scheme > 0
      for _, s in ipairs(set.scheme) do
        if s.kind ~= "hmac" then every = false end
      end
      return every
    end
  end
  return false
end


-- Every diagnostic feature this SDK ships, on, with a capturing sink.
local function diagnostics(sinks)
  local function capture(name)
    return function(rec) append(sinks, surfaces(name, rec)) end
  end

  local feature = {}
  if has_feature("log") then
    local logger = {}
    for _, level in ipairs({ "trace", "debug", "info", "warn", "error", "fatal" }) do
      logger[level] = function(_, msg) append(sinks, surfaces("log." .. level, msg)) end
    end
    feature.log = { active = true, logger = logger }
  end
  if has_feature("debug") then
    feature.debug = { active = true, trace = true, sink = capture("debug") }
  end
  if has_feature("audit") then
    feature.audit = { active = true, sink = capture("audit") }
  end
  if has_feature("telemetry") then
    feature.telemetry = { active = true, exporter = capture("telemetry") }
  end
  if has_feature("cost") then
    feature.cost = { active = true, sink = capture("cost") }
  end
  if has_feature("metrics") then
    feature.metrics = { active = true }
  end
  if has_feature("clienttrack") then
    feature.clienttrack = { active = true }
  end
  if has_feature("retry") then
    feature.retry = { active = true, count = 1, delay = { min = 0 } }
  end
  return feature
end


local function make_sdk(scenario, sinks, cleanopts, extra, auth)
  local feature = diagnostics(sinks)

  local clean = { values = { table.unpack(VALUES) } }
  for k, v in pairs(cleanopts or {}) do
    clean[k] = v
  end

  local extend = { CaptureFeature.new(sinks) }
  for _, f in ipairs(extra or {}) do
    extend[#extend + 1] = f
  end

  local opts = spread(runner.credential(CANARY.credential, CANARY.secret), {
    headers = { ["X-Custom-Token"] = CANARY.header },
    clean = clean,
    feature = feature,
    extend = extend,
    utility = {
      fetcher = function(_ctx, url, fetchdef) return scenario.respond(url, fetchdef) end,
    },
    auth = auth,
  })
  for _, record in ipairs(RECORDS) do
    runner.place(opts, runner.setting_path(record[1]), record[2])
  end
  return construct(opts)
end


-- The first operation that completes against a plain 200: with no
-- arguments, else with every path parameter its points declare filled in.
-- With data asked for, the first whose answer the SDK reads.
local function usable_op(data)
  local plain = construct(spread(runner.credential(CANARY.credential), {
    utility = { fetcher = function() return response(200, { id = "i1" }) end },
  }))
  local config = require("${luaPackage(model)}.config_shared")()
  local entities = type(config.entity) == "table" and config.entity or {}

  local accessors = {}
  for k, v in pairs(getmetatable(plain)) do
    if type(k) == "string" and string.match(k, "^%u") and type(v) == "function" then
      accessors[#accessors + 1] = k
    end
  end
  table.sort(accessors, ascii.less)

  local rank = { list = 0, load = 1 }
  for _, accessor in ipairs(accessors) do
    local ok, inst = pcall(plain[accessor], plain)
    if ok and type(inst) == "table" and type(inst.get_name) == "function"
      and type(entities[inst:get_name()]) == "table"
    then
      local ops = {}
      for op in pairs(entities[inst:get_name()].op or {}) do
        ops[#ops + 1] = op
      end
      table.sort(ops, function(a, b)
        return (rank[a] or 2) < (rank[b] or 2) or ((rank[a] or 2) == (rank[b] or 2) and a < b)
      end)
      for _, op in ipairs(ops) do
        local opdef = entities[inst:get_name()].op[op]
        if type(inst[op]) == "function" and not (data and RAW_ANSWERS[inst:get_name() .. "." .. op]) then
          local filled = {}
          local points = type(opdef) == "table" and opdef.points or nil
          for _, point in ipairs(type(points) == "table" and points or {}) do
            local params = type(point) == "table" and type(point.args) == "table"
              and point.args.params or nil
            for _, p in ipairs(type(params) == "table" and params or {}) do
              if type(p) == "table" and type(p.name) == "string" then
                filled[p.name] = "p1"
              end
            end
          end
          for _, match in ipairs({ {}, filled }) do
            local cok, out, err = pcall(inst[op], plain[accessor](plain), copy(match), {})
            if cok and err == nil and out ~= nil then
              return { accessor = accessor, op = op, match = match }
            end
          end
        end
      end
    end
  end
  return nil
end


-- What a call on a point must give: each path parameter, and each field its
-- selector requires.
local function given(point)
  local match = {}
  local params = type(point.args) == "table" and point.args.params or nil
  for _, p in ipairs(type(params) == "table" and params or {}) do
    if type(p) == "table" and type(p.name) == "string" then
      match[p.name] = "p1"
    end
  end
  local exist = type(point.select) == "table" and point.select.exist or nil
  for _, name in ipairs(type(exist) == "table" and exist or {}) do
    match[name] = match[name] or "p1"
  end
  return match
end


-- The first operation with a point that is wanted, with all that a call on that
-- point needs filled in, and that point.
local function point_op(wanted)
  local plain = construct(runner.credential(CANARY.credential))
  local config = require("${luaPackage(model)}.config_shared")()
  local entities = type(config.entity) == "table" and config.entity or {}

  local accessors = {}
  for k, v in pairs(getmetatable(plain)) do
    if type(k) == "string" and string.match(k, "^%u") and type(v) == "function" then
      accessors[#accessors + 1] = k
    end
  end
  table.sort(accessors, ascii.less)

  for _, accessor in ipairs(accessors) do
    local ok, inst = pcall(plain[accessor], plain)
    if ok and type(inst) == "table" and type(inst.get_name) == "function"
      and type(entities[inst:get_name()]) == "table"
    then
      local opdefs = entities[inst:get_name()].op or {}
      local ops = {}
      for op in pairs(opdefs) do
        ops[#ops + 1] = op
      end
      table.sort(ops, ascii.less)
      for _, op in ipairs(ops) do
        local points = type(opdefs[op]) == "table" and opdefs[op].points or nil
        for _, point in ipairs(type(points) == "table" and points or {}) do
          if type(point) == "table" and wanted(point, op) and type(inst[op]) == "function" then
            local match = given(point)
            local action = type(point.select) == "table" and point.select["$action"] or nil
            if action ~= nil then
              match["$action"] = action
            end
            return { accessor = accessor, op = op, match = match, point = point }
          end
        end
      end
    end
  end
  return nil
end


-- A write that sends a raw body the model marks binary.
local function binary_op()
  local writes = { create = true, patch = true, update = true }
  return point_op(function(point, op)
    local body = point.body
    return writes[op] == true and type(body) == "table" and body.kind == "raw" and body.binary == true
  end)
end


-- One whose answer hands out a link to a file.
local function link_op()
  return point_op(function(point) return type(point.links) == "table" end)
end


-- Skips a sweep of a body of bytes, where no write sends one.
local function skip_body()
  assert.are_not.equal("", NO_BODY, "a write of this SDK sends a binary body, and no accessor reaches it")
  pending(NO_BODY)
end


local function drive(client, target, ctrl, sinks, data)
  -- A caller may keep the record it passed rather than read ctrl.explain.
  local held = ctrl.explain
  local ent = client[target.accessor](client)
  local args = copy(target.match)
  for k, v in pairs(data or {}) do
    args[k] = v
  end
  local ok, out, err = pcall(ent[target.op], ent, args, ctrl)
  if not ok then
    err = out
    out = nil
  end
  if err ~= nil then
    append(sinks, surfaces("error", err))
  end
  if out ~= nil then
    append(sinks, surfaces("result", out))
  end
  -- Raw, as a caller copying the match into another query reads it.
  append(sinks, surfaces("match", ent:match_get()))
  if ctrl.explain ~= nil then
    append(sinks, surfaces("explain", ctrl.explain))
  end
  if held ~= nil and held ~= ctrl.explain then
    append(sinks, surfaces("explain:held", held))
  end
  return err
end


-- A capability URL: another origin's presigned address, with a marker in its
-- path and in a query value.
local CAP_HOST = "files.example.net"
local CAP_PATH = "CANARY-CAPPATH-r6t1y8u3i5"
local CAP_SIG = "CANARY-CAPSIG-o2p7a4s9d3"
local CAPABILITY = "https://" .. CAP_HOST .. "/" .. CAP_PATH .. "/object.bin?sig=" .. CAP_SIG ..
  "&x0=host&x1=3600&x2=application%2Fx-canary-plain&x3=attachment%3B%20filename%3Dplain.bin"

local CAP_FORMS = {}
for _, v in ipairs({ CAP_PATH, CAP_SIG }) do
  CAP_FORMS[#CAP_FORMS + 1] = v
  CAP_FORMS[#CAP_FORMS + 1] = base64(v)
  CAP_FORMS[#CAP_FORMS + 1] = percent(v)
end

local function capability_leaks(text)
  local found = {}
  for _, f in ipairs(CAP_FORMS) do
    if string.find(text, f, 1, true) ~= nil then
      found[#found + 1] = f
    end
  end
  return found
end


-- How many of the texts a client masks are ones that the capability URL holds.
local function kept(client)
  local count = 0
  for _, value in ipairs(client:get_root_ctx().cleancfg.values) do
    local held = string.find(CAPABILITY, value, 1, true) ~= nil
    for _, word in ipairs(PLAIN) do
      held = held or string.find(word, value, 1, true) ~= nil
    end
    count = count + (held and 1 or 0)
  end
  return count
end


-- An answer that holds the link wherever the point says one stands, in the
-- record its response transform takes.
local function handed(target, status)
  local body, headers = { id = "i1" }, {}
  for _, link in ipairs(target.point.links) do
    local name = string.match(link.url, "^header:(.*)$")
    if name ~= nil then
      -- Another URL than the record's, which its mask would hide.
      headers[name] = string.gsub(CAPABILITY, CAP_HOST, "other.example.net")
    else
      runner.place(body, link.url, CAPABILITY)
    end
  end
  if target.op == "list" then
    body = { body }
  end
  local at = string.match(tostring((target.point.transform or {}).res), "^\`body%.(.+)\`$")
  if at ~= nil then
    local whole = {}
    runner.place(whole, at, body)
    body = whole
  end
  return response(status, body, headers)
end


-- The entity that a call resolves to is the caller's data, not a diagnostic.
local function diagnostic(sinks)
  local out = {}
  for _, s in ipairs(sinks) do
    if string.find(s.name, "^result:") == nil then
      out[#out + 1] = s
    end
  end
  return out
end


-- Every transfer this SDK can make, as the generator defines a slot: a read
-- is a load whose point answers raw bytes; a write the first of update, patch
-- and create whose point sends them, an unnamed one only beside an unnamed
-- read.
local function binary_slots()
  local plain = construct(runner.credential(CANARY.credential))
  local config = require("${luaPackage(model)}.config_shared")()
  local entities = type(config.entity) == "table" and config.entity or {}

  local accessors = {}
  for k, v in pairs(getmetatable(plain)) do
    if type(k) == "string" and string.match(k, "^%u") and type(v) == "function" then
      accessors[#accessors + 1] = k
    end
  end
  table.sort(accessors, ascii.less)

  local function raw(side)
    return type(side) == "table" and side.kind == "raw" and side.binary == true
  end
  local function named(point)
    local select = type(point.select) == "table" and point.select or {}
    return type(select["$action"]) == "string" and select["$action"] or ""
  end

  local out = {}
  for _, accessor in ipairs(accessors) do
    local ok, inst = pcall(plain[accessor], plain)
    if ok and type(inst) == "table" and type(inst.get_name) == "function"
      and type(entities[inst:get_name()]) == "table"
    then
      local opdefs = entities[inst:get_name()].op or {}
      local function points(op)
        local list = type(opdefs[op]) == "table" and opdefs[op].points or nil
        return type(list) == "table" and list or {}
      end
      local found, reads = {}, {}
      for _, point in ipairs(points("load")) do
        local slot = type(point) == "table" and named(point) or nil
        if slot ~= nil and raw(point.response) and reads[slot] == nil then
          reads[slot] = true
          found[#found + 1] = { slot = slot, way = "read", point = point, media = point.response.media }
        end
      end
      local writes = {}
      for _, op in ipairs({ "update", "patch", "create" }) do
        for _, point in ipairs(points(op)) do
          local slot = type(point) == "table" and named(point) or nil
          if slot ~= nil and raw(point.body) and writes[slot] == nil and (slot ~= "" or reads[""]) then
            writes[slot] = true
            found[#found + 1] = { slot = slot, way = "write", point = point, media = point.body.media }
          end
        end
      end
      for _, f in ipairs(found) do
        out[#out + 1] = { accessor = accessor, slot = f.slot, way = f.way, match = given(f.point),
          media = f.media }
      end
    end
  end
  return out
end


-- What the other origin answers once the redirect is followed. The denied
-- body is written unescaped, as a server writes it.
local function far_answer(status, body, ctype, url)
  return { status = status, body = body,
    headers = { ["content-type"] = ctype, ["content-location"] = url,
      ["content-length"] = tostring(#body) } }
end

local FAR = {
  { name = "ok", answer = function(url, slot)
    if slot.way == "read" then
      return far_answer(200, CONTENT, slot.media, url)
    end
    return far_answer(200, '{"id":"p1"}', "application/json", url)
  end },
  { name = "denied", answer = function(url)
    return far_answer(403, '{"error":"signature expired","url":"' .. url .. '"}',
      "application/json", url)
  end },
  { name = "transport", answer = function(url)
    return { fail = 'connection reset (URL was: "' .. url .. '")' }
  end },
}


-- Whether the SDK's own transport can run here: it needs LuaSocket, and
-- LuaSec for https.
local function live_transport()
  local http_ok = pcall(require, "socket.http")
  local ssl_ok = pcall(require, "ssl")
  return http_ok and ssl_ok
end


local function drain(source)
  if type(source) == "function" then
    while source() ~= nil do end
  end
end


-- LuaSocket, scripted where the SDK's transport hands it the built request:
-- the API redirects every transfer to the capability URL, and that origin
-- answers as far does. http.request sends a request and http.open reads a
-- download as it arrives, so both stand in, each in its own shape.
local function with_transport(far, slot, hops, fn)
  local http = require("socket.http")
  local request, open = http.request, http.open

  local function answer(url, method)
    hops[#hops + 1] = url
    if string.sub(url, 1, #CAP_HOST + 9) ~= "https://" .. CAP_HOST .. "/" then
      local get = method == "GET" or method == "HEAD"
      return { status = get and 302 or 307, body = "",
        headers = { location = CAPABILITY, ["content-length"] = "0" } }
    end
    return far.answer(url, slot)
  end

  http.request = function(reqt)
    drain(reqt.source)
    local a = answer(reqt.url, ascii.upper(reqt.method or "GET"))
    if a.fail ~= nil then
      return nil, a.fail
    end
    if type(reqt.sink) == "function" then
      reqt.sink(a.body)
      reqt.sink(nil)
    end
    return 1, a.status, a.headers, "HTTP/1.1 " .. a.status
  end

  http.open = function(host, port)
    local url, method, a
    local left = ""
    local conn = {
      c = {
        settimeout = function() end,
        receive = function(_, max)
          if left == "" then
            return nil, "closed", ""
          end
          local n = type(max) == "number" and max or #left
          local chunk = string.sub(left, 1, n)
          left = string.sub(left, n + 1)
          return chunk
        end,
      },
    }
    function conn:sendrequestline(m, uri)
      method = ascii.upper(m)
      url = "https://" .. host .. ((port == 443 or port == nil) and "" or ":" .. port) .. uri
    end
    function conn:sendheaders() end
    function conn:sendbody(_, source) drain(source) end
    function conn:receivestatusline()
      a = answer(url, method)
      if a.fail ~= nil then
        error(a.fail, 0)
      end
      left = a.body
      return a.status
    end
    function conn:receiveheaders() return a.headers end
    function conn:close() end
    return conn
  end

  local ok, out = pcall(fn)
  http.request, http.open = request, open
  if not ok then
    error(out, 0)
  end
  return out
end


-- A live client, as a transfer's redirect is followed only live; the other
-- origin is one a write may follow to when listed.
local function capability_sdk(sinks, listed, cleanopts, extra)
  local feature = diagnostics(sinks)
  -- An empty table is a map to the option check, so no host is no option.
  feature.binary = { active = false }
  if listed then
    feature.binary.hosts = { CAP_HOST }
  end
  -- Live, a signing scheme is refused without its feature.
  if signs() then
    feature.hmac = { active = true }
  end
  local clean = { values = { table.unpack(VALUES) } }
  for k, v in pairs(cleanopts or {}) do
    clean[k] = v
  end
  local extend = { CaptureFeature.new(sinks) }
  append(extend, extra or {})
  local ok, client = pcall(runner.extended_client, spread({
    base = "https://api.example.test",
  }, runner.credential(CANARY.credential, CANARY.secret), {
    feature = feature,
    extend = extend,
    clean = clean,
  }))
  if not ok then
    error("clean harness: the live client could not be constructed, so nothing was swept: " ..
      tostring(client), 0)
  end
  return client
end


local function transfer(client, slot, ctrl, sinks)
  local held = ctrl.explain
  local ent = client[slot.accessor](client)
  ent:data_set(copy(slot.match))
  ent:match_set(copy(slot.match))
  local handle = ent:binary(slot.slot ~= "" and slot.slot or nil)
  local ok, out, err
  if slot.way == "read" then
    ok, out, err = pcall(handle.bytes, handle, nil, ctrl)
  else
    ok, out, err = pcall(handle.put, handle, CONTENT, nil, ctrl)
  end
  if not ok then
    err = out
    out = nil
  end
  if err ~= nil then
    append(sinks, surfaces("error", err))
  end
  if out ~= nil then
    append(sinks, surfaces("result", out))
  end
  append(sinks, surfaces("match", ent:match_get()))
  if ctrl.explain ~= nil then
    append(sinks, surfaces("explain", ctrl.explain))
  end
  if held ~= nil and held ~= ctrl.explain then
    append(sinks, surfaces("explain:held", held))
  end
  append(sinks, surfaces("sdk", client))
  return err
end


describe("clean", function()

  it("no credential leaves the SDK in any form", function()
    local target = usable_op()
    if target == nil then
      pending("no operation of this SDK completes against a plain 200; nothing to sweep")
      return
    end

    local sinks = {}
    local errors = {}
    local explains = {}

    for _, scenario in ipairs(SCENARIOS) do
      for _, variant in ipairs(VARIANTS) do
        local client = make_sdk(scenario, sinks)
        local ctrl = variant.ctrl()
        local err = drive(client, target, ctrl, sinks)
        local key = scenario.name .. "/" .. variant.name
        if err ~= nil then
          errors[key] = err
        end
        if ctrl.explain ~= nil then
          explains[key] = ctrl.explain
        end
        append(sinks, surfaces("sdk", client))
        append(sinks, surfaces("retry", client._retry))
      end
    end

    -- A name given at run time replaces the declared one: the match leaves
    -- out whichever name prepare_auth placed. A set of several schemes
    -- takes no name.
    if #((runner.set_of() or {}).scheme or {}) < 2 then
      drive(make_sdk(SCENARIOS[1], sinks, nil, nil, { name = "zzcred" }), target, {}, sinks)
    end

    -- A credential mistyped as a table is rejected by validation, whose
    -- message quotes the value it rejected.
    if #KEYS > 0 then
      local built, rejected = pcall(sdk.new, runner.at_path(offline(spread(
        runner.credential({ value = CANARY.credential }), { clean = { values = { CANARY.value } } }))))
      assert.is_false(built, "a credential mistyped as a table should be rejected")
      append(sinks, surfaces("rejected", rejected))
    end

    -- An error a feature hook raises, quoting the request, skips make_error.
    -- PreUnexpected fires only inside make_error, so its variant needs a
    -- failing response to reach it.
    local hooked = make_sdk(SCENARIOS[1], sinks, nil, { ThrowFeature.new() })
    local unexpected = make_sdk(SCENARIOS[2], sinks, nil, { ThrowFeature.new(true) })
    for _, client in ipairs({ hooked, unexpected }) do
      local hookerr = drive(client, target, { explain = {} }, sinks)
      assert.is_truthy(string.find(tostring(hookerr), "hook saw", 1, true),
        "the throwing hook should fail the operation")
    end

    -- A step's own error reaches make_error without passing through done().
    local stepped = drive(make_sdk(SCENARIOS[1], sinks, nil, { StepFailFeature.new() }),
      target, { explain = {} }, sinks)
    assert.is_not_nil(stepped, "the failing step should fail the operation")

    -- A feature's own error keeps its code, which is cleaned like the message.
    local denied = drive(make_sdk(SCENARIOS[1], sinks, nil, { DenyFeature.new() }), target, {}, sinks)
    assert.is_not_nil(denied, "the refusing hook should fail the operation")

    -- Iterating a stream runs inside the same catch path as the operation,
    -- and the explain record the caller passed is cleaned however it ends.
    -- A step's error raises from the stream, as it fails the operation. The
    -- caller stops at the first item, leaving the stream open.
    for _, case in ipairs({
      { name = "stream", extra = { StreamThrowFeature.new() }, raises = true },
      { name = "stream-ok", extra = { StreamOkFeature.new() } },
      { name = "stream-plain", extra = {} },
      { name = "stream-step", extra = { StepFailFeature.new() }, raises = true },
    }) do
      local streamed = make_sdk(SCENARIOS[1], sinks, nil, case.extra)
      local sent = streamed[target.accessor](streamed)
      local explain = {}
      local sok, streamerr = pcall(function()
        for _ in sent:stream(target.op, { reqmatch = copy(target.match) },
          { ctrl = { explain = explain } }) do break end
      end)
      assert.are.equal(case.raises == true, not sok, case.name .. ": only the failing stream throws")
      if not sok then
        append(sinks, surfaces(case.name, streamerr))
      end
      assert.is_not_nil(next(explain), case.name .. ": the explain record was not filled")
      append(sinks, surfaces(case.name .. ":explain", explain))
    end

    -- A client given no clean block at all masks by the schema defaults.
    local bare = construct(spread(runner.credential(CANARY.credential, CANARY.secret), {
      headers = { ["X-Custom-Token"] = CANARY.header },
      utility = {
        fetcher = function(_ctx, url, fetchdef) return SCENARIOS[2].respond(url, fetchdef) end,
      },
    }))
    local barerr = drive(bare, target, {}, sinks)
    assert.is_not_nil(barerr, "the 404 scenario must fail without a clean block")

    -- The raw path returns its failure rather than raising it.
    local direct = make_sdk(SCENARIOS[4], sinks):direct({ path = "raw" })
    assert.is_false(direct.ok, "a transport failure should fail direct()")
    append(sinks, surfaces("direct", direct.err))

    -- A registered value used as a property name is masked; names that
    -- mask alike are all kept.
    local named = hooked:get_utility().clean(hooked:get_root_ctx(),
      { [CANARY.header] = 1, [CANARY.value] = 2, plain = 3 })
    assert.are.same({ [MASK] = 1, [MASK .. "#1"] = 2, plain = 3 }, named)
    append(sinks, surfaces("named", named))

    -- The clean registry holds every credential in plain form, and is no option.
    local held = runner.at_home(construct(runner.credential(CANARY.credential)):options())
    local heldjson = tojson(held)
    if #KEYS > 0 then
      assert.are.equal(CANARY.credential, runner.walk(held, KEYS[1]))
    end
    local at, upto = string.find(heldjson, CANARY.credential, 1, true)
    local heldrest = at and (heldjson:sub(1, at - 1) .. heldjson:sub(upto + 1)) or heldjson
    assert.are.same({}, leaks(heldrest),
      "options() carries a credential beyond the option the caller set: " .. heldjson)

    local leaked = {}
    for _, s in ipairs(sinks) do
      local found = leaks(s.text)
      if 0 < #found then
        leaked[#leaked + 1] = s.name .. " [" .. table.concat(found, ", ") .. "]"
      end
    end

    say("clean: swept " .. #sinks .. " surface(s), " .. #leaked .. " leak(s)")
    local recorded = {}
    for i, record in ipairs(RECORDS) do
      recorded[i] = runner.path_of(record[1])
    end
    say("clean: " .. #RECORDS .. " other credential record(s) carried a canary" ..
      (#RECORDS > 0 and ": " .. table.concat(recorded, ", ") or ""))

    assert.are.equal(0, #leaked, "credential leaked through: " .. table.concat(leaked, "; "))

    -- The positive half: the slot the credential travelled in is masked,
    -- and an unregistered token in a response header is masked by name.
    local notfound = errors["notfound/throw"]
    assert.is_not_nil(notfound, "the 404 scenario must fail")
    assert.are.equal(404, notfound.status)
    local spec = notfound.spec or {}
    if not AUTH.suppressed and not signs() then
      if AUTH.where == "query" then
        assert.are.equal(MASK, header(spec.query, AUTH.name))
      elseif AUTH.where == "cookie" then
        local cookie = tostring(header(spec.headers, "cookie"))
        assert.is_truthy(string.find(cookie, MASK, 1, true), "cookie: " .. cookie)
      else
        local cred = tostring(header(spec.headers, AUTH.name))
        assert.is_truthy(string.sub(cred, -#MASK) == MASK, AUTH.name .. ": " .. cred)
      end
    end
    assert.are.equal(MASK, header(spec.headers, "x-custom-token"))
    assert.are.equal("denied:" .. MASK, denied.code)
    assert.are.equal(MASK, header((barerr.spec or {}).headers, "x-custom-token"))

    if has_feature("retry") then
      local retried = make_sdk(SCENARIOS[4], {})
      drive(retried, target, {}, {})
      local kept = retried._retry.retries[1].error
      assert.is_truthy(string.find(kept, "?key=" .. MASK, 1, true), "the retry record reads: " .. kept)
    end

    local explained = explains["ok/explain"] or {}
    assert.is_not_nil(explained.result, "the explain record should carry the result")
    assert.are.equal(MASK, header(explained.result.headers, "x-session-token"))
  end)


  it("the sweep can see a leak: clean switched off shows the credential", function()
    local target = usable_op()
    if target == nil then
      pending("no operation of this SDK completes against a plain 200; nothing to sweep")
      return
    end

    local sinks = {}
    local client = make_sdk(SCENARIOS[2], sinks, { active = false })
    local err = drive(client, target, {}, sinks)
    assert.is_not_nil(err)

    -- Explaining a failure must not cost it its error.
    local explained = drive(make_sdk(SCENARIOS[2], {}, { active = false }), target, { explain = {} }, {})
    assert.are.equal(err.msg, explained and explained.msg, "with clean off, explain lost the error")

    local seen = 0
    for _, s in ipairs(sinks) do
      if 0 < #leaks(s.text) then
        seen = seen + 1
      end
    end
    assert.is_true(0 < seen, "with clean off, nothing showed the canary: the sweep is blind")

    if not AUTH.suppressed and not signs() then
      local text = tojson(err.spec)
      -- Of two schemes that share a name, only the later one's value goes out.
      local given = { CANARY.credential, CANARY.secret, base64(CANARY.credential .. ":" .. CANARY.secret) }
      for _, record in ipairs(RECORDS) do given[#given + 1] = record[2] end
      local carried = false
      for _, value in ipairs(given) do
        carried = carried or string.find(text, value, 1, true) ~= nil
      end
      assert.is_true(carried, "the raw spec should carry the credential when clean is off")
    end
  end)


  -- A feature's name is not a field name: a feature called secrets does not
  -- make its settings secret, though a sensitive field inside it still is.
  -- Seeded records keyed by entity name and id are not read at all, and nor
  -- are rbac's rules, keyed by entity and operation names.
  it("a feature's name is read as a name", function()
    local client = construct(spread(runner.credential(CANARY.credential), {
      feature = {
        secrets = { active = false, providers = { { name = "ZZNAME-feat123", token = "ZZTOKEN-feat456" } } },
        rbac = { active = false, rules = { ["zztoken.load"] = "PLAINRULE-k7j5h3g1" } },
        test = { active = false, entity = { zztoken = { ZZTOKEN01 = { note = "PLAINRECORD-t5r3e1w9" } } } },
      },
    }))
    local clean = client:get_utility().clean
    local ctx = client:get_root_ctx()
    assert.are.equal("ZZNAME-feat123 " .. MASK, clean(ctx, "ZZNAME-feat123 ZZTOKEN-feat456"))
    assert.are.equal("record PLAINRECORD-t5r3e1w9", clean(ctx, "record PLAINRECORD-t5r3e1w9"))
    assert.are.equal("rule PLAINRULE-k7j5h3g1", clean(ctx, "rule PLAINRULE-k7j5h3g1"))
  end)


  -- In test mode, where a required option is not asked for.
  it("the generated config's own clean block is honoured", function()
    local utility = construct({}):get_utility()
    local cfgclean = { keys = { "zzsens" }, values = { "CONFIG-SEEDED-1" } }
    local config = { options = runner.at_path({ clean = cfgclean }) }
    local ctx = {
      utility = utility,
      config = config,
      options = runner.at_path({ clean = { values = { "CALLER-SEEDED-2" } }, test = { active = true } }),
    }
    ctx.options = utility.make_options(ctx)
    assert.are.equal("a " .. MASK .. " b " .. MASK,
      utility.clean(ctx, "a CONFIG-SEEDED-1 b CALLER-SEEDED-2"))
    assert.are.same({ my_zzsens = MASK, other = "y" }, utility.clean(ctx, { my_zzsens = "x", other = "y" }))
    assert.are.same({ keys = { "zzsens" }, values = { "CONFIG-SEEDED-1" } }, cfgclean)
  end)


  -- A clean setting is configuration, not a credential, wherever the model
  -- places it: a list of key names is not masked for holding one.
  it("a clean setting registers nothing where the model places it", function()
    local utility = construct({}):get_utility()
    local ctx = {
      utility = utility,
      config = { options = {} },
      options = runner.at_path({ clean = { keys = { "key", "pass" } } }),
    }
    ctx.options = utility.make_options(ctx)
    assert.are.equal("a key pass b", utility.clean(ctx, "a key pass b"))
    assert.are.same({ pass = MASK }, utility.clean(ctx, { pass = "v" }))
  end)


  it("no body of bytes leaves the SDK in any form", function()
    local target = binary_op()
    if target == nil then
      skip_body()
      return
    end

    local sinks = {}
    local sent = {}
    local errors = {}
    local explains = {}

    for _, carrier in ipairs(CARRIERS) do
      for index = 1, 4 do
        local scenario = SCENARIOS[index]
        for _, variant in ipairs(VARIANTS) do
          local key = carrier.name .. "/" .. scenario.name .. "/" .. variant.name
          -- The transport is where the bytes are meant to arrive, whole.
          local seen = { name = scenario.name, respond = function(url, fetchdef)
            sent[key] = fetchdef.body
            return scenario.respond(url, fetchdef)
          end }
          local client = make_sdk(seen, sinks)
          local ctrl = variant.ctrl()
          local err = drive(client, target, ctrl, sinks, { ["$body"] = carrier.make() })
          if err ~= nil then
            errors[key] = err
          end
          if ctrl.explain ~= nil then
            explains[key] = ctrl.explain
          end
          append(sinks, surfaces("sdk", client))
        end
      end
    end

    local leaked = {}
    for _, s in ipairs(sinks) do
      local found = content_leaks(s.text)
      if 0 < #found then
        leaked[#leaked + 1] = s.name .. " [" .. table.concat(found, ", ") .. "]"
      end
    end

    say("clean: content swept " .. #sinks .. " surface(s), " .. #leaked .. " leak(s)")

    assert.are.equal(0, #leaked, "a body of bytes leaked through: " .. table.concat(leaked, "; "))

    -- The request itself is untouched: what the transport was handed is the body.
    for _, carrier in ipairs(CARRIERS) do
      assert.are.equal(CONTENT, sent[carrier.name .. "/notfound/throw"],
        carrier.name .. ": the transport was handed something else")
    end

    -- The positive half: where the body was, what describes it now is.
    local desc = { ["binary$"] = "bytes", size = #CONTENT, type = target.point.body.media }
    for _, carrier in ipairs(CARRIERS) do
      local failed = errors[carrier.name .. "/notfound/throw"]
      assert.is_not_nil(failed, carrier.name .. ": the 404 scenario must fail")
      assert.are.same(desc, (failed.spec or {}).body, carrier.name .. ": the failed spec")
      local explained = explains[carrier.name .. "/ok/explain"] or {}
      assert.are.same(desc, (explained.spec or {}).body, carrier.name .. ": the explain record")
    end
  end)


  it("the sweep can see a body: clean switched off shows the bytes", function()
    local target = binary_op()
    if target == nil then
      skip_body()
      return
    end

    for _, carrier in ipairs(CARRIERS) do
      local sinks = {}
      local client = make_sdk(SCENARIOS[2], sinks, { active = false })
      local err = drive(client, target, {}, sinks, { ["$body"] = carrier.make() })
      assert.is_not_nil(err, carrier.name .. ": the 404 scenario must fail")

      local seen = 0
      for _, s in ipairs(sinks) do
        if 0 < #content_leaks(s.text) then
          seen = seen + 1
        end
      end
      assert.is_true(0 < seen,
        carrier.name .. ": with clean off, nothing showed the bytes: the sweep is blind")
    end
  end)


  it("no response of bytes leaves the SDK in any form", function()
    local target = usable_op(true)
    if target == nil then
      pending(NO_ANSWER)
      return
    end

    local sinks = {}
    local errors = {}

    for _, status in ipairs({ 200, 404, 500 }) do
      for _, variant in ipairs(VARIANTS) do
        local scenario = { name = "bytes", respond = function()
          return text_response(status, "audio/wav")
        end }
        local client = make_sdk(scenario, sinks)
        local err = drive(client, target, variant.ctrl(), sinks)
        if err ~= nil then
          errors[status .. "/" .. variant.name] = err
        end
        append(sinks, surfaces("sdk", client))
      end
    end

    local leaked = {}
    for _, s in ipairs(sinks) do
      local found = content_leaks(s.text, RESPONSE)
      if 0 < #found then
        leaked[#leaked + 1] = s.name .. " [" .. table.concat(found, ", ") .. "]"
      end
    end

    say("clean: response swept " .. #sinks .. " surface(s), " .. #leaked .. " leak(s)")

    assert.are.equal(0, #leaked, "a response of bytes leaked through: " .. table.concat(leaked, "; "))

    -- The failure still names what it could not read.
    local failed = errors["200/throw"]
    assert.is_not_nil(failed, "a response of bytes must fail the operation")
    assert.are.equal("response_content_type", failed.code)
    assert.is_truthy(string.find(tostring(failed.msg), "audio/wav", 1, true),
      "the error does not name the type: " .. tostring(failed.msg))
  end)


  it("the sweep can see a response: clean switched off shows the bytes", function()
    local target = usable_op(true)
    if target == nil then
      pending(NO_ANSWER)
      return
    end

    local sinks = {}
    local scenario = { name = "bytes", respond = function()
      return text_response(200, "audio/wav")
    end }
    local err = drive(make_sdk(scenario, sinks, { active = false }), target, {}, sinks)
    assert.is_not_nil(err, "a response of bytes must fail the operation")

    local seen = 0
    for _, s in ipairs(sinks) do
      if 0 < #content_leaks(s.text, RESPONSE) then
        seen = seen + 1
      end
    end
    assert.is_true(0 < seen, "with clean off, nothing showed the response: the sweep is blind")
  end)


  it("no field of an answer leaves the SDK in its text", function()
    local target = usable_op(true)
    if target == nil then
      pending(NO_ANSWER)
      return
    end

    local sinks = {}
    local texts = {}

    for _, answer in ipairs(ANSWERS) do
      for _, status in ipairs({ 200, 404 }) do
        for _, variant in ipairs(VARIANTS) do
          local client = make_sdk({ name = answer.name, respond = function()
            return text_response(status, answer.media, answer.text)
          end }, sinks)
          local ctrl = variant.ctrl()
          drive(client, target, ctrl, sinks)
          local result = (ctrl.explain or {}).result
          if result ~= nil then
            texts[answer.name .. "/" .. status] = result.text
          end
        end
      end
    end

    local left = diagnostic(sinks)
    local leaked = {}
    for _, s in ipairs(left) do
      local found = content_leaks(s.text, FIELD)
      if 0 < #found then
        leaked[#leaked + 1] = s.name .. " [" .. table.concat(found, ", ") .. "]"
      end
    end

    say("clean: answer swept " .. #left .. " surface(s), " .. #leaked .. " leak(s)")

    assert.are.equal(0, #leaked, "a field of an answer leaked through: " .. table.concat(leaked, "; "))

    -- The rest of the text is kept as the server wrote it.
    local at, upto = string.find(ANSWERS[1].text, FIELD, 1, true)
    local masked = string.sub(ANSWERS[1].text, 1, at - 1) .. MASK .. string.sub(ANSWERS[1].text, upto + 1)
    for _, status in ipairs({ 200, 404 }) do
      assert.are.equal(masked, texts["json/" .. status])
    end
  end)


  it("the sweep can see a field: clean switched off shows it", function()
    local target = usable_op(true)
    if target == nil then
      pending(NO_ANSWER)
      return
    end

    for _, answer in ipairs(ANSWERS) do
      local sinks = {}
      local client = make_sdk({ name = answer.name, respond = function()
        return text_response(404, answer.media, answer.text)
      end }, sinks, { active = false })
      drive(client, target, { explain = {} }, sinks)

      local seen = 0
      for _, s in ipairs(sinks) do
        if 0 < #content_leaks(s.text, FIELD) then
          seen = seen + 1
        end
      end
      assert.is_true(0 < seen, answer.name .. ": with clean off, nothing showed the field: the sweep is blind")
    end
  end)


  it("no link to a file leaves the SDK in any form", function()
    local target = link_op()
    if target == nil then
      say("clean: link skipped, no answer of this SDK hands out a link to a file")
      say("clean: link swept 0 surface(s), 0 leak(s)")
      pending("no answer of this SDK hands out a link to a file; nothing to sweep")
      return
    end

    local sinks = {}
    local held = 0

    for _, status in ipairs({ 200, 404 }) do
      for _, variant in ipairs(VARIANTS) do
        local client = make_sdk({ name = "link", respond = function()
          return handed(target, status)
        end }, sinks)
        drive(client, target, variant.ctrl(), sinks)
        append(sinks, surfaces("sdk", client))
        held = held + kept(client)
      end
    end

    local left = diagnostic(sinks)
    local leaked = {}
    for _, s in ipairs(left) do
      local found = capability_leaks(s.text)
      if 0 < #found then
        leaked[#leaked + 1] = s.name .. " [" .. table.concat(found, ", ") .. "]"
      end
    end

    say("clean: link swept " .. #left .. " surface(s), " .. #leaked .. " leak(s)")

    assert.are.equal(0, #leaked, "a link to a file leaked through: " .. table.concat(leaked, "; "))
    assert.are.equal(0, held, "a client kept what a link holds after its call")
  end)


  it("the sweep can see a link: clean switched off shows it", function()
    local target = link_op()
    if target == nil then
      pending("no answer of this SDK hands out a link to a file; nothing to sweep")
      return
    end

    local sinks = {}
    local client = make_sdk({ name = "link", respond = function()
      return handed(target, 200)
    end }, sinks, { active = false })
    drive(client, target, { explain = {} }, sinks)

    local seen = 0
    for _, s in ipairs(diagnostic(sinks)) do
      if 0 < #capability_leaks(s.text) then
        seen = seen + 1
      end
    end
    assert.is_true(0 < seen, "with clean off, nothing showed the link: the sweep is blind")
  end)


  it("no capability URL leaves the SDK in any form", function()
    local slots = binary_slots()
    if 0 == #slots then
      say("clean: capability skipped, this SDK declares no binary slot")
      say("clean: capability swept 0 surface(s), 0 leak(s)")
      pending("no slot of this SDK moves bytes; nothing to sweep")
      return
    end
    if not live_transport() then
      say("clean: capability swept 0 surface(s), 0 leak(s): no transport follows a redirect here")
      pending("LuaSocket and LuaSec are not both installed: no transport follows a redirect here")
      return
    end

    local sinks = {}
    local seen = {}
    local hops = {}
    local errors = {}
    local held = 0

    for _, slot in ipairs(slots) do
      -- A write follows to another origin only where its host is listed.
      for _, listed in ipairs(slot.way == "write" and { true, false } or { false }) do
        for _, far in ipairs(FAR) do
          for _, variant in ipairs(VARIANTS) do
            local key = slot.way .. "/" .. slot.slot .. "/" .. (listed and "listed" or "unlisted") ..
              "/" .. far.name .. "/" .. variant.name
            local client = capability_sdk(sinks, listed, nil, { PlainFeature.new(seen) })
            local err = with_transport(far, slot, hops, function()
              return transfer(client, slot, variant.ctrl(), sinks)
            end)
            if err ~= nil then
              errors[key] = err
            end
            held = held + kept(client)
          end
        end
      end
    end

    local leaked = {}
    for _, s in ipairs(sinks) do
      local found = capability_leaks(s.text)
      if 0 < #found then
        leaked[#leaked + 1] = s.name .. " [" .. table.concat(found, ", ") .. "]"
      end
    end

    say("clean: capability swept " .. #sinks .. " surface(s), " .. #leaked .. " leak(s)")

    assert.are.equal(0, #leaked, "a capability URL leaked through: " .. table.concat(leaked, "; "))

    -- The URL is a secret of its call: the client keeps none of it, and the
    -- plain words beside its signature stay readable.
    local hid = {}
    for _, text in ipairs(seen) do
      if text ~= table.concat(PLAIN, " ") then
        hid[#hid + 1] = text
      end
    end
    say("clean: capability left " .. held .. " value(s) with the client, hid plain words in " ..
      #hid .. " call(s)")
    assert.are.equal(0, held, "a client kept what a capability URL holds after its call")
    assert.is_true(0 < #seen, "no call was asked what it hides")
    assert.are.same({}, hid, "a call hides plain words")

    -- The positive half: the redirect was followed, and what was refused says so.
    local reached = false
    for _, h in ipairs(hops) do
      reached = reached or h == CAPABILITY
    end
    assert.is_true(reached, "no transfer reached the other origin: the sweep followed nothing")
    for _, slot in ipairs(slots) do
      if slot.way == "write" then
        local refused = errors["write/" .. slot.slot .. "/unlisted/ok/throw"]
        assert.are.equal("binary_redirect_refused", type(refused) == "table" and refused.code or refused,
          "an unlisted write must refuse the redirect")
      end
    end
  end)


  it("the sweep can see a capability URL: clean switched off shows it", function()
    local slots = binary_slots()
    if 0 == #slots then
      pending("no slot of this SDK moves bytes; nothing to sweep")
      return
    end
    if not live_transport() then
      pending("LuaSocket and LuaSec are not both installed: no transport follows a redirect here")
      return
    end

    local sinks = {}
    local slot = slots[1]
    local err = with_transport(FAR[3], slot, {}, function()
      return transfer(capability_sdk(sinks, true, { active = false }), slot, { explain = {} }, sinks)
    end)
    assert.is_not_nil(err, "a transport failure at the other origin must fail the transfer")

    local seen = 0
    for _, s in ipairs(sinks) do
      if 0 < #capability_leaks(s.text) then
        seen = seen + 1
      end
    end
    assert.is_true(0 < seen, "with clean off, nothing showed the capability URL: the sweep is blind")
  end)
end)
`
}


export {
  TestClean
}

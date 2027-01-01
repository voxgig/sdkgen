-- ProjectName SDK binary feature: what the suites of its links and uploads share

local sdk = require("project-name-_sdk")
local json = require("dkjson")
local runner = require("test.runner")
local ascii = require("utility.ascii")
local sha = require("utility.sha")
local vs = require("utility.struct.struct")

local M = {}

local function client_of(opts)
  return sdk.new(runner.at_path(opts))
end

local NOWHERE = "http://127.0.0.1:1"
M.PROBE = client_of({ base = NOWHERE, auth = { active = false } })
M.CONFIG = require("config_shared")()
local CONFIG = M.CONFIG

-- The plugins this SDK was generated with, as the active feature holds them.
local PLUGINS = {}
for _, name in ipairs(rawget(client_of({ base = NOWHERE, auth = { active = false },
  feature = { binary = { active = true } } }), "_binary"):plugin_names()) do
  PLUGINS[name] = true
end

function M.has(plugin) return PLUGINS[plugin] == true end

function M.featured(name) return (CONFIG.feature or {})[name] ~= nil end


-- Busted's progress marks share stdout, so a line of a suite starts one of its own.
function M.say(line) io.write("\n", line, "\n") end


-- The Lua that runs this, for a script of its own.
function M.interpreter()
  if os.getenv("LUA") ~= nil then return os.getenv("LUA") end
  local i = -1
  while arg ~= nil and arg[i - 1] ~= nil do i = i - 1 end
  local first = arg ~= nil and arg[i] or nil
  if type(first) == "string" and string.match(first, "lua[%d%.]*$") then return first end
  return "lua"
end


-- Every directory a case makes, removed when its suite ends, a failed case included.
local MADE = {}

function M.tmpdir()
  local name = os.tmpname()
  os.remove(name)
  assert(os.execute("mkdir -p '" .. name .. "'"))
  MADE[#MADE + 1] = name
  return name
end


function M.cleanup()
  for _, dir in ipairs(MADE) do os.execute("rm -rf '" .. dir .. "'") end
  MADE = {}
end


function M.listing(dir)
  local out, names = {}, io.popen("ls -A '" .. dir .. "'")
  for line in names:lines() do out[#out + 1] = line end
  names:close()
  table.sort(out, ascii.less)
  return out
end


function M.slurp(path)
  local file = assert(io.open(path, "rb"))
  local out = file:read("a")
  file:close()
  return out
end


function M.spew(path, content)
  local file = assert(io.open(path, "wb"))
  file:write(content)
  file:close()
end


-- Maps laid over each other, the last one first.
function M.merged(...)
  local out = {}
  for i = 1, select("#", ...) do
    for key, value in pairs((select(i, ...)) or {}) do out[key] = value end
  end
  return out
end


function M.sorted(map)
  local keys = {}
  for key in pairs(map or {}) do keys[#keys + 1] = key end
  table.sort(keys, ascii.less)
  return keys
end


local function includes(list, value)
  for _, one in ipairs(list) do
    if one == value then return true end
  end
  return false
end
M.includes = includes


-- Any value as JSON, each map by the order of its names.
function M.shown(value, held)
  if value == nil or value == json.null then return "null" end
  if type(value) ~= "table" then
    return type(value) == "string" and json.quotestring(value) or ascii.text(value)
  end
  held = held or {}
  if held[value] then return '"[loop]"' end
  held[value] = true
  local out, list = {}, vs.islist(value)
  for _, key in ipairs(list and value or M.sorted(value)) do
    out[#out + 1] = list and M.shown(key, held) or json.quotestring(ascii.text(key)) .. ":" .. M.shown(value[key], held)
  end
  held[value] = nil
  return (list and "[" or "{") .. table.concat(out, ",") .. (list and "]" or "}")
end


function M.action_of(point) return (point.select or {})["$action"] end


-- What a call on a point needs: a value for each path parameter and each field
-- its selector requires (the match), and those with its action (the data).
function M.needs(point)
  local match = {}
  for _, part in ipairs(point.parts or {}) do
    local name = string.match(ascii.text(part), "^{(.+)}$")
    if name ~= nil then match[name] = "p1" end
  end
  for _, arg in ipairs((point.args or {}).params or {}) do match[arg.name] = "p1" end
  for _, name in ipairs((point.select or {}).exist or {}) do match[name] = "p1" end
  return match, M.merged(match, { ["$action"] = M.action_of(point) })
end


-- Headers that state a transfer's length, range or condition.
local TRANSFER_HEADERS = { "accept-encoding", "content-length", "if-match", "if-none-match", "if-range", "range" }
-- Headers that the client, a transfer, or a feature that is on, sends by itself.
local SET_HEADERS = { "accept", "content-digest", "content-type", "cookie", "idempotency-key", "repr-digest",
  "traceparent", "user-agent", "x-client-id", "x-request-id", "x-span-id", "x-trace-id" }
for _, name in ipairs(TRANSFER_HEADERS) do SET_HEADERS[#SET_HEADERS + 1] = name end
for name in pairs((CONFIG.options or {}).headers or {}) do SET_HEADERS[#SET_HEADERS + 1] = ascii.lower(name) end


-- What a slot's entity holds: what the endpoint requires, less each transfer header, and
-- less any other header sent by itself where the endpoint is its operation's only one.
function M.held(slot)
  local lone = #CONFIG.entity[slot.entity].op[slot.op].points == 1
  local match = M.needs(slot.point)
  for _, arg in ipairs((slot.point.args or {}).header or {}) do
    if includes(lone and SET_HEADERS or TRANSFER_HEADERS, ascii.lower(arg.orig or arg.name)) then
      match[arg.name] = nil
    end
  end
  return match
end


function M.bound(ent, slot)
  return slot.slot == "" and ent:binary() or ent:binary(slot.slot)
end


function M.handle(client, slot)
  local ent = client[slot.accessor](client)
  ent:data_set(M.held(slot))
  ent:match_set(M.held(slot))
  return ent, M.bound(ent, slot)
end


-- The slots, as the generator makes them: each link a point states, by its slot and
-- direction, an action's first, then a plain load's, then a plain create's or update's,
-- whose answer alone states one: its `kind` is `record`. One that opens an upload session
-- of `sessions` comes after any to the file. `complete` is the operation that ends a write.
function M.link_slots(sessions)
  local acc, out = runner.accessors(M.PROBE), {}
  for _, entity in ipairs(M.sorted(CONFIG.entity)) do
    local found, seen = {}, {}
    for _, op in ipairs(acc[entity] ~= nil and { "load", "list", "create", "update", "patch", "remove" } or {}) do
      for _, point in ipairs(((CONFIG.entity[entity].op or {})[op] or {}).points or {}) do
        local action = M.action_of(point)
        local kind = action ~= nil and "action" or op == "load" and "load" or "record"
        for _, fact in ipairs(point.links or {}) do
          if fact.session == nil or (fact.dir == "write" and includes(sessions or {}, fact.session)) then
            local rank = (action ~= nil and 0 or op == "load" and 1 or op == "create" and 2 or 3) +
              (fact.session ~= nil and 4 or 0)
            found[#found + 1] = { entity = entity, accessor = acc[entity], slot = fact.slot, op = op, action = action,
              point = point, way = fact.dir, kind = kind, complete = fact.complete, at = rank * 1000 + #found }
          end
        end
      end
    end
    table.sort(found, function(a, b) return a.at < b.at end)
    for _, one in ipairs(found) do
      local key = one.slot .. "\0" .. one.way
      if not seen[key] then out[#out + 1] = one end
      seen[key] = true
    end
  end
  return out
end


-- The operations that move the slot's bytes themselves, each with the type it declares.
function M.direct_ways(entity, slot, way)
  local side, out = way == "read" and "response" or "body", {}
  for _, op in ipairs(way == "read" and { "load" } or { "create", "update", "patch" }) do
    for _, point in ipairs(((CONFIG.entity[entity].op or {})[op] or {}).points or {}) do
      local of = point[side]
      if type(of) == "table" and of.kind == "raw" and of.binary == true and slot == (M.action_of(point) or "") then
        out[#out + 1] = { op = op, media = of.media }
        break
      end
    end
  end
  return out
end


function M.direct_ops(ref)
  local out = {}
  for _, one in ipairs(M.direct_ways(ref.entity, ref.slot, ref.way)) do out[#out + 1] = one.op end
  return out
end


-- Runs with the slot's links stated as `facts`, in place of the model's.
function M.stating(slot, facts, what)
  local point, entity = slot.point, CONFIG.entity[slot.entity]
  local of_point, of_entity = point.links, entity.links
  local links = { table.unpack(of_entity or {}) }
  for _, fact in ipairs(facts) do links[#links + 1] = fact.url end
  point.links, entity.links = facts, links
  local out = table.pack(pcall(what))
  point.links, entity.links = of_point, of_entity
  if not out[1] then error(out[2], 0) end
  return table.unpack(out, 2, out.n)
end


function M.place(into, path, value) runner.place(into, path, value, true) end


-- The endpoint that ends a write of the slot.
function M.completing(slot)
  local ends = slot.complete or {}
  for _, point in ipairs(((CONFIG.entity[slot.entity].op or {})[ends.op] or {}).points or {}) do
    if (ends.action or "") == (M.action_of(point) or "") then return point end
  end
  return nil
end


-- Puts each part of a link in a record where the model's `fact` says that it stands.
-- Answers the headers that state the others.
function M.linked(record, fact, parts)
  local headers = {}
  local function put(path, value)
    if type(path) ~= "string" or value == nil then return end
    local name = string.match(path, "^header:(.*)$")
    if name ~= nil then headers[name] = ascii.text(value) else M.place(record, path, value) end
  end
  for _, name in ipairs(M.sorted(parts)) do
    if name ~= "complete" then put(fact[name], parts[name]) end
  end
  for _, path in pairs((fact.complete or {}).fields or {}) do put(path, parts.part) end
  return headers
end


-- What a call refused with: its second answer, or what it raised.
function M.refused(what)
  local done, out, err = pcall(what)
  if done and err == nil then error("expected a refusal", 2) end
  return done and err or out
end


function M.code_of(err)
  return type(err) == "table" and err.code or ""
end


-- Each link's own signature, a secret by its length.
function M.signature(n) return "Zq8tLmW2xYb4Rk0c" .. n end


M.CANARY = "canary-t7Yh3Kq9"
M.SECRETS = { "cred-t5Rw8Zp1", "cred-u6Sx9Aq2", "cred-bought-m3Nj7", M.CANARY }
-- The credential the client's scheme sends, as the scheme places it.
M.BASIC = sha.base64(M.SECRETS[1] .. ":" .. M.SECRETS[2])
local AUTH = (runner.at_home(CONFIG.options or {}) or {}).auth ~= nil


function M.credentialed(extra)
  local opts = AUTH and runner.credential(M.SECRETS[1], M.SECRETS[2]) or {}
  if AUTH then runner.place(opts, "auth.active", true) end
  return M.merged(opts, { headers = { ["x-canary"] = M.CANARY, cookie = "sid=" .. M.CANARY } }, extra)
end


function M.quoted(err)
  local record = type(err) == "table" and err.is_sdk_error and err:to_table() or nil
  return tostring(err) .. "\n" .. M.shown(record)
end


function M.record(client, feature) return rawget(client, "_" .. feature) end


-- What a feature keeps, and what a link call is filed under.
function M.kept(client)
  local out = {}
  for _, name in ipairs({ "audit", "cache", "clienttrack", "cost", "debug", "idempotency", "metrics", "proxy",
    "rbac", "retry", "telemetry" }) do
    out[#out + 1] = M.shown(M.record(client, name))
  end
  return table.concat(out, "\n")
end


-- The time of an ISO 8601 text, in UTC.
function M.iso_time(at)
  local whole = math.floor(at)
  return os.date("!%Y-%m-%dT%H:%M:%S", whole) .. string.format(".%03dZ", math.floor((at - whole) * 1000))
end


-- The time of a header, in the English of each platform.
function M.http_time(at)
  local t = os.date("!*t", at)
  return string.format("%s, %02d %s %d %02d:%02d:%02d GMT",
    ({ "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" })[t.wday], t.day,
    ({ "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" })[t.month], t.year,
    t.hour, t.min, t.sec)
end


return M

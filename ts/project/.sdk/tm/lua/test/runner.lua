-- ProjectName SDK test runner

local json = require("dkjson")
local vs = require("utility.struct.struct")
local ascii = require("utility.ascii")

local runner = {}

local _runner_dir = debug.getinfo(1, "S").source:match("^@(.+/)") or "./"


function runner.load_env_local()
  local f = io.open(_runner_dir .. "../SDKREL/.env.local", "r")
  if f == nil then
    return
  end
  local content = f:read("*a")
  f:close()
  for raw_line in content:gmatch("[^\r\n]+") do
    local line = raw_line:match("^%s*(.-)%s*$")
    if line ~= "" and not line:match("^#") then
      local key, val = line:match("^([^=]+)=(.*)$")
      if key and val then
        key = key:match("^%s*(.-)%s*$")
        val = val:match("^%s*(.-)%s*$")
        -- Set as env variable (platform-dependent, stored in table)
        runner._env[key] = val
      end
    end
  end
end

runner._env = {}

function runner.getenv(key)
  return runner._env[key] or os.getenv(key)
end


function runner.env_override(m)
  local live = runner.getenv("PROJECTENV_TEST_LIVE")
  local override = runner.getenv("PROJECTENV_TEST_OVERRIDE")

  if live == "TRUE" or override == "TRUE" then
    for key, _ in pairs(m) do
      local envval = runner.getenv(key)
      if envval ~= nil and envval ~= "" then
        envval = envval:match("^%s*(.-)%s*$")
        if envval:sub(1, 1) == "{" then
          local parsed = json.decode(envval)
          if parsed ~= nil then
            m[key] = parsed
            goto continue
          end
        end
        m[key] = envval
        ::continue::
      end
    end
  end

  local explain = runner.getenv("PROJECTENV_TEST_EXPLAIN")
  if explain ~= nil and explain ~= "" then
    m["PROJECTENV_TEST_EXPLAIN"] = explain
  end

  return m
end


function runner.entity_list_to_data(list)
  local out = {}
  for _, item in ipairs(list) do
    if type(item) == "table" then
      if type(item.data_get) == "function" then
        local d = item:data_get()
        if type(d) == "table" then
          table.insert(out, d)
        end
      else
        table.insert(out, item)
      end
    end
  end
  return out
end


-- Load sdk-test-control.json from this test dir; cache. Returns an
-- empty-skip default if the file is missing or invalid.
runner._test_control = nil

function runner.load_test_control()
  if runner._test_control ~= nil then
    return runner._test_control
  end
  local this_dir = debug.getinfo(1, "S").source:match("^@(.+/)") or "./"
  local ctrl_path = this_dir .. "sdk-test-control.json"
  local f = io.open(ctrl_path, "r")
  if f == nil then
    runner._test_control = {
      version = 1,
      test = {
        skip = {
          live = { direct = {}, entityOp = {} },
          unit = { direct = {}, entityOp = {} },
        },
      },
    }
    return runner._test_control
  end
  local content = f:read("*a")
  f:close()
  local parsed = json.decode(content)
  if parsed == nil then
    runner._test_control = {
      version = 1,
      test = {
        skip = {
          live = { direct = {}, entityOp = {} },
          unit = { direct = {}, entityOp = {} },
        },
      },
    }
  else
    runner._test_control = parsed
  end
  return runner._test_control
end


-- Check sdk-test-control.json for a skip entry. Returns (skip, reason).
function runner.is_control_skipped(kind, name, mode)
  local ctrl = runner.load_test_control()
  local skip = (((ctrl.test or {}).skip or {})[mode] or {})
  local items = skip[kind] or {}
  for _, item in ipairs(items) do
    if kind == "direct" and item.test == name then
      return true, item.reason
    end
    if kind == "entityOp" then
      local key = (item.entity or "") .. "." .. (item.op or "")
      if key == name then
        return true, item.reason
      end
    end
  end
  return false, nil
end


-- Extra SDK options every LIVE client is constructed with, read from
-- sdk-test-control.json `test.client.options`.
--
-- The generated live client knows two things: the base URL (from the spec)
-- and the credential (from the environment). Everything else about how a
-- particular API wants to be talked to - which features to switch on, and
-- with what settings - is a property of THAT API, known to the project and
-- to nothing in the toolchain.
--
-- Merged UNDER the generated fields, so the suite's own base/apikey/server
-- values win: this ADDS to the live client, it does not redirect it.
--
-- Reserved fields are stripped HERE rather than at each merge site: the
-- generated table only names a field when the model calls for one, so a
-- "base" in this block would face no competing value and would silently
-- redirect the whole suite - credential included - to another host.
local LIVE_RESERVED = {
  base = true, path = true, server = true, apikey = true, token = true, username = true,
  password = true, key = true, prefix = true, suffix = true, secret = true,
}

function runner.live_client_options()
  local ctrl = runner.load_test_control()
  local test = ctrl.test
  if type(test) ~= "table" then return {} end
  local client = test.client
  if type(client) ~= "table" then return {} end
  local opts = client.options
  if type(opts) ~= "table" then return {} end

  local out = {}
  for k, v in pairs(opts) do
    if not LIVE_RESERVED[k] then
      out[k] = v
    end
  end
  return out
end


-- Per-test live pacing delay (ms); default 500.
function runner.live_delay_ms()
  local ctrl = runner.load_test_control()
  local v = ((ctrl.test or {}).live or {}).delayMs
  if type(v) == "number" and v >= 0 then
    return v
  end
  return 500
end



-- A live check that did not pass, as main.kit.test.live.strict decides:
-- strict fails the test, lenient skips it with the same reason. A test
-- passes in busted's pending, which skips only from inside the test.
function runner.live_miss(pending, strict, reason)
  if strict then
    error(reason, 0)
  end
  pending(reason)
end


-- An account holding no record for the test to read skips either way.
function runner.live_empty(pending, reason)
  pending(reason)
end


local function is_list(t)
  if type(t) ~= "table" then
    return false
  end
  local mt = getmetatable(t)
  return t[1] ~= nil or (mt ~= nil and mt.__jsontype == "array") or next(t) == nil
end


-- A live list response's records: the body, or the first list an
-- envelope holds.
function runner.live_list(data)
  if is_list(data) then
    return data
  end
  if type(data) ~= "table" then
    return nil
  end
  local keys = {}
  for k, _ in pairs(data) do
    keys[#keys + 1] = tostring(k)
  end
  table.sort(keys, ascii.less)
  for _, k in ipairs(keys) do
    if type(data[k]) == "table" and is_list(data[k]) then
      return data[k]
    end
  end
  return nil
end


-- A live response for a message: the SDK's error, or else its status and
-- content type, never its body.
function runner.live_describe(result, err)
  if err ~= nil then
    return tostring(err)
  end
  if type(result) ~= "table" then
    return "no response"
  end
  if result["err"] ~= nil then
    return tostring(result["err"])
  end
  local ctype = nil
  for k, v in pairs(result["headers"] or {}) do
    if ascii.lower(tostring(k)) == "content-type" then
      ctype = (tostring(v):match("^[^;]*"):gsub("%s+$", ""))
    end
  end
  return "HTTP " .. tostring(result["status"]) .. (ctype and (" " .. ctype) or "")
end


-- The record a create-less flow reads live: the first its list returns,
-- put where the flow reads the fixture's existing records. A record with no
-- value in the identity field takes the fallback identity.
function runner.live_existing(pending, setup, strict, name, list, field, fallback)
  local ok, found, err = pcall(list)
  if not ok then
    runner.live_miss(pending, strict, "Live list discovery failed: " .. tostring(found))
  end
  if err ~= nil then
    runner.live_miss(pending, strict, "Live list discovery failed: " .. tostring(err))
  end
  if type(found) ~= "table" then
    runner.live_miss(pending, strict, "Live list discovery returned no list")
  end
  if found[1] == nil then
    runner.live_empty(pending, "The account has no " .. name .. " record to load")
  end
  local record = found[1]
  if type(record) == "table" and type(record.data_get) == "function" then
    record = record:data_get()
  end
  if type(record) ~= "table" or record[field] == nil then
    if fallback == nil then
      runner.live_miss(pending, strict, "Live entity test blocked: the listed " .. name ..
        " record has no " .. field .. ", and neither *_ENTID nor the load route's example gives one")
    end
    local filled = {}
    if type(record) == "table" then
      for k, v in pairs(record) do
        filled[k] = v
      end
    end
    filled[field] = fallback
    record = filled
  end
  setup.data.existing = setup.data.existing or {}
  setup.data.existing[name] = { live01 = record }
end


local function live_id_str(v)
  local whole = math.type(v) == "float" and math.tointeger(v)
  return tostring(whole or v)
end


-- Identities compared by their string forms: a route parameter's value
-- is a string where the record may hold a number.
function runner.live_same_id(a, b)
  if a == nil or b == nil then
    return a == nil and b == nil
  end
  return live_id_str(a) == live_id_str(b)
end


-- Sleeps test.live.delayMs before a live request.
function runner.live_pace()
  local ms = runner.live_delay_ms()
  if ms <= 0 then
    return
  end
  local ok, socket = pcall(require, "socket")
  if ok and type(socket) == "table" and type(socket.sleep) == "function" then
    socket.sleep(ms / 1000)
    return
  end
  local target = os.clock() + (ms / 1000)
  while os.clock() < target do end
end


-- In a lenient live run a failing check skips, observing the live API.
function runner.live_observe(pending, err, setup, strict)
  local mt = getmetatable(err)
  if strict or type(setup) ~= "table" or not setup.live or (mt ~= nil and mt.__type == "pending") then
    error(err, 0)
  end
  pending("live run, main.kit.test.live.strict is false: " .. tostring(err))
end


local OPTION = require("schema").OPTION

-- The SDK's null, as the struct library carries it.
local NULLMARK = "__NULL__"

-- Each option the model sets elsewhere than the generator: from where, to
-- where, deepest first.
local MOVED = {}
for _, entry in pairs(OPTION) do
  if entry.home ~= nil then MOVED[#MOVED + 1] = entry end
end
table.sort(MOVED, function(a, b) return a.slot < b.slot end)

local function depth(path)
  return select(2, string.gsub(path, "%.", "")) + 1
end

local function deepest(moves)
  local order = {}
  for i, move in ipairs(moves) do order[move] = i end
  table.sort(moves, function(a, b)
    if depth(a[1]) ~= depth(b[1]) then return depth(a[1]) > depth(b[1]) end
    return order[a] < order[b]
  end)
  return moves
end

local TO_PATH, TO_HOME = {}, {}
for _, entry in ipairs(MOVED) do
  TO_PATH[#TO_PATH + 1] = { entry.home, entry.path }
  TO_HOME[#TO_HOME + 1] = { entry.path, entry.home }
end
deepest(TO_PATH)
deepest(TO_HOME)

local function keys_of(path)
  local keys = {}
  for key in string.gmatch(path, "[^.]+") do keys[#keys + 1] = key end
  return keys
end

-- Data: a table with no metatable, or one the struct library marks.
local function plain(val)
  if type(val) ~= "table" then return false end
  local mt = getmetatable(val)
  return mt == nil or mt.__jsontype ~= nil
end

-- A map: data that is not a list.
local function plainmap(val)
  return plain(val) and not vs.islist(val)
end

local function copy(val)
  if not plain(val) then return val end
  local out = {}
  for k, v in pairs(val) do out[k] = copy(v) end
  return setmetatable(out, getmetatable(val))
end

-- Whether the value was there and the value, which leaves the maps it emptied.
local function take(node, keys)
  local chain = { node }
  for i = 1, #keys - 1 do
    node = node[keys[i]]
    if not plain(node) then return false, nil end
    chain[#chain + 1] = node
  end
  local val = node[keys[#keys]]
  if val == nil then return false, nil end
  node[keys[#keys]] = nil
  local i = #chain
  while 1 < i and next(chain[i]) == nil do
    chain[i - 1][keys[i - 1]] = nil
    i = i - 1
  end
  return true, val
end

-- A value set at a path merges into a map already there, which wins.
local function put(node, keys, val)
  for i = 1, #keys - 1 do
    if not plain(node[keys[i]]) then node[keys[i]] = {} end
    node = node[keys[i]]
  end
  local last = keys[#keys]
  if plain(node[last]) and plain(val) then
    local out = copy(val)
    for k, v in pairs(node[last]) do out[k] = v end
    val = out
  end
  node[last] = val
end

local function named(item)
  return plain(item) and type(item.name) == "string"
end

-- A copy of options, changed while a feature list is the map it names.
local function changed(opts, change)
  if not plain(opts) then return opts end
  local out = copy(opts)
  local list = (plain(out.feature) and vs.islist(out.feature)) and out.feature or nil
  if list ~= nil then
    local fmap = {}
    for _, item in ipairs(list) do
      if named(item) then
        local own = {}
        for k, v in pairs(item) do if k ~= "name" then own[k] = v end end
        fmap[item.name] = own
      end
    end
    out.feature = fmap
  end
  change(out)
  if list ~= nil then
    local fmap = plain(out.feature) and out.feature or {}
    local rebuilt, listed = {}, {}
    for _, item in ipairs(list) do
      if named(item) then
        local entry = { name = item.name }
        for k, v in pairs(fmap[item.name] or {}) do entry[k] = v end
        rebuilt[#rebuilt + 1] = entry
        listed[item.name] = true
      else
        rebuilt[#rebuilt + 1] = item
      end
    end
    local rest = {}
    for name in pairs(fmap) do
      if not listed[name] then rest[#rest + 1] = name end
    end
    table.sort(rest, ascii.less)
    for _, name in ipairs(rest) do
      local entry = { name = name }
      for k, v in pairs(fmap[name]) do entry[k] = v end
      rebuilt[#rebuilt + 1] = entry
    end
    out.feature = rebuilt
  end
  return out
end

local function moved(opts, moves)
  if #moves == 0 then return opts end
  return changed(opts, function(out)
    for _, move in ipairs(moves) do
      local found, val = take(out, keys_of(move[1]))
      if found then put(out, keys_of(move[2]), val) end
    end
  end)
end

-- Options less each retired one they only clear, which this SDK refuses in any form.
local function cleared(opts)
  local paths = {}
  for _, entry in pairs(OPTION) do
    if entry.retired ~= nil then paths[#paths + 1] = entry.path end
  end
  if #paths == 0 then return opts end
  return changed(opts, function(out)
    for _, path in ipairs(paths) do
      local val = runner.walk(out, path)
      if val == false or val == "" then take(out, keys_of(path)) end
    end
  end)
end

-- Options a test writes at the generator's paths, at this SDK's model paths,
-- with each one this SDK requires that the test leaves out.
function runner.at_path(opts)
  return runner.filled(cleared(runner.as_given(opts)))
end

-- The same with nothing added: for a test whose subject is an option left out.
function runner.as_given(opts)
  return moved(opts, TO_PATH)
end

-- Options this SDK hands back, where the generator sets them.
function runner.at_home(opts)
  return moved(opts, TO_HOME)
end

local function renamed(path, moves)
  local found = nil
  for _, move in ipairs(moves) do
    if (path == move[1] or string.sub(path, 1, #move[1] + 1) == move[1] .. ".")
      and (found == nil or #move[1] > #found[1]) then
      found = move
    end
  end
  return found == nil and path or found[2] .. string.sub(path, #found[1] + 1)
end

local function schemes()
  local config = require("config_shared")()
  return type(config.schemes) == "table" and config.schemes or {}
end

local function sets()
  local config = require("config_shared")()
  local out = {}
  for _, set in ipairs(type(config.sets) == "table" and config.sets or {}) do
    if plain(set) then out[#out + 1] = set end
  end
  return out
end

local function schemes_of(set)
  local out = {}
  for _, scheme in ipairs(plain(set) and type(set.scheme) == "table" and set.scheme or {}) do
    if plain(scheme) then out[#out + 1] = scheme end
  end
  return out
end

-- The option ids the first set binds, a key or user slot before a secret.
local SLOTS = { "key", "token", "user", "id", "pass", "secret" }

local function rank(slot)
  for i, name in ipairs(SLOTS) do
    if name == slot then return i end
  end
  return #SLOTS + 1
end

-- A scheme's options by slot, the credential's slot first.
function runner.slot_ids(scheme)
  local slot = (plain(scheme) and plain(scheme.slot)) and scheme.slot or {}
  local names = {}
  for name in pairs(slot) do names[#names + 1] = name end
  table.sort(names, function(a, b)
    if rank(a) ~= rank(b) then return rank(a) < rank(b) end
    return ascii.less(a, b)
  end)
  local ids = {}
  for _, name in ipairs(names) do ids[#ids + 1] = slot[name] end
  return ids
end

-- A set's options, scheme by scheme; of a scheme that refreshes its token, the token.
function runner.set_ids(set)
  local ids, seen = {}, {}
  for _, scheme in ipairs(schemes_of(set)) do
    local each = runner.slot_ids(scheme)
    if scheme.kind == "client" or scheme.kind == "refresh" then
      each = { plain(scheme.slot) and scheme.slot.token or nil }
    end
    for _, id in ipairs(each) do
      if type(id) == "string" and not seen[id] then
        seen[id] = true
        ids[#ids + 1] = id
      end
    end
  end
  return ids
end

-- Each option by its id, and each active one by each path it was set at
-- (D36). An earlier path several options list names the one the first scheme
-- binds, else the first. Read on first use.
local BOUND, ENTRIES, BYNAME, NAMES, QUOTED, BYKEY

local function index()
  if ENTRIES ~= nil then return end
  BOUND = sets()[1] ~= nil and runner.set_ids(sets()[1]) or runner.slot_ids(schemes()[1])
  ENTRIES, BYNAME, NAMES, QUOTED, BYKEY = {}, {}, {}, {}, {}
  for id, entry in pairs(OPTION) do
    local own = { id = id }
    for k, v in pairs(entry) do own[k] = v end
    ENTRIES[#ENTRIES + 1] = own
  end
  table.sort(ENTRIES, function(a, b) return a.slot < b.slot end)
  local bound = {}
  for _, id in ipairs(BOUND) do bound[id] = true end
  local claimed = {}
  for _, entry in ipairs(ENTRIES) do
    BYNAME[entry.id] = entry
    claimed[#claimed + 1] = entry
  end
  local function claims(entry) return bound[entry.id] and 0 or 1 end
  table.sort(claimed, function(a, b)
    if claims(a) ~= claims(b) then return claims(a) < claims(b) end
    return a.slot < b.slot
  end)
  for _, entry in ipairs(claimed) do
    for _, was in ipairs(entry.active == true and type(entry.was) == "table" and entry.was or {}) do
      if BYNAME[was] == nil or not BYNAME[was].active then BYNAME[was] = entry end
    end
  end
  for name in pairs(BYNAME) do NAMES[#NAMES + 1] = name end
  table.sort(NAMES, ascii.less)
  -- The earlier names a message can quote: camel-cased or dotted, never a word.
  for _, name in ipairs(NAMES) do
    if name ~= BYNAME[name].id and string.find(name, "[%u.]") ~= nil then
      QUOTED[#QUOTED + 1] = name
    end
  end
  table.sort(QUOTED, function(a, b)
    if #a ~= #b then return #a > #b end
    return ascii.less(a, b)
  end)
  -- A feature's option by the key its source reads, where no id or earlier
  -- path names it.
  for _, entry in ipairs(ENTRIES) do
    if entry.active == true and entry.feature ~= nil and entry.key ~= nil then
      local key = "feature." .. entry.feature .. "." .. entry.key
      if BYNAME[key] == nil then BYKEY[key] = entry.id end
    end
  end
end

-- Whether an option's name lies beneath this one.
local function beneath(name)
  local prefix = name .. "."
  for _, n in ipairs(NAMES) do
    if string.sub(n, 1, #prefix) == prefix then return true end
  end
  return false
end

-- Where this SDK sets an option a test names by its id or by a path it was
-- set at, and back. A name no option has, beneath one that has, follows it.
function runner.path_of(name)
  index()
  local head = nil
  for _, n in ipairs(NAMES) do
    if (name == n or string.sub(name, 1, #n + 1) == n .. ".") and (head == nil or #n > #head) then
      head = n
    end
  end
  if head == nil then return renamed(name, TO_PATH) end
  return BYNAME[head].path .. string.sub(name, #head + 1)
end

function runner.home_of(path)
  return renamed(path, TO_HOME)
end

function runner.setting_path(id)
  local entry = OPTION[id]
  return type(entry) == "table" and (entry.home or entry.path) or id
end

-- A value at a dotted path, merged with a map already there unless it
-- replaces it.
function runner.place(node, path, value, replace)
  local keys = keys_of(path)
  for i = 1, #keys - 1 do
    if not plainmap(node[keys[i]]) then node[keys[i]] = {} end
    node = node[keys[i]]
  end
  local last = keys[#keys]
  local here = node[last]
  if not replace and plainmap(here) and plainmap(value) then
    local out = {}
    for k, v in pairs(here) do out[k] = v end
    for k, v in pairs(value) do out[k] = v end
    value = out
  end
  node[last] = value
end

-- Whether a value put at a path would replace none.
local function vacant(node, path)
  for _, key in ipairs(keys_of(path)) do
    if not plainmap(node) then return false end
    node = node[key]
    if node == nil then return true end
  end
  return false
end

-- The options of a client that sets none, read once.
local started

function runner.turned_on(opts, name)
  local path = runner.path_of("feature." .. name .. ".active")
  local on = runner.walk(opts, path)
  if on == nil then
    started = started or require("project-name-_sdk").test(nil, nil):options()
    on = runner.walk(started, path)
  end
  return on == true
end

-- Options at their paths, with the example of each required one a live client
-- lacks but those at `left`: a feature's only where they, or the model, turn
-- the feature on, and for the scheme the set their own credential chooses.
function runner.filled(opts, ...)
  index()
  local asked, left = {}, {}
  for _, entry in ipairs(ENTRIES) do
    if entry.example ~= nil then asked[#asked + 1] = entry end
  end
  if #asked == 0 then return opts end
  for _, path in ipairs({ ... }) do left[path] = true end
  return changed(opts == nil and {} or opts, function(out)
    for _, id in ipairs({ "test.active", "feature.test.active" }) do
      if runner.walk(out, runner.path_of(id)) == true then return end
    end
    for _, entry in ipairs(asked) do
      if not left[entry.path] and vacant(out, entry.path)
        and (entry.feature == nil or runner.turned_on(out, entry.feature)) then
        local set = entry.id == "auth.scheme" and runner.set_of(out) or nil
        local name = set ~= nil and set.name ~= "" and set.name or nil
        put(out, keys_of(entry.path), copy(name or entry.example))
      end
    end
  end)
end

-- The options that give a scheme, the first set's by default, a credential:
-- its first slot takes `value`, its second `second`.
function runner.credential(value, second, scheme)
  index()
  local ids = scheme == nil and BOUND or runner.slot_ids(scheme)
  local opts = {}
  for i, id in ipairs(ids) do
    local val = nil
    if i == 1 then val = value elseif i == 2 then val = second end
    if val ~= nil then runner.place(opts, runner.setting_path(id), val) end
  end
  return opts
end

-- A value's kind as the option table's former forms name it.
local function kind_of(val)
  if val == nil or val == NULLMARK then return "null" end
  if type(val) == "table" then
    if vs.islist(val) then return "list" end
    return plain(val) and "map" or "object"
  end
  return type(val)
end

-- A value a corpus case gives in an earlier form, given to `into` in today's:
-- true where it was one. A map replaced a scalar where it holds keys no
-- option has; a number sets each leaf of the map that replaced it; a string
-- sets a list of its comma-separated parts, or a number; null switches it off.
local function former(name, value, into)
  local kind = kind_of(value)
  local map = kind ~= "map"
  if not map then
    for key in pairs(value) do
      local sub = name .. "." .. tostring(key)
      local known = false
      for _, n in ipairs(NAMES) do
        if n == sub or string.sub(n, 1, #sub + 1) == sub .. "." then
          known = true
          break
        end
      end
      if not known then
        map = true
        break
      end
    end
  end
  local path = runner.path_of(name)
  local entry = nil
  for _, e in ipairs(ENTRIES) do
    local earlier = e.earlier
    if type(earlier) == "table" and earlier.at ~= nil and (earlier.at == name or earlier.at == path)
      and earlier.from == kind and map then
      entry = e
      break
    end
  end
  if entry == nil then return false end
  if entry.earlier.code == "option_moved" then
    into(entry.id, value)
  elseif kind == "null" then
    into(name .. ".active", false)
  elseif entry.id ~= name then
    for _, e in ipairs(ENTRIES) do
      if e.active and string.sub(e.id, 1, #name + 1) == name .. "." then into(e.id, value) end
    end
  elseif vs.islist(entry.default) then
    local parts = setmetatable({}, { __jsontype = "array" })
    for part in string.gmatch(tostring(value), "[^,]+") do
      local trimmed = string.match(part, "^%s*(.-)%s*$")
      if trimmed ~= "" then parts[#parts + 1] = trimmed end
    end
    into(entry.id, parts)
  else
    into(entry.id, tonumber(value))
  end
  return true
end

-- The options a corpus case writes (D36), where this SDK sets them: each
-- named by its id or a path it was set at, in today's form; one this SDK
-- does not take, a retired one among them, is left out. A feature's options
-- in the array form of `feature` stay in its entry. A null is NULLMARK.
function runner.translated(opts)
  index()
  local out = {}
  local function visit(node, prefix, into)
    local keys = {}
    for key in pairs(node) do keys[#keys + 1] = key end
    table.sort(keys, function(a, b) return ascii.less(tostring(a), tostring(b)) end)
    for _, key in ipairs(keys) do
      local name = prefix == "" and tostring(key) or prefix .. "." .. tostring(key)
      local value = node[key]
      if not former(name, value, into) then
        if plainmap(value) and next(value) ~= nil and beneath(name) then
          visit(value, name, into)
        elseif BYNAME[name] == nil or BYNAME[name].active ~= false then
          into(name, value)
        end
      end
    end
  end
  local function at(name) return runner.path_of(BYKEY[name] or name) end
  opts = plainmap(opts) and opts or {}
  local feature = vs.islist(opts.feature) and opts.feature or nil
  local rest = {}
  for k, v in pairs(opts) do
    if feature == nil or k ~= "feature" then rest[k] = v end
  end
  visit(rest, "", function(name, value) runner.place(out, at(name), value) end)
  if feature ~= nil then
    local block = runner.path_of("feature") .. "."
    local list = setmetatable({}, { __jsontype = "array" })
    for _, item in ipairs(feature) do
      if plainmap(item) and type(item.name) == "string" then
        local entry = { name = item.name }
        local own = block .. item.name .. "."
        local fopts = {}
        for k, v in pairs(item) do
          if k ~= "name" then fopts[k] = v end
        end
        visit(fopts, "feature." .. item.name, function(key, value)
          local path = at(key)
          if string.sub(path, 1, #own) == own then
            runner.place(entry, string.sub(path, #own + 1), value)
          else
            runner.place(out, path, value)
          end
        end)
        list[#list + 1] = entry
      else
        list[#list + 1] = item
      end
    end
    runner.place(out, runner.path_of("feature"), list, true)
  end
  return out
end

-- A message naming an option by an earlier name, naming it as this SDK
-- sets it.
function runner.renamed_text(text)
  index()
  for _, name in ipairs(QUOTED) do
    local path = BYNAME[name].path
    local out, init = {}, 1
    while true do
      local s, e = string.find(text, name, init, true)
      if s == nil then break end
      local before = string.sub(text, s - 1, s - 1)
      local after = string.sub(text, e + 1, e + 1)
      out[#out + 1] = string.sub(text, init, s - 1)
      local inside = (s > 1 and string.find(before, "^[%w_.$]$") ~= nil)
        or string.find(after, "^[%w_$]$") ~= nil
      out[#out + 1] = inside and name or path
      init = e + 1
    end
    out[#out + 1] = string.sub(text, init)
    text = table.concat(out)
  end
  return text
end

function runner.walk(node, path)
  for key in string.gmatch(path, "[^.]+") do
    if not plain(node) then return nil end
    node = node[key]
  end
  return node
end

-- A client with features of a test's own, given as `extend`. Where this SDK
-- retires that option, each active one joins the client after construction,
-- at the end of its features, as the constructor would have added it.
function runner.extended_client(opts, make)
  local sdk = require("project-name-_sdk")
  make = make or sdk.new
  local placed = runner.at_path(opts)
  local extend = plain(placed) and placed.extend or nil
  if (OPTION.extend or {}).retired == nil or type(extend) ~= "table" then
    return make(placed)
  end
  local own = {}
  for k, v in pairs(placed) do
    if k ~= "extend" then own[k] = v end
  end
  local client = make(own)
  local utility = client:get_utility()
  local rootctx = client:get_root_ctx()
  for _, f in ipairs(extend) do
    if type(f) == "table" and type(f.get_name) == "function" then
      local on = require("utility.option").feature_option(rootctx, f:get_name(), "active")
      if on == true or (on == nil and f.active == true) then
        utility.feature_add(rootctx, f)
        utility.feature_init(rootctx, f)
      end
    end
  end
  return client
end


-- The name of the set that options choose, by those options: a client says it.
local chosen = {}

-- The set a client of these options (at their paths) uses, and the scheme of
-- a set of one. A set is chosen by the values its schemes' slots hold too.
function runner.set_of(opts)
  opts = plain(opts) and opts or {}
  local ids, seen = { "auth.active", "auth.scheme", "server.name", "base" }, {}
  for _, set in ipairs(sets()) do
    for _, scheme in ipairs(schemes_of(set)) do
      for _, id in pairs(plain(scheme.slot) and scheme.slot or {}) do
        if type(id) == "string" and not seen[id] then
          seen[id] = true
          ids[#ids + 1] = id
        end
      end
    end
  end
  local scope = {}
  for _, id in ipairs(ids) do
    local val = runner.walk(opts, runner.path_of(id))
    if val ~= nil then runner.place(scope, runner.path_of(id), val) end
  end
  local said, asked = pcall(json.encode, scope)
  local name = said and chosen[asked] or nil
  if name == nil then
    -- Options no client takes use no set; building the client says why.
    local ok, client = pcall(require("project-name-_sdk").test, nil, scope)
    if not ok then return nil end
    name = runner.walk(client:options(), runner.path_of("auth.scheme"))
    if said then chosen[asked] = name end
  end
  for _, set in ipairs(sets()) do
    if set.name == name then return set end
  end
  return nil
end

function runner.scheme_of(opts)
  local list = schemes_of(runner.set_of(opts))
  if #list ~= 1 then return nil end
  for _, s in ipairs(schemes()) do
    if s.name == list[1].name then return s end
  end
  return nil
end

-- Whether a client of these options would sign.
function runner.signs(opts)
  for _, scheme in ipairs(schemes_of(runner.set_of(opts))) do
    if scheme.kind == "hmac" then return true end
  end
  return false
end

-- The kinds of scheme that place a credential, and those that send it as given.
runner.PLACING = { "apikey", "bearer", "basic" }
runner.RAW = { "apikey", "bearer" }

local function among(kinds, kind)
  for _, k in ipairs(kinds) do
    if k == kind then return true end
  end
  return false
end

-- A test of where the credential goes needs a scheme of one of `kinds`, sent
-- alone. Options are kept where the client's scheme is of those kinds and no
-- other scheme of them holds the values; else they are pinned to the first
-- such scheme placing where the primary does, each value moved by position
-- from the scheme holding it; nil where there is none.
function runner.keyed(opts, kinds)
  opts = plain(opts) and opts or {}
  kinds = kinds or runner.PLACING
  local all = schemes()
  local set = runner.set_of(opts)
  if set == nil then return opts end
  local chosen = runner.scheme_of(opts)
  local own = chosen ~= nil and runner.slot_ids(chosen) or runner.set_ids(set)
  local function holds(ids)
    for _, id in ipairs(ids) do
      if OPTION[id] ~= nil and runner.walk(opts, OPTION[id].path) ~= nil then return true end
    end
    return false
  end
  local given = nil
  if not holds(own) then
    for _, s in ipairs(sets()) do
      for _, x in ipairs(schemes_of(s)) do
        if given == nil and among(kinds, x.kind) and holds(runner.slot_ids(x)) then given = x end
      end
    end
  end
  if chosen ~= nil and among(kinds, chosen.kind) and given == nil then return opts end
  local alone = {}
  for _, s in ipairs(sets()) do
    local list = schemes_of(s)
    if #list == 1 then alone[list[1].name] = true end
  end
  local function where(s)
    return (plain(s) and plain(s.auth) and s.auth["in"]) or "header"
  end
  local scheme = nil
  for _, s in ipairs(all) do
    if alone[s.name] and among(kinds, s.kind) and where(s) == where(all[1]) then
      scheme = s
      break
    end
  end
  if scheme == nil then return nil end
  local out = copy(opts)
  local to = runner.slot_ids(scheme)
  local values = {}
  for i, id in ipairs(given ~= nil and runner.slot_ids(given) or own) do
    local found, val = take(out, keys_of(OPTION[id].path))
    values[i] = { found = found, val = val }
  end
  runner.place(out, runner.path_of("auth.scheme"), scheme.name)
  for i, held in ipairs(values) do
    if held.found and to[i] ~= nil then runner.place(out, OPTION[to[i]].path, held.val) end
  end
  return out
end

-- Why a test of where the credential goes skips: no scheme places one alone where
-- the client signs or sends several, or each encodes the key a raw case sends as given.
runner.UNKEYED = "a client of these options signs or sends several credentials, and this SDK declares no scheme " ..
  "placing one alone where its primary does"

runner.UNRAW = "this SDK declares no scheme sending a key as given where its primary " ..
  "places one"

-- A client that would sign is refused while the signer is off, so where this
-- SDK carries the signer these options switch it on, as a caller would.
function runner.signed(opts)
  local out = {}
  for k, v in pairs(opts or {}) do out[k] = v end
  local carried = require("config_shared")().feature
  if type(carried) ~= "table" or carried.hmac == nil or not runner.signs(out) then return out end
  local feature = {}
  for k, v in pairs(type(out.feature) == "table" and out.feature or {}) do feature[k] = v end
  local hmac = {}
  for k, v in pairs(type(feature.hmac) == "table" and feature.hmac or {}) do hmac[k] = v end
  hmac.active = true
  feature.hmac = hmac
  out.feature = feature
  return out
end

-- Every endpoint of these operations, entity by entity.
local function endpoints(opnames)
  local entities = require("config_shared")().entity or {}
  local names = {}
  for name in pairs(entities) do names[#names + 1] = name end
  table.sort(names, ascii.less)
  local out = {}
  for _, entity in ipairs(names) do
    for _, op in ipairs(opnames) do
      local def = (entities[entity].op or {})[op] or {}
      for _, point in ipairs(def.points or {}) do
        out[#out + 1] = { entity = entity, op = op, point = point }
      end
    end
  end
  return out
end

-- What this SDK can be asked: its lists and loads, or its writes where it
-- declares neither.
function runner.askable()
  local reads = endpoints({ "list", "load" })
  return 0 < #reads and reads or endpoints({ "remove", "update", "patch", "create" })
end

-- Why a test that calls an operation skips.
runner.UNCALLED = "this SDK declares no operation to call"

local SAMPLE = { INTEGER = 1, NUMBER = 1, BOOLEAN = true }

-- What a call has to give an endpoint: each argument it requires, by its type,
-- any other name that chooses the endpoint but one the client sends, and its
-- action.
function runner.needed_args(point)
  local declared, chosen = point.args or {}, point.select or {}
  local out = {}
  for _, name in ipairs(chosen.exist or {}) do out[name] = "x01" end
  for _, kind in ipairs({ "query", "header", "cookie" }) do
    for _, arg in ipairs(declared[kind] or {}) do out[arg.name] = nil end
  end
  for _, kind in ipairs({ "params", "query", "header", "cookie" }) do
    for _, arg in ipairs(declared[kind] or {}) do
      if true == arg.reqd then
        local type_name = tostring(arg.type):gsub("[^A-Z]", "")
        out[arg.name] = SAMPLE[type_name] or "x01"
      end
    end
  end
  out["$action"] = chosen["$action"]
  return out
end

-- The client's accessor of each entity, by the entity's name. They are methods
-- of the class, the client's metatable: its __index is a function that hides
-- the options.
function runner.accessors(client)
  local out = {}
  for name, method in pairs(getmetatable(client)) do
    if type(name) == "string" and name:match("^[A-Z]") and type(method) == "function" then
      local ok, ent = pcall(method, client)
      if ok and type(ent) == "table" and ent.get_name ~= nil then out[ent:get_name()] = name end
    end
  end
  return out
end

-- The calls of a client that can reach the API, each to be run with what its
-- endpoint needs. An operation the config declares and no accessor answers is
-- an error.
function runner.calls(client)
  local found = runner.accessors(client)
  local out = {}
  for _, one in ipairs(runner.askable()) do
    local accessor = found[one.entity]
    if accessor == nil or type(client[accessor](client)[one.op]) ~= "function" then
      error("no accessor of this client answers " .. one.entity .. "." .. one.op, 0)
    end
    out[#out + 1] = function()
      local ent = client[accessor](client)
      return ent[one.op](ent, runner.needed_args(one.point))
    end
  end
  return out
end

-- The content a file flow moves, by the rule apidef writes its steps with.
function runner.file_content(content, size, seed)
  local n = content == "text" and 96 or 256
  local out = {}
  for i = 0, size - 1 do
    local k = (seed + 7 * (i // 2)) % n
    out[#out + 1] = content == "text" and (k == 95 and "\n" or string.char(32 + k)) or string.char(k)
  end
  return table.concat(out)
end


return runner

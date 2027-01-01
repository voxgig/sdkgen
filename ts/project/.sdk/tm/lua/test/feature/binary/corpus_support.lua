-- ProjectName SDK binary feature: what the runners of its shared cases have in common
--
-- How a case is read, and how a value is held against it. A null of its JSON is NULL.
-- corpus_world.lua holds its conversation.

local json = require("dkjson")
local support = require("test.feature.binary.binary_support")
local ascii = require("utility.ascii")
local vs = require("utility.struct.struct")

local OPTION = require("schema").OPTION
local merged, shown = support.merged, support.shown

local M = { ORIGIN = { api = "https://api.example.test", far = "https://files.example.test",
  other = "https://other.example.test" } }

local NULL = json.null

local TIME_AS = {
  iso = support.iso_time,
  seconds = function(at) return at end,
  millis = function(at) return 1000 * at end,
  ["local"] = function(at) return string.sub(support.iso_time(at), 1, 19) end,
  offset = function(at) return string.sub(support.iso_time(at + 7200), 1, 19) .. "+02:00" end,
  http = support.http_time,
}

-- Busted's progress marks share stdout, so a line of a suite starts one of its own.
function M.say(line) io.write("\n", line, "\n") end

-- What a case gives for a value, none for its null.
local function some(value)
  if value == NULL then return nil end
  return value
end


-- A case with each word replaced, as `#SIG1` by the signature of the first link, and
-- `{ in = 60 }` by a time so many seconds from `now`.
function M.filled_in(node, now, words)
  if type(node) == "string" then
    return (string.gsub(node, "#(%u+)(%d?)", function(word, n)
      if word == "SIG" then return support.signature(n) end
      return words[word .. n] or words[word]
    end))
  end
  if type(node) ~= "table" or node == NULL then return node end
  if node["in"] ~= nil then return TIME_AS[node.as or "iso"](now + node["in"]) end
  local out = setmetatable({}, getmetatable(node))
  for name, value in pairs(node) do
    out[M.filled_in(name, now, words)] = M.filled_in(value, now, words)
  end
  return out
end


-- How a value differs from what a case says of it, if anything: a map names only what
-- the case is about, null is nothing, and `#ANY` is anything else.
function M.differs(got, want, at, found)
  found = found or {}
  if type(want) == "table" and want ~= NULL then
    for _, name in ipairs(support.sorted(want)) do
      M.differs(type(got) == "table" and got[name] or nil, want[name], at .. "." .. ascii.text(name), found)
    end
    return found
  end
  got, want = some(got), some(want)
  if got ~= want and (want ~= "#ANY" or got == nil) then
    found[#found + 1] = at .. " is " .. shown(got) .. ", not " .. shown(want)
  end
  return found
end


-- A map with what a case states in place of its members, deep within it, where null
-- takes one out.
function M.changed(held, given)
  if type(given) ~= "table" or given == NULL or vs.islist(given) then return some(given) end
  local own = type(held) == "table" and merged(held) or {}
  for name, value in pairs(given) do own[name] = M.changed(own[name], value) end
  return own
end


-- The words that a text does not have in their order, and those it is to lack.
function M.misses(text, want, at)
  local from, out = 1, {}
  for _, word in ipairs(want.has or {}) do
    local first, last = string.find(text, word, from, true)
    if first == nil then out[#out + 1] = at .. " lacks " .. word else from = last + 1 end
  end
  for _, word in ipairs(want.lacks or {}) do
    if string.find(text, word, 1, true) ~= nil then out[#out + 1] = at .. " has " .. word end
  end
  return out
end


-- The answer of an endpoint that has this for its record, where the model takes it from.
function M.recorded(point, record, headers)
  local res = (point.transform or {}).res
  local body = {}
  support.place(body, type(res) == "string" and string.match(res, "^`(body.*)`$") or "body", record)
  return { headers = merged({ ["content-type"] = "application/json" }, headers), body = { json = body.body } }
end


-- The first plugin, feature or option of a case that this SDK does not have.
function M.lacks_of(kase, ...)
  local clients = { kase }
  for _, step in ipairs(kase.steps) do clients[#clients + 1] = step.client end
  for _, list in ipairs({ { ... }, kase.plugin or {} }) do
    for _, name in ipairs(list) do
      if not support.has(name) then return name end
    end
  end
  for _, one in ipairs(clients) do
    for _, feature in ipairs(type(one) == "table" and one.feature or {}) do
      if not support.featured(feature.name) then return feature.name end
    end
  end
  for _, one in ipairs(clients) do
    for id in pairs(type(one) == "table" and one.options or {}) do
      if (OPTION[id] or {}).retired ~= nil then return id end
    end
  end
  return nil
end


-- Whether a limit of the transport is to end a request that is answered too late: nothing
-- interrupts a supplied one. The deadline of `timeout` is looked at once the answer is there.
function M.is_late(kase)
  for _, feature in ipairs(kase.feature or {}) do
    if feature.name == "timeout" then return false end
  end
  for _, step in ipairs(kase.steps) do
    for _, one in ipairs((step.out or {}).err ~= nil and step.wire or {}) do
      if (one.res or {}).delay ~= nil then return true end
    end
  end
  return false
end


function M.corpus()
  local folder = string.match(debug.getinfo(1, "S").source, "^@(.+/)") or "./"
  local file = io.open(folder .. "../../../SDKREL/.sdk/test/test.json", "rb")
  if file == nil then return {} end
  local read = json.decode(file:read("a"), 1, NULL)
  file:close()
  return ((read or {}).feature or {}).binary or {}
end


-- Runs each case of a section that this SDK can drive, by the test's own calls. `missing`
-- answers what a case needs that this SDK lacks, and `run` what is wrong with one.
function M.run_section(busted, held, name, missing, run)
  local section = "feature.binary." .. name
  busted.describe(section, function()
    if held == nil then
      return busted.it("is in this project's corpus", function()
        busted.pending(section .. ": no such section in this project's corpus")
      end)
    end
    local ran = 0
    busted.it("holds cases", function() busted.assert.is_true(held.set ~= nil and 0 < #held.set) end)
    for _, raw in ipairs(held.set or {}) do
      local kase = M.filled_in(raw, 0, {})
      local lacking = missing(kase)
      if lacking ~= nil then
        M.say('skip "' .. kase.name .. '": needs ' .. lacking .. ", which this SDK does not have")
      else
        busted.it(kase.name, function()
          ran = ran + 1
          busted.assert.are.equal("", table.concat(run(raw), "\n"))
        end)
      end
    end
    busted.teardown(function()
      M.say(section .. ": ran " .. ran .. " of " .. #(held.set or {}) .. " case(s)")
      if ran == 0 then M.say(section .. ": inert (this SDK can drive none of its cases)") end
    end)
  end)
end


return M

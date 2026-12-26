-- ProjectName SDK: the shared config after test-mode operations.
--
-- Every client reads one config, so an operation that writes into it changes
-- what each client after it reads. This file calls each operation at each
-- endpoint, with every path and query parameter given, then compares.

local sdk = require("project-name-_sdk")
local make_config = require("config")
local shared_config = require("config_shared")
local ascii = require("utility.ascii")


local function sorted_keys(t)
  local keys = {}
  for k in pairs(type(t) == "table" and t or {}) do keys[#keys + 1] = k end
  table.sort(keys, ascii.less)
  return keys
end


describe("shared config", function()

  it("test-mode operations leave it as built", function()
    local client = sdk.test(nil, nil)
    local built = make_config()
    if #sorted_keys(built.entity) == 0 then
      pending("shared config: skipped, this SDK has no entity")
      return
    end
    local calls = 0
    for _, entname in ipairs(sorted_keys(built.entity)) do
      local found, EntityMod = pcall(require, "entity." .. entname .. "_entity")
      local ops = type(built.entity[entname].op) == "table" and built.entity[entname].op or {}
      for _, opname in ipairs(found and sorted_keys(ops) or {}) do
        local ent = EntityMod.new(client, nil)
        if type(ent[opname]) == "function" then
          for _, point in ipairs(ops[opname].points or {}) do
            local args = {}
            for _, kind in ipairs({ "params", "query" }) do
              for _, arg in ipairs((point.args or {})[kind] or {}) do
                args[arg.name] = "p1"
              end
            end
            pcall(ent[opname], ent, args)
            calls = calls + 1
          end
        end
      end
    end
    assert.is_true(calls > 0, "no operation was called")
    assert.same(make_config(), shared_config())
  end)

end)

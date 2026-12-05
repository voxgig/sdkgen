-- ProjectName SDK file content rule test
--
-- The content rule a file flow's steps share with apidef, which pins the same
-- rows in its own content fixture: bytes as hex, text as a JSON string.

local json = require("dkjson")
local runner = require("test.runner")

local ROWS = {
  { "bytes", 8, 0, "000007070e0e1515" },
  { "bytes", 6, 250, "fafa01010808" },
  { "bytes", 1, 9, "09" },
  { "bytes", 0, 3, "" },
  { "text", 6, 0, [["  ''.."]] },
  { "text", 4, 94, [["~~%%"]] },
  { "text", 3, 95, [["\n\n&"]] },
}

local function hex(s)
  return (s:gsub(".", function(c) return string.format("%02x", c:byte()) end))
end

describe("file_content", function()
  for _, row in ipairs(ROWS) do
    it(row[1] .. " " .. row[2] .. " " .. row[3], function()
      local got = runner.file_content(row[1], row[2], row[3])
      assert.are.equal(row[4], row[1] == "bytes" and hex(got) or json.encode(got))
    end)
  end

  it("a full write holds each pair the rule promises", function()
    local bytes = hex(runner.file_content("bytes", 512, 1))
    local spaced = bytes:gsub("..", "%0 ")
    for _, pair in ipairs({ "00", "ff", "0d", "0a", "22", "2d" }) do
      assert.is_truthy(spaced:find(pair .. " " .. pair .. " ", 1, true), pair)
    end
    local text = runner.file_content("text", 192, 1)
    for _, pair in ipairs({ "\n\n", '""', "--" }) do
      assert.is_truthy(text:find(pair, 1, true), json.encode(pair))
    end
  end)
end)

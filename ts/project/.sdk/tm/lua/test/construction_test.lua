-- ProjectName SDK construction test
--
-- A client built with no credential, outside test mode, as this SDK's config
-- describes it: created, with its one request carrying none, unless the
-- project requires the credential, when construction is refused.

local sdk = require("project-name-_sdk")
local config = require("config_shared")()


-- A base of its own, so the client takes the first scheme, not a server's.
local KEYLESS_BASE = "https://keyless.example.test"


describe("construction", function()

  it("keyless", function()
    local options = type(config.options) == "table" and config.options or {}
    local schemes = type(config.schemes) == "table" and config.schemes or {}
    local scheme = type(schemes[1]) == "table" and schemes[1] or {}
    local credential = type(scheme.credential) == "table" and scheme.credential
      or (type(config.credential) == "table" and config.credential or {})
    local auth = type(scheme.auth) == "table" and scheme.auth
      or (type(options.auth) == "table" and options.auth or {})
    if scheme.kind == "hmac" then
      pending("keyless: skipped, the first scheme signs, which the hmac feature does")
      return
    end
    for _, name in ipairs({ "apikey", "secret" }) do
      if type(options[name]) == "string" and options[name] ~= "" then
        pending("keyless: skipped, this SDK's config sets a credential")
        return
      end
    end

    local sent = {}
    local opts = {
      base = KEYLESS_BASE,
      utility = {
        fetcher = function(_ctx, fullurl, fetchdef)
          local headers = {}
          for k, v in pairs((fetchdef or {}).headers or {}) do
            headers[string.lower(tostring(k))] = tostring(v)
          end
          table.insert(sent, { url = tostring(fullurl), headers = headers })
          return { status = 200, statusText = "OK", headers = {},
            json = function() return {} end, body = "{}" }, nil
        end,
      },
    }

    if #credential > 0 then
      local made, err = pcall(sdk.new, opts)
      assert.is_false(made, "a client built without its credential was created")
      local msg = type(err) == "table" and tostring(err.msg) or tostring(err)
      assert.are.equal("auth_required", type(err) == "table" and err.code or nil, msg)
      for _, name in ipairs(credential) do
        assert.is_truthy(string.find(msg, name, 1, true), name .. ": " .. msg)
      end
      assert.is_truthy(string.find(msg, "auth = false", 1, true), msg)
      assert.are.equal(0, #sent, "a refused client sent a request")
      print("keyless: refused without " .. table.concat(credential, ", "))
      return
    end

    local res = sdk.new(opts):direct({ path = "/keyless", method = "GET" })
    assert.is_true(res.ok == true, "the request failed: " .. tostring(res.err))
    assert.are.equal(1, #sent, "one request")

    local req = sent[1]
    local parts = { req.url }
    for k, v in pairs(req.headers) do
      table.insert(parts, k .. "=" .. v)
    end
    local seen = table.concat(parts, " ")
    local name = type(auth.name) == "string" and auth.name or ""
    local where = type(auth["in"]) == "string" and auth["in"] ~= "" and auth["in"] or "header"
    for _, header in ipairs({ "authorization", "cookie", where == "header" and string.lower(name) or "" }) do
      if header ~= "" then
        assert.is_nil(req.headers[header], header .. " was sent: " .. seen)
      end
    end
    for _, value in pairs(req.headers) do
      local lower = string.lower(value)
      assert.is_falsy(lower:find("^basic%f[^%w_]") or lower:find("^bearer%f[^%w_]"),
        "a credential header was sent: " .. seen)
    end
    if where == "query" and name ~= "" then
      local query = string.match(req.url, "%?([^#]*)") or ""
      for pair in string.gmatch(query, "[^&]+") do
        local key = string.match(pair, "^([^=]*)"):gsub("%%(%x%x)", function(hex)
          return string.char(tonumber(hex, 16))
        end)
        assert.are_not.equal(name, key, "the credential parameter was sent: " .. seen)
      end
    end
    print("keyless: sent 1 request, no credential")
  end)
end)

-- ProjectName SDK utility: the digests the request signer carries.

local vs = require("utility.struct.struct")
local OPTION = require("utility.option").OPTION

-- The vendored crypto has SHA-256 alone.
local CARRIED = { sha256 = true }

-- The first digest a signing scheme needs that this SDK cannot compute, or nil.
local function uncarried(scheme)
  for _, d in ipairs({ vs.getpath(scheme, "hmac.digest"), vs.getpath(scheme, "hmac.body.digest") }) do
    if type(d) == "string" and not CARRIED[d] then
      return d
    end
  end
  return nil
end

local function refusal(sdkname, scheme, digest)
  return sdkname .. ": the auth scheme '" .. scheme .. "' signs with " .. digest ..
    ", which this SDK's language does not carry yet: choose another scheme with " ..
    OPTION["auth.scheme"].path
end

return {
  uncarried = uncarried,
  refusal = refusal,
}

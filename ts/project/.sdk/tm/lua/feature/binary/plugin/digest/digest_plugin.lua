-- ProjectName SDK binary feature: digest plugin

local sha = require("utility.sha")


local function hexed(bytes)
  return (string.gsub(bytes, ".", function(c) return string.format("%02x", string.byte(c)) end))
end


-- A hash fed chunk by chunk, read once as padded base64. MD5 is not one.
local function hasher(algorithm)
  local h = sha.new_hash(algorithm)
  return {
    update = h.update,
    digest = function() return sha.base64(h.raw()) end,
  }
end


local CHECKSUMS = { md5 = "md5", sha1 = "sha-1", sha256 = "sha-256", sha512 = "sha-512" }

-- A hash that an upload in parts states, by its name in the model. SHA-1 and MD5
-- are for an API that asks for one, and verify no file.
local function checksum(name)
  local h = sha.new_hash(CHECKSUMS[name])
  return {
    update = h.update,
    digest = function(hex)
      local raw = h.copy().raw()
      return hex and hexed(raw) or sha.base64(raw)
    end,
  }
end


return {
  hex = function(algorithm, text)
    local h = sha.new_hash(algorithm)
    h.update(text)
    return hexed(h.raw())
  end,
  binaryDigest = {
    name = "digest",
    hasher = hasher,
    checksum = checksum,
  },
}

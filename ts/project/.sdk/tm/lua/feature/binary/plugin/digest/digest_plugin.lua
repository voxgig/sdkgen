-- ProjectName SDK binary feature: digest plugin

local sha = require("utility.sha")


-- A hash fed chunk by chunk, read once as padded base64. MD5 is not one.
local function hasher(algorithm)
  local h = sha.new_hash(algorithm)
  return {
    update = h.update,
    digest = function() return sha.base64(h.raw()) end,
  }
end


return {
  hex = function(algorithm, text)
    local h = sha.new_hash(algorithm)
    h.update(text)
    return (string.gsub(h.raw(), ".", function(c) return string.format("%02x", string.byte(c)) end))
  end,
  binaryDigest = {
    name = "digest",
    hasher = hasher,
  },
}

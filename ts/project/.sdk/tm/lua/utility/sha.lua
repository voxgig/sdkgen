-- ProjectName SDK utility: sha
--
-- Lua's standard library has no hash, so the SHA family (FIPS 180-4) and MD5
-- (RFC 1321) are this SDK's own source, not a vendored library's. A hex literal
-- past a 64-bit integer's signed range wraps to the same bits.

local M = {}

local K256 = {
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
}

local K512 = {
  0x428a2f98d728ae22, 0x7137449123ef65cd, 0xb5c0fbcfec4d3b2f, 0xe9b5dba58189dbbc,
  0x3956c25bf348b538, 0x59f111f1b605d019, 0x923f82a4af194f9b, 0xab1c5ed5da6d8118,
  0xd807aa98a3030242, 0x12835b0145706fbe, 0x243185be4ee4b28c, 0x550c7dc3d5ffb4e2,
  0x72be5d74f27b896f, 0x80deb1fe3b1696b1, 0x9bdc06a725c71235, 0xc19bf174cf692694,
  0xe49b69c19ef14ad2, 0xefbe4786384f25e3, 0x0fc19dc68b8cd5b5, 0x240ca1cc77ac9c65,
  0x2de92c6f592b0275, 0x4a7484aa6ea6e483, 0x5cb0a9dcbd41fbd4, 0x76f988da831153b5,
  0x983e5152ee66dfab, 0xa831c66d2db43210, 0xb00327c898fb213f, 0xbf597fc7beef0ee4,
  0xc6e00bf33da88fc2, 0xd5a79147930aa725, 0x06ca6351e003826f, 0x142929670a0e6e70,
  0x27b70a8546d22ffc, 0x2e1b21385c26c926, 0x4d2c6dfc5ac42aed, 0x53380d139d95b3df,
  0x650a73548baf63de, 0x766a0abb3c77b2a8, 0x81c2c92e47edaee6, 0x92722c851482353b,
  0xa2bfe8a14cf10364, 0xa81a664bbc423001, 0xc24b8b70d0f89791, 0xc76c51a30654be30,
  0xd192e819d6ef5218, 0xd69906245565a910, 0xf40e35855771202a, 0x106aa07032bbd1b8,
  0x19a4c116b8d2d0c8, 0x1e376c085141ab53, 0x2748774cdf8eeb99, 0x34b0bcb5e19b48a8,
  0x391c0cb3c5c95a63, 0x4ed8aa4ae3418acb, 0x5b9cca4f7763e373, 0x682e6ff3d6b2b8a3,
  0x748f82ee5defb2fc, 0x78a5636f43172f60, 0x84c87814a1f0ab72, 0x8cc702081a6439ec,
  0x90befffa23631e28, 0xa4506cebde82bde9, 0xbef9a3f7b2c67915, 0xc67178f2e372532b,
  0xca273eceea26619c, 0xd186b8c721c0c207, 0xeada7dd6cde0eb1e, 0xf57d4f7fee6ed178,
  0x06f067aa72176fba, 0x0a637dc5a2c898a6, 0x113f9804bef90dae, 0x1b710b35131c471b,
  0x28db77f523047d84, 0x32caab7b40c72493, 0x3c9ebe0a15c9bebc, 0x431d67c49c100d4c,
  0x4cc5d4becb3e42b6, 0x597f299cfc657e2a, 0x5fcb6fab3ad6faec, 0x6c44198c4a475817,
}

local H256 = {
  0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
}

local H512 = {
  0x6a09e667f3bcc908, 0xbb67ae8584caa73b, 0x3c6ef372fe94f82b, 0xa54ff53a5f1d36f1,
  0x510e527fade682d1, 0x9b05688c2b3e6c1f, 0x1f83d9abfb41bd6b, 0x5be0cd19137e2179,
}

-- MD5 begins with the first four of these.
local H160 = { 0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476, 0xc3d2e1f0 }

-- MD5's constants are the sines of its steps.
local K128 = {}
for i = 1, 64 do
  K128[i] = math.floor(math.abs(math.sin(i)) * 4294967296)
end

local TURNS = { 7, 12, 17, 22, 5, 9, 14, 20, 4, 11, 16, 23, 6, 10, 15, 21 }

local M32 = 0xffffffff


local function rotr64(x, n)
  return (x >> n) | (x << (64 - n))
end


-- A word stands in both halves of an integer while it is rotated, so that a
-- shift is enough. What is left above its bits goes with the last mask.
local WORDS = ">" .. string.rep("I4", 16)

local function block256(h, msg, at)
  local w = { string.unpack(WORDS, msg, at) }
  for i = 17, 64 do
    local x, y = w[i - 15], w[i - 2]
    local xx, yy = x | x << 32, y | y << 32
    w[i] = (w[i - 16] + w[i - 7] + (xx >> 7 ~ xx >> 18 ~ x >> 3) + (yy >> 17 ~ yy >> 19 ~ y >> 10)) & M32
  end
  local a, b, c, d, e, f, g, hh = h[1], h[2], h[3], h[4], h[5], h[6], h[7], h[8]
  for i = 1, 64 do
    local aa, ee = a | a << 32, e | e << 32
    local t1 = hh + (ee >> 6 ~ ee >> 11 ~ ee >> 25) + (e & f ~ ~e & g) + K256[i] + w[i]
    local t2 = (aa >> 2 ~ aa >> 13 ~ aa >> 22) + (a & b ~ a & c ~ b & c)
    hh, g, f, e, d, c, b, a = g, f, e, (d + t1) & M32, c, b, a, (t1 + t2) & M32
  end
  h[1], h[2], h[3], h[4] = (h[1] + a) & M32, (h[2] + b) & M32, (h[3] + c) & M32, (h[4] + d) & M32
  h[5], h[6], h[7], h[8] = (h[5] + e) & M32, (h[6] + f) & M32, (h[7] + g) & M32, (h[8] + hh) & M32
end


local function block512(h, msg, at)
  local w = {}
  for i = 0, 15 do
    w[i] = string.unpack(">i8", msg, at + i * 8)
  end
  for i = 16, 79 do
    local s0 = rotr64(w[i - 15], 1) ~ rotr64(w[i - 15], 8) ~ (w[i - 15] >> 7)
    local s1 = rotr64(w[i - 2], 19) ~ rotr64(w[i - 2], 61) ~ (w[i - 2] >> 6)
    w[i] = w[i - 16] + s0 + w[i - 7] + s1
  end
  local a, b, c, d, e, f, g, hh = h[1], h[2], h[3], h[4], h[5], h[6], h[7], h[8]
  for i = 0, 79 do
    local s1 = rotr64(e, 14) ~ rotr64(e, 18) ~ rotr64(e, 41)
    local ch = (e & f) ~ (~e & g)
    local t1 = hh + s1 + ch + K512[i + 1] + w[i]
    local s0 = rotr64(a, 28) ~ rotr64(a, 34) ~ rotr64(a, 39)
    local maj = (a & b) ~ (a & c) ~ (b & c)
    local t2 = s0 + maj
    hh, g, f, e, d, c, b, a = g, f, e, d + t1, c, b, a, t1 + t2
  end
  h[1], h[2], h[3], h[4] = h[1] + a, h[2] + b, h[3] + c, h[4] + d
  h[5], h[6], h[7], h[8] = h[5] + e, h[6] + f, h[7] + g, h[8] + hh
end


local function block160(h, msg, at)
  local w = { string.unpack(WORDS, msg, at) }
  for i = 17, 80 do
    local x = w[i - 3] ~ w[i - 8] ~ w[i - 14] ~ w[i - 16]
    w[i] = (x << 1 | x >> 31) & M32
  end
  local a, b, c, d, e = h[1], h[2], h[3], h[4], h[5]
  for i = 1, 80 do
    local f
    if i <= 20 then
      f = (b & c | ~b & d) + 0x5a827999
    elseif i <= 40 then
      f = (b ~ c ~ d) + 0x6ed9eba1
    elseif i <= 60 then
      f = (b & c | b & d | c & d) + 0x8f1bbcdc
    else
      f = (b ~ c ~ d) + 0xca62c1d6
    end
    a, b, c, d, e = ((a << 5 | a >> 27) + f + e + w[i]) & M32, a, (b << 30 | b >> 2) & M32, c, d
  end
  h[1], h[2], h[3] = (h[1] + a) & M32, (h[2] + b) & M32, (h[3] + c) & M32
  h[4], h[5] = (h[4] + d) & M32, (h[5] + e) & M32
end


local function block128(h, msg, at)
  local w = { string.unpack("<" .. string.sub(WORDS, 2), msg, at) }
  local a, b, c, d = h[1], h[2], h[3], h[4]
  for i = 0, 63 do
    local f, from
    if i < 16 then
      f, from = b & c | ~b & d, i
    elseif i < 32 then
      f, from = b & d | c & ~d, 5 * i + 1
    elseif i < 48 then
      f, from = b ~ c ~ d, 3 * i + 5
    else
      f, from = c ~ (b | ~d & M32), 7 * i
    end
    local x, turn = (a + f + K128[i + 1] + w[from % 16 + 1]) & M32, TURNS[i // 16 * 4 + i % 4 + 1]
    a, b, c, d = d, (b + (x << turn | x >> 32 - turn)) & M32, b, c
  end
  h[1], h[2], h[3], h[4] = (h[1] + a) & M32, (h[2] + b) & M32, (h[3] + c) & M32, (h[4] + d) & M32
end


-- A hash fed chunk by chunk: `size` is the block size, `block` the
-- compression, `word` the pack format of a state word; `held` and `count`
-- carry a copy's unhashed tail and length.
local function hash(init, size, block, word, lenfmt, held, count)
  local h = { table.unpack(init) }
  local pending = held or ""
  local total = count or 0
  local out = {}

  function out.update(chunk)
    total = total + #chunk
    pending = pending .. chunk
    local at = 1
    while at + size - 1 <= #pending do
      block(h, pending, at)
      at = at + size
    end
    pending = string.sub(pending, at)
  end

  -- Another hash holding the same state, so a digest can be read mid-stream.
  function out.copy()
    return hash(h, size, block, word, lenfmt, pending, total)
  end

  function out.raw()
    local tail = pending .. "\128"
    local lenbytes = size // 8
    local pad = (size - lenbytes - #tail % size) % size
    tail = tail .. string.rep("\0", pad) .. string.pack(lenfmt, total * 8)
    for at = 1, #tail, size do
      block(h, tail, at)
    end
    local parts = {}
    for i = 1, #h do
      parts[i] = string.pack(word, h[i])
    end
    return table.concat(parts)
  end

  return out
end


local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

---@param bytes string
---@return string
function M.base64(bytes)
  local out = {}
  for at = 1, #bytes, 3 do
    local a, b, c = string.byte(bytes, at, at + 2)
    local n = (a << 16) | ((b or 0) << 8) | (c or 0)
    out[#out + 1] = string.sub(B64, (n >> 18) + 1, (n >> 18) + 1) ..
      string.sub(B64, ((n >> 12) & 63) + 1, ((n >> 12) & 63) + 1) ..
      (b == nil and "=" or string.sub(B64, ((n >> 6) & 63) + 1, ((n >> 6) & 63) + 1)) ..
      (c == nil and "=" or string.sub(B64, (n & 63) + 1, (n & 63) + 1))
  end
  return table.concat(out)
end


local HASHES = {
  ["sha-256"] = { H256, 64, block256, ">I4", ">I8" },
  ["sha-512"] = { H512, 128, block512, ">i8", ">I16" },
  ["sha-1"] = { H160, 64, block160, ">I4", ">I8" },
  ["md5"] = { { table.unpack(H160, 1, 4) }, 64, block128, "<I4", "<I8" },
}

---@param algorithm string
---@return table
function M.new_hash(algorithm)
  return hash(table.unpack(HASHES[algorithm]))
end


-- The raw SHA-256 of a whole string.
---@param text string
---@return string
function M.sha256(text)
  local h = M.new_hash("sha-256")
  h.update(text)
  return h.raw()
end


return M

-- ProjectName SDK utility: fetcher

local vs = require("utility.struct.struct")
local json = require("dkjson")
local tls = require("utility.tls")
local transfer = require("utility.transfer")
local media = require("utility.media")
local optionmod = require("utility.option")
local ascii = require("utility.ascii")
local originmod = require("utility.origin")

local option = optionmod.option
local OPTION = optionmod.OPTION
local origin_of = originmod.origin_of
local api_origin = originmod.api_origin
local is_bare = originmod.is_bare

local getonly_refusal = require("utility.getonly")

-- Inflate, in Lua: luasocket decodes no Content-Encoding, and a server may
-- compress its answer unasked. Canonical Huffman decoding a bit at a time, as
-- zlib's puff.c does, so no C library is needed.
local LBASE = { 3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
  35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258 }
local LEXT = { 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
  3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0 }
local DBASE = { 1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
  257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577 }
local DEXT = { 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
  7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13 }
local CLORDER = { 16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15 }

-- The canonical code for code lengths lens[0..n-1].
local function huffman(lens, n)
  local count, offs, symbol = {}, {}, {}
  for len = 0, 15 do count[len] = 0 end
  for sym = 0, n - 1 do count[lens[sym]] = count[lens[sym]] + 1 end
  offs[1] = 0
  for len = 1, 14 do offs[len + 1] = offs[len] + count[len] end
  for sym = 0, n - 1 do
    local len = lens[sym]
    if len ~= 0 then
      symbol[offs[len]] = sym
      offs[len] = offs[len] + 1
    end
  end
  return { count = count, symbol = symbol }
end

local FIXED_LEN, FIXED_DIST
do
  local lens = {}
  for sym = 0, 287 do
    lens[sym] = sym < 144 and 8 or sym < 256 and 9 or sym < 280 and 7 or 8
  end
  FIXED_LEN = huffman(lens, 288)
  local dists = {}
  for sym = 0, 29 do dists[sym] = 5 end
  FIXED_DIST = huffman(dists, 30)
end

local function inflate_raw(data, pos)
  local size = #data
  local bitbuf, bitcnt = 0, 0
  local out, n = {}, 0

  local function bits(need)
    while bitcnt < need do
      if pos > size then error("inflate: the data ends early", 0) end
      bitbuf = bitbuf | (string.byte(data, pos) << bitcnt)
      pos = pos + 1
      bitcnt = bitcnt + 8
    end
    local val = bitbuf & ((1 << need) - 1)
    bitbuf = bitbuf >> need
    bitcnt = bitcnt - need
    return val
  end

  local function decode(h)
    local code, first, index = 0, 0, 0
    for len = 1, 15 do
      code = code | bits(1)
      local count = h.count[len]
      if code - count < first then
        return h.symbol[index + (code - first)]
      end
      index = index + count
      first = (first + count) << 1
      code = code << 1
    end
    error("inflate: an invalid code", 0)
  end

  local function codes(lencode, distcode)
    while true do
      local sym = decode(lencode)
      if sym < 256 then
        n = n + 1
        out[n] = sym
      elseif sym == 256 then
        return
      else
        sym = sym - 257
        if sym >= 29 then error("inflate: an invalid length", 0) end
        local len = LBASE[sym + 1] + bits(LEXT[sym + 1])
        local dsym = decode(distcode)
        if dsym >= 30 then error("inflate: an invalid distance", 0) end
        local dist = DBASE[dsym + 1] + bits(DEXT[dsym + 1])
        if dist > n then error("inflate: a distance too far back", 0) end
        for _ = 1, len do
          n = n + 1
          out[n] = out[n - dist]
        end
      end
    end
  end

  repeat
    local last = bits(1)
    local kind = bits(2)
    if kind == 0 then
      -- A stored block starts on a byte boundary: what is left of this byte goes.
      bitbuf, bitcnt = 0, 0
      if pos + 3 > size then error("inflate: the data ends early", 0) end
      local a, b, c, d = string.byte(data, pos, pos + 3)
      local len = a | (b << 8)
      if len ~= (~(c | (d << 8)) & 0xffff) then
        error("inflate: a stored block length is corrupt", 0)
      end
      pos = pos + 4
      if pos + len - 1 > size then error("inflate: the data ends early", 0) end
      for i = pos, pos + len - 1 do
        n = n + 1
        out[n] = string.byte(data, i)
      end
      pos = pos + len
    elseif kind == 1 then
      codes(FIXED_LEN, FIXED_DIST)
    elseif kind == 2 then
      local nlen = bits(5) + 257
      local ndist = bits(5) + 1
      local ncode = bits(4) + 4
      if nlen > 286 or ndist > 30 then error("inflate: too many codes", 0) end
      local lens = {}
      for i = 0, 18 do lens[i] = 0 end
      for i = 1, ncode do lens[CLORDER[i]] = bits(3) end
      local lencode = huffman(lens, 19)
      local all = {}
      local index = 0
      while index < nlen + ndist do
        local sym = decode(lencode)
        if sym < 16 then
          all[index] = sym
          index = index + 1
        else
          local len, rep = 0, 0
          if sym == 16 then
            if index == 0 then error("inflate: a repeat with nothing before it", 0) end
            len = all[index - 1]
            rep = 3 + bits(2)
          elseif sym == 17 then
            rep = 3 + bits(3)
          else
            rep = 11 + bits(7)
          end
          if index + rep > nlen + ndist then error("inflate: too many lengths", 0) end
          for _ = 1, rep do
            all[index] = len
            index = index + 1
          end
        end
      end
      if all[256] == 0 then error("inflate: no end-of-block code", 0) end
      local litlens, distlens = {}, {}
      for i = 0, nlen - 1 do litlens[i] = all[i] end
      for i = 0, ndist - 1 do distlens[i] = all[nlen + i] end
      codes(huffman(litlens, nlen), huffman(distlens, ndist))
    else
      error("inflate: an invalid block type", 0)
    end
  until last == 1

  local parts = {}
  for i = 1, n, 4096 do
    parts[#parts + 1] = string.char(table.unpack(out, i, math.min(i + 4095, n)))
  end
  return table.concat(parts)
end

-- A gzip or deflate body decoded; deflate is zlib-wrapped, or raw as some
-- servers send it.
local function decode_body(body, encoding)
  if encoding == "gzip" or encoding == "x-gzip" then
    local a, b, method, flags = string.byte(body, 1, 4)
    if a ~= 0x1f or b ~= 0x8b or method ~= 8 then
      error("not gzip data", 0)
    end
    local pos = 11
    if flags & 4 ~= 0 then
      local lo, hi = string.byte(body, pos, pos + 1)
      pos = pos + 2 + (lo | ((hi or 0) << 8))
    end
    if flags & 8 ~= 0 then pos = (string.find(body, "\0", pos, true) or #body) + 1 end
    if flags & 16 ~= 0 then pos = (string.find(body, "\0", pos, true) or #body) + 1 end
    if flags & 2 ~= 0 then pos = pos + 2 end
    return inflate_raw(body, pos)
  end
  local cmf, flg = string.byte(body, 1, 2)
  if cmf ~= nil and flg ~= nil and cmf & 0x0f == 8 and ((cmf << 8) | flg) % 31 == 0 then
    return inflate_raw(body, 3)
  end
  return inflate_raw(body, 1)
end

-- A file transfer's download, read as it is taken: the transport contract's
-- response `stream`, an ltn12 source answering the next chunk and nil at the
-- end, with the headers known before the first byte. http.request reads a
-- whole body into its sink before it returns, so this drives luasocket's own
-- connection methods, as http.request does, and answers what each socket
-- read gives, however short. `cancel` closes the connection.
local IDLE = 60

local function stream_once(http, fullurl, method, headers, body_str, body_source, create, idle_limit,
    signal)
  local idle_after = idle_limit or IDLE
  local url = require("socket.url")
  local parsed = url.parse(fullurl, { path = "/", scheme = "http" })
  local port = tonumber(parsed.port) or (parsed.scheme == "https" and 443 or 80)
  local ok, h = pcall(http.open, parsed.host, port, create or require("socket").tcp)
  if not ok then
    return nil, tostring(h)
  end
  local send = {}
  for k, v in pairs(headers) do
    send[ascii.lower(k)] = ascii.text(v)
  end
  send["host"] = parsed.host .. ((port == 80 or port == 443) and "" or ":" .. port)
  send["connection"] = "close"
  local source = body_source or (body_str and require("ltn12").source.string(body_str)) or nil
  if source ~= nil and send["content-length"] == nil then
    send["transfer-encoding"] = "chunked"
  end
  local uri = url.build({ path = parsed.path, params = parsed.params, query = parsed.query })
  local sent, code, rheaders = pcall(function()
    h:sendrequestline(method, uri)
    h:sendheaders(send)
    if source ~= nil then
      h:sendbody(send, source)
    end
    local c = h:receivestatusline()
    while c == 100 do
      h:receiveheaders()
      c = h:receivestatusline()
    end
    return c, h:receiveheaders()
  end)
  if not sent then
    pcall(h.close, h)
    return nil, tostring(code)
  end

  local sock = h.c
  sock:settimeout(0.1)
  local done = method == "HEAD" or code == 204 or code == 304
  -- The feature's rule: a length not all digits, or too long to fit, is
  -- undeclared, and the body is read to the connection's end.
  local left = require("utility.media").header_integer(rheaders, "content-length")
  local chunked = string.find(ascii.lower(rheaders["transfer-encoding"] or ""), "chunked") ~= nil
  local inchunk = 0
  local function close()
    done = true
    pcall(h.close, h)
  end

  -- Up to `max` bytes, as soon as any have arrived.
  local function some(max)
    local idle = 0
    while true do
      local chunk, err, partial = sock:receive(max)
      if chunk ~= nil then
        return chunk
      end
      if partial ~= nil and partial ~= "" then
        return partial
      end
      if err ~= "timeout" then
        return ""
      end
      -- A stalled read looks at the call's signal as it waits.
      if type(signal) == "function" and signal() == true then
        error("request aborted", 0)
      end
      idle = idle + 0.1
      if idle_after <= idle then
        error("timeout", 0)
      end
    end
  end

  local function line()
    local idle, got = 0, ""
    while true do
      local text, err, partial = sock:receive("*l")
      if text ~= nil then
        return got .. text
      end
      got = got .. (partial or "")
      if err ~= "timeout" then
        error("Unexpected end of stream", 0)
      end
      idle = idle + 0.1
      if idle_after <= idle then
        error("timeout", 0)
      end
    end
  end

  local stream = function()
    if done then
      return nil
    end
    local ok2, chunk = pcall(function()
      if chunked then
        if inchunk == 0 then
          inchunk = tonumber(string.match(line(), "^%s*(%x+)") or "", 16)
          if inchunk == nil then
            error("Malformed chunk head", 0)
          end
          if inchunk == 0 then
            close()
            return nil
          end
        end
        local got = some(math.min(inchunk, 65536))
        if got == "" then
          error("Unexpected end of stream", 0)
        end
        inchunk = inchunk - #got
        if inchunk == 0 then
          line()
        end
        return got
      end
      local got = some(left ~= nil and math.min(left, 65536) or 65536)
      if left ~= nil then
        left = left - #got
      end
      if got == "" or left == 0 then
        close()
      end
      return got ~= "" and got or nil
    end)
    if not ok2 then
      close()
      return nil, chunk
    end
    return chunk
  end
  if done then
    close()
  end

  local resp_headers = {}
  for k, v in pairs(rheaders or {}) do
    resp_headers[ascii.lower(k)] = v
  end
  return {
    status = code,
    statusText = code >= 400 and "Error" or "OK",
    headers = resp_headers,
    stream = stream,
    cancel = close,
    json = function() return nil end,
  }, nil
end


local function send_once(fullurl, fetchdef, trust)
  -- Use LuaSocket or similar for real HTTP requests.
  -- This is the default live implementation.
  local http_ok, http = pcall(require, "socket.http")
  local ltn12_ok, ltn12 = pcall(require, "ltn12")

  if not http_ok or not ltn12_ok then
    return nil, "HTTP library not available (install luasocket)"
  end

  local method = fetchdef["method"] or "GET"
  local body_str = fetchdef["body"]
  local headers = fetchdef["headers"] or {}
  -- The transport contract's request reader: an ltn12 source, read as sent.
  local body_source = type(body_str) == "function" and body_str or nil

  if type(body_str) ~= "string" then
    body_str = nil
  end

  if body_str ~= nil then
    headers["content-length"] = tostring(#body_str)
  elseif body_source == nil and (method == "POST" or method == "PUT" or method == "PATCH") then
    -- A server may refuse a write that does not state its body's length.
    headers["content-length"] = "0"
  end

  -- Default User-Agent — many CDNs reject requests with no UA. Set the
  -- project's agent (main.kit.http.useragent) unless the caller set one.
  local has_ua = false
  for k, _ in pairs(headers) do
    if ascii.lower(k) == "user-agent" then
      has_ua = true
      break
    end
  end
  if not has_ua and not is_bare(fetchdef) then
    headers["User-Agent"] = "PROJECTUSERAGENT"
  end

  -- An https connection is verified before any byte of the request is sent.
  local create, refused = tls.create(fullurl, trust)
  if refused ~= nil then
    return nil, refused
  end

  local limits = transfer.limits_of(fetchdef)
  if limits ~= nil then
    create = transfer.timed_create(create or require("socket").tcp, limits)
  end
  local mark = fetchdef["transfer"]
  if type(mark) == "table" and mark.direction == "read" and type(http.open) == "function" then
    return stream_once(http, fullurl, method, headers, body_str, body_source, create,
      limits ~= nil and limits.idle > 0 and limits.idle / 1000 or nil, fetchdef["signal"])
  end

  -- A bound in milliseconds, for a caller beneath the timeout feature;
  -- luasocket reads its timeout from the module, so it is restored after.
  local bound = fetchdef["timeout"]
  local was = http.TIMEOUT
  if type(bound) == "number" and bound > 0 then
    http.TIMEOUT = bound / 1000
  end

  local response_body = {}
  local res, code, response_headers = http.request({
    url = fullurl,
    method = method,
    headers = headers,
    source = body_source or (body_str and ltn12.source.string(body_str)) or nil,
    sink = ltn12.sink.table(response_body),
    redirect = false,
    create = create,
  })
  http.TIMEOUT = was

  if not res then
    return nil, code
  end

  local body = table.concat(response_body)
  local resp_headers = {}
  if type(response_headers) == "table" then
    for k, v in pairs(response_headers) do
      resp_headers[ascii.lower(k)] = v
    end
  end

  local encoding = ascii.lower(tostring(resp_headers["content-encoding"] or ""))
  encoding = string.match(encoding, "^%s*(.-)%s*$")
  if body ~= "" and (encoding == "gzip" or encoding == "x-gzip" or encoding == "deflate") then
    local decoded_ok, decoded = pcall(decode_body, body, encoding)
    if not decoded_ok then
      return nil, "response body is not valid " .. encoding .. " data: " .. tostring(decoded)
    end
    body = decoded
  end

  local json_body = nil
  local unreadable = false
  if string.find(body, "%S") then
    local decoded, pos, err = json.decode(body)
    if err ~= nil or string.find(body, "%S", pos) then
      unreadable = true
    else
      json_body = decoded
    end
  end

  local status_text = "OK"
  if code >= 400 then
    status_text = "Error"
  end

  return {
    status = code,
    statusText = status_text,
    headers = resp_headers,
    json = function() return json_body end,
    body = body,
    unreadable = unreadable,
  }, nil
end


local REDIRECT_STATUS = { [301] = true, [302] = true, [303] = true, [307] = true, [308] = true }
local REDIRECT_MAX = 5
local CREDENTIAL_HEADERS = { authorization = true, cookie = true, ["proxy-authorization"] = true }

-- What another origin is not sent: the names every client drops, and
-- whatever the SDK holds as a secret, by its name or by its value.
local function is_credential(ctx, name, value)
  if CREDENTIAL_HEADERS[ascii.lower(name)] then
    return true
  end
  local secret = type(ctx) == "table" and type(ctx.utility) == "table" and ctx.utility.clean_secret or nil
  return type(secret) == "function" and secret(ctx, name, value) == true
end

local FILE_REDIRECT = { [301] = true, [302] = true, [307] = true, [308] = true }


local function carries_file(ctx)
  return type(ctx) == "table" and type(ctx.sources) == "table" and next(ctx.sources) ~= nil
end


-- A transfer, or a request whose body was built from a binary source.
local function governed(ctx, fetchdef)
  return transfer.transfer_of(ctx, fetchdef) ~= nil or carries_file(ctx)
end


local function resolve(url, location)
  local ok, out = pcall(require("socket.url").absolute, url, (string.gsub(location, "%s", "")))
  if not ok or type(out) ~= "string" then
    return nil
  end
  return (string.gsub(out, "#.*$", ""))
end


-- luasocket follows no 308 and refuses a relative Location from https, so a
-- GET or HEAD follows a redirect here, unless the fetch definition says
-- "manual", each hop passing the GET-only guard first; past REDIRECT_MAX hops,
-- or where a body would go to another origin, the 3xx is the answer. Another
-- origin is not sent the credentials unless both are the API's own. A
-- governed request always says "manual": follow_redirects decides its hops,
-- around whatever fetch is used.
local function default_http_fetch(ctx, fullurl, fetchdef)
  local trust, untrusted = tls.trust(option(ctx, OPTION["tls.fingerprint"]),
    option(ctx, OPTION["tls.ca"]))
  if untrusted ~= nil then
    return nil, untrusted
  end
  local method = ascii.upper(tostring(fetchdef["method"] or "GET"))
  local follow = (method == "GET" or method == "HEAD") and fetchdef["redirect"] ~= "manual"
  local signer = not is_bare(fetchdef) and type(ctx) == "table" and type(ctx.client) == "table"
    and ctx.client._signer or nil
  local resign = false
  local left = false
  local url = fullurl
  local hops = 0
  while true do
    local refused = getonly_refusal(url, fetchdef["method"])
    if refused then
      return nil, refused
    end
    -- A signature covers one request, so a hop is signed afresh while the
    -- chain stays on the API's origins; once it has left them, no hop is
    -- signed, and a bare request never is.
    if resign then
      local signed, serr = signer(ctx, url, fetchdef)
      if serr ~= nil then
        return nil, serr
      end
      fetchdef = signed
    end
    local res, err = send_once(url, fetchdef, trust)
    -- Each answer names the URL that gave it, which the cost feature checks
    -- before it reads a price.
    if type(res) == "table" then
      res.url = url
    end
    local location = res ~= nil and res.headers ~= nil and res.headers["location"] or nil
    if not follow or type(location) ~= "string" or hops >= REDIRECT_MAX
        or not REDIRECT_STATUS[res.status] then
      return res, err
    end
    local nexturl = resolve(url, location)
    if nexturl == nil then
      return res, err
    end
    local crosses = origin_of(nexturl) ~= origin_of(url)
    -- A credential crosses origins only between two of the API's own.
    local leaves = crosses and not (api_origin(ctx, url) and api_origin(ctx, nexturl))
    left = left or leaves
    resign = not left and type(signer) == "function"
    if crosses and fetchdef["body"] ~= nil then
      return res, err
    end
    if leaves then
      local headers = {}
      for k, v in pairs(fetchdef["headers"] or {}) do
        if not is_credential(ctx, k, v) then
          headers[k] = v
        end
      end
      local copy = {}
      for k, v in pairs(fetchdef) do
        copy[k] = v
      end
      copy["headers"] = headers
      fetchdef = copy
    end
    transfer.cancel_body(res)
    url = nexturl
    hops = hops + 1
  end
end


-- The hop rule of a governed request, around any fetch: the transport is
-- asked not to follow, and a redirect it followed anyway is refused. A
-- request that carries a file never resolves on a redirect it leaves.
---@param ctx ProjectNameContext
---@param fetch fun(url: string, def: table): table?, any
---@param fullurl string
---@param fetchdef table
---@return table?
---@return any
local function follow_redirects(ctx, fetch, fullurl, fetchdef)
  local url = fullurl
  local def = {}
  for k, v in pairs(fetchdef) do
    def[k] = v
  end
  def["redirect"] = "manual"
  transfer.carry_limits(fetchdef, def)
  local left = false
  local hops = 0
  while true do
    local res, err = fetch(url, def)
    if err ~= nil or type(res) ~= "table" then
      return res, err
    end
    local status = res.status
    local function unfollowed(why)
      transfer.cancel_body(res)
      return nil, transfer.redirect_refused(ctx, status, why)
    end

    if res.redirected == true or (type(res.url) == "string" and res.url ~= ""
        and origin_of(res.url) ~= origin_of(url)) then
      return unfollowed("the transport followed a redirect itself")
    end

    local filed = transfer.transfer_of(ctx, def) == nil and carries_file(ctx)
      and FILE_REDIRECT[status] == true
    local location = media.header_value(res.headers, "location")
    if location == "" or not REDIRECT_STATUS[status] or REDIRECT_MAX <= hops then
      if not filed then
        return res, nil
      end
      return unfollowed(location == "" and "it names no location" or "it is past the redirect limit")
    end
    local nexturl = resolve(url, location)
    if nexturl == nil or transfer.parse_url(nexturl) == nil then
      if not filed then
        return res, nil
      end
      return unfollowed("its location is not a URL")
    end

    -- As a browser does: a 303, or a 301 or 302 to a POST, becomes a GET.
    local method = ascii.upper(tostring(def["method"] or "GET"))
    local toget = (status == 303 and method ~= "GET" and method ~= "HEAD")
      or (status ~= 303 and method == "POST" and status ~= 307 and status ~= 308)
    local cross = origin_of(nexturl) ~= origin_of(url)
    -- A credential crosses origins only between two of the API's own.
    local leaves = cross and not (api_origin(ctx, url) and api_origin(ctx, nexturl))
    local body = not toget and def["body"] or nil

    if toget and status ~= 303 and carries_file(ctx) then
      return unfollowed("it would send the request again without its file")
    end

    -- A file transfer, or a body that carries a file, decides each hop for itself.
    local mark = transfer.transfer_of(ctx, def)
      or (body ~= nil and carries_file(ctx) and { direction = "write" } or nil)
    if mark ~= nil then
      if cross then
        transfer.register_capability(ctx, nexturl)
      end
      local resent, spent = nil, false
      if body ~= nil then
        resent, spent = transfer.resend_body(def)
      end
      local why = transfer.hop_refusal(ctx, mark, def, url, nexturl)
        or (spent and "its body, a stream, cannot be sent again" or nil)
      if why ~= nil then
        return unfollowed(why)
      end
      body = resent
    elseif body ~= nil and (cross or transfer.is_stream_body(body)) then
      return res, nil
    end

    local headers = {}
    for k, v in pairs(def["headers"] or {}) do
      local lk = ascii.lower(tostring(k))
      if not (toget and string.find(lk, "^content%-")) and not (leaves and is_credential(ctx, k, v)) then
        headers[k] = v
      end
    end
    local nextdef = {}
    for k, v in pairs(def) do
      nextdef[k] = v
    end
    nextdef["headers"] = headers
    nextdef["method"] = toget and "GET" or method
    nextdef["body"] = body
    transfer.carry_limits(def, nextdef)

    local refused = getonly_refusal(nexturl, nextdef["method"])
    if refused then
      return nil, refused
    end

    -- As in default_http_fetch: a hop is signed afresh while the chain stays
    -- on the API's origins, and a bare request never is.
    left = left or leaves
    local signer = not is_bare(def) and type(ctx) == "table" and type(ctx.client) == "table"
      and ctx.client._signer or nil
    if not left and type(signer) == "function" then
      local signed, serr = signer(ctx, nexturl, nextdef)
      if serr ~= nil then
        transfer.cancel_body(res)
        return nil, serr
      end
      nextdef = signed
      transfer.carry_limits(def, nextdef)
    end

    transfer.cancel_body(res)
    url = nexturl
    def = nextdef
    hops = hops + 1
  end
end


---@param ctx ProjectNameContext
---@param fullurl string
---@param fetchdef table
---@return table?
---@return ProjectNameError?
local function fetcher_util(ctx, fullurl, fetchdef)
  local checked, changed = originmod.bare_checked(ctx, fullurl, fetchdef)
  if checked == nil then
    return nil, changed
  end
  fetchdef = checked

  if ctx.client.mode ~= "live" then
    return nil, ctx:make_error("fetch_mode_block",
      'Request blocked by mode: "' .. ctx.client.mode ..
      '" (URL was: "' .. fullurl .. '")')
  end

  if optionmod.feature_option(ctx, "test", "active") == true then
    return nil, ctx:make_error("fetch_test_block",
      'Request blocked as test feature is active' ..
      ' (URL was: "' .. fullurl .. '")')
  end

  local sys_fetch = option(ctx, OPTION["system.fetch"])

  if sys_fetch ~= nil and type(sys_fetch) ~= "function" then
    return nil, ctx:make_error("fetch_invalid",
      OPTION["system.fetch"].path .. " is not a valid function")
  end

  local base = function(url, def)
    if sys_fetch ~= nil then
      return sys_fetch(url, def)
    end
    return default_http_fetch(ctx, url, def)
  end
  -- A transfer, or a request carrying a file, is held to the hop rule
  -- whatever fetch sends it.
  local is_governed = governed(ctx, fetchdef)
  local send = function(def)
    if is_governed and (def["redirect"] == nil or def["redirect"] == "follow") then
      return follow_redirects(ctx, base, fullurl, def)
    end
    return base(fullurl, def)
  end
  if transfer.transfer_of(ctx, fetchdef) ~= nil then
    return transfer.timed_transfer(ctx, fetchdef, send)
  end
  return send(fetchdef)
end


-- The whole value, and the token after a scheme word.
---@param ctx ProjectNameContext
---@param value string
local function stated(ctx, value)
  local add = type(ctx.utility) == "table" and ctx.utility.clean_add or nil
  if type(add) ~= "function" then
    return
  end
  add(ctx, value)
  local trimmed = string.match(value, "^[ \t\r\n\f\v]*(.-)[ \t\r\n\f\v]*$")
  local token = string.match(trimmed, "^[A-Za-z][A-Za-z0-9_.+-]*[ \t\r\n\f\v]+([^ \t\r\n\f\v]+)$")
  if token ~= nil then
    add(ctx, token)
  end
end


-- The one way to send a request to another origin: bare, with the headers
-- given and nothing of the client's. A credential among them is the link's
-- own, sent as stated and masked from then on.
---@param ctx ProjectNameContext
---@param fullurl string
---@param spec table?
---@return table?
---@return ProjectNameError?
local function bare_request(ctx, fullurl, spec)
  spec = spec or {}
  local headers = {}
  for name, value in pairs(spec["headers"] or {}) do
    value = ascii.text(value)
    headers[ascii.lower(ascii.text(name))] = value
    if is_credential(ctx, ascii.text(name), value) then
      stated(ctx, value)
    end
  end
  local method = spec["method"]
  local fetchdef = {
    method = (method == nil or method == "") and "GET" or ascii.upper(ascii.text(method)),
    headers = headers,
    credentials = "omit",
  }
  for _, key in ipairs({ "body", "signal", "transfer" }) do
    if spec[key] ~= nil then
      fetchdef[key] = spec[key]
    end
  end
  local record = originmod.mark_bare(fullurl, fetchdef)["bare"]
  local calls = type(ctx.out["bare"]) == "table" and ctx.out["bare"] or {}
  ctx.out["bare"] = calls
  calls[#calls + 1] = record
  local ok, res, err = pcall(ctx.utility.fetcher, ctx, fullurl, fetchdef)
  for i = #calls, 1, -1 do
    if calls[i] == record then
      table.remove(calls, i)
      break
    end
  end
  if not ok then
    error(res, 0)
  end
  return res, err
end


return {
  bare_request = bare_request,
  fetcher = fetcher_util,
}

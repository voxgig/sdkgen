-- ProjectName SDK utility: fetcher

local vs = require("utility.struct.struct")
local tls = require("utility.tls")
local transfer = require("utility.transfer")
local media = require("utility.media")
local optionmod = require("utility.option")
local ascii = require("utility.ascii")
local originmod = require("utility.origin")
local response_body = require("utility.response_body")
local plainmod = require("utility.plain")

local option = optionmod.option
local OPTION = optionmod.OPTION
local origin_of = originmod.origin_of
local api_origin = originmod.api_origin
local is_bare = originmod.is_bare
local link_of = originmod.link_of
local trust_holds = originmod.trust_holds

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

-- What `data` holds from `pos`, then what `more` answers until it answers
-- nil, decoded: `most` bytes of it at the most.
local function inflate(data, pos, more, most)
  local size = #data
  local bitbuf, bitcnt = 0, 0
  local out, n = {}, 0

  local function refill()
    repeat
      data, pos = more(), 1
      if data == nil then error("inflate: the data ends early", 0) end
      size = #data
    until 0 < size
  end

  local function bits(need)
    while bitcnt < need do
      if pos > size then refill() end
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
    while n < most do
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
      local len = bits(16)
      if len ~= (~bits(16) & 0xffff) then
        error("inflate: a stored block length is corrupt", 0)
      end
      for _ = 1, math.min(len, most - n) do
        if pos > size then refill() end
        n = n + 1
        out[n] = string.byte(data, pos)
        pos = pos + 1
      end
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
  until last == 1 or most <= n

  local parts = {}
  n = math.min(n, most)
  for i = 1, n, 4096 do
    parts[#parts + 1] = string.char(table.unpack(out, i, math.min(i + 4095, n)))
  end
  return table.concat(parts)
end

-- A gzip or deflate body decoded, `most` bytes of it at the most; deflate is
-- zlib-wrapped, or raw as some servers send it. `more` answers its next chunk.
local function decode_body(more, encoding, most)
  local data, pos = "", 1
  local function holds(count)
    while #data - pos + 1 < count do
      local chunk = more()
      if chunk == nil then
        return false
      end
      data, pos = string.sub(data, pos) .. chunk, 1
    end
    return true
  end
  local function byte()
    if not holds(1) then error("the data ends early", 0) end
    pos = pos + 1
    return string.byte(data, pos - 1)
  end

  if not holds(1) then
    return ""
  end
  if encoding ~= "deflate" then
    holds(4)
    local a, b, method, flags = string.byte(data, 1, 4)
    if a ~= 0x1f or b ~= 0x8b or method ~= 8 then
      error("not gzip data", 0)
    end
    for _ = 1, 10 do byte() end
    if flags & 4 ~= 0 then
      local low = byte()
      for _ = 1, low | (byte() << 8) do byte() end
    end
    for _, named in ipairs({ 8, 16 }) do
      while flags & named ~= 0 and byte() ~= 0 do end
    end
    if flags & 2 ~= 0 then
      byte()
      byte()
    end
  elseif holds(2) then
    local cmf, flg = string.byte(data, 1, 2)
    if cmf & 0x0f == 8 and ((cmf << 8) | flg) % 31 == 0 then
      pos = 3
    end
  end
  return inflate(data, pos, more, most)
end

-- The coding a body is sent in, where it is one decoded here.
local function coding_of(headers)
  local encoding = string.match(ascii.lower(tostring(headers["content-encoding"] or "")), "^%s*(.-)%s*$")
  return (encoding == "gzip" or encoding == "x-gzip" or encoding == "deflate") and encoding or nil
end

local function not_valid(encoding, why)
  return "response body is not valid " .. encoding .. " data: " .. tostring(why)
end

-- Reads a body as its headers frame it: answers the next chunk, and nil at
-- the end, once `at_end` has heard how much of a stated length is missing.
-- `some` answers up to so many bytes, "" at the connection's end, and `line`
-- the next line.
local function body_chunks(headers, some, line, at_end)
  -- The feature's rule: a length not all digits, or too long to fit, is
  -- undeclared, and the body is read to the connection's end.
  local left = media.header_integer(headers, "content-length")
  local chunked = string.find(ascii.lower(headers["transfer-encoding"] or ""), "chunked") ~= nil
  local inchunk, done = 0, false
  return function()
    if done then
      return nil
    end
    if chunked then
      if inchunk == 0 then
        inchunk = tonumber(string.match(line(), "^%s*(%x+)") or "", 16)
        if inchunk == nil then
          error("Malformed chunk head", 0)
        end
        if inchunk == 0 then
          done = true
          at_end(0)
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
      done = true
      at_end(left or 0)
    end
    return got ~= "" and got or nil
  end
end

-- Moves one piece of a body, as ltn12's own step does, but for one whose
-- source failed: luasocket's sink would end that as it ends a whole body, and
-- the far end keep the part it has.
local function body_step(source, sink)
  local chunk, err = source()
  if chunk == nil and err ~= nil then
    return nil, err
  end
  local taken, why = sink(chunk)
  if chunk ~= nil and taken then
    return 1
  end
  return nil, why
end

local ABORTED = "request aborted"

local function is_aborted(signal)
  return type(signal) == "function" and signal() == true
end

-- The step of a request's body. A server can answer and close before it has
-- read all of it, as where it refuses a file, so the answer is read even then.
-- `early.why` keeps what the connection said, which stands where none comes.
local function sending(early, signal)
  return function(source, sink)
    if is_aborted(signal) then
      return nil, ABORTED
    end
    return body_step(source, function(chunk)
      local taken, why = sink(chunk)
      if taken or why == "timeout" then
        return taken, why
      end
      early.why = why or "closed"
      return nil
    end)
  end
end

-- The start of a body, decoded as it arrives, `most` bytes of it at the most,
-- under the timeout its socket has.
local BLOCK = 2048

local function body_start(sock, headers, most)
  local function heard(data, err, partial)
    if data == nil and err ~= "closed" then
      error(err, 0)
    end
    return data or partial or ""
  end
  local failed
  local chunks = body_chunks(headers, function(max)
    return heard(sock:receive(math.min(max, BLOCK)))
  end, function()
    return heard(sock:receive("*l"))
  end, function(missing)
    if 0 < missing then
      error("closed", 0)
    end
  end)
  local function more()
    local ok, chunk = pcall(chunks)
    if not ok then
      failed = chunk
      error(chunk, 0)
    end
    return chunk
  end

  local encoding = coding_of(headers)
  if encoding ~= nil and 0 < most then
    local ok, text = pcall(decode_body, more, encoding, most)
    return ok and text or error(failed or not_valid(encoding, text), 0)
  end
  local parts, count = {}, 0
  while count < most do
    local chunk = more()
    if chunk == nil then
      break
    end
    parts[#parts + 1] = chunk
    count = count + #chunk
  end
  return string.sub(table.concat(parts), 1, most)
end

-- http.request tells nothing of an answer before its body is read, so each
-- line its socket reads is kept in `head`, until `head.read`.
local function heard_create(create, head)
  return function()
    local sock, err = create()
    if sock == nil then
      return nil, err
    end
    head.sock = sock
    local over = transfer.over(sock)
    over.receive = function(_, ...)
      local data, rerr, partial = sock:receive(...)
      if not head.read then
        head[#head + 1] = data
      end
      return data, rerr, partial
    end
    return over
  end
end

-- The status and headers of the last answer in those lines, a header that is
-- repeated or folded joined as luasocket joins it.
local function answer_head(lines)
  local status, headers, name = nil, {}, nil
  for _, line in ipairs(lines) do
    local code = string.match(line, "^HTTP/%d*%.%d* (%d%d%d)")
    local key, value = string.match(line, "^(.-):%s*(.*)")
    if code ~= nil then
      status, headers, name = tonumber(code), {}, nil
    elseif name ~= nil and string.find(line, "^%s") then
      headers[name] = headers[name] .. line
    elseif key ~= nil then
      name = ascii.lower(key)
      headers[name] = headers[name] ~= nil and headers[name] .. ", " .. value or value
    end
  end
  return status, headers
end

-- A file transfer's answer, read as it is taken: the response's `stream` is an
-- ltn12 source, and `cancel` closes the connection. http.request reads a whole
-- body before it returns, and adds headers of its own, so this drives
-- luasocket's connection methods as http.request does. `plain` takes a content
-- coding off.
local IDLE = 60

-- luasocket raises what it says as the one item of a table.
local function raised(err)
  return tostring(type(err) == "table" and err[1] or err)
end

local function stream_once(http, fullurl, method, headers, body_str, body_source, create, idle_limit,
    signal, plain)
  local idle_after = idle_limit or IDLE
  local url = require("socket.url")
  local parsed = url.parse(fullurl, { path = "/", scheme = "http" })
  local port = tonumber(parsed.port) or (parsed.scheme == "https" and 443 or 80)
  local ok, h = pcall(http.open, parsed.host, port, create or require("socket").tcp)
  if not ok then
    return nil, raised(h)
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
  local early = {}
  local sent, code, rheaders = pcall(function()
    h:sendrequestline(method, uri)
    h:sendheaders(send)
    if source ~= nil then
      h:sendbody(send, source, sending(early, signal))
    end
    local c = h:receivestatusline()
    while c == 100 do
      h:receiveheaders()
      c = h:receivestatusline()
    end
    if c == nil then
      error("the answer has no status line", 0)
    end
    return c, h:receiveheaders()
  end)
  if not sent then
    pcall(h.close, h)
    return nil, early.why or raised(code)
  end

  local sock = h.c
  sock:settimeout(0.1)
  local done = method == "HEAD" or code == 204 or code == 304
  local function close()
    done = true
    pcall(h.close, h)
  end

  -- A stalled read looks at the call's signal as it waits.
  local function waited(idle)
    if is_aborted(signal) then
      error(ABORTED, 0)
    end
    if idle_after <= idle then
      error("timeout", 0)
    end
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
      idle = idle + 0.1
      waited(idle)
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
      waited(idle)
    end
  end

  local next_chunk = body_chunks(rheaders, some, line, close)
  local stream = function()
    if done then
      return nil
    end
    local ok2, chunk = pcall(next_chunk)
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
  -- A file is handed on as it comes, and what a refusal says is no file: no more
  -- of it is decoded than is read.
  local encoding = (plain or 400 <= code) and coding_of(resp_headers) or nil
  if encoding ~= nil then
    resp_headers["content-encoding"] = nil
    local coded, failed = stream, nil
    stream = function()
      if done then
        return nil
      end
      local ok2, text = pcall(decode_body, function()
        local chunk, why = coded()
        failed = chunk == nil and why or nil
        return failed ~= nil and error(failed, 0) or chunk
      end, encoding, response_body.ERROR_BODY_MAX)
      close()
      if not ok2 then
        return nil, failed or not_valid(encoding, text)
      end
      return text ~= "" and text or nil
    end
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


-- `most` gives the most bytes to read of an answer that is text.
local function send_once(fullurl, fetchdef, trust, most)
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
  for name, val in pairs(headers) do
    if type(val) ~= "string" then
      headers[name] = val ~= false and plainmod.given(val) and plainmod.header_text(name, val) or nil
    end
  end

  if body_str ~= nil then
    headers["content-length"] = tostring(#body_str)
  elseif body_source ~= nil then
    -- luasocket sends a source of no stated length in chunks, and does not say so.
    if media.header_value(headers, "content-length") == ""
        and media.header_value(headers, "transfer-encoding") == "" then
      headers["transfer-encoding"] = "chunked"
    end
  elseif method == "POST" or method == "PUT" or method == "PATCH" then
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
  elseif type(fetchdef["deadline"]) == "number" then
    create = transfer.held_create(create or require("socket").tcp, fetchdef["deadline"])
  end
  -- A file sent to a link is answered as a stream too: little of its answer is read.
  local mark = type(fetchdef["transfer"]) == "table" and fetchdef["transfer"] or {}
  if (mark.direction == "read" or mark.via == "link") and type(http.open) == "function" then
    return stream_once(http, fullurl, method, headers, body_str, body_source, create,
      limits ~= nil and limits.idle > 0 and limits.idle / 1000 or nil, fetchdef["signal"],
      mark.direction ~= "read")
  end

  -- A bound in milliseconds, for a caller beneath the timeout feature;
  -- luasocket reads its timeout from the module, so it is restored after. So is
  -- its agent, which a bare request does not carry.
  local bound = fetchdef["timeout"]
  local was, agent = http.TIMEOUT, http.USERAGENT
  if type(bound) == "number" and bound > 0 then
    http.TIMEOUT = bound / 1000
  end
  if is_bare(fetchdef) then
    http.USERAGENT = nil
  end

  -- luasocket's own pump moves each body but an answer that is text, which is
  -- read to its bound. The request's goes out before a line is read.
  local head, start, cut, early = {}, nil, false, {}
  local send = sending(early, fetchdef["signal"])
  local function step(source, sink)
    if #head == 0 then
      return send(source, sink)
    end
    if not head.read then
      head.read = true
      local status, heads = answer_head(head)
      local bound = status ~= nil and most ~= nil and most(status, heads) or nil
      if bound ~= nil then
        local ok, text = pcall(body_start, head.sock, heads, bound)
        if not ok then
          return nil, text
        end
        start, cut = text, bound <= #text
        return nil
      end
    end
    return body_step(source, sink)
  end

  local parts = {}
  local res, code, response_headers = http.request({
    url = fullurl,
    method = method,
    headers = headers,
    source = body_source or (body_str and ltn12.source.string(body_str)) or nil,
    sink = ltn12.sink.table(parts),
    step = step,
    redirect = false,
    create = heard_create(create or require("socket").tcp, head),
  })
  http.TIMEOUT, http.USERAGENT = was, agent

  if not res then
    return nil, early.why or code
  end

  local body = start or table.concat(parts)
  local resp_headers = {}
  if type(response_headers) == "table" then
    for k, v in pairs(response_headers) do
      resp_headers[ascii.lower(k)] = v
    end
  end

  local encoding = coding_of(resp_headers)
  if start == nil and encoding ~= nil then
    local decoded_ok, decoded = pcall(decode_body, ltn12.source.string(body), encoding, math.huge)
    if not decoded_ok then
      return nil, not_valid(encoding, decoded)
    end
    body = decoded
  end

  local json_body, unreadable = nil, false
  if not cut then
    json_body, unreadable = media.read_json(body)
  end

  local status_text = "OK"
  if code >= 400 then
    status_text = "Error"
  end

  return {
    status = code,
    statusText = status_text,
    headers = resp_headers,
    json = media.text_json(not cut and body or nil, json_body),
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


-- Whether a request's body is a file, its operation's or one written by a link.
local function sends_file(ctx, fetchdef)
  local moved = fetchdef["body"] ~= nil and transfer.transfer_of(ctx, fetchdef) or nil
  return carries_file(ctx) or (moved ~= nil and moved.direction == "write")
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
-- around whatever fetch is used. `first` is where its chain began.
local function default_http_fetch(ctx, fullurl, fetchdef, first)
  local trust, untrusted = tls.trust(option(ctx, OPTION["tls.fingerprint"]),
    option(ctx, OPTION["tls.ca"]))
  if untrusted ~= nil then
    return nil, ctx:make_error("fetch_tls", untrusted)
  end
  local body, refusal = plainmod.sent_body(fetchdef["body"])
  if refusal ~= nil then
    return nil, ctx:make_error("request_body_encode", refusal)
  end
  if not rawequal(body, fetchdef["body"]) then
    fetchdef = plainmod.copied(fetchdef, { body = body }, false)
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
    local held = trust ~= nil and trust_holds(ctx, url, first, fetchdef) and trust or nil
    local res, err = send_once(url, fetchdef, held, type(ctx) == "table" and function(status, headers)
      return response_body.text_bound(ctx, status, headers)
    end or nil)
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
  local link = link_of(ctx, fetchdef)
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
    local leaves = cross and not (api_origin(ctx, url, link) and api_origin(ctx, nexturl, link))
    local body = not toget and def["body"] or nil

    if toget and status ~= 303 and sends_file(ctx, def) then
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

  -- Every attempt and every hop: a file can have grown since the last one.
  local base = function(url, def)
    local failure = transfer.check_empty(def)
    if failure ~= nil then
      return nil, failure
    end
    if sys_fetch ~= nil then
      return sys_fetch(url, def)
    end
    return default_http_fetch(ctx, url, def, fullurl)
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
  local add = type(ctx.utility) == "table" and ctx.utility.clean_add_call or nil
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


-- A list anew, without the records that `gone` names and with one added.
local function without(list, gone, added)
  local out = {}
  for _, one in ipairs(type(list) == "table" and list or {}) do
    if not gone(one) then
      out[#out + 1] = one
    end
  end
  out[#out + 1] = added
  return out
end


-- The one way to send a request to another origin: bare, with the headers
-- given and nothing of the client's. A credential among them is the link's
-- own, sent as stated and masked for this call.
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
  for _, key in ipairs({ "body", "signal", "transfer", "reopen" }) do
    if spec[key] ~= nil then
      fetchdef[key] = spec[key]
    end
  end
  local record = originmod.mark_bare(fullurl, fetchdef)["bare"]
  local out = ctx.out
  out["bare"] = without(out["bare"], function(one) return one == record end, record)
  -- What bare_of asks once this has returned: the last request to each URL.
  out["bared"] = without(out["bared"], function(one) return one.url == fullurl end, record)
  local ok, res, err = pcall(ctx.utility.fetcher, ctx, fullurl, fetchdef)
  out["bare"] = without(out["bare"], function(one) return one == record end)
  if not ok then
    error(res, 0)
  end
  return res, err
end


return {
  bare_request = bare_request,
  fetcher = fetcher_util,
}

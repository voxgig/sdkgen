-- ProjectName SDK: the far ends of a file that goes by a link, in a process of their own
--
-- Lua serves nothing while it waits, so a case hands its far ends over as data: what the API
-- answers, which hands the links out, and the storage that they lead to, another origin by
-- its port. Each line of JSON at the control port is answered by one.

local json = require("dkjson")
local socket = require("socket")
local ascii = require("utility.ascii")

local LinkFar = { SIZE = 70000, HUGE = 64 << 20, ETAG = '"v1"' }
LinkFar.__index = LinkFar

-- Of a body that is not the file's, what is shown beside its length.
local SHOWN = 100000

-- No step of an upload is a multiple of its length, so bytes that stand in another's place
-- show.
local BLOCK = {}
for i = 0, 65520 do BLOCK[i + 1] = string.char((i * 7 + (i >> 8)) & 255) end
BLOCK = table.concat(BLOCK)


-- A reader of the same bytes each time, a piece at a time.
function LinkFar.pieces(size)
  return function()
    if size == 0 then return nil end
    local piece = string.sub(BLOCK, 1, size)
    size = size - #piece
    return piece
  end
end


function LinkFar.file(size)
  size = size or LinkFar.SIZE
  return string.sub(string.rep(BLOCK, 1 + size // #BLOCK), 1, size)
end


-- Counts the bytes of a body as they come, and those before the first that is not the file's:
-- a digest of a large file takes this language its time.
function LinkFar.count(seen, piece)
  for from = 1, #piece, #BLOCK do
    local part, at = string.sub(piece, from, from + #BLOCK - 1), seen.size % #BLOCK
    if seen.same == seen.size and part == string.sub(BLOCK .. BLOCK, at + 1, at + #part) then
      seen.same = seen.same + #part
    end
    seen.size = seen.size + #part
  end
end


-- `held` has the connections that wait for their client to let them go, and `left` how many
-- it has. `due` is when to give the caller's signal.
function LinkFar.new(class)
  return setmetatable({ listens = {}, held = {}, left = 0, plan = {}, came = { asked = {}, took = {} },
    sessions = {}, links = 0, appends = 0 }, class or LinkFar)
end


function LinkFar:serve()
  local ports = {}
  for _, name in ipairs({ "api", "far", "control" }) do
    self.listens[name] = assert(socket.bind("127.0.0.1", 0))
    ports[name] = ascii.text(select(2, self.listens[name]:getsockname()))
  end
  io.write(json.encode(ports), "\n")
  io.flush()
  self.listens.control:settimeout(30)
  local control = self.listens.control:accept()
  while control ~= nil and self:step(control) do end
end


-- Waits for what comes next. A question comes last, since its answer counts the requests
-- made before it. Ends with the connection that asks them.
function LinkFar:step(control)
  local all = { self.listens.api, self.listens.far, control }
  for _, sock in ipairs(self.held) do all[#all + 1] = sock end
  local ready = socket.select(all, nil, self.due and math.max(0, self.due - socket.gettime()))
  if self.due ~= nil and self.due <= socket.gettime() then self:signal() end
  for _, name in ipairs({ "api", "far" }) do
    if ready[self.listens[name]] then self:take(name) end
  end
  for at = #self.held, 1, -1 do
    if ready[self.held[at]] and select(2, self.held[at]:receive(1)) == "closed" then
      table.remove(self.held, at):close()
      self.left = self.left + 1
    end
  end
  if not ready[control] then return true end
  local line = control:receive("*l")
  if line == nil then return false end
  local plan = json.decode(line, 1, json.null)
  control:send(json.encode(next(plan) == nil and self:seen() or self:planned(plan)) .. "\n")
  return true
end


-- What has come since it was told what to do, which an empty plan asks for.
function LinkFar:seen()
  return { asked = self.came.asked, took = self.came.took, left = self.left, sessions = self.sessions }
end


-- A plan replaces the last one, and forgets what has come so far.
function LinkFar:planned(plan)
  for _, sock in ipairs(self.held) do sock:close() end
  self.held, self.left, self.appends, self.links, self.due = {}, 0, 0, plan.before, nil
  self.came = { asked = {}, took = {} }
  if plan.afresh then self.sessions = {} end
  self.plan = plan
  return {}
end


function LinkFar:signal()
  assert(io.open(self.plan.signal, "wb")):close()
  self.due = nil
end


-- Keeps the connection open, and says nothing more on it.
function LinkFar:hold()
  self.sock:settimeout(0)
  self.held[#self.held + 1] = self.sock
end


function LinkFar:take(name)
  local sock = self.listens[name]:accept()
  sock:settimeout(10)
  local method, url = string.match(sock:receive("*l") or "", "^(%S+) (%S+)")
  if method == nil then return sock:close() end
  local names, headers = {}, {}
  for line in function() return sock:receive("*l") end do
    if line == "" then break end
    local key, value = string.match(line, "^([^:]+):%s*(.-)%s*$")
    key = ascii.lower(key)
    names[#names + 1], headers[key] = key, value
  end
  local far = name == "far" or string.sub(url, 1, 7) == "/files/"
  self.sock = sock
  self.req = { method = method, url = url, names = names, headers = headers, whole = false }
  self.usual = far and (self.plan.session ~= nil and self.session or self.store) or self.hand
  local came = self.came[far and "took" or "asked"]
  came[#came + 1] = self.req
  local own = self.plan[far and "holds" or "hands"] or {}
  if headers["content-length"] ~= nil and headers["transfer-encoding"] ~= nil then
    self:reply(400)
  else
    self:act(own[ascii.text(#came)] or own["0"])
  end
  if self.held[#self.held] ~= sock then sock:close() end
end


-- What a case can say of a request, by the first word of a rule; `after` is another rule.
local ACTS = {
  usual = function(self) self:usual() end,
  say = function(self, status, headers, body, holds)
    self:reply(status, headers, body)
    if holds then self:hold() end
  end,
  -- Answers a request before its body has come.
  early = function(self, ...)
    self:body(function() return false end, 1)
    self:answer(...)
  end,
  file = function(self) self:store() end,
  huge = function(self, size)
    self:begin(200, { ["content-length"] = size or self.HUGE })
    for piece in self.pieces(size or self.HUGE) do self:send(piece) end
  end,
  -- Begins a file, and ends the connection there, or holds it; `wait` holds one that got
  -- no answer.
  cut = function(self) self:some() end,
  stall = function(self)
    self:some()
    self:hold()
  end,
  wait = function(self) self:hold() end,
  lose = function() end,
  -- The body is read, whole or its first byte, the caller's signal is given, at once or
  -- soon, or time goes by.
  read = function(self, after)
    self:read()
    self:act(after)
  end,
  bite = function(self, after)
    self:body(function() return false end, 1)
    self:act(after)
  end,
  signal = function(self, after)
    self:signal()
    self:act(after)
  end,
  soon = function(self, after)
    self.due = socket.gettime() + 0.1
    self:act(after)
  end,
  sleep = function(self, seconds, after)
    socket.sleep(seconds)
    self:act(after)
  end,
}


LinkFar.ACTS = ACTS

function LinkFar:act(rule)
  self.ACTS[rule ~= nil and rule[1] or "usual"](self, table.unpack(rule or {}, 2, 5))
end


function LinkFar:some()
  self:begin(200, { ["content-length"] = self.SIZE, etag = self.ETAG })
  self:send(self.file(1000))
end


function LinkFar:begin(status, headers, body)
  local head = { "HTTP/1.1 " .. status .. " X" }
  for name, value in pairs(headers) do head[#head + 1] = name .. ": " .. ascii.text(value) end
  self:send(table.concat(head, "\r\n") .. "\r\nconnection: close\r\n\r\n" .. (body or ""))
end


-- A client that has gone is no fault.
function LinkFar:send(bytes) self.sock:send(bytes) end


-- In one write, as a second can be lost where the connection closes on a body unread.
function LinkFar:answer(status, headers, body)
  local all = { ["content-length"] = #(body or "") }
  for name, value in pairs(headers or {}) do all[name] = value end
  self:begin(status, all, body)
end


function LinkFar:reply(...)
  self:read()
  self:answer(...)
end


-- Hands the request's body on in pieces of at most `most`, as far as it comes, or until
-- `sink` answers false.
function LinkFar:body(sink, most)
  local sock, headers = self.sock, self.req.headers
  local function of_body(left)
    while 0 < left do
      local piece, _, part = sock:receive(math.min(most or 65536, left))
      piece = piece or part
      if piece == "" or sink(piece) == false then return false end
      left = left - #piece
    end
    return true
  end
  if headers["transfer-encoding"] == nil then
    self.req.whole = of_body(math.tointeger(tonumber(headers["content-length"] or "0")))
    return
  end
  repeat
    local size = tonumber(sock:receive("*l") or "", 16)
    if size == nil or not of_body(size) then return end
    sock:receive("*l")
  until size == 0
  self.req.whole = true
end


function LinkFar:read()
  local req, shown, held = self.req, {}, 0
  if req.size ~= nil then return end
  req.size, req.same = 0, 0
  self:body(function(piece)
    self.count(req, piece)
    if held < SHOWN then shown[#shown + 1], held = piece, held + #piece end
  end)
  req.body = req.same < req.size and string.sub(table.concat(shown), 1, SHOWN) or nil
end


-- The API's usual answer: that of the operation that ends a write, or of the one that hands
-- a link out, signed by how many it has.
function LinkFar:hand()
  local ends, link = self.plan["end"], self.plan.link or { headers = {}, body = "{}" }
  if ends ~= nil and self.req.method .. " " .. string.match(self.req.url, "^[^?]*") == ends.to then
    return self:reply(200, ends.headers, ends.body)
  end
  self.links = self.links + 1
  local function signed(text) return (string.gsub(text, "{n}", self.links)) end
  local headers = {}
  for name, value in pairs(link.headers) do headers[name] = signed(value) end
  self:reply(200, headers, signed(link.body))
end


-- The storage's usual answer: the file, or a part of it, to a GET.
function LinkFar:store()
  local out = { etag = self.ETAG }
  if self.req.method ~= "GET" then return self:reply(200, out) end
  out["content-type"] = self.plan.media or "application/octet-stream"
  out["content-disposition"] = 'attachment; filename="take.bin"'
  local file, from, to = self.file(), string.match(self.req.headers.range or "", "^bytes=(%d+)%-(%d+)$")
  if from == nil then return self:reply(200, out, file) end
  out["content-range"] = "bytes " .. from .. "-" .. to .. "/" .. #file
  self:reply(206, out, string.sub(file, from + 1, to + 1))
end


-- The storage as the far end of an upload session at each URL. Of the nth append it keeps
-- the bytes that `keeps` says, and `breaks` can answer it instead.
function LinkFar:session()
  local req, headers, url = self.req, self.req.headers, self.req.url
  local one = self.sessions[url] or { size = 0, same = 0, done = false, gone = false, took = {} }
  self.sessions[url] = one
  if one.gone or req.method == "DELETE" then
    self:reply(one.gone and 404 or 204)
    one.gone = true
    return
  end
  local first, total = string.match(headers["content-range"] or "", "^bytes (%d+)%-%d+/(%d+)$")
  if first == nil and req.method ~= "PATCH" then return self:holding(one, 200) end
  first = math.tointeger(tonumber(first or headers["upload-offset"]))
  self.appends = self.appends + 1
  local nth = ascii.text(self.appends)
  if first ~= one.size then return self:reply(409) end
  local left, now = (self.plan.keeps or {})[nth] or math.maxinteger, { size = one.size, same = one.same }
  req.size = 0
  self:body(function(piece)
    local kept = string.sub(piece, 1, left)
    left, req.size = left - #kept, req.size + #piece
    self.count(now, kept)
  end)
  -- Of one whose client goes before its end nothing is kept.
  if not req.whole then return end
  local went = now.size - first
  one.size, one.same, one.took[#one.took + 1] = now.size, now.same, went
  one.done = total ~= nil and one.size == tonumber(total) or
    headers["upload-complete"] == "?1" and tonumber(headers["content-length"]) == went
  self.usual = function() self:holding(one, 202) end
  self:act((self.plan.breaks or {})[nth])
end


function LinkFar:holding(one, status)
  local dialect, typed = self.plan.session, { ["content-type"] = "application/json" }
  if one.done and (dialect == "google" or dialect == "graph") then
    self:reply(201, typed, '{"id":"far-1","name":"take.bin"}')
  elseif dialect == "graph" then
    self:reply(status, typed, '{"nextExpectedRanges":["' .. one.size .. '-"]}')
  elseif dialect == "google" then
    self:reply(308, { range = 0 < one.size and "bytes=0-" .. one.size - 1 or nil })
  else
    self:reply(204, { ["upload-offset"] = one.size, ["tus-resumable"] = "1.0.0", ["upload-length"] = self.plan.length,
      ["upload-complete"] = dialect == "ietf" and (one.done and "?1" or "?0") or nil })
  end
end


if (...) == "serve" then LinkFar.new():serve() end

return LinkFar

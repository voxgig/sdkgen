-- ProjectName SDK test feature

local vs = require("utility.struct.struct")
local BaseFeature = require("feature.base_feature")
local helpers = require("core.helpers")
local media = require("utility.media")
local xfer = require("utility.transfer")
local sha = require("utility.sha")
local ascii = require("utility.ascii")
local plainmod = require("utility.plain")

local TestFeature = {}
TestFeature.__index = TestFeature
setmetatable(TestFeature, { __index = BaseFeature })


-- A chunk reader, not text: the mock offers no text.
local function no_text_body()
  local chunk = "not-used"
  return function()
    local out = chunk
    chunk = nil
    return out
  end
end


function TestFeature.new()
  local self = setmetatable(BaseFeature.new(), TestFeature)
  self.version = "0.0.1"
  self.name = "test"
  self.active = true
  self.client = nil
  self.options = nil
  return self
end


-- The key a list's response transform
-- {"`$EACH`", "body", {["`$MERGE`"] = "`.<key>`"}} reads each item's record under.
local function item_envelope_key(restf)
  if type(restf) ~= "table" or #restf ~= 3 or restf[1] ~= "`$EACH`" or restf[2] ~= "body" then
    return nil
  end
  local child = restf[3]
  local merge = type(child) == "table" and child["`$MERGE`"] or nil
  if type(merge) ~= "string" then
    return nil
  end
  return string.match(merge, "^`%.([^.`$]+)`$")
end

local function action_of(point)
  return vs.getpath(point, { "select", "$action" })
end

-- The record the mock keeps: the request data without `$body`, which only the
-- wire carries, and `$action`. What the path names is the text it has there.
local function record(ctx)
  if type(ctx.reqdata) ~= "table" then return ctx.reqdata end
  local out = {}
  for k, v in pairs(ctx.reqdata) do
    if k ~= "$body" and k ~= "$action" then out[k] = v end
  end
  for _, param in ipairs(helpers.declared_args(ctx.point, "params")) do
    out[param.name] = plainmod.sent_form(out[param.name])
  end
  return out
end

-- Puts a call's record into the stored one, where a null clears its field. A
-- list takes the stored one's place, where struct's merge joins the two.
local function take_over(stored, given)
  local function clear(held, item)
    for name, val in pairs(item) do
      if plainmod.is_null(val) then
        held[name] = nil
      elseif type(val) == "table" and type(held[name]) == "table" then
        clear(held[name], val)
      end
    end
  end
  local function empty_lists(held, item)
    for name, val in pairs(item) do
      if vs.islist(val) and vs.islist(held[name]) then
        held[name] = setmetatable({}, { __jsontype = "array" })
      elseif vs.ismap(val) and vs.ismap(held[name]) then
        empty_lists(held[name], val)
      end
    end
  end
  empty_lists(stored, given)
  vs.merge({ stored, plainmod.answered(given) })
  clear(stored, given)
  return stored
end

-- The entity's declared identity field (`entity.id.field`), where it names
-- one other than the `id` every record already carries.
local function declared_id_field(config, entity_name)
  local field = vs.getpath(config, { "entity", entity_name, "id", "field" })
  if type(field) == "string" and field ~= "" and field ~= "id" then
    return field
  end
  return nil
end


local SLOT_CHUNK = 65536

local function truthy(v)
  return v == true
end

-- What a point moves: bytes out of a slot, bytes into one, or a multipart body
-- whose binary fields each fill a slot. An unnamed raw write is a slot's only
-- beside an unnamed read among the entity's load points; else it is the
-- operation's own body, and its bytes are not kept.
local function slot_kind(point, opname, loads)
  local writes = opname == "create" or opname == "update" or opname == "patch"
  local res = vs.getprop(point, "response")
  local body = vs.getprop(point, "body")
  if opname == "load" and vs.getprop(res, "kind") == "raw" and truthy(vs.getprop(res, "binary")) then
    return "read"
  end
  if writes and vs.getprop(body, "kind") == "raw" and truthy(vs.getprop(body, "binary")) then
    local function named(p) return vs.getprop(vs.getprop(p, "select"), "$action") ~= nil end
    if named(point) then
      return "write"
    end
    for _, load in ipairs(type(loads) == "table" and loads or {}) do
      if not named(load) and slot_kind(load, "load") == "read" then
        return "write"
      end
    end
    return nil
  end
  if writes and vs.getprop(body, "kind") == "multipart" then
    for _, field in ipairs(vs.getprop(body, "fields") or {}) do
      if truthy(vs.getprop(field, "binary")) then
        return "parts"
      end
    end
  end
  return nil
end

local function path_params(point)
  local out = {}
  for _, part in ipairs(vs.getprop(point, "parts") or {}) do
    local name = type(part) == "string" and string.match(part, "^{([^{}/]+)}$") or nil
    if name ~= nil then
      out[#out + 1] = name
    end
  end
  return out
end

-- The parameter the entity's own route ends in, else the one query parameter
-- it requires. A route that ends in a literal gives its last parameter, where
-- no operation has a better answer.
local function route_id_field(config, entity_name)
  local function route(point)
    local parts = vs.getprop(point, "parts") or {}
    return #parts, string.sub(tostring(parts[#parts] or ""), 1, 1) == "{"
  end
  local fallback = nil
  for _, opname in ipairs({ "load", "remove", "update", "patch" }) do
    local points = vs.getpath(config, { "entity", entity_name, "op", opname, "points" }) or {}
    local canonical = {}
    for _, pt in ipairs(points) do
      if vs.getpath(pt, { "select", "$action" }) == nil then
        canonical[#canonical + 1] = pt
      end
    end
    local best, depth, terminal = nil, 0, false
    for _, pt in ipairs(#canonical > 0 and canonical or points) do
      local ptdepth, ptterm = route(pt)
      if best == nil or (ptterm and not terminal) or (ptterm == terminal and ptdepth < depth) then
        best, depth, terminal = pt, ptdepth, ptterm
      end
    end
    local names = path_params(best)
    if terminal and #names > 0 then
      return names[#names]
    end
    local reqd = {}
    for _, arg in ipairs(vs.getpath(best, { "args", "query" }) or {}) do
      if truthy(vs.getprop(arg, "reqd")) then
        reqd[#reqd + 1] = vs.getprop(arg, "name")
      end
    end
    if #reqd == 1 then
      return reqd[1]
    end
    fallback = fallback or names[#names]
  end
  return fallback or "id"
end

-- The keys besides `id` a record is found by: declared field, then route
-- parameter.
local function own_id_fields(config, entity_name)
  local out = {}
  local declared, own = declared_id_field(config, entity_name), route_id_field(config, entity_name)
  if declared ~= nil then
    out[#out + 1] = declared
  end
  if own ~= "id" and own ~= declared then
    out[#out + 1] = own
  end
  return out
end

local function seed_bytes(value)
  if type(value) == "table" then
    local out = {}
    for i, b in ipairs(value) do
      out[i] = string.char(b)
    end
    return table.concat(out)
  end
  return type(value) == "string" and value or ""
end

-- The whole request body as bytes: the server reads what was sent.
local function body_bytes(body)
  if type(body) == "function" then
    local out = {}
    while true do
      local chunk = body()
      if chunk == nil then
        return table.concat(out)
      end
      out[#out + 1] = chunk
    end
  end
  if type(body) == "table" then
    return require("dkjson").encode(body)
  end
  return body == nil and "" or ascii.text(body)
end

local function find_plain(text, pattern, at)
  return string.find(text, pattern, at, true)
end

-- The parts of a multipart body: name, the declared content type, the bytes.
local function multipart_parts(bytes, ctype)
  local boundary = string.match(ctype or "", '[Bb][Oo][Uu][Nn][Dd][Aa][Rr][Yy]="([^"]+)"')
    or string.match(ctype or "", "[Bb][Oo][Uu][Nn][Dd][Aa][Rr][Yy]=([^;%s]+)")
  if boundary == nil then
    return nil
  end
  local delim = "--" .. boundary
  local parts = {}
  local at = find_plain(bytes, delim, 1)
  while at ~= nil do
    local start = at + #delim
    if string.sub(bytes, start, start + 1) == "--" then
      return parts
    end
    local nxt = find_plain(bytes, "\r\n" .. delim, start)
    if nxt == nil then
      return nil
    end
    local part = string.sub(bytes, start + 2, nxt - 1)
    local split = find_plain(part, "\r\n\r\n", 1)
    if split == nil then
      return nil
    end
    local head = "\r\n" .. string.sub(part, 1, split - 1)
    local disposition = string.match(head, "\r\n[Cc][Oo][Nn][Tt][Ee][Nn][Tt]%-[Dd][Ii][Ss][Pp][Oo][Ss][Ii][Tt][Ii][Oo][Nn]:([^\r\n]*)")
    local name = disposition and string.match(disposition, ';%s*[Nn][Aa][Mm][Ee]="([^"]*)"')
    if name ~= nil then
      local ptype = string.match(head, "\r\n[Cc][Oo][Nn][Tt][Ee][Nn][Tt]%-[Tt][Yy][Pp][Ee]:%s*([^\r\n]*)")
      parts[#parts + 1] = { name = name, type = ptype, data = string.sub(part, split + 4) }
    end
    at = nxt + 2
  end
  return nil
end

local function trim(v)
  return (string.gsub(tostring(v or ""), "^%s*(.-)%s*$", "%1"))
end

local function etag_list(header)
  local out = {}
  for item in string.gmatch(header, "[^,]+") do
    local t = trim(item)
    if t ~= "" then
      out[#out + 1] = t
    end
  end
  return out
end

-- The 412 or 304 a request's conditions call for (RFC 9110 13.2.2), if any.
local function precondition(stored, headers, read)
  local if_match = trim(media.header_value(headers, "if-match"))
  if if_match ~= "" then
    if stored == nil then
      return 412
    end
    if if_match ~= "*" then
      local hit = false
      for _, t in ipairs(etag_list(if_match)) do
        hit = hit or t == stored.etag
      end
      if not hit then
        return 412
      end
    end
  end
  local if_none = trim(media.header_value(headers, "if-none-match"))
  if if_none ~= "" and stored ~= nil then
    local mine = string.gsub(stored.etag, "^W/", "")
    local hit = if_none == "*"
    for _, t in ipairs(etag_list(if_none)) do
      hit = hit or string.gsub(t, "^W/", "") == mine
    end
    if hit then
      return read and 304 or 412
    end
  end
  return nil
end

-- One range of `bytes=a-b`, `bytes=a-` or `bytes=-n`. Anything else is
-- ignored, as a server may: the whole answers. "none" is unsatisfiable.
local function range_of(header, size)
  local a, b = string.match(ascii.lower(header or ""), "^%s*bytes%s*=%s*(%d*)%s*%-%s*(%d*)%s*$")
  if a == nil or (a == "" and b == "") then
    return nil
  end
  if a == "" then
    b = tonumber(b)
    if b == 0 or size == 0 then
      return "none"
    end
    return { start = math.max(size - b, 0), finish = size - 1 }
  end
  a = tonumber(a)
  if size <= a then
    return "none"
  end
  local finish = b == "" and size - 1 or tonumber(b)
  if finish < a then
    return nil
  end
  return { start = a, finish = math.min(finish, size - 1) }
end

-- An answer of bytes: a reader in chunks, as the default transport gives one.
local function bytes_answer(status, text, headers, data)
  local at = 1
  return {
    status = status,
    statusText = text,
    headers = headers,
    json = function() return nil end,
    stream = data ~= nil and function()
      if #data < at then
        return nil
      end
      local chunk = string.sub(data, at, at + SLOT_CHUNK - 1)
      at = at + SLOT_CHUNK
      return chunk
    end or nil,
  }, nil
end

local function tagged(stored)
  if stored.etag == nil then
    local sum = sha.sha256(stored.data)
    stored.digest = stored.digest or ("sha-256=:" .. sha.base64(sum) .. ":")
    stored.etag = '"' .. (string.gsub(string.sub(sum, 1, 16), ".",
      function(c) return string.format("%02x", string.byte(c)) end)) .. '"'
  end
  return stored
end

local function describe_slot(stored)
  return { size = #stored.data, type = stored.type, etag = stored.etag }
end

-- An upload's `Repr-Digest` in SHA-256 or SHA-512, where it sends one, must
-- match what arrived.
local function digest_holds(header, data)
  local lower = ascii.lower(header or "")
  for _, alg in ipairs({ "sha-256", "sha-512" }) do
    local at = string.find(lower, alg, 1, true)
    if at ~= nil then
      local value = string.match(string.sub(header, at + #alg), "^%s*=%s*:([^:]*):")
      if value ~= nil then
        local h = sha.new_hash(alg)
        h.update(data)
        return value == sha.base64(h.raw())
      end
    end
  end
  return true
end

local function slot_key(entity, id, slot)
  return tostring(entity) .. "\0" .. tostring(id) .. "\0" .. tostring(slot or "")
end

function TestFeature:init(ctx, options)
  self.client = ctx.client
  self.options = options
  local own = type(options) == "table" and options or {}

  local entity = own.entity
  if type(entity) ~= "table" then
    entity = {}
  end

  self.bytes = {}
  self:_seed_slots(own.binary)
  if type(options) == "table" and type(options.entity) ~= "table" then
    options.entity = entity
  end

  self.client.mode = "test"

  -- Ensure entity ids are correct.
  vs.walk(entity, function(key, val, parent, path)
    if #path == 2 and type(val) == "table" and key ~= nil then
      val["id"] = key
      local declared = declared_id_field(ctx.config, path[1])
      for _, id_field in ipairs(own_id_fields(ctx.config, path[1])) do
        -- A seed that says what its route's parameter holds keeps it.
        if id_field == declared or val[id_field] == nil then
          val[id_field] = key
        end
      end
    end
    return val
  end)

  local test_self = self

  local function test_fetcher(fctx, _fullurl, _fetchdef)
    -- Shape the mock payload the way the real API would, so the op's
    -- response transform recovers the entity from it. A point carrying
    -- transform.res of `body.item` describes an API that answers
    -- { item = {...} }; handing back the bare entity means the transform
    -- unwraps a property that is not there and the caller gets nil.
    -- The mock has to agree with the model, or it only ever simulates
    -- APIs whose responses happen to be unwrapped. Mirrors the ts/py mocks.
    local function envelope(data)
      local point = fctx.point
      if data == nil or type(point) ~= "table" then
        return data
      end
      local transform = point.transform
      if type(transform) ~= "table" then
        return data
      end
      local restf = transform.res
      local key = item_envelope_key(restf)
      if key ~= nil and type(data) == "table" then
        local out = setmetatable({}, getmetatable(data))
        for i, item in ipairs(data) do
          out[i] = { [key] = item }
        end
        return out
      end
      if type(restf) ~= "string" then
        return data
      end
      local path = string.match(restf, "^`body%.(.+)`$")
      if path == nil then
        return data
      end
      -- Multi-segment on purpose: GraphQL ops unwrap body.data.<field> (and
      -- body.data.<field>.<entity> for mutations), not just one level.
      local segs = {}
      for seg in string.gmatch(path, "[^.]+") do
        table.insert(segs, seg)
      end
      local out = data
      for i = #segs, 1, -1 do
        out = { [segs[i]] = out }
      end
      return out
    end

    local function respond(status, data, extra)
      local payload = envelope(data)
      local out = {
        status = status,
        statusText = "OK",
        json = function() return payload end,
        body = no_text_body(),
      }
      if type(extra) == "table" then
        for k, v in pairs(extra) do
          out[k] = v
        end
      end
      return out, nil
    end

    local op = fctx.op
    -- A record created for an entity nothing seeded is kept for the next call.
    local entmap = vs.getprop(entity, op.entity)
    if type(entmap) ~= "table" then
      entmap = {}
      entity[op.entity] = entmap
    end

    local kind = slot_kind(fctx.point, op.name, vs.getpath(fctx.config, { "entity", op.entity, "op", "load", "points" }))
    if kind == "read" or kind == "write" then
      return test_self:_slot_answer(fctx, op, entmap, _fetchdef, kind, respond)
    end

    if op.name == "load" then
      local found = test_self:matching(fctx, op, entmap, fctx.reqmatch)
      local ent = vs.getelem(found, 0)
      if ent == nil then
        return respond(404, nil, { statusText = "Not found" })
      end
      vs.delprop(ent, "$KEY")
      local out = vs.clone(ent)
      return respond(200, out, nil)

    elseif op.name == "list" then
      local found = test_self:matching(fctx, op, entmap, fctx.reqmatch)
      if found == nil then
        return respond(404, nil, { statusText = "Not found" })
      end
      if type(found) == "table" then
        for _, item in ipairs(found) do
          vs.delprop(item, "$KEY")
        end
      end
      local out = vs.clone(found)
      return respond(200, out, nil)

    elseif op.name == "update" or op.name == "patch" then
      local found = test_self:matching(fctx, op, entmap, record(fctx))
      local ent = vs.getelem(found, 0)
      if ent == nil then
        -- update miss: 404, never another record
        return respond(404, nil, { statusText = "Not found" })
      end
      if type(ent) == "table" and type(fctx.reqdata) == "table" then
        take_over(ent, record(fctx))
      end
      vs.delprop(ent, "$KEY")
      local out = vs.clone(ent)
      if kind == "parts" then
        return test_self:_parts_answer(fctx, op.entity, ent.id, _fetchdef, function() return respond(200, out, nil) end)
      end
      return respond(200, out, nil)

    elseif op.name == "remove" then
      local found = test_self:matching(fctx, op, entmap, fctx.reqmatch)
      local ent = vs.getelem(found, 0)
      -- Remove only the first matched entity. If nothing matches,
      -- succeed as a no-op rather than erroring. An action has an endpoint
      -- of its own, which leaves the record.
      if type(ent) == "table" and action_of(fctx.point) == nil then
        local id = vs.getprop(ent, "id")
        vs.delprop(entmap, id)
      end
      return respond(200, nil, nil)

    elseif op.name == "create" then
      test_self:build_args(fctx, op, fctx.reqdata)
      local id = plainmod.sent_form(helpers.param_value(fctx, fctx.point, "id"))
      if id == nil then
        id = string.format("%04x%04x%04x%04x",
          math.random(0, 0xFFFF), math.random(0, 0xFFFF),
          math.random(0, 0xFFFF), math.random(0, 0xFFFF))
      end

      local ent = record(fctx)
      if type(ent) == "table" then
        local stored = action_of(fctx.point) ~= nil and entmap[ascii.text(id)] or nil
        ent = type(stored) == "table" and take_over(stored, ent) or vs.clone(plainmod.answered(ent))
        ent["id"] = id
        for _, id_field in ipairs(own_id_fields(fctx.config, op.entity)) do
          if ent[id_field] == nil then
            ent[id_field] = id
          end
        end
        entmap[ascii.text(id)] = ent
        vs.delprop(ent, "$KEY")
        local out = vs.clone(ent)
        if kind == "parts" then
          return test_self:_parts_answer(fctx, op.entity, id, _fetchdef, function() return respond(200, out, nil) end)
        end
        return respond(200, out, nil)
      end
      return respond(200, ent, nil)
    end

    return respond(404, nil, { statusText = "Unknown operation" })
  end

  -- Optional network behaviour simulation over the mock transport. Enable
  -- per test via `SDK.test({ net = { latency = ..., fail = { times = ... } } })`.
  -- When `net` is absent the mock behaves exactly as before (no wrapping),
  -- so existing generated tests are unaffected.
  local net = own.net
  if type(net) ~= "table" then
    ctx.utility.fetcher = test_fetcher
  else
    ctx.utility.fetcher = self:make_netsim(net, test_fetcher)
  end
end


-- The byte store's slots, each described: never the bytes.
function TestFeature:slots()
  local out = {}
  for key, stored in pairs(self.bytes or {}) do
    local entity, id, slot = string.match(key, "^(.-)%z(.-)%z(.*)$")
    out[entity] = out[entity] or {}
    out[entity][id] = out[entity][id] or {}
    out[entity][id][slot] = describe_slot(tagged(stored))
  end
  return out
end


-- `binary = { <entity> = { <id> = { <slot> = content | { data, type, digest } } } }`,
-- where content is a string of bytes or a list of byte values. The entity's
-- unnamed slot is seeded as `$body`. A seed with no type is answered as the
-- type its operation declares. A seeded digest is answered as given, so a test
-- can serve one that does not match.
function TestFeature:_seed_slots(seeds)
  if type(seeds) ~= "table" then
    return
  end
  for entity, ids in pairs(seeds) do
    for id, slots in pairs(type(ids) == "table" and ids or {}) do
      for slot, seed in pairs(type(slots) == "table" and slots or {}) do
        local plain = type(seed) == "table" and seed.data ~= nil
        local typed = plain and type(seed.type) == "string"
        local stored = { data = seed_bytes(plain and seed.data or seed),
          type = typed and seed.type or "application/octet-stream", untyped = not typed }
        if plain and type(seed.digest) == "string" then
          stored.digest = seed.digest
        end
        self.bytes[slot_key(entity, id, slot == "$body" and "" or slot)] = stored
      end
    end
  end
end


-- The record a slot point names by its path parameters. A point with none
-- names the entity's one record: the first by key, where more are held.
function TestFeature:_slot_record(ctx, op, entmap)
  local names = path_params(ctx.point)
  local want = {}
  for _, name in ipairs(names) do
    want[name] = helpers.param_value(ctx, ctx.point, name)
    if want[name] == nil then
      return nil
    end
  end
  local keys = {}
  for k in pairs(entmap) do
    keys[#keys + 1] = tostring(k)
  end
  table.sort(keys, ascii.less)
  for _, key in ipairs(keys) do
    local ent = entmap[key]
    if type(ent) == "table" then
      local hit = true
      for _, name in ipairs(names) do
        local have = ent[name]
        local alias = op.alias ~= nil and vs.getprop(op.alias, name) or nil
        if have == nil and type(alias) == "string" then
          have = ent[alias]
        end
        if have == nil and #names == 1 then
          have = ent.id
        end
        hit = hit and have ~= nil and tostring(have) == tostring(want[name])
      end
      if hit then
        return ent
      end
    end
  end
  return nil
end


function TestFeature:_explain_slot(ctx, stored)
  local explain = ctx.ctrl ~= nil and ctx.ctrl.explain or nil
  if type(explain) == "table" then
    explain.test = explain.test or {}
    explain.test.slot = describe_slot(stored)
  end
end


function TestFeature:_slot_answer(ctx, op, entmap, fetchdef, way, respond)
  local ent = self:_slot_record(ctx, op, entmap)
  if ent == nil then
    return respond(404, nil, { statusText = "Not found" })
  end
  local slot = vs.getpath(ctx.point, "select.$action") or ""
  local key = slot_key(op.entity, ent.id, slot)
  local headers = type(fetchdef) == "table" and type(fetchdef.headers) == "table" and fetchdef.headers or {}
  local stored = self.bytes[key]
  if stored ~= nil then
    tagged(stored)
  end

  if way == "write" then
    local data = body_bytes(type(fetchdef) == "table" and fetchdef.body or nil)
    if precondition(stored, headers, false) ~= nil then
      return respond(412, nil, { statusText = "Precondition Failed" })
    end
    if not digest_holds(media.header_value(headers, "repr-digest"), data) then
      return respond(400, nil, { statusText = "Digest Mismatch" })
    end
    local ctype = trim(media.header_value(headers, "content-type"))
    stored = tagged({ data = data, type = ctype == "" and "application/octet-stream" or ctype })
    self.bytes[key] = stored
    self:_explain_slot(ctx, stored)
    return respond(200, vs.clone(ent), { headers = { etag = stored.etag } })
  end

  if stored == nil then
    return respond(404, nil, { statusText = "Not found" })
  end
  self:_explain_slot(ctx, stored)

  local size = #stored.data
  local declared = vs.getpath(ctx.point, "response.media")
  local ctype = stored.untyped and type(declared) == "string" and declared or stored.type
  local tags = { etag = stored.etag, ["accept-ranges"] = "bytes", ["repr-digest"] = stored.digest }
  local with = function(extra)
    local out = {}
    for k, v in pairs(tags) do out[k] = v end
    for k, v in pairs(extra) do out[k] = v end
    return out
  end

  local failed = precondition(stored, headers, true)
  if failed == 412 then
    return bytes_answer(412, "Precondition Failed", {})
  elseif failed ~= nil then
    return bytes_answer(304, "Not Modified", { etag = stored.etag })
  end

  local if_range = trim(media.header_value(headers, "if-range"))
  local range = nil
  if if_range == "" or if_range == stored.etag then
    range = range_of(media.header_value(headers, "range"), size)
  end
  if range == "none" then
    return bytes_answer(416, "Range Not Satisfiable", { ["content-range"] = "bytes */" .. size })
  end
  if type(range) == "table" then
    return bytes_answer(206, "Partial Content", with({ ["content-type"] = ctype,
      ["content-length"] = tostring(range.finish - range.start + 1),
      ["content-range"] = "bytes " .. range.start .. "-" .. range.finish .. "/" .. size }),
      string.sub(stored.data, range.start + 1, range.finish + 1))
  end
  return bytes_answer(200, "OK", with({ ["content-type"] = ctype,
    ["content-length"] = tostring(size) }), stored.data)
end


-- A multipart write fills a slot per binary field, named for the field.
function TestFeature:_parts_answer(ctx, entity, id, fetchdef, answer)
  local binary = {}
  for _, field in ipairs(vs.getpath(ctx.point, "body.fields") or {}) do
    if truthy(vs.getprop(field, "binary")) then
      binary[vs.getprop(field, "name")] = true
    end
  end
  local headers = type(fetchdef) == "table" and fetchdef.headers or nil
  local parts = multipart_parts(body_bytes(type(fetchdef) == "table" and fetchdef.body or nil),
    media.header_value(headers, "content-type"))
  if parts == nil then
    return { status = 400, statusText = "Bad Request", json = function() return nil end }, nil
  end
  for _, part in ipairs(parts) do
    if binary[part.name] then
      self.bytes[slot_key(entity, id, part.name)] = tagged({ data = part.data,
        type = (part.type ~= nil and part.type ~= "") and part.type or "application/octet-stream" })
    end
  end
  return answer()
end


-- Wrap a transport with simulated network conditions: latency (fixed or
-- {min,max}, sampled at the midpoint), a budget of first-N failures
-- (`failTimes` -> `failStatus`), first-N connection errors
-- (`errorTimes`), a hard `offline` outage, or faults inside a transfer's
-- body (`body`). Counter-driven, so simulations are deterministic across a
-- test.
function TestFeature:make_netsim(net, inner)
  local test_self = self
  test_self._netcalls = 0

  local function pick_latency()
    local l = net["latency"]
    if l == nil then
      return 0
    end
    if type(l) == "number" then
      if l < 0 then
        return 0
      end
      return l
    end
    local min = math.floor(tonumber(l["min"]) or 0)
    local max = l["max"] == nil and min or math.floor(tonumber(l["max"]) or 0)
    if max <= min then
      return min
    end
    return min + math.floor((max - min) / 2)
  end

  local function sleep(ms, fetchdef)
    return test_self:_wait(ms, net["sleep"], fetchdef)
  end

  local faults = xfer.body_faults(net["body"], function(ms) sleep(ms) end)

  return function(fctx, fullurl, fetchdef)
    test_self._netcalls = test_self._netcalls + 1
    local call = test_self._netcalls

    if net["offline"] == true then
      if sleep(pick_latency(), fetchdef) then
        return nil, test_self:_aborted(fctx)
      end
      return nil, fctx:make_error("netsim_offline",
        'Simulated network offline (URL was: "' .. fullurl .. '")')
    end

    if call <= math.floor(tonumber(net["errorTimes"]) or 0) then
      if sleep(pick_latency(), fetchdef) then
        return nil, test_self:_aborted(fctx)
      end
      return nil, fctx:make_error("netsim_conn",
        "Simulated connection error (call " .. call .. ")")
    end

    if call <= math.floor(tonumber(net["failTimes"]) or 0) then
      if sleep(pick_latency(), fetchdef) then
        return nil, test_self:_aborted(fctx)
      end
      local status = net["failStatus"] == nil and 503 or net["failStatus"]
      return {
        status = status,
        statusText = "Simulated Failure",
        body = no_text_body(),
        json = function() return nil end,
        headers = {},
      }, nil
    end

    if sleep(pick_latency(), fetchdef) then
      return nil, test_self:_aborted(fctx)
    end
    local res, err = inner(fctx, fullurl, fetchdef)
    if err ~= nil then
      return res, err
    end
    return faults(fctx, res, fetchdef), nil
  end
end


local function point_terminal(p)
  local parts = vs.getprop(p, "parts")
  if type(parts) ~= "table" or #parts == 0 then return false end
  local last = parts[#parts]
  return type(last) == "string" and last:sub(1, 1) == "{"
end

local function point_depth(p)
  local parts = vs.getprop(p, "parts")
  return type(parts) == "table" and #parts or 0
end

-- The entity's own endpoint: a terminal `{param}` marks a record route, and
-- among equals the shallower path wins (the same rule as make_point).
local function pick_point(points)
  if type(points) ~= "table" or #points == 0 then return nil end
  local plain = {}
  for _, one in ipairs(points) do
    if action_of(one) == nil then table.insert(plain, one) end
  end
  if #plain > 0 then points = plain end
  local point = points[1]
  for i = 2, #points do
    local cand = points[i]
    if point_terminal(cand) ~= point_terminal(point) then
      if point_terminal(cand) then point = cand end
    elseif point_depth(cand) < point_depth(point) then
      point = cand
    end
  end
  return point
end

local function held(src, key)
  if src == nil then return false end
  local v = vs.getprop(src, key)
  return v ~= nil and v ~= "__UNDEFINED__"
end

-- An id is compared as text: the call or the record may hold it as a number.
local function id_forms(val)
  val = plainmod.sent_form(val)
  local text = ascii.text(val)
  if string.find(text, "^[0-9]+$") then
    return { { ["`$LIKE`"] = "^" .. text .. "$" } }
  end
  return type(val) == "number" and { val, text } or { val }
end

-- The stored records a call means. The route it took may ask for more than the
-- one build_args reads, or take it from the entity. Most seeds name no parent,
-- so that rules out only a record that holds another value.
function TestFeature:matching(ctx, op, entmap, args)
  local found = vs.select(entmap, self:build_args(ctx, op, args))
  local point = ctx.point
  if point == nil or vs.getpath(point, "select.$action") ~= nil then
    return found
  end

  local idfrom = vs.getpath(ctx.config, "entity." .. op.entity .. ".id.from")
  for _, kind in ipairs({ "params", "query" }) do
    for _, arg in ipairs(vs.getpath(point, "args." .. kind) or {}) do
      local name = arg.name
      local want = nil
      if arg.reqd == true and name ~= "id" then
        if kind == "query" then
          want = vs.getprop(args, name)
        else
          want = helpers.param_value(ctx, point, name)
        end
      end
      if want ~= nil then
        local from = idfrom ~= nil and vs.getprop(idfrom, name) or nil
        local kept = {}
        for _, ent in ipairs(found) do
          local none, same = true, false
          for _, one in pairs({ flat = vs.getprop(ent, name), nested = from and vs.getpath(ent, from) }) do
            if type(one) ~= "table" then
              none = false
              same = same or ascii.text(one) == ascii.text(want)
            end
          end
          if none or same then
            table.insert(kept, ent)
          end
        end
        found = kept
      end
    end
  end
  return found
end

function TestFeature:build_args(ctx, op, args)
  local opname = op.name

  local points = vs.getpath(ctx.config, "entity." .. ctx.entity:get_name() .. ".op." .. opname .. ".points")
  local point = pick_point(points)

  -- Path AND query: a path-only read misses a query-addressed record
  -- (e.g. GET /result?trace_id=), which has no path param at all.
  local reqd = { id = true }
  for _, kind in ipairs({ "params", "query" }) do
    for _, arg in ipairs(vs.getpath(point, { "args", kind }) or {}) do
      if arg.reqd == true then reqd[arg.name] = true end
    end
  end

  local qand = {}
  local q = { ["`$AND`"] = qand }

  local ename = ctx.entity:get_name()
  local idfrom = vs.getpath(ctx.config, "entity." .. ename .. ".id.from")

  local names = {}
  if args ~= nil then
    for _, key in ipairs(vs.keysof(args) or {}) do table.insert(names, key) end
  end

  -- With no id in the call, the entity's held id (or composite parts) stands in.
  if not held(args, "id") then
    local parts = vs.getpath(ctx.config, "entity." .. ename .. ".id.parts")
    if not vs.islist(parts) then
      parts = (opname == "list") and {} or { "id" }
    end
    for _, part in ipairs(parts) do
      local pname = tostring(part)
      local seen = false
      for _, n in ipairs(names) do seen = seen or n == pname end
      if not seen and (held(ctx.match, pname) or held(ctx.data, pname)) then
        table.insert(names, pname)
      end
    end
  end

  for _, key in ipairs(names) do
    if reqd[key] then
      local v = helpers.param_value(ctx, ctx.point, key)
      local ka = nil
      if op.alias ~= nil then
        ka = vs.getprop(op.alias, key)
      end

      local kf = idfrom ~= nil and vs.getprop(idfrom, key) or nil

      local qor = {}
      for _, form in ipairs(id_forms(v)) do
        table.insert(qor, { [key] = form })
        if ka ~= nil and type(ka) == "string" then
          table.insert(qor, { [ka] = form })
        end

        -- An alternative, never a replacement: a seed keeping the parameter
        -- flat is still found.
        if type(kf) == "string" and kf ~= key then
          local segs = {}
          for seg in string.gmatch(kf, "[^.]+") do table.insert(segs, seg) end
          local nest = form
          for i = #segs, 1, -1 do nest = { [segs[i]] = nest } end
          table.insert(qor, nest)
        end
      end

      table.insert(qand, { ["`$OR`"] = qor })
    end
  end

  q["`$AND`"] = qand

  if ctx.ctrl.explain ~= nil then
    ctx.ctrl.explain["test"] = { query = q }
  end

  return q
end


return TestFeature

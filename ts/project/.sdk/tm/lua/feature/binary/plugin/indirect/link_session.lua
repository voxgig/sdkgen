-- ProjectName SDK binary feature: an upload session at a link
--
-- A session reached at the URL that an answer hands out, the token that takes
-- one up again, and the request that ends one.
-- Refusals are raised (`error(err, 0)`).

local ascii = require("utility.ascii")
local binary = require("utility.binary")
local media = require("utility.media")
local op_key = require("utility.op_key")
local optionmod = require("utility.option")
local response_body = require("utility.response_body")
local xfer = require("utility.transfer")
local helpers = require("core.helpers")
local session = require("feature.binary.binary_session")
local request_at = require("feature.binary.plugin.indirect.link_request")

local over = request_at.over

local M = {}

local OCTET_MEDIA = "application/octet-stream"
-- The most that is read of the JSON in a far end's answer.
local ANSWER_MAX = 65536
-- What a session that is no more answers a request to end it. A 499 is the
-- answer of one that has just been cancelled.
local ENDED = { [404] = true, [410] = true, [499] = true }


local function raise(err)
  error(err, 0)
end


local function invalid(ctx, why)
  return ctx:make_error("binary_resume_invalid", "The resume token does not fit this upload: " .. why .. ".")
end


-- How the upload session that an entity is ends, by the operation that its API
-- has for it.
local function ending(ctx, token)
  local name = type(token) == "table" and token.entity or ""
  local own = ((ctx.config.entity or {})[name] or {}).session or {}
  if own.dialect ~= session.PARTS then
    return "call its remove() to end it"
  end
  local abort = own.abort or {}
  if abort.op == nil then
    return "its API has no operation that gives it up"
  end
  return "call its " .. abort.op .. "(" ..
    (abort.action ~= nil and '{ ["$action"] = "' .. abort.action .. '" }' or "") .. ") to give it up"
end


-- A slot's own session token; `rather` is what to do with an entity's.
local function slot_token(ctx, given, rather)
  local token = over(type(given) == "table" and given or nil)
  if token["binary$"] ~= session.TOKEN then
    raise(invalid(ctx, "it is not an upload session's"))
  end
  if type(token.slot) ~= "string" then
    raise(invalid(ctx, "it is of an entity that is itself a session: " .. rather))
  end
  return token
end


local function token_url(ctx, token)
  local url = request_at.parsed(token.url)
  if url == nil or not string.find(url, "^https?://") then
    raise(invalid(ctx, "its URL is not one of http or https"))
  end
  if string.find(string.match(url, "^[^:]*://([^/?#]*)@") or "", "[^:]") then
    raise(invalid(ctx, "its URL holds a user name or a password"))
  end
  return url
end


-- A token the caller kept, checked against the call that would use it.
function M.resumed(ctx, given, call)
  local token = slot_token(ctx, given, "give it to that entity's resume()")
  local entity, spoken = call.entity, false
  if token.entity ~= entity:get_name() or token.slot ~= call.slot then
    raise(invalid(ctx, "it is for another entity or slot"))
  end
  for _, dialect in ipairs(call.dialects) do
    spoken = spoken or dialect == token.dialect
  end
  if not spoken then
    raise(invalid(ctx, 0 < #call.dialects and "it is for another kind of upload session"
      or "what it is given to is not written in an upload session"))
  end
  if not xfer.same_match(ctx, token.match, entity:match_get()) then
    raise(invalid(ctx, "it is for another record"))
  end
  local offset, size = session.whole(token.offset), session.whole(token.size)
  if offset == nil or size == nil or size < offset then
    raise(invalid(ctx, "it holds no whole offset within a whole size"))
  end
  if token.sha256 ~= nil
      and (type(token.sha256) ~= "string" or not string.find(token.sha256, session.DIGEST)) then
    raise(invalid(ctx, "it holds a digest that is no SHA-256"))
  end
  local url = token_url(ctx, token)
  if url ~= (entity._url or url) then
    raise(invalid(ctx, "it is of a session at another link"))
  end
  local ends = request_at.end_of(token.expires)
  if ends ~= nil and ends.at <= helpers.now_ms() then
    rawget(ctx.client, "_binary"):_drop_session(url)
    raise(ctx:make_error("binary_session_expired", "The upload session ended at " ..
      request_at.iso_time(ends.at) .. ": open a new one."))
  end
  return over(token, { url = url, offset = offset, size = size })
end


-- The link that a token stands for, with the headers that the model states:
-- what an answer stated is no part of a token.
function M.token_link(token, fact, from)
  return {
    url = token.url, from = from, fact = fact, used = false,
    headers = request_at.header_texts((fact.send or {}).headers),
    completes = type(token.completes) == "table" and over(token.completes) or nil,
  }
end


-- What an upload session's dialect puts on the wire at a URL, by its plugin.
-- It is asked for before any request, so that a file which it cannot take opens
-- no session. The source is nil where the call was given up on.
function M.session_dialect(feature, ctx, fact, source, size)
  local link = feature:_plugin({ entity = { _entctx = ctx } }, session.session_plugin(fact.session),
    "This upload session").link
  if source == nil then
    return link
  end
  local why = nil
  if type(source.open_at) ~= "function" then
    why = "put() sends bytes or a source built by client.binary to an upload session."
  elseif size == nil and link.sized then
    why = "put() needs the size of what it sends to this upload session: give a source that knows it, " ..
      "or the size option."
  elseif size == 0 and link.empty == false then
    why = "This upload session takes no empty file."
  end
  if why ~= nil then
    raise(ctx:make_error("binary_source_refused", why))
  end
  return link
end


-- One request at a session's URL, with a transfer record of its own: the call's
-- is the whole upload's, and `retry` reads here which request is an append.
local function request(ctx, link, asked, source, size)
  request_at.admit(ctx, link, asked.method)
  local append = source ~= nil
  local transfer = {
    slot = (ctx.transfer or {}).slot or "", direction = "write", via = "link", link = link.fact,
    leg = true, append = append, size = size, count = 0, attempt = 0,
  }
  local headers = over({ ["content-type"] = append and OCTET_MEDIA or nil }, link.headers)
  headers["content-length"] = nil
  local given = {
    method = asked.method, transfer = transfer, headers = over(headers, asked.headers),
    signal = ctx.ctrl.signal,
  }

  local plan = append and binary.plan({ source }, given.headers["content-type"]) or nil
  local ok, response = pcall(function()
    if plan ~= nil then
      binary.plan_body(setmetatable({ transfer = transfer }, { __index = ctx }), plan, given)
    end
    return request_at.answered(ctx, request_at.ask(ctx, link, given))
  end)
  if plan ~= nil then
    plan:release()
  end
  -- A source that failed as it was read says why; the transport names itself.
  if not ok then
    raise(plan ~= nil and plan.failure or response)
  end
  request_at.noted(ctx, link, response)
  return response
end


-- The JSON of an answer as data, or nil where it holds none, or more than is
-- read of one.
local function json_of(response)
  local ctype = media.header_value(response.headers, "content-type")
  if ctype ~= "" and not media.is_json_media(ctype) then
    return nil
  end
  if response.json_only and response.stream == nil then
    local ok, value = pcall(response.json_func)
    return ok and value or nil
  end
  return (media.read_json(response_body.bounded_text(response, ANSWER_MAX)))
end


-- The link that a token's session was handed out by, and the point that states
-- it. A session has no operation of its own to end it: one that hands it out
-- says whether it may be.
local function handed_by(ctx, token)
  local ops = ((ctx.config.entity or {})[token.entity or ""] or {}).op or {}
  local names, ways = {}, {}
  for name in pairs(ops) do
    names[#names + 1] = name
  end
  table.sort(names, ascii.less)
  for _, name in ipairs(names) do
    for _, point in ipairs(ops[name].points or {}) do
      for _, fact in ipairs(point.links or {}) do
        if fact.dir == "write" and fact.slot == token.slot and fact.session == token.dialect then
          ways[#ways + 1] = { op = name, action = (point.select or {})["$action"], fact = fact, point = point }
        end
      end
    end
  end
  if #ways == 0 then
    if token.entity ~= "link" or token.slot ~= "" or session.session_plugin(token.dialect) == nil then
      raise(invalid(ctx, "it is of no slot that this SDK writes in an upload session"))
    end
    request_at.direct_allowed(ctx)
    return { fact = { url = "", slot = "", dir = "write", session = token.dialect } }
  end

  local allowed = optionmod.option(ctx, optionmod.DERIVED.allowop)
  local called = setmetatable({ op = { entity = token.entity } }, { __index = ctx })
  for _, way in ipairs(ways) do
    for _, key in ipairs(op_key.op_keys(called, way)) do
      if optionmod.allows(allowed, key) then
        return way
      end
    end
  end
  local option, first = optionmod.OPTION["allow.op"], ways[1]
  raise(ctx:make_error("point_op_allow", 'Operation "' .. first.op ..
    (first.action ~= nil and ":" .. first.action or "") .. '" not allowed by SDK option ' .. option.path ..
    ' value: "' .. optionmod.listed(optionmod.option(ctx, option)) .. '"'))
end


-- Ends an upload session at its URL, by a request of no operation.
function M.abandon(root, given, ctrl)
  local feature = rawget(root.client, "_binary")
  request_at.hookless(root, ctrl, { slot = "", direction = "write", count = 0 }, function(ctx)
    if feature:_off("write") then
      raise(feature:_denied(ctx, "write"))
    end
    local token = slot_token(ctx, given, ending(ctx, given))
    local held = handed_by(ctx, token)
    ctx.point = held.point
    local link = M.token_link(over(token, { url = token_url(ctx, token) }), held.fact,
      request_at.parsed(optionmod.option(ctx, optionmod.OPTION.base)))
    local response = request(ctx, link, M.session_dialect(feature, ctx, held.fact).abandon())
    local status = response.status
    if not (200 <= status and status < 300) and not ENDED[status] then
      raise(request_at.failed(ctx, response, "The upload session could not be ended"))
    end
    xfer.cancel_body(response)
    feature:_drop_session(link.url)
  end)
end


-- A session reached at the URL that an answer hands out. The dialect's plugin
-- says what each request is and reads what it is answered. `last` is the answer
-- by which the upload is complete, and `answer` the JSON that it held.
local LinkWay = session.Way.extend()
M.LinkWay = LinkWay


-- `target` is the handle's call: a way's own `call` is the name of it that the
-- loop's messages give.
function LinkWay.new(feature, ctx, target, link, dialect, size, token)
  local ends = link.ends
  if token ~= nil then
    ends = request_at.end_of(token.expires)
  end
  return setmetatable({
    feature = feature, ctx = ctx, call = "put()", target = target, signals = dialect.signals,
    grain = dialect.grain, most = dialect.most, empty = dialect.empty,
    link = link, dialect = dialect, size = size,
    match = token ~= nil and token.match or target.entity:match_get(),
    -- Whether this call opened the session, and has not asked it a thing yet.
    opened = token == nil,
    ends = ends ~= nil and ends.at or nil,
  }, LinkWay)
end


function LinkWay:offset()
  local said = self:_ask("offset", self.dialect.offset(self.size))
  if said.err ~= nil then
    raise(said.err)
  end
  local told = said.told
  if told.offset == nil or told.unfit or told.unsized then
    raise(session.unfit(self.ctx))
  end
  if self.opened and 0 < told.offset then
    self:_begun(told.offset, told.size or self.size, told.complete)
  end
  self.opened = false
  self.size = self.size or told.size
  return { offset = told.offset, size = told.size, limit = told.limit, complete = told.complete }
end


function LinkWay:append(cursor, offset, length, final)
  local said = self:_ask("append", self.dialect.append(offset, length, self.size, final),
    cursor:slice(offset, length))
  -- An answer that does not say how far it got is as good as lost.
  if said.err == nil and said.told.unfit then
    return { err = session.unfit(self.ctx) }
  end
  return { offset = said.told.offset, complete = said.told.complete, err = said.err, after = said.after }
end


-- The slot's token from now on. It outlives the call, so its URL is masked
-- for as long as the client lives.
function LinkWay:keep(state, begun)
  local ctx, target, link = self.ctx, self.target, self.link
  if not self.registered then
    self.registered = true
    for _, form in ipairs(xfer.capability_forms(ctx, link.url)) do
      ctx.utility.clean_add(ctx, form)
    end
  end
  local completes = link.completes
  self.feature:_keep_session(target.entity, target.slot, {
    ["binary$"] = session.TOKEN, entity = target.entity:get_name(), slot = target.slot,
    dialect = link.fact.session, match = self.match, url = link.url,
    size = state.size, offset = state.offset, sha256 = state.sha256,
    expires = self.ends ~= nil and request_at.iso_time(self.ends) or nil,
    completes = completes ~= nil and next(completes) ~= nil and completes or nil,
  }, begun)
end


-- A session that the API hands out with bytes in it. Nothing shows whose they
-- are, so this file follows them only where the caller resumes it.
function LinkWay:_begun(offset, size, complete)
  if complete or (size ~= nil and size <= offset) then
    raise(session.conflict(self.ctx, "held a whole file before this call sent any of its own: ask the " ..
      "API for another session"))
  end
  -- No token goes without a size, and neither does the upload.
  if size ~= nil then
    self:keep({ size = size, offset = offset }, true)
    raise(session.conflict(self.ctx, "held " .. string.format("%d", offset) .. " bytes before this call " ..
      "sent any: give token() as the resume option to go on from there, or end it with " ..
      "client.binary.abort() and ask the API for another"))
  end
end


-- What an answer says of the session, with its refusal as `err`. A refusal of
-- the SDK's own ends the upload.
function LinkWay:_ask(phase, asked, source)
  local ctx, dialect = self.ctx, self.dialect
  local ok, response = pcall(request, ctx, self.link, asked, source, self.size)
  if not ok then
    if session.is_refusal(response) then
      raise(response)
    end
    return { told = {}, err = response }
  end

  local status, headers = response.status, session.header_map(response.headers)
  local taken = 200 <= status and status < 300
  for _, partial in ipairs(dialect.partial or {}) do
    taken = taken or status == partial
  end
  local record = taken and dialect.bodied and json_of(response) or nil
  local told = dialect.told({ phase = phase, status = status, headers = headers, record = record,
    size = self.size })
  if not taken then
    return { told = told, after = headers["retry-after"],
      err = request_at.failed(ctx, response, "The file could not be written in its upload session") }
  end
  local complete = told.complete
  if complete == nil then
    complete = told.offset ~= nil and told.offset == self.size
  end
  if complete then
    self.last = response
    self.answer = record
    if not dialect.bodied then
      self.answer = json_of(response)
    end
  end
  xfer.cancel_body(response)
  local ends = request_at.end_of(told.expires)
  self.ends = ends ~= nil and ends.at or self.ends
  return { told = told }
end


return M

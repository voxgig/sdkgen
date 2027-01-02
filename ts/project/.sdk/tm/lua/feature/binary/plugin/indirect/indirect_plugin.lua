-- ProjectName SDK binary feature: indirect plugin
--
-- Files that move by a link: a URL that an operation's answer states, or that
-- the caller holds.
-- Refusals are raised (`error(err, 0)`): the handle answers them as `nil, err`.

local ascii = require("utility.ascii")
local binary = require("utility.binary")
local media = require("utility.media")
local optionmod = require("utility.option")
local plainmod = require("utility.plain")
local sha = require("utility.sha")
local xfer = require("utility.transfer")
local vs = require("utility.struct.struct")
local helpers = require("core.helpers")
local Control = require("core.control")
local Response = require("core.response")
local Result = require("core.result")
local session = require("feature.binary.binary_session")
local request_at = require("feature.binary.plugin.indirect.link_request")
local link_session = require("feature.binary.plugin.indirect.link_session")

local over = session.over

-- This near its end, in milliseconds, a link that has been used, or that a
-- record held, is asked for again.
local MARGIN = 60000
-- Another link would be answered the same: too large, a wrong range, too often.
local STANDING = { [413] = true, [416] = true, [429] = true }
local GONE = { [401] = true, [403] = true, [410] = true }
-- The methods that move a file, by its direction.
local METHODS = { read = { "GET" }, write = { "PUT", "POST", "PATCH" } }
local FORM_FILE = "file"
local OCTET_MEDIA = "application/octet-stream"
local HEX = { [64] = "sha-256", [128] = "sha-512" }
local BASE64 = { [43] = "sha-256", [86] = "sha-512" }


local function raise(err)
  error(err, 0)
end


-- The first of some texts that holds anything.
local function first_text(...)
  for at = 1, select("#", ...) do
    local text = (select(at, ...))
    if type(text) == "string" and text ~= "" then
      return text
    end
  end
  return nil
end


-- Whether it is a URL, or a path from the root of its server: any other text is
-- relative to the path of the answer that it stands in.
local function is_rooted(url)
  local text = string.match(ascii.text(url), "^%s*(.*)$")
  text = string.match(text, "^[A-Za-z][A-Za-z0-9+.-]*:(.*)$") or text
  return string.find(text, "^[/\\]") ~= nil
end


-- The form that a link takes its file in: the fields it states, then the file.
-- Nil where the link states no field, and names none for the file.
local function form_of(stated, named)
  local file, fields = first_text(named) or FORM_FILE, {}
  for name, value in pairs(plainmod.given(stated) and plainmod.name_map(stated) or {}) do
    if name ~= file and plainmod.given(value) then
      fields[name] = value
    end
  end
  return (named ~= nil or next(fields) ~= nil) and { fields = fields, file = file } or nil
end


-- A SHA-256 or SHA-512 as hexadecimal, as base64 or as a digest field.
-- Anything else counts as none.
local function digest_of(stated)
  local text = type(stated) == "string" and string.match(stated, "^%s*(.-)%s*$") or ""
  local named, field = string.match(text, "^([Ss][Hh][Aa]%-%d%d%d)=:([A-Za-z0-9+/]+=?=?):$")
  if field == nil and HEX[#text] ~= nil and string.find(text, "^%x+$") then
    return { algorithm = HEX[#text], value = sha.base64((string.gsub(text, "%x%x", function(pair)
      return string.char(tonumber(pair, 16))
    end))) }
  end
  local bare = string.match(field or text, "^([A-Za-z0-9+/]+)=*$") or ""
  local algorithm = BASE64[#bare]
  if algorithm == nil or (field ~= nil and ascii.lower(named) ~= algorithm) then
    return nil
  end
  return { algorithm = algorithm, value = bare .. string.rep("=", (4 - #bare % 4) % 4) }
end


local function url_of(ctx, given, base)
  local url = request_at.parsed(given, base)
  if url == nil then
    raise(ctx:make_error("binary_link_refused", "The file transfer does not use its link: it is not a URL."))
  end
  return url
end


local function due(link)
  return link.ends ~= nil and link.ends.at - helpers.now_ms() < MARGIN
end


-- Whether a link the entity's record held can still be used: it states no end,
-- or a time that is not near. A lifetime counts from an answer long past, and an
-- end in a header went with that answer.
local function fresh(link, record)
  if link.ends ~= nil then
    return not link.ends.lasting and not due(link)
  end
  local expires = link.fact.expires
  return string.sub(expires or "", 1, #session.HEADER) ~= session.HEADER
    and not plainmod.given(session.value_at(expires, record))
end


-- What the operation that ends a write takes beside the arguments of the match.
local function end_args(link)
  return over({ ["$action"] = link.fact.complete.action }, link.completes)
end


local function shown(link)
  local fact, form = link.fact, link.form
  return {
    url = link.url,
    session = fact.session,
    method = fact.session == nil and link.method or nil,
    headers = over(link.headers),
    fields = form ~= nil and vs.clone(form.fields) or nil,
    file = form ~= nil and form.file or nil,
    expires = link.ends ~= nil and request_at.iso_time(link.ends.at) or nil,
    complete = fact.dir == "write" and fact.complete ~= nil and end_args(link) or nil,
  }
end


-- A server that honours the first request's key would answer it again, with
-- the link that has just been refused.
local function rekey(ctx)
  local spec, name, sent = ctx.spec, ascii.lower(session.key_header(ctx)), nil
  for held in pairs(spec.headers or {}) do
    sent = ascii.lower(tostring(held)) == name and held or sent
  end
  if sent == nil then
    return
  end
  spec.headers = over(spec.headers)
  helpers.drop_headers(spec.headers, { name })
  for _, feature in ipairs(ctx.client.features or {}) do
    if feature.name == "idempotency" then
      feature:PreRequest(ctx)
    end
  end
  if media.header_value(spec.headers, name) == "" then
    spec.headers[sent] = helpers.random_hex(12)
  end
end


-- The form that a link takes its file in, by the encoder that the SDK's own
-- multipart bodies have. Its fields go in the order of their names, since a table
-- does not keep that of the answer.
local function encode_form(ctx, form, source, mtype)
  local codec = ctx.utility.codec
  local encode = type(codec) == "table" and codec.multipart or nil
  if type(encode) ~= "function" then
    raise(ctx:make_error("body_codec_missing", "This SDK was generated without a multipart encoder."))
  end
  local names, fields = {}, {}
  for name in pairs(form.fields) do
    names[#names + 1] = name
  end
  table.sort(names, ascii.less)
  for at, name in ipairs(names) do
    fields[at] = { name = name }
  end
  fields[#fields + 1] = { name = form.file, binary = true, media = mtype }
  local at = setmetatable({ point = { body = { kind = "multipart", fields = fields } } }, { __index = ctx })
  local encoded, err = encode(at, form.fields, { [form.file] = source })
  if err ~= nil then
    raise(err)
  end
  return encoded
end


-- A file at a URL the caller holds, with a slot handle's methods. There is no
-- operation to ask for another link, so its first refusal fails.
local BinaryLink = {}
BinaryLink.__index = BinaryLink


function BinaryLink.new(root, url, opts)
  local ctx = root.utility.make_context({ opname = "direct" }, root)
  local self = setmetatable({ _entctx = ctx, _client = root.client,
    _opts = over(type(opts) == "table" and opts or nil) }, BinaryLink)
  self._url = url_of(ctx, url, self:_base())
  if self._opts.session ~= nil and session.session_plugin(self._opts.session) == nil then
    raise(ctx:make_error("binary_link_refused", "The session option of client.binary.link() names no " ..
      "upload session that this SDK knows."))
  end
  -- A number of seconds counts from here, not from each call.
  local ends = request_at.end_of(self._opts.expires)
  self._ends = ends ~= nil and ends.at or nil
  xfer.register_capability(ctx, self._url)
  return self
end


function BinaryLink:_run(method, direction, ...)
  local feature = rawget(self._client, "_binary")
  local ok, out, err = pcall(feature[method], feature, {
    entity = self, slot = "", op = "direct", select = {}, direction = direction, filed = {},
  }, ...)
  if not ok then
    return nil, out
  end
  return out, err
end


function BinaryLink:bytes(opts, ctrl)
  return self:_run("bytes", "read", opts, ctrl)
end


function BinaryLink:put(source, opts, ctrl)
  return self:_run("put", "write", source, opts, ctrl)
end


function BinaryLink:stream(opts, ctrl)
  return self:_run("stream", "read", opts, ctrl)
end


function BinaryLink:open(opts, ctrl)
  return self:stream(opts, ctrl)
end


function BinaryLink:pipe(sink, opts, ctrl)
  return self:_run("pipe", "read", sink, opts, ctrl)
end


function BinaryLink:save(path, opts, ctrl)
  return self:_run("save", "read", path, opts, ctrl)
end


function BinaryLink:saveInto(dir, opts, ctrl)
  return self:_run("saveInto", "read", dir, opts, ctrl)
end


function BinaryLink:info()
  return rawget(self._client, "_binary"):info(self, "")
end


function BinaryLink:token()
  return rawget(self._client, "_binary"):token(self, "")
end


function BinaryLink:get_name()
  return "link"
end


function BinaryLink:match_get()
  return {}
end


-- Never the URL, which is a secret.
function BinaryLink:to_record()
  return { ["binary$"] = "link" }
end


function BinaryLink.__tojson()
  return '{"binary$":"link"}'
end


function BinaryLink:_base()
  return request_at.parsed(optionmod.option(self._entctx, optionmod.OPTION.base))
end


function BinaryLink:_fact(dir)
  return { url = "", slot = "", dir = dir, media = first_text(self._opts.type), session = self._opts.session }
end


-- The link as a call uses it, one past the end its caller stated refused: an
-- upload that is taken up again goes by the end in its token. The method
-- given is that of a write.
function BinaryLink:_link(ctx, dir, resumes)
  local opts, ends = self._opts, self._ends
  if opts.session ~= nil and dir == "read" then
    raise(ctx:make_error("binary_link_refused", "The file transfer does not use its link: it opens an " ..
      "upload session, which is written and never read."))
  end
  if not resumes and ends ~= nil and ends <= helpers.now_ms() then
    raise(ctx:make_error("binary_link_expired", "The link to the file ended at " ..
      request_at.iso_time(ends) .. "."))
  end
  return {
    url = self._url,
    from = self:_base(),
    fact = self:_fact(dir),
    method = dir == "read" and "GET" or ascii.upper(first_text(opts.method) or "PUT"),
    headers = request_at.header_texts(opts.headers),
    digest = digest_of(opts.digest),
    ends = opts.session ~= nil and ends ~= nil and { at = ends } or nil,
    used = false,
  }
end


-- One call by a link: the operation that hands the link out, and within its
-- run the leg, the request at the link's URL, or the requests of the upload
-- session that it opens.
local LinkCall = {}
LinkCall.__index = LinkCall


function LinkCall.new(feature, call, transfer, peek)
  return setmetatable({
    feature = feature, call = call, transfer = transfer, peek = peek == true,
    -- Whether the link is one the entity's record held before the call.
    held = false,
    links = 0, legs = 0,
    -- What a write was given for an upload session: its options, and as `token`
    -- that of one that it takes up again.
    opts = {},
  }, LinkCall)
end


function LinkCall:run(opts, ctrl)
  self.opts = type(opts) == "table" and opts or {}
  if getmetatable(self.call.entity) == BinaryLink then
    self:_alone(ctrl)
  else
    self:_operate(ctrl)
  end
end


function LinkCall:write(source, opts, ctrl)
  local transfer = self.transfer
  self.opts = type(opts) == "table" and opts or {}
  local held = self:_source_of(source, type(ctrl) == "table" and ctrl.signal or nil)
  transfer.source = held
  transfer.total = held ~= nil and held:size() or nil
  local ok, err = pcall(function()
    self:_sessions()
    self:run(opts, ctrl)
  end)
  -- A stream that no request came to read is let go all the same. This call and its
  -- transfer hold each other until a collection, and the file goes from them now.
  if held ~= nil and type(held.release) == "function" then
    pcall(held.release, held)
  end
  transfer.source = nil
  if not ok then
    raise(err)
  end
end


function LinkCall:_root()
  return self.call.entity._entctx.client:get_root_ctx()
end


-- What a write was handed, checked before a link to it is asked for. Nil
-- where the call is given up on as its stream is read: its run then says so.
function LinkCall:_source_of(given, signal)
  local root = self:_root()
  if self.opts.digest ~= nil then
    raise(root:make_error("binary_link_refused", "The digest option sends a header, and a file sent to a " ..
      "link goes with none but those that the link states."))
  end
  local held = given
  if not binary.is_source(given) and media.chunk_reader(given) ~= nil then
    local read, err = binary.stream_bytes(setmetatable({ ctrl = { signal = signal } }, { __index = root }), given)
    if Control.cancelled(signal) then
      return nil
    end
    if err ~= nil then
      raise(err)
    end
    held = read
  end
  local source = binary.as_source(held)
  if source == nil then
    raise(root:make_error("binary_source_refused", "put() takes bytes, a stream or a source built by " ..
      "client.binary."))
  end
  if source:spent() then
    raise(root:make_error("binary_source_spent", "A stream source is read once, and this one has been: " ..
      "build a new one to send it again."))
  end
  return source
end


-- What the upload sessions that this call may open ask of it, checked before
-- any request: a file that none of its links takes is refused at once.
function LinkCall:_sessions()
  local call = self.call
  local function stated()
    local facts = {}
    for _, point in ipairs(self:_points()) do
      for _, fact in ipairs(self:_facts(point)) do
        facts[#facts + 1] = fact
      end
    end
    return facts
  end
  if self.opts.resume ~= nil then
    local dialects = {}
    for _, fact in ipairs(stated()) do
      dialects[#dialects + 1] = fact.session
    end
    self.token = link_session.resumed(self:_root(), self.opts.resume,
      { entity = call.entity, slot = call.slot, dialects = dialects })
  end
  local refusal = nil
  for _, fact in ipairs(stated()) do
    if fact.session == nil then
      return
    end
    local ok, err = pcall(self._dialect, self, fact)
    if ok then
      return
    end
    if type(err) ~= "table" or err.is_sdk_error ~= true then
      raise(err)
    end
    refusal = refusal or err
  end
  if refusal ~= nil then
    raise(refusal)
  end
end


function LinkCall:_points()
  local call = self.call
  if getmetatable(call.entity) == BinaryLink then
    return { { links = { call.entity:_fact("write") } } }
  end
  local points = {}
  for _, point in ipairs(self:_of_entity(call.op)) do
    if (point.select or {})["$action"] == call.select["$action"] then
      points[#points + 1] = point
    end
  end
  return points
end


function LinkCall:_of_entity(op)
  local entity = (self:_root().config.entity or {})[self.call.entity:get_name()] or {}
  return ((entity.op or {})[op or ""] or {}).points or {}
end


function LinkCall:_dialect(fact)
  return link_session.session_dialect(self.feature, self:_root(), fact, self.transfer.source, self:_size())
end


function LinkCall:_size()
  local source = self.transfer.source
  return session.whole(self.opts.size) or session.whole(source ~= nil and source:size() or nil)
    or session.whole((self.token or {}).size)
end


-- The run of the link's own operation, which the leg is a part of.
function LinkCall:_operate(ctrl)
  local call, transfer, args = self.call, self.transfer, self.opts.args
  if args ~= nil and (type(args) ~= "table" or (next(args) ~= nil and vs.islist(args))) then
    raise(self:_root():make_error("request_args_invalid", "The args option is a map: the fields that the " ..
      "operation which answers the link takes."))
  end
  transfer.via, transfer.filed = "link", call.filed
  transfer.held = self.token ~= nil or not self:_asks()
  transfer.linking = function(point) return 0 < #self:_facts(point) end
  transfer.before = function(ctx) self:_before(ctx) end
  transfer.answered = function(ctx) self:_answered(ctx) end
  transfer.again = function(ctx, headers) return self:_fetch(ctx, self:_asking(headers)) end
  local passed = over(type(ctrl) == "table" and ctrl or nil, { transfer = transfer })
  local heard = passed[Control.HEARD] or {}
  passed[Control.HEARD] = heard
  local _, err = call.entity[call.op](call.entity, over(args, call.select), passed)
  if err ~= nil then
    raise(err)
  end
  if self:_writes() and not self.peek and heard.err == nil and self:_complete(ctrl) then
    self:_ended()
  end
end


-- A session that has done all it was opened for leaves no token.
function LinkCall:_ended()
  local link = self.link
  if link ~= nil and link.fact.session ~= nil then
    self.feature:_drop_session(link.url)
  end
end


-- The operation that tells the API its bytes have arrived, as any other call
-- of it: false where that fails without an error. The entity takes the answer
-- only where that is its own record.
function LinkCall:_complete(ctrl)
  local link = self.link
  if link == nil or link.fact.complete == nil then
    return true
  end
  local entity, root, heard = self.call.entity, self:_root(), {}
  local told = session.copy_of(entity)
  local passed = session.inner_ctrl(root, ctrl)
  passed[Control.HEARD] = heard
  local _, err = told[link.fact.complete.op](told, end_args(link), passed)
  if err ~= nil then
    raise(err)
  end
  if heard.err ~= nil then
    return false
  end
  local field = (((root.config.entity or {})[entity:get_name()] or {}).id or {}).field
  local function id_in(record) return plainmod.wire_text(session.value_at(field, record)) end
  local id = first_text(id_in(entity._data), id_in(entity._match))
  if id ~= nil and id == id_in(told._data) then
    entity._data, entity._match = told._data, told._match
  end
  return true
end


-- A link the caller gave: no operation, so no hooks, and held by the
-- client's allow options as direct() is.
function LinkCall:_alone(ctrl)
  local transfer, link, root = self.transfer, self.call.entity, self:_root()
  request_at.direct_allowed(root)
  transfer.owner = link
  transfer.again = function(ctx, headers) return self:_fetch(ctx, self:_asking(headers)) end
  request_at.hookless(root, ctrl, transfer, function(ctx)
    if transfer.ifMatch ~= nil or transfer.ifNoneMatch ~= nil then
      raise(ctx:make_error("binary_link_refused", "ifMatch and ifNoneMatch go with the request for a link, " ..
        "and none is asked for here."))
    end
    self:_take(link:_link(ctx, self.call.direction, self.token ~= nil))
    self:_move(ctx)
    self:_ended()
  end)
end


function LinkCall:_writes()
  return self.call.direction == "write"
end


function LinkCall:_plain()
  return self.call.select["$action"] == nil
end


function LinkCall:_parts()
  return self.call.parts == true
end


-- Whether asking again changes nothing at the API: an action hands out
-- links, and a plain load reads. A part's operation is asked for each part.
function LinkCall:_asks()
  return self:_parts() or not self:_plain() or self.call.op == "load"
end


-- Another link and its leg stay within the attempts a transfer has.
function LinkCall:_renewable()
  local attempts = xfer.numeric_option(self.feature.options.attempts, session.ATTEMPTS, 1)
  return self:_asks() and self.links < attempts and self.legs < attempts
end


-- The URL of the operation's own request, which a link in its answer may be
-- relative to.
function LinkCall:_asked_at(ctx)
  local result = ctx.result
  ctx.result = Result.new({})
  local url, err = ctx.utility.make_url(ctx)
  ctx.result = result
  if err ~= nil then
    raise(ctx:make_error("binary_link_refused", "The file transfer does not use its link: it is relative to " ..
      "the URL of an answer, and the entity does not hold what that URL is made of."))
  end
  return url
end


-- Before the operation's request: the entity's record may hold the link, and
-- a token does. Then nothing is asked, and the answer the steps after it read
-- is empty.
function LinkCall:_before(ctx)
  if (self.token == nil and (self:_parts() or not self:_plain())) or ctx.out.request ~= nil then
    return
  end
  local ok, err = pcall(self._use_held, self, ctx)
  if not ok then
    if type(err) ~= "table" or err.is_sdk_error ~= true then
      raise(err)
    end
    ctx.out.request = err
  end
end


function LinkCall:_use_held(ctx)
  local transfer, record = self.transfer, ctx.entity._data
  local asks = self.token == nil and self:_asks()
  if transfer.ifMatch ~= nil or transfer.ifNoneMatch ~= nil then
    if asks then
      return
    end
    raise(ctx:make_error("binary_link_refused", "ifMatch and ifNoneMatch go with the request for a link, " ..
      "and this link is one the entity holds already."))
  end
  local link = self:_kept_link(ctx, record, ctx.spec.base)
  -- Which answer a record came from is not known: a list's has another URL.
  if asks and (link == nil or link.relative or not fresh(link, record)) then
    return
  end
  if link == nil then
    raise(self:_missing(ctx))
  end
  self:_take(link.relative and self:_kept_link(ctx, record, self:_asked_at(ctx)) or link)
  self.held = true
  ctx.result = Result.new({})
  ctx.response = Response.new({ status = 200 })
  ctx.out.request = ctx.response
end


-- The link that the call's token stands for, or that the entity's record holds.
function LinkCall:_kept_link(ctx, record, from)
  if self.token == nil then
    return self:_read(ctx, record, nil, from)
  end
  return link_session.token_link(self.token, self:_facts(ctx.point)[1], request_at.parsed(from))
end


function LinkCall:_answered(ctx)
  local kept = false
  local ok, err = pcall(function()
    if not self.held then
      self:_take(self:_given(ctx))
    end
    if self.peek then
      self.transfer.stated = shown(self.link)
      return
    end
    self:_move(ctx)
    -- The answer to a plain load is the entity's record, and that to a part's
    -- operation the part's.
    kept = not self.held and (self:_parts() or (self:_plain() and ctx.op.name == "load"))
  end)
  if not kept then
    local result = ctx.result
    result.body, result.text, result.resdata, result.resmatch = nil, nil, nil, nil
    ctx.out.result = result
  end
  if not ok then
    raise(err)
  end
end


function LinkCall:_move(ctx)
  local ok, err = pcall(self.link.fact.session ~= nil and self._session or self._file, self, ctx)
  self.transfer.leg = false
  if not ok then
    raise(err)
  end
end


function LinkCall:_file(ctx)
  local transfer = self.transfer
  local response = self:_fetch(ctx, self:_asking())
  if self:_writes() then
    xfer.cancel_body(response)
    self.feature:_stored(transfer, response)
    return
  end
  -- The reader counts the body it reads as an attempt.
  transfer.attempt = self.legs - 1
  transfer.receive(ctx, response)
end


-- The file goes to an upload session in appends. All of them are this one
-- transfer, and one that fails for good leaves the slot its token.
function LinkCall:_session(ctx)
  request_at.cancelled(ctx)
  local feature, transfer, link, token = self.feature, self.transfer, self.link, self.token
  local way = link_session.LinkWay.new(feature, ctx, self.call, link, self:_dialect(link.fact), self:_size(), token)
  local state = token ~= nil and { resumed = true, size = token.size, offset = token.offset,
    sha256 = token.sha256 } or {}
  transfer.link, transfer.leg = link.fact, true
  local ok, err = pcall(feature._sessions.drive, feature._sessions, way, state, transfer.source, transfer,
    self.opts, { signal = ctx.ctrl.signal })
  if not ok then
    ctx.result.status = session.status_of(err)
    if session.code_of(err) == "binary_session_expired" or state.refused ~= nil then
      self:_ended()
    end
    raise(err)
  end
  feature:_stored(transfer, way.last)
  transfer.info.answer = way.answer
end


-- What a read's leg asks of the file, a resume's own part and validator over
-- the call's.
function LinkCall:_asking(headers)
  return self:_writes() and {} or over(self.feature:_file_headers(self.transfer), headers)
end


-- The link in the answer the operation has just had.
function LinkCall:_given(ctx)
  local result = ctx.result
  if 300 <= result.status then
    raise(ctx:make_error("request_status", "request: " .. string.format("%d", result.status) .. ": " ..
      result.status_text))
  end
  result.ok = true
  ctx.utility.transform_response(ctx)
  result.ok = false
  local record = result.resdata
  if vs.islist(record) then
    record = record[1]
  end
  local link = self:_read(ctx, record, result.headers, ctx.out.answerUrl or ctx.spec.url)
  if link == nil then
    raise(self:_missing(ctx))
  end
  return link
end


-- The links a point states for this slot, in this direction: to the file,
-- then to an upload session that the SDK knows. A token goes by one of its own
-- kind alone.
function LinkCall:_facts(point)
  local call, token, files, opened = self.call, self.token, {}, {}
  for _, fact in ipairs(type(point) == "table" and point.links or {}) do
    if fact.slot == call.slot and fact.dir == call.direction then
      if fact.session == nil then
        files[#files + 1] = token == nil and fact or nil
      elseif self:_writes() and session.session_plugin(fact.session) ~= nil
          and (token == nil or token.dialect == fact.session) then
        opened[#opened + 1] = fact
      end
    end
  end
  return table.move(opened, 1, #opened, 1 + #files, files)
end


-- The first of them that the record holds.
function LinkCall:_read(ctx, record, headers, from)
  local function stated(path) return session.value_at(path, record, headers) end
  local function text(path) return plainmod.wire_text(stated(path)) end
  local function each(paths)
    local out = {}
    for name, path in pairs(paths or {}) do
      local value = stated(path)
      if plainmod.given(value) then
        out[name] = value
      end
    end
    return out
  end
  for _, fact in ipairs(self:_facts(ctx.point)) do
    if text(fact.url) ~= "" then
      local base, sent, url = request_at.parsed(from), fact.send or {}, stated(fact.url)
      local form = self:_writes() and fact.session == nil and form_of(stated(fact.fields), sent.file) or nil
      local named
      if type(fact.headers) == "string" then named = stated(fact.headers) else named = each(fact.headers) end
      return {
        url = url_of(ctx, url, base),
        -- The request that answered it, where there was one.
        from = base,
        relative = not is_rooted(url),
        fact = fact,
        -- That of a file's one request. An upload session's have their own.
        method = ascii.upper(first_text(text(fact.method), sent.method)
          or (not self:_writes() and "GET" or form ~= nil and "POST" or "PUT")),
        headers = over(request_at.header_texts(sent.headers), request_at.header_texts(named)),
        form = form,
        -- What the operation that ends a write takes from the link's answer.
        completes = each((fact.complete or {}).fields),
        digest = digest_of(stated(fact.digest)),
        ends = request_at.end_of(stated(fact.expires)),
        used = false,
      }
    end
  end
  return nil
end


function LinkCall:_missing(ctx)
  local call, places = self.call, {}
  for at, fact in ipairs(self:_facts(ctx.point)) do
    places[at] = fact.url
  end
  return ctx:make_error("binary_link_missing", 'The binary slot "' .. call.slot .. '" of entity "' ..
    call.entity:get_name() .. '" is ' .. (call.direction == "read" and "read" or "written") ..
    " by a link, and " .. (self:_asks() and "the answer to " or "the record that the entity has from ") ..
    call.op .. (self:_plain() and "" or " (" .. call.select["$action"] .. ")") .. " holds none at " ..
    (0 < #places and table.concat(places, " or ") or "the place the model names") .. ".")
end


function LinkCall:_take(link)
  self.links = self.links + 1
  self.link = link
  self.transfer.media = first_text(link.fact.media) or "*/*"
  self.transfer.digest = link.digest
end


-- Asks the link's operation again, for a link under a key of its own.
function LinkCall:_renew(ctx)
  local utility, result = ctx.utility, ctx.result
  self.transfer.leg, self.transfer.link = false, nil
  rekey(ctx)
  ctx.out.request = nil
  local _, err = utility.make_request(ctx)
  -- The step that waits on this one holds the call's result.
  local made = ctx.result
  if made ~= result then
    for name in pairs(result) do
      result[name] = nil
    end
    for name, value in pairs(made) do
      result[name] = value
    end
    ctx.result = result
  end
  if err ~= nil then
    raise(err)
  end
  utility.result_basic(ctx)
  utility.result_headers(ctx)
  utility.result_body(ctx)
  utility.graphql_errors(ctx)
  if result.err ~= nil then
    raise(result.err)
  end
  self.held = false
  self:_take(self:_given(ctx))
end


-- The answer that carries the file, or takes it, by a new link where one used
-- before is about to end or the far end refuses the one in hand: once each.
function LinkCall:_fetch(ctx, headers)
  if self.link.used and due(self.link) and self:_renewable() then
    self:_renew(ctx)
  end
  local renewed = false
  while true do
    local response = self:_leg(ctx, headers)
    local status = response.status
    if status == 200 or status == 206 or (self:_writes() and 200 <= status and status < 300) then
      return response
    end
    if not renewed and 400 <= status and status < 500 and not STANDING[status] and self:_renewable()
        and (not self:_writes() or self.transfer.source:replayable()) then
      xfer.cancel_body(response)
      self:_renew(ctx)
      renewed = true
    elseif GONE[status] then
      raise(request_at.failed(ctx, response, "The link to the file is no longer accepted", "binary_link_expired"))
    else
      raise(request_at.failed(ctx, response, "The file could not be " ..
        (self:_writes() and "written" or "read") .. " by its link"))
    end
  end
end


function LinkCall:_leg(ctx, headers)
  local link, transfer = self.link, self.transfer
  local method, moving, fits = link.method, METHODS[self.call.direction], false
  for _, one in ipairs(moving) do
    fits = fits or one == method
  end
  request_at.admit(ctx, link, method, not fits and "it is for a " .. method .. ", and a file is " ..
    (self:_writes() and "written" or "read") .. " with " .. table.concat(moving, " or ") or nil)

  link.used = true
  self.legs = self.legs + 1
  transfer.link, transfer.leg = link.fact, true
  ctx.result.status = -1

  local plan = nil
  local sent = { method = method, transfer = transfer, headers = over(link.headers, headers),
    signal = ctx.ctrl.signal }
  local ok, response = pcall(function()
    if self:_writes() then
      plan = self:_load(ctx, link, sent)
    else
      transfer.attempt = self.legs
    end
    return request_at.answered(ctx, self.feature:_ready(ctx, transfer, method, function()
      return request_at.ask(ctx, link, sent)
    end))
  end)
  if plan ~= nil then
    plan:release()
  end
  -- A source that failed as it was read says why; the transport names itself.
  if not ok then
    raise(plan ~= nil and plan.failure or response)
  end
  if self:_writes() and plan == nil then
    transfer.count = transfer.total
  end
  request_at.noted(ctx, link, response)
  return response
end


-- Puts the file into a write's request, as it is or in the link's form.
-- A source read as it is sent goes by a plan, any other from memory.
function LinkCall:_load(ctx, link, sent)
  local source, headers, mtype, body = self.transfer.source, sent.headers, self:_media_of(link.fact), nil
  if link.form ~= nil then
    local encoded = encode_form(ctx, link.form, source, mtype)
    headers["content-type"], body = encoded.type, encoded.body
  else
    headers["content-type"] = first_text(headers["content-type"], source.type, mtype, OCTET_MEDIA)
    body = binary.in_memory(source) and source.data or binary.plan({ source }, headers["content-type"])
  end
  headers["content-length"] = nil
  if binary.is_plan(body) then
    binary.plan_body(ctx, body, sent)
    return body
  end
  self.transfer.attempt = (self.transfer.attempt or 0) + 1
  self.transfer.count = 0
  sent.body = body
  return nil
end


-- The type the model declares for the slot, where it is one and no pattern:
-- that of the operation that writes it directly, else the link's.
function LinkCall:_media_of(fact)
  local call, direct = self.call, nil
  for _, point in ipairs(self:_of_entity(call.filed.op)) do
    if (point.body or {}).kind == "raw" and ((point.select or {})["$action"] or "") == call.slot then
      direct = point.body.media
      break
    end
  end
  for _, mtype in ipairs({ first_text(direct) or "*", first_text(fact.media) or "*" }) do
    if not string.find(mtype, "*", 1, true) then
      return mtype
    end
  end
  return nil
end


return {
  binaryIndirect = {
    name = "indirect",
    source = BinaryLink.new,
    read = function(feature, call, opts, ctrl, transfer)
      LinkCall.new(feature, call, transfer):run(opts, ctrl)
    end,
    write = function(feature, call, source, opts, ctrl, transfer)
      LinkCall.new(feature, call, transfer):write(source, opts, ctrl)
    end,
    -- The link as data; no byte moves.
    show = function(feature, call, opts, ctrl, transfer)
      LinkCall.new(feature, call, transfer, true):run(opts, ctrl)
    end,
    abort = link_session.abandon,
  },
}

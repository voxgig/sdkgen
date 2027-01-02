-- ProjectName SDK binary feature: resume plugin
--
-- A save() that survives a broken body, and the token that resumes a kept
-- partial in another call. What it needs of the feature it is handed as
-- plain functions, so neither requires the other.

local xfer = require("utility.transfer")
local optionmod = require("utility.option")
local ascii = require("utility.ascii")

local ATTEMPTS = 5

-- Failures another attempt cannot mend.
local FINAL = {
  binary_truncated = true, binary_too_large = true, binary_digest_mismatch = true,
  binary_type_unexpected = true, binary_changed = true, binary_range_ignored = true,
  binary_resume_invalid = true, binary_path_refused = true, binary_exists = true,
  request_aborted = true, request_status = true, binary_link_refused = true,
  binary_link_missing = true, binary_link_expired = true, binary_link_failed = true,
}

local SHA256 = "^" .. string.rep("[%w%+/]", 43) .. "=$"


local function trim(s)
  return (string.gsub(tostring(s or ""), "^%s*(.-)%s*$", "%1"))
end


-- Only a strong validator names one version of a file.
local function strong(etag)
  return type(etag) == "string" and string.match(trim(etag), '^"[^"]*"$') ~= nil
end


-- A partial answer that continues a partial file: the same strong
-- validator, from the offset, to the end of the file. The file's length, or
-- nil where it does not continue; one not yet known is the answer's.
local function continues(env, res, offset, total, etag)
  if type(res) ~= "table" or res.status ~= 206 or not strong(etag) then
    return nil
  end
  local range = xfer.content_range(env.header_value(res.headers, "content-range"))
  if trim(env.header_value(res.headers, "etag")) ~= etag or range == nil or range.first ~= offset then
    return nil
  end
  local stop = total or range.total or range.last + 1
  if (total == nil or range.total == total) and range.last == stop - 1 then
    return stop
  end
  return nil
end


local function copy(value)
  if type(value) ~= "table" then
    return value
  end
  local out = {}
  for k, v in pairs(value) do
    out[k] = copy(v)
  end
  return out
end


local function invalid(ctx, why)
  return ctx:make_error("binary_resume_invalid", "The resume token does not fit this download: " ..
    why .. ".")
end


local function code_of(err)
  return type(err) == "table" and type(err.code) == "string" and err.code or ""
end


-- A link signed anew names its file by another query. The token an error
-- carries holds the masked text of its URL.
local function same_link(ctx, held, url)
  if held == nil or url == nil then
    return held == url
  end
  if held == url or held == ctx.utility.clean(ctx, url) then
    return true
  end
  local from, to = type(held) == "string" and xfer.parse_url(held) or nil, xfer.parse_url(url)
  return from ~= nil and to ~= nil and from.path == to.path and xfer.url_origin(from) == xfer.url_origin(to)
end


-- A token the caller kept, checked against the call that would use it.
local function check(ctx, token, call)
  if type(token) ~= "table" or token["binary$"] ~= "resume" then
    error(invalid(ctx, "it is not a resume token"), 0)
  end
  if token.entity ~= call.entity or token.slot ~= call.slot then
    error(invalid(ctx, "it is for another entity or slot"), 0)
  end
  if not xfer.same_match(ctx, token.match, call.match) then
    error(invalid(ctx, "it is for another record"), 0)
  end
  if not same_link(ctx, token.url, call.url) then
    error(invalid(ctx, "it is for a file at another link"), 0)
  end
  if not strong(token.etag) then
    error(invalid(ctx, "it holds no strong validator"), 0)
  end
  local offset = xfer.numeric_option(token.offset, nil, 1)
  local size = xfer.numeric_option(token.size, nil, 1)
  if offset == nil or size == nil or size <= offset then
    error(invalid(ctx, "its offset is not within its size"), 0)
  end
  if type(token.sha256) ~= "string" or string.match(token.sha256, SHA256) == nil then
    error(invalid(ctx, "it does not bind its partial file's content"), 0)
  end
  return {
    ["binary$"] = "resume", entity = token.entity, match = copy(token.match or {}),
    slot = token.slot, part = tostring(token.part), offset = offset, size = size,
    etag = token.etag, sha256 = token.sha256,
  }
end


-- A download into a file that survives a broken body: asked again from the
-- verified offset with If-Range, appended where the answer is the same
-- version, restarted from zero where it is not, and never a file that joins
-- one version to another. Runs in the receive step, so the operation is still one.
local function receive(feature, env, ctx, response, transfer, expect, out)
  local opts = feature.options
  local from = transfer.resumeFrom
  -- A range the caller asked for is one answer, never resumed.
  local attempts = (transfer.range ~= nil and from == nil) and 1 or
    xfer.numeric_option(opts.attempts, ATTEMPTS, 1)
  local restart = opts.restart ~= false
  local digester = feature.plugins.digest
  local function hasher(digest)
    return (digest ~= nil and digester ~= nil) and digester.hasher(digest.algorithm) or nil
  end
  local shorts = setmetatable({}, { __mode = "k" })
  local signal = type(ctx.ctrl) == "table" and ctx.ctrl.signal or nil
  local function aborted()
    return type(signal) == "function" and signal() == true
  end

  local res = response
  local etag = trim(env.header_value(res.headers, "etag"))
  local total = expect.length
  local digest = expect.digest
  local offset = 0
  -- A continuation's own digest: of its part, never of the file.
  local part = nil
  local settled = false
  local owner = transfer.owner or ctx.entity

  -- An answer is let go once, whoever asks for it first.
  local gone = setmetatable({}, { __mode = "k" })
  local function let_go(answer)
    if answer ~= nil and not gone[answer] then
      gone[answer] = true
      env.cancel_body(answer)
    end
  end

  local function fail(failure)
    settled = true
    local err = xfer.body_failure(ctx, failure, offset, total)
    let_go(res)
    -- A partial is kept only while it holds exactly the bytes its token binds.
    local keep = transfer.keepPartial == true and 0 < offset and offset == out.size()
      and strong(etag) and total ~= nil and offset < total
      and code_of(err) ~= "binary_digest_mismatch"
    if keep and out.keep() then
      local token = {
        ["binary$"] = "resume", entity = transfer.record.entity, match = copy(transfer.record.match),
        slot = transfer.slot, part = out.part, offset = offset, size = total, etag = etag,
        sha256 = out.sha256(), url = transfer.record.url,
      }
      for _, form in ipairs(token.url ~= nil and xfer.capability_forms(ctx, token.url) or {}) do
        ctx.utility.clean_add(ctx, form)
      end
      feature:_keep_token(owner, transfer.slot, token)
      if type(err) == "table" then
        err.resume = copy(token)
      end
    else
      pcall(out.abort)
      feature:_drop_token(owner, transfer.slot, out.part)
    end
    error(err, 0)
  end

  -- What leaves untouched: the body let go, the partial kept as it was.
  local function leave(err)
    settled = true
    let_go(res)
    out.keep()
    error(err, 0)
  end

  -- The Content-Digest a continuation offers, checked over its own bytes.
  local function part_of(answer)
    local offered = nil
    if xfer.content_coding(answer.headers) == "" and digester ~= nil then
      offered = env.offered_digest(env.header_value(answer.headers, "content-digest"))
    end
    if offered ~= nil and offered.invalid then
      fail(ctx:make_error("binary_digest_mismatch", "The server's " .. offered.algorithm ..
        " digest is not a base64 value."))
    end
    part = offered ~= nil and { digest = offered, hash = hasher(offered) } or nil
  end

  -- A whole answer (a 200) replaces whatever the partial held.
  local function whole(answer, ex)
    out.truncate()
    offset = 0
    total = ex.length
    digest = ex.digest
    etag = trim(env.header_value(answer.headers, "etag"))
  end

  local ok, err = pcall(function()
    -- A token's partial takes only its continuation, or a whole file where a
    -- restart is allowed; anything else leaves it as it was.
    if from ~= nil then
      if continues(env, res, from.offset, from.size, from.etag) ~= nil then
        offset = from.offset
        total = from.size
        digest = nil
        if expect.coded ~= true then
          digest = transfer.digest or env.offered_digest(env.header_value(res.headers, "repr-digest"))
        end
        if digest ~= nil and digest.invalid then
          fail(ctx:make_error("binary_digest_mismatch", "The server's " .. digest.algorithm ..
            " digest is not a base64 value."))
        end
        if digester == nil then
          digest = nil
        end
        -- Only a digest of the whole file can stand for it.
        if digest == nil and opts.requireDigest == true then
          leave(ctx:make_error("binary_digest_required", "The server offered no digest of the " ..
            "whole file with the rest of it, and this SDK requires one (option " ..
            optionmod.feature_path("binary", "requireDigest") .. ")."))
        end
        part_of(res)
        transfer.restarted = false
      elseif res.status == 206 or not restart then
        leave(res.status == 206 and invalid(ctx, "the server answered a range other than the " ..
          "rest of the file") or (etag ~= from.etag and
          ctx:make_error("binary_changed", "The file changed since the partial was kept.") or
          invalid(ctx, "the server answered the whole file where the rest was asked for")))
      else
        local wok, werr = pcall(whole, res, expect)
        if not wok then
          fail(werr)
        end
        transfer.restarted = true
      end
    end

    local hash = hasher(digest)
    if hash ~= nil and 0 < offset then
      for chunk in out.read() do
        hash.update(chunk)
      end
    end
    transfer.total = total
    transfer.count = offset

    -- One answer's body appended to the partial: nil when it is whole. The
    -- answer is let go however its body ends, before the rest is asked for.
    local function drain()
      local answer = res
      local next_chunk = env.body_chunks(answer)
      local dok, derr = pcall(function()
        while true do
          if aborted() then
            error(ctx:make_error("request_aborted", "request aborted"), 0)
          end
          local chunk, failed = next_chunk()
          if chunk == nil then
            if failed ~= nil then
              error(failed, 0)
            end
            return
          end
          if total ~= nil and total < offset + #chunk then
            error(ctx:make_error("binary_truncated", "The server sent more than the " ..
              string.format("%d", total) .. " bytes it declared."), 0)
          end
          if expect.cap ~= nil and expect.cap < offset + #chunk then
            error(ctx:make_error("binary_too_large", "response: body is longer than " ..
              expect.capname .. " (" .. string.format("%d", expect.cap) .. " bytes)"), 0)
          end
          if hash ~= nil then
            hash.update(chunk)
          end
          if part ~= nil and part.hash ~= nil then
            part.hash.update(chunk)
          end
          out.write(chunk)
          offset = offset + #chunk
          transfer.count = offset
          transfer.tick()
        end
      end)
      let_go(answer)
      if not dok then
        -- A read the signal cut short is the cancel, whatever the transport says.
        if aborted() then
          return ctx:make_error("request_aborted", "request aborted")
        end
        return derr == nil and "failed" or derr
      end
      if total ~= nil and offset ~= total then
        local short = ctx:make_error("binary_truncated", "The server sent " ..
          string.format("%d", offset) .. " of the " .. string.format("%d", total) ..
          " bytes it declared.")
        shorts[short] = true
        return short
      end
      return nil
    end

    local function resumable(e)
      return e ~= nil and (shorts[e] == true or not FINAL[code_of(e)]) and not aborted()
    end

    -- The rest of the file asked again, from what is verified so far: by its
    -- link where it has one.
    local function again()
      local range = "bytes=" .. string.format("%d", offset) .. "-" ..
        (total == nil and "" or string.format("%d", total - 1))
      if type(transfer.again) == "function" then
        local aok, answer = pcall(transfer.again, ctx, { range = range, ["if-range"] = etag })
        if not aok then
          return nil, answer
        end
        return answer, nil
      end
      local step = type(ctx.spec) == "table" and ctx.spec.step or nil
      local def, derr = ctx.utility.make_fetch_def(ctx)
      if type(ctx.spec) == "table" then
        ctx.spec.step = step
      end
      if derr ~= nil then
        return nil, derr
      end
      local headers = {}
      for name, value in pairs(def.headers or {}) do
        local lower = ascii.lower(tostring(name))
        if lower ~= "range" and lower ~= "if-range" then
          headers[name] = value
        end
      end
      headers["range"] = range
      headers["if-range"] = etag
      def.headers = headers
      local fok, got, ferr = pcall(feature._ready, feature, ctx, transfer, def.method, function()
        return ctx.utility.fetcher(ctx, def.url, def)
      end)
      if not fok then
        return nil, got
      end
      if ferr ~= nil then
        xfer.cancel_body(got)
        return nil, ferr
      end
      if type(got) ~= "table" then
        return nil, nil
      end
      return got, nil
    end

    local attempt = 1 + (transfer.attempt or 0)
    transfer.attempt = attempt
    local failure = drain()
    while failure ~= nil do
      if not resumable(failure) or offset == 0 or not strong(etag) or attempts <= attempt then
        fail(failure)
      end

      while true do
        transfer.attempt = 1 + attempt
        local nxt, nerr = again()
        attempt = transfer.attempt
        if nxt == nil then
          if attempts <= attempt or (nerr ~= nil and not resumable(nerr)) then
            fail(nerr or failure)
          end
        elseif nxt.status == 206 then
          res = nxt
          local stop = continues(env, nxt, offset, total, etag)
          if stop == nil then
            fail(ctx:make_error("binary_truncated", "The server answered a resume with a range " ..
              "other than the rest of the file."))
          end
          total = stop
          transfer.total = total
          local _, refusal = xfer.answered_file(ctx, nxt.headers, opts.identity ~= false, transfer.media)
          if refusal ~= nil then
            fail(refusal)
          end
          part_of(nxt)
          transfer.restarted = false
          break
        elseif nxt.status == 200 then
          local answered = trim(env.header_value(nxt.headers, "etag"))
          if not restart and answered ~= etag then
            res = nxt
            fail(ctx:make_error("binary_changed", "The file changed during the download, and " ..
              "this SDK does not restart one (option restart: false)."))
          end
          local asked = transfer.range
          transfer.range = nil
          local eok, ex = pcall(feature._expect, feature, ctx, nxt, transfer, "sink")
          transfer.range = asked
          res = nxt
          if not eok then
            fail(ex)
          end
          part = nil
          local wok, werr = pcall(whole, nxt, ex)
          if not wok then
            -- Raised as it is: the unsettled exit lets the answer and the
            -- partial go, and a token naming the partial goes too.
            feature:_drop_token(owner, transfer.slot, out.part)
            error(werr, 0)
          end
          expect = ex
          hash = hasher(digest)
          transfer.total = total
          transfer.count = 0
          transfer.restarted = true
          break
        else
          res = nxt
          fail(ctx:make_error("binary_truncated", "The download broke at " ..
            string.format("%d", offset) .. (total == nil and "" or " of " ..
            string.format("%d", total)) .. " bytes, and a resume was answered with status " ..
            tostring(nxt.status) .. "."))
        end
      end
      failure = drain()
    end

    if part ~= nil and part.hash ~= nil and part.hash.digest() ~= part.digest.value then
      fail(ctx:make_error("binary_digest_mismatch", "The rest of the file does not match its " ..
        part.digest.algorithm .. " digest."))
    end

    local info = transfer.info or {}
    transfer.info = info
    if hash ~= nil then
      if hash.digest() ~= digest.value then
        fail(ctx:make_error("binary_digest_mismatch", "The file does not match its " ..
          digest.algorithm .. " digest."))
      end
      info.digest = { algorithm = digest.algorithm, verified = true }
    elseif digest ~= nil then
      info.digest = { algorithm = digest.algorithm, verified = false }
    end

    settled = true
    local cok, cerr = pcall(out.commit)
    if not cok then
      pcall(out.abort)
      error(cerr, 0)
    end
    feature:_drop_token(owner, transfer.slot, out.part)
  end)

  if not ok then
    -- Whatever leaves before the partial is settled removes it.
    if not settled then
      pcall(out.abort)
      let_go(res)
    end
    error(err, 0)
  end
end


return {
  binaryResume = {
    name = "resume",
    check = check,
    receive = receive,
  },
}

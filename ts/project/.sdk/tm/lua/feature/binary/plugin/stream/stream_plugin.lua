-- ProjectName SDK binary feature: stream plugin

local binary = require("utility.binary")


-- Content read as it is sent, once. A string is the only carrier of bytes in
-- Lua, so a stream is a function answering the next chunk and nil at the end
-- (an ltn12 source), or a file handle the caller opened. It is never buffered
-- to be sent again.
local BinaryStreamSource = binary.source_class("stream")


function BinaryStreamSource:size() return self._size end
function BinaryStreamSource:replayable() return false end
function BinaryStreamSource:spent() return self._spent end

-- A caller's file handle not read to its end is closed when the request ends.
function BinaryStreamSource:release()
  local stream = self._stream
  if not self._ended and io.type(stream) == "file" then
    pcall(stream.close, stream)
  end
end


local function new_source(ctx, stream, opts)
  opts = type(opts) == "table" and opts or {}
  if type(stream) ~= "function" and io.type(stream) ~= "file" then
    error(ctx:make_error("binary_source_refused", "client.binary.stream() takes a function " ..
      "answering the next chunk, or an open file handle."), 0)
  end
  local size = opts.size
  if size ~= nil and not (type(size) == "number" and size == math.floor(size) and 0 <= size) then
    error(ctx:make_error("binary_source_refused", "The size given to client.binary.stream() " ..
      "is not a whole number of bytes."), 0)
  end
  local self = setmetatable({ kind = "stream", _stream = stream, _size = size, _spent = false },
    BinaryStreamSource)
  return self:named(opts)
end


function BinaryStreamSource:open(ctx)
  return self:open_at(ctx, 0)
end


-- From an offset, the bytes before it are read and dropped: a stream cannot
-- seek, and is read once either way.
function BinaryStreamSource:open_at(ctx, offset)
  if self._spent then
    error(ctx:make_error("binary_source_spent", "A stream source is read once, and this one " ..
      "has been: build a new one to send it again."), 0)
  end
  self._spent = true
  local stream = self._stream
  local next_chunk = type(stream) == "function" and stream
    or function() return stream:read(65536) end
  local size = self._size
  local count = 0
  local done = false
  local function pull()
    if done then
      return nil
    end
    local ok, chunk = pcall(next_chunk)
    if not ok then
      -- The caller's own failure is named by its code alone: its message is
      -- the caller's, and may hold anything.
      local code = type(chunk) == "table" and type(chunk.code) == "string" and chunk.code or nil
      if code ~= nil and string.match(code, "^binary_") then
        error(chunk, 0)
      end
      error(ctx:make_error("binary_source_refused", "The stream source failed while it was sent (" ..
        (code ~= nil and code ~= "" and code or "Error") .. ")."), 0)
    end
    if chunk ~= nil then
      chunk = tostring(chunk)
      count = count + #chunk
      if size ~= nil and size < count then
        error(ctx:make_error("binary_source_refused", "A stream source gave more than the " ..
          string.format("%d", size) .. " bytes it declared."), 0)
      end
      local skip = offset - (count - #chunk)
      if skip <= 0 then
        return chunk
      end
      return skip < #chunk and string.sub(chunk, skip + 1) or ""
    end
    done = true
    self._ended = true
    if size ~= nil and count ~= size then
      error(ctx:make_error("binary_source_refused", "A stream source gave " ..
        string.format("%d", count) .. " of the " .. string.format("%d", size) ..
        " bytes it declared."), 0)
    end
    return nil
  end
  -- A request is whole with the bytes declared, so the last go once the source
  -- has ended.
  return function()
    local chunk = pull()
    while chunk ~= nil and count == size and pull() ~= nil do end
    self._ended = chunk == nil
    return chunk
  end
end


-- A download as it arrives, one chunk in memory: `read` answers the next
-- chunk, nil at the end. Its last read verifies the length and the digest;
-- it does not resume.
local BinaryReadStream = {}
BinaryReadStream.__index = BinaryReadStream


function BinaryReadStream:info()
  return self._transfer.info
end


function BinaryReadStream:read()
  if self._done then
    return nil
  end
  local ok, chunk = pcall(self._chunks)
  if not ok then
    self:cancel()
    error(chunk, 0)
  end
  if chunk ~= nil then
    return chunk
  end
  self._done = true
  self._transfer.tick(true)
  return nil
end


-- Lets the response go, read or not; cancelling again is harmless.
function BinaryReadStream:cancel()
  self._done = true
  local release = self._transfer.release
  if type(release) == "function" then
    pcall(release)
  end
end


-- A reader dropped before its end lets the response go too.
BinaryReadStream.__gc = function(self)
  if not self._done then
    self:cancel()
  end
end


-- Where pipe() writes: a function called per chunk, or a file handle.
local function sink(ctx, target)
  if type(target) == "function" then
    return { write = target, commit = function() end, abort = function() end }
  end
  if io.type(target) == "file" then
    return {
      write = function(chunk) assert(target:write(chunk)) end,
      commit = function() assert(target:flush()) end,
      abort = function() end,
    }
  end
  error(ctx:make_error("binary_sink_required", "pipe() takes a function or a file handle."), 0)
end


return {
  BinaryStreamSource = BinaryStreamSource,
  binaryStream = {
    name = "stream",
    source = new_source,
    readable = function(chunks, transfer)
      return setmetatable({ _chunks = chunks, _transfer = transfer, _done = false }, BinaryReadStream)
    end,
    sink = sink,
  },
}

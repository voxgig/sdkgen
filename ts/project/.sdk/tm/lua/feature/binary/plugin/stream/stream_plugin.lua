-- ProjectName SDK binary feature: stream plugin

local binary = require("utility.binary_source")


-- Content read as it is sent, once. A string is the only carrier of bytes in
-- Lua, so a stream is a function answering the next chunk and nil at the end
-- (an ltn12 source), or a file handle the caller opened. It is never buffered
-- to be sent again.
local BinaryStreamSource = binary.source_class("stream")


function BinaryStreamSource:size() return self._size end
function BinaryStreamSource:replayable() return false end
function BinaryStreamSource:spent() return self._spent end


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
  return function()
    if done then
      return nil
    end
    local chunk = next_chunk()
    if chunk ~= nil then
      chunk = tostring(chunk)
      count = count + #chunk
      if size ~= nil and size < count then
        error(ctx:make_error("binary_source_refused", "A stream source gave more than the " ..
          string.format("%d", size) .. " bytes it declared."), 0)
      end
      return chunk
    end
    done = true
    if size ~= nil and count ~= size then
      error(ctx:make_error("binary_source_refused", "A stream source gave " ..
        string.format("%d", count) .. " of the " .. string.format("%d", size) ..
        " bytes it declared."), 0)
    end
    return nil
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
  local chunk = self._chunks()
  if chunk ~= nil then
    return chunk
  end
  self._done = true
  self._transfer.tick(true)
  return nil
end


function BinaryReadStream:cancel()
  self._done = true
end


-- Where pipe() writes: a function called per chunk, or a file handle.
local function sink(ctx, target)
  if type(target) == "function" then
    return { write = target, commit = function() end, abort = function() end }
  end
  if io.type(target) == "file" then
    return {
      write = function(chunk) assert(target:write(chunk)) end,
      commit = function() target:flush() end,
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

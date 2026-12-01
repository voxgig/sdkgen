-- ProjectName SDK binary feature: fs plugin
--
-- The only code in the SDK that opens a file: path sources, and the
-- destinations of save() and saveInto().
--
-- Lua's standard library opens and renames files and nothing more: it cannot
-- create a file exclusively, set its mode, stat it without following a link,
-- make a hard link or resolve a real path, and this target depends on no
-- library that can. So a partial file is named with a random suffix and
-- created after a check that it does not exist, with the process's default
-- mode; a file is moved into place by rename after a check that nothing is
-- there; and a link at the destination is never written through, because
-- rename replaces the link itself, but it is not refused before the request
-- either.

local binary = require("utility.binary_source")

local CHUNK = 65536

-- What io.open reports for a directory once read.
local EISDIR = 21


-- A path names a directory (read as one), a file, or nothing.
local function kind_of(path)
  local f = io.open(path, "rb")
  if f == nil then
    return nil
  end
  local _, _, code = f:read(0)
  f:close()
  return code == EISDIR and "directory" or "file"
end


local function file_size(f)
  local size = f:seek("end")
  f:seek("set", 0)
  return size
end


-- A local file the caller named in their own code. The only reader of a path
-- in the SDK: a string anywhere else is content.
local BinaryPathSource = binary.source_class("path")


function BinaryPathSource:size() return self._size end
function BinaryPathSource:replayable() return true end


local function base_name(path)
  return string.match(path, "([^/\\]*)$")
end


local function new_source(ctx, path, opts)
  opts = type(opts) == "table" and opts or {}
  if type(path) ~= "string" or path == "" then
    error(ctx:make_error("binary_source_refused", "client.binary.path() takes the path of a file."), 0)
  end
  local kind = kind_of(path)
  if kind == nil then
    error(ctx:make_error("binary_source_refused",
      "The file given to client.binary.path() cannot be read."), 0)
  end
  if kind ~= "file" then
    error(ctx:make_error("binary_source_refused",
      "The path given to client.binary.path() is not a file."), 0)
  end
  local f = io.open(path, "rb")
  local size = file_size(f)
  f:close()
  local self = setmetatable({ kind = "path", _path = path, _size = size }, BinaryPathSource)
  return self:named({ name = opts.name or base_name(path), type = opts.type })
end


function BinaryPathSource:open(ctx)
  local function changed()
    return ctx:make_error("binary_source_refused", "The file given to client.binary.path() " ..
      "changed size since it was named.")
  end
  local f = io.open(self._path, "rb")
  if f == nil then
    error(ctx:make_error("binary_source_refused",
      "The file given to client.binary.path() cannot be read."), 0)
  end
  if file_size(f) ~= self._size then
    f:close()
    error(changed(), 0)
  end
  local left = self._size
  return function()
    if left <= 0 then
      if f ~= nil then
        f:close()
        f = nil
      end
      return nil
    end
    local chunk = f:read(math.min(CHUNK, left))
    if chunk == nil or chunk == "" then
      f:close()
      f = nil
      error(changed(), 0)
    end
    left = left - #chunk
    return chunk
  end
end


-- The caller's destination, checked before any request: a directory there
-- is refused, and an existing file is kept unless overwrite.
local function target(ctx, path, opts)
  if type(path) ~= "string" or path == "" then
    error(ctx:make_error("binary_path_refused", "save() takes the path of the file to write."), 0)
  end
  local kind = kind_of(path)
  if kind == "directory" then
    error(ctx:make_error("binary_path_refused", "The destination is a directory, which a " ..
      "download never writes through."), 0)
  end
  if kind == "file" and not (type(opts) == "table" and opts.overwrite == true) then
    error(ctx:make_error("binary_exists", "The destination exists; pass overwrite: true to " ..
      "replace it."), 0)
  end
  return path
end


local function directory(ctx, dir)
  if type(dir) == "string" and kind_of(dir) == "directory" then
    return dir
  end
  error(ctx:make_error("binary_path_refused", "saveInto() takes an existing directory."), 0)
end


-- A name joined to the directory, which the result must stay inside.
local function inside(ctx, dir, name)
  if name == "" or name == "." or name == ".." or string.find(name, "[/\\]") then
    error(ctx:make_error("binary_path_refused",
      "The file name does not stay inside the directory."), 0)
  end
  return (string.gsub(dir, "[/\\]+$", "")) .. "/" .. name
end


local function random_hex()
  local f = io.open("/dev/urandom", "rb")
  local bytes = f ~= nil and f:read(8) or nil
  if f ~= nil then
    f:close()
  end
  if bytes == nil or #bytes ~= 8 then
    bytes = string.pack(">I4I4", math.random(0, 0xffffffff), math.random(0, 0xffffffff))
  end
  return (string.gsub(bytes, ".", function(c) return string.format("%02x", string.byte(c)) end))
end


-- The base name as it goes inside a partial's name: at most `max` bytes of
-- UTF-8, cut before a lead byte.
local function cut_utf8(base, max)
  if #base <= max then
    return base
  end
  local at = max
  while 0 < at and (string.byte(base, at + 1) & 0xC0) == 0x80 do
    at = at - 1
  end
  return string.sub(base, 1, at)
end


-- A temporary file beside the destination, moved into place whole or
-- removed; see the head of this file for what Lua cannot promise here.
local function sink(ctx, file, opts)
  local dir, base = string.match(file, "^(.-)([^/\\]*)$")
  local part = dir .. "." .. cut_utf8(base, 232) .. "." .. random_hex() .. ".part"
  if kind_of(part) ~= nil then
    error(ctx:make_error("binary_path_refused", "The destination directory cannot be written."), 0)
  end
  local f = io.open(part, "wb")
  if f == nil then
    error(ctx:make_error("binary_path_refused", "The destination directory cannot be written."), 0)
  end
  local open = true
  local function close()
    if open then
      open = false
      f:close()
    end
  end
  local overwrite = type(opts) == "table" and opts.overwrite == true

  return {
    write = function(chunk)
      assert(f:write(chunk))
    end,
    commit = function()
      assert(f:flush())
      close()
      local there = kind_of(file)
      if there == "directory" then
        error(ctx:make_error("binary_path_refused", "The destination became a directory."), 0)
      end
      if there ~= nil and not overwrite then
        error(ctx:make_error("binary_exists", "The destination exists; pass overwrite: true to " ..
          "replace it."), 0)
      end
      assert(os.rename(part, file))
    end,
    abort = function()
      pcall(close)
      os.remove(part)
    end,
  }
end


return {
  BinaryPathSource = BinaryPathSource,
  binaryFs = {
    name = "fs",
    source = new_source,
    target = target,
    directory = directory,
    inside = inside,
    sink = sink,
  },
}

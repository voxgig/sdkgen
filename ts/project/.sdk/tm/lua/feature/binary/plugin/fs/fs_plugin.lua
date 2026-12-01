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
-- either. What a file is (`platform().kind`) is told by how it opens, so a
-- FIFO, a device or a file of the proc kind is never taken for a file and
-- never blocks the process. Whether a library should give the stronger
-- guarantees is not settled: `platform` is the one place that would change.

local binary = require("utility.binary_source")

local CHUNK = 65536

-- What a platform message names a failure by, without the path it carries.
local ERRNO = {
  ["No such file or directory"] = "ENOENT", ["Permission denied"] = "EACCES",
  ["File exists"] = "EEXIST", ["Not a directory"] = "ENOTDIR", ["Is a directory"] = "EISDIR",
  ["File name too long"] = "ENAMETOOLONG", ["No space left on device"] = "ENOSPC",
  ["Read-only file system"] = "EROFS", ["Too many levels of symbolic links"] = "ELOOP",
  ["Operation not permitted"] = "EPERM", ["Input/output error"] = "EIO",
  ["Device or resource busy"] = "EBUSY", ["Too many open files"] = "EMFILE",
  ["Invalid argument"] = "EINVAL", ["Illegal seek"] = "ESPIPE",
  ["Invalid cross-device link"] = "EXDEV", ["Disk quota exceeded"] = "EDQUOT",
}


local function errno(message)
  local text = string.match(tostring(message or ""), "([^:]*)$") or ""
  return ERRNO[(string.gsub(text, "^%s*(.-)%s*$", "%1"))] or "Error"
end


-- A file system failure as the SDK's own error, named by its errno alone: a
-- platform message holds the path.
local function failed(ctx, code, what, message)
  return ctx:make_error(code, what .. " (" .. errno(message) .. ").")
end


-- What this target can ask of the file system, and how. Plain Lua: a path is
-- opened to tell what it is, read and write where it can be, so a FIFO opens
-- at once; a file answers a seek to its end, and reads nothing past it.
local function platform()
  local function kind(path)
    local f, message = io.open(path, "r+b")
    if f == nil and errno(message) == "EACCES" then
      f, message = io.open(path, "rb")
    end
    if f == nil then
      local name = errno(message)
      return name == "EISDIR" and "directory" or nil, message
    end
    -- No read before the seek: a FIFO would wait for a writer there.
    local size = f:seek("end")
    if size == nil then
      f:close()
      return "special"
    end
    f:seek("set", 0)
    local _, _, code = f:read(0)
    if code ~= nil then
      f:close()
      return "directory"
    end
    f:seek("set", size)
    local beyond = f:read(1)
    f:close()
    if beyond ~= nil then
      return "special"
    end
    return "file", nil, size
  end
  return { kind = kind }
end

local FS = platform()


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
  local kind, _, size = FS.kind(path)
  if kind == nil then
    error(ctx:make_error("binary_source_refused",
      "The file given to client.binary.path() cannot be read."), 0)
  end
  if kind ~= "file" then
    error(ctx:make_error("binary_source_refused",
      "The path given to client.binary.path() is not a file."), 0)
  end
  local self = setmetatable({ kind = "path", _path = path, _size = size }, BinaryPathSource)
  return self:named({ name = opts.name or base_name(path), type = opts.type })
end


-- The file is told again as it is opened: what replaced it, a FIFO or a
-- device, is refused before a byte is sent. A file of the same size put in
-- its place is not seen without a library.
function BinaryPathSource:open(ctx)
  local function changed()
    return ctx:make_error("binary_source_refused", "The file given to client.binary.path() " ..
      "changed size since it was named.")
  end
  local kind, message, size = FS.kind(self._path)
  if kind ~= "file" then
    error(kind == nil and failed(ctx, "binary_source_refused",
      "The file given to client.binary.path() cannot be opened", message)
      or ctx:make_error("binary_source_refused", "The path given to client.binary.path() is no " ..
        "longer the file it named."), 0)
  end
  if size ~= self._size then
    error(changed(), 0)
  end
  local f, reason = io.open(self._path, "rb")
  if f == nil then
    error(failed(ctx, "binary_source_refused",
      "The file given to client.binary.path() cannot be opened", reason), 0)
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
    local chunk, rmessage = f:read(math.min(CHUNK, left))
    if chunk == nil or chunk == "" then
      f:close()
      f = nil
      error(rmessage ~= nil and failed(ctx, "binary_source_refused",
        "The file given to client.binary.path() cannot be read", rmessage) or changed(), 0)
    end
    left = left - #chunk
    return chunk
  end
end


-- The caller's destination, checked before any request: its directory must
-- be one, a directory or a special file there is refused, and an existing
-- file is kept unless overwrite.
local function target(ctx, path, opts)
  if type(path) ~= "string" or path == "" then
    error(ctx:make_error("binary_path_refused", "save() takes the path of the file to write."), 0)
  end
  local parent = string.match(path, "^(.*)[/\\][^/\\]*$")
  parent = parent == nil and "." or (parent == "" and "/" or parent)
  local pkind, pmessage = FS.kind(parent)
  if pkind == nil then
    error(failed(ctx, "binary_path_refused", "The destination's directory cannot be used",
      pmessage), 0)
  end
  if pkind ~= "directory" then
    error(ctx:make_error("binary_path_refused", "The destination's directory is not a directory."), 0)
  end
  local kind, message = FS.kind(path)
  if kind == nil and errno(message) ~= "ENOENT" then
    error(failed(ctx, "binary_path_refused", "The destination cannot be inspected", message), 0)
  end
  if kind == "directory" or kind == "special" then
    error(ctx:make_error("binary_path_refused", "The destination is a " ..
      (kind == "directory" and "directory" or "special file") ..
      ", which a download never writes through."), 0)
  end
  if kind == "file" and not (type(opts) == "table" and opts.overwrite == true) then
    error(ctx:make_error("binary_exists", "The destination exists; pass overwrite: true to " ..
      "replace it."), 0)
  end
  return path
end


local function directory(ctx, dir)
  if type(dir) == "string" and FS.kind(dir) == "directory" then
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


-- The partial, removed when the sink is collected unless it was moved into
-- place: a call left by a coroutine that is never resumed leaves nothing.
local Guard = { __gc = function(self)
  if self.armed then
    os.remove(self.part)
  end
end }


-- A temporary file beside the destination, moved into place whole or
-- removed; see the head of this file for what Lua cannot promise here.
local function sink(ctx, file, opts)
  local dir, base = string.match(file, "^(.-)([^/\\]*)$")
  local part = dir .. "." .. binary.cut_utf8(base, 232) .. "." .. random_hex() .. ".part"
  if FS.kind(part) ~= nil then
    error(ctx:make_error("binary_path_refused", "The partial file cannot be created (EEXIST)."), 0)
  end
  local f, message = io.open(part, "wb")
  if f == nil then
    error(failed(ctx, "binary_path_refused", "The partial file cannot be created", message), 0)
  end
  local guard = setmetatable({ part = part, armed = true }, Guard)
  local open = true
  local function close()
    if open then
      open = false
      f:close()
    end
  end
  local overwrite = type(opts) == "table" and opts.overwrite == true
  local function writing(reason)
    return failed(ctx, "binary_path_refused", "The download cannot be written", reason)
  end

  return {
    guard = guard,
    write = function(chunk)
      local ok, reason = f:write(chunk)
      if not ok then
        error(writing(reason), 0)
      end
    end,
    commit = function()
      local ok, reason = f:flush()
      if not ok then
        error(writing(reason), 0)
      end
      close()
      local there = FS.kind(file)
      if there == "directory" or there == "special" then
        error(ctx:make_error("binary_path_refused", "The destination became a directory or a " ..
          "special file."), 0)
      end
      if there ~= nil and not overwrite then
        error(ctx:make_error("binary_exists", "The destination exists; pass overwrite: true to " ..
          "replace it."), 0)
      end
      local moved, mreason = os.rename(part, file)
      if not moved then
        error(failed(ctx, "binary_path_refused", "The download cannot be moved into place", mreason), 0)
      end
      guard.armed = false
    end,
    abort = function()
      pcall(close)
      os.remove(part)
      guard.armed = false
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

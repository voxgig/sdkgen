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
-- Where LuaFileSystem happens to load, `platform().lstat` sees a link, a
-- second name, an owner and an inode, and a kept partial is held to them.

local binary = require("utility.binary")
local sha = require("utility.sha")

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

  -- A name's own entry, never followed: `{ link, file, dev, ino, nlink, uid }`.
  local ok, lfs = pcall(require, "lfs")
  if not ok or type(lfs) ~= "table" or type(lfs.symlinkattributes) ~= "function" then
    return { kind = kind }
  end
  local function lstat(path)
    local a = lfs.symlinkattributes(path)
    if type(a) ~= "table" then
      return nil
    end
    return { link = a.mode == "link", file = a.mode == "file", dev = a.dev, ino = a.ino,
      nlink = a.nlink, uid = a.uid }
  end
  -- The process's user, as the owner of a file it creates.
  local me
  local function uid()
    if me == nil then
      local probe = os.tmpname()
      local seen = lstat(probe)
      os.remove(probe)
      me = seen ~= nil and seen.uid or false
    end
    return me or nil
  end
  return { kind = kind, lstat = lstat, uid = uid }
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
  return self:open_at(ctx, 0)
end


-- From an offset, at most `length` bytes where given: the handle closes at
-- that end rather than when the reader is collected.
function BinaryPathSource:open_at(ctx, offset, length)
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
  local left = self._size - offset
  if length ~= nil and length < left then
    left = length
  end
  if 0 < offset and 0 < left then
    local at, serr = f:seek("set", offset)
    if at == nil then
      f:close()
      error(failed(ctx, "binary_source_refused",
        "The file given to client.binary.path() cannot be read", serr), 0)
    end
  end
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
-- place or kept: a call left by a coroutine that is never resumed leaves
-- nothing.
local Guard = { __gc = function(self)
  if self.armed then
    os.remove(self.part)
  end
end }


local PART_TAIL = "^" .. string.rep("[0-9a-f]", 16) .. "%.part$"


-- The start of every partial file of a destination, its directory beside it.
local function part_prefix(file)
  local dir, base = string.match(file, "^(.-)([^/\\]*)$")
  return "." .. binary.cut_utf8(base, 232) .. ".", dir
end


-- An open handle shared by a kept partial and the sink that writes it, closed
-- once whoever closes it first.
local function held(f)
  local box = { f = f, open = true }
  box.close = function()
    if box.open then
      box.open = false
      return box.f:close()
    end
    return true
  end
  return box
end


-- The partial a resume token names, opened before any request and checked:
-- this destination's own, a regular file with one name, of the process's
-- user, the same file after it is read, holding exactly the bytes the token
-- binds. Plain Lua opens through a link and states nothing of a handle, so
-- `platform().lstat` judges the name before the open and after the read;
-- without it, only the size and the content are held.
local function resume_part(ctx, file, token)
  local function refused(why)
    return ctx:make_error("binary_resume_invalid", "The resume token does not fit this " ..
      "download: " .. why .. ".")
  end
  local alone = "its partial file is not a file of this download alone"
  local name = token.part
  local prefix, dir = part_prefix(file)
  if type(name) ~= "string" or string.sub(name, 1, #prefix) ~= prefix
      or string.match(string.sub(name, #prefix + 1), PART_TAIL) == nil then
    error(refused("it names no partial file of this destination"), 0)
  end
  local part = dir .. name

  local seen
  if FS.lstat ~= nil then
    seen = FS.lstat(part)
    if seen == nil then
      error(refused("its partial file cannot be opened (ENOENT)"), 0)
    end
    if seen.link then
      error(refused("its partial file cannot be opened (ELOOP)"), 0)
    end
    local me = FS.uid()
    if not seen.file or seen.nlink ~= 1 or (me ~= nil and me ~= seen.uid) then
      error(refused(alone), 0)
    end
  else
    local kind, message = FS.kind(part)
    if kind == nil then
      error(refused("its partial file cannot be opened (" .. errno(message) .. ")"), 0)
    end
    if kind ~= "file" then
      error(refused(alone), 0)
    end
  end

  local f, message = io.open(part, "r+b")
  if f == nil then
    error(refused("its partial file cannot be opened (" .. errno(message) .. ")"), 0)
  end
  local box = held(f)
  local ok, out = pcall(function()
    local size = f:seek("end")
    if size ~= token.offset then
      error(refused("its partial file holds " .. string.format("%d", size or 0) .. " bytes, not " ..
        string.format("%d", token.offset)), 0)
    end
    local hash = sha.new_hash("sha-256")
    f:seek("set", 0)
    local at = 0
    while at < size do
      local chunk = f:read(math.min(CHUNK, size - at))
      if chunk == nil or chunk == "" then
        break
      end
      hash.update(chunk)
      at = at + #chunk
    end
    if at ~= size or sha.base64(hash.copy().raw()) ~= token.sha256 then
      error(refused("its partial file does not hold the bytes it was kept with"), 0)
    end
    if seen ~= nil then
      local now = FS.lstat(part)
      if now == nil or now.link or now.dev ~= seen.dev or now.ino ~= seen.ino then
        error(refused(alone), 0)
      end
    end
    return { part = part, box = box, id = seen, size = size, hash = hash, close = box.close }
  end)
  if not ok then
    pcall(box.close)
    error(out, 0)
  end
  return out
end


-- A temporary file beside the destination, or a kept partial already
-- opened, moved into place whole, removed, or kept for a later resume. A
-- running SHA-256 of what it holds binds a token. See the head of this file
-- for what Lua cannot promise here.
local function sink(ctx, file, opts, kept)
  local part, box, id
  if kept ~= nil then
    part, box, id = kept.part, kept.box, kept.id
  else
    local prefix, dir = part_prefix(file)
    part = dir .. prefix .. random_hex() .. ".part"
    if FS.kind(part) ~= nil then
      error(ctx:make_error("binary_path_refused", "The partial file cannot be created (EEXIST)."), 0)
    end
    local f, message = io.open(part, "wb")
    if f == nil then
      error(failed(ctx, "binary_path_refused", "The partial file cannot be created", message), 0)
    end
    box = held(f)
    id = FS.lstat ~= nil and FS.lstat(part) or nil
  end
  local guard = setmetatable({ part = part, armed = kept == nil }, Guard)
  local hash = kept ~= nil and kept.hash or sha.new_hash("sha-256")
  local position = kept ~= nil and kept.size or 0
  local overwrite = type(opts) == "table" and opts.overwrite == true
  local function writing(reason)
    return failed(ctx, "binary_path_refused", "The download cannot be written", reason)
  end

  -- Only the file this sink wrote is ever moved into place or removed; where
  -- no library tells one file from another, the name is taken as it is.
  local function ours(path)
    if id == nil then
      return FS.lstat == nil
    end
    local now = FS.lstat(path)
    return now ~= nil and now.file and now.dev == id.dev and now.ino == id.ino
  end
  local function replaced()
    return ctx:make_error(kept == nil and "binary_path_refused" or "binary_resume_invalid",
      "The partial file was replaced while it was written.")
  end

  return {
    guard = guard,
    part = string.match(part, "([^/\\]*)$"),
    size = function() return position end,
    -- Lua writes where the handle stands, so each write seeks its own offset.
    -- The seek flushes what the last write left in the buffer, and a flush
    -- that fails has lost those bytes: a failed seek is a failed write.
    write = function(chunk)
      local ok, reason = box.f:seek("set", position)
      if ok then
        ok, reason = box.f:write(chunk)
      end
      if not ok then
        -- Lua cannot cut a file short, so a chunk that fails partway is not
        -- taken back: the position is what the file holds, or the chunk's
        -- end where that cannot be told.
        position = box.f:seek("end") or position + #chunk
        error(writing(reason), 0)
      end
      position = position + #chunk
      hash.update(chunk)
    end,
    -- Lua cannot cut an open file short: the partial is opened again, empty,
    -- once it is still this sink's file.
    truncate = function()
      if not ours(part) then
        error(replaced(), 0)
      end
      box.close()
      local f, reason = io.open(part, "w+b")
      if f == nil then
        error(writing(reason), 0)
      end
      box.f, box.open = f, true
      position = 0
      hash = sha.new_hash("sha-256")
    end,
    sha256 = function() return sha.base64(hash.copy().raw()) end,
    -- The partial's bytes so far, a chunk at a time.
    read = function()
      local at = 0
      return function()
        if position <= at then
          return nil
        end
        box.f:seek("set", at)
        local chunk = box.f:read(math.min(CHUNK, position - at))
        if chunk == nil or chunk == "" then
          return nil
        end
        at = at + #chunk
        return chunk
      end
    end,
    -- False where the flush failed: the bytes the buffer held are lost, and
    -- the partial is left for abort.
    keep = function()
      local ok, flushed = pcall(function() return box.f:flush() end)
      pcall(box.close)
      if not (ok and flushed) then
        return false
      end
      guard.armed = false
      return true
    end,
    commit = function()
      local ok, reason = box.f:flush()
      if ok then
        ok, reason = box.close()
      end
      if not ok then
        error(writing(reason), 0)
      end
      if not ours(part) then
        error(replaced(), 0)
      end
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
      if id ~= nil and not ours(file) then
        os.remove(file)
        error(replaced(), 0)
      end
    end,
    abort = function()
      pcall(box.close)
      if ours(part) then
        os.remove(part)
      end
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
    resumePart = resume_part,
    sink = sink,
  },
}

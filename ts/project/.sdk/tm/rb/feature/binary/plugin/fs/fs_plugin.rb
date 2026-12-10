# ProjectName SDK binary feature: fs plugin
#
# The one part of the SDK that opens a file: a path named in the caller's
# own code is read as a source, and a download is written beside its
# destination, owner-only and created afresh, then moved into place whole.
require 'securerandom'
require 'digest'
require_relative '../../../../utility/binary'

# A local file the caller named in their own code. The only reader of a
# path in the SDK: a string anywhere else is content.
class ProjectNameBinaryPathSource < ProjectNameBinarySourceBase
  CHUNK = 65536
  # A FIFO opens at once, to be refused, rather than waiting for a writer.
  # Ruby on Windows, which has no FIFO, defines NONBLOCK as the write-only
  # access bit, which would open the file unreadable.
  NONBLOCK = defined?(File::NONBLOCK) && (File::NONBLOCK & (File::WRONLY | File::RDWR)).zero? ? File::NONBLOCK : 0

  def initialize(ctx, path, opts = {})
    named = ProjectNameUtilities.binary_opt(opts, "name")
    super({ "name" => named.nil? && path.is_a?(String) ? File.basename(path) : named,
      "type" => ProjectNameUtilities.binary_opt(opts, "type") })
    unless path.is_a?(String) && !path.empty?
      raise ctx.make_error("binary_source_refused", "binary.path() takes the path of a file.")
    end
    stat = begin
      File.stat(path)
    rescue SystemCallError
      raise ctx.make_error("binary_source_refused", "The file given to binary.path() cannot be read.")
    end
    unless stat.file?
      raise ctx.make_error("binary_source_refused", "The path given to binary.path() is not a file.")
    end
    @path = path
    @size = stat.size
    @id = [stat.dev, stat.ino]
    @open = []
  end

  def kind
    "path"
  end

  attr_reader :size

  def replayable
    true
  end

  # The open file is what is checked: a regular file, the one named, of the
  # size it had.
  def open(ctx)
    open_at(ctx, 0)
  end

  # From an offset: the open file is moved there before it is read.
  def open_at(ctx, offset)
    path = @path
    size = @size
    id = @id
    held = @open
    changed = -> { ctx.make_error("binary_source_refused", "The file given to binary.path() " \
      "changed size since it was named.") }
    Enumerator.new do |out|
      file = begin
        File.open(path, File::RDONLY | NONBLOCK | File::BINARY)
      rescue SystemCallError, IOError => e
        raise ProjectNameBinaryFs.failed(ctx, "binary_source_refused",
          "The file given to binary.path() cannot be opened", e)
      end
      held << file
      begin
        stat = file.stat
        unless stat.file? && ProjectNameBinaryFs.same_file?([stat.dev, stat.ino], id)
          raise ctx.make_error("binary_source_refused", "The path given to binary.path() is no " \
            "longer the file it named.")
        end
        raise changed.call if stat.size != size
        file.seek(offset)
        left = size - offset
        while 0 < left
          piece = begin
            file.read([CHUNK, left].min)
          rescue SystemCallError, IOError => e
            raise ProjectNameBinaryFs.failed(ctx, "binary_source_refused",
              "The file given to binary.path() cannot be read", e)
          end
          raise changed.call if piece.nil? || piece.empty?
          left -= piece.bytesize
          out << piece
        end
      ensure
        held.delete(file)
        file.close unless file.closed?
      end
    end
  end

  # A reader left before its end holds its file open: closed here.
  def release
    @open.each { |file| file.close unless file.closed? }
    @open.clear
  end
end

module ProjectNameBinaryFs
  # Where a hard link cannot be made: the rename fallback.
  NO_LINK = [Errno::EPERM, Errno::ENOTSUP, Errno::EOPNOTSUPP, Errno::EXDEV, Errno::ENOSYS,
    Errno::EACCES].freeze

  def self.exists(ctx)
    ctx.make_error("binary_exists", "The destination exists; pass overwrite: true to replace it.")
  end

  # Where the platform reports no inode, any file is the same one. Windows
  # numbers a device one way by name and another by handle, so there the
  # file's own number decides.
  def self.same_file?(a, b)
    return true if a[1].to_i.zero? || b[1].to_i.zero?
    RUBY_PLATFORM.match?(/mswin|mingw/) ? a[1] == b[1] : a == b
  end

  def self.errno(err)
    err.class.name.to_s.split("::").last || "Error"
  end

  # A file system failure as the SDK's own error, named by its errno alone:
  # a platform message holds the path. The cause is kept, unserialised.
  def self.failed(ctx, code, what, err)
    e = ctx.make_error(code, "#{what} (#{errno(err)}).")
    e.failure = err
    e
  end

  # The caller's destination, checked before any request: its directory
  # must be one, and a link, a directory or a special file there is
  # refused; an existing file is kept unless overwrite.
  def self.target(ctx, path, opts)
    unless path.is_a?(String) && !path.empty?
      raise ctx.make_error("binary_path_refused", "save() takes the path of the file to write.")
    end
    file = File.expand_path(path)
    parent = begin
      File.stat(File.dirname(file))
    rescue SystemCallError => e
      raise failed(ctx, "binary_path_refused", "The destination's directory cannot be used", e)
    end
    unless parent.directory?
      raise ctx.make_error("binary_path_refused", "The destination's directory is not a directory.")
    end
    stat = begin
      File.lstat(file)
    rescue Errno::ENOENT
      return file
    rescue SystemCallError => e
      raise ctx.make_error("binary_path_refused", "The destination cannot be inspected (#{errno(e)}).")
    end
    unless stat.file? && !stat.symlink?
      what = stat.symlink? ? "link" : stat.directory? ? "directory" : "special file"
      raise ctx.make_error("binary_path_refused", "The destination is a #{what}, which a download never writes through.")
    end
    overwrite = opts.is_a?(Hash) && (opts["overwrite"] == true || opts[:overwrite] == true)
    raise exists(ctx) unless overwrite
    file
  end

  def self.directory(ctx, dir)
    real = File.realpath(dir.to_s)
    return real if File.directory?(real)
    raise ctx.make_error("binary_path_refused", "save_into() takes an existing directory.")
  rescue SystemCallError, ArgumentError
    raise ctx.make_error("binary_path_refused", "save_into() takes an existing directory.")
  end

  # A name joined to the directory, which the result must stay inside.
  def self.inside(ctx, dir, name)
    file = File.expand_path(name, dir)
    unless File.dirname(file) == dir && File.basename(file) == name
      raise ctx.make_error("binary_path_refused", "The file name does not stay inside the directory.")
    end
    file
  end

  # Where the platform has no such flag, a partial's content hash and the
  # name held to the opened file are what bind it.
  NOFOLLOW = defined?(File::NOFOLLOW) ? File::NOFOLLOW : 0
  # What follows a destination's prefix in the name of its partial.
  PART_TAIL = /\A[0-9a-f]{16}\.part\z/
  CHUNK = 65536

  # The start of every partial of a destination.
  def self.part_prefix(file)
    ".#{ProjectNameUtilities.cut_utf8(File.basename(file), 232)}."
  end

  def self.part_name(file)
    File.join(File.dirname(file), "#{part_prefix(file)}#{SecureRandom.hex(8)}.part")
  end

  def self.closer(handle)
    -> { handle.close unless handle.closed? }
  end

  def self.file_id(stat)
    [stat.dev, stat.ino]
  end

  # The partial a resume token names, opened before any request and checked
  # on the open handle: this destination's own, never through a link, a
  # regular file with one name, of the process's user, holding exactly the
  # bytes the token binds. Everything after uses the handle.
  def self.resume_part(ctx, file, token)
    refused = ->(why) { ctx.make_error("binary_resume_invalid", "The resume token does not fit this download: #{why}.") }
    name = token["part"]
    prefix = part_prefix(file)
    unless name.is_a?(String) && name.start_with?(prefix) && name[prefix.length..-1].match?(PART_TAIL)
      raise refused.call("it names no partial file of this destination")
    end
    part = File.join(File.dirname(file), name)
    handle = begin
      File.open(part, File::RDWR | NOFOLLOW | File::BINARY)
    rescue SystemCallError, IOError => e
      raise refused.call("its partial file cannot be opened (#{errno(e)})")
    end
    close = closer(handle)
    begin
      stat = handle.stat
      uid = Process.respond_to?(:uid) ? Process.uid : nil
      if !stat.file? || stat.nlink != 1 || (!uid.nil? && uid != stat.uid)
        raise refused.call("its partial file is not a file of this download alone")
      end
      # Where the open cannot refuse a link, the name is held to the file
      # that was opened.
      named = File.lstat(part) rescue nil
      if named.nil? || named.symlink? || !same_file?(file_id(named), file_id(stat))
        raise refused.call("its partial file is not a file of this download alone")
      end
      if stat.size != token["offset"]
        raise refused.call("its partial file holds #{stat.size} bytes, not #{token['offset']}")
      end
      hash = Digest::SHA256.new
      at = 0
      while at < stat.size
        piece = begin
          handle.pread([CHUNK, stat.size - at].min, at)
        rescue EOFError
          break
        end
        hash.update(piece)
        at += piece.bytesize
      end
      if [hash.digest].pack("m0") != token["sha256"]
        raise refused.call("its partial file does not hold the bytes it was kept with")
      end
      { "part" => part, "handle" => handle, "id" => file_id(stat), "size" => stat.size, "hash" => hash,
        "close" => close }
    rescue StandardError
      close.call rescue nil
      raise
    end
  end

  # A temporary file beside the destination, owner-only and created afresh,
  # or a kept partial already opened, moved into place whole or removed, or
  # kept for a later resume. A running SHA-256 of what it holds binds a token.
  # Exclusive creation never follows a link at the part's name; where the
  # platform has no file modes the mode is ignored and exclusivity stays.
  def self.sink(ctx, file, opts, kept = nil)
    overwrite = opts.is_a?(Hash) && (opts["overwrite"] == true || opts[:overwrite] == true)
    part = kept.nil? ? part_name(file) : kept["part"]
    handle = if kept.nil?
               begin
                 File.open(part, File::RDWR | File::CREAT | File::EXCL | File::BINARY, 0o600)
               rescue SystemCallError, IOError => e
                 raise failed(ctx, "binary_path_refused", "The partial file cannot be created", e)
               end
             else
               kept["handle"]
             end
    close = kept.nil? ? closer(handle) : kept["close"]
    id = begin
      kept.nil? ? file_id(handle.stat) : kept["id"]
    rescue SystemCallError, IOError => e
      close.call rescue nil
      File.unlink(part) rescue nil
      raise failed(ctx, "binary_path_refused", "The partial file cannot be created", e)
    end
    hash = kept.nil? ? Digest::SHA256.new : kept["hash"]
    position = kept.nil? ? 0 : kept["size"]
    placing = ->(e) { failed(ctx, "binary_path_refused", "The download cannot be moved into place", e) }
    writing = ->(e) { failed(ctx, "binary_path_refused", "The download cannot be written", e) }

    # Only the file this sink wrote is ever moved into place or removed.
    ours = lambda do |path|
      now = File.lstat(path) rescue nil
      !now.nil? && now.file? && !now.symlink? && same_file?(file_id(now), id)
    end
    replaced = -> { ctx.make_error(kept.nil? ? "binary_path_refused" : "binary_resume_invalid",
      "The partial file was replaced while it was written.") }

    move = lambda do
      if overwrite
        stat = File.lstat(file) rescue nil
        if !stat.nil? && (stat.symlink? || !stat.file?)
          raise ctx.make_error("binary_path_refused", "The destination became a link or a directory.")
        end
        begin
          File.rename(part, file)
        rescue SystemCallError => e
          raise placing.call(e)
        end
        next
      end
      begin
        File.link(part, file)
      rescue Errno::EEXIST
        raise exists(ctx)
      rescue *NO_LINK
        raise exists(ctx) unless (File.lstat(file) rescue nil).nil?
        begin
          File.rename(part, file)
        rescue SystemCallError => e
          raise placing.call(e)
        end
        next
      rescue SystemCallError => e
        raise placing.call(e)
      end
      File.unlink(part) rescue nil
    end

    place = lambda do
      raise replaced.call unless ours.call(part)
      move.call
      unless ours.call(file)
        File.unlink(file) rescue nil
        raise replaced.call
      end
    end

    {
      "part" => File.basename(part),
      "size" => -> { position },
      "write" => lambda do |chunk|
        start = position
        at = 0
        while at < chunk.bytesize
          begin
            wrote = handle.pwrite(at.zero? ? chunk : chunk.byteslice(at..), position)
          rescue SystemCallError, IOError => e
            # A chunk is kept whole or not at all; a partial that cannot be cut
            # back keeps the position of what it holds.
            if start < position
              begin
                handle.truncate(start)
                position = start
              rescue SystemCallError, IOError
                nil
              end
            end
            raise writing.call(e)
          end
          at += wrote
          position += wrote
        end
        hash.update(chunk)
      end,
      "truncate" => lambda do
        handle.truncate(0)
        position = 0
        hash = Digest::SHA256.new
      end,
      "sha256" => -> { [hash.digest].pack("m0") },
      # The partial's bytes so far, for a digest carried over from a token.
      "read" => lambda do
        Enumerator.new do |out|
          at = 0
          while at < position
            piece = begin
              handle.pread([CHUNK, position - at].min, at)
            rescue EOFError
              break
            end
            at += piece.bytesize
            out << piece
          end
        end
      end,
      "keep" => lambda do
        handle.fsync rescue nil
        close.call rescue nil
      end,
      "commit" => lambda do
        begin
          handle.fsync
          close.call
        rescue SystemCallError, IOError => e
          raise writing.call(e)
        end
        place.call
      end,
      "abort" => lambda do
        close.call rescue nil
        File.unlink(part) if ours.call(part)
      rescue SystemCallError
        nil
      end,
    }
  end
end

ProjectNameBinaryFsPlugin = {
  "name" => "fs",
  "source" => ->(ctx, path, opts) { ProjectNameBinaryPathSource.new(ctx, path, opts) },
  "target" => ->(ctx, path, opts) { ProjectNameBinaryFs.target(ctx, path, opts) },
  "directory" => ->(ctx, dir) { ProjectNameBinaryFs.directory(ctx, dir) },
  "inside" => ->(ctx, dir, name) { ProjectNameBinaryFs.inside(ctx, dir, name) },
  "resume_part" => ->(ctx, file, token) { ProjectNameBinaryFs.resume_part(ctx, file, token) },
  "sink" => ->(ctx, file, opts, kept = nil) { ProjectNameBinaryFs.sink(ctx, file, opts, kept) },
}.freeze

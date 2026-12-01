# ProjectName SDK binary feature: fs plugin
#
# The one part of the SDK that opens a file: a path named in the caller's
# own code is read as a source, and a download is written beside its
# destination, owner-only and created afresh, then moved into place whole.
require 'securerandom'
require_relative '../../../../utility/binary_utility'

# A local file the caller named in their own code. The only reader of a
# path in the SDK: a string anywhere else is content.
class ProjectNameBinaryPathSource < ProjectNameBinarySourceBase
  CHUNK = 65536
  # A FIFO opens at once, to be refused, rather than waiting for a writer.
  NONBLOCK = defined?(File::NONBLOCK) ? File::NONBLOCK : 0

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
        left = size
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

  # Where the platform reports no inode, any file is the same one.
  def self.same_file?(a, b)
    a[1].to_i.zero? || b[1].to_i.zero? || a == b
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

  def self.part_name(file)
    File.join(File.dirname(file),
      ".#{ProjectNameUtilities.cut_utf8(File.basename(file), 232)}.#{SecureRandom.hex(8)}.part")
  end

  # Exclusive creation never follows a link at the part's name, and creates
  # it owner-only. Where the platform has no file modes the mode is ignored
  # and exclusivity stays.
  def self.sink(ctx, file, opts)
    overwrite = opts.is_a?(Hash) && (opts["overwrite"] == true || opts[:overwrite] == true)
    part = part_name(file)
    handle = begin
      File.open(part, File::WRONLY | File::CREAT | File::EXCL | File::BINARY, 0o600)
    rescue SystemCallError, IOError => e
      raise failed(ctx, "binary_path_refused", "The partial file cannot be created", e)
    end
    placing = ->(e) { failed(ctx, "binary_path_refused", "The download cannot be moved into place", e) }
    writing = ->(e) { failed(ctx, "binary_path_refused", "The download cannot be written", e) }

    place = lambda do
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

    {
      "write" => lambda do |chunk|
        handle.write(chunk)
      rescue SystemCallError, IOError => e
        raise writing.call(e)
      end,
      "commit" => lambda do
        begin
          handle.flush
          handle.fsync
          handle.close
        rescue SystemCallError, IOError => e
          raise writing.call(e)
        end
        place.call
      end,
      "abort" => lambda do
        handle.close unless handle.closed?
        File.unlink(part) if File.exist?(part)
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
  "sink" => ->(ctx, file, opts) { ProjectNameBinaryFs.sink(ctx, file, opts) },
}.freeze

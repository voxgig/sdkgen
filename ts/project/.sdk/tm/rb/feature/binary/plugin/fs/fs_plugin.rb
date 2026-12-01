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
    unless stat.file? && File.readable?(path)
      raise ctx.make_error("binary_source_refused", "The path given to binary.path() is not a readable file.")
    end
    @path = path
    @size = stat.size
  end

  def kind
    "path"
  end

  attr_reader :size

  def replayable
    true
  end

  def open(ctx)
    path = @path
    size = @size
    changed = -> { ctx.make_error("binary_source_refused", "The file given to binary.path() " \
      "changed size since it was named.") }
    Enumerator.new do |out|
      File.open(path, "rb") do |file|
        raise changed.call if file.stat.size != size
        left = size
        while 0 < left
          piece = file.read([CHUNK, left].min)
          raise changed.call if piece.nil? || piece.empty?
          left -= piece.bytesize
          out << piece
        end
      end
    end
  end
end

module ProjectNameBinaryFs
  # Where a hard link cannot be made: the rename fallback.
  NO_LINK = [Errno::EPERM, Errno::ENOTSUP, Errno::EOPNOTSUPP, Errno::EXDEV, Errno::ENOSYS,
    Errno::EACCES].freeze

  def self.exists(ctx)
    ctx.make_error("binary_exists", "The destination exists; pass overwrite: true to replace it.")
  end

  # The caller's destination, checked before any request: a link, a
  # directory or a special file there is refused, and an existing file is
  # kept unless overwrite.
  def self.target(ctx, path, opts)
    unless path.is_a?(String) && !path.empty?
      raise ctx.make_error("binary_path_refused", "save() takes the path of the file to write.")
    end
    file = File.expand_path(path)
    stat = begin
      File.lstat(file)
    rescue Errno::ENOENT
      return file
    rescue SystemCallError => e
      raise ctx.make_error("binary_path_refused", "The destination cannot be inspected (#{e.class.name.split('::').last}).")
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
    File.join(File.dirname(file), ".#{cut_utf8(File.basename(file), 232)}.#{SecureRandom.hex(8)}.part")
  end

  # The longest prefix of text within max bytes, never inside a character.
  def self.cut_utf8(text, max)
    return text if text.bytesize <= max
    cut = max
    cut -= 1 while 0 < cut && 0x80 == (text.getbyte(cut) & 0xC0)
    text.byteslice(0, cut)
  end

  # Exclusive creation never follows a link at the part's name. Where the
  # platform has no file modes the mode is ignored and exclusivity stays.
  def self.sink(ctx, file, opts)
    overwrite = opts.is_a?(Hash) && (opts["overwrite"] == true || opts[:overwrite] == true)
    part = part_name(file)
    handle = File.open(part, File::WRONLY | File::CREAT | File::EXCL | File::BINARY, 0o600)

    place = lambda do
      if overwrite
        stat = File.lstat(file) rescue nil
        if !stat.nil? && (stat.symlink? || !stat.file?)
          raise ctx.make_error("binary_path_refused", "The destination became a link or a directory.")
        end
        File.rename(part, file)
        next
      end
      begin
        File.link(part, file)
      rescue Errno::EEXIST
        raise exists(ctx)
      rescue *NO_LINK
        raise exists(ctx) unless (File.lstat(file) rescue nil).nil?
        File.rename(part, file)
        next
      end
      File.unlink(part)
    end

    {
      "write" => ->(chunk) { handle.write(chunk) },
      "commit" => lambda do
        handle.flush
        handle.fsync
        handle.close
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

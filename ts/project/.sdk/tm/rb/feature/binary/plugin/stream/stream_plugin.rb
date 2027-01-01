# ProjectName SDK binary feature: stream plugin
require_relative '../../../../utility/binary'

# Content read as it is sent, once: an Enumerable of byte or text chunks, or
# an IO. It is never buffered to be sent again.
class ProjectNameBinaryStreamSource < ProjectNameBinarySourceBase
  CHUNK = 65536

  def initialize(ctx, stream, opts = {})
    super(opts)
    unless !stream.is_a?(String) && (stream.respond_to?(:each) || stream.respond_to?(:read))
      raise ctx.make_error("binary_source_refused", "binary.stream() takes an Enumerable of " \
        "chunks or an IO.")
    end
    size = ProjectNameUtilities.binary_opt(opts, "size")
    unless size.nil? || (size.is_a?(Integer) && 0 <= size)
      raise ctx.make_error("binary_source_refused", "The size given to binary.stream() is not " \
        "a whole number of bytes.")
    end
    @stream = stream
    @size = size
    @spent = false
    @ended = false
  end

  def kind
    "stream"
  end

  # A request that ended before this source was read to its end closes the
  # caller's stream.
  def release
    return if @ended
    @ended = true
    @stream.close if @stream.respond_to?(:close)
  rescue StandardError
    nil
  end

  attr_reader :size

  def replayable
    false
  end

  def spent
    @spent
  end

  def open(ctx)
    open_at(ctx, 0)
  end

  # From an offset, the bytes before it are read and dropped: a stream
  # cannot seek, and is read once either way.
  def open_at(ctx, offset)
    if @spent
      raise ctx.make_error("binary_source_spent", "A stream source is read once, and this one " \
        "has been: build a new one to send it again.")
    end
    @spent = true
    stream = @stream
    size = @size
    Enumerator.new do |out|
      count = 0
      last = nil
      take = lambda do |chunk|
        bytes = ProjectNameUtilities.to_bytes(chunk)
        count += bytes.bytesize
        if !size.nil? && size < count
          raise ctx.make_error("binary_source_refused", "A stream source gave more than the " \
            "#{size} bytes it declared.")
        end
        skip = [0, offset - (count - bytes.bytesize)].max
        next unless offset.zero? || skip < bytes.bytesize
        rest = skip.zero? ? bytes : bytes.byteslice(skip..)
        # A request is whole with the bytes declared, so the last go once the
        # source has ended.
        if count == size
          last = last.nil? ? rest : last + rest
        else
          out << rest
        end
      end
      begin
        opened = ProjectNameUtilities.pathname?(stream)
        # Kept as the source's own stream, so that release closes it.
        stream = @stream = stream.open("rb") if opened
        if stream.respond_to?(:read) && !stream.is_a?(Enumerator)
          while (piece = stream.read(CHUNK)) && !piece.empty?
            take.call(piece)
          end
        else
          stream.each { |chunk| take.call(chunk) }
        end
        stream.close if opened
      rescue ProjectNameError
        raise
      rescue StandardError => e
        failed = ctx.make_error("binary_source_refused", "The stream source failed while it was " \
          "sent (#{e.class.name.to_s.split('::').last}).")
        failed.failure = e
        raise failed
      end
      out << last unless last.nil?
      @ended = true
      if !size.nil? && count != size
        raise ctx.make_error("binary_source_refused", "A stream source gave #{count} of the " \
          "#{size} bytes it declared.")
      end
    end
  end
end

# A download as it arrives, one chunk in memory. Its last read verifies the
# length and the digest; it does not resume.
class ProjectNameBinaryReadStream
  include Enumerable

  def initialize(chunks, transfer)
    @chunks = chunks
    @transfer = transfer
    @taken = false
  end

  def info
    @transfer["info"]
  end

  def each(&block)
    return enum_for(:each) if block.nil?
    return if @taken
    @taken = true
    @chunks.each(&block)
    @transfer["tick"].call(true)
  end

  def cancel
    @taken = true
    cancel = @transfer["cancel"]
    cancel.call if cancel.respond_to?(:call)
  end

  alias close cancel
end

# Where pipe() writes: an IO, which stays the caller's to close, or a
# callable given each chunk.
ProjectNameBinaryStreamPlugin = {
  "name" => "stream",
  "source" => ->(ctx, stream, opts) { ProjectNameBinaryStreamSource.new(ctx, stream, opts) },
  "readable" => ->(chunks, transfer) { ProjectNameBinaryReadStream.new(chunks, transfer) },
  "sink" => lambda do |ctx, target|
    if target.respond_to?(:write) && !target.is_a?(Proc)
      next {
        "write" => ->(chunk) { target.write(chunk) },
        "commit" => -> { target.flush if target.respond_to?(:flush) },
        "abort" => -> {},
      }
    end
    if target.respond_to?(:call)
      next { "write" => ->(chunk) { target.call(chunk) }, "commit" => -> {}, "abort" => -> {} }
    end
    raise ctx.make_error("binary_sink_required", "pipe() takes an IO or a callable.")
  end,
}.freeze

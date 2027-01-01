package JAVAPACKAGE.feature.binary.plugin.stream;

import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.io.UncheckedIOException;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.util.Iterator;
import java.util.Map;
import java.util.function.Consumer;

import JAVAPACKAGE.core.BinarySourceBase;
import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.feature.BinaryFeature;

/** The binary feature's stream plugin: stream sources, stream() readers, pipe() sinks. */
@SuppressWarnings({"unchecked"})
public final class StreamPlugin implements BinaryFeature.Streams {

  public static final StreamPlugin PLUGIN = new StreamPlugin();

  private StreamPlugin() {}

  @Override
  public String name() {
    return "stream";
  }

  @Override
  public BinarySourceBase source(Context ctx, Object stream, Map<String, Object> opts) {
    return new BinaryStreamSource(ctx, stream, opts);
  }

  @Override
  public InputStream readable(InputStream chunks, Map<String, Object> transfer) {
    return new BinaryReadStream(chunks, transfer);
  }

  // Where pipe() writes: an OutputStream, or a Consumer called per chunk.
  @Override
  public BinaryFeature.Sink sink(Context ctx, Object target) {
    if (target instanceof OutputStream) {
      OutputStream out = (OutputStream) target;
      return new BinaryFeature.Sink() {
        public void write(byte[] buf, int off, int len) {
          try {
            out.write(buf, off, len);
          }
          catch (IOException err) {
            throw new UncheckedIOException(err);
          }
        }

        public void commit() {
          try {
            out.flush();
          }
          catch (IOException err) {
            throw new UncheckedIOException(err);
          }
        }

        public void abort() {}
      };
    }
    if (target instanceof Consumer) {
      Consumer<byte[]> each = (Consumer<byte[]>) target;
      return new BinaryFeature.Sink() {
        public void write(byte[] buf, int off, int len) {
          byte[] chunk = new byte[len];
          System.arraycopy(buf, off, chunk, 0, len);
          each.accept(chunk);
        }

        public void commit() {}

        public void abort() {}
      };
    }
    throw ctx.makeError("binary_sink_required",
        "pipe() takes an OutputStream or a Consumer of byte[].");
  }

  /**
   * Content read as it is sent, once: an InputStream, or an Iterable or
   * Iterator of byte[], ByteBuffer or String. It is never buffered to be
   * sent again.
   */
  public static final class BinaryStreamSource extends BinarySourceBase {

    private final Object stream;
    private final long size;
    private volatile boolean spent = false;

    BinaryStreamSource(Context ctx, Object stream, Map<String, Object> opts) {
      super("stream", opts != null && opts.get("name") instanceof String
          ? (String) opts.get("name") : null,
          opts != null && opts.get("type") instanceof String ? (String) opts.get("type") : null);
      if (!(stream instanceof InputStream || stream instanceof Iterable
          || stream instanceof Iterator)) {
        throw ctx.makeError("binary_source_refused", "binary.stream() takes an InputStream, "
            + "or an Iterable or Iterator of bytes.");
      }
      Object given = opts == null ? null : opts.get("size");
      if (given != null && !((given instanceof Integer || given instanceof Long)
          && 0 <= ((Number) given).longValue())) {
        throw ctx.makeError("binary_source_refused", "The size given to binary.stream() is not "
            + "a whole number of bytes.");
      }
      this.stream = stream;
      this.size = given == null ? -1 : ((Number) given).longValue();
    }

    @Override
    public long size() {
      return this.size;
    }

    @Override
    public boolean replayable() {
      return false;
    }

    @Override
    public boolean spent() {
      return this.spent;
    }

    // The caller's stream is closed when its request ends, read or not.
    @Override
    public void release() {
      Object given = this.stream;
      if (given instanceof AutoCloseable) {
        try {
          ((AutoCloseable) given).close();
        }
        catch (Exception err) {
          // Released as far as it can be.
        }
      }
    }

    @Override
    public InputStream open(Context ctx) {
      if (this.spent) {
        throw ctx.makeError("binary_source_spent", "A stream source is read once, and this one "
            + "has been: build a new one to send it again.");
      }
      this.spent = true;
      InputStream in = this.stream instanceof InputStream ? (InputStream) this.stream
          : chunked(this.stream instanceof Iterable ? ((Iterable<Object>) this.stream).iterator()
              : (Iterator<Object>) this.stream);
      long declared = this.size;

      return new InputStream() {
        private long count = 0;
        private boolean ended = false;

        @Override
        public int read() throws IOException {
          byte[] one = new byte[1];
          int n = read(one, 0, 1);
          return n < 0 ? -1 : one[0] & 0xff;
        }

        @Override
        public int read(byte[] buf, int off, int len) throws IOException {
          int n = this.ended ? -1 : pull(buf, off, len);
          if (n < 0) {
            if (0 <= declared && this.count != declared) {
              throw ctx.makeError("binary_source_refused", "A stream source gave " + this.count
                  + " of the " + declared + " bytes it declared.");
            }
            return -1;
          }
          this.count += n;
          // A request is whole with the bytes declared, so the last go once the source has ended.
          if (0 < n && this.count == declared) {
            int more = pull(new byte[1], 0, 1);
            this.ended = more < 0;
            this.count += Math.max(0, more);
          }
          if (0 <= declared && declared < this.count) {
            throw ctx.makeError("binary_source_refused", "A stream source gave more than the "
                + declared + " bytes it declared.");
          }
          return n;
        }

        private int pull(byte[] buf, int off, int len) {
          try {
            return in.read(buf, off, len);
          }
          catch (JAVAPACKAGE.core.SdkError err) {
            throw err;
          }
          catch (IOException | RuntimeException err) {
            // The caller's own text is not repeated, nor kept as a printed cause.
            throw ctx.makeError("binary_source_refused", "The stream source failed while it was "
                + "sent (" + err.getClass().getSimpleName() + ").");
          }
        }

        @Override
        public void close() throws IOException {
          in.close();
        }
      };
    }
  }

  private static InputStream chunked(Iterator<Object> chunks) {
    return new InputStream() {
      private InputStream current = InputStream.nullInputStream();

      @Override
      public int read() throws IOException {
        byte[] one = new byte[1];
        int n = read(one, 0, 1);
        return n < 0 ? -1 : one[0] & 0xff;
      }

      @Override
      public int read(byte[] buf, int off, int len) throws IOException {
        for (;;) {
          int n = this.current.read(buf, off, len);
          if (0 <= n) {
            return n;
          }
          if (!chunks.hasNext()) {
            return -1;
          }
          Object chunk = chunks.next();
          this.current = new ByteArrayInputStream(chunk instanceof byte[] ? (byte[]) chunk
              : chunk instanceof ByteBuffer ? bytesOf((ByteBuffer) chunk)
              : String.valueOf(chunk).getBytes(StandardCharsets.UTF_8));
        }
      }
    };
  }

  private static byte[] bytesOf(ByteBuffer given) {
    ByteBuffer buf = given.duplicate();
    byte[] out = new byte[buf.remaining()];
    buf.get(out);
    return out;
  }

  /**
   * A download as it arrives, one chunk in memory. Its last read verifies
   * the length and the digest; it does not resume.
   */
  public static final class BinaryReadStream extends InputStream {

    private final InputStream chunks;
    private final Map<String, Object> transfer;
    private boolean ended = false;

    BinaryReadStream(InputStream chunks, Map<String, Object> transfer) {
      this.chunks = chunks;
      this.transfer = transfer;
    }

    /** What the server said of this download, at its headers. */
    public Map<String, Object> info() {
      return (Map<String, Object>) this.transfer.get("info");
    }

    public void cancel() {
      this.ended = true;
      try {
        this.chunks.close();
      }
      catch (IOException err) {
        // Nothing more is read from it either way.
      }
    }

    @Override
    public int read() throws IOException {
      byte[] one = new byte[1];
      int n = read(one, 0, 1);
      return n < 0 ? -1 : one[0] & 0xff;
    }

    @Override
    public int read(byte[] buf, int off, int len) throws IOException {
      if (this.ended) {
        return -1;
      }
      int n = this.chunks.read(buf, off, len);
      if (n < 0) {
        this.ended = true;
        Object tick = this.transfer.get("tick");
        if (tick instanceof Consumer) {
          ((Consumer<Boolean>) tick).accept(true);
        }
      }
      return n;
    }

    @Override
    public void close() {
      cancel();
    }
  }
}

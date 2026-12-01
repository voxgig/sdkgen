package JAVAPACKAGE.utility;

import java.io.IOException;
import java.io.InputStream;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.function.Consumer;

import JAVAPACKAGE.core.BinarySourceBase;
import JAVAPACKAGE.core.Context;

/**
 * A body that streams from its sources, read part by part per attempt. Only
 * a source of the binary feature's plugins makes one.
 */
public final class BodyPlan {

  // Literal bytes and sources, in wire order.
  public final List<Object> parts;
  public final String type;

  // What a source threw while the transport read it, which the transport
  // reports as its own failure.
  public volatile RuntimeException failure;

  public BodyPlan(List<Object> parts, String type) {
    this.parts = parts;
    this.type = type;
  }

  /** The sum of the parts' sizes, or -1 when one is not known. */
  public long size() {
    long size = 0;
    for (Object part : this.parts) {
      long n = part instanceof BinarySourceBase ? ((BinarySourceBase) part).size()
          : ((byte[]) part).length;
      if (n < 0) {
        return -1;
      }
      size += n;
    }
    return size;
  }

  public boolean replayable() {
    return this.parts.stream()
        .allMatch((part) -> !(part instanceof BinarySourceBase)
            || ((BinarySourceBase) part).replayable());
  }

  public boolean spent() {
    return this.parts.stream()
        .anyMatch((part) -> part instanceof BinarySourceBase && ((BinarySourceBase) part).spent());
  }

  /** One attempt's body, at constant memory, counted into the transfer. */
  @SuppressWarnings("unchecked")
  public InputStream open(Context ctx) {
    Map<String, Object> transfer = ctx == null ? null : ctx.transfer;
    if (transfer != null) {
      Object attempt = transfer.get("attempt");
      transfer.put("attempt", (attempt instanceof Number ? ((Number) attempt).intValue() : 0) + 1);
      transfer.put("count", 0L);
    }
    Object tick = transfer == null ? null : transfer.get("tick");
    Consumer<Boolean> ticker = tick instanceof Consumer ? (Consumer<Boolean>) tick : null;
    BodyPlan plan = this;

    return new InputStream() {
      private int at = 0;
      private InputStream reader;

      private InputStream current() {
        while (this.reader == null && this.at < plan.parts.size()) {
          Object part = plan.parts.get(this.at++);
          if (part instanceof BinarySourceBase) {
            this.reader = ((BinarySourceBase) part).open(ctx);
          }
          else if (0 < ((byte[]) part).length) {
            this.reader = new java.io.ByteArrayInputStream((byte[]) part);
          }
        }
        return this.reader;
      }

      private void counted(int n) {
        if (transfer != null && 0 < n) {
          transfer.put("count", ((Number) transfer.get("count")).longValue() + n);
          if (ticker != null) {
            ticker.accept(false);
          }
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
        try {
          for (InputStream in = current(); in != null; in = current()) {
            int n = in.read(buf, off, len);
            if (0 <= n) {
              counted(n);
              return n;
            }
            in.close();
            this.reader = null;
          }
          return -1;
        }
        catch (RuntimeException err) {
          plan.failure = err;
          throw new IOException(err.getMessage(), err);
        }
        catch (IOException err) {
          plan.failure = err.getCause() instanceof RuntimeException
              ? (RuntimeException) err.getCause()
              : new java.io.UncheckedIOException(err.getMessage(), err);
          throw err;
        }
      }

      @Override
      public void close() throws IOException {
        if (this.reader != null) {
          this.reader.close();
          this.reader = null;
        }
      }
    };
  }

  public Map<String, Object> describe() {
    Map<String, Object> desc = new LinkedHashMap<>();
    desc.put("binary$", "stream");
    long size = size();
    if (0 <= size) {
      desc.put("size", size <= Integer.MAX_VALUE ? (Object) (int) size : (Object) size);
    }
    if (this.type != null) {
      desc.put("type", this.type);
    }
    return desc;
  }

  @Override
  public String toString() {
    return describe().toString();
  }
}

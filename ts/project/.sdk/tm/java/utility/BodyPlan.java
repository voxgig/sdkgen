package JAVAPACKAGE.utility;

import java.io.IOException;
import java.io.InputStream;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.Future;
import java.util.function.Consumer;

import JAVAPACKAGE.core.BinarySourceBase;
import JAVAPACKAGE.core.Context;

/**
 * A body that streams from its sources, read part by part per attempt. Only
 * a source of the binary feature's plugins makes one.
 */
public final class BodyPlan {

  /**
   * A transfer's progress counter. Its report is due in two steps: the numbers
   * are taken at once, and running it calls the caller.
   */
  public interface Tick extends Consumer<Boolean> {
    Runnable due(boolean last);

    @Override
    default void accept(Boolean last) {
      due(Boolean.TRUE.equals(last)).run();
    }
  }

  // Literal bytes and sources, in wire order.
  public final List<Object> parts;
  public final String type;

  // What a source threw while the transport read it, which the transport
  // reports as its own failure.
  public volatile RuntimeException failure;

  // The attempt whose reads count: one that lands after its request is over
  // changes nothing.
  private int attempt = 0;

  // Every reader an attempt opened, closed when the request ends.
  private final List<InputStream> readers = new java.util.concurrent.CopyOnWriteArrayList<>();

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
  public synchronized InputStream open(Context ctx) {
    int attempt = ++this.attempt;
    Map<String, Object> transfer = ctx == null ? null : ctx.transfer;
    if (transfer != null) {
      Object before = transfer.get("attempt");
      transfer.put("attempt", (before instanceof Number ? ((Number) before).intValue() : 0) + 1);
      transfer.put("count", 0L);
    }
    Object tick = transfer == null ? null : transfer.get("tick");
    BodyPlan plan = this;

    InputStream body = new InputStream() {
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
        Runnable report = null;
        synchronized (plan) {
          if (transfer != null && 0 < n && attempt == plan.attempt) {
            transfer.put("count", ((Number) transfer.get("count")).longValue() + n);
            report = tick instanceof Tick ? ((Tick) tick).due(false) : null;
          }
        }
        // The caller's callback runs outside the lock: one that waits never
        // holds up the call.
        if (report != null) {
          report.run();
        }
      }

      private void failed(RuntimeException err) {
        synchronized (plan) {
          if (attempt == plan.attempt) {
            plan.failure = err;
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
          failed(err);
          throw new IOException(err.getMessage(), err);
        }
        catch (IOException err) {
          failed(err.getCause() instanceof RuntimeException
              ? (RuntimeException) err.getCause()
              : new java.io.UncheckedIOException(err.getMessage(), err));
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
    this.readers.add(body);
    return body;
  }

  /**
   * A request that declares no bytes is whole with its headers, so what its
   * sources give is seen before they go.
   */
  public void checkEmpty(Context ctx, InputStream body, Future<?> signal) {
    if (0 != size()) {
      return;
    }
    CompletableFuture<Integer> seen = new CompletableFuture<>();
    Thread reading = new Thread(() -> {
      try {
        seen.complete(body.read());
      }
      catch (Throwable err) {
        seen.completeExceptionally(err);
      }
    });
    reading.setDaemon(true);
    reading.start();
    try {
      Fetcher.awaitUntil(seen, signal);
    }
    catch (Exception err) {
      throw this.failure != null ? this.failure
          : ctx.makeError("request_aborted", "request aborted");
    }
  }

  /** The request has ended: every reader it opened is closed, every source released. */
  public void release() {
    synchronized (this) {
      this.attempt++;
    }
    for (InputStream reader : this.readers) {
      try {
        reader.close();
      }
      catch (IOException | RuntimeException err) {
        // Nothing more is read from it either way.
      }
    }
    this.readers.clear();
    for (Object part : this.parts) {
      if (part instanceof BinarySourceBase) {
        try {
          ((BinarySourceBase) part).release();
        }
        catch (RuntimeException err) {
          // Released as far as it can be.
        }
      }
    }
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

package JAVAPACKAGE.core;

import java.io.InputStream;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * What every source answers: its size when known, whether it can be read
 * again for another attempt, and a fresh reader of its content. A source
 * serialised anywhere is described, never copied, and never names a path.
 */
public abstract class BinarySourceBase {

  public final String kind;
  public final String name;
  public final String type;

  protected BinarySourceBase(String kind, String name, String type) {
    this.kind = kind;
    this.name = name;
    this.type = type == null || type.isEmpty() ? null : type;
  }

  /** The size in bytes, or -1 when it is not known. */
  public abstract long size();

  public abstract boolean replayable();

  // A source that is not replayable and has been read.
  public boolean spent() {
    return false;
  }

  /** A fresh reader of the content, for one attempt. */
  public abstract InputStream open(Context ctx);

  /**
   * A fresh reader of the content from an offset, for one attempt. This
   * reads the bytes before it and drops them; a source that can seek says so.
   */
  public InputStream openAt(Context ctx, long offset) {
    InputStream in = open(ctx);
    try {
      byte[] buf = new byte[8192];
      for (long left = offset; 0 < left; ) {
        int n = in.read(buf, 0, (int) Math.min(buf.length, left));
        if (n < 0) {
          break;
        }
        left -= n;
      }
    }
    catch (java.io.IOException err) {
      throw ctx.makeError("binary_source_refused", "The source could not be read to the "
          + "offset " + offset + ".");
    }
    return in;
  }

  /** Lets go of what the source holds once its request has ended. */
  public void release() {}

  public Map<String, Object> describe() {
    Map<String, Object> desc = new LinkedHashMap<>();
    desc.put("binary$", this.kind);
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

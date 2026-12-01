package JAVAPACKAGE.core;

import java.io.ByteArrayInputStream;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;

/**
 * File content a caller hands the SDK, held as given. A String is content,
 * sent encoded as UTF-8: nothing here reads a path.
 */
public final class BinarySource extends BinarySourceBase {

  public final byte[] data;

  public BinarySource(byte[] data, String name, String type) {
    super("bytes", name, type);
    this.data = data == null ? new byte[0] : data;
  }

  @Override
  public long size() {
    return this.data.length;
  }

  @Override
  public boolean replayable() {
    return true;
  }

  @Override
  public InputStream open(Context ctx) {
    return new ByteArrayInputStream(this.data);
  }

  @Override
  public InputStream openAt(Context ctx, long offset) {
    int from = (int) Math.min(Math.max(0, offset), this.data.length);
    return new ByteArrayInputStream(this.data, from, this.data.length - from);
  }

  static byte[] toBytes(Object data) {
    if (data instanceof byte[]) {
      return (byte[]) data;
    }
    if (data instanceof java.nio.ByteBuffer) {
      java.nio.ByteBuffer buf = ((java.nio.ByteBuffer) data).duplicate();
      byte[] out = new byte[buf.remaining()];
      buf.get(out);
      return out;
    }
    return String.valueOf(data).getBytes(StandardCharsets.UTF_8);
  }
}

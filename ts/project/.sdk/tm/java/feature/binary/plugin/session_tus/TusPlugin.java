package JAVAPACKAGE.feature.binary.plugin.session_tus;

import java.util.LinkedHashMap;
import java.util.Map;

import JAVAPACKAGE.feature.BinaryFeature;
import JAVAPACKAGE.utility.Transfer;

/**
 * tus 1.0.0, the core protocol: the client sends Tus-Resumable on every
 * request, appends with Upload-Offset, and reads the offset back from the
 * answer. No extension is asked for.
 */
public final class TusPlugin implements BinaryFeature.Dialect {

  public static final TusPlugin PLUGIN = new TusPlugin();

  private static final String TUS_VERSION = "1.0.0";

  private static final String APPEND_TYPE = "application/offset+octet-stream";

  private TusPlugin() {}

  @Override
  public String name() {
    return "session-tus";
  }

  @Override
  public String dialect() {
    return "tus";
  }

  @Override
  public String revision() {
    return "tus 1.0.0";
  }

  @Override
  public Map<String, String> offsetHeaders() {
    Map<String, String> out = new LinkedHashMap<>();
    out.put("tus-resumable", TUS_VERSION);
    return out;
  }

  @Override
  public Map<String, String> appendHeaders(long offset, long length, boolean last) {
    Map<String, String> out = offsetHeaders();
    out.put("upload-offset", String.valueOf(offset));
    out.put("content-type", APPEND_TYPE);
    return out;
  }

  @Override
  public long offsetOf(Map<String, String> headers) {
    return Transfer.headerInteger(headers, "upload-offset");
  }

  @Override
  public long sizeOf(Map<String, String> headers) {
    return Transfer.headerInteger(headers, "upload-length");
  }
}

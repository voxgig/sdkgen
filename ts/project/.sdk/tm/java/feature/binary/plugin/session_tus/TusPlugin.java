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
public final class TusPlugin implements BinaryFeature.Dialect, BinaryFeature.LinkDialect {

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

  @Override
  public BinaryFeature.Asked offset(Long size) {
    return new BinaryFeature.Asked("HEAD", offsetHeaders());
  }

  @Override
  public BinaryFeature.Asked append(long offset, long length, Long size, boolean last) {
    return new BinaryFeature.Asked("PATCH", appendHeaders(offset, length, last));
  }

  @Override
  public BinaryFeature.Asked abandon() {
    return new BinaryFeature.Asked("DELETE", offsetHeaders());
  }

  @Override
  public BinaryFeature.Told told(BinaryFeature.Answer answer) {
    return new BinaryFeature.Told(offsetOf(answer.headers()), sizeOf(answer.headers()), -1, null,
        null);
  }

  @Override
  public BinaryFeature.FarAsked farAsked(String method, Map<String, String> headers) {
    return "PATCH".equals(method) ? new BinaryFeature.FarAsked("append", offsetOf(headers))
        : new BinaryFeature.FarAsked("HEAD".equals(method) ? "offset" : "abandon", -1);
  }

  @Override
  public BinaryFeature.FarAnswer farAnswer(BinaryFeature.FarHeld held) {
    Map<String, Object> headers = new LinkedHashMap<>(offsetHeaders());
    if (!"abandon".equals(held.phase())) {
      headers.put("upload-offset", String.valueOf(held.offset()));
    }
    boolean asked = "offset".equals(held.phase());
    if (asked && held.size() != null) {
      headers.put("upload-length", String.valueOf(held.size()));
    }
    return new BinaryFeature.FarAnswer(asked ? 200 : 204, headers, null);
  }
}

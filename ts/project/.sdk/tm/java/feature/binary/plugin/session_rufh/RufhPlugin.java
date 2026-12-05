package JAVAPACKAGE.feature.binary.plugin.session_rufh;

import java.util.LinkedHashMap;
import java.util.Map;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

import JAVAPACKAGE.core.Response;
import JAVAPACKAGE.feature.BinaryFeature;
import JAVAPACKAGE.utility.Transfer;

/**
 * "Resumable Uploads for HTTP", pinned to draft-ietf-httpbis-resumable-upload-15
 * (interop version 10): appends carry Upload-Offset and Upload-Complete, the
 * last one true, and a server's Upload-Limit max-append-size bounds each.
 */
public final class RufhPlugin implements BinaryFeature.Dialect {

  public static final RufhPlugin PLUGIN = new RufhPlugin();

  private static final String REVISION = "draft-ietf-httpbis-resumable-upload-15";

  private static final String INTEROP_VERSION = "10";

  private static final String APPEND_TYPE = "application/partial-upload";

  private static final Pattern MAX_APPEND = Pattern.compile("^\\s*max-append-size\\s*=\\s*(\\d+)\\s*$");

  private RufhPlugin() {}

  @Override
  public String name() {
    return "session-rufh";
  }

  @Override
  public String dialect() {
    return "ietf";
  }

  @Override
  public String revision() {
    return REVISION;
  }

  @Override
  public Map<String, String> offsetHeaders() {
    Map<String, String> out = new LinkedHashMap<>();
    out.put("upload-draft-interop-version", INTEROP_VERSION);
    return out;
  }

  @Override
  public Map<String, String> appendHeaders(long offset, long length, boolean last) {
    Map<String, String> out = offsetHeaders();
    out.put("upload-offset", String.valueOf(offset));
    out.put("upload-complete", last ? "?1" : "?0");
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
  public boolean signals() {
    return true;
  }

  // Upload-Complete is a structured boolean; anything else says nothing.
  @Override
  public Boolean completeOf(Map<String, String> headers) {
    String text = Response.headerValue(headers, "upload-complete").trim();
    return "?1".equals(text) ? Boolean.TRUE : "?0".equals(text) ? Boolean.FALSE : null;
  }

  // Upload-Limit is a structured dictionary; only max-append-size bounds an append.
  @Override
  public long limitOf(Map<String, String> headers) {
    for (String item : Response.headerValue(headers, "upload-limit").split(",")) {
      Matcher m = MAX_APPEND.matcher(item);
      if (m.matches() && m.group(1).length() <= 15) {
        long n = Long.parseLong(m.group(1));
        if (0 < n) {
          return n;
        }
      }
    }
    return -1;
  }
}

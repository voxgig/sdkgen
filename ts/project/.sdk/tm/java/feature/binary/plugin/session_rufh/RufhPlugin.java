package JAVAPACKAGE.feature.binary.plugin.session_rufh;

import java.util.LinkedHashMap;
import java.util.Map;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

import JAVAPACKAGE.core.BinaryMock;
import JAVAPACKAGE.core.Response;
import JAVAPACKAGE.feature.BinaryFeature;
import JAVAPACKAGE.utility.Transfer;

/**
 * "Resumable Uploads for HTTP", pinned to draft-ietf-httpbis-resumable-upload-16
 * (interop version 11): appends carry Upload-Offset and Upload-Complete, the
 * last one true, and a server's Upload-Limit max-append-size bounds each.
 */
public final class RufhPlugin implements BinaryFeature.Dialect, BinaryFeature.LinkDialect {

  public static final RufhPlugin PLUGIN = new RufhPlugin();

  private static final String REVISION = "draft-ietf-httpbis-resumable-upload-16";

  private static final String INTEROP_VERSION = "11";

  private static final String APPEND_TYPE = "application/partial-upload";

  private static final Pattern MAX_APPEND =
      Pattern.compile("^\\s*max-append-size\\s*=\\s*(\\d+)\\s*(?:;.*)?$");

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

  // A header's value without the parameters a structured field may carry.
  private static String bareItem(Map<String, String> headers, String name) {
    String text = Response.headerValue(headers, name);
    int cut = text.indexOf(';');
    return (cut < 0 ? text : text.substring(0, cut)).trim();
  }

  private static long integerOf(Map<String, String> headers, String name) {
    return Transfer.headerInteger(Map.of(name, bareItem(headers, name)), name);
  }

  @Override
  public long offsetOf(Map<String, String> headers) {
    return integerOf(headers, "upload-offset");
  }

  @Override
  public long sizeOf(Map<String, String> headers) {
    return integerOf(headers, "upload-length");
  }

  @Override
  public boolean signals() {
    return true;
  }

  // Upload-Complete is a structured boolean; anything else says nothing.
  @Override
  public Boolean completeOf(Map<String, String> headers) {
    String text = bareItem(headers, "upload-complete");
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
    Map<String, String> headers = answer.headers();
    return new BinaryFeature.Told(offsetOf(headers), sizeOf(headers), limitOf(headers),
        completeOf(headers), null);
  }

  @Override
  public BinaryMock.Asked farAsked(String method, Map<String, String> headers) {
    return "PATCH".equals(method) ? new BinaryMock.Asked("append", offsetOf(headers))
        : new BinaryMock.Asked("HEAD".equals(method) ? "offset" : "abandon", -1);
  }

  @Override
  public BinaryMock.Answer farAnswer(BinaryMock.Held held) {
    Map<String, Object> headers = new LinkedHashMap<>(offsetHeaders());
    if (!"abandon".equals(held.phase())) {
      headers.put("upload-offset", String.valueOf(held.offset()));
      headers.put("upload-complete", held.complete() ? "?1" : "?0");
    }
    if ("offset".equals(held.phase()) && held.size() != null) {
      headers.put("upload-length", String.valueOf(held.size()));
    }
    return new BinaryMock.Answer(
        "append".equals(held.phase()) && held.complete() ? 200 : 204, headers, null);
  }
}

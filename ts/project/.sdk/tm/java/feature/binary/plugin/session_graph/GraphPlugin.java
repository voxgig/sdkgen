package JAVAPACKAGE.feature.binary.plugin.session_graph;

import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

import JAVAPACKAGE.core.Response;
import JAVAPACKAGE.feature.BinaryFeature;
import JAVAPACKAGE.utility.Transfer;

/**
 * Microsoft Graph's upload session: ranges put to the URL that
 * createUploadSession answers, which says in JSON what it still expects.
 */
public final class GraphPlugin implements BinaryFeature.LinkDialect {

  public static final GraphPlugin PLUGIN = new GraphPlugin();

  // Each append but the last is a multiple of this, and each is under 60 MiB.
  private static final long GRAIN = 327680;
  private static final long MOST = 191 * GRAIN;

  private static final Pattern RANGE = Pattern.compile("\\s*(\\d+)\\s*-\\s*\\d*\\s*");

  private GraphPlugin() {}

  @Override
  public String name() {
    return "session-graph";
  }

  @Override
  public String dialect() {
    return "graph";
  }

  @Override
  public String revision() {
    return "microsoft graph 1.0";
  }

  @Override
  public boolean signals() {
    return true;
  }

  @Override
  public long grain() {
    return GRAIN;
  }

  @Override
  public long most() {
    return MOST;
  }

  @Override
  public boolean empty() {
    return false;
  }

  @Override
  public boolean sized() {
    return true;
  }

  @Override
  public boolean bodied() {
    return true;
  }

  @Override
  public BinaryFeature.Asked offset(Long size) {
    return new BinaryFeature.Asked("GET", Map.of());
  }

  @Override
  public BinaryFeature.Asked append(long offset, long length, Long size, boolean last) {
    return new BinaryFeature.Asked("PUT", Map.of("content-range",
        "bytes " + offset + "-" + (offset + length - 1) + "/" + size));
  }

  @Override
  public BinaryFeature.Asked abandon() {
    return new BinaryFeature.Asked("DELETE", Map.of());
  }

  // The lowest start of the ranges a session expects: its list need not name
  // each of them. Unfit where the answer holds no list that can be read.
  private static long offsetOf(Object record, Long size) {
    Object ranges = record instanceof Map ? ((Map<?, ?>) record).get("nextExpectedRanges") : null;
    if (!(ranges instanceof List)) {
      return Transfer.UNFIT;
    }
    long least = Long.MAX_VALUE;
    for (Object range : (List<?>) ranges) {
      Matcher start = RANGE.matcher(String.valueOf(range));
      long at = !start.matches() ? Transfer.UNFIT
          : Transfer.headerInteger(Map.of("at", start.group(1)), "at");
      if (at < 0) {
        return Transfer.UNFIT;
      }
      least = Math.min(least, at);
    }
    return ((List<?>) ranges).isEmpty() ? size : least;
  }

  // An offset read never completes an upload: the URL is gone once one is.
  @Override
  public BinaryFeature.Told told(BinaryFeature.Answer answer) {
    if ("append".equals(answer.phase()) && (200 == answer.status() || 201 == answer.status())) {
      return new BinaryFeature.Told(-1, -1, -1, true, null);
    }
    return answer.status() < 200 || 300 <= answer.status() ? BinaryFeature.Told.NOTHING
        : new BinaryFeature.Told(offsetOf(answer.record(), answer.size()), -1, -1, false,
            answer.record() instanceof Map
                ? ((Map<?, ?>) answer.record()).get("expirationDateTime") : null);
  }

  @Override
  public BinaryFeature.FarAsked farAsked(String method, Map<String, String> headers) {
    return "GET".equals(method) ? new BinaryFeature.FarAsked("offset", -1)
        : "DELETE".equals(method) ? new BinaryFeature.FarAsked("abandon", -1)
        : new BinaryFeature.FarAsked("append", Transfer.contentRange(
            Response.headerValue(headers, "content-range"))[0]);
  }

  @Override
  public BinaryFeature.FarAnswer farAnswer(BinaryFeature.FarHeld held) {
    boolean append = "append".equals(held.phase());
    if ("abandon".equals(held.phase())) {
      return new BinaryFeature.FarAnswer(204, Map.of(), null);
    }
    if (held.complete()) {
      return new BinaryFeature.FarAnswer(append ? 201 : 404, Map.of(),
          append ? held.record() : null);
    }
    Map<String, Object> json = new LinkedHashMap<>();
    json.put("expirationDateTime", held.expires());
    json.put("nextExpectedRanges", List.of(held.offset() + "-"));
    return new BinaryFeature.FarAnswer(append ? 202 : 200, Map.of(), json);
  }
}

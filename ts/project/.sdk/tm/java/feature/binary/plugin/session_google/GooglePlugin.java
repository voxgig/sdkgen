package JAVAPACKAGE.feature.binary.plugin.session_google;

import java.util.Map;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

import JAVAPACKAGE.core.Response;
import JAVAPACKAGE.feature.BinaryFeature;
import JAVAPACKAGE.utility.Transfer;

/**
 * Google's resumable upload: ranges put to the URL that opening one answers. Its
 * status says whether the file is there, and a header how much of it is until then.
 */
public final class GooglePlugin implements BinaryFeature.LinkDialect {

  public static final GooglePlugin PLUGIN = new GooglePlugin();

  private static final int PARTIAL = 308;

  // Each append but the last is a multiple of this.
  private static final long GRAIN = 262144;

  private static final Pattern RANGE =
      Pattern.compile("\\s*bytes=0-(\\d+)\\s*", Pattern.CASE_INSENSITIVE);

  private static final Pattern START = Pattern.compile("bytes (\\d+)-.*");

  private GooglePlugin() {}

  @Override
  public String name() {
    return "session-google";
  }

  @Override
  public String dialect() {
    return "google";
  }

  @Override
  public String revision() {
    return "google resumable upload";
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
  public boolean sized() {
    return true;
  }

  @Override
  public boolean partial(int status) {
    return PARTIAL == status;
  }

  @Override
  public BinaryFeature.Asked offset(Long size) {
    return new BinaryFeature.Asked("PUT", Map.of("content-length", "0",
        "content-range", "bytes */" + size));
  }

  @Override
  public BinaryFeature.Asked append(long offset, long length, Long size, boolean last) {
    return new BinaryFeature.Asked("PUT", Map.of("content-range", "bytes "
        + (0 == length ? "*" : offset + "-" + (offset + length - 1)) + "/" + size));
  }

  @Override
  public BinaryFeature.Asked abandon() {
    return new BinaryFeature.Asked("DELETE", Map.of("content-length", "0"));
  }

  // How many bytes are held: none where the answer names no range.
  private static long offsetOf(Map<String, String> headers) {
    String range = Response.headerValue(headers, "range");
    Matcher held = RANGE.matcher(range);
    long last = !held.matches() ? Transfer.UNFIT
        : Transfer.headerInteger(Map.of("at", held.group(1)), "at");
    return range.isEmpty() ? 0 : last < 0 ? Transfer.UNFIT : last + 1;
  }

  @Override
  public BinaryFeature.Told told(BinaryFeature.Answer answer) {
    if (PARTIAL == answer.status()) {
      return new BinaryFeature.Told(offsetOf(answer.headers()), -1, -1, false, null);
    }
    return 200 != answer.status() && 201 != answer.status() ? BinaryFeature.Told.NOTHING
        : new BinaryFeature.Told("offset".equals(answer.phase()) ? answer.size() : -1, -1, -1,
            true, null);
  }

  @Override
  public BinaryFeature.FarAsked farAsked(String method, Map<String, String> headers) {
    String range = Response.headerValue(headers, "content-range");
    Matcher start = START.matcher(range);
    return "DELETE".equals(method) ? new BinaryFeature.FarAsked("abandon", -1)
        : start.matches() ? new BinaryFeature.FarAsked("append", Long.parseLong(start.group(1)))
        : range.endsWith("/0") ? new BinaryFeature.FarAsked("append", 0)
        : new BinaryFeature.FarAsked("offset", -1);
  }

  @Override
  public BinaryFeature.FarAnswer farAnswer(BinaryFeature.FarHeld held) {
    return "abandon".equals(held.phase()) ? new BinaryFeature.FarAnswer(499, Map.of(), null)
        : held.complete() ? new BinaryFeature.FarAnswer(200, Map.of(), held.record())
        : new BinaryFeature.FarAnswer(PARTIAL, 0 == held.offset() ? Map.of()
            : Map.of("range", "bytes=0-" + (held.offset() - 1)), null);
  }
}

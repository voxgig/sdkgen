package JAVAPACKAGE.feature;

import java.io.InputStream;
import java.io.Reader;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.time.Instant;
import java.time.ZoneOffset;
import java.time.format.DateTimeFormatter;
import java.util.Base64;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.regex.Pattern;

import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.SdkClient;
import JAVAPACKAGE.core.Utility;
import JAVAPACKAGE.utility.Option;
import JAVAPACKAGE.utility.Origin;
import JAVAPACKAGE.utility.struct.Struct;

// Each attempt that reaches the base transport is signed afresh, with a new
// nonce and timestamp, so a retry is never a replay; a response that never
// reaches the transport is never signed.
@SuppressWarnings("unchecked")
public class HmacFeature extends BaseFeature {

  private static final SecureRandom RANDOM = new SecureRandom();
  private static final Pattern HEX = Pattern.compile("(?:[0-9a-fA-F]{2})+");
  private static final DateTimeFormatter ISO =
      DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'").withZone(ZoneOffset.UTC);

  private SdkClient client;
  // Public, so a suite can sign as another format.
  public Map<String, Object> format;

  public int signed = 0;
  public int refused = 0;

  public HmacFeature() {
    super("hmac", "0.0.1", true);
  }

  @Override
  public void init(Context ctx, Map<String, Object> options) {
    this.client = ctx.client;
    this.active = FeatureOptions.foptBool(options, "active", false);

    if (!this.active) {
      return;
    }

    this.format = signingFormat(ctx);
    if (this.format == null) {
      return;
    }

    // The signature's header is masked by its name, as a credential header is.
    String header = (String) this.format.get("header");
    if (ctx.cleancfg != null && ctx.cleancfg.get("keys") instanceof List
        && !ctx.utility.cleanSecret.apply(ctx, header, "")) {
      ((List<String>) ctx.cleancfg.get("keys")).add(header.toLowerCase(Locale.ROOT).replaceAll("[-_]", ""));
    }

    final Utility.FetcherFn inner = ctx.utility.fetcher;
    ctx.utility.fetcher = (fctx, url, fetchdef) -> inner.fetch(fctx, url, sign(fctx, url, fetchdef));

    // The base transport asks it to sign each redirect hop it follows itself.
    this.client.signer = this::sign;
  }

  private Map<String, Object> sign(Context ctx, String url, Map<String, Object> fetchdef) {
    if (null != Origin.bareOf(ctx, url, fetchdef)) {
      return fetchdef;
    }
    Map<String, Object> fmt = this.format;
    boolean testmode = Boolean.TRUE.equals(Option.option(ctx, Option.DERIVED.testmode));
    Map<String, Object> scheme = signingScheme(ctx);
    // Each read as the secrets feature resolved it, where it is on.
    Object secret = Option.heldOption(ctx, Option.slotId(scheme, "secret"));
    Object ident = Option.heldOption(ctx, Option.slotId(scheme, "id"));
    if (!filled(ident) || !filled(secret)) {
      if (testmode) {
        return fetchdef;
      }
      throw refuse(ctx, "hmac_credential",
          "the hmac scheme signs with the " + slotPath(scheme, "id") + " and "
          + slotPath(scheme, "secret") + " options, and "
          + slotPath(scheme, filled(ident) ? "secret" : "id") + " is not set");
    }

    String decode = (String) fmt.get("decode");
    byte[] key = keyBytes((String) secret, decode);
    if (key == null) {
      throw refuse(ctx, "hmac_secret", "the " + slotPath(scheme, "secret") + " option is not " + decode);
    }

    List<Object> signParts = (List<Object>) fmt.get("sign");
    List<Object> valueParts = (List<Object>) fmt.get("value");
    boolean hashed = signParts.contains("bodyhash") || valueParts.contains("bodyhash");
    Object body = hashed ? bodyBytes(ctx, fetchdef) : new byte[0];
    if (body instanceof String) {
      throw refuse(ctx, "hmac_body", "the hmac scheme hashes the body it signs, and a "
          + body + " body cannot be hashed without buffering it");
    }

    Map<String, Object> seam = new LinkedHashMap<>();
    if (testmode) {
      seam.put("now", Option.option(ctx, Option.OPTION.get("system.now")));
      seam.put("nonce", Option.option(ctx, Option.OPTION.get("system.nonce")));
    }
    // Without a base, as in a test, the URL is a path alone.
    URI at = URI.create(url);
    String query = at.getRawQuery() == null ? "" : at.getRawQuery();
    String path = at.getRawPath() == null ? "" : at.getRawPath();
    Map<String, Object> nonceFmt = (Map<String, Object>) fmt.get("nonce");
    Object nonce = seam.get("nonce");
    if (!(nonce instanceof String)) {
      byte[] raw = new byte[((Number) nonceFmt.get("bytes")).intValue()];
      RANDOM.nextBytes(raw);
      nonce = encode(raw, (String) nonceFmt.get("output"));
    }
    Object now = seam.get("now");
    double ms = now instanceof Number
        ? ((Number) now).doubleValue() * 1000 : (double) System.currentTimeMillis();
    Map<String, Object> headers = fetchdef.get("headers") instanceof Map
        ? (Map<String, Object>) fetchdef.get("headers") : Map.of();
    Map<String, Object> bodyFmt = (Map<String, Object>) fmt.get("body");

    Map<String, String> values = new LinkedHashMap<>();
    values.put("method", String.valueOf(
        fetchdef.get("method") == null ? "GET" : fetchdef.get("method")).toUpperCase(Locale.ROOT));
    values.put("path", path
        + ("path+query".equals(fmt.get("path")) && !query.isEmpty() ? "?" + query : ""));
    values.put("query", query);
    values.put("host", at.getRawAuthority() == null ? "" : at.getRawAuthority().replaceAll("^.*@", ""));
    values.put("contenttype", headerValue(headers, "content-type"));
    values.put("nonce", (String) nonce);
    values.put("timestamp", stamp((long) Math.floor(ms), (String) fmt.get("time")));
    values.put("bodyhash", hashed ? encode(digest((String) bodyFmt.get("digest"), (byte[]) body),
        (String) bodyFmt.get("output")) : "");
    values.put("id", String.valueOf(ident));
    values.put("signature", encode(hmac((String) fmt.get("digest"), key,
        fill(signParts, values).getBytes(StandardCharsets.UTF_8)), (String) fmt.get("output")));

    synchronized (this) {
      this.signed++;
    }
    Map<String, Object> out = new LinkedHashMap<>(fetchdef);
    out.put("headers", withHeader(headers, (String) fmt.get("header"), fill(valueParts, values)));
    return out;
  }

  private RuntimeException refuse(Context ctx, String code, String why) {
    synchronized (this) {
      this.refused++;
    }
    return ctx.makeError(code, why);
  }

  // The client's set's signing scheme; null where it signs no request.
  private static Map<String, Object> signingScheme(Context ctx) {
    for (Map<String, Object> scheme : Option.setSchemes(Option.authSet(ctx))) {
      if ("hmac".equals(scheme.get("kind"))) {
        return scheme;
      }
    }
    return null;
  }

  // The signing scheme's format; null where the client authenticates some other way.
  private static Map<String, Object> signingFormat(Context ctx) {
    Map<String, Object> scheme = signingScheme(ctx);
    Object hmac = null == scheme ? null : scheme.get("hmac");
    return hmac instanceof Map ? (Map<String, Object>) hmac : null;
  }

  // Where a caller sets the option a slot of the scheme reads.
  private static String slotPath(Map<String, Object> scheme, String slot) {
    String id = Option.slotId(scheme, slot);
    return Option.path(null == id ? slot : id);
  }

  private static boolean filled(Object value) {
    return value instanceof String && !((String) value).isEmpty();
  }

  private static boolean isStream(Object value) {
    return value instanceof InputStream || value instanceof Reader;
  }

  private static String headerValue(Object headers, String name) {
    if (headers instanceof Map) {
      for (Map.Entry<String, Object> e : ((Map<String, Object>) headers).entrySet()) {
        if (name.equalsIgnoreCase(e.getKey()) && e.getValue() != null) {
          return String.valueOf(e.getValue());
        }
      }
    }
    return "";
  }

  // The bytes the transport sends, or the kind of a body it would have to buffer.
  private static Object bodyBytes(Context ctx, Map<String, Object> fetchdef) {
    Object body = fetchdef.get("body");
    if (isStream(body) || (ctx.spec != null && isStream(ctx.spec.body))) {
      return "stream";
    }
    if ("multipart".equals(Struct.getpath(ctx.point, List.of("body", "kind")))
        || headerValue(fetchdef.get("headers"), "content-type").toLowerCase(Locale.ROOT).startsWith("multipart/")) {
      return "multipart";
    }
    if (body == null) {
      return new byte[0];
    }
    if (body instanceof byte[]) {
      return body;
    }
    return String.valueOf(body).getBytes(StandardCharsets.UTF_8);
  }

  private static byte[] keyBytes(String secret, String decode) {
    if ("hex".equals(decode)) {
      return HEX.matcher(secret).matches() ? HexFormat.of().parseHex(secret) : null;
    }
    if ("base64".equals(decode)) {
      try {
        return Base64.getDecoder().decode(secret);
      }
      catch (IllegalArgumentException e) {
        return null;
      }
    }
    return secret.getBytes(StandardCharsets.UTF_8);
  }

  private static String fill(List<Object> parts, Map<String, String> values) {
    StringBuilder out = new StringBuilder();
    for (int i = 0; i < parts.size(); i++) {
      out.append(0 == i % 2 ? String.valueOf(parts.get(i)) : values.get(String.valueOf(parts.get(i))));
    }
    return out.toString();
  }

  private static String encode(byte[] data, String output) {
    if ("hex".equals(output)) {
      return HexFormat.of().formatHex(data);
    }
    if ("base64url".equals(output)) {
      return Base64.getUrlEncoder().withoutPadding().encodeToString(data);
    }
    return Base64.getEncoder().encodeToString(data);
  }

  private static String stamp(long ms, String fmt) {
    if ("unixms".equals(fmt)) {
      return Long.toString(ms);
    }
    if ("iso".equals(fmt)) {
      return ISO.format(Instant.ofEpochMilli(ms));
    }
    return Long.toString(Math.floorDiv(ms, 1000L));
  }

  private static byte[] digest(String name, byte[] data) {
    try {
      return MessageDigest.getInstance("sha512".equals(name) ? "SHA-512" : "SHA-256").digest(data);
    }
    catch (java.security.NoSuchAlgorithmException e) {
      throw new IllegalStateException(e);
    }
  }

  public static byte[] hmac(String name, byte[] key, byte[] data) {
    String alg = "sha512".equals(name) ? "HmacSHA512" : "HmacSHA256";
    try {
      Mac mac = Mac.getInstance(alg);
      mac.init(new SecretKeySpec(key, alg));
      return mac.doFinal(data);
    }
    catch (java.security.GeneralSecurityException e) {
      throw new IllegalStateException(e);
    }
  }

  // A copy, so the signature never lands in the spec a later attempt starts from.
  private static Map<String, Object> withHeader(Map<String, Object> headers, String name,
      String value) {
    Map<String, Object> out = new LinkedHashMap<>();
    for (Map.Entry<String, Object> e : headers.entrySet()) {
      if (!name.equalsIgnoreCase(e.getKey())) {
        out.put(e.getKey(), e.getValue());
      }
    }
    out.put(name, value);
    return out;
  }
}

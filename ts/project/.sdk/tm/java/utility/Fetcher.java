package JAVAPACKAGE.utility;

import java.io.BufferedInputStream;
import java.io.ByteArrayInputStream;
import java.io.FilterInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.io.Reader;
import java.io.UncheckedIOException;
import java.net.InetSocketAddress;
import java.net.ProxySelector;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.Charset;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.KeyStore;
import java.security.MessageDigest;
import java.security.cert.Certificate;
import java.security.cert.CertificateException;
import java.security.cert.CertificateFactory;
import java.security.cert.X509Certificate;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.CancellationException;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.BiFunction;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import java.util.zip.GZIPInputStream;
import java.util.zip.Inflater;
import java.util.zip.InflaterInputStream;
import javax.net.ssl.SSLContext;
import javax.net.ssl.TrustManager;
import javax.net.ssl.TrustManagerFactory;
import javax.net.ssl.X509TrustManager;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Response;
import JAVAPACKAGE.core.SdkClient;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.utility.struct.Struct;

@SuppressWarnings({"unchecked"})
public final class Fetcher {

  private Fetcher() {}

  // Clients keyed by proxy and TLS trust. Each HttpClient owns a connection
  // pool and a selector thread, so one per request reused nothing; one per
  // key pools across calls. None follows a redirect: followRedirects does.
  private static final ConcurrentHashMap<String, HttpClient> CLIENTS =
      new ConcurrentHashMap<>();

  // What is under way, cancelled once the caller's signal is done.
  static <T> T awaitUntil(CompletableFuture<T> pending, Future<?> signal) throws Exception {
    while (true) {
      if (signal != null && signal.isDone()) {
        pending.cancel(true);
        throw new CancellationException("request aborted");
      }
      try {
        return pending.get(10, TimeUnit.MILLISECONDS);
      }
      catch (TimeoutException e) {
        // Still in flight: look at the signal again.
      }
      catch (InterruptedException e) {
        // As by a limit of a file transfer, which ends the request as well.
        pending.cancel(true);
        throw e;
      }
      catch (ExecutionException e) {
        throw e.getCause() instanceof Exception ? (Exception) e.getCause() : e;
      }
    }
  }

  private static HttpClient clientFor(Map<String, Object> fetchdef, String[] trust) {
    Object praw = fetchdef.get("proxy");
    final String proxy = praw instanceof String ? (String) praw : "";
    final String pin = null == trust ? "" : trust[0];
    final String ca = null == trust ? "" : trust[1];

    return CLIENTS.computeIfAbsent(proxy + "\n" + pin + "\n" + ca, key -> {
      HttpClient.Builder clientb =
          HttpClient.newBuilder().followRedirects(HttpClient.Redirect.NEVER);
      if (!"".equals(proxy)) {
        try {
          URI proxyUri = URI.create(proxy);
          int port = proxyUri.getPort() < 0 ? 80 : proxyUri.getPort();
          clientb.proxy(ProxySelector.of(new InetSocketAddress(proxyUri.getHost(), port)));
        }
        catch (RuntimeException e) {
          // Unparseable proxy target: direct connection, as the go transport.
        }
      }
      if (null != trust) {
        clientb.sslContext(tlsContext(pin, ca));
      }
      return clientb.build();
    });
  }

  // The tls option: a SHA-256 pin, bare or colon-paired, and a PEM trusted as
  // the authority. Empty is unset; null for neither.
  static String[] tlsTrust(Context ctx) {
    Object fpraw = Option.option(ctx, Option.OPTION.get("tls.fingerprint"));
    Object caraw = Option.option(ctx, Option.OPTION.get("tls.ca"));
    String fingerprint = fpraw instanceof String ? ((String) fpraw).trim() : "";
    String ca = caraw instanceof String ? ((String) caraw).trim() : "";
    if (fingerprint.isEmpty() && ca.isEmpty()) {
      return null;
    }
    String pin = fingerprint.toLowerCase(Locale.ROOT);
    pin = (pin.startsWith("sha256:") ? pin.substring(7) : pin).replace(":", "");
    if (!fingerprint.isEmpty() && !pin.matches("[0-9a-f]{64}")) {
      throw ctx.makeError("fetch_tls",
          Option.path("tls.fingerprint") + " is not a SHA-256 fingerprint of 64 hex digits");
    }
    return new String[] {fingerprint.isEmpty() ? "" : pin, ca};
  }

  // Verification is replaced, never dropped: under a pin the certificate
  // presented must be the pinned one, which stands in for the trust store and
  // is still checked for its dates, and the JDK client checks its name as for
  // any certificate. A ca is the only authority.
  static SSLContext tlsContext(String pin, String ca) {
    try {
      X509TrustManager authority = null;
      if (!ca.isEmpty()) {
        KeyStore store = KeyStore.getInstance(KeyStore.getDefaultType());
        store.load(null, null);
        int count = 0;
        for (Certificate cert : CertificateFactory.getInstance("X.509")
            .generateCertificates(new ByteArrayInputStream(ca.getBytes(StandardCharsets.US_ASCII)))) {
          store.setCertificateEntry("ca" + count++, cert);
        }
        TrustManagerFactory tmf = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm());
        tmf.init(store);
        authority = (X509TrustManager) tmf.getTrustManagers()[0];
      }
      final X509TrustManager chained = authority;
      X509TrustManager trust = pin.isEmpty() ? authority : new X509TrustManager() {
        public void checkClientTrusted(X509Certificate[] chain, String auth) throws CertificateException {
          throw new CertificateException("no client certificate is trusted");
        }

        public void checkServerTrusted(X509Certificate[] chain, String auth) throws CertificateException {
          if (null == chain || 0 == chain.length) {
            throw new CertificateException("the server presented no certificate");
          }
          if (null != chained) {
            chained.checkServerTrusted(chain, auth);
          }
          if (!pin.equals(sha256Hex(chain[0].getEncoded()))) {
            throw new CertificateException("the server's certificate is not the one "
                + Option.path("tls.fingerprint") + " names");
          }
          chain[0].checkValidity();
        }

        public X509Certificate[] getAcceptedIssuers() {
          return new X509Certificate[0];
        }
      };
      SSLContext context = SSLContext.getInstance("TLS");
      context.init(null, new TrustManager[] {trust}, null);
      return context;
    }
    catch (GeneralSecurityException | IOException e) {
      SdkError unread = new SdkError("fetch_tls", "fetch: tls: " + e.getMessage(), null);
      unread.initCause(e);
      throw unread;
    }
  }

  static String sha256Hex(byte[] data) {
    try {
      StringBuilder out = new StringBuilder();
      for (byte b : MessageDigest.getInstance("SHA-256").digest(data)) {
        out.append(String.format("%02x", b));
      }
      return out.toString();
    }
    catch (GeneralSecurityException e) {
      throw new IllegalStateException(e);
    }
  }

  static final String GETONLY_ENV = "VOXGIG_GETONLY_GUARD";

  // A GET-only live run refuses any other method before it is sent. The error
  // names the path alone: the query can carry a credential.
  public static SdkError getOnlyRefusal(String fullurl, String method) {
    method = method.toUpperCase(java.util.Locale.ROOT);
    if (!"TRUE".equals(System.getenv(GETONLY_ENV)) || "GET".equals(method)) {
      return null;
    }
    String rest = fullurl;
    int scheme = rest.indexOf("://");
    if (scheme >= 0) {
      rest = rest.substring(scheme + 3).replaceFirst("^[^/?#]*", "");
    }
    String path = rest.split("[?#]", 2)[0];
    return new SdkError("fetch_getonly_block",
        "[GET-ONLY GUARD] blocked " + method + " " + ("".equals(path) ? "/" : path), null);
  }

  private static final List<Integer> REDIRECT_STATUS = List.of(301, 302, 303, 307, 308);
  private static final int REDIRECT_MAX = 5;
  private static final List<String> CREDENTIAL_HEADERS =
      List.of("authorization", "cookie", "proxy-authorization");

  // What another origin is not sent: the names every client drops, and
  // whatever the SDK holds as a secret, by its name or by its value. Where
  // no registry is at hand to ask, the clean module answers.
  private static boolean isCredential(Context ctx, String name, Object value) {
    if (CREDENTIAL_HEADERS.contains(name.toLowerCase(Locale.ROOT))) {
      return true;
    }
    return ctx != null && ctx.utility != null && ctx.utility.cleanSecret != null
        ? ctx.utility.cleanSecret.apply(ctx, name, value)
        : Clean.cleanSecret(ctx, name, value);
  }

  // A reference's scheme, authority, path, query and fragment.
  private static final Pattern REFERENCE = Pattern.compile("(?:([a-z][a-z0-9+.-]*):)?"
      + "(?:[/\\\\]{2}([^/\\\\?#]*))?([^?#]*)(?:\\?([^#]*))?(?:#(.*))?",
      Pattern.CASE_INSENSITIVE | Pattern.DOTALL);

  // What java.net.URI refuses in a path, and in a query or a fragment.
  private static final String IN_PATH = "\"<>`{}|^[]";
  private static final String IN_QUERY = "\"<>'`{}|^\\#";

  /**
   * A URL, or a reference from another one, as a browser reads its text.
   * java.net.URI refuses a blank or a quote there, and as it resolves one, two
   * slashes become one and a query alone takes the end of the path away.
   */
  public static URI resolveLocation(URI from, String location) {
    Matcher ref = REFERENCE.matcher(location.trim().replaceAll("[\\t\\n\\r]", ""));
    if (!ref.matches() || (ref.group(1) == null && (from == null || from.getScheme() == null))) {
      throw new IllegalArgumentException("no scheme");
    }
    String scheme = (ref.group(1) == null ? from.getScheme() : ref.group(1)).toLowerCase(Locale.ROOT);
    String authority = ref.group(2);
    String path = escaped("", ref.group(3).replace('\\', '/'), IN_PATH);
    String query = escaped("?", ref.group(4), IN_QUERY);
    if (ref.group(1) == null && authority == null) {
      String base = String.valueOf(from.getRawPath());
      authority = from.getRawAuthority();
      query = path.isEmpty() && query.isEmpty() ? escaped("?", from.getRawQuery(), "") : query;
      path = path.startsWith("/") ? path
          : path.isEmpty() ? base : base.substring(0, base.lastIndexOf('/') + 1) + path;
    }
    String end = query + escaped("#", ref.group(5), IN_QUERY);
    if (authority == null || authority.isEmpty()) {
      if (scheme.startsWith("http")) {
        throw new IllegalArgumentException("no host");
      }
      return URI.create(scheme + ":" + (authority == null ? "" : "//") + path + end);
    }
    int host = authority.lastIndexOf('@') + 1;
    URI made = URI.create(scheme + "://" + authority.substring(0, host)
        + authority.substring(host).toLowerCase(Locale.ROOT)
            .replaceFirst("https".equals(scheme) ? ":(0*443)?$" : ":(0*80)?$", "")
        + dotless(path) + end);
    if (65535 < made.getPort()) {
      throw new IllegalArgumentException("no such port");
    }
    return made;
  }

  // The text after its sign, "" for none, with each byte escaped that java.net.URI refuses.
  private static String escaped(String sign, String text, String refused) {
    if (text == null) {
      return "";
    }
    StringBuilder out = new StringBuilder(sign);
    byte[] bytes = text.getBytes(StandardCharsets.UTF_8);
    for (int i = 0; i < bytes.length; i++) {
      boolean pair = '%' != bytes[i] || (i + 2 < bytes.length
          && 0 <= Character.digit(bytes[i + 1], 16) && 0 <= Character.digit(bytes[i + 2], 16));
      if (bytes[i] <= ' ' || 0x7f == bytes[i] || !pair || 0 <= refused.indexOf(bytes[i])) {
        out.append(String.format("%%%02X", bytes[i] & 0xff));
      }
      else {
        out.append((char) bytes[i]);
      }
    }
    return out.toString();
  }

  private static String dotless(String path) {
    List<String> kept = new ArrayList<>();
    String[] parts = path.replaceFirst("^/", "").split("/", -1);
    for (int i = 0; i < parts.length; i++) {
      String part = parts[i].replaceAll("(?i)%2e", ".");
      if ("..".equals(part) && !kept.isEmpty()) {
        kept.remove(kept.size() - 1);
      }
      if (!"..".equals(part) && !".".equals(part)) {
        kept.add(parts[i]);
      }
      else if (i == parts.length - 1) {
        kept.add("");
      }
    }
    return "/" + String.join("/", kept);
  }

  // Left to follow, the JDK client sends another origin every header it does
  // not know for a credential, and a 307's body with them. Followed here
  // instead: each hop passes the GET-only guard; past REDIRECT_MAX hops, or
  // where a body would go to another origin, the 3xx is the answer.
  static Map<String, Object> followRedirects(Context ctx, String fullurl,
      Map<String, Object> fetchdef, Transfer.TransferClock clock) {
    String[] trust = tlsTrust(ctx);
    return (Map<String, Object>) followRedirects(ctx, fullurl, fetchdef,
        (url, def) -> defaultHttpFetch(ctx, url, def,
            null != trust && Origin.trustHolds(ctx, url, fullurl, def) ? trust : null, clock));
  }

  private static final List<Integer> FILE_REDIRECT = List.of(301, 302, 307, 308);

  // Whether a request's body is a file, its operation's or one written by a link.
  private static boolean sendsFile(Context ctx, Map<String, Object> fetchdef) {
    Map<String, Object> transfer = Transfer.transferOf(ctx, fetchdef);
    return Transfer.carriesFile(ctx) || (fetchdef.get("body") != null && transfer != null
        && "write".equals(transfer.get("direction")));
  }

  // The hop loop around any fetch. A file transfer, or a request that
  // carries a file, is held to the hop rule; a supplied fetch is asked not to
  // follow, and an answer it followed itself is refused.
  static Object followRedirects(Context ctx, String fullurl, Map<String, Object> fetchdef,
      BiFunction<String, Map<String, Object>, Object> once) {
    // "manual" (set by the station feature's middleware under a hosts
    // policy) is answered by the 3xx, like any other response.
    boolean manual = "manual".equals(fetchdef.get("redirect"));
    String url = fullurl;
    Map<String, Object> def = fetchdef;
    boolean left = false;
    Object link = Origin.linkOf(ctx, fetchdef);

    for (int hops = 0; ; hops++) {
      boolean governed = Transfer.governed(ctx, def);
      Map<String, Object> asked = def;
      if (governed && !manual) {
        asked = new LinkedHashMap<>(def);
        asked.put("redirect", "manual");
      }
      Object res = once.apply(url, asked);
      Object status = Struct.getprop(res, "status", null);

      // A fetch that followed a redirect itself took the hop out of the rule.
      Object landed = Struct.getprop(res, "url", null);
      if (governed && (Boolean.TRUE.equals(Struct.getprop(res, "redirected", null))
          || (landed instanceof String && !((String) landed).isEmpty()
              && !sameOrigin((String) landed, url)))) {
        release(res);
        throw Transfer.redirectRefused(ctx, statusOf(status),
            "the transport followed a redirect itself");
      }
      if (manual) {
        return res;
      }

      // A request that carries a file never resolves on a redirect it leaves.
      boolean filed = Transfer.transferOf(ctx, def) == null && Transfer.carriesFile(ctx)
          && FILE_REDIRECT.contains(status);
      Object location = Struct.getprop(Struct.getprop(res, "headers", null), "location", null);
      if (!(location instanceof String) || !REDIRECT_STATUS.contains(status)
          || REDIRECT_MAX <= hops) {
        if (!filed) {
          return res;
        }
        release(res);
        throw Transfer.redirectRefused(ctx, statusOf(status), !(location instanceof String)
            ? "it names no location" : "it is past the redirect limit");
      }

      URI from;
      URI next;
      try {
        from = URI.create(url);
        next = resolveLocation(from, (String) location);
      }
      catch (RuntimeException e) {
        if (!filed) {
          return res;
        }
        release(res);
        throw Transfer.redirectRefused(ctx, statusOf(status), "its location is not a URL");
      }

      Map<String, Object> transfer = Transfer.transferOf(ctx, def);
      if (transfer == null && !Transfer.carriesFile(ctx)) {
        // As the JDK client follows: to the same scheme, or up to https.
        String scheme = next.getScheme();
        if (!(scheme.equalsIgnoreCase(from.getScheme()) || "https".equalsIgnoreCase(scheme))) {
          return res;
        }
      }

      // As the JDK client rewrites it: a 303, and a 301 or 302 answering a
      // POST, become a GET without the body.
      Object given = def.get("method");
      String method = given instanceof String && !"".equals(given)
          ? ((String) given).toUpperCase(Locale.ROOT) : "GET";
      int code = statusOf(status);
      boolean toget = 303 == code || ("POST".equals(method) && 307 != code && 308 != code);
      boolean cross = !Transfer.origin(next).equals(Transfer.origin(from));
      // A credential crosses origins only between two of the API's own.
      boolean leaves = cross
          && !(Origin.apiOrigin(ctx, url, link) && Origin.apiOrigin(ctx, next.toString(), link));
      Object body = toget ? null : def.get("body");

      if (toget && 303 != code && sendsFile(ctx, def)) {
        release(res);
        throw Transfer.redirectRefused(ctx, code,
            "it would send the request again without its file");
      }

      // A file transfer, or a body that carries a file, decides each hop for itself.
      if (transfer == null && body != null && Transfer.carriesFile(ctx)) {
        transfer = Map.of("direction", "write");
      }
      if (transfer != null) {
        if (cross) {
          Transfer.registerCapability(ctx, next);
        }
        Object[] resent = body == null ? new Object[] {null} : Transfer.resendBody(def);
        String why = Transfer.hopRefusal(ctx, transfer, def, from, next);
        if (why == null && resent == null) {
          why = "its body, a stream, cannot be sent again";
        }
        if (why != null) {
          release(res);
          throw Transfer.redirectRefused(ctx, code, why);
        }
        body = resent[0];
      }
      // A stream is read once, so it cannot be sent again either.
      else if (body != null && (cross || body instanceof InputStream)) {
        return res;
      }

      Map<String, Object> headers = new LinkedHashMap<>();
      if (def.get("headers") instanceof Map) {
        for (Map.Entry<String, Object> h : ((Map<String, Object>) def.get("headers")).entrySet()) {
          boolean dropped = (toget && h.getKey().toLowerCase(Locale.ROOT).startsWith("content-"))
              || (leaves && isCredential(ctx, h.getKey(), h.getValue()));
          if (!dropped) {
            headers.put(h.getKey(), h.getValue());
          }
        }
      }

      Map<String, Object> nextdef = new LinkedHashMap<>(def);
      nextdef.put("method", toget ? "GET" : method);
      nextdef.put("headers", headers);
      if (body == null) {
        nextdef.remove("body");
      }
      else {
        nextdef.put("body", body);
      }

      release(res);

      // A signature covers one request, so a hop is signed afresh while the
      // chain stays on the API's origins; once it has left them, no hop is
      // signed, and a bare request never is. A hop the GET-only guard refuses
      // is refused unsigned, as it is sent.
      left = left || leaves;
      SdkClient.Signer signer = ctx == null || ctx.client == null || Origin.isBare(def)
          ? null : ctx.client.signer;
      if (!left && signer != null
          && getOnlyRefusal(next.toString(), (String) nextdef.get("method")) == null) {
        nextdef = signer.sign(ctx, next.toString(), nextdef);
      }

      url = next.toString();
      def = nextdef;
    }
  }

  static int statusOf(Object status) {
    return status instanceof Number ? ((Number) status).intValue() : -1;
  }

  private static boolean sameOrigin(String a, String b) {
    try {
      return Transfer.origin(URI.create(a)).equals(Transfer.origin(URI.create(b)));
    }
    catch (RuntimeException e) {
      return false;
    }
  }

  // An answer the SDK does not hand on lets its body go, as the transport
  // gave it or as a Response: a reader held as both its stream and its body
  // is closed once.
  public static void release(Object res) {
    Object stream = res instanceof Response ? ((Response) res).stream
        : Struct.getprop(res, "stream", null);
    Object body = res instanceof Response ? ((Response) res).body
        : Struct.getprop(res, "body", null);
    close(stream);
    if (body != stream) {
      close(body);
    }
  }

  private static void close(Object body) {
    if (body instanceof java.io.Closeable) {
      try {
        ((java.io.Closeable) body).close();
      }
      catch (IOException e) {
        // Nothing more is read from it either way.
      }
    }
  }

  // A file transfer's body goes in pieces, as its clock has to see.
  private static HttpRequest.BodyPublisher held(byte[] body, Transfer.TransferClock clock) {
    return clock == null || clock.ticking == null || 0 == body.length
        ? HttpRequest.BodyPublishers.ofByteArray(body)
        : HttpRequest.BodyPublishers.fromPublisher(HttpRequest.BodyPublishers.ofInputStream(
            () -> clock.ticking.apply(new ByteArrayInputStream(body))), body.length);
  }

  // A file's answer is left unread, as a stream, whatever its status, and so is
  // each answer at a link, whose operation answers JSON; a raw text's success is
  // as well, for the bounded reader. Every other body is read whole as text, as
  // before.
  static Map<String, Object> defaultHttpFetch(Context ctx, String fullurl,
      Map<String, Object> fetchdef, String[] trust, Transfer.TransferClock clock) {
    Map<String, Object> transfer = Transfer.transferOf(ctx, fetchdef);
    boolean leg = transfer != null && Boolean.TRUE.equals(transfer.get("leg"));
    Object answer = ctx == null ? null : Struct.getprop(ctx.point, "response");
    boolean raw = leg || "raw".equals(Struct.getprop(answer, "kind"));
    String method = fetchdef.get("method") instanceof String
        ? (String) fetchdef.get("method") : "";
    if ("".equals(method)) {
      method = "GET";
    }
    SdkError refused = getOnlyRefusal(fullurl, method);
    if (refused != null) {
      throw refused;
    }

    // Every attempt and every hop: a file can have grown since the last one.
    Transfer.checkEmpty(ctx, fetchdef);
    Object body = fetchdef.get("body");
    if (body != null && !(body instanceof String || body instanceof byte[] || body instanceof InputStream)) {
      throw new SdkError("request_body_encode", Plain.formless(body, ""), null);
    }
    HttpRequest.BodyPublisher bodyPublisher = HttpRequest.BodyPublishers.noBody();
    if (body instanceof String && !"".equals(body)) {
      bodyPublisher = held(((String) body).getBytes(StandardCharsets.UTF_8), clock);
    }
    else if (body instanceof byte[]) {
      bodyPublisher = held((byte[]) body, clock);
    }
    else if (body instanceof InputStream) {
      // Given once: a client that sends a request again by itself would go on
      // from where the first try stopped.
      AtomicReference<InputStream> stream = new AtomicReference<>((InputStream) body);
      bodyPublisher = HttpRequest.BodyPublishers.ofInputStream(() -> stream.getAndSet(null));
      // The client sets the length itself: a declared one makes the body
      // fixed-length rather than chunked, and a length of 0 is noBody's alone.
      Object declared = Struct.getprop(fetchdef.get("headers"), "content-length", null);
      if (declared instanceof String && ((String) declared).matches("\\d{1,18}")) {
        long length = Long.parseLong((String) declared);
        bodyPublisher = 0 == length ? HttpRequest.BodyPublishers.noBody()
            : HttpRequest.BodyPublishers.fromPublisher(bodyPublisher, length);
      }
    }

    HttpRequest.Builder reqb;
    try {
      reqb = HttpRequest.newBuilder(URI.create(fullurl));
      // A publisher of nothing states a length of 0, which a GET has no use for.
      reqb = "GET".equals(method) && 0 == bodyPublisher.contentLength() ? reqb.GET()
          : reqb.method(method, bodyPublisher);
    }
    catch (RuntimeException e) {
      throw new RuntimeException("fetch: invalid url: " + fullurl, e);
    }
    // A bound in milliseconds, for a caller beneath the timeout feature.
    if (fetchdef.get("timeout") instanceof Number && 0 < ((Number) fetchdef.get("timeout")).longValue()) {
      reqb.timeout(java.time.Duration.ofMillis(((Number) fetchdef.get("timeout")).longValue()));
    }

    boolean hasUA = false;
    Object headersRaw = fetchdef.get("headers");
    if (headersRaw instanceof Map) {
      for (Map.Entry<String, Object> h : ((Map<String, Object>) headersRaw).entrySet()) {
        if (h.getValue() != null && !"content-length".equalsIgnoreCase(h.getKey())) {
          if ("user-agent".equalsIgnoreCase(h.getKey())) {
            hasUA = true;
          }
          reqb.setHeader(h.getKey(), Plain.headerText(h.getKey(), h.getValue()));
        }
      }
    }
    // Default User-Agent — some CDNs block Java's default. Use the project's
    // agent (main.kit.http.useragent, browser-shaped by default) unless the
    // caller already set one or the request is bare, and record it with the
    // headers the request sent.
    if (!hasUA && !Origin.isBare(fetchdef)) {
      String agent = "PROJECTUSERAGENT";
      reqb.setHeader("User-Agent", agent);
      if (headersRaw instanceof Map) {
        ((Map<String, Object>) headersRaw).put("user-agent", agent);
      }
    }

    HttpResponse<?> resp;
    // Closed once the answer is whole: the client fails one whose body closes before.
    AtomicReference<InputStream> opened = new AtomicReference<>();
    Object signal = fetchdef.get("signal");
    try {
      HttpRequest req = reqb.build();
      HttpResponse.BodyHandler<?> handler =
          raw ? HttpResponse.BodyHandlers.ofInputStream() : decodedText(ctx, opened);
      if (signal instanceof Future) {
        resp = awaitUntil(clientFor(fetchdef, trust).sendAsync(req, handler), (Future<?>) signal);
      }
      else {
        resp = clientFor(fetchdef, trust).send(req, handler);
      }
    }
    catch (Exception e) {
      throw new RuntimeException("fetch: " + e.getMessage(), e);
    }
    finally {
      ResultBody.cancel(opened.get());
    }

    Map<String, Object> headers = new LinkedHashMap<>();
    for (Map.Entry<String, List<String>> h : resp.headers().map().entrySet()) {
      List<String> vals = h.getValue();
      if (vals.size() == 1) {
        headers.put(h.getKey().toLowerCase(Locale.ROOT), vals.get(0));
      }
      else {
        headers.put(h.getKey().toLowerCase(Locale.ROOT), String.join(", ", vals));
      }
    }

    String bodyText;
    if (raw) {
      InputStream stream = decodedLate((InputStream) resp.body(),
          String.valueOf(headers.getOrDefault("content-encoding", ""))
              .trim().toLowerCase(Locale.ROOT));
      if (leg || resp.statusCode() < 300
          || Boolean.TRUE.equals(Struct.getprop(answer, "binary"))) {
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("status", resp.statusCode());
        out.put("statusText", statusText(resp.statusCode()));
        out.put("headers", headers);
        out.put("body", stream);
        out.put("url", fullurl);
        return out;
      }
      // The refusal of a raw text is read to a bound; the rest is let go.
      bodyText = new String(ResultBody.head(stream, ResultBody.ERROR_BODY_MAX),
          charsetOf(String.valueOf(headers.getOrDefault("content-type", ""))));
    }
    else {
      bodyText = resp.body() == null ? "" : (String) resp.body();
    }
    Object parsed = null;
    boolean unreadable = false;
    String jsonText = Media.jsonText(bodyText);
    if (!jsonText.isBlank()) {
      try {
        parsed = Json.parse(jsonText);
      }
      catch (RuntimeException e) {
        unreadable = true;
      }
    }
    Map<String, Object> out = new LinkedHashMap<>();
    out.put("status", resp.statusCode());
    out.put("statusText", statusText(resp.statusCode()));
    out.put("headers", headers);
    out.put("json", new Media.TextJson(bodyText, parsed));
    out.put("body", bodyText);
    out.put("unreadable", unreadable);
    // Where the answer came from, which the cost feature checks before it reads a price.
    out.put("url", fullurl);
    return out;
  }

  // The body as text, as BodyHandlers.ofString reads it, once a gzip or
  // deflate Content-Encoding is undone: HttpClient decodes none, and a server
  // may compress its answer whatever the request asked for.
  static HttpResponse.BodyHandler<String> decodedText(Context ctx,
      AtomicReference<InputStream> opened) {
    return info -> {
      String encoding = info.headers().firstValue("content-encoding").orElse("")
          .trim().toLowerCase(Locale.ROOT);
      String type = info.headers().firstValue("content-type").orElse("");
      Charset charset = charsetOf(type);
      ResultBody.Reading reading = ctx == null || ctx.point == null ? null
          : ResultBody.answerReader(ctx, info.statusCode(), Map.of("content-type", type,
              "content-length", info.headers().firstValue("content-length").orElse("")));
      if (reading != null && "events".equals(reading.reader())) {
        return HttpResponse.BodySubscribers.mapping(HttpResponse.BodySubscribers.ofInputStream(),
            in -> {
              opened.set(in);
              return eventText(in, encoding, charset, reading.takes());
            });
      }
      return HttpResponse.BodySubscribers.mapping(
          HttpResponse.BodySubscribers.ofByteArray(),
          bytes -> {
            try {
              return new String(decodeBody(bytes, encoding), charset);
            }
            catch (IOException e) {
              throw new UncheckedIOException(
                  "response body is not valid " + encoding + " data: " + e.getMessage(), e);
            }
          });
    };
  }

  // An event stream need not end: this stops just past the bound, and the
  // result step refuses the text by what is over. A reader waits for more
  // where its stream has more available, as an inflater always says it has.
  private static String eventText(InputStream in, String encoding, Charset charset, long takes) {
    StringBuilder out = new StringBuilder();
    char[] chunk = new char[8192];
    try {
      Reader reader = new InputStreamReader(new FilterInputStream(decodedStream(in, encoding)) {
        @Override
        public int available() {
          return 0;
        }
      }, charset);
      while (out.length() < takes) {
        int n = reader.read(chunk);
        if (n < 0) {
          break;
        }
        out.append(chunk, 0, n);
      }
    }
    catch (IOException e) {
      throw new UncheckedIOException(e.getMessage(), e);
    }
    return out.toString();
  }

  // A compressed stream is undone as it is read, so the bound counts the body
  // the caller gets. An empty one is empty. Deflate is zlib-wrapped, or raw as
  // some servers send it.
  static InputStream decodedStream(InputStream in, String encoding) throws IOException {
    boolean gzip = "gzip".equals(encoding) || "x-gzip".equals(encoding);
    if (!gzip && !"deflate".equals(encoding)) {
      return in;
    }
    BufferedInputStream buffered = new BufferedInputStream(in);
    buffered.mark(2);
    byte[] head = buffered.readNBytes(2);
    buffered.reset();
    if (0 == head.length) {
      return buffered;
    }
    if (gzip) {
      return new GZIPInputStream(buffered);
    }
    boolean zlib = head.length > 1 && (head[0] & 0x0f) == 8
        && (((head[0] & 0xff) << 8) | (head[1] & 0xff)) % 31 == 0;
    return new InflaterInputStream(buffered, new Inflater(!zlib));
  }

  // As decodedStream, from the first read on: an answer keeps its status where
  // its body is not what its header says.
  private static InputStream decodedLate(InputStream in, String encoding) {
    return new InputStream() {
      private InputStream decoded;

      @Override
      public int read() throws IOException {
        byte[] one = new byte[1];
        return read(one, 0, 1) < 0 ? -1 : one[0] & 0xff;
      }

      @Override
      public int read(byte[] buf, int off, int len) throws IOException {
        if (this.decoded == null) {
          this.decoded = decodedStream(in, encoding);
        }
        return this.decoded.read(buf, off, len);
      }

      @Override
      public void close() throws IOException {
        in.close();
      }
    };
  }

  static byte[] decodeBody(byte[] bytes, String encoding) throws IOException {
    try (InputStream in = decodedStream(
        new ByteArrayInputStream(bytes == null ? new byte[0] : bytes), encoding)) {
      return in.readAllBytes();
    }
  }

  static Charset charsetOf(String contentType) {
    for (String part : contentType.split(";")) {
      String[] kv = part.trim().split("=", 2);
      if (kv.length == 2 && "charset".equalsIgnoreCase(kv[0].trim())) {
        try {
          return Charset.forName(kv[1].trim().replace("\"", ""));
        }
        catch (RuntimeException e) {
          return StandardCharsets.UTF_8;
        }
      }
    }
    return StandardCharsets.UTF_8;
  }

  // HTTP/2 responses carry no reason phrase; use the standard text for
  // common codes so statusText stays informative.
  static String statusText(int status) {
    switch (status) {
      case 200: return "OK";
      case 201: return "Created";
      case 202: return "Accepted";
      case 204: return "No Content";
      case 301: return "Moved Permanently";
      case 302: return "Found";
      case 304: return "Not Modified";
      case 400: return "Bad Request";
      case 401: return "Unauthorized";
      case 403: return "Forbidden";
      case 404: return "Not Found";
      case 405: return "Method Not Allowed";
      case 408: return "Request Timeout";
      case 409: return "Conflict";
      case 422: return "Unprocessable Entity";
      case 425: return "Too Early";
      case 429: return "Too Many Requests";
      case 500: return "Internal Server Error";
      case 502: return "Bad Gateway";
      case 503: return "Service Unavailable";
      case 504: return "Gateway Timeout";
      default: return "";
    }
  }

  public static Object fetcher(Context ctx, String fullurl, Map<String, Object> fetchdef) {
    fetchdef = Origin.bareChecked(ctx, fullurl, fetchdef);

    if (!"live".equals(ctx.client.mode)) {
      throw ctx.makeError("fetch_mode_block",
          "Request blocked by mode: \"" + ctx.client.mode
              + "\" (URL was: \"" + fullurl + "\")");
    }

    if (Boolean.TRUE.equals(Option.featureOption(ctx, "test", "active"))) {
      throw ctx.makeError("fetch_test_block",
          "Request blocked as test feature is active"
              + " (URL was: \"" + fullurl + "\")");
    }

    Object sysFetch = Option.option(ctx, Option.OPTION.get("system.fetch"));

    if (sysFetch != null && !(sysFetch instanceof BiFunction)) {
      throw ctx.makeError("fetch_invalid",
          Option.path("system.fetch") + " is not a valid function");
    }
    Object system = sysFetch;

    // A file transfer is held to its connect and idle limits, whatever sends it.
    if (Transfer.transferOf(ctx, fetchdef) == null) {
      return send(ctx, system, fullurl, fetchdef, null);
    }
    Transfer.TransferClock clock = system == null ? new Transfer.TransferClock() : null;
    Object res = Transfer.timed(ctx, fetchdef,
        (def) -> send(ctx, system, fullurl, def, clock), clock);
    if (res instanceof RuntimeException) {
      throw (RuntimeException) res;
    }
    return res;
  }

  private static Object send(Context ctx, Object system, String fullurl,
      Map<String, Object> fetchdef, Transfer.TransferClock clock) {
    if (system == null) {
      return followRedirects(ctx, fullurl, fetchdef, clock);
    }
    BiFunction<String, Map<String, Object>, Object> supplied = (url, def) -> {
      Transfer.checkEmpty(ctx, def);
      return ((BiFunction<String, Map<String, Object>, Object>) system).apply(url, def);
    };
    // A supplied fetch decides redirects for itself, unless the request is
    // a file transfer or carries a file: then the hop rule holds around it.
    if (!Transfer.governed(ctx, fetchdef)) {
      return supplied.apply(fullurl, fetchdef);
    }
    return followRedirects(ctx, fullurl, fetchdef, supplied);
  }

  // The one way to send a request to another origin: bare, with the headers
  // given and nothing of the client's. A credential among them is the link's
  // own, sent as stated and masked for its call.
  public static Object bareRequest(Context ctx, String url, Map<String, Object> spec) {
    Map<String, Object> given = null == spec ? Map.of() : spec;
    Map<String, Object> headers = new LinkedHashMap<>();
    if (given.get("headers") instanceof Map) {
      for (Map.Entry<String, Object> h : ((Map<String, Object>) given.get("headers")).entrySet()) {
        String value = h.getValue() == null ? "null" : Plain.headerText(h.getKey(), h.getValue());
        headers.put(h.getKey().toLowerCase(Locale.ROOT), value);
        if (isCredential(ctx, h.getKey(), value)) {
          stated(ctx, value);
        }
      }
    }
    Object method = given.get("method");
    Map<String, Object> fetchdef = new LinkedHashMap<>();
    fetchdef.put("method", (method instanceof String && !"".equals(method)
        ? (String) method : "GET").toUpperCase(Locale.ROOT));
    fetchdef.put("headers", headers);
    for (String key : List.of("body", "signal", "transfer", "reopen")) {
      if (given.get(key) != null) {
        fetchdef.put(key, given.get(key));
      }
    }
    Map<String, Object> record = (Map<String, Object>) Origin.markBare(url, fetchdef).get("bare");
    Origin.bareSent(ctx, record, false);
    try {
      return ctx.utility.fetcher.fetch(ctx, url, fetchdef);
    }
    finally {
      Origin.bareSent(ctx, record, true);
    }
  }

  private static final Pattern SCHEME_TOKEN = Pattern.compile("^[A-Za-z][\\w.+-]*\\s+(\\S+)$");

  // The whole value, and the token after a scheme word.
  private static void stated(Context ctx, String value) {
    if (ctx.utility == null || ctx.utility.cleanAddCall == null) {
      return;
    }
    ctx.utility.cleanAddCall.apply(ctx, value);
    Matcher token = SCHEME_TOKEN.matcher(value.trim());
    if (token.matches()) {
      ctx.utility.cleanAddCall.apply(ctx, token.group(1));
    }
  }
}

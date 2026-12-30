// Behavioural tests for the hmac feature: each request the transport sends is
// signed as the API's scheme describes, afresh on every attempt.

package JAVAPACKAGE.sdktest.feature.hmac;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.lang.reflect.Method;
import java.net.URI;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.Base64;
import java.util.Collections;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.TreeMap;
import java.util.function.BiFunction;
import java.util.function.Consumer;
import java.util.function.Function;
import java.util.function.Supplier;
import java.util.logging.Handler;
import java.util.logging.LogRecord;
import java.util.logging.Logger;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpServer;

import org.junit.jupiter.api.Assumptions;
import org.junit.jupiter.api.Test;

import JAVAPACKAGE.core.Config;
import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Feature;
import JAVAPACKAGE.core.ProjectNameSDK;
import JAVAPACKAGE.core.SdkEntity;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.core.Utility;
import JAVAPACKAGE.feature.HmacFeature;
import JAVAPACKAGE.sdktest.RunnerSupport;
import JAVAPACKAGE.utility.Fetcher;
import JAVAPACKAGE.utility.Option;

@SuppressWarnings({"unchecked"})
public class HmacFeatureTest {

  // The vendor's published example request, and the same request as a POST.
  static final String APIKEY = "api_0c169931aa624727a6d7202ab1e9d320";
  static final String SECRET = "6bf6b48e1794489598bbef89aab69948";
  static final String NONCE = "42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67";
  static final long NOW = 1664932648L;
  static final String BASE = "https://api.payconex.net";
  static final String PATH =
      "/api/v4/accounts/220614966801/webhooks/wbh_5249941f13564471b3be9f96a6d532c1";
  static final String HEADER = "Hmac id=\"" + APIKEY + "\", nonce=\"" + NONCE
      + "\", timestamp=\"1664932648\", "
      + "response=\"9c478d98a80468e42c7acdcd070b7a531042725b28752e631d25118099f9460a\"";

  static final String POSTED_BODY =
      "{\"url\":\"https://example.test/hook\",\"events\":[\"payment.created\"]}";
  static final String POSTED_HEADER = "Hmac id=\"" + APIKEY + "\", nonce=\"" + NONCE
      + "\", timestamp=\"1664932648\", "
      + "response=\"71defdfbb5d3835c147534dd8f8d35cf17980f63d51984e73254b7641d227882\"";

  // The vendor's format as the generator compiles it.
  static final Map<String, Object> VENDOR_FORMAT = map(
      "header", "authorization",
      "value", List.of("Hmac id=\"", "id", "\", nonce=\"", "nonce", "\", timestamp=\"",
          "timestamp", "\", response=\"", "signature", "\""),
      "sign", List.of("", "method", " ", "path", "\n", "nonce", "\n", "timestamp", "\n\n",
          "bodyhash", ""),
      "digest", "sha256", "decode", "utf8", "output", "hex",
      "body", map("digest", "sha256", "output", "hex"),
      "nonce", map("bytes", 32, "output", "hex"),
      "time", "unix", "path", "path");

  static final Map<String, String> RFC4231_2 = Map.of(
      "key", "Jefe",
      "data", "what do ya want for nothing?",
      "sha256", "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843",
      "sha512", "164b7a7bfcf819e2e395fbe73b56e0a387bd64222e831fd610270cd7ea2505549758bf75c05a99"
          + "4a6d034f65f8f0e6fdcaeab1a34d4a6b4b636e070a38bce737");

  static final Map<String, Object> SCHEME = scheme();

  static final String NO_SCHEME = null == SCHEME ? "this SDK's API declares no hmac scheme" : null;

  static final String NO_VENDOR = null != NO_SCHEME ? NO_SCHEME
      : same(VENDOR_FORMAT, SCHEME.get("hmac")) ? null
      : "this SDK's hmac scheme does not sign as the vendor example does";

  static Map<String, Object> scheme() {
    Object schemes = Config.sharedConfig().get("schemes");
    for (Object s : schemes instanceof List ? (List<Object>) schemes : List.of()) {
      if ("hmac".equals(((Map<String, Object>) s).get("kind"))) {
        return (Map<String, Object>) s;
      }
    }
    return null;
  }

  // Compared as text, so a number's boxed type does not matter.
  static boolean same(Object a, Object b) {
    return canon(a).equals(canon(b));
  }

  static String canon(Object v) {
    if (v instanceof Map) {
      Map<String, String> out = new TreeMap<>();
      for (Map.Entry<String, Object> e : ((Map<String, Object>) v).entrySet()) {
        out.put(e.getKey(), canon(e.getValue()));
      }
      return out.toString();
    }
    if (v instanceof List) {
      List<String> out = new ArrayList<>();
      for (Object e : (List<Object>) v) {
        out.add(canon(e));
      }
      return out.toString();
    }
    return v instanceof Number ? String.valueOf(((Number) v).longValue()) : String.valueOf(v);
  }

  static Map<String, Object> map(Object... kv) {
    Map<String, Object> out = new LinkedHashMap<>();
    for (int i = 0; i + 1 < kv.length; i += 2) {
      out.put((String) kv[i], kv[i + 1]);
    }
    return out;
  }

  static String header() {
    return (String) ((Map<String, Object>) SCHEME.get("hmac")).get("header");
  }

  static boolean hashes() {
    Map<String, Object> fmt = (Map<String, Object>) SCHEME.get("hmac");
    return ((List<Object>) fmt.get("sign")).contains("bodyhash")
        || ((List<Object>) fmt.get("value")).contains("bodyhash");
  }

  static String without(String... names) {
    Object features = Config.sharedConfig().get("feature");
    for (String n : names) {
      if (!(features instanceof Map) || !((Map<String, Object>) features).containsKey(n)) {
        return "this SDK was generated without the " + n + " feature";
      }
    }
    return null;
  }

  static void skipUnless(String reason) {
    Assumptions.assumeTrue(null == reason, reason);
  }

  // Test mode answers from the mock unless the test feature is switched off, as
  // these clients' own transport must answer.
  static Object unmocked(Object feature) {
    Object carried = Config.sharedConfig().get("feature");
    if (!(carried instanceof Map) || null == ((Map<String, Object>) carried).get("test")) {
      return feature;
    }
    if (feature instanceof List) {
      List<Object> out = new ArrayList<>((List<Object>) feature);
      out.add(map("name", "test", "active", false));
      return out;
    }
    Map<String, Object> out = map("test", map("active", false));
    out.putAll((Map<String, Object>) feature);
    return out;
  }

  // A client of the hmac scheme, in test mode unless told otherwise, whose
  // transport records what it is sent and answers with the statuses given.
  static final class Client {
    final List<Map<String, Object>> sent = Collections.synchronizedList(new ArrayList<>());
    final ProjectNameSDK sdk;

    Client(Object feature, List<Integer> statuses, Map<String, Object> seam, boolean test,
        String id, String secret) {
      List<Integer> answers = null == statuses ? List.of(200) : statuses;
      BiFunction<String, Map<String, Object>, Object> fetch = (url, fetchdef) -> {
        int status;
        synchronized (sent) {
          Map<String, Object> req = new LinkedHashMap<>();
          req.put("url", url);
          req.put("method", fetchdef.get("method"));
          req.put("headers", fetchdef.get("headers") instanceof Map
              ? new LinkedHashMap<>((Map<String, Object>) fetchdef.get("headers"))
              : new LinkedHashMap<>());
          req.put("body", fetchdef.get("body"));
          sent.add(req);
          status = answers.get(Math.min(sent.size(), answers.size()) - 1);
        }
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("status", status);
        out.put("statusText", "");
        out.put("headers", map("content-type", "application/json"));
        out.put("json", (Supplier<Object>) () -> map("id", "i1"));
        out.put("body", "{\"id\":\"i1\"}");
        return out;
      };
      Map<String, Object> system = map("fetch", fetch);
      system.putAll(null == seam ? map("now", NOW, "nonce", NONCE) : seam);
      Map<String, Object> opts = RunnerSupport.schemeCredential(SCHEME,
          null == id ? APIKEY : id, null == secret ? SECRET : secret);
      opts.put("test", map("active", test));
      opts.put("base", BASE);
      opts.put("path", map("prefix", "", "suffix", ""));
      opts.put("auth", map("scheme", null == SCHEME ? null : SCHEME.get("name")));
      opts.put("system", system);
      opts.put("feature", unmocked(null == feature ? map("hmac", map("active", true)) : feature));
      this.sdk = new ProjectNameSDK(RunnerSupport.atPath(opts));
    }

    Client() {
      this(null, null, null, true, null, null);
    }

    Map<String, Object> get() {
      return sdk.direct(map("method", "GET", "path", PATH));
    }

    String sentHeader(int i) {
      return (String) ((Map<String, Object>) sent.get(i).get("headers")).get(header());
    }

    Map<String, Integer> signed() {
      for (Feature f : sdk.features) {
        if (f instanceof HmacFeature) {
          return Map.of("signed", ((HmacFeature) f).signed, "refused", ((HmacFeature) f).refused);
        }
      }
      return null;
    }
  }

  static Map<String, Integer> counts(int signed, int refused) {
    return Map.of("signed", signed, "refused", refused);
  }

  // The client signing with the format given in place of its API's.
  static ProjectNameSDK signingAs(ProjectNameSDK sdk, Map<String, Object> format) {
    for (Feature f : sdk.features) {
      if (f instanceof HmacFeature) {
        ((HmacFeature) f).format = format;
      }
    }
    return sdk;
  }

  // The vendor's format, with the entries given in place of its own.
  static Map<String, Object> vendorWith(Object... kv) {
    Map<String, Object> out = new LinkedHashMap<>(VENDOR_FORMAT);
    out.putAll(map(kv));
    return out;
  }

  // A local server recording each request, answering through the handler given.
  static final class Server implements AutoCloseable {
    final List<Map<String, Object>> seen = Collections.synchronizedList(new ArrayList<>());
    final HttpServer http;

    interface Answer {
      void answer(HttpExchange ex) throws IOException;
    }

    Server(Answer answer) throws IOException {
      http = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
      http.createContext("/", ex -> {
        Map<String, Object> headers = new LinkedHashMap<>();
        for (String name : ex.getRequestHeaders().keySet()) {
          headers.put(name.toLowerCase(Locale.ROOT), ex.getRequestHeaders().getFirst(name));
        }
        Map<String, Object> req = new LinkedHashMap<>();
        req.put("url", base() + ex.getRequestURI());
        req.put("method", ex.getRequestMethod());
        req.put("headers", headers);
        req.put("body", new String(ex.getRequestBody().readAllBytes(), StandardCharsets.UTF_8));
        seen.add(req);
        answer.answer(ex);
        ex.close();
      });
      http.start();
    }

    String base() {
      return "http://127.0.0.1:" + http.getAddress().getPort();
    }

    // A live client of this server, signing in the vendor's format.
    ProjectNameSDK client() {
      Map<String, Object> opts = RunnerSupport.schemeCredential(SCHEME, APIKEY, SECRET);
      opts.put("test", map("active", false));
      opts.put("base", base());
      opts.put("path", map("prefix", "", "suffix", ""));
      opts.put("auth", map("scheme", SCHEME.get("name")));
      opts.put("feature", map("hmac", map("active", true)));
      return signingAs(new ProjectNameSDK(RunnerSupport.atPath(opts)), VENDOR_FORMAT);
    }

    static void ok(HttpExchange ex) throws IOException {
      byte[] body = "{\"id\":\"i1\"}".getBytes(StandardCharsets.UTF_8);
      ex.getResponseHeaders().set("content-type", "application/json");
      ex.sendResponseHeaders(200, body.length);
      try (OutputStream out = ex.getResponseBody()) {
        out.write(body);
      }
    }

    @Override
    public void close() {
      http.stop(0);
    }
  }

  static Map<String, Integer> signedBy(ProjectNameSDK sdk) {
    for (Feature f : sdk.features) {
      if (f instanceof HmacFeature) {
        return counts(((HmacFeature) f).signed, ((HmacFeature) f).refused);
      }
    }
    return null;
  }

  static String verify(Map<String, Object> req) throws Exception {
    return verify(req, SECRET);
  }

  // What the JDK signs for a request the transport received, in the vendor's format.
  static String verify(Map<String, Object> req, String secret) throws Exception {
    Matcher m = Pattern.compile("nonce=\"([^\"]*)\", timestamp=\"([^\"]*)\", response=\"([^\"]*)\"")
        .matcher((String) ((Map<String, Object>) req.get("headers")).get("authorization"));
    assertTrue(m.find());
    Object body = req.get("body");
    String bodyhash = HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256")
        .digest((null == body ? "" : String.valueOf(body)).getBytes(StandardCharsets.UTF_8)));
    String data = req.get("method") + " " + URI.create((String) req.get("url")).getRawPath()
        + "\n" + m.group(1) + "\n" + m.group(2) + "\n\n" + bodyhash;
    assertEquals(HexFormat.of().formatHex(HmacFeature.hmac("sha256",
        secret.getBytes(StandardCharsets.UTF_8), data.getBytes(StandardCharsets.UTF_8))), m.group(3));
    return m.group(1);
  }

  static Object call(SdkEntity ent, String op, Map<String, Object> arg) {
    switch (op) {
      case "load": return ent.load(arg, null);
      case "list": return ent.list(arg, null);
      case "create": return ent.create(arg, null);
      case "update": return ent.update(arg, null);
      case "patch": return ent.patch(arg, null);
      default: return ent.remove(arg, null);
    }
  }

  static final List<String> OPS = List.of("create", "list", "load", "patch", "remove", "update");

  // The first operation, of those named, that completes against a plain 200:
  // with no arguments, else with every path parameter its points declare. Where
  // none does, an error not the SDK's own, or nothing tried, fails the search.
  static Function<ProjectNameSDK, Object> usableOp(List<String> only) throws Exception {
    List<Exception> failures = new ArrayList<>();
    Map<String, Object> entities = (Map<String, Object>) Config.sharedConfig().get("entity");
    Map<String, Method> accessors = new TreeMap<>();
    for (Method m : ProjectNameSDK.class.getMethods()) {
      if (SdkEntity.class.isAssignableFrom(m.getReturnType()) && 1 == m.getParameterCount()
          && Map.class.isAssignableFrom(m.getParameterTypes()[0])) {
        accessors.put(m.getName(), m);
      }
    }
    for (Method accessor : accessors.values()) {
      SdkEntity probe = (SdkEntity) accessor.invoke(new Client(map(), null, null, true, null, null).sdk,
          (Object) null);
      Object def = null == entities ? null : entities.get(probe.getName());
      Object ops = def instanceof Map ? ((Map<String, Object>) def).get("op") : null;
      if (!(ops instanceof Map)) {
        continue;
      }
      for (String op : only) {
        if (null == ((Map<String, Object>) ops).get(op)) {
          continue;
        }
        Map<String, Object> filled = new LinkedHashMap<>();
        Object points = ((Map<String, Object>) ((Map<String, Object>) ops).get(op)).get("points");
        for (Object point : points instanceof List ? (List<Object>) points : List.of()) {
          Object params = point instanceof Map
              ? JAVAPACKAGE.utility.struct.Struct.getpath(point, List.of("args", "params")) : null;
          for (Object p : params instanceof List ? (List<Object>) params : List.of()) {
            if (p instanceof Map && ((Map<String, Object>) p).get("name") instanceof String) {
              filled.put((String) ((Map<String, Object>) p).get("name"), "p1");
            }
          }
        }
        for (Map<String, Object> match : List.of(new LinkedHashMap<String, Object>(), filled)) {
          try {
            call((SdkEntity) accessor.invoke(new Client(map(), null, null, true, null, null).sdk,
                (Object) null), op, new LinkedHashMap<>(match));
          }
          catch (Exception e) {
            failures.add(e);
            continue;
          }
          return sdk -> {
            try {
              return call((SdkEntity) accessor.invoke(sdk, (Object) null), op,
                  new LinkedHashMap<>(match));
            }
            catch (ReflectiveOperationException e) {
              throw new IllegalStateException(e);
            }
          };
        }
      }
    }
    for (Exception e : failures) {
      if (!(e instanceof SdkError)) {
        throw e;
      }
    }
    if (failures.isEmpty() && null != entities) {
      for (Object def : entities.values()) {
        Object ops = def instanceof Map ? ((Map<String, Object>) def).get("op") : null;
        assertTrue(!(ops instanceof Map)
            || Collections.disjoint(((Map<String, Object>) ops).keySet(), only),
            "the search tried none of the operations this SDK declares");
      }
    }
    return null;
  }

  @Test
  void aGetIsSignedAsTheVendorExampleIs() {
    skipUnless(NO_VENDOR);
    Client c = new Client();
    Map<String, Object> res = c.get();
    assertEquals(true, res.get("ok"), String.valueOf(res.get("err")));
    assertEquals(HEADER, c.sentHeader(0));
    assertEquals(counts(1, 0), c.signed());
  }

  @Test
  void aPostHashesItsBodyExactlyAsSent() throws Exception {
    skipUnless(NO_VENDOR);
    Client c = new Client();
    Map<String, Object> res = c.sdk.direct(map("method", "POST", "path", PATH, "body", POSTED_BODY));
    assertEquals(true, res.get("ok"), String.valueOf(res.get("err")));
    assertEquals(POSTED_BODY, c.sent.get(0).get("body"));
    assertEquals(POSTED_HEADER, c.sentHeader(0));

    for (Object body : List.<Object>of(42, 2.5, true, false)) {
      c = new Client();
      res = c.sdk.direct(map("method", "POST", "path", PATH, "body", body));
      assertEquals(true, res.get("ok"), String.valueOf(res.get("err")));
      assertEquals(String.valueOf(body), c.sent.get(0).get("body"));
      verify(c.sent.get(0));
    }
  }

  @Test
  void theSigningPrimitiveMeetsRfc4231TestCase2() {
    for (String digest : List.of("sha256", "sha512")) {
      byte[] mac = HmacFeature.hmac(digest, RFC4231_2.get("key").getBytes(StandardCharsets.UTF_8),
          RFC4231_2.get("data").getBytes(StandardCharsets.UTF_8));
      assertEquals(RFC4231_2.get(digest), HexFormat.of().formatHex(mac), digest);
    }
  }

  @Test
  void anUntypedBodyIsSignedWithTheTypeItIsSentWith() throws Exception {
    skipUnless(NO_SCHEME);
    try (Server server = new Server(Server::ok)) {
      ProjectNameSDK sdk = signingAs(server.client(), vendorWith("sign",
          List.of("", "method", " ", "path", "\n", "contenttype", "\n", "nonce", "\n", "timestamp", "")));
      // The request reaches the signer untyped, whatever this SDK's default headers say.
      Utility utility = sdk.getRootCtx().utility;
      Utility.FetcherFn signing = utility.fetcher;
      utility.fetcher = (ctx, url, fetchdef) -> {
        Map<String, Object> def = new LinkedHashMap<>(fetchdef);
        Map<String, Object> headers = new LinkedHashMap<>((Map<String, Object>) fetchdef.get("headers"));
        headers.keySet().removeIf((k) -> "content-type".equalsIgnoreCase(k));
        def.put("headers", headers);
        return signing.fetch(ctx, url, def);
      };
      Map<String, Object> res = sdk.direct(map("method", "POST", "path", PATH, "body", POSTED_BODY));
      assertEquals(true, res.get("ok"), String.valueOf(res.get("err")));
      // java.net.http adds no Content-Type of its own, so none is signed or sent.
      Map<String, Object> sent = server.seen.get(0);
      assertEquals(POSTED_BODY, sent.get("body"));
      Object type = ((Map<String, Object>) sent.get("headers")).get("content-type");
      assertEquals(null, type);
      Matcher m = Pattern.compile("nonce=\"([^\"]*)\", timestamp=\"([^\"]*)\", response=\"([^\"]*)\"")
          .matcher((String) ((Map<String, Object>) sent.get("headers")).get("authorization"));
      assertTrue(m.find());
      String data = "POST " + PATH + "\n" + (null == type ? "" : type) + "\n" + m.group(1) + "\n"
          + m.group(2);
      assertEquals(HexFormat.of().formatHex(HmacFeature.hmac("sha256",
          SECRET.getBytes(StandardCharsets.UTF_8), data.getBytes(StandardCharsets.UTF_8))), m.group(3));
    }
  }

  @Test
  void aHexKeySignsAsTheBytesItSpells() throws Exception {
    skipUnless(NO_SCHEME);
    List<String> headers = new ArrayList<>();
    for (List<String> pair : List.of(List.of(RFC4231_2.get("key"), "utf8"), List.of("4a656665", "hex"))) {
      Client c = new Client(null, null, null, true, null, pair.get(0));
      signingAs(c.sdk, vendorWith("decode", pair.get(1)));
      Map<String, Object> res = c.get();
      assertEquals(true, res.get("ok"), String.valueOf(res.get("err")));
      assertEquals(counts(1, 0), c.signed(), pair.get(1));
      verify(c.sent.get(0), RFC4231_2.get("key"));
      headers.add((String) ((Map<String, Object>) c.sent.get(0).get("headers")).get("authorization"));
    }
    assertEquals(headers.get(0), headers.get(1));
  }

  @Test
  void aRedirectOnTheSameOriginIsSignedAfreshForItsOwnPath() throws Exception {
    skipUnless(NO_SCHEME);
    try (Server server = new Server(ex -> {
      if ("/first".equals(ex.getRequestURI().getPath())) {
        ex.getResponseHeaders().set("location", "/second");
        ex.sendResponseHeaders(307, -1);
      }
      else {
        Server.ok(ex);
      }
    })) {
      ProjectNameSDK sdk = server.client();
      Map<String, Object> res = sdk.direct(map("method", "GET", "path", "/first"));
      assertEquals(true, res.get("ok"), String.valueOf(res.get("err")));
      List<String> paths = new ArrayList<>();
      for (Map<String, Object> req : server.seen) {
        paths.add(URI.create((String) req.get("url")).getPath());
      }
      assertEquals(List.of("/first", "/second"), paths);
      assertNotEquals(verify(server.seen.get(0)), verify(server.seen.get(1)));
      assertEquals(counts(2, 0), signedBy(sdk));
    }
  }

  @Test
  void aRedirectChainThatHasLeftItsFirstOriginIsNeverSignedAgain() throws Exception {
    skipUnless(NO_SCHEME);
    List<String> trail = Collections.synchronizedList(new ArrayList<>());
    String[] back = new String[1];
    try (Server away = new Server(ex -> {
          String path = ex.getRequestURI().getPath();
          trail.add("away " + path);
          ex.getResponseHeaders().set("location", "/second".equals(path) ? "/third" : back[0]);
          ex.sendResponseHeaders(307, -1);
        });
        Server home = new Server(ex -> {
          String path = ex.getRequestURI().getPath();
          trail.add("home " + path);
          if ("/first".equals(path)) {
            ex.getResponseHeaders().set("location", away.base() + "/second");
            ex.sendResponseHeaders(307, -1);
          }
          else {
            Server.ok(ex);
          }
        })) {
      back[0] = home.base() + "/fourth";
      ProjectNameSDK sdk = home.client();
      Map<String, Object> res = sdk.direct(map("method", "GET", "path", "/first"));
      assertEquals(true, res.get("ok"), String.valueOf(res.get("err")));
      assertEquals(List.of("home /first", "away /second", "away /third", "home /fourth"), trail);
      verify(home.seen.get(0));
      for (Map<String, Object> req : List.of(away.seen.get(0), away.seen.get(1), home.seen.get(1))) {
        assertFalse(((Map<String, Object>) req.get("headers")).containsKey("authorization"),
            req.get("url") + " carries a signature");
      }
      assertEquals(counts(1, 0), signedBy(sdk));
    }
  }

  // A request to another origin goes bare: neither it nor a hop of it is
  // signed, and the credential it states goes as stated.
  @Test
  void aBareRequestIsNeverSignedNorIsAHopOfIt() throws Exception {
    skipUnless(NO_SCHEME);
    try (Server away = new Server(ex -> {
          if ("/hop".equals(ex.getRequestURI().getPath())) {
            ex.getResponseHeaders().set("location", "/landed");
            ex.sendResponseHeaders(302, -1);
          }
          else {
            Server.ok(ex);
          }
        });
        Server home = new Server(Server::ok)) {
      ProjectNameSDK sdk = home.client();
      Context ctx = sdk.getUtility().makeContext.apply(map("opname", "load"), sdk.getRootCtx());
      Object res = Fetcher.bareRequest(ctx, away.base() + "/hop",
          map("headers", map("Authorization", "Token STATED")));
      assertEquals(200, ((Map<String, Object>) res).get("status"));
      assertEquals(2, away.seen.size());
      for (Map<String, Object> req : away.seen) {
        assertEquals("Token STATED", ((Map<String, Object>) req.get("headers")).get("authorization"),
            req.get("url") + " was signed");
      }
      assertEquals(counts(0, 0), signedBy(sdk));

      Map<String, Object> own = sdk.direct(map("method", "GET", "path", "/own"));
      assertEquals(true, own.get("ok"), String.valueOf(own.get("err")));
      verify(home.seen.get(0));
      assertEquals(counts(1, 0), signedBy(sdk));
    }
  }

  // A hop to a server the request's point declares stays on the API's
  // origins, so it is signed again.
  @Test
  void aHopToAServerThePointDeclaresIsSignedAgain() throws Exception {
    skipUnless(NO_SCHEME);
    try (Server away = new Server(Server::ok);
        Server home = new Server(ex -> {
          ex.getResponseHeaders().set("location", away.base() + "/landed");
          ex.sendResponseHeaders(307, -1);
        })) {
      ProjectNameSDK sdk = home.client();
      Context ctx = sdk.getUtility().makeContext.apply(map("opname", "load",
          "point", map("servers", List.of(map("url", away.base() + "/api/2.0")))),
          sdk.getRootCtx());
      Object res = ctx.utility.fetcher.fetch(ctx, home.base() + "/up",
          map("method", "GET", "headers", new LinkedHashMap<String, Object>()));
      assertEquals(200, ((Map<String, Object>) res).get("status"));
      assertEquals(1, away.seen.size());
      String first = verify(home.seen.get(0));
      String again = verify(away.seen.get(0));
      assertNotEquals(first, again, "the hop to a declared server kept the first signature");
      assertEquals(counts(2, 0), signedBy(sdk));
    }
  }

  // Once a chain leaves the API's origins no later hop is signed, one back on
  // the API included.
  @Test
  void aHopAfterTheChainLeftTheApiIsNeverSigned() throws Exception {
    skipUnless(NO_SCHEME);
    String[] homebase = new String[1];
    try (Server away = new Server(ex -> {
          ex.getResponseHeaders().set("location", homebase[0] + "/home");
          ex.sendResponseHeaders(307, -1);
        });
        Server home = new Server(ex -> {
          if ("/away-back".equals(ex.getRequestURI().getPath())) {
            ex.getResponseHeaders().set("location",
                away.base().replace("127.0.0.1", "localhost") + "/back");
            ex.sendResponseHeaders(307, -1);
          }
          else {
            Server.ok(ex);
          }
        })) {
      homebase[0] = home.base();
      ProjectNameSDK sdk = home.client();
      Context ctx = sdk.getUtility().makeContext.apply(map("opname", "load",
          "point", map("servers", List.of(map("url", away.base() + "/api/2.0")))),
          sdk.getRootCtx());
      Object res = ctx.utility.fetcher.fetch(ctx, home.base() + "/away-back",
          map("method", "GET", "headers", new LinkedHashMap<String, Object>()));
      assertEquals(200, ((Map<String, Object>) res).get("status"));
      assertEquals(counts(1, 0), signedBy(sdk));
      List<String> seen = new ArrayList<>();
      for (Server server : List.of(home, away)) {
        for (Map<String, Object> req : server.seen) {
          seen.add((server == home ? "home " : "away ") + URI.create((String) req.get("url")).getPath()
              + (null == ((Map<String, Object>) req.get("headers")).get("authorization") ? " -" : " signed"));
        }
      }
      assertEquals(List.of("home /away-back signed", "home /home -", "away /back -"), seen);
    }
  }

  @Test
  void aRetryIsSignedAfreshWhereverHmacIsActivated() throws Exception {
    skipUnless(null != NO_SCHEME ? NO_SCHEME : without("retry"));
    Map<String, Object> retry = map("name", "retry", "active", true, "delay", map("min", 1), "jitter", false);
    Map<String, Object> signer = map("name", "hmac", "active", true);
    for (List<Object> feature : List.of(List.<Object>of(signer, retry), List.<Object>of(retry, signer))) {
      Client c = new Client(feature, List.of(503, 200), map("now", NOW), true, null, null);
      Map<String, Object> res = c.get();
      assertEquals(true, res.get("ok"), String.valueOf(res.get("err")));
      assertEquals(2, c.sent.size());
      assertNotEquals(c.sentHeader(0), c.sentHeader(1), "one signature per attempt");
      if (null == NO_VENDOR) {
        assertNotEquals(verify(c.sent.get(0)), verify(c.sent.get(1)));
      }
      assertEquals(counts(2, 0), c.signed());
    }
  }

  @Test
  void aRetriedWriteKeepsItsIdempotencyKeyAndIsSignedAfresh() throws Exception {
    skipUnless(null != NO_SCHEME ? NO_SCHEME : without("retry", "idempotency"));
    Function<ProjectNameSDK, Object> write = usableOp(List.of("create", "update", "remove"));
    Assumptions.assumeTrue(null != write, "no write of this SDK completes against a plain 200");
    Client c = new Client(List.of(
        map("name", "idempotency", "active", true),
        map("name", "retry", "active", true, "delay", map("min", 1), "jitter", false),
        map("name", "hmac", "active", true)), List.of(503, 200), map("now", NOW), true, null, null);
    write.apply(c.sdk);
    assertEquals(2, c.sent.size());
    Object first = ((Map<String, Object>) c.sent.get(0).get("headers")).get("Idempotency-Key");
    assertTrue(first instanceof String
        && first.equals(((Map<String, Object>) c.sent.get(1).get("headers")).get("Idempotency-Key")),
        "one key for both");
    assertNotEquals(c.sentHeader(0), c.sentHeader(1), "one signature per attempt");
  }

  @Test
  void aResponseServedFromTheCacheIsNeverSigned() {
    skipUnless(null != NO_SCHEME ? NO_SCHEME : without("cache"));
    Client c = new Client(List.of(map("name", "cache", "active", true, "ttl", 10000),
        map("name", "hmac", "active", true)), null, null, true, null, null);
    c.get();
    c.get();
    assertEquals(1, c.sent.size());
    assertEquals(counts(1, 0), c.signed());
  }

  @Test
  void aStreamBodyIsRefusedNamingItBeforeItIsSent() {
    skipUnless(NO_SCHEME);
    Assumptions.assumeTrue(hashes(), "this SDK's hmac scheme does not hash the body");
    Client c = new Client();
    Map<String, Object> res = c.sdk.direct(map("method", "POST", "path", PATH,
        "body", new ByteArrayInputStream(new byte[] {1, 2, 3})));
    assertEquals(false, res.get("ok"));
    assertTrue(res.get("err") instanceof SdkError, String.valueOf(res.get("err")));
    assertEquals("hmac_body", ((SdkError) res.get("err")).code);
    assertTrue(String.valueOf(((SdkError) res.get("err")).getMessage()).contains("a stream body"));
    assertEquals(0, c.sent.size());
    assertEquals(counts(0, 1), c.signed());
  }

  @Test
  void theTimeAndNonceOptionsAreReadInTestModeOnly() {
    skipUnless(NO_SCHEME);
    Client first = new Client();
    Client second = new Client();
    first.get();
    second.get();
    assertEquals(first.sentHeader(0), second.sentHeader(0));

    Client live = new Client(null, null, null, false, null, null);
    live.get();
    assertNotEquals(first.sentHeader(0), live.sentHeader(0));
    assertFalse(live.sentHeader(0).contains(NONCE));
  }

  @Test
  void aTestClientWithoutItsCredentialsIsSentUnsigned() {
    skipUnless(NO_SCHEME);
    Client c = new Client(null, null, null, true, "", "");
    assertEquals(true, c.get().get("ok"));
    assertFalse(((Map<String, Object>) c.sent.get(0).get("headers")).containsKey(header()));
    assertEquals(counts(0, 0), c.signed());
  }

  // Whether the project requires the credential of the set the scheme is sent alone in.
  static final boolean REQUIRED = required();

  static boolean required() {
    for (Map<String, Object> set : RunnerSupport.sets()) {
      List<Map<String, Object>> inset = Option.setSchemes(set);
      if (null != SCHEME && 1 == inset.size()
          && Objects.equals(SCHEME.get("name"), inset.get(0).get("name"))) {
        return set.get("credential") instanceof List<?> list && !list.isEmpty();
      }
    }
    return false;
  }

  // Switched off by name: an empty map keeps a model default that turns it on.
  // Where the project requires the credential the client is refused; else it
  // sends the request unsigned, and the refusal names the feature.
  @Test
  void aLiveClientWithoutTheFeatureIsRefusedOnlyWhereItsCredentialIsRequired() {
    skipUnless(NO_SCHEME);
    Map<String, Object> off = map("hmac", map("active", false));
    if (REQUIRED) {
      RuntimeException err = assertThrows(RuntimeException.class,
          () -> new Client(off, null, null, false, null, null));
      assertTrue(Pattern.compile("hmac_inactive|signs every request").matcher(
          err.toString() + " " + err.getMessage()).find(), err.toString());
      return;
    }
    Client c = new Client(off, List.of(401), null, false, null, null);
    Utility utility = c.sdk.getUtility();
    Map<String, Object> point = map("parts", new ArrayList<>(), "args", map("params", new ArrayList<>()),
        "params", new ArrayList<>(), "alias", map(), "transform", map());
    Context ctx = utility.makeContext.apply(map("opname", "list", "point", point), c.sdk.getRootCtx());
    utility.makeSpec.apply(ctx);
    utility.makeRequest.apply(ctx);
    utility.makeResponse.apply(ctx);
    assertEquals(1, c.sent.size(), "one request");
    assertFalse(((Map<String, Object>) c.sent.get(0).get("headers")).containsKey(header()), "signed");
    assertEquals(401, ctx.result.status);
    assertNotNull(ctx.result.err, "a 401 without its error");
    assertTrue(String.valueOf(ctx.result.err.getMessage()).endsWith(": the hmac feature is not active"),
        "the refusal should name the feature: " + ctx.result.err.getMessage());
    System.out.println("hmac: a client without the feature constructed and its 401 named the feature");
  }

  @Test
  void neitherACredentialNorASignatureReachesADiagnostic() throws Exception {
    skipUnless(NO_SCHEME);
    String id = "CANARY-ID-r4t7y1u3i9";
    String secret = "CANARY-SECRET-o2p5a8s1d4";
    List<String> forms = new ArrayList<>();
    for (String v : List.of(id, secret)) {
      forms.add(v);
      forms.add(Base64.getEncoder().encodeToString(v.getBytes(StandardCharsets.UTF_8)));
      forms.add(URLEncoder.encode(v, StandardCharsets.UTF_8));
    }
    List<Object> records = Collections.synchronizedList(new ArrayList<>());
    Consumer<Map<String, Object>> sink = records::add;
    Logger logger = Logger.getLogger("hmac.test.sweep");
    logger.setUseParentHandlers(false);
    logger.addHandler(new Handler() {
      @Override
      public void publish(LogRecord rec) {
        records.add(rec.getMessage());
      }

      @Override
      public void flush() {}

      @Override
      public void close() {}
    });

    Map<String, Object> feature = map("hmac", map("active", true));
    if (null == without("log")) {
      feature.put("log", map("active", true, "logger", logger));
    }
    if (null == without("debug")) {
      feature.put("debug", map("active", true, "trace", true, "sink", sink));
    }
    if (null == without("audit")) {
      feature.put("audit", map("active", true, "sink", sink));
    }
    if (null == without("telemetry")) {
      feature.put("telemetry", map("active", true, "exporter", sink));
    }

    // Each call is answered once with success and once with a failure.
    Function<ProjectNameSDK, Object> op = usableOp(OPS);
    Client c = new Client(feature, List.of(200, 401, 200, 401), null, true, id, secret);
    List<Object> results = new ArrayList<>();
    for (int i = 0; null != op && i < 2; i++) {
      try {
        results.add(op.apply(c.sdk));
      }
      catch (RuntimeException e) {
        results.add(e);
        results.add(e.getMessage());
      }
    }
    for (String body : java.util.Arrays.asList(null, POSTED_BODY)) {
      Map<String, Object> res = c.sdk.direct(map("method", null == body ? "GET" : "POST",
          "path", PATH, "body", body));
      results.add(res);
      results.add(res.get("err"));
    }
    System.out.println("hmac: swept " + (null == op ? 0 : 2)
        + " operation call(s), 2 direct call(s)");

    assertFalse(c.sent.isEmpty());
    for (int i = 0; i < c.sent.size(); i++) {
      assertNotNull(c.sentHeader(i), "request " + i + " is signed");
    }
    if (null != op && 1 < feature.size()) {
      assertFalse(records.isEmpty(), "the diagnostics recorded the calls they are swept for");
    }

    String swept = records + " " + results + " " + c.sdk;
    List<String> values = new ArrayList<>(forms);
    for (int i = 0; i < c.sent.size(); i++) {
      values.add(c.sentHeader(i));
    }
    for (String value : values) {
      assertFalse(swept.contains(value), "emitted: " + value);
    }
  }
}

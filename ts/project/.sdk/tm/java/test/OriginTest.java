package JAVAPACKAGE.sdktest;

// The origin rule: the API's credentials go only to the API's origins, and a
// bare request to any other carries nothing of the client's. Through the
// client's own fetcher, against two listeners. No case names an entity of
// this SDK's model.

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.junit.jupiter.api.Assertions.fail;

import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Collections;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.TreeMap;
import java.util.concurrent.Executors;
import java.util.function.BiFunction;
import java.util.function.Function;
import java.util.function.Supplier;

import com.sun.net.httpserver.HttpServer;

import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.Test;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.ProjectNameSDK;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.core.Utility;
import JAVAPACKAGE.utility.Fetcher;
import JAVAPACKAGE.utility.Origin;
import JAVAPACKAGE.utility.struct.Struct;

@SuppressWarnings({"unchecked"})
public class OriginTest {

  static final String KEY = "APIKEY-canary-k4f8w2";
  static final String BEARER = "BEARER-canary-b7d2x5";
  static final String OPT = "OPTION-canary-o5h3j7";
  static final String COOKIE = "COOKIE-canary-c2m8l6";
  static final String STATED = "STATED-canary-l1k5m3";

  record Arrival(String where, String host, String method, String path,
      Map<String, String> headers, String body) {}

  static final List<Arrival> ARRIVALS = Collections.synchronizedList(new ArrayList<>());

  static HttpServer api;
  static HttpServer other;
  static String apibase;
  // One listener, reached by two names: a declared server, and another host.
  static String declared;
  static String otherhost;

  static Map<String, Object> map(Object... kv) {
    Map<String, Object> out = new LinkedHashMap<>();
    for (int i = 0; i + 1 < kv.length; i += 2) {
      out.put((String) kv[i], kv[i + 1]);
    }
    return out;
  }

  static HttpServer listener(String where) throws IOException {
    HttpServer one = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
    one.setExecutor(Executors.newCachedThreadPool());
    one.createContext("/", (ex) -> {
      String body = new String(ex.getRequestBody().readAllBytes(), StandardCharsets.UTF_8);
      Map<String, String> headers = new TreeMap<>();
      for (Map.Entry<String, List<String>> h : ex.getRequestHeaders().entrySet()) {
        headers.put(h.getKey().toLowerCase(Locale.ROOT), String.join(", ", h.getValue()));
      }
      String path = ex.getRequestURI().getPath();
      ARRIVALS.add(new Arrival(where, headers.get("host"), ex.getRequestMethod(), path,
          headers, body));
      String location = "api".equals(where)
          ? ("/up".equals(path) ? declared + "/landed"
              : "/up-other".equals(path) ? otherhost + "/landed" : null)
          : ("/hop".equals(path) ? otherhost + "/landed"
              : "/hop-same".equals(path) ? "/landed" : null);
      if (null != location) {
        ex.getResponseHeaders().set("location", location);
        ex.sendResponseHeaders("api".equals(where) ? 307 : 302, -1);
        ex.close();
        return;
      }
      byte[] out = "{}".getBytes(StandardCharsets.UTF_8);
      ex.getResponseHeaders().set("content-type", "application/json");
      boolean head = "HEAD".equals(ex.getRequestMethod());
      ex.sendResponseHeaders("/denied".equals(path) ? 403 : 200, head ? -1 : out.length);
      if (!head) {
        try (OutputStream os = ex.getResponseBody()) {
          os.write(out);
        }
      }
      ex.close();
    });
    one.start();
    return one;
  }

  @BeforeAll
  public static void listen() throws Exception {
    api = listener("api");
    other = listener("other");
    apibase = "http://127.0.0.1:" + api.getAddress().getPort();
    declared = "http://127.0.0.1:" + other.getAddress().getPort();
    otherhost = "http://localhost:" + other.getAddress().getPort();
  }

  @AfterAll
  public static void close() {
    for (HttpServer one : new HttpServer[] {api, other}) {
      if (one != null) {
        one.stop(0);
      }
    }
  }

  static List<Arrival> at(String where) {
    synchronized (ARRIVALS) {
      return ARRIVALS.stream().filter((a) -> where.equals(a.where())).toList();
    }
  }

  // A live client of the API listener, its credential placed where this SDK
  // places one, beside a header and a cookie set as options.
  static ProjectNameSDK client(Map<String, Object> extra) {
    Map<String, Object> opts = map("base", apibase, "apikey", KEY,
        "headers", map("x-opt", OPT, "cookie", "sid=" + COOKIE));
    if (null != extra) {
      opts.putAll(extra);
    }
    Map<String, Object> keyed = RunnerSupport.keyed(opts);
    return new ProjectNameSDK(RunnerSupport.atPath(
        null != keyed ? keyed : RunnerSupport.signed(opts)));
  }

  static Context ctx(ProjectNameSDK client, Map<String, Object> point) {
    Map<String, Object> ctxmap = map("opname", "load");
    if (null != point) {
      ctxmap.put("point", point);
    }
    return client.getUtility().makeContext.apply(ctxmap, client.getRootCtx());
  }

  static int status(Object res) {
    Object status = Struct.getprop(res, "status", null);
    return status instanceof Number ? ((Number) status).intValue() : -1;
  }

  static Map<String, Object> stated() {
    return map("Content-Type", "application/octet-stream", "Range", "bytes=0-9");
  }

  static SdkError refused(Runnable run) {
    try {
      run.run();
    }
    catch (SdkError err) {
      return err;
    }
    fail("expected a refusal");
    return null;
  }

  // --- apiOrigin -------------------------------------------------------------

  @Test
  public void apiOrigin_theBaseAServerThePointDeclaresAndALinksOriginAreTheApis() {
    ProjectNameSDK client = ProjectNameSDK.testSDK(null, RunnerSupport.atPath(
        map("base", "https://api.example.test/v1")));
    Context none = ctx(client, null);
    for (String url : List.of("https://api.example.test/v2/x", "https://API.example.test",
        "https://api.example.test:443/x", "HTTPS://api.example.test/v1/a?b=c#d")) {
      assertTrue(Origin.apiOrigin(none, url), url);
    }

    Map<String, Object> point = map("servers", List.of(
        map("url", "https://upload.example.test/api/2.0"),
        map("url", "https://{region}.example.test")));
    assertTrue(Origin.apiOrigin(ctx(client, point), "https://upload.example.test/v1/x"));

    Map<String, Object> link = map("origins", List.of("https://files.example.test"));
    assertTrue(Origin.apiOrigin(none, "https://files.example.test/a/b", link));
  }

  @Test
  public void apiOrigin_anotherPointsServerAnotherHostAndAnUnreadableUrlAreNot() {
    ProjectNameSDK client = ProjectNameSDK.testSDK(null, RunnerSupport.atPath(
        map("base", "https://api.example.test/v1")));
    Context none = ctx(client, null);
    List<Object> urls = new ArrayList<>(List.of("http://api.example.test/v1/x",
        "https://api.example.test:8443/v1/x", "https://upload.example.test/v1/x",
        "https://example.test/v1", "https://api.example.test.evil.test/v1",
        "https://user:pw@api.example.test.evil.test/", "//api.example.test/x", "/v1/x", "v1/x",
        "", "not a url", "file:///etc/passwd", 42));
    urls.add(null);
    for (Object url : urls) {
      assertFalse(Origin.apiOrigin(none, url), String.valueOf(url));
    }

    Map<String, Object> point = map("servers", List.of(
        map("url", "https://upload.example.test/api/2.0"),
        map("url", "https://{region}.example.test")));
    Context pointed = ctx(client, point);
    assertFalse(Origin.apiOrigin(ctx(client, map("servers", List.of())),
        "https://upload.example.test/v1/x"), "another point's server");
    assertFalse(Origin.apiOrigin(pointed, "http://upload.example.test/v1/x"));
    assertFalse(Origin.apiOrigin(pointed, "https://eu.example.test/x"),
        "a server still naming a variable");

    assertFalse(Origin.apiOrigin(none, "https://files.example.test/a",
        map("origins", List.of())));
    assertFalse(Origin.apiOrigin(none, "https://files.example.test:444/a",
        map("origins", List.of("https://files.example.test"))));

    ProjectNameSDK local = ProjectNameSDK.testSDK(null, RunnerSupport.atPath(
        map("base", declared)));
    assertTrue(Origin.apiOrigin(ctx(local, null), declared + "/x"));
    assertFalse(Origin.apiOrigin(ctx(local, null), otherhost + "/x"),
        "127.0.0.1 and localhost are two origins");
  }

  // --- the bare request -------------------------------------------------------

  @Test
  public void bareRequest_anotherOriginIsSentNothingOfTheClients() {
    ARRIVALS.clear();
    ProjectNameSDK client = client(null);
    Context ctx = ctx(client, null);

    // The control: the API is sent the options' header and cookie, and the
    // credential where this SDK places one.
    Map<String, Object> prepared = client.prepare(map("path", "/ok"));
    List<String> canaries = new ArrayList<>(List.of(KEY, OPT, COOKIE));
    for (Object value : ((Map<String, Object>) prepared.get("headers")).values()) {
      if (value instanceof String && ctx.utility.cleanSecret.apply(ctx, "x-probe", value)) {
        canaries.add((String) value);
      }
    }
    assertEquals(200, status(ctx.utility.fetcher.fetch(ctx, (String) prepared.get("url"),
        prepared)));
    Arrival control = at("api").get(0);
    assertEquals(OPT, control.headers().get("x-opt"));
    assertTrue(String.valueOf(control.headers().get("cookie")).contains(COOKIE));
    for (String canary : canaries.subList(3, canaries.size())) {
      assertTrue(control.headers().containsValue(canary), "the API was not sent " + canary);
    }

    for (String method : List.of("GET", "HEAD", "PUT")) {
      Map<String, Object> spec = map("method", method, "headers", stated());
      if ("PUT".equals(method)) {
        spec.put("body", "BYTES");
      }
      assertEquals(403, status(Fetcher.bareRequest(ctx, declared + "/denied", spec)), method);
    }

    List<Arrival> away = at("other");
    assertEquals(3, away.size());
    for (Arrival a : away) {
      assertEquals("application/octet-stream", a.headers().get("content-type"), a.method());
      assertEquals("bytes=0-9", a.headers().get("range"), a.method());
      assertNotEquals("PROJECTUSERAGENT", a.headers().get("user-agent"), a.method());
      for (String name : List.of("authorization", "cookie", "x-opt", "x-api-key")) {
        assertNull(a.headers().get(name), a.method() + " " + name);
      }
      for (String canary : canaries) {
        assertFalse(a.headers().toString().contains(canary) || a.path().contains(canary),
            a.method() + " carries " + canary);
      }
    }
  }

  @Test
  public void bareRequest_aCredentialTheLinkStatesIsSentAsStatedAndMaskedFromThenOn() {
    ARRIVALS.clear();
    ProjectNameSDK client = client(map("auth", null));
    Context ctx = ctx(client, null);
    assertFalse(ctx.utility.cleanSecret.apply(ctx, "x-note", "Token " + STATED));

    assertEquals(200, status(Fetcher.bareRequest(ctx, declared + "/landed", map("method", "GET",
        "headers", map("authorization", "Token " + STATED, "x-amz-meta-note", "kept")))));
    Arrival a = at("other").get(0);
    assertEquals("Token " + STATED, a.headers().get("authorization"));
    assertEquals("kept", a.headers().get("x-amz-meta-note"));

    assertTrue(ctx.utility.cleanSecret.apply(ctx, "x-note", "Token " + STATED));
    assertFalse(String.valueOf(ctx.utility.clean.apply(ctx, map("note", "the token is " + STATED)))
        .contains(STATED));
  }

  @Test
  public void bareRequest_aRedirectedOneKeepsItsCredentialOnItsOwnOrigin() {
    ARRIVALS.clear();
    Context ctx = ctx(client(map("auth", null)), null);
    for (String path : List.of("/hop-same", "/hop")) {
      assertEquals(200, status(Fetcher.bareRequest(ctx, declared + path,
          map("method", "GET", "headers", map("authorization", "Token " + STATED)))));
    }
    List<String> seen = new ArrayList<>();
    for (Arrival a : at("other")) {
      seen.add(a.host() + a.path() + " " + a.headers().getOrDefault("authorization", "-"));
      assertNotEquals("PROJECTUSERAGENT", a.headers().get("user-agent"), a.path());
    }
    String one = declared.substring(7);
    String two = otherhost.substring(7);
    assertEquals(List.of(one + "/hop-same Token " + STATED, one + "/landed Token " + STATED,
        one + "/hop Token " + STATED, two + "/landed -"), seen);
  }

  @Test
  public void bareRequest_aStreamBodyReachesAnotherOriginWithItsBytes() {
    ARRIVALS.clear();
    Context ctx = ctx(client(map("auth", null)), null);
    assertEquals(200, status(Fetcher.bareRequest(ctx, declared + "/landed", map("method", "PUT",
        "headers", map("content-type", "application/octet-stream"),
        "body", new ByteArrayInputStream("STREAMED-BYTES".getBytes(StandardCharsets.UTF_8))))));
    assertEquals(1, at("other").size());
    assertNotEquals("PROJECTUSERAGENT", at("other").get(0).headers().get("user-agent"));
    assertEquals("STREAMED-BYTES", at("other").get(0).body());
  }

  // A test-only wrapper beneath every feature, through options.utility: it
  // changes what reaches the base transport, which a recording system.fetch
  // stands in for the network beneath.
  static ProjectNameSDK wrapped(Function<Map<String, Object>, Map<String, Object>> change,
      List<String> sent) {
    BiFunction<String, Map<String, Object>, Object> recorder = (url, def) -> {
      sent.add(url);
      Map<String, Object> out = map("status", 200, "statusText", "OK",
          "headers", map("content-type", "application/json"));
      out.put("json", (Supplier<Object>) () -> map());
      return out;
    };
    Utility.FetcherFn wrapper = (ctx, url, def) -> Fetcher.fetcher(ctx, url, change.apply(def));
    return new ProjectNameSDK(RunnerSupport.atPath(map("base", apibase, "apikey", KEY,
        "auth", null, "system", map("fetch", recorder), "utility", map("fetcher", wrapper))));
  }

  static Map<String, Object> headed(Map<String, Object> def, Object headers) {
    Map<String, Object> out = new LinkedHashMap<>(def);
    out.put("headers", headers);
    return out;
  }

  static Map<String, Object> plus(Map<String, Object> def, String name, Object value) {
    Map<String, Object> headers = new LinkedHashMap<>((Map<String, Object>) def.get("headers"));
    headers.put(name, value);
    return headed(def, headers);
  }

  @Test
  public void bareRequest_aWrapperThatAddsChangesOrRespellsAHeaderFailsIt() {
    Map<String, Function<Map<String, Object>, Map<String, Object>>> changes = new LinkedHashMap<>();
    changes.put("x-added", (def) -> plus(def, "x-added", "added-value"));
    changes.put("x-added ", (def) -> {
      ((Map<String, Object>) def.get("headers")).put("X-Added", "added-value");
      return def;
    });
    changes.put("range", (def) -> plus(def, "range", "bytes=0-99999"));
    changes.put("range ", (def) -> plus(def, "range", null));
    changes.put("authorization", (def) -> plus(def, "Authorization", "Bearer " + BEARER));

    for (Map.Entry<String, Function<Map<String, Object>, Map<String, Object>>> change
        : changes.entrySet()) {
      String name = change.getKey().trim();
      List<String> sent = Collections.synchronizedList(new ArrayList<>());
      ProjectNameSDK client = wrapped(change.getValue(), sent);
      Context ctx = ctx(client, null);
      for (String method : List.of("GET", "HEAD", "PUT")) {
        Map<String, Object> headers = stated();
        headers.put("authorization", "Token " + STATED);
        Map<String, Object> spec = map("method", method, "headers", headers);
        if ("PUT".equals(method)) {
          spec.put("body", "BYTES");
        }
        SdkError err = refused(() -> Fetcher.bareRequest(ctx, declared + "/landed", spec));
        assertEquals("binary_link_refused", err.code, change.getKey() + method);
        assertTrue(err.getMessage().contains(name), err.getMessage());
        for (String value : List.of("added-value", "99999", BEARER, STATED)) {
          assertFalse(err.getMessage().contains(value), err.getMessage());
        }
      }
      assertEquals(List.of(), sent, change.getKey() + ": a refused request was sent");

      ctx.utility.fetcher.fetch(ctx, apibase + "/ok", map("method", "GET",
          "headers", map("x-opt", OPT)));
      assertEquals(List.of(apibase + "/ok"), sent, change.getKey() + ": the API request");
    }
  }

  @Test
  public void bareRequest_headersHandedOnInAnotherCarrierAreReadOrRefused() {
    Map<String, Function<Map<String, Object>, Object>> carriers = new LinkedHashMap<>();
    carriers.put("a hash map", (headers) -> {
      Map<String, Object> out = new HashMap<>(headers);
      out.put("authorization", "Bearer " + BEARER);
      return out;
    });
    carriers.put("a map without case", (headers) -> {
      Map<String, Object> out = new TreeMap<>(String.CASE_INSENSITIVE_ORDER);
      out.putAll(headers);
      out.put("Authorization", "Bearer " + BEARER);
      return out;
    });
    carriers.put("an immutable map", (headers) -> {
      Map<String, Object> out = new LinkedHashMap<>(headers);
      out.put("authorization", "Bearer " + BEARER);
      return Map.copyOf(out);
    });
    carriers.put("a list of pairs", (headers) -> List.of(List.of("authorization", "Bearer " + BEARER)));
    carriers.put("text", (headers) -> "authorization: Bearer " + BEARER);
    carriers.put("a value that is not text", (headers) -> {
      Map<String, Object> out = new LinkedHashMap<>(headers);
      out.put("authorization", List.of("Bearer " + BEARER));
      return out;
    });

    for (Map.Entry<String, Function<Map<String, Object>, Object>> carrier : carriers.entrySet()) {
      List<String> sent = Collections.synchronizedList(new ArrayList<>());
      ProjectNameSDK client = wrapped((def) -> headed(def,
          carrier.getValue().apply((Map<String, Object>) def.get("headers"))), sent);
      SdkError err = refused(() -> Fetcher.bareRequest(ctx(client, null), declared + "/landed",
          map("method", "GET", "headers", stated())));
      assertEquals("binary_link_refused", err.code, carrier.getKey());
      assertFalse(err.getMessage().contains(BEARER), err.getMessage());
      assertTrue(err.getMessage().contains("authorization")
          || err.getMessage().contains("cannot be read"), carrier.getKey() + ": " + err.getMessage());
      assertEquals(List.of(), sent, carrier.getKey() + ": a refused request was sent");
    }
  }

  // --- the redirect loop ------------------------------------------------------

  static Map<String, Object> apiHeaders() {
    return map("authorization", "Bearer " + BEARER, "x-api-key", KEY,
        "cookie", "sid=" + COOKIE, "x-opt", OPT);
  }

  @Test
  public void redirect_aHopToTheServerThePointDeclaresKeepsTheCredential() {
    ARRIVALS.clear();
    Context ctx = ctx(client(map("auth", null)),
        map("servers", List.of(map("url", declared + "/api/2.0"))));
    assertEquals(200, status(ctx.utility.fetcher.fetch(ctx, apibase + "/up",
        map("method", "GET", "headers", apiHeaders()))));
    List<Arrival> landed = at("other");
    assertEquals(1, landed.size());
    assertEquals(declared.substring(7), landed.get(0).host());
    assertEquals("Bearer " + BEARER, landed.get(0).headers().get("authorization"));
    assertEquals(KEY, landed.get(0).headers().get("x-api-key"));
    assertEquals("sid=" + COOKIE, landed.get(0).headers().get("cookie"));
    assertEquals(OPT, landed.get(0).headers().get("x-opt"));
  }

  @Test
  public void redirect_theSamePathAtAnotherHostOrFromAPointThatDeclaresNoServerCarriesNone() {
    Map<String, Object> point = map("servers", List.of(map("url", declared + "/api/2.0")));
    List<Object[]> cases = new ArrayList<>();
    cases.add(new Object[] {"/up-other", point});
    cases.add(new Object[] {"/up", map()});
    cases.add(new Object[] {"/up", null});
    for (Object[] c : cases) {
      ARRIVALS.clear();
      Context ctx = ctx(client(map("auth", null)), (Map<String, Object>) c[1]);
      assertEquals(200, status(ctx.utility.fetcher.fetch(ctx, apibase + c[0],
          map("method", "GET", "headers", apiHeaders()))));
      List<Arrival> landed = at("other");
      assertEquals(1, landed.size(), (String) c[0]);
      for (String name : List.of("authorization", "x-api-key", "cookie")) {
        assertNull(landed.get(0).headers().get(name), c[0] + ": " + name);
      }
      assertEquals(OPT, landed.get(0).headers().get("x-opt"), (String) c[0]);
    }
  }
}

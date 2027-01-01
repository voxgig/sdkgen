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
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.net.InetSocketAddress;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Collections;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.TreeMap;
import java.util.concurrent.Callable;
import java.util.concurrent.CyclicBarrier;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.function.BiFunction;
import java.util.function.Function;
import java.util.function.Supplier;

import com.sun.net.httpserver.HttpServer;

import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.Assumptions;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.Test;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Entity;
import JAVAPACKAGE.core.OptionEntry;
import JAVAPACKAGE.core.Point;
import JAVAPACKAGE.core.ProjectNameSDK;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.core.Spec;
import JAVAPACKAGE.core.Utility;
import JAVAPACKAGE.utility.Fetcher;
import JAVAPACKAGE.utility.Option;
import JAVAPACKAGE.utility.Origin;
import JAVAPACKAGE.utility.struct.Struct;

@SuppressWarnings({"unchecked"})
public class OriginTest {

  static final String KEY = "APIKEY-canary-k4f8w2";
  static final String BEARER = "BEARER-canary-b7d2x5";
  static final String OPT = "OPTION-canary-o5h3j7";
  static final String COOKIE = "COOKIE-canary-c2m8l6";
  static final String STATED = "STATED-canary-l1k5m3";
  static final String SECRET = "SECRET-canary-s9p4v1";
  static final String CAPSIG = "CAPSIG-p9o8i7u6y5";
  static final String CAPKEY = "CAPKEY-q1w2e3/20261230/eu-west-1/s3/request";
  static final String CAPTOKEN = "captok-7";
  // As a store signs a download, plain values beside the secret ones.
  static final String SIGNED = "/file?X-Amz-Algorithm=HMAC-SHA256&X-Amz-Credential="
      + URLEncoder.encode(CAPKEY, StandardCharsets.UTF_8)
      + "&X-Amz-Expires=3600&X-Amz-SignedHeaders=host&X-Amz-Security-Token=" + CAPTOKEN
      + "&X-Amz-Signature=" + CAPSIG + "&response-content-type=application%2Foctet-stream"
      + "&response-content-disposition=attachment%3B%20filename%3Dtalk.wav";
  // Under a name no scheme places its credential in.
  static final String CRUMB = "origin-probe=" + COOKIE;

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
      // An operation's path is the SDK's own, so a call names its redirect in a header.
      String route = headers.getOrDefault("x-origin-route", "");
      String location = "api".equals(where)
          ? ("/up".equals(path) || "declared".equals(route) ? declared + "/landed"
              : "/up-other".equals(path) || "elsewhere".equals(route) ? otherhost + "/landed"
              : "/signed".equals(path) ? otherhost + SIGNED : null)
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
      boolean created = "/created".equals(path);
      if (created) {
        ex.getResponseHeaders().set("location", otherhost + SIGNED);
      }
      ex.sendResponseHeaders("/denied".equals(path) ? 403 : created ? 201 : 200,
          head ? -1 : out.length);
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

  static ProjectNameSDK sdk(Map<String, Object> opts) {
    Map<String, Object> keyed = RunnerSupport.keyed(opts);
    return new ProjectNameSDK(RunnerSupport.atPath(
        null != keyed ? keyed : RunnerSupport.signed(opts)));
  }

  // Whether this SDK's credential is itself a header named Cookie, which the
  // API is then sent in place of the options'.
  static boolean replaced() {
    Map<String, Object> keyed = RunnerSupport.keyed(RunnerSupport.credential(KEY, SECRET));
    Object auth = null == keyed ? null : Struct.getprop(RunnerSupport.schemeOf(keyed), "auth", null);
    return !List.of("query", "cookie").contains(Struct.getprop(auth, "in", "header"))
        && "cookie".equalsIgnoreCase(String.valueOf(Struct.getprop(auth, "name", null)));
  }

  // A live client of the API listener, its credential placed where this SDK
  // places one, beside a header and a cookie set as options.
  static ProjectNameSDK client(Map<String, Object> extra) {
    Map<String, Object> opts = RunnerSupport.credential(KEY, SECRET);
    opts.put("base", apibase);
    opts.put("headers", map("x-opt", OPT, "cookie", CRUMB));
    if (null != extra) {
      opts.putAll(extra);
    }
    return sdk(opts);
  }

  static Context ctx(ProjectNameSDK client, Map<String, Object> point) {
    Map<String, Object> ctxmap = map("opname", "load");
    if (null != point) {
      ctxmap.put("point", point);
    }
    return client.getUtility().makeContext.apply(ctxmap, client.getRootCtx());
  }

  // What the client masks in every call.
  static Object kept(ProjectNameSDK client) {
    return client.getRootCtx().cleancfg.get("values");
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
    assertTrue(replaced() || String.valueOf(control.headers().get("cookie")).contains(CRUMB));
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
    ProjectNameSDK client = client(map("auth", map("active", false)));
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
  public void bareRequest_aCredentialTheLinkStatesEndsWithItsCall() {
    ProjectNameSDK client = client(map("auth", map("active", false)));
    Object kept = kept(client);
    Context ctx = ctx(client, null);
    assertEquals(200, status(Fetcher.bareRequest(ctx, declared + "/landed", map("method", "GET",
        "headers", map("authorization", "Token " + STATED)))));
    assertTrue(ctx.utility.cleanSecret.apply(ctx, "x-note", "Token " + STATED));
    assertFalse(ctx.utility.cleanSecret.apply(ctx(client, null), "x-note", "Token " + STATED),
        "a later call masks it");
    assertEquals(kept, kept(client), "the client keeps it");
  }

  @Test
  public void bareRequest_aRedirectedOneKeepsItsCredentialOnItsOwnOrigin() {
    ARRIVALS.clear();
    Context ctx = ctx(client(map("auth", map("active", false))), null);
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
    Context ctx = ctx(client(map("auth", map("active", false))), null);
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
    Map<String, Object> opts = RunnerSupport.credential(KEY, SECRET);
    opts.putAll(map("base", apibase, "auth", map("active", false), "system", map("fetch", recorder),
        "utility", map("fetcher", wrapper)));
    return new ProjectNameSDK(RunnerSupport.atPath(opts));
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
    return map("authorization", "Bearer " + BEARER, "x-api-key", KEY, "cookie", CRUMB, "x-opt", OPT);
  }

  @Test
  public void redirect_aHopToTheServerThePointDeclaresKeepsTheCredential() {
    ARRIVALS.clear();
    Context ctx = ctx(client(map("auth", map("active", false))),
        map("servers", List.of(map("url", declared + "/api/2.0"))));
    assertEquals(200, status(ctx.utility.fetcher.fetch(ctx, apibase + "/up",
        map("method", "GET", "headers", apiHeaders()))));
    List<Arrival> landed = at("other");
    assertEquals(1, landed.size());
    assertEquals(declared.substring(7), landed.get(0).host());
    assertEquals("Bearer " + BEARER, landed.get(0).headers().get("authorization"));
    assertEquals(KEY, landed.get(0).headers().get("x-api-key"));
    assertEquals(CRUMB, landed.get(0).headers().get("cookie"));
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
      Context ctx = ctx(client(map("auth", map("active", false))), (Map<String, Object>) c[1]);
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

  @Test
  public void redirect_whatOneNamesIsMaskedForItsCallAndTheClientKeepsNone() {
    ARRIVALS.clear();
    ProjectNameSDK client = client(null);
    Object kept = kept(client);
    String seen = "CAPSIG " + String.join(" ", CAPSIG, CAPKEY, CAPTOKEN, otherhost + SIGNED);
    String plain = "host 3600 application/octet-stream attachment; filename=talk.wav";

    Context download = ctx(client, null);
    assertEquals(200, status(download.utility.fetcher.fetch(download, apibase + "/signed",
        map("method", "GET", "headers", apiHeaders(),
            "transfer", map("slot", "file", "direction", "read")))));
    assertEquals(1, at("other").size());

    // An answer that names a resource there, as the create of an upload session does.
    Context create = ctx(client, map());
    create.spec = new Spec(map("base", apibase, "path", "created", "method", "POST"));
    assertEquals(201, create.utility.makeRequest.apply(create).status);

    for (Context call : List.of(download, create)) {
      assertEquals("CAPSIG" + " [redacted]".repeat(4), call.utility.clean.apply(call, seen));
      assertEquals(plain, call.utility.clean.apply(call, plain));
    }
    Context later = ctx(client, null);
    assertEquals(seen, later.utility.clean.apply(later, seen), "a later call masks it");
    assertEquals(kept, kept(client), "the client keeps it");
  }

  @Test
  public void redirect_theAnswerNamesTheUrlItCameFrom() {
    Context ctx = ctx(client(map("auth", map("active", false))),
        map("servers", List.of(map("url", declared + "/api/2.0"))));
    Object res = ctx.utility.fetcher.fetch(ctx, apibase + "/up",
        map("method", "GET", "headers", apiHeaders()));
    assertEquals(declared + "/landed", Struct.getprop(res, "url", null));
    Object direct = ctx.utility.fetcher.fetch(ctx, apibase + "/ok",
        map("method", "GET", "headers", map()));
    assertEquals(apibase + "/ok", Struct.getprop(direct, "url", null));
  }

  // --- a point carries its servers --------------------------------------------

  @Test
  public void point_carriesTheServersItDeclares() {
    List<Object> servers = List.of(map("url", "https://upload.example.test/api/2.0"),
        map("url", "https://eu.upload.example.test",
            "template", "https://{region}.upload.example.test", "variables", map("region", "eu")));
    assertEquals(servers, new Point(map("servers", servers)).servers);
    assertNull(new Point(map()).servers);
  }

  // --- apiOrigin without a base -------------------------------------------------

  // A live client of no credential, which a project may require, and of a base
  // where none is given, since the API's own may name a variable.
  static ProjectNameSDK open(Map<String, Object> opts) {
    Map<String, Object> out = map("base", apibase, "auth", map("active", false));
    out.putAll(opts);
    return new ProjectNameSDK(RunnerSupport.atPath(out));
  }

  static Context live(Map<String, Object> opts) {
    return ctx(open(null == opts ? map() : opts), null);
  }

  @Test
  public void apiOrigin_withoutABaseNeitherTheBaseNorARelativeServerNamesAnOrigin() {
    ProjectNameSDK client = open(map("base", ""));
    assertFalse(Origin.apiOrigin(ctx(client, null), apibase + "/x"));
    assertFalse(Origin.apiOrigin(ctx(client, map("servers", List.of(map("url", "/relative")))),
        apibase + "/x"));
  }

  @Test
  public void apiOrigin_withoutABaseTheUrlADirectCallWasGivenNamesOne() {
    Context unbased = live(map("base", ""));
    unbased.out.put("direct", map("path", otherhost + "/direct", "query", map()));
    assertTrue(Origin.apiOrigin(unbased, otherhost + "/elsewhere"));
    assertFalse(Origin.apiOrigin(unbased, apibase + "/elsewhere"));
    Context based = live(map("base", apibase));
    based.out.put("direct", map("path", otherhost + "/direct", "query", map()));
    assertFalse(Origin.apiOrigin(based, otherhost + "/elsewhere"));
  }

  @Test
  public void trustHolds_atTheApisOriginsAndWhereARequestThatIsNotBareBegan() {
    ProjectNameSDK client = open(map("base", "https://api.example.test"));
    String api = "https://api.example.test/x";
    String files = "https://files.example.test/f";
    String moved = "https://eu.example.test/x";
    Map<String, Object> bare = Origin.markBare(files, map("headers", map()));
    Map<String, Object> declared = map("servers", List.of(map("url", "https://files.example.test")));
    Object[][] rows = {
      {api, api, map(), null, true}, {files, api, map(), null, false},
      {"http://api.example.test/x", api, map(), null, false},
      // A chain that comes back, and a server that the operation declares.
      {api, files, map(), null, true}, {files, api, map(), declared, true},
      // A request that a feature sent elsewhere, credentials and all.
      {moved, moved, map(), null, true}, {files, moved, map(), null, false},
      {files, files, bare, null, false}, {api, files, bare, null, true},
    };
    for (Object[] row : rows) {
      assertEquals(row[4], Origin.trustHolds(ctx(client, (Map<String, Object>) row[3]), (String) row[0],
          (String) row[1], row[2]), row[0] + " after " + row[1]);
    }
  }

  // --- a server a point declares, as the client reaches it --------------------

  static final Map<String, Object> SERVER = map("url", "https://eu.files.example.test/v1",
      "template", "https://{region}.files.example.test/{version}",
      "variables", map("region", "eu", "version", "v1"));

  static Origin.ServerUrl reached(String url, String... missing) {
    return new Origin.ServerUrl(url, List.of(missing));
  }

  static Map<String, Object> variables(Object... kv) {
    return map("server", map("variable", map(kv)));
  }

  @Test
  public void serverUrl_eachVariableTakesTheServerOptionsValueByItsNameElseItsDefault() {
    assertEquals(reached("https://eu.files.example.test/v1"), Origin.serverUrl(live(null), SERVER));
    Context given = live(variables("region", "us", "other", "x"));
    assertEquals(reached("https://us.files.example.test/v1"), Origin.serverUrl(given, SERVER));
    // Without the template, only a variable the URL still names can be given.
    assertEquals(reached("https://eu.files.example.test/v1"), Origin.serverUrl(given,
        map("url", SERVER.get("url"), "variables", SERVER.get("variables"))));
  }

  // A java map has no inherited entries, so the ts case of a variable on the
  // option's prototype has no counterpart here.
  @Test
  public void serverUrl_aVariableWithNeitherIsMissingAndAStandInInTestMode() {
    Map<String, Object> open = map("url", "https://{tenant}.example.test", "variables", map());
    assertEquals(reached("https://{tenant}.example.test", "tenant"), Origin.serverUrl(live(null), open));
    Context mock = ctx(ProjectNameSDK.testSDK(null, RunnerSupport.atPath(map())), null);
    assertEquals(reached("https://test-tenant.example.test"), Origin.serverUrl(mock, open));
  }

  @Test
  public void serverUrl_aRelativeServerResolvesAgainstTheBase() {
    Context based = live(map("base", "https://api.example.test/v2/"));
    assertEquals("https://api.example.test/upload", Origin.serverUrl(based, map("url", "/upload")).url());
    assertEquals("https://api.example.test/v2/upload", Origin.serverUrl(based, map("url", "upload")).url());
    assertEquals("https://api.example.test/open?next=https://files.example.test/a",
        Origin.serverUrl(based, map("url", "/open?next=https://files.example.test/a")).url());
    assertEquals("https://api.example.test/v2?version=2",
        Origin.serverUrl(live(map("base", "https://api.example.test/v2")), map("url", "?version=2")).url());
  }

  @Test
  public void serverUrl_aVariableThatOpensTheUrlIsItsOriginGivenHttpsWhereItsValueNamesNoScheme() {
    Map<String, Object> lead = map("url", "https://files.example.test/files", "template", "{origin}/files",
        "variables", map("origin", "files.example.test"));
    assertEquals(reached("https://files.example.test/files"), Origin.serverUrl(live(null), lead));
    assertEquals("http://localhost:9000/files",
        Origin.serverUrl(live(variables("origin", "http://localhost:9000")), lead).url());
    Map<String, Object> host = variables("host", "eu.example.test:8443");
    host.put("base", "https://api.example.test/v2/");
    assertEquals("https://eu.example.test:8443/v1",
        Origin.serverUrl(live(host), map("url", "{host}/v1")).url());
    Map<String, Object> path = variables("host", "/up");
    path.put("base", "https://api.example.test/v2/");
    assertEquals("https://api.example.test/up/v1",
        Origin.serverUrl(live(path), map("url", "{host}/v1")).url());
    assertEquals(reached("{host}/v1", "host"), Origin.serverUrl(live(null), map("url", "{host}/v1")));
  }

  @Test
  public void serverUrl_aVariableWhoseNameHasAHyphenIsFilledToo() {
    Map<String, Object> box = map("url", "https://upload.box.test/api/2.0",
        "template", "https://{box-upload-server}/api/2.0",
        "variables", map("box-upload-server", "upload.box.test"));
    assertEquals(reached("https://upload.box.test/api/2.0"), Origin.serverUrl(live(null), box));
    assertEquals("https://eu.box.test/api/2.0",
        Origin.serverUrl(live(variables("box-upload-server", "eu.box.test")), box).url());
    assertEquals(List.of("tenant-id"),
        Origin.serverUrl(live(null), map("url", "https://{tenant-id}.example.test")).missing());
  }

  @Test
  public void serverUrl_aServerIsAnOriginOfTheApiAsFilledAndNoneWhileAVariableIsMissing() {
    Map<String, Object> opts = variables("region", "us");
    opts.put("base", "https://api.example.test");
    ProjectNameSDK given = open(opts);
    Map<String, Object> point = map("servers", List.of(SERVER));
    assertTrue(Origin.apiOrigin(ctx(given, point), "https://us.files.example.test/f"));
    assertFalse(Origin.apiOrigin(ctx(given, point), "https://eu.files.example.test/f"));
    ProjectNameSDK unset = open(map("base", "https://api.example.test"));
    assertFalse(Origin.apiOrigin(ctx(unset, map("servers",
        List.of(map("url", "https://{tenant}.example.test")))), "https://acme.example.test/f"));
  }

  @Test
  public void bareRequest_thoseThatOneCallSendsAtOnceAreAllKept() throws Exception {
    ProjectNameSDK client = wrapping((inner) -> (c, url, def) -> map("status", 200));
    ExecutorService pool = Executors.newFixedThreadPool(8);
    try {
      for (int round = 0; round < 100; round++) {
        Context ctx = ctx(client, null);
        CyclicBarrier start = new CyclicBarrier(8);
        List<Callable<Object>> calls = new ArrayList<>();
        for (int n = 0; n < 8; n++) {
          String url = otherhost + "/" + n;
          calls.add(() -> {
            start.await();
            return Fetcher.bareRequest(ctx, url, map("method", "GET"));
          });
        }
        for (Future<Object> sent : pool.invokeAll(calls)) {
          sent.get();
        }
        for (int n = 0; n < 8; n++) {
          String url = otherhost + "/" + n;
          assertEquals(url, Origin.bareOf(ctx, url, map()).get("url"));
        }
      }
    }
    finally {
      pool.shutdown();
    }
  }

  // --- a wrapper that moves or rebuilds a bare request ------------------------

  // A client whose transport, beneath every feature, is the given wrapper of
  // the client's own.
  static ProjectNameSDK wrapping(Function<Utility.FetcherFn, Utility.FetcherFn> wrap) {
    Map<String, Object> opts = RunnerSupport.credential(KEY, SECRET);
    opts.putAll(map("base", apibase, "auth", map("active", false), "utility", map("fetcher", wrap.apply(Fetcher::fetcher))));
    return new ProjectNameSDK(RunnerSupport.atPath(opts));
  }

  @Test
  public void bareRequest_aWrapperThatMovesItToAnotherUrlOrMethodFailsIt() {
    Map<String, Function<Utility.FetcherFn, Utility.FetcherFn>> wraps = new LinkedHashMap<>();
    wraps.put("URL", (inner) -> (ctx, url, def) -> inner.fetch(ctx, otherhost + "/moved", def));
    wraps.put("method", (inner) -> (ctx, url, def) -> {
      Map<String, Object> posted = new LinkedHashMap<>(def);
      posted.put("method", "POST");
      return inner.fetch(ctx, url, posted);
    });
    for (Map.Entry<String, Function<Utility.FetcherFn, Utility.FetcherFn>> wrap : wraps.entrySet()) {
      ARRIVALS.clear();
      Context ctx = ctx(wrapping(wrap.getValue()), null);
      SdkError err = refused(() -> Fetcher.bareRequest(ctx, declared + "/landed", map("method", "GET")));
      assertEquals("binary_link_refused", err.code, wrap.getKey());
      assertTrue(err.getMessage().contains(wrap.getKey()), err.getMessage());
      assertEquals(List.of(), List.copyOf(ARRIVALS), wrap.getKey() + ": a refused request was sent");
    }
  }

  @Test
  public void bareRequest_aWrapperThatRebuildsItWithoutItsMarkLeavesItBare() {
    ARRIVALS.clear();
    Context ctx = ctx(wrapping((inner) -> (c, url, def) -> inner.fetch(c, url, map("method",
        def.get("method"), "headers", new LinkedHashMap<>((Map<String, Object>) def.get("headers"))))),
        null);
    assertEquals(403, status(Fetcher.bareRequest(ctx, declared + "/denied",
        map("method", "GET", "headers", map("range", "bytes=0-9")))));
    List<Arrival> away = at("other");
    assertEquals(1, away.size());
    assertEquals("bytes=0-9", away.get(0).headers().get("range"));
    for (String name : List.of("authorization", "cookie", "x-api-key")) {
      assertNull(away.get(0).headers().get(name), name);
    }
    assertNotEquals("PROJECTUSERAGENT", away.get(0).headers().get("user-agent"));
    assertEquals(List.of(), ctx.out.get("bare"), "the call still holds the record of a finished request");

    ARRIVALS.clear();
    Context added = ctx(wrapping((inner) -> (c, url, def) -> {
      Map<String, Object> headers = new LinkedHashMap<>((Map<String, Object>) def.get("headers"));
      headers.put("authorization", "Bearer " + BEARER);
      return inner.fetch(c, url, map("method", def.get("method"), "headers", headers));
    }), null);
    SdkError err = refused(() -> Fetcher.bareRequest(added, declared + "/landed", map("method", "GET")));
    assertEquals("binary_link_refused", err.code);
    assertTrue(err.getMessage().contains("authorization") && !err.getMessage().contains(BEARER),
        err.getMessage());
    assertEquals(List.of(), List.copyOf(ARRIVALS), "a refused request was sent");
  }

  // A signer as the hmac feature is one, which not every SDK carries: it
  // leaves a bare request alone.
  static Utility.FetcherFn signing(Utility.FetcherFn inner, List<String> signed) {
    return (ctx, url, def) -> {
      if (null != Origin.bareOf(ctx, url, def)) {
        return inner.fetch(ctx, url, def);
      }
      signed.add(url);
      return inner.fetch(ctx, url, plus(def, "x-hmac", "signed"));
    };
  }

  @Test
  public void bareRequest_aWrapperThatRebuildsItAndMovesItFailsIt() {
    Map<String, Function<String, String>> moves = new LinkedHashMap<>();
    moves.put("adds a query", (url) -> url + "?added=1");
    moves.put("another host", (url) -> otherhost + "/moved");
    for (Map.Entry<String, Function<String, String>> move : moves.entrySet()) {
      for (Map<String, Object> added : List.of(map(), map("authorization", "Bearer " + BEARER))) {
        ARRIVALS.clear();
        List<String> signed = new ArrayList<>();
        Context ctx = ctx(wrapping((inner) -> (c, url, def) -> {
          Map<String, Object> headers = new LinkedHashMap<>((Map<String, Object>) def.get("headers"));
          headers.putAll(added);
          return signing(inner, signed).fetch(c, move.getValue().apply(url),
              map("method", def.get("method"), "headers", headers));
        }), null);
        SdkError err = refused(() -> Fetcher.bareRequest(ctx, declared + "/landed", map("method", "GET")));
        assertEquals("binary_link_refused", err.code, move.getKey());
        assertTrue(err.getMessage().contains("URL") && !err.getMessage().contains(BEARER),
            err.getMessage());
        assertEquals(List.of(), signed, move.getKey() + ": a request to another origin was signed");
        assertEquals(List.of(), List.copyOf(ARRIVALS), move.getKey() + ": a refused request was sent");
      }
    }
  }

  @Test
  public void bareRequest_aRequestToTheApiBesideOneOfTheSameCallIsTheApis() {
    ARRIVALS.clear();
    List<String> signed = new ArrayList<>();
    Context ctx = ctx(wrapping((inner) -> (c, url, def) -> {
      Utility.FetcherFn signer = signing(inner, signed);
      assertEquals(200, status(signer.fetch(c, apibase + "/ok", map("method", "GET", "headers", map()))));
      return signer.fetch(c, url, def);
    }), null);
    assertEquals(200, status(Fetcher.bareRequest(ctx, declared + "/landed", map("method", "GET"))));
    assertEquals(List.of("api /ok signed", "other /landed"), List.copyOf(ARRIVALS).stream().map((a) ->
        a.where() + " " + a.path() + (a.headers().containsKey("x-hmac") ? " signed" : "")).toList());
  }

  // --- what a client sends to another origin, through its operations ----------

  record Op(Method accessor, Method call) {}

  static final List<String> OPS = List.of("load", "list", "create", "update", "patch", "remove");

  static Map<String, Object> answer() {
    Map<String, Object> out = map("status", 200, "statusText", "OK",
        "headers", map("content-type", "application/json"));
    out.put("json", (Supplier<Object>) () -> map());
    return out;
  }

  static Object call(ProjectNameSDK client, Op op) {
    try {
      Object ent = op.accessor().invoke(client, new Object[] {null});
      return op.call().invoke(ent, new LinkedHashMap<String, Object>(), null);
    }
    catch (InvocationTargetException ite) {
      if (ite.getCause() instanceof RuntimeException) {
        throw (RuntimeException) ite.getCause();
      }
      throw new IllegalStateException(ite.getCause());
    }
    catch (IllegalAccessException e) {
      throw new IllegalStateException(e);
    }
  }

  static final Map<Boolean, Op> FOUND = new HashMap<>();

  // An operation of this SDK that the API answers with no arguments, or one
  // that also sends no body, found by driving each in turn, since no case
  // names an entity.
  static synchronized Op usable(boolean bodiless) {
    if (FOUND.containsKey(bodiless)) {
      return FOUND.get(bodiless);
    }
    List<Op> ops = new ArrayList<>();
    ProjectNameSDK probe = client(null);
    Map<String, Method> accessors = new TreeMap<>();
    for (Method m : probe.getClass().getMethods()) {
      if (1 == m.getParameterCount() && Map.class.isAssignableFrom(m.getParameterTypes()[0])
          && Entity.class.isAssignableFrom(m.getReturnType())) {
        accessors.put(m.getName(), m);
      }
    }
    for (String opname : OPS) {
      for (Method accessor : accessors.values()) {
        try {
          Object ent = accessor.invoke(probe, new Object[] {null});
          ops.add(new Op(accessor, ent.getClass().getMethod(opname, Map.class, Map.class)));
        }
        catch (ReflectiveOperationException | RuntimeException e) {
          continue;
        }
      }
    }
    for (Op op : ops) {
      ARRIVALS.clear();
      try {
        call(client(null), op);
      }
      catch (RuntimeException e) {
        continue;
      }
      if (1 == ARRIVALS.size() && (!bodiless || ARRIVALS.get(0).body().isEmpty())) {
        FOUND.put(bodiless, op);
        return op;
      }
    }
    FOUND.put(bodiless, null);
    return null;
  }

  static Op op() {
    Op op = usable(false);
    Assumptions.assumeTrue(null != op, "no operation of this SDK completes with no arguments");
    return op;
  }

  // A redirect to another origin is not followed with a body, which every
  // operation of a GraphQL API sends.
  static Op hopping() {
    Op op = usable(true);
    Assumptions.assumeTrue(null != op,
        "no operation of this SDK completes with no arguments and sends no body");
    return op;
  }

  // The path an operation adds to its server's own: none for a GraphQL one.
  static String route(Op op) {
    ARRIVALS.clear();
    call(bearing(apibase + "/control", null, null, null), op);
    String path = at("api").get(0).path();
    assertTrue(path.startsWith("/control"), path);
    return path.substring("/control".length());
  }

  // The point each call selects, with the server added, as a model that
  // declares it for the operation would give.
  static Utility.CtxFn<Map<String, Object>> serving(Map<String, Object> server) {
    Utility.CtxFn<Map<String, Object>> made = new Utility().makePoint;
    return (ctx) -> {
      Map<String, Object> point = new LinkedHashMap<>(made.apply(ctx));
      point.put("servers", List.of(server));
      ctx.point = point;
      return point;
    };
  }

  static Map<String, Object> headers(String route) {
    Map<String, Object> out = map("x-opt", OPT, "cookie", CRUMB);
    if (null != route) {
      out.put("x-origin-route", route);
    }
    return out;
  }

  // A live client, its credential placed where this SDK places one, beside a
  // header and a cookie set as options. Without a base it has none, whatever
  // the model's default.
  static ProjectNameSDK bearing(String base, String route, Map<String, Object> server,
      Map<String, Object> extra) {
    Map<String, Object> opts = RunnerSupport.credential(BEARER, SECRET);
    opts.put("headers", headers(route));
    opts.put("base", null == base ? "" : base);
    if (null != server) {
      opts.put("utility", map("makePoint", serving(server)));
    }
    if (null != extra) {
      opts.putAll(extra);
    }
    return sdk(opts);
  }

  // The headers this client sends the API that carry a credential, and its
  // cookie, which a scheme may place one beside.
  static Map<String, Object> credentials(ProjectNameSDK client) {
    Context ctx = ctx(client, null);
    Map<String, Object> out = new TreeMap<>();
    Map<String, Object> prepared = client.prepare(map("path", "/ok", "method", "GET"));
    for (Map.Entry<String, Object> h : ((Map<String, Object>) prepared.get("headers")).entrySet()) {
      if (h.getValue() instanceof String && ("cookie".equalsIgnoreCase(h.getKey())
          || ctx.utility.cleanSecret.apply(ctx, "x-probe", h.getValue()))) {
        out.put(h.getKey().toLowerCase(Locale.ROOT), h.getValue());
      }
    }
    String cookie = String.valueOf(out.get("cookie"));
    assertTrue(replaced() || cookie.contains(CRUMB), cookie);
    return out;
  }

  static void carries(Arrival got, Map<String, Object> credentials) {
    for (Map.Entry<String, Object> c : credentials.entrySet()) {
      assertEquals(c.getValue(), got.headers().get(c.getKey()), c.getKey());
    }
    assertEquals(OPT, got.headers().get("x-opt"));
  }

  @Test
  public void client_directWithAnAbsoluteUrlAndNoBaseSendsTheCredentialToThatOrigin() {
    ARRIVALS.clear();
    ProjectNameSDK client = bearing(null, null, null, null);
    Map<String, Object> res = client.direct(map("path", otherhost + "/direct", "method", "GET"));
    assertEquals(true, res.get("ok"), String.valueOf(res));
    assertEquals(0, at("api").size());
    assertEquals(1, at("other").size());
    assertEquals(otherhost.substring(7), at("other").get(0).host());
    carries(at("other").get(0), credentials(client));
  }

  @Test
  public void client_directWithAnAbsoluteUrlAndABaseStaysOnTheBaseOrigin() {
    ARRIVALS.clear();
    bearing(apibase, null, null, null).direct(map("path", otherhost + "/direct", "method", "GET"));
    assertEquals(0, at("other").size());
    assertEquals(1, at("api").size());
    assertTrue(at("api").get(0).path().endsWith("/direct"), at("api").get(0).path());
  }

  @Test
  public void client_anOperationRedirectedToItsPointsDeclaredServerCarriesTheCredential() {
    Op op = hopping();
    ARRIVALS.clear();
    ProjectNameSDK client = bearing(apibase, "declared", map("url", declared), null);
    call(client, op);
    List<Arrival> got = at("other");
    assertEquals(List.of(declared.substring(7) + "/landed"),
        got.stream().map((a) -> a.host() + a.path()).toList());
    carries(got.get(0), credentials(client));
  }

  @Test
  public void client_anOperationThatDeclaresAServerGoesToItUnlessTheCallerGivesABase() {
    Op op = op();
    ARRIVALS.clear();
    ProjectNameSDK served = bearing(null, null, map("url", declared), null);
    call(served, op);
    List<Arrival> got = at("other");
    assertEquals(1, got.size());
    assertEquals(declared.substring(7), got.get(0).host());
    assertEquals(0, at("api").size());
    carries(got.get(0), credentials(served));

    ARRIVALS.clear();
    call(bearing(apibase, null, map("url", declared), null), op);
    assertEquals(1, at("api").size());
    assertEquals(0, at("other").size());
  }

  @Test
  public void client_aServerVariableTakesTheServerOptionAndACallFailsWhereItHasNoValue() {
    Op op = op();
    String route = route(op);
    ARRIVALS.clear();
    call(bearing(null, null, map("url", declared + "/{ver}"), variables("ver", "v9")), op);
    List<Arrival> got = at("other");
    assertEquals(1, got.size());
    assertEquals("/v9" + route, got.get(0).path());

    ARRIVALS.clear();
    ProjectNameSDK unset = bearing(null, null, map("url", declared + "/{ver}"), null);
    SdkError err = refused(() -> call(unset, op));
    assertEquals("server_var_required", err.code);
    assertTrue(err.getMessage().contains("'ver'")
        && err.getMessage().contains(Option.path("server.variable")), err.getMessage());
    assertEquals(List.of(), List.copyOf(ARRIVALS));
  }

  @Test
  public void client_theServerVariableOptionsOwnDefaultFillsAServerUnlessTheCallerSetsTheOption() {
    OptionEntry entry = Option.OPTION.get("server.variable");
    Object dflt = null == entry ? null : entry.dflt();
    Assumptions.assumeTrue(dflt instanceof Map && !((Map<String, Object>) dflt).isEmpty(),
        "the server.variable option has no default in this SDK's model");
    Map.Entry<String, Object> first = ((Map<String, Object>) dflt).entrySet().iterator().next();
    Map<String, Object> server = map("url", declared + "/{" + first.getKey() + "}");
    Op op = op();
    String route = route(op);

    ARRIVALS.clear();
    call(bearing(null, null, server, null), op);
    assertEquals(1, at("other").size());
    assertEquals("/" + first.getValue() + route, at("other").get(0).path());

    ARRIVALS.clear();
    call(bearing(null, null, server, variables(first.getKey(), "given-value")), op);
    assertEquals(1, at("other").size());
    assertEquals("/given-value" + route, at("other").get(0).path());

    ARRIVALS.clear();
    ProjectNameSDK other = bearing(null, null, server, variables("not-" + first.getKey(), "v9"));
    SdkError err = refused(() -> call(other, op));
    assertEquals("server_var_required", err.code);
    assertTrue(err.getMessage().contains("'" + first.getKey() + "'"), err.getMessage());
    assertEquals(List.of(), List.copyOf(ARRIVALS));
  }

  @Test
  public void client_theCheckOfABareRequestSitsInFrontOfACallersTransportAndTheMock() {
    List<String> sent = Collections.synchronizedList(new ArrayList<>());
    Utility.FetcherFn mine = (c, url, def) -> {
      sent.add(url + " " + def.get("headers"));
      return answer();
    };
    Supplier<Map<String, Object>> built = () -> {
      Map<String, Object> def = map("method", "GET", "headers", map("range", "bytes=0-9"));
      def.put("bare", Map.of("url", declared + "/file", "method", "GET",
          "headers", Map.of("range", "bytes=0-9")));
      return def;
    };
    List<ProjectNameSDK> clients = List.of(
        bearing(apibase, null, null, map("utility", map("fetcher", mine))),
        ProjectNameSDK.testSDK(null, RunnerSupport.atPath(map())));
    for (ProjectNameSDK client : clients) {
      Context ctx = client.getUtility().makeContext.apply(map("opname", "direct"), client.getRootCtx());
      Map<String, Object> added = built.get();
      ((Map<String, Object>) added.get("headers")).put("authorization", "Bearer " + BEARER);
      for (Object[] c : List.of(new Object[] {declared + "/file", added},
          new Object[] {otherhost + "/file", built.get()})) {
        SdkError err = refused(() -> client.getUtility().fetcher.fetch(ctx, (String) c[0],
            (Map<String, Object>) c[1]));
        assertEquals("binary_link_refused", err.code, (String) c[0]);
      }
    }
    assertEquals(List.of(), List.copyOf(sent));
    Context ctx = clients.get(0).getUtility().makeContext.apply(map("opname", "direct"),
        clients.get(0).getRootCtx());
    assertEquals(200, status(clients.get(0).getUtility().fetcher.fetch(ctx, declared + "/file",
        built.get())));
    assertEquals(List.of(declared + "/file {range=bytes=0-9}"), List.copyOf(sent));
  }

  @Test
  public void client_redirectedElsewhereOrFromAPointThatDeclaresNoServerItCarriesNoneButTheHeadersOption() {
    Op op = hopping();
    List<ProjectNameSDK> clients = List.of(
        bearing(apibase, "elsewhere", map("url", declared), null),
        bearing(apibase, "declared", null, null));
    for (ProjectNameSDK client : clients) {
      ARRIVALS.clear();
      Map<String, Object> credentials = credentials(client);
      call(client, op);
      List<Arrival> got = at("other");
      assertEquals(1, got.size());
      for (String name : credentials.keySet()) {
        assertNull(got.get(0).headers().get(name), name);
      }
      assertNull(got.get(0).headers().get("cookie"));
      assertEquals(OPT, got.get(0).headers().get("x-opt"));
    }
  }
}

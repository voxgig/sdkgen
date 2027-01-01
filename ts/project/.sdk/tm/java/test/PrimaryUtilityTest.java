package JAVAPACKAGE.sdktest;

// Drives the primary utility functions against the shared test.json spec
// (SDKREL/.sdk/test/test.json, section "primary") through the VENDORED omni
// runner (OmniResolver over test/vendor/omni). Mirrors
// tm/go/test/primary_utility_test.go.
//
// Subjects receive omni's native argument list: a ctx entry arrives as
// args[0], a MAP - OmniResolver.omniCtx builds the typed Context a
// generated utility takes, and OmniResolver.omniSyncCtx writes the
// observable ctx state back for `match: {ctx: ...}` assertions.

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.junit.jupiter.api.Assertions.fail;

import static JAVAPACKAGE.sdktest.FeatureHarness.fhMap;

import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.function.BiFunction;
import java.util.stream.Stream;

import org.junit.jupiter.api.Assumptions;
import org.junit.jupiter.api.Test;

import JAVAPACKAGE.core.Config;
import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Entity;
import JAVAPACKAGE.core.Helpers;
import JAVAPACKAGE.core.Operation;
import JAVAPACKAGE.core.ParamDef;
import JAVAPACKAGE.core.ProjectNameSDK;
import JAVAPACKAGE.core.Result;
import JAVAPACKAGE.core.Schema;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.core.Spec;
import JAVAPACKAGE.core.Utility;
import JAVAPACKAGE.feature.BaseFeature;

@SuppressWarnings({"unchecked"})
public class PrimaryUtilityTest {

  static final String TEST_JSON_FILE = "SDKREL/.sdk/test/test.json";

  // PENDING sections are the ones deliberately left empty in the shared
  // corpus (.sdk/test/primary/<name>.aontu). Everything else MUST contribute
  // cases.
  static final Set<String> PENDING = Set.of(
      "fetcher", "makeFetchDef", "makeResult",
      "featureAdd", "featureHook", "featureInit");

  // One client + one corpus runner for the whole suite (the go shape).
  private static ProjectNameSDK CLIENT;
  private static Utility UTILITY;
  private static OmniResolver.Run RUN;

  static synchronized OmniResolver.Run run() {
    if (RUN == null) {
      CLIENT = ProjectNameSDK.testSDK();
      UTILITY = CLIENT.getUtility();
      RUN = OmniResolver.makeRunner(TEST_JSON_FILE, CLIENT).runner("primary", null);
      assertNotNull(RUN.spec, "primary section not found in test.json");
      translatedCorpus(RUN.spec);
    }
    return RUN;
  }

  static ProjectNameSDK client() {
    run();
    return CLIENT;
  }

  static Utility utility() {
    run();
    return UTILITY;
  }

  // Run one corpus section, failing loudly when it would run ZERO cases.
  // A renamed section, a fixture that failed to compile, or an empty set
  // used to report PASS while running zero assertions - the whole point of
  // a shared oracle lost without a single red test. (The guard lives here
  // rather than in the runner, which is vendored verbatim; the shared
  // corpus is a v0 spec, and v0 tolerates an empty set.)
  static void runsection(String name, OmniResolver.Subject subject) {
    OmniResolver.Run run = run();
    Map<String, Object> section = Helpers.toMapAny(run.spec.get(name));
    assertNotNull(section, "test corpus section \"" + name
        + "\" missing - check the name against .sdk/test/primary/");
    Map<String, Object> basic = Helpers.toMapAny(section.get("basic"));
    Object set = basic == null ? null : basic.get("set");
    if (!(set instanceof List)) {
      fail("test corpus section \"" + name
          + "\" has no basic.set list - zero cases would run");
    }
    if (((List<Object>) set).isEmpty() && !PENDING.contains(name)) {
      fail("test corpus section \"" + name + "\" is EMPTY - zero cases "
          + "would run; add cases, or mark the fixture PENDING in .sdk/test/primary/");
    }
    run.runset(basic, subject);
  }

  // Rename the corpus's `headers` bag to the real container, and the
  // `authorization` key inside it to the real credential name. Applied only
  // to the prepareAuth section, so real header assertions elsewhere are
  // untouched.
  @SuppressWarnings("unchecked")
  static Object retargetAuth(Object node, PipelineTest.AuthCred cred) {
    if (node instanceof List) {
      List<Object> out = new ArrayList<>();
      for (Object child : (List<Object>) node) {
        out.add(retargetAuth(child, cred));
      }
      return out;
    }
    if (!(node instanceof Map)) {
      return node;
    }

    Map<String, Object> out = new LinkedHashMap<>();
    for (Map.Entry<String, Object> entry : ((Map<String, Object>) node).entrySet()) {
      if ("headers".equals(entry.getKey())) {
        Map<String, Object> bag = new LinkedHashMap<>();
        Map<String, Object> inner = Helpers.toMapAny(entry.getValue());
        if (inner != null) {
          for (Map.Entry<String, Object> bagentry : inner.entrySet()) {
            String name = "authorization".equals(bagentry.getKey())
                ? cred.name() : bagentry.getKey();
            bag.put(name, retargetAuth(bagentry.getValue(), cred));
          }
        }
        out.put(cred.where(), bag);
      }
      else {
        out.put(entry.getKey(), retargetAuth(entry.getValue(), cred));
      }
    }
    return out;
  }

  // Helper: create basic test context.
  static Context makeTestCtx(ProjectNameSDK client, Utility utility,
      Map<String, Object> overrides) {
    Map<String, Object> ctxmap = new LinkedHashMap<>();
    ctxmap.put("opname", "load");
    ctxmap.put("client", client);
    ctxmap.put("utility", utility);
    if (overrides != null) {
      ctxmap.putAll(overrides);
    }
    return utility.makeContext.apply(ctxmap, client.getRootCtx());
  }

  // Helper: create full test context with point and match.
  static Context makeTestFullCtx(ProjectNameSDK client, Utility utility) {
    Context ctx = makeTestCtx(client, utility, null);
    List<Object> params = new ArrayList<>();
    params.add(fhMap("name", "id", "reqd", true));
    List<Object> paramNames = new ArrayList<>();
    paramNames.add("id");
    List<Object> parts = new ArrayList<>();
    parts.add("items");
    parts.add("{id}");
    ctx.point = fhMap(
        "parts", parts,
        "args", fhMap("params", params),
        "params", paramNames,
        "alias", new LinkedHashMap<>(),
        "select", new LinkedHashMap<>(),
        "active", true,
        "transform", new LinkedHashMap<>());
    ctx.match = fhMap("id", "item01");
    ctx.reqmatch = fhMap("id", "item01");
    return ctx;
  }

  @Test
  public void exists() {
    Utility utility = utility();

    assertNotNull(utility.clean, "clean");
    assertNotNull(utility.done, "done");
    assertNotNull(utility.makeError, "makeError");
    assertNotNull(utility.featureAdd, "featureAdd");
    assertNotNull(utility.featureHook, "featureHook");
    assertNotNull(utility.featureInit, "featureInit");
    assertNotNull(utility.fetcher, "fetcher");
    assertNotNull(utility.makeFetchDef, "makeFetchDef");
    assertNotNull(utility.makeContext, "makeContext");
    assertNotNull(utility.makeOptions, "makeOptions");
    assertNotNull(utility.makeRequest, "makeRequest");
    assertNotNull(utility.makeResponse, "makeResponse");
    assertNotNull(utility.makeResult, "makeResult");
    assertNotNull(utility.makePoint, "makePoint");
    assertNotNull(utility.makeSpec, "makeSpec");
    assertNotNull(utility.makeUrl, "makeUrl");
    assertNotNull(utility.param, "param");
    assertNotNull(utility.prepareAuth, "prepareAuth");
    assertNotNull(utility.prepareBody, "prepareBody");
    assertNotNull(utility.prepareHeaders, "prepareHeaders");
    assertNotNull(utility.prepareMethod, "prepareMethod");
    assertNotNull(utility.prepareParams, "prepareParams");
    assertNotNull(utility.preparePath, "preparePath");
    assertNotNull(utility.prepareQuery, "prepareQuery");
    assertNotNull(utility.resultBasic, "resultBasic");
    assertNotNull(utility.resultBody, "resultBody");
    assertNotNull(utility.resultHeaders, "resultHeaders");
    assertNotNull(utility.transformRequest, "transformRequest");
    assertNotNull(utility.transformResponse, "transformResponse");
  }

  @Test
  public void cleanBasic() {
    ProjectNameSDK client = client();
    Utility utility = utility();
    Context ctx = makeTestCtx(client, utility, null);
    Object cleaned = utility.clean.apply(ctx, fhMap("key", "secret123", "name", "test"));
    assertNotNull(cleaned, "cleaned should not be null");
  }

  @Test
  public void cleanCorpus() {
    runsection("clean", (args) -> {
      if (2 != args.length) {
        throw new RuntimeException("clean: expected 2 args, got " + args.length);
      }
      Context ctx = OmniResolver.omniCtx(args[0], client(), utility());
      return utility().clean.apply(ctx, args[1]);
    });
  }

  @Test
  public void doneBasic() {
    runsection("done", (args) -> {
      Context ctx = OmniResolver.omniCtx(args[0], client(), utility());
      return utility().done.apply(ctx);
    });
  }

  @Test
  public void makeErrorBasic() {
    runsection("makeError", (args) -> {
      if (0 == args.length) {
        args = new Object[] { new LinkedHashMap<String, Object>() };
      }

      Context ctx = OmniResolver.omniCtx(args[0], client(), utility());

      RuntimeException err = null;
      if (args.length > 1) {
        err = RunnerSupport.errFromMap(Helpers.toMapAny(args[1]));
      }

      return utility().makeError.apply(ctx, err);
    });
  }

  @Test
  public void makeErrorNoThrow() {
    ProjectNameSDK client = client();
    Utility utility = utility();
    Context ctx = makeTestFullCtx(client, utility);
    ctx.ctrl.throwing = false;
    Map<String, Object> resmap = new LinkedHashMap<>();
    resmap.put("ok", false);
    resmap.put("resdata", fhMap("id", "safe01"));
    ctx.result = new Result(resmap);

    Object out = utility.makeError.apply(ctx,
        ctx.makeError("test_code", "test message"));
    Map<String, Object> outMap = Helpers.toMapAny(out);
    assertNotNull(outMap, "expected map result");
    assertEquals("safe01", outMap.get("id"));
  }

  @Test
  public void featureAddBasic() {
    ProjectNameSDK client = client();
    Utility utility = utility();
    Context ctx = makeTestCtx(client, utility, null);
    int startLen = client.features.size();

    utility.featureAdd.apply(ctx, new BaseFeature());

    assertEquals(startLen + 1, client.features.size());
  }

  public static class TestHookFeature extends BaseFeature {
    public Runnable hookFn;

    public void testHook(Context ctx) {
      if (hookFn != null) {
        hookFn.run();
      }
    }
  }

  @Test
  public void featureHookBasic() {
    ProjectNameSDK hookClient = ProjectNameSDK.testSDK();
    Utility hookUtility = hookClient.getUtility();
    Context ctx = makeTestCtx(hookClient, hookUtility, null);

    final boolean[] called = { false };
    TestHookFeature hookFeature = new TestHookFeature();
    hookFeature.hookFn = () -> called[0] = true;
    hookClient.features = new ArrayList<>(List.of(hookFeature));

    hookUtility.featureHook.apply(ctx, "TestHook");
    assertTrue(called[0], "expected TestHook to be called");
  }

  public static class TestInitFeature extends BaseFeature {
    public Runnable initFn;

    @Override
    public void init(Context ctx, Map<String, Object> options) {
      if (initFn != null) {
        initFn.run();
      }
    }
  }

  @Test
  public void featureInitBasic() {
    ProjectNameSDK initClient = ProjectNameSDK.testSDK();
    Utility initUtility = initClient.getUtility();
    Context ctx = makeTestCtx(initClient, initUtility, null);
    // Options of its own, read as given: a context with no table.
    ctx.optable = null;
    ctx.options = RunnerSupport.atPath(fhMap("feature", fhMap("initfeat", fhMap("active", true))));

    final boolean[] initCalled = { false };
    TestInitFeature feature = new TestInitFeature();
    feature.name = "initfeat";
    feature.active = true;
    feature.initFn = () -> initCalled[0] = true;

    initUtility.featureInit.apply(ctx, feature);
    assertTrue(initCalled[0], "expected init to be called");
  }

  @Test
  public void featureInitInactive() {
    ProjectNameSDK initClient = ProjectNameSDK.testSDK();
    Utility initUtility = initClient.getUtility();
    Context ctx = makeTestCtx(initClient, initUtility, null);
    ctx.optable = null;
    ctx.options = RunnerSupport.atPath(fhMap("feature", fhMap("nofeat", fhMap("active", false))));

    final boolean[] initCalled = { false };
    TestInitFeature feature = new TestInitFeature();
    feature.name = "nofeat";
    feature.active = false;
    feature.initFn = () -> initCalled[0] = true;

    initUtility.featureInit.apply(ctx, feature);
    assertFalse(initCalled[0], "expected init NOT to be called for inactive feature");
  }

  @Test
  public void fetcherLive() {
    final List<Map<String, Object>> calls = new ArrayList<>();
    // Concrete base: a live construction must satisfy any server variables a
    // templated base URL declares; a literal base sidesteps the requirement.
    ProjectNameSDK liveClient = new ProjectNameSDK(RunnerSupport.atPath(fhMap(
        "auth", fhMap("active", false),
        "base", "http://localhost:8080",
        "system", fhMap(
            "fetch", (BiFunction<String, Map<String, Object>, Map<String, Object>>)
                (url, fetchdef) -> {
                  calls.add(fhMap("url", url, "init", fetchdef));
                  return fhMap("status", 200, "statusText", "OK");
                }))));
    Utility liveUtility = liveClient.getUtility();
    Map<String, Object> ctxmap = new LinkedHashMap<>();
    ctxmap.put("opname", "load");
    ctxmap.put("client", liveClient);
    ctxmap.put("utility", liveUtility);
    Context ctx = liveUtility.makeContext.apply(ctxmap, null);

    Map<String, Object> fetchdef = fhMap("method", "GET",
        "headers", new LinkedHashMap<>());
    liveUtility.fetcher.fetch(ctx, "http://example.com/test", fetchdef);
    assertEquals(1, calls.size(), "expected 1 call");
    assertEquals("http://example.com/test", calls.get(0).get("url"));
  }

  @Test
  public void fetcherBlockedTestMode() {
    // Create a live SDK then set mode to test (not using testSDK, which
    // installs the test feature).
    // Concrete base: a live construction must satisfy any server variables a
    // templated base URL declares; a literal base sidesteps the requirement.
    ProjectNameSDK blockedClient = new ProjectNameSDK(RunnerSupport.atPath(fhMap(
        "auth", fhMap("active", false),
        "base", "http://localhost:8080",
        "system", fhMap(
            "fetch", (BiFunction<String, Map<String, Object>, Map<String, Object>>)
                (url, fetchdef) -> new LinkedHashMap<>()))));
    blockedClient.mode = "test";

    Utility blockedUtility = blockedClient.getUtility();
    Map<String, Object> ctxmap = new LinkedHashMap<>();
    ctxmap.put("opname", "load");
    ctxmap.put("client", blockedClient);
    ctxmap.put("utility", blockedUtility);
    Context ctx = blockedUtility.makeContext.apply(ctxmap, null);

    Map<String, Object> fetchdef = fhMap("method", "GET",
        "headers", new LinkedHashMap<>());
    try {
      blockedUtility.fetcher.fetch(ctx, "http://example.com/test", fetchdef);
      fail("expected error for test mode fetch");
    }
    catch (RuntimeException e) {
      assertTrue(String.valueOf(e.getMessage()).contains("blocked"),
          "expected error containing 'blocked', got: " + e.getMessage());
    }
  }

  // A Django route answers its slashless form with a relative Location. The
  // transport follows each hop, and answers a "manual" fetch with the 3xx.
  @Test
  @SuppressWarnings("unchecked")
  public void fetcherRedirect() throws Exception {
    List<String> seen = java.util.Collections.synchronizedList(new ArrayList<>());
    Map<String, Object[]> moved = Map.of(
        "/redirect/r1", new Object[] {301, "/redirect/r1/"}, "/redirect/r1/", new Object[] {308, "done"});
    com.sun.net.httpserver.HttpServer server = com.sun.net.httpserver.HttpServer.create(
        new java.net.InetSocketAddress("127.0.0.1", 0), 0);
    server.createContext("/", (exchange) -> {
      String path = exchange.getRequestURI().getRawPath();
      seen.add(path);
      Object[] hop = moved.get(path);
      byte[] body = "/redirect/r1/done".equals(path) ? "{\"id\":\"r1\"}".getBytes() : new byte[0];
      if (hop != null) {
        exchange.getResponseHeaders().set("Location", (String) hop[1]);
      }
      exchange.getResponseHeaders().set("Content-Type", "application/json");
      exchange.sendResponseHeaders(hop != null ? (int) hop[0] : 0 < body.length ? 200 : 404,
          0 < body.length ? body.length : -1);
      exchange.getResponseBody().write(body);
      exchange.close();
    });
    server.start();
    String base = "http://127.0.0.1:" + server.getAddress().getPort();
    try {
      // A project may start cache for every client, which would answer the second.
      ProjectNameSDK liveClient = new ProjectNameSDK(RunnerSupport.atPath(fhMap("base", base,
          "auth", fhMap("active", false), "feature", fhMap("cache", fhMap("active", false)))));
      Utility liveUtility = liveClient.getUtility();
      Context ctx = liveUtility.makeContext.apply(fhMap(
          "opname", "load", "client", liveClient, "utility", liveUtility), null);

      Map<String, Object> res = (Map<String, Object>) liveUtility.fetcher.fetch(ctx, base + "/redirect/r1",
          fhMap("method", "GET", "headers", new LinkedHashMap<>()));
      assertEquals(200, res.get("status"));
      assertEquals("{\"id\":\"r1\"}", res.get("body"));
      assertEquals(List.of("/redirect/r1", "/redirect/r1/", "/redirect/r1/done"), seen);

      Map<String, Object> manual = (Map<String, Object>) liveUtility.fetcher.fetch(ctx,
          base + "/redirect/r1", fhMap("method", "GET", "headers", new LinkedHashMap<>(), "redirect", "manual"));
      assertEquals(301, manual.get("status"));
    }
    finally {
      server.stop(0);
    }
  }

  // A Location of a query alone keeps the path that answered.
  @Test
  @SuppressWarnings("unchecked")
  public void fetcherRedirectToAQueryKeepsThePath() throws Exception {
    List<String> seen = java.util.Collections.synchronizedList(new ArrayList<>());
    com.sun.net.httpserver.HttpServer server = com.sun.net.httpserver.HttpServer.create(
        new java.net.InetSocketAddress("127.0.0.1", 0), 0);
    server.createContext("/", (exchange) -> {
      String query = exchange.getRequestURI().getRawQuery();
      seen.add(exchange.getRequestURI().getRawPath() + (query == null ? "" : "?" + query));
      if (query == null) {
        exchange.getResponseHeaders().set("Location", "?step=2");
        exchange.sendResponseHeaders(302, -1);
      }
      else {
        byte[] body = "{\"id\":\"q1\"}".getBytes();
        exchange.getResponseHeaders().set("Content-Type", "application/json");
        exchange.sendResponseHeaders(200, body.length);
        exchange.getResponseBody().write(body);
      }
      exchange.close();
    });
    server.start();
    String base = "http://127.0.0.1:" + server.getAddress().getPort();
    try {
      ProjectNameSDK liveClient =
          new ProjectNameSDK(RunnerSupport.atPath(fhMap("base", base, "auth", fhMap("active", false))));
      Utility liveUtility = liveClient.getUtility();
      Context ctx = liveUtility.makeContext.apply(fhMap(
          "opname", "load", "client", liveClient, "utility", liveUtility), null);
      Map<String, Object> res = (Map<String, Object>) liveUtility.fetcher.fetch(ctx, base + "/redirect/q1",
          fhMap("method", "GET", "headers", new LinkedHashMap<>()));
      assertEquals(200, res.get("status"));
      assertEquals(List.of("/redirect/q1", "/redirect/q1?step=2"), seen);
    }
    finally {
      server.stop(0);
    }
  }

  // What java.net.URI refuses goes out escaped where a browser sends it as it is.
  @Test
  public void aLocationIsReadAsABrowserReadsIt() {
    java.net.URI from = java.net.URI.create("https://api.example.test/v1/assets/a1?x=1");
    String far = "https://files.example.test";
    String[][] texts = {
        {"HTTPS://Files.Example.Test:443/a b/\u00e9\\take?by='\"\u00e9&sig=Ab%2Bc#f g",
            far + "/a%20b/%C3%A9/take?by=%27%22%C3%A9&sig=Ab%2Bc#f%20g"},
        {far, far + "/"}, {far + "?a=1", far + "/?a=1"}, {far + ":8443/x?", far + ":8443/x?"},
        {"http://files.example.test:80/x", "http://files.example.test/x"},
        {"http://files.example.test:443/x", "http://files.example.test:443/x"},
        {" \u0001" + far + "/a\nb\t/c \n", far + "/ab/c"},
        {far + "/a//b/./c/../d/%2E%2e/e/.", far + "/a//b/e/"},
        {far + "/a|b[1]{2}^`?q={\"a\":[1|2]}^`\\", far + "/a%7Cb%5B1%5D%7B2%7D%5E%60?q=%7B%22a%22:[1%7C2]%7D%5E%60%5C"},
        {far + "/100%?d=5%&e=%zz", far + "/100%25?d=5%25&e=%25zz"},
        {"//files.example.test/x", far + "/x"}, {"\\\\files.example.test\\x", far + "/x"},
        {"/files//1?sig=2", "https://api.example.test/files//1?sig=2"},
        {"files//1", "https://api.example.test/v1/assets/files//1"},
        {"../../../files/1", "https://api.example.test/files/1"},
        {"?sig=2", "https://api.example.test/v1/assets/a1?sig=2"},
        {"", "https://api.example.test/v1/assets/a1?x=1"}, {"mailto:a@b", "mailto:a@b"}};
    for (String[] text : texts) {
      assertEquals(text[1], JAVAPACKAGE.utility.Fetcher.resolveLocation(from, text[0]).toString());
    }
    for (String none : List.of("https://", "https:/x", "https://h h/x", "https://h:99999/x")) {
      assertThrows(IllegalArgumentException.class,
          () -> JAVAPACKAGE.utility.Fetcher.resolveLocation(from, none), none);
    }
    assertThrows(IllegalArgumentException.class,
        () -> JAVAPACKAGE.utility.Fetcher.resolveLocation(null, "/x"));
  }

  // The API's origin, which redirects, and another origin, which records
  // what reaches it: another port on the same host is another origin.
  static final class RedirectOrigins implements AutoCloseable {
    static final String SECRET = "REDIRECT-SECRET-q7w3e9r1";
    static final List<String> CREDENTIALS =
        List.of("authorization", "cookie", "x-api-key", "private-token", "x-acme-auth");

    final List<Map<String, Object>> arrived =
        java.util.Collections.synchronizedList(new ArrayList<>());
    final com.sun.net.httpserver.HttpServer api = listen("api");
    final com.sun.net.httpserver.HttpServer other = listen("other");
    final String apibase = "http://127.0.0.1:" + api.getAddress().getPort();
    final String otherbase = "http://127.0.0.1:" + other.getAddress().getPort();

    private com.sun.net.httpserver.HttpServer listen(String where) {
      try {
        com.sun.net.httpserver.HttpServer server = com.sun.net.httpserver.HttpServer.create(
            new java.net.InetSocketAddress("127.0.0.1", 0), 0);
        server.createContext("/", (exchange) -> {
          String path = exchange.getRequestURI().getRawPath();
          Map<String, Object> headers = new LinkedHashMap<>();
          exchange.getRequestHeaders().forEach((name, vals) ->
              headers.put(name.toLowerCase(java.util.Locale.ROOT), String.join(", ", vals)));
          String body = new String(exchange.getRequestBody().readAllBytes(),
              java.nio.charset.StandardCharsets.UTF_8);
          arrived.add(fhMap("where", where, "method", exchange.getRequestMethod(),
              "path", path, "headers", headers, "body", body));
          Object[] hop = switch (path) {
            case "/out" -> new Object[] {302, otherbase + "/landed"};
            case "/out307" -> new Object[] {307, otherbase + "/landed"};
            case "/in" -> new Object[] {302, "/landed"};
            case "/in307" -> new Object[] {307, "/landed"};
            case "/in303" -> new Object[] {303, "/landed"};
            case "/round" -> new Object[] {302, "/round"};
            default -> null;
          };
          byte[] out = hop == null ? "{\"id\":\"r1\"}".getBytes() : new byte[0];
          if (hop != null) {
            exchange.getResponseHeaders().set("Location", (String) hop[1]);
          }
          exchange.getResponseHeaders().set("Content-Type", "application/json");
          exchange.sendResponseHeaders(hop != null ? (int) hop[0] : 200, 0 < out.length ? out.length : -1);
          exchange.getResponseBody().write(out);
          exchange.close();
        });
        server.start();
        return server;
      }
      catch (java.io.IOException e) {
        throw new java.io.UncheckedIOException(e);
      }
    }

    // Sent by a live client that holds the secret as its credential, which is
    // how a caller's reaches the registry, or as a clean value where the
    // client takes none.
    Map<String, Object> send(boolean cleanactive, String method, String path, String body) {
      Map<String, Object> opts = RunnerSupport.credential(SECRET);
      opts.put("base", apibase);
      opts.put("auth", fhMap("active", false));
      opts.put("clean", RunnerSupport.setIds(RunnerSupport.setOf(null)).isEmpty()
          ? fhMap("active", cleanactive, "values", List.of(SECRET)) : fhMap("active", cleanactive));
      ProjectNameSDK liveClient = new ProjectNameSDK(RunnerSupport.atPath(opts));
      Utility liveUtility = liveClient.getUtility();
      Context ctx = liveUtility.makeContext.apply(fhMap("opname", "load"), liveClient.getRootCtx());
      Map<String, Object> headers = fhMap(
          "authorization", "Bearer " + SECRET,
          "cookie", "sid=" + SECRET,
          "x-api-key", SECRET,
          "private-token", "pt-12345",
          // Not a sensitive name: a credential by the value it holds.
          "x-acme-auth", "v1 " + SECRET,
          "x-tenant", "acme");
      Map<String, Object> fetchdef = fhMap("method", method, "headers", headers);
      if (body != null) {
        headers.put("content-type", "audio/wav");
        fetchdef.put("body", body);
      }
      arrived.clear();
      return (Map<String, Object>) liveUtility.fetcher.fetch(ctx, apibase + path, fetchdef);
    }

    List<String> seen() {
      List<String> out = new ArrayList<>();
      for (Map<String, Object> a : new ArrayList<>(arrived)) {
        out.add(a.get("where") + " " + a.get("method") + " " + a.get("path")
            + ("".equals(a.get("body")) ? "" : " " + a.get("body")));
      }
      return out;
    }

    // The names of the given headers the nth request carried.
    List<String> carried(int nth, List<String> names) {
      Map<String, Object> headers = (Map<String, Object>) arrived.get(nth).get("headers");
      List<String> out = new ArrayList<>();
      for (String name : names) {
        if (headers.get(name) != null) {
          out.add(name);
        }
      }
      return out;
    }

    @Override
    public void close() {
      api.stop(0);
      other.stop(0);
    }
  }

  @Test
  public void fetcherRedirectToAnotherOriginCarriesNoCredential() {
    for (boolean cleanactive : new boolean[] {true, false}) {
      try (RedirectOrigins origins = new RedirectOrigins()) {
        Map<String, Object> res = origins.send(cleanactive, "GET", "/out", null);
        assertEquals(200, res.get("status"));
        assertEquals(List.of("api GET /out", "other GET /landed"), origins.seen());
        assertEquals(RedirectOrigins.CREDENTIALS, origins.carried(0, RedirectOrigins.CREDENTIALS),
            "the API itself was not sent every credential");
        assertEquals(List.of(), origins.carried(1, RedirectOrigins.CREDENTIALS),
            "another origin was sent a credential, clean.active " + cleanactive);
        assertEquals(List.of("x-tenant"), origins.carried(1, List.of("x-tenant")));
        assertFalse(String.valueOf(origins.arrived.get(1).get("headers"))
            .contains(RedirectOrigins.SECRET), "another origin was sent the secret");
      }
    }
  }

  @Test
  public void fetcherRedirectOnTheSameOriginKeepsEveryHeader() {
    try (RedirectOrigins origins = new RedirectOrigins()) {
      Map<String, Object> res = origins.send(true, "GET", "/in", null);
      assertEquals(200, res.get("status"));
      assertEquals(List.of("api GET /in", "api GET /landed"), origins.seen());
      List<String> all = new ArrayList<>(RedirectOrigins.CREDENTIALS);
      all.add("x-tenant");
      assertEquals(all, origins.carried(1, all), "the same origin lost a header");
    }
  }

  @Test
  public void fetcherRedirectNeverSendsABodyToAnotherOrigin() {
    try (RedirectOrigins origins = new RedirectOrigins()) {
      Map<String, Object> res = origins.send(true, "PUT", "/out307", "BODY-" + RedirectOrigins.SECRET);
      assertEquals(307, res.get("status"));
      assertEquals(List.of("api PUT /out307 BODY-" + RedirectOrigins.SECRET), origins.seen());
    }
  }

  @Test
  public void fetcherRedirectRewritesTheMethodByStatus() {
    try (RedirectOrigins origins = new RedirectOrigins()) {
      for (String path : new String[] {"/in307", "/in"}) {
        Map<String, Object> kept = origins.send(true, "PUT", path, "BODY-1");
        assertEquals(200, kept.get("status"));
        assertEquals(List.of("api PUT " + path + " BODY-1", "api PUT /landed BODY-1"), origins.seen());
        assertEquals(List.of("content-type"), origins.carried(1, List.of("content-type")));
      }

      for (String[] hop : new String[][] {{"PUT", "/in303"}, {"POST", "/in"}}) {
        Map<String, Object> res = origins.send(true, hop[0], hop[1], "{\"a\":1}");
        assertEquals(200, res.get("status"));
        assertEquals(List.of("api " + hop[0] + " " + hop[1] + " {\"a\":1}", "api GET /landed"),
            origins.seen());
        assertEquals(List.of("x-api-key"), origins.carried(1, List.of("content-type", "x-api-key")));
      }

      origins.send(true, "HEAD", "/in303", null);
      assertEquals(List.of("api HEAD /in303", "api GET /landed"), origins.seen());
    }
  }

  @Test
  public void fetcherRedirectStopsAtTheHopLimit() {
    try (RedirectOrigins origins = new RedirectOrigins()) {
      Map<String, Object> round = origins.send(true, "GET", "/round", null);
      assertEquals(302, round.get("status"));
      assertEquals(6, origins.arrived.size(), "the first request, then each hop the limit allows");
    }
  }

  // Nothing listens on port 9: a request the guard let through fails there.
  // A JVM cannot set its own environment, so the probe runs in a child JVM.
  // It gets this JVM's heap ceiling, which a larger test heap raises.
  @Test
  public void fetcherGetOnlyGuard() throws Exception {
    String out;
    if ("TRUE".equals(System.getenv("VOXGIG_GETONLY_GUARD"))) {
      out = getOnlyProbe();
    }
    else {
      ProcessBuilder pb = new ProcessBuilder(
          ProcessHandle.current().info().command().orElse("java"),
          "-Xmx" + Runtime.getRuntime().maxMemory() / 1048576 + "m", "-XX:+UseSerialGC",
          "-XX:TieredStopAtLevel=1",
          "-cp", System.getProperty("java.class.path"), PrimaryUtilityTest.class.getName());
      pb.environment().put("VOXGIG_GETONLY_GUARD", "TRUE");
      pb.redirectError(ProcessBuilder.Redirect.INHERIT);
      Process proc = pb.start();
      out = new String(proc.getInputStream().readAllBytes(), java.nio.charset.StandardCharsets.UTF_8);
      assertEquals(0, proc.waitFor(), out);
    }
    assertTrue(out.startsWith("fetch_getonly_block [GET-ONLY GUARD] blocked POST /planet/p1\n"), out);
    assertTrue(out.trim().endsWith("\nsent"), out);
    assertFalse(out.contains("GUARDKEY01"), out);
  }

  public static void main(String[] args) {
    System.out.print(getOnlyProbe());
  }

  static String getOnlyProbe() {
    ProjectNameSDK liveClient =
        new ProjectNameSDK(RunnerSupport.atPath(fhMap("base", "http://127.0.0.1:9", "auth", fhMap("active", false))));
    Utility liveUtility = liveClient.getUtility();
    Context ctx = liveUtility.makeContext.apply(fhMap(
        "opname", "create", "client", liveClient, "utility", liveUtility), null);
    String url = "http://127.0.0.1:9/planet/p1?apikey=GUARDKEY01";
    StringBuilder out = new StringBuilder();
    for (String method : new String[] {"POST", "GET"}) {
      try {
        liveUtility.fetcher.fetch(ctx, url, fhMap("method", method, "headers", new LinkedHashMap<>()));
        out.append("answered\n");
      }
      catch (SdkError e) {
        out.append(e.code).append(' ').append(e.msg).append('\n');
      }
      catch (RuntimeException e) {
        out.append("sent\n");
      }
    }
    return out.toString();
  }

  @Test
  public void makeContextBasic() {
    runsection("makeContext", (args) -> {
      Map<String, Object> in = Helpers.toMapAny(args[0]);
      if (in != null) {
        Context ctx = utility().makeContext.apply(in, null);
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("id", ctx.id);
        if (ctx.op != null) {
          out.put("op", fhMap("name", ctx.op.name, "input", ctx.op.input));
        }
        return out;
      }
      return null;
    });
  }

  @Test
  public void makeFetchDefBasic() {
    ProjectNameSDK client = client();
    Utility utility = utility();
    Context ctx = makeTestFullCtx(client, utility);
    ctx.spec = new Spec(fhMap(
        "base", "http://localhost:8080",
        "prefix", "/api",
        "path", "items/{id}",
        "suffix", "",
        "params", fhMap("id", "item01"),
        "query", new LinkedHashMap<>(),
        "headers", fhMap("content-type", "application/json"),
        "method", "GET",
        "step", "start"));
    ctx.result = new Result(new LinkedHashMap<>());

    Map<String, Object> fetchdef = utility.makeFetchDef.apply(ctx);
    assertEquals("GET", fetchdef.get("method"));
    String url = fetchdef.get("url") instanceof String ? (String) fetchdef.get("url") : "";
    assertTrue(url.contains("/api/items/item01"),
        "expected url to contain /api/items/item01, got " + url);
    assertEquals("application/json",
        ((Map<String, Object>) fetchdef.get("headers")).get("content-type"));
    assertNull(fetchdef.get("body"), "expected null body");
  }

  @Test
  public void makeFetchDefWithBody() {
    ProjectNameSDK client = client();
    Utility utility = utility();
    Context ctx = makeTestFullCtx(client, utility);
    ctx.spec = new Spec(fhMap(
        "base", "http://localhost:8080",
        "prefix", "",
        "path", "items",
        "suffix", "",
        "params", new LinkedHashMap<>(),
        "query", new LinkedHashMap<>(),
        "headers", new LinkedHashMap<>(),
        "method", "POST",
        "step", "start",
        "body", fhMap("name", "test")));
    ctx.result = new Result(new LinkedHashMap<>());

    Map<String, Object> fetchdef = utility.makeFetchDef.apply(ctx);
    assertEquals("POST", fetchdef.get("method"));
    assertTrue(fetchdef.get("body") instanceof String,
        "expected body string, got " + fetchdef.get("body"));
    assertTrue(((String) fetchdef.get("body")).contains("\"name\""),
        "expected body to contain name");
  }

  @Test
  public void makeFetchDefCompactBody() {
    ProjectNameSDK client = client();
    Utility utility = utility();
    Context ctx = makeTestFullCtx(client, utility);
    ctx.spec = new Spec(fhMap(
        "base", "http://localhost:8080", "prefix", "", "path", "items", "suffix", "",
        "params", new LinkedHashMap<>(), "query", new LinkedHashMap<>(),
        "headers", new LinkedHashMap<>(), "method", "POST", "step", "start",
        "body", fhMap("thing", fhMap("items", List.of(1, true, fhMap("box", "a  b"))))));
    ctx.result = new Result(new LinkedHashMap<>());

    Map<String, Object> fetchdef = utility.makeFetchDef.apply(ctx);
    assertEquals("{\"thing\":{\"items\":[1,true,{\"box\":\"a  b\"}]}}", fetchdef.get("body"));

    // A string or bytes on a point that declares no JSON body go as given.
    for (Object given : List.of("{\n  \"box\": 1\n}", "{\n  }".getBytes(StandardCharsets.UTF_8))) {
      ctx.spec.body = given;
      assertTrue(given == utility.makeFetchDef.apply(ctx).get("body"), "expected the body as given");
    }
  }

  @Test
  public void makeFetchDefNumberDigits() {
    ProjectNameSDK client = client();
    Utility utility = utility();
    Context ctx = makeTestFullCtx(client, utility);
    ctx.spec = new Spec(fhMap(
        "base", "http://localhost:8080", "prefix", "", "path", "items", "suffix", "",
        "params", new LinkedHashMap<>(), "query", new LinkedHashMap<>(),
        "headers", new LinkedHashMap<>(), "method", "POST", "step", "start",
        "body", fhMap("n", List.of(1234567.89, 0.1234567890123456, 9007199254740993L))));
    ctx.result = new Result(new LinkedHashMap<>());

    Map<String, Object> fetchdef = utility.makeFetchDef.apply(ctx);
    assertEquals("{\"n\":[1234567.89,0.1234567890123456,9007199254740993]}", fetchdef.get("body"));
  }

  @Test
  public void makeOptionsBasic() {
    runsection("makeOptions", (args) -> {
      Map<String, Object> in = Helpers.toMapAny(args[0]);
      Map<String, Object> ctxmap = new LinkedHashMap<>();
      if (in != null) {
        // Test mode, so a case may leave out an option this SDK requires.
        Map<String, Object> options = new LinkedHashMap<>();
        if (in.get("options") instanceof Map) {
          options.putAll(Helpers.toMapAny(in.get("options")));
        }
        RunnerSupport.place(options, RunnerSupport.pathOf("test.active"), true);
        ctxmap.put("options", options);
        ctxmap.put("config", in.get("config"));
      }
      Context ctx = utility().makeContext.apply(ctxmap, null);
      ctx.client = client();
      ctx.utility = utility();
      return utility().makeOptions.apply(ctx);
    });
  }

  @Test
  public void makeRequestBasic() {
    runsection("makeRequest", (args) -> {
      Context ctx = OmniResolver.omniCtx(args[0], client(), utility());
      ctx.options = client().options();

      utility().makeRequest.apply(ctx);

      // Expose response/result existence for the match assertions.
      OmniResolver.omniSyncCtx(args[0], ctx);

      return null;
    });
  }

  @Test
  public void makeResponseBasic() {
    runsection("makeResponse", (args) -> {
      Context ctx = OmniResolver.omniCtx(args[0], client(), utility());

      utility().makeResponse.apply(ctx);

      OmniResolver.omniSyncCtx(args[0], ctx);

      return null;
    });
  }

  @Test
  public void makeResultBasic() {
    ProjectNameSDK client = client();
    Utility utility = utility();
    Context ctx = makeTestFullCtx(client, utility);
    ctx.spec = new Spec(fhMap(
        "base", "http://localhost:8080",
        "prefix", "/api",
        "path", "items/{id}",
        "suffix", "",
        "params", fhMap("id", "item01"),
        "query", new LinkedHashMap<>(),
        "headers", new LinkedHashMap<>(),
        "method", "GET",
        "step", "start"));
    ctx.result = new Result(fhMap(
        "ok", true,
        "status", 200,
        "statusText", "OK",
        "headers", new LinkedHashMap<>(),
        "resdata", fhMap("id", "item01", "name", "Test")));

    Result result = utility.makeResult.apply(ctx);
    assertEquals(200, result.status);
  }

  @Test
  public void makeResultNoSpec() {
    ProjectNameSDK client = client();
    Utility utility = utility();
    Context ctx = makeTestFullCtx(client, utility);
    ctx.spec = null;
    ctx.result = new Result(fhMap(
        "ok", true, "status", 200, "statusText", "OK",
        "headers", new LinkedHashMap<>()));

    try {
      utility.makeResult.apply(ctx);
      fail("expected error for null spec");
    }
    catch (RuntimeException e) {
      // expected
    }
  }

  @Test
  public void makeResultNoResult() {
    ProjectNameSDK client = client();
    Utility utility = utility();
    Context ctx = makeTestFullCtx(client, utility);
    ctx.spec = new Spec(fhMap("step", "start"));
    ctx.result = null;

    try {
      utility.makeResult.apply(ctx);
      fail("expected error for null result");
    }
    catch (RuntimeException e) {
      // expected
    }
  }

  @Test
  public void makeSpecBasic() {
    Map<String, Object> setupOpts =
        RunnerSupport.getSpec(run().spec, "makeSpec", "DEF", "setup", "a");
    ProjectNameSDK specClient = ProjectNameSDK.testSDK(null, setupOpts);
    Utility specUtility = specClient.getUtility();

    runsection("makeSpec", (args) -> {
      Context ctx = OmniResolver.omniCtx(args[0], specClient, specUtility);
      ctx.options = specClient.options();

      specUtility.makeSpec.apply(ctx);

      OmniResolver.omniSyncCtx(args[0], ctx);

      return null;
    });
  }

  // A minimal Entity: Context resolves the op through the Entity
  // interface, and a literal {name: ...} map from the fixture is not one -
  // entname would be "" and every lookup would miss, reporting
  // point_no_points for all seven cases. TS reads the same field with
  // getprop and accepts the plain map. (The go peer is plEntity.)
  static final class PlEntity implements Entity {
    private final String name;
    private final Object data;

    PlEntity(String name) {
      this(name, null);
    }

    PlEntity(String name, Object data) {
      this.name = name;
      this.data = data;
    }

    @Override
    public Object heldData() {
      return data;
    }

    @Override
    public String getName() {
      return name;
    }

    @Override
    public Entity make() {
      return new PlEntity(name);
    }

    @Override
    public Object data(Object... args) {
      return null;
    }

    @Override
    public Object match(Object... args) {
      return null;
    }
  }

  // Corpus-driven, like go: TS returns the error AS the value; java throws
  // SdkError. The corpus says `match: out: code` for both, so the error is
  // normalised to a map carrying its code here rather than forking the
  // fixture per language.
  @Test
  public void makePointBasic() {
    runsection("makePoint", (args) -> {
      Map<String, Object> ctxmap = Helpers.toMapAny(args[0]);
      if (ctxmap == null) {
        ctxmap = new LinkedHashMap<>();
      }

      Map<String, Object> em = Helpers.toMapAny(ctxmap.get("entity"));
      if (em != null) {
        String name = em.get("name") instanceof String ? (String) em.get("name") : "";
        Map<String, Object> swapped = new LinkedHashMap<>(ctxmap);
        swapped.put("entity", new PlEntity(name));
        ctxmap = swapped;
      }

      Context ctx = OmniResolver.omniCtx(ctxmap, client(), utility());
      try {
        return utility().makePoint.apply(ctx);
      }
      catch (SdkError e) {
        return fhMap("code", e.code);
      }
    });
  }

  @Test
  public void makeUrlBasic() {
    runsection("makeUrl", (args) -> {
      Context ctx = OmniResolver.omniCtx(args[0], client(), utility());
      if (ctx.result == null) {
        ctx.result = new Result(new LinkedHashMap<>());
      }
      return utility().makeUrl.apply(ctx);
    });
  }

  @Test
  public void operatorBasic() {
    runsection("operator", (args) -> {
      Map<String, Object> in = Helpers.toMapAny(args[0]);
      Operation op = new Operation(in == null ? new LinkedHashMap<>() : in);
      return fhMap(
          "entity", op.entity,
          "name", op.name,
          "input", op.input,
          "points", op.points);
    });
  }

  @Test
  public void paramBasic() {
    runsection("param", (args) -> {
      if (args.length < 2) {
        return null;
      }

      Context ctx = OmniResolver.omniCtx(args[0], client(), utility());
      // The corpus names the parameter; param takes its record.
      ParamDef paramdef = args[1] instanceof String name ? new ParamDef(name) : ParamDef.of(args[1]);

      Object result = utility().param.apply(ctx, paramdef);

      // The spec alias mutation is what mark 80 asserts on.
      OmniResolver.omniSyncCtx(args[0], ctx);

      return result;
    });
  }

  // Read from the config, never from a probe: a probe that finds no
  // credential is the regression this section exists to catch.
  @Test
  public void prepareAuthBasic() {
    Map<String, Object> options =
        RunnerSupport.atHome(Helpers.toMapAny(Config.sharedConfig().get("options")));
    Assumptions.assumeTrue(null != options && options.containsKey("auth"),
        "this SDK's config declares no auth, so it places no credential");

    // The case sends its key as given: a scheme that encodes or signs it cannot.
    Map<String, Object> setup =
        RunnerSupport.getSpec(run().spec, "prepareAuth", "DEF", "setup", "a");
    Map<String, Object> setupOpts = RunnerSupport.keyed(setup, RunnerSupport.RAW);
    Assumptions.assumeTrue(null != RunnerSupport.keyed(setup), RunnerSupport.UNKEYED);
    Assumptions.assumeTrue(null != setupOpts, RunnerSupport.UNRAW);
    ProjectNameSDK authClient = ProjectNameSDK.testSDK(null, setupOpts);
    Utility authUtility = authClient.getUtility();

    // The corpus writes the credential as `headers.authorization`: a
    // PLACEHOLDER each runner points at the container and name this API
    // actually uses, where the client's own prepareAuth places it on a
    // blank spec.
    PipelineTest.AuthCred cred = PipelineTest.authFound(authClient);
    assertNotNull(cred, "prepareAuth placed no credential in headers or query");

    // An absent section is runsection's report to make.
    Map<String, Object> section = Helpers.toMapAny(run().spec.get("prepareAuth"));
    boolean swap = section != null
        && (!"headers".equals(cred.where()) || !"authorization".equals(cred.name()));
    Object original = swap ? section.get("basic") : null;
    if (swap) {
      section.put("basic", retargetAuth(original, cred));
    }

    try {
      runsection("prepareAuth", (args) -> {
        Context ctx = OmniResolver.omniCtx(args[0], authClient, authUtility);
        // The client's own option table, scheme and all.
        Map<String, Object> given = Helpers.toMapAny(args[0]);
        if (null == given || !given.containsKey("options")) {
          ctx.options = null;
        }

        authUtility.prepareAuth.apply(ctx);

        OmniResolver.omniSyncCtx(args[0], ctx);

        return null;
      });
    }
    finally {
      if (swap) {
        section.put("basic", original);
      }
    }
  }

  @Test
  public void prepareBodyBasic() {
    runsection("prepareBody", (args) -> {
      Context ctx = OmniResolver.omniCtx(args[0], client(), utility());
      return utility().prepareBody.apply(ctx);
    });
  }

  @Test
  public void prepareHeadersBasic() {
    runsection("prepareHeaders", (args) -> {
      Context ctx = OmniResolver.omniCtx(args[0], client(), utility());
      return utility().prepareHeaders.apply(ctx);
    });
  }

  @Test
  public void prepareMethodBasic() {
    runsection("prepareMethod", (args) -> {
      Context ctx = OmniResolver.omniCtx(args[0], client(), utility());
      // An op the API does not define resolves NO method; ts answers
      // undefined there and java answers null - both are "no value" to
      // the corpus.
      String method = utility().prepareMethod.apply(ctx);
      if (method == null || method.isEmpty()) {
        return null;
      }
      return method;
    });
  }

  @Test
  public void prepareParamsBasic() {
    runsection("prepareParams", (args) -> {
      Context ctx = OmniResolver.omniCtx(args[0], client(), utility());
      return utility().prepareParams.apply(ctx);
    });
  }

  // Was two hand-written cases that had drifted out of the shared corpus
  // (the preparePath fixture shipped as an empty `set: []`). Now driven by
  // the corpus like every other section, so all ports assert the same
  // separator/blank-segment behaviour.
  @Test
  public void preparePathBasic() {
    runsection("preparePath", (args) -> {
      Context ctx = OmniResolver.omniCtx(args[0], client(), utility());
      return utility().preparePath.apply(ctx);
    });
  }

  @Test
  public void prepareQueryBasic() {
    runsection("prepareQuery", (args) -> {
      Context ctx = OmniResolver.omniCtx(args[0], client(), utility());
      return utility().prepareQuery.apply(ctx);
    });
  }

  @Test
  public void resultBasicBasic() {
    runsection("resultBasic", (args) -> {
      Context ctx = OmniResolver.omniCtx(args[0], client(), utility());

      Result result = utility().resultBasic.apply(ctx);

      Map<String, Object> out = fhMap(
          "status", result.status,
          "statusText", result.statusText);
      if (result.err != null) {
        out.put("err", fhMap("message", result.err.getMessage()));
      }

      return out;
    });
  }

  @Test
  public void resultBodyBasic() {
    runsection("resultBody", (args) -> {
      Context ctx = OmniResolver.omniCtx(args[0], client(), utility());

      utility().resultBody.apply(ctx);

      OmniResolver.omniSyncCtx(args[0], ctx);

      return null;
    });
  }

  // A codec section a project's corpus has not pulled yet is skipped, as is one
  // for a codec this SDK was generated without: its model has no such point.
  static void runcodec(String name, String kind, String codec, OmniResolver.Subject subject) {
    OmniResolver.Run run = run();
    Map<String, Object> section = Helpers.toMapAny(
        Helpers.toMapAny(run.spec.get(name)) == null ? null
            : Helpers.toMapAny(run.spec.get(name)).get(kind));
    Assumptions.assumeTrue(section != null,
        "this project's test.json has no " + name + "." + kind + " section");
    Assumptions.assumeTrue(codec == null || utility().codec.get(codec) != null,
        "this SDK was generated without a " + codec + " codec");
    Object set = section.get("set");
    assertTrue(set instanceof List && !((List<Object>) set).isEmpty(),
        "test corpus section '" + name + "." + kind + "' is EMPTY");
    run.runset(section, subject);
  }

  // `source$` is a source built by binary.bytes, `bytes$` bytes; both latin1.
  static Object sourced(Object val) {
    if (val instanceof List) {
      List<Object> out = new ArrayList<>();
      for (Object item : (List<Object>) val) {
        out.add(sourced(item));
      }
      return out;
    }
    if (!(val instanceof Map)) {
      return val;
    }
    Map<String, Object> map = (Map<String, Object>) val;
    if (map.get("source$") instanceof String) {
      byte[] data = ((String) map.get("source$")).getBytes(StandardCharsets.ISO_8859_1);
      Object name = map.get("name");
      Object type = map.get("type");
      return client().binary.bytes(data, name instanceof String ? (String) name : null,
          type instanceof String ? (String) type : null);
    }
    if (map.get("bytes$") instanceof String) {
      return ((String) map.get("bytes$")).getBytes(StandardCharsets.ISO_8859_1);
    }
    Map<String, Object> out = new LinkedHashMap<>();
    for (Map.Entry<String, Object> e : map.entrySet()) {
      out.put(e.getKey(), sourced(e.getValue()));
    }
    return out;
  }

  static Object latin1(Object body) {
    return body instanceof byte[]
        ? new String((byte[]) body, StandardCharsets.ISO_8859_1) : body;
  }

  @Test
  public void bodyForm() {
    runbody("form", "form");
  }

  @Test
  public void bodyMultipart() {
    runbody("multipart", "multipart");
  }

  @Test
  public void bodyRaw() {
    runbody("raw", null);
  }

  private void runbody(String kind, String codec) {
    Utility.CtxFn<String> boundary = utility().multipartBoundary;
    utility().multipartBoundary = (ctx) -> "BOUNDARY";
    try {
      runcodec("prepareBody", kind, codec, (args) -> {
        Context ctx = OmniResolver.omniCtx(args[0], client(), utility());
        ctx.reqdata = Helpers.toMapAny(sourced(ctx.reqdata));
        ctx.reqmatch = Helpers.toMapAny(sourced(ctx.reqmatch));
        ctx.spec = new Spec();
        Object body = latin1(utility().prepareBody.apply(ctx));
        Object type = ctx.spec.headers.get("content-type");
        return null == type ? fhMap("body", body) : fhMap("type", type, "body", body);
      });
    }
    finally {
      utility().multipartBoundary = boundary;
    }
  }

  @Test
  public void resbodyRaw() {
    runcodec("resultBody", "raw", "raw", (args) -> {
      Context ctx = OmniResolver.omniCtx(args[0], client(), utility());
      ctx.response.body = sourced(ctx.response.body);
      utility().resultBody.apply(ctx);
      Map<String, Object> transfer = ctx.ctrl == null ? null : ctx.ctrl.transfer;
      if (transfer != null && transfer.get("bytes") != null) {
        transfer.put("bytes", latin1(transfer.get("bytes")));
      }
      OmniResolver.omniSyncCtx(args[0], ctx);
      return null;
    });
  }

  @Test
  public void fetchdefEncoded() {
    runcodec("makeFetchDef", "encoded", null, (args) -> {
      Context ctx = OmniResolver.omniCtx(args[0], client(), utility());
      ctx.spec.body = sourced(ctx.spec.body);
      Utility own = utility().copy();
      own.makeUrl = (c) -> c.spec.url;
      ctx.utility = own;
      Map<String, Object> fetchdef = new LinkedHashMap<>(own.makeFetchDef.apply(ctx));
      fetchdef.put("body", latin1(fetchdef.get("body")));
      return fetchdef;
    });
  }

  // `spec$` is the context's own spec, read from the same map the context was built from.
  @Test
  public void cleanBinary() {
    runcodec("clean", "binary", null, (args) -> {
      Map<String, Object> cmap = Helpers.toMapAny(sourced(args[0]));
      Context ctx = OmniResolver.omniCtx(cmap, client(), utility());
      return utility().clean.apply(ctx,
          "spec$".equals(args[1]) ? cmap.get("spec") : sourced(args[1]));
    });
  }

  // The clean settings a case is written for, whatever this project sets.
  static final Map<String, Object> CLEANING = Map.of(
      "active", true,
      "hint", 0,
      "keys", List.of("key", "secret", "token", "refresh", "password", "passwd",
          "authorization", "cookie", "credential", "signature"),
      "mask", "[redacted]",
      "min", 4);

  // A call that holds what a case says it does: its client's clean settings,
  // the places of its entity's links, the entity's data, and the answer.
  static Context holding(Map<String, Object> held) {
    Map<String, Object> clean = new LinkedHashMap<>(CLEANING);
    if (held.get("clean") instanceof Map) {
      clean.putAll((Map<String, Object>) held.get("clean"));
    }
    Map<String, Object> ctxmap = new LinkedHashMap<>(held);
    ctxmap.put("cleancfg", ProjectNameSDK.testSDK(null,
        RunnerSupport.translated(fhMap("clean", clean))).getRootCtx().cleancfg);
    ctxmap.put("config", fhMap("entity", fhMap("file", fhMap("links", held.get("links")))));
    ctxmap.put("entity", new PlEntity("file", held.get("data")));
    return OmniResolver.omniCtx(ctxmap, client(), utility());
  }

  private void runclean(String kind) {
    runcodec("clean", kind, null, (args) -> {
      Map<String, Object> held = Helpers.toMapAny(args[0]);
      return utility().clean.apply(holding(held), held.get("value"));
    });
  }

  @Test
  public void cleanText() {
    runclean("text");
  }

  @Test
  public void cleanLink() {
    runclean("link");
  }

  @Test
  public void resultHeadersBasic() {
    runsection("resultHeaders", (args) -> {
      Context ctx = OmniResolver.omniCtx(args[0], client(), utility());

      utility().resultHeaders.apply(ctx);

      OmniResolver.omniSyncCtx(args[0], ctx);

      return null;
    });
  }

  @Test
  public void transformRequestBasic() {
    runsection("transformRequest", (args) -> {
      Context ctx = OmniResolver.omniCtx(args[0], client(), utility());

      Object result = utility().transformRequest.apply(ctx);

      // The step advance is what the match assertion reads.
      OmniResolver.omniSyncCtx(args[0], ctx);

      return result;
    });
  }

  @Test
  public void transformResponseBasic() {
    runsection("transformResponse", (args) -> {
      Context ctx = OmniResolver.omniCtx(args[0], client(), utility());

      Object result = utility().transformResponse.apply(ctx);

      OmniResolver.omniSyncCtx(args[0], ctx);

      return result;
    });
  }

  // A 204 has no body: struct's UNDEF is not null, so held as resdata an
  // update would take it for data and replace the entity's.
  @Test
  public void transformResponseNoValue() {
    Context ctx = OmniResolver.omniCtx(fhMap(
        "result", fhMap("ok", true, "status", 204, "body", null),
        "spec", fhMap("step", ""),
        "point", fhMap("transform", fhMap("res", "`body.data`"))), client(), utility());

    assertNull(utility().transformResponse.apply(ctx));
    assertNull(ctx.result.resdata);
  }

  // What a case that gives no option expects: this SDK's own defaults, which
  // its project may set.
  @SuppressWarnings("unchecked")
  static Map<String, Object> ownDefaults(Map<String, Object> out, Map<String, Object> spec) {
    out.replaceAll((key, val) -> val instanceof Map
        ? ownDefaults((Map<String, Object>) val, Helpers.toMapAny(spec.get(key))) : spec.get(key));
    return out;
  }

  // The options a case gives, by id or by a former path, where this SDK sets
  // them, with what makeOptions returns; an error naming an option by a former
  // name names it by today's.
  @SuppressWarnings("unchecked")
  static void translatedCorpus(Map<String, Object> spec) {
    for (Map.Entry<String, Object> named : spec.entrySet()) {
      Map<String, Object> section = Helpers.toMapAny(named.getValue());
      if (null == section) {
        continue;
      }
      Map<String, Object> def = Helpers.toMapAny(section.get("DEF"));
      Map<String, Object> setup = null == def ? null : Helpers.toMapAny(def.get("setup"));
      if (null != setup) {
        for (Map.Entry<String, Object> entry : setup.entrySet()) {
          if (entry.getValue() instanceof Map) {
            entry.setValue(RunnerSupport.translated((Map<String, Object>) entry.getValue()));
          }
        }
      }
      for (Object group : section.values()) {
        Map<String, Object> holds = Helpers.toMapAny(group);
        if (null == holds || !(holds.get("set") instanceof List)) {
          continue;
        }
        for (Object item : (List<Object>) holds.get("set")) {
          Map<String, Object> kase = Helpers.toMapAny(item);
          if (null == kase) {
            continue;
          }
          Map<String, Object> in = Helpers.toMapAny(kase.get("in"));
          Map<String, Object> config = null == in ? null : Helpers.toMapAny(in.get("config"));
          for (Map<String, Object> holder : new Map[] {Helpers.toMapAny(kase.get("ctx")), in, config}) {
            if (null != holder && holder.get("options") instanceof Map) {
              holder.put("options", RunnerSupport.translated((Map<String, Object>) holder.get("options")));
            }
          }
          Map<String, Object> match = Helpers.toMapAny(kase.get("match"));
          if ("makeOptions".equals(named.getKey()) && null != match && match.get("out") instanceof Map) {
            Map<String, Object> out = RunnerSupport.translated((Map<String, Object>) match.get("out"));
            boolean given = Stream.of(in, config).map((holder) -> null == holder ? null : holder.get("options"))
                .anyMatch((opts) -> opts instanceof Map && !((Map<?, ?>) opts).isEmpty());
            match.put("out", given ? out : ownDefaults(out, Schema.optspec()));
          }
          if (kase.get("err") instanceof String) {
            kase.put("err", RunnerSupport.renamedText((String) kase.get("err")));
          }
        }
      }
    }
  }
}

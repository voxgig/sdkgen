package JAVAPACKAGE.sdktest;

// What the transport does for a file transfer, through the client's own
// fetcher: the test feature's byte store, the hop rule and the redirect loop
// against two origins, and the connect and idle limits against a listener
// that stalls. No case names an entity of this SDK's model.

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.junit.jupiter.api.Assertions.fail;

import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.Base64;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.function.Supplier;

import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpServer;

import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.Test;

import JAVAPACKAGE.core.BinarySourceBase;
import JAVAPACKAGE.core.Config;
import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Operation;
import JAVAPACKAGE.core.ProjectNameSDK;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.utility.BodyPlan;
import JAVAPACKAGE.utility.Transfer;

@SuppressWarnings({"unchecked"})
public class TransferTest {

  private static final String SECRET = "TRANSFER-SECRET-e4r5t6y7";
  private static final String CAPABILITY = "CAPSIG-z9x8c7v6";

  private record Hop(String where, String method, String url, Map<String, List<String>> headers,
      byte[] body) {}

  private static final List<Hop> HOPS = new ArrayList<>();
  private static final CountDownLatch RELEASE = new CountDownLatch(1);

  private static HttpServer api;
  private static HttpServer other;
  private static HttpServer limits;
  private static String apibase;
  private static String otherbase;
  private static String limitbase;

  private static Map<String, Object> map(Object... pairs) {
    Map<String, Object> out = new LinkedHashMap<>();
    for (int i = 0; i < pairs.length; i += 2) {
      out.put((String) pairs[i], pairs[i + 1]);
    }
    return out;
  }

  private static void send(HttpExchange ex, int status, String type, byte[] body)
      throws IOException {
    if (type != null) {
      ex.getResponseHeaders().set("content-type", type);
    }
    ex.sendResponseHeaders(status, body.length == 0 ? -1 : body.length);
    try (OutputStream os = ex.getResponseBody()) {
      os.write(body);
    }
  }

  private static void hold() {
    try {
      RELEASE.await(30, TimeUnit.SECONDS);
    }
    catch (InterruptedException e) {
      Thread.currentThread().interrupt();
    }
  }

  private static HttpServer origin(String where) throws IOException {
    HttpServer one = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
    one.setExecutor(Executors.newCachedThreadPool());
    one.createContext("/", (ex) -> {
      byte[] body = ex.getRequestBody().readAllBytes();
      String path = ex.getRequestURI().getPath();
      synchronized (HOPS) {
        HOPS.add(new Hop(where, ex.getRequestMethod(), ex.getRequestURI().toString(),
            new LinkedHashMap<>(ex.getRequestHeaders()), body));
      }
      if ("other".equals(where)) {
        send(ex, 200, "application/octet-stream", "BYTES".getBytes(StandardCharsets.UTF_8));
        return;
      }
      String location = switch (path) {
        case "/dl-out" -> otherbase + "/file?sig=" + CAPABILITY + "&x=1";
        case "/dl-in" -> "/file";
        case "/dl-odd" -> "https://my_bucket.example.test/file?sig=" + CAPABILITY;
        case "/up-out" -> otherbase + "/up";
        case "/up-in" -> "/up-landed";
        default -> null;
      };
      if (location == null) {
        send(ex, 200, "application/octet-stream", "BYTES".getBytes(StandardCharsets.UTF_8));
        return;
      }
      ex.getResponseHeaders().set("location", location);
      send(ex, path.startsWith("/dl") ? 302 : 307, null, new byte[0]);
    });
    one.start();
    return one;
  }

  private static HttpServer stalls() throws IOException {
    HttpServer one = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
    one.setExecutor(Executors.newCachedThreadPool());
    one.createContext("/", (ex) -> {
      switch (ex.getRequestURI().getPath()) {
        case "/silent", "/stall-upload" -> hold();
        case "/late" -> {
          try {
            Thread.sleep(200);
          }
          catch (InterruptedException e) {
            Thread.currentThread().interrupt();
          }
          ex.getResponseHeaders().set("content-type", "application/octet-stream");
          ex.sendResponseHeaders(200, 8);
          try (OutputStream os = ex.getResponseBody()) {
            os.write("xxxxxxxx".getBytes(StandardCharsets.UTF_8));
          }
        }
        case "/stall-headers", "/stall-body" -> {
          ex.getResponseHeaders().set("content-type", "application/octet-stream");
          ex.sendResponseHeaders(200, 0);
          OutputStream os = ex.getResponseBody();
          if ("/stall-body".equals(ex.getRequestURI().getPath())) {
            os.write("abc".getBytes(StandardCharsets.UTF_8));
          }
          os.flush();
          hold();
        }
        default -> {
          ex.getResponseHeaders().set("content-type", "application/octet-stream");
          ex.sendResponseHeaders(200, 0);
          try (OutputStream os = ex.getResponseBody()) {
            for (int i = 0; i < 8; i++) {
              os.write('x');
              os.flush();
              Thread.sleep(80);
            }
          }
          catch (InterruptedException e) {
            Thread.currentThread().interrupt();
          }
        }
      }
      ex.close();
    });
    one.start();
    return one;
  }

  @BeforeAll
  public static void listen() throws Exception {
    api = origin("api");
    other = origin("other");
    limits = stalls();
    apibase = "http://127.0.0.1:" + api.getAddress().getPort();
    otherbase = "http://localhost:" + other.getAddress().getPort();
    limitbase = "http://127.0.0.1:" + limits.getAddress().getPort();
  }

  @AfterAll
  public static void close() {
    RELEASE.countDown();
    for (HttpServer one : new HttpServer[] {api, other, limits}) {
      if (one != null) {
        one.stop(0);
      }
    }
  }

  private static List<String> wheres() {
    synchronized (HOPS) {
      return HOPS.stream().map((h) -> h.where() + " " + h.url().replaceAll("\\?.*", ""))
          .toList();
    }
  }

  private static void clear() {
    synchronized (HOPS) {
      HOPS.clear();
    }
  }

  private static ProjectNameSDK client(Map<String, Object> binary) {
    return clientWith(binary == null ? map() : map("binary", binary));
  }

  private static ProjectNameSDK clientWith(Map<String, Object> feature) {
    return new ProjectNameSDK(RunnerSupport.atPath(map("base", apibase, "auth", map("active", false),
        "clean", map("values", List.of(SECRET)), "feature", feature)));
  }

  // A call context: a raw response read as a stream, the caller's signal.
  private static Context ctx(ProjectNameSDK client, boolean raw,
      java.util.concurrent.Future<?> signal) {
    Map<String, Object> ctxmap = map("opname", "load", "ctrl",
        signal == null ? map() : map("signal", signal));
    if (raw) {
      ctxmap.put("point", map("response", map("kind", "raw", "binary", true)));
    }
    return client.getUtility().makeContext.apply(ctxmap, client.getRootCtx());
  }

  private static Map<String, Object> fetchdef(String method, Object body, String direction) {
    Map<String, Object> def = map("method", method, "headers",
        map("authorization", "Bearer " + SECRET));
    if (body != null) {
      def.put("body", body);
    }
    if (direction != null) {
      def.put("transfer", map("direction", direction, "slot", "file"));
    }
    return def;
  }

  private static Map<String, Object> fetch(Context ctx, String url, Map<String, Object> def) {
    return (Map<String, Object>) ctx.utility.fetcher.fetch(ctx, url, def);
  }

  private static SdkError refused(Runnable run) {
    try {
      run.run();
    }
    catch (SdkError err) {
      return err;
    }
    fail("expected a refusal");
    return null;
  }

  private static byte[] read(Object body) {
    try {
      return body instanceof InputStream ? ((InputStream) body).readAllBytes()
          : String.valueOf(body).getBytes(StandardCharsets.UTF_8);
    }
    catch (IOException e) {
      throw new RuntimeException(e);
    }
  }

  private static void bare() {
    synchronized (HOPS) {
      for (Hop h : HOPS) {
        if ("other".equals(h.where())) {
          assertFalse(String.valueOf(h.headers()).contains(SECRET),
              "a credential reached another origin");
        }
      }
    }
  }

  private static InputStream endless(AtomicInteger pulled) {
    return new InputStream() {
      public int read() {
        pulled.incrementAndGet();
        return 'z';
      }

      public int read(byte[] buf, int off, int len) {
        pulled.incrementAndGet();
        java.util.Arrays.fill(buf, off, off + len, (byte) 'z');
        return len;
      }
    };
  }

  // --- the byte store, at the mock transport ---------------------------------

  private static final Map<String, Object> READ = map("parts", List.of("doc", "{id}", "file"),
      "select", map("$action", "file"),
      "response", map("kind", "raw", "binary", true, "media", "text/plain"));
  private static final Map<String, Object> WRITE = map("parts", List.of("doc", "{id}", "file"),
      "select", map("$action", "file"), "body", map("kind", "raw", "binary", true));

  private static final class Store {
    final ProjectNameSDK sdk = ProjectNameSDK.testSDK(map(
        "entity", map("doc", map("d1", map("id", "d1"))),
        "binary", map("doc", map("d1", map("file", map("data", "0123456789",
            "type", "text/plain"))))), null);

    Map<String, Object> call(String opname, Map<String, Object> point, String id,
        Map<String, Object> headers, Object body) {
      Context ctx = sdk.getUtility().makeContext.apply(map("opname", opname,
          "reqmatch", map("id", id), "point", point), sdk.getRootCtx());
      ctx.op = new Operation(map("entity", "doc", "name", opname));
      Map<String, Object> def = map("method", "load".equals(opname) ? "GET" : "PUT",
          "headers", headers);
      if (body != null) {
        def.put("body", body);
      }
      return (Map<String, Object>) ctx.utility.fetcher.fetch(ctx, "http://mock/doc/" + id
          + "/file", def);
    }

    Map<String, Object> get(Object... headers) {
      return call("load", READ, "d1", map(headers), null);
    }

    Map<String, Object> put(Object body, Object... headers) {
      return call("update", WRITE, "d1", map(headers), body);
    }
  }

  private static int status(Map<String, Object> res) {
    return ((Number) res.get("status")).intValue();
  }

  private static Object header(Map<String, Object> res, String name) {
    return ((Map<String, Object>) res.get("headers")).get(name);
  }

  private static String text(Map<String, Object> res) {
    return new String(read(res.get("body")), StandardCharsets.ISO_8859_1);
  }

  private static String digest(byte[] bytes) throws Exception {
    return "sha-256=:" + Base64.getEncoder().encodeToString(
        MessageDigest.getInstance("SHA-256").digest(bytes)) + ":";
  }

  @Test
  public void theStoreAnswersReadsByRangeAndValidator() throws Exception {
    Store store = new Store();
    Map<String, Object> whole = store.get();
    assertEquals(200, status(whole));
    assertEquals("0123456789", text(whole));
    assertEquals("10", header(whole, "content-length"));
    assertEquals("bytes", header(whole, "accept-ranges"));
    assertEquals("text/plain", header(whole, "content-type"));
    String etag = (String) header(whole, "etag");
    assertTrue(etag.matches("^\"[0-9a-f]{32}\"$"), etag);
    assertEquals(digest("0123456789".getBytes(StandardCharsets.UTF_8)),
        header(whole, "repr-digest"));

    String[][] ranges = {
        {"bytes=2-4", "234", "bytes 2-4/10"}, {"bytes=7-", "789", "bytes 7-9/10"},
        {"bytes=-3", "789", "bytes 7-9/10"}, {"bytes=8-20", "89", "bytes 8-9/10"},
        {"bytes=-20", "0123456789", "bytes 0-9/10"}};
    for (String[] one : ranges) {
      Map<String, Object> res = store.get("range", one[0]);
      assertEquals(206, status(res), one[0]);
      assertEquals(one[1], text(res), one[0]);
      assertEquals(one[2], header(res, "content-range"), one[0]);
      assertEquals(String.valueOf(one[1].length()), header(res, "content-length"), one[0]);
    }
    for (String unsatisfiable : List.of("bytes=10-", "bytes=-0")) {
      Map<String, Object> res = store.get("range", unsatisfiable);
      assertEquals(416, status(res), unsatisfiable);
      assertEquals("bytes */10", header(res, "content-range"));
    }
    for (String ignored : List.of("bytes=4-2", "bytes=0-1,4-5")) {
      Map<String, Object> res = store.get("range", ignored);
      assertEquals(200, status(res), ignored);
      assertEquals("0123456789", text(res));
    }

    for (String match : List.of(etag, "\"other\", W/" + etag)) {
      Map<String, Object> res = store.get("if-none-match", match);
      assertEquals(304, status(res), match);
      assertEquals(etag, header(res, "etag"));
    }
    assertEquals(200, status(store.get("if-none-match", "\"other\"")));
    assertEquals(412, status(store.get("if-match", "\"other\"")));
    assertEquals(200, status(store.get("if-match", etag)));
    assertEquals(412, status(store.get("if-match", "W/" + etag)));
    assertEquals("0123456789", text(store.get("range", "bytes=0-0", "if-range", "\"other\"")));
    assertEquals(206, status(store.get("range", "bytes=0-0", "if-range", etag)));
  }

  @Test
  public void theStoreChecksWritesAndKeepsWhatTheyCarry() throws Exception {
    Store store = new Store();
    String etag = (String) header(store.get(), "etag");
    assertEquals(412, status(store.put(new byte[] {1}, "if-match", "\"other\"")));
    assertEquals(412, status(store.put(new byte[] {1}, "if-none-match", "*")));
    assertEquals(400, status(store.put(new byte[] {1}, "repr-digest", "sha-256=:AAAA:")));

    Map<String, Object> written = store.put(new byte[] {0, (byte) 0xff, 1},
        "content-type", "image/png", "if-match", etag);
    assertEquals(200, status(written));
    Map<String, Object> got = store.get();
    assertArrayEquals(new byte[] {0, (byte) 0xff, 1}, read(got.get("body")));
    assertEquals("image/png", header(got, "content-type"));
    assertFalse(etag.equals(header(got, "etag")), "the version did not change");

    byte[] abc = "abc".getBytes(StandardCharsets.UTF_8);
    assertEquals(200, status(store.put(new ByteArrayInputStream(abc),
        "repr-digest", digest(abc))));
    assertEquals("abc", text(store.get()));

    Map<String, Object> slots = (Map<String, Object>) ((Map<String, Object>) ((Map<String, Object>)
        callSlots(store.sdk)).get("doc")).get("d1");
    Map<String, Object> one = (Map<String, Object>) slots.get("file");
    assertEquals(List.of("etag", "size", "type"), one.keySet().stream().sorted().toList());
    assertFalse(String.valueOf(callSlots(store.sdk)).contains("abc"), "the debug view copied");
  }

  @Test
  public void theStoreAnswersMissingSlotsAndRecordsWith404() {
    Store store = new Store();
    assertEquals(200, status(store.put("x".getBytes(StandardCharsets.UTF_8))));
    Map<String, Object> never = store.call("load", map("parts", List.of("doc", "{id}", "art"),
        "select", map("$action", "art"), "response", map("kind", "raw", "binary", true)),
        "d1", map(), null);
    assertEquals(404, status(never));
    Map<String, Object> starred = store.call("load", map("parts", List.of("doc", "{id}", "art"),
        "select", map("$action", "art"), "response", map("kind", "raw", "binary", true)),
        "d1", map("if-match", "*"), null);
    assertEquals(404, status(starred));
    assertEquals(404, status(store.call("update", WRITE, "missing", map(), new byte[] {1})));
  }

  @Test
  public void aRecordCreatedWhereNothingWasSeededIsKept() {
    ProjectNameSDK sdk = ProjectNameSDK.testSDK(null, null);
    Context made = sdk.getUtility().makeContext.apply(map("opname", "create",
        "reqdata", map("title", "kept")), sdk.getRootCtx());
    made.op = new Operation(map("entity", "note", "name", "create"));
    Map<String, Object> res = (Map<String, Object>) made.utility.fetcher.fetch(made,
        "http://mock/note", map("method", "POST", "headers", map()));
    assertEquals(200, status(res));
    java.util.regex.Matcher idm = java.util.regex.Pattern.compile("\"id\"\\s*:\\s*\"([^\"]+)\"")
        .matcher(json(res));
    assertTrue(idm.find(), "the created record has no id: " + json(res));
    String id = idm.group(1);

    Context load = sdk.getUtility().makeContext.apply(map("opname", "load",
        "reqmatch", map("id", id)), sdk.getRootCtx());
    load.op = new Operation(map("entity", "note", "name", "load"));
    Map<String, Object> got = (Map<String, Object>) load.utility.fetcher.fetch(load,
        "http://mock/note/" + id, map("method", "GET", "headers", map()));
    assertEquals(200, status(got));
    assertTrue(json(got).matches("(?s).*\"title\"\\s*:\\s*\"kept\".*"), json(got));
  }

  private static String json(Map<String, Object> res) {
    Object payload = ((Supplier<Object>) res.get("json")).get();
    return JAVAPACKAGE.utility.struct.Struct.jsonify(payload);
  }

  private static Object callSlots(ProjectNameSDK sdk) {
    for (Object f : sdk.features) {
      if ("test".equals(((JAVAPACKAGE.core.Feature) f).getName())) {
        try {
          return f.getClass().getMethod("slots").invoke(f);
        }
        catch (ReflectiveOperationException e) {
          throw new RuntimeException(e);
        }
      }
    }
    return null;
  }

  // --- other origins ---------------------------------------------------------

  @Test
  public void aDownloadFollowsToAnotherOriginBareAndItsLocationIsASecret() {
    clear();
    ProjectNameSDK client = client(null);
    Context ctx = ctx(client, true, null);
    Map<String, Object> res = fetch(ctx, apibase + "/dl-out", fetchdef("GET", null, "read"));
    assertEquals(200, status(res));
    assertEquals("BYTES", new String(read(res.get("body")), StandardCharsets.UTF_8));
    assertEquals(List.of("api /dl-out", "other /file"), wheres());
    bare();
    Object masked = client.getUtility().clean.apply(ctx, "at " + otherbase + "/file?sig="
        + CAPABILITY + "&x=1");
    assertFalse(String.valueOf(masked).contains(CAPABILITY), String.valueOf(masked));
  }

  // java.net.URI reads no host of such a name, and its client takes no such URI.
  @Test
  public void aHostThatTheClientDoesNotReachIsRefusedWithoutItsUrl() {
    for (Map<String, Object> binary : List.of(map(), map("hosts", List.of("my_bucket.example.test")),
        map("hosts", List.of("null")))) {
      clear();
      ProjectNameSDK client = client(binary);
      Context ctx = ctx(client, true, null);
      SdkError err = refused(() -> fetch(ctx, apibase + "/dl-odd", fetchdef("GET", null, "read")));
      assertEquals("binary_redirect_refused", err.code);
      assertTrue(err.getMessage().contains("its host is one that Java's HTTP client does not reach"),
          err.getMessage());
      assertEquals(List.of("api /dl-odd"), wheres());
      Object masked = client.getUtility().clean.apply(ctx, "at sig=" + CAPABILITY);
      assertFalse(String.valueOf(masked).contains(CAPABILITY), "its URL is no secret of the call");
    }
  }

  @Test
  public void aRequestThatIsNoTransferIsFollowedAsBeforeAndRegistersNothing() {
    clear();
    ProjectNameSDK client = client(null);
    Context ctx = ctx(client, true, null);
    assertEquals(200, status(fetch(ctx, apibase + "/dl-out", fetchdef("GET", null, null))));
    Object plain = client.getUtility().clean.apply(ctx, "at " + CAPABILITY);
    assertTrue(String.valueOf(plain).contains(CAPABILITY), "a plain request registered it");
    assertEquals(307, status(fetch(ctx(client, false, null), apibase + "/up-out",
        fetchdef("PUT", "UP".getBytes(StandardCharsets.UTF_8), null))));
  }

  // With retry on, where this SDK carries it: it repeats no refusal.
  @Test
  public void anUploadNeverFollowsToAnotherOrigin() {
    Map<?, ?> carried = (Map<?, ?>) Config.sharedConfig().get("feature");
    ProjectNameSDK client = clientWith(null == carried || null == carried.get("retry") ? map()
        : map("retry", map("active", true, "delay", map("min", 1))));
    List<Map<String, Object>> defs = List.of(
        fetchdef("PUT", "UP".getBytes(StandardCharsets.UTF_8), "write"),
        fetchdef("PUT", new ByteArrayInputStream(new byte[] {1, 2}), "write"),
        fetchdef("PUT", "UP".getBytes(StandardCharsets.UTF_8), "read"));
    for (Map<String, Object> def : defs) {
      clear();
      SdkError err = refused(() -> fetch(ctx(client, false, null), apibase + "/up-out", def));
      assertEquals("binary_redirect_refused", err.code);
      assertTrue(err.getMessage().contains("an upload never follows"), err.getMessage());
      assertEquals(List.of("api /up-out"), wheres());
    }
  }

  @Test
  public void anUploadFollowsToAHostTheOptionNames() {
    clear();
    ProjectNameSDK client = client(map("hosts", List.of("localhost")));
    Map<String, Object> res = fetch(ctx(client, false, null), apibase + "/up-out",
        fetchdef("PUT", "UP".getBytes(StandardCharsets.UTF_8), "write"));
    assertEquals(200, status(res));
    assertEquals(List.of("api /up-out", "other /up"), wheres());
    synchronized (HOPS) {
      assertEquals("UP", new String(HOPS.get(1).body(), StandardCharsets.UTF_8));
    }
    bare();
  }

  @Test
  public void aStreamIsSentAgainOnlyFromItsReopen() {
    clear();
    ProjectNameSDK client = client(null);
    SdkError err = refused(() -> fetch(ctx(client, false, null), apibase + "/up-in",
        fetchdef("PUT", new ByteArrayInputStream("ONE".getBytes(StandardCharsets.UTF_8)),
            "write")));
    assertEquals("binary_redirect_refused", err.code);
    assertTrue(err.getMessage().contains("cannot be sent again"), err.getMessage());
    assertEquals(1, wheres().size());

    clear();
    AtomicInteger reopened = new AtomicInteger();
    Map<String, Object> def = fetchdef("PUT",
        new ByteArrayInputStream("ONE".getBytes(StandardCharsets.UTF_8)), "write");
    def.put("reopen", (Supplier<Object>) () -> {
      reopened.incrementAndGet();
      return new ByteArrayInputStream("ONE".getBytes(StandardCharsets.UTF_8));
    });
    assertEquals(200, status(fetch(ctx(client, false, null), apibase + "/up-in", def)));
    assertEquals(1, reopened.get());
    assertEquals(List.of("api /up-in", "api /up-landed"), wheres());
    synchronized (HOPS) {
      for (Hop h : HOPS) {
        assertEquals("ONE", new String(h.body(), StandardCharsets.UTF_8));
        assertTrue(String.valueOf(h.headers()).contains(SECRET), "the same origin lost it");
      }
    }
  }

  @Test
  public void aDownloadToAHostTheOptionDoesNotNameIsRefused() {
    clear();
    ProjectNameSDK client = client(map("hosts", List.of("cdn.example.com")));
    SdkError err = refused(() -> fetch(ctx(client, true, null), apibase + "/dl-out",
        fetchdef("GET", null, "read")));
    assertEquals("binary_redirect_refused", err.code);
    assertFalse(err.getMessage().contains(CAPABILITY), err.getMessage());
    assertEquals(List.of("api /dl-out"), wheres());
  }

  private static String hop(List<String> hosts, String from, String to, boolean upload) {
    ProjectNameSDK client = client(hosts == null ? null : map("hosts", hosts));
    return Transfer.hopRefusal(client.getRootCtx(),
        map("direction", upload ? "write" : "read"), map(), URI.create(from), URI.create(to));
  }

  @Test
  public void theHopRule() {
    assertNull(hop(null, "https://a.example/f", "https://b.example/f", false));
    assertNotNull(hop(null, "https://a.example/f", "http://b.example/f", false));
    assertNotNull(hop(null, "https://a.example/f", "http://a.example/f", false));
    assertNotNull(hop(null, "https://127.0.0.1/f", "http://localhost/f", false));
    assertNotNull(hop(null, "http://a.example/f", "http://b.example/f", false));
    assertNotNull(hop(null, "https://a.example/f", "ftp://b.example/f", false));
    assertNull(hop(null, "http://127.0.0.1:1/f", "http://localhost:2/f", false));
    assertNull(hop(List.of("b.example"), "http://a.example/f", "http://b.example/f", false));
    assertNotNull(hop(List.of("b.example"), "https://a.example/f", "http://b.example/f", false));
    assertNotNull(hop(null, "https://a.example/f", "https://b.example/f", true));
  }

  // An empty idempotency header names the default, as the idempotency feature reads it.
  @Test
  public void aKeyedWriteIsKnownByTheDefaultHeaderWhereTheOptionIsEmpty() {
    ProjectNameSDK client = new ProjectNameSDK(RunnerSupport.atPath(map("base", apibase,
        "auth", map("active", false), "feature", map("idempotency", map("header", "")))));
    assertTrue(Transfer.idempotent(client.getRootCtx(),
        map("method", "POST", "headers", map("Idempotency-Key", "k1"))));
    assertFalse(Transfer.idempotent(client.getRootCtx(), map("method", "POST", "headers", map())));
  }

  // --- connect and idle limits -----------------------------------------------

  private static void timesOut(String kind, long ms, Runnable run) {
    long start = System.nanoTime();
    SdkError err = refused(run);
    assertEquals("timeout", err.code, err.getMessage());
    assertEquals(map("kind", kind, "ms", ms), err.timeout);
    assertTrue(System.nanoTime() - start < 5_000_000_000L, "the limit was not prompt");
  }

  @Test
  public void aDownloadThatNeverStartsFailsItsConnectLimit() {
    ProjectNameSDK client = clientWith(
        map("binary", map("connect", 60), "retry", map("active", false)));
    timesOut("connect", 60, () -> fetch(ctx(client, true, null), limitbase + "/silent",
        fetchdef("GET", null, "read")));
  }

  // The runs at once, each on a thread of its own; the first failure is the case's.
  private static void together(List<Runnable> runs) throws Exception {
    java.util.concurrent.ExecutorService pool = Executors.newFixedThreadPool(runs.size());
    try {
      List<java.util.concurrent.Future<?>> all = new ArrayList<>();
      for (Runnable run : runs) {
        all.add(pool.submit(run));
      }
      for (java.util.concurrent.Future<?> one : all) {
        try {
          one.get();
        }
        catch (java.util.concurrent.ExecutionException err) {
          if (err.getCause() instanceof Error) {
            throw (Error) err.getCause();
          }
          throw (Exception) err.getCause();
        }
      }
    }
    finally {
      pool.shutdownNow();
    }
  }

  @Test
  public void aBodyThatStallsFailsItsIdleLimit() throws Exception {
    List<Runnable> runs = new ArrayList<>();
    for (String path : List.of("/stall-headers", "/stall-body")) {
      runs.add(() -> {
        ProjectNameSDK client = client(map("idle", 1000));
        Map<String, Object> res = fetch(ctx(client, true, null), limitbase + path,
            fetchdef("GET", null, "read"));
        assertEquals(200, status(res), path);
        timesOut("idle", 1000, () -> read(res.get("body")));
      });
    }
    together(runs);
  }

  // With retry off: another attempt would find the stream spent.
  @Test
  public void anUploadTheServerDoesNotReadFailsItsIdleLimit() {
    ProjectNameSDK client = clientWith(
        map("binary", map("idle", 100), "retry", map("active", false)));
    AtomicInteger pulled = new AtomicInteger();
    timesOut("idle", 100, () -> fetch(ctx(client, false, null), limitbase + "/stall-upload",
        fetchdef("PUT", endless(pulled), "write")));
  }

  @Test
  public void aCancelledUploadStopsItsBodyPromptly() {
    ProjectNameSDK client = client(map("idle", 5000, "connect", 5000));
    java.util.concurrent.CompletableFuture<Object> cancelled =
        new java.util.concurrent.CompletableFuture<>();
    AtomicInteger pulled = new AtomicInteger();
    Executors.newSingleThreadScheduledExecutor().schedule(() -> cancelled.cancel(true), 150,
        TimeUnit.MILLISECONDS);
    long start = System.nanoTime();
    SdkError err = refused(() -> fetch(ctx(client, false, cancelled),
        limitbase + "/stall-upload", fetchdef("PUT", endless(pulled), "write")));
    assertEquals("request_aborted", err.code, err.getMessage());
    assertTrue(System.nanoTime() - start < 2_000_000_000L, "the cancellation was not prompt");
    int seen = pulled.get();
    try {
      Thread.sleep(100);
    }
    catch (InterruptedException e) {
      Thread.currentThread().interrupt();
    }
    assertEquals(seen, pulled.get(), "the body was read on after the cancellation");
  }

  @Test
  public void aTrickleThatKeepsMovingPasses() {
    ProjectNameSDK client = client(map("idle", 1500));
    Map<String, Object> res = fetch(ctx(client, true, null), limitbase + "/trickle",
        fetchdef("GET", null, "read"));
    assertEquals("xxxxxxxx", new String(read(res.get("body")), StandardCharsets.UTF_8));
  }

  @Test
  public void aByteThatGoesAfterTheAnswerBeginsNoLimit() throws Exception {
    Context ctx = ctx(client(map("idle", 100)), true, null);
    InputStream[] sent = new InputStream[1];
    Map<String, Object> res = (Map<String, Object>) Transfer.timed(ctx,
        fetchdef("PUT", new ByteArrayInputStream(new byte[9]), "write"), (def) -> {
          sent[0] = (InputStream) def.get("body");
          return map("status", 200, "body", new ByteArrayInputStream(new byte[4]));
        });
    assertEquals(0, sent[0].read());
    Thread.sleep(400);
    assertEquals(4, read(res.get("body")).length);
  }

  // The timeout feature's deadline is replaced by the limits on a transfer,
  // and still bounds a record request.
  @Test
  public void theTimeoutFeatureLeavesATransferToItsLimits() {
    // The constructor refuses a feature the SDK was generated without.
    Object generated = Config.sharedConfig().get("feature");
    org.junit.jupiter.api.Assumptions.assumeTrue(generated instanceof Map
        && ((Map<String, Object>) generated).containsKey("timeout"),
        "the timeout feature is not in this SDK");
    Map<String, Object> opts = map("base", apibase, "auth", map("active", false), "feature", map(
        "timeout", map("active", true, "ms", 50), "binary", map("idle", 1500)));
    ProjectNameSDK client = new ProjectNameSDK(RunnerSupport.atPath(opts));
    Map<String, Object> res = fetch(ctx(client, true, null), limitbase + "/trickle",
        fetchdef("GET", null, "read"));
    assertEquals("xxxxxxxx", new String(read(res.get("body")), StandardCharsets.UTF_8));

    Map<String, Object> late = fetch(ctx(client, true, null), limitbase + "/late",
        fetchdef("GET", null, "read"));
    assertEquals("xxxxxxxx", new String(read(late.get("body")), StandardCharsets.UTF_8));

    Map<String, Object> stalled = fetch(ctx(client, true, null), limitbase + "/stall-body",
        fetchdef("GET", null, "read"));
    timesOut("idle", 1500, () -> read(stalled.get("body")));

    RuntimeException plain = null;
    try {
      fetch(ctx(client, false, null), limitbase + "/silent", fetchdef("GET", null, null));
    }
    catch (RuntimeException err) {
      plain = err;
    }
    assertNotNull(plain, "a record request outlived the deadline");
    assertTrue(plain instanceof SdkError && "timeout".equals(((SdkError) plain).code),
        String.valueOf(plain));
    assertNull(((SdkError) plain).timeout, "the feature's own timeout carries no kind");
  }

  @Test
  public void aRecordRequestIsNotATransfer() {
    ProjectNameSDK client = client(map("connect", 1, "idle", 1));
    Map<String, Object> res = fetch(ctx(client, false, null), limitbase + "/trickle",
        fetchdef("GET", null, null));
    assertEquals("xxxxxxxx", new String(read(res.get("body")), StandardCharsets.UTF_8));
  }

  // --- faults inside a body: the one shape netsim and the test feature share ---

  private static Map<String, Object> bodied(int status, int chunk) {
    byte[] all = "abcdefghij".getBytes(StandardCharsets.UTF_8);
    InputStream two = new InputStream() {
      private int at = 0;

      @Override
      public int read() {
        return this.at < all.length ? all[this.at++] & 0xff : -1;
      }

      @Override
      public int read(byte[] buf, int off, int len) {
        if (all.length <= this.at) {
          return -1;
        }
        int n = Math.min(Math.min(len, chunk), all.length - this.at);
        System.arraycopy(all, this.at, buf, off, n);
        this.at += n;
        return n;
      }
    };
    return map("status", status, "statusText", "OK", "headers", map(), "body", two);
  }

  // What a faulted body reads, and the code it fails with, if any.
  private static Object[] drained(Object answer) {
    InputStream in = (InputStream) ((Map<String, Object>) answer).get("body");
    java.io.ByteArrayOutputStream got = new java.io.ByteArrayOutputStream();
    byte[] buf = new byte[64];
    try {
      for (int n = in.read(buf); 0 <= n; n = in.read(buf)) {
        got.write(buf, 0, n);
      }
    }
    catch (SdkError err) {
      return new Object[] {got.toString(StandardCharsets.ISO_8859_1), err.code};
    }
    catch (IOException err) {
      return new Object[] {got.toString(StandardCharsets.ISO_8859_1), "io"};
    }
    return new Object[] {got.toString(StandardCharsets.ISO_8859_1), null};
  }

  private static Object faulted(Transfer.Faults faults, Context ctx, Object answer) {
    return faults.apply(ctx, answer, fetchdef("GET", null, "read"));
  }

  @Test
  public void aBodyWhoseRequestHasEndedOpensItsSourceNoMore() {
    AtomicInteger opened = new AtomicInteger();
    BinarySourceBase source = new BinarySourceBase("bytes", null, null) {
      @Override
      public long size() {
        return 4;
      }

      @Override
      public boolean replayable() {
        return true;
      }

      @Override
      public InputStream open(Context ctx) {
        opened.incrementAndGet();
        return new ByteArrayInputStream(new byte[4]);
      }
    };
    BodyPlan plan = new BodyPlan(List.of(source), null);
    InputStream body = plan.open(null);
    plan.release();
    assertThrows(IOException.class, () -> body.read(new byte[4], 0, 4));
    assertEquals(0, opened.get());
  }

  @Test
  public void aBodyCutFailsAfterItsBytesOnce() {
    Context ctx = ctx(client(null), true, null);
    Transfer.Faults faults = Transfer.bodyFaults(map("cut", map("after", 4, "times", 1)),
        (ms) -> { });
    Object[] first = drained(faulted(faults, ctx, bodied(200, 5)));
    assertEquals("abcd", first[0]);
    assertEquals("netsim_cut", first[1]);
    Object[] next = drained(faulted(faults, ctx, bodied(200, 5)));
    assertEquals("abcdefghij", next[0]);
    assertNull(next[1]);
  }

  @Test
  public void aCorruptByteIsFlippedForItsTimes() {
    Context ctx = ctx(client(null), true, null);
    Transfer.Faults faults = Transfer.bodyFaults(map("corrupt", map("at", 6, "times", 2)),
        (ms) -> { });
    String flipped = "abcdef" + (char) ('g' ^ 0xff) + "hij";
    assertEquals(flipped, drained(faulted(faults, ctx, bodied(200, 5)))[0]);
    assertEquals(flipped, drained(faulted(faults, ctx, bodied(200, 5)))[0]);
    assertEquals("abcdefghij", drained(faulted(faults, ctx, bodied(200, 5)))[0]);
  }

  @Test
  public void aStallWaitsThroughTheInjectedSleep() {
    Context ctx = ctx(client(null), true, null);
    List<Integer> slept = new ArrayList<>();
    Transfer.Faults faults = Transfer.bodyFaults(map("stall", map("after", 3, "ms", 250)),
        slept::add);
    Object[] got = drained(faulted(faults, ctx, bodied(200, 5)));
    assertEquals("abcdefghij", got[0]);
    assertNull(got[1]);
    assertEquals(List.of(250), slept);
  }

  @Test
  public void aBodyFaultLeavesAnErrorAnswerAndABodilessOneAlone() {
    Context ctx = ctx(client(null), true, null);
    Transfer.Faults faults = Transfer.bodyFaults(map("cut", map("after", 1, "times", -1)),
        (ms) -> { });
    Object[] missing = drained(faulted(faults, ctx, bodied(404, 5)));
    assertEquals("abcdefghij", missing[0]);
    assertNull(missing[1]);
    Map<String, Object> bare = map("status", 200, "statusText", "OK", "headers", map());
    assertEquals(bare, faulted(faults, ctx, bare));
    Map<String, Object> plain = bodied(200, 5);
    Object untouched = faults.apply(ctx, plain, map("method", "GET", "headers", map()));
    assertEquals(plain, untouched, "a body fault reached a request that is not a transfer");
    Object[] cut = drained(faulted(faults, ctx, bodied(200, 5)));
    assertEquals("a", cut[0]);
    assertEquals("netsim_cut", cut[1]);
  }
}

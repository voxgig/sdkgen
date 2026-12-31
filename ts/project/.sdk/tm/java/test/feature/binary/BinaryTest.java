package JAVAPACKAGE.sdktest;

// Every binary slot this SDK has, moved through the binary feature against a
// local listener that honours ranges and validators, serves digests and a
// file name, and misbehaves when a case asks it to. The slots come from the
// client's own config, so no case names an entity.

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertSame;
import static org.junit.jupiter.api.Assertions.assertTimeoutPreemptively;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.junit.jupiter.api.Assertions.fail;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.net.InetSocketAddress;
import java.net.URI;
import java.net.URLEncoder;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFilePermissions;
import java.security.MessageDigest;
import java.time.Duration;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Base64;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.TreeMap;
import java.util.concurrent.Callable;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.Executors;
import java.util.concurrent.FutureTask;
import java.util.concurrent.TimeUnit;
import java.util.function.BiFunction;
import java.util.function.Consumer;
import java.util.function.Function;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import java.util.stream.Stream;
import java.util.zip.GZIPOutputStream;

import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpServer;

import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.Assumptions;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.DynamicTest;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.TestFactory;

import JAVAPACKAGE.core.Entity;
import JAVAPACKAGE.core.ProjectNameSDK;
import JAVAPACKAGE.core.SdkEntity;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.feature.BinaryFeature;
import JAVAPACKAGE.utility.Transfer;

@SuppressWarnings({"unchecked"})
public class BinaryTest {

  private static final String ETAG = "\"v1\"";
  private static final int SIZE = 70000;

  private record Arrived(String method, String url, Map<String, String> headers, byte[] body) {}

  record Slot(String entity, Method accessor, String slot, String op,
      Map<String, Object> point) {}

  @FunctionalInterface
  interface Run {
    void run() throws Exception;
  }

  record Case(String name, Run run) {}

  private static HttpServer server;
  private static String base = "";
  private static volatile String fault = null;
  private static volatile String fileName = "take.bin";
  private static volatile CountDownLatch stalled = new CountDownLatch(1);
  private static final Map<String, byte[]> FILES = new LinkedHashMap<>();
  private static final List<Arrived> ARRIVALS = new ArrayList<>();
  // Requests whose headers arrived, counted before their bodies are read.
  private static final java.util.concurrent.atomic.AtomicInteger STARTED =
      new java.util.concurrent.atomic.AtomicInteger();
  private static int ran = 0;
  private static int failed = 0;

  private static final ProjectNameSDK PROBE = client(Map.of(), Map.of());

  static Map<String, Object> config() {
    return PROBE.getRootCtx().config;
  }

  // The plugins this SDK was generated with, as the active feature holds them.
  private static final List<String> PLUGINS =
      ((BinaryFeature) PROBE.binaryFeature()).plugins();

  static boolean has(String plugin) {
    return PLUGINS.contains(plugin);
  }

  // The listener finds a file by its route, to which a project may add a prefix.
  static ProjectNameSDK client(Map<String, Object> opts, Map<String, Object> sdkopts) {
    Map<String, Object> binary = new LinkedHashMap<>(opts);
    binary.put("active", true);
    Map<String, Object> options = new LinkedHashMap<>();
    options.put("auth", new LinkedHashMap<>(Map.of("active", false)));
    options.put("path", new LinkedHashMap<>(Map.of("prefix", "", "suffix", "")));
    options.putAll(sdkopts);
    options.put("base", "".equals(base) ? "http://127.0.0.1:1" : base);
    options.put("feature", new LinkedHashMap<>(Map.of("binary", binary)));
    return new ProjectNameSDK(RunnerSupport.atPath(options));
  }

  private static ProjectNameSDK client() {
    return client(Map.of(), Map.of());
  }

  static Map<String, Method> accessors() {
    Map<String, Method> out = new TreeMap<>();
    Map<String, Object> entities = (Map<String, Object>) config().get("entity");
    for (Method m : ProjectNameSDK.class.getMethods()) {
      if (1 != m.getParameterCount() || !Map.class.isAssignableFrom(m.getParameterTypes()[0])
          || !Entity.class.isAssignableFrom(m.getReturnType())) {
        continue;
      }
      try {
        Entity ent = (Entity) m.invoke(PROBE, new Object[] {null});
        if (ent != null && entities.containsKey(ent.getName())) {
          out.put(ent.getName(), m);
        }
      }
      catch (ReflectiveOperationException | RuntimeException e) {
        continue;
      }
    }
    return out;
  }

  // The match and data a call on the point needs: its path parameters and the
  // fields its selector requires.
  static Map<String, Object> params(Map<String, Object> point) {
    Map<String, Object> out = new LinkedHashMap<>();
    Object parts = point.get("parts");
    for (Object part : parts instanceof List ? (List<Object>) parts : List.of()) {
      Matcher m = Pattern.compile("\\{([^{}/]+)\\}").matcher(String.valueOf(part));
      while (m.find()) {
        out.put(m.group(1), "p1");
      }
    }
    Object exist = mapOf(point, "select").get("exist");
    for (Object key : exist instanceof List ? (List<Object>) exist : List.of()) {
      out.putIfAbsent(String.valueOf(key), "p1");
    }
    return out;
  }

  private static String urlOf(Map<String, Object> point) {
    StringBuilder out = new StringBuilder();
    Object parts = point.get("parts");
    for (Object part : parts instanceof List ? (List<Object>) parts : List.of()) {
      out.append('/').append(String.valueOf(part).replaceAll("\\{[^{}/]+\\}", "p1"));
    }
    return out.toString().split("[?#]", 2)[0];
  }

  static Map<String, Object> mapOf(Object node, String key) {
    Object val = node instanceof Map ? ((Map<String, Object>) node).get(key) : null;
    return val instanceof Map ? (Map<String, Object>) val : Map.of();
  }

  static List<Map<String, Object>> points(String entity, String opname) {
    return points(mapOf(mapOf(config(), "entity").get(entity), "op"), opname);
  }

  private static List<Map<String, Object>> points(Map<String, Object> ops, String opname) {
    Object points = mapOf(ops, opname).get("points");
    List<Map<String, Object>> out = new ArrayList<>();
    for (Object p : points instanceof List ? (List<Object>) points : List.of()) {
      out.add((Map<String, Object>) p);
    }
    return out;
  }

  static boolean rawBinary(Map<String, Object> part) {
    return "raw".equals(part.get("kind")) && Boolean.TRUE.equals(part.get("binary"));
  }

  static String slotName(Map<String, Object> point) {
    Object action = mapOf(point, "select").get("$action");
    return action == null ? "" : String.valueOf(action);
  }

  // The slots as the generator defines them: a raw binary load reads one, a
  // raw binary update, patch or create writes one, and an unnamed write is a
  // slot only beside an unnamed read. Beside them, multipart bodies with a file.
  static Map<String, List<Slot>> slots() {
    Map<String, List<Slot>> out = new LinkedHashMap<>();
    out.put("read", new ArrayList<>());
    out.put("write", new ArrayList<>());
    out.put("multipart", new ArrayList<>());
    Map<String, Object> entities = (Map<String, Object>) config().get("entity");
    for (Map.Entry<String, Method> ae : accessors().entrySet()) {
      Map<String, Object> ops = mapOf(entities.get(ae.getKey()), "op");
      List<String> read = new ArrayList<>();
      for (Map<String, Object> point : points(ops, "load")) {
        if (rawBinary(mapOf(point, "response"))) {
          read.add(slotName(point));
          out.get("read").add(new Slot(ae.getKey(), ae.getValue(), slotName(point), "load",
              point));
        }
      }
      List<String> written = new ArrayList<>();
      for (String opname : List.of("update", "patch", "create")) {
        for (Map<String, Object> point : points(ops, opname)) {
          String slot = slotName(point);
          if (rawBinary(mapOf(point, "body")) && !written.contains(slot)
              && (!"".equals(slot) || read.contains(""))) {
            written.add(slot);
            out.get("write").add(new Slot(ae.getKey(), ae.getValue(), slot, opname, point));
          }
        }
      }
      for (String opname : List.of("create", "patch", "update")) {
        for (Map<String, Object> point : points(ops, opname)) {
          Map<String, Object> rb = mapOf(point, "body");
          Object fields = rb.get("fields");
          if ("multipart".equals(rb.get("kind")) && fields instanceof List
              && ((List<Object>) fields).stream()
                  .anyMatch((f) -> Boolean.TRUE.equals(mapOf(Map.of("f", f), "f").get("binary")))) {
            out.get("multipart").add(new Slot(ae.getKey(), ae.getValue(), slotName(point), opname,
                point));
          }
        }
      }
    }
    out.values().forEach((found) -> found.removeIf((slot) -> !BinaryArguments.reached(slot)));
    return out;
  }

  // A handle, by reflection: an SDK whose model has no slot ships no handle.
  static final class H {
    final SdkEntity ent;
    final Object handle;

    H(ProjectNameSDK sdk, Slot slot) throws Exception {
      this(sdk, slot, BinaryArguments.held(slot));
      this.ent.data(BinaryArguments.held(slot));
    }

    H(ProjectNameSDK sdk, Slot slot, Map<String, Object> match) throws Exception {
      this.ent = (SdkEntity) slot.accessor().invoke(sdk, new Object[] {null});
      this.ent.match(match);
      this.handle = "".equals(slot.slot())
          ? call(this.ent, "binary", new Class<?>[] {})
          : call(this.ent, "binary", new Class<?>[] {String.class}, slot.slot());
    }

    byte[] bytes(Map<String, Object> opts, Map<String, Object> ctrl) throws Exception {
      return (byte[]) call(this.handle, "bytes", new Class<?>[] {Map.class, Map.class}, opts, ctrl);
    }

    InputStream stream(Map<String, Object> opts, Map<String, Object> ctrl) throws Exception {
      return (InputStream) call(this.handle, "stream", new Class<?>[] {Map.class, Map.class},
          opts, ctrl);
    }

    Object pipe(Object sink) throws Exception {
      return call(this.handle, "pipe", new Class<?>[] {Object.class, Map.class, Map.class},
          sink, null, null);
    }

    Object save(Object path, Map<String, Object> opts, Map<String, Object> ctrl)
        throws Exception {
      return call(this.handle, "save", new Class<?>[] {Object.class, Map.class, Map.class},
          path, opts, ctrl);
    }

    Object saveInto(Object dir, Map<String, Object> opts) throws Exception {
      return call(this.handle, "saveInto", new Class<?>[] {Object.class, Map.class, Map.class},
          dir, opts, null);
    }

    Object put(Object source, Map<String, Object> opts, Map<String, Object> ctrl)
        throws Exception {
      return call(this.handle, "put", new Class<?>[] {Object.class, Map.class, Map.class},
          source, opts, ctrl);
    }

    Map<String, Object> info() throws Exception {
      return (Map<String, Object>) call(this.handle, "info", new Class<?>[] {});
    }

    Map<String, Object> token() throws Exception {
      return (Map<String, Object>) call(this.handle, "token", new Class<?>[] {});
    }
  }

  static Object call(Object target, String method, Class<?>[] types, Object... args)
      throws Exception {
    try {
      return target.getClass().getMethod(method, types).invoke(target, args);
    }
    catch (InvocationTargetException e) {
      throw e.getCause() instanceof Exception ? (Exception) e.getCause() : e;
    }
  }

  static SdkError refused(Run run) throws Exception {
    try {
      run.run();
    }
    catch (SdkError err) {
      return err;
    }
    fail("expected a refusal");
    return null;
  }

  static long num(Object val) {
    return ((Number) val).longValue();
  }

  static String sha(String alg, byte[] body) throws Exception {
    return alg + "=:" + Base64.getEncoder().encodeToString(
        MessageDigest.getInstance(alg.toUpperCase(Locale.ROOT)).digest(body)) + ":";
  }

  private static byte[] file(String url) {
    synchronized (FILES) {
      return FILES.computeIfAbsent(url, (u) -> {
        byte[] buf = new byte[SIZE];
        for (int i = 0; i < SIZE; i++) {
          buf[i] = (byte) ((i * 7 + u.length()) & 255);
        }
        return buf;
      });
    }
  }

  private static List<Arrived> arrivals() {
    synchronized (ARRIVALS) {
      return new ArrayList<>(ARRIVALS);
    }
  }

  // Every temporary directory a case makes, removed when the suite ends.
  private static final List<Path> TMPDIRS = java.util.Collections.synchronizedList(new ArrayList<>());

  static Path tmpdir() throws Exception {
    Path dir = Files.createTempDirectory("binary-test-");
    TMPDIRS.add(dir);
    return dir;
  }

  static void removeTmpdirs() {
    synchronized (TMPDIRS) {
      for (Path dir : TMPDIRS) {
        try (Stream<Path> walk = Files.walk(dir)) {
          for (Path p : walk.sorted(Comparator.reverseOrder()).toList()) {
            Files.deleteIfExists(p);
          }
        }
        catch (Exception err) {
          // Left for the system's own cleanup.
        }
      }
      TMPDIRS.clear();
    }
  }

  static List<String> listing(Path dir) throws Exception {
    try (Stream<Path> files = Files.list(dir)) {
      return files.map((f) -> f.getFileName().toString()).sorted().toList();
    }
  }

  static Map<String, Object> ctrl(Object... pairs) {
    Map<String, Object> out = new LinkedHashMap<>();
    for (int i = 0; i < pairs.length; i += 2) {
      out.put((String) pairs[i], pairs[i + 1]);
    }
    return out;
  }

  // A transport that answers with the listener's headers and fewer bytes than
  // they declare, as a reader: the response `stream` of the transport contract.
  private static Map<String, Object> shortFetch() {
    BiFunction<String, Map<String, Object>, Object> fetch = (url, def) -> {
      try {
        HttpResponse<byte[]> res = HttpClient.newHttpClient().send(
            HttpRequest.newBuilder(URI.create(url)).GET().build(),
            HttpResponse.BodyHandlers.ofByteArray());
        Map<String, Object> headers = new LinkedHashMap<>();
        res.headers().map().forEach((k, v) -> headers.put(k.toLowerCase(Locale.ROOT), v.get(0)));
        byte[] all = res.body();
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("status", res.statusCode());
        out.put("statusText", "OK");
        out.put("headers", headers);
        out.put("stream", new ByteArrayInputStream(Arrays.copyOf(all, all.length - 1)));
        return out;
      }
      catch (Exception err) {
        throw new RuntimeException(err);
      }
    };
    return ctrl("system", ctrl("fetch", fetch));
  }

  // A transport that keeps each fetch definition it is handed, then sends it.
  private static Map<String, Object> recording(List<Map<String, Object>> defs) {
    BiFunction<String, Map<String, Object>, Object> fetch = (url, def) -> {
      defs.add(def);
      try {
        Object body = def.get("body");
        byte[] bytes = body instanceof byte[] ? (byte[]) body
            : body instanceof InputStream ? ((InputStream) body).readAllBytes()
            : body == null ? new byte[0] : String.valueOf(body).getBytes(StandardCharsets.UTF_8);
        HttpRequest.Builder req = HttpRequest.newBuilder(URI.create(url)).method(
            String.valueOf(def.getOrDefault("method", "GET")),
            HttpRequest.BodyPublishers.ofByteArray(bytes));
        Map<String, Object> sent = mapOf(def, "headers");
        for (Map.Entry<String, Object> e : sent.entrySet()) {
          if (e.getValue() instanceof String && !List.of("content-length", "host", "connection")
              .contains(e.getKey().toLowerCase(Locale.ROOT))) {
            req.setHeader(e.getKey(), (String) e.getValue());
          }
        }
        HttpResponse<byte[]> res = HttpClient.newHttpClient().send(req.build(),
            HttpResponse.BodyHandlers.ofByteArray());
        Map<String, Object> headers = new LinkedHashMap<>();
        res.headers().map().forEach((k, v) -> headers.put(k.toLowerCase(Locale.ROOT), v.get(0)));
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("status", res.statusCode());
        out.put("statusText", "OK");
        out.put("headers", headers);
        out.put("body", new String(res.body(), StandardCharsets.UTF_8));
        return out;
      }
      catch (IOException | InterruptedException err) {
        throw new RuntimeException(err);
      }
    };
    return ctrl("system", ctrl("fetch", fetch));
  }

  private static List<Case> readCases(Slot slot) {
    String label = slot.entity() + "." + slot.op() + ("".equals(slot.slot()) ? "" : ":" + slot.slot());
    String url = urlOf(slot.point());
    List<Case> out = new ArrayList<>();
    BiFunction<String, Run, Case> add = (name, run) -> new Case(label + ": " + name, run);

    out.add(add.apply("bytes() reads the whole file, verified", () -> {
      H h = new H(client(), slot);
      assertArrayEquals(file(url), h.bytes(null, null));
      Map<String, Object> info = h.info();
      assertEquals(SIZE, num(info.get("size")));
      assertEquals(ETAG, info.get("etag"));
      assertEquals("take.bin", info.get("name"));
      assertEquals(has("digest"), mapOf(info, "digest").get("verified"));
      assertEquals("identity", arrivals().get(0).headers().get("accept-encoding"));
    }));

    out.add(add.apply("bytes() reads a range { start, length }", () -> {
      H h = new H(client(), slot);
      byte[] got = h.bytes(ctrl("range", ctrl("start", 10, "length", 5)), null);
      assertArrayEquals(Arrays.copyOfRange(file(url), 10, 15), got);
      assertEquals("bytes=10-14", arrivals().get(0).headers().get("range"));
      Map<String, Object> range = mapOf(h.info(), "range");
      assertEquals(List.of(10L, 14L, (long) SIZE),
          List.of(num(range.get("start")), num(range.get("end")), num(range.get("total"))));
    }));

    out.add(add.apply("bytes() reads a range { last }", () -> {
      H h = new H(client(), slot);
      byte[] got = h.bytes(ctrl("range", ctrl("last", 4)), null);
      assertArrayEquals(Arrays.copyOfRange(file(url), SIZE - 4, SIZE), got);
    }));

    out.add(add.apply("a range the server ignores is refused, unless taken whole", () -> {
      fault = "norange";
      H h = new H(client(), slot);
      assertEquals("binary_range_ignored",
          refused(() -> h.bytes(ctrl("range", ctrl("start", 0, "length", 4)), null)).code);
      assertEquals(SIZE, h.bytes(ctrl("range", ctrl("start", 0, "length", 4),
          "acceptWhole", true), null).length);
    }));

    out.add(add.apply("a 206 for another range is refused", () -> {
      fault = "badrange";
      H h = new H(client(), slot);
      assertEquals("binary_truncated",
          refused(() -> h.bytes(ctrl("range", ctrl("start", 0, "length", 4)), null)).code);
    }));

    out.add(add.apply("an invalid range is refused before any request", () -> {
      H h = new H(client(), slot);
      assertEquals("binary_range_invalid",
          refused(() -> h.bytes(ctrl("range", ctrl("start", -1, "length", 4)), null)).code);
      assertEquals(0, arrivals().size());
    }));

    out.add(add.apply("an undeclared media type is refused", () -> {
      fault = "wrongtype";
      H h = new H(client(), slot);
      assertEquals("binary_type_unexpected", refused(() -> h.bytes(null, null)).code);
    }));

    out.add(add.apply("a compressed answer is refused", () -> {
      fault = "gzip";
      H h = new H(client(), slot);
      assertEquals("binary_type_unexpected", refused(() -> h.bytes(null, null)).code);
    }));

    out.add(add.apply("fewer bytes than declared is a failed transfer", () -> {
      H h = new H(client(Map.of(), shortFetch()), slot);
      assertEquals("binary_truncated", refused(() -> h.bytes(null, null)).code);
    }));

    out.add(add.apply("past limit.buffer is refused in memory", () -> {
      H h = new H(client(Map.of(), ctrl("limit", ctrl("buffer", 100))), slot);
      assertEquals("binary_too_large", refused(() -> h.bytes(null, null)).code);
    }));

    out.add(add.apply("past limit.buffer with no declared length is refused as it arrives", () -> {
      fault = "chunked";
      H h = new H(client(Map.of(), ctrl("limit", ctrl("buffer", 100))), slot);
      assertEquals("binary_too_large", refused(() -> h.bytes(null, null)).code);
    }));

    out.add(add.apply("a digest that does not match fails closed", () -> {
      fault = "corrupt";
      H h = new H(client(), slot);
      if (has("digest")) {
        assertEquals("binary_digest_mismatch", refused(() -> h.bytes(null, null)).code);
      }
      else {
        h.bytes(null, null);
        assertEquals(false, mapOf(h.info(), "digest").get("verified"));
      }
    }));

    out.add(add.apply("a SHA-512 Content-Digest is verified", () -> {
      fault = "sha512";
      H h = new H(client(), slot);
      h.bytes(null, null);
      assertEquals(Map.of("algorithm", "sha-512", "verified", has("digest")),
          mapOf(h.info(), "digest"));
    }));

    out.add(add.apply("digest.required refuses a file with no digest", () -> {
      fault = "nodigest";
      H h = new H(client(ctrl("digest", ctrl("required", true)), Map.of()), slot);
      assertEquals("binary_digest_required", refused(() -> h.bytes(null, null)).code);
    }));

    out.add(add.apply("read: false refuses before any request", () -> {
      H h = new H(client(ctrl("read", false), Map.of()), slot);
      assertEquals("binary_denied", refused(() -> h.bytes(null, null)).code);
      if (has("fs")) {
        Path dir = tmpdir();
        Files.writeString(dir.resolve("kept.bin"), "mine");
        assertEquals("binary_denied",
            refused(() -> h.save(dir.resolve("kept.bin"), null, null)).code);
      }
      assertEquals(0, arrivals().size());
    }));

    out.add(add.apply("progress reports the count, and once at the end", () -> {
      List<Map<String, Object>> seen = new ArrayList<>();
      H h = new H(client(), slot);
      h.bytes(null, ctrl("progress", (Consumer<Map<String, Object>>) seen::add));
      assertFalse(seen.isEmpty());
      Map<String, Object> p = seen.get(seen.size() - 1);
      assertEquals(slot.slot(), p.get("slot"));
      assertEquals("read", p.get("direction"));
      assertEquals(SIZE, num(p.get("count")));
      assertEquals(SIZE, num(p.get("total")));
      assertEquals(1, num(p.get("attempt")));
      assertEquals(false, p.get("restarted"));
    }));

    out.add(add.apply("a progress callback that throws changes nothing", () -> {
      H h = new H(client(), slot);
      assertArrayEquals(file(url), h.bytes(null, ctrl("progress",
          (Consumer<Map<String, Object>>) (p) -> {
            throw new IllegalStateException("the caller's progress broke");
          })));
      assertEquals(1, arrivals().size());
    }));

    if (has("stream")) {
      out.add(add.apply("stream() yields the file a chunk at a time", () -> {
        H h = new H(client(), slot);
        InputStream reader = h.stream(null, null);
        assertArrayEquals(file(url), reader.readAllBytes());
        Map<String, Object> info =
            (Map<String, Object>) call(reader, "info", new Class<?>[] {});
        assertEquals(SIZE, num(info.get("size")));
      }));

      out.add(add.apply("stream() fails on its last read when bytes are missing", () -> {
        H h = new H(client(Map.of(), shortFetch()), slot);
        InputStream reader = h.stream(null, null);
        assertEquals("binary_truncated", refused(reader::readAllBytes).code);
      }));

      out.add(add.apply("pipe() writes into a callback and an OutputStream", () -> {
        H h = new H(client(), slot);
        ByteArrayOutputStream got = new ByteArrayOutputStream();
        assertSame(h.ent, h.pipe((Consumer<byte[]>) got::writeBytes));
        assertArrayEquals(file(url), got.toByteArray());
        ByteArrayOutputStream written = new ByteArrayOutputStream();
        h.pipe(written);
        assertArrayEquals(file(url), written.toByteArray());
      }));
    }
    else {
      out.add(add.apply("stream() and pipe() name the stream plugin", () -> {
        H h = new H(client(), slot);
        for (SdkError err : List.of(refused(() -> h.stream(null, null)),
            refused(() -> h.pipe((Consumer<byte[]>) (c) -> { })))) {
          assertEquals("binary_feature_inactive", err.code);
          assertTrue(err.getMessage().contains("stream plugin"), err.getMessage());
        }
      }));
    }

    boolean posix = !System.getProperty("os.name").toLowerCase(Locale.ROOT).contains("win");

    if (has("fs")) {
      for (String[] unit : new String[][] {{"ASCII", "a"}, {"multi-byte", "\u20ac"}}) {
        out.add(add.apply("save() to a 255-byte " + unit[0] + " name completes and leaves no "
            + "partial", () -> {
              Path dir = tmpdir();
              String name = unit[1].repeat(255 / unit[1].getBytes(StandardCharsets.UTF_8).length);
              try {
                Files.delete(Files.createFile(dir.resolve(name)));
              }
              catch (IOException | java.nio.file.InvalidPathException err) {
                Assumptions.abort("this file system cannot hold a 255-byte name");
              }
              H h = new H(client(), slot);
              h.save(dir.resolve(name).toString(), null, null);
              assertArrayEquals(file(url), Files.readAllBytes(dir.resolve(name)));
              assertEquals(List.of(name), listing(dir));
            }));
      }

      out.add(add.apply("save() writes the file whole, owner-only, and never over one", () -> {
        Path dir = tmpdir();
        Path out1 = dir.resolve("out.bin");
        H h = new H(client(), slot);
        assertSame(h.ent, h.save(out1, null, null));
        assertArrayEquals(file(url), Files.readAllBytes(out1));
        if (posix) {
          assertEquals("rw-------",
              PosixFilePermissions.toString(Files.getPosixFilePermissions(out1)));
        }
        Files.writeString(out1, "mine");
        synchronized (ARRIVALS) {
          ARRIVALS.clear();
        }
        assertEquals("binary_exists", refused(() -> h.save(out1.toString(), null, null)).code);
        assertEquals("mine", Files.readString(out1));
        assertEquals(0, arrivals().size(), "an existing file is refused before any request");
        h.save(out1, ctrl("overwrite", true), null);
        assertArrayEquals(file(url), Files.readAllBytes(out1));
        assertEquals(List.of("out.bin"), listing(dir));
      }));

      out.add(add.apply("save() never writes through a link", () -> {
        Path dir = tmpdir();
        Path aim = dir.resolve("aim.txt");
        Files.writeString(aim, "kept");
        Path link = dir.resolve("link.bin");
        try {
          Files.createSymbolicLink(link, aim);
        }
        catch (Exception e) {
          return;
        }
        H h = new H(client(), slot);
        assertEquals("binary_path_refused",
            refused(() -> h.save(link, ctrl("overwrite", true), null)).code);
        assertEquals("kept", Files.readString(aim));
        assertEquals(0, arrivals().size(), "a link is refused before any request");
      }));

      out.add(add.apply("a failed save leaves no partial file", () -> {
        Path dir = tmpdir();
        H h = new H(client(Map.of(), shortFetch()), slot);
        assertEquals("binary_truncated",
            refused(() -> h.save(dir.resolve("x.bin"), null, null)).code);
        assertEquals(List.of(), listing(dir));
      }));

      out.add(add.apply("an undeclared length past size.max fails, and leaves no partial file",
          () -> {
            fault = "chunked";
            Path dir = tmpdir();
            H h = new H(client(ctrl("size", ctrl("max", 100)), Map.of()), slot);
            assertEquals("binary_too_large",
                refused(() -> h.save(dir.resolve("x.bin"), null, null)).code);
            assertEquals(List.of(), listing(dir));
          }));

      out.add(add.apply("a cancelled save leaves no partial file", () -> {
        fault = "stall";
        Path dir = tmpdir();
        CompletableFuture<Object> cancelled = new CompletableFuture<>();
        H h = new H(client(), slot);
        SdkError err = refused(() -> h.save(dir.resolve("x.bin"), null, ctrl(
            "signal", cancelled,
            "progress", (Consumer<Map<String, Object>>) (p) -> cancelled.cancel(true))));
        assertEquals("request_aborted", err.code);
        assertEquals(List.of(), listing(dir));
      }));

      String[][] names = {
          {"../../etc/passwd", "passwd"}, {"/abs/x.wav", "x.wav"}, {"C:\\dir\\y.wav", "y.wav"},
          {"CON.wav", "_CON.wav"}, {"a\u0001b\r\n.wav", "ab.wav"}, {"..", null},
      };
      for (String[] pair : names) {
        out.add(add.apply("saveInto() makes the name " + pair[0].replaceAll("[\\r\\n\\x01]", "?")
            + " safe", () -> {
              fault = null;
              fileName = pair[0];
              Path dir = tmpdir();
              H h = new H(client(), slot);
              if (pair[1] == null) {
                assertEquals("binary_path_refused", refused(() -> h.saveInto(dir, null)).code);
                h.saveInto(dir.toString(), ctrl("name", "mine.bin"));
                assertEquals(List.of("mine.bin"), listing(dir));
              }
              else {
                h.saveInto(dir, null);
                assertEquals(List.of(pair[1]), listing(dir));
                assertArrayEquals(file(url), Files.readAllBytes(dir.resolve(pair[1])));
              }
            }));
      }
    }
    else {
      out.add(add.apply("save() and saveInto() name the fs plugin", () -> {
        H h = new H(client(), slot);
        for (SdkError err : List.of(refused(() -> h.save("x", null, null)),
            refused(() -> h.saveInto(".", null)))) {
          assertEquals("binary_feature_inactive", err.code);
          assertTrue(err.getMessage().contains("fs plugin"), err.getMessage());
        }
      }));
    }

    return out;
  }

  private static List<Case> writeCases(Slot slot) {
    String label = slot.entity() + "." + slot.op() + ("".equals(slot.slot()) ? "" : ":" + slot.slot());
    List<Case> out = new ArrayList<>();
    BiFunction<String, Run, Case> add = (name, run) -> new Case(label + ": " + name, run);
    byte[] content = ("RIFF\u0000\u00ff" + label + "\r\n--").getBytes(StandardCharsets.ISO_8859_1);

    out.add(add.apply("put() sends bytes and resolves to the entity", () -> {
      ProjectNameSDK sdk = client();
      H h = new H(sdk, slot);
      assertSame(h.ent, h.put(sdk.binary.bytes(content), null, null));
      assertArrayEquals(content, arrivals().get(0).body());
      assertEquals("\"v2\"", h.info().get("etag"));
    }));

    out.add(add.apply("a progress callback that throws changes nothing, uploading", () -> {
      ProjectNameSDK sdk = client();
      H h = new H(sdk, slot);
      assertSame(h.ent, h.put(sdk.binary.bytes(content), null, ctrl("progress",
          (Consumer<Map<String, Object>>) (p) -> {
            throw new IllegalStateException("the caller's progress broke");
          })));
      assertEquals(1, arrivals().size());
      assertArrayEquals(content, arrivals().get(0).body());
    }));

    out.add(add.apply("a string is content, never a path", () -> {
      H h = new H(client(), slot);
      h.put("/etc/passwd", null, null);
      assertEquals("/etc/passwd", new String(arrivals().get(0).body(), StandardCharsets.UTF_8));
    }));

    out.add(add.apply("put() is conditional", () -> {
      ProjectNameSDK sdk = client();
      H h = new H(sdk, slot);
      assertEquals(412, refused(() -> h.put(sdk.binary.bytes(content),
          ctrl("ifMatch", "\"other\""), null)).status);
      h.put(sdk.binary.bytes(content), ctrl("ifMatch", ETAG), null);
      assertEquals(ETAG, arrivals().get(1).headers().get("if-match"));
      assertEquals(412, refused(() -> h.put(sdk.binary.bytes(content),
          ctrl("ifNoneMatch", "*"), null)).status);
    }));

    out.add(add.apply("write: false refuses before any request, by handle and by operation",
        () -> {
          ProjectNameSDK sdk = client(ctrl("write", false), Map.of());
          H h = new H(sdk, slot);
          assertEquals("binary_denied",
              refused(() -> h.put(sdk.binary.bytes(content), null, null)).code);
          Map<String, Object> data = new LinkedHashMap<>(params(slot.point()));
          if (!"".equals(slot.slot())) {
            data.put("$action", slot.slot());
          }
          data.put("$body", sdk.binary.bytes(content));
          assertEquals("binary_denied", refused(() -> call(h.ent, slot.op(),
              new Class<?>[] {Map.class, Map.class}, data, null)).code);
          assertEquals(0, arrivals().size());
        }));

    if (has("digest")) {
      out.add(add.apply("put() sends a digest of the content", () -> {
        ProjectNameSDK sdk = client();
        H h = new H(sdk, slot);
        h.put(sdk.binary.bytes(content), ctrl("digest", "sha-256"), null);
        assertEquals(sha("sha-256", content), arrivals().get(0).headers().get("repr-digest"));
      }));
    }

    if (has("fs")) {
      out.add(add.apply("a file upload is marked a transfer, with a reopen for another attempt",
          () -> {
            Path up = tmpdir().resolve("again.bin");
            Files.write(up, content);
            List<Map<String, Object>> defs = new ArrayList<>();
            ProjectNameSDK sdk = client(Map.of(), recording(defs));
            H h = new H(sdk, slot);
            h.put(sdk.binary.path(up), null, null);
            assertEquals("write", mapOf(defs.get(0), "transfer").get("direction"));
            Object reopen = defs.get(0).get("reopen");
            assertTrue(reopen instanceof java.util.function.Supplier, String.valueOf(reopen));
            try (InputStream again = (InputStream)
                ((java.util.function.Supplier<Object>) reopen).get()) {
              assertArrayEquals(content, again.readAllBytes());
            }
          }));

      out.add(add.apply("put() streams a file named in code", () -> {
        Path up = tmpdir().resolve("up.bin");
        Files.write(up, content);
        ProjectNameSDK sdk = client();
        H h = new H(sdk, slot);
        List<Map<String, Object>> seen = new ArrayList<>();
        h.put(sdk.binary.path(up), null,
            ctrl("progress", (Consumer<Map<String, Object>>) seen::add));
        assertArrayEquals(content, arrivals().get(0).body());
        assertEquals(String.valueOf(content.length),
            arrivals().get(0).headers().get("content-length"));
        assertEquals(content.length, num(seen.get(seen.size() - 1).get("count")));
      }));

      out.add(add.apply("a failed upload of a file carries neither its bytes nor its path", () -> {
        Path up = tmpdir().resolve("secret-name.bin");
        Files.write(up, content);
        ProjectNameSDK sdk = client();
        H h = new H(sdk, slot);
        SdkError err = refused(() -> h.put(sdk.binary.path(up.toString()),
            ctrl("ifMatch", "\"other\""), null));
        java.io.StringWriter trace = new java.io.StringWriter();
        err.printStackTrace(new java.io.PrintWriter(trace));
        String text = err.toString() + err.getMessage()
            + JAVAPACKAGE.utility.struct.Struct.jsonify(err.toMap()) + trace;
        assertFalse(text.contains(label), text);
        assertFalse(text.contains("secret-name"), text);
      }));
    }
    else {
      out.add(add.apply("binary.path() names the fs plugin", () -> {
        SdkError err = refused(() -> client().binary.path("x"));
        assertEquals("binary_feature_inactive", err.code);
        assertTrue(err.getMessage().contains("fs plugin"), err.getMessage());
      }));
    }

    if (has("stream")) {
      out.add(add.apply("put() streams a source once, and refuses it spent", () -> {
        ProjectNameSDK sdk = client();
        H h = new H(sdk, slot);
        Object src = sdk.binary.stream(List.of(Arrays.copyOfRange(content, 0, 3),
            Arrays.copyOfRange(content, 3, content.length)));
        h.put(src, null, null);
        assertArrayEquals(content, arrivals().get(0).body());
        assertEquals("binary_source_spent", refused(() -> h.put(src, null, null)).code);
        assertEquals(1, STARTED.get(), "a spent source is refused before any request");
      }));

      out.add(add.apply("a streamed upload is marked a transfer, with no reopen", () -> {
        List<Map<String, Object>> defs = new ArrayList<>();
        ProjectNameSDK sdk = client(Map.of(), recording(defs));
        H h = new H(sdk, slot);
        h.put(sdk.binary.stream(new ByteArrayInputStream(content)), null, null);
        assertEquals("write", mapOf(defs.get(0), "transfer").get("direction"));
        assertEquals(slot.slot(), mapOf(defs.get(0), "transfer").get("slot"));
        assertFalse(defs.get(0).containsKey("reopen"), "a stream was given a reopen");
      }));

      out.add(add.apply("a stream source past limit.buffer still moves, unbuffered", () -> {
        ProjectNameSDK sdk = client(Map.of(), ctrl("limit", ctrl("buffer", 1024)));
        H h = new H(sdk, slot);
        List<byte[]> chunks = new ArrayList<>();
        for (int i = 0; i < 64; i++) {
          byte[] chunk = new byte[512];
          Arrays.fill(chunk, (byte) i);
          chunks.add(chunk);
        }
        h.put(sdk.binary.stream(chunks), null, null);
        byte[] body = arrivals().get(0).body();
        assertEquals(64 * 512, body.length);
        assertEquals(63, body[64 * 512 - 1]);
      }));

      out.add(add.apply("a source that fails mid-send under its transfer limits reports its "
          + "own error", () -> {
            ProjectNameSDK sdk = client(ctrl("idle", 5000, "connect", 5000), Map.of());
            H h = new H(sdk, slot);
            InputStream broken = new InputStream() {
              private int sent = 0;

              public int read() throws IOException {
                byte[] one = new byte[1];
                return read(one, 0, 1) < 0 ? -1 : one[0] & 0xff;
              }

              public int read(byte[] buf, int off, int len) throws IOException {
                if (65536 <= this.sent) {
                  throw new IOException("the source broke mid-send");
                }
                int n = Math.min(len, 65536 - this.sent);
                Arrays.fill(buf, off, off + n, (byte) 0);
                this.sent += n;
                return n;
              }
            };
            SdkError err = refused(() -> h.put(sdk.binary.stream(broken), null, null));
            assertEquals("binary_source_refused", err.code, err.getMessage());
            assertFalse((err.getMessage() + JAVAPACKAGE.utility.struct.Struct.jsonify(err.toMap()))
                .contains("the source broke mid-send"), err.getMessage());
            assertFalse(err.getMessage().contains("fetch:"), "the transport's report won: "
                + err.getMessage());
          }));
    }
    else {
      out.add(add.apply("binary.stream() names the stream plugin", () -> {
        SdkError err = refused(() -> client().binary.stream(List.of()));
        assertEquals("binary_feature_inactive", err.code);
        assertTrue(err.getMessage().contains("stream plugin"), err.getMessage());
      }));
    }

    return out;
  }

  private static List<Case> multipartCases(Slot slot) {
    List<Case> out = new ArrayList<>();
    String label = slot.entity() + "." + slot.op() + ("".equals(slot.slot()) ? "" : ":" + slot.slot());
    Map<String, Object> field = ((List<Object>) mapOf(slot.point(), "body").get("fields")).stream()
        .map((f) -> (Map<String, Object>) f)
        .filter((f) -> Boolean.TRUE.equals(f.get("binary"))).findFirst().get();
    byte[] content = ("part\u0000\u00ff" + label).getBytes(StandardCharsets.ISO_8859_1);

    out.add(new Case(label + ": a multipart body carries its file part", () -> {
      ProjectNameSDK sdk = client();
      Object src;
      if (has("fs")) {
        Path part = tmpdir().resolve("part.bin");
        Files.write(part, content);
        src = sdk.binary.path(part, ctrl("type", "application/octet-stream"));
      }
      else if (has("stream")) {
        src = sdk.binary.stream(new ByteArrayInputStream(content), ctrl("name", "part.bin"));
      }
      else {
        src = sdk.binary.bytes(content, ctrl("name", "part.bin"));
      }
      Map<String, Object> data = new LinkedHashMap<>(params(slot.point()));
      if (!"".equals(slot.slot())) {
        data.put("$action", slot.slot());
      }
      data.put((String) field.get("name"), src);
      SdkEntity ent = (SdkEntity) slot.accessor().invoke(sdk, new Object[] {null});
      call(ent, slot.op(), new Class<?>[] {Map.class, Map.class}, data, null);
      String body = new String(arrivals().get(0).body(), StandardCharsets.ISO_8859_1);
      assertTrue(body.contains("filename=\"part.bin\""), body);
      assertTrue(body.contains(new String(content, StandardCharsets.ISO_8859_1)), body);
    }));
    return out;
  }

  private static List<Case> cases() {
    Map<String, List<Slot>> found = slots();
    List<Case> out = new ArrayList<>();
    found.get("read").forEach((s) -> out.addAll(readCases(s)));
    found.get("write").forEach((s) -> out.addAll(writeCases(s)));
    found.get("multipart").forEach((s) -> out.addAll(multipartCases(s)));
    return out;
  }

  private static Map<String, Object> pointOf(String url) {
    Map<String, List<Slot>> found = slots();
    for (String kind : List.of("read", "write")) {
      for (Slot s : found.get(kind)) {
        if (urlOf(s.point()).equals(url)) {
          return s.point();
        }
      }
    }
    return Map.of();
  }

  private static String disposition(String name) {
    if (name.matches("[\\x20-\\x7e]*")) {
      return "attachment; filename=\"" + name.replaceAll("([\"\\\\])", "\\\\$1") + "\"";
    }
    return "attachment; filename*=UTF-8''" + URLEncoder.encode(name, StandardCharsets.UTF_8)
        .replace("+", "%20");
  }

  private static void answer(HttpExchange ex) throws Exception {
    String url = ex.getRequestURI().getPath();
    STARTED.incrementAndGet();
    byte[] got = ex.getRequestBody().readAllBytes();
    Map<String, String> headers = new LinkedHashMap<>();
    ex.getRequestHeaders().forEach((k, v) -> headers.put(k.toLowerCase(Locale.ROOT), v.get(0)));
    synchronized (ARRIVALS) {
      ARRIVALS.add(new Arrived(ex.getRequestMethod(), url, headers, got));
    }
    var out = ex.getResponseHeaders();

    if (!"GET".equals(ex.getRequestMethod())) {
      String ifMatch = headers.get("if-match");
      boolean failedMatch = (ifMatch != null && !ETAG.equals(ifMatch))
          || "*".equals(headers.get("if-none-match"));
      byte[] body = (failedMatch ? "{\"error\":\"precondition\"}" : "{\"id\":\"p1\"}")
          .getBytes(StandardCharsets.UTF_8);
      out.set("content-type", "application/json");
      if (!failedMatch) {
        out.set("etag", "\"v2\"");
      }
      ex.sendResponseHeaders(failedMatch ? 412 : 200, body.length);
      ex.getResponseBody().write(body);
      ex.close();
      return;
    }

    byte[] body = file(url);
    Object media = mapOf(pointOf(url), "response").get("media");
    out.set("content-type", "wrongtype".equals(fault) ? "text/html"
        : media == null ? "application/octet-stream" : String.valueOf(media));
    out.set("etag", ETAG);
    out.set("accept-ranges", "bytes");
    out.set("content-disposition", disposition(fileName));
    if (!"nodigest".equals(fault) && !"sha512".equals(fault)) {
      out.set("repr-digest", sha("sha-256", "corrupt".equals(fault) ? new byte[] {'x'} : body));
    }
    if ("sha512".equals(fault)) {
      out.set("content-digest", sha("sha-512", body));
    }

    Matcher range = Pattern.compile("^bytes=(\\d*)-(\\d*)$")
        .matcher(headers.getOrDefault("range", ""));
    if (range.matches() && !"norange".equals(fault)) {
      int start = range.group(1).isEmpty() ? SIZE - Integer.parseInt(range.group(2))
          : Integer.parseInt(range.group(1));
      int end = range.group(1).isEmpty() ? SIZE - 1
          : Math.min(Integer.parseInt(range.group(2)), SIZE - 1);
      if ("badrange".equals(fault)) {
        start += 1;
        end += 1;
      }
      byte[] part = Arrays.copyOfRange(body, start, end + 1);
      out.set("content-range", "bytes " + start + "-" + end + "/" + SIZE);
      ex.sendResponseHeaders(206, part.length);
      ex.getResponseBody().write(part);
      ex.close();
      return;
    }

    if ("gzip".equals(fault)) {
      ByteArrayOutputStream zipped = new ByteArrayOutputStream();
      try (GZIPOutputStream gz = new GZIPOutputStream(zipped)) {
        gz.write(body);
      }
      out.set("content-encoding", "gzip");
      ex.sendResponseHeaders(200, zipped.size());
      ex.getResponseBody().write(zipped.toByteArray());
      ex.close();
      return;
    }

    if ("chunked".equals(fault)) {
      ex.sendResponseHeaders(200, 0);
      OutputStream os = ex.getResponseBody();
      os.write(body, 0, 1000);
      os.flush();
      os.write(body, 1000, SIZE - 1000);
      ex.close();
      return;
    }

    ex.sendResponseHeaders(200, body.length);
    OutputStream os = ex.getResponseBody();
    if ("stall".equals(fault)) {
      os.write(body, 0, 1000);
      os.flush();
      stalled.await(30, TimeUnit.SECONDS);
      ex.close();
      return;
    }
    os.write(body);
    ex.close();
  }

  @BeforeAll
  public static void listen() throws Exception {
    server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
    server.setExecutor(Executors.newCachedThreadPool());
    server.createContext("/", (ex) -> {
      try {
        answer(ex);
      }
      catch (Exception err) {
        ex.close();
      }
    });
    server.start();
    base = "http://127.0.0.1:" + server.getAddress().getPort();
  }

  // The same handle in test mode, against the test feature's byte store: no
  // listener, every slot seeded or written through the feature itself.

  private static final int STORE = 1000;

  private static int storeRan = 0;

  private static int storeFailed = 0;

  private static byte[] seeded(Slot slot) {
    byte[] buf = new byte[STORE];
    for (int i = 0; i < STORE; i++) {
      buf[i] = (byte) ((i * 13 + slot.slot().length()) & 255);
    }
    return buf;
  }

  // A test client whose slot holds the seeded content, served as the point declares.
  private static ProjectNameSDK offline(Slot slot, Map<String, Object> extra) {
    Object media = mapOf(slot.point(), "response").get("media");
    if (media == null) {
      media = mapOf(slot.point(), "body").get("media");
    }
    Map<String, Object> seed = ctrl("data", seeded(slot), "type",
        media == null ? "application/octet-stream" : media);
    seed.putAll(extra);
    Map<String, Object> testopts = ctrl(
        "entity", ctrl(slot.entity(), ctrl("p1", params(slot.point()))),
        "binary", ctrl(slot.entity(), ctrl("p1",
            ctrl("".equals(slot.slot()) ? "$body" : slot.slot(), seed))));
    return ProjectNameSDK.testSDK(testopts,
        RunnerSupport.atPath(ctrl("feature", ctrl("binary", ctrl("active", true)))));
  }

  // The types that a slot's read declares, each without its parameters.
  private static List<String> declaredTypes(Slot slot) {
    Map<String, Object> res = mapOf(slot.point(), "response");
    List<Object> said = new ArrayList<>(List.of(res));
    if (res.get("alternatives") instanceof List) {
      said.addAll((List<Object>) res.get("alternatives"));
    }
    return said.stream().map((one) -> Transfer.essence(((Map<String, Object>) one).get("media"))).toList();
  }

  // The handle that writes a slot, on an entity whose match serves its read too.
  private static H stored(ProjectNameSDK sdk, Slot slot, Slot read) throws Exception {
    Map<String, Object> match = BinaryArguments.held(read);
    match.putAll(BinaryArguments.held(slot));
    return new H(sdk, slot, match);
  }

  // A source whose bytes another thread makes, as a pipe's are: the lock a
  // request holds admits its own thread again.
  private static InputStream asked(Callable<byte[]> bytes) {
    return new InputStream() {
      private InputStream in = null;

      @Override
      public int read() throws IOException {
        byte[] one = new byte[1];
        return read(one, 0, 1) < 0 ? -1 : one[0] & 255;
      }

      @Override
      public int read(byte[] buf, int off, int len) throws IOException {
        if (in == null) {
          FutureTask<byte[]> made = new FutureTask<>(bytes);
          Thread maker = new Thread(made);
          maker.setDaemon(true);
          maker.start();
          try {
            in = new ByteArrayInputStream(made.get());
          }
          catch (Exception e) {
            throw new IOException(e);
          }
        }
        return in.read(buf, off, len);
      }
    };
  }

  private static Object written(ProjectNameSDK sdk, Slot slot, String field, InputStream source)
      throws Exception {
    Map<String, Object> data = new LinkedHashMap<>(params(slot.point()));
    if (!"".equals(slot.slot())) {
      data.put("$action", slot.slot());
    }
    data.put(field, sdk.binary.stream(source, ctrl("name", "part.bin")));
    SdkEntity ent = (SdkEntity) slot.accessor().invoke(sdk, new Object[] {null});
    return call(ent, slot.op(), new Class<?>[] {Map.class, Map.class}, data, null);
  }

  private static List<Case> storeCases() {
    Map<String, List<Slot>> found = slots();
    List<Case> out = new ArrayList<>();
    BiFunction<Slot, String, String> label = (slot, name) -> slot.entity() + ":"
        + ("".equals(slot.slot()) ? "(unnamed)" : slot.slot()) + ": " + name;

    for (Slot slot : found.get("read")) {
      out.add(new Case(label.apply(slot, "bytes() reads the seeded slot, verified where it can be"),
          () -> {
            H h = new H(offline(slot, Map.of()), slot);
            assertArrayEquals(seeded(slot), h.bytes(null, null));
            Map<String, Object> info = h.info();
            assertEquals(STORE, num(info.get("size")));
            assertTrue(String.valueOf(info.get("etag")).matches("^\"[0-9a-f]{32}\"$"),
                String.valueOf(info.get("etag")));
            assertEquals(has("digest"), mapOf(info, "digest").get("verified"));
          }));

      Object declared = mapOf(slot.point(), "response").get("media");
      if (declared instanceof String) {
        out.add(new Case(label.apply(slot, "a slot seeded with no type is answered as declared"),
            () -> {
              ProjectNameSDK sdk = ProjectNameSDK.testSDK(ctrl(
                  "entity", ctrl(slot.entity(), ctrl("p1", params(slot.point()))),
                  "binary", ctrl(slot.entity(), ctrl("p1",
                      ctrl("".equals(slot.slot()) ? "$body" : slot.slot(), seeded(slot))))),
                  RunnerSupport.atPath(ctrl("feature", ctrl("binary", ctrl("active", true)))));
              H h = new H(sdk, slot);
              assertArrayEquals(seeded(slot), h.bytes(null, null));
              assertEquals(declaredTypes(slot).get(0), h.info().get("type"));
            }));

        out.add(new Case(label.apply(slot, "a type that its read does not declare is answered as the one it does"),
            () -> {
              List<String> types = declaredTypes(slot);
              Map<String, String> cases = new LinkedHashMap<>();
              cases.put(null, types.get(0));
              cases.put("x-other/x-other", types.contains("*/*") ? "x-other/x-other" : types.get(0));
              types.forEach((type) -> cases.put(type, type));
              for (Map.Entry<String, String> one : cases.entrySet()) {
                H h = new H(offline(slot, ctrl("type", one.getKey())), slot);
                assertArrayEquals(seeded(slot), h.bytes(null, null), String.valueOf(one.getKey()));
                assertEquals(one.getValue(), h.info().get("type"), String.valueOf(one.getKey()));
              }
            }));
      }

      if (String.valueOf(slot.point().get("parts")).contains("{")) {
        out.add(new Case(label.apply(slot, "each record that the path names answers its own file"),
            () -> {
              Function<String, Map<String, Object>> at = (key) -> {
                Map<String, Object> match = BinaryArguments.held(slot);
                match.replaceAll((name, old) -> key);
                return match;
              };
              String file = "".equals(slot.slot()) ? "$body" : slot.slot();
              ProjectNameSDK sdk = ProjectNameSDK.testSDK(ctrl(
                  "entity", ctrl(slot.entity(), ctrl("p1", at.apply("p1"), "p2", at.apply("p2"))),
                  "binary", ctrl(slot.entity(), ctrl("p1", ctrl(file, "one"), "p2", ctrl(file, "two")))),
                  RunnerSupport.atPath(ctrl("feature", ctrl("binary", ctrl("active", true)))));
              for (Map.Entry<String, String> one : Map.of("p1", "one", "p2", "two").entrySet()) {
                byte[] got = new H(sdk, slot, at.apply(one.getKey())).bytes(null, null);
                assertEquals(one.getValue(), new String(got, StandardCharsets.UTF_8));
              }
              assertEquals(404, refused(() -> new H(sdk, slot, at.apply("p3")).bytes(null, null)).status);
            }));
      }

      out.add(new Case(label.apply(slot, "bytes() reads a range of each form"), () -> {
        H h = new H(offline(slot, Map.of()), slot);
        assertArrayEquals(Arrays.copyOfRange(seeded(slot), 10, 15),
            h.bytes(ctrl("range", ctrl("start", 10, "length", 5)), null));
        Map<String, Object> range = mapOf(h.info(), "range");
        assertEquals(List.of(10L, 14L, (long) STORE),
            List.of(num(range.get("start")), num(range.get("end")), num(range.get("total"))));
        assertArrayEquals(Arrays.copyOfRange(seeded(slot), STORE - 4, STORE),
            h.bytes(ctrl("range", ctrl("last", 4)), null));
      }));

      out.add(new Case(label.apply(slot, "ifMatch reads the version named, and refuses another"),
          () -> {
            H h = new H(offline(slot, Map.of()), slot);
            h.bytes(null, null);
            Object etag = h.info().get("etag");
            assertArrayEquals(seeded(slot), h.bytes(ctrl("ifMatch", etag), null));
            assertEquals(412, refused(() -> h.bytes(ctrl("ifMatch", "\"other\""), null)).status);
          }));

      out.add(new Case(label.apply(slot, "a seeded digest that does not match fails closed"),
          () -> {
            String wrong = sha("sha-256", "not the content".getBytes(StandardCharsets.UTF_8));
            H h = new H(offline(slot, Map.of("digest", wrong)), slot);
            if (has("digest")) {
              assertEquals("binary_digest_mismatch", refused(() -> h.bytes(null, null)).code);
            }
            else {
              h.bytes(null, null);
              assertEquals(false, mapOf(h.info(), "digest").get("verified"));
            }
          }));

      if (has("stream")) {
        out.add(new Case(label.apply(slot, "stream() and pipe() read the slot"), () -> {
          H h = new H(offline(slot, Map.of()), slot);
          try (InputStream in = h.stream(null, null)) {
            assertArrayEquals(seeded(slot), in.readAllBytes());
          }
          ByteArrayOutputStream piped = new ByteArrayOutputStream();
          h.pipe(piped);
          assertArrayEquals(seeded(slot), piped.toByteArray());
        }));
      }

      if (has("fs")) {
        out.add(new Case(label.apply(slot, "save() writes the slot to a file"), () -> {
          H h = new H(offline(slot, Map.of()), slot);
          Path file = tmpdir().resolve("saved.bin");
          assertSame(h.ent, h.save(file.toString(), null, null));
          assertArrayEquals(seeded(slot), Files.readAllBytes(file));
        }));
      }
    }

    for (Slot slot : found.get("write")) {
      Slot read = found.get("read").stream().filter((r) -> r.entity().equals(slot.entity())
          && r.slot().equals(slot.slot())).findFirst().orElse(null);
      if (read == null) {
        continue;
      }
      byte[] content = ("stored\u0000\u00ff" + slot.slot()).getBytes(StandardCharsets.ISO_8859_1);

      out.add(new Case(label.apply(slot, "put() stores what bytes() then reads, under its "
          + "conditions"), () -> {
            ProjectNameSDK sdk = offline(read, Map.of());
            H h = stored(sdk, slot, read);
            h.bytes(null, null);
            Object before = h.info().get("etag");
            assertEquals(412, refused(() -> h.put(sdk.binary.bytes(content),
                ctrl("ifMatch", "\"other\""), null)).status);
            assertEquals(412, refused(() -> h.put(sdk.binary.bytes(content),
                ctrl("ifNoneMatch", "*"), null)).status);
            h.put(sdk.binary.bytes(content), ctrl("ifMatch", before), null);
            assertFalse(before.equals(h.info().get("etag")), "the stored version did not change");
            assertArrayEquals(content, h.bytes(null, null));
          }));

      if (has("digest")) {
        out.add(new Case(label.apply(slot, "put() with a digest is checked by the store"), () -> {
          ProjectNameSDK sdk = offline(read, Map.of());
          H h = stored(sdk, slot, read);
          h.put(sdk.binary.bytes(content), ctrl("digest", "sha-256"), null);
          assertArrayEquals(content, h.bytes(null, null));
        }));
      }

      if (has("stream")) {
        out.add(new Case(label.apply(slot, "put() of a stream source stores it whole"), () -> {
          ProjectNameSDK sdk = offline(read, Map.of());
          H h = stored(sdk, slot, read);
          InputStream parts = new java.io.SequenceInputStream(
              new ByteArrayInputStream(content, 0, 3),
              new ByteArrayInputStream(content, 3, content.length - 3));
          h.put(sdk.binary.stream(parts), null, null);
          assertArrayEquals(content, h.bytes(null, null));
        }));

        out.add(new Case(label.apply(slot,
            "put() of a source that reads from the same client stores it whole"), () -> {
              ProjectNameSDK sdk = offline(read, Map.of());
              H h = stored(sdk, slot, read);
              InputStream copied = new java.io.SequenceInputStream(
                  asked(() -> stored(sdk, slot, read).bytes(null, null)),
                  new ByteArrayInputStream(content));
              assertTimeoutPreemptively(Duration.ofSeconds(20),
                  () -> h.put(sdk.binary.stream(copied), null, null));
              byte[] whole = Arrays.copyOf(seeded(read), STORE + content.length);
              System.arraycopy(content, 0, whole, STORE, content.length);
              assertArrayEquals(whole, h.bytes(null, null));
            }));
      }
    }

    for (Slot slot : has("stream") ? found.get("multipart") : List.<Slot>of()) {
      String field = (String) ((List<Object>) mapOf(slot.point(), "body").get("fields")).stream()
          .map((f) -> (Map<String, Object>) f)
          .filter((f) -> Boolean.TRUE.equals(f.get("binary"))).findFirst().get().get("name");
      out.add(new Case(label.apply(slot,
          "a file part whose source writes with the same client is stored whole"), () -> {
            ProjectNameSDK sdk = ProjectNameSDK.testSDK(
                ctrl("entity", ctrl(slot.entity(), ctrl("p1", params(slot.point())))),
                RunnerSupport.atPath(ctrl("feature", ctrl("binary", ctrl("active", true)))));
            InputStream copied = new java.io.SequenceInputStream(
                new ByteArrayInputStream("whole ".getBytes(StandardCharsets.UTF_8)), asked(() -> {
                  written(sdk, slot, field,
                      new ByteArrayInputStream("other".getBytes(StandardCharsets.UTF_8)));
                  return "part".getBytes(StandardCharsets.UTF_8);
                }));
            Object made = assertTimeoutPreemptively(Duration.ofSeconds(20),
                () -> written(sdk, slot, field, copied));
            Object id = ((Map<String, Object>) ((SdkEntity) made).data()).get("id");
            Object test = sdk.features.stream()
                .filter((f) -> "test".equals(((JAVAPACKAGE.core.Feature) f).getName()))
                .findFirst().get();
            Map<String, Object> store =
                (Map<String, Object>) call(test, "slots", new Class<?>[] {});
            assertEquals(10L, num(mapOf(mapOf(mapOf(store, slot.entity()), String.valueOf(id)),
                field).get("size")));
          }));
    }
    return out;
  }

  private static final String NO_SLOT = "this SDK declares no binary slot";

  private static final String NO_READ = "this SDK declares no binary slot to read";

  private static final String NO_ARGUMENT =
      "this SDK declares no binary slot that takes an argument outside its path";

  private static final String NO_SESSION = "this SDK declares no upload session";

  private static final String ONLY_SESSIONS = "this SDK declares no binary slot, only upload sessions";

  // A block that needs a kind of slot this SDK lacks skips, by name.
  private static boolean noSlot() {
    Map<String, List<Slot>> found = slots();
    return found.get("read").isEmpty() && found.get("write").isEmpty()
        && found.get("multipart").isEmpty();
  }

  private static boolean noRead() {
    return slots().get("read").isEmpty();
  }

  @Test
  public void thisSdkHasASlotToStore() {
    Assumptions.assumeFalse(noRead(), NO_READ);
    assertFalse(storeCases().isEmpty(), "no binary slot was found");
  }

  @TestFactory
  public Stream<DynamicTest> store() {
    Assumptions.assumeFalse(noRead(), NO_READ);
    return storeCases().stream().map((kase) -> DynamicTest.dynamicTest(kase.name(), () -> {
      storeRan++;
      try {
        kase.run().run();
      }
      catch (org.opentest4j.TestAbortedException skip) {
        storeRan--;
        throw skip;
      }
      catch (Throwable err) {
        storeFailed++;
        throw err;
      }
    }));
  }

  private static java.lang.ref.WeakReference<Object> transferred(ProjectNameSDK sdk, Slot slot)
      throws Exception {
    H h = new H(sdk, slot);
    h.bytes(null, null);
    assertNotNull(h.info().get("size"));
    return new java.lang.ref.WeakReference<>(h.ent);
  }

  // A slot's info lives exactly as long as its entity: a collection while the
  // entity is held keeps it, and the feature does not keep the entity alive.
  @Test
  public void aSlotsInfoLivesAsLongAsItsEntity() throws Exception {
    Assumptions.assumeFalse(noRead(), NO_READ);
    Slot slot = slots().get("read").get(0);
    ProjectNameSDK sdk = offline(slot, Map.of());
    H h = new H(sdk, slot);
    h.bytes(null, null);
    for (int i = 0; i < 3; i++) {
      System.gc();
      Thread.sleep(20);
    }
    assertEquals(STORE, num(h.info().get("size")));

    java.lang.ref.WeakReference<Object> gone = transferred(sdk, slot);
    for (int i = 0; i < 50 && gone.get() != null; i++) {
      System.gc();
      Thread.sleep(20);
    }
    assertTrue(gone.get() == null, "the feature kept an entity alive");
  }

  // A block this SDK lacks the means for says so, with its counted line at zero.
  private static void counted(String ranLine, String skipLine, int ran, int failed, String lacking) {
    if (lacking != null) {
      System.out.println(skipLine + ", " + lacking);
    }
    System.out.println(ranLine + " " + ran + " case(s), " + failed + " failed");
  }

  @AfterAll
  public static void report() {
    BinaryArguments.LEFT.forEach(System.out::println);
    boolean sessions = !BinaryUpload.sessions().isEmpty();
    if (noSlot() && !sessions) {
      System.out.println("binary: skipped, " + NO_SLOT);
      for (String line : List.of("binary: ran", "binary: store ran", "binary: arguments ran",
          "binary: resume ran", "binary: session ran", "binary: hardening ran",
          "binary: transport ran")) {
        System.out.println(line + " 0 case(s), 0 failed");
      }
    }
    else {
      String any = noSlot() ? ONLY_SESSIONS : null;
      String read = noRead() ? NO_READ : null;
      counted("binary: ran", "binary: skipped", ran, failed, any);
      counted("binary: store ran", "binary: store skipped", storeRan, storeFailed, read);
      counted("binary: arguments ran", "binary: arguments skipped",
          BinaryArguments.TALLY[0], BinaryArguments.TALLY[1],
          BinaryArguments.cases().isEmpty() ? NO_ARGUMENT : null);
      counted("binary: hardening ran", "binary: hardening skipped",
          BinaryHardening.HARD[0], BinaryHardening.HARD[1], any);
      counted("binary: transport ran", "binary: transport skipped",
          BinaryHardening.WIRE[0], BinaryHardening.WIRE[1], any);
      counted("binary: resume ran", "binary: resume skipped",
          BinaryResume.TALLY[0], BinaryResume.TALLY[1], read);
      counted("binary: session ran", "binary: session skipped",
          BinaryUpload.TALLY[0], BinaryUpload.TALLY[1], sessions ? null : NO_SESSION);
    }
    stalled.countDown();
    if (server != null) {
      server.stop(0);
    }
    BinaryHardening.close();
    BinaryResume.close();
    BinaryUpload.close();
    removeTmpdirs();
  }

  @Test
  public void thisSdkHasASlotToHarden() {
    Assumptions.assumeFalse(noSlot(), NO_SLOT);
    assertFalse(BinaryHardening.hardening().isEmpty(), "no binary slot was found");
  }

  @TestFactory
  public Stream<DynamicTest> hardening() {
    Assumptions.assumeFalse(noSlot(), NO_SLOT);
    return BinaryHardening.counted(BinaryHardening.hardening(), BinaryHardening.HARD);
  }

  @TestFactory
  public Stream<DynamicTest> transport() {
    Assumptions.assumeFalse(noSlot(), NO_SLOT);
    return BinaryHardening.counted(BinaryHardening.transport(), BinaryHardening.WIRE);
  }

  @TestFactory
  public Stream<DynamicTest> arguments() {
    List<Case> argued = BinaryArguments.cases();
    Assumptions.assumeFalse(argued.isEmpty(), NO_ARGUMENT);
    return BinaryHardening.counted(argued, BinaryArguments.TALLY);
  }

  @Test
  public void thisSdkHasASaveToResume() {
    Assumptions.assumeFalse(noSlot(), NO_SLOT);
    assertTrue(!BinaryResume.cases().isEmpty() || slots().get("read").isEmpty() || !has("fs"),
        "no resume case was built");
  }

  @TestFactory
  public Stream<DynamicTest> resume() {
    Assumptions.assumeFalse(noSlot(), NO_SLOT);
    return BinaryHardening.counted(BinaryResume.cases(), BinaryResume.TALLY);
  }

  @TestFactory
  public Stream<DynamicTest> session() {
    return BinaryHardening.counted(BinaryUpload.cases(), BinaryUpload.TALLY);
  }

  @Test
  public void thisSdkHasABinarySlotToDrive() {
    Assumptions.assumeFalse(noSlot(), NO_SLOT);
    assertFalse(cases().isEmpty(), "no binary slot was found");
  }

  @TestFactory
  public Stream<DynamicTest> binary() {
    Assumptions.assumeFalse(noSlot(), NO_SLOT);
    return cases().stream().map((kase) -> DynamicTest.dynamicTest(kase.name(), () -> {
      ran++;
      synchronized (ARRIVALS) {
        ARRIVALS.clear();
      }
      STARTED.set(0);
      fault = null;
      fileName = "take.bin";
      stalled.countDown();
      stalled = new CountDownLatch(1);
      try {
        kase.run().run();
      }
      catch (org.opentest4j.TestAbortedException skip) {
        ran--;
        throw skip;
      }
      catch (Throwable err) {
        failed++;
        throw err;
      }
      finally {
        stalled.countDown();
      }
    }));
  }
}

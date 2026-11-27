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
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.junit.jupiter.api.Assertions.fail;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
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
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Base64;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.function.BiFunction;
import java.util.function.BooleanSupplier;
import java.util.function.Consumer;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import java.util.stream.Stream;
import java.util.zip.GZIPOutputStream;

import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpServer;

import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.DynamicTest;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.TestFactory;

import JAVAPACKAGE.core.Entity;
import JAVAPACKAGE.core.ProjectNameSDK;
import JAVAPACKAGE.core.SdkEntity;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.feature.BinaryFeature;

@SuppressWarnings({"unchecked"})
public class BinaryTest {

  private static final String ETAG = "\"v1\"";
  private static final int SIZE = 70000;

  private record Arrived(String method, String url, Map<String, String> headers, byte[] body) {}

  private record Slot(String entity, Method accessor, String slot, String op,
      Map<String, Object> point) {}

  @FunctionalInterface
  private interface Run {
    void run() throws Exception;
  }

  private record Case(String name, Run run) {}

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

  private static Map<String, Object> config() {
    return PROBE.getRootCtx().config;
  }

  // The plugins this SDK was generated with, as the active feature holds them.
  private static final List<String> PLUGINS =
      ((BinaryFeature) PROBE.binaryFeature()).plugins();

  private static boolean has(String plugin) {
    return PLUGINS.contains(plugin);
  }

  private static ProjectNameSDK client(Map<String, Object> opts, Map<String, Object> sdkopts) {
    Map<String, Object> binary = new LinkedHashMap<>(opts);
    binary.put("active", true);
    Map<String, Object> options = new LinkedHashMap<>(sdkopts);
    options.put("base", "".equals(base) ? "http://127.0.0.1:1" : base);
    options.put("feature", new LinkedHashMap<>(Map.of("binary", binary)));
    return new ProjectNameSDK(options);
  }

  private static ProjectNameSDK client() {
    return client(Map.of(), Map.of());
  }

  private static Map<String, Method> accessors() {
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

  private static Map<String, Object> params(Map<String, Object> point) {
    Map<String, Object> out = new LinkedHashMap<>();
    Object parts = point.get("parts");
    for (Object part : parts instanceof List ? (List<Object>) parts : List.of()) {
      Matcher m = Pattern.compile("^\\{(.+)\\}$").matcher(String.valueOf(part));
      if (m.matches()) {
        out.put(m.group(1), "p1");
      }
    }
    return out;
  }

  private static String urlOf(Map<String, Object> point) {
    StringBuilder out = new StringBuilder();
    Object parts = point.get("parts");
    for (Object part : parts instanceof List ? (List<Object>) parts : List.of()) {
      out.append('/').append(String.valueOf(part).startsWith("{") ? "p1" : part);
    }
    return out.toString();
  }

  private static Map<String, Object> mapOf(Object node, String key) {
    Object val = node instanceof Map ? ((Map<String, Object>) node).get(key) : null;
    return val instanceof Map ? (Map<String, Object>) val : Map.of();
  }

  // The slots: an action's (or the entity's own) raw binary load, its raw
  // binary upload by update, patch or create, and multipart bodies with a file.
  private static Map<String, List<Slot>> slots() {
    Map<String, List<Slot>> out = new LinkedHashMap<>();
    out.put("read", new ArrayList<>());
    out.put("write", new ArrayList<>());
    out.put("multipart", new ArrayList<>());
    Map<String, Object> entities = (Map<String, Object>) config().get("entity");
    for (Map.Entry<String, Method> ae : accessors().entrySet()) {
      Map<String, Object> ops = new TreeMap<>(mapOf(entities.get(ae.getKey()), "op"));
      for (Map.Entry<String, Object> oe : ops.entrySet()) {
        String opname = oe.getKey();
        Object points = ((Map<String, Object>) oe.getValue()).get("points");
        for (Object p : points instanceof List ? (List<Object>) points : List.of()) {
          Map<String, Object> point = (Map<String, Object>) p;
          Object action = mapOf(point, "select").get("$action");
          String slot = action == null ? "" : String.valueOf(action);
          Slot one = new Slot(ae.getKey(), ae.getValue(), slot, opname, point);
          Map<String, Object> rs = mapOf(point, "response");
          Map<String, Object> rb = mapOf(point, "body");
          if ("load".equals(opname) && "raw".equals(rs.get("kind"))
              && Boolean.TRUE.equals(rs.get("binary"))) {
            out.get("read").add(one);
          }
          boolean writes = List.of("update", "patch", "create").contains(opname);
          if (writes && "raw".equals(rb.get("kind")) && Boolean.TRUE.equals(rb.get("binary"))
              && out.get("write").stream().noneMatch((w) -> w.entity().equals(ae.getKey())
                  && w.slot().equals(slot))) {
            out.get("write").add(one);
          }
          Object fields = rb.get("fields");
          if (writes && "multipart".equals(rb.get("kind")) && fields instanceof List
              && ((List<Object>) fields).stream()
                  .anyMatch((f) -> Boolean.TRUE.equals(mapOf(Map.of("f", f), "f").get("binary")))) {
            out.get("multipart").add(one);
          }
        }
      }
    }
    return out;
  }

  // A handle, by reflection: an SDK whose model has no slot ships no handle.
  private static final class H {
    final SdkEntity ent;
    final Object handle;

    H(ProjectNameSDK sdk, Slot slot) throws Exception {
      this.ent = (SdkEntity) slot.accessor().invoke(sdk, new Object[] {null});
      this.ent.data(params(slot.point()));
      this.ent.match(params(slot.point()));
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
  }

  private static Object call(Object target, String method, Class<?>[] types, Object... args)
      throws Exception {
    try {
      return target.getClass().getMethod(method, types).invoke(target, args);
    }
    catch (InvocationTargetException e) {
      throw e.getCause() instanceof Exception ? (Exception) e.getCause() : e;
    }
  }

  private static SdkError refused(Run run) throws Exception {
    try {
      run.run();
    }
    catch (SdkError err) {
      return err;
    }
    fail("expected a refusal");
    return null;
  }

  private static long num(Object val) {
    return ((Number) val).longValue();
  }

  private static String sha(String alg, byte[] body) throws Exception {
    return alg + "=:" + Base64.getEncoder().encodeToString(
        MessageDigest.getInstance(alg.toUpperCase()).digest(body)) + ":";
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

  private static Path tmpdir() throws Exception {
    return Files.createTempDirectory("binary-test-");
  }

  private static List<String> listing(Path dir) throws Exception {
    try (Stream<Path> files = Files.list(dir)) {
      return files.map((f) -> f.getFileName().toString()).sorted().toList();
    }
  }

  private static Map<String, Object> ctrl(Object... pairs) {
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
        res.headers().map().forEach((k, v) -> headers.put(k.toLowerCase(), v.get(0)));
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

    out.add(add.apply("past maxBuffer is refused in memory", () -> {
      H h = new H(client(Map.of(), ctrl("maxBuffer", 100)), slot);
      assertEquals("binary_too_large", refused(() -> h.bytes(null, null)).code);
    }));

    out.add(add.apply("past maxBuffer with no declared length is refused as it arrives", () -> {
      fault = "chunked";
      H h = new H(client(Map.of(), ctrl("maxBuffer", 100)), slot);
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

    out.add(add.apply("requireDigest refuses a file with no digest", () -> {
      fault = "nodigest";
      H h = new H(client(ctrl("requireDigest", true), Map.of()), slot);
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

    boolean posix = !System.getProperty("os.name").toLowerCase().contains("win");

    if (has("fs")) {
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

      out.add(add.apply("an undeclared length past maxBytes fails, and leaves no partial file",
          () -> {
            fault = "chunked";
            Path dir = tmpdir();
            H h = new H(client(ctrl("maxBytes", 100), Map.of()), slot);
            assertEquals("binary_too_large",
                refused(() -> h.save(dir.resolve("x.bin"), null, null)).code);
            assertEquals(List.of(), listing(dir));
          }));

      out.add(add.apply("a cancelled save leaves no partial file", () -> {
        fault = "stall";
        Path dir = tmpdir();
        AtomicBoolean cancelled = new AtomicBoolean(false);
        H h = new H(client(), slot);
        SdkError err = refused(() -> h.save(dir.resolve("x.bin"), null, ctrl(
            "signal", (BooleanSupplier) cancelled::get,
            "progress", (Consumer<Map<String, Object>>) (p) -> cancelled.set(true))));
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
    if (!has("fs") && !has("stream")) {
      return out;
    }
    String label = slot.entity() + "." + slot.op() + ("".equals(slot.slot()) ? "" : ":" + slot.slot());
    Map<String, Object> field = ((List<Object>) mapOf(slot.point(), "body").get("fields")).stream()
        .map((f) -> (Map<String, Object>) f)
        .filter((f) -> Boolean.TRUE.equals(f.get("binary"))).findFirst().get();
    byte[] content = ("part\u0000\u00ff" + label).getBytes(StandardCharsets.ISO_8859_1);

    out.add(new Case(label + ": a multipart body streams its file part", () -> {
      ProjectNameSDK sdk = client();
      Object src;
      if (has("fs")) {
        Path part = tmpdir().resolve("part.bin");
        Files.write(part, content);
        src = sdk.binary.path(part, ctrl("type", "application/octet-stream"));
      }
      else {
        src = sdk.binary.stream(new ByteArrayInputStream(content), ctrl("name", "part.bin"));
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
    ex.getRequestHeaders().forEach((k, v) -> headers.put(k.toLowerCase(), v.get(0)));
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

  @AfterAll
  public static void report() {
    System.out.println("binary: ran " + ran + " case(s), " + failed + " failed");
    stalled.countDown();
    if (server != null) {
      server.stop(0);
    }
  }

  @Test
  public void thisSdkHasABinarySlotToDrive() {
    assertFalse(cases().isEmpty(), "no binary slot was found");
  }

  @TestFactory
  public Stream<DynamicTest> binary() {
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

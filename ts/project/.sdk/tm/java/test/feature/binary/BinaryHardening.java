package JAVAPACKAGE.sdktest;

// What two reviews found a server, a path or a caller could do to a file
// transfer, each as a case: the hardening block on a scripted system.fetch
// and the file plugins, the transport block on listeners of its own. Run by
// BinaryTest, which prints each block's counted line.

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.io.SequenceInputStream;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.nio.file.attribute.BasicFileAttributes;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.function.BiFunction;
import java.util.function.Consumer;
import java.util.function.Supplier;
import java.util.stream.Stream;
import java.util.zip.GZIPOutputStream;

import com.sun.net.httpserver.HttpServer;

import org.junit.jupiter.api.DynamicTest;
import org.opentest4j.TestAbortedException;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.ProjectNameSDK;
import JAVAPACKAGE.core.Response;
import JAVAPACKAGE.core.SdkEntity;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.utility.Json;
import JAVAPACKAGE.utility.ResultBody;
import JAVAPACKAGE.utility.struct.Struct;

@SuppressWarnings({"unchecked"})
final class BinaryHardening {

  // Cases run and failed, per block.
  static final int[] HARD = {0, 0};
  static final int[] WIRE = {0, 0};

  private static final byte[] FILE = ("FILE-" + "x".repeat(995)).getBytes(StandardCharsets.UTF_8);
  private static final byte[] WHY = "{\"why\":\"held\"}".getBytes(StandardCharsets.UTF_8);

  private static final List<AutoCloseable> OPEN = Collections.synchronizedList(new ArrayList<>());

  private BinaryHardening() {}

  static Stream<DynamicTest> counted(List<BinaryTest.Case> cases, int[] tally) {
    return cases.stream().map((kase) -> DynamicTest.dynamicTest(kase.name(), () -> {
      tally[0]++;
      try {
        kase.run().run();
      }
      catch (TestAbortedException skip) {
        tally[0]--;
        throw skip;
      }
      catch (Throwable err) {
        tally[1]++;
        throw err;
      }
    }));
  }

  static void close() {
    synchronized (OPEN) {
      for (AutoCloseable one : OPEN) {
        try {
          one.close();
        }
        catch (Exception err) {
          // Closed as far as it can be.
        }
      }
      OPEN.clear();
    }
  }

  @FunctionalInterface
  interface Reply {
    Object answer(String url, Map<String, Object> def, int n) throws Exception;
  }

  // A system.fetch that answers each request from a script, reads the whole
  // body it is sent, and keeps each call.
  static final class Scripted {
    final List<String> urls = Collections.synchronizedList(new ArrayList<>());
    final List<Map<String, Object>> defs = Collections.synchronizedList(new ArrayList<>());
    final List<Integer> sizes = Collections.synchronizedList(new ArrayList<>());
    final BiFunction<String, Map<String, Object>, Object> fetch;

    Scripted(Reply reply) {
      this.fetch = (url, def) -> {
        int size = drain(def.get("body"));
        this.urls.add(url);
        this.defs.add(def);
        this.sizes.add(size);
        try {
          return reply.answer(url, def, this.urls.size());
        }
        catch (RuntimeException err) {
          throw err;
        }
        catch (Exception err) {
          throw new RuntimeException(err);
        }
      };
    }

    int calls() {
      return this.urls.size();
    }
  }

  private static int drain(Object body) {
    try {
      if (body instanceof InputStream) {
        try (InputStream in = (InputStream) body) {
          return in.readAllBytes().length;
        }
      }
      if (body instanceof byte[]) {
        return ((byte[]) body).length;
      }
      return body == null ? 0 : String.valueOf(body).getBytes(StandardCharsets.UTF_8).length;
    }
    catch (IOException err) {
      throw new RuntimeException(err);
    }
  }

  static Map<String, Object> answer(int status, Map<String, Object> headers, Object body) {
    Map<String, Object> out = new LinkedHashMap<>();
    out.put("status", status);
    out.put("statusText", 200 == status ? "OK" : "Status " + status);
    Map<String, Object> lower = new LinkedHashMap<>();
    headers.forEach((k, v) -> lower.put(k.toLowerCase(Locale.ROOT), v));
    out.put("headers", lower);
    if (204 != status && 304 != status && body != null) {
      out.put("body", body instanceof byte[] ? new ByteArrayInputStream((byte[]) body)
          : body instanceof String
              ? new ByteArrayInputStream(((String) body).getBytes(StandardCharsets.UTF_8)) : body);
    }
    return out;
  }

  static Map<String, Object> map(Object... pairs) {
    Map<String, Object> out = new LinkedHashMap<>();
    for (int i = 0; i < pairs.length; i += 2) {
      out.put((String) pairs[i], pairs[i + 1]);
    }
    return out;
  }

  private static String media(BinaryTest.Slot slot) {
    Object media = BinaryTest.mapOf(slot.point(), "response").get("media");
    return media == null ? "application/octet-stream" : String.valueOf(media);
  }

  static Map<String, Object> typed(BinaryTest.Slot slot, Object... extra) {
    Map<String, Object> out = map("content-type", media(slot));
    out.putAll(map(extra));
    return out;
  }

  static ProjectNameSDK at(String base, Map<String, Object> opts,
      Map<String, Object> sdkopts) {
    Map<String, Object> binary = new LinkedHashMap<>(opts);
    binary.put("active", true);
    Map<String, Object> options = new LinkedHashMap<>();
    options.put("auth", new LinkedHashMap<>(Map.of("active", false)));
    options.putAll(sdkopts);
    options.put("base", base);
    Map<String, Object> features = new LinkedHashMap<>();
    Object given = sdkopts.get("feature");
    if (given instanceof Map) {
      features.putAll((Map<String, Object>) given);
    }
    features.put("binary", binary);
    options.put("feature", features);
    return new ProjectNameSDK(RunnerSupport.atPath(options));
  }

  static ProjectNameSDK via(Scripted s, Map<String, Object> opts) {
    return at("http://api.test", opts, map("system", map("fetch", s.fetch)));
  }

  static ProjectNameSDK via(Scripted s) {
    return via(s, Map.of());
  }

  // A body that counts what its reader pulls, and the times it was closed.
  static final class Counted extends InputStream {
    final int chunks;
    final int size;
    final AtomicInteger pulls = new AtomicInteger();
    final AtomicBoolean closed = new AtomicBoolean();
    final AtomicInteger closes = new AtomicInteger();

    Counted(int chunks, int size) {
      this.chunks = chunks;
      this.size = size;
    }

    @Override
    public int read() throws IOException {
      byte[] one = new byte[1];
      int n = read(one, 0, 1);
      return n < 0 ? -1 : one[0] & 0xff;
    }

    @Override
    public int read(byte[] buf, int off, int len) throws IOException {
      if (this.closed.get()) {
        throw new IOException("closed");
      }
      if (0 == len) {
        return 0;
      }
      int pull = this.pulls.incrementAndGet();
      if (this.chunks < pull) {
        return -1;
      }
      int n = Math.min(len, this.size);
      Arrays.fill(buf, off, off + n, (byte) pull);
      return n;
    }

    @Override
    public void close() {
      this.closed.set(true);
      this.closes.incrementAndGet();
    }
  }

  // A supplied fetch that answers when the transfer timer interrupts it, or
  // 150 ms on, deaf to the interrupt.
  private static void hold(boolean woken) {
    long end = System.nanoTime() + (woken ? 5000 : 150) * 1_000_000L;
    while (System.nanoTime() < end) {
      try {
        Thread.sleep(Math.max(1, (end - System.nanoTime()) / 1_000_000L));
      }
      catch (InterruptedException e) {
        if (woken) {
          return;
        }
      }
    }
  }

  private static void settle(java.util.function.BooleanSupplier until) throws Exception {
    for (int i = 0; i < 200 && !until.getAsBoolean(); i++) {
      Thread.sleep(5);
    }
  }

  private static String text(SdkError err) {
    java.io.StringWriter trace = new java.io.StringWriter();
    err.printStackTrace(new java.io.PrintWriter(trace));
    return err.getMessage() + Struct.jsonify(err.toMap()) + trace;
  }

  private static String errname(SdkError err) {
    return err.getMessage() + Struct.jsonify(err.toMap());
  }

  private static byte[] readAll(InputStream in) throws IOException {
    try (InputStream reader = in) {
      return reader.readAllBytes();
    }
  }

  // A FIFO, where the platform makes one it sees as one.
  private static boolean mkfifo(Path path) {
    try {
      Process made = new ProcessBuilder("mkfifo", path.toString()).redirectErrorStream(true)
          .start();
      if (!made.waitFor(5, TimeUnit.SECONDS) || 0 != made.exitValue()) {
        return false;
      }
      BasicFileAttributes stat = Files.readAttributes(path, BasicFileAttributes.class,
          LinkOption.NOFOLLOW_LINKS);
      return stat.isOther();
    }
    catch (Exception err) {
      return false;
    }
  }

  // Whether this file system holds a name of 255 bytes in this directory.
  private static boolean holds(Path dir, String name) {
    try {
      Files.delete(Files.createFile(dir.resolve(name)));
      return true;
    }
    catch (Exception err) {
      return false;
    }
  }

  private static String encoded(String name) {
    return URLEncoder.encode(name, StandardCharsets.UTF_8).replace("+", "%20");
  }

  private static Object entityCall(BinaryTest.Slot slot, ProjectNameSDK sdk,
      Map<String, Object> data) throws Exception {
    SdkEntity ent = (SdkEntity) slot.accessor().invoke(sdk, new Object[] {null});
    return BinaryTest.call(ent, slot.op(), new Class<?>[] {Map.class, Map.class}, data, null);
  }

  private static Map<String, Object> select(BinaryTest.Slot slot) {
    Object action = BinaryTest.mapOf(slot.point(), "select").get("$action");
    return action == null ? new LinkedHashMap<>() : map("$action", action);
  }

  // A feature this SDK was generated with, as a client asked for it holds it.
  private static boolean featured(String name) {
    try {
      ProjectNameSDK sdk = at("http://api.test", Map.of(),
          map("feature", map(name, map("active", true))));
      return sdk.features.stream().anyMatch((f) -> name.equals(f.getName()));
    }
    catch (RuntimeException err) {
      return false;
    }
  }

  private static Object field(Object target, String name) throws Exception {
    java.lang.reflect.Field f = target.getClass().getField(name);
    return f.get(target);
  }

  private static void await(CountDownLatch latch) {
    try {
      latch.await(30, TimeUnit.SECONDS);
    }
    catch (InterruptedException err) {
      Thread.currentThread().interrupt();
    }
  }

  interface Given {
    void up(Map<String, Object> ctrl) throws Exception;
  }

  static InputStream stalled(CountDownLatch never) {
    return new InputStream() {
      public int read() {
        await(never);
        return -1;
      }
    };
  }

  static void endsAtOnce(CountDownLatch never, Given call) throws Exception {
    CompletableFuture<Void> signal = new CompletableFuture<>();
    signal.completeOnTimeout(null, 30, TimeUnit.MILLISECONDS);
    long began = System.nanoTime();
    SdkError err = BinaryTest.refused(() -> call.up(map("signal", signal)));
    never.countDown();
    assertEquals("request_aborted", err.code);
    assertTrue(System.nanoTime() - began < 5_000_000_000L, "the call waited for its stream");
  }

  // A local listener that sends a file's headers and part of it, then holds.
  private static String stallBase(String media) throws Exception {
    CountDownLatch release = new CountDownLatch(1);
    HttpServer server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
    server.setExecutor(Executors.newCachedThreadPool());
    server.createContext("/", (ex) -> {
      ex.getRequestBody().readAllBytes();
      ex.getResponseHeaders().set("content-type", media);
      ex.sendResponseHeaders(200, 70000);
      OutputStream os = ex.getResponseBody();
      os.write(new byte[1000]);
      os.flush();
      await(release);
      ex.close();
    });
    server.start();
    OPEN.add(() -> {
      release.countDown();
      server.stop(0);
    });
    return "http://127.0.0.1:" + server.getAddress().getPort();
  }

  static List<BinaryTest.Case> hardening() {
    Map<String, List<BinaryTest.Slot>> found = BinaryTest.slots();
    BinaryTest.Slot read = found.get("read").isEmpty() ? null : found.get("read").get(0);
    BinaryTest.Slot write = found.get("write").stream().filter((w) -> found.get("read").stream()
        .anyMatch((r) -> r.entity().equals(w.entity()) && r.slot().equals(w.slot()))).findFirst()
        .orElse(found.get("write").isEmpty() ? null : found.get("write").get(0));
    BinaryTest.Slot multi = found.get("multipart").isEmpty() ? null
        : found.get("multipart").get(0);
    List<BinaryTest.Case> out = new ArrayList<>();
    BiFunction<String, BinaryTest.Run, BinaryTest.Case> add = (name, run) -> {
      BinaryTest.Case kase = new BinaryTest.Case(name, run);
      out.add(kase);
      return kase;
    };

    if (read != null) {
      add.apply("H1: a 204, a 300 and a redirect past the hop limit are their status errors", () -> {
        for (Object[] row : new Object[][] {{204, null}, {300, "CHOICES"}}) {
          Scripted s = new Scripted((u, d, n) -> answer((Integer) row[0], typed(read), row[1]));
          SdkError err = BinaryTest.refused(() -> new BinaryTest.H(via(s), read).bytes(null, null));
          assertEquals("request_status", err.code, String.valueOf(row[0]));
          assertEquals(row[0], err.status);
        }
        Scripted loop = new Scripted((u, d, n) -> answer(302, typed(read, "location", u),
            "NOT-THE-FILE"));
        SdkError err = BinaryTest.refused(() -> new BinaryTest.H(via(loop), read).bytes(null, null));
        assertEquals("request_status", err.code, err.getMessage());
        assertEquals(302, err.status);
        assertEquals(6, loop.calls());
      });

      add.apply("H2: a Content-Range other than the range asked, or unparsable, is refused", () -> {
        Object[][] table = {
            {map("last", 10), "bytes 0-9/*"},
            {map("start", 0, "length", 10), "bytes 0-9/5"},
            {map("start", 5, "length", 3), "bytes 7-5/*"},
            {map("start", 0, "length", 10), "bytes 0-9/99999999999999999999"},
            {map("start", 0, "length", 10), "bytes +0-9/10"},
            {map("start", 0, "length", 10), "bytes 0x0-9/10"},
        };
        for (Object[] row : table) {
          Scripted s = new Scripted((u, d, n) -> answer(206, typed(read, "content-range", row[1],
              "content-length", "10"), Arrays.copyOf(FILE, 10)));
          assertEquals("binary_truncated", BinaryTest.refused(() -> new BinaryTest.H(via(s), read)
              .bytes(map("range", row[0]), null)).code, String.valueOf(row[1]));
        }
        Scripted s = new Scripted((u, d, n) -> answer(206, typed(read, "content-range",
            "bytes 0-9/1000", "content-length", "10"), Arrays.copyOf(FILE, 10)));
        assertArrayEquals(Arrays.copyOf(FILE, 10), new BinaryTest.H(via(s), read)
            .bytes(map("range", map("start", 0, "length", 10)), null));
      });

      add.apply("H3: a Content-Length not all digits is undeclared; one that does not fit is "
          + "too large", () -> {
            Scripted hex = new Scripted((u, d, n) -> answer(200, typed(read, "content-length",
                "0x10"), FILE));
            assertEquals(FILE.length, new BinaryTest.H(via(hex), read).bytes(null, null).length);
            Scripted big = new Scripted((u, d, n) -> answer(200, typed(read, "content-length",
                "99999999999999999999"), FILE));
            assertEquals("binary_too_large", BinaryTest.refused(() -> new BinaryTest.H(via(big),
                read).bytes(null, null)).code);
          });

      add.apply("H4: a body that ends before its declared length is binary_truncated, its "
          + "cause unseen", () -> {
            Scripted s = new Scripted((u, d, n) -> answer(200, typed(read, "content-length", "10"),
                new InputStream() {
                  private int sent = 0;

                  @Override
                  public int read() throws IOException {
                    if (5 <= this.sent) {
                      throw new IOException("terminated at /local/x");
                    }
                    this.sent++;
                    return 0;
                  }
                }));
            SdkError err = BinaryTest.refused(() -> new BinaryTest.H(via(s), read).bytes(null, null));
            assertEquals("binary_truncated", err.code, err.getMessage());
            assertFalse(errname(err).contains("/local/x"), errname(err));
          });

      add.apply("H5: a numeric option out of range takes its default; a range past 2^53 is "
          + "invalid", () -> {
            if (BinaryTest.has("stream")) {
              for (Object bad : new Object[] {-1, Double.NaN, Double.POSITIVE_INFINITY, 1.5}) {
                Scripted s = new Scripted((u, d, n) -> answer(200, typed(read), FILE));
                InputStream reader = new BinaryTest.H(via(s, map("size", map("max", bad))), read)
                    .stream(null, null);
                assertEquals(FILE.length, readAll(reader).length, "size.max " + bad);
              }
            }
            Scripted s = new Scripted((u, d, n) -> answer(200, typed(read), FILE));
            assertEquals("binary_range_invalid", BinaryTest.refused(() -> new BinaryTest.H(via(s),
                read).bytes(map("range", map("start", 9007199254740991L, "length", 2)), null)).code);
            assertEquals(0, s.calls());
          });

      add.apply("H6: a digest that does not parse fails closed; of two, the last counts", () -> {
        Scripted bad = new Scripted((u, d, n) -> answer(200, typed(read, "repr-digest",
            "sha-256=:not base64!:"), FILE));
        assertEquals("binary_digest_mismatch", BinaryTest.refused(() -> new BinaryTest.H(via(bad),
            read).bytes(null, null)).code);
        Scripted twice = new Scripted((u, d, n) -> answer(200, typed(read, "repr-digest",
            BinaryTest.sha("sha-256", "x".getBytes(StandardCharsets.UTF_8)) + ", "
                + BinaryTest.sha("sha-256", FILE)), FILE));
        BinaryTest.H h = new BinaryTest.H(via(twice), read);
        assertArrayEquals(FILE, h.bytes(null, null));
        assertEquals(BinaryTest.has("digest"), BinaryTest.mapOf(h.info(), "digest").get("verified"));
      });

      add.apply("H7: an error answer to a file point is read to 64 KiB, the rest cancelled", () -> {
        Counted body = new Counted(1024, 1024);
        Scripted s = new Scripted((u, d, n) -> answer(500, map("content-type", "application/json"),
            body));
        SdkError err = BinaryTest.refused(() -> new BinaryTest.H(via(s), read).bytes(null, null));
        assertEquals(500, err.status);
        assertTrue(body.pulls.get() <= 64 + 3, "pulled " + body.pulls.get() + " chunks");
      });

      add.apply("H13: the explain record never holds the transfer record", () -> {
        byte[] canary = ("H13-CANARY-" + "z".repeat(40)).getBytes(StandardCharsets.UTF_8);
        Scripted s = new Scripted((u, d, n) -> answer(200, typed(read), canary));
        Map<String, Object> explain = new LinkedHashMap<>();
        new BinaryTest.H(via(s), read).bytes(null, map("explain", explain));
        Map<String, Object> fetchdef = (Map<String, Object>) explain.get("fetchdef");
        assertNotNull(fetchdef, "no explain record");
        assertFalse(fetchdef.containsKey("transfer") || fetchdef.containsKey("reopen"));
        assertFalse(String.valueOf(explain).contains(new String(canary, StandardCharsets.UTF_8)));
      });

      add.apply("H16: a refused or abandoned download releases its body", () -> {
        Counted wrong = new Counted(10, 100);
        Scripted s = new Scripted((u, d, n) -> answer(200, map("content-type", "text/html"), wrong));
        assertEquals("binary_type_unexpected", BinaryTest.refused(() -> new BinaryTest.H(via(s),
            read).bytes(null, null)).code);
        assertTrue(wrong.closed.get(), "the refused body was not closed");
        if (BinaryTest.has("stream")) {
          Counted left = new Counted(10, 100);
          Scripted t = new Scripted((u, d, n) -> answer(200, typed(read), left));
          InputStream reader = new BinaryTest.H(via(t), read).stream(null, null);
          reader.read(new byte[100]);
          reader.close();
          assertTrue(left.closed.get(), "an abandoned stream() did not close its body");
        }
      });

      // The feature marks its records by their tick's owner and keeps a
      // slot's info by its entity, weakly: a transferred entity is collected.
      add.apply("H17: the feature knows its records weakly", () -> {
        Scripted s = new Scripted((u, d, n) -> answer(200, typed(read), FILE));
        ProjectNameSDK sdk = via(s);
        java.lang.ref.WeakReference<Object> gone = transferred(sdk, read);
        for (int i = 0; i < 50 && gone.get() != null; i++) {
          System.gc();
          Thread.sleep(20);
        }
        assertNull(gone.get(), "the feature kept an entity alive");
      });

      add.apply("H47: an answer that comes once the transfer timer has lapsed is let go", () -> {
        Map<String, Integer> shapes = new LinkedHashMap<>();
        for (String shape : List.of("after the lapse", "at the lapse")) {
          Counted body = new Counted(10, 100);
          Scripted s = new Scripted((u, d, n) -> {
            hold("at the lapse".equals(shape));
            return answer(200, typed(read), body);
          });
          // A project may start retry for every client: one body serves one attempt.
          ProjectNameSDK sdk = at("http://api.test", map("connect", 20),
              map("system", map("fetch", s.fetch), "feature", map("retry", map("active", false))));
          assertEquals("timeout",
              BinaryTest.refused(() -> new BinaryTest.H(sdk, read).bytes(null, null)).code);
          settle(() -> 0 < body.closes.get());
          shapes.put(shape, body.closes.get());
        }
        assertEquals(map("after the lapse", 1, "at the lapse", 1), shapes,
            "the answers were let go " + shapes + " time(s)");
      });

      if (BinaryTest.has("stream")) {
        add.apply("H42: a stream() that was never read is let go by cancel()", () -> {
          for (int times : new int[] {1, 2}) {
            Counted body = new Counted(64, 1024);
            Scripted s = new Scripted((u, d, n) -> answer(200, typed(read), body));
            InputStream reader = new BinaryTest.H(via(s), read).stream(null, null);
            for (int i = 0; i < times; i++) {
              BinaryTest.call(reader, "cancel", new Class<?>[] {});
            }
            assertTrue(body.closed.get(), times + ": the response of an unread stream was kept");
          }
        });

        add.apply("H19: a slow reader holds the download back", () -> {
          Counted body = new Counted(64, 1024);
          Scripted s = new Scripted((u, d, n) -> answer(200, typed(read), body));
          InputStream reader = new BinaryTest.H(via(s), read).stream(null, null);
          byte[] buf = new byte[1024];
          int taken = 0;
          while (taken < 3 && 0 < reader.read(buf)) {
            taken++;
          }
          assertTrue(body.pulls.get() <= taken + 3, "pulled " + body.pulls.get() + " for "
              + taken);
          reader.close();
        });
      }

      add.apply("H20: a supplied fetch is asked not to follow, and its own redirect is refused",
          () -> {
            Scripted hop = new Scripted((u, d, n) -> answer(302, typed(read, "location",
                "http://elsewhere.test/f"), ""));
            assertEquals("binary_redirect_refused", BinaryTest.refused(() -> new BinaryTest.H(
                via(hop), read).bytes(null, null)).code);
            assertEquals("manual", hop.defs.get(0).get("redirect"));
            Scripted followed = new Scripted((u, d, n) -> {
              Map<String, Object> res = answer(200, typed(read), FILE);
              res.put("redirected", true);
              res.put("url", "http://elsewhere.test/f");
              return res;
            });
            assertEquals("binary_redirect_refused", BinaryTest.refused(() -> new BinaryTest.H(
                via(followed), read).bytes(null, null)).code);
          });

      add.apply("H22: a progress callback that throws never changes a read", () -> {
        Consumer<Map<String, Object>> throwing = (p) -> {
          throw new IllegalStateException("CALLER-CALLBACK");
        };
        Scripted s = new Scripted((u, d, n) -> answer(200, typed(read), FILE));
        assertArrayEquals(FILE, new BinaryTest.H(via(s), read).bytes(null,
            map("progress", throwing)));
        assertEquals(1, s.calls());
        if (BinaryTest.has("stream")) {
          Scripted t = new Scripted((u, d, n) -> answer(200, typed(read), FILE));
          assertArrayEquals(FILE, readAll(new BinaryTest.H(via(t), read).stream(null,
              map("progress", throwing))));
        }
      });

      add.apply("H29: a coded answer is never digest-verified; identity listed twice is identity",
          () -> {
            ByteArrayOutputStream zipped = new ByteArrayOutputStream();
            try (GZIPOutputStream gz = new GZIPOutputStream(zipped)) {
              gz.write(FILE);
            }
            byte[] coded = zipped.toByteArray();
            Object[] digests = {"content-digest", BinaryTest.sha("sha-256", coded),
                "repr-digest", BinaryTest.sha("sha-256", coded)};
            Scripted s = new Scripted((u, d, n) -> answer(200, typed(read, "content-encoding",
                "gzip", digests[0], digests[1], digests[2], digests[3]), FILE));
            BinaryTest.H h = new BinaryTest.H(via(s, map("identity", false)), read);
            assertArrayEquals(FILE, h.bytes(null, null));
            assertEquals(map("algorithm", "sha-256", "verified", false, "reason", "coded"),
                h.info().get("digest"));
            Scripted required = new Scripted((u, d, n) -> answer(200, typed(read,
                "content-encoding", "gzip", digests[0], digests[1], digests[2], digests[3]), FILE));
            assertEquals("binary_digest_required", BinaryTest.refused(() -> new BinaryTest.H(
                via(required, map("identity", false, "digest", map("required", true))), read)
                .bytes(null, null)).code);
            for (String listed : List.of("identity, identity", " IDENTITY ,identity")) {
              Scripted t = new Scripted((u, d, n) -> answer(200, typed(read, "content-encoding",
                  listed, "repr-digest", BinaryTest.sha("sha-256", FILE)), FILE));
              BinaryTest.H one = new BinaryTest.H(via(t), read);
              assertArrayEquals(FILE, one.bytes(null, null), listed);
              assertEquals(BinaryTest.has("digest"),
                  BinaryTest.mapOf(one.info(), "digest").get("verified"), listed);
            }
          });

      // A java map keeps any key as a key: a slot name cannot reach a
      // prototype. The rule's other half, a slot checked before info(), holds.
      add.apply("A11: a slot name is never a key of a plain table, nor is a digest name", () -> {
        Scripted s = new Scripted((u, d, n) -> answer(200, typed(read, "repr-digest",
            "__proto__=:AAAA:, constructor=x, " + BinaryTest.sha("sha-256", FILE)), FILE));
        BinaryTest.H h = new BinaryTest.H(via(s), read);
        h.bytes(null, null);
        assertEquals(BinaryTest.has("digest"), BinaryTest.mapOf(h.info(), "digest").get("verified"));
        BinaryTest.Slot named = found.get("read").stream().filter((r) -> !"".equals(r.slot()))
            .findFirst().orElse(null);
        if (named != null) {
          SdkEntity ent = (SdkEntity) named.accessor().invoke(via(s), new Object[] {null});
          for (String name : List.of("toString", "__proto__", "constructor", "hashCode")) {
            Object handle = BinaryTest.call(ent, "binary", new Class<?>[] {String.class}, name);
            assertEquals("binary_slot_unknown", BinaryTest.refused(() -> BinaryTest.call(handle,
                "info", new Class<?>[] {})).code, name);
          }
        }
      });

      add.apply("A11: an unread body is let go, whatever refused it", () -> {
        for (int status : new int[] {304, 200}) {
          Counted body = new Counted(10, 10);
          Scripted s = new Scripted((u, d, n) -> {
            Map<String, Object> res = answer(status, map("content-type", 304 == status
                ? media(read) : "text/html"), null);
            res.put("stream", body);
            return res;
          });
          BinaryTest.refused(() -> new BinaryTest.H(via(s), read).bytes(null, null));
          assertTrue(body.closed.get(), "the body of a " + status + " was not closed");
        }
      });

      if (BinaryTest.has("stream") && BinaryTest.has("digest")) {
        add.apply("A6: a stream() that fails while it is read is the SDK's error, with its prefix",
            () -> {
              Scripted s = new Scripted((u, d, n) -> answer(200, typed(read, "repr-digest",
                  BinaryTest.sha("sha-256", "other".getBytes(StandardCharsets.UTF_8))), FILE));
              InputStream reader = new BinaryTest.H(via(s), read).stream(null, null);
              SdkError err = BinaryTest.refused(() -> readAll(reader));
              assertEquals("binary_digest_mismatch", err.code);
              assertTrue(err.getMessage().matches("^\\w+SDK: \\w+: The file does not match.*"),
                  err.getMessage());
            });
      }

      if (BinaryTest.has("stream") && featured("metrics") && featured("audit")) {
        add.apply("A6: a stream() is recorded as handed over, with no byte count", () -> {
          Scripted s = new Scripted((u, d, n) -> answer(200, typed(read, "content-length",
              String.valueOf(FILE.length)), FILE));
          ProjectNameSDK sdk = at("http://api.test", Map.of(), map("system", map("fetch", s.fetch),
              "feature", map("metrics", map("active", true), "audit", map("active", true))));
          Object metrics = sdk.features.stream().filter((f) -> "metrics".equals(f.getName()))
              .findFirst().orElseThrow();
          Object audit = sdk.features.stream().filter((f) -> "audit".equals(f.getName()))
              .findFirst().orElseThrow();
          List<Map<String, Object>> records = (List<Map<String, Object>>) field(audit, "records");
          BinaryTest.H h = new BinaryTest.H(sdk, read);
          assertEquals(FILE.length, readAll(h.stream(null, null)).length);
          assertNull(field(field(metrics, "total"), "bytes"));
          assertEquals(true, records.get(records.size() - 1).get("streamed"));
          assertFalse(records.get(records.size() - 1).containsKey("bytes"));
          assertArrayEquals(FILE, h.bytes(null, null));
          assertEquals(map("read", (long) FILE.length, "written", 0L),
              field(field(metrics, "total"), "bytes"));
          assertEquals((long) FILE.length,
              ((Number) records.get(records.size() - 1).get("bytes")).longValue());
          assertFalse(records.get(records.size() - 1).containsKey("streamed"));
          assertFalse(records.get(records.size() - 1).containsKey("via"));
        });
      }
    }

    if (read != null && BinaryTest.has("fs")) {
      add.apply("H1: a 304 to a conditional save leaves the file and creates nothing", () -> {
        Path dir = BinaryTest.tmpdir();
        Path file = dir.resolve("keep.wav");
        Files.writeString(file, "PRECIOUS-LOCAL-COPY");
        Scripted s = new Scripted((u, d, n) -> answer(304, typed(read, "etag", "\"v1\""), null));
        SdkError err = BinaryTest.refused(() -> new BinaryTest.H(via(s), read).save(file.toString(),
            map("overwrite", true, "ifNoneMatch", "\"v1\""), null));
        assertEquals("request_status", err.code, err.getMessage());
        assertEquals(304, err.status);
        assertEquals("PRECIOUS-LOCAL-COPY", Files.readString(file));
        assertEquals(List.of("keep.wav"), BinaryTest.listing(dir));
      });

      add.apply("H8 H9: a missing directory and a long name are refused before any request, "
          + "naming no path", () -> {
            Path dir = BinaryTest.tmpdir();
            String[][] table = {{dir.resolve("no-such-sub").resolve("x.wav").toString(),
                "no-such-sub"}, {dir.resolve("n".repeat(300) + ".wav").toString(), "nnnnnnnnnn"}};
            for (String[] row : table) {
              Scripted s = new Scripted((u, d, n) -> answer(200, typed(read), FILE));
              Map<String, Object> explain = new LinkedHashMap<>();
              SdkError err = BinaryTest.refused(() -> new BinaryTest.H(via(s), read).save(row[0],
                  null, map("explain", explain)));
              assertEquals("binary_path_refused", err.code, err.getMessage());
              assertEquals(0, s.calls());
              String seen = text(err) + explain;
              assertFalse(seen.contains(dir.toString()) || seen.contains(row[1]), seen);
            }
          });

      add.apply("H9: a special file is never a destination, nor a source", () -> {
        Path dir = BinaryTest.tmpdir();
        Path fifo = dir.resolve("pipe");
        if (mkfifo(fifo)) {
          Scripted s = new Scripted((u, d, n) -> answer(200, typed(read), FILE));
          assertEquals("binary_path_refused", BinaryTest.refused(() -> new BinaryTest.H(via(s),
              read).save(fifo.toString(), map("overwrite", true), null)).code);
          assertEquals(0, s.calls());
        }
        else {
          System.out.println("binary: hardening: no FIFO on this platform, the FIFO half skipped");
        }
        if (Files.exists(Path.of("/dev/zero"))) {
          assertEquals("binary_source_refused", BinaryTest.refused(() -> BinaryTest.client(
              Map.of(), Map.of()).binary.path("/dev/zero")).code);
        }
      });

      add.apply("H10: a server name of 250 bytes saves whole; of 300, cut at a character", () -> {
        String longName = "a".repeat(246) + ".wav";
        String wide = "é".repeat(150) + ".wav";
        for (String name : List.of(longName, wide)) {
          Path dir = BinaryTest.tmpdir();
          if (!holds(dir, "b".repeat(255))
              || (!name.matches("\\p{ASCII}*") && !holds(dir, "\u00e9"))) {
            System.out.println("binary: hardening: no 255-byte or UTF-8 names here, a part of H10 skipped");
            continue;
          }
          Scripted s = new Scripted((u, d, n) -> answer(200, typed(read, "content-disposition",
              "attachment; filename*=UTF-8''" + encoded(name)), FILE));
          try {
            new BinaryTest.H(via(s), read).saveInto(dir.toString(), null);
          }
          catch (java.nio.file.InvalidPathException err) {
            System.out.println("binary: hardening: this JVM cannot name a file in UTF-8, skipped");
            continue;
          }
          List<String> saved = BinaryTest.listing(dir);
          assertEquals(1, saved.size(), String.valueOf(saved));
          String got = saved.get(0);
          assertTrue(got.getBytes(StandardCharsets.UTF_8).length <= 255, got);
          assertTrue(name.startsWith(got.replaceAll("\\.wav$", "")) || got.equals(name), got);
          assertEquals(got, new String(got.getBytes(StandardCharsets.UTF_8),
              StandardCharsets.UTF_8));
        }
      });

      add.apply("H11: dotfiles, controls and bidi controls never reach a saved name", () -> {
        String[][] table = {
            {"attachment; filename=\".bashrc\"", "bashrc"},
            {"attachment; filename*=UTF-8''" + encoded("invoice‮txt.exe"), "invoicetxt.exe"},
            {"attachment; filename*=UTF-8''" + encoded("a\u0085b\u2028c.wav"), "abc.wav"},
            {"attachment; filename=\"plain.wav\"; filename*=UTF-8''bad%ZZ.wav", "plain.wav"},
            {"attachment; filename*=UTF-8''%E3%80%80", null},
        };
        saveIntoTable(read, table);
      });

      add.apply("A11: format characters never reach a saved name; the header is read parameter "
          + "by parameter", () -> {
            String[][] table = {
                {"attachment; filename*=UTF-8''" + encoded("invoice؜txt.exe"),
                    "invoicetxt.exe"},
                {"attachment; filename*=UTF-8''" + encoded("pay​pal.exe"), "paypal.exe"},
                {"attachment; filename*=UTF-8''" + encoded("﻿report.pdf"), "report.pdf"},
                {"attachment; filename*=UTF-8''" + encoded("​"), null},
                {"attachment; filename=\"safe.txt; filename*=UTF-8''evil.exe\"",
                    "safe.txt; filename=UTF-8''evil.exe"},
                {"attachment; xfilename=\"chosen.exe\"", null},
                {"attachment; filename=\"a.wav\"; xfilename*=UTF-8''b.wav", "a.wav"},
            };
            saveIntoTable(read, table);
          });

      add.apply("H12: a progress callback that throws is ignored; a body that breaks leaves no "
          + "partial", () -> {
            Path dir = BinaryTest.tmpdir();
            Scripted s = new Scripted((u, d, n) -> answer(200, typed(read), FILE));
            new BinaryTest.H(via(s), read).save(dir.resolve("p.wav").toString(), null,
                map("progress", (Consumer<Map<String, Object>>) (p) -> {
                  throw new IllegalStateException("caller");
                }));
            assertEquals(List.of("p.wav"), BinaryTest.listing(dir));
            Path broken = BinaryTest.tmpdir();
            Scripted t = new Scripted((u, d, n) -> answer(200, typed(read, "content-length",
                String.valueOf(FILE.length)), new InputStream() {
                  private int sent = 0;

                  @Override
                  public int read() throws IOException {
                    if (100 <= this.sent) {
                      throw new IOException("cut");
                    }
                    this.sent++;
                    return 1;
                  }
                }));
            BinaryTest.refused(() -> new BinaryTest.H(via(t), read).save(
                broken.resolve("p.wav").toString(), null, null));
            assertEquals(List.of(), BinaryTest.listing(broken));
          });

      add.apply("H14: a cancel from another task interrupts a stalled save, and leaves nothing",
          () -> {
            Path dir = BinaryTest.tmpdir();
            CompletableFuture<Object> signal = new CompletableFuture<>();
            ProjectNameSDK sdk = at(stallBase(media(read)), Map.of(), Map.of());
            long began = System.nanoTime();
            SdkError err = BinaryTest.refused(() -> new BinaryTest.H(sdk, read).save(
                dir.resolve("s.wav").toString(), null, map("signal", signal, "progress",
                    (Consumer<Map<String, Object>>) (p) -> CompletableFuture.runAsync(
                        () -> signal.cancel(true), CompletableFuture.delayedExecutor(50,
                            TimeUnit.MILLISECONDS)))));
            assertEquals("request_aborted", err.code, err.getMessage());
            assertTrue(System.nanoTime() - began < 10_000_000_000L, "the stalled read went on");
            assertEquals(List.of(), BinaryTest.listing(dir));
          });

      add.apply("H22: a progress callback that throws never changes a save", () -> {
        Path dir = BinaryTest.tmpdir();
        Path file = dir.resolve("g.bin");
        Scripted s = new Scripted((u, d, n) -> answer(200, typed(read, "etag", "\"k1\""), FILE));
        BinaryTest.H h = new BinaryTest.H(via(s), read);
        List<Object> seen = new ArrayList<>();
        h.save(file.toString(), null, map("progress", (Consumer<Map<String, Object>>) (p) -> {
          try {
            Map<String, Object> info = h.info();
            seen.add(info == null ? null : info.get("status"));
          }
          catch (Exception err) {
            seen.add(err);
          }
          throw new IllegalStateException("CALLER-CALLBACK");
        }));
        assertArrayEquals(FILE, Files.readAllBytes(file));
        assertEquals(1, s.calls());
        assertEquals(200, h.info().get("status"));
        assertEquals(200, seen.get(seen.size() - 1), "the final report came before the record");
        assertEquals(List.of("g.bin"), BinaryTest.listing(dir));
      });

      add.apply("H27: a name the server gives never replaces a file, whatever overwrite says",
          () -> {
            Path dir = BinaryTest.tmpdir();
            Files.writeString(dir.resolve("keep-me.cfg"), "LOCAL");
            Scripted s = new Scripted((u, d, n) -> answer(200, typed(read, "content-disposition",
                "attachment; filename=\"keep-me.cfg\""), FILE));
            SdkError err = BinaryTest.refused(() -> new BinaryTest.H(via(s), read).saveInto(
                dir.toString(), map("overwrite", true, "name", "mine.bin")));
            assertEquals("binary_exists", err.code);
            assertTrue(err.getMessage().contains("keep-me.cfg")
                && err.getMessage().contains("server"), err.getMessage());
            assertFalse(err.getMessage().contains(dir.toString()), err.getMessage());
            assertEquals("LOCAL", Files.readString(dir.resolve("keep-me.cfg")));
            assertEquals(List.of("keep-me.cfg"), BinaryTest.listing(dir));
            Files.writeString(dir.resolve("mine.bin"), "OLD");
            Scripted t = new Scripted((u, d, n) -> answer(200, typed(read), FILE));
            new BinaryTest.H(via(t), read).saveInto(dir.toString(),
                map("overwrite", true, "name", "mine.bin"));
            assertArrayEquals(FILE, Files.readAllBytes(dir.resolve("mine.bin")));
          });
    }

    if (read != null && BinaryTest.has("fs") && BinaryTest.has("resume")) {
      BinaryResume.hardening(read, add);
    }

    if (write != null) {
      Reply ok = (u, d, n) -> answer(200, map("content-type", "application/json"), "{}");

      if (BinaryTest.has("fs")) {
        add.apply("H8: a path source removed after it was made fails naming no path", () -> {
          Path dir = BinaryTest.tmpdir();
          Path src = dir.resolve("secret-source-name.wav");
          Files.write(src, FILE);
          ProjectNameSDK sdk = via(new Scripted(ok));
          Object source = sdk.binary.path(src.toString());
          Files.delete(src);
          SdkError err = BinaryTest.refused(() -> new BinaryTest.H(sdk, write).put(source, null,
              null));
          assertEquals("binary_source_refused", err.code, err.getMessage());
          assertFalse(text(err).contains(dir.toString()) || text(err).contains("secret-source-name"),
              text(err));
        });

        add.apply("H37: a path source replaced by a FIFO or another file is refused, without "
            + "blocking", () -> {
              Path dir = BinaryTest.tmpdir();
              Path src = dir.resolve("src.bin");
              ProjectNameSDK sdk = via(new Scripted(ok));
              Files.write(src, FILE);
              Object same = sdk.binary.path(src.toString());
              byte[] other = new byte[FILE.length];
              Arrays.fill(other, (byte) 1);
              Thread.sleep(20);
              Files.write(dir.resolve("src.bin.new"), other);
              Files.move(dir.resolve("src.bin.new"), src,
                  java.nio.file.StandardCopyOption.REPLACE_EXISTING);
              assertEquals("binary_source_refused", BinaryTest.refused(() -> new BinaryTest.H(sdk,
                  write).put(same, null, null)).code);
              Object fifo = sdk.binary.path(src.toString());
              Files.delete(src);
              if (mkfifo(src)) {
                long began = System.nanoTime();
                assertEquals("binary_source_refused", BinaryTest.refused(() -> new BinaryTest.H(sdk,
                    write).put(fifo, null, null)).code);
                assertTrue(System.nanoTime() - began < 5_000_000_000L, "the open blocked");
              }
              else {
                System.out.println("binary: hardening: no FIFO on this platform, the FIFO half "
                    + "skipped");
              }
            });

        add.apply("an empty file that has grown when it is sent again is refused", () -> {
          Path src = BinaryTest.tmpdir().resolve("late.bin");
          Files.write(src, new byte[0]);
          AtomicInteger asked = new AtomicInteger();
          BiFunction<String, Map<String, Object>, Object> fetch = (url, def) -> {
            asked.incrementAndGet();
            try {
              Files.write(src, "late".getBytes(StandardCharsets.UTF_8));
            }
            catch (IOException err) {
              throw new java.io.UncheckedIOException(err);
            }
            return answer(307, map("location", "/moved"), null);
          };
          ProjectNameSDK sdk = at("http://api.test", Map.of(), map("system", map("fetch", fetch)));
          Object source = sdk.binary.path(src.toString());
          assertEquals("binary_source_refused", BinaryTest.refused(() -> new BinaryTest.H(
              sdk, write).put(source, null, null)).code);
          assertEquals(1, asked.get());
        });
      }

      if (BinaryTest.has("stream")) {
        add.apply("a stream source declaring more bytes than it yields, or fewer, is refused",
            () -> {
              for (int size : new int[] {10, 3}) {
                ProjectNameSDK sdk = via(new Scripted(ok));
                Object source = sdk.binary.stream(new ByteArrayInputStream(new byte[5]),
                    map("size", size));
                assertEquals("binary_source_refused", BinaryTest.refused(() -> new BinaryTest.H(
                    sdk, write).put(source, null, null)).code, "size " + size);
              }
            });

        add.apply("a stream that declares no bytes and gives some sends nothing", () -> {
          AtomicInteger asked = new AtomicInteger();
          BiFunction<String, Map<String, Object>, Object> fetch = (url, def) -> {
            asked.incrementAndGet();
            return answer(200, map("content-type", "application/json"), "{}");
          };
          ProjectNameSDK sdk = at("http://api.test", Map.of(), map("system", map("fetch", fetch)));
          Object source = sdk.binary.stream(new ByteArrayInputStream(new byte[3]), map("size", 0));
          assertEquals("binary_source_refused", BinaryTest.refused(() -> new BinaryTest.H(
              sdk, write).put(source, null, null)).code);
          assertEquals(0, asked.get());
        });

        add.apply("a call given up on as its stream stalls ends at once", () -> {
          ProjectNameSDK sdk = via(new Scripted(ok));
          CountDownLatch never = new CountDownLatch(1);
          Object source = sdk.binary.stream(stalled(never), map("size", 0));
          endsAtOnce(never, (signal) -> new BinaryTest.H(sdk, write).put(source, null, signal));
          CountDownLatch bare = new CountDownLatch(1);
          endsAtOnce(bare, (signal) -> new BinaryTest.H(sdk, write).put(stalled(bare), null, signal));
        });

        add.apply("a stream longer than it declares gives no request the whole of that length", () -> {
          AtomicInteger got = new AtomicInteger();
          BiFunction<String, Map<String, Object>, Object> fetch = (url, def) -> {
            byte[] buf = new byte[8];
            try (InputStream body = (InputStream) def.get("body")) {
              for (int n; 0 <= (n = body.read(buf));) {
                got.addAndGet(n);
              }
            }
            catch (IOException err) {
              throw new java.io.UncheckedIOException(err);
            }
            return answer(200, map("content-type", "application/json"), "{}");
          };
          ProjectNameSDK sdk = at("http://api.test", Map.of(), map("system", map("fetch", fetch)));
          Object source = sdk.binary.stream(new java.io.SequenceInputStream(
              new ByteArrayInputStream(new byte[3]), new ByteArrayInputStream(new byte[2])),
              map("size", 3));
          assertEquals("binary_source_refused", BinaryTest.refused(() -> new BinaryTest.H(
              sdk, write).put(source, null, null)).code);
          assertTrue(got.get() < 3, got + " of the 3 bytes went");
        });

        add.apply("a source that fills one buffer again for each piece has every piece sent as it "
            + "was given", () -> {
              byte[] want = new byte[3000];
              for (int at = 0; at < want.length; at++) {
                want[at] = (byte) (1 + at / 1000);
              }
              for (Map<String, Object> opts : List.of(map("size", 3000), map())) {
                ByteArrayOutputStream got = new ByteArrayOutputStream();
                BiFunction<String, Map<String, Object>, Object> fetch = (url, def) -> {
                  try {
                    ((InputStream) def.get("body")).transferTo(got);
                  }
                  catch (IOException err) {
                    throw new java.io.UncheckedIOException(err);
                  }
                  return answer(200, map("content-type", "application/json"), "{}");
                };
                byte[] piece = new byte[1000];
                Iterator<Object> refill = new Iterator<>() {
                  private int given = 0;

                  @Override
                  public boolean hasNext() {
                    if (3 == this.given) {
                      Arrays.fill(piece, (byte) 0);
                    }
                    return this.given < 3;
                  }

                  @Override
                  public Object next() {
                    Arrays.fill(piece, (byte) ++this.given);
                    return piece;
                  }
                };
                ProjectNameSDK sdk = at("http://api.test", Map.of(), map("system", map("fetch", fetch)));
                new BinaryTest.H(sdk, write).put(sdk.binary.stream(refill, opts), null, null);
                assertArrayEquals(want, got.toByteArray());
              }
            });

        add.apply("H15: an upload answered early releases its stream source", () -> {
          Counted caller = new Counted(Integer.MAX_VALUE, 1024);
          // Answers without reading the body.
          BiFunction<String, Map<String, Object>, Object> unread = (url, def) ->
              answer(413, map("content-type", "application/json"), "{}");
          ProjectNameSDK quick = at("http://api.test", Map.of(), map("system", map("fetch",
              unread)));
          Object source = quick.binary.stream(caller);
          assertEquals(413, BinaryTest.refused(() -> new BinaryTest.H(quick, write).put(source,
              null, null)).status);
          assertTrue(caller.closed.get(), "the caller's stream was not closed");
        });

        add.apply("a read that lands after its call has ended is not reported", () -> {
          CountDownLatch asked = new CountDownLatch(1);
          CountDownLatch land = new CountDownLatch(1);
          InputStream held = new InputStream() {
            private int reads = 0;

            public int read() {
              throw new UnsupportedOperationException();
            }

            public int read(byte[] buf, int off, int len) throws IOException {
              if (2 == ++this.reads) {
                asked.countDown();
                await(land);
              }
              return Math.min(len, 1024);
            }
          };
          List<CompletableFuture<Void>> reading = new ArrayList<>();
          BiFunction<String, Map<String, Object>, Object> early = (url, def) -> {
            InputStream body = (InputStream) def.get("body");
            reading.add(CompletableFuture.runAsync(() -> {
              try {
                body.readNBytes(2048);
              }
              catch (IOException err) {
                // The call was over.
              }
            }));
            await(asked);
            return answer(413, map("content-type", "application/json"), "{}");
          };
          ProjectNameSDK sdk = at("http://api.test", Map.of(), map("system", map("fetch", early)));
          AtomicInteger reports = new AtomicInteger();
          Consumer<Map<String, Object>> progress = (p) -> reports.incrementAndGet();
          assertEquals(413, BinaryTest.refused(() -> new BinaryTest.H(sdk, write).put(
              sdk.binary.stream(held), null, map("progress", progress))).status);
          int during = reports.get();
          // Reports come at most ten a second.
          Thread.sleep(150);
          land.countDown();
          reading.get(0).get(30, TimeUnit.SECONDS);
          assertEquals("1, 1", during + ", " + reports.get());
        });

        add.apply("H19: a slow transport holds the upload back", () -> {
          AtomicInteger produced = new AtomicInteger();
          int[] seen = {-1};
          BiFunction<String, Map<String, Object>, Object> slow = (url, def) -> {
            try (InputStream body = (InputStream) def.get("body")) {
              byte[] buf = new byte[1024];
              body.readNBytes(buf, 0, 1024);
              body.readNBytes(buf, 0, 1024);
              seen[0] = produced.get();
            }
            catch (IOException err) {
              throw new RuntimeException(err);
            }
            return answer(413, map("content-type", "application/json"), "{}");
          };
          ProjectNameSDK sdk = at("http://api.test", Map.of(), map("system", map("fetch", slow)));
          Iterator<byte[]> endless = new Iterator<>() {
            public boolean hasNext() {
              return true;
            }

            public byte[] next() {
              produced.incrementAndGet();
              return new byte[1024];
            }
          };
          BinaryTest.refused(() -> new BinaryTest.H(sdk, write).put(sdk.binary.stream(endless),
              null, null));
          assertTrue(0 <= seen[0] && seen[0] <= 2 + 3, "produced " + seen[0] + " for 2 read");
        });
      }

      add.apply("H22 B10: a progress callback that throws never changes a put; info() has the "
          + "bytes sent", () -> {
            Consumer<Map<String, Object>> throwing = (p) -> {
              throw new IllegalStateException("CALLER-CALLBACK");
            };
            ProjectNameSDK sdk = via(new Scripted(ok));
            BinaryTest.H h = new BinaryTest.H(sdk, write);
            h.put(new byte[300], null, map("progress", throwing));
            assertEquals(300L, ((Number) h.info().get("size")).longValue());
            if (BinaryTest.has("stream")) {
              h.put(sdk.binary.stream(new ByteArrayInputStream(new byte[400]), map("size", 400)),
                  null, map("progress", throwing));
              assertEquals(400L, ((Number) h.info().get("size")).longValue());
            }
          });
    }

    if (multi != null) {
      add.apply("H21: a multipart create answered 302 is refused; a 303 is followed", () -> {
        Map<String, Object> field = ((List<Map<String, Object>>) BinaryTest.mapOf(multi.point(),
            "body").get("fields")).stream().filter((f) -> Boolean.TRUE.equals(f.get("binary")))
            .findFirst().orElseThrow();
        for (int status : new int[] {302, 301}) {
          Scripted s = new Scripted((u, d, n) -> "GET".equals(d.get("method"))
              ? answer(200, map("content-type", "application/json"), "{\"id\":\"p1\"}")
              : answer(status, map("location", "/elsewhere"), ""));
          ProjectNameSDK sdk = via(s);
          Map<String, Object> data = new LinkedHashMap<>(BinaryTest.params(multi.point()));
          data.putAll(select(multi));
          data.put((String) field.get("name"), sdk.binary.bytes(FILE));
          assertEquals("binary_redirect_refused", BinaryTest.refused(() -> entityCall(multi, sdk,
              data)).code, String.valueOf(status));
        }
        Scripted see = new Scripted((u, d, n) -> "GET".equals(d.get("method"))
            ? answer(200, map("content-type", "application/json"), "{\"id\":\"p1\"}")
            : answer(303, map("location", "/done"), ""));
        ProjectNameSDK sdk = via(see);
        Map<String, Object> data = new LinkedHashMap<>(BinaryTest.params(multi.point()));
        data.putAll(select(multi));
        data.put((String) field.get("name"), sdk.binary.bytes(FILE));
        entityCall(multi, sdk, data);
        List<Object> methods = new ArrayList<>();
        for (Map<String, Object> def : see.defs) {
          methods.add(def.get("method"));
        }
        assertEquals(List.of(String.valueOf(see.defs.get(0).get("method")), "GET"), methods);
      });
    }
    return out;
  }

  private static java.lang.ref.WeakReference<Object> transferred(ProjectNameSDK sdk,
      BinaryTest.Slot slot) throws Exception {
    BinaryTest.H h = new BinaryTest.H(sdk, slot);
    h.bytes(null, null);
    assertNotNull(h.info());
    return new java.lang.ref.WeakReference<>(h.ent);
  }

  private static void saveIntoTable(BinaryTest.Slot read, String[][] table) throws Exception {
    for (String[] row : table) {
      Path dir = BinaryTest.tmpdir();
      Scripted s = new Scripted((u, d, n) -> answer(200, typed(read, "content-disposition",
          row[0]), FILE));
      if (row[1] == null) {
        assertEquals("binary_path_refused", BinaryTest.refused(() -> new BinaryTest.H(via(s), read)
            .saveInto(dir.toString(), null)).code, row[0]);
      }
      else {
        new BinaryTest.H(via(s), read).saveInto(dir.toString(), null);
        assertEquals(List.of(row[1]), BinaryTest.listing(dir), row[0]);
      }
    }
  }

  // --- the transport block ---------------------------------------------------

  private static final int BIG = 1048576;
  private static final int CUT = 200000;

  private static final byte[] WHOLE = new byte[BIG];

  static {
    for (int i = 0; i < BIG; i++) {
      WHOLE[i] = (byte) ((i * 13 + 5) & 255);
    }
  }

  // The first byte each request to the early listener asked for, "" for none.
  private static final List<String> ASKED = Collections.synchronizedList(new ArrayList<>());

  // A raw listener, which answers each connection on a thread of its own.
  private static String rawBase(Consumer<Socket> answer) throws Exception {
    ServerSocket server = new ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"));
    OPEN.add(server);
    Thread accept = new Thread(() -> {
      while (!server.isClosed()) {
        try {
          Socket socket = server.accept();
          new Thread(() -> answer.accept(socket)).start();
        }
        catch (IOException err) {
          return;
        }
      }
    });
    accept.setDaemon(true);
    accept.start();
    return "http://127.0.0.1:" + server.getLocalPort();
  }

  private static String earlyBase(String media) throws Exception {
    return rawBase((socket) -> early(socket, media));
  }

  private static String headOf(Socket socket) throws IOException {
    InputStream in = socket.getInputStream();
    StringBuilder head = new StringBuilder();
    while (!head.toString().endsWith("\r\n\r\n")) {
      int b = in.read();
      if (b < 0) {
        throw new IOException("the client went first");
      }
      head.append((char) b);
    }
    return head.toString();
  }

  // Answers an upload without reading it, and closes: 200 below /done, else 413.
  private static void unread(Socket socket) {
    try (Socket one = socket) {
      String said = headOf(one).contains(" /done/") ? "200 OK" : "413 Content Too Large";
      one.getOutputStream().write(("HTTP/1.1 " + said + "\r\ncontent-type: application/json"
          + "\r\ncontent-length: 2\r\n\r\n{}").getBytes(StandardCharsets.ISO_8859_1));
      one.shutdownOutput();
      Thread.sleep(300);
    }
    catch (Exception err) {
      // The client went first.
    }
  }

  // Takes each request whole, and answers those below /late/ after two seconds.
  private static void slow(Socket socket, Map<String, String> sent) {
    try (Socket one = socket) {
      String head = headOf(one);
      InputStream in = one.getInputStream();
      java.util.regex.Matcher length = java.util.regex.Pattern.compile(
          "\r\ncontent-length: *(\\d+)", java.util.regex.Pattern.CASE_INSENSITIVE).matcher(head);
      byte[] body = in.readNBytes(length.find() ? Integer.parseInt(length.group(1)) : 0);
      java.util.regex.Matcher late = java.util.regex.Pattern.compile(" /late/(\\w+)").matcher(head);
      if (!late.find()) {
        in.transferTo(OutputStream.nullOutputStream());
        return;
      }
      sent.put(late.group(1), BinaryTest.sha("sha-256", body));
      Thread.sleep(2000);
      one.getOutputStream().write(("HTTP/1.1 200 OK\r\ncontent-type: application/json"
          + "\r\nconnection: close\r\ncontent-length: 2\r\n\r\n{}")
          .getBytes(StandardCharsets.ISO_8859_1));
    }
    catch (Exception err) {
      // The client went first.
    }
  }

  // Reads what comes, and never says a word.
  private static void mute(Socket socket) {
    try (Socket one = socket) {
      one.getInputStream().transferTo(OutputStream.nullOutputStream());
    }
    catch (IOException err) {
      // The client went first.
    }
  }

  // Declares a whole file, sends part of it, and closes; a range is answered whole, as
  // a 206.
  private static void early(Socket socket, String media) {
    try (Socket one = socket) {
      String head = headOf(one);
      java.util.regex.Matcher range = java.util.regex.Pattern.compile(
          "\r\nrange: *bytes=(\\d+)-", java.util.regex.Pattern.CASE_INSENSITIVE).matcher(head);
      boolean ranged = range.find();
      ASKED.add(ranged ? range.group(1) : "");
      int start = ranged ? Integer.parseInt(range.group(1)) : 0;
      OutputStream out = one.getOutputStream();
      out.write(((ranged ? "HTTP/1.1 206 Partial Content" : "HTTP/1.1 200 OK")
          + "\r\ncontent-type: " + media + "\r\ncontent-length: " + (BIG - start)
          + "\r\netag: \"e1\"\r\naccept-ranges: bytes\r\nrepr-digest: "
          + BinaryTest.sha("sha-256", WHOLE)
          + (ranged ? "\r\ncontent-range: bytes " + start + "-" + (BIG - 1) + "/" + BIG : "")
          + "\r\nconnection: close\r\n\r\n").getBytes(StandardCharsets.ISO_8859_1));
      out.write(WHOLE, start, ranged ? BIG - start : CUT);
      out.flush();
    }
    catch (Exception err) {
      // The client went first.
    }
  }

  private static byte[] packed(byte[] data) throws IOException {
    ByteArrayOutputStream out = new ByteArrayOutputStream();
    try (OutputStream pack = new GZIPOutputStream(out)) {
      pack.write(data);
    }
    return out.toByteArray();
  }

  private static byte[] whole(String status, String headers, byte[] body) throws IOException {
    ByteArrayOutputStream out = new ByteArrayOutputStream();
    out.write(("HTTP/1.1 " + status + "\r\nconnection: close\r\ncontent-type: " + headers
        + "\r\n\r\n").getBytes(StandardCharsets.ISO_8859_1));
    out.write(body);
    return out.toByteArray();
  }

  // Answers by the start of the path, each answer at once; what states no length has no
  // end either.
  private static String whyBase(String media) throws Exception {
    String json = "application/json";
    byte[] small = packed(WHY);
    String gzip = json + "\r\ncontent-encoding: gzip\r\ncontent-length: ";
    Map<String, byte[]> says = Map.of(
        "open", whole("403 Forbidden", json, WHY),
        "part", whole("403 Forbidden", json, Arrays.copyOf(WHY, 9)),
        "cut", whole("403 Forbidden", json + "\r\ncontent-length: 99", WHY),
        "coded", whole("403 Forbidden", gzip + small.length, small),
        "false", whole("403 Forbidden", gzip + WHY.length, WHY),
        "moved", whole("302 Found", json + "\r\nlocation: /file", WHY),
        "file", whole("200 OK", media + "\r\ncontent-length: 4", Arrays.copyOf(FILE, 4)));
    return rawBase((socket) -> {
      try (Socket one = socket) {
        String kind = headOf(one).split("[ /]+")[1];
        one.getOutputStream().write(says.get(kind));
        if (!"cut".equals(kind)) {
          mute(one);
        }
      }
      catch (IOException err) {
        // The client went first.
      }
    });
  }

  // Reads what is refused with 403, and gives the body that the error holds.
  private static Object turned(ProjectNameSDK sdk, BinaryTest.Slot read,
      Map<String, Object> ctrl) throws Exception {
    SdkError err = BinaryTest.refused(() -> new BinaryTest.H(sdk, read).bytes(null, ctrl));
    assertEquals("request_status", err.code, err.getMessage());
    assertEquals(403, err.status);
    return ((Map<String, Object>) err.result).get("body");
  }

  // A listener that answers every request 503: `coded` names the body as gzip, and
  // any other body never ends.
  private static String refusalBase(byte[] body, boolean coded) throws Exception {
    CountDownLatch release = new CountDownLatch(1);
    HttpServer server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
    server.setExecutor(Executors.newCachedThreadPool());
    server.createContext("/", (ex) -> {
      ex.getRequestBody().readAllBytes();
      ex.getResponseHeaders().set("content-type", "text/plain");
      if (coded) {
        ex.getResponseHeaders().set("content-encoding", "gzip");
      }
      ex.sendResponseHeaders(503, coded ? body.length : 0);
      OutputStream os = ex.getResponseBody();
      os.write(body);
      os.flush();
      if (!coded) {
        await(release);
      }
      ex.close();
    });
    server.start();
    OPEN.add(() -> {
      release.countDown();
      server.stop(0);
    });
    return "http://127.0.0.1:" + server.getAddress().getPort();
  }

  // A listener that sends a whole file at once.
  private static String floodBase(String media) throws Exception {
    HttpServer server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
    server.setExecutor(Executors.newCachedThreadPool());
    server.createContext("/", (ex) -> {
      ex.getRequestBody().readAllBytes();
      ex.getResponseHeaders().set("content-type", media);
      ex.sendResponseHeaders(200, CUT);
      try (OutputStream os = ex.getResponseBody()) {
        os.write(new byte[CUT]);
      }
    });
    server.start();
    OPEN.add(() -> server.stop(0));
    return "http://127.0.0.1:" + server.getAddress().getPort();
  }

  // The runs at once, each on a thread of its own; the first failure is the case's.
  private static void together(BinaryTest.Run... runs) throws Exception {
    java.util.concurrent.ExecutorService pool = Executors.newFixedThreadPool(runs.length);
    try {
      List<java.util.concurrent.Future<Object>> all = new ArrayList<>();
      for (BinaryTest.Run run : runs) {
        all.add(pool.submit(() -> {
          run.run();
          return null;
        }));
      }
      for (java.util.concurrent.Future<Object> one : all) {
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

  // An exception that reaches no caller fails the case.
  private static void contained(BinaryTest.Run run) throws Exception {
    List<Throwable> seen = Collections.synchronizedList(new ArrayList<>());
    Thread.UncaughtExceptionHandler before = Thread.getDefaultUncaughtExceptionHandler();
    Thread.setDefaultUncaughtExceptionHandler((t, e) -> seen.add(e));
    try {
      run.run();
      Thread.sleep(50);
    }
    finally {
      Thread.setDefaultUncaughtExceptionHandler(before);
    }
    assertEquals(List.of(), seen, "an exception reached no caller");
  }

  // Runs a transfer that is to end by this limit of its own.
  private static void lapses(String kind, long ms, BinaryTest.Run run) throws Exception {
    SdkError err = BinaryTest.refused(run);
    assertEquals("timeout", err.code, err.getMessage());
    assertEquals(map("kind", kind, "ms", ms), err.timeout);
  }

  static List<BinaryTest.Case> transport() {
    Map<String, List<BinaryTest.Slot>> found = BinaryTest.slots();
    BinaryTest.Slot read = found.get("read").isEmpty() ? null : found.get("read").get(0);
    BinaryTest.Slot write = found.get("write").isEmpty() ? null : found.get("write").get(0);
    // Takes a file of any size at its own endpoint, by no link.
    BinaryTest.Slot own = found.get("write").stream().filter((w) -> !LinkSupport.linked(w))
        .findFirst().orElse(null);
    BinaryTest.Slot multi = found.get("multipart").isEmpty() ? null
        : found.get("multipart").get(0);
    List<BinaryTest.Case> out = new ArrayList<>();
    BiFunction<String, BinaryTest.Run, BinaryTest.Case> add = (name, run) -> {
      BinaryTest.Case kase = new BinaryTest.Case(name, run);
      out.add(kase);
      return kase;
    };

    if (read != null) {
      if (BinaryTest.has("stream")) {
        add.apply("H23: a body closed early under a slow reader fails the call, not the process",
            () -> contained(() -> {
              ProjectNameSDK sdk = at(earlyBase(media(read)), Map.of(), Map.of());
              long[] took = {0};
              SdkError err = BinaryTest.refused(() -> new BinaryTest.H(sdk, read).pipe(
                  (Consumer<byte[]>) (chunk) -> {
                    took[0] += chunk.length;
                    try {
                      Thread.sleep(15);
                    }
                    catch (InterruptedException e) {
                      Thread.currentThread().interrupt();
                    }
                  }));
              assertEquals("binary_truncated", err.code, err.getMessage());
              assertTrue(took[0] < BIG, "took " + took[0]);
            }));
      }

      if (BinaryTest.has("fs")) {
        add.apply("H23: a body closed early fails a save and leaves nothing behind",
            () -> contained(() -> {
              Path dir = BinaryTest.tmpdir();
              ProjectNameSDK sdk = at(earlyBase(media(read)), map("attempts", 1), Map.of());
              SdkError err = BinaryTest.refused(() -> new BinaryTest.H(sdk, read).save(
                  dir.resolve("early.bin").toString(), null, null));
              assertEquals("binary_truncated", err.code, err.getMessage());
              assertEquals(List.of(), BinaryTest.listing(dir));
            }));
      }

      if (BinaryTest.has("fs") && BinaryTest.has("resume")) {
        add.apply("H23: a body closed early is asked again from where it stopped, and completes",
            () -> contained(() -> {
              ASKED.clear();
              Path file = BinaryTest.tmpdir().resolve("resumed.bin");
              ProjectNameSDK sdk = at(earlyBase(media(read)), Map.of(), Map.of());
              new BinaryTest.H(sdk, read).save(file.toString(), null, null);
              assertEquals(2, ASKED.size(), String.valueOf(ASKED));
              assertEquals("", ASKED.get(0));
              assertTrue(0 < Long.parseLong(ASKED.get(1)) && Long.parseLong(ASKED.get(1)) <= CUT,
                  String.valueOf(ASKED));
              assertEquals(BinaryTest.sha("sha-256", WHOLE),
                  BinaryTest.sha("sha-256", Files.readAllBytes(file)));
            }));
      }

      if (featured("netsim")) {
        add.apply("H38: a simulated body fault touches a transfer and nothing else", () -> {
          Scripted s = new Scripted((u, d, n) -> {
            if (!u.endsWith("/json")) {
              return answer(200, typed(read), FILE);
            }
            String body = "{\"name\":\"whole\"}";
            Map<String, Object> json = answer(200, map("content-type", "application/json"), body);
            json.put("json", (Supplier<Object>) () -> Json.parse(body));
            return json;
          });
          ProjectNameSDK sdk = at("http://api.test", Map.of(), map("system", map("fetch", s.fetch),
              "feature", map("netsim", map("active", true, "body", map(
                  "cut", map("after", 10), "corrupt", map("at", 2))))));
          Map<String, Object> res = sdk.direct(map("path", "json"));
          assertEquals(true, res.get("ok"), String.valueOf(res));
          assertEquals(map("name", "whole"), res.get("data"));
          BinaryTest.H h = new BinaryTest.H(sdk, read);
          assertEquals("binary_truncated", BinaryTest.refused(() -> h.bytes(null, null)).code);
          assertArrayEquals(FILE, h.bytes(null, null));
        });
      }

      add.apply("H28: a suffix range is answered whole, or refused", () -> {
        Scripted shortOf = new Scripted((u, d, n) -> answer(206, typed(read, "content-range",
            "bytes 998-999/1000", "content-length", "2"), Arrays.copyOf(FILE, 2)));
        assertEquals("binary_truncated", BinaryTest.refused(() -> new BinaryTest.H(via(shortOf),
            read).bytes(map("range", map("last", 100)), null)).code);
        Scripted whole = new Scripted((u, d, n) -> answer(206, typed(read, "content-range",
            "bytes 0-69/70", "content-length", "70"), Arrays.copyOf(FILE, 70)));
        assertArrayEquals(Arrays.copyOf(FILE, 70), new BinaryTest.H(via(whole), read).bytes(
            map("range", map("last", 100)), null));
      });

      if (BinaryTest.has("stream")) {
        // Each reader waits once, half as long again as the limit; the readers
        // run side by side.
        add.apply("H30: the idle limit times the network, not a reader that waits", () -> {
          String base = floodBase(media(read));
          Map<String, Object> opts = map("idle", 1000);
          long wait = 1500;
          together(() -> {
            InputStream reader = new BinaryTest.H(at(base, opts, Map.of()), read).stream(null,
                null);
            byte[] buf = new byte[65536];
            int got = 0;
            for (int n = reader.read(buf); 0 <= n; n = reader.read(buf)) {
              if (0 == got) {
                Thread.sleep(wait);
              }
              got += n;
            }
            assertEquals(CUT, got);
          }, () -> {
            long[] piped = {0};
            new BinaryTest.H(at(base, opts, Map.of()), read).pipe((Consumer<byte[]>) (chunk) -> {
              if (0 == piped[0]) {
                try {
                  Thread.sleep(wait);
                }
                catch (InterruptedException e) {
                  Thread.currentThread().interrupt();
                }
              }
              piped[0] += chunk.length;
            });
            assertEquals(CUT, piped[0]);
          }, () -> {
            InputStream unread = new BinaryTest.H(at(base, opts, Map.of()), read).stream(null,
                null);
            Thread.sleep(wait);
            assertEquals(CUT, readAll(unread).length);
          });
        });
      }

      add.apply("a transfer past a limit of its own says which in its error's timeout", () -> {
        ProjectNameSDK sdk = at(stallBase(media(read)), map("idle", 150), Map.of());
        SdkError err = BinaryTest.refused(() -> new BinaryTest.H(sdk, read).bytes(null, null));
        assertEquals("timeout", err.code, err.getMessage());
        assertEquals(map("kind", "idle", "ms", 150L), err.timeout);
      });

      add.apply("coded refusal: an error answer keeps its status, compressed or without an end", () -> {
        StringBuilder said = new StringBuilder("refused: ");
        new java.util.Random(7).ints(150000, 'a', 'z' + 1).forEach((c) -> said.append((char) c));
        byte[] whole = packed(said.toString().getBytes(StandardCharsets.UTF_8));
        assertTrue(65536 < whole.length, "packed to " + whole.length);
        String start = said.substring(0, 65536);
        Map<byte[], String> bodies = new LinkedHashMap<>();
        bodies.put(whole, start);
        bodies.put("plain text".getBytes(StandardCharsets.UTF_8), "");
        bodies.put(start.getBytes(StandardCharsets.UTF_8), start);
        for (Map.Entry<byte[], String> one : bodies.entrySet()) {
          String far = refusalBase(one.getKey(), 65536 != one.getKey().length);
          ProjectNameSDK sdk = at(far, map("idle", 2000), Map.of());
          SdkError err = BinaryTest.refused(() -> new BinaryTest.H(sdk, read).bytes(null, null));
          assertEquals(503, err.status);
          assertEquals("request_status", err.code);

          Context ctx = sdk.getUtility().makeContext.apply(map("opname", "load"), sdk.getRootCtx());
          ctx.point = read.point();
          Map<String, Object> res = (Map<String, Object>) sdk.getUtility().fetcher.fetch(ctx,
              far + "/file", map("method", "GET"));
          assertEquals(one.getValue(), ResultBody.boundedText(new Response(res), 65536));
        }
      });

      add.apply("a refusal keeps its status and a redirect is followed, whatever becomes of their text",
          () -> {
            String far = whyBase(media(read));
            Map<String, Object> held = map("why", "held");
            for (String kind : List.of("open", "cut", "coded", "part", "false")) {
              assertEquals(List.of("part", "false").contains(kind) ? null : held, turned(at(
                  far + "/" + kind, map("connect", 1000, "idle", 1000), Map.of()), read, null), kind);
            }
            InputStream broken = new SequenceInputStream(new ByteArrayInputStream(WHY),
                new InputStream() {
                  @Override
                  public int read() throws IOException {
                    throw new IOException("cut");
                  }
                });
            assertEquals(held, turned(via(new Scripted((u, d, n) -> answer(403, map("content-type",
                "application/json"), broken))), read, null), "a supplied fetch");

            // The caller gives up once the status has come.
            Map<String, Object> patient = map("connect", 20000, "idle", 20000);
            CompletableFuture<Void> signal = new CompletableFuture<>();
            turned(FarSite.hooked(at(far + "/open", patient, Map.of()), (stage, ctx) -> {
              if ("PreResponse".equals(stage)) {
                signal.complete(null);
              }
            }), read, map("signal", signal));

            long began = System.nanoTime();
            assertArrayEquals(Arrays.copyOf(FILE, 4), new BinaryTest.H(at(far + "/moved", patient,
                Map.of()), read).bytes(null, null));
            assertTrue(System.nanoTime() - began < 10_000_000_000L, "it waited for the redirect's text");
          });

      add.apply("a file that is not ready is asked for again by the same request, and no cache "
          + "keeps that answer", () -> {
            for (List<String> on : List.of(List.<String>of(), List.of("cache"))) {
              if (!on.stream().allMatch(BinaryHardening::featured)) {
                continue;
              }
              List<Object> asked = new ArrayList<>();
              Scripted s = new Scripted((u, d, n) -> {
                asked.add(List.of(u, d.get("method"), new LinkedHashMap<>(BinaryTest.mapOf(d,
                    "headers"))));
                return n > 2 ? answer(200, typed(read), FILE) : answer(202, map("content-type",
                    "application/json", "retry-after", "0"), "{}");
              });
              Map<String, Object> features = map();
              on.forEach((name) -> features.put(name, map("active", true)));
              assertArrayEquals(FILE, new BinaryTest.H(at("http://api.test", Map.of(), map("system",
                  map("fetch", s.fetch), "feature", features)), read).bytes(null, null));
              assertEquals(List.of(3, 1L), List.of(asked.size(), asked.stream().distinct().count()));
            }
          });

      add.apply("A11: a redirect's body is released, followed or refused", () -> {
        List<String> released = Collections.synchronizedList(new ArrayList<>());
        java.util.function.Function<String, InputStream> body = (name) -> new ByteArrayInputStream(
            new byte[1]) {
          @Override
          public void close() {
            released.add(name);
          }
        };
        Scripted hop = new Scripted((u, d, n) -> u.endsWith("/g") ? answer(200, typed(read), FILE)
            : answer(302, map("location", "/g"), body.apply("hop")));
        assertArrayEquals(FILE, new BinaryTest.H(via(hop), read).bytes(null, null));
        Scripted away = new Scripted((u, d, n) -> answer(302, map("location",
            "http://elsewhere.test/f"), body.apply("away")));
        assertEquals("binary_redirect_refused", BinaryTest.refused(() -> new BinaryTest.H(
            via(away), read).bytes(null, null)).code);
        assertEquals(List.of("hop", "away"), released);
      });
    }

    if (multi != null) {
      add.apply("H34: a multipart create answered 307 or 308 follows by the upload rule, or fails",
          () -> {
            Map<String, Object> field = ((List<Map<String, Object>>) BinaryTest.mapOf(
                multi.point(), "body").get("fields")).stream()
                .filter((f) -> Boolean.TRUE.equals(f.get("binary"))).findFirst().orElseThrow();
            redirected(multi, (sdk, source) -> {
              Map<String, Object> data = new LinkedHashMap<>(BinaryTest.params(multi.point()));
              data.putAll(select(multi));
              data.put((String) field.get("name"), source);
              return data;
            });
          });
    }

    if (write != null) {
      add.apply("H34: a plain operation sending a file as $body follows a 307 or 308 by the "
          + "upload rule, or fails", () -> redirected(write, (sdk, source) -> {
            Map<String, Object> data = new LinkedHashMap<>(BinaryTest.params(write.point()));
            data.putAll(select(write));
            data.put("$body", source);
            return data;
          }));
    }

    if (own != null) {
      add.apply("an upload answered before it was read whole ends with that answer", () -> {
        // More than the sockets take at once.
        byte[] large = new byte[1 << 24];
        String base = rawBase(BinaryHardening::unread);
        for (int status : new int[] {413, 200}) {
          for (Map<String, Object> opts : BinaryTest.has("stream")
              ? Arrays.asList(null, map("size", large.length), map())
              : Collections.<Map<String, Object>>singletonList(null)) {
            ProjectNameSDK sdk = at(base + (200 == status ? "/done" : ""), map(), map());
            int got = 200;
            try {
              new BinaryTest.H(sdk, own).put(opts == null ? large
                  : sdk.binary.stream(new ByteArrayInputStream(large), opts), null, null);
            }
            catch (SdkError err) {
              got = err.status;
            }
            // Elsewhere than on Linux a reset can take the answer with it before it is read.
            assertTrue(status == got || (-1 == got
                && !System.getProperty("os.name").startsWith("Linux")), opts + " " + got);
          }
        }
      });

      add.apply("an upload from memory runs on past the connect limit while it moves", () -> {
        Map<String, String> sent = new java.util.concurrent.ConcurrentHashMap<>();
        String base = rawBase((socket) -> slow(socket, sent));
        Map<String, Object> forms = map("bytes", Arrays.copyOf(WHOLE, CUT),
            "text", "line\n".repeat(CUT / 5));
        together(forms.entrySet().stream().map((form) -> (BinaryTest.Run) () -> {
          Object source = form.getValue();
          new BinaryTest.H(at(base + "/late/" + form.getKey(), map("connect", 1000, "idle", 20000),
              map()), own).put(source, null, null);
          assertEquals(BinaryTest.sha("sha-256", source instanceof byte[] ? (byte[]) source
              : ((String) source).getBytes(StandardCharsets.UTF_8)), sent.get(form.getKey()));
          ProjectNameSDK never = at(base + "/never", map("connect", 20000, "idle", 300), map());
          lapses("idle", 300, () -> new BinaryTest.H(never, own).put(source, null, null));
        }).toArray(BinaryTest.Run[]::new));
      });

      add.apply("an upload from memory ends with its caller's signal", () -> {
        byte[] large = new byte[1 << 24];
        CompletableFuture<Void> signal = new CompletableFuture<>();
        CompletableFuture<Integer> took = new CompletableFuture<>();
        // Reads bit by bit, and has the call given up on by the first of them.
        String base = rawBase((socket) -> {
          int all = 0;
          byte[] buf = new byte[1 << 16];
          try (Socket one = socket) {
            for (int n; 0 < (n = one.getInputStream().read(buf)); Thread.sleep(10)) {
              all += n;
              signal.complete(null);
            }
          }
          catch (Exception err) {
            // The client went first.
          }
          took.complete(all);
        });
        BinaryTest.H h = new BinaryTest.H(at(base, map("connect", 20000, "idle", 20000), map()),
            own);
        SdkError err = BinaryTest.refused(() -> h.put(large, null, map("signal", signal)));
        assertEquals("request_aborted", err.code, err.getMessage());
        int all = took.get(20, TimeUnit.SECONDS);
        assertTrue(all < large.length, all + " bytes arrived");
      });

      add.apply("a connection that is never made ends at the connect limit", () -> {
        String base = rawBase(BinaryHardening::mute).replace("http:", "https:");
        for (List<String> on : List.of(List.<String>of(), List.of("timeout"),
            List.of("retry", "timeout"))) {
          if (!on.stream().allMatch(BinaryHardening::featured)) {
            continue;
          }
          // A project can have retry on, which would send a stream again.
          Map<String, Object> features = featured("retry") ? map("retry", map("active", false))
              : map();
          on.forEach((name) -> features.put(name, map("active", true)));
          ProjectNameSDK sdk = at(base, map("connect", 300, "idle", 20000),
              map("feature", features));
          List<Object> forms = new ArrayList<>(List.of(FILE));
          if (BinaryTest.has("stream")) {
            forms.add(sdk.binary.stream(new ByteArrayInputStream(FILE), map("size", FILE.length)));
          }
          for (Object form : forms) {
            lapses("connect", 300, () -> new BinaryTest.H(sdk, own).put(form, null, null));
          }
        }
      });

      add.apply("a supplied fetch has the time that an upload from memory may take", () -> {
        Scripted late = new Scripted((u, d, n) -> {
          Thread.sleep(400);
          return answer(200, map("content-type", "application/json"), "{\"id\":\"p1\"}");
        });
        for (int idle : new int[] {20000, 0}) {
          new BinaryTest.H(via(late, map("connect", 100, "idle", idle)), own)
              .put(FILE, null, null);
        }
        Scripted never = new Scripted((u, d, n) -> {
          Thread.sleep(20000);
          return null;
        });
        lapses("idle", 200, () -> new BinaryTest.H(via(never, map("connect", 100, "idle", 200)),
            own).put(FILE, null, null));
        if (read != null) {
          lapses("connect", 100, () -> new BinaryTest.H(via(never,
              map("connect", 100, "idle", 20000)), read).bytes(null, null));
        }
      });

      add.apply("a call that a limit ends lets its connection go, with a signal or without", () -> {
        for (Object signal : Arrays.asList(null,
            new java.util.concurrent.CompletableFuture<Object>())) {
          CountDownLatch gone = new CountDownLatch(1);
          String base = rawBase((socket) -> {
            mute(socket);
            gone.countDown();
          });
          ProjectNameSDK sdk = at(base, map("connect", 300, "idle", 300), map());
          lapses("idle", 300, () -> new BinaryTest.H(sdk, own).put(FILE, null,
              map("signal", signal)));
          assertTrue(gone.await(20, java.util.concurrent.TimeUnit.SECONDS),
              "its connection is held, signal " + signal);
        }
      });
    }
    return out;
  }

  // A request that carries a file follows a 307 or 308 by the upload rule,
  // or fails; the redirect is never its answer.
  private static void redirected(BinaryTest.Slot slot,
      BiFunction<ProjectNameSDK, Object, Map<String, Object>> data) throws Exception {
    for (int status : new int[] {307, 308}) {
      Scripted near = new Scripted((u, d, n) -> u.endsWith("/moved")
          ? answer(200, map("content-type", "application/json"), "{\"id\":\"p1\"}")
          : answer(status, map("location", "/moved"), ""));
      ProjectNameSDK sdk = via(near);
      Object source;
      if (BinaryTest.has("fs")) {
        Path dir = BinaryTest.tmpdir();
        Files.write(dir.resolve("up.bin"), FILE);
        source = sdk.binary.path(dir.resolve("up.bin").toString());
      }
      else {
        source = sdk.binary.bytes(FILE);
      }
      entityCall(slot, sdk, data.apply(sdk, source));
      assertEquals(2, near.calls(), String.valueOf(status));
      assertTrue(near.urls.get(1).endsWith("/moved"), near.urls.get(1));
      assertEquals(near.sizes.get(0), near.sizes.get(1), String.valueOf(status));
      assertTrue(FILE.length <= near.sizes.get(1), String.valueOf(status));

      for (String location : new String[] {"https://elsewhere.test/moved", null}) {
        Scripted far = new Scripted((u, d, n) -> answer(status, location == null ? map()
            : map("location", location), ""));
        ProjectNameSDK other = via(far);
        SdkError err = BinaryTest.refused(() -> entityCall(slot, other,
            data.apply(other, other.binary.bytes(FILE))));
        assertEquals("binary_redirect_refused", err.code, status + " " + location);
        assertEquals(1, far.calls());
      }
    }
  }
}

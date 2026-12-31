package JAVAPACKAGE.sdktest;

// A broken save() resumed: against a raw listener that cuts its answers,
// ignores ranges, changes the file between attempts or answers a resume with
// another version; and against the test feature's store and its simulated
// body faults. Run by BinaryTest, which prints the block's counted line.

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.IOException;
import java.io.InputStream;
import java.io.InterruptedIOException;
import java.io.OutputStream;
import java.lang.reflect.Field;
import java.lang.reflect.InvocationHandler;
import java.lang.reflect.Proxy;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.ByteBuffer;
import java.nio.channels.FileChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.function.BiConsumer;
import java.util.function.BiFunction;
import java.util.function.Consumer;
import java.util.function.IntConsumer;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

import JAVAPACKAGE.core.ProjectNameSDK;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.feature.BinaryFeature;
import JAVAPACKAGE.utility.struct.Struct;

@SuppressWarnings({"unchecked"})
final class BinaryResume {

  // Cases run and failed.
  static final int[] TALLY = {0, 0};

  private static final int SIZE = 70000;

  // What the listener does with the next request: each answer in turn sends
  // that many bytes of its body from the cuts and then closes the socket.
  private static final List<Integer> CUTS = Collections.synchronizedList(new ArrayList<>());
  private static volatile int version = 1;
  private static volatile boolean weak = false;
  private static volatile boolean norange = false;
  private static volatile boolean lie = false;
  private static volatile int retagAfter = -1;
  // A 200 with no length; a 206 whose range and body end that many bytes
  // early; a 206 of total * whose body is that many bytes short, once; no
  // digest of the whole file.
  private static volatile boolean unsized = false;
  private static volatile int shortRange = 0;
  private static volatile int starShort = -1;
  private static volatile boolean nodigest = false;
  private static final List<Map<String, String>> GETS =
      Collections.synchronizedList(new ArrayList<>());

  private static ServerSocket server;
  private static String base = "";
  private static String media = "application/octet-stream";

  private BinaryResume() {}

  static byte[] version(int v) {
    byte[] buf = new byte[SIZE];
    for (int i = 0; i < SIZE; i++) {
      buf[i] = (byte) ((i * 7 + v * 31) & 255);
    }
    return buf;
  }

  private static String tag(int v) {
    return (weak ? "W/" : "") + "\"r" + v + "\"";
  }

  static void reset() {
    CUTS.clear();
    GETS.clear();
    version = 1;
    weak = false;
    norange = false;
    lie = false;
    retagAfter = -1;
    unsized = false;
    shortRange = 0;
    starShort = -1;
    nodigest = false;
  }

  private static synchronized String listen() throws IOException {
    if (server != null) {
      return base;
    }
    server = new ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"));
    Thread accept = new Thread(() -> {
      while (!server.isClosed()) {
        try {
          Socket socket = server.accept();
          Thread one = new Thread(() -> serve(socket));
          one.setDaemon(true);
          one.start();
        }
        catch (IOException err) {
          return;
        }
      }
    });
    accept.setDaemon(true);
    accept.start();
    base = "http://127.0.0.1:" + server.getLocalPort();
    return base;
  }

  static void close() {
    try {
      if (server != null) {
        server.close();
      }
    }
    catch (IOException err) {
      // Closed as far as it can be.
    }
  }

  private static void serve(Socket socket) {
    try (Socket one = socket) {
      InputStream in = one.getInputStream();
      StringBuilder head = new StringBuilder();
      while (!head.toString().endsWith("\r\n\r\n")) {
        int b = in.read();
        if (b < 0) {
          return;
        }
        head.append((char) b);
      }
      Map<String, String> headers = new LinkedHashMap<>();
      for (String line : head.toString().split("\r\n")) {
        int colon = line.indexOf(':');
        if (0 < colon) {
          headers.put(line.substring(0, colon).trim().toLowerCase(Locale.ROOT), line.substring(colon + 1)
              .trim());
        }
      }
      int count;
      synchronized (GETS) {
        GETS.add(headers);
        count = GETS.size();
      }
      if (0 <= retagAfter && retagAfter < count) {
        version = 2;
      }
      int v = version;
      byte[] body = version(v);
      List<String> lines = new ArrayList<>();
      lines.add("content-type: " + media);
      lines.add("etag: " + tag(v));
      lines.add("accept-ranges: bytes");
      if (!nodigest) {
        lines.add("repr-digest: " + BinaryTest.sha("sha-256", body));
      }
      Matcher range = Pattern.compile("^bytes=(\\d+)-(\\d*)$")
          .matcher(headers.getOrDefault("range", ""));
      String ifRange = headers.get("if-range");
      boolean honour = range.matches() && !norange && (ifRange == null || ifRange.equals(tag(v)));
      String status = "200 OK";
      byte[] part = body;
      boolean star = false;
      if (honour || (lie && range.matches())) {
        int start = Integer.parseInt(range.group(1));
        int end = (range.group(2).isEmpty() ? SIZE - 1 : Integer.parseInt(range.group(2)))
            - shortRange;
        part = Arrays.copyOfRange(body, start, end + 1);
        status = "206 Partial Content";
        star = 0 <= starShort;
        lines.add("content-range: bytes " + start + "-" + end + "/" + (star ? "*" : SIZE));
        if (star) {
          part = Arrays.copyOf(part, part.length - starShort);
          starShort = -1;
        }
      }
      // Without a length the body is chunked, so a cut is not a clean end.
      boolean chunked = star || (unsized && status.startsWith("200"));
      lines.add(chunked ? "transfer-encoding: chunked" : "content-length: " + part.length);
      lines.add("connection: close");
      // Taken before anything is answered: once the client has the headers,
      // the next case may have set its own.
      Integer cut = CUTS.isEmpty() ? null : CUTS.remove(0);
      OutputStream out = one.getOutputStream();
      out.write(("HTTP/1.1 " + status + "\r\n" + String.join("\r\n", lines) + "\r\n\r\n")
          .getBytes(StandardCharsets.ISO_8859_1));
      int sent = cut == null ? part.length : Math.min(cut, part.length);
      if (chunked) {
        out.write((Integer.toHexString(sent) + "\r\n").getBytes(StandardCharsets.ISO_8859_1));
        out.write(part, 0, sent);
        out.write((cut == null ? "\r\n0\r\n\r\n" : "\r\n")
            .getBytes(StandardCharsets.ISO_8859_1));
      }
      else {
        out.write(part, 0, sent);
      }
      out.flush();
      if (cut != null) {
        Thread.sleep(20);
      }
    }
    catch (Exception err) {
      // The client went first.
    }
  }

  private static ProjectNameSDK client(Map<String, Object> opts) throws IOException {
    Map<String, Object> binary = new LinkedHashMap<>(opts);
    binary.put("active", true);
    Map<String, Object> options = new LinkedHashMap<>();
    options.put("base", listen());
    options.put("auth", new LinkedHashMap<>(Map.of("active", false)));
    options.put("feature", new LinkedHashMap<>(Map.of("binary", binary)));
    return new ProjectNameSDK(RunnerSupport.atPath(options));
  }

  // A handle whose entity's match also holds a map that holds itself.
  @SuppressWarnings("unchecked")
  private static BinaryTest.H ringed(Map<String, Object> opts, BinaryTest.Slot read) throws Exception {
    BinaryTest.H h = new BinaryTest.H(client(opts), read);
    Map<String, Object> ring = new LinkedHashMap<>();
    ring.put("self", ring);
    Map<String, Object> match = (Map<String, Object>) h.ent.match();
    match.put("ring", ring);
    h.ent.match(match);
    return h;
  }

  private static List<String> partials(Path dir) throws Exception {
    return BinaryTest.listing(dir).stream().filter((f) -> f.endsWith(".part")).toList();
  }

  private static Map<String, Object> token(BinaryTest.H h) throws Exception {
    return h.token();
  }

  private static Map<String, Object> with(Map<String, Object> base, Object... pairs) {
    Map<String, Object> out = new LinkedHashMap<>(base);
    out.putAll(BinaryTest.ctrl(pairs));
    return out;
  }

  static List<BinaryTest.Case> cases() {
    List<BinaryTest.Slot> reads = BinaryTest.slots().get("read");
    BinaryTest.Slot read = reads.isEmpty() ? null : reads.get(0);
    List<BinaryTest.Case> out = new ArrayList<>();
    BiFunction<String, BinaryTest.Run, BinaryTest.Case> add = (name, run) -> {
      BinaryTest.Case kase = new BinaryTest.Case(name, () -> {
        reset();
        run.run();
      });
      out.add(kase);
      return kase;
    };
    if (read == null || !BinaryTest.has("fs")) {
      return out;
    }
    Object declared = BinaryTest.mapOf(read.point(), "response").get("media");
    media = declared == null ? "application/octet-stream" : String.valueOf(declared);

    if (!BinaryTest.has("resume")) {
      add.apply("without the resume plugin a cut save fails once, and a token is refused", () -> {
        CUTS.add(1000);
        BinaryTest.H h = new BinaryTest.H(client(Map.of()), read);
        Path dir = BinaryTest.tmpdir();
        BinaryTest.refused(() -> h.save(dir.resolve("r.bin"), BinaryTest.ctrl("keepPartial", true),
            null));
        assertEquals(1, GETS.size());
        assertEquals(List.of(), BinaryTest.listing(dir));
        SdkError err = BinaryTest.refused(() -> h.save(dir.resolve("r.bin"),
            BinaryTest.ctrl("resume", BinaryTest.ctrl("binary$", "resume")), null));
        assertEquals("binary_feature_inactive", err.code);
        assertTrue(err.getMessage().contains("resume plugin"), err.getMessage());
      });
      return out;
    }

    add.apply("a cut body is asked again from where it stopped, If-Range on its validator", () -> {
      CUTS.add(1000);
      BinaryTest.H h = new BinaryTest.H(client(Map.of()), read);
      Path file = BinaryTest.tmpdir().resolve("r.bin");
      List<Map<String, Object>> seen = Collections.synchronizedList(new ArrayList<>());
      h.save(file, null, BinaryTest.ctrl("progress", (Consumer<Map<String, Object>>) seen::add));
      assertArrayEquals(version(1), Files.readAllBytes(file));
      assertEquals(2, GETS.size());
      assertEquals("bytes=1000-" + (SIZE - 1), GETS.get(1).get("range"));
      assertEquals("\"r1\"", GETS.get(1).get("if-range"));
      Map<String, Object> last = seen.get(seen.size() - 1);
      assertEquals((long) SIZE, BinaryTest.num(last.get("count")));
      assertEquals(2L, BinaryTest.num(last.get("attempt")));
      assertEquals(false, last.get("restarted"));
      assertEquals(List.of(), partials(file.getParent()));
    });

    add.apply("three cuts at different offsets still make one whole file", () -> {
      CUTS.addAll(List.of(500, 20000, 9000));
      BinaryTest.H h = new BinaryTest.H(client(Map.of()), read);
      Path file = BinaryTest.tmpdir().resolve("r.bin");
      h.save(file, null, null);
      assertArrayEquals(version(1), Files.readAllBytes(file));
      assertEquals(4, GETS.size());
      assertEquals(List.of("bytes=500-69999", "bytes=20500-69999", "bytes=29500-69999"),
          GETS.subList(1, 4).stream().map((g) -> g.get("range")).toList());
    });

    add.apply("a server that ignores the range restarts the file from zero, and says so", () -> {
      CUTS.add(4000);
      norange = true;
      BinaryTest.H h = new BinaryTest.H(client(Map.of()), read);
      Path file = BinaryTest.tmpdir().resolve("r.bin");
      List<Map<String, Object>> seen = Collections.synchronizedList(new ArrayList<>());
      h.save(file, null, BinaryTest.ctrl("progress", (Consumer<Map<String, Object>>) seen::add));
      assertArrayEquals(version(1), Files.readAllBytes(file));
      assertEquals(true, seen.get(seen.size() - 1).get("restarted"));
    });

    add.apply("a file that changes between attempts is never joined: it restarts whole", () -> {
      CUTS.add(30000);
      retagAfter = 1;
      BinaryTest.H h = new BinaryTest.H(client(Map.of()), read);
      Path file = BinaryTest.tmpdir().resolve("r.bin");
      h.save(file, null, null);
      assertArrayEquals(version(2), Files.readAllBytes(file));
      assertEquals("\"r1\"", GETS.get(1).get("if-range"));
    });

    add.apply("with restart: false a changed file fails binary_changed, and leaves nothing", () -> {
      CUTS.add(30000);
      retagAfter = 1;
      BinaryTest.H h = new BinaryTest.H(client(Map.of("restart", false)), read);
      Path dir = BinaryTest.tmpdir();
      assertEquals("binary_changed",
          BinaryTest.refused(() -> h.save(dir.resolve("r.bin"), null, null)).code);
      assertEquals(List.of(), BinaryTest.listing(dir));
    });

    add.apply("a server that answers a resume with another version is refused", () -> {
      CUTS.add(30000);
      retagAfter = 1;
      lie = true;
      BinaryTest.H h = new BinaryTest.H(client(Map.of()), read);
      Path dir = BinaryTest.tmpdir();
      assertEquals("binary_truncated",
          BinaryTest.refused(() -> h.save(dir.resolve("r.bin"), null, null)).code);
      assertEquals(List.of(), BinaryTest.listing(dir));
    });

    add.apply("a cut body of no declared length takes its length from the resume", () -> {
      CUTS.add(1000);
      unsized = true;
      BinaryTest.H h = new BinaryTest.H(client(Map.of()), read);
      Path file = BinaryTest.tmpdir().resolve("r.bin");
      List<Map<String, Object>> seen = Collections.synchronizedList(new ArrayList<>());
      h.save(file, null, BinaryTest.ctrl("progress", (Consumer<Map<String, Object>>) seen::add));
      assertArrayEquals(version(1), Files.readAllBytes(file));
      assertEquals("bytes=1000-", GETS.get(1).get("range"));
      assertEquals((long) SIZE, BinaryTest.num(seen.get(seen.size() - 1).get("total")));
    });

    add.apply("a resume of no declared length that stops short of the file is refused", () -> {
      CUTS.add(1000);
      unsized = true;
      shortRange = 100;
      nodigest = true;
      BinaryTest.H h = new BinaryTest.H(client(Map.of()), read);
      Path dir = BinaryTest.tmpdir();
      assertEquals("binary_truncated",
          BinaryTest.refused(() -> h.save(dir.resolve("r.bin"), null, null)).code);
      assertEquals(List.of(), BinaryTest.listing(dir));
    });

    add.apply("a resume of unknown total is held to its own range, and asked again", () -> {
      CUTS.add(1000);
      unsized = true;
      starShort = 2000;
      nodigest = true;
      BinaryTest.H h = new BinaryTest.H(client(Map.of()), read);
      Path file = BinaryTest.tmpdir().resolve("r.bin");
      h.save(file, null, null);
      assertArrayEquals(version(1), Files.readAllBytes(file));
      assertEquals(List.of("bytes=1000-", "bytes=" + (SIZE - 2000) + "-" + (SIZE - 1)),
          GETS.subList(1, GETS.size()).stream().map((g) -> g.get("range")).toList());
    });

    add.apply("a weak validator means no resume: one request, and the failure is final", () -> {
      CUTS.add(1000);
      weak = true;
      BinaryTest.H h = new BinaryTest.H(client(Map.of()), read);
      Path dir = BinaryTest.tmpdir();
      BinaryTest.refused(() -> h.save(dir.resolve("r.bin"), BinaryTest.ctrl("keepPartial", true),
          null));
      assertEquals(1, GETS.size());
      assertEquals(List.of(), BinaryTest.listing(dir));
      assertNull(token(h));
    });

    add.apply("the attempts option bounds the loop", () -> {
      CUTS.addAll(List.of(100, 100, 100, 100));
      BinaryTest.H h = new BinaryTest.H(client(Map.of("attempts", 3)), read);
      Path dir = BinaryTest.tmpdir();
      BinaryTest.refused(() -> h.save(dir.resolve("r.bin"), null, null));
      assertEquals(3, GETS.size());
      assertEquals(List.of(), BinaryTest.listing(dir));
    });

    if (BinaryTest.has("digest")) {
      add.apply("the digest is verified over the whole resumed file", () -> {
        CUTS.add(33333);
        BinaryTest.H h = new BinaryTest.H(client(Map.of()), read);
        h.save(BinaryTest.tmpdir().resolve("r.bin"), null, null);
        assertEquals(Map.of("algorithm", "sha-256", "verified", true),
            BinaryTest.mapOf(h.info(), "digest"));
      });
    }

    add.apply("a kept partial resumes in another client from its token", () -> {
      CUTS.add(5000);
      Path dir = BinaryTest.tmpdir();
      Path file = dir.resolve("r.bin");
      BinaryTest.H first = new BinaryTest.H(client(Map.of("attempts", 1)), read);
      BinaryTest.refused(() -> first.save(file, BinaryTest.ctrl("keepPartial", true), null));
      Map<String, Object> token = token(first);
      assertEquals(5000L, BinaryTest.num(token.get("offset")));
      assertEquals((long) SIZE, BinaryTest.num(token.get("size")));
      assertEquals("\"r1\"", token.get("etag"));
      assertFalse(Struct.jsonify(token).contains(dir.toString()), "the token names a path");
      assertEquals(1, partials(dir).size());

      BinaryTest.H other = new BinaryTest.H(client(Map.of()), read);
      for (Map<String, Object> bad : List.of(with(token, "slot", "other"),
          with(token, "offset", 4000), with(token, "etag", "W/\"r1\""),
          with(token, "part", "../x.part"))) {
        assertEquals("binary_resume_invalid", BinaryTest.refused(() -> other.save(file,
            BinaryTest.ctrl("resume", bad), null)).code);
      }
      assertEquals(1, GETS.size());
      other.save(file, BinaryTest.ctrl("resume", token), null);
      assertArrayEquals(version(1), Files.readAllBytes(file));
      assertEquals("bytes=5000-69999", GETS.get(1).get("range"));
      assertEquals("\"r1\"", GETS.get(1).get("if-range"));
      assertEquals(List.of(), partials(dir));
    });

    add.apply("a token leaves out what of the match holds itself", () -> {
      CUTS.add(5000);
      Path file = BinaryTest.tmpdir().resolve("r.bin");
      BinaryTest.H first = ringed(Map.of("attempts", 1), read);
      BinaryTest.refused(() -> first.save(file, BinaryTest.ctrl("keepPartial", true), null));
      Map<String, Object> token = token(first);
      assertFalse(((Map<?, ?>) token.get("match")).containsKey("ring"));
      ringed(Map.of(), read).save(file, BinaryTest.ctrl("resume", token), null);
      assertArrayEquals(version(1), Files.readAllBytes(file));
    });

    if (BinaryTest.has("stream")) {
      add.apply("stream() is not resumed: a cut stream fails once", () -> {
        CUTS.add(1000);
        BinaryTest.H h = new BinaryTest.H(client(Map.of()), read);
        InputStream reader = h.stream(null, null);
        assertThrows(Exception.class, () -> {
          try (InputStream in = reader) {
            in.readAllBytes();
          }
        });
        assertEquals(1, GETS.size());
      });
    }

    // The same loop against the store and its simulated faults: no socket.
    byte[] seed = version(3);
    BiFunction<Map<String, Object>, Map<String, Object>, ProjectNameSDK> offline = (net, opts) -> {
      Map<String, Object> binary = new LinkedHashMap<>(opts);
      binary.put("active", true);
      Map<String, Object> testopts = BinaryTest.ctrl(
          "entity", BinaryTest.ctrl(read.entity(), BinaryTest.ctrl("p1",
              BinaryTest.params(read.point()))),
          "binary", BinaryTest.ctrl(read.entity(), BinaryTest.ctrl("p1", BinaryTest.ctrl(
              "".equals(read.slot()) ? "$body" : read.slot(),
              BinaryTest.ctrl("data", seed.clone(), "type", media)))),
          "net", net);
      return ProjectNameSDK.testSDK(testopts, RunnerSupport.atPath(BinaryTest.ctrl("feature",
          BinaryTest.ctrl("binary", binary))));
    };

    add.apply("offline: a cut in the store's answer is resumed to the whole file", () -> {
      BinaryTest.H h = new BinaryTest.H(offline.apply(BinaryTest.ctrl("body", BinaryTest.ctrl(
          "cut", BinaryTest.ctrl("after", 12345, "times", 2))), Map.of()), read);
      Path file = BinaryTest.tmpdir().resolve("r.bin");
      h.save(file, null, null);
      assertArrayEquals(seed, Files.readAllBytes(file));
      if (BinaryTest.has("digest")) {
        assertEquals(true, BinaryTest.mapOf(h.info(), "digest").get("verified"));
      }
    });

    if (BinaryTest.has("digest")) {
      add.apply("offline: a corrupt byte fails the digest, and nothing is kept", () -> {
        BinaryTest.H h = new BinaryTest.H(offline.apply(BinaryTest.ctrl("body", BinaryTest.ctrl(
            "corrupt", BinaryTest.ctrl("at", 777))), Map.of()), read);
        Path dir = BinaryTest.tmpdir();
        assertEquals("binary_digest_mismatch", BinaryTest.refused(() -> h.save(
            dir.resolve("r.bin"), BinaryTest.ctrl("keepPartial", true), null)).code);
        assertEquals(List.of(), BinaryTest.listing(dir));
      });
    }

    add.apply("offline: a stall shorter than the idle limit is waited through", () -> {
      List<Integer> slept = Collections.synchronizedList(new ArrayList<>());
      BinaryTest.H h = new BinaryTest.H(offline.apply(BinaryTest.ctrl(
          "sleep", (IntConsumer) slept::add,
          "body", BinaryTest.ctrl("stall", BinaryTest.ctrl("after", 100, "ms", 5))), Map.of()),
          read);
      Path file = BinaryTest.tmpdir().resolve("r.bin");
      h.save(file, null, null);
      assertArrayEquals(seed, Files.readAllBytes(file));
      assertEquals(List.of(5), slept);
    });

    return out;
  }

  // --- the hardening cases of a resume ---------------------------------------

  private static final int RSIZE = 20000;

  private static final byte[] FULL = new byte[RSIZE];

  static {
    for (int i = 0; i < RSIZE; i++) {
      FULL[i] = (byte) ((i * 11 + 17) & 255);
    }
  }

  // A body that sends its head and then breaks.
  private static InputStream broken(byte[] head) {
    return new InputStream() {
      private int at = 0;

      @Override
      public int read() throws IOException {
        byte[] one = new byte[1];
        int n = read(one, 0, 1);
        return n < 0 ? -1 : one[0] & 0xff;
      }

      @Override
      public int read(byte[] buf, int off, int len) throws IOException {
        if (head.length <= this.at) {
          throw new IOException("cut");
        }
        int n = Math.min(len, head.length - this.at);
        System.arraycopy(head, this.at, buf, off, n);
        this.at += n;
        return n;
      }
    };
  }

  private static Map<String, Object> cut(BinaryTest.Slot read, int at, Object... extra) {
    Map<String, Object> headers = BinaryHardening.typed(read, "etag", "\"k1\"", "content-length",
        String.valueOf(RSIZE));
    headers.putAll(BinaryTest.ctrl(extra));
    return BinaryHardening.answer(200, headers, broken(Arrays.copyOf(FULL, at)));
  }

  // A 206 for the rest of the file from `first`, each header overridable, or
  // left out when given as null.
  private static Map<String, Object> rest(BinaryTest.Slot read, int first,
      Map<String, Object> over, Object body) {
    Map<String, Object> headers = BinaryHardening.typed(read, "etag", "\"k1\"",
        "content-range", "bytes " + first + "-" + (RSIZE - 1) + "/" + RSIZE,
        "content-length", String.valueOf(RSIZE - first));
    for (Map.Entry<String, Object> e : over.entrySet()) {
      if (e.getValue() == null) {
        headers.remove(e.getKey());
      }
      else {
        headers.put(e.getKey(), e.getValue());
      }
    }
    return BinaryHardening.answer(206, headers,
        body != null ? body : Arrays.copyOfRange(FULL, first, RSIZE));
  }

  private static Map<String, Object> rest(BinaryTest.Slot read, int first, Object... over) {
    return rest(read, first, BinaryTest.ctrl(over), null);
  }

  @FunctionalInterface
  private interface Pieces {
    byte[] next(int n) throws IOException;
  }

  private static Pieces pieces(byte[]... parts) {
    return (n) -> n <= parts.length ? parts[n - 1] : null;
  }

  private static Pieces breaking(byte[] part) {
    return (n) -> {
      if (1 < n) {
        throw new IOException("cut");
      }
      return part;
    };
  }

  // A body read from a script, one piece at a time, that counts its closes;
  // the script ends it with null.
  private static InputStream held(AtomicInteger released, Pieces script) {
    return new InputStream() {
      private int n = 0;
      private byte[] piece = new byte[0];
      private int at = 0;

      @Override
      public int read() throws IOException {
        byte[] one = new byte[1];
        int got = read(one, 0, 1);
        return got < 0 ? -1 : one[0] & 0xff;
      }

      @Override
      public int read(byte[] buf, int off, int len) throws IOException {
        if (this.piece == null) {
          return -1;
        }
        if (this.at == this.piece.length) {
          this.piece = script.next(++this.n);
          this.at = 0;
          if (this.piece == null) {
            return -1;
          }
        }
        int k = Math.min(len, this.piece.length - this.at);
        System.arraycopy(this.piece, this.at, buf, off, k);
        this.at += k;
        return k;
      }

      @Override
      public void close() {
        released.incrementAndGet();
      }
    };
  }

  private static Map<String, Object> opening(BinaryTest.Slot read, AtomicInteger released,
      Pieces script) {
    return BinaryHardening.answer(200, BinaryHardening.typed(read, "etag", "\"k1\"",
        "content-length", String.valueOf(RSIZE)), held(released, script));
  }

  private static Map<String, Object> restOf(BinaryTest.Slot read, int first,
      AtomicInteger released, Pieces script) {
    return rest(read, first, Map.of(), held(released, script));
  }

  private record Kept(Path dir, Path file, SdkError err, Map<String, Object> token, Path part) {
    byte[] bytes() throws IOException {
      return Files.readAllBytes(this.part);
    }
  }

  // A save broken at 5000 bytes that kept its partial.
  private static Kept kept(BinaryTest.Slot read) throws Exception {
    Path dir = BinaryTest.tmpdir();
    Path file = dir.resolve("k.bin");
    BinaryTest.H h = new BinaryTest.H(BinaryHardening.via(new BinaryHardening.Scripted(
        (u, d, n) -> cut(read, 5000)), Map.of("attempts", 1)), read);
    SdkError err = BinaryTest.refused(() -> h.save(file, BinaryTest.ctrl("keepPartial", true),
        null));
    Map<String, Object> token = h.token();
    return new Kept(dir, file, err, token, dir.resolve(String.valueOf(token.get("part"))));
  }

  private static BinaryTest.H via(BinaryHardening.Reply reply, Map<String, Object> opts,
      BinaryTest.Slot read, BinaryHardening.Scripted[] keep) throws Exception {
    BinaryHardening.Scripted s = new BinaryHardening.Scripted(reply);
    if (keep != null) {
      keep[0] = s;
    }
    return new BinaryTest.H(BinaryHardening.via(s, opts), read);
  }

  private static String sha(String alg, byte[] body) {
    try {
      return BinaryTest.sha(alg, body);
    }
    catch (Exception err) {
      throw new IllegalStateException(err);
    }
  }

  static void hardening(BinaryTest.Slot read,
      BiFunction<String, BinaryTest.Run, BinaryTest.Case> add) {
    Consumer<Map<String, Object>> throwing = (p) -> {
      throw new IllegalStateException("CALLER-CALLBACK");
    };

    // Every answer the loop leaves behind is let go once: a cut one before
    // the rest is asked for, a refused continuation as it fails, an aborted
    // one where the signal stopped it.
    add.apply("every answer the loop leaves is let go once, a broken one before the rest is "
        + "asked for", () -> {
          int head = 5000;
          List<String> problems = new ArrayList<>();
          BiConsumer<Boolean, String> expect = (good, what) -> {
            if (!good) {
              problems.add(what);
            }
          };

          AtomicInteger a = new AtomicInteger();
          AtomicInteger b = new AtomicInteger();
          AtomicInteger c = new AtomicInteger();
          List<Integer> seenAtAsk = new ArrayList<>();
          Path file = BinaryTest.tmpdir().resolve("r.bin");
          via((u, x, n) -> {
            if (1 == n) {
              return opening(read, a, breaking(Arrays.copyOf(FULL, head)));
            }
            if (2 == n) {
              seenAtAsk.add(a.get());
              return restOf(read, head, b, breaking(Arrays.copyOfRange(FULL, head, 2 * head)));
            }
            seenAtAsk.add(b.get());
            return restOf(read, 2 * head, c, pieces(Arrays.copyOfRange(FULL, 2 * head, RSIZE)));
          }, Map.of(), read, null).save(file, null, null);
          assertArrayEquals(FULL, Files.readAllBytes(file), "the file is not the whole");
          expect.accept(List.of(1, 1).equals(seenAtAsk), "cut: released before each ask "
              + seenAtAsk);
          expect.accept(1 == a.get() && 1 == b.get() && 1 == c.get(), "cut: released " + a + ", "
              + b + ", " + c);

          AtomicInteger d = new AtomicInteger();
          AtomicInteger e = new AtomicInteger();
          SdkError err = BinaryTest.refused(() -> via((u, x, n) -> 1 == n
              ? opening(read, d, breaking(Arrays.copyOf(FULL, head)))
              : restOf(read, head + 1, e, pieces(Arrays.copyOfRange(FULL, head + 1, RSIZE))),
              Map.of(), read, null).save(BinaryTest.tmpdir().resolve("r.bin"), null, null));
          assertEquals("binary_truncated", err.code, err.getMessage());
          expect.accept(1 == d.get() && 1 == e.get(), "refused: released " + d + ", " + e);

          AtomicInteger f = new AtomicInteger();
          CompletableFuture<Object> signal = new CompletableFuture<>();
          SdkError stop = BinaryTest.refused(() -> via((u, x, n) -> opening(read, f,
              pieces(Arrays.copyOf(FULL, head), Arrays.copyOfRange(FULL, head, RSIZE))),
              Map.of(), read, null).save(BinaryTest.tmpdir().resolve("r.bin"), null,
                  BinaryTest.ctrl("signal", signal, "progress",
                      (Consumer<Map<String, Object>>) (p) -> signal.cancel(true))));
          assertEquals("request_aborted", stop.code, stop.getMessage());
          expect.accept(1 == f.get(), "aborted: released " + f);

          AtomicInteger g = new AtomicInteger();
          AtomicInteger h2 = new AtomicInteger();
          List<Integer> stallSeen = new ArrayList<>();
          Path saved = BinaryTest.tmpdir().resolve("r.bin");
          via((u, x, n) -> {
            if (1 == n) {
              return opening(read, g, (k) -> {
                if (1 == k) {
                  return Arrays.copyOf(FULL, head);
                }
                if (2 == k) {
                  try {
                    Thread.sleep(800);
                  }
                  catch (InterruptedException stalled) {
                    throw new InterruptedIOException("stalled");
                  }
                  return Arrays.copyOfRange(FULL, head, RSIZE);
                }
                return null;
              });
            }
            stallSeen.add(g.get());
            return restOf(read, head, h2, pieces(Arrays.copyOfRange(FULL, head, RSIZE)));
          }, Map.of("idle", 200), read, null).save(saved, null, null);
          assertArrayEquals(FULL, Files.readAllBytes(saved), "the stalled file is not the whole");
          expect.accept(List.of(1).equals(stallSeen) && 1 == g.get() && 1 == h2.get(),
              "stall: at ask " + stallSeen + ", released " + g + ", " + h2);

          AtomicInteger s1 = new AtomicInteger();
          AtomicInteger s2 = new AtomicInteger();
          List<Integer> shortSeen = new ArrayList<>();
          Path ended = BinaryTest.tmpdir().resolve("r.bin");
          via((u, x, n) -> {
            if (1 == n) {
              return opening(read, s1, pieces(Arrays.copyOf(FULL, head)));
            }
            shortSeen.add(s1.get());
            return restOf(read, head, s2, pieces(Arrays.copyOfRange(FULL, head, RSIZE)));
          }, Map.of(), read, null).save(ended, null, null);
          assertArrayEquals(FULL, Files.readAllBytes(ended), "the short file is not the whole");
          expect.accept(List.of(1).equals(shortSeen) && 1 == s1.get() && 1 == s2.get(),
              "short: at ask " + shortSeen + ", released " + s1 + ", " + s2);
          assertTrue(problems.isEmpty(), String.join("; ", problems));
        });

    add.apply("H22: a progress callback that throws is not a broken body to the resume loop",
        () -> {
          Path file = BinaryTest.tmpdir().resolve("g.bin");
          BinaryHardening.Scripted[] s = {null};
          via((u, d, n) -> 1 == n ? cut(read, 5000) : rest(read, 5000), Map.of(), read, s)
              .save(file, null, BinaryTest.ctrl("progress", throwing));
          assertArrayEquals(FULL, Files.readAllBytes(file));
          assertEquals(2, s[0].calls());
        });

    add.apply("H24: a token resume takes a 206 only as its continuation; the partial is left as "
        + "it was", () -> {
          Kept k = kept(read);
          assertEquals("binary_truncated", k.err().code);
          byte[] before = k.bytes();
          Object[][] others = {
              {"no etag", rest(read, 5000, "etag", null)},
              {"a weak etag", rest(read, 5000, "etag", "W/\"k1\"")},
              {"another etag", rest(read, 5000, "etag", "\"k2\"")},
              {"another first byte", rest(read, 4000)},
              {"another total", rest(read, 5000, "content-range", "bytes 5000-19999/30000")},
              {"no total", rest(read, 5000, "content-range", "bytes 5000-19999/*")},
          };
          for (Object[] row : others) {
            String name = (String) row[0];
            Map<String, Object> reply = (Map<String, Object>) row[1];
            SdkError err = BinaryTest.refused(() -> via((u, d, n) -> reply, Map.of(), read, null)
                .save(k.file(), BinaryTest.ctrl("resume", k.token()), null));
            assertEquals("binary_resume_invalid", err.code, name);
            assertArrayEquals(before, k.bytes(), name);
            assertFalse(Files.exists(k.file()), name);
          }
          assertEquals("binary_changed", BinaryTest.refused(() -> via((u, d, n) ->
              BinaryHardening.answer(200, BinaryHardening.typed(read, "etag", "\"k2\"",
                  "content-length", String.valueOf(RSIZE)), FULL), Map.of("restart", false),
              read, null).save(k.file(), BinaryTest.ctrl("resume", k.token()), null)).code);
          assertArrayEquals(before, k.bytes());

          Map<String, Object> elsewhere = with(k.token(), "match", with(
              (Map<String, Object>) k.token().get("match"), "other", "p2"));
          BinaryHardening.Scripted[] s = {null};
          BinaryTest.H none = via((u, d, n) -> rest(read, 5000), Map.of(), read, s);
          assertEquals("binary_resume_invalid", BinaryTest.refused(() -> none.save(k.file(),
              BinaryTest.ctrl("resume", elsewhere), null)).code);
          assertEquals(0, s[0].calls());

          BinaryTest.H h = via((u, d, n) -> rest(read, 5000, "content-digest",
              sha("sha-256", Arrays.copyOfRange(FULL, 5000, RSIZE))), Map.of(), read, null);
          h.save(k.file(), BinaryTest.ctrl("resume", k.token()), null);
          assertArrayEquals(FULL, Files.readAllBytes(k.file()));
          assertFalse(Boolean.TRUE.equals(BinaryTest.mapOf(h.info(), "digest").get("verified")),
              "a digest of the part verified the file");
          assertEquals(List.of(), partials(k.dir()));
        });

    add.apply("H24: a continuation that sends more than it declared, or starts elsewhere, is "
        + "final", () -> {
          Kept k = kept(read);
          byte[] more = Arrays.copyOf(Arrays.copyOfRange(FULL, 5000, RSIZE), RSIZE - 5000 + 100);
          BinaryHardening.Scripted[] s = {null};
          BinaryTest.H h = via((u, d, n) -> rest(read, 5000, Map.of(), more), Map.of(), read, s);
          assertEquals("binary_truncated", BinaryTest.refused(() -> h.save(k.file(),
              BinaryTest.ctrl("resume", k.token()), null)).code);
          assertEquals(1, s[0].calls());
          assertFalse(Files.exists(k.file()));

          Path dir = BinaryTest.tmpdir();
          BinaryHardening.Scripted[] t = {null};
          BinaryTest.H g = via((u, d, n) -> 1 == n ? cut(read, 5000) : rest(read, 6000),
              Map.of(), read, t);
          assertEquals("binary_truncated", BinaryTest.refused(() -> g.save(dir.resolve("g.bin"),
              null, null)).code);
          assertEquals(2, t[0].calls());
          assertEquals(List.of(), BinaryTest.listing(dir));
        });

    add.apply("H40: a continuation is checked as the first answer is: its media type and its "
        + "coding", () -> {
          Object[][] wrongs = {
              {"another media type", new Object[] {"content-type", "text/html"}},
              {"a coded answer", new Object[] {"content-encoding", "gzip"}},
          };
          for (Object[] row : wrongs) {
            String name = (String) row[0];
            Object[] over = (Object[]) row[1];
            Path dir = BinaryTest.tmpdir();
            Path file = dir.resolve("g.bin");
            BinaryHardening.Scripted[] s = {null};
            BinaryTest.H h = via((u, d, n) -> 1 == n ? cut(read, 5000) : rest(read, 5000, over),
                Map.of(), read, s);
            SdkError err = BinaryTest.refused(() -> h.save(file,
                BinaryTest.ctrl("keepPartial", true), null));
            assertEquals("binary_type_unexpected", err.code, name);
            assertEquals(2, s[0].calls(), name);
            assertFalse(Files.exists(file), name);
            Object part = BinaryTest.mapOf(BinaryTest.ctrl("r", err.resume), "r").get("part");
            assertArrayEquals(Arrays.copyOf(FULL, 5000),
                Files.readAllBytes(dir.resolve(String.valueOf(part))),
                name + ": the continuation was written");

            Path bare = BinaryTest.tmpdir();
            BinaryTest.H b = via((u, d, n) -> 1 == n ? cut(read, 5000) : rest(read, 5000, over),
                Map.of(), read, null);
            assertEquals("binary_type_unexpected", BinaryTest.refused(() -> b.save(
                bare.resolve("g.bin"), null, null)).code, name);
            assertEquals(List.of(), BinaryTest.listing(bare), name);

            Kept k = kept(read);
            byte[] before = k.bytes();
            BinaryTest.H u = via((x, d, n) -> rest(read, 5000, over), Map.of(), read, null);
            assertEquals("binary_type_unexpected", BinaryTest.refused(() -> u.save(k.file(),
                BinaryTest.ctrl("resume", k.token()), null)).code, name);
            assertArrayEquals(before, k.bytes(), name);
            assertFalse(Files.exists(k.file()), name);
          }
        });

    if (BinaryTest.has("digest")) {
      add.apply("H41: a digest on a resumed download is verified, or it does not count", () -> {
        byte[] partBytes = Arrays.copyOfRange(FULL, 5000, RSIZE);
        String wrong = sha("sha-256", "another file".getBytes(StandardCharsets.UTF_8));
        BiFunction<Object[], Map<String, Object>, Object[]> resumed = (over, opts) -> {
          try {
            Kept k = kept(read);
            byte[] before = k.bytes();
            BinaryTest.H h = via((u, d, n) -> rest(read, 5000, over), opts, read, null);
            SdkError err = null;
            try {
              h.save(k.file(), BinaryTest.ctrl("resume", k.token()), null);
            }
            catch (SdkError e) {
              err = e;
            }
            return new Object[] {k, h, err, before};
          }
          catch (Exception e) {
            throw new IllegalStateException(e);
          }
        };

        Object[] r = resumed.apply(new Object[] {"content-digest", wrong}, Map.of());
        assertEquals("binary_digest_mismatch", code(r[2]), "a wrong digest of the part passed");
        assertFalse(Files.exists(((Kept) r[0]).file()));

        r = resumed.apply(new Object[] {"content-digest", sha("sha-256", partBytes)},
            Map.of("digest", Map.of("required", true)));
        assertEquals("binary_digest_required", code(r[2]), "a digest of the part stood for the "
            + "file");
        assertFalse(Files.exists(((Kept) r[0]).file()));
        assertArrayEquals((byte[]) r[3], ((Kept) r[0]).bytes());

        r = resumed.apply(new Object[] {"content-digest", sha("sha-256", partBytes)}, Map.of());
        assertNull(r[2]);
        assertFalse(Boolean.TRUE.equals(BinaryTest.mapOf(((BinaryTest.H) r[1]).info(), "digest")
            .get("verified")), "a digest of the part verified the file");

        for (String alg : List.of("sha-256", "sha-512")) {
          r = resumed.apply(new Object[] {"repr-digest", sha(alg, FULL)},
              Map.of("digest", Map.of("required", true)));
          assertNull(r[2], alg);
          assertArrayEquals(FULL, Files.readAllBytes(((Kept) r[0]).file()), alg);
          assertEquals(Map.of("algorithm", alg, "verified", true),
              BinaryTest.mapOf(((BinaryTest.H) r[1]).info(), "digest"), alg);
        }

        r = resumed.apply(new Object[] {"repr-digest", wrong}, Map.of());
        assertEquals("binary_digest_mismatch", code(r[2]));
        assertFalse(Files.exists(((Kept) r[0]).file()));

        Path dir = BinaryTest.tmpdir();
        BinaryTest.H h = via((u, d, n) -> 1 == n ? cut(read, 5000)
            : rest(read, 5000, "content-digest", wrong), Map.of(), read, null);
        assertEquals("binary_digest_mismatch", BinaryTest.refused(() -> h.save(
            dir.resolve("g.bin"), null, null)).code, "a continuation's wrong digest passed");
        assertEquals(List.of(), BinaryTest.listing(dir));
        BinaryTest.H g = via((u, d, n) -> 1 == n
            ? cut(read, 5000, "repr-digest", sha("sha-256", FULL))
            : rest(read, 5000, "content-digest", sha("sha-256", partBytes)), Map.of(), read, null);
        g.save(dir.resolve("g.bin"), null, null);
        assertArrayEquals(FULL, Files.readAllBytes(dir.resolve("g.bin")));
        assertEquals(true, BinaryTest.mapOf(g.info(), "digest").get("verified"));
      });
    }

    add.apply("H25: a kept partial that is a link, has another name, or other content is refused",
        () -> {
          Kept k = kept(read);
          assertTrue(k.token().get("sha256") instanceof String, "the token binds no content");
          byte[] before = k.bytes();
          Path victim = BinaryTest.tmpdir().resolve("victim.bin");
          BiFunction<Path, Map<String, Object>, String> resume = (file, token) -> {
            try {
              BinaryHardening.Scripted[] s = {null};
              BinaryTest.H h = via((u, d, n) -> rest(read, 5000), Map.of(), read, s);
              SdkError err = BinaryTest.refused(() -> h.save(file,
                  BinaryTest.ctrl("resume", token), null));
              assertEquals(0, s[0].calls());
              return err.code;
            }
            catch (Exception e) {
              throw new IllegalStateException(e);
            }
          };

          Files.write(victim, before);
          Path away = k.part().resolveSibling(k.part().getFileName() + ".away");
          Files.move(k.part(), away);
          boolean linked;
          try {
            Files.createSymbolicLink(k.part(), victim);
            linked = true;
          }
          catch (Exception err) {
            linked = false;
            System.out.println("binary: H25 has no link here (" + err.getClass().getSimpleName()
                + "), so the link is not checked");
          }
          if (linked) {
            assertEquals("binary_resume_invalid", resume.apply(k.file(), k.token()), "a link");
            assertArrayEquals(before, Files.readAllBytes(victim));
            Files.delete(k.part());
          }
          Files.move(away, k.part());

          Path hard = victim.resolveSibling("victim.hard");
          boolean twice;
          try {
            Files.getAttribute(k.part(), "unix:nlink", LinkOption.NOFOLLOW_LINKS);
            Files.createLink(hard, k.part());
            twice = true;
          }
          catch (Exception err) {
            twice = false;
            System.out.println("binary: H25 has no hard link or link count here ("
                + err.getClass().getSimpleName() + "), so a second name is not checked");
          }
          if (twice) {
            assertEquals("binary_resume_invalid", resume.apply(k.file(), k.token()),
                "a second link");
            Files.delete(hard);
          }

          byte[] other = before.clone();
          other[100] ^= (byte) 0xff;
          Files.write(k.part(), other);
          assertEquals("binary_resume_invalid", resume.apply(k.file(), k.token()), "other content");
          assertArrayEquals(other, k.bytes());
          Files.write(k.part(), before);

          assertEquals("binary_resume_invalid", resume.apply(k.dir().resolve("z.bin"), k.token()),
              "another destination");
          assertEquals("binary_resume_invalid", resume.apply(k.dir().resolve("k"), k.token()),
              "a destination it prefixes");
          Map<String, Object> unbound = new LinkedHashMap<>(k.token());
          unbound.remove("sha256");
          assertEquals("binary_resume_invalid", resume.apply(k.file(), unbound), "no hash");
          assertArrayEquals(before, k.bytes());
          assertFalse(Files.exists(k.file()));
        });

    add.apply("H25: a partial swapped for a link while it is written is never moved into place",
        () -> {
          Kept j = kept(read);
          boolean[] replaced = {false};
          Consumer<Map<String, Object>> replace = (p) -> {
            if (replaced[0]) {
              return;
            }
            replaced[0] = true;
            byte[] other = FULL.clone();
            other[0] ^= (byte) 0xff;
            try {
              Files.move(j.part(), j.part().resolveSibling(j.part().getFileName() + ".away"));
              Files.write(j.part(), other);
            }
            catch (IOException err) {
              throw new IllegalStateException(err);
            }
          };
          BinaryTest.H g = via((u, d, n) -> rest(read, 5000), Map.of(), read, null);
          SdkError other = BinaryTest.refused(() -> g.save(j.file(),
              BinaryTest.ctrl("resume", j.token()), BinaryTest.ctrl("progress", replace)));
          assertTrue(replaced[0], "no progress was reported");
          assertEquals("binary_resume_invalid", other.code, other.getMessage());
          assertFalse(Files.exists(j.file()), "another file was moved into place");

          Kept k = kept(read);
          Path victim = BinaryTest.tmpdir().resolve("victim.bin");
          Files.writeString(victim, "VICTIM");
          Path probe = victim.resolveSibling("probe.link");
          try {
            Files.createSymbolicLink(probe, victim);
            Files.delete(probe);
          }
          catch (Exception err) {
            System.out.println("binary: H25 has no link here, so a swap is not checked");
            throw new org.opentest4j.TestAbortedException("no symbolic link on this platform");
          }
          boolean[] swapped = {false};
          Consumer<Map<String, Object>> swap = (p) -> {
            if (swapped[0]) {
              return;
            }
            swapped[0] = true;
            try {
              Files.move(k.part(), k.part().resolveSibling(k.part().getFileName() + ".away"));
              Files.createSymbolicLink(k.part(), victim);
            }
            catch (IOException err) {
              throw new IllegalStateException(err);
            }
          };
          BinaryTest.H h = via((u, d, n) -> rest(read, 5000), Map.of(), read, null);
          SdkError err = BinaryTest.refused(() -> h.save(k.file(),
              BinaryTest.ctrl("resume", k.token()), BinaryTest.ctrl("progress", swap)));
          assertTrue(swapped[0], "no progress was reported");
          assertEquals("binary_resume_invalid", err.code, err.getMessage());
          assertEquals("VICTIM", Files.readString(victim));
          assertFalse(Files.exists(k.file()), "the destination was written");
        });

    add.apply("H26: a failed save's token is on its error, and a later save of the slot keeps it",
        () -> {
          Path dir = BinaryTest.tmpdir();
          BinaryTest.H h = via((u, d, n) -> 1 == n ? cut(read, 7000)
              : BinaryTest.mapOf(d, "headers").get("range") != null ? rest(read, 7000)
              : BinaryHardening.answer(200, BinaryHardening.typed(read, "etag", "\"k1\""), FULL),
              Map.of("attempts", 1), read, null);
          SdkError err = BinaryTest.refused(() -> h.save(dir.resolve("a.bin"),
              BinaryTest.ctrl("keepPartial", true), null));
          Map<String, Object> resume = (Map<String, Object>) err.resume;
          assertEquals(7000L, BinaryTest.num(resume.get("offset")));
          assertFalse(Struct.jsonify(err.toMap()).contains(dir.toString()), "the error names a path");
          // The error masks a credential that the token's match holds.
          Map<String, Object> token = h.token();
          Map<String, Object> shown = new LinkedHashMap<>(resume);
          shown.put("match", token.get("match"));
          assertEquals(token, shown);
          h.save(dir.resolve("b.bin"), null, null);
          assertEquals(token, h.token());
          h.save(dir.resolve("a.bin"), BinaryTest.ctrl("resume", resume), null);
          assertArrayEquals(FULL, Files.readAllBytes(dir.resolve("a.bin")));
          assertNull(h.token());
          assertEquals(List.of("a.bin", "b.bin"), BinaryTest.listing(dir));
        });

    add.apply("H44: a write that fails partway through a chunk keeps the partial its token "
        + "resumes", () -> {
          Path dir = BinaryTest.tmpdir();
          Path file = dir.resolve("w.bin");
          BinaryHardening.Scripted[] s = {null};
          BinaryTest.H h = via((u, d, n) -> quarters(read), Map.of(), read, s);
          SdkError err;
          try (AutoCloseable disk = faulted("pwrite", filling())) {
            err = BinaryTest.refused(() -> h.save(file, BinaryTest.ctrl("keepPartial", true),
                null));
          }
          assertEquals("binary_path_refused", err.code, err.getMessage());
          assertEquals(1, s[0].calls(), "a failed write was asked for again");
          Map<String, Object> token = (Map<String, Object>) err.resume;
          assertTrue(token != null && 0 < BinaryTest.num(token.get("offset")),
              "the error carries no token");
          long offset = BinaryTest.num(token.get("offset"));
          Path part = dir.resolve(String.valueOf(token.get("part")));
          assertTrue(Files.exists(part), "the token's partial is gone");
          long held = Files.size(part);
          assertEquals(offset, held, "the partial holds " + held + " bytes, its token " + offset);
          via((u, d, n) -> rest(read, (int) offset), Map.of(), read, null).save(file,
              BinaryTest.ctrl("resume", token), null);
          assertArrayEquals(FULL, Files.readAllBytes(file));
          assertEquals(List.of(), partials(dir));
        });

    add.apply("H44: a partial that cannot be rolled back is not kept", () -> {
      Path dir = BinaryTest.tmpdir();
      Path file = dir.resolve("w.bin");
      BinaryTest.H h = via((u, d, n) -> quarters(read), Map.of(), read, null);
      AtomicInteger truncations = new AtomicInteger();
      SdkError err;
      try (AutoCloseable disk = faulted("pwrite", filling());
          AutoCloseable cutback = faulted("ftruncate", stuck(truncations))) {
        err = BinaryTest.refused(() -> h.save(file, BinaryTest.ctrl("keepPartial", true), null));
      }
      assertEquals("binary_path_refused", err.code, err.getMessage());
      Map<String, Object> token = (Map<String, Object>) err.resume;
      assertNull(token, "the error carries a token from "
          + (token == null ? null : token.get("offset")));
      assertNull(h.token(), "the client holds a token for the slot");
      assertEquals(List.of(), partials(dir), "a partial is left beside the destination");
      assertFalse(Files.exists(file), "the destination was written");
      assertTrue(0 < truncations.get(), "the partial was never cut back");
    });

    add.apply("H44: a restart whose truncation fails lets its answer go", () -> {
      Path dir = BinaryTest.tmpdir();
      AtomicInteger released = new AtomicInteger();
      BinaryHardening.Scripted[] s = {null};
      BinaryTest.H h = via((u, d, n) -> 1 == n ? cut(read, 5000)
          : BinaryHardening.answer(200, BinaryHardening.typed(read, "etag", "\"k2\"",
              "content-length", String.valueOf(RSIZE)), held(released, pieces(FULL))),
          Map.of(), read, s);
      SdkError err;
      try (AutoCloseable cutback = faulted("ftruncate", stuck(new AtomicInteger()))) {
        err = BinaryTest.refused(() -> h.save(dir.resolve("g.bin"),
            BinaryTest.ctrl("keepPartial", true), null));
      }
      assertEquals("binary_path_refused", err.code, err.getMessage());
      assertEquals(2, s[0].calls());
      assertEquals(1, released.get(), "the restart's answer was let go " + released.get()
          + " time(s)");
      assertEquals(List.of(), partials(dir), "a partial is left beside the destination");
      assertNull(h.token(), "the client holds a token for the slot");
    });
  }

  // The fs plugin's write or truncate swapped for a fault until closed. The
  // plugin is found through the feature, since this file compiles without it.
  private static AutoCloseable faulted(String seam, InvocationHandler fault) throws Exception {
    Class<?> fs = ((BinaryFeature) BinaryTest.client(Map.of(), Map.of()).binaryFeature())
        .plugin("fs").getClass();
    Field field = fs.getDeclaredField(seam);
    field.setAccessible(true);
    Object real = field.get(null);
    field.set(null, Proxy.newProxyInstance(fs.getClassLoader(), new Class<?>[] {field.getType()},
        fault));
    return () -> field.set(null, real);
  }

  // A disk that fills: the first write passes, the second writes half of what
  // it is given, and every one after fails.
  private static InvocationHandler filling() {
    AtomicInteger calls = new AtomicInteger();
    return (proxy, method, args) -> {
      ByteBuffer data = (ByteBuffer) args[1];
      int n = calls.incrementAndGet();
      if (2 < n) {
        throw new IOException("No space left on device");
      }
      ByteBuffer some = data.duplicate();
      if (2 == n) {
        some.limit(some.position() + some.remaining() / 2);
      }
      int wrote = ((FileChannel) args[0]).write(some, (Long) args[2]);
      data.position(data.position() + wrote);
      return wrote;
    };
  }

  private static InvocationHandler stuck(AtomicInteger calls) {
    return (proxy, method, args) -> {
      calls.incrementAndGet();
      throw new IOException("Input/output error");
    };
  }

  // The whole file, with a strong validator, a quarter at a time.
  private static Map<String, Object> quarters(BinaryTest.Slot read) {
    int q = RSIZE / 4;
    return opening(read, new AtomicInteger(), pieces(Arrays.copyOfRange(FULL, 0, q),
        Arrays.copyOfRange(FULL, q, 2 * q), Arrays.copyOfRange(FULL, 2 * q, 3 * q),
        Arrays.copyOfRange(FULL, 3 * q, RSIZE)));
  }

  private static String code(Object err) {
    return err instanceof SdkError ? ((SdkError) err).code : null;
  }
}

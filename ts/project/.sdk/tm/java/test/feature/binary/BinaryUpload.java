package JAVAPACKAGE.sdktest;

// Upload sessions: every session entity this SDK has, in its dialect, against
// one listener that serves both dialects by path and misbehaves when a case
// asks it to, and against sessions scripted on system.fetch. Run by
// BinaryTest, which prints the block's counted line.

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertSame;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.junit.jupiter.api.Assertions.fail;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.lang.reflect.Method;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Base64;
import java.util.Collections;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.function.BiFunction;
import java.util.function.Consumer;

import JAVAPACKAGE.core.BinaryDelegate;
import JAVAPACKAGE.core.BinarySourceBase;
import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.ProjectNameSDK;
import JAVAPACKAGE.core.SdkEntity;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.utility.Json;
import JAVAPACKAGE.utility.struct.Struct;

@SuppressWarnings({"unchecked"})
final class BinaryUpload {

  // Cases run and failed.
  static final int[] TALLY = {0, 0};

  private static final int SIZE = 5000;

  private static final String SIGNED = "q8Zt4LmW2xYb";

  record Ref(String entity, Method accessor, String path, String dialect) {}

  private static final class Kept {
    final String id;
    final long size;
    final String dialect;
    final String location;
    byte[] bytes = new byte[0];

    Kept(String id, long size, String dialect, String location) {
      this.id = id;
      this.size = size;
      this.dialect = dialect;
      this.location = location;
    }
  }

  private record Patch(Map<String, String> headers, int length) {}

  // What a case plans for the listener, read by each request as it arrives,
  // in one step under this lock, before a byte is answered.
  private static final Object PLAN = new Object();
  private static String fault = null;

  private static final Map<String, Kept> KEPT = new LinkedHashMap<>();
  private static final List<Patch> PATCHES = Collections.synchronizedList(new ArrayList<>());
  private static final List<String> READS = Collections.synchronizedList(new ArrayList<>());

  private static ServerSocket server;
  private static ServerSocket elsewhere;
  private static String base = "";
  private static String other = "";
  private static List<Ref> found;

  private BinaryUpload() {}

  static byte[] content(int seed) {
    byte[] buf = new byte[SIZE];
    for (int i = 0; i < SIZE; i++) {
      buf[i] = (byte) ((i * 13 + seed) & 255);
    }
    return buf;
  }

  static boolean session(Object ent) {
    return ent instanceof BinaryDelegate.SessionEntity;
  }

  // The session entities, from the client's own config: an entity class that
  // is a session, its create's path, and the dialect its token names. An upload in
  // parts has a suite of its own.
  static synchronized List<Ref> sessions() {
    if (found != null) {
      return found;
    }
    List<Ref> out = new ArrayList<>();
    Map<String, Object> entities = (Map<String, Object>) BinaryTest.config().get("entity");
    for (Map.Entry<String, Method> ae : BinaryTest.accessors().entrySet()) {
      try {
        ProjectNameSDK sdk = BinaryTest.client(Map.of(), Map.of());
        Object ent = ae.getValue().invoke(sdk, new Object[] {null});
        if (!session(ent)) {
          continue;
        }
        Map<String, Object> token = (Map<String, Object>) BinaryTest.call(ent, "token",
            new Class<?>[] {});
        Object points = BinaryTest.mapOf(BinaryTest.mapOf(entities.get(ae.getKey()), "op"),
            "create").get("points");
        if (!(points instanceof List) || ((List<Object>) points).isEmpty()
            || "parts".equals(token.get("dialect"))) {
          continue;
        }
        Object parts = ((Map<String, Object>) ((List<Object>) points).get(0)).get("parts");
        StringBuilder path = new StringBuilder();
        for (Object part : parts instanceof List ? (List<Object>) parts : List.of()) {
          path.append('/').append(part);
        }
        out.add(new Ref(ae.getKey(), ae.getValue(), path.toString(),
            String.valueOf(token.get("dialect"))));
      }
      catch (Exception err) {
        continue;
      }
    }
    found = out;
    return out;
  }

  private static synchronized void listen() throws IOException {
    if (server != null) {
      return;
    }
    server = new ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"));
    elsewhere = new ServerSocket(0, 50, InetAddress.getByName("localhost"));
    accept(server, BinaryUpload::serve);
    accept(elsewhere, (socket) -> {
      try (Socket one = socket) {
        one.getOutputStream().write(("HTTP/1.1 500 Internal Server Error\r\n"
            + "content-length: 0\r\nconnection: close\r\n\r\n")
            .getBytes(StandardCharsets.ISO_8859_1));
      }
      catch (IOException err) {
        // The client went first.
      }
    });
    base = "http://127.0.0.1:" + server.getLocalPort();
    other = "http://localhost:" + elsewhere.getLocalPort();
  }

  private static void accept(ServerSocket listener, Consumer<Socket> serve) {
    Thread accept = new Thread(() -> {
      while (!listener.isClosed()) {
        try {
          Socket socket = listener.accept();
          Thread one = new Thread(() -> serve.accept(socket));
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
  }

  static void close() {
    for (ServerSocket one : new ServerSocket[] {server, elsewhere}) {
      try {
        if (one != null) {
          one.close();
        }
      }
      catch (IOException err) {
        // Closed as far as it can be.
      }
    }
  }

  private static String dialectOf(String url) {
    for (Ref ref : sessions()) {
      if (url.startsWith(ref.path())) {
        return ref.dialect();
      }
    }
    return "";
  }

  private static String line(InputStream in) throws IOException {
    StringBuilder out = new StringBuilder();
    for (int b = in.read(); 0 <= b; b = in.read()) {
      if ('\n' == b) {
        return out.toString().replaceFirst("\r$", "");
      }
      out.append((char) b);
    }
    return 0 == out.length() ? null : out.toString();
  }

  private static byte[] body(InputStream in, Map<String, String> headers, int stop)
      throws IOException {
    ByteArrayOutputStream out = new ByteArrayOutputStream();
    if ("chunked".equalsIgnoreCase(headers.getOrDefault("transfer-encoding", ""))) {
      for (String size = line(in); size != null; size = line(in)) {
        int n = Integer.parseInt(size.split(";")[0].trim(), 16);
        if (0 == n) {
          line(in);
          break;
        }
        out.write(in.readNBytes(n));
        line(in);
        if (0 <= stop && stop <= out.size()) {
          return out.toByteArray();
        }
      }
      return out.toByteArray();
    }
    long length = Long.parseLong(headers.getOrDefault("content-length", "0"));
    byte[] buf = new byte[500];
    while (out.size() < length) {
      int n = in.read(buf, 0, (int) Math.min(buf.length, length - out.size()));
      if (n < 0) {
        break;
      }
      out.write(buf, 0, n);
      if (0 <= stop && stop <= out.size()) {
        break;
      }
    }
    return out.toByteArray();
  }

  private static void answer(OutputStream out, int status, Map<String, String> headers,
      String json) throws IOException {
    byte[] body = json == null ? new byte[0] : json.getBytes(StandardCharsets.UTF_8);
    StringBuilder head = new StringBuilder("HTTP/1.1 " + status + " S\r\n");
    for (Map.Entry<String, String> e : headers.entrySet()) {
      head.append(e.getKey()).append(": ").append(e.getValue()).append("\r\n");
    }
    if (json != null) {
      head.append("content-type: application/json\r\n");
    }
    head.append("content-length: ").append(body.length).append("\r\nconnection: close\r\n\r\n");
    out.write(head.toString().getBytes(StandardCharsets.ISO_8859_1));
    out.write(body);
    out.flush();
  }

  private static String record(Kept k) {
    return "{\"id\":\"" + k.id + "\",\"size\":" + k.size + ",\"offset\":" + k.bytes.length + "}";
  }

  private static void serve(Socket socket) {
    try (Socket one = socket) {
      InputStream in = one.getInputStream();
      String request = line(in);
      if (request == null) {
        return;
      }
      String[] parts = request.split(" ");
      String method = parts[0];
      String url = parts[1].split("\\?")[0];
      Map<String, String> headers = new LinkedHashMap<>();
      for (String h = line(in); !"".equals(h); h = line(in)) {
        // Who leaves before its request is whole has asked nothing.
        if (h == null) {
          return;
        }
        int colon = h.indexOf(':');
        if (0 < colon) {
          headers.put(h.substring(0, colon).trim().toLowerCase(Locale.ROOT), h.substring(colon + 1).trim());
        }
      }
      String planned;
      synchronized (PLAN) {
        planned = fault;
        if ("PATCH".equals(method) && ("drop".equals(planned) || "advance".equals(planned))) {
          fault = null;
        }
      }
      String dialect = dialectOf(url);
      String id = url.substring(url.lastIndexOf('/') + 1);
      OutputStream out = one.getOutputStream();

      if ("drop".equals(planned) && "PATCH".equals(method)) {
        byte[] got = body(in, headers, 1000);
        synchronized (KEPT) {
          Kept k = KEPT.get(id);
          if (k != null) {
            byte[] next = Arrays.copyOf(k.bytes, k.bytes.length + Math.min(600, got.length));
            System.arraycopy(got, 0, next, k.bytes.length, Math.min(600, got.length));
            k.bytes = next;
          }
        }
        one.setSoLinger(true, 0);
        return;
      }

      byte[] body = body(in, headers, -1);
      Map<String, String> own = new LinkedHashMap<>();
      if ("tus".equals(dialect)) {
        own.put("tus-resumable", "1.0.0");
      }
      if ("POST".equals(method)) {
        Object spec = Json.parse(new String(body, StandardCharsets.UTF_8));
        String location;
        Kept k;
        synchronized (KEPT) {
          String made = "s" + KEPT.size();
          location = "elsewhere".equals(planned)
              ? other + url + "/" + made + "?signature=" + SIGNED : url + "/" + made;
          k = new Kept(made, ((Number) ((Map<String, Object>) spec).get("size")).longValue(),
              dialect, location);
          KEPT.put(made, k);
        }
        Map<String, String> h = new LinkedHashMap<>(own);
        h.put("location", location);
        answer(out, 201, h, record(k));
        return;
      }
      Kept k;
      synchronized (KEPT) {
        k = KEPT.get(id);
      }
      if (k == null || "expire".equals(planned)
          || ("lapse".equals(planned) && "PATCH".equals(method))) {
        answer(out, 404, Map.of(), "{\"error\":\"gone\"}");
        return;
      }
      if ("GET".equals(method)) {
        READS.add(id);
        Map<String, String> h = new LinkedHashMap<>(own);
        synchronized (KEPT) {
          if ("ietf".equals(k.dialect)) {
            h.put("upload-offset", String.valueOf(k.bytes.length));
          }
          if ("limit".equals(planned)) {
            h.put("upload-limit", "max-append-size=1024");
          }
          answer(out, 200, h, record(k));
        }
        return;
      }
      if ("DELETE".equals(method)) {
        synchronized (KEPT) {
          KEPT.remove(id);
        }
        answer(out, 204, own, null);
        return;
      }
      PATCHES.add(new Patch(headers, body.length));
      String type = headers.getOrDefault("content-type", "");
      if ("tus".equals(k.dialect) && (!"1.0.0".equals(headers.get("tus-resumable"))
          || !"application/offset+octet-stream".equals(type))) {
        answer(out, 412, own, null);
        return;
      }
      if ("ietf".equals(k.dialect) && (!"11".equals(headers.get("upload-draft-interop-version"))
          || !"application/partial-upload".equals(type))) {
        answer(out, 400, Map.of(), null);
        return;
      }
      synchronized (KEPT) {
        if ("advance".equals(planned)) {
          k.bytes = concat(k.bytes, Arrays.copyOf(body, Math.min(100, body.length)));
        }
        long offset = Long.parseLong(headers.getOrDefault("upload-offset", "-1"));
        if (offset != k.bytes.length) {
          Map<String, String> h = new LinkedHashMap<>(own);
          h.put("upload-offset", String.valueOf(k.bytes.length));
          if ("ietf".equals(k.dialect)) {
            h.put("upload-complete", "?0");
          }
          answer(out, 409, h, null);
          return;
        }
        k.bytes = concat(k.bytes, body);
        boolean complete = k.bytes.length == k.size;
        if ("ietf".equals(k.dialect) && complete != "?1".equals(headers.get("upload-complete"))) {
          answer(out, 400, Map.of(), null);
          return;
        }
        Map<String, String> h = new LinkedHashMap<>(own);
        h.put("upload-offset", String.valueOf(k.bytes.length));
        if ("ietf".equals(k.dialect)) {
          h.put("upload-complete", complete ? "?1" : "?0");
        }
        answer(out, 204, h, null);
      }
    }
    catch (Exception err) {
      // The client went first.
    }
  }

  static byte[] concat(byte[] a, byte[] b) {
    byte[] out = Arrays.copyOf(a, a.length + b.length);
    System.arraycopy(b, 0, out, a.length, b.length);
    return out;
  }

  private static ProjectNameSDK client(String url, Map<String, Object> opts,
      Map<String, Object> sdkopts) {
    Map<String, Object> binary = new LinkedHashMap<>(opts);
    binary.put("active", true);
    Map<String, Object> options = new LinkedHashMap<>();
    options.put("auth", new LinkedHashMap<>(Map.of("active", false)));
    options.putAll(sdkopts);
    options.put("base", url);
    options.put("feature", new LinkedHashMap<>(Map.of("binary", binary)));
    return new ProjectNameSDK(RunnerSupport.atPath(options));
  }

  private static ProjectNameSDK client(Map<String, Object> opts) {
    return client(base, opts, Map.of());
  }

  private static Map<String, Object> session(Object... pairs) {
    return Map.of("session", BinaryTest.ctrl(pairs));
  }

  private static SdkEntity entity(ProjectNameSDK sdk, Ref ref) throws Exception {
    return (SdkEntity) ref.accessor().invoke(sdk, new Object[] {null});
  }

  private static SdkEntity opened(ProjectNameSDK sdk, Ref ref, long size) throws Exception {
    SdkEntity ent = entity(sdk, ref);
    ent.create(new LinkedHashMap<>(Map.of("size", size)), null);
    return ent;
  }

  static Object send(Object ent, Object source, Map<String, Object> opts,
      Map<String, Object> ctrl) throws Exception {
    return BinaryTest.call(ent, "send", new Class<?>[] {Object.class, Map.class, Map.class},
        source, opts, ctrl);
  }

  static Map<String, Object> token(Object ent) throws Exception {
    return (Map<String, Object>) BinaryTest.call(ent, "token", new Class<?>[] {});
  }

  static Object resume(Object ent, Object token) throws Exception {
    return BinaryTest.call(ent, "resume", new Class<?>[] {Object.class}, token);
  }

  private static byte[] stored(SdkEntity ent) {
    Object id = ((Map<String, Object>) ent.data()).get("id");
    synchronized (KEPT) {
      Kept k = KEPT.get(String.valueOf(id));
      return k == null ? null : k.bytes.clone();
    }
  }

  // The arguments outside their path that both endpoints send() calls declare.
  private static List<BinaryArguments.Arg> arguments(Ref ref) {
    List<Map<String, Object>> reads = BinaryTest.points(ref.entity(), "load");
    for (String opname : List.of("update", "patch", "create")) {
      for (Map<String, Object> point : BinaryTest.points(ref.entity(), opname)) {
        if (!reads.isEmpty() && BinaryTest.rawBinary(BinaryTest.mapOf(point, "body"))) {
          List<BinaryArguments.Arg> others = BinaryArguments.slotArgs(point);
          return BinaryArguments.slotArgs(reads.get(0)).stream()
              .filter((arg) -> others.stream().anyMatch(arg::same)).toList();
        }
      }
    }
    return List.of();
  }

  private static String plugin(Ref ref) {
    return "tus".equals(ref.dialect()) ? "session-tus" : "session-rufh";
  }

  private static String masked(ProjectNameSDK sdk, Object value) {
    return Struct.jsonify(sdk.getUtility().clean.apply(sdk.getRootCtx(), value));
  }

  private static Iterator<Object> chunks(byte[] content, int size) {
    List<Object> out = new ArrayList<>();
    for (int i = 0; i < content.length; i += size) {
      out.add(Arrays.copyOfRange(content, i, Math.min(content.length, i + size)));
    }
    return out.iterator();
  }

  private static String sha256Of(byte[] bytes) throws Exception {
    return Base64.getEncoder().encodeToString(MessageDigest.getInstance("SHA-256").digest(bytes));
  }

  private static SdkError conflicted(BinaryTest.Run run, String why) throws Exception {
    SdkError err = BinaryTest.refused(run);
    assertEquals("binary_session_conflict", err.code, why + ": " + err.getMessage());
    assertEquals(409, err.status, why);
    return err;
  }

  // A session server on system.fetch that keeps one upload and answers as
  // its dialect does, unless the case's script answers first.
  private record Said(int status, Map<String, String> headers, String body) {}

  @FunctionalInterface
  private interface ReadScript {
    Said read(Scripted s);
  }

  @FunctionalInterface
  private interface AppendScript {
    Said append(Scripted s, long offset, byte[] body, boolean last);
  }

  private static final class Scripted {
    final Ref ref;
    final ReadScript onRead;
    final AppendScript onAppend;
    long size = 0;
    byte[] bytes = new byte[0];
    int patches = 0;
    int reads = 0;
    final List<String> puts = new ArrayList<>();
    boolean complete = false;
    String location;
    String asked;

    Scripted(Ref ref, ReadScript onRead, AppendScript onAppend) {
      this.ref = ref;
      this.onRead = onRead;
      this.onAppend = onAppend;
    }

    boolean tus() {
      return "tus".equals(this.ref.dialect());
    }

    Map<String, String> done(boolean done) {
      Map<String, String> out = new LinkedHashMap<>();
      if (!tus()) {
        out.put("upload-complete", done ? "?1" : "?0");
      }
      return out;
    }

    Map<String, Object> say(Said said) {
      Map<String, Object> headers = new LinkedHashMap<>();
      headers.put("content-type", "application/json");
      if (tus()) {
        headers.put("tus-resumable", "1.0.0");
      }
      if (said.headers() != null) {
        headers.putAll(said.headers());
      }
      Map<String, Object> out = new LinkedHashMap<>();
      out.put("status", said.status());
      out.put("statusText", "S");
      out.put("headers", headers);
      String text = said.body() == null ? "" : said.body();
      out.put("body", text);
      out.put("json", (java.util.function.Supplier<Object>) () ->
          text.isEmpty() ? null : Json.parseOrNull(text));
      return out;
    }

    String record() {
      return "{\"id\":\"s1\",\"size\":" + this.size + ",\"offset\":" + this.bytes.length + "}";
    }

    Map<String, Object> fetch(String url, Map<String, Object> def) {
      String method = String.valueOf(def.getOrDefault("method", "GET")).toUpperCase(Locale.ROOT);
      byte[] body = bodyOf(def.get("body"));
      Map<String, Object> headers = BinaryTest.mapOf(def, "headers");
      if ("POST".equals(method)) {
        Object spec = Json.parse(new String(body, StandardCharsets.UTF_8));
        this.size = ((Number) ((Map<String, Object>) spec).get("size")).longValue();
        this.complete = tus() && 0 == this.size;
        this.asked = url;
        String at = this.location != null ? this.location
            : java.net.URI.create(url).getPath() + "/s1";
        return say(new Said(201, Map.of("location", at),
            "{\"id\":\"s1\",\"size\":" + this.size + ",\"offset\":0}"));
      }
      if ("GET".equals(method)) {
        this.reads++;
        Said said = this.onRead == null ? null : this.onRead.read(this);
        if (said == null) {
          Map<String, String> h = new LinkedHashMap<>(done(this.complete));
          h.put("upload-offset", String.valueOf(this.bytes.length));
          said = new Said(200, h, record());
        }
        return say(said);
      }
      this.patches++;
      String complete = JAVAPACKAGE.core.Response.headerValue(headers, "upload-complete");
      this.puts.add(complete);
      long offset = Long.parseLong(JAVAPACKAGE.core.Response.headerValue(headers,
          "upload-offset"));
      boolean last = "?1".equals(complete);
      Said scripted = this.onAppend == null ? null : this.onAppend.append(this, offset, body, last);
      if (scripted != null) {
        return say(scripted);
      }
      if (offset != this.bytes.length) {
        return say(new Said(409, Map.of("upload-offset", String.valueOf(this.bytes.length)),
            null));
      }
      this.bytes = concat(this.bytes, body);
      this.complete = this.bytes.length == this.size && (tus() || last);
      Map<String, String> h = new LinkedHashMap<>(done(this.complete));
      h.put("upload-offset", String.valueOf(this.bytes.length));
      return say(new Said(204, h, null));
    }

    Map<String, Object> system() {
      BiFunction<String, Map<String, Object>, Object> fn = this::fetch;
      return BinaryTest.ctrl("system", BinaryTest.ctrl("fetch", fn));
    }
  }

  private static Map<String, Object> answered() {
    return Map.of("status", 200, "statusText", "OK",
        "headers", Map.of("content-type", "application/json"), "body", "{}",
        "json", (java.util.function.Supplier<Object>) () -> new LinkedHashMap<>());
  }

  static byte[] bodyOf(Object body) {
    try {
      return body == null ? new byte[0] : body instanceof byte[] ? (byte[]) body
          : body instanceof InputStream ? ((InputStream) body).readAllBytes()
          : String.valueOf(body).getBytes(StandardCharsets.UTF_8);
    }
    catch (IOException err) {
      throw new IllegalStateException("the body could not be read");
    }
  }

  private static Scripted scripted(Ref ref) {
    return new Scripted(ref, null, null);
  }

  private record Opened(ProjectNameSDK sdk, SdkEntity ent) {}

  private static Opened scriptedOpen(Ref ref, Scripted s, Map<String, Object> opts, long size,
      Map<String, Object> sdkopts) throws Exception {
    Map<String, Object> all = new LinkedHashMap<>(sdkopts);
    all.putAll(s.system());
    ProjectNameSDK sdk = client("http://api.test", opts, all);
    return new Opened(sdk, opened(sdk, ref, size));
  }

  private static Opened scriptedOpen(Ref ref, Scripted s, Map<String, Object> opts)
      throws Exception {
    return scriptedOpen(ref, s, opts, SIZE, Map.of());
  }

  // A caller's stream that says whether it was let go.
  private static final class CallerStream extends InputStream {
    final int total;
    int given = 0;
    boolean closed = false;

    CallerStream(int total) {
      this.total = total;
    }

    @Override
    public int read() {
      byte[] one = new byte[1];
      int n = read(one, 0, 1);
      return n < 0 ? -1 : one[0] & 0xff;
    }

    @Override
    public int read(byte[] buf, int off, int len) {
      if (this.closed || this.total <= this.given) {
        return -1;
      }
      int n = Math.min(len, Math.min(500, this.total - this.given));
      Arrays.fill(buf, off, off + n, (byte) (this.given & 255));
      this.given += n;
      return n;
    }

    @Override
    public void close() {
      this.closed = true;
    }
  }

  // A file whose first reader waits for the second, as the reader of a transport
  // that goes on with a request after its answer may.
  private static final class Overlapped extends BinarySourceBase {
    final byte[] content;
    final CountDownLatch inside = new CountDownLatch(1);
    final CountDownLatch second = new CountDownLatch(1);
    volatile Thread late;
    private int opened = 0;

    Overlapped(byte[] content) {
      super("bytes", null, null);
      this.content = content;
    }

    @Override
    public long size() {
      return this.content.length;
    }

    @Override
    public boolean replayable() {
      return true;
    }

    @Override
    public InputStream open(Context ctx) {
      return openAt(ctx, 0);
    }

    @Override
    public synchronized InputStream openAt(Context ctx, long offset) {
      int nth = ++this.opened;
      return new ByteArrayInputStream(this.content, (int) offset,
          this.content.length - (int) offset) {
        @Override
        public synchronized int read(byte[] buf, int off, int len) {
          try {
            if (1 == nth) {
              inside.countDown();
              second.await(10, TimeUnit.SECONDS);
            }
            else if (2 == nth) {
              second.countDown();
              late.join(200);
            }
          }
          catch (InterruptedException err) {
            Thread.currentThread().interrupt();
          }
          return super.read(buf, off, len);
        }
      };
    }
  }

  private static Map<String, Object> opts(Object... pairs) {
    return BinaryTest.ctrl(pairs);
  }

  @FunctionalInterface
  private interface RefRun {
    void run(Ref ref) throws Exception;
  }

  private record RefCase(String name, RefRun run) {}

  private static final String HELD_ARGUMENTS = "send() takes the arguments its entity's match holds";

  // A session the server dropped after its first append, and its token.
  private static Map<String, Object> dropped(Ref ref, Scripted s, byte[] content)
      throws Exception {
    Opened o = scriptedOpen(ref, s, session("chunk", 1000, "attempts", 1));
    assertNotNull(BinaryTest.refused(() -> send(o.ent(), content, null, null)));
    return (Map<String, Object>) Json.parse(Struct.jsonify(token(o.ent())));
  }

  private static void plan(String what) {
    synchronized (PLAN) {
      fault = what;
    }
  }

  private static List<RefCase> all() {
    List<RefCase> cases = new ArrayList<>();

    cases.add(new RefCase("send() moves the whole source in chunks, with the dialect's own "
        + "headers", (ref) -> {
      ProjectNameSDK sdk = client(session("chunk", 1000));
      SdkEntity ent = opened(sdk, ref, SIZE);
      List<Map<String, Object>> seen = new ArrayList<>();
      Consumer<Map<String, Object>> progress = seen::add;
      assertSame(ent, send(ent, content(1), null, opts("progress", progress)));
      assertArrayEquals(content(1), stored(ent));
      assertEquals(5, PATCHES.size());
      Map<String, String> last = PATCHES.get(PATCHES.size() - 1).headers();
      if ("tus".equals(ref.dialect())) {
        assertEquals("1.0.0", last.get("tus-resumable"));
      }
      else {
        assertEquals("?1", last.get("upload-complete"));
        assertEquals("?0", PATCHES.get(0).headers().get("upload-complete"));
      }
      assertEquals(SIZE, BinaryTest.num(seen.get(seen.size() - 1).get("count")));
    }));

    cases.add(new RefCase(HELD_ARGUMENTS, (ref) -> {
      List<BinaryArguments.Arg> args = arguments(ref);
      List<List<String>> sent = Collections.synchronizedList(new ArrayList<>());
      Scripted s = scripted(ref);
      BiFunction<String, Map<String, Object>, Object> fetch = (url, def) -> {
        if (!"POST".equals(def.get("method"))) {
          sent.add(BinaryArguments.carried(url, def, args));
        }
        return s.fetch(url, def);
      };
      SdkEntity ent = opened(client("http://api.test", session("chunk", 2000),
          BinaryTest.ctrl("system", BinaryTest.ctrl("fetch", fetch))), ref, SIZE);
      Map<String, Object> match = new LinkedHashMap<>((Map<String, Object>) ent.match());
      match.putAll(BinaryArguments.named(args));
      ent.match(match);
      send(ent, content(16), null, null);
      assertArrayEquals(content(16), s.bytes);
      assertTrue(0 < s.patches && 0 < s.reads, s.patches + " append(s), " + s.reads + " read(s)");
      assertEquals(Collections.nCopies(s.patches + s.reads, BinaryArguments.expected(args)), sent);
    }));

    cases.add(new RefCase("a dropped append resumes from the offset the server holds", (ref) -> {
      if (!BinaryTest.has("fs")) {
        return;
      }
      Path file = BinaryTest.tmpdir().resolve("up.bin");
      Files.write(file, content(2));
      ProjectNameSDK sdk = client(session("chunk", 2000));
      SdkEntity ent = opened(sdk, ref, SIZE);
      plan("drop");
      send(ent, sdk.binary.path(file.toString()), null, null);
      assertArrayEquals(content(2), stored(ent));
    }));

    cases.add(new RefCase("a stream source that failed after bytes left is spent, never "
        + "buffered", (ref) -> {
      if (!BinaryTest.has("stream")) {
        return;
      }
      ProjectNameSDK sdk = client(session("chunk", 2000));
      SdkEntity ent = opened(sdk, ref, SIZE);
      plan("drop");
      Object src = sdk.binary.stream(chunks(content(3), 500), opts("size", SIZE));
      assertEquals("binary_source_spent", BinaryTest.refused(() -> send(ent, src, null, null))
          .code);
      assertEquals(1, READS.size());
    }));

    cases.add(new RefCase("a 409 moves the append to the offset read after it", (ref) -> {
      ProjectNameSDK sdk = client(session("chunk", 1000));
      SdkEntity ent = opened(sdk, ref, SIZE);
      plan("advance");
      send(ent, content(4), null, null);
      assertArrayEquals(content(4), stored(ent));
      assertEquals(2, READS.size());
    }));

    cases.add(new RefCase("an expired session is final, with its status", (ref) -> {
      for (String lapse : List.of("expire", "lapse")) {
        ProjectNameSDK sdk = client(Map.of());
        SdkEntity ent = opened(sdk, ref, SIZE);
        plan(lapse);
        SdkError err = BinaryTest.refused(() -> send(ent, content(5), null, null));
        assertEquals("binary_session_expired", err.code, lapse);
        assertEquals(404, err.status, lapse);
      }
    }));

    cases.add(new RefCase("a token resumes the session in another client", (ref) -> {
      ProjectNameSDK sdk = client(session("chunk", 2000, "attempts", 1));
      SdkEntity ent = opened(sdk, ref, SIZE);
      plan("drop");
      assertNotNull(BinaryTest.refused(() -> send(ent, content(6), null, null)));
      Map<String, Object> token = (Map<String, Object>) Json.parse(Struct.jsonify(token(ent)));
      assertEquals("session", token.get("binary$"));
      assertEquals(ref.entity(), token.get("entity"));
      Object again = resume(entity(client(session("chunk", 2000)), ref), token);
      send(again, content(6), null, null);
      synchronized (KEPT) {
        assertArrayEquals(content(6),
            KEPT.get(String.valueOf(((Map<String, Object>) token.get("match")).get("id"))).bytes);
      }
    }));

    cases.add(new RefCase("a token on the server its operations declare resumes there", (ref) -> {
      List<Map<String, Object>> points = new ArrayList<>();
      Map<String, Object> entities = (Map<String, Object>) BinaryTest.config().get("entity");
      for (Object op : BinaryTest.mapOf(entities.get(ref.entity()), "op").values()) {
        points.addAll((List<Map<String, Object>>) ((Map<String, Object>) op).get("points"));
      }
      List<Object> held = new ArrayList<>();
      for (Map<String, Object> point : points) {
        held.add(point.put("servers", List.of(Map.of("url", base))));
      }
      try {
        SdkEntity ent = opened(client("", session("chunk", 2000, "attempts", 1), Map.of()), ref, SIZE);
        plan("drop");
        assertNotNull(BinaryTest.refused(() -> send(ent, content(10), null, null)));
        Map<String, Object> token = (Map<String, Object>) Json.parse(Struct.jsonify(token(ent)));
        assertTrue(String.valueOf(token.get("url")).startsWith(base), String.valueOf(token));
        SdkEntity own = entity(client("", session("chunk", 2000, "attempts", 1), Map.of()), ref);
        send(resume(own, token), content(10), null, null);
        synchronized (KEPT) {
          assertArrayEquals(content(10),
              KEPT.get(String.valueOf(((Map<String, Object>) token.get("match")).get("id"))).bytes);
        }
        Map<String, Object> away = new LinkedHashMap<>(token);
        away.put("url", other + "/x");
        assertEquals("binary_resume_invalid", BinaryTest.refused(() -> resume(own, away)).code);
      }
      finally {
        for (int i = 0; i < points.size(); i++) {
          if (held.get(i) == null) {
            points.get(i).remove("servers");
          }
          else {
            points.get(i).put("servers", held.get(i));
          }
        }
      }
    }));

    cases.add(new RefCase("a token for another entity, or none, is refused", (ref) -> {
      SdkEntity ent = entity(client(Map.of()), ref);
      List<Object> tokens = new ArrayList<>();
      tokens.add(null);
      tokens.add(opts("binary$", "session", "entity", "other", "dialect", ref.dialect(),
          "match", Map.of(), "offset", 0));
      tokens.add(opts("binary$", "session", "entity", ref.entity(), "dialect", ref.dialect(),
          "match", Map.of("id", Map.of()), "offset", 0));
      tokens.add(opts("binary$", "session", "entity", ref.entity(), "dialect", ref.dialect(),
          "match", Map.of(), "offset", -1));
      for (Object token : tokens) {
        assertEquals("binary_resume_invalid",
            BinaryTest.refused(() -> resume(ent, token)).code, String.valueOf(token));
      }
    }));

    cases.add(new RefCase("a session on another origin is refused, and its URL is a secret",
        (ref) -> {
      ProjectNameSDK sdk = client(Map.of());
      plan("elsewhere");
      SdkEntity ent = opened(sdk, ref, SIZE);
      plan(null);
      String told;
      synchronized (KEPT) {
        told = KEPT.get(String.valueOf(((Map<String, Object>) ent.data()).get("id"))).location;
      }
      assertFalse(masked(sdk, Map.of("told", told)).contains(told), told);
      List<Object> forms = List.of(told, told.substring("http://".length()), "signature=" + SIGNED, SIGNED);
      String hidden = Struct.jsonify(Collections.nCopies(forms.size(), "[redacted]"));
      assertEquals(hidden, masked(sdk, forms));
      assertEquals("binary_redirect_refused",
          BinaryTest.refused(() -> send(ent, content(7), null, null)).code);
      String url = String.valueOf(token(ent).get("url"));
      assertTrue(url.startsWith(other), url);
      assertFalse(masked(sdk, Map.of("url", url)).contains(url), url);
      ProjectNameSDK later = client(opts("hosts", List.of("localhost")));
      resume(entity(later, ref), token(ent));
      assertEquals(hidden, masked(later, forms));
    }));

    cases.add(new RefCase("write: false refuses before any request", (ref) -> {
      SdkEntity ent = opened(client(opts("write", false)), ref, SIZE);
      PATCHES.clear();
      assertEquals("binary_denied", BinaryTest.refused(() -> send(ent, content(8), null, null))
          .code);
      assertEquals(0, PATCHES.size());
    }));

    cases.add(new RefCase("a server's max-append-size bounds each append", (ref) -> {
      if (!"ietf".equals(ref.dialect())) {
        return;
      }
      ProjectNameSDK sdk = client(session("chunk", 4000));
      SdkEntity ent = opened(sdk, ref, SIZE);
      plan("limit");
      send(ent, content(9), null, null);
      synchronized (PATCHES) {
        for (Patch p : PATCHES) {
          assertTrue(p.length() <= 1024, String.valueOf(p.length()));
        }
      }
      assertArrayEquals(content(9), stored(ent));
    }));

    cases.add(new RefCase("send() names the dialect's plugin when the SDK lacks it", (ref) -> {
      if (BinaryTest.has(plugin(ref))) {
        return;
      }
      SdkEntity ent = opened(client(Map.of()), ref, SIZE);
      SdkError err = BinaryTest.refused(() -> send(ent, content(10), null, null));
      assertEquals("binary_feature_inactive", err.code);
      assertTrue(err.getMessage().contains(plugin(ref) + " plugin"), err.getMessage());
    }));

    // What a session server, a token or the caller's own code may not do to a
    // send(): each case scripts the server on system.fetch, so none depends on
    // the listener above or on a clock.

    cases.add(new RefCase("H32: an append answered with an offset past what it sent is refused "
        + "for good", (ref) -> {
      Scripted s = new Scripted(ref, null, (t, offset, body, last) -> {
        t.bytes = concat(t.bytes, body);
        return new Said(204, Map.of("upload-offset", String.valueOf(SIZE)), null);
      });
      Opened o = scriptedOpen(ref, s, session("chunk", 1000));
      conflicted(() -> send(o.ent(), content(11), null, null), "offset past the bytes sent");
      assertEquals(1, s.patches);
      assertEquals(1000, s.bytes.length);
    }));

    cases.add(new RefCase("H32: an offset read past the size is refused before any append",
        (ref) -> {
      Scripted s = new Scripted(ref, (t) -> new Said(200, Map.of("upload-offset", "999999"),
          "{\"id\":\"s1\",\"size\":" + t.size + ",\"offset\":999999}"), null);
      Opened o = scriptedOpen(ref, s, session("chunk", 1000));
      conflicted(() -> send(o.ent(), content(12), null, null), "read past the size");
      assertEquals(0, s.patches);
    }));

    cases.add(new RefCase("H32: an offset that does not fit a safe integer is refused, read or "
        + "answered", (ref) -> {
      String huge = "99999999999999999999";
      Scripted read = new Scripted(ref, (t) -> new Said(200, Map.of("upload-offset", huge),
          "{\"id\":\"s1\",\"size\":" + t.size + "}"), null);
      Opened first = scriptedOpen(ref, read, Map.of());
      conflicted(() -> send(first.ent(), content(13), null, null), "read");
      assertEquals(0, read.patches);
      Scripted answered = new Scripted(ref, null,
          (t, offset, body, last) -> new Said(204, Map.of("upload-offset", huge), null));
      Opened second = scriptedOpen(ref, answered, session("chunk", 1000));
      assertTrue(conflicted(() -> send(second.ent(), content(13), null, null), "answered")
          .getMessage().contains("safe integer"));
      assertEquals(1, answered.patches);
    }));

    cases.add(new RefCase("H32: a 409 is judged by the offset read after it, never by its own "
        + "header", (ref) -> {
      Scripted s = new Scripted(ref, null, (t, offset, body, last) ->
          new Said(409, Map.of("upload-offset", String.valueOf(SIZE)), null));
      Opened o = scriptedOpen(ref, s, session("chunk", 1000, "attempts", 3));
      BinaryTest.refused(() -> send(o.ent(), content(14), null, null));
      assertEquals(0, s.bytes.length);
      assertEquals(3, s.patches);
      assertEquals(3, s.reads);
    }));

    cases.add(new RefCase("H32: an append answered without the offset it reached is refused",
        (ref) -> {
      Scripted s = new Scripted(ref, null, (t, offset, body, last) -> {
        t.bytes = concat(t.bytes, body);
        return new Said(204, Map.of(), null);
      });
      Opened o = scriptedOpen(ref, s, session("chunk", 1000));
      assertTrue(conflicted(() -> send(o.ent(), content(15), null, null), "no offset")
          .getMessage().contains("without the offset"));
      assertEquals(1, s.patches);
    }));

    cases.add(new RefCase("H32: an offset short of what was sent is continued from", (ref) -> {
      Scripted s = new Scripted(ref, null, (t, offset, body, last) -> {
        if (offset != t.bytes.length) {
          return null;
        }
        byte[] taken = body.length <= 100 ? body : Arrays.copyOf(body, body.length - 100);
        t.bytes = concat(t.bytes, taken);
        t.complete = t.bytes.length == t.size && (t.tus() || last);
        Map<String, String> h = new LinkedHashMap<>(t.done(t.complete));
        h.put("upload-offset", String.valueOf(t.bytes.length));
        return new Said(204, h, null);
      });
      Opened o = scriptedOpen(ref, s, session("chunk", 1000));
      send(o.ent(), content(16), null, null);
      assertArrayEquals(content(16), s.bytes);
    }));

    cases.add(new RefCase("bytes that a transport reads after its answer leave the digest of the "
        + "session as it is", (ref) -> {
      Scripted s = scripted(ref);
      Overlapped source = new Overlapped(content(18));
      BiFunction<String, Map<String, Object>, Object> fetch = (url, def) -> {
        if (!"PATCH".equalsIgnoreCase(String.valueOf(def.get("method"))) || source.late != null) {
          return s.fetch(url, def);
        }
        source.late = new Thread(() -> bodyOf(def.get("body")));
        source.late.setUncaughtExceptionHandler((thread, err) -> { });
        source.late.start();
        try {
          assertTrue(source.inside.await(10, TimeUnit.SECONDS), "the body was not read");
        }
        catch (InterruptedException err) {
          Thread.currentThread().interrupt();
        }
        s.bytes = Arrays.copyOf(source.content, 300);
        return s.say(new Said(500, null, null));
      };
      ProjectNameSDK sdk = client("http://api.test", session("chunk", 1000),
          BinaryTest.ctrl("system", BinaryTest.ctrl("fetch", fetch)));
      SdkEntity ent = opened(sdk, ref, SIZE);
      send(ent, source, null, null);
      assertArrayEquals(source.content, s.bytes);
      assertEquals(BinaryTest.sha("sha-256", source.content),
          "sha-256=:" + token(ent).get("sha256") + ":");
    }));

    cases.add(new RefCase("H32: an append the server takes no bytes of is a failure", (ref) -> {
      Scripted s = new Scripted(ref, null, (t, offset, body, last) -> {
        if (20 < t.patches) {
          return new Said(410, null, "{}");
        }
        Map<String, String> h = new LinkedHashMap<>(t.done(false));
        h.put("upload-offset", String.valueOf(t.bytes.length));
        return new Said(204, h, null);
      });
      Opened o = scriptedOpen(ref, s, session("chunk", 1000, "attempts", 3));
      conflicted(() -> send(o.ent(), content(17), null, null), "no advance");
      assertEquals(3, s.patches);
    }));

    cases.add(new RefCase("H32: an empty source completes the session the dialect's way",
        (ref) -> {
      for (boolean streamed : new boolean[] { false, BinaryTest.has("stream") }) {
        Scripted s = scripted(ref);
        Opened o = scriptedOpen(ref, s, Map.of(), 0, Map.of());
        Object source = streamed ? o.sdk().binary.stream(List.of(), Map.of("size", 0)) : new byte[0];
        assertSame(o.ent(), send(o.ent(), source, null, null));
        assertEquals("ietf".equals(ref.dialect()) ? List.of("?1") : List.of(), s.puts);
        assertTrue(s.complete, "the server does not hold the upload complete");
      }
    }));

    cases.add(new RefCase("a stream that declares no bytes and gives some is refused by send()",
        (ref) -> {
      if (!BinaryTest.has("stream")) {
        return;
      }
      Scripted s = scripted(ref);
      Opened o = scriptedOpen(ref, s, Map.of(), 0, Map.of());
      Object source = o.sdk().binary.stream(List.of(new byte[3]), Map.of("size", 0));
      assertEquals("binary_source_refused",
          BinaryTest.refused(() -> send(o.ent(), source, null, null)).code);
      assertEquals(0, s.patches);
    }));

    cases.add(new RefCase("a send given up on as its stream stalls ends at once", (ref) -> {
      if (!BinaryTest.has("stream")) {
        return;
      }
      Opened o = scriptedOpen(ref, scripted(ref), Map.of(), 0, Map.of());
      java.util.concurrent.CountDownLatch never = new java.util.concurrent.CountDownLatch(1);
      Object source = o.sdk().binary.stream(BinaryHardening.stalled(never), Map.of("size", 0));
      BinaryHardening.endsAtOnce(never, (signal) -> send(o.ent(), source, null, signal));
    }));

    cases.add(new RefCase("H32: the IETF upload ends only when the server says it is complete",
        (ref) -> {
      if (!"ietf".equals(ref.dialect())) {
        return;
      }
      Scripted unconfirmed = new Scripted(ref, null, (t, offset, body, last) -> {
        if (offset != t.bytes.length) {
          return null;
        }
        t.bytes = concat(t.bytes, body);
        Map<String, String> h = new LinkedHashMap<>();
        h.put("upload-offset", String.valueOf(t.bytes.length));
        if (last) {
          h.put("upload-complete", "?0");
        }
        return new Said(204, h, null);
      });
      Opened first = scriptedOpen(ref, unconfirmed, session("chunk", 1000));
      conflicted(() -> send(first.ent(), content(18), null, null), "unconfirmed");
      assertEquals(2, unconfirmed.reads);

      Scripted confirmed = new Scripted(ref, null, (t, offset, body, last) -> {
        if (offset != t.bytes.length) {
          return null;
        }
        t.bytes = concat(t.bytes, body);
        t.complete = last;
        return last ? new Said(200, Map.of("upload-complete", "?1"), "{\"id\":\"s1\"}")
            : new Said(204, Map.of("upload-offset", String.valueOf(t.bytes.length)), null);
      });
      Opened second = scriptedOpen(ref, confirmed, session("chunk", 1000));
      assertSame(second.ent(), send(second.ent(), content(18), null, null));
      assertArrayEquals(content(18), confirmed.bytes);
    }));

    cases.add(new RefCase("H32: an IETF append answered with Upload-Complete alone took all it "
        + "was sent", (ref) -> {
      if (!"ietf".equals(ref.dialect())) {
        return;
      }
      Scripted s = new Scripted(ref, null, (t, offset, body, last) -> {
        if (offset != t.bytes.length) {
          return null;
        }
        t.bytes = concat(t.bytes, body);
        t.complete = last;
        return new Said(204, t.done(last), null);
      });
      Opened o = scriptedOpen(ref, s, session("chunk", 1000));
      assertSame(o.ent(), send(o.ent(), content(18), null, null));
      assertArrayEquals(content(18), s.bytes);
      assertEquals(List.of(5, 1), List.of(s.patches, s.reads));
    }));

    cases.add(new RefCase("H32: an IETF upload whose target refuses it is over", (ref) -> {
      if (!"ietf".equals(ref.dialect())) {
        return;
      }
      for (int[] row : new int[][] {{403, 1}, {422, 5}}) {
        Scripted s = new Scripted(ref, null, (t, offset, body, last) -> {
          if (row[1] != t.patches) {
            return null;
          }
          t.bytes = concat(t.bytes, body);
          t.complete = true;
          return new Said(row[0], t.done(true), "{\"message\":\"refused\"}");
        });
        Opened o = scriptedOpen(ref, s, session("chunk", 1000));
        assertEquals(row[0],
            BinaryTest.refused(() -> send(o.ent(), content(18), null, null)).status);
        assertTrue(conflicted(() -> send(o.ent(), content(18), null, null), "sent again")
            .getMessage().contains("ended with HTTP " + row[0]));
        assertEquals(List.of(row[1], 1), List.of(s.patches, s.reads));
        Map<String, Object> token =
            (Map<String, Object>) Json.parse(Struct.jsonify(token(o.ent())));
        assertEquals(row[0], ((Number) token.get("refused")).intValue());
        assertEquals("binary_resume_invalid",
            BinaryTest.refused(() -> resume(entity(o.sdk(), ref), token)).code);
      }
    }));

    cases.add(new RefCase("H32: an IETF upload that is complete before its last byte is refused",
        (ref) -> {
      if (!"ietf".equals(ref.dialect())) {
        return;
      }
      List<Scripted> early = new ArrayList<>();
      for (Map<String, String> stated : List.of(Map.of("upload-offset", "1000"),
          Map.<String, String>of())) {
        early.add(new Scripted(ref, null, (t, offset, body, last) -> {
          Map<String, String> h = new LinkedHashMap<>(t.done(true));
          h.putAll(stated);
          return new Said(204, h, null);
        }));
      }
      early.add(new Scripted(ref, (t) -> {
        Map<String, String> h = new LinkedHashMap<>(t.done(true));
        h.put("upload-offset", "1000");
        return new Said(200, h, "{\"id\":\"s1\",\"size\":" + t.size + ",\"offset\":1000}");
      }, null));
      for (Scripted s : early) {
        Opened o = scriptedOpen(ref, s, session("chunk", 1000));
        assertTrue(conflicted(() -> send(o.ent(), content(18), null, null), "complete early")
            .getMessage().contains("before its last byte"));
        assertEquals(List.of(s.onRead == null ? 1 : 0, 1), List.of(s.patches, s.reads));
      }
    }));

    cases.add(new RefCase("H32: a parameter on a header of the IETF dialect changes nothing",
        (ref) -> {
      if (!"ietf".equals(ref.dialect())) {
        return;
      }
      java.util.function.Function<Scripted, Map<String, String>> stated = (t) -> Map.of(
          "upload-offset", t.bytes.length + ";a=1", "upload-length", t.size + ";a",
          "upload-complete", (t.complete ? "?1" : "?0") + ";a=\"b;c\"",
          "upload-limit", "max-size=9000;a, max-append-size=2000;a=\"b\"");
      Scripted s = new Scripted(ref, (t) -> new Said(200, stated.apply(t), t.record()),
          (t, offset, body, last) -> {
        if (offset != t.bytes.length) {
          return null;
        }
        t.bytes = concat(t.bytes, body);
        t.complete = last;
        return new Said(204, stated.apply(t), null);
      });
      Opened o = scriptedOpen(ref, s, Map.of());
      assertSame(o.ent(), send(o.ent(), content(18), null, null));
      assertArrayEquals(content(18), s.bytes);
      assertEquals(List.of(3, 1), List.of(s.patches, s.reads));
    }));

    cases.add(new RefCase("H33: a server that rewinds after every success fails within attempts",
        (ref) -> {
      Scripted s = new Scripted(ref, null, (t, offset, body, last) -> {
        if (50 < t.patches) {
          return null;
        }
        if (0 != offset) {
          t.bytes = new byte[0];
          return new Said(409, Map.of("upload-offset", "0"), null);
        }
        t.bytes = body.clone();
        Map<String, String> h = new LinkedHashMap<>(t.done(false));
        h.put("upload-offset", String.valueOf(t.bytes.length));
        return new Said(204, h, null);
      });
      Opened o = scriptedOpen(ref, s, session("chunk", 1000, "attempts", 3));
      conflicted(() -> send(o.ent(), content(19), null, null), "rewinds");
      assertTrue(s.patches <= 6, "appends sent: " + s.patches);
    }));

    cases.add(new RefCase("H22: a progress callback that throws, or fails with a coded error, "
        + "changes nothing in send()", (ref) -> {
      List<String> kinds = new ArrayList<>(List.of("bytes"));
      if (BinaryTest.has("stream")) {
        kinds.add("stream");
      }
      List<RuntimeException> thrown = List.of(new IllegalStateException("caller bug"),
          new SdkError("caller_bug", "caller bug", null));
      for (String kind : kinds) {
        for (RuntimeException fails : thrown) {
          Scripted s = scripted(ref);
          Opened o = scriptedOpen(ref, s, session("chunk", 1000));
          Object src = "bytes".equals(kind) ? content(20)
              : o.sdk().binary.stream(chunks(content(20), 500), opts("size", SIZE));
          int[] calls = {0};
          Consumer<Map<String, Object>> progress = (p) -> {
            calls[0]++;
            throw fails;
          };
          assertSame(o.ent(), send(o.ent(), src, null, opts("progress", progress)), kind);
          assertArrayEquals(content(20), s.bytes, kind);
          assertEquals(1, s.reads, kind);
          assertTrue(0 < calls[0], kind);
        }
      }
    }));

    cases.add(new RefCase("H22: a progress callback that throws does not cut a put()'s body",
        (ref) -> {
      List<BinaryTest.Slot> writes = BinaryTest.slots().get("write");
      if (ref != sessions().get(0) || writes.isEmpty()) {
        return;
      }
      byte[] content = new byte[70000];
      Arrays.fill(content, (byte) 7);
      Path file = BinaryTest.tmpdir().resolve("up.bin");
      Files.write(file, content);
      List<String> kinds = new ArrayList<>();
      if (BinaryTest.has("stream")) {
        kinds.add("stream");
      }
      if (BinaryTest.has("fs")) {
        kinds.add("path");
      }
      for (String kind : kinds) {
        List<Integer> arrived = Collections.synchronizedList(new ArrayList<>());
        BiFunction<String, Map<String, Object>, Object> fetch = (url, def) -> {
          arrived.add(bodyOf(def.get("body")).length);
          return answered();
        };
        ProjectNameSDK sdk = client("http://api.test", Map.of(),
            BinaryTest.ctrl("system", BinaryTest.ctrl("fetch", fetch)));
        BinaryTest.H h = new BinaryTest.H(sdk, writes.get(0));
        Object src = "stream".equals(kind)
            ? sdk.binary.stream(chunks(content, 7000), opts("size", content.length))
            : sdk.binary.path(file.toString());
        Consumer<Map<String, Object>> progress = (p) -> {
          throw new IllegalStateException("caller bug");
        };
        assertSame(h.ent, h.put(src, null, opts("progress", progress)), kind);
        assertEquals(List.of(content.length), arrived, kind);
      }
    }));

    cases.add(new RefCase("H35: send() lets the caller's stream go, whatever the end", (ref) -> {
      if (!BinaryTest.has("stream")) {
        return;
      }
      for (int status : new int[] {410, 413}) {
        Scripted s = new Scripted(ref, null,
            (t, offset, body, last) -> new Said(status, null, "{}"));
        Opened o = scriptedOpen(ref, s, session("chunk", 1000));
        CallerStream caller = new CallerStream(SIZE);
        assertNotNull(BinaryTest.refused(() -> send(o.ent(),
            o.sdk().binary.stream(caller, opts("size", SIZE)), null, null)));
        assertTrue(caller.closed, status + ": the caller's stream was kept");
      }
      Scripted unread = new Scripted(ref, (t) -> new Said(410, null, "{}"), null);
      Opened early = scriptedOpen(ref, unread, Map.of());
      CallerStream first = new CallerStream(SIZE);
      assertEquals("binary_session_expired", BinaryTest.refused(() -> send(early.ent(),
          early.sdk().binary.stream(first, opts("size", SIZE)), null, null)).code);
      assertTrue(first.closed, "the unread stream was kept");

      Scripted s = scripted(ref);
      Opened o = scriptedOpen(ref, s, session("chunk", 1000), 3000, Map.of());
      CallerStream longer = new CallerStream(SIZE);
      assertSame(o.ent(), send(o.ent(), o.sdk().binary.stream(longer), opts("size", 3000), null));
      assertEquals(3000, s.bytes.length);
      assertTrue(longer.closed, "the longer stream was kept after the send");
    }));

    cases.add(new RefCase("H36: a resumed session refuses a source of another size", (ref) -> {
      Scripted s = new Scripted(ref, null,
          (t, offset, body, last) -> 2 == t.patches ? new Said(500, null, "{}") : null);
      Map<String, Object> token = dropped(ref, s, content(21));
      assertEquals(1000L, BinaryTest.num(token.get("offset")));
      SdkEntity again = entity(client("http://api.test", Map.of(), s.system()), ref);
      int patches = s.patches;
      byte[] bigger = concat(content(21), content(21));
      assertEquals("binary_resume_invalid", BinaryTest.refused(() ->
          send(resume(again, token), bigger, null, null)).code);
      assertEquals("binary_resume_invalid", BinaryTest.refused(() ->
          send(resume(again, token), content(21), opts("size", 6000), null)).code);
      assertEquals(patches, s.patches);

      Scripted fresh = scripted(ref);
      Opened o = scriptedOpen(ref, fresh, Map.of());
      assertEquals("binary_source_refused", BinaryTest.refused(() ->
          send(o.ent(), content(21), opts("size", 6000), null)).code);
      Scripted told = new Scripted(ref, (t) -> new Said(200,
          Map.of("upload-offset", "0", "upload-length", "6000"),
          "{\"id\":\"s1\",\"size\":" + t.size + ",\"offset\":0}"), null);
      Opened opened = scriptedOpen(ref, told, Map.of());
      assertEquals("binary_source_refused", BinaryTest.refused(() ->
          send(opened.ent(), content(21), null, null)).code);
      assertEquals(0, fresh.patches + told.patches);
    }));

    cases.add(new RefCase("H36: a resumed session refuses a source of other content, and takes "
        + "its own", (ref) -> {
      Scripted s = new Scripted(ref, null,
          (t, offset, body, last) -> 2 == t.patches ? new Said(500, null, "{}") : null);
      Map<String, Object> token = dropped(ref, s, content(22));
      assertEquals(sha256Of(Arrays.copyOf(content(22), 1000)), token.get("sha256"));
      SdkEntity again = entity(client("http://api.test", session("chunk", 1000), s.system()),
          ref);
      int patches = s.patches;
      assertEquals("binary_resume_invalid", BinaryTest.refused(() ->
          send(resume(again, token), content(23), null, null)).code);
      assertEquals(patches, s.patches);
      Object resumed = resume(again, token);
      assertSame(resumed, send(resumed, content(22), null, null));
      assertArrayEquals(content(22), s.bytes);
      assertEquals(sha256Of(content(22)), token(resumed).get("sha256"));
    }));

    cases.add(new RefCase("H39: a token naming credentials, another scheme or an unlisted "
        + "origin is refused", (ref) -> {
      SdkEntity ent = entity(client("http://api.test", opts("hosts", List.of("cdn.test")),
          Map.of()), ref);
      List<Map<String, Object>> extras = List.of(
          opts("url", "http://user:pw@api.test/upload/s1"),
          opts("url", "ftp://api.test/upload/s1"),
          opts("url", "ftp://cdn.test/upload/s1"),
          opts("url", "javascript:alert(1)"),
          opts("url", "http://elsewhere.test/upload/s1"),
          opts("offset", 11),
          opts("sha256", "not a digest"));
      for (Map<String, Object> extra : extras) {
        Map<String, Object> token = tokenOf(ref, extra);
        assertEquals("binary_resume_invalid", BinaryTest.refused(() -> resume(ent, token)).code,
            String.valueOf(extra));
      }
      for (String url : List.of("http://api.test/upload/s1", "https://cdn.test/upload/s1")) {
        assertEquals(url, token(resume(ent, tokenOf(ref, opts("url", url)))).get("url"));
      }
    }));

    cases.add(new RefCase("H39: a session whose Location is a query alone keeps the path of its "
        + "create", (ref) -> {
      Scripted s = scripted(ref);
      s.location = "?upload_id=s1";
      Opened o = scriptedOpen(ref, s, Map.of());
      assertEquals(s.asked.split("\\?")[0] + s.location, token(o.ent()).get("url"));
    }));

    cases.add(new RefCase("H39: resume() makes the token's URL and record a secret of the "
        + "client", (ref) -> {
      ProjectNameSDK sdk = client("http://api.test", Map.of(), Map.of());
      String url = "http://api.test/upload/s1?sig=CAPSIG-r5t6y7u8i9";
      String id = "CAPID-o9i8u7y6t5";
      resume(entity(sdk, ref), opts("binary$", "session", "entity", ref.entity(),
          "dialect", ref.dialect(), "match", Map.of("id", id), "offset", 0, "url", url));
      String seen = masked(sdk, Map.of("url", url, "id", id));
      assertFalse(seen.contains("CAPSIG") || seen.contains(id), seen);
    }));

    cases.add(new RefCase("H39: an append limit below the floor is refused; a limit of zero is "
        + "none", (ref) -> {
      if (!"ietf".equals(ref.dialect())) {
        return;
      }
      for (String limit : List.of("500", "0")) {
        Scripted s = new Scripted(ref, (t) -> {
          Map<String, String> h = new LinkedHashMap<>(t.done(t.complete));
          h.put("upload-offset", String.valueOf(t.bytes.length));
          h.put("upload-limit", "max-append-size=" + limit);
          return new Said(200, h, t.record());
        }, null);
        Opened o = scriptedOpen(ref, s, session("chunk", 1000));
        if ("500".equals(limit)) {
          assertTrue(conflicted(() -> send(o.ent(), content(24), null, null), "limit")
              .getMessage().contains("500"));
        }
        else {
          send(o.ent(), content(24), null, null);
        }
        assertEquals("500".equals(limit) ? 0 : 5, s.patches, "max-append-size=" + limit);
      }
    }));

    cases.add(new RefCase("a chunk option of 0 takes the default chunk", (ref) -> {
      Scripted s = scripted(ref);
      Opened o = scriptedOpen(ref, s, session("chunk", 0));
      send(o.ent(), content(25), null, null);
      assertEquals(1, s.patches);
      assertArrayEquals(content(25), s.bytes);
    }));

    cases.add(new RefCase("a source in a field the operation does not declare binary is "
        + "refused, unsent", (ref) -> {
      Scripted s = scripted(ref);
      Map<String, Object> all = new LinkedHashMap<>(s.system());
      ProjectNameSDK sdk = client("http://api.test", Map.of(), all);
      SdkError err = BinaryTest.refused(() -> entity(sdk, ref).create(
          opts("size", 5, "note", sdk.binary.bytes("x")), null));
      assertEquals("binary_source_refused", err.code);
      assertEquals(0, s.size);
    }));

    cases.add(new RefCase("a source that changes, says more than it has, or is spent is refused",
        (ref) -> {
      List<BinaryTest.Slot> writes = BinaryTest.slots().get("write");
      if (ref != sessions().get(0) || writes.isEmpty()) {
        return;
      }
      List<Integer> calls = Collections.synchronizedList(new ArrayList<>());
      BiFunction<String, Map<String, Object>, Object> fetch = (url, def) -> {
        calls.add(bodyOf(def.get("body")).length);
        return answered();
      };
      ProjectNameSDK sdk = client("http://api.test", Map.of(),
          BinaryTest.ctrl("system", BinaryTest.ctrl("fetch", fetch)));
      BinaryTest.Slot write = writes.get(0);
      if (BinaryTest.has("stream")) {
        Object more = sdk.binary.stream(List.of(new byte[4000]), opts("size", 3000));
        SdkError err = BinaryTest.refused(() -> new BinaryTest.H(sdk, write).put(more, null, null));
        assertEquals("binary_source_refused", err.code);
        assertTrue(err.getMessage().contains("more than the 3000 bytes"), err.getMessage());

        calls.clear();
        Object once = sdk.binary.stream(List.of(new byte[100]), opts("size", 100));
        new BinaryTest.H(sdk, write).put(once, null, null);
        assertEquals("binary_source_spent", BinaryTest.refused(() ->
            new BinaryTest.H(sdk, write).put(once, null, null)).code);
        assertEquals(List.of(100), calls);
      }
      if (BinaryTest.has("fs")) {
        Path file = BinaryTest.tmpdir().resolve("grows.bin");
        Files.write(file, new byte[3000]);
        Object named = sdk.binary.path(file.toString());
        Files.write(file, new byte[10], java.nio.file.StandardOpenOption.APPEND);
        SdkError err = BinaryTest.refused(() -> new BinaryTest.H(sdk, write).put(named, null,
            null));
        assertEquals("binary_source_refused", err.code);
        assertTrue(err.getMessage().contains("changed size"), err.getMessage());
      }
    }));

    return cases;
  }

  private static Map<String, Object> tokenOf(Ref ref, Map<String, Object> extra) {
    Map<String, Object> token = opts("binary$", "session", "entity", ref.entity(),
        "dialect", ref.dialect(), "match", Map.of("id", "s1"), "offset", 0, "size", 10);
    token.putAll(extra);
    return token;
  }

  // Every case for every session entity; a case for the dialect's absent
  // plugin runs only where it is absent, every other only where it is there.
  static List<BinaryTest.Case> cases() {
    List<BinaryTest.Case> out = new ArrayList<>();
    for (Ref ref : sessions()) {
      for (RefCase kase : all()) {
        boolean named = kase.name().startsWith("send() names");
        if (named == BinaryTest.has(plugin(ref))
            || (HELD_ARGUMENTS.equals(kase.name()) && arguments(ref).isEmpty())) {
          continue;
        }
        out.add(new BinaryTest.Case(ref.entity() + " (" + ref.dialect() + "): " + kase.name(),
            () -> {
              listen();
              plan(null);
              PATCHES.clear();
              READS.clear();
              kase.run().run(ref);
            }));
      }
    }
    return out;
  }
}

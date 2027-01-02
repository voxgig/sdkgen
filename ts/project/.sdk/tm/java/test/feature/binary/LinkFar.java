package JAVAPACKAGE.sdktest;

// The far ends of a file that goes by a link, on sockets of their own: the API that hands
// links out, and the storage that they lead to, which is another origin by its port.

import static JAVAPACKAGE.sdktest.CorpusCase.map;
import static JAVAPACKAGE.sdktest.CorpusCase.merged;

import java.io.BufferedInputStream;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.net.SocketTimeoutException;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicLong;
import java.util.function.Consumer;

final class LinkFar implements AutoCloseable {

  static final int SIZE = 70000;
  static final int HUGE = 64 << 20;
  static final String ETAG = "\"v1\"";

  private static final int PIECE = 1 << 16;
  // Of a body, what is kept beside its length and its digest.
  private static final int KEPT = 1 << 17;
  // How far a long body goes between two looks at what the program holds.
  private static final int STRIDE = 16 << 20;

  private static final AtomicLong MOST = new AtomicLong();

  /** What an end does with a request that has come to it. */
  @FunctionalInterface
  interface Answer {
    void to(Req req) throws Exception;
  }

  /** What ends the answer to a request that was taken, in place of the answer itself. */
  @FunctionalInterface
  interface Ends {
    void to(Req req, int status, Map<String, Object> headers, byte[] body) throws IOException;
  }

  static final Answer CUT = Req::partial;
  static final Answer STALL = (req) -> {
    req.partial();
    req.hold();
  };
  static final Answer WAIT = Req::hold;
  static final Answer LOSE = (req) -> {};
  static final Answer HUGE_FILE = (req) -> {
    req.begin(200, map("content-length", HUGE));
    InputStream all = pieces(HUGE);
    for (int at = 0; at < HUGE; at += PIECE) {
      if (0 == at % STRIDE) {
        look();
      }
      req.send(all.readNBytes(PIECE));
    }
    look();
  };

  final String api;
  final String far;

  private final List<ServerSocket> listens = new ArrayList<>();
  // What has come to each end since the plan, and what the plan has it do with the nth of that.
  private final List<Req> asked = new ArrayList<>();
  private final List<Req> took = new ArrayList<>();
  private Map<Integer, Answer> hands = Map.of();
  private Map<Integer, Answer> holds = Map.of();
  private final Answer hand;
  private final Answer store;
  // How many connections that were held have been let go by their client.
  private final AtomicInteger left = new AtomicInteger();
  private final List<String> wrong = new ArrayList<>();

  LinkFar(Answer hand, Answer store) throws IOException {
    this.hand = hand;
    this.store = store;
    this.api = listen(false);
    this.far = listen(true);
  }

  private String listen(boolean stores) throws IOException {
    ServerSocket server = new ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"));
    this.listens.add(server);
    spawn(() -> {
      for (;;) {
        Socket sock = server.accept();
        spawn(() -> take(sock, stores));
      }
    });
    return "http://127.0.0.1:" + server.getLocalPort();
  }

  // An end that is closed, or whose client has gone, is no fault.
  private static void spawn(BinaryTest.Run run) {
    Thread thread = new Thread(() -> {
      try {
        run.run();
      }
      catch (Exception err) {
        return;
      }
    }, "far");
    thread.setDaemon(true);
    thread.start();
  }

  private void take(Socket sock, boolean stores) throws Exception {
    try (sock) {
      Req req = new Req(sock);
      // Who leaves before its request is whole has asked nothing.
      if (req.gone) {
        return;
      }
      boolean file = stores || req.url.startsWith("/files/");
      Answer own;
      synchronized (this) {
        List<Req> came = file ? this.took : this.asked;
        came.add(req);
        Map<Integer, Answer> rules = file ? this.holds : this.hands;
        own = rules.getOrDefault(came.size(), rules.getOrDefault(0, file ? this.store : this.hand));
      }
      if (req.headers.containsKey("content-length") && req.headers.containsKey("transfer-encoding")) {
        wrong(req.method + " " + req.url + " states its length twice");
      }
      own.to(req);
    }
  }

  synchronized void wrong(String what) {
    this.wrong.add(what);
  }

  synchronized List<String> wrong() {
    return List.copyOf(this.wrong);
  }

  synchronized void plan() {
    this.asked.clear();
    this.took.clear();
    this.left.set(0);
    this.hands = new LinkedHashMap<>();
    this.holds = new LinkedHashMap<>();
  }

  // Runs what is no part of a case: it gets the usual answers, and counts for nothing.
  void aside(BinaryTest.Run run) throws Exception {
    Map<Integer, Answer> hands = this.hands;
    Map<Integer, Answer> holds = this.holds;
    plan();
    run.run();
    plan();
    this.hands = hands;
    this.holds = holds;
  }

  synchronized void rule(boolean stores, int nth, Answer answer) {
    (stores ? this.holds : this.hands).put(nth, answer);
  }

  synchronized List<Req> asked() {
    return List.copyOf(this.asked);
  }

  synchronized List<Req> took() {
    return List.copyOf(this.took);
  }

  boolean letGo(int many) throws InterruptedException {
    for (int i = 0; i < 2000 && this.left.get() < many; i++) {
      Thread.sleep(10);
    }
    return many <= this.left.get();
  }

  @Override
  public void close() throws IOException {
    for (ServerSocket server : this.listens) {
      server.close();
    }
  }

  static Answer say(int status, Object... headers) {
    return says(status, map(headers), "");
  }

  static Answer says(int status, Map<String, Object> headers, String body) {
    return (req) -> req.reply(status, headers, body);
  }

  // Each of these comes before another answer.
  static Answer read(Answer next) {
    return (req) -> {
      req.read();
      next.to(req);
    };
  }

  static Answer bite(Answer next) {
    return (req) -> {
      req.next();
      next.to(req);
    };
  }

  static Answer after(long ms, Answer next) {
    return (req) -> {
      Thread.sleep(ms);
      next.to(req);
    };
  }

  static byte[] file(int size) {
    return CorpusCase.bytesOf(Map.of(), map("size", size));
  }

  static byte[] file() {
    return file(SIZE);
  }

  // The same bytes, made as they are read.
  static InputStream pieces(long size) {
    byte[] block = file(PIECE);
    return new InputStream() {
      private long at = 0;

      @Override
      public int read() throws IOException {
        byte[] one = new byte[1];
        return read(one, 0, 1) < 0 ? -1 : one[0] & 255;
      }

      @Override
      public int read(byte[] buf, int off, int len) {
        int from = (int) (this.at % PIECE);
        int n = (int) Math.min(Math.min(len, PIECE - from), size - this.at);
        if (n <= 0) {
          return 0 == len ? 0 : -1;
        }
        System.arraycopy(block, from, buf, off, n);
        this.at += n;
        return n;
      }
    };
  }

  // A file by its length and digest, which a failure shows in place of it.
  static String sum(InputStream in) throws IOException {
    MessageDigest hash = sha256();
    long size = 0;
    byte[] buf = new byte[PIECE];
    try (in) {
      for (int n = in.read(buf); 0 <= n; n = in.read(buf)) {
        hash.update(buf, 0, n);
        size += n;
      }
    }
    return size + " " + HexFormat.of().formatHex(hash.digest());
  }

  static String sum(byte[] file) {
    return file.length + " " + HexFormat.of().formatHex(sha256().digest(file));
  }

  static MessageDigest sha256() {
    try {
      return MessageDigest.getInstance("SHA-256");
    }
    catch (NoSuchAlgorithmException err) {
      throw new IllegalStateException(err);
    }
  }

  // The least of some looks, since other threads leave garbage between the two lines.
  private static long held() {
    Runtime now = Runtime.getRuntime();
    long least = Long.MAX_VALUE;
    for (int i = 0; i < 3; i++) {
      System.gc();
      least = Math.min(least, now.totalMemory() - now.freeMemory());
    }
    return least;
  }

  static void look() {
    MOST.accumulateAndGet(held(), Math::max);
  }

  // A long body has come from one place to another: looks where it is time to.
  static void passed(long from, long to) {
    if (from / STRIDE < to / STRIDE) {
      look();
    }
  }

  // The most that was held while it ran, at each place of a long body where an end looked.
  static long heldBy(BinaryTest.Run run) throws Exception {
    MOST.set(0);
    long from = held();
    run.run();
    if (0 == MOST.get()) {
      throw new IllegalStateException("no end had a body long enough to look at");
    }
    return MOST.get() - from;
  }

  /** A request as it came by its connection, whose body is read by what answers it. */
  final class Req {
    final String method;
    final String url;
    // Each header's name as often as it came, in lower case, and its value.
    final List<String> names = new ArrayList<>();
    final Map<String, String> headers = new LinkedHashMap<>();
    volatile byte[] body = new byte[0];
    volatile String sum = "";
    volatile boolean whole = false;
    volatile long size = -1;
    // Of the kind that a suite gives it, and how its answer ends where that is not usual.
    volatile String role = "";
    volatile Ends ends = null;

    private final Socket sock;
    private final InputStream in;
    private final boolean chunked;
    // Whether what was read last ended with its connection.
    private boolean gone = false;
    // What is left of its body, or of a chunk of that.
    private long rest;

    private Req(Socket sock) throws IOException {
      this.sock = sock;
      this.in = new BufferedInputStream(sock.getInputStream());
      String[] first = line().split(" ");
      this.method = first[0];
      this.url = first.length < 2 ? "" : first[1];
      for (String line = line(); !this.gone && !line.isEmpty(); line = line()) {
        String name = line.substring(0, line.indexOf(':')).toLowerCase(Locale.ROOT);
        this.names.add(name);
        this.headers.put(name, line.substring(name.length() + 1).trim());
      }
      this.chunked = "chunked".equalsIgnoreCase(this.headers.get("transfer-encoding"));
      this.rest = Long.parseLong(this.headers.getOrDefault("content-length", "0"));
    }

    String text() {
      return new String(this.body, StandardCharsets.ISO_8859_1);
    }

    private String line() throws IOException {
      StringBuilder out = new StringBuilder();
      int one = this.in.read();
      for (; 0 <= one && '\n' != one; one = this.in.read()) {
        out.append((char) one);
      }
      this.gone = one < 0;
      return out.toString().trim();
    }

    // The next piece of its body, or null at the end of that, and where its client has gone.
    byte[] next() throws IOException {
      if (this.chunked && 0 == this.rest && !this.whole) {
        String size = line();
        this.rest = size.isEmpty() ? -1 : Long.parseLong(size, 16);
        if (0 == this.rest) {
          line();
        }
      }
      if (this.rest <= 0) {
        this.whole = 0 == this.rest;
        return null;
      }
      byte[] buf = new byte[(int) Math.min(PIECE, this.rest)];
      int n = this.in.read(buf);
      this.rest = n < 0 ? -1 : this.rest - n;
      if (this.chunked && 0 == this.rest) {
        line();
      }
      return n < 0 ? null : Arrays.copyOf(buf, n);
    }

    void read() {
      read((piece) -> {});
    }

    void read(Consumer<byte[]> came) {
      if (0 <= this.size) {
        return;
      }
      MessageDigest hash = sha256();
      ByteArrayOutputStream kept = new ByteArrayOutputStream();
      long size = 0;
      try {
        for (byte[] piece = next(); piece != null; piece = next()) {
          hash.update(piece);
          came.accept(piece);
          if (kept.size() < KEPT) {
            kept.writeBytes(piece);
          }
          passed(size, size + piece.length);
          size += piece.length;
        }
      }
      catch (IOException gone) {
        this.whole = false;
      }
      this.body = kept.toByteArray();
      this.sum = size + " " + HexFormat.of().formatHex(hash.digest());
      this.size = size;
    }

    void begin(int status, Map<String, Object> headers) throws IOException {
      StringBuilder head = new StringBuilder("HTTP/1.1 " + status + " X\r\n");
      merged(headers, map("connection", "close")).forEach((name, value) ->
          head.append(name).append(": ").append(value).append("\r\n"));
      send(head.append("\r\n").toString().getBytes(StandardCharsets.ISO_8859_1));
    }

    void send(byte[] bytes) throws IOException {
      OutputStream out = this.sock.getOutputStream();
      out.write(bytes);
      out.flush();
    }

    void reply(int status, Map<String, Object> headers, byte[] body) throws IOException {
      read();
      if (this.ends != null) {
        this.ends.to(this, status, headers, body);
        return;
      }
      begin(status, merged(204 == status ? Map.of() : map("content-length", body.length), headers));
      send(body);
    }

    void reply(int status, Map<String, Object> headers, String body) throws IOException {
      reply(status, headers, body.getBytes(StandardCharsets.UTF_8));
    }

    void partial() throws IOException {
      begin(200, map("content-length", SIZE, "etag", ETAG));
      send(Arrays.copyOf(file(), 1000));
    }

    void hold() throws IOException {
      this.sock.setSoTimeout(30000);
      try {
        while (0 <= this.in.read()) {
          continue;
        }
      }
      catch (SocketTimeoutException err) {
        return;
      }
      catch (IOException gone) {
        // Let go of as an end is.
      }
      LinkFar.this.left.incrementAndGet();
    }
  }
}

package JAVAPACKAGE.sdktest;

// The transport of a shared case: what it holds each request against, and how it
// answers it.

import static JAVAPACKAGE.sdktest.CorpusCase.bytesOf;
import static JAVAPACKAGE.sdktest.CorpusCase.count;
import static JAVAPACKAGE.sdktest.CorpusCase.differs;
import static JAVAPACKAGE.sdktest.CorpusCase.map;
import static JAVAPACKAGE.sdktest.CorpusCase.misses;
import static JAVAPACKAGE.sdktest.CorpusCase.signature;
import static JAVAPACKAGE.sdktest.CorpusCase.text;

import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.UncheckedIOException;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Base64;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.CancellationException;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import java.util.function.Supplier;

import JAVAPACKAGE.sdktest.CorpusCase.Got;
import JAVAPACKAGE.utility.Json;

@SuppressWarnings({"unchecked"})
abstract class CorpusWire {

  private static final List<String> TRANSPORT_HEADERS = List.of("accept", "accept-encoding",
      "connection", "content-length", "host", "user-agent");

  // The client's own secrets, and what the signature of every link begins with.
  static final String CANARY = "canary-t7Yh3Kq9";
  static final String KEY = "cred-t5Rw8Zp1";
  static final String SECRET = "cred-u6Sx9Aq2";
  static final String COOKIE = "sid-w5Nc8Jd2";
  static final List<Object> OWN = List.of(KEY, SECRET, Base64.getEncoder()
      .encodeToString((KEY + ":" + SECRET).getBytes(StandardCharsets.UTF_8)), COOKIE);
  static final String STEM = signature(0).substring(0, signature(0).length() - 1);

  final Map<String, Object> kase;

  // What of the client's own the API was sent first, as it is then to be each time.
  private String own;
  // What a step has yet to send, and the number of the step and of its request. An
  // attempt that its call has given up on may go on beside the next.
  List<Object> wire = new ArrayList<>();
  int step = 0;
  int request = 0;
  final StringBuffer lines = new StringBuffer();
  final List<String> found = new ArrayList<>();

  CorpusWire(Map<String, Object> kase) {
    this.kase = kase;
  }

  // Holds a request against the one expected, and says whether it leaves the API's origin.
  abstract boolean check(Map<String, Object> want, Got got);

  abstract Map<String, Object> reply(Map<String, Object> req, Map<String, Object> res, Got got);

  synchronized void note(String kind, List<String> whats) {
    whats.forEach((what) -> this.found.add(kind + ": step " + this.step + " request "
        + this.request + ": " + what));
  }

  synchronized List<Object> wire() {
    return this.wire;
  }

  synchronized void wire(List<Object> wire) {
    this.wire = new ArrayList<>(wire);
  }

  // Holds what a request carries against the case. A bare one has nothing of the client's,
  // and no header that neither the case names nor a transport adds.
  private void checkCarried(Map<String, Object> want, Got got, boolean bare) {
    note("wire", differs(got.headers(), BinaryTest.mapOf(want, "headers"), "its header"));
    String length = String.valueOf(got.body().length);
    note("wire", differs(got.headers().getOrDefault("content-length", length), length,
        "its length"));
    String all = got.url() + "\n" + text(got.headers()) + "\n"
        + new String(got.body(), StandardCharsets.ISO_8859_1);
    note("wire", misses(all, want.get("has"), want.get("lacks"), "it"));
    List<Object> secrets = new ArrayList<>(OWN);
    secrets.add(CANARY);
    if (!bare) {
      String own = secrets.stream().filter((one) -> all.contains((String) one)).toList()
          .toString();
      this.own = this.own == null ? own : this.own;
      note("wire", differs(got.headers(), map("x-canary", CANARY), "its header"));
      note("wire", differs(own, this.own, "what it has of the client"));
      return;
    }
    Set<String> named = new LinkedHashSet<>(TRANSPORT_HEADERS);
    named.addAll(BinaryTest.mapOf(want, "headers").keySet());
    note("bare", got.headers().keySet().stream().filter((name) -> !named.contains(name))
        .map((name) -> "it has a header that no one stated: " + name).toList());
    note("bare", misses(all, null, secrets, "it"));
  }

  // The transport of a case: holds each request against the next one expected, and answers it.
  Object answer(String url, Map<String, Object> def) {
    Map<String, Object> next;
    synchronized (this) {
      this.request++;
      next = this.wire.isEmpty() ? null : (Map<String, Object>) this.wire.remove(0);
    }
    Map<String, Object> headers = new LinkedHashMap<>();
    BinaryTest.mapOf(def, "headers").forEach((name, value) ->
        headers.put(name.toLowerCase(Locale.ROOT), String.valueOf(value)));
    Got got = new Got(url, String.valueOf(def.getOrDefault("method", "GET"))
        .toUpperCase(Locale.ROOT), headers, sent(def.get("body")));
    if ("bare".equals(this.kase.get("control"))) {
      headers.put("x-added", CANARY);
    }
    if (next == null) {
      note("wire", List.of("it is one more than the case has: " + got.method() + " " + url));
      throw new IllegalStateException("the case answers no such request");
    }
    Map<String, Object> req = BinaryTest.mapOf(next, "req");
    Map<String, Object> res = BinaryTest.mapOf(next, "res");
    boolean bare = sure(() -> {
      boolean leaves = check(req, got);
      checkCarried(req, got, leaves);
      return leaves;
    });
    // A late answer comes to no call that has been given up on.
    if (res.get("delay") != null) {
      late(count(res.get("delay")), def.get("signal"));
    }
    if (Boolean.TRUE.equals(res.get("lost"))) {
      throw new IllegalStateException("the connection was lost");
    }
    return sure(() -> {
      Map<String, Object> said = reply(req, res, got);
      return answered(said, bytesOf(this.kase, said.get("body")), bare);
    });
  }

  // A fault of the runner's own, which an SDK would take for a lost request.
  private <T> T sure(Supplier<T> run) {
    try {
      return run.get();
    }
    catch (RuntimeException | Error err) {
      note("wire", List.of("the runner failed: " + CorpusCase.quoted(err)));
      throw err;
    }
  }

  private static byte[] sent(Object body) {
    try (InputStream in = body instanceof InputStream ? (InputStream) body : null) {
      return in != null ? in.readAllBytes() : body instanceof byte[] ? (byte[]) body
          : (body == null ? "" : String.valueOf(body)).getBytes(StandardCharsets.UTF_8);
    }
    catch (IOException err) {
      throw new java.io.UncheckedIOException(err);
    }
  }

  private static void late(long ms, Object signal) {
    Future<?> given = signal instanceof Future ? (Future<?>) signal : new CompletableFuture<>();
    try {
      given.get(ms, TimeUnit.MILLISECONDS);
    }
    catch (TimeoutException err) {
      return;
    }
    catch (ExecutionException | InterruptedException | CancellationException err) {
      throw new CancellationException("the call was given up on");
    }
    throw new CancellationException("the call was given up on");
  }

  // The transport reads what the API answers as text, and hands on any other body unread.
  private static Map<String, Object> answered(Map<String, Object> said, byte[] body,
      boolean bare) {
    int status = said.get("status") == null ? 200 : (int) count(said.get("status"));
    Map<String, Object> headers = new LinkedHashMap<>();
    BinaryTest.mapOf(said, "headers").forEach((name, value) ->
        headers.put(name.toLowerCase(Locale.ROOT), String.valueOf(value)));
    Map<String, Object> out = map("status", status, "statusText", 200 == status ? "OK"
        : "Status " + status, "headers", headers);
    boolean json = String.valueOf(headers.get("content-type")).contains("json");
    if (0 < body.length && (bare || (!json && status < 300))) {
      out.put("body", new ByteArrayInputStream(body));
    }
    else if (0 < body.length) {
      String text = new String(body, StandardCharsets.UTF_8);
      Object parsed = Json.parseOrNull(text);
      out.put("body", text);
      out.put("json", (Supplier<Object>) () -> parsed);
      out.put("unreadable", parsed == null);
    }
    return out;
  }
}

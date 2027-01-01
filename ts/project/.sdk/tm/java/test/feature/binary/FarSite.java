package JAVAPACKAGE.sdktest;

// What a case has whose file goes to far ends on sockets of their own: the ends, a
// directory, a signal that it gives a call up by, and what it makes and looks at.

import static JAVAPACKAGE.sdktest.CorpusCase.map;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;

import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Deque;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.Callable;
import java.util.concurrent.CompletableFuture;
import java.util.function.BiConsumer;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.ProjectNameSDK;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.core.Utility;
import JAVAPACKAGE.feature.TestFeature;
import JAVAPACKAGE.sdktest.LinkFar.Answer;
import JAVAPACKAGE.sdktest.LinkFar.Req;

@SuppressWarnings({"unchecked"})
abstract class FarSite implements AutoCloseable {

  static final String CANARY = CorpusWire.CANARY;

  // What Java's own HTTP client adds to a request.
  private static final List<String> PLATFORM = List.of("accept-encoding", "connection", "host",
      "http2-settings", "upgrade", "user-agent");

  /** A wrapper of the program's own around the transport that it is given. */
  @FunctionalInterface
  interface Wrap {
    Object fetch(Utility.FetcherFn fetch, Context ctx, String url, Map<String, Object> def)
        throws Exception;
  }

  LinkFar far;
  Path dir;
  CompletableFuture<Void> signal = new CompletableFuture<>();

  final void begin(Answer hand, Answer store) throws Exception {
    this.far = new LinkFar(hand, store);
    this.dir = BinaryTest.tmpdir();
  }

  @Override
  public void close() throws IOException {
    this.far.close();
  }

  // The caller's signal is set, and then comes another answer.
  Answer signalled(Answer next) {
    return (req) -> {
      giveUp();
      next.to(req);
    };
  }

  // The same, where the signal comes a while after.
  Answer soon(Answer next) {
    return (req) -> {
      this.signal.completeOnTimeout(null, 100, java.util.concurrent.TimeUnit.MILLISECONDS);
      next.to(req);
    };
  }

  void giveUp() {
    this.signal.complete(null);
  }

  Map<String, Object> ctrl() {
    return map("signal", this.signal);
  }

  // A client that tells each stage of a call before its features see it.
  static ProjectNameSDK hooked(ProjectNameSDK client, BiConsumer<String, Context> saw) {
    Utility utility = client.getRootCtx().utility;
    Utility.HookFn hook = utility.featureHook;
    utility.featureHook = (ctx, name) -> {
      if (STAGES.contains(name)) {
        saw.accept(name, ctx);
      }
      hook.apply(ctx, name);
    };
    return client;
  }

  private static final List<String> STAGES = List.of("PrePoint", "PreSpec", "PreRequest",
      "PreResponse", "PreResult", "PreDone");

  static ProjectNameSDK wrapped(ProjectNameSDK client, Wrap wrap) {
    Utility utility = client.getRootCtx().utility;
    Utility.FetcherFn fetch = utility.fetcher;
    utility.fetcher = (ctx, url, def) -> {
      try {
        return wrap.fetch(fetch, ctx, url, def);
      }
      catch (RuntimeException err) {
        throw err;
      }
      catch (Exception err) {
        throw new IllegalStateException(err);
      }
    };
    return client;
  }

  /** A stream of these pieces, in which a call makes its piece and an error ends it. */
  static final class Let extends InputStream {
    private final Deque<Object> pieces;
    private InputStream now = InputStream.nullInputStream();
    volatile boolean closed = false;

    Let(Object... pieces) {
      this.pieces = new ArrayDeque<>(List.of(pieces));
    }

    @Override
    public int read() throws IOException {
      byte[] one = new byte[1];
      return read(one, 0, 1) < 0 ? -1 : one[0] & 255;
    }

    @Override
    public int read(byte[] buf, int off, int len) throws IOException {
      int n = this.now.read(buf, off, len);
      while (n < 0 && !this.pieces.isEmpty()) {
        Object next = this.pieces.poll();
        if (next instanceof Callable) {
          next = made((Callable<Object>) next);
        }
        if (next instanceof IOException) {
          throw (IOException) next;
        }
        this.now = new ByteArrayInputStream(next instanceof byte[] ? (byte[]) next
            : String.valueOf(next).getBytes(StandardCharsets.UTF_8));
        n = this.now.read(buf, off, len);
      }
      return n;
    }

    private static Object made(Callable<Object> piece) throws IOException {
      try {
        return piece.call();
      }
      catch (IOException | RuntimeException err) {
        throw err;
      }
      catch (Exception err) {
        throw new IOException(err);
      }
    }

    @Override
    public void close() {
      this.closed = true;
    }
  }

  static TestFeature mock(ProjectNameSDK client) {
    return (TestFeature) client.features.stream().filter((one) -> one instanceof TestFeature)
        .findFirst().orElseThrow();
  }

  // Waits for what goes on beside a call that is over.
  static void until(Callable<Boolean> is) throws Exception {
    for (int i = 0; i < 2000 && !is.call(); i++) {
      Thread.sleep(10);
    }
  }

  /** What a token is given to. */
  @FunctionalInterface
  interface Use {
    void run(Map<String, Object> token) throws Exception;
  }

  // Gives on a token with something else in the place of each member: what refuses that is
  // an error of the SDK's.
  static void spoils(Map<String, Object> token, Use use) throws Exception {
    for (String name : token.keySet()) {
      for (Object other : Arrays.asList(null, 7, -1.5, true, "take", List.of(1), map("a", 1))) {
        Map<String, Object> spoilt = new LinkedHashMap<>(token);
        spoilt.put(name, other);
        try {
          use.run(spoilt);
        }
        catch (SdkError err) {
          assertFalse(err.code.isEmpty(), name + " as " + other + ": " + err.getMessage());
        }
        catch (RuntimeException err) {
          throw new AssertionError(name + " as " + other + ": " + err, err);
        }
      }
    }
  }

  /** A thing that holds a file: whether it can be sent again, and states a length. */
  record Source(String name, Callable<Object> make, boolean again, boolean sized) {}

  List<Source> sources(ProjectNameSDK client, byte[] file) throws Exception {
    List<Source> out = new ArrayList<>(List.of(new Source("bytes", () -> file, true, true),
        new Source("typed bytes", () -> client.binary.bytes(file, map("type", "audio/x-take")),
            true, true)));
    if (BinaryTest.has("fs")) {
      Path path = Files.write(this.dir.resolve("take.wav"), file);
      out.add(new Source("a path", () -> client.binary.path(path), true, true));
    }
    if (BinaryTest.has("stream")) {
      out.add(new Source("a stream of its size", () -> client.binary.stream(
          new ByteArrayInputStream(file), map("size", file.length)), false, true));
      out.add(new Source("a stream", () -> client.binary.stream(new Let(Arrays.copyOf(file, 9),
          Arrays.copyOfRange(file, 9, file.length))), false, false));
    }
    return out;
  }

  // A file of 64 MB on the disk.
  Path huge() throws IOException {
    Path path = this.dir.resolve("huge.wav");
    try (InputStream all = LinkFar.pieces(LinkFar.HUGE)) {
      Files.copy(all, path, java.nio.file.StandardCopyOption.REPLACE_EXISTING);
    }
    return path;
  }

  // What calls answer that go at the same time, each in a thread of its own.
  static List<Object> atOnce(List<Callable<Object>> calls) throws Exception {
    List<CompletableFuture<Object>> out = new ArrayList<>();
    for (Callable<Object> call : calls) {
      CompletableFuture<Object> answer = new CompletableFuture<>();
      out.add(answer);
      new Thread(() -> {
        try {
          answer.complete(call.call());
        }
        catch (Throwable err) {
          answer.completeExceptionally(err);
        }
      }).start();
    }
    List<Object> got = new ArrayList<>();
    for (CompletableFuture<Object> answer : out) {
      got.add(answer.get());
    }
    return got;
  }

  // A request at the storage has these headers and those of Java's client, each once, and
  // nothing of the SDK's client.
  static void bare(Req req, String... names) {
    List<String> may = new ArrayList<>(PLATFORM);
    may.addAll(Arrays.asList(names));
    // Before Java 19 its client states the length of a GET, which is 0.
    if ("GET".equals(req.method) && Runtime.version().feature() < 19) {
      may.add("content-length");
    }
    assertEquals(List.of(), req.names.stream().filter((name) -> !may.contains(name)).toList());
    Set<String> once = new LinkedHashSet<>(req.names);
    assertEquals(List.copyOf(once), req.names);
    assertFalse((req.url + req.headers).contains(CANARY), req.url + req.headers);
  }
}

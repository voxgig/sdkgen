package JAVAPACKAGE.sdktest;

// Requests in flight at once on one client. Each resolves its operation
// through the cache the client's root context shares with every request, and
// registers and cleans secrets through the one registry the client holds.
// Those that need an access token share one refresh of it. An application may
// send them from the common pool, or hold every thread of that pool.

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertSame;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.junit.jupiter.api.Assumptions.assumeTrue;

import java.io.IOException;
import java.lang.reflect.Method;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Base64;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ConcurrentLinkedQueue;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.CyclicBarrier;
import java.util.concurrent.ForkJoinPool;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.function.BiFunction;
import java.util.function.Consumer;
import java.util.function.IntConsumer;
import java.util.function.Supplier;

import com.sun.net.httpserver.HttpServer;

import org.junit.jupiter.api.Test;

import JAVAPACKAGE.core.Config;
import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Feature;
import JAVAPACKAGE.core.Helpers;
import JAVAPACKAGE.core.Operation;
import JAVAPACKAGE.core.OptionEntry;
import JAVAPACKAGE.core.ProjectNameSDK;
import JAVAPACKAGE.core.SdkEntity;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.core.Utility;
import JAVAPACKAGE.feature.BaseFeature;
import JAVAPACKAGE.utility.Option;

public class ConcurrencyTest {

  static final int ROUNDS = 200;
  static final int WIDTH = 8;
  static final int OPS = 32;

  static Map<String, Object> map(Object... kv) {
    Map<String, Object> out = new LinkedHashMap<>();
    for (int i = 0; i + 1 < kv.length; i += 2) {
      out.put((String) kv[i], kv[i + 1]);
    }
    return out;
  }

  static List<Object> list(Object... items) {
    return new ArrayList<>(Arrays.asList(items));
  }

  // A project may start these for every client: a cache would answer some of
  // these requests, and a rate limit would hold them.
  static Map<String, Object> bare() {
    return map("cache", map("active", false), "ratelimit", map("active", false));
  }

  // A live client whose transport answers at once.
  static ProjectNameSDK liveClient() {
    BiFunction<String, Map<String, Object>, Map<String, Object>> fetch =
        (url, fetchdef) -> map(
            "status", 200,
            "statusText", "OK",
            "headers", new LinkedHashMap<String, Object>(),
            "json", (Supplier<Object>) () -> map("ok", true));
    return new ProjectNameSDK(RunnerSupport.atPath(map(
        "auth", map("active", false),
        "base", "http://concurrency.test/api",
        "allow", map("op", List.of("direct")),
        "feature", bare(),
        "system", map("fetch", fetch))));
  }

  // Runs body on WIDTH threads released together, and returns what they threw.
  static List<Throwable> atOnce(IntConsumer body) throws InterruptedException {
    CyclicBarrier start = new CyclicBarrier(WIDTH);
    ConcurrentLinkedQueue<Throwable> thrown = new ConcurrentLinkedQueue<>();
    List<Thread> threads = new ArrayList<>();
    for (int i = 0; i < WIDTH; i++) {
      final int n = i;
      Thread thread = new Thread(() -> {
        try {
          start.await();
          body.accept(n);
        }
        catch (Throwable t) {
          thrown.add(t);
        }
      });
      thread.start();
      threads.add(thread);
    }
    for (Thread thread : threads) {
      thread.join();
    }
    return new ArrayList<>(thrown);
  }

  @Test
  public void concurrentFirstRequestsSucceed() throws InterruptedException {
    for (int round = 0; round < ROUNDS; round++) {
      // A fresh client each round, so every request in it is a first request.
      ProjectNameSDK client = liveClient();
      List<Map<String, Object>> results = new ArrayList<>();
      for (int n = 0; n < WIDTH; n++) {
        results.add(null);
      }
      List<Throwable> thrown = atOnce(n -> results.set(n, client.direct(map("path", "p" + n))));

      assertTrue(thrown.isEmpty(), "round " + round + " threw: " + thrown);
      for (int n = 0; n < WIDTH; n++) {
        Map<String, Object> res = results.get(n);
        assertEquals(true, null == res ? null : res.get("ok"),
            "round " + round + ", request " + n + " failed: " + res);
      }
    }
  }

  @Test
  public void concurrentResolutionsShareOneCachedOperation() throws InterruptedException {
    for (int round = 0; round < ROUNDS; round++) {
      ProjectNameSDK client = liveClient();
      Utility utility = client.getUtility();
      Context root = client.getRootCtx();
      Operation[][] ops = new Operation[WIDTH][OPS];
      List<Throwable> thrown = atOnce(n -> {
        for (int k = 0; k < OPS; k++) {
          ops[n][k] = utility.makeContext.apply(map("opname", "op" + k), root).op;
        }
      });

      assertTrue(thrown.isEmpty(), "round " + round + " threw: " + thrown);
      for (int k = 0; k < OPS; k++) {
        Operation cached = utility.makeContext.apply(map("opname", "op" + k), root).op;
        for (int n = 0; n < WIDTH; n++) {
          assertSame(cached, ops[n][k],
              "round " + round + ": op" + k + " resolved to more than one Operation");
        }
      }
    }
  }

  static String addedSecret(int round, int n, int k) {
    return "ADDED-SECRET-" + round + "-" + n + "-" + k;
  }

  // Registers thread n's secrets, then counts the thread out of registering.
  static void registerSecrets(Utility utility, Context root, int round, int n,
      CountDownLatch registering) {
    try {
      for (int k = 0; k < OPS; k++) {
        utility.cleanAdd.apply(root, addedSecret(round, n, k));
      }
    }
    finally {
      registering.countDown();
    }
  }

  static void assertEverySecretMasked(Utility utility, Context root, int round) {
    for (int n = 0; n < WIDTH / 2; n++) {
      for (int k = 0; k < OPS; k++) {
        String added = addedSecret(round, n, k);
        assertEquals("[redacted]", utility.clean.apply(root, added),
            "round " + round + ": " + added + " was registered but not masked");
      }
    }
  }

  // Secrets registered on some threads while others clean: every clean masks
  // what was registered before it, the longer secret whole, and no
  // registration is lost.
  @Test
  public void concurrentRegistrationKeepsEverySecretMasked() throws InterruptedException {
    for (int round = 0; round < ROUNDS / 4; round++) {
      final int r = round;
      ProjectNameSDK client = liveClient();
      Utility utility = client.getUtility();
      Context root = client.getRootCtx();
      String inner = "INNER-SECRET-" + round;
      utility.cleanAdd.apply(root, inner);
      utility.cleanAdd.apply(root, "OUTER-" + inner + "-TAIL");
      String text = "a " + inner + " b OUTER-" + inner + "-TAIL c";
      String masked = "a [redacted] b [redacted] c";
      assertEquals(masked, utility.clean.apply(root, text));

      CountDownLatch registering = new CountDownLatch(WIDTH / 2);
      ConcurrentLinkedQueue<Object> wrong = new ConcurrentLinkedQueue<>();
      List<Throwable> thrown = atOnce(n -> {
        if (n < WIDTH / 2) {
          registerSecrets(utility, root, r, n, registering);
          return;
        }
        while (0 < registering.getCount()) {
          Object got = utility.clean.apply(root, text);
          if (!masked.equals(got)) {
            wrong.add(String.valueOf(got));
          }
        }
      });

      assertTrue(thrown.isEmpty(), "round " + round + " threw: " + thrown);
      assertTrue(wrong.isEmpty(), "round " + round + " cleaned to: " + wrong);
      assertEverySecretMasked(utility, root, round);
    }
  }

  // Requests on one client while secrets register on it: each request copies
  // the client's options, the registry among them.
  @Test
  public void concurrentRequestsSurviveRegistration() throws InterruptedException {
    for (int round = 0; round < ROUNDS / 4; round++) {
      final int r = round;
      ProjectNameSDK client = liveClient();
      Utility utility = client.getUtility();
      Context root = client.getRootCtx();
      CountDownLatch registering = new CountDownLatch(WIDTH / 2);
      ConcurrentLinkedQueue<Object> failed = new ConcurrentLinkedQueue<>();
      List<Throwable> thrown = atOnce(n -> {
        if (n < WIDTH / 2) {
          registerSecrets(utility, root, r, n, registering);
          return;
        }
        while (0 < registering.getCount()) {
          Map<String, Object> res = client.direct(map("path", "p" + n));
          if (!Boolean.TRUE.equals(res.get("ok"))) {
            failed.add(String.valueOf(res));
            return;
          }
        }
      });

      assertTrue(thrown.isEmpty(), "round " + round + " threw: " + thrown);
      assertTrue(failed.isEmpty(), "round " + round + ", a request failed: " + failed);
      assertEverySecretMasked(utility, root, round);
    }
  }

  // A feature's requests and what it keeps for the client: options set beside
  // active, the transport's answer ("fail" with a 503, "slow" after the
  // deadline) and the field that counts each request once.
  record ConcurrentFeature(Map<String, Object> options, String answer, String count) {}

  static final ConcurrentFeature PLAIN = new ConcurrentFeature(null, "", null);

  static final Map<String, ConcurrentFeature> CONCURRENT_FEATURES = Map.ofEntries(
      Map.entry("audit", new ConcurrentFeature(null, "", "records")),
      Map.entry("clienttrack", new ConcurrentFeature(null, "", "requests")),
      Map.entry("cost", new ConcurrentFeature(null, "", "total.calls")),
      Map.entry("idempotency", new ConcurrentFeature(map("methods", list("GET", "POST")), "", "issued")),
      Map.entry("metrics", new ConcurrentFeature(null, "", "total.count")),
      Map.entry("netsim", new ConcurrentFeature(null, "", "calls")),
      Map.entry("proxy", new ConcurrentFeature(
          map("url", "http://proxy.concurrency.test:3128"), "", "routed")),
      Map.entry("ratelimit", new ConcurrentFeature(map("rate", 1000000), "", null)),
      Map.entry("rbac", new ConcurrentFeature(
          map("rules", map("*", "read"), "permissions", list("read")), "", "allowed")),
      Map.entry("retry", new ConcurrentFeature(
          map("count", 1, "delay", map("min", 0, "max", 0)), "fail", "attempts")),
      Map.entry("streaming", new ConcurrentFeature(null, "", "opened")),
      Map.entry("telemetry", new ConcurrentFeature(null, "", "spans")),
      Map.entry("timeout", new ConcurrentFeature(map("ms", 1), "slow", "count")));

  // Answers each request with a list of one record, or as answer says.
  static BiFunction<String, Map<String, Object>, Map<String, Object>> concurrentFetch(
      String answer) {
    return (url, fetchdef) -> {
      if ("slow".equals(answer)) {
        try {
          Thread.sleep(10);
        }
        catch (InterruptedException e) {
          Thread.currentThread().interrupt();
        }
      }
      boolean fail = "fail".equals(answer);
      return map(
          "status", fail ? 503 : 200,
          "statusText", fail ? "Service Unavailable" : "OK",
          "headers", map("content-type", "application/json"),
          "json", (Supplier<Object>) () -> list(map("id", "c1")));
    };
  }

  // The client's entity accessors, by name.
  static List<String> accessors() {
    List<String> names = new ArrayList<>();
    for (Method m : ProjectNameSDK.class.getMethods()) {
      if (SdkEntity.class.equals(m.getReturnType()) && 1 == m.getParameterCount()
          && Map.class.equals(m.getParameterTypes()[0])) {
        names.add(m.getName());
      }
    }
    Collections.sort(names);
    return names;
  }

  static SdkEntity entity(ProjectNameSDK client, String accessor) {
    try {
      return (SdkEntity) ProjectNameSDK.class.getMethod(accessor, Map.class)
          .invoke(client, (Object) null);
    }
    catch (ReflectiveOperationException e) {
      throw new IllegalStateException(e);
    }
  }

  // Lists the entity the client's named accessor makes, and returns what the
  // list threw.
  static RuntimeException concurrentList(ProjectNameSDK client, String accessor) {
    return concurrentList(client, accessor, null);
  }

  static RuntimeException concurrentList(ProjectNameSDK client, String accessor,
      Map<String, Object> ctrl) {
    try {
      entity(client, accessor).list(null, ctrl);
      return null;
    }
    catch (RuntimeException err) {
      return err;
    }
  }

  // The first of the client's entity accessors whose list succeeds, or null
  // where none does.
  static String concurrentLister(ProjectNameSDK client) {
    for (String accessor : accessors()) {
      if (null == concurrentList(client, accessor)) {
        return accessor;
      }
    }
    return null;
  }

  // The field of the client's feature that path names: an int, or the size of
  // a list.
  static int concurrentCount(ProjectNameSDK client, String name, String path)
      throws ReflectiveOperationException {
    for (Feature f : client.features) {
      if (name.equals(f.getName())) {
        Object v = f;
        for (String field : path.split("\\.")) {
          v = v.getClass().getField(field).get(v);
        }
        return v instanceof List ? ((List<?>) v).size() : ((Number) v).intValue();
      }
    }
    return -1;
  }

  // A live client with the named feature active, or with none where name is
  // null.
  static ProjectNameSDK concurrentFeatureClient(String name, ConcurrentFeature run) {
    Map<String, Object> features = bare();
    Map<String, Object> opts = map(
        "auth", map("active", false),
        "base", "http://concurrency.test/api",
        "system", map("fetch", concurrentFetch(run.answer())),
        "feature", features);
    if (null != name) {
      Map<String, Object> options = map("active", true);
      if (null != run.options()) {
        options.putAll(run.options());
      }
      features.put(name, options);
    }
    return new ProjectNameSDK(RunnerSupport.atPath(opts));
  }

  // Rounds of lists at once on the client, and what went wrong, or null.
  static String concurrentRequests(ProjectNameSDK client, String name, ConcurrentFeature run,
      String accessor) throws Exception {
    int rounds = ROUNDS / 10;
    RuntimeException[] failed = new RuntimeException[rounds * WIDTH];
    for (int round = 0; round < rounds; round++) {
      final int r = round;
      List<Throwable> thrown = atOnce(n -> failed[r * WIDTH + n] = concurrentList(client, accessor));
      if (!thrown.isEmpty()) {
        return "round " + round + " threw: " + thrown;
      }
    }
    for (int i = 0; i < failed.length; i++) {
      if ("".equals(run.answer()) && null != failed[i]) {
        return "request " + i + " failed: " + failed[i];
      }
      if (!"".equals(run.answer()) && null == failed[i]) {
        return "request " + i + " succeeded against a " + run.answer() + " transport";
      }
    }
    if (null != run.count()) {
      int got = concurrentCount(client, name, run.count());
      if (failed.length != got) {
        return run.count() + " is " + got + " after " + failed.length + " requests";
      }
    }
    return null;
  }

  // Requests at once on one client with each of the SDK's features active:
  // what a feature keeps for the client is shared by every request, and
  // counts each request once.
  @Test
  @SuppressWarnings("unchecked")
  public void concurrentFeaturesCountEachRequestOnce() throws Exception {
    String accessor = concurrentLister(concurrentFeatureClient(null, PLAIN));
    assumeTrue(null != accessor, "no entity of this SDK lists");

    List<String> names = new ArrayList<>();
    for (String name : ((Map<String, Object>) Config.sharedConfig().get("feature")).keySet()) {
      // The test feature answers in place of the transport.
      if (!"test".equals(name)) {
        names.add(name);
      }
    }
    Collections.sort(names);

    int ran = 0;
    List<String> failures = new ArrayList<>();
    for (String name : names) {
      ConcurrentFeature run = CONCURRENT_FEATURES.getOrDefault(name, PLAIN);
      ProjectNameSDK client;
      try {
        client = concurrentFeatureClient(name, run);
      }
      catch (RuntimeException err) {
        System.out.println("features: the client refuses " + name + ": " + err.getMessage());
        continue;
      }
      // A feature can refuse a request by its shape, as validate refuses a
      // list missing a required parameter: list an entity it accepts. The limit
      // of a slow run is left out, as a busy machine passes it.
      ConcurrentFeature probed = "slow".equals(run.answer()) ? PLAIN
          : new ConcurrentFeature(run.options(), "", null);
      String lister = concurrentLister(concurrentFeatureClient(name, probed));
      if (null == lister) {
        System.out.println("features: no entity lists with " + name + " active");
        continue;
      }
      String failure = concurrentRequests(client, name, run, lister);
      if (null == failure) {
        ran++;
      }
      else {
        failures.add(name + ": " + failure);
      }
    }
    System.out.println("features: ran " + ran + " of " + names.size());
    assertTrue(failures.isEmpty(), String.join("\n", failures));
  }

  // Loads at once on one test-mode client, whose mock keeps the records every
  // request of the client reads and writes.
  @Test
  public void concurrentTestModeRequestsSucceed() throws InterruptedException {
    Map<String, Object> seed = new LinkedHashMap<>();
    ProjectNameSDK plain = ProjectNameSDK.testSDK();
    for (String accessor : accessors()) {
      seed.put(entity(plain, accessor).getName(), map("c1", map("id", "c1")));
    }
    ProjectNameSDK client = ProjectNameSDK.testSDK(
        map("entity", seed), RunnerSupport.atPath(map("feature", bare())));
    String found = null;
    for (String accessor : accessors()) {
      if (null == concurrentLoad(client, accessor)) {
        found = accessor;
        break;
      }
    }
    assumeTrue(null != found, "no entity of this SDK loads a seeded record");

    final String accessor = found;
    ConcurrentLinkedQueue<String> failed = new ConcurrentLinkedQueue<>();
    List<Throwable> thrown = atOnce(n -> {
      for (int i = 0; i < ROUNDS; i++) {
        RuntimeException err = concurrentLoad(client, accessor);
        if (null != err) {
          failed.add("load " + i + ": " + err);
          return;
        }
      }
    });

    assertTrue(thrown.isEmpty(), "threw: " + thrown);
    assertTrue(failed.isEmpty(), "failed: " + failed);
  }

  static RuntimeException concurrentLoad(ProjectNameSDK client, String accessor) {
    try {
      entity(client, accessor).load(map("id", "c1"), null);
      return null;
    }
    catch (RuntimeException err) {
      return err;
    }
  }

  static final int ABANDONED_ROUNDS = 10;
  static final String HELD_MARK = "x-held";

  // Sits between timeout and cost, and holds an attempt until the test lets it
  // go: before it is sent where early, else, by the transport, once it is. The
  // attempt then writes on its call, as a wrapper does.
  public static class HeldFeature extends BaseFeature {

    final boolean early;
    final CountDownLatch sent = new CountDownLatch(1);
    final CountDownLatch released = new CountDownLatch(1);
    final CountDownLatch ended = new CountDownLatch(1);
    // What the call does first, and what the attempt does last.
    Consumer<Context> start = (ctx) -> {};
    Consumer<Context> late = (ctx) -> {};
    Context call;

    HeldFeature(boolean early) {
      super("held", "0.0.1", true);
      this.early = early;
    }

    @Override
    public void init(Context ctx, Map<String, Object> options) {
      Utility.FetcherFn inner = ctx.utility.fetcher;
      ctx.utility.fetcher = (own, url, fetchdef) -> {
        if (this.early) {
          await(this.released);
        }
        try {
          return inner.fetch(own, url, fetchdef);
        }
        finally {
          for (Map<String, Object> written : written(own, fetchdef.get("headers"))) {
            written.put(HELD_MARK, "1");
          }
          this.late.accept(own);
          this.ended.countDown();
        }
      };
    }

    @Override
    public void prePoint(Context ctx) {
      this.start.accept(ctx);
    }

    // The caller comes here with its own call once it has an answer or has
    // given up, and goes on once the attempt is sent, unless that is held.
    @Override
    public void preResponse(Context ctx) {
      this.call = ctx;
      if (!this.early) {
        await(this.sent);
      }
    }

    @SuppressWarnings("unchecked")
    static List<Map<String, Object>> written(Context ctx, Object headers) {
      return List.of(ctx.out, ctx.ctrl.explain, (Map<String, Object>) headers);
    }

    // How much of what the attempt wrote the caller's call holds.
    long marks() {
      return written(this.call, this.call.spec.headers).stream()
          .filter(live -> live.containsKey(HELD_MARK)).count();
    }

    // Lets an attempt the deadline gave up on finish.
    void land() {
      this.released.countDown();
      await(this.ended);
      assertEquals("timeout", ((SdkError) this.call.ctrl.err).code);
    }
  }

  static void await(CountDownLatch latch) {
    try {
      latch.await();
    }
    catch (InterruptedException e) {
      Thread.currentThread().interrupt();
    }
  }

  // An entity accessor that lists, on an SDK that takes a feature of the test's
  // own and these options.
  static String heldLister(String... options) {
    assumeTrue(taken("extend"), "this SDK takes no extend option");
    return lister(options);
  }

  static String lister(String... options) {
    for (String id : options) {
      assumeTrue(taken(id), "this SDK takes no " + id + " option");
    }
    String accessor = concurrentLister(concurrentFeatureClient(null, PLAIN));
    assumeTrue(null != accessor, "no entity of this SDK lists");
    return accessor;
  }

  static boolean taken(String id) {
    OptionEntry entry = Option.OPTION.get(id);
    return null != entry && null == entry.retired();
  }

  // Lists once on a new client whose attempt held holds, and returns the client.
  // A project may start retry, which would send another.
  static ProjectNameSDK heldList(HeldFeature held, String accessor, int ms,
      Map<String, Object> cost) {
    List<Object> features = list(
        map("name", "held", "active", true),
        map("name", "timeout", "active", true, "ms", ms),
        map("name", "retry", "active", false));
    if (null != cost) {
      features.add(0, cost);
    }
    BiFunction<String, Map<String, Object>, Map<String, Object>> fetch = (url, fetchdef) -> {
      held.sent.countDown();
      await(held.released);
      return concurrentFetch("").apply(url, fetchdef);
    };
    ProjectNameSDK client = new ProjectNameSDK(RunnerSupport.atPath(map(
        "auth", map("active", false),
        "base", "http://concurrency.test/api",
        "system", map("fetch", fetch),
        "feature", features,
        "extend", list(held))));
    entity(client, accessor).list(null, map("explain", map(), "throw", false));
    return client;
  }

  // An attempt the deadline gave up on runs on, on a thread of its own, and
  // nothing it writes then reaches the caller. What an attempt taken in time
  // wrote does.
  @Test
  void concurrentAbandonedAttemptLeavesItsCallAlone() {
    String accessor = heldLister("feature.timeout.ms");
    long seen = 0;
    for (int round = 0; round < ABANDONED_ROUNDS; round++) {
      HeldFeature held = new HeldFeature(1 == round % 2);
      heldList(held, accessor, 5, null);
      held.land();
      seen += held.marks();
    }
    System.out.println("timeout: " + ABANDONED_ROUNDS + " abandoned attempt(s), " + seen +
        " write(s) seen by the caller");
    assertEquals(0, seen, "write(s) of an abandoned attempt on its caller's call");

    HeldFeature held = new HeldFeature(false);
    held.released.countDown();
    heldList(held, accessor, 60000, null);
    assertEquals(3, held.marks(), "of the 3 writes of an attempt taken in time");
  }

  // Has a call's entity hand out a link to a file as its url, as a model says it.
  static void linked(Context ctx) {
    String name = ctx.entity.getName();
    Map<String, Object> entities = new LinkedHashMap<>(Helpers.toMapAny(ctx.config.get("entity")));
    Map<String, Object> entity = new LinkedHashMap<>(Helpers.toMapAny(entities.get(name)));
    entity.put("links", List.of("url"));
    entities.put(name, entity);
    ctx.config = new LinkedHashMap<>(ctx.config);
    ctx.config.put("entity", entities);
  }

  // An attempt the deadline gave up on masks the links its call held when it
  // started, whatever the caller does with its entity since. What the attempt
  // is told for itself stays with it.
  @Test
  void concurrentAbandonedAttemptKeepsItsSecretsToItself() {
    String accessor = heldLister("feature.timeout.ms");
    for (int round = 0; round < ABANDONED_ROUNDS; round++) {
      String link = "https://files.example.test/e1?sig=" + addedSecret(round, 0, 0);
      String known = addedSecret(round, 1, 0);
      String told = addedSecret(round, 2, 0);
      List<Object> shown = new ArrayList<>();
      HeldFeature held = new HeldFeature(1 == round % 2);
      held.start = (ctx) -> {
        linked(ctx);
        ctx.entity.data(map("url", link));
        ctx.utility.cleanAddCall.apply(ctx, known);
      };
      held.late = (ctx) -> {
        ctx.utility.cleanAddCall.apply(ctx, told);
        shown.add(ctx.utility.clean.apply(ctx, String.join(" ", known, told, link)));
      };
      heldList(held, accessor, 5, null);
      held.call.entity.data(map("id", "e2"));
      held.land();
      assertEquals(List.of("[redacted] [redacted] [redacted]"), shown, "the attempt shows");
      assertFalse(held.call.utility.cleanSecret.apply(held.call, "x-note", told),
          "the caller masks what the attempt was told");
    }
  }

  // The attempts the client's cost feature charged, at a price of 1 each: those
  // filed under an operation, then those under _.direct.
  static int[] chargedAttempts(ProjectNameSDK client) throws ReflectiveOperationException {
    int[] charged = new int[2];
    for (Feature f : client.features) {
      if ("cost".equals(f.getName())) {
        Map<?, ?> ops = (Map<?, ?>) f.getClass().getField("ops").get(f);
        for (Map.Entry<?, ?> op : ops.entrySet()) {
          double amount = op.getValue().getClass().getField("amount").getDouble(op.getValue());
          charged["_.direct".equals(op.getKey()) ? 1 : 0] += (int) amount;
        }
      }
    }
    return charged;
  }

  // cost files an attempt the deadline gave up on once, under the operation
  // that sent it, whether it was sent before the deadline or after.
  @Test
  void concurrentAbandonedAttemptIsChargedToItsOperation() throws ReflectiveOperationException {
    String accessor = heldLister("feature.timeout.ms", "feature.cost.unit");
    int charged = 0;
    int direct = 0;
    for (int round = 0; round < ABANDONED_ROUNDS; round++) {
      HeldFeature held = new HeldFeature(1 == round % 2);
      ProjectNameSDK client =
          heldList(held, accessor, 5, map("name", "cost", "active", true, "unit", 1));
      int early = chargedAttempts(client)[0];
      held.land();
      assertEquals(held.early ? 0 : 1, early, "attempt(s) charged as the caller gave up on one");
      assertEquals(1, concurrentCount(client, "cost", "total.calls"), "call(s) for one request");
      int[] filed = chargedAttempts(client);
      charged += filed[0];
      direct += filed[1];
    }
    System.out.println("cost: " + ABANDONED_ROUNDS + " timed out request(s) charged " + charged +
        " attempt(s) to their operation, " + direct + " to _.direct");
    assertEquals(ABANDONED_ROUNDS, charged, "attempt(s) charged to their operation");
    assertEquals(0, direct, "attempt(s) filed under _.direct");
  }

  // More calls than the common pool has workers.
  static final int CROWD = 4 * Math.max(2, Runtime.getRuntime().availableProcessors());

  // A client of this transport, or of the SDK's own where fetch is null, under
  // a deadline where ms is one.
  static ProjectNameSDK crowdClient(String base,
      BiFunction<String, Map<String, Object>, Map<String, Object>> fetch, int ms) {
    Map<String, Object> features = bare();
    features.put("retry", map("active", false));
    features.put("timeout", 0 < ms ? map("active", true, "ms", ms) : map("active", false));
    Map<String, Object> opts = map("auth", map("active", false), "base", base, "feature", features);
    if (null != fetch) {
      opts.put("system", map("fetch", fetch));
    }
    return new ProjectNameSDK(RunnerSupport.atPath(opts));
  }

  // How many of these lists have ended within 20 seconds, with this error's
  // code, or well where that is null.
  static long ended(List<CompletableFuture<RuntimeException>> lists, String code)
      throws Exception {
    long end = System.nanoTime() + TimeUnit.SECONDS.toNanos(20);
    long count = 0;
    for (CompletableFuture<RuntimeException> list : lists) {
      try {
        RuntimeException err = list.get(Math.max(1, end - System.nanoTime()), TimeUnit.NANOSECONDS);
        if (Objects.equals(code, err instanceof SdkError ? ((SdkError) err).code
            : null == err ? null : String.valueOf(err))) {
          count++;
        }
      }
      catch (TimeoutException e) {
        // Under way still.
      }
    }
    return count;
  }

  // Calls from the common pool whose transport answers none: each ends at its
  // own deadline, whatever else waits for a worker.
  @Test
  public void concurrentDeadlinesHoldInTheCommonPool() throws Exception {
    String accessor = lister("feature.timeout.ms");
    CountDownLatch released = new CountDownLatch(1);
    ProjectNameSDK client = crowdClient("http://concurrency.test/api", (url, fetchdef) -> {
      await(released);
      return concurrentFetch("").apply(url, fetchdef);
    }, 50);
    List<CompletableFuture<RuntimeException>> lists = new ArrayList<>();
    for (int i = 0; i < CROWD; i++) {
      lists.add(CompletableFuture.supplyAsync(() -> concurrentList(client, accessor)));
    }
    long ended = ended(lists, "timeout");
    released.countDown();

    System.out.println("limits: " + ended + " of " + CROWD
        + " calls from a shared pool ended at their deadline");
    assertEquals(CROWD, ended, "calls ended at their deadline");
  }

  // Attempts answered once all of them are sent: no deadline passes while its
  // attempt waits for a thread.
  @Test
  public void concurrentAttemptsAreSentAtOnce() throws Exception {
    String accessor = lister("feature.timeout.ms");
    CountDownLatch sent = new CountDownLatch(CROWD);
    ProjectNameSDK client = crowdClient("http://concurrency.test/api", (url, fetchdef) -> {
      sent.countDown();
      await(sent);
      return concurrentFetch("").apply(url, fetchdef);
    }, 10000);
    List<CompletableFuture<RuntimeException>> lists = new ArrayList<>();
    for (int i = 0; i < CROWD; i++) {
      lists.add(CompletableFuture.supplyAsync(() -> concurrentList(client, accessor),
          (run) -> new Thread(run).start()));
    }
    long answered = ended(lists, null);
    long waiting = sent.getCount();
    for (long i = 0; i < waiting; i++) {
      sent.countDown();
    }

    System.out.println("attempts: " + (CROWD - waiting) + " of " + CROWD + " sent at once");
    assertEquals(0, waiting, "attempts that waited for a thread");
    assertEquals(CROWD, answered, "calls answered");
  }

  // Calls from the common pool whose transport needs a worker of it too: a call
  // that waits for its attempt leaves it one.
  @Test
  public void concurrentCallsLeaveTheCommonPoolAWorker() throws Exception {
    String accessor = lister("feature.timeout.ms");
    ProjectNameSDK client = crowdClient("http://concurrency.test/api", (url, fetchdef) ->
        CompletableFuture.supplyAsync(() -> concurrentFetch("").apply(url, fetchdef)).join(), 5000);
    List<CompletableFuture<RuntimeException>> lists = new ArrayList<>();
    for (int i = 0; i < CROWD; i++) {
      lists.add(CompletableFuture.supplyAsync(() -> concurrentList(client, accessor)));
    }
    long answered = ended(lists, null);

    System.out.println("workers: " + answered + " of " + CROWD
        + " calls from a shared pool answered by a transport that needs it");
    assertEquals(CROWD, answered, "calls answered");
  }

  // A server that counts each request as it comes, and answers it with a list
  // of one record once it may.
  static HttpServer listener(CountDownLatch came, CountDownLatch released) throws IOException {
    HttpServer server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
    server.setExecutor((run) -> new Thread(run).start());
    server.createContext("/", (exchange) -> {
      came.countDown();
      await(released);
      byte[] body = "[{\"id\":\"c1\"}]".getBytes(StandardCharsets.UTF_8);
      exchange.getResponseHeaders().set("content-type", "application/json");
      exchange.sendResponseHeaders(200, body.length);
      exchange.getResponseBody().write(body);
      exchange.close();
    });
    server.start();
    return server;
  }

  // Work of the application's own, on so many workers of the common pool until
  // they may go on.
  static void hold(int workers, CountDownLatch free) {
    CountDownLatch busy = new CountDownLatch(workers);
    for (int i = 0; i < workers; i++) {
      ForkJoinPool.commonPool().execute(() -> {
        busy.countDown();
        await(free);
      });
    }
    await(busy);
  }

  // A call that carries a signal, by the SDK's own transport, while the
  // application holds every worker of the common pool.
  @Test
  public void concurrentSignalNeedsNoWorkerOfTheCommonPool() throws Exception {
    String accessor = lister();
    HttpServer server = listener(new CountDownLatch(0), new CountDownLatch(0));
    ProjectNameSDK client =
        crowdClient("http://127.0.0.1:" + server.getAddress().getPort(), null, 0);
    CountDownLatch free = new CountDownLatch(1);
    long answered;
    try {
      hold(ForkJoinPool.getCommonPoolParallelism(), free);
      Map<String, Object> ctrl = map("signal", new CompletableFuture<Object>());
      answered = ended(List.of(CompletableFuture.supplyAsync(
          () -> concurrentList(client, accessor, ctrl), (run) -> new Thread(run).start())), null);
    }
    finally {
      free.countDown();
      server.stop(0);
    }

    System.out.println("signal: " + answered + " of 1 calls answered while a shared pool was busy");
    assertEquals(1, answered, "calls answered");
  }

  // A call on a worker that has queued others, cancelled once one of those is
  // sent too: a wait that ran it on top would end only after it.
  @Test
  public void concurrentCancelEndsACallBeforeThoseItQueued() throws Exception {
    String accessor = lister();
    CountDownLatch came = new CountDownLatch(2);
    CountDownLatch released = new CountDownLatch(1);
    HttpServer server = listener(came, released);
    ProjectNameSDK client =
        crowdClient("http://127.0.0.1:" + server.getAddress().getPort(), null, 0);
    List<CompletableFuture<RuntimeException>> queued = new ArrayList<>();
    for (int i = 0; i < CROWD; i++) {
      queued.add(new CompletableFuture<>());
    }
    CompletableFuture<Object> signal = new CompletableFuture<>();
    CompletableFuture<RuntimeException> own = new CompletableFuture<>();
    long cancelled;
    long answered;
    try {
      hold(Math.max(0, ForkJoinPool.getCommonPoolParallelism() - 1), released);
      ForkJoinPool.commonPool().execute(() -> {
        for (CompletableFuture<RuntimeException> list : queued) {
          CompletableFuture.runAsync(() -> list.complete(concurrentList(client, accessor)));
        }
        new Thread(() -> {
          await(came);
          signal.cancel(true);
        }).start();
        own.complete(concurrentList(client, accessor, map("signal", signal)));
      });
      cancelled = ended(List.of(own), "request_aborted");
      released.countDown();
      answered = ended(queued, null);
    }
    finally {
      released.countDown();
      server.stop(0);
    }

    System.out.println("cancel: " + cancelled + " of 1 calls ended at its cancel, and " + answered
        + " of " + CROWD + " it had queued were answered");
    assertEquals(1, cancelled, "calls ended at their cancel");
    assertEquals(CROWD, answered, "queued calls answered");
  }

  static void pause(long ms) {
    try {
      Thread.sleep(ms);
    }
    catch (InterruptedException e) {
      Thread.currentThread().interrupt();
    }
  }

  // Whether a request carries the token: in its URL, in a header, or as the
  // key half of a Basic pair.
  static boolean carries(String url, Map<String, Object> fetchdef, String token) {
    List<Object> places = new ArrayList<>(List.of(url));
    if (fetchdef.get("headers") instanceof Map<?, ?> headers) {
      places.addAll(headers.values());
    }
    for (Object place : places) {
      String text = String.valueOf(place);
      if (text.contains(token)) {
        return true;
      }
      if (text.regionMatches(true, 0, "Basic ", 0, 6)) {
        try {
          String pair = new String(Base64.getDecoder().decode(text.substring(6).trim()),
              StandardCharsets.UTF_8);
          if (pair.startsWith(token + ":")) {
            return true;
          }
        }
        catch (IllegalArgumentException e) {
          // Not a pair.
        }
      }
    }
    return false;
  }

  static final String STALE = "STALE-TOKEN";

  // A token endpoint, and an API that refuses STALE. A refresh takes 10 ms and
  // answers the next token, or 300 ms and a 503 while failing is set. A request
  // carrying STALE is refused once `held` such requests have come, the nth of
  // them n times gapms later.
  static final class TokenApi implements BiFunction<String, Map<String, Object>, Map<String, Object>> {
    final AtomicInteger refreshed = new AtomicInteger();
    final AtomicInteger refused = new AtomicInteger();
    final CountDownLatch held;
    final long gapms;
    volatile boolean failing;
    volatile int expires = 3600;
    volatile Runnable refreshing = () -> {};

    TokenApi(int held, long gapms) {
      this.held = new CountDownLatch(held);
      this.gapms = gapms;
    }

    @Override
    public Map<String, Object> apply(String url, Map<String, Object> fetchdef) {
      if (url.endsWith("/auth/token")) {
        int n = refreshed.getAndIncrement();
        refreshing.run();
        if (failing) {
          pause(300);
          return answer(503, map());
        }
        pause(10);
        return answer(200, map("access_token", "ACCESS" + n, "expires_in", expires));
      }
      if (carries(url, fetchdef, STALE)) {
        int n = refused.getAndIncrement();
        held.countDown();
        try {
          held.await(10, TimeUnit.SECONDS);
        }
        catch (InterruptedException e) {
          Thread.currentThread().interrupt();
        }
        pause(n * gapms);
        return answer(401, map());
      }
      return answer(200, list(map("id", "c1")));
    }

    static Map<String, Object> answer(int status, Object body) {
      return map(
          "status", status,
          "statusText", 200 == status ? "OK" : "Refused",
          "headers", map("content-type", "application/json"),
          "json", (Supplier<Object>) () -> body);
    }
  }

  // The accessor the secrets tests list with, or null where they cannot run
  // on this SDK, having said why after label.
  @SuppressWarnings("unchecked")
  static String secretsAccessor(String label) {
    Map<String, Object> features = (Map<String, Object>) Config.sharedConfig().get("feature");
    Map<String, Object> options =
        RunnerSupport.atHome(Helpers.toMapAny(Config.sharedConfig().get("options")));
    String skip = !features.containsKey("secrets") ? "this SDK lacks the secrets feature"
        : null == options || !options.containsKey("auth")
        ? "this SDK's config declares no auth, so it places no credential"
        : null == RunnerSupport.keyed(null) ? RunnerSupport.UNKEYED
        : null;
    String accessor = null == skip ? concurrentLister(concurrentFeatureClient(null, PLAIN)) : null;
    if (null == skip && null == accessor) {
      skip = "no entity of this SDK lists";
    }
    if (null != skip) {
      System.out.println(label + ": skipped, " + skip);
    }
    return accessor;
  }

  // A live client whose secrets feature refreshes its tokens from api, holding
  // `token` to start with where one is given.
  static ProjectNameSDK secretsClient(TokenApi api, String token) {
    Map<String, Object> features = bare();
    features.put("secrets", map(
        "active", true,
        "name", "refresh_token",
        "providers", list(map("kind", "memory", "values", map("REFRESH_TOKEN", "REFRESH01"))),
        "exchange", map(
            "active", true, "grant", "refresh_token",
            "url", "http://concurrency.test/api/auth/token",
            "request", "refresh_token", "response", "access_token",
            "statuses", list(401), "retries", 1)));
    Map<String, Object> opts = RunnerSupport.schemeCredential(
        RunnerSupport.schemeOf(RunnerSupport.keyed(null)), token);
    opts.putAll(map(
        "base", "http://concurrency.test/api",
        "system", map("fetch", api),
        "feature", features));
    return new ProjectNameSDK(RunnerSupport.keyed(RunnerSupport.atPath(opts)));
  }

  // Lists on WIDTH threads released together, thread n after n times
  // staggerms, and returns what each list threw.
  static RuntimeException[] secretsLists(ProjectNameSDK client, String accessor,
      long staggerms) throws InterruptedException {
    RuntimeException[] failed = new RuntimeException[WIDTH];
    List<Throwable> thrown = atOnce(n -> {
      pause(n * staggerms);
      failed[n] = concurrentList(client, accessor);
    });
    assertTrue(thrown.isEmpty(), "threw: " + thrown);
    return failed;
  }

  static long succeeded(RuntimeException[] failed) {
    return Arrays.stream(failed).filter(err -> null == err).count();
  }

  // First requests at once on one client while its token endpoint fails:
  // they make one refresh between them and each fails with its error, and
  // the first request after it refreshes again.
  @Test
  public void concurrentFirstRequestsShareOneFailedRefresh() throws InterruptedException {
    String accessor = secretsAccessor("refresh");
    if (null == accessor) {
      return;
    }

    TokenApi api = new TokenApi(0, 0);
    api.failing = true;
    ProjectNameSDK client = secretsClient(api, null);
    RuntimeException[] failed = secretsLists(client, accessor, 0);
    int first = api.refreshed.get();
    long shared = Arrays.stream(failed).filter(err -> null != err
        && String.valueOf(err.getMessage()).contains("token exchange failed: 503")).count();
    api.failing = false;
    RuntimeException next = concurrentList(client, accessor);

    System.out.println("refresh: " + shared + " of " + WIDTH + " first requests shared " + first
        + " failed refresh(s)");
    assertEquals(1, first, "refreshes by the first requests");
    assertEquals(WIDTH, shared, "first requests failed with the refresh's error: "
        + Arrays.toString(failed));
    assertEquals(null, next, "the request after the failure failed");
    assertEquals(2, api.refreshed.get(), "refreshes");
  }

  // Requests at once whose token the API refuses, each refusal answered later
  // than the last: they make one refresh between them.
  @Test
  public void concurrentRefusedRequestsShareOneRefresh() throws InterruptedException {
    String accessor = secretsAccessor("refusal");
    if (null == accessor) {
      return;
    }

    TokenApi api = new TokenApi(WIDTH, 5);
    RuntimeException[] failed = secretsLists(secretsClient(api, STALE), accessor, 0);

    System.out.println("refusal: " + succeeded(failed) + " of " + api.refused.get()
        + " refused requests shared " + api.refreshed.get() + " refresh(s)");
    assertEquals(WIDTH, api.refused.get(), "requests refused");
    assertEquals(WIDTH, succeeded(failed), "requests succeeded: " + Arrays.toString(failed));
    assertEquals(1, api.refreshed.get(), "refreshes");
  }

  // Requests begun one after another while a token is refreshed, each carrying
  // the token held when it began: a request refused for its token takes the
  // token refreshed since, rather than refreshing again.
  @Test
  public void concurrentRequestsCompareTheTokenTheySent() throws InterruptedException {
    String accessor = secretsAccessor("placement");
    if (null == accessor) {
      return;
    }

    TokenApi api = new TokenApi(0, 0);
    RuntimeException[] failed = secretsLists(secretsClient(api, STALE), accessor, 5);

    System.out.println("placement: " + succeeded(failed) + " of " + WIDTH
        + " requests made while a token was refreshed shared " + api.refreshed.get() + " refresh(s)");
    assertEquals(WIDTH, succeeded(failed), "requests succeeded: " + Arrays.toString(failed));
    assertEquals(1, api.refreshed.get(), "refreshes");
  }

  // Requests begun one after another once the token is past its life: they
  // make one renewal between them.
  @Test
  public void concurrentRenewalsShareOneRefresh() throws InterruptedException {
    String accessor = secretsAccessor("renewal");
    if (null == accessor) {
      return;
    }

    TokenApi api = new TokenApi(0, 0);
    api.expires = 1;
    ProjectNameSDK client = secretsClient(api, null);
    assertEquals(null, concurrentList(client, accessor), "the first request failed");
    int before = api.refreshed.get();
    api.expires = 3600;
    pause(1100);
    RuntimeException[] failed = secretsLists(client, accessor, 5);
    int renewed = api.refreshed.get() - before;

    System.out.println("renewal: " + succeeded(failed) + " of " + WIDTH
        + " requests past their token's life shared " + renewed + " refresh(s)");
    assertEquals(WIDTH, succeeded(failed), "requests succeeded: " + Arrays.toString(failed));
    assertEquals(1, renewed, "renewals");
  }

  // Requests that a worker of the common pool has queued when it refreshes: a
  // transport that waits there for its answer runs them on top of the wait,
  // and each needs the refresh.
  @Test
  public void concurrentQueuedRequestsShareOneRefresh() throws Exception {
    String accessor = secretsAccessor("queued");
    if (null == accessor) {
      return;
    }

    TokenApi api = new TokenApi(0, 0);
    CountDownLatch begun = new CountDownLatch(1);
    api.refreshing = () -> {
      begun.countDown();
      CompletableFuture.runAsync(() -> pause(50), (run) -> new Thread(run).start()).join();
    };
    ProjectNameSDK client = secretsClient(api, null);
    List<CompletableFuture<RuntimeException>> lists = new ArrayList<>();
    for (int i = 0; i < CROWD; i++) {
      lists.add(new CompletableFuture<>());
    }
    CompletableFuture.runAsync(() -> {
      for (CompletableFuture<RuntimeException> list : lists.subList(1, CROWD)) {
        CompletableFuture.runAsync(() -> {
          await(begun);
          list.complete(concurrentList(client, accessor));
        });
      }
      lists.get(0).complete(concurrentList(client, accessor));
    });
    long succeeded = ended(lists, null);

    System.out.println("queued: " + succeeded + " of " + CROWD
        + " requests from a shared pool shared " + api.refreshed.get() + " refresh(s)");
    assertEquals(CROWD, succeeded, "requests succeeded");
    assertEquals(1, api.refreshed.get(), "refreshes");
  }
}

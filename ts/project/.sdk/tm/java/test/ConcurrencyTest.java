package JAVAPACKAGE.sdktest;

// Requests in flight at once on one client. Each resolves its operation
// through the cache the client's root context shares with every request, and
// registers and cleans secrets through the one registry the client holds.

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertSame;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.junit.jupiter.api.Assumptions.assumeTrue;

import java.lang.reflect.Method;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentLinkedQueue;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.CyclicBarrier;
import java.util.concurrent.ForkJoinPool;
import java.util.concurrent.TimeUnit;
import java.util.function.BiFunction;
import java.util.function.IntConsumer;
import java.util.function.Supplier;

import org.junit.jupiter.api.Test;

import JAVAPACKAGE.core.Config;
import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Feature;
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
    try {
      entity(client, accessor).list(null, null);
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
    // A request its deadline cut short leaves the transport's answer running
    // in the common pool, where a later deadline would wait behind it.
    ForkJoinPool.commonPool().awaitQuiescence(30, TimeUnit.SECONDS);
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
          this.ended.countDown();
        }
      };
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
}

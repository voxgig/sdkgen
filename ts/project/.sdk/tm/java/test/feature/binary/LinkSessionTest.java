package JAVAPACKAGE.sdktest;

// An upload session at a link, beyond its shared cases: what data cannot say. Streams and
// files on a disk, real sockets, a limit of the transport's own, a call that is given up
// on, threads, and what a client keeps of an upload.

import static JAVAPACKAGE.sdktest.BinaryTest.has;
import static JAVAPACKAGE.sdktest.BinaryTest.num;
import static JAVAPACKAGE.sdktest.CorpusCase.list;
import static JAVAPACKAGE.sdktest.CorpusCase.map;
import static JAVAPACKAGE.sdktest.CorpusCase.member;
import static JAVAPACKAGE.sdktest.CorpusCase.merged;
import static JAVAPACKAGE.sdktest.CorpusCase.quoted;
import static JAVAPACKAGE.sdktest.CorpusCase.text;
import static JAVAPACKAGE.sdktest.CorpusSupport.featured;
import static JAVAPACKAGE.sdktest.FarSite.bare;
import static JAVAPACKAGE.sdktest.FarSite.hooked;
import static JAVAPACKAGE.sdktest.FarSite.wrapped;
import static JAVAPACKAGE.sdktest.LinkFar.HUGE;
import static JAVAPACKAGE.sdktest.LinkFar.LOSE;
import static JAVAPACKAGE.sdktest.LinkFar.WAIT;
import static JAVAPACKAGE.sdktest.LinkFar.heldBy;
import static JAVAPACKAGE.sdktest.LinkFar.say;
import static JAVAPACKAGE.sdktest.LinkFar.sum;
import static JAVAPACKAGE.sdktest.LinkTest.assertLittle;
import static JAVAPACKAGE.sdktest.LinkTest.refused;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertSame;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.lang.ref.WeakReference;
import java.lang.reflect.Field;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collection;
import java.util.Collections;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.TreeSet;
import java.util.concurrent.Callable;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.function.Consumer;
import java.util.stream.Stream;

import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.Assumptions;
import org.junit.jupiter.api.DynamicTest;
import org.junit.jupiter.api.TestFactory;

import JAVAPACKAGE.core.ProjectNameSDK;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.sdktest.FarSite.Let;
import JAVAPACKAGE.sdktest.FarSite.Source;
import JAVAPACKAGE.sdktest.LinkFar.Req;
import JAVAPACKAGE.sdktest.LinkSite.Moves;
import JAVAPACKAGE.sdktest.LinkSupport.LinkSlot;
import JAVAPACKAGE.utility.Json;

@SuppressWarnings({"unchecked"})
public class LinkSessionTest {

  private static final String UNLINKED = "this SDK declares no slot that such a session writes";
  private static final String PLAIN = "this SDK has the plugin of no session that a link opens";

  // The plugin of each dialect, and the sizes that it takes appends in: whole numbers of these.
  static final Map<String, String> PLUGIN = Map.of("graph", "session-graph", "google",
      "session-google", "ietf", "session-rufh", "tus", "session-tus");
  private static final Map<String, Integer> GRAIN = Map.of("graph", 327680, "google", 262144);

  private static final int WHOLE = 10 * LinkFar.SIZE;
  private static final int STEP = 327680;
  private static final Map<String, Object> STEPS = map("session", map("chunk", STEP));
  private static final Map<String, Object> ONCE =
      map("session", map("chunk", STEP, "attempts", 1));
  private static final String[] SENT = {"content-length", "content-range", "content-type",
      "tus-resumable", "upload-complete", "upload-draft-interop-version", "upload-offset"};

  private static final int[] TALLY = {0, 0};

  @FunctionalInterface
  private interface On {
    void run(LinkSite s, SessionFar at) throws Exception;
  }

  /** A case, and what this SDK must have for it. */
  private record Kase(String name, On run, String... needs) {}

  private static final List<Kase> CASES = List.of(
      new Kase("each thing that holds a file goes in appends of a stated length, and nothing of "
          + "the client with it", LinkSessionTest::sendEach),
      new Kase("a file of 64 MB goes in constant memory, and no more at once than its dialect "
          + "takes", LinkSessionTest::sendHuge),
      new Kase("a stream of no size goes by the one that the option, its token or the session "
          + "states", LinkSessionTest::sendUnsized, "stream"),
      new Kase("a source that breaks ends the upload by its own error, and another goes on from "
          + "there", LinkSessionTest::sendFailing, "stream"),
      new Kase("a stream is read once, so what an append loses of it another file has to bring",
          LinkSessionTest::sendSpent, "stream"),
      new Kase("an append whose answer is lost or late, or that is cut in two, goes on from what "
          + "the session has", LinkSessionTest::sendBroken),
      new Kase("a transport of the program that fails ends the upload by what it says",
          LinkSessionTest::sendThrown),
      new Kase("a session that does not answer in time is given up on, by the limit that it ran "
          + "into", LinkSessionTest::sendLate),
      new Kase("a call given up on ends, and leaves what it has to another client",
          LinkSessionTest::sendGivenUp),
      new Kase("the answers and the file are let go, whatever a transport of the program leaves",
          LinkSessionTest::sendLetGo),
      new Kase("what an upload leaves on its call does not grow with its appends",
          LinkSessionTest::leaves),
      new Kase("abort() ends the session, and takes its token from every slot that holds it",
          LinkSessionTest::aborted),
      new Kase("a client holds nothing of an upload that is done, or whose entity is gone",
          LinkSessionTest::forgotten),
      new Kase("an upload is one run of the pipeline, and its progress is the file's",
          LinkSessionTest::staged),
      new Kase("an upload that goes on needs no route, and takes no session of another endpoint",
          LinkSessionTest::unrouted),
      new Kase("a token of a slot is none of an entity's own session", LinkSessionTest::resumed),
      new Kase("a token with something else in the place of a member is refused as a token",
          LinkSessionTest::spoilt),
      new Kase("a request without a body states that length, once", LinkSessionTest::sendNothing,
          "session-google"),
      new Kase("uploads that one client sends at once do not mix", LinkSessionTest::sendAtOnce),
      new Kase("in test mode a file goes in a session of the mock, and one that is ended is gone",
          LinkSessionTest::mocked),
      new Kase("in test mode a session is one that the mock handed out, and takes each byte once",
          LinkSessionTest::mockedOnce),
      new Kase("a link of the caller's own opens a session, and its token names it",
          LinkSessionTest::own));

  private static List<String> dialects() {
    return has("indirect") ? PLUGIN.keySet().stream().filter((name) -> has(PLUGIN.get(name)))
        .sorted().toList() : List.of();
  }

  // The slots that a link writes, those without an operation of their own first.
  private static List<LinkSlot> slots() {
    return LinkSupport.linkSlots(dialects()).stream().filter((ref) -> "write".equals(ref.way()))
        .sorted(Comparator.comparingInt((ref) -> LinkSupport.directOps(ref).size())).toList();
  }

  private static String lacking() {
    return LinkTest.lackingPlugin() != null ? LinkTest.lackingPlugin()
        : slots().isEmpty() ? UNLINKED : dialects().isEmpty() ? PLAIN : null;
  }

  // The first slot takes every case in each dialect, a slot of each other kind the first
  // case, and each slot goes by the session that its own model states.
  private static List<BinaryTest.Case> cases() {
    List<BinaryTest.Case> out = new ArrayList<>();
    List<String> ran = new ArrayList<>();
    for (LinkSlot ref : slots()) {
      Object own = list(ref.point().get("links")).stream().filter((link) ->
          ref.slot().equals(member(link, "slot")) && "write".equals(member(link, "dir")))
          .map((link) -> member(link, "session")).filter((one) -> one != null).findFirst()
          .orElse("");
      if (LinkSupport.directOps(ref).isEmpty() && dialects().contains(own)) {
        out.add(kase(ref, (String) own, "its file goes in the session that the model states",
            null, LinkSessionTest::byTheModel));
      }
      for (String dialect : ran.contains(ref.kind()) ? List.<String>of() : dialects()) {
        for (Kase one : ran.isEmpty() ? CASES : CASES.subList(0, 1)) {
          if (Stream.of(one.needs()).allMatch((need) -> PLUGIN.containsValue(need)
              ? need.equals(PLUGIN.get(dialect)) : has(need))) {
            out.add(kase(ref, dialect, one.name(), map("session", dialect), one.run()));
          }
        }
      }
      ran.add(ref.kind());
    }
    return out;
  }

  private static BinaryTest.Case kase(LinkSlot ref, String dialect, String name,
      Map<String, Object> more, On run) {
    return new BinaryTest.Case(ref + " " + dialect + ": " + name,
        () -> LinkSite.on(ref, more, (s) -> run.run(s, new SessionFar(s, dialect))));
  }

  @TestFactory
  Stream<DynamicTest> aFileGoesInAnUploadSessionAtItsLink() {
    Assumptions.assumeTrue(lacking() == null, lacking());
    return BinaryHardening.counted(cases(), TALLY);
  }

  @TestFactory
  List<DynamicTest> aDialectThatThisSdkCannotUse() {
    Assumptions.assumeTrue(has("indirect"), LinkTest.WITHOUT);
    return PLUGIN.keySet().stream().filter((name) -> !dialects().contains(name)).map((name) ->
        DynamicTest.dynamicTest(name, () -> LinkSite.on(null, null, (s) -> {
          Moves by = s.own(s.client(), "session", name);
          SdkError err = refused(() -> by.put(data()), "binary_feature_inactive");
          assertTrue(err.getMessage().contains(PLUGIN.get(name)), err.getMessage());
          assertEquals(List.of(0, 0), s.counts());
        }))).toList();
  }

  @AfterAll
  public static void report() {
    LinkTest.told("linked sessions", TALLY, lacking());
    BinaryTest.removeTmpdirs();
  }

  private static byte[] data() {
    return LinkFar.file(WHOLE);
  }

  // The slot's handle on an entity of its own, which opens a session of the dialect.
  private static Moves opened(SessionFar at, ProjectNameSDK client) throws Exception {
    LinkSite s = at.site;
    Moves h = s.on(client);
    return new Moves(h.ent(), LinkSupport.handle(client, h.ent(), s.ref, List.of("write"),
        at.dialect, null));
  }

  private static void arrived(SessionFar at, String what) throws Exception {
    assertEquals(sum(data()), at.session(1).sum(), what);
  }

  // A token as text holds it.
  static Map<String, Object> dumped(Object token) {
    return (Map<String, Object>) Json.parseOrNull(text(token));
  }

  /** An upload that was given up on halfway, and its token. */
  private record Half(Moves h, Map<String, Object> token) {}

  private static Half halved(SessionFar at, ProjectNameSDK client) throws Exception {
    LinkSite s = at.site;
    Moves h = opened(at, client);
    at.plan().breaks(2, s.signalled(WAIT));
    refused(() -> h.put(data(), null, s.ctrl()), "request_aborted");
    at.plan();
    Map<String, Object> token = dumped(h.token());
    assertEquals(WHOLE, num(token.get("size")));
    assertTrue(0 < num(token.get("offset")) && num(token.get("offset")) < WHOLE, text(token));
    return new Half(h, token);
  }

  private static void byTheModel(LinkSite s, SessionFar at) throws Exception {
    s.on(s.client(STEPS)).put(data());
    arrived(at, "");
  }

  private static void sendEach(LinkSite s, SessionFar at) throws Exception {
    ProjectNameSDK client = s.client(STEPS);
    for (Source one : s.sources(client, data())) {
      Moves h = opened(at, client);
      at.afresh();
      if (!one.sized()) {
        refused(() -> h.put(one.make().call()), "binary_source_refused");
        // Two dialects have a session say how long its file is.
        boolean asks = List.of("ietf", "tus").contains(at.dialect);
        assertEquals(asks ? List.of(s.asks(), 1) : List.of(0, 0), s.counts(), one.name());
        continue;
      }
      assertSame(h.ent(), h.put(one.make().call()), one.name());
      arrived(at, one.name());
      List<Integer> sizes = s.took().stream().map((req) -> Integer.parseInt(
          req.headers.getOrDefault("content-length", "0"))).filter((size) -> 0 < size).toList();
      assertEquals("3 " + WHOLE, sizes.size() + " "
          + sizes.stream().mapToInt(Integer::intValue).sum(), one.name());
      s.took().forEach((req) -> bare(req, SENT));
      assertEquals(WHOLE, num(h.info().get("size")), one.name());
      assertNull(h.token(), one.name());
    }
  }

  private static void sendHuge(LinkSite s, SessionFar at) throws Exception {
    ProjectNameSDK client = s.client(map("session", map("chunk", 2L * HUGE)));
    List<Object> made = new ArrayList<>();
    if (has("fs")) {
      made.add(client.binary.path(s.huge()));
    }
    if (has("stream")) {
      made.add(client.binary.stream(LinkFar.pieces(HUGE), map("size", HUGE)));
    }
    for (Object source : made) {
      Moves h = opened(at, client);
      at.afresh();
      assertLittle(heldBy(() -> h.put(source)), at.dialect);
      assertEquals(sum(LinkFar.pieces(HUGE)), at.session(1).sum());
      assertEquals("graph".equals(at.dialect) ? List.of(62586880L, HUGE - 62586880L)
          : List.of((long) HUGE), at.session(1).took);
    }
  }

  private static void sendUnsized(LinkSite s, SessionFar at) throws Exception {
    ProjectNameSDK client = s.client(STEPS);
    Callable<Object> stream = () -> client.binary.stream(new ByteArrayInputStream(data()));
    opened(at, client).put(stream.call(), map("size", WHOLE));
    arrived(at, "by the option");
    at.afresh();
    Half half = halved(at, client);
    half.h().put(stream.call(), map("resume", half.token()));
    arrived(at, "by its token");
    if (List.of("ietf", "tus").contains(at.dialect)) {
      Moves h = opened(at, client);
      at.afresh();
      at.length = WHOLE;
      h.put(stream.call());
      arrived(at, "by the session");
      assertNotNull(h.info().get("status"));
      assertFalse(h.info().containsKey("answer"));
      // One that holds some bytes, and does not say of how many.
      at.length = null;
      at.afresh();
      halved(at, client);
      Moves other = opened(at, client);
      refused(() -> other.put(stream.call()), "binary_source_refused");
    }
  }

  private static void sendFailing(LinkSite s, SessionFar at) throws Exception {
    ProjectNameSDK client = s.client(ONCE);
    Let broken = new Let(Arrays.copyOf(data(), 400000), new IOException("take-x9Kd2Lm5"));
    Moves h = opened(at, client);
    SdkError err = refused(() -> h.put(client.binary.stream(broken, map("size", WHOLE))),
        "binary_source_refused");
    assertTrue(err.getMessage().contains("failed while it was sent"), err.getMessage());
    assertFalse(quoted(err).contains("take-x9Kd2Lm5"), quoted(err));
    Map<String, Object> token = dumped(h.token());
    int grain = GRAIN.getOrDefault(at.dialect, 1);
    assertEquals(STEP / grain * grain, num(token.get("offset")));
    FarSite.until(() -> num(token.get("offset")) <= at.session(1).at);
    at.plan();
    opened(at, s.client(STEPS)).put(data(), map("resume", token));
    arrived(at, "");
  }

  private static void sendSpent(LinkSite s, SessionFar at) throws Exception {
    ProjectNameSDK client = s.client(STEPS);
    Moves h = opened(at, client);
    at.keeps(1, 1000).breaks(1, LOSE);
    refused(() -> h.put(client.binary.stream(new ByteArrayInputStream(data()),
        map("size", WHOLE))), "binary_source_spent");
    Map<String, Object> token = dumped(h.token());
    at.plan();
    opened(at, s.client(STEPS)).put(data(), map("resume", token));
    arrived(at, "");
  }

  private static void sendBroken(LinkSite s, SessionFar at) throws Exception {
    ProjectNameSDK client = s.client(merged(STEPS, map("connect", 500, "idle", 500)));
    for (Source one : s.sources(client, data())) {
      for (String how : one.again() ? List.of("lost", "late", "cut") : List.<String>of()) {
        Moves h = opened(at, client);
        at.afresh();
        if ("cut".equals(how)) {
          at.keeps(1, 100000);
        }
        else {
          at.breaks(1, "lost".equals(how) ? LOSE : WAIT);
        }
        h.put(one.make().call());
        arrived(at, one.name() + " " + how);
        assertNull(h.token(), one.name() + " " + how);
      }
    }
    if ("tus".equals(at.dialect)) {
      // An answer to the last of them that does not say how far it got says nothing.
      Moves h = opened(at, client);
      at.afresh().breaks((WHOLE + STEP - 1) / STEP, say(204));
      refused(() -> h.put(data()), "binary_session_conflict");
    }
  }

  private static void sendThrown(LinkSite s, SessionFar at) throws Exception {
    ProjectNameSDK client = wrapped(s.client(ONCE), (fetch, ctx, url, def) -> {
      if (Boolean.TRUE.equals(member(def.get("transfer"), "append"))) {
        throw new IllegalStateException("take-lost");
      }
      return fetch.fetch(ctx, url, def);
    });
    Moves h = opened(at, client);
    SdkError err = BinaryTest.refused(() -> h.put(data()));
    assertTrue(err.getMessage().contains("take-lost"), err.getMessage());
    assertNotNull(h.token());
  }

  private static void sendLate(LinkSite s, SessionFar at) throws Exception {
    for (String limit : List.of("connect", "idle")) {
      Moves h = opened(at, s.client(merged(ONCE, map(limit, 500))));
      at.afresh();
      if ("connect".equals(limit)) {
        s.far(1, WAIT);
      }
      else {
        at.breaks(1, WAIT);
      }
      SdkError err = refused(() -> h.put(data()), "timeout");
      assertEquals(limit, member(err.timeout, "kind"));
      Map<String, Object> token = h.token();
      assertEquals("connect".equals(limit) ? "null" : "0",
          String.valueOf(token == null ? null : token.get("offset")), limit);
      assertTrue(s.far.letGo(1), limit);
    }
  }

  private static void sendGivenUp(LinkSite s, SessionFar at) throws Exception {
    Map<String, Object> token = halved(at, s.client(STEPS)).token();
    assertEquals(s.url, token.get("url"));
    Moves other = opened(at, s.client(STEPS));
    at.plan();
    other.put(data(), map("resume", token));
    arrived(at, "");
    assertEquals(0, s.asked().size());
    assertNull(other.token());

    // As it waits for a session that is busy, and before it begins.
    ProjectNameSDK client = s.client(STEPS);
    Moves h = opened(at, client);
    at.afresh().breaks(2, s.signalled(say(503, "retry-after", "20")));
    long began = System.nanoTime();
    refused(() -> h.put(data(), null, s.ctrl()), "request_aborted");
    assertTrue(System.nanoTime() - began < 10_000_000_000L);
    assertNotNull(h.token());
    at.plan();
    s.giveUp();
    refused(() -> h.put(data(), null, s.ctrl()), "request_aborted");
    assertEquals(List.of(0, 0), s.counts());
    if (has("stream")) {
      // A source that fails because it is given up on is no failure of its own.
      at.afresh();
      Callable<Object> gives = () -> {
        s.giveUp();
        throw new IOException("take");
      };
      refused(() -> h.put(client.binary.stream(new Let(Arrays.copyOf(data(), 1000), gives),
          map("size", WHOLE)), null, s.ctrl()), "request_aborted");
    }
  }

  private static void sendLetGo(LinkSite s, SessionFar at) throws Exception {
    ProjectNameSDK client = s.client(ONCE);
    List<Let> bodies = s.bodies(client);
    List<Object> tokens = Collections.synchronizedList(new ArrayList<>());
    for (Source one : s.sources(client, data())) {
      if (one.sized()) {
        Moves h = opened(at, client);
        at.afresh();
        h.put(one.make().call(), null, map("progress",
            (Consumer<Map<String, Object>>) (shown) -> {
              try {
                tokens.add(h.token());
              }
              catch (Exception err) {
                throw new IllegalStateException(err);
              }
            }));
      }
    }
    client.binary.abort(tokens.stream().filter((one) -> one != null).findFirst().orElseThrow());
    assertFalse(bodies.isEmpty());
    assertTrue(bodies.stream().allMatch((body) -> body.closed));
    for (boolean leaves : has("stream") ? List.of(false, true) : List.<Boolean>of()) {
      ProjectNameSDK own = s.client(ONCE);
      Moves h = opened(at, own);
      at.afresh();
      wrapped(own, (fetch, ctx, url, def) -> {
        if (leaves && Boolean.TRUE.equals(member(def.get("transfer"), "append"))) {
          ((InputStream) def.get("body")).readNBytes(1000);
          return map("status", 400, "statusText", "Bad Request", "headers", map(), "body", "");
        }
        return fetch.fetch(ctx, url, def);
      });
      Let stream = new Let(data());
      BinaryTest.Run put = () -> h.put(own.binary.stream(stream, map("size", WHOLE)));
      if (leaves) {
        refused(put, "binary_source_spent");
      }
      else {
        put.run();
      }
      assertTrue(stream.closed);
    }
  }

  // How many members each list and map has that is reached from a value.
  static Map<String, Integer> sizes(Object node, String at) {
    Map<String, Integer> out = new LinkedHashMap<>();
    if (node instanceof Map) {
      out.put(at, ((Map<?, ?>) node).size());
      ((Map<?, ?>) node).forEach((name, one) -> out.putAll(sizes(one, at + "." + name)));
    }
    else if (node instanceof Collection) {
      out.put(at, ((Collection<?>) node).size());
    }
    return out;
  }

  private static void leaves(LinkSite s, SessionFar at) throws Exception {
    Map<String, Object> on = new LinkedHashMap<>();
    for (String name : List.of("audit", "cache", "clienttrack", "cost", "debug", "idempotency",
        "metrics", "ratelimit", "retry", "telemetry", "timeout")) {
      if (featured(name)) {
        on.put(name, map("active", true));
      }
    }
    List<Map<String, Integer>> left = new ArrayList<>();
    for (int steps : List.of(2, 8)) {
      ProjectNameSDK client = s.client(STEPS, on, Map.of());
      Moves h = opened(at, hooked(client, (stage, ctx) -> {
        if ("PreDone".equals(stage)) {
          left.add(sizes(ctx.out, "out"));
        }
      }));
      at.afresh();
      left.clear();
      h.put(new byte[steps * STEP]);
      on.put("steps" + steps, left.get(0));
    }
    assertEquals(on.get("steps2"), on.get("steps8"));
  }

  private static void aborted(LinkSite s, SessionFar at) throws Exception {
    ProjectNameSDK client = s.client(STEPS);
    s.states = map("expires", 3600);
    Half half = halved(at, client);
    assertNotNull(half.token().get("expires"));
    Moves other = opened(at, client);
    at.plan().breaks(1, s.signalled(WAIT));
    refused(() -> other.put(data(), map("resume", half.token()), s.ctrl()), "request_aborted");
    Map<String, Object> later = dumped(other.token());
    assertEquals(merged(half.token(), map("offset", later.get("offset"), "sha256",
        later.get("sha256"))), later);
    assertNotNull(half.h().token());
    at.plan();
    client.binary.abort(half.token());
    assertEquals(List.of("DELETE"), s.took().stream().map((req) -> req.method).toList());
    assertTrue(at.session(1).gone);
    bare(s.took().get(0), SENT);
    assertNull(other.token());
    assertNull(half.h().token());
    for (Map<String, Object> none : List.of(map("entity", "link", "slot", "none"),
        map("entity", "none", "slot", ""), map("entity", "link", "slot", "", "dialect", "take"))) {
      refused(() -> client.binary.abort(merged(half.token(), none)), "binary_resume_invalid");
    }

    // One of no slot is ended as direct() asks, where the client allows that.
    ProjectNameSDK held = s.client(Map.of(), Map.of(), map("allow", map("op", List.of("load"))));
    Throwable raw = (Throwable) held.direct(map("path", "/thing")).get("err");
    SdkError err = BinaryTest.refused(() ->
        held.binary.abort(merged(half.token(), map("entity", "link", "slot", ""))));
    assertEquals(raw.getMessage(), err.getMessage());
  }

  private static Map<?, ?> open(ProjectNameSDK client) throws Exception {
    Field open = client.binaryFeature().getClass().getDeclaredField("open");
    open.setAccessible(true);
    return (Map<?, ?>) open.get(client.binaryFeature());
  }

  // In a method of its own, whose frame holds the entity no longer than it runs.
  private static WeakReference<Object> left(SessionFar at, ProjectNameSDK client, int n,
      boolean done) throws Exception {
    at.site.before = n;
    at.afresh();
    Moves h = done ? opened(at, client) : halved(at, client).h();
    if (done) {
      h.put(data());
    }
    return new WeakReference<>(h.ent());
  }

  private static void forgotten(LinkSite s, SessionFar at) throws Exception {
    ProjectNameSDK client = s.client(STEPS);
    List<Moves> kept = new ArrayList<>();
    for (int i = 0; i < 2; i++) {
      s.before = i;
      at.afresh();
      kept.add(halved(at, client).h());
    }
    WeakReference<Object> done = left(at, client, 2, true);
    assertEquals(2, open(client).size());
    WeakReference<Object> half = left(at, client, 3, false);
    FarSite.until(() -> {
      System.gc();
      return done.get() == null && half.get() == null;
    });
    assertNull(done.get());
    assertNull(half.get());
    // One that is gone goes from the list as others come: its entity first, then its state.
    for (int i = 4; i < 6; i++) {
      s.before = i;
      at.afresh();
      kept.add(halved(at, client).h());
      System.gc();
    }
    assertEquals(4, open(client).size());
    for (Moves one : kept) {
      assertNotNull(one.token());
    }
  }

  private static void staged(LinkSite s, SessionFar at) throws Exception {
    List<String> stages = new ArrayList<>();
    List<Long> counts = Collections.synchronizedList(new ArrayList<>());
    ProjectNameSDK client = hooked(s.client(STEPS), (stage, ctx) -> stages.add(stage));
    Moves h = opened(at, client);
    stages.clear();
    h.put(data(), null, map("progress",
        (Consumer<Map<String, Object>>) (shown) -> counts.add(num(shown.get("count")))));
    assertEquals(List.of("PrePoint", "PreSpec", "PreRequest", "PreResponse", "PreResult",
        "PreDone"), stages);
    assertEquals(counts.stream().sorted().toList(), counts);
    assertEquals(WHOLE, counts.get(counts.size() - 1));
    // Its token can outlive the call, so the session's URL is a secret of the client's.
    Object masked = client.getUtility().clean.apply(client.getRootCtx(), s.url);
    assertFalse(String.valueOf(masked).contains(CorpusWire.STEM), String.valueOf(masked));
  }

  // Runs where the operation that hands the link out has these endpoints.
  private static void pointed(LinkSite s, List<Object> points, BinaryTest.Run run)
      throws Exception {
    Map<String, Object> op = (Map<String, Object>) member(member(BinaryTest.mapOf(
        BinaryTest.config(), "entity").get(s.ref.entity()), "op"), s.ref.op());
    Object held = op.put("points", points);
    try {
      run.run();
    }
    finally {
      op.put("points", held);
    }
  }

  private static void unrouted(LinkSite s, SessionFar at) throws Exception {
    Map<String, Object> point = s.ref.point();
    Map<String, Object> token = halved(at, s.client(STEPS)).token();
    Map<String, Object> select = BinaryTest.mapOf(point, "select");
    java.util.function.Function<String, Object> asking = (name) -> {
      List<Object> exist = new ArrayList<>(list(select.get("exist")));
      exist.add(name);
      return merged(point, map("select", merged(select, map("exist", exist))));
    };
    Moves h = opened(at, s.client(STEPS));
    at.plan();
    pointed(s, List.of(asking.apply("quality"), asking.apply("bitrate")), () -> {
      if (0 < s.asks()) {
        refused(() -> h.put(data()), "point_no_match");
      }
      h.put(data(), map("resume", token));
    });
    assertEquals(0, s.asked().size());
    arrived(at, "");
    Req asked = s.took().get(0);

    List<String> others = dialects().stream().filter((one) -> !one.equals(at.dialect)).toList();
    if (others.isEmpty()) {
      return;
    }
    // An endpoint that states two kinds of session goes on by that of the token.
    Object another = merged(s.fact(), map("session", others.get(0)));
    at.afresh();
    Map<String, Object> half = halved(at, s.client(STEPS)).token();
    pointed(s, List.of(merged(point, map("links", List.of(another, s.fact())))), () ->
        h.put(data(), map("resume", half)));
    arrived(at, "");
    Req again = s.took().get(0);
    assertEquals(asked.method + " " + asked.names, again.method + " " + again.names);
    if (!"action".equals(s.ref.kind())) {
      return;
    }
    // The session of another endpoint of the operation, which no field of the match names.
    Map<String, Object> other = merged(point, map("links", List.of(another), "select",
        merged(select, map("$action", "other"))));
    at.plan();
    pointed(s, List.of(point, other), () -> refused(() -> h.put(data(),
        map("resume", merged(token, map("dialect", others.get(0))))), "binary_resume_invalid"));
    assertEquals(List.of(0, 0), s.counts());
  }

  private static void resumed(LinkSite s, SessionFar at) throws Exception {
    Map<String, Object> token = halved(at, s.client(STEPS)).token();
    ProjectNameSDK client = s.client();
    at.plan();
    for (String entity : BinaryTest.accessors().keySet()) {
      Object ent = BinaryTest.accessors().get(entity).invoke(client, new Object[] {null});
      if (Stream.of(ent.getClass().getMethods()).anyMatch((one) -> "resume".equals(one.getName()))) {
        refused(() -> BinaryTest.call(ent, "resume", new Class<?>[] {Object.class},
            merged(token, map("entity", entity))), "binary_resume_invalid");
      }
    }
    assertEquals(List.of(0, 0), s.counts());
  }

  private static void spoilt(LinkSite s, SessionFar at) throws Exception {
    Half half = halved(at, s.client(STEPS));
    Map<String, Object> token = half.token();
    List<String> names = new ArrayList<>(List.of("binary$", "entity", "slot", "dialect", "match",
        "url", "size", "offset", "sha256"));
    assertEquals(new TreeSet<>(names), new TreeSet<>(half.h().token().keySet()));
    ProjectNameSDK client = s.client(ONCE);
    Moves h = opened(at, client);
    // One of a session that was handed out with bytes in it has no digest of them.
    refused(() -> h.put(data()), "binary_session_conflict");
    names.remove("sha256");
    assertEquals(new TreeSet<>(names), new TreeSet<>(h.token().keySet()));
    FarSite.spoils(token, (given) -> h.put(data(), map("resume", given)));
    FarSite.spoils(token, client.binary::abort);
  }

  private static void sendNothing(LinkSite s, SessionFar at) throws Exception {
    ProjectNameSDK client = s.client(ONCE);
    Moves h = opened(at, client);
    at.afresh().breaks(1, say(500));
    assertEquals(500, BinaryTest.refused(() -> h.put(data())).status);
    client.binary.abort(h.token());
    assertEquals(List.of("PUT 0", "PUT 262144", "DELETE 0"), s.took().stream().map((req) ->
        req.method + " " + req.headers.get("content-length")).toList());
    s.took().forEach((req) -> bare(req, SENT));
  }

  private static void sendAtOnce(LinkSite s, SessionFar at) throws Exception {
    if (0 == s.asks()) {
      return;
    }
    ProjectNameSDK client = s.client(STEPS);
    List<Callable<Object>> calls = new ArrayList<>();
    for (int i = 0; i < 4; i++) {
      Moves h = opened(at, client);
      calls.add(() -> h.put(data()));
    }
    FarSite.atOnce(calls);
    for (int i = 1; i <= calls.size(); i++) {
      assertEquals(sum(data()), at.session(i).sum(), "the session of link " + i);
    }
  }

  private static void inSlot(LinkSite s, ProjectNameSDK client) throws Exception {
    String sum = sum(data());
    assertEquals(WHOLE, num(s.slot(client).get("size")));
    assertEquals('"' + sum.substring(sum.indexOf(' ') + 1).substring(0, 32) + '"',
        s.slot(client).get("etag"));
  }

  private static void mocked(LinkSite s, SessionFar at) throws Exception {
    ProjectNameSDK client = s.offline(Map.of());
    opened(at, client).put(data(), map("chunk", STEP));
    inSlot(s, client);

    AtomicInteger appends = new AtomicInteger();
    wrapped(client, (fetch, ctx, url, def) -> {
      if (Boolean.TRUE.equals(member(def.get("transfer"), "append"))
          && 2 == appends.incrementAndGet()) {
        s.giveUp();
      }
      return fetch.fetch(ctx, url, def);
    });
    Moves h = opened(at, client);
    refused(() -> h.put(data(), map("chunk", STEP), s.ctrl()), "request_aborted");
    Map<String, Object> token = dumped(h.token());
    client.binary.abort(token);
    assertEquals(404, refused(() -> h.put(data(), map("resume", token)),
        "binary_session_expired").status);
  }

  private static void mockedOnce(LinkSite s, SessionFar at) throws Exception {
    ProjectNameSDK client = s.offline(Map.of());
    Moves h = opened(at, client);
    java.util.function.BiFunction<Object, String, BinaryTest.Run> put = (url, dialect) ->
        () -> client.binary.link(url, map("session", dialect)).put(data(), map("chunk", STEP));
    String url = String.valueOf(h.link("write").get("url"));
    assertEquals(1 == s.asks(), !url.equals(h.link("write").get("url")));
    for (String other : List.of("https://files.example.test/take", url.split("\\?")[0],
        url.replace("/p1/", "/p2/"), url.replace("expires=", "expires=9"),
        url.replace("upload=", "upload=9"))) {
      assertEquals(404, refused(put.apply(other, at.dialect), "binary_session_expired").status,
          other);
    }
    for (String other : dialects()) {
      if (!other.equals(at.dialect)) {
        refused(put.apply(url, other), "binary_session_expired");
      }
    }
    put.apply(url, at.dialect).run();
    inSlot(s, client);
    refused(put.apply(url, at.dialect), "graph".equals(at.dialect) ? "binary_session_expired"
        : "binary_session_conflict");
    assertEquals(List.of(0, 0), s.counts());
  }

  private static void own(LinkSite s, SessionFar at) throws Exception {
    Moves by = s.own(s.client(STEPS), "session", at.dialect);
    at.breaks(2, s.signalled(WAIT));
    SdkError err = refused(() -> by.put(data(), null, s.ctrl()), "request_aborted");
    Map<String, Object> token = dumped(by.token());
    assertEquals(s.url, token.get("url"));
    assertFalse(quoted(err).contains(CorpusWire.STEM), quoted(err));
    at.plan();
    Moves other = s.own(s.client(STEPS), "session", at.dialect);
    assertSame(other.handle(), other.put(data(), map("resume", token)));
    arrived(at, "");
    assertEquals(0, s.asked().size());
    assertEquals(WHOLE, num(other.info().get("size")));
    refused(other::bytes, "binary_link_refused");
  }
}

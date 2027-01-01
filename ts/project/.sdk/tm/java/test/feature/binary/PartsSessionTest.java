package JAVAPACKAGE.sdktest;

// A file that an entity sends in numbered parts, beyond its shared cases: what data cannot
// say. Streams and files on a disk, real sockets, a call that is given up on, threads,
// memory, and what a program runs by hand in test mode.

import static JAVAPACKAGE.sdktest.BinaryTest.has;
import static JAVAPACKAGE.sdktest.BinaryTest.mapOf;
import static JAVAPACKAGE.sdktest.BinaryTest.num;
import static JAVAPACKAGE.sdktest.CorpusCase.list;
import static JAVAPACKAGE.sdktest.CorpusCase.map;
import static JAVAPACKAGE.sdktest.CorpusCase.member;
import static JAVAPACKAGE.sdktest.CorpusCase.merged;
import static JAVAPACKAGE.sdktest.CorpusSupport.featured;
import static JAVAPACKAGE.sdktest.FarSite.bare;
import static JAVAPACKAGE.sdktest.FarSite.hooked;
import static JAVAPACKAGE.sdktest.FarSite.mock;
import static JAVAPACKAGE.sdktest.FarSite.wrapped;
import static JAVAPACKAGE.sdktest.LinkFar.after;
import static JAVAPACKAGE.sdktest.LinkFar.heldBy;
import static JAVAPACKAGE.sdktest.LinkFar.say;
import static JAVAPACKAGE.sdktest.LinkFar.sum;
import static JAVAPACKAGE.sdktest.LinkSessionTest.dumped;
import static JAVAPACKAGE.sdktest.LinkTest.refused;
import static JAVAPACKAGE.sdktest.PartsFar.LATE;
import static JAVAPACKAGE.sdktest.PartsFar.LOST;
import static JAVAPACKAGE.sdktest.PartsFar.SHORT;
import static JAVAPACKAGE.sdktest.PartsFar.ending;
import static JAVAPACKAGE.sdktest.PartsFar.tape;
import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertSame;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.lang.reflect.Field;
import java.lang.reflect.Modifier;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Base64;
import java.util.Collection;
import java.util.Collections;
import java.util.IdentityHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.TreeMap;
import java.util.concurrent.Callable;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.function.Consumer;
import java.util.function.UnaryOperator;
import java.util.stream.Stream;

import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.Assumptions;
import org.junit.jupiter.api.DynamicTest;
import org.junit.jupiter.api.TestFactory;

import JAVAPACKAGE.core.BinarySourceBase;
import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.ProjectNameSDK;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.feature.BinaryFeature;
import JAVAPACKAGE.sdktest.FarSite.Let;
import JAVAPACKAGE.sdktest.FarSite.Source;
import JAVAPACKAGE.sdktest.LinkFar.Answer;
import JAVAPACKAGE.sdktest.LinkFar.Req;
import JAVAPACKAGE.sdktest.PartsSite.Up;

@SuppressWarnings({"unchecked"})
public class PartsSessionTest {

  private static final String NONE = "this SDK declares no upload in parts";

  static final int SIZE = 2600;
  private static final int PART = 1000;
  private static final Map<String, Object> ONCE = map("session", map("attempts", 1));
  // The size of the parts alone is the case's, so the one that the record states is its own.
  private static final Map<String, Object> SIZE_IN =
      map("size", map("part", PART, "total", "bytes"));

  private static final int[] TALLY = {0, 0};

  /** A case, what it states of its upload beside the file, and what an upload needs for it. */
  private record Kase(String name, PartsSite.On run, Map<String, Object> states, String... needs) {
    Kase(String name, PartsSite.On run, String... needs) {
      this(name, run, Map.of(), needs);
    }
  }

  private static final List<Kase> CASES = List.of(
      new Kase("each thing that holds a file goes as it is, in requests that state their length",
          PartsSessionTest::sendEach),
      new Kase("a stream of no size goes by the one that the upload's record states",
          PartsSessionTest::sendUnsized, SIZE_IN, "stream"),
      new Kase("a file of 64 MB goes in the memory of its parts, and in less where that holds none",
          PartsSessionTest::sendHuge, map("file", map("size", LinkFar.HUGE, "part", 4 << 20)),
          "formless"),
      new Kase("a part that memory holds is read once, and a larger one each time it goes",
          PartsSessionTest::readOnce),
      new Kase("a stream goes where its whole alone is over limit.buffer, and where its one part "
          + "is not", PartsSessionTest::sendWithin, "stream"),
      new Kase("each part in a form has the name of the file and its type",
          PartsSessionTest::sendNamed, "form"),
      new Kase("a part goes again, alone, where its answer is lost, late or cut, as does a "
          + "completion", PartsSessionTest::sendBroken),
      new Kase("a stream is read once, and a part of it that failed goes again",
          PartsSessionTest::sendStream, "stream"),
      new Kase("of a stream, the last part alone goes again once the API has lost it",
          PartsSessionTest::sendLast, "stream", "held"),
      new Kase("a stream whose parts are all there is asked for its size alone, also where the "
          + "completion failed", PartsSessionTest::sendUnread, "stream", "complete"),
      new Kase("a part that the API's list gives without what is null is not missing",
          PartsSessionTest::listNulls, "held", "list"),
      new Kase("a stream is let go at each end of its upload, and where that is complete before",
          PartsSessionTest::sendLetGo, "stream"),
      new Kase("a source that breaks ends the upload by its own error, and another goes on from "
          + "there", PartsSessionTest::sendFailing, "stream"),
      new Kase("progress names the part under way and counts whole parts, and a token fits it",
          PartsSessionTest::progress),
      new Kase("a token names its upload, also where no operation takes the key",
          PartsSessionTest::named),
      new Kase("a token with something else in the place of a member is refused as a token",
          PartsSessionTest::spoilt),
      new Kase("a call that fails leaves the upload as it was", PartsSessionTest::failed),
      new Kase("an upload that another entity loads goes on with what the path of that load has",
          PartsSessionTest::loaded, "loads"),
      new Kase("a size that the upload's record alone states is loaded once, before a part goes",
          PartsSessionTest::loadSize, SIZE_IN, "stream", "loads"),
      new Kase("a link is asked for with each part, whatever the upload's own record holds",
          PartsSessionTest::askEach, "link", "reads", "loads"),
      new Kase("a call given up on ends with the request under way, and leaves a token to go on by",
          PartsSessionTest::sendGivenUp),
      new Kase("the retry feature sends a part again by itself, which the upload does not count",
          PartsSessionTest::retried, "retry"),
      new Kase("explain has what ended an upload", PartsSessionTest::explained),
      new Kase("what an upload leaves on its client and its calls does not grow with its parts",
          PartsSessionTest::leaves, map("file", map("size", SIZE, "part", 100))),
      new Kase("a plugin that an upload needs is named before any request, and no other is needed",
          PartsSessionTest::needs),
      new Kase("a hash that the completion alone states needs its plugin before anything is loaded",
          PartsSessionTest::needsFirst, map("size", map("part", "limits.part"), "session",
              map("complete", map("fields", map("x-sum", "{sha256}")))),
          "digest", "complete", "loads"),
      new Kase("uploads of one client, each begun in the midst of another or all at once, do not "
          + "mix", PartsSessionTest::nested),
      new Kase("in test mode a stream goes in parts to the slot that its upload is for, beside "
          + "another", PartsSessionTest::mocked, "stream"),
      new Kase("in test mode a call of the same operations by hand is answered as any, and changes "
          + "no upload", PartsSessionTest::mockedByHand),
      new Kase("in test mode an upload that is given up as the bytes of a part come is no file",
          PartsSessionTest::mockedGivenUp, "abort"),
      new Kase("in test mode a part that the mock has lost goes again, and no other",
          PartsSessionTest::mockedLost, "held"),
      new Kase("in test mode an upload is its entity's, and another's with its key changes nothing "
          + "of it", PartsSessionTest::mockedApart));

  private static boolean fits(Map<String, Object> kind, String need) {
    return switch (need) {
      case "form", "link" -> need.equals(kind.get("bytes"));
      case "formless" -> !"form".equals(kind.get("bytes"));
      default -> Boolean.TRUE.equals(kind.get(need)) || has(need) || featured(need);
    };
  }

  // Every case on each upload, or the one of a plugin that the upload lacks here.
  private static List<BinaryTest.Case> cases() {
    List<BinaryTest.Case> out = new ArrayList<>();
    for (String entity : PartsSite.uploads()) {
      Map<String, Object> kind = PartsUploads.kindOf(entity);
      List<Kase> fitting = CASES.stream().filter((kase) ->
          Stream.of(kase.needs()).allMatch((need) -> fits(kind, need))).toList();
      for (Kase kase : PartsSite.lacks(entity).isEmpty() ? fitting : List.of(new Kase("an upload "
          + "is refused for the plugin that this SDK lacks", PartsSessionTest::lacking))) {
        out.add(new BinaryTest.Case(entity + ": " + kase.name(), () -> PartsSite.on(entity,
            merged(map("file", map("size", SIZE, "part", PART)), kase.states()), kase.run())));
      }
    }
    return out;
  }

  @TestFactory
  Stream<DynamicTest> aFileGoesInParts() {
    Assumptions.assumeFalse(PartsSite.uploads().isEmpty(), NONE);
    return BinaryHardening.counted(cases(), TALLY);
  }

  @AfterAll
  public static void report() {
    LinkTest.told("uploads in parts", TALLY, PartsSite.uploads().isEmpty() ? NONE : null);
    BinaryTest.removeTmpdirs();
  }

  private static String digest(byte[] data) {
    MessageDigest hash = LinkFar.sha256();
    return Base64.getEncoder().encodeToString(hash.digest(data));
  }

  private static byte[] backwards() {
    byte[] out = tape();
    for (int i = 0; i < out.length; i++) {
      out[i] = tape()[out.length - 1 - i];
    }
    return out;
  }

  private static Object stream(ProjectNameSDK client, byte[] file) {
    return client.binary.stream(new ByteArrayInputStream(file), map("size", file.length));
  }

  // Sends a file whose requests are to be these, after which the API has it whole.
  private static Object assertSends(PartsSite s, Up up, Object source, List<String> want)
      throws Exception {
    return assertSends(s, up, source, want, null);
  }

  private static Object assertSends(PartsSite s, Up up, Object source, List<String> want,
      Map<String, Object> ctrl) throws Exception {
    Object answer = up.send(source, ctrl);
    assertEquals(want, s.roles());
    assertArrayEquals(tape(s.size), s.parts.last().file());
    return answer;
  }

  // Holds a refusal to its code, to what it names, and to the requests before it.
  private static SdkError assertRefuses(PartsSite s, BinaryTest.Run call, String code,
      String naming, List<String> want) throws Exception {
    SdkError err = refused(call, code);
    assertTrue(err.getMessage().contains(naming), err.getMessage());
    assertEquals(want, s.roles());
    return err;
  }

  private static SdkError assertStatus(int status, BinaryTest.Run call) throws Exception {
    SdkError err = BinaryTest.refused(call);
    assertEquals(status, err.status, err.getMessage());
    return err;
  }

  // Holds a token to how far its upload came.
  private static void assertToken(Map<String, Object> token, int offset) {
    assertEquals(offset, num(token.get("offset")));
    assertEquals(digest(tape(offset)), token.get("sha256"));
  }

  // Holds the file in the slot that an upload is for, of the record beside where it names one.
  private static void assertInSlot(PartsSite s, ProjectNameSDK client, Up up, String beside,
      byte[] file) {
    Map<String, Object> slot = mapOf(s.facts(), "slot");
    String of = (String) slot.getOrDefault("entity", s.entity);
    String id = of.equals(s.entity)
        ? String.valueOf(up.data().get(PartsUploads.keyOf(of).field())) : beside;
    Object held = member(mapOf(mapOf(mock(client).slots(), of), id), (String) slot.get("action"));
    assertEquals(file.length, num(member(held, "size")));
    assertEquals("\"" + sum(file).split(" ")[1].substring(0, 32) + "\"", member(held, "etag"));
  }

  // Runs what a case does as the nth request with a part's bytes comes, whose answer it can
  // give, and counts those requests.
  private static AtomicInteger meeting(ProjectNameSDK client, int nth, Callable<Object> does) {
    AtomicInteger met = new AtomicInteger();
    wrapped(client, (fetch, ctx, url, def) -> {
      Object own = def.get("body") != null
          && "write".equals(member(def.get("transfer"), "direction"))
          && nth == met.incrementAndGet() ? does.call() : null;
      return own != null ? own : fetch.fetch(ctx, url, def);
    });
    return met;
  }

  private static Map<String, Object> plugins(ProjectNameSDK client) throws Exception {
    Field plugins = BinaryFeature.class.getDeclaredField("plugins");
    plugins.setAccessible(true);
    return (Map<String, Object>) plugins.get(client.binaryFeature());
  }

  // How many members the maps, the lists and the objects of the SDK have that are reached
  // from a value, by the way to each. A map's keys can be its own, as those of a call are.
  private static Map<String, Integer> sizes(Object value) throws Exception {
    Map<String, Integer> out = new TreeMap<>();
    sizes(value, "", Collections.newSetFromMap(new IdentityHashMap<>()), out);
    return out;
  }

  private static void sizes(Object value, String at, Set<Object> seen, Map<String, Integer> out)
      throws Exception {
    Class<?> type = value == null ? Object.class : value.getClass();
    boolean own = type.getName().startsWith("JAVAPACKAGE.") && !type.isSynthetic()
        && !type.isEnum();
    Collection<?> members = value instanceof Map ? List.copyOf(((Map<?, ?>) value).entrySet())
        : value instanceof Collection ? new ArrayList<>((Collection<?>) value) : List.of();
    if ((members.isEmpty() && !own) || !seen.add(value)) {
      return;
    }
    out.merge(at, members.size(), Integer::sum);
    for (Object one : members) {
      sizes(one instanceof Map.Entry ? ((Map.Entry<?, ?>) one).getValue() : one, at + ".*", seen,
          out);
    }
    for (Class<?> up = type; own && up != Object.class && up != null; up = up.getSuperclass()) {
      for (Field field : up.getName().startsWith("JAVAPACKAGE.") ? up.getDeclaredFields()
          : new Field[0]) {
        if (!Modifier.isStatic(field.getModifiers())) {
          field.setAccessible(true);
          sizes(field.get(value), at + "." + field.getName(), seen, out);
        }
      }
    }
  }

  private static void lacking(PartsSite s) throws Exception {
    Up up = s.opened(s.client());
    assertRefuses(s, () -> up.send(tape()), "binary_feature_inactive",
        PartsSite.lacks(s.entity).get(0), List.of());
  }

  private static void sendEach(PartsSite s) throws Exception {
    ProjectNameSDK client = s.client();
    boolean form = "form".equals(s.kind().get("bytes"));
    for (Source one : s.sources(client, tape())) {
      Up up = s.opened(client);
      if (!one.sized()) {
        assertRefuses(s, () -> up.send(one.make().call()), "binary_source_refused", "size",
            List.of());
        continue;
      }
      assertSends(s, up, one.make().call(), s.flow(3));
      List<Long> sizes = List.of((long) PART, (long) PART, 600L);
      assertEquals(sizes, s.parts.last().sizes(), one.name());
      List<Long> lengths = s.parts.requests().subList(0, 3).stream().map((req) ->
          Long.valueOf(req.headers.getOrDefault("content-length", "-1"))).toList();
      assertTrue(form ? !lengths.contains(-1L) : sizes.equals(lengths), one.name() + lengths);
      for (Req req : s.took()) {
        bare(req, "content-length", "content-type");
      }
    }
  }

  private static void sendUnsized(PartsSite s) throws Exception {
    ProjectNameSDK client = s.client();
    Up up = s.opened(client);
    // An API can write a whole number with a point.
    up.ent().data(merged(up.data(), map("bytes", (double) SIZE)));
    assertSends(s, up, client.binary.stream(new ByteArrayInputStream(tape())), s.flow(3));
  }

  private static void sendHuge(PartsSite s) throws Exception {
    String whole = sum(LinkFar.pieces(LinkFar.HUGE));
    Path path = s.huge();
    for (int buffer : List.of(16 << 20, 1 << 20)) {
      for (String from : List.of("fs", "stream")) {
        // What a stream sends has to fit the memory for it, since it cannot be read again.
        if (!has(from) || ("stream".equals(from) && buffer < s.part)) {
          continue;
        }
        ProjectNameSDK client = s.client(Map.of(), Map.of(), map("limit", map("buffer", buffer)));
        Up up = s.opened(client);
        Object source = "fs".equals(from) ? client.binary.path(path)
            : client.binary.stream(LinkFar.pieces(LinkFar.HUGE), map("size", LinkFar.HUGE));
        long held = heldBy(() -> up.send(source));
        assertEquals(s.flow(16), s.roles());
        assertEquals(whole, s.parts.last().sum(), from);
        assertTrue(held < (buffer < s.part ? 8 << 20 : 24 << 20), from + " held " + held);
      }
    }
    Files.delete(path);
  }

  /** A file that counts where it is opened. */
  private static final class Opens extends BinarySourceBase {
    final List<Long> at = Collections.synchronizedList(new ArrayList<>());

    Opens() {
      super("counted", "", "");
    }

    @Override
    public long size() {
      return SIZE;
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
    public InputStream openAt(Context ctx, long offset) {
      this.at.add(offset);
      return new ByteArrayInputStream(tape(), (int) offset, (int) (SIZE - offset));
    }
  }

  private static void readOnce(PartsSite s) throws Exception {
    for (int buffer : List.of(PART, PART - 1)) {
      ProjectNameSDK client = s.client(Map.of(), Map.of(), map("limit", map("buffer", buffer)));
      Opens source = new Opens();
      Up up = s.opened(client);
      s.refusing(500, "part", 2);
      assertSends(s, up, source, s.flow(4));
      long opens = source.at.stream().filter((at) -> PART == at).count();
      assertTrue(PART == buffer ? 1 == opens : 1 < opens, buffer + ": " + source.at);
      if (PART != buffer && has("stream")) {
        Up other = s.opened(client);
        assertRefuses(s, () -> other.send(stream(client, tape())), "binary_source_refused",
            "raise it", List.of());
      }
    }
  }

  private static void sendWithin(PartsSite s) throws Exception {
    for (List<Integer> one : List.of(List.of(PART, SIZE), List.of(PART - 1, 600))) {
      ProjectNameSDK client =
          s.client(Map.of(), Map.of(), map("limit", map("buffer", one.get(0))));
      s.size = one.get(1);
      assertSends(s, s.opened(client), stream(client, tape(s.size)),
          s.flow(1 + one.get(1) / PART));
    }
  }

  private static void sendNamed(PartsSite s) throws Exception {
    Path path = Files.write(s.dir.resolve("tape.wav"), tape());
    for (int buffer : List.of(PART, PART - 1)) {
      ProjectNameSDK client = s.client(Map.of(), Map.of(), map("limit", map("buffer", buffer)));
      List<Object> files = new ArrayList<>(List.of(client.binary.bytes(tape(),
          map("name", "tape.wav", "type", "audio/wav"))));
      if (has("fs")) {
        files.add(client.binary.path(path, map("type", "audio/wav")));
      }
      for (Object file : files) {
        assertSends(s, s.opened(client), file, s.flow(3));
        assertEquals(Collections.nCopies(3, List.of("tape.wav", "audio/wav")), s.parts.names());
      }
    }
  }

  private static void sendBroken(PartsSite s) throws Exception {
    ProjectNameSDK client = s.client(map("connect", 500, "idle", 500), Map.of(), Map.of());
    for (String role : List.of("part", "complete")) {
      for (LinkFar.Ends how : List.of(LOST, LATE, SHORT)) {
        // What a storage says beside its headers is not read, nor is a late completion waited for
        // any longer than a part.
        if ("part".equals(role) ? how == SHORT && "link".equals(s.kind().get("bytes"))
            : how == LATE || !s.is("complete")) {
          continue;
        }
        Up up = s.opened(client);
        s.rule(role, "part".equals(role) ? 2 : 1, ending(how));
        List<String> want = new ArrayList<>(s.flow("part".equals(role) ? 4 : 3));
        if (!"part".equals(role)) {
          want.add(role);
        }
        assertSends(s, up, tape(), want);
        assertEquals(List.of((long) PART, (long) PART, 600L), s.parts.last().sizes());
        assertToken(up.token(), SIZE);
      }
    }
  }

  private static void sendStream(PartsSite s) throws Exception {
    ProjectNameSDK client = s.client();
    Up up = s.opened(client);
    s.refusing(503, "part", 2, 4);
    assertSends(s, up, stream(client, tape()), s.flow(5));
    assertToken(up.token(), SIZE);
  }

  // The API loses a part before its nth answer to a completion, those before which fail for now.
  private static void losing(PartsSite s, int index, int nth) {
    s.plan();
    for (int i = 1; i < nth; i++) {
      s.rule("complete", i, (usual) -> say(500));
    }
    s.rule("complete", nth, s.parts.dropping(index));
  }

  private static List<String> then(List<String> flow, String... more) {
    return Stream.concat(flow.stream(), Stream.of(more)).toList();
  }

  private static void sendLast(PartsSite s) throws Exception {
    ProjectNameSDK client = s.client();
    for (int nth : List.of(1, 2)) {
      Up up = s.opened(client);
      losing(s, 2, nth);
      List<String> flow = 1 == nth ? s.flow(3) : then(s.flow(3), "complete");
      assertSends(s, up, stream(client, tape()), then(flow, "held", "part", "complete"));
    }
    Up up = s.opened(client);
    losing(s, 1, 1);
    SdkError err = assertRefuses(s, () -> up.send(stream(client, tape())),
        "binary_parts_incomplete", "stream", then(s.flow(3), "held"));
    assertEquals(400, err.status);
    assertEquals("request_status", ((SdkError) err.getCause()).code);
    assertEquals(400, ((SdkError) err.getCause()).status);
  }

  private static void sendUnread(PartsSite s) throws Exception {
    Up up = s.opened(s.client(ONCE, Map.of(), Map.of()));
    s.refusing(500, "complete", 1);
    assertRefuses(s, () -> up.send(tape()), "request_status", "500", s.flow(3));
    assertToken(up.token(), SIZE);
    ProjectNameSDK client = s.client();
    Up by = s.fresh(client).resume(dumped(up.token()));
    s.refusing(500, "complete", 1);
    // A hash of the whole file takes the bytes as well.
    boolean hashed = mapOf(mapOf(s.facts(), "complete"), "fields").values().stream()
        .anyMatch((text) -> String.valueOf(text).matches(".*\\{(md5|sha\\d+).*"));
    Object unread = client.binary.stream(new Let(new IOException("it is read")), map("size", SIZE));
    assertSends(s, by, hashed ? stream(client, tape()) : unread, List.of("complete", "complete"));
  }

  private static void listNulls(PartsSite s) throws Exception {
    s.more = map("kind", "part", "until", null);
    Up up = s.opened(s.client());
    s.rule("complete", 1, s.parts.dropping(1));
    assertSends(s, up, tape(), then(s.flow(3), "held", "part", "complete"));
  }

  private static void sendLetGo(PartsSite s) throws Exception {
    ProjectNameSDK client = s.client();
    Up up = s.opened(client);
    for (int time : List.of(1, 2)) {
      Let file = new Let(tape());
      assertSends(s, up, client.binary.stream(file, map("size", SIZE)), s.flow(3));
      assertTrue(file.closed, "time " + time);
    }
    Up other = s.opened(client);
    Let file = new Let(tape());
    s.refusing(422, "part", 1, 2);
    assertStatus(422, () -> other.send(client.binary.stream(file, map("size", SIZE))));
    assertTrue(file.closed);
  }

  private static void sendFailing(PartsSite s) throws Exception {
    ProjectNameSDK client = s.client();
    Let broken = new Let(tape(700), Arrays.copyOfRange(tape(), 700, 1400),
        new IOException("tape-x9Kd2Lm5"));
    Up up = s.opened(client);
    SdkError err = assertRefuses(s, () -> up.send(client.binary.stream(broken,
        map("size", SIZE))), "binary_source_refused", "", List.of("part"));
    assertFalse(CorpusCase.quoted(err).contains("tape-x9Kd2Lm5"), CorpusCase.quoted(err));
    Map<String, Object> token = dumped(up.token());
    assertToken(token, PART);
    Up by = s.fresh(client).resume(token);
    s.plan();
    assertSends(s, by, stream(client, tape()), s.flow(2));
    Up other = s.opened(client);
    assertRefuses(s, () -> other.send(client.binary.stream(new ByteArrayInputStream(tape(1500)),
        map("size", SIZE))), "binary_source_refused", "", List.of("part"));
  }

  private static void progress(PartsSite s) throws Exception {
    Up up = s.opened(s.client());
    List<List<Object>> seen = new ArrayList<>();
    List<Exception> wrong = new ArrayList<>();
    Consumer<Map<String, Object>> progress = (at) -> {
      try {
        Map<String, Object> token = up.token();
        seen.add(Arrays.asList(at.get("part") == null ? null : num(at.get("part")),
            num(at.get("attempt")), num(at.get("count")), num(at.get("total")),
            num(token.get("offset")), (long) list(token.get("parts")).size()));
      }
      catch (Exception err) {
        wrong.add(err);
      }
    };
    s.refusing(500, "part", 2);
    assertSends(s, up, tape(), s.flow(4), map("progress", progress));
    assertEquals(List.of(), wrong);
    List<List<Object>> want = new ArrayList<>();
    for (long[] one : new long[][] {{0, 1}, {1, 1}, {1, 2}, {2, 2}}) {
      want.add(List.of(PartsUploads.first(s.entity) + one[0], one[1], one[0] * PART, (long) SIZE,
          one[0] * PART, s.is("list") ? one[0] : 0L));
    }
    assertEquals(want, seen.stream().filter((one) -> one.get(0) != null).toList());
    List<Object> last = seen.get(seen.size() - 1);
    assertEquals(Arrays.asList(null, (long) SIZE, (long) SIZE, (long) SIZE),
        Arrays.asList(last.get(0), last.get(2), last.get(3), last.get(4)));
  }

  private static void named(PartsSite s) throws Exception {
    s.restated((facts) -> {
      Map<String, Object> part = merged(facts.get("part"));
      part.keySet().removeAll(List.of("args", "fields"));
      facts.keySet().removeAll(List.of("complete", "abort", "held", "loads"));
      facts.put("part", part);
      return facts;
    }, () -> {
      ProjectNameSDK client = s.client();
      Map<String, Object> token = s.opened(client).token();
      String name = PartsUploads.keyOf(s.entity).name();
      assertEquals(s.parts.last().id, member(token.get("match"), name));
      assertEquals(s.parts.last().id, s.fresh(client).resume(token).match().get(name));
    });
  }

  private static void spoilt(PartsSite s) throws Exception {
    ProjectNameSDK client = s.client(ONCE, Map.of(), Map.of());
    Up up = s.opened(client);
    s.refusing(422, "part", 2, 3);
    assertStatus(422, () -> up.send(tape()));
    s.plan();
    FarSite.spoils(LinkSessionTest.dumped(up.token()), (given) ->
        s.fresh(client).resume(given).send(tape()));
  }

  private static void failed(PartsSite s) throws Exception {
    Up up = s.opened(s.client());
    s.refusing(422, "part", 2, 3);
    assertStatus(422, () -> up.send(tape()));
    Map<String, Object> token = up.token();
    assertToken(token, PART);
    s.refusing(422, "open", 1);
    assertRefuses(s, () -> up.run("create", s.opening), "request_status", "422", List.of("open"));
    assertEquals(token, up.token());
    s.plan();
    // Its parts keep their size, whatever chunk says from here on.
    BinaryTest.call(up.ent(), "send", new Class<?>[] {Object.class, Map.class, Map.class},
        tape(), map("chunk", 300), null);
    assertEquals(s.flow(2), s.roles());
    assertArrayEquals(tape(), s.parts.last().file());
  }

  private static void loaded(PartsSite s) throws Exception {
    // The record says nothing of what it was loaded by.
    Map<String, Object> bare = s.loadedBy();
    bare.replaceAll((name, value) -> null);
    s.tells = map("load", bare);
    ProjectNameSDK client = s.client();
    s.opened(client);
    Up up = s.loaded(client);
    Map<String, Object> match = up.match();
    assertEquals(match, s.fresh(client).resume(up.token()).match());
    assertSends(s, up, tape(), s.flow(3));
    assertEquals(match, up.match());
  }

  private static void loadSize(PartsSite s) throws Exception {
    s.tells = map("load", map("bytes", SIZE));
    ProjectNameSDK client = s.client();
    Up up = s.opened(client);
    s.refusing(500, "part", 1);
    assertSends(s, up, client.binary.stream(new ByteArrayInputStream(tape())),
        Stream.concat(Stream.of("load"), s.flow(4).stream()).toList());
  }

  private static void askEach(PartsSite s) throws Exception {
    s.handingOut(() -> {
      assertSends(s, s.opened(s.client()), tape(), s.flow(3));
      assertEquals(3, s.took().size());
    });
  }

  /** Where a call is given up on: at the nth request of a kind, and how far its upload is. */
  private record Turn(String role, int nth, UnaryOperator<Answer> how, int offset) {}

  private static void sendGivenUp(PartsSite s) throws Exception {
    ProjectNameSDK client = s.client();
    UnaryOperator<Answer> busy = (usual) -> s.soon(say(503, "retry-after", "20"));
    List<Turn> turns = new ArrayList<>(List.of(
        new Turn("part", 2, (usual) -> s.signalled(after(500, usual)), PART),
        new Turn("part", 2, busy, PART)));
    if (s.is("complete")) {
      turns.add(new Turn("complete", 1, busy, SIZE));
      turns.add(new Turn("complete", 1, (usual) -> s.soon(say(202, "retry-after", "20")), SIZE));
    }
    for (Turn turn : turns) {
      Up up = s.opened(client);
      s.rule(turn.role(), turn.nth(), turn.how());
      long began = System.nanoTime();
      refused(() -> up.send(tape(), s.ctrl()), "request_aborted");
      assertTrue(System.nanoTime() - began < 10_000_000_000L);
      assertToken(up.token(), turn.offset());
      s.plan();
      assertSends(s, up, tape(), s.flow(PART == turn.offset() ? 2 : 0));
    }
    Up up = s.opened(client);
    s.giveUp();
    assertRefuses(s, () -> up.send(tape(), s.ctrl()), "request_aborted", "", List.of());
  }

  private static void retried(PartsSite s) throws Exception {
    ProjectNameSDK client = s.client(ONCE, map("retry", map("active", true, "delay",
        map("min", 1, "max", 2))), Map.of());
    for (Source one : s.sources(client, tape())) {
      if (one.sized()) {
        Up up = s.opened(client);
        s.refusing(503, "part", 2);
        assertSends(s, up, one.make().call(), s.flow(4));
      }
    }
  }

  private static void explained(PartsSite s) throws Exception {
    Up up = s.opened(s.client());
    Map<String, Object> explain = map("on", true);
    s.refusing(422, "part", 1, 2);
    SdkError err = assertStatus(422, () -> up.send(tape(), map("explain", explain)));
    assertEquals(err.getMessage(), member(explain.get("err"), "message"));
  }

  private static void leaves(PartsSite s) throws Exception {
    List<Map<String, Integer>> outs = new ArrayList<>();
    List<ProjectNameSDK> clients = new ArrayList<>();
    for (int parts : List.of(3, 12)) {
      List<Map<String, Integer>> left = Collections.synchronizedList(new ArrayList<>());
      ProjectNameSDK client = hooked(s.client(), (stage, ctx) -> {
        if ("PreDone".equals(stage)) {
          left.add(LinkSessionTest.sizes(ctx.out, "out"));
        }
      });
      s.size = s.part * parts;
      Up up = s.opened(client);
      left.clear();
      assertSends(s, up, tape(s.size), s.flow(parts));
      outs.add(left.get(parts - 1));
      clients.add(client);
    }
    assertEquals(outs.get(0), outs.get(1));
    // What a call alone holds goes with the collector.
    FarSite.until(() -> {
      System.gc();
      return sizes(clients.get(0)).equals(sizes(clients.get(1)));
    });
    assertEquals(sizes(clients.get(0)), sizes(clients.get(1)));
  }

  private static void needs(PartsSite s) throws Exception {
    Map<String, Object> token = s.opened(s.client()).token();
    List<Object> needed = new ArrayList<>(list(s.kind().get("plugins")));
    needed.add("session-parts");
    for (String name : List.of("session-parts", "digest", "indirect")) {
      ProjectNameSDK client = s.client();
      Up up = s.opened(client);
      plugins(client).remove(name);
      if (!needed.contains(name)) {
        assertSends(s, up, tape(), s.flow(3));
        continue;
      }
      List<BinaryTest.Run> calls = new ArrayList<>(List.of(() -> up.send(tape())));
      if ("session-parts".equals(name)) {
        calls.addAll(List.of(up::token, () -> s.fresh(client).resume(token)));
      }
      for (BinaryTest.Run call : calls) {
        assertRefuses(s, call, "binary_feature_inactive", name, List.of());
      }
    }
  }

  private static void needsFirst(PartsSite s) throws Exception {
    ProjectNameSDK client = s.client();
    Up up = s.opened(client);
    Map<String, Object> record = merged(up.data());
    record.remove("limits");
    up.ent().data(record);
    Object digest = plugins(client).remove("digest");
    assertRefuses(s, () -> up.send(tape()), "binary_feature_inactive", "digest", List.of());
    plugins(client).put("digest", digest);
    assertSends(s, up, tape(), Stream.concat(Stream.of("load"), s.flow(3).stream()).toList());
  }

  // Each of these uploads begins the next once its first part is there.
  private static void begun(List<Up> ups, int n) throws Exception {
    List<Exception> wrong = new ArrayList<>();
    boolean[] more = {n + 1 < ups.size()};
    Consumer<Map<String, Object>> progress = (at) -> {
      if (more[0] && PART == num(at.get("count"))) {
        more[0] = false;
        try {
          begun(ups, n + 1);
        }
        catch (Exception err) {
          wrong.add(err);
        }
      }
    };
    ups.get(n).send(tape(), map("progress", progress));
    assertEquals(List.of(), wrong);
    assertFalse(more[0]);
  }

  private static void nested(PartsSite s) throws Exception {
    ProjectNameSDK client = s.client();
    for (String how : List.of("within", "at once")) {
      int from = s.parts.uploads().size();
      List<Up> ups = List.of(s.opened(client), s.opened(client), s.opened(client));
      if ("within".equals(how)) {
        begun(ups, 0);
      }
      else {
        FarSite.atOnce(ups.stream().<Callable<Object>>map((up) -> () -> up.send(tape())).toList());
      }
      for (int i = 0; i < ups.size(); i++) {
        assertToken(ups.get(i).token(), SIZE);
        assertArrayEquals(tape(), s.parts.uploads().get(from + i).file(), how);
      }
    }
  }

  private static void mocked(PartsSite s) throws Exception {
    ProjectNameSDK client = s.offline(Map.of(), "p1", "p2");
    Up first = s.opened(client, s.naming("p1"));
    Up other = s.opened(client, s.naming("p2"));
    Callable<Object> rest = () -> {
      other.send(stream(client, backwards()));
      return Arrays.copyOfRange(tape(), 1200, SIZE);
    };
    first.send(client.binary.stream(new Let(tape(1200), rest), map("size", SIZE)));
    assertInSlot(s, client, first, "p1", tape());
    assertInSlot(s, client, other, "p2", backwards());
  }

  private static void mockedByHand(PartsSite s) throws Exception {
    ProjectNameSDK client = s.offline(Map.of(), "p1");
    Up up = s.opened(client, s.naming("p1"));
    for (String role : List.of("part", "complete")) {
      Map<String, Object> op = mapOf(s.facts(), role);
      if ("create".equals(op.get("op"))) {
        Up other = PartsSite.fresh(client, (String) op.getOrDefault("entity", s.entity));
        assertSame(other.ent(), other.run("create", s.byHand(op, up.data())));
      }
    }
    assertEquals(Map.of(), mock(client).slots());
    up.send(tape());
    assertInSlot(s, client, up, "p1", tape());
  }

  private static void mockedGivenUp(PartsSite s) throws Exception {
    ProjectNameSDK client = s.offline(Map.of(), "p1");
    Map<String, Object> abort = mapOf(s.facts(), "abort");
    Up up = s.opened(client, s.naming("p1"));
    meeting(client, 2, () -> {
      Up other = s.fresh(client);
      other.ent().data(up.data());
      other.run((String) abort.get("op"), abort.get("action") == null ? Map.of()
          : map("$action", abort.get("action")));
      return null;
    });
    refused(() -> up.send(tape()), "binary_session_expired");
    assertEquals(Map.of(), mock(client).slots());
  }

  private static void mockedLost(PartsSite s) throws Exception {
    ProjectNameSDK client = s.offline(Map.of(), "p1");
    Up up = s.opened(client, s.naming("p1"));
    AtomicInteger met = meeting(client, 3, () -> {
      mock(client).parts().values().stream().filter((parts) -> parts != null)
          .forEach((parts) -> parts.set(1, null));
      return null;
    });
    up.send(tape());
    assertEquals(4, met.get());
    assertInSlot(s, client, up, "p1", tape());
  }

  private static void mockedApart(PartsSite s) throws Exception {
    ProjectNameSDK client = s.offline(ONCE, "p1");
    Up up = s.opened(client, s.naming("p1"));
    meeting(client, 2, () -> {
      throw new IOException("the connection was lost");
    });
    BinaryTest.refused(() -> up.send(tape()));
    s.openOthers(client, up.data().get(PartsUploads.keyOf(s.entity).field()));
    up.send(tape());
    assertInSlot(s, client, up, "p1", tape());
  }
}

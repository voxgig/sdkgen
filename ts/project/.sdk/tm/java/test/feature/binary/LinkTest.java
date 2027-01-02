package JAVAPACKAGE.sdktest;

// A file that goes by a link, beyond its shared cases: what data cannot say. Streams and
// files on a disk, real sockets, a limit of the transport's own, a call that is given up
// on, hooks, threads, and a wrapper of the program's own.

import static JAVAPACKAGE.sdktest.BinaryTest.has;
import static JAVAPACKAGE.sdktest.BinaryTest.num;
import static JAVAPACKAGE.sdktest.CorpusCase.list;
import static JAVAPACKAGE.sdktest.CorpusCase.map;
import static JAVAPACKAGE.sdktest.CorpusCase.member;
import static JAVAPACKAGE.sdktest.CorpusCase.merged;
import static JAVAPACKAGE.sdktest.CorpusCase.quoted;
import static JAVAPACKAGE.sdktest.CorpusCase.signature;
import static JAVAPACKAGE.sdktest.CorpusCase.text;
import static JAVAPACKAGE.sdktest.CorpusSupport.featured;
import static JAVAPACKAGE.sdktest.FarSite.CANARY;
import static JAVAPACKAGE.sdktest.FarSite.bare;
import static JAVAPACKAGE.sdktest.FarSite.hooked;
import static JAVAPACKAGE.sdktest.FarSite.wrapped;
import static JAVAPACKAGE.sdktest.LinkFar.CUT;
import static JAVAPACKAGE.sdktest.LinkFar.ETAG;
import static JAVAPACKAGE.sdktest.LinkFar.HUGE;
import static JAVAPACKAGE.sdktest.LinkFar.HUGE_FILE;
import static JAVAPACKAGE.sdktest.LinkFar.LOSE;
import static JAVAPACKAGE.sdktest.LinkFar.SIZE;
import static JAVAPACKAGE.sdktest.LinkFar.STALL;
import static JAVAPACKAGE.sdktest.LinkFar.WAIT;
import static JAVAPACKAGE.sdktest.LinkFar.after;
import static JAVAPACKAGE.sdktest.LinkFar.bite;
import static JAVAPACKAGE.sdktest.LinkFar.file;
import static JAVAPACKAGE.sdktest.LinkFar.heldBy;
import static JAVAPACKAGE.sdktest.LinkFar.read;
import static JAVAPACKAGE.sdktest.LinkFar.say;
import static JAVAPACKAGE.sdktest.LinkFar.says;
import static JAVAPACKAGE.sdktest.LinkFar.sum;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertSame;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.lang.ref.WeakReference;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Instant;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.Date;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.Callable;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.function.BiFunction;
import java.util.function.Consumer;
import java.util.function.Predicate;
import java.util.function.Supplier;
import java.util.stream.Stream;
import java.util.zip.GZIPOutputStream;

import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.Assumptions;
import org.junit.jupiter.api.DynamicTest;
import org.junit.jupiter.api.TestFactory;

import JAVAPACKAGE.core.BinarySource;
import JAVAPACKAGE.core.BinarySourceBase;
import JAVAPACKAGE.core.ProjectNameSDK;
import JAVAPACKAGE.core.Response;
import JAVAPACKAGE.core.Result;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.core.Utility;
import JAVAPACKAGE.feature.binary.BinarySession;
import JAVAPACKAGE.sdktest.FarSite.Let;
import JAVAPACKAGE.sdktest.FarSite.Source;
import JAVAPACKAGE.sdktest.LinkFar.Answer;
import JAVAPACKAGE.sdktest.LinkFar.Req;
import JAVAPACKAGE.sdktest.LinkSite.Moves;
import JAVAPACKAGE.sdktest.LinkSite.On;
import JAVAPACKAGE.sdktest.LinkSupport.LinkSlot;
import JAVAPACKAGE.utility.Fetcher;
import JAVAPACKAGE.utility.Json;

@SuppressWarnings({"unchecked"})
public class LinkTest {

  static final String WITHOUT = "this SDK does not have the indirect plugin active";
  private static final String UNLINKED = "this SDK declares no slot that a link moves";

  static final String[] SENT = {"content-length", "content-type", "transfer-encoding"};

  // The most that a call may hold of a file of 64 MB.
  static final long LITTLE = 16 << 20;

  private static final int[] SLOTS = {0, 0};
  private static final int[] OWN = {0, 0};

  /** A case, and what its slot or this SDK must have for it. */
  record Kase(String name, On run, String... needs) {}

  private static final String BESIDE =
      "the link to another slot's file, beside this one's, is not taken for it";

  private static final List<Kase> READS = List.of(
      new Kase("each way of reading gives the file, and nothing of the client goes with it",
          LinkTest::readEachWay),
      new Kase("a file of 64 MB is read in constant memory", LinkTest::readHuge),
      new Kase("a file cut short, one that stalls, and no answer at all", LinkTest::readBroken),
      new Kase("a save that breaks goes on by its link, from the bytes it has",
          LinkTest::saveOn, "fs", "resume"),
      new Kase("one that breaks past the end of its link goes on by another",
          LinkTest::saveByAnother, "fs", "resume", "again"),
      new Kase("one whose next link is refused too keeps what it has", LinkTest::saveRefused,
          "fs", "resume"),
      new Kase("the token of a kept part holds no link, and goes on in another client",
          LinkTest::saveByToken, "fs", "resume"),
      new Kase("a stream left before its end lets its connection go", LinkTest::streamLeft,
          "stream"),
      new Kase("a redirect is followed with nothing of the client, where hosts let it",
          LinkTest::readRedirected),
      new Kase("a call given up on ends, wherever it is", LinkTest::readGivenUp),
      new Kase("a call that a hook gives up on sends no request for the file",
          LinkTest::readHooked, "again"),
      new Kase("a call is one run of the pipeline, done after its file", LinkTest::readStages),
      new Kase("a hook that shows its whole call shows nothing that the link states for itself",
          LinkTest::readShown, "again"),
      new Kase("a wrapper that adds a header to each request fails every leg",
          LinkTest::readTraced),
      new Kase("an answer that no file is read from is let go", LinkTest::readLetGo),
      new Kase("an error shows no bytes of an answer, nor a place that it names",
          LinkTest::readQuoted),
      new Kase("a refusal keeps its status, compressed or without an end", LinkTest::readCoded),
      new Kase("a save is held to the digest that its link states", LinkTest::saveDigest, "fs",
          "resume", "digest"),
      new Kase("a link asked for again goes under another key of the feature",
          LinkTest::readKeyed, "idempotency", "again"),
      new Kase("an operation that goes without a key is asked again without one, and a key of "
          + "the caller's goes with one request", LinkTest::readUnkeyed, "again"),
      new Kase("a condition goes with the request for a link, and with none for the file",
          LinkTest::readConditioned),
      new Kase("a link that is missing, or empty, is named by where it should have been",
          LinkTest::readMissing),
      new Kase("a hook that answers the call itself hands out the link that is used",
          LinkTest::readAnswered),
      new Kase("a file that went by a link is counted as such, in all and by its operation",
          LinkTest::readCounted, "metrics"),
      new Kase("an answer that is a list hands out the link of its first record",
          LinkTest::readListed, "again"),
      new Kase("an action is asked for its link, whatever its entity holds", LinkTest::readAsked,
          "again"),
      new Kase("each header that a link needs can have a place of its own in the answer",
          LinkTest::readNamed),
      new Kase("a link is found in the answer to each request, in a header too",
          LinkTest::readFromHeader, "again"),
      new Kase("a link relative to a redirected answer is at the place it came from",
          LinkTest::readRelative, "again"),
      new Kase("at the API a link replaces what the client states, and no hosts hold it",
          LinkTest::readAtApi),
      new Kase("a link states a credential of its own, whose refusal refreshes no token",
          LinkTest::readCredential, "secrets"),
      new Kase("a wrapper that builds each request anew leaves the file outside the deadline",
          LinkTest::readAnew, "timeout"),
      new Kase("what a wrapper sends once its call is over is as bare", LinkTest::readLate),
      new Kase("of the endpoints of an operation, the one that states the link is asked",
          LinkTest::readRouted, "again"),
      new Kase(BESIDE, LinkTest::beside),
      new Kase("files that one client reads at once each go by their own link",
          LinkTest::readAtOnce, "again"),
      new Kase("in test mode a file cut short goes on by its link", LinkTest::mockedCut, "fs",
          "resume"),
      new Kase("in test mode the slot is read by a link to no real host, signed for it",
          LinkTest::mockedLink),
      new Kase("in test mode a plain call answers the link, its end as the model names it",
          LinkTest::mockedPlain, "again"));

  private static final List<Kase> WRITES = List.of(
      new Kase("each thing that holds a file is sent as it is, with its length",
          LinkTest::sendEach),
      new Kase("the answer to each request is let go", LinkTest::sendLetGo),
      new Kase("a file of 64 MB is sent in constant memory", LinkTest::sendHuge),
      new Kase("a file that went is held by nothing of its call", LinkTest::sendForgotten),
      new Kase("what is no file, or cannot be sent, is refused before a link is asked for",
          LinkTest::sendNone),
      new Kase("a link that is refused is asked for again, with what can be sent again",
          LinkTest::sendAgain),
      new Kase("a source that fails, or is not as long as it says, ends the call",
          LinkTest::sendFailing, "stream"),
      new Kase("a stream that is not read to its end is let go at each end of its call",
          LinkTest::sendReleased, "stream"),
      new Kase("a stream given as it is goes from memory, and nothing goes of one given up on",
          LinkTest::sendBare),
      new Kase("a far end that does not answer, and an answer that is lost, have no status",
          LinkTest::sendUnanswered),
      new Kase("at the API a file goes with what the client states, and asks for no type",
          LinkTest::sendAtApi),
      new Kase("the request for a file is tried again only where that stores it once",
          LinkTest::sendRetried, "retry"),
      new Kase("a redirect is followed with the file at the origin of the link alone",
          LinkTest::sendRedirected),
      new Kase("a link that states form fields takes the file after them, in a form",
          LinkTest::sendForm, "form"),
      new Kase("a call given up on ends, as its file goes and between two reads of it",
          LinkTest::sendGivenUp),
      new Kase("the operation that ends a write is a call of its own, once the file is there",
          LinkTest::sendEnd, "end"),
      new Kase(BESIDE, LinkTest::beside),
      new Kase("in test mode what is put at a link is kept, and is none to read by",
          LinkTest::mockedPut),
      new Kase("in test mode a file in a form is kept without the form", LinkTest::mockedForm,
          "form"));

  private static final List<Kase> OWNS = List.of(
      new Kase("each way of reading gives the file, and a printed link shows nothing",
          LinkTest::ownEachWay),
      new Kase("each thing that holds a file is sent as the link says, and it answers the link",
          LinkTest::ownSent),
      new Kase("an empty type or method counts as none", LinkTest::ownEmpty),
      new Kase("its end is a time, or counts from when the link was made", LinkTest::ownEnd),
      new Kase("its URL is the one that a browser reads in the same text", LinkTest::ownText),
      new Kase("its first refusal is final, and its error shows none of it",
          LinkTest::ownRefused),
      new Kase("a save by it that breaks goes on by the same URL, from the bytes it has",
          LinkTest::ownSaveOn, "fs", "resume"),
      new Kase("one at a host that Java's client does not reach is refused, and not shown",
          LinkTest::ownUnreached),
      new Kase("what the client allows holds it as it holds direct()", LinkTest::ownAllowed),
      new Kase("what the program's own fetch threw is the cause of its error, but for a link",
          LinkTest::ownThrown),
      new Kase("at the API it carries what direct() sends, the credential of a provider too",
          LinkTest::ownProvided, "secrets"),
      new Kase("in test mode what is put at a URL is read there, and is in no slot",
          LinkTest::ownMocked),
      new Kase("the token of a kept part names the link, and goes on by one signed anew",
          LinkTest::ownToken, "fs", "resume"),
      new Kase("the token that its error carries goes on in another client",
          LinkTest::ownErrorToken, "fs", "resume"));

  static String lackingPlugin() {
    return has("indirect") ? null : WITHOUT;
  }

  private static String lackingSlot() {
    return !has("indirect") ? WITHOUT : LinkSupport.linkSlots(List.of()).isEmpty() ? UNLINKED
        : null;
  }

  // Whether this SDK, or a slot, has what a case needs: a plugin, a feature, a form, an
  // operation that ends the write, or a link that can be asked for again.
  static boolean fits(LinkSlot ref, Kase kase) {
    return Stream.of(kase.needs()).allMatch((need) -> switch (need) {
      case "form" -> BinaryTest.utility().codec.get("multipart") != null;
      case "end" -> ref.complete() != null;
      case "again" -> !"record".equals(ref.kind());
      default -> has(need) || featured(need);
    });
  }

  // The first slot of each kind takes every case, and each other the link of its own model.
  private static List<BinaryTest.Case> slotCases() {
    List<BinaryTest.Case> out = new ArrayList<>();
    List<String> ran = new ArrayList<>();
    for (LinkSlot ref : LinkSupport.linkSlots(List.of())) {
      boolean reads = "read".equals(ref.way());
      if (!LinkSupport.directOps(ref).isEmpty()) {
        if (!reads) {
          out.add(kase(ref, "a file without a type has that of its own operation",
              map("media", "audio/other"), LinkTest::ownType));
          out.add(kase(ref, "its own operation takes a file up to the limit of the slot", Map.of(),
              LinkTest::byLimit));
        }
        continue;
      }
      out.add(kase(ref, "its file goes by the link that the model states", null,
          LinkTest::byTheModel));
      if (ran.contains(ref.way() + ref.kind())) {
        continue;
      }
      ran.add(ref.way() + ref.kind());
      for (Kase one : reads ? READS : WRITES) {
        List<String> needs = List.of(one.needs());
        if (fits(ref, one)) {
          out.add(kase(ref, one.name(), merged(needs.contains("form") ? map("fields", "link.fields")
              : Map.of(), needs.contains("end") ? map("complete", ref.complete()) : Map.of()),
              one.run()));
        }
      }
    }
    return out;
  }

  private static BinaryTest.Case kase(LinkSlot ref, String name, Map<String, Object> more,
      On run) {
    return new BinaryTest.Case(ref + " " + ref.way() + ": " + name,
        () -> LinkSite.on(ref, more, run));
  }

  @TestFactory
  Stream<DynamicTest> aFileGoesByTheLinkOfItsSlot() {
    Assumptions.assumeTrue(lackingSlot() == null, lackingSlot());
    return BinaryHardening.counted(slotCases(), SLOTS);
  }

  @TestFactory
  Stream<DynamicTest> aFileGoesByALinkThatNoOperationHandedOut() {
    Assumptions.assumeTrue(lackingPlugin() == null, lackingPlugin());
    return BinaryHardening.counted(OWNS.stream().filter((one) -> fits(null, one)).map((one) ->
        new BinaryTest.Case(one.name(), () -> LinkSite.on(null, null, one.run()))).toList(), OWN);
  }

  @AfterAll
  public static void report() {
    told("indirect", SLOTS, lackingSlot());
    told("link", OWN, lackingPlugin());
    BinaryTest.removeTmpdirs();
  }

  // What a block ran, or why it was left out.
  static void told(String block, int[] tally, String why) {
    if (why != null) {
      System.out.println("binary: " + block + " skipped, " + why);
    }
    System.out.println("binary: " + block + " ran " + tally[0] + " case(s), " + tally[1]
        + " failed");
  }

  static SdkError refused(BinaryTest.Run run, String code) throws Exception {
    SdkError err = BinaryTest.refused(run);
    assertEquals(code, err.code, err.getMessage());
    return err;
  }

  static String whole() {
    return sum(file());
  }

  private static String huge() throws IOException {
    return sum(LinkFar.pieces(HUGE));
  }

  static String sumAt(Path path) throws IOException {
    return sum(Files.newInputStream(path));
  }

  // The file by each way of reading that this SDK has.
  private static List<String> byEach(Moves h, Path dir) throws Exception {
    List<String> got = new ArrayList<>(List.of(sum(h.bytes())));
    if (has("stream")) {
      ByteArrayOutputStream into = new ByteArrayOutputStream();
      h.pipe(into);
      got.add(sum(into.toByteArray()));
      got.add(sum(h.stream()));
      got.add(sum((InputStream) h.call("open", null, null)));
    }
    if (has("fs")) {
      h.save(dir.resolve("own.bin"));
      h.saveInto(dir);
      got.add(sumAt(dir.resolve("own.bin")));
      got.add(sumAt(dir.resolve("take.bin")));
    }
    return got;
  }

  private static void reads(Moves h) throws Exception {
    assertEquals(whole(), sum(h.bytes()));
  }

  private static void readEachWay(LinkSite s) throws Exception {
    Moves h = s.on(s.client());
    String record = text(h.ent().data());
    List<String> got = byEach(h, s.dir);
    assertEquals(Collections.nCopies(s.took().size(), whole()), got);
    for (Req req : s.took()) {
      bare(req);
      assertEquals("identity", req.headers.get("accept-encoding"));
    }
    // The answer to a plain load is the entity's record.
    assertEquals("load".equals(s.ref.kind()), !record.equals(text(h.ent().data())));
    assertEquals(SIZE, num(h.info().get("size")));
    assertEquals("take.bin", h.info().get("name"));
    reads(s.plan().on(s.client(map("identity", false))));
    assertNull(s.took().get(0).headers.get("accept-encoding"));
  }

  private static void readHuge(LinkSite s) throws Exception {
    s.far(0, HUGE_FILE);
    Moves h = s.on(s.client());
    List<String> got = new ArrayList<>();
    if (has("stream")) {
      assertLittle(heldBy(() -> got.add(sum(h.stream()))), "stream()");
    }
    if (has("fs")) {
      Path path = s.dir.resolve("huge.bin");
      assertLittle(heldBy(() -> h.save(path)), "save()");
      got.add(sumAt(path));
      Files.delete(path);
    }
    assertEquals(Collections.nCopies(got.size(), huge()), got);
  }

  static void assertLittle(long held, String what) {
    assertTrue(held < LITTLE, what + " held " + held);
  }

  private static void readBroken(LinkSite s) throws Exception {
    ProjectNameSDK client = s.client(map("connect", 500, "idle", 500));
    s.far(0, CUT);
    Moves h = s.on(client);
    refused(h::bytes, "binary_truncated");
    for (String kind : List.of("idle", "connect")) {
      s.plan().far(0, "idle".equals(kind) ? STALL : WAIT);
      SdkError err = refused(h::bytes, "timeout");
      assertEquals(kind, member(err.timeout, "kind"));
      assertEquals("idle".equals(kind) ? 200 : -1, err.status);
      assertEquals(List.of(s.asks(), 1), s.counts());
      assertTrue(s.far.letGo(1), kind);
    }
    s.states = map("url", "http://127.0.0.1:1/files/take");
    Moves none = s.plan().on(client);
    assertEquals(-1, BinaryTest.refused(none::bytes).status);
  }

  // Saves the slot's file by a client of its own, and gives what its progress said last.
  private static Map<String, Object> save(LinkSite s, Map<String, Object> binary,
      Map<String, Object> opts) throws Exception {
    List<Map<String, Object>> seen = new ArrayList<>();
    s.on(s.client(binary)).save(s.dir.resolve("own.bin"), opts,
        map("progress", (Consumer<Map<String, Object>>) seen::add));
    return seen.get(seen.size() - 1);
  }

  // What a save that is cut short asks for, the links that it uses in their order, and the
  // attempt that its last progress names.
  private static void saves(LinkSite s, int asked, String sigs, int attempt) throws Exception {
    Map<String, Object> last = save(s, Map.of(), null);
    Path path = s.dir.resolve("own.bin");
    assertEquals(whole(), sumAt(path));
    Files.delete(path);
    assertEquals(asked + " " + sigs, s.asked().size() + " " + s.sigs());
    assertEquals(attempt, num(last.get("attempt")));
    assertEquals(SIZE, num(last.get("count")));
    assertFalse(last.containsKey("part"));
  }

  // What a save did that went on from a kept part of 1,000 bytes.
  private static void wentOn(LinkSite s) throws Exception {
    assertEquals(whole(), sumAt(s.dir.resolve("own.bin")));
    assertEquals(List.of("bytes=1000-69999"),
        s.took().stream().map((req) -> req.headers.get("range")).toList());
  }

  private static void saveOn(LinkSite s) throws Exception {
    saves(s, s.asks(), "1", 1);
    s.plan().far(1, CUT);
    saves(s, s.asks(), "1,1", 2);
    goesOn(s.took().get(1));
    if (0 == s.asks()) {
      // What may not be asked for twice is not, however near the end of its link is.
      s.states = map("expires", 1);
      s.plan().far(1, CUT);
      saves(s, 0, "1,1", 2);
    }
  }

  private static void goesOn(Req next) {
    bare(next, "if-range", "range");
    assertEquals("bytes=1000-69999", next.headers.get("range"));
    assertEquals(ETAG, next.headers.get("if-range"));
  }

  private static void saveByAnother(LinkSite s) throws Exception {
    // A lifetime counts from the answer: the first is over once it is used.
    s.states = map("expires", 1);
    s.far(1, CUT);
    saves(s, 2, "1,2", 2);
    s.states = Map.of();
    s.plan().far(1, CUT).far(2, say(403));
    saves(s, 2, "1,1,2", 3);
  }

  private static List<String> partials(Path dir) throws Exception {
    return BinaryTest.listing(dir).stream().filter((name) -> name.endsWith(".part")).toList();
  }

  private static void saveRefused(LinkSite s) throws Exception {
    s.far(0, say(403)).far(1, CUT);
    SdkError err = refused(() -> save(s, Map.of(), map("keepPartial", true)),
        "binary_link_expired");
    assertEquals(403, err.status);
    assertEquals(List.of(2 * s.asks(), 2 + s.asks()), s.counts());
    assertEquals(1000, num(member(err.resume, "offset")));
    assertEquals(1, partials(s.dir).size());
  }

  private static void saveByToken(LinkSite s) throws Exception {
    s.far(0, CUT);
    SdkError err = refused(() -> save(s, map("attempts", 1), map("keepPartial", true)),
        "binary_truncated");
    String shown = text(err.resume);
    assertFalse(shown.contains("sig") || shown.contains("http"), shown);
    Map<String, Object> token = (Map<String, Object>) Json.parseOrNull(shown);
    assertFalse(token.containsValue(null), shown);
    Path path = s.dir.resolve("own.bin");
    Moves h = s.plan().on(s.client());
    refused(() -> h.save(path, map("resume", merged(token, map("url", s.url))), null),
        "binary_resume_invalid");
    assertEquals(List.of(0, 0), s.counts());
    h.save(path, map("resume", token), null);
    wentOn(s);
    FarSite.spoils(token, (given) -> h.save(path, map("resume", given), null));
  }

  private static void streamLeft(LinkSite s) throws Exception {
    s.far(0, STALL);
    Moves h = s.on(s.client());
    BinaryTest.call(h.stream(), "cancel", new Class<?>[] {});
    try (InputStream in = h.stream()) {
      assertEquals(file()[0], (byte) in.read());
    }
    assertTrue(s.far.letGo(2), "a connection is held");
  }

  private static void readRedirected(LinkSite s) throws Exception {
    s.states = map("headers", map("Authorization", "Link b5Xq2Rt9Lm4w"));
    s.far(1, say(302, "location", s.far.api + "/files/back"));
    Moves h = s.on(s.client());
    reads(h);
    bare(s.took().get(0), "authorization");
    assertEquals("/files/back", s.took().get(1).url);
    bare(s.took().get(1));
    String other = s.far.far.replace("127.0.0.1", "0.0.0.0");
    s.plan().far(0, say(302, "location", other + "/files/next"));
    refused(h::bytes, "binary_redirect_refused");
    assertEquals(1, s.took().size());
    // A host can be listed with its port.
    String named = s.far.far.replace("127.0.0.1", "localhost");
    s.plan().far(1, say(302, "location", named + "/files/next"));
    reads(s.on(s.client(map("hosts", List.of(s.far.far.substring(7), named.substring(7))))));
  }

  private static void readGivenUp(LinkSite s) throws Exception {
    Moves h = s.on(s.client());
    s.plan().far(0, s.soon(STALL));
    refused(() -> h.bytes(s.ctrl()), "request_aborted");
    assertTrue(s.far.letGo(1), "a file's connection is held");
    for (Moves by : List.of(h, s.on(s.client(map("idle", 0))))) {
      s.plan().far(0, s.soon(say(202, "retry-after", "15")));
      refused(() -> by.bytes(s.ctrl()), "request_aborted");
      assertEquals(1, s.took().size());
    }
    if (0 < s.asks()) {
      s.plan().api(0, s.signalled(WAIT));
      refused(() -> h.bytes(s.ctrl()), "request_aborted");
      assertEquals(List.of(1, 0), s.counts());
      assertTrue(s.far.letGo(1), "the API's connection is held");
    }
  }

  private static void readHooked(LinkSite s) throws Exception {
    Moves h = s.on(hooked(s.client(), (stage, ctx) -> {
      if ("PreResponse".equals(stage)) {
        s.giveUp();
      }
    }));
    refused(() -> h.bytes(s.ctrl()), "request_aborted");
    assertEquals(List.of(1, 0), s.counts());
  }

  private static void readStages(LinkSite s) throws Exception {
    List<String> stages = new ArrayList<>();
    Moves h = s.on(hooked(s.client(), (stage, ctx) ->
        stages.add(stage + " " + s.took().size())));
    stages.clear();
    h.bytes();
    assertEquals(List.of("PrePoint 0", "PreSpec 0", "PreRequest 0", "PreResponse 0",
        "PreResult 1", "PreDone 1"), stages);
  }

  private static void readShown(LinkSite s) throws Exception {
    List<String> shown = new ArrayList<>();
    s.states = map("headers", map("X-Ref", "ref-k3Vt8QpL", "x-none", null));
    Moves h = s.on(hooked(s.client(), (stage, ctx) ->
        shown.add(stage + text(ctx.utility.clean.apply(ctx, ctx)))));
    shown.clear();
    reads(h);
    assertEquals(6, shown.size());
    assertEquals(List.of(), shown.stream().filter((one) -> one.contains("k3Vt8QpL")).toList());
    bare(s.took().get(0), "x-ref");
  }

  private static void readTraced(LinkSite s) throws Exception {
    ProjectNameSDK client = s.client();
    Moves h = s.on(client);
    wrapped(client, (fetch, ctx, url, def) -> fetch.fetch(ctx, url, merged(def,
        map("headers", merged(def.get("headers"), map("x-trace", "t1"))))));
    refused(h::bytes, "binary_link_refused");

    // Nor does one reach what is no URL, built anew without its mark.
    ProjectNameSDK other = s.client();
    Moves by = s.on(other);
    wrapped(other, (fetch, ctx, url, def) -> {
      Map<String, Object> anew = merged(def);
      boolean far = anew.remove("bare") != null;
      return fetch.fetch(ctx, far ? "nowhere" : url, anew);
    });
    refused(by::bytes, "binary_link_refused");
    assertEquals(0, s.took().size());
  }

  private static void readLetGo(LinkSite s) throws Exception {
    ProjectNameSDK client = s.client();
    s.far(1, say(202, "retry-after", "0")).far(2, say(403));
    Moves h = s.on(client);
    List<Let> bodies = s.bodies(client);
    if (0 == s.asks()) {
      refused(h::bytes, "binary_link_expired");
    }
    else {
      reads(h);
    }
    assertTrue(bodies.get(0).closed && bodies.get(1).closed);

    // So is one that comes all the same once the call is given up on.
    ProjectNameSDK late = s.client();
    Moves by = s.plan().on(late);
    List<Let> left = s.bodies(late);
    givenUpAsItAnswers(s, late);
    refused(() -> by.bytes(s.ctrl()), "request_aborted");
    assertTrue(left.get(0).closed);
  }

  // A transport that knows of no signal, and answers a call that is given up on meanwhile.
  private static void givenUpAsItAnswers(LinkSite s, ProjectNameSDK client) {
    wrapped(client, (fetch, ctx, url, def) -> {
      Object answer = fetch.fetch(ctx, url, def);
      if (url.startsWith(s.far.far)) {
        s.giveUp();
      }
      return answer;
    });
  }

  private static void readQuoted(LinkSite s) throws Exception {
    s.far(0, says(500, map("content-type", "application/octet-stream", "location",
        s.far.far + "/files/other?sig=" + signature(7)), "BYTES of a take"));
    SdkError err = BinaryTest.refused(s.on(s.client())::bytes);
    assertEquals(500, err.status);
    assertFalse(quoted(err).contains("BYTES") || quoted(err).contains(signature(7)), quoted(err));
  }

  private static void readCoded(LinkSite s) throws Exception {
    byte[] noise = new byte[100000];
    new java.util.Random(7).nextBytes(noise);
    String page = java.util.HexFormat.of().formatHex(noise);
    ByteArrayOutputStream coded = new ByteArrayOutputStream();
    try (GZIPOutputStream out = new GZIPOutputStream(coded)) {
      out.write(page.getBytes(StandardCharsets.UTF_8));
    }
    Map<String, Object> headers = map("content-type", "text/plain", "content-encoding", "gzip");
    Moves h = s.on(s.client(map("idle", 2000)));
    for (Answer answer : List.<Answer>of((req) -> req.reply(503, headers, coded.toByteArray()),
        says(503, headers, page), (req) -> {
          req.begin(503, map("content-type", "text/plain"));
          req.send(page.substring(0, 1 << 16).getBytes(StandardCharsets.UTF_8));
          req.hold();
        })) {
      s.plan().far(0, answer);
      assertEquals(503, BinaryTest.refused(h::bytes).status);
    }

    // What ends the reading of such a text ends the text alone.
    Moves late = s.on(s.client(map("idle", 1000)));
    s.plan().far(1, (req) -> {
      req.begin(403, map("content-type", "application/json"));
      req.send("{\"error\":\"refused\"".getBytes(StandardCharsets.UTF_8));
      req.hold();
    });
    if (0 == s.asks()) {
      assertEquals(403, refused(late::bytes, "binary_link_expired").status);
    }
    else {
      reads(late);
      assertEquals(List.of(2, 2), s.counts());
    }
  }

  private static void saveDigest(LinkSite s) throws Exception {
    byte[] file = file();
    for (byte[] stated : List.of(file, Arrays.copyOfRange(file, 1, SIZE))) {
      LinkSite.on(s.ref, map("digest", "link.digest"), (by) -> {
        by.states = map("digest", BinaryTest.sha("sha-256", stated));
        Path path = by.dir.resolve("own.bin");
        by.far(1, CUT);
        holds(() -> save(by, Map.of(), null), path, stated == file);
        assertEquals(2, by.took().size());

        // A part that an earlier call kept counts as well.
        by.plan().far(0, CUT);
        Object token = refused(() -> save(by, map("attempts", 1), map("keepPartial", true)),
            "binary_truncated").resume;
        Moves h = by.plan().on(by.client());
        holds(() -> h.save(path, map("resume", token), null), path, stated == file);
      });
    }
    // What is no digest counts as none, though it is as long as one.
    for (String none : List.of("z".repeat(64), "_".repeat(43))) {
      LinkSite.on(s.ref, map("digest", "link.digest"), (by) -> {
        by.states = map("digest", none);
        save(by, Map.of(), null);
      });
    }
  }

  private static void holds(BinaryTest.Run save, Path path, boolean fits) throws Exception {
    if (!fits) {
      refused(save, "binary_digest_mismatch");
      return;
    }
    save.run();
    assertEquals(whole(), sumAt(path));
    Files.delete(path);
  }

  private static void readKeyed(LinkSite s) throws Exception {
    AtomicInteger made = new AtomicInteger();
    Supplier<String> keygen = () -> "key" + made.incrementAndGet();
    s.far(1, say(403));
    reads(s.on(s.client(Map.of(), map("idempotency", map("active", true, "header", "X-Once",
        "methods", List.of(s.ref.point().get("method")), "keygen", keygen)), Map.of())));
    assertEquals(List.of("key1", "key2"),
        s.asked().stream().map((req) -> String.valueOf(req.headers.get("x-once"))).toList());
  }

  private static void readUnkeyed(LinkSite s) throws Exception {
    s.far(1, say(403));
    reads(s.on(s.client()));
    assertEquals(s.asked().get(0).names, s.asked().get(1).names);

    ProjectNameSDK client = s.client();
    String name = BinarySession.keyHeader(client.getRootCtx());
    List<Moves> twice = List.of(s.on(client), s.on(client));
    s.plan().far(1, say(403)).far(3, say(403));
    for (Moves h : twice) {
      h.bytes(map("headers", map(name, "mine")));
    }
    List<String> keys = s.asked().stream().map((req) ->
        req.headers.get(name.toLowerCase(Locale.ROOT))).toList();
    assertEquals(4, keys.size());
    assertEquals(List.of("mine", "mine"), List.of(keys.get(0), keys.get(2)));
    assertEquals(3, keys.stream().distinct().count(), keys.toString());
  }

  private static void readConditioned(LinkSite s) throws Exception {
    Moves h = s.on(s.client());
    for (String name : List.of("ifMatch", "ifNoneMatch")) {
      BinaryTest.Run read = () -> h.call("bytes", map(name, "\"r1\""), null);
      s.plan();
      if (0 == s.asks()) {
        refused(read, "binary_link_refused");
        assertEquals(List.of(0, 0), s.counts());
        continue;
      }
      read.run();
      assertEquals("\"r1\"", s.asked().get(0).headers.get(
          "ifMatch".equals(name) ? "if-match" : "if-none-match"));
      bare(s.took().get(0));
    }
  }

  private static void readMissing(LinkSite s) throws Exception {
    for (Object none : Arrays.asList(null, "")) {
      s.states = map("url", none);
      SdkError err = refused(s.plan().on(s.client())::bytes, "binary_link_missing");
      assertTrue(err.getMessage().contains(0 == s.asks() ? "the record that the entity has from "
          : "the answer to "), err.getMessage());
      assertEquals(List.of(s.asks(), 0), s.counts());
    }
  }

  private static void readAnswered(LinkSite s) throws Exception {
    boolean[] answers = {false};
    Map<String, Object> record = merged(map("id", "p1"), BinaryTest.params(s.ref.point()));
    RunnerSupport.place(record, "link.href", s.far.far + "/files/other", true);
    Map<String, Object> given = CorpusCase.recorded(s.ref.point(), record, Map.of());
    Object json = member(given.get("body"), "json");
    Moves h = s.on(hooked(s.client(), (stage, ctx) -> {
      if (answers[0] && "PreRequest".equals(stage)) {
        ctx.spec.url = s.far.api + "/";
        ctx.result = new Result(map());
        ctx.response = new Response(map("status", 200, "statusText", "OK", "headers",
            BinaryTest.mapOf(given, "headers"), "body", text(json),
            "json", (Supplier<Object>) () -> json));
        ctx.out.put("request", ctx.response);
      }
    }));
    h.ent().data(merged(h.ent().data(), map("link", map("href", s.url, "until",
        "2999-01-01T00:00:00Z"))));
    answers[0] = true;
    reads(h);
    assertEquals(List.of("/files/other"), s.took().stream().map((req) -> req.url).toList());
    assertEquals(0, s.asked().size());
  }

  private static void readCounted(LinkSite s) throws Exception {
    List<Object> seen = new ArrayList<>();
    Moves h = s.on(s.client(Map.of(), map("metrics", map("active", true, "sink",
        (Consumer<Object>) seen::add)), Map.of()));
    for (int i = 1; i < 3; i++) {
      h.bytes();
      Object last = seen.get(seen.size() - 1);
      Map<String, Object> went = map("link", (long) i);
      assertEquals(went, member(member(last, "total"), "via"));
      assertEquals(List.of(went), merged(member(last, "ops")).values().stream()
          .map((one) -> member(one, "via")).filter((via) -> via != null).toList());
    }
  }

  private static void readListed(LinkSite s) throws Exception {
    ProjectNameSDK client = s.client();
    int[] many = {1};
    Utility utility = client.getRootCtx().utility;
    Utility.CtxFn<Object> transform = utility.transformResponse;
    utility.transformResponse = (ctx) -> {
      ctx.result.resdata = new ArrayList<>(Collections.nCopies(many[0], transform.apply(ctx)));
      return ctx.result.resdata;
    };
    Moves h = s.on(client);
    reads(h);
    many[0] = 0;
    refused(h::bytes, "binary_link_missing");
  }

  private static void readAsked(LinkSite s) throws Exception {
    Moves h = s.on(s.client());
    h.ent().data(merged(h.ent().data(), map("link", map("href", s.far.far + "/files/take?sig="
        + signature(9), "until", "2999-01-01T00:00:00Z"))));
    reads(h);
    assertTrue("load".equals(s.ref.kind()) || 1 == s.asked().size());
  }

  private static void readNamed(LinkSite s) throws Exception {
    LinkSite.on(s.ref, map("headers", map("X-Way", "link.method")), (by) -> {
      by.states = map("method", "GET");
      reads(by.on(by.client()));
      assertEquals("GET", by.took().get(0).headers.get("x-way"));
    });
  }

  private static void readFromHeader(LinkSite s) throws Exception {
    LinkSite.on(s.ref, map("url", "header:x-link"), (by) -> {
      by.far(1, say(403));
      reads(by.on(by.client()));
      assertEquals("1,2", by.sigs());
    });
  }

  private static void readRelative(LinkSite s) throws Exception {
    s.states = map("url", "take?sig=#SIG");
    s.api(1, say(307, "location", "/moved/to/it")).api(3, s::store);
    reads(s.on(s.client()));
    assertEquals("/moved/to/take?sig=" + signature(1), s.asked().get(2).url);
  }

  private static void readAtApi(LinkSite s) throws Exception {
    s.states = map("url", s.far.api + "/files/take?sig=#SIG", "headers", map("X-Canary", "mine",
        "x-stage", "mine"));
    reads(s.on(s.client(map("hosts", List.of("files.example.test")), Map.of(),
        map("headers", map("X-Canary", CANARY, "Cookie", "sid=" + CANARY, "X-Stage", "client",
            "Accept", "audio/x-own")))));
    Req sent = s.took().get(0);
    assertEquals("sid=" + CANARY, sent.headers.get("cookie"));
    assertEquals("audio/x-own", sent.headers.get("accept"));
    for (String name : List.of("x-canary", "x-stage")) {
      assertEquals("mine", sent.headers.get(name));
      assertEquals(1, Collections.frequency(sent.names, name));
    }
  }

  static boolean authed() {
    return RunnerSupport.atHome(BinaryTest.mapOf(BinaryTest.config(), "options")).get("auth")
        != null;
  }

  private static void readCredential(LinkSite s) throws Exception {
    Assumptions.assumeTrue(authed(), "this SDK declares no credential");
    Map<String, Object> options = map("base", s.far.api, "path", map("prefix", "", "suffix", ""),
        "feature", merged(featured("retry") ? map("retry", map("active", false)) : Map.of(),
            map("binary", map("active", true), "secrets", map("active", true, "exchange",
                map("active", true, "refresh", "cred-w8Vz4Cs6", "url", s.far.api + "/token",
                    "statuses", List.of(401, 403))))));
    options.putAll(RunnerSupport.credential(CorpusWire.KEY, CorpusWire.SECRET));
    RunnerSupport.place(options, "auth.active", true);
    Map<String, Object> keyed = RunnerSupport.keyed(
        RunnerSupport.filled(RunnerSupport.translated(options)));
    Assumptions.assumeTrue(keyed != null, RunnerSupport.UNKEYED);
    ProjectNameSDK client = new ProjectNameSDK(keyed);
    List<Object> secrets = CorpusWire.OWN;
    java.util.function.UnaryOperator<String> theirs = (text) -> {
      String out = text;
      for (Object secret : List.of(secrets.get(2), secrets.get(0), secrets.get(1))) {
        out = out.replace((String) secret, "cred-x9Kd2Lm5");
      }
      return out;
    };
    // Where the client's own credential goes, a link's can as well.
    client.direct(map("path", "/files/take"));
    Req sent = s.took().get(0);
    String url = theirs.apply(sent.url);
    Map<String, Object> headers = new LinkedHashMap<>();
    sent.headers.forEach((name, value) -> {
      if (!theirs.apply(value).equals(value)) {
        headers.put(name, theirs.apply(value));
      }
    });
    assertTrue(!url.equals(sent.url) || !headers.isEmpty(), "no credential is sent");
    s.states = map("url", s.far.api + url, "headers", headers);
    Moves h = s.plan().far(0, say(401)).on(client);
    refused(h::bytes, "binary_link_expired");
    assertEquals(List.of(2 * s.asks(), 1 + s.asks()), s.counts());
    for (Req req : s.took()) {
      assertEquals(url, req.url);
      headers.forEach((name, value) -> assertEquals(value, req.headers.get(name)));
      secrets.forEach((secret) ->
          assertFalse(req.headers.toString().contains((String) secret), "its own credential"));
    }
  }

  private static void readAnew(LinkSite s) throws Exception {
    ProjectNameSDK client = wrapped(s.client(Map.of(), map("timeout",
        map("active", true, "ms", 600)), Map.of()), (fetch, ctx, url, def) -> {
          Map<String, Object> anew = merged(def);
          anew.remove("transfer");
          return fetch.fetch(ctx, url, anew);
        });
    for (String at : List.of(s.far.far, s.far.api)) {
      s.states = map("url", at + "/files/take?sig=#SIG");
      reads(s.plan().far(0, after(1000, s::store)).on(client));
    }
  }

  private static void readLate(LinkSite s) throws Exception {
    List<Callable<Object>> late = new ArrayList<>();
    ProjectNameSDK client = wrapped(s.client(), (fetch, ctx, url, def) -> {
      Callable<Object> send = () -> fetch.fetch(ctx, url, def);
      if (!url.startsWith(s.far.far)) {
        return send.call();
      }
      late.add(send);
      throw new IllegalStateException("given up");
    });
    BinaryTest.refused(s.on(client)::bytes);
    Fetcher.release(late.get(0).call());
    assertEquals(1, s.took().size());
    bare(s.took().get(0));
  }

  private static void beside(LinkSite s) throws Exception {
    Object own = s.fact();
    s.ref.point().put("links", List.of(merged(own, map("slot", "another", "url", "id")), own));
    Moves h = s.on(s.client());
    Object got = "read".equals(s.ref.way()) ? h.bytes() : h.put(file());
    assertEquals(1, s.took().size());
  }

  private static void readRouted(LinkSite s) throws Exception {
    Map<String, Object> bare = merged(s.ref.point());
    bare.remove("links");
    Map<String, Object> op = (Map<String, Object>) member(member(BinaryTest.mapOf(
        BinaryTest.config(), "entity").get(s.ref.entity()), "op"), s.ref.op());
    Object points = op.put("points", List.of(bare, s.ref.point()));
    try {
      reads(s.on(s.client()));
    }
    finally {
      op.put("points", points);
    }
  }

  private static void readAtOnce(LinkSite s) throws Exception {
    ProjectNameSDK client = s.client();
    List<Callable<Object>> calls = new ArrayList<>();
    for (int i = 0; i < 8; i++) {
      Moves h = s.on(client);
      calls.add(() -> sum(h.bytes()));
    }
    assertEquals(Collections.nCopies(8, whole()), FarSite.atOnce(calls));
    assertEquals(8, s.took().stream().map((req) -> req.url).distinct().count());
    s.took().forEach((req) -> bare(req));
  }

  private static void mockedCut(LinkSite s) throws Exception {
    Path path = s.dir.resolve("own.bin");
    s.on(s.offline(map("body", map("cut", map("after", 1000))))).save(path);
    assertEquals(whole(), sumAt(path));
  }

  private static void mockedLink(LinkSite s) throws Exception {
    ProjectNameSDK client = s.offline(Map.of());
    Moves h = s.on(client);
    reads(h);
    Map<String, Object> link = h.link("read");
    String url = String.valueOf(link.get("url"));
    assertTrue(url.contains(".invalid/"), url);
    assertEquals("GET", link.get("method"));
    assertTrue(Instant.now().isBefore(Instant.parse(String.valueOf(link.get("expires")))));
    reads(new Moves(null, client.binary.link(url)));
    for (String other : List.of(url.replace("/p1/", "/p2/"),
        url.replace("expires=", "expires=9"))) {
      assertEquals(403, refused(() -> client.binary.link(other).bytes(),
          "binary_link_expired").status);
    }
    assertEquals(List.of(0, 0), s.counts());
  }

  private static void mockedPlain(LinkSite s) throws Exception {
    long now = System.currentTimeMillis() / 1000;
    Map<String, Predicate<Object>> forms = new LinkedHashMap<>();
    forms.put("link.expires_in", (end) -> 0 < num(end) && num(end) <= 86400);
    forms.put("link.until", (end) -> now < Instant.parse((String) end).getEpochSecond());
    for (Object field : list(member(BinaryTest.mapOf(BinaryTest.config(), "entity")
        .get(s.ref.entity()), "fields"))) {
      if (List.of("`$INTEGER`", "`$NUMBER`").contains(member(field, "type"))) {
        forms.put((String) member(field, "name"), (end) -> now < num(end) && num(end) < now + 86400);
      }
    }
    for (Map.Entry<String, Predicate<Object>> form : forms.entrySet()) {
      LinkSite.on(s.ref, map("url", "header:x-link", "expires", form.getKey()), (by) -> {
        ProjectNameSDK client = by.offline(Map.of());
        Object end = LinkSite.record(by.ref, client).data();
        for (String name : form.getKey().split("\\.")) {
          end = member(end, name);
        }
        assertTrue(form.getValue().test(end), form.getKey() + " is " + end);
        reads(by.on(client));
      });
    }
  }

  private static void sendEach(LinkSite s) throws Exception {
    ProjectNameSDK client = s.client();
    Moves h = s.on(client);
    List<Object> bodies = new ArrayList<>();
    List<Map<String, Object>> seen = new ArrayList<>();
    wrapped(client, (fetch, ctx, url, def) -> {
      bodies.add(def.get("body"));
      return fetch.fetch(ctx, url, def);
    });
    for (Source one : s.sources(client, file())) {
      s.plan();
      assertSame(h.ent(), h.put(one.make().call(), null,
          map("progress", (Consumer<Map<String, Object>>) seen::add)), one.name());
      Req req = s.took().get(0);
      assertEquals("PUT " + (one.sized() ? SIZE : null) + " " + whole(), req.method + " "
          + req.headers.get("content-length") + " " + req.sum, one.name());
      bare(req, SENT);
      assertEquals(SIZE, num(h.info().get("size")), one.name());
      assertEquals(ETAG, h.info().get("etag"), one.name());
      assertEquals(200, num(h.info().get("status")), one.name());
      assertEquals(String.valueOf(one.sized() ? SIZE : null),
          String.valueOf(seen.get(seen.size() - 1).get("total")), one.name());
      // What is in memory goes to the transport as it is.
      assertEquals(one.name().endsWith("bytes"),
          bodies.get(bodies.size() - 1) instanceof byte[], one.name());
    }
    Map<Object, String> texts = new LinkedHashMap<>(Map.of("h\u00e9llo", "h\u00e9llo", "", ""));
    if (has("stream")) {
      texts.put(client.binary.stream(InputStream.nullInputStream(), map("size", 0)), "");
    }
    for (Map.Entry<Object, String> one : texts.entrySet()) {
      byte[] want = one.getValue().getBytes(StandardCharsets.UTF_8);
      s.plan();
      h.put(one.getKey());
      assertEquals(sum(want), s.took().get(0).sum);
      assertEquals(List.of(String.valueOf(want.length)), s.took().stream()
          .map((req) -> String.valueOf(req.headers.get("content-length"))).toList());
    }
  }

  private static void sendLetGo(LinkSite s) throws Exception {
    ProjectNameSDK client = s.client();
    s.far(1, say(403));
    Moves h = s.on(client);
    List<Let> bodies = s.bodies(client);
    if (0 == s.asks()) {
      refused(() -> h.put(file()), "binary_link_expired");
    }
    else {
      h.put(file());
    }
    assertEquals(Collections.nCopies(1 + s.asks(), true),
        bodies.stream().map((body) -> body.closed).toList());
  }

  private static void sendHuge(LinkSite s) throws Exception {
    ProjectNameSDK client = s.client();
    Moves h = s.on(client);
    Map<String, Callable<Object>> made = new LinkedHashMap<>();
    if (has("fs")) {
      Path path = s.huge();
      made.put("a path", () -> client.binary.path(path));
    }
    if (has("stream")) {
      made.put("a stream of its size", () -> client.binary.stream(LinkFar.pieces(HUGE),
          map("size", HUGE)));
      made.put("a stream", () -> client.binary.stream(LinkFar.pieces(HUGE)));
    }
    for (Map.Entry<String, Callable<Object>> one : made.entrySet()) {
      Object source = one.getValue().call();
      s.plan();
      assertLittle(heldBy(() -> h.put(source)), one.getKey());
      assertEquals(huge(), s.took().get(0).sum, one.getKey());
    }
  }

  // In a method of its own, whose frame holds the source no longer than it runs.
  private static WeakReference<Object> sent(ProjectNameSDK client, Moves h) throws Exception {
    BinarySource source = client.binary.bytes(file());
    h.put(source);
    return new WeakReference<>(source);
  }

  private static void sendForgotten(LinkSite s) throws Exception {
    ProjectNameSDK client = s.client();
    Moves h = s.on(client);
    WeakReference<Object> held = sent(client, h);
    FarSite.until(() -> {
      System.gc();
      return held.get() == null;
    });
    assertNull(held.get());
  }

  private static void sendNone(LinkSite s) throws Exception {
    ProjectNameSDK client = s.client();
    Moves h = s.on(client);
    for (Object none : Arrays.asList(null, 7, Map.of())) {
      refused(() -> h.put(none), "binary_source_refused");
    }
    refused(() -> h.put(file(), map("digest", "sha-256")), "binary_link_refused");
    if (has("stream")) {
      BinarySourceBase spent = client.binary.stream(new ByteArrayInputStream(file()));
      spent.open(client.getRootCtx()).readAllBytes();
      refused(() -> h.put(spent), "binary_source_spent");
    }
    assertEquals(List.of(0, 0), s.counts());
  }

  private static void sendAgain(LinkSite s) throws Exception {
    ProjectNameSDK client = s.client();
    for (Source one : s.sources(client, file())) {
      List<Map<String, Object>> seen = new ArrayList<>();
      Moves h = s.plan().far(1, say(403)).on(client);
      BinaryTest.Run put = () -> h.put(one.make().call(), null,
          map("progress", (Consumer<Map<String, Object>>) seen::add));
      if (!one.again() || 0 == s.asks()) {
        assertEquals(403, refused(put, "binary_link_expired").status, one.name());
        assertEquals(1, s.took().size(), one.name());
        continue;
      }
      put.run();
      assertEquals("1,2", s.sigs(), one.name());
      assertEquals(List.of(whole(), whole()), s.took().stream().map((req) -> req.sum).toList());
      Map<String, Object> last = seen.get(seen.size() - 1);
      assertEquals("2 " + SIZE + " write", num(last.get("attempt")) + " " + num(last.get("count"))
          + " " + last.get("direction"), one.name());
    }
  }

  private record Fault(String why, Integer size, Object... pieces) {}

  private static void sendFailing(LinkSite s) throws Exception {
    ProjectNameSDK client = s.client();
    Moves h = s.on(client);
    IOException lost = new IOException("take-x9Kd2Lm5");
    for (Fault one : List.of(new Fault("failed while it was sent", null, file(), file(), lost),
        new Fault("gave 70000 of the 70009", SIZE + 9, (Object) file()),
        new Fault("gave more than the 70000", SIZE, file(), "more"),
        new Fault("gave more than the 0", 0, "more"),
        new Fault("failed while it was sent", 0, lost))) {
      s.plan();
      SdkError err = refused(() -> h.put(client.binary.stream(new Let(one.pieces()),
          one.size() == null ? Map.of() : map("size", one.size()))), "binary_source_refused");
      assertTrue(err.getMessage().contains(one.why()), err.getMessage());
      assertEquals(-1, err.status, one.why());
      assertFalse(quoted(err).contains(lost.getMessage()), one.why());
      // A request that the far end took for a whole one would store a cut file.
      FarSite.until(() -> s.took().stream().allMatch((req) -> 0 <= req.size));
      assertTrue(s.took().stream().noneMatch((req) -> req.whole
          || "0".equals(req.headers.get("content-length"))), one.why());
    }
  }

  private static void sendReleased(LinkSite s) throws Exception {
    byte[] piece = new byte[1 << 20];
    Map<String, Consumer<LinkSite>> ends = new LinkedHashMap<>();
    ends.put("binary_link_refused", (by) -> by.states = map("method", "GET"));
    ends.put("", (by) -> by.far(0, LOSE));
    ends.put("request_aborted", (by) -> by.far(0, bite(by.signalled(WAIT))));
    if (0 < s.asks()) {
      ends.put("request_status", (by) -> by.api(0, say(500)));
    }
    for (Map.Entry<String, Consumer<LinkSite>> end : ends.entrySet()) {
      s.states = Map.of();
      s.plan();
      end.getValue().accept(s);
      ProjectNameSDK client = s.client();
      Moves h = s.on(client);
      Let stream = new Let(Collections.nCopies(64, piece).toArray());
      SdkError err = BinaryTest.refused(() ->
          h.put(client.binary.stream(stream), null, s.ctrl()));
      assertTrue(end.getKey().isEmpty() || end.getKey().equals(err.code), err.getMessage());
      FarSite.until(() -> stream.closed);
      assertTrue(stream.closed, end.getKey());
    }
  }

  private static void sendBare(LinkSite s) throws Exception {
    Moves h = s.on(s.client());
    h.put(new Let(file()), null, s.ctrl());
    Req req = s.took().get(0);
    assertEquals(SIZE + " " + whole(), req.headers.get("content-length") + " " + req.sum);
    Moves small = s.on(s.client(Map.of(), Map.of(), map("limit", map("buffer", SIZE - 1))));
    Let large = new Let(file());
    s.plan();
    refused(() -> small.put(large), "binary_too_large");
    assertEquals(List.of(0, 0), s.counts());
    assertTrue(large.closed);
    Let[] half = {null};
    Callable<Object> gives = () -> {
      s.giveUp();
      FarSite.until(() -> half[0].closed);
      return "take";
    };
    half[0] = new Let("take", gives);
    s.plan();
    refused(() -> h.put(half[0], null, s.ctrl()), "request_aborted");
    assertEquals(List.of(0, 0), s.counts());
    FarSite.until(() -> half[0].closed);
    assertTrue(half[0].closed);
  }

  private static void sendAtApi(LinkSite s) throws Exception {
    s.states = map("url", s.far.api + "/files/take?sig=#SIG");
    s.on(s.client()).put(file());
    Req sent = s.took().get(0);
    assertEquals(whole(), sent.sum);
    assertEquals("sid=" + CANARY, sent.headers.get("cookie"));
    assertNull(sent.headers.get("accept"));
  }

  private static void sendUnanswered(LinkSite s) throws Exception {
    ProjectNameSDK client = s.client(map("connect", 500, "idle", 500));
    for (Source one : s.sources(client, file())) {
      for (Answer answer : List.of(WAIT, LOSE)) {
        Moves h = s.on(client);
        s.plan().far(0, read(answer));
        SdkError err = BinaryTest.refused(() -> h.put(one.make().call()));
        assertTrue(answer == LOSE || "timeout".equals(err.code), err.getMessage());
        assertEquals("-1 1", err.status + " " + s.took().size(), one.name());
      }
    }
  }

  private static void sendRetried(LinkSite s) throws Exception {
    ProjectNameSDK client = s.client(Map.of(), map("retry", map("active", true, "delay",
        map("min", 1, "max", 2))), Map.of());
    for (String method : List.of("PUT", "POST", "PATCH")) {
      s.states = map("method", method);
      for (Source one : s.sources(client, file())) {
        Moves h = s.plan().on(client);
        s.plan().far(1, say(503));
        boolean twice = "PUT".equals(method) && one.again();
        if (twice) {
          h.put(one.make().call());
        }
        else {
          BinaryTest.refused(() -> h.put(one.make().call()));
        }
        assertEquals(Collections.nCopies(twice ? 2 : 1, whole()),
            s.took().stream().map((req) -> req.sum).toList(), method + " " + one.name());
      }
    }
  }

  private record Hop(int status, String to, String method, boolean followed) {}

  private static void sendRedirected(LinkSite s) throws Exception {
    ProjectNameSDK client = s.client();
    for (Hop hop : List.of(new Hop(307, "/files/next", "PUT", true),
        new Hop(308, "/files/next", "POST", true), new Hop(302, "/files/next", "POST", false),
        new Hop(301, "/files/next", "POST", false),
        new Hop(307, s.far.api + "/files/back", "PUT", false))) {
      s.states = map("method", hop.method());
      Moves h = s.plan().on(client);
      s.plan().far(1, say(hop.status(), "location", hop.to()));
      if (!hop.followed()) {
        refused(() -> h.put(file()), "binary_redirect_refused");
        assertEquals(1, s.took().size(), hop.toString());
        continue;
      }
      h.put(file());
      assertEquals(Collections.nCopies(2, hop.method() + " " + whole()),
          s.took().stream().map((req) -> req.method + " " + req.sum).toList());
      bare(s.took().get(1), SENT);
    }
  }

  // The name, the content and the type of each part of a form.
  private static List<String[]> form(Req req) {
    String type = req.headers.get("content-type");
    String mark = "--" + type.split("boundary=")[1].replace("\"", "");
    List<String[]> out = new ArrayList<>();
    String[] parts = req.text().split(java.util.regex.Pattern.quote(mark));
    for (String part : Arrays.copyOfRange(parts, 1, parts.length - 1)) {
      int at = part.indexOf("\r\n\r\n");
      String[] media = part.substring(0, at).split("Content-Type: ");
      out.add(new String[] {part.split(" name=\"")[1].split("\"")[0],
          part.substring(at + 4, part.length() - 2), media.length < 2 ? "" : media[1]});
    }
    return out;
  }

  private static void sendForm(LinkSite s) throws Exception {
    ProjectNameSDK client = s.client();
    s.states = map("fields", map("key", "take/1", "none", null, "policy", "cG9saWN5", "size", 7));
    for (Source one : s.sources(client, file())) {
      List<Map<String, Object>> seen = new ArrayList<>();
      Moves h = s.plan().on(client);
      h.put(one.make().call(), null, map("progress", (Consumer<Map<String, Object>>) seen::add));
      Req req = s.took().get(0);
      bare(req, SENT);
      assertEquals("POST " + (one.sized() ? req.size : null),
          req.method + " " + req.headers.get("content-length"), one.name());
      List<String[]> form = form(req);
      assertEquals(List.of("key=take/1", "policy=cG9saWN5", "size=7"),
          form.subList(0, 3).stream().map((part) -> part[0] + "=" + part[1]).toList());
      assertEquals("file", form.get(3)[0]);
      assertEquals(whole(), sum(form.get(3)[1].getBytes(StandardCharsets.ISO_8859_1)));
      assertEquals(SIZE, num(seen.get(seen.size() - 1).get("count")), one.name());
      assertEquals(SIZE, num(h.info().get("size")), one.name());
    }
    LinkSite.on(s.ref, map("fields", "link.fields", "media", "audio/x-slot"), (by) -> {
      by.states = map("fields", map("key", "take/1"));
      ProjectNameSDK typed = by.client();
      Moves h = by.on(typed);
      h.put(file());
      h.put(typed.binary.bytes(file(), map("type", "audio/x-take")));
      assertEquals(List.of("audio/x-slot", "audio/x-take"),
          by.took().stream().map((req) -> form(req).get(1)[2]).toList());
      typed.getRootCtx().utility.codec = Map.of();
      refused(() -> h.put(file()), "body_codec_missing");
      assertEquals(2, by.took().size());

      // Fields of which none has a value make no form.
      by.states = map("fields", map("none", null));
      by.on(by.client()).put(file());
      Req plain = by.took().get(0);
      assertEquals(List.of("PUT", whole()), List.of(plain.method, plain.sum));
    });
  }

  private static void sendGivenUp(LinkSite s) throws Exception {
    ProjectNameSDK client = s.client();
    Moves h = s.on(client);
    s.plan().far(0, s.signalled(WAIT));
    refused(() -> h.put(file(), null, s.ctrl()), "request_aborted");
    assertEquals(List.of(s.asks(), 1), s.counts());
    assertTrue(s.far.letGo(1), "its connection is held");
    s.plan().giveUp();
    refused(() -> h.put(file(), null, s.ctrl()), "request_aborted");
    assertEquals(List.of(0, 0), s.counts());
    if (has("stream")) {
      // A source that fails because it is given up on is no failure of its own. Java's client
      // can hold a request back until its source has given a second piece, so it may be counted
      // with the next one.
      int sent = 0;
      for (Object last : List.of("take", new IOException("take"))) {
        s.plan();
        Callable<Object> gives = () -> {
          s.giveUp();
          return last;
        };
        refused(() -> h.put(client.binary.stream(new Let("take", gives, "take")), null, s.ctrl()),
            "request_aborted");
        sent += s.counts().get(1);
      }
      assertTrue(sent < 3, "one of them was sent again");
    }
    ProjectNameSDK late = s.client();
    Moves by = s.plan().on(late);
    givenUpAsItAnswers(s, late);
    refused(() -> by.put(file(), null, s.ctrl()), "request_aborted");
    // A request of the streams above can be this late.
    assertEquals(1, s.took().stream().filter((req) -> whole().equals(req.sum)).count());
  }

  private static void sendEnd(LinkSite s) throws Exception {
    List<String> stages = new ArrayList<>();
    ProjectNameSDK client = hooked(s.client(), (stage, ctx) -> {
      if (List.of("PrePoint", "PreDone").contains(stage)) {
        stages.add(stage + " " + s.took().size());
      }
    });
    Moves h = s.on(client);
    stages.clear();
    assertSame(h.ent(), h.put(file(), null, map("headers", map("x-call", "c1"))));
    assertEquals(List.of("PrePoint 0", "PreDone 1", "PrePoint 1", "PreDone 1"), stages);
    assertEquals("c1", s.asked().get(s.asks()).headers.get("x-call"));

    // Given up on as it is asked for, the file is there and the call is not done.
    Moves late = s.on(client);
    s.plan().api(1 + s.asks(), s.signalled(WAIT));
    refused(() -> late.put(file(), null, s.ctrl()), "request_aborted");
    assertEquals(1, s.took().size());
  }

  private static void mockedPut(LinkSite s) throws Exception {
    ProjectNameSDK client = s.offline(Map.of());
    Moves h = s.on(client);
    h.put("another take");
    assertEquals(12, num(s.slot(client).get("size")));
    Moves by = new Moves(null, client.binary.link(h.link("write").get("url")));
    assertSame(by.handle(), by.put("one more"));
    assertEquals(8, num(s.slot(client).get("size")));
    refused(by::bytes, "binary_link_expired");
  }

  private static void mockedForm(LinkSite s) throws Exception {
    ProjectNameSDK client = s.offline(Map.of());
    Moves h = s.on(client);
    Map<String, Object> link = h.link("write");
    assertEquals("POST", link.get("method"));
    assertNotNull(member(link.get("fields"), "key"));
    h.put(client.binary.bytes("another take", map("type", "audio/x-take")));
    assertEquals("12 audio/x-take", s.slot(client).get("size") + " " + s.slot(client).get("type"));
    Moves by = new Moves(null, client.binary.link(link.get("url"),
        map("headers", map("content-type", "multipart/form-data; boundary=x"))));
    assertEquals(400, BinaryTest.refused(() -> by.put("--x--")).status);
  }

  // Each slot by the links that the model itself states.
  private static void byTheModel(LinkSite s) throws Exception {
    Moves h = s.on(s.client());
    if ("read".equals(s.ref.way())) {
      reads(h);
    }
    else {
      h.put(file());
      assertTrue(s.took().get(0).text().contains(new String(file(),
          StandardCharsets.ISO_8859_1)), "its file is not sent");
    }
    assertEquals(List.of(s.asks() + (s.ref.complete() == null ? 0 : 1), 1), s.counts());
    List<String> names = new ArrayList<>(List.of(SENT));
    for (Object stated : Arrays.asList(member(s.fact(), "headers"),
        member(member(s.fact(), "send"), "headers"))) {
      if (stated instanceof Map) {
        merged(stated).keySet().forEach((name) -> names.add(name.toLowerCase(Locale.ROOT)));
      }
    }
    bare(s.took().get(0), names.toArray(new String[0]));
  }

  private static void ownType(LinkSite s) throws Exception {
    ProjectNameSDK client = s.client();
    Object media = BinaryTest.points(s.ref.entity(), LinkSupport.directOps(s.ref).get(0)).stream()
        .filter((point) -> s.ref.slot().equals(BinaryTest.slotName(point)))
        .map((point) -> BinaryTest.mapOf(point, "body").get("media")).findFirst().orElse(null);
    new Moves(null, LinkSupport.handle(client, s.on(client).ent(), s.ref, List.of("write"), null,
        1)).put(file());
    assertEquals(media == null || String.valueOf(media).contains("*") ? "audio/other" : media,
        s.took().get(0).headers.get("content-type"));
  }

  // The operation that a write goes by: the slot's own up to its limit, where it has one.
  private static void byLimit(LinkSite s) throws Exception {
    ProjectNameSDK client = s.client();
    String whole = new String(file(), StandardCharsets.ISO_8859_1);
    for (Object most : List.of("any", SIZE, SIZE - 1)) {
      for (Source one : s.sources(client, file())) {
        Moves h = s.on(client);
        Moves by = new Moves(null, LinkSupport.handle(client, h.ent(), s.ref, List.of("write"),
            "tus", most));
        s.plan();
        by.put(one.make().call(), map("size", SIZE));
        assertEquals(!most.equals(SIZE - 1), s.asked().get(0).text().contains(whole),
            one.name() + " of at most " + most);
      }
    }
  }

  private static void ownEachWay(LinkSite s) throws Exception {
    Moves by = s.own(s.client(), "headers", map("X-Ref", "r1"));
    assertNull(by.info());
    assertNull(by.token());
    List<String> got = byEach(by, s.dir);
    assertEquals(Collections.nCopies(s.took().size(), whole()), got);
    s.took().forEach((req) -> bare(req, "x-ref"));
    String shown = by.handle() + text(by.handle());
    assertFalse(shown.contains(CorpusWire.STEM) || shown.contains("127.0.0.1"), shown);
    assertEquals(SIZE, num(by.info().get("size")));
    assertEquals("take.bin", by.info().get("name"));
  }

  private static void ownSent(LinkSite s) throws Exception {
    ProjectNameSDK client = s.client();
    for (Source one : s.sources(client, file())) {
      s.plan();
      Moves by = s.own(client, "method", "post", "type", "audio/wav");
      assertSame(by.handle(), by.put(one.make().call()), one.name());
      Req req = s.took().get(0);
      assertEquals("POST " + (one.sized() ? SIZE : null) + " " + whole(), req.method + " "
          + req.headers.get("content-length") + " " + req.sum, one.name());
      assertEquals("typed bytes".equals(one.name()) ? "audio/x-take" : "audio/wav",
          req.headers.get("content-type"));
      bare(req, SENT);
      assertEquals(SIZE, num(by.info().get("size")), one.name());
      assertEquals(ETAG, by.info().get("etag"), one.name());
    }
  }

  private static void ownEmpty(LinkSite s) throws Exception {
    Moves by = s.own(s.client(), "type", "", "method", "");
    reads(by);
    by.put(file());
    Req put = s.took().get(1);
    assertEquals("PUT application/octet-stream", put.method + " " + put.headers.get("content-type"));
  }

  private static void ownEnd(LinkSite s) throws Exception {
    List<java.util.function.Function<Instant, Object>> forms = List.of((at) -> at, Date::from,
        (at) -> at.atZone(java.time.ZoneId.of("Asia/Tokyo")), Instant::getEpochSecond,
        (at) -> (double) at.getEpochSecond(), Instant::toEpochMilli, Instant::toString,
        (at) -> at.toString().substring(0, 10));
    Instant now = Instant.now();
    for (java.util.function.Function<Instant, Object> form : forms) {
      // A date alone says no more than its day.
      long far = form == forms.get(forms.size() - 1) ? 200000 : 3600;
      Object past = form.apply(now.minusSeconds(far));
      reads(s.own(s.client(), "expires", form.apply(now.plusSeconds(far))));
      refused(s.own(s.client(), "expires", past)::bytes, "binary_link_expired");
    }
    reads(s.own(s.client(), "expires", 3600));
    assertEquals(1 + forms.size(), s.took().size());
  }

  private static void ownText(LinkSite s) throws Exception {
    ProjectNameSDK client = s.offline(Map.of());
    Map<String, String> texts = new LinkedHashMap<>();
    texts.put("HTTPS://Files.example.test:443/a b/\u00e9\\take?sig='\"\u00e9",
        "https://files.example.test/a%20b/%C3%A9/take?sig=%27%22%C3%A9");
    texts.put("https://files.example.test?sig=1", "https://files.example.test/?sig=1");
    texts.put("https://files.example.test/a/./b/../c/..", "https://files.example.test/a/");
    texts.put("https://files.example.test/%4z%z4%",
        "https://files.example.test/%254z%25z4%25");
    for (Map.Entry<String, String> one : texts.entrySet()) {
      client.binary.link(one.getKey()).put("take");
      assertEquals("take", new String(client.binary.link(one.getValue()).bytes(),
          StandardCharsets.UTF_8), one.getKey());
    }
    assertEquals(404, BinaryTest.refused(() ->
        client.binary.link("https://files.example.test:80/?sig=1").bytes()).status);
    SdkError err = refused(() ->
        client.binary.link("https://files.example.test:65536/?sig=1").bytes(), "binary_link_refused");
    assertTrue(err.getMessage().contains("it is not a URL"), err.getMessage());
  }

  private static void ownRefused(LinkSite s) throws Exception {
    s.far(0, says(403, map("content-type", "text/plain"), "gone: " + s.url));
    ProjectNameSDK client = s.client();
    SdkError err = refused(s.own(client)::bytes, "binary_link_expired");
    assertEquals(1, s.took().size());
    assertTrue(err.getMessage().contains("gone: "), err.getMessage());
    String kept = String.join("\n", client.features.stream().map(CorpusCase::text).toList());
    assertFalse((quoted(err) + kept).contains(CorpusWire.STEM), quoted(err) + kept);
  }

  private static void ownSaveOn(LinkSite s) throws Exception {
    Path path = s.dir.resolve("own.bin");
    s.far(1, CUT);
    s.own(s.client()).save(path);
    assertEquals(whole(), sumAt(path));
    assertEquals(s.took().get(0).url, s.took().get(1).url);
    goesOn(s.took().get(1));
  }

  private static void ownUnreached(LinkSite s) throws Exception {
    ProjectNameSDK client = s.client();
    for (String host : List.of("my_bucket.storage.example", "b%C3%BCcher.example",
        "b\u00fccher.example")) {
      for (String way : List.of("read", "write")) {
        SdkError err = refused(() -> {
          Moves by = new Moves(null, client.binary.link("https://" + host + "/take?sig="
              + signature(1)));
          Object got = "read".equals(way) ? by.bytes() : by.put("take");
        }, "binary_link_refused");
        assertTrue(err.getMessage().contains("Java's HTTP client does not reach"),
            err.getMessage());
        assertFalse(quoted(err).contains(host) || quoted(err).contains(CorpusWire.STEM),
            quoted(err));
      }
    }
  }

  private static void ownAllowed(LinkSite s) throws Exception {
    for (Map<String, Object> allow : List.of(map("op", List.of("load")),
        map("method", List.of("PUT")))) {
      ProjectNameSDK client = s.client(Map.of(), Map.of(), map("allow", allow));
      SdkError raw = (SdkError) client.direct(map("path", "/thing")).get("err");
      SdkError err = BinaryTest.refused(s.own(client)::bytes);
      // A method that it does not allow is refused before direct() has a call to name.
      assertEquals(raw.code, err.code);
      assertTrue(err.getMessage().endsWith(raw.getMessage()), err.getMessage());
    }
    assertEquals(List.of(0, 0), s.counts());
  }

  // One that shows nothing that is to be masked: a cause is printed with its error.
  private static void ownThrown(LinkSite s) throws Exception {
    for (boolean shows : List.of(false, true)) {
      IllegalStateException mine = new IllegalStateException(shows ? "lost " + s.url : "lost");
      Utility.FetcherFn fetch = (ctx, url, def) -> {
        throw mine;
      };
      ProjectNameSDK client = s.client(Map.of(), Map.of(),
          map("utility", map("fetcher", fetch)));
      List<BinaryTest.Run> calls = new ArrayList<>(List.of(s.own(client)::bytes,
          () -> s.own(client).put(file())));
      for (Map.Entry<String, String> session : LinkSessionTest.PLUGIN.entrySet()) {
        if (has(session.getValue())) {
          calls.add(() -> client.binary.abort(map("binary$", "session", "entity", "link", "slot",
              "", "match", map(), "dialect", session.getKey(), "url", s.url, "size", SIZE,
              "offset", 0)));
        }
      }
      for (BinaryTest.Run call : calls) {
        SdkError err = BinaryTest.refused(call);
        assertSame(shows ? null : mine, err.getCause(), quoted(err));
        assertFalse(quoted(err).contains(CorpusWire.STEM), quoted(err));
      }
    }
  }

  private static void ownProvided(LinkSite s) throws Exception {
    Assumptions.assumeTrue(authed(), "this SDK declares no credential");
    Map<String, Object> values = map("APIKEY", CorpusWire.KEY);
    RunnerSupport.sets().forEach((set) -> RunnerSupport.setIds(set).forEach((id) ->
        values.put(id.replace('.', '_').toUpperCase(Locale.ROOT), CorpusWire.KEY)));
    ProjectNameSDK client = s.client(Map.of(), map("secrets", map("active", true, "providers",
        List.of(map("kind", "memory", "name", "case", "values", values)))),
        map("auth", map("active", true)));
    client.direct(map("path", "/files/take"));
    reads(new Moves(null, client.binary.link(s.far.api + "/files/take")));
    // A signature is of its one request.
    String signer = String.valueOf(member(member(member(member(BinaryTest.config(), "schemes"),
        "0"), "hmac"), "header")).toLowerCase(Locale.ROOT);
    List<String> sent = s.took().stream().map((req) -> {
      Map<String, String> headers = new java.util.TreeMap<>(req.headers);
      boolean signed = null != headers.remove(signer);
      List.of("accept", "accept-encoding").forEach(headers::remove);
      return req.url + signed + headers;
    }).toList();
    assertEquals(sent.get(0), sent.get(1));
  }

  private static void ownMocked(LinkSite s) throws Exception {
    ProjectNameSDK client = s.offline(Map.of());
    String url = "https://files.example.test/take?sig=" + signature(1);
    assertEquals(404, BinaryTest.refused(() -> client.binary.link(url).bytes()).status);
    client.binary.link(url).put(file());
    reads(new Moves(null, client.binary.link(url)));
    assertEquals(List.of(0, 0), s.counts());
    assertFalse(FarSite.mock(client).slots().toString().contains(url));
  }

  private static void ownToken(LinkSite s) throws Exception {
    ProjectNameSDK client = s.client(map("attempts", 1));
    Path path = s.dir.resolve("own.bin");
    s.far(0, CUT);
    Moves by = s.own(client);
    SdkError err = refused(() -> by.save(path, map("keepPartial", true), null),
        "binary_truncated");
    Object token = Json.parseOrNull(text(by.token()));
    assertEquals(s.url, member(token, "url"));
    // A token is kept for later, so its URL is a secret from then on.
    Object masked = client.getUtility().clean.apply(client.getRootCtx(), s.url);
    assertFalse((quoted(err) + masked).contains(CorpusWire.STEM), quoted(err) + masked);
    s.plan();
    ProjectNameSDK other = s.client();
    refused(() -> other.binary.link(s.url.replace("take", "other")).save(path,
        map("resume", token)), "binary_resume_invalid");
    other.binary.link(s.url.replace(signature(1), signature(2))).save(path, map("resume", token));
    wentOn(s);
  }

  // Its URL is masked there, and only the client that made it has masked it before.
  private static void ownErrorToken(LinkSite s) throws Exception {
    s.far(0, CUT);
    Path path = s.dir.resolve("own.bin");
    Moves by = s.own(s.client(map("attempts", 1)));
    SdkError err = refused(() -> by.save(path, map("keepPartial", true), null),
        "binary_truncated");
    Object token = Json.parseOrNull(text(err.resume));
    String url = String.valueOf(member(token, "url"));
    assertFalse("null".equals(url) || url.contains(CorpusWire.STEM), url);
    s.plan();
    s.own(s.client()).save(path, map("resume", token), null);
    wentOn(s);
  }

  // The methods of a slot that a link moves, where this SDK cannot use one.
  @TestFactory
  List<DynamicTest> aLinkThatThisSdkCannotUse() {
    Map<String, Boolean> ways = new LinkedHashMap<>(Map.of("the feature off", false));
    if (!has("indirect")) {
      ways.put("the feature on, without its plugin", true);
    }
    return ways.entrySet().stream().map((way) -> DynamicTest.dynamicTest(way.getKey(),
        () -> unusable(way.getValue()))).toList();
  }

  private static void unusable(boolean active) throws Exception {
    String url = "http://localhost:1/files/take";
    Map<String, Object> answer = map("id", "p1", "url", url);
    BiFunction<String, Map<String, Object>, Object> fetch = (asked, def) -> map("status", 200,
        "statusText", "OK", "headers", map("content-type", "application/json"),
        "body", text(answer), "json", (Supplier<Object>) () -> merged(answer));
    ProjectNameSDK client = new ProjectNameSDK(RunnerSupport.atPath(map("base", "http://api.test",
        "auth", map("active", false), "path", map("prefix", "", "suffix", ""), "system",
        map("fetch", fetch), "feature", map("binary", map("active", active)))));
    Path dir = BinaryTest.tmpdir();
    List<BinaryTest.Run> moves = new ArrayList<>(List.of(() -> client.binary.link(url)));
    for (LinkSlot ref : LinkSupport.linkSlots(List.of())) {
      Moves h = LinkSite.moves(ref, client);
      moves.add(() -> h.link(ref.way()));
      if (!LinkSupport.directOps(ref).isEmpty()) {
        continue;
      }
      if ("write".equals(ref.way())) {
        moves.add(() -> h.put(file()));
        continue;
      }
      moves.addAll(List.of(h::bytes, h::stream, () -> h.call("open", null, null),
          () -> h.pipe(new ByteArrayOutputStream()), () -> h.save(dir.resolve("x")),
          () -> h.saveInto(dir)));
      // The operation that hands the link out is one as any other.
      assertTrue(text(LinkSite.record(ref, client).data()).contains(url));
    }
    for (BinaryTest.Run move : moves) {
      SdkError err = refused(move, "binary_feature_inactive");
      assertTrue(err.getMessage().contains("indirect plugin"), err.getMessage());
    }
  }
}
